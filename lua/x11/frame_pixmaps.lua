-- The pixmaps that contain the frames of windows, and showing them at the screen's frame rate.
--
-- The program draws into shared memory that the server maps (MIT-SHM 1.2,
-- https://www.x.org/releases/X11R7.7/doc/xextproto/shm.html). The server copies changed parts into a pixmap of its own, and shows that with
-- the Present extension (https://gitlab.freedesktop.org/xorg/proto/xorgproto/-/raw/master/presentproto.txt), which also reports when a
-- frame was shown and when a pixmap can be reused.
local descriptors = require("linux.descriptors")
local region = require("draw.region")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local u16, u32, read_u8, read_u16, read_u32 = wire.u16, wire.u32, wire.read_u8, wire.read_u16, wire.read_u32
local OPCODES = server_connections.OPCODES

--: local PixelBounds = region.PixelBounds
--: local X11ServerConnection = server_connections.X11ServerConnection
-- segment_id: The server's mapping of the shared memory; nil if the image is on the graphics card.
--: FramePixmap = {
--:   pixmap_depth = Number, pixmap_width_px = Number, pixmap_height_px = Number, segment_id = Optional(Number),
--:   on_pixmap_released = Function({}, {}),
--: }
--: is_data_type(FramePixmap)
-- on_frame_shown: Called when the frame is on the screen, or was skipped because a later one is.
--: PresentedPixmap = { on_frame_shown = Function({}, {}), on_presented_pixmap_released = Function({}, {}) }

local SHM_QUERY_VERSION, SHM_DETACH, SHM_PUT_IMAGE, SHM_ATTACH_FD = 0, 2, 3, 6
local PRESENT_QUERY_VERSION, PRESENT_PIXMAP, PRESENT_SELECT_INPUT = 0, 1, 3
local PRESENT_COMPLETE_NOTIFY, PRESENT_IDLE_NOTIFY = 1, 2
local PRESENT_EVENT_MASK = 2 + 4 -- CompleteNotify and IdleNotify
local XFIXES_CREATE_REGION, XFIXES_DESTROY_REGION = 5, 10
local Z_PIXMAP = 2

local M = {}

local X11FramePixmaps = {}
X11FramePixmaps.__index = X11FramePixmaps

-- Returns the depth of windows and pixmaps with or without an alpha channel.
function X11FramePixmaps:get_pixmap_depth(is_translucent)
	--: is(is_translucent, Boolean)
	--: returns(Number)
	return is_translucent and self.connection.argb_visual and 32 or 24
end

-- Registers a pixmap that was created elsewhere, so that it can be presented and destroyed here.
function X11FramePixmaps:add_pixmap(pixmap_id, frame_pixmap)
	--: is(pixmap_id, Number); is(frame_pixmap, FramePixmap)
	--: returns()
	self.pixmaps_by_id[pixmap_id] = frame_pixmap
end

-- Returns the id of a pixmap that gets its content from shared memory. on_released is called whenever the server has finished reading the
-- pixmap and the memory.
function X11FramePixmaps:create_shared_memory_pixmap(shared_memory, width_px, height_px, is_translucent, on_released)
	--: is(shared_memory, descriptors.SharedMemory); is(width_px, Number); is(height_px, Number); is(is_translucent, Boolean)
	--: is(on_released, Function({}, {}))
	--: returns(Number)
	local connection, depth = self.connection, self:get_pixmap_depth(is_translucent)
	local pixmap_id, segment_id = connection:allocate_resource_id(), connection:allocate_resource_id()
	connection:send_request(OPCODES.create_pixmap, depth, u32(pixmap_id) .. u32(connection.root_window) .. u16(width_px) .. u16(height_px))
	connection:send_request(connection:get_extension_opcode("MIT-SHM"), SHM_ATTACH_FD, u32(segment_id) .. string.char(1, 0, 0, 0),
		{ shared_memory.fd })
	if not self.graphics_contexts_by_depth[depth] then
		local graphics_context_id = connection:allocate_resource_id()
		connection:send_request(OPCODES.create_gc, 0, u32(graphics_context_id) .. u32(pixmap_id) .. u32(0))
		self.graphics_contexts_by_depth[depth] = graphics_context_id
	end
	self:add_pixmap(pixmap_id, { pixmap_depth = depth, pixmap_width_px = width_px, pixmap_height_px = height_px, segment_id = segment_id,
		on_pixmap_released = on_released })
	return pixmap_id
end

-- Copies these parts of the shared memory into the pixmap.
function X11FramePixmaps:update_pixmap(pixmap_id, changed_rects)
	--: is(pixmap_id, Number); is(changed_rects, List(PixelBounds))
	--: returns()
	local connection, pixmap = self.connection, self.pixmaps_by_id[pixmap_id]
	local segment_id = pixmap and pixmap.segment_id
	if not pixmap or not segment_id then return end
	local opcode = connection:get_extension_opcode("MIT-SHM")
	for _, rect in ipairs(changed_rects) do
		connection:send_request(opcode, SHM_PUT_IMAGE, u32(pixmap_id) .. u32(self.graphics_contexts_by_depth[pixmap.pixmap_depth] or 0)
			.. u16(pixmap.pixmap_width_px) .. u16(pixmap.pixmap_height_px) .. u16(rect[1]) .. u16(rect[2]) .. u16(rect[3] - rect[1])
			.. u16(rect[4] - rect[2]) .. u16(rect[1]) .. u16(rect[2]) .. string.char(pixmap.pixmap_depth, Z_PIXMAP, 0, 0) .. u32(segment_id) .. u32(0))
	end
end

function X11FramePixmaps:destroy_pixmap(pixmap_id)
	--: is(pixmap_id, Number)
	--: returns()
	local connection, pixmap = self.connection, self.pixmaps_by_id[pixmap_id]
	if not pixmap then return end
	self.pixmaps_by_id[pixmap_id] = nil
	connection:send_request(OPCODES.free_pixmap, 0, u32(pixmap_id))
	connection:release_resource_id(pixmap_id)
	local segment_id = pixmap.segment_id
	if segment_id then
		connection:send_request(connection:get_extension_opcode("MIT-SHM"), SHM_DETACH, u32(segment_id))
		connection:release_resource_id(segment_id)
	end
end

-- Presenting

-- Call this once for each window that frames are presented in.
function X11FramePixmaps:watch_window_frames(window_id)
	--: is(window_id, Number)
	--: returns()
	local connection = self.connection
	connection:send_request(connection:get_extension_opcode("Present"), PRESENT_SELECT_INPUT, u32(connection:allocate_resource_id())
		.. u32(window_id) .. u32(PRESENT_EVENT_MASK))
end

-- Shows the pixmap at the next refresh of the screen. changed_rects: The parts that differ from what the window shows.
function X11FramePixmaps:present_pixmap(window_id, pixmap_id, changed_rects, on_frame_shown)
	--: is(window_id, Number); is(pixmap_id, Number); is(changed_rects, List(PixelBounds)); is(on_frame_shown, Function({}, {}))
	--: returns()
	local connection, pixmap = self.connection, self.pixmaps_by_id[pixmap_id]
	if not pixmap then return end
	self.last_presentation_number = self.last_presentation_number + 1
	local presented_pixmap = { on_frame_shown = on_frame_shown, on_presented_pixmap_released = pixmap.on_pixmap_released }
	--: is(presented_pixmap, PresentedPixmap)
	self.presented_pixmaps_by_number[self.last_presentation_number] = presented_pixmap
	local rectangles = {} --: is(rectangles, List(String))
	for index, rect in ipairs(changed_rects) do
		rectangles[index] = u16(rect[1]) .. u16(rect[2]) .. u16(rect[3] - rect[1]) .. u16(rect[4] - rect[2])
	end
	local region_id, xfixes_opcode = connection:allocate_resource_id(), connection:get_extension_opcode("XFIXES")
	connection:send_request(xfixes_opcode, XFIXES_CREATE_REGION, u32(region_id) .. table.concat(rectangles))
	-- Without options, target and fences: at the next refresh.
	connection:send_request(connection:get_extension_opcode("Present"), PRESENT_PIXMAP, u32(window_id) .. u32(pixmap_id)
		.. u32(self.last_presentation_number) .. u32(0) .. u32(region_id) .. u16(0) .. u16(0) .. u32(0) .. u32(0) .. u32(0) .. u32(0) .. u32(0)
		.. u32(0) .. u32(0) .. u32(0) .. u32(0) .. u32(0) .. u32(0))
	connection:send_request(xfixes_opcode, XFIXES_DESTROY_REGION, u32(region_id))
	connection:release_resource_id(region_id)
end

-- Handles a GenericEvent of Present. Returns false for other events.
function X11FramePixmaps:handle_present_event(event)
	--: is(event, String)
	--: returns(Boolean)
	if read_u8(event, 0) % 128 ~= 35 or read_u8(event, 1) ~= self.connection:get_extension_opcode("Present") then return false end
	local event_type, presentation_number = read_u16(event, 8), read_u32(event, 20)
	local presented_pixmap = self.presented_pixmaps_by_number[presentation_number]
	if not presented_pixmap then return true end
	if event_type == PRESENT_COMPLETE_NOTIFY then
		presented_pixmap.on_frame_shown()
	elseif event_type == PRESENT_IDLE_NOTIFY then
		presented_pixmap.on_presented_pixmap_released()
		-- The server may send the two events in either order.
		presented_pixmap.on_presented_pixmap_released = function() end
		self.released_presentation_numbers[#self.released_presentation_numbers + 1] = presentation_number
		if #self.released_presentation_numbers > 8 then
			self.presented_pixmaps_by_number[table.remove(self.released_presentation_numbers, 1) or 0] = nil
		end
	end
	return true
end

-- Waits for the server. Returns nil and an error message if it lacks something.
function M.create_frame_pixmaps(connection)
	--: is(connection, X11ServerConnection)
	--: returns(Optional(X11FramePixmaps), Optional(String))
	for _, name in ipairs({ "MIT-SHM", "Present", "XFIXES" }) do
		if not connection:find_extension(name) then return nil, "the X server lacks the extension " .. name end
	end
	if not connection.rgb_visual then return nil, "the X server has no colors of 24 bits" end
	local shm_version = connection:wait_for_reply(connection:get_extension_opcode("MIT-SHM"), SHM_QUERY_VERSION, "")
	if not shm_version or read_u16(shm_version, 8) == 1 and read_u16(shm_version, 10) < 2 then
		return nil, "the X server has an old version of the extension MIT-SHM, which can't map shared memory files"
	end
	connection:wait_for_reply(connection:get_extension_opcode("Present"), PRESENT_QUERY_VERSION, u32(1) .. u32(0))
	local self = setmetatable({ connection = connection, pixmaps_by_id = {}, graphics_contexts_by_depth = {}, last_presentation_number = 0,
		presented_pixmaps_by_number = {}, released_presentation_numbers = {} }, X11FramePixmaps)
	--: is(self.pixmaps_by_id, Map(Number, FramePixmap)); is(self.graphics_contexts_by_depth, Map(Number, Number))
	--: is(self.presented_pixmaps_by_number, Map(Number, PresentedPixmap)); is(self.released_presentation_numbers, List(Number))
	return self, nil
end

M.X11FramePixmaps = X11FramePixmaps

return M
