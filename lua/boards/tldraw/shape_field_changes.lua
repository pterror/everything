-- The fields "props" of tldraw's shapes, for an item of a board that is new or has changed. Arrows are attached to other shapes, so
-- boards.tldraw.arrow_changes adds what they have besides.
local boards = require("boards.board")
local json = require("web.json")
local json_places = require("boards.json_places")
local json_schema = require("net.json_schema")
local record_formats = require("boards.tldraw.record_formats")
local rich_text = require("boards.tldraw.rich_text")
local order_keys = require("boards.tldraw.order_keys")
local tldraw_file_reader = require("boards.tldraw.tldraw_file_reader")
local tldraw_styles = require("boards.tldraw.tldraw_styles")

local M = {}

--: local Fields = json_schema.Fields
--: local Item = boards.Item
--: local Point = boards.Point
--: local TldrawShape = tldraw_file_reader.TldrawShape

local abs, max = math.abs, math.max

-- A difference that is smaller comes from rounding.
M.MIN_LENGTH_DIFFERENCE = 1e-5
local STICKY_NOTE_SIZE = 200

local GEO_NAMES = {} --: is(GEO_NAMES, Map(String, String))
for geo_name, shape_kind in pairs(tldraw_file_reader.SHAPE_KINDS) do GEO_NAMES[shape_kind] = geo_name end
local TEXT_ALIGNMENT_NAMES = { left = "start", center = "middle", right = "end" } --: is(TEXT_ALIGNMENT_NAMES, Map(String, String))
local VERTICAL_TEXT_ALIGNMENT_NAMES = { top = "start", bottom = "end" } --: is(VERTICAL_TEXT_ALIGNMENT_NAMES, Map(String, String))

-- prop_changes: Of a shape that is in the file. For one that isn't, or that becomes another type, all that differs from the usual values.
-- changed_box_x, changed_box_y: The top left corner of the item's rectangle in the shape's own coordinates after the change.
-- changed_size_scale: After the change.
--: ShapeFieldChanges = { prop_changes = json_places.ObjectChange, changed_box_x = Number, changed_box_y = Number, changed_size_scale = Number }

-- Returns the type of shape that stores this item, or nil if tldraw has none.
function M.find_tldraw_shape_type(item)
	--: is(item, Item)
	--: returns(Optional(String))
	local content = item.content
	if content.discriminator == "shape" then return content.shape == "sticky_note" and "note" or "geo"
	elseif content.discriminator == "text" then return not content.is_markdown and "text" or nil
	elseif content.discriminator == "stroke" then return not content.is_free and "line" or tldraw_styles.is_highlighter_color(item.style.color) and "highlight" or "draw"
	elseif content.discriminator == "line" then return "arrow"
	elseif content.discriminator == "group" then return "frame"
	elseif content.discriminator == "picture" then return "image"
	elseif content.discriminator == "address" then return "bookmark" end
	return nil
end

-- Returns whether tldraw opens a file with this address in the field "url" or in a link. It refuses files with invalid addresses.
function M.is_storable_address(address)
	--: is(address, String)
	--: returns(Boolean)
	if address:find("[%s%c<>\"\\^`{|}]") then return false end
	return address:find("^https?://[%w\128-\255][%w\128-\255%.%-_]*$") ~= nil or address:find("^https?://[%w\128-\255][%w\128-\255%.%-_]*:?%d?%d?%d?%d?[/?#]") ~= nil
		or address:find("^https?://[%w\128-\255][%w\128-\255%.%-_]*:%d%d?%d?%d?$") ~= nil or address:find("^mailto:[^@]+@[^@]+$") ~= nil
end

-- The board that is written usually comes from an earlier reading of the same text, so unchanged parts are equal but not the same tables.
function M.are_rectangles_equal(a, b)
	--: is(a, boards.RotatedRectangle); is(b, boards.RotatedRectangle)
	--: returns(Boolean)
	return a == b or a.x == b.x and a.y == b.y and a.width == b.width and a.height == b.height and a.turned_radians == b.turned_radians
end
local function are_crops_equal(a, b)
	--: is(a, Optional(boards.Crop)); is(b, Optional(boards.Crop))
	--: returns(Boolean)
	if not a or not b then return a == b end
	return a.x == b.x and a.y == b.y and a.width == b.width and a.height == b.height and a.of_width == b.of_width and a.of_height == b.of_height
end

local function get_relative_points(item)
	--: is(item, Item)
	--: returns(List(Point))
	local content = item.content
	return content.discriminator == "stroke" and content.relative_points or {}
end

-- Returns by what the points were multiplied to become the new ones, or nil if that isn't how they have changed.
local function find_scale_of_points(points_before, points_after, width_before, height_before, width_after, height_after)
	--: is(points_before, List(Point)); is(points_after, List(Point)); is(width_before, Number); is(height_before, Number); is(width_after, Number); is(height_after, Number)
	--: returns(Optional(Number), Number)
	if #points_before ~= #points_after then return nil, 1 end
	local scale_x, scale_y = width_before > 0 and width_after / width_before or 1, height_before > 0 and height_after / height_before or 1
	if scale_x <= 0 or scale_y <= 0 then return nil, 1 end
	for i, point in ipairs(points_before) do
		local other = points_after[i]
		if not other or abs(point.x * scale_x - other.x) > 0.001 or abs(point.y * scale_y - other.y) > 0.001 then return nil, 1 end
	end
	return scale_x, scale_y
end

-- shape_before: nil for a new shape. tldraw_shape_type: after the change. props_before: of shape_before, as the file has them.
-- image_asset_id: of the image of a picture. nil: it stays the one that the shape has.
-- Lengths of a frame, and other things that an item has but the type of shape hasn't, are left out.
function M.create_shape_field_changes(versions, tldraw_shape_type, item, shape_before, props_before, image_asset_id)
	--: is(versions, Map(String, Number)); is(tldraw_shape_type, String); is(item, Item); is(shape_before, Optional(TldrawShape)); is(props_before, Fields); is(image_asset_id, Optional(String))
	--: returns(ShapeFieldChanges)
	local props, removed_prop_names = {}, {} --: is(props, Fields); is(removed_prop_names, Set(String))
	local content, style, rectangle = item.content, item.style, item.rectangle
	-- nil: everything is new.
	local item_before = shape_before and shape_before.tldraw_shape_type == tldraw_shape_type and shape_before.board_item or nil
	local style_before, rectangle_before = item_before and item_before.style, item_before and item_before.rectangle
	local is_color_changed = not style_before or style_before.color ~= style.color
	local scale_before = item_before and shape_before and shape_before.tldraw_size_scale or 1
	local box_x, box_y, size_scale = item_before and shape_before and shape_before.box_x or 0, item_before and shape_before and shape_before.box_y or 0, scale_before
	local can_scale = record_formats.can_shape_have_scale(versions, tldraw_shape_type)
	local is_size_changed = not rectangle_before or abs(rectangle_before.width - rectangle.width) > M.MIN_LENGTH_DIFFERENCE or abs(rectangle_before.height - rectangle.height) > M.MIN_LENGTH_DIFFERENCE

	local function set_prop(name, value)
		--: is(name, String); is(value, json.Json)
		--: returns()
		if record_formats.has_shape_field(versions, tldraw_shape_type, name) then props[name] = value end
	end
	local function set_size_name(size, scale)
		--: is(size, tldraw_styles.TldrawSize); is(scale, Number)
		--: returns()
		set_prop("size", size.tldraw_size_name)
		if scale ~= scale_before then set_prop("scale", scale) end
		size_scale = scale
	end
	-- Where the size says how wide lines are.
	local function set_line_style(get_line_width)
		--: is(get_line_width, Function({ tldraw_styles.TldrawSize }, { Number }))
		--: returns()
		local line_width = style.line_width or get_line_width(tldraw_styles.find_tldraw_size("m"))
		local is_width_changed = not style_before or style_before.line_width ~= style.line_width
		if is_width_changed and line_width > 0 then set_size_name(tldraw_styles.find_size_and_scale(get_line_width, line_width, scale_before, can_scale)) end
		if not style_before or style_before.dash ~= style.dash or is_width_changed and (line_width <= 0) ~= ((style_before.line_width or 0) <= 0) then set_prop("dash", line_width <= 0 and "none" or style.dash or "solid") end
	end
	local function set_line_color()
		--: returns()
		if is_color_changed then set_prop("color", tldraw_styles.find_nearest_line_color_name(style.color)) end
	end
	local function set_fill()
		--: returns()
		if style_before and not is_color_changed and style_before.fill == style.fill then return end
		local color = tldraw_styles.find_tldraw_color(json_schema.text_from_json(props.color) or json_schema.text_from_json(props_before.color))
		set_prop("fill", tldraw_styles.find_nearest_fill_style_name(style.fill, color, item_before and json_schema.text_from_json(props_before.fill) or nil))
	end
	-- default_text_color: what a text without a color of its own has on the board.
	local function set_text_color(default_text_color)
		--: is(default_text_color, Optional(String))
		--: returns()
		if style_before and style_before.label_text_color == style.label_text_color then return end
		local is_note_text_color = tldraw_shape_type == "note" and (style.label_text_color or default_text_color) == tldraw_styles.STICKY_NOTE_TEXT_COLOR
		set_prop("labelColor", is_note_text_color and "black" or tldraw_styles.find_nearest_line_color_name(style.label_text_color or default_text_color))
	end
	local function set_text(text, text_before, link, link_before)
		--: is(text, String); is(text_before, String); is(link, Optional(String)); is(link_before, Optional(String))
		--: returns()
		if item_before and text == text_before and link == link_before then return end
		local text_json = props_before.richText
		if item_before and text_json ~= nil then
			if text ~= text_before then text_json = rich_text.replace_plain_text(text_json, text) end
			if link ~= link_before or link and text ~= text_before then text_json = rich_text.replace_text_link(text_json, link) end
			props.richText = text_json
		elseif item_before and props_before.text ~= nil then props.text = text
		else
			local name, value = record_formats.create_text_field(versions, tldraw_shape_type, text, link)
			props[name] = value
		end
	end
	local function set_text_alignment()
		--: returns()
		if not style_before or style_before.align ~= style.align then set_prop("align", TEXT_ALIGNMENT_NAMES[style.align or "center"] or "middle") end
		if not style_before or style_before.vertical_text_align ~= style.vertical_text_align then set_prop("verticalAlign", VERTICAL_TEXT_ALIGNMENT_NAMES[style.vertical_text_align or ""] or "middle") end
	end
	local function set_link_field()
		--: returns()
		local link = item.metadata.link
		if item_before and item_before.metadata.link == link then return end
		set_prop("url", link and M.is_storable_address(link) and link or "")
	end
	local function set_width_and_height()
		--: returns()
		if not is_size_changed then return end
		if record_formats.has_shape_field(versions, tldraw_shape_type, "w") or props_before.w ~= nil and props_before.h ~= nil then props.w, props.h = max(rectangle.width, 1), max(rectangle.height, 1) end
	end

	if tldraw_shape_type == "geo" and content.discriminator == "shape" then
		local content_before = item_before and item_before.content.discriminator == "shape" and item_before.content or nil
		if not content_before or content_before.shape ~= content.shape then set_prop("geo", GEO_NAMES[content.shape] or "rectangle") end
		if not content_before or content_before.outline_mirroring ~= content.outline_mirroring then
			set_prop("flipX", content.outline_mirroring == "horizontal" or content.outline_mirroring == "both")
			set_prop("flipY", content.outline_mirroring == "vertical" or content.outline_mirroring == "both")
		end
		set_width_and_height()
		if is_size_changed then set_prop("growY", 0) end
		set_line_color()
		set_fill()
		set_text_color(style.color)
		set_line_style(function(size) return size.tldraw_line_width end)
		set_text(content.text or "", content_before and content_before.text or "", nil, nil)
		set_text_alignment()
		set_link_field()
	elseif tldraw_shape_type == "note" and content.discriminator == "shape" then
		local content_before = item_before and item_before.content.discriminator == "shape" and item_before.content or nil
		if is_color_changed or style_before and style_before.fill ~= style.fill then set_prop("color", tldraw_styles.find_nearest_sticky_note_color_name(style.fill or style.color)) end
		set_text_color(tldraw_styles.STICKY_NOTE_TEXT_COLOR)
		local scale = can_scale and is_size_changed and rectangle.width / STICKY_NOTE_SIZE or scale_before
		if is_size_changed then
			if scale ~= scale_before then set_prop("scale", scale) end
			local grown_by = max(0, rectangle.height / scale - STICKY_NOTE_SIZE)
			set_prop("growY", grown_by > M.MIN_LENGTH_DIFFERENCE and grown_by or 0)
			size_scale = scale
		end
		local text_size, text_size_before = style.text_size or 22 * scale, style_before and style_before.text_size
		if not text_size_before or abs(text_size / scale - text_size_before / scale_before) > 0.01 then
			local size = tldraw_styles.find_size_and_scale(function(size) return size.text_size_in_shape end, text_size, scale, false)
			set_prop("size", size.tldraw_size_name)
			if item_before then set_prop("fontSizeAdjustment", record_formats.get_shape_version(versions, "note") >= 12 and 1 or 0) end
		end
		set_text(content.text or "", content_before and content_before.text or "", nil, nil)
		set_text_alignment()
		set_link_field()
	elseif tldraw_shape_type == "text" and content.discriminator == "text" then
		local content_before = item_before and item_before.content.discriminator == "text" and item_before.content or nil
		set_line_color()
		if not style_before or style_before.text_size ~= style.text_size then set_size_name(tldraw_styles.find_size_and_scale(function(size) return size.tldraw_text_size end, style.text_size or 24, scale_before, can_scale)) end
		if not content_before or content_before.is_wrapped ~= content.is_wrapped then set_prop("autoSize", not content.is_wrapped) end
		local width = max(rectangle.width, 1) / size_scale
		if is_size_changed or content.is_wrapped and (size_scale ~= scale_before or props.autoSize ~= nil) then set_prop("w", width) end
		if not style_before or style_before.align ~= style.align then
			local name = TEXT_ALIGNMENT_NAMES[style.align or "left"] or "start"
			set_prop("textAlign", name)
			set_prop("align", name)
		end
		local link = item.metadata.link
		set_text(content.text, content_before and content_before.text or "", link and M.is_storable_address(link) and link or nil, item_before and item_before.metadata.link)
	elseif (tldraw_shape_type == "draw" or tldraw_shape_type == "highlight") and content.discriminator == "stroke" then
		local points, points_before = content.relative_points, item_before and get_relative_points(item_before) or {}
		local scale_x, scale_y = nil, 1 --: is(scale_x, Optional(Number)); is(scale_y, Number)
		if item_before and rectangle_before then scale_x, scale_y = find_scale_of_points(points_before, points, rectangle_before.width, rectangle_before.height, rectangle.width, rectangle.height) end
		local is_scaled = scale_x ~= nil and (abs(scale_x - 1) > 1e-9 or abs(scale_y - 1) > 1e-9)
		if scale_x and not is_scaled then -- The points stay.
		elseif scale_x and record_formats.has_shape_field(versions, tldraw_shape_type, "scaleX") then
			set_prop("scaleX", (json_schema.number_from_json(props_before.scaleX) or 1) * scale_x)
			set_prop("scaleY", (json_schema.number_from_json(props_before.scaleY) or 1) * scale_y)
			box_x, box_y = box_x * scale_x, box_y * scale_y
		else
			props.segments, box_x, box_y = record_formats.create_stroke_segments(versions, tldraw_shape_type, points), 0, 0
			set_prop("scaleX", 1)
			set_prop("scaleY", 1)
		end
		if tldraw_shape_type == "highlight" then
			if is_color_changed then set_prop("color", tldraw_styles.find_nearest_highlighter_color_name(style.color)) end
			set_line_style(tldraw_styles.get_highlighter_line_width)
		else
			set_line_color()
			set_fill()
			if style.fill and (not style_before or not style_before.fill) then set_prop("isClosed", true) end
			set_line_style(tldraw_styles.get_freehand_line_width)
		end
	elseif tldraw_shape_type == "line" and content.discriminator == "stroke" then
		local points, points_before = content.relative_points, item_before and get_relative_points(item_before) or {}
		local are_points_changed = #points ~= #points_before
		for i, point in ipairs(points) do
			local other = points_before[i]
			if not other or abs(other.x - point.x) > M.MIN_LENGTH_DIFFERENCE or abs(other.y - point.y) > M.MIN_LENGTH_DIFFERENCE then are_points_changed = true end
		end
		if are_points_changed then
			local keys, keyed_points = {}, item_before and json_schema.fields_from_json(props_before.points) or nil --: is(keys, List(String))
			for key in pairs(keyed_points or {}) do keys[#keys + 1] = key end
			table.sort(keys)
			if #keys ~= #points then keys = order_keys.create_order_keys_between(nil, nil, #points) or {} end
			local name, value = record_formats.create_line_points_field(versions, points, keys)
			props[name], box_x, box_y = value, 0, 0
		end
		set_line_color()
		set_line_style(function(size) return size.tldraw_line_width end)
		if not style_before or style_before.is_rounded ~= style.is_rounded then set_prop("spline", style.is_rounded and "cubic" or "line") end
	elseif tldraw_shape_type == "arrow" and content.discriminator == "line" then
		local content_before = item_before and item_before.content.discriminator == "line" and item_before.content or nil
		set_line_color()
		set_text_color(style.color)
		set_line_style(function(size) return size.tldraw_line_width end)
		set_text(content.text or "", content_before and content_before.text or "", nil, nil)
		if not content_before or content_before.source_end.has_arrow ~= content.source_end.has_arrow then set_prop("arrowheadStart", content.source_end.has_arrow and "arrow" or "none") end
		if not content_before or content_before.target_end.has_arrow ~= content.target_end.has_arrow then set_prop("arrowheadEnd", content.target_end.has_arrow and "arrow" or "none") end
	elseif tldraw_shape_type == "image" and content.discriminator == "picture" then
		local content_before = item_before and item_before.content.discriminator == "picture" and item_before.content or nil
		set_width_and_height()
		if image_asset_id then set_prop("assetId", image_asset_id) end
		if not content_before or content_before.is_mirrored_across ~= content.is_mirrored_across then set_prop("flipX", content.is_mirrored_across) end
		if not content_before or content_before.is_mirrored_down ~= content.is_mirrored_down then set_prop("flipY", content.is_mirrored_down) end
		local crop = content.crop
		if (not content_before or not are_crops_equal(content_before.crop, crop)) and (crop or content_before) then
			local crop_fields = {} --: is(crop_fields, Fields)
			for name, value in pairs(json_schema.fields_from_json(props_before.crop) or {}) do crop_fields[name] = value end
			if crop and crop.of_width > 0 and crop.of_height > 0 then
				crop_fields.topLeft = record_formats.json_from_fields({ x = crop.x / crop.of_width, y = crop.y / crop.of_height })
				crop_fields.bottomRight = record_formats.json_from_fields({ x = (crop.x + crop.width) / crop.of_width, y = (crop.y + crop.height) / crop.of_height })
				set_prop("crop", record_formats.json_from_fields(crop_fields))
			else set_prop("crop", record_formats.JSON_NULL) end
		end
		set_link_field()
	elseif tldraw_shape_type == "frame" and content.discriminator == "group" then
		local content_before = item_before and item_before.content.discriminator == "group" and item_before.content or nil
		set_width_and_height()
		if not content_before or content_before.text ~= content.text then set_prop("name", content.text) end
		if is_color_changed then set_prop("color", style.color and tldraw_styles.find_nearest_line_color_name(style.color) or "black") end
	elseif content.discriminator == "address" then
		local content_before = item_before and item_before.content.discriminator == "address" and item_before.content or nil
		set_width_and_height()
		if not content_before or content_before.address ~= content.address then props.url = content.address end
	else set_width_and_height() end
	return { prop_changes = { replaced_fields = props, removed_field_names = removed_prop_names }, changed_box_x = box_x, changed_box_y = box_y, changed_size_scale = size_scale }
end

return M
