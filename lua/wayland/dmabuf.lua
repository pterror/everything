-- Buffers in the memory of the graphics card that the compositor can use directly (linux-dmabuf-v1), so that nothing has to be read back.
-- The formats that the compositor supports are tested once with a small image before they're used.
local cards = require("linux.gpu_process")
local gpu_image_sharing = require("linux.gpu_image_sharing")
--: local shared_gpu_image_buffers = require("linux.shared_gpu_image_buffers")
local connections = require("wayland.connection")
local libc = require("c.libc")
local wire = require("wayland.wire_format")

local floor = math.floor
local u32, read_u32 = wire.u32, wire.read_u32

--: local Descriptor = libc.Descriptor
--: local Modifier = gpu_image_sharing.FormatModifier
--: TestImage = { card = cards.GpuProcess, id = Number }
--: TestState = OneOf("untested", "testing", "passed", "failed")

-- DRM_FORMAT_ARGB8888 ("AR24") and DRM_FORMAT_XRGB8888 ("XR24") in drm_fourcc.h.
local TRANSLUCENT_FORMAT, OPAQUE_FORMAT = 0x34325241, 0x34325258
-- The size of a small window, because drivers may use a different layout for tiny images.
local TEST_IMAGE_SIZE = 256

-- modifiers: The supported memory layouts, for Card:export.
local Dmabuf = {}
Dmabuf.__index = Dmabuf

local function format_modifier(high, low)
	--: is(high, Number); is(low, Number)
	--: returns(String)
	return ("%x:%x"):format(high, low)
end

-- Ignores formats other than TRANSLUCENT_FORMAT and OPAQUE_FORMAT.
function Dmabuf:add_supported_modifier(format, high, low)
	--: is(format, Number); is(high, Number); is(low, Number)
	--: returns()
	local modifiers = self.modifiers_by_format[format]
	local modifier = { modifier_hi = high, modifier_lo = low } --: is(modifier, Modifier)
	if modifiers then modifiers[format_modifier(high, low)] = modifier end
end

function Dmabuf:handle_feedback_event(opcode, payload, descriptor)
	--: is(opcode, Number); is(payload, String); is(descriptor, Optional(Descriptor))
	--: returns()
	if opcode == 0 then -- done
		self.is_feedback_complete = true
	elseif opcode == 1 and descriptor then -- format_table: for each format, 4 bytes for the format, 4 unused, and 8 for the modifier
		self.format_table = self.read_and_close(descriptor, read_u32(payload, 0)) or ""
	elseif opcode == 2 then -- main_device: a dev_t, as makedev(3) makes it
		local low, high = read_u32(payload, 4), read_u32(payload, 8)
		self.device_major = floor(low / 256) % 4096 + floor(high / 4096) * 4096
		self.device_minor = low % 256 + floor(low / 2 ^ 20) * 256 + high % 4096 * 2 ^ 20
	elseif opcode == 5 then -- tranche_formats: 2-byte indices into the format table
		for position = 5, 4 + read_u32(payload, 0), 2 do
			local low, high = payload:byte(position, position + 1)
			local offset = ((low or 0) + (high or 0) * 256) * 16
			if offset + 16 <= #self.format_table then
				self:add_supported_modifier(read_u32(self.format_table, offset), read_u32(self.format_table, offset + 12),
					read_u32(self.format_table, offset + 8))
			end
		end
	end
end

-- Tells the card's process which card the compositor uses, and begins to test whether the compositor accepts its images. Call this before
-- drawing. Doesn't wait for the result.
function Dmabuf:prepare(card)
	--: is(card, cards.GpuProcess)
	--: returns()
	if not self.is_feedback_complete then return end
	local major, minor = self.device_major, self.device_minor
	if not self.has_told_device then card:set_compositor_gpu(major, minor) end
	self.has_told_device = true
	if self.test_state ~= "untested" or not card:can_share_images(major, minor) then return end
	local common, opaque_modifiers = {}, self.modifiers_by_format[OPAQUE_FORMAT] or {} --: is(common, List(Modifier))
	for name, modifier in pairs(self.modifiers_by_format[TRANSLUCENT_FORMAT] or {}) do
		if opaque_modifiers[name] then common[#common + 1] = modifier end
	end
	self.test_state = "failed"
	if #common == 0 then return end
	self.test_state = "testing"
	local image_id = card:allocate_image_id()
	local test_image = { card = card, id = image_id } --: is(test_image, TestImage)
	self.test_image = test_image
	card:export_image(image_id, TEST_IMAGE_SIZE, TEST_IMAGE_SIZE, common, function(export)
		if not export then
			if self.test_image then card:release_image_id(image_id) end
			self.test_image, self.test_state = nil, "untested"
			return
		end
		if not self.test_image then return self.close_descriptor(export.fd) end
		local connection, modifier, max_width, max_height = self.connection, export.modifier, export.max_width_px, export.max_height_px
		local params_id = self:create_buffer_params(export)
		local function finish(test_state)
			--: is(test_state, TestState)
			--: returns()
			connection:destroy(params_id, 0)
			self:close()
			self.test_state, self.modifiers, self.max_width, self.max_height = test_state, { modifier }, max_width, max_height
		end
		connection:set_event_handler(params_id, function(opcode, payload)
			if opcode == 0 then -- created
				connection:destroy(read_u32(payload, 0), 0)
				finish("passed")
			else -- failed
				finish("failed")
			end
		end)
		connection:send(params_id, 2, u32(TEST_IMAGE_SIZE) .. u32(TEST_IMAGE_SIZE) .. u32(TRANSLUCENT_FORMAT) .. u32(0)) -- create
	end)
end

-- Returns whether the compositor can use images of this size from the card.
function Dmabuf:can_share_images(card, width, height)
	--: is(card, cards.GpuProcess); is(width, Number); is(height, Number)
	--: returns(Boolean)
	return self.test_state == "passed" and width <= self.max_width and height <= self.max_height
		and card:can_share_images(self.device_major, self.device_minor)
end

-- Call this before the connection is closed.
function Dmabuf:close()
	--: returns()
	local test_image = self.test_image
	if not test_image then return end
	self.test_image = nil
	test_image.card:release_image(test_image.id)
	test_image.card:release_image_id(test_image.id)
end

-- Returns the id of a zwp_linux_buffer_params_v1. Closes the export's descriptor.
function Dmabuf:create_buffer_params(export)
	--: is(export, gpu_image_sharing.ExportedImage)
	--: returns(Number)
	local connection, modifier = self.connection, export.modifier
	local params_id = connection:new_id()
	connection:send(self.id, 1, u32(params_id)) -- create_params
	connection:send(params_id, 1, u32(0) .. u32(export.offset) .. u32(export.pitch) .. u32(modifier.modifier_hi) .. u32(modifier.modifier_lo),
		{ export.fd }) -- add
	self.close_descriptor(export.fd)
	return params_id
end

-- Returns the id of a wl_buffer for an exported image. Closes the export's descriptor.
function Dmabuf:create_buffer(export, width, height, is_translucent, on_release)
	--: is(export, gpu_image_sharing.ExportedImage); is(width, Number); is(height, Number); is(is_translucent, Boolean); is(on_release, Function({}, {}))
	--: returns(Number)
	local connection = self.connection
	local params_id = self:create_buffer_params(export)
	local id = connection:new_id(function(opcode)
		if opcode == 0 then on_release() end
	end)
	-- The compositor accepted a similar buffer before, so don't wait for the answer. If it rejects this one, later images are read back.
	connection:set_event_handler(params_id, function(opcode)
		if opcode == 1 then self.test_state = "failed" end
	end)
	local format = is_translucent and TRANSLUCENT_FORMAT or OPAQUE_FORMAT
	connection:send(params_id, 3, u32(id) .. u32(width) .. u32(height) .. u32(format) .. u32(0)) -- create_immed
	connection:send(params_id, 0) -- destroy
	return id
end

-- Returns nil if the compositor doesn't support such buffers.
-- read_and_close, close_descriptor: As in linux.descriptors.
local function create_dmabuf(connection, read_and_close, close_descriptor)
	--: is(connection, connections.Connection); is(read_and_close, Function({ Descriptor, Number }, { Optional(String) }))
	--: is(close_descriptor, Function({ Descriptor }, {}))
	--: returns(Optional(Dmabuf))
	local global = connection:find_global("zwp_linux_dmabuf_v1")
	-- Modifiers were added in version 3.
	if not global or global.version < 3 then return nil end
	local id, version = connection:bind(global, 4)
	local self = setmetatable({ connection = connection, id = id, read_and_close = read_and_close, close_descriptor = close_descriptor,
		test_image = nil, modifiers_by_format = { [TRANSLUCENT_FORMAT] = {}, [OPAQUE_FORMAT] = {} }, format_table = "", device_major = nil,
		device_minor = nil, is_feedback_complete = version < 4, has_told_device = false, test_state = "untested", modifiers = {},
		max_width = 0, max_height = 0 }, Dmabuf)
	--: is(self.modifiers_by_format, Map(Number, Map(String, Modifier))); is(self.test_image, Optional(TestImage))
	--: is(self.device_major, Optional(Number)); is(self.device_minor, Optional(Number)); is(self.modifiers, List(Modifier))
	--: is(self.test_state, TestState)
	if version >= 4 then
		local feedback_id = connection:new_id(nil, { [1] = true })
		connection:set_event_handler(feedback_id, function(opcode, payload, descriptor)
			self:handle_feedback_event(opcode, payload, descriptor)
		end)
		connection:send(id, 2, u32(feedback_id)) -- get_default_feedback
	else
		connection:set_event_handler(id, function(opcode, payload)
			if opcode == 1 then -- modifier
				self:add_supported_modifier(read_u32(payload, 0), read_u32(payload, 4), read_u32(payload, 8))
			end
		end)
	end
	return self
end

-- Takes the arguments of create_dmabuf. Returns nil if the compositor doesn't support such buffers.
return function(connection, read_and_close, close_descriptor)
	--: is(connection, connections.Connection); is(read_and_close, Function({ Descriptor, Number }, { Optional(String) }))
	--: is(close_descriptor, Function({ Descriptor }, {}))
	--: returns(Optional(shared_gpu_image_buffers.SharedGpuImageBuffers))
	local dmabuf = create_dmabuf(connection, read_and_close, close_descriptor)
	if not dmabuf then return nil end
	return { list_supported_format_modifiers = function() return dmabuf.modifiers end, close_image_descriptor = close_descriptor,
		prepare_image_sharing = function(card) dmabuf:prepare(card) end,
		can_share_images_of_size = function(card, width, height) return dmabuf:can_share_images(card, width, height) end,
		create_buffer_from_image = function(export, width, height, is_translucent, on_release)
			return dmabuf:create_buffer(export, width, height, is_translucent, on_release)
		end, stop_image_sharing = function() dmabuf:close() end }
end
