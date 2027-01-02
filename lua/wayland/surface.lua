-- A wl_surface with content, for the window or a popup: its size, scale and frames.
local buffer_pools = require("wayland.buffer_pool")
local cards = require("linux.gpu_process")
local connections = require("wayland.connection")
local descriptors = require("linux.descriptors")
local display_lists = require("draw.display_list")
--: local shared_gpu_image_buffers = require("linux.shared_gpu_image_buffers")
local glyph_images = require("text.glyphs")
local memory = require("bind.memory")
local region = require("draw.region")
local wire = require("wayland.wire_format")
--: local pixel_row_blenders = require("draw.pixel_row_blender")

local floor, ceil, max = math.floor, math.ceil, math.max
local u32, read_u32, read_i32 = wire.u32, wire.read_u32, wire.read_i32

-- logical_size: nil if the compositor doesn't support xdg-output or hasn't sent it yet.
--: Output = {
--:   global = wire.Global, id = Number, version = Number, scale = Number, name = Optional(String),
--:   logical_size = Optional({ width = Number, height = Number }),
--: }
-- What all surfaces of a connection share.
-- fractional_scale_manager_id, viewporter_id: nil if the compositor lacks one of them.
-- outputs: By id.
-- card, dmabuf: As in wayland.buffer_pool.
--: SurfaceContext = {
--:   connection = connections.Connection, compositor_id = Number, compositor_version = Number, shm_id = Number,
--:   fractional_scale_manager_id = Optional(Number), viewporter_id = Optional(Number), outputs = Map(Number, Output),
--:   memory = memory.Memory, create_shared_memory = Function({ Number }, { Optional(descriptors.SharedMemory), Optional(String) }),
--:   glyph_images = glyph_images.GlyphImages, card = Optional(cards.GpuProcess), dmabuf = Optional(shared_gpu_image_buffers.SharedGpuImageBuffers),
--:   pixel_row_blender = pixel_row_blenders.PixelRowBlender,
--: }
--: extends(SurfaceContext, pixel_row_blenders.PixelRowBlenderHolder)
--: is_data_type(SurfaceContext)

-- "scale", "resize": The scale or the size changed.
-- "frame": can_draw_frame() may have become true.
-- "before_commit", "after_commit": Directly before and after a new frame is committed. "before_commit" comes with the frame's logical size,
-- which isn't the surface's if that changed while the frame was drawn.
-- "outputs_changed": It entered or left an output, for example because the workspace changed.
--: SurfaceEvent = OneOf("scale", "resize", "frame", "before_commit", "after_commit", "outputs_changed")
-- is_waiting_for_buffer: Whether can_draw_frame() was false because there was no free buffer.
--: FrameEvents = { handler = Function({ SurfaceEvent, Optional(Number), Optional(Number) }, {}), is_waiting_for_buffer = Boolean }

-- device_width, device_height: The size of the next frame in device pixels.
-- presented_logical_width, presented_logical_height: The size of the last presented frame, nil before the first.
-- last_output: The output that it entered last, even if that no longer exists. nil if it was never on one.
local Surface = {}
Surface.__index = Surface

local function ignore_event()
	--: returns()
end

function Surface:set_event_handler(handler)
	--: is(handler, Function({ SurfaceEvent, Optional(Number), Optional(Number) }, {}))
	--: returns()
	self.frame_events.handler = handler
end

-- Size and scale

function Surface:handle_surface_event(opcode, payload)
	--: is(opcode, Number); is(payload, String)
	--: returns()
	if opcode == 0 then -- enter
		local output_id = read_u32(payload, 0)
		self.entered_output_ids[output_id], self.last_output = true, self.context.outputs[output_id]
		self.frame_events.handler("outputs_changed")
	elseif opcode == 1 then -- leave
		self.entered_output_ids[read_u32(payload, 0)] = nil
		self.frame_events.handler("outputs_changed")
	elseif opcode == 2 then -- preferred_buffer_scale
		self.preferred_scale = read_i32(payload, 0)
	end
	self:update_scale()
end

-- Sets the integer scale: the compositor's preference, or before version 6 of wl_surface the highest one of the outputs that the surface is
-- on. Does nothing with fractional-scale-v1.
function Surface:update_scale()
	--: returns()
	if self.viewport_id then return end
	local scale = self.preferred_scale
	if not scale then
		scale = 1
		for id, output in pairs(self.context.outputs) do
			if self.entered_output_ids[id] then scale = max(scale, output.scale) end
		end
	end
	self:set_scale(scale)
end

function Surface:set_scale(scale)
	--: is(scale, Number)
	--: returns()
	if scale == self.scale or scale <= 0 then return end
	self.scale = scale
	self.frame_events.handler("scale")
	self:update_device_size()
end

-- Sets the size in logical pixels.
function Surface:resize(width, height)
	--: is(width, Number); is(height, Number)
	--: returns()
	if width == self.logical_width and height == self.logical_height then return end
	self.logical_width, self.logical_height = width, height
	self:update_device_size()
end

function Surface:update_device_size()
	--: returns()
	-- fractional-scale-v1 rounds halves up.
	self.device_width = max(1, floor(self.logical_width * self.scale + 0.5))
	self.device_height = max(1, floor(self.logical_height * self.scale + 0.5))
	self.frame_events.handler("resize")
end

-- Frames

function Surface:can_draw_frame()
	--: returns(Boolean)
	if self.frame_callback_id or self.is_drawing or self.context.connection.disconnect_reason then return false end
	local has_buffer = self.frame_renderer:has_free_buffer(self.device_width, self.device_height)
	self.frame_events.is_waiting_for_buffer = not has_buffer
	return has_buffer
end

-- Draws and commits a frame. changed_rects: As in window.window's present_frame.
function Surface:present_frame(display_list, changed_rects)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(region.PixelBounds))
	--: returns()
	if self.context.connection.disconnect_reason then return end
	if self.frame_callback_id or self.is_drawing then error("a frame can only be presented when can_draw_frame() is true", 0) end
	local width, height, scale = self.logical_width, self.logical_height, self.scale
	self.is_drawing, self.last_display_list = true, display_list
	self.frame_renderer:draw(display_list, changed_rects, self.device_width, self.device_height, scale, function(buffer_id, rects)
		self.is_drawing = false
		self.frame_events.handler("before_commit", width, height)
		self:attach_buffer(buffer_id, rects, width, height, scale)
		self.frame_events.handler("after_commit")
	end)
end

-- width, height, scale: Those of the surface at the time of drawing.
function Surface:attach_buffer(buffer_id, changed_rects, width, height, scale)
	--: is(buffer_id, Number); is(changed_rects, List(region.PixelBounds)); is(width, Number); is(height, Number); is(scale, Number)
	--: returns()
	local connection, id, version = self.context.connection, self.id, self.context.compositor_version
	local viewport_id = self.viewport_id
	if viewport_id then
		if self.presented_logical_width ~= width or self.presented_logical_height ~= height then
			connection:send(viewport_id, 2, u32(width) .. u32(height)) -- set_destination
		end
	elseif version >= 3 and self.sent_buffer_scale ~= scale then
		connection:send(id, 8, u32(scale)) -- set_buffer_scale
		self.sent_buffer_scale = scale
	end
	self.presented_logical_width, self.presented_logical_height = width, height
	connection:send(id, 1, u32(buffer_id) .. u32(0) .. u32(0)) -- attach
	for _, rect in ipairs(changed_rects) do
		if version >= 4 then
			connection:send(id, 9, u32(rect[1]) .. u32(rect[2]) .. u32(rect[3] - rect[1]) .. u32(rect[4] - rect[2])) -- damage_buffer
		else
			local x0, y0 = floor(rect[1] / scale), floor(rect[2] / scale)
			connection:send(id, 2, u32(x0) .. u32(y0) .. u32(ceil(rect[3] / scale) - x0) .. u32(ceil(rect[4] / scale) - y0)) -- damage
		end
	end
	local callback_id = connection:new_id()
	connection:set_event_handler(callback_id, function()
		connection:remove_event_handler(callback_id)
		self.frame_callback_id = nil
		self.frame_events.handler("frame")
	end)
	connection:send(id, 3, u32(callback_id)) -- frame
	self.frame_callback_id = callback_id
	self:commit()
end

-- Returns whether run_deferred_work has something to do.
function Surface:has_deferred_work()
	--: returns(Boolean)
	return self.frame_renderer:has_deferred_work()
		or self.last_display_list ~= nil and self.frame_renderer:has_finished_deferred_work() and self:can_draw_frame()
end

-- Does slow CPU work for a few ms, and presents the last display list again when everything is finished.
function Surface:run_deferred_work(now_ms)
	--: is(now_ms, Function({}, { Number }))
	--: returns()
	self.frame_renderer:run_deferred_work(now_ms)
	local display_list = self.last_display_list
	if display_list and self.frame_renderer:has_finished_deferred_work() and self:can_draw_frame() then self:present_frame(display_list, {}) end
end

function Surface:commit()
	--: returns()
	self.context.connection:send(self.id, 6)
end

-- Destroy the object that gives the surface its role first.
function Surface:close()
	--: returns()
	local connection = self.context.connection
	self.frame_events.handler = ignore_event
	if self.fractional_scale_id then connection:destroy(self.fractional_scale_id, 0) end
	if self.viewport_id then connection:destroy(self.viewport_id, 0) end
	self.frame_renderer:close()
	connection:destroy(self.id, 0)
end

-- width, height: Logical pixels.
-- scale: Used until the compositor sends one.
-- is_translucent: The content can have transparent parts, and is fully transparent at first.
return function(context, width, height, scale, is_translucent)
	--: is(context, SurfaceContext); is(width, Number); is(height, Number); is(scale, Number); is(is_translucent, Boolean)
	--: returns(Surface)
	local connection = context.connection
	local id = connection:new_id()
	connection:send(context.compositor_id, 0, u32(id)) -- create_surface
	-- With fractional-scale-v1, the compositor sends the exact scale: the buffer has the resulting size, and a viewport shows it at the
	-- logical size. Without it, the scale of a buffer is an integer.
	local fractional_scale_id, viewport_id = nil, nil --: is(fractional_scale_id, Optional(Number)); is(viewport_id, Optional(Number))
	local fractional_scale_manager_id, viewporter_id = context.fractional_scale_manager_id, context.viewporter_id
	if fractional_scale_manager_id and viewporter_id then
		local new_fractional_scale_id = connection:new_id()
		connection:send(fractional_scale_manager_id, 1, u32(new_fractional_scale_id) .. u32(id)) -- get_fractional_scale
		local new_viewport_id = connection:new_id()
		connection:send(viewporter_id, 1, u32(new_viewport_id) .. u32(id)) -- get_viewport
		fractional_scale_id, viewport_id = new_fractional_scale_id, new_viewport_id
	end
	local frame_events = { handler = ignore_event, is_waiting_for_buffer = false }
	--: is(frame_events, FrameEvents)
	local buffer_pool = buffer_pools({ connection = connection, shm_id = context.shm_id, memory = context.memory,
		create_shared_memory = context.create_shared_memory, glyph_images = context.glyph_images, card = context.card, dmabuf = context.dmabuf, pixel_row_blender = context.pixel_row_blender,
		is_translucent = is_translucent, on_release = function()
			if frame_events.is_waiting_for_buffer then
				frame_events.is_waiting_for_buffer = false
				frame_events.handler("frame")
			end
		end })
	-- frame_callback_id: Of the frame that isn't shown yet.
	local self = setmetatable({ context = context, id = id, fractional_scale_id = fractional_scale_id, viewport_id = viewport_id,
		frame_events = frame_events, frame_renderer = buffer_pool, device_width = width, device_height = height, logical_width = width,
		logical_height = height, scale = scale, preferred_scale = nil, entered_output_ids = {}, last_output = nil, is_drawing = false,
		last_display_list = nil, frame_callback_id = nil, presented_logical_width = nil, presented_logical_height = nil,
		sent_buffer_scale = nil }, Surface)
	--: is(self.last_display_list, Optional(display_lists.DisplayList))
	connection:set_event_handler(id, function(opcode, payload) self:handle_surface_event(opcode, payload) end)
	if fractional_scale_id then
		connection:set_event_handler(fractional_scale_id, function(opcode, payload)
			if opcode == 0 then self:set_scale(read_u32(payload, 0) / 120) end -- preferred_scale
		end)
	end
	return self
end
