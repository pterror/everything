-- From lua/boards/board.lua. Made by lua/web/codecs_from_annotations/write_codecs.lua: don't change it here.
local codec = require("web.codec")
local board = require("boards.board")
local json = require("web.json")
local json_validation = require("web.json_validation")

-- Changes when the types change, so that cached responses of other types aren't decoded.
local TYPES_HASH = "92321dd4"
local M = {}
-- On the computer, the object of each registered object. In the page, the address of each object.

function M.RotatedRectangle(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.RotatedRectangle))
	local function write(value, path)
		--: is(value, board.RotatedRectangle)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "x", json_field_value = codec.number.write(value.x, path .. "/x") }, { json_field_name = "y", json_field_value = codec.number.write(value.y, path .. "/y") }, { json_field_name = "width", json_field_value = codec.number.write(value.width, path .. "/width") }, { json_field_name = "height", json_field_value = codec.number.write(value.height, path .. "/height") }, { json_field_name = "turned_radians", json_field_value = codec.number.write(value.turned_radians, path .. "/turned_radians") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.RotatedRectangle)
		local fields = json_validation.expect_fields(value)
		return { x = codec.number.read(fields.x), y = codec.number.read(fields.y), width = codec.number.read(fields.width), height = codec.number.read(fields.height), turned_radians = codec.number.read(fields.turned_radians) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Point(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Point))
	local function write(value, path)
		--: is(value, board.Point)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "x", json_field_value = codec.number.write(value.x, path .. "/x") }, { json_field_name = "y", json_field_value = codec.number.write(value.y, path .. "/y") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Point)
		local fields = json_validation.expect_fields(value)
		return { x = codec.number.read(fields.x), y = codec.number.read(fields.y) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Dash(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Dash))
	local function write(value)
		--: is(value, board.Dash)
		--: returns(json.Json)
		return value
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Dash)
		local text = json_validation.expect_text(value)
		if text == "dashed" then return "dashed" end
		if text == "dotted" then return "dotted" end
		return json_validation.reject("Dash")
	end
	local function key_from_value(_)
		--: is(_, board.Dash)
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Align(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Align))
	local function write(value)
		--: is(value, board.Align)
		--: returns(json.Json)
		return value
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Align)
		local text = json_validation.expect_text(value)
		if text == "left" then return "left" end
		if text == "center" then return "center" end
		if text == "right" then return "right" end
		return json_validation.reject("Align")
	end
	local function key_from_value(_)
		--: is(_, board.Align)
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.VerticalTextAlign(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.VerticalTextAlign))
	local function write(value)
		--: is(value, board.VerticalTextAlign)
		--: returns(json.Json)
		return value
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.VerticalTextAlign)
		local text = json_validation.expect_text(value)
		if text == "top" then return "top" end
		if text == "bottom" then return "bottom" end
		return json_validation.reject("VerticalTextAlign")
	end
	local function key_from_value(_)
		--: is(_, board.VerticalTextAlign)
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.ItemStyle(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.ItemStyle))
	local function write(value, path)
		--: is(value, board.ItemStyle)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "color", json_field_value = codec.optional(codec.text).write(value.color, path .. "/color") }, { json_field_name = "fill", json_field_value = codec.optional(codec.text).write(value.fill, path .. "/fill") }, { json_field_name = "line_width", json_field_value = codec.optional(codec.number).write(value.line_width, path .. "/line_width") }, { json_field_name = "opacity", json_field_value = codec.optional(codec.number).write(value.opacity, path .. "/opacity") }, { json_field_name = "text_size", json_field_value = codec.optional(codec.number).write(value.text_size, path .. "/text_size") }, { json_field_name = "dash", json_field_value = codec.optional(M.Dash(endpoint)).write(value.dash, path .. "/dash") }, { json_field_name = "align", json_field_value = codec.optional(M.Align(endpoint)).write(value.align, path .. "/align") }, { json_field_name = "is_rounded", json_field_value = codec.boolean.write(value.is_rounded, path .. "/is_rounded") }, { json_field_name = "label_text_color", json_field_value = codec.optional(codec.text).write(value.label_text_color, path .. "/label_text_color") }, { json_field_name = "vertical_text_align", json_field_value = codec.optional(M.VerticalTextAlign(endpoint)).write(value.vertical_text_align, path .. "/vertical_text_align") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.ItemStyle)
		local fields = json_validation.expect_fields(value)
		return { color = codec.optional(codec.text).read(fields.color), fill = codec.optional(codec.text).read(fields.fill), line_width = codec.optional(codec.number).read(fields.line_width), opacity = codec.optional(codec.number).read(fields.opacity), text_size = codec.optional(codec.number).read(fields.text_size), dash = codec.optional(M.Dash(endpoint)).read(fields.dash), align = codec.optional(M.Align(endpoint)).read(fields.align), is_rounded = codec.boolean.read(fields.is_rounded), label_text_color = codec.optional(codec.text).read(fields.label_text_color), vertical_text_align = codec.optional(M.VerticalTextAlign(endpoint)).read(fields.vertical_text_align) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.ItemMetadata(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.ItemMetadata))
	local function write(value, path)
		--: is(value, board.ItemMetadata)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "groups", json_field_value = codec.list(codec.text, endpoint).write(value.groups, path .. "/groups") }, { json_field_name = "frame", json_field_value = codec.optional(codec.text).write(value.frame, path .. "/frame") }, { json_field_name = "link", json_field_value = codec.optional(codec.content).write(value.link, path .. "/link") }, { json_field_name = "is_locked", json_field_value = codec.boolean.write(value.is_locked, path .. "/is_locked") }, { json_field_name = "containing_board_page_id", json_field_value = codec.optional(codec.text).write(value.containing_board_page_id, path .. "/containing_board_page_id") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.ItemMetadata)
		local fields = json_validation.expect_fields(value)
		return { groups = codec.list(codec.text, endpoint).read(fields.groups), frame = codec.optional(codec.text).read(fields.frame), link = codec.optional(codec.content).read(fields.link), is_locked = codec.boolean.read(fields.is_locked), containing_board_page_id = codec.optional(codec.text).read(fields.containing_board_page_id) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.ShapeKind(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.ShapeKind))
	local function write(value)
		--: is(value, board.ShapeKind)
		--: returns(json.Json)
		return value
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.ShapeKind)
		local text = json_validation.expect_text(value)
		if text == "rectangle" then return "rectangle" end
		if text == "ellipse" then return "ellipse" end
		if text == "diamond" then return "diamond" end
		if text == "triangle" then return "triangle" end
		if text == "pentagon" then return "pentagon" end
		if text == "hexagon" then return "hexagon" end
		if text == "octagon" then return "octagon" end
		if text == "star" then return "star" end
		if text == "cloud" then return "cloud" end
		if text == "heart" then return "heart" end
		if text == "stadium" then return "stadium" end
		if text == "trapezoid" then return "trapezoid" end
		if text == "parallelogram_right" then return "parallelogram_right" end
		if text == "parallelogram_left" then return "parallelogram_left" end
		if text == "arrow_left" then return "arrow_left" end
		if text == "arrow_right" then return "arrow_right" end
		if text == "arrow_up" then return "arrow_up" end
		if text == "arrow_down" then return "arrow_down" end
		if text == "crossed_box" then return "crossed_box" end
		if text == "checked_box" then return "checked_box" end
		if text == "sticky_note" then return "sticky_note" end
		return json_validation.reject("ShapeKind")
	end
	local function key_from_value(_)
		--: is(_, board.ShapeKind)
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Text(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Text))
	local function write(value, path)
		--: is(value, board.Text)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "text" }, { json_field_name = "text", json_field_value = codec.content.write(value.text, path .. "/text") }, { json_field_name = "is_markdown", json_field_value = codec.boolean.write(value.is_markdown, path .. "/is_markdown") }, { json_field_name = "is_wrapped", json_field_value = codec.boolean.write(value.is_wrapped, path .. "/is_wrapped") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Text)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "text", text = codec.content.read(fields.text), is_markdown = codec.boolean.read(fields.is_markdown), is_wrapped = codec.boolean.read(fields.is_wrapped) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.OutlineMirroring(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.OutlineMirroring))
	local function write(value)
		--: is(value, board.OutlineMirroring)
		--: returns(json.Json)
		return value
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.OutlineMirroring)
		local text = json_validation.expect_text(value)
		if text == "horizontal" then return "horizontal" end
		if text == "vertical" then return "vertical" end
		if text == "both" then return "both" end
		return json_validation.reject("OutlineMirroring")
	end
	local function key_from_value(_)
		--: is(_, board.OutlineMirroring)
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Shape(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Shape))
	local function write(value, path)
		--: is(value, board.Shape)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "shape" }, { json_field_name = "shape", json_field_value = M.ShapeKind(endpoint).write(value.shape, path .. "/shape") }, { json_field_name = "text", json_field_value = codec.optional(codec.content).write(value.text, path .. "/text") }, { json_field_name = "outline_mirroring", json_field_value = codec.optional(M.OutlineMirroring(endpoint)).write(value.outline_mirroring, path .. "/outline_mirroring") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Shape)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "shape", shape = M.ShapeKind(endpoint).read(fields.shape), text = codec.optional(codec.content).read(fields.text), outline_mirroring = codec.optional(M.OutlineMirroring(endpoint)).read(fields.outline_mirroring) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.FileThere(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.FileThere))
	local function write(value, path)
		--: is(value, board.FileThere)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "file" }, { json_field_name = "address", json_field_value = codec.content.write(value.address, path .. "/address") }, { json_field_name = "subpath", json_field_value = codec.optional(codec.content).write(value.subpath, path .. "/subpath") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.FileThere)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "file", address = codec.content.read(fields.address), subpath = codec.optional(codec.content).read(fields.subpath) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Address(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Address))
	local function write(value, path)
		--: is(value, board.Address)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "address" }, { json_field_name = "address", json_field_value = codec.content.write(value.address, path .. "/address") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Address)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "address", address = codec.content.read(fields.address) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Group(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Group))
	local function write(value, path)
		--: is(value, board.Group)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "group" }, { json_field_name = "text", json_field_value = codec.content.write(value.text, path .. "/text") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Group)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "group", text = codec.content.read(fields.text) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Crop(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Crop))
	local function write(value, path)
		--: is(value, board.Crop)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "x", json_field_value = codec.number.write(value.x, path .. "/x") }, { json_field_name = "y", json_field_value = codec.number.write(value.y, path .. "/y") }, { json_field_name = "width", json_field_value = codec.number.write(value.width, path .. "/width") }, { json_field_name = "height", json_field_value = codec.number.write(value.height, path .. "/height") }, { json_field_name = "of_width", json_field_value = codec.number.write(value.of_width, path .. "/of_width") }, { json_field_name = "of_height", json_field_value = codec.number.write(value.of_height, path .. "/of_height") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Crop)
		local fields = json_validation.expect_fields(value)
		return { x = codec.number.read(fields.x), y = codec.number.read(fields.y), width = codec.number.read(fields.width), height = codec.number.read(fields.height), of_width = codec.number.read(fields.of_width), of_height = codec.number.read(fields.of_height) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Picture(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Picture))
	local function write(value, path)
		--: is(value, board.Picture)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "picture" }, { json_field_name = "address", json_field_value = codec.optional(codec.content).write(value.address, path .. "/address") }, { json_field_name = "crop", json_field_value = codec.optional(M.Crop(endpoint)).write(value.crop, path .. "/crop") }, { json_field_name = "is_mirrored_across", json_field_value = codec.boolean.write(value.is_mirrored_across, path .. "/is_mirrored_across") }, { json_field_name = "is_mirrored_down", json_field_value = codec.boolean.write(value.is_mirrored_down, path .. "/is_mirrored_down") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Picture)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "picture", address = codec.optional(codec.content).read(fields.address), crop = codec.optional(M.Crop(endpoint)).read(fields.crop), is_mirrored_across = codec.boolean.read(fields.is_mirrored_across), is_mirrored_down = codec.boolean.read(fields.is_mirrored_down) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Stroke(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Stroke))
	local function write(value, path)
		--: is(value, board.Stroke)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "stroke" }, { json_field_name = "relative_points", json_field_value = codec.list(M.Point(endpoint), endpoint).write(value.relative_points, path .. "/relative_points") }, { json_field_name = "is_free", json_field_value = codec.boolean.write(value.is_free, path .. "/is_free") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Stroke)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "stroke", relative_points = codec.list(M.Point(endpoint), endpoint).read(fields.relative_points), is_free = codec.boolean.read(fields.is_free) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.LineEnd(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.LineEnd))
	local function write(value, path)
		--: is(value, board.LineEnd)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "connected_item_id", json_field_value = codec.optional(codec.text).write(value.connected_item_id, path .. "/connected_item_id") }, { json_field_name = "has_arrow", json_field_value = codec.boolean.write(value.has_arrow, path .. "/has_arrow") }, { json_field_name = "is_aimed", json_field_value = codec.boolean.write(value.is_aimed, path .. "/is_aimed") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.LineEnd)
		local fields = json_validation.expect_fields(value)
		return { connected_item_id = codec.optional(codec.text).read(fields.connected_item_id), has_arrow = codec.boolean.read(fields.has_arrow), is_aimed = codec.boolean.read(fields.is_aimed) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Line(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Line))
	local function write(value, path)
		--: is(value, board.Line)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "line" }, { json_field_name = "relative_points", json_field_value = codec.list(M.Point(endpoint), endpoint).write(value.relative_points, path .. "/relative_points") }, { json_field_name = "source_end", json_field_value = M.LineEnd(endpoint).write(value.source_end, path .. "/source_end") }, { json_field_name = "target_end", json_field_value = M.LineEnd(endpoint).write(value.target_end, path .. "/target_end") }, { json_field_name = "text", json_field_value = codec.optional(codec.content).write(value.text, path .. "/text") }, { json_field_name = "is_square", json_field_value = codec.boolean.write(value.is_square, path .. "/is_square") }, { json_field_name = "is_circular_arc", json_field_value = codec.optional(codec.boolean).write(value.is_circular_arc, path .. "/is_circular_arc") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Line)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "line", relative_points = codec.list(M.Point(endpoint), endpoint).read(fields.relative_points), source_end = M.LineEnd(endpoint).read(fields.source_end), target_end = M.LineEnd(endpoint).read(fields.target_end), text = codec.optional(codec.content).read(fields.text), is_square = codec.boolean.read(fields.is_square), is_circular_arc = codec.optional(codec.boolean).read(fields.is_circular_arc) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Unknown(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Unknown))
	local function write(value, path)
		--: is(value, board.Unknown)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "unknown" }, { json_field_name = "name", json_field_value = codec.text.write(value.name, path .. "/name") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Unknown)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "unknown", name = codec.text.read(fields.name) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.ItemContent(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.ItemContent))
	local function write(value, path)
		--: is(value, board.ItemContent)
		--: is(path, String)
		--: returns(json.Json)
		if value.discriminator == "text" then return M.Text(endpoint).write(value, path) end
		if value.discriminator == "shape" then return M.Shape(endpoint).write(value, path) end
		if value.discriminator == "file" then return M.FileThere(endpoint).write(value, path) end
		if value.discriminator == "address" then return M.Address(endpoint).write(value, path) end
		if value.discriminator == "group" then return M.Group(endpoint).write(value, path) end
		if value.discriminator == "picture" then return M.Picture(endpoint).write(value, path) end
		if value.discriminator == "stroke" then return M.Stroke(endpoint).write(value, path) end
		if value.discriminator == "line" then return M.Line(endpoint).write(value, path) end
		return M.Unknown(endpoint).write(value, path)
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.ItemContent)
		local discriminator = json_validation.expect_text(json_validation.expect_fields(value).discriminator)
		if discriminator == "text" then return M.Text(endpoint).read(value) end
		if discriminator == "shape" then return M.Shape(endpoint).read(value) end
		if discriminator == "file" then return M.FileThere(endpoint).read(value) end
		if discriminator == "address" then return M.Address(endpoint).read(value) end
		if discriminator == "group" then return M.Group(endpoint).read(value) end
		if discriminator == "picture" then return M.Picture(endpoint).read(value) end
		if discriminator == "stroke" then return M.Stroke(endpoint).read(value) end
		if discriminator == "line" then return M.Line(endpoint).read(value) end
		if discriminator == "unknown" then return M.Unknown(endpoint).read(value) end
		return json_validation.reject("ItemContent")
	end
	local function key_from_value(value)
		--: is(value, board.ItemContent)
		--: returns(Optional(String))
		if value.discriminator == "text" then return M.Text(endpoint).key_from_value(value) end
		if value.discriminator == "shape" then return M.Shape(endpoint).key_from_value(value) end
		if value.discriminator == "file" then return M.FileThere(endpoint).key_from_value(value) end
		if value.discriminator == "address" then return M.Address(endpoint).key_from_value(value) end
		if value.discriminator == "group" then return M.Group(endpoint).key_from_value(value) end
		if value.discriminator == "picture" then return M.Picture(endpoint).key_from_value(value) end
		if value.discriminator == "stroke" then return M.Stroke(endpoint).key_from_value(value) end
		if value.discriminator == "line" then return M.Line(endpoint).key_from_value(value) end
		return M.Unknown(endpoint).key_from_value(value)
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Item(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Item))
	local function write(value, path)
		--: is(value, board.Item)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "id", json_field_value = codec.text.write(value.id, path .. "/id") }, { json_field_name = "rectangle", json_field_value = M.RotatedRectangle(endpoint).write(value.rectangle, path .. "/rectangle") }, { json_field_name = "style", json_field_value = M.ItemStyle(endpoint).write(value.style, path .. "/style") }, { json_field_name = "metadata", json_field_value = M.ItemMetadata(endpoint).write(value.metadata, path .. "/metadata") }, { json_field_name = "content", json_field_value = M.ItemContent(endpoint).write(value.content, path .. "/content") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Item)
		local fields = json_validation.expect_fields(value)
		return { id = codec.text.read(fields.id), rectangle = M.RotatedRectangle(endpoint).read(fields.rectangle), style = M.ItemStyle(endpoint).read(fields.style), metadata = M.ItemMetadata(endpoint).read(fields.metadata), content = M.ItemContent(endpoint).read(fields.content) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Add(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Add))
	local function write(value, path)
		--: is(value, board.Add)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "add" }, { json_field_name = "item", json_field_value = M.Item(endpoint).write(value.item, path .. "/item") }, { json_field_name = "above_item_id", json_field_value = codec.optional(codec.text).write(value.above_item_id, path .. "/above_item_id") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Add)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "add", item = M.Item(endpoint).read(fields.item), above_item_id = codec.optional(codec.text).read(fields.above_item_id) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Remove(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Remove))
	local function write(value, path)
		--: is(value, board.Remove)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "remove" }, { json_field_name = "id", json_field_value = codec.text.write(value.id, path .. "/id") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Remove)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "remove", id = codec.text.read(fields.id) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.RectangleEdit(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.RectangleEdit))
	local function write(value, path)
		--: is(value, board.RectangleEdit)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "place" }, { json_field_name = "id", json_field_value = codec.text.write(value.id, path .. "/id") }, { json_field_name = "rectangle", json_field_value = M.RotatedRectangle(endpoint).write(value.rectangle, path .. "/rectangle") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.RectangleEdit)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "place", id = codec.text.read(fields.id), rectangle = M.RotatedRectangle(endpoint).read(fields.rectangle) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.ContentEdit(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.ContentEdit))
	local function write(value, path)
		--: is(value, board.ContentEdit)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "what" }, { json_field_name = "id", json_field_value = codec.text.write(value.id, path .. "/id") }, { json_field_name = "content", json_field_value = M.ItemContent(endpoint).write(value.content, path .. "/content") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.ContentEdit)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "what", id = codec.text.read(fields.id), content = M.ItemContent(endpoint).read(fields.content) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.StyleEdit(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.StyleEdit))
	local function write(value, path)
		--: is(value, board.StyleEdit)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "look" }, { json_field_name = "id", json_field_value = codec.text.write(value.id, path .. "/id") }, { json_field_name = "style", json_field_value = M.ItemStyle(endpoint).write(value.style, path .. "/style") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.StyleEdit)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "look", id = codec.text.read(fields.id), style = M.ItemStyle(endpoint).read(fields.style) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.MetadataEdit(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.MetadataEdit))
	local function write(value, path)
		--: is(value, board.MetadataEdit)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "belongs" }, { json_field_name = "id", json_field_value = codec.text.write(value.id, path .. "/id") }, { json_field_name = "metadata", json_field_value = M.ItemMetadata(endpoint).write(value.metadata, path .. "/metadata") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.MetadataEdit)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "belongs", id = codec.text.read(fields.id), metadata = M.ItemMetadata(endpoint).read(fields.metadata) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.OrderEdit(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.OrderEdit))
	local function write(value, path)
		--: is(value, board.OrderEdit)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "discriminator", json_field_value = "order" }, { json_field_name = "id", json_field_value = codec.text.write(value.id, path .. "/id") }, { json_field_name = "above_item_id", json_field_value = codec.optional(codec.text).write(value.above_item_id, path .. "/above_item_id") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.OrderEdit)
		local fields = json_validation.expect_fields(value)
		return { discriminator = "order", id = codec.text.read(fields.id), above_item_id = codec.optional(codec.text).read(fields.above_item_id) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Edit(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Edit))
	local function write(value, path)
		--: is(value, board.Edit)
		--: is(path, String)
		--: returns(json.Json)
		if value.discriminator == "add" then return M.Add(endpoint).write(value, path) end
		if value.discriminator == "remove" then return M.Remove(endpoint).write(value, path) end
		if value.discriminator == "place" then return M.RectangleEdit(endpoint).write(value, path) end
		if value.discriminator == "what" then return M.ContentEdit(endpoint).write(value, path) end
		if value.discriminator == "look" then return M.StyleEdit(endpoint).write(value, path) end
		if value.discriminator == "belongs" then return M.MetadataEdit(endpoint).write(value, path) end
		return M.OrderEdit(endpoint).write(value, path)
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Edit)
		local discriminator = json_validation.expect_text(json_validation.expect_fields(value).discriminator)
		if discriminator == "add" then return M.Add(endpoint).read(value) end
		if discriminator == "remove" then return M.Remove(endpoint).read(value) end
		if discriminator == "place" then return M.RectangleEdit(endpoint).read(value) end
		if discriminator == "what" then return M.ContentEdit(endpoint).read(value) end
		if discriminator == "look" then return M.StyleEdit(endpoint).read(value) end
		if discriminator == "belongs" then return M.MetadataEdit(endpoint).read(value) end
		if discriminator == "order" then return M.OrderEdit(endpoint).read(value) end
		return json_validation.reject("Edit")
	end
	local function key_from_value(value)
		--: is(value, board.Edit)
		--: returns(Optional(String))
		if value.discriminator == "add" then return M.Add(endpoint).key_from_value(value) end
		if value.discriminator == "remove" then return M.Remove(endpoint).key_from_value(value) end
		if value.discriminator == "place" then return M.RectangleEdit(endpoint).key_from_value(value) end
		if value.discriminator == "what" then return M.ContentEdit(endpoint).key_from_value(value) end
		if value.discriminator == "look" then return M.StyleEdit(endpoint).key_from_value(value) end
		if value.discriminator == "belongs" then return M.MetadataEdit(endpoint).key_from_value(value) end
		return M.OrderEdit(endpoint).key_from_value(value)
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.BoardPage(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.BoardPage))
	local function write(value, path)
		--: is(value, board.BoardPage)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "board_page_id", json_field_value = codec.text.write(value.board_page_id, path .. "/board_page_id") }, { json_field_name = "board_page_name", json_field_value = codec.content.write(value.board_page_name, path .. "/board_page_name") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.BoardPage)
		local fields = json_validation.expect_fields(value)
		return { board_page_id = codec.text.read(fields.board_page_id), board_page_name = codec.content.read(fields.board_page_name) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.LineAndFillColor(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.LineAndFillColor))
	local function write(value, path)
		--: is(value, board.LineAndFillColor)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "storable_line_color", json_field_value = codec.text.write(value.storable_line_color, path .. "/storable_line_color") }, { json_field_name = "storable_fill_color", json_field_value = codec.text.write(value.storable_fill_color, path .. "/storable_fill_color") }, { json_field_name = "fill_kind", json_field_value = codec.text.write(value.fill_kind, path .. "/fill_kind") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.LineAndFillColor)
		local fields = json_validation.expect_fields(value)
		return { storable_line_color = codec.text.read(fields.storable_line_color), storable_fill_color = codec.text.read(fields.storable_fill_color), fill_kind = codec.text.read(fields.fill_kind) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.LineWidthWithTextSize(_)
	--: is(_, codec.Endpoint)
	--: returns(codec.JsonCodec(board.LineWidthWithTextSize))
	local function write(value, path)
		--: is(value, board.LineWidthWithTextSize)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "storable_line_width", json_field_value = codec.number.write(value.storable_line_width, path .. "/storable_line_width") }, { json_field_name = "storable_text_size", json_field_value = codec.number.write(value.storable_text_size, path .. "/storable_text_size") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.LineWidthWithTextSize)
		local fields = json_validation.expect_fields(value)
		return { storable_line_width = codec.number.read(fields.storable_line_width), storable_text_size = codec.number.read(fields.storable_text_size) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.StorageLimits(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.StorageLimits))
	local function write(value, path)
		--: is(value, board.StorageLimits)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "line_and_fill_colors", json_field_value = codec.list(M.LineAndFillColor(endpoint), endpoint).write(value.line_and_fill_colors, path .. "/line_and_fill_colors") }, { json_field_name = "sticky_note_colors", json_field_value = codec.list(codec.text, endpoint).write(value.sticky_note_colors, path .. "/sticky_note_colors") }, { json_field_name = "highlighter_colors", json_field_value = codec.list(codec.text, endpoint).write(value.highlighter_colors, path .. "/highlighter_colors") }, { json_field_name = "text_sizes_in_shapes", json_field_value = codec.list(M.LineWidthWithTextSize(endpoint), endpoint).write(value.text_sizes_in_shapes, path .. "/text_sizes_in_shapes") }, { json_field_name = "text_sizes_on_lines", json_field_value = codec.list(M.LineWidthWithTextSize(endpoint), endpoint).write(value.text_sizes_on_lines, path .. "/text_sizes_on_lines") }, { json_field_name = "freehand_line_widths", json_field_value = codec.list(codec.number, endpoint).write(value.freehand_line_widths, path .. "/freehand_line_widths") }, { json_field_name = "highlighter_line_widths", json_field_value = codec.list(codec.number, endpoint).write(value.highlighter_line_widths, path .. "/highlighter_line_widths") }, { json_field_name = "can_scale_sizes", json_field_value = codec.boolean.write(value.can_scale_sizes, path .. "/can_scale_sizes") }, { json_field_name = "has_rounded_rectangles", json_field_value = codec.boolean.write(value.has_rounded_rectangles, path .. "/has_rounded_rectangles") }, { json_field_name = "linkable_item_kinds", json_field_value = codec.list(codec.text, endpoint).write(value.linkable_item_kinds, path .. "/linkable_item_kinds") }, { json_field_name = "link_prefixes", json_field_value = codec.list(codec.text, endpoint).write(value.link_prefixes, path .. "/link_prefixes") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.StorageLimits)
		local fields = json_validation.expect_fields(value)
		return { line_and_fill_colors = codec.list(M.LineAndFillColor(endpoint), endpoint).read(fields.line_and_fill_colors), sticky_note_colors = codec.list(codec.text, endpoint).read(fields.sticky_note_colors), highlighter_colors = codec.list(codec.text, endpoint).read(fields.highlighter_colors), text_sizes_in_shapes = codec.list(M.LineWidthWithTextSize(endpoint), endpoint).read(fields.text_sizes_in_shapes), text_sizes_on_lines = codec.list(M.LineWidthWithTextSize(endpoint), endpoint).read(fields.text_sizes_on_lines), freehand_line_widths = codec.list(codec.number, endpoint).read(fields.freehand_line_widths), highlighter_line_widths = codec.list(codec.number, endpoint).read(fields.highlighter_line_widths), can_scale_sizes = codec.boolean.read(fields.can_scale_sizes), has_rounded_rectangles = codec.boolean.read(fields.has_rounded_rectangles), linkable_item_kinds = codec.list(codec.text, endpoint).read(fields.linkable_item_kinds), link_prefixes = codec.list(codec.text, endpoint).read(fields.link_prefixes) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Board(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Board))
	local function write(value, path)
		--: is(value, board.Board)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "items", json_field_value = codec.list(M.Item(endpoint), endpoint).write(value.items, path .. "/items") }, { json_field_name = "supported_features", json_field_value = codec.list(codec.text, endpoint).write(value.supported_features, path .. "/supported_features") }, { json_field_name = "background", json_field_value = codec.optional(codec.text).write(value.background, path .. "/background") }, { json_field_name = "board_pages", json_field_value = codec.optional(codec.list(M.BoardPage(endpoint), endpoint)).write(value.board_pages, path .. "/board_pages") }, { json_field_name = "display_losses", json_field_value = codec.optional(codec.list(codec.data_loss, endpoint)).write(value.display_losses, path .. "/display_losses") }, { json_field_name = "display_differences", json_field_value = codec.optional(codec.list(codec.data_loss, endpoint)).write(value.display_differences, path .. "/display_differences") }, { json_field_name = "shape_text_padding", json_field_value = codec.optional(codec.number).write(value.shape_text_padding, path .. "/shape_text_padding") }, { json_field_name = "storage_limits", json_field_value = codec.optional(M.StorageLimits(endpoint)).write(value.storage_limits, path .. "/storage_limits") }, { json_field_name = "read_only_reason", json_field_value = codec.optional(codec.text).write(value.read_only_reason, path .. "/read_only_reason") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Board)
		local fields = json_validation.expect_fields(value)
		return { items = codec.list(M.Item(endpoint), endpoint).read(fields.items), supported_features = codec.list(codec.text, endpoint).read(fields.supported_features), background = codec.optional(codec.text).read(fields.background), board_pages = codec.optional(codec.list(M.BoardPage(endpoint), endpoint)).read(fields.board_pages), display_losses = codec.optional(codec.list(codec.data_loss, endpoint)).read(fields.display_losses), display_differences = codec.optional(codec.list(codec.data_loss, endpoint)).read(fields.display_differences), shape_text_padding = codec.optional(codec.number).read(fields.shape_text_padding), storage_limits = codec.optional(M.StorageLimits(endpoint)).read(fields.storage_limits), read_only_reason = codec.optional(codec.text).read(fields.read_only_reason) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.Changed(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.Changed))
	local function write(value, path)
		--: is(value, board.Changed)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "board", json_field_value = M.Board(endpoint).write(value.board, path .. "/board") }, { json_field_name = "inverse_edits", json_field_value = codec.list(M.Edit(endpoint), endpoint).write(value.inverse_edits, path .. "/inverse_edits") }, { json_field_name = "unfit", json_field_value = codec.list(M.Edit(endpoint), endpoint).write(value.unfit, path .. "/unfit") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.Changed)
		local fields = json_validation.expect_fields(value)
		return { board = M.Board(endpoint).read(fields.board), inverse_edits = codec.list(M.Edit(endpoint), endpoint).read(fields.inverse_edits), unfit = codec.list(M.Edit(endpoint), endpoint).read(fields.unfit) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

function M.File(endpoint)
	--: is(endpoint, codec.Endpoint)
	--: returns(codec.JsonCodec(board.File))
	local function write(value, path)
		--: is(value, board.File)
		--: is(path, String)
		--: returns(json.Json)
		return codec.create_json_object_without_null_fields({ { json_field_name = "format", json_field_value = codec.text.write(value.format, path .. "/format") }, { json_field_name = "content", json_field_value = codec.content.write(value.content, path .. "/content") }, { json_field_name = "board", json_field_value = M.Board(endpoint).write(value.board, path .. "/board") } })
	end
	local function read(value)
		--: is(value, Optional(json.Json))
		--: returns(board.File)
		local fields = json_validation.expect_fields(value)
		return { format = codec.text.read(fields.format), content = codec.content.read(fields.content), board = M.Board(endpoint).read(fields.board) }
	end
	local function key_from_value()
		--: returns(Optional(String))
		return nil
	end
	return { write = write, read = read, key_from_value = key_from_value, types_hash = TYPES_HASH }
end

return M
