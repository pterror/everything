-- The pointer image over the window: one of the compositor's shapes if it supports cursor-shape-v1, otherwise an image from the cursor
-- theme on a surface of its own.
local connections = require("wayland.connection")
local cursor_theme = require("wayland.cursor_theme")
local descriptors = require("linux.descriptors")
local memory = require("bind.memory")
local wire = require("wayland.wire_format")

local u32 = wire.u32

-- load_cursor_image: Receives the shape and the integer scale.
--: PointerCursorOptions = {
--:   compositor_id = Number, compositor_version = Number, shm_id = Number,
--:   load_cursor_image = Function({ String, Number }, { Optional(cursor_theme.CursorImage) }), memory = memory.Memory,
--:   create_shared_memory = Function({ Number }, { Optional(descriptors.SharedMemory), Optional(String) }),
--: }
--: is_data_type(PointerCursorOptions)
-- hotspot_x, hotspot_y: Logical pixels.
--: CursorBuffer = { buffer_id = Number, buffer_scale = Number, hotspot_x = Number, hotspot_y = Number }

local Cursor = {}
Cursor.__index = Cursor

-- wp_cursor_shape_device_v1.shape, version 1.
local CURSOR_SHAPE_NUMBERS = {
	default = 1, context_menu = 2, help = 3, pointer = 4, progress = 5, wait = 6, cell = 7, crosshair = 8, text = 9,
	vertical_text = 10, alias = 11, copy = 12, move = 13, no_drop = 14, not_allowed = 15, grab = 16, grabbing = 17,
	e_resize = 18, n_resize = 19, ne_resize = 20, nw_resize = 21, s_resize = 22, se_resize = 23, sw_resize = 24,
	w_resize = 25, ew_resize = 26, ns_resize = 27, nesw_resize = 28, nwse_resize = 29, col_resize = 30, row_resize = 31,
	all_scroll = 32, zoom_in = 33, zoom_out = 34,
}
--: is(CURSOR_SHAPE_NUMBERS, Map(String, Number))

-- Sets the window's wl_pointer. nil: The seat has none.
function Cursor:set_pointer(pointer_id)
	--: is(pointer_id, Optional(Number))
	--: returns()
	local connection, manager_id = self.connection, self.shape_manager_id
	if self.shape_device_id then
		connection:destroy(self.shape_device_id, 0)
		self.shape_device_id = nil
	end
	self.pointer_id, self.enter_serial = pointer_id, nil
	if pointer_id and manager_id then
		local device_id = connection:new_id()
		connection:send(manager_id, 1, u32(device_id) .. u32(pointer_id)) -- get_pointer
		self.shape_device_id = device_id
	end
end

-- enter_serial: From wl_pointer.enter.
function Cursor:on_pointer_entered(enter_serial)
	--: is(enter_serial, Number)
	--: returns()
	self.enter_serial = enter_serial
	self:send_cursor()
end

-- For a surface of this program that isn't the window: shows the default shape there, and keeps the window's shape for its next entry.
function Cursor:on_pointer_entered_other_surface(enter_serial)
	--: is(enter_serial, Number)
	--: returns()
	local shape, is_hidden = self.shape, self.is_hidden
	self.shape, self.is_hidden, self.enter_serial = "default", false, enter_serial
	self:send_cursor()
	self.shape, self.is_hidden = shape, is_hidden
end

-- scale: Device pixels per logical pixel. The scale of a buffer is an integer, so the image is loaded for the next higher one.
function Cursor:set_scale(scale)
	--: is(scale, Number)
	--: returns()
	self.integer_scale = math.ceil(scale)
	self:send_cursor()
end

function Cursor:set_shape(shape)
	--: is(shape, String)
	--: returns()
	if shape == self.shape and not self.is_hidden then return end
	self.shape, self.is_hidden = shape, false
	self:send_cursor()
end

function Cursor:hide()
	--: returns()
	if self.is_hidden then return end
	self.is_hidden = true
	self:send_cursor()
end

-- Returns the theme's image for a shape at the current scale. Loads each only once, also if that fails.
function Cursor:get_theme_image(shape)
	--: is(shape, String)
	--: returns(Optional(CursorBuffer))
	local connection, scale = self.connection, self.integer_scale
	local key = shape .. "@" .. scale
	if self.has_loaded[key] then return self.buffers[key] end
	self.has_loaded[key] = true
	local image = self.options.load_cursor_image(shape, scale)
	if not image then return nil end
	local shared_memory = self.options.create_shared_memory(#image.pixels)
	if not shared_memory then return nil end
	if not shared_memory:write(0, self.options.memory.view(image.pixels), 0, #image.pixels) then
		shared_memory:free()
		return nil
	end
	local pool_id, buffer_id = connection:new_id(), connection:new_id()
	connection:send(self.options.shm_id, 0, u32(pool_id) .. u32(#image.pixels), { shared_memory.fd }) -- create_pool
	connection:send(pool_id, 0, u32(buffer_id) .. u32(0) .. u32(image.width) .. u32(image.height) .. u32(image.width * 4)
		.. u32(0)) -- create_buffer ARGB8888
	connection:destroy(pool_id, 1)
	shared_memory:free()
	-- The size of a buffer has to be a multiple of its scale. Other images are shown at scale 1, larger than the theme's size.
	local is_multiple = image.width % scale == 0 and image.height % scale == 0
	local buffer_scale = is_multiple and scale or 1
	local cursor_buffer = { buffer_id = buffer_id, buffer_scale = buffer_scale, hotspot_x = math.floor(image.hotspot_x / buffer_scale),
		hotspot_y = math.floor(image.hotspot_y / buffer_scale) }
	--: is(cursor_buffer, CursorBuffer)
	self.buffers[key] = cursor_buffer
	return cursor_buffer
end

function Cursor:send_cursor()
	--: returns()
	local connection, pointer_id, serial = self.connection, self.pointer_id, self.enter_serial
	if not (pointer_id and serial) then return end
	if self.is_hidden then
		connection:send(pointer_id, 0, u32(serial) .. u32(0) .. u32(0) .. u32(0)) -- set_cursor without a surface
	elseif self.shape_device_id then
		local shape_number = CURSOR_SHAPE_NUMBERS[self.shape] or CURSOR_SHAPE_NUMBERS.default or 1
		connection:send(self.shape_device_id, 1, u32(serial) .. u32(shape_number)) -- set_shape
	else
		local image = self:get_theme_image(self.shape)
		if not image then return end
		local surface_id = self.surface_id
		if not surface_id then
			surface_id = connection:new_id()
			connection:send(self.options.compositor_id, 0, u32(surface_id)) -- create_surface
			self.surface_id = surface_id
		end
		connection:send(surface_id, 1, u32(image.buffer_id) .. u32(0) .. u32(0)) -- attach
		if self.options.compositor_version >= 3 then connection:send(surface_id, 8, u32(image.buffer_scale)) end -- set_buffer_scale
		connection:send(surface_id, 2, u32(0) .. u32(0) .. u32(0x7fffffff) .. u32(0x7fffffff)) -- damage
		connection:send(surface_id, 6) -- commit
		connection:send(pointer_id, 0, u32(serial) .. u32(surface_id) .. u32(image.hotspot_x) .. u32(image.hotspot_y)) -- set_cursor
	end
end

return function(connection, options)
	--: is(connection, connections.Connection); is(options, PointerCursorOptions)
	--: returns(Cursor)
	local shape_manager = connection:find_global("wp_cursor_shape_manager_v1")
	local self = setmetatable({ connection = connection, options = options, shape_manager_id = shape_manager and (connection:bind(shape_manager, 1)),
		pointer_id = nil, enter_serial = nil, shape_device_id = nil, surface_id = nil, shape = "default", is_hidden = false, integer_scale = 1,
		buffers = {}, has_loaded = {} }, Cursor)
	--: is(self.pointer_id, Optional(Number)); is(self.enter_serial, Optional(Number)); is(self.shape_device_id, Optional(Number))
	--: is(self.surface_id, Optional(Number)); is(self.buffers, Map(String, CursorBuffer)); is(self.has_loaded, Map(String, Boolean))
	return self
end
