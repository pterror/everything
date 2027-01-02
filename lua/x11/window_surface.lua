-- An X11 window with content, for the window of the program, a popup or a dragged image: its size, scale, shape and frames.
--: local cards = require("linux.gpu_process")
local descriptors = require("linux.descriptors")
local display_lists = require("draw.display_list")
--: local frame_buffer_pool = require("linux.frame_buffer_pool")
--: local frame_renderer = require("wayland.frame_renderer")
local frame_pixmaps = require("x11.frame_pixmaps")
local glyph_images = require("text.glyphs")
local memory = require("bind.memory")
local popups = require("window.popup")
local region = require("draw.region")
local server_connections = require("x11.server_connection")
--: local shared_gpu_image_buffers = require("linux.shared_gpu_image_buffers")
local transparency_shape = require("x11.transparency_shape")
local window_properties = require("x11.window_properties")
local wire = require("x11.wire_format")
--: local pixel_row_blenders = require("draw.pixel_row_blender")

local floor, max = math.floor, math.max
local u16, u32 = wire.u16, wire.u32
local OPCODES = server_connections.OPCODES

--: local PixelBounds = region.PixelBounds
--: local DeviceRect = popups.DeviceRect
-- What all surfaces of a connection share.
-- window_gpu_process, gpu_image_buffers: nil: Only the CPU draws, or the server can't show images on the graphics card.
-- is_transparency_available(): Returns whether a compositing manager is running. Otherwise a window can only be cut out (x11.transparency_shape).
--: SurfaceResources = {
--:   server_connection = server_connections.X11ServerConnection, window_frame_pixmaps = frame_pixmaps.X11FramePixmaps,
--:   create_frame_renderer = Function({ frame_buffer_pool.FrameBufferPoolOptions }, { frame_renderer.FrameRenderer }),
--:   frame_pixel_memory = memory.Memory,
--:   create_frame_memory = Function({ Number }, { Optional(descriptors.SharedMemory), Optional(String) }),
--:   glyph_image_cache = glyph_images.GlyphImages, window_gpu_process = Optional(cards.GpuProcess),
--:   gpu_image_buffers = Optional(shared_gpu_image_buffers.SharedGpuImageBuffers), is_transparency_available = Function({}, { Boolean }),
--:   pixel_row_blender = pixel_row_blenders.PixelRowBlender,
--: }
--: extends(SurfaceResources, frame_buffer_pool.FrameRenderingResources)
--: is_data_type(SurfaceResources)

-- "scale", "resize": The scale or the size changed.
-- "frame": can_draw_frame() may have become true.
-- "before_presenting", "after_presenting": Directly before and after a new frame is sent to the server.
--: X11SurfaceEvent = OneOf("scale", "resize", "frame", "before_presenting", "after_presenting")
--: X11SurfaceEventHandler = Function({ X11SurfaceEvent }, {})
-- is_waiting_for_pixmap: Whether can_draw_frame() was false because there was no free buffer.
--: X11SurfaceFrameState = { on_surface_event = X11SurfaceEventHandler, is_waiting_for_pixmap = Boolean }
--: is_data_type(X11SurfaceFrameState)

local M = {}

local CW_BACK_PIXMAP, CW_BORDER_PIXEL, CW_BIT_GRAVITY, CW_OVERRIDE_REDIRECT, CW_EVENT_MASK, CW_COLORMAP = 1, 8, 16, 512, 2048, 8192
local NORTH_WEST_GRAVITY, INPUT_OUTPUT = 1, 1
local SHAPE_RECTANGLES, SHAPE_MASK, SHAPE_BOUNDING, SHAPE_INPUT = 1, 2, 0, 2
-- Exposure, StructureNotify and PropertyChange.
M.EVENT_MASK = 0x8000 + 0x20000 + 0x400000

-- window_id: The X11 window.
-- device_width, device_height: The size of the window, and of the next frame. logical_width, logical_height: The same in logical pixels,
--   not rounded.
-- presented_device_width, presented_device_height: The size of the last presented frame, nil before the first.
-- is_visible: Whether the window is mapped and not minimized. Otherwise, frames are only drawn before it's shown for the first time.
-- last_display_list: The content of the last frame.
local X11Surface = {}
X11Surface.__index = X11Surface

local function ignore_surface_event(_) end --: is(ignore_surface_event, X11SurfaceEventHandler)

function X11Surface:set_event_handler(on_surface_event)
	--: is(on_surface_event, X11SurfaceEventHandler)
	--: returns()
	self.frame_state.on_surface_event = on_surface_event
end

-- Size and scale

-- Call this when the scale of the display changes. The size in device pixels stays the same.
function X11Surface:set_scale(scale)
	--: is(scale, Number)
	--: returns()
	if scale == self.scale then return end
	self.scale = scale
	self.logical_width, self.logical_height = self.device_width / scale, self.device_height / scale
	self.frame_state.on_surface_event("scale")
	self.frame_state.on_surface_event("resize")
end

-- Call this when the server has resized the window.
function X11Surface:set_device_size(device_width, device_height)
	--: is(device_width, Number); is(device_height, Number)
	--: returns()
	if device_width == self.device_width and device_height == self.device_height then return end
	self.device_width, self.device_height = device_width, device_height
	self.logical_width, self.logical_height = device_width / self.scale, device_height / self.scale
	self.frame_state.on_surface_event("resize")
end

-- Returns a size in device pixels.
function X11Surface:round_to_device_size(logical_size)
	--: is(logical_size, Number)
	--: returns(Number)
	return max(1, floor(logical_size * self.scale + 0.5))
end

-- Moves and resizes a window that the window manager ignores. The server applies it immediately.
function X11Surface:move_and_resize(window_rect)
	--: is(window_rect, DeviceRect)
	--: returns()
	window_properties.request_window_rect(self.resources.server_connection, self.window_id, window_rect)
	self:set_device_size(window_rect.width, window_rect.height)
end

-- Frames

function X11Surface:can_draw_frame()
	--: returns(Boolean)
	if self.is_frame_pending or self.is_drawing or self.is_hidden or self.resources.server_connection.disconnect_reason then return false end
	local has_buffer = self.frame_renderer:has_free_buffer(self.device_width, self.device_height)
	self.frame_state.is_waiting_for_pixmap = not has_buffer
	return has_buffer
end

-- Draws and presents a frame. changed_rects: As in window.window's present_frame.
function X11Surface:present_frame(display_list, changed_rects)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(PixelBounds))
	--: returns()
	if self.resources.server_connection.disconnect_reason then return end
	if self.is_frame_pending or self.is_drawing then error("a frame can only be presented when can_draw_frame() is true", 0) end
	local width, height, scale = self.device_width, self.device_height, self.scale
	local exposed_rects = self.exposed_rects
	if #exposed_rects > 0 then
		for _, rect in ipairs(changed_rects) do exposed_rects[#exposed_rects + 1] = rect end
		changed_rects, self.exposed_rects = exposed_rects, {}
	end
	self.is_drawing, self.last_display_list = true, display_list
	self.frame_renderer:draw(display_list, changed_rects, width, height, scale, function(pixmap_id, rects)
		self.is_drawing = false
		self.frame_state.on_surface_event("before_presenting")
		self.presented_device_width, self.presented_device_height = width, height
		self:cut_out_opaque_part(pixmap_id, width, height)
		self:show_pixmap(pixmap_id, rects, width, height)
		self.frame_state.on_surface_event("after_presenting")
	end)
end

function X11Surface:show_pixmap(pixmap_id, changed_rects, width, height)
	--: is(pixmap_id, Number); is(changed_rects, List(PixelBounds)); is(width, Number); is(height, Number)
	--: returns()
	self.is_frame_pending = true
	local connection = self.resources.server_connection
	if self.is_mapped then
		return self.resources.window_frame_pixmaps:present_pixmap(self.window_id, pixmap_id, changed_rects, function()
			self.is_frame_pending = false
			self.frame_state.on_surface_event("frame")
		end)
	end
	-- A window has no content before it's mapped. The background is what it shows at first.
	self.pixmap_shown_when_mapped = pixmap_id
	connection:send_request(OPCODES.change_window_attributes, 0, u32(self.window_id) .. u32(CW_BACK_PIXMAP) .. u32(pixmap_id))
	self.size_shown_when_mapped = { width, height }
	if not self.is_map_requested then
		self.is_map_requested = true
		connection:send_request(OPCODES.map_window, 0, u32(self.window_id))
	end
end

-- Call this for a MapNotify event of the window.
function X11Surface:handle_mapped()
	--: returns()
	self.is_mapped = true
	local pixmap_id, size = self.pixmap_shown_when_mapped, self.size_shown_when_mapped
	self.pixmap_shown_when_mapped, self.size_shown_when_mapped = nil, nil
	if pixmap_id and size then
		self:show_pixmap(pixmap_id, { { 0, 0, size[1] or 0, size[2] or 0 } }, size[1] or 0, size[2] or 0)
		self.resources.server_connection:send_request(OPCODES.change_window_attributes, 0,
			u32(self.window_id) .. u32(CW_BACK_PIXMAP) .. u32(0))
	elseif self.last_display_list then
		self:add_exposed_rect(0, 0, self.device_width, self.device_height)
	end
end

-- Call this for an UnmapNotify event of the window.
function X11Surface:handle_unmapped()
	--: returns()
	-- A frame that was presented just before is never reported as shown.
	self.is_mapped, self.is_map_requested, self.is_frame_pending = false, false, false
end

-- Hides a window that the window manager ignores without closing it, or shows it again.
function X11Surface:set_shown(is_shown)
	--: is(is_shown, Boolean)
	--: returns()
	self:set_hidden(not is_shown)
	local is_map_needed = is_shown and self.last_display_list ~= nil
	if is_map_needed == self.is_map_requested then return end
	self.is_map_requested = is_map_needed
	self.resources.server_connection:send_request(is_map_needed and OPCODES.map_window or OPCODES.unmap_window, 0, u32(self.window_id))
end

-- is_hidden: Minimized or hidden by the program, so that nothing has to be drawn.
function X11Surface:set_hidden(is_hidden)
	--: is(is_hidden, Boolean)
	--: returns()
	if is_hidden == self.is_hidden then return end
	self.is_hidden = is_hidden
	if not is_hidden then self.frame_state.on_surface_event("frame") end
end

-- Call this when the server has lost a part of the window, such as for an Expose event. In device pixels.
function X11Surface:add_exposed_rect(x, y, width, height)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number)
	--: returns()
	local right, bottom = math.min(self.device_width, x + width), math.min(self.device_height, y + height)
	-- Before the first frame, there is nothing to show again.
	if not self.last_display_list or self.pixmap_shown_when_mapped or right <= x or bottom <= y then return end
	local exposed_rect = { x, y, right, bottom } --: is(exposed_rect, PixelBounds)
	self.exposed_rects[#self.exposed_rects + 1] = exposed_rect
end

-- Returns whether run_deferred_work has something to do.
function X11Surface:has_deferred_work()
	--: returns(Boolean)
	return self.frame_renderer:has_deferred_work() or self.last_display_list ~= nil
		and (#self.exposed_rects > 0 or self.frame_renderer:has_finished_deferred_work()) and self:can_draw_frame()
end

-- Does slow CPU work for a few ms, and presents the last display list again when everything is finished or a part of the window was exposed.
function X11Surface:run_deferred_work(now_ms)
	--: is(now_ms, Function({}, { Number }))
	--: returns()
	self.frame_renderer:run_deferred_work(now_ms)
	local display_list = self.last_display_list
	if display_list and (#self.exposed_rects > 0 or self.frame_renderer:has_finished_deferred_work()) and self:can_draw_frame() then
		self:present_frame(display_list, {})
	end
end

-- Shape (https://www.x.org/releases/X11R7.7/doc/xextproto/shape.html)

-- shape_kind: SHAPE_BOUNDING or SHAPE_INPUT. rects: nil: The whole window.
function X11Surface:send_shape(shape_kind, rects)
	--: is(shape_kind, Number); is(rects, Optional(List(PixelBounds)))
	--: returns()
	local connection = self.resources.server_connection
	local opcode = connection:get_extension_opcode("SHAPE")
	if opcode == 0 then return end
	if not rects then
		return connection:send_request(opcode, SHAPE_MASK, string.char(0, shape_kind, 0, 0) .. u32(self.window_id) .. u16(0) .. u16(0) .. u32(0))
	end
	local encoded_rects = {} --: is(encoded_rects, List(String))
	for index, rect in ipairs(rects) do
		encoded_rects[index] = u16(rect[1]) .. u16(rect[2]) .. u16(max(0, rect[3] - rect[1])) .. u16(max(0, rect[4] - rect[2]))
	end
	connection:send_request(opcode, SHAPE_RECTANGLES, string.char(0, shape_kind, 0, 0) .. u32(self.window_id) .. u16(0) .. u16(0)
		.. table.concat(encoded_rects))
end

-- Sets where the window receives the pointer, in device pixels. nil: Everywhere.
function X11Surface:set_input_shape(rects)
	--: is(rects, Optional(List(PixelBounds)))
	--: returns()
	self:send_shape(SHAPE_INPUT, rects)
end

-- Without a compositing manager, the server shows transparent pixels as black. This excludes them from the window.
function X11Surface:cut_out_opaque_part(pixmap_id, width, height)
	--: is(pixmap_id, Number); is(width, Number); is(height, Number)
	--: returns()
	if not self.is_translucent then return end
	local shared_memory = self.shared_memory_by_pixmap[pixmap_id]
	local pixels = not self.resources.is_transparency_available() and shared_memory and shared_memory:map_pixels()
	if not pixels then
		if self.sent_shape_key then self:send_shape(SHAPE_BOUNDING, nil) end
		self.sent_shape_key = nil
		return
	end
	local rects, shape_key = transparency_shape.list_opaque_rects(pixels, width, height)
	if shape_key == self.sent_shape_key then return end
	self.sent_shape_key = shape_key
	self:send_shape(SHAPE_BOUNDING, rects)
end

-- Destroys the window.
function X11Surface:close()
	--: returns()
	local connection = self.resources.server_connection
	self.frame_state.on_surface_event = ignore_surface_event
	self.frame_renderer:close()
	connection:send_request(OPCODES.destroy_window, 0, u32(self.window_id))
	if self.colormap_id then connection:send_request(79, 0, u32(self.colormap_id)) end -- FreeColormap
end

-- window_rect: In device pixels, in the coordinates of the root window.
-- is_translucent: The content can have transparent parts.
-- is_override_redirect: The window manager ignores the window, as for a popup.
function M.create_window_surface(resources, window_rect, scale, is_translucent, is_override_redirect)
	--: is(resources, SurfaceResources); is(window_rect, DeviceRect); is(scale, Number); is(is_translucent, Boolean)
	--: is(is_override_redirect, Boolean)
	--: returns(X11Surface)
	local connection, window_frame_pixmaps = resources.server_connection, resources.window_frame_pixmaps
	local window_id = connection:allocate_resource_id()
	local depth = window_frame_pixmaps:get_pixmap_depth(is_translucent)
	local visual = depth == 32 and connection.argb_visual or connection.rgb_visual or 0
	local colormap_id = nil --: is(colormap_id, Optional(Number))
	if visual ~= connection.root_visual then
		colormap_id = connection:allocate_resource_id()
		connection:send_request(OPCODES.create_colormap, 0, u32(colormap_id) .. u32(connection.root_window) .. u32(visual))
	end
	local value_mask = CW_BACK_PIXMAP + CW_BORDER_PIXEL + CW_BIT_GRAVITY + CW_OVERRIDE_REDIRECT + CW_EVENT_MASK + (colormap_id and CW_COLORMAP or 0)
	connection:send_request(OPCODES.create_window, depth, u32(window_id) .. u32(connection.root_window) .. u16(window_rect.x)
		.. u16(window_rect.y) .. u16(window_rect.width) .. u16(window_rect.height) .. u16(0) .. u16(INPUT_OUTPUT) .. u32(visual)
		.. u32(value_mask) .. u32(0) .. u32(0) .. u32(NORTH_WEST_GRAVITY) .. u32(is_override_redirect and 1 or 0) .. u32(M.EVENT_MASK)
		.. (colormap_id and u32(colormap_id) or ""))
	window_frame_pixmaps:watch_window_frames(window_id)
	local frame_state = { on_surface_event = ignore_surface_event, is_waiting_for_pixmap = false } --: is(frame_state, X11SurfaceFrameState)
	local shared_memory_by_pixmap = {} --: is(shared_memory_by_pixmap, Map(Number, descriptors.SharedMemory))
	-- The shape has to be found in the pixels, which the CPU can only read if it draws them itself.
	local can_use_gpu = not is_translucent or resources.is_transparency_available()
	local surface_frame_renderer = resources.create_frame_renderer({ frame_pixel_memory = resources.frame_pixel_memory,
		create_frame_memory = resources.create_frame_memory, glyph_image_cache = resources.glyph_image_cache,
		window_gpu_process = can_use_gpu and resources.window_gpu_process or nil,
		gpu_image_buffers = can_use_gpu and resources.gpu_image_buffers or nil, are_frames_translucent = depth == 32,
		pixel_row_blender = resources.pixel_row_blender,
		on_buffer_released = function()
			if not frame_state.is_waiting_for_pixmap then return end
			frame_state.is_waiting_for_pixmap = false
			frame_state.on_surface_event("frame")
		end, create_shared_memory_buffer = function(shared_memory, width, height, _, on_released)
			local pixmap_id = window_frame_pixmaps:create_shared_memory_pixmap(shared_memory, width, height, is_translucent, on_released)
			shared_memory_by_pixmap[pixmap_id] = shared_memory
			return pixmap_id
		end, on_shared_memory_written = function(pixmap_id, changed_rects) window_frame_pixmaps:update_pixmap(pixmap_id, changed_rects) end,
		destroy_buffer = function(pixmap_id)
			shared_memory_by_pixmap[pixmap_id] = nil
			window_frame_pixmaps:destroy_pixmap(pixmap_id)
		end })
	local self = setmetatable({ resources = resources, window_id = window_id, colormap_id = colormap_id, is_translucent = is_translucent,
		frame_state = frame_state, frame_renderer = surface_frame_renderer, device_width = window_rect.width, device_height = window_rect.height,
		logical_width = window_rect.width / scale, logical_height = window_rect.height / scale, scale = scale,
		presented_device_width = nil, presented_device_height = nil, is_map_requested = false, is_mapped = false, is_hidden = false,
		is_drawing = false, is_frame_pending = false, last_display_list = nil, pixmap_shown_when_mapped = nil,
		size_shown_when_mapped = nil, exposed_rects = {}, shared_memory_by_pixmap = shared_memory_by_pixmap, sent_shape_key = nil }, X11Surface)
	--: is(self.last_display_list, Optional(display_lists.DisplayList)); is(self.sent_shape_key, Optional(String))
	--: is(self.exposed_rects, List(PixelBounds)); is(self.size_shown_when_mapped, Optional(List(Number)))
	return self
end

M.X11Surface = X11Surface

return M
