-- The pointer image over the windows of a connection, from the cursor theme. The server gets each image as a cursor with an alpha channel
-- (X Rendering Extension 0.11, https://www.x.org/releases/X11R7.7/doc/renderproto/renderproto.txt).
local cursor_theme = require("wayland.cursor_theme")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local u16, u32, read_u8, read_u16, read_u32 = wire.u16, wire.u32, wire.read_u8, wire.read_u16, wire.read_u32
local OPCODES = server_connections.OPCODES

--: local CursorImage = cursor_theme.CursorImage
-- Receives the shape. Returns nil if the theme has no image.
--: LoadDeviceCursorImage = Function({ String }, { Optional(CursorImage) })

local M = {}

-- The glyphs of the server's font "cursor" (appendix B of the protocol), for shapes that the theme has no image for. The glyph after each
-- is its mask.
local ARROW_GLYPH = 68
local CURSOR_FONT_GLYPHS = { help = 92, pointer = 60, progress = 150, wait = 150, cell = 90, crosshair = 34, text = 152, vertical_text = 152,
	move = 52, no_drop = 24, not_allowed = 24, grab = 58, grabbing = 52, all_scroll = 52, n_resize = 138, e_resize = 96, s_resize = 16,
	w_resize = 70, ne_resize = 136, nw_resize = 134, se_resize = 14, sw_resize = 12, ew_resize = 108, ns_resize = 116, col_resize = 108,
	row_resize = 116 } --: is(CURSOR_FONT_GLYPHS, Map(String, Number))

local RENDER_QUERY_VERSION, RENDER_QUERY_PICT_FORMATS, RENDER_CREATE_PICTURE, RENDER_FREE_PICTURE, RENDER_CREATE_CURSOR = 0, 1, 4, 7, 27
local CW_CURSOR, Z_PIXMAP, CURSOR_DEPTH, PICT_FORMAT_BYTES = 0x4000, 2, 32, 28
local HIDDEN = "hidden"
local TRANSPARENT_IMAGE = { width = 1, height = 1, hotspot_x = 0, hotspot_y = 0, pixels = "\0\0\0\0" } --: is(TRANSPARENT_IMAGE, CursorImage)

-- drag_shape: The shape while something is dragged, instead of `shape`.
local X11PointerCursor = {}
X11PointerCursor.__index = X11PointerCursor

-- Returns the id of the format for premultiplied ARGB with 8 bits each, or 0.
local function find_argb_format(connection, render_opcode)
	--: is(connection, server_connections.X11ServerConnection); is(render_opcode, Number)
	--: returns(Number)
	local reply = connection:wait_for_reply(render_opcode, RENDER_QUERY_PICT_FORMATS, "")
	if not reply then return 0 end
	for index = 0, read_u32(reply, 8) - 1 do
		local offset = 32 + index * PICT_FORMAT_BYTES
		if read_u8(reply, offset + 5) == CURSOR_DEPTH and read_u16(reply, offset + 8) == 16 and read_u16(reply, offset + 20) == 24
			and read_u16(reply, offset + 22) == 0xff then
			return read_u32(reply, offset)
		end
	end
	return 0
end

-- Returns the id of a new cursor.
function X11PointerCursor:create_cursor(image)
	--: is(image, CursorImage)
	--: returns(Number)
	local connection, render_opcode = self.connection, self.render_opcode
	local pixmap_id, gc_id, picture_id = connection:allocate_resource_id(), connection:allocate_resource_id(), connection:allocate_resource_id()
	local cursor_id = connection:allocate_resource_id()
	connection:send_request(OPCODES.create_pixmap, CURSOR_DEPTH, u32(pixmap_id) .. u32(connection.root_window) .. u16(image.width)
		.. u16(image.height))
	connection:send_request(OPCODES.create_gc, 0, u32(gc_id) .. u32(pixmap_id) .. u32(0))
	connection:send_request(OPCODES.put_image, Z_PIXMAP, u32(pixmap_id) .. u32(gc_id) .. u16(image.width) .. u16(image.height) .. u16(0)
		.. u16(0) .. string.char(0, CURSOR_DEPTH, 0, 0) .. image.pixels)
	connection:send_request(render_opcode, RENDER_CREATE_PICTURE, u32(picture_id) .. u32(pixmap_id) .. u32(self.argb_format) .. u32(0))
	connection:send_request(render_opcode, RENDER_CREATE_CURSOR, u32(cursor_id) .. u32(picture_id) .. u16(image.hotspot_x)
		.. u16(image.hotspot_y))
	connection:send_request(render_opcode, RENDER_FREE_PICTURE, u32(picture_id))
	connection:send_request(OPCODES.free_gc, 0, u32(gc_id))
	connection:send_request(OPCODES.free_pixmap, 0, u32(pixmap_id))
	for _, resource_id in ipairs({ pixmap_id, gc_id, picture_id }) do connection:release_resource_id(resource_id) end
	return cursor_id
end

-- Returns the id of a new black cursor with a white edge, as libXcursor does without a theme.
function X11PointerCursor:create_cursor_from_font(shape)
	--: is(shape, String)
	--: returns(Number)
	local connection, glyph = self.connection, CURSOR_FONT_GLYPHS[shape] or ARROW_GLYPH
	local font_id, cursor_id, font_name = connection:allocate_resource_id(), connection:allocate_resource_id(), "cursor"
	connection:send_request(OPCODES.open_font, 0, u32(font_id) .. u16(#font_name) .. u16(0) .. font_name)
	connection:send_request(OPCODES.create_glyph_cursor, 0, u32(cursor_id) .. u32(font_id) .. u32(font_id) .. u16(glyph) .. u16(glyph + 1)
		.. u16(0) .. u16(0) .. u16(0) .. u16(0xffff) .. u16(0xffff) .. u16(0xffff))
	connection:send_request(OPCODES.close_font, 0, u32(font_id))
	connection:release_resource_id(font_id)
	return cursor_id
end

function X11PointerCursor:get_current_cursor_id()
	--: returns(Number)
	local shape = self.drag_shape or self.is_hidden and HIDDEN or self.shape
	local known_id = self.cursor_ids_by_shape[shape]
	if known_id then return known_id end
	local image = nil --: is(image, Optional(CursorImage))
	if shape == HIDDEN then image = TRANSPARENT_IMAGE else image = self.load_cursor_image(shape) end
	local cursor_id = image and self.argb_format ~= 0 and self:create_cursor(image) or self:create_cursor_from_font(shape)
	self.cursor_ids_by_shape[shape] = cursor_id
	return cursor_id
end

function X11PointerCursor:apply_to_window(window_id)
	--: is(window_id, Number)
	--: returns()
	self.connection:send_request(OPCODES.change_window_attributes, 0, u32(window_id) .. u32(CW_CURSOR) .. u32(self:get_current_cursor_id()))
end

function X11PointerCursor:apply()
	--: returns()
	for window_id in pairs(self.window_ids) do self:apply_to_window(window_id) end
end

-- From now on, the pointer has the current shape over this window.
function X11PointerCursor:add_window(window_id)
	--: is(window_id, Number)
	--: returns()
	self.window_ids[window_id] = true
	self:apply_to_window(window_id)
end

-- Call this before the window is destroyed.
function X11PointerCursor:remove_window(window_id)
	--: is(window_id, Number)
	--: returns()
	self.window_ids[window_id] = nil
end

function X11PointerCursor:set_shape(shape)
	--: is(shape, String)
	--: returns()
	if shape == self.shape and not self.is_hidden then return end
	self.shape, self.is_hidden = shape, false
	self:apply()
end

function X11PointerCursor:hide()
	--: returns()
	if self.is_hidden then return end
	self.is_hidden = true
	self:apply()
end

-- drag_shape: nil: The drag has ended.
function X11PointerCursor:set_drag_shape(drag_shape)
	--: is(drag_shape, Optional(String))
	--: returns()
	if drag_shape == self.drag_shape then return end
	self.drag_shape = drag_shape
	self:apply()
end

-- Loads the images again. Call this when the theme or its size has changed.
function X11PointerCursor:set_image_loader(load_cursor_image)
	--: is(load_cursor_image, LoadDeviceCursorImage)
	--: returns()
	for _, cursor_id in pairs(self.cursor_ids_by_shape) do
		self.connection:send_request(OPCODES.free_cursor, 0, u32(cursor_id))
	end
	self.load_cursor_image, self.cursor_ids_by_shape = load_cursor_image, {}
	self:apply()
end

-- Waits for the server.
function M.create_pointer_cursor(connection, load_cursor_image)
	--: is(connection, server_connections.X11ServerConnection); is(load_cursor_image, LoadDeviceCursorImage)
	--: returns(X11PointerCursor)
	local render_opcode, argb_format = connection:get_extension_opcode("RENDER"), 0
	if render_opcode ~= 0 then
		connection:wait_for_reply(render_opcode, RENDER_QUERY_VERSION, u32(0) .. u32(11))
		argb_format = find_argb_format(connection, render_opcode)
	end
	local self = setmetatable({ connection = connection, render_opcode = render_opcode, argb_format = argb_format,
		load_cursor_image = load_cursor_image, cursor_ids_by_shape = {}, window_ids = {}, shape = "default", is_hidden = false,
		drag_shape = nil }, X11PointerCursor)
	--: is(self.cursor_ids_by_shape, Map(String, Number)); is(self.window_ids, Map(Number, Boolean)); is(self.drag_shape, Optional(String))
	return self
end

M.X11PointerCursor = X11PointerCursor

return M
