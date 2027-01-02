-- Converts the files of tldraw 1 (2021 to 2023) to the current format, as tldraw itself does when it opens them. They have another
-- structure: a document with pages, each with shapes whose places are all relative to the page and that are rotated around their centers.
-- They have fewer colors and sizes, which get other names here.
local dependent_edits = require("boards.dependent_edits")
local boards = require("boards.board")
local json = require("web.json")
local json_schema = require("net.json_schema")
local order_keys = require("boards.tldraw.order_keys")
local record_formats = require("boards.tldraw.record_formats")
local text_size_estimates = require("boards.tldraw.text_size_estimates")
local tldraw_styles = require("boards.tldraw.tldraw_styles")

local M = {}

--: local Json = json.Json
--: local Fields = json_schema.Fields
--: local Point = boards.Point

local cos, huge, max, min, sin = math.cos, math.huge, math.max, math.min, math.sin

local COLOR_NAMES = {
	white = "black", black = "black", lightgray = "grey", gray = "grey", green = "light-green", cyan = "green", blue = "light-blue", indigo = "blue", orange = "orange", yellow = "yellow", red = "red", violet = "light-violet",
} --: is(COLOR_NAMES, Map(String, String))
local FONT_NAMES = { mono = "mono", sans = "sans", script = "draw", serif = "serif" } --: is(FONT_NAMES, Map(String, String))
local SIZE_NAMES, TEXT_SIZE_NAMES = { small = "m", medium = "l", large = "xl" }, { small = "s", medium = "l", large = "xl" } --: is(SIZE_NAMES, Map(String, String)); is(TEXT_SIZE_NAMES, Map(String, String))
local DASH_NAMES = { draw = "draw", solid = "solid", dashed = "dashed", dotted = "dotted" } --: is(DASH_NAMES, Map(String, String))
local TEXT_ALIGNMENT_NAMES = { start = "start", middle = "middle", ["end"] = "end", justify = "start" } --: is(TEXT_ALIGNMENT_NAMES, Map(String, String))
local GEO_SIZE_FIELDS = { rectangle = "size", triangle = "size", ellipse = "radius" } --: is(GEO_SIZE_FIELDS, Map(String, String))
local STICKY_NOTE_SIZE = 200

-- A shape of a page. x, y: where the origin of its own coordinates is on the page. box: in its own coordinates, without its rotation.
--: OldShape = { new_shape_id = String, old_id = String, old_fields = Fields, old_type = String, old_parent_id = String, old_child_index = Number, new_type = String, props = Fields, page_origin_x = Number, page_origin_y = Number, page_rotation_radians = Number, unrotated_box = boards.RotatedRectangle }

local function get_number(value)
	--: is(value, Optional(Json))
	--: returns(Number)
	local number = json_schema.number_from_json(value)
	return number and number > -huge and number < huge and number or 0
end
local function get_length(value)
	--: is(value, Optional(Json))
	--: returns(Number)
	local number = get_number(value)
	return number > 0 and number or 1
end
local function get_lower_case_text(fields, name)
	--: is(fields, Fields); is(name, String)
	--: returns(String)
	return (json_schema.text_from_json(fields[name]) or ""):lower()
end
local function get_fields(fields, name)
	--: is(fields, Fields); is(name, String)
	--: returns(Fields)
	return json_schema.fields_from_json(fields[name]) or {}
end
-- Returns a point that the file has as a list of two numbers.
local function get_point(value)
	--: is(value, Optional(Json))
	--: returns(Point)
	local numbers = json_schema.items_from_json(value) or {}
	return { x = get_number(numbers[1]), y = get_number(numbers[2]) }
end

local function rotate(x, y, center_x, center_y, angle)
	--: is(x, Number); is(y, Number); is(center_x, Number); is(center_y, Number); is(angle, Number)
	--: returns(Number, Number)
	local dx, dy, c, s = x - center_x, y - center_y, cos(angle), sin(angle)
	return center_x + dx * c - dy * s, center_y + dx * s + dy * c
end

-- Returns whether a file is one of tldraw 1. root_fields: of its outermost object.
function M.is_version_1_file(root_fields)
	--: is(root_fields, Fields)
	--: returns(Boolean)
	return root_fields.tldrawFileFormatVersion == nil and json_schema.fields_from_json(get_fields(root_fields, "document").pages) ~= nil
end

-- Returns the props of the new shape, and its box. nil: it can't be shown.
local function convert_shape(old_type, fields, asset_ids)
	--: is(old_type, String); is(fields, Fields); is(asset_ids, Map(String, String))
	--: returns(Optional(String), Fields, boards.RotatedRectangle)
	local versions, style = record_formats.KNOWN_VERSIONS, get_fields(fields, "style")
	local old_color = get_lower_case_text(style, "color")
	local color, size, dash = COLOR_NAMES[old_color] or "black", SIZE_NAMES[get_lower_case_text(style, "size")] or "l", DASH_NAMES[get_lower_case_text(style, "dash")] or "draw"
	local font, alignment = FONT_NAMES[get_lower_case_text(style, "font")] or "draw", TEXT_ALIGNMENT_NAMES[get_lower_case_text(style, "textAlign")] or "middle"
	local fill = style.isFilled ~= true and "none" or (old_color == "black" or old_color == "white") and "semi" or "solid"
	local size_numbers = json_schema.items_from_json(fields[GEO_SIZE_FIELDS[old_type] or "size"]) or {}
	local width, height = get_length(size_numbers[1]), get_length(size_numbers[2])
	-- Before version 15.3, the text in a shape was called "text".
	local label = json_schema.text_from_json(fields.label) or json_schema.text_from_json(fields.text) or ""
	local function set_text(props, tldraw_shape_type, text)
		--: is(props, Fields); is(tldraw_shape_type, String); is(text, String)
		--: returns()
		local name, value = record_formats.create_text_field(versions, tldraw_shape_type, text, nil)
		props[name] = value
	end
	local function create_box(box_width, box_height)
		--: is(box_width, Number); is(box_height, Number)
		--: returns(boards.RotatedRectangle)
		return { x = 0, y = 0, width = box_width, height = box_height, turned_radians = 0 }
	end
	local props = { color = color, size = size } --: is(props, Fields)
	if GEO_SIZE_FIELDS[old_type] then
		if old_type == "ellipse" then width, height = width * 2, height * 2 end
		props.geo, props.w, props.h, props.fill, props.dash, props.labelColor, props.font = old_type, width, height, fill, dash, color, font
		set_text(props, "geo", label)
		return "geo", props, create_box(width, height)
	elseif old_type == "sticky" then
		props.font, props.align = font, alignment
		set_text(props, "note", label)
		return "note", props, create_box(STICKY_NOTE_SIZE, STICKY_NOTE_SIZE)
	elseif old_type == "text" then
		local scale = get_length(style.scale or 1)
		props.size, props.font, props.textAlign, props.scale = TEXT_SIZE_NAMES[get_lower_case_text(style, "size")] or "m", font, alignment, scale
		set_text(props, "text", label)
		return "text", props, create_box(text_size_estimates.estimate_text_size(label, tldraw_styles.find_tldraw_size(json_schema.text_from_json(props.size)).tldraw_text_size * scale, tldraw_styles.TEXT_LINE_HEIGHT_FACTOR, nil))
	elseif old_type == "draw" then
		local points = {} --: is(points, List(Point))
		for i, point in ipairs(json_schema.items_from_json(fields.points) or {}) do points[i] = get_point(point) end
		if #points == 0 then return nil, props, create_box(0, 0) end
		props.fill, props.dash, props.segments = fill, dash, record_formats.create_stroke_segments(versions, "draw", points)
		local box = dependent_edits.boxed(points)
		return "draw", props, box
	elseif old_type == "arrow" then
		local handles, decorations = get_fields(fields, "handles"), get_fields(fields, "decorations")
		local first, last = get_point(get_fields(handles, "start").point), get_point(get_fields(handles, "end").point)
		props.dash, props.labelColor, props.font = dash, color, font
		props.start, props["end"] = record_formats.create_free_arrow_end(versions, first.x, first.y), record_formats.create_free_arrow_end(versions, last.x, last.y)
		props.bend = -get_number(fields.bend) * math.sqrt((last.x - first.x) ^ 2 + (last.y - first.y) ^ 2) / 2
		props.arrowheadStart, props.arrowheadEnd = get_lower_case_text(decorations, "start") == "arrow" and "arrow" or "none", get_lower_case_text(decorations, "end") == "arrow" and "arrow" or "none"
		set_text(props, "arrow", label)
		local box = dependent_edits.boxed({ first, last })
		return "arrow", props, box
	elseif old_type == "image" or old_type == "video" then
		local asset_id = asset_ids[json_schema.text_from_json(fields.assetId) or ""]
		local image_props = { w = width, h = height, assetId = asset_id or record_formats.JSON_NULL } --: is(image_props, Fields)
		if old_type == "video" then image_props.time, image_props.playing, image_props.autoplay, image_props.url, image_props.altText = 0, false, false, "", "" end
		return old_type, image_props, create_box(width, height)
	end
	return nil, props, create_box(0, 0)
end

-- Returns the same board as a text in the current format. Every shape keeps its id, so that two conversions of the same file are equal.
-- root_fields: of the outermost object of the file. pause: called often meanwhile.
function M.convert_version_1_file(root_fields, pause)
	--: is(root_fields, Fields); is(pause, Function({}, {}))
	--: returns(String)
	local versions, document = record_formats.KNOWN_VERSIONS, get_fields(root_fields, "document")
	local records = {} --: is(records, List(Json))
	local asset_ids = {} --: is(asset_ids, Map(String, String))
	for old_asset_id, asset in pairs(get_fields(document, "assets")) do
		local asset_fields = json_schema.fields_from_json(asset)
		local address = asset_fields and json_schema.text_from_json(asset_fields.src)
		if not asset_fields or not address then continue end
		local asset_id, size, is_video = "asset:" .. old_asset_id, json_schema.items_from_json(asset_fields.size) or {}, asset_fields.type == "video"
		-- tldraw refuses files with assets that have other kinds of addresses.
		if not address:find("^data:") and not address:find("^https?://[%w\128-\255][^%s]*$") then continue end
		local record = record_formats.create_image_asset_record(versions, asset_id, address, get_length(size[1]), get_length(size[2]))
		if is_video then record.type = "video" end
		asset_ids[old_asset_id], records[#records + 1] = asset_id, record_formats.json_from_fields(record)
	end

	local old_pages, is_used_shape_id = {}, {} --: is(old_pages, List({ old_page_id = String, old_page_position = Number, page_fields = Fields })); is(is_used_shape_id, Set(String))
	for old_page_id, page in pairs(get_fields(document, "pages")) do
		local page_fields = json_schema.fields_from_json(page)
		if page_fields then old_pages[#old_pages + 1] = { old_page_id = old_page_id, old_page_position = json_schema.number_from_json(page_fields.childIndex) or 1, page_fields = page_fields } end
	end
	table.sort(old_pages, function(a, b) if a.old_page_position ~= b.old_page_position then return a.old_page_position < b.old_page_position end return a.old_page_id < b.old_page_id end)
	local page_keys = order_keys.create_order_keys_between(nil, nil, #old_pages) or {}
	for page_number, old_page in ipairs(old_pages) do
		local page_id, page_fields = "page:" .. old_page.old_page_id, old_page.page_fields
		records[#records + 1] = record_formats.json_from_fields(record_formats.create_page_record(versions, page_id, json_schema.text_from_json(page_fields.name) or "Page " .. page_number, page_keys[page_number] or "a1"))
		local shapes, shapes_by_old_id, group_fields_by_old_id = {}, {}, {} --: is(shapes, List(OldShape)); is(shapes_by_old_id, Map(String, OldShape)); is(group_fields_by_old_id, Map(String, Fields))
		for old_id, old_shape in pairs(get_fields(page_fields, "shapes")) do
			pause()
			local fields = json_schema.fields_from_json(old_shape)
			local old_type = fields and get_lower_case_text(fields, "type") or ""
			if not fields then continue end
			if old_type == "group" then group_fields_by_old_id[old_id] = fields continue end
			local new_type, props, box = convert_shape(old_type, fields, asset_ids)
			if not new_type then continue end
			local position = get_point(fields.point)
			local shape_id = "shape:" .. old_id
			if is_used_shape_id[shape_id] then shape_id = shape_id .. "_" .. old_page.old_page_id end
			is_used_shape_id[shape_id] = true
			local rotation = get_number(fields.rotation)
			local center_x, center_y = position.x + box.x + box.width / 2, position.y + box.y + box.height / 2
			local x, y = rotate(position.x, position.y, center_x, center_y, rotation)
			local shape = { new_shape_id = shape_id, old_id = old_id, old_fields = fields, old_type = old_type, old_parent_id = json_schema.text_from_json(fields.parentId) or "", old_child_index = get_number(fields.childIndex), new_type = new_type, props = props, page_origin_x = x, page_origin_y = y, page_rotation_radians = rotation, unrotated_box = box } --: is(shape, OldShape)
			shapes[#shapes + 1], shapes_by_old_id[old_id] = shape, shape
		end
		table.sort(shapes, function(a, b) if a.old_child_index ~= b.old_child_index then return a.old_child_index < b.old_child_index end return a.old_id < b.old_id end)
		local function find_page_bounds(shape)
			--: is(shape, OldShape)
			--: returns(Number, Number, Number, Number)
			local left, top, right, bottom, box = huge, huge, -huge, -huge, shape.unrotated_box
			for corner = 0, 3 do
				local x, y = rotate(shape.page_origin_x + box.x + corner % 2 * box.width, shape.page_origin_y + box.y + math.floor(corner / 2) * box.height, shape.page_origin_x, shape.page_origin_y, shape.page_rotation_radians)
				left, top, right, bottom = min(left, x), min(top, y), max(right, x), max(bottom, y)
			end
			return left, top, right, bottom
		end

		-- frontmost_shape_position: of its frontmost shape among all shapes of the page. A group with a single shape isn't one.
		--: OldGroup = { group_id = String, group_left = Number, group_top = Number, group_right = Number, group_bottom = Number, frontmost_shape_position = Number, shape_count = Number, group_rotation = Number }
		local groups_by_old_id = {} --: is(groups_by_old_id, Map(String, OldGroup))
		for position, shape in ipairs(shapes) do
			local group_fields = group_fields_by_old_id[shape.old_parent_id]
			if not group_fields then continue end
			local left, top, right, bottom = find_page_bounds(shape)
			local group = groups_by_old_id[shape.old_parent_id]
			groups_by_old_id[shape.old_parent_id] = {
				group_id = "shape:" .. shape.old_parent_id .. (is_used_shape_id["shape:" .. shape.old_parent_id] and "_" .. old_page.old_page_id or ""), group_left = min(group and group.group_left or left, left), group_top = min(group and group.group_top or top, top),
			group_right = max(group and group.group_right or right, right), group_bottom = max(group and group.group_bottom or bottom, bottom), frontmost_shape_position = position, shape_count = (group and group.shape_count or 0) + 1, group_rotation = get_number(group_fields.rotation),
			}
		end
		local keys = order_keys.create_order_keys_between(nil, nil, #shapes) or {}
		for position, shape in ipairs(shapes) do
			pause()
			local group, parent_id, x, y = groups_by_old_id[shape.old_parent_id], page_id, shape.page_origin_x, shape.page_origin_y
			if group and group.shape_count > 1 then
				parent_id, x, y = group.group_id, x - group.group_left, y - group.group_top
				if group.frontmost_shape_position == position then
					is_used_shape_id[group.group_id] = true
					local group_x, group_y = rotate(group.group_left, group.group_top, (group.group_left + group.group_right) / 2, (group.group_top + group.group_bottom) / 2, group.group_rotation)
					local group_record = record_formats.create_shape_fields(versions, "group", {}, 1, false)
					group_record.id, group_record.typeName, group_record.type, group_record.parentId, group_record.index = group.group_id, "shape", "group", page_id, keys[position] or "a1"
					group_record.x, group_record.y, group_record.rotation = group_x, group_y, group.group_rotation
					records[#records + 1] = record_formats.json_from_fields(group_record)
				end
			end
			local record = record_formats.create_shape_fields(versions, shape.new_type, shape.props, 1, shape.old_fields.isLocked == true)
			record.id, record.typeName, record.type, record.parentId, record.index, record.x, record.y, record.rotation = shape.new_shape_id, "shape", shape.new_type, parent_id, keys[position] or "a1", x, y, shape.page_rotation_radians
			records[#records + 1] = record_formats.json_from_fields(record)
		end

		local old_bindings = get_fields(page_fields, "bindings")
		for _, shape in ipairs(shapes) do
			if shape.old_type ~= "arrow" then continue end
			for _, terminal_name in ipairs({ "start", "end" }) do
				local binding_id = json_schema.text_from_json(get_fields(get_fields(shape.old_fields, "handles"), terminal_name).bindingId)
				local old_binding = binding_id and json_schema.fields_from_json(old_bindings[binding_id])
				if not old_binding then continue end
				-- In the oldest files, these are in "meta".
				local meta = get_fields(old_binding, "meta")
				local target = shapes_by_old_id[json_schema.text_from_json(old_binding.toId) or ""]
				if not target or target.old_type == "arrow" then continue end
				local point, left, top, right, bottom = get_point(old_binding.point or meta.point), find_page_bounds(target)
				local box = target.unrotated_box
				local function find_page_coordinate(low, high, fraction)
					--: is(low, Number); is(high, Number); is(fraction, Number)
					--: returns(Number)
					return low + (high - low) * max(0.2, min(0.8, (fraction + 0.5) / 2))
				end
				local x, y = rotate(find_page_coordinate(left, right, point.x), find_page_coordinate(top, bottom, point.y), target.page_origin_x, target.page_origin_y, -target.page_rotation_radians)
				local anchor_x, anchor_y = box.width > 0 and (x - target.page_origin_x - box.x) / box.width or 0.5, box.height > 0 and (y - target.page_origin_y - box.y) / box.height or 0.5
				local record = record_formats.create_binding_record(versions, "binding:" .. shape.old_id .. "_" .. terminal_name .. "_" .. old_page.old_page_id, shape.new_shape_id, target.new_shape_id, terminal_name, anchor_x, anchor_y, true, json_schema.number_from_json(old_binding.distance or meta.distance) == 0)
				records[#records + 1] = record_formats.json_from_fields(record)
			end
		end
	end
	return record_formats.create_current_file_content(json_schema.text_from_json(root_fields.name) or "", records)
end

return M
