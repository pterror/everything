-- Gives the server images on the graphics card as pixmaps, with DRI3 1.2
-- (https://gitlab.freedesktop.org/xorg/proto/xorgproto/-/raw/master/dri3proto.txt).
--: local gpu_process = require("linux.gpu_process")
--: local shared_gpu_image_buffers = require("linux.shared_gpu_image_buffers")
local frame_pixmaps = require("x11.frame_pixmaps")
local gpu_image_sharing = require("linux.gpu_image_sharing")
local libc = require("c.libc")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local u16, u32, read_u8, read_u32 = wire.u16, wire.u32, wire.read_u8, wire.read_u32

--: local Descriptor = libc.Descriptor
--: local FormatModifier = gpu_image_sharing.FormatModifier
--: ServerTestState = OneOf("untested", "testing", "passed", "failed")
--: ServerTestImage = { exporting_gpu_process = gpu_process.GpuProcess, exported_image_id = Number }

local DRI3_QUERY_VERSION, DRI3_OPEN, DRI3_GET_SUPPORTED_MODIFIERS, DRI3_PIXMAP_FROM_BUFFERS = 0, 1, 6, 7
local BITS_PER_PIXEL, TEST_IMAGE_SIZE_PX = 32, 64
-- The major number of all files in /dev/dri (Documentation/admin-guide/devices.txt of Linux). The number in the name of such a file is its
-- minor number.
local DRM_DEVICE_MAJOR = 226

local Dri3ImageBuffers = {}
Dri3ImageBuffers.__index = Dri3ImageBuffers

-- Sends the request that creates a pixmap from an image, and closes the image's descriptor. on_error is called if the server refuses it.
function Dri3ImageBuffers:send_pixmap_request(pixmap_id, exported_image, width_px, height_px, pixmap_depth, on_error)
	--: is(pixmap_id, Number); is(exported_image, gpu_image_sharing.ExportedImage); is(width_px, Number); is(height_px, Number)
	--: is(pixmap_depth, Number); is(on_error, Function({}, {}))
	--: returns()
	local modifier = exported_image.modifier
	self.connection:send_request(self.connection:get_extension_opcode("DRI3"), DRI3_PIXMAP_FROM_BUFFERS, u32(pixmap_id)
		.. u32(self.connection.root_window) .. string.char(1, 0, 0, 0) .. u16(width_px) .. u16(height_px) .. u32(exported_image.pitch)
		.. u32(exported_image.offset) .. u32(0) .. u32(0) .. u32(0) .. u32(0) .. u32(0) .. u32(0) .. string.char(pixmap_depth, BITS_PER_PIXEL, 0, 0)
		.. u32(modifier.modifier_lo) .. u32(modifier.modifier_hi), { exported_image.fd }, function(_, error_code)
			if error_code ~= 0 then on_error() end
		end, false)
	self.close_descriptor(exported_image.fd)
end

-- As in SharedGpuImageBuffers of linux.shared_gpu_image_buffers, and so are the others that an interface function calls.
function Dri3ImageBuffers:prepare_image_sharing(window_gpu_process)
	--: is(window_gpu_process, gpu_process.GpuProcess)
	--: returns()
	local device_minor = self.device_minor
	if not self.has_told_device then window_gpu_process:set_compositor_gpu(device_minor and DRM_DEVICE_MAJOR or nil, device_minor) end
	self.has_told_device = true
	if self.test_state ~= "untested" or not device_minor or not window_gpu_process:can_share_images(DRM_DEVICE_MAJOR, device_minor) then return end
	self.test_state = "testing"
	local image_id = window_gpu_process:allocate_image_id()
	local test_image = { exporting_gpu_process = window_gpu_process, exported_image_id = image_id } --: is(test_image, ServerTestImage)
	self.test_image = test_image
	window_gpu_process:export_image(image_id, TEST_IMAGE_SIZE_PX, TEST_IMAGE_SIZE_PX, self.format_modifiers, function(exported_image)
		if not exported_image then
			if self.test_image then window_gpu_process:release_image_id(image_id) end
			self.test_image, self.test_state = nil, "untested"
			return
		end
		if not self.test_image then return self.close_descriptor(exported_image.fd) end
		local connection, has_failed = self.connection, false
		local modifier, max_width_px, max_height_px = exported_image.modifier, exported_image.max_width_px, exported_image.max_height_px
		local pixmap_id = connection:allocate_resource_id()
		self:send_pixmap_request(pixmap_id, exported_image, TEST_IMAGE_SIZE_PX, TEST_IMAGE_SIZE_PX, 24, function() has_failed = true end)
		connection:send_fallible_request(server_connections.OPCODES.free_pixmap, 0, u32(pixmap_id))
		connection:call_after_sync(function()
			connection:release_resource_id(pixmap_id)
			self:stop_image_sharing()
			self.test_state, self.max_width_px, self.max_height_px = has_failed and "failed" or "passed", max_width_px, max_height_px
			self.format_modifiers = { modifier }
		end)
	end)
end

function Dri3ImageBuffers:can_share_images_of_size(window_gpu_process, width_px, height_px)
	--: is(window_gpu_process, gpu_process.GpuProcess); is(width_px, Number); is(height_px, Number)
	--: returns(Boolean)
	return self.test_state == "passed" and width_px <= self.max_width_px and height_px <= self.max_height_px
		and window_gpu_process:can_share_images(DRM_DEVICE_MAJOR, self.device_minor)
end

function Dri3ImageBuffers:create_buffer_from_image(exported_image, width_px, height_px, is_translucent, on_released)
	--: is(exported_image, gpu_image_sharing.ExportedImage); is(width_px, Number); is(height_px, Number); is(is_translucent, Boolean)
	--: is(on_released, Function({}, {}))
	--: returns(Number)
	local pixmap_id, pixmap_depth = self.connection:allocate_resource_id(), self.window_frame_pixmaps:get_pixmap_depth(is_translucent)
	-- The server accepted a similar image before, so this doesn't wait. If it refuses this one, later images are read back.
	self:send_pixmap_request(pixmap_id, exported_image, width_px, height_px, pixmap_depth, function() self.test_state = "failed" end)
	local frame_pixmap = { pixmap_depth = pixmap_depth, pixmap_width_px = width_px, pixmap_height_px = height_px, segment_id = nil,
		on_pixmap_released = on_released }
	--: is(frame_pixmap, frame_pixmaps.FramePixmap)
	self.window_frame_pixmaps:add_pixmap(pixmap_id, frame_pixmap)
	return pixmap_id
end

function Dri3ImageBuffers:stop_image_sharing()
	--: returns()
	local test_image = self.test_image
	if not test_image then return end
	self.test_image = nil
	test_image.exporting_gpu_process:release_image(test_image.exported_image_id)
	test_image.exporting_gpu_process:release_image_id(test_image.exported_image_id)
end

-- Returns the formats that both windows with and without transparent parts can show.
local function read_format_modifiers(connection)
	--: is(connection, server_connections.X11ServerConnection)
	--: returns(List(FormatModifier))
	local modifiers_by_depth = {} --: is(modifiers_by_depth, Map(Number, Map(String, FormatModifier)))
	for _, depth in ipairs({ 24, 32 }) do
		local modifiers = {} --: is(modifiers, Map(String, FormatModifier))
		local reply = connection:wait_for_reply(connection:get_extension_opcode("DRI3"), DRI3_GET_SUPPORTED_MODIFIERS,
			u32(connection.root_window) .. string.char(depth, BITS_PER_PIXEL, 0, 0))
		if reply then
			for index = 0, read_u32(reply, 8) + read_u32(reply, 12) - 1 do
				local offset = 32 + index * 8
				local modifier = { modifier_hi = read_u32(reply, offset + 4), modifier_lo = read_u32(reply, offset) } --: is(modifier, FormatModifier)
				modifiers[reply:sub(offset + 1, offset + 8)] = modifier
			end
		end
		modifiers_by_depth[depth] = modifiers
	end
	local common_modifiers, translucent_modifiers = {}, modifiers_by_depth[32] or {} --: is(common_modifiers, List(FormatModifier))
	for key, modifier in pairs(modifiers_by_depth[24] or {}) do
		if translucent_modifiers[key] then common_modifiers[#common_modifiers + 1] = modifier end
	end
	return common_modifiers
end

-- find_descriptor_path: Returns the path of the file that a descriptor belongs to, or nil.
-- Waits for the server. Returns nil if the server can't show images on the card.
return function(connection, window_frame_pixmaps, find_descriptor_path, close_descriptor)
	--: is(connection, server_connections.X11ServerConnection); is(window_frame_pixmaps, frame_pixmaps.X11FramePixmaps)
	--: is(find_descriptor_path, Function({ Descriptor }, { Optional(String) })); is(close_descriptor, Function({ Descriptor }, {}))
	--: returns(Optional(shared_gpu_image_buffers.SharedGpuImageBuffers))
	if not connection:find_extension("DRI3") then return nil end
	local dri3_opcode = connection:get_extension_opcode("DRI3")
	local version = connection:wait_for_reply(dri3_opcode, DRI3_QUERY_VERSION, u32(1) .. u32(2))
	if not version or read_u32(version, 8) == 1 and read_u32(version, 12) < 2 then return nil end
	local device_reply = connection:wait_for_reply(dri3_opcode, DRI3_OPEN, u32(connection.root_window) .. u32(0))
	local device_descriptor = device_reply and read_u8(device_reply, 1) == 1 and connection:take_received_descriptor()
	local device_path = device_descriptor and find_descriptor_path(device_descriptor)
	if device_descriptor then close_descriptor(device_descriptor) end
	local device_minor = tonumber(device_path and device_path:match("^/dev/dri/%a+(%d+)$") or "")
	local format_modifiers = device_minor and read_format_modifiers(connection) or {}
	if not device_minor or #format_modifiers == 0 then return nil end
	-- has_told_device: Whether the process of the card knows which card the server uses.
	local self = setmetatable({ connection = connection, window_frame_pixmaps = window_frame_pixmaps, close_descriptor = close_descriptor,
		device_minor = device_minor, format_modifiers = format_modifiers, has_told_device = false, test_state = "untested", test_image = nil,
		max_width_px = 0, max_height_px = 0 }, Dri3ImageBuffers)
	--: is(self.test_state, ServerTestState); is(self.test_image, Optional(ServerTestImage)); is(self.device_minor, Optional(Number))
	return { list_supported_format_modifiers = function() return self.format_modifiers end, close_image_descriptor = close_descriptor,
		prepare_image_sharing = function(window_gpu_process) self:prepare_image_sharing(window_gpu_process) end,
		can_share_images_of_size = function(window_gpu_process, width_px, height_px)
			return self:can_share_images_of_size(window_gpu_process, width_px, height_px)
		end, create_buffer_from_image = function(exported_image, width_px, height_px, is_translucent, on_released)
			return self:create_buffer_from_image(exported_image, width_px, height_px, is_translucent, on_released)
		end, stop_image_sharing = function() self:stop_image_sharing() end }
end
