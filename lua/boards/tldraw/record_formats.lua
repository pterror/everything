-- The fields of tldraw's records in every version of its format. A file says for each type of record which version it has (its schema), and
-- tldraw brings older records up to date when it opens them: it adds what was added since, and refuses the whole file if a record then has
-- a field too many or too few. So new records have to be written in the version of the file.
local json = require("web.json")
--: local json_schema = require("net.json_schema")
local rich_text = require("boards.tldraw.rich_text")
local encoded_points = require("boards.tldraw.encoded_points")
local boards = require("boards.board")

local M = {}

--: local Json = json.Json
--: local Point = boards.Point
--: local Fields = json_schema.Fields

-- The newest version of each sequence of changes that this program knows: those of tldraw 5.7.
M.KNOWN_VERSIONS = {
	["com.tldraw.store"] = 5, ["com.tldraw.asset"] = 1, ["com.tldraw.camera"] = 1, ["com.tldraw.document"] = 2, ["com.tldraw.instance"] = 26, ["com.tldraw.instance_page_state"] = 5, ["com.tldraw.page"] = 1,
	["com.tldraw.instance_presence"] = 6, ["com.tldraw.pointer"] = 1, ["com.tldraw.shape"] = 4, ["com.tldraw.user"] = 1, ["com.tldraw.asset.image"] = 6, ["com.tldraw.asset.video"] = 5, ["com.tldraw.asset.bookmark"] = 2,
	["com.tldraw.shape.arrow"] = 8, ["com.tldraw.shape.bookmark"] = 4, ["com.tldraw.shape.draw"] = 5, ["com.tldraw.shape.embed"] = 4, ["com.tldraw.shape.frame"] = 1, ["com.tldraw.shape.geo"] = 14,
	["com.tldraw.shape.group"] = 0, ["com.tldraw.shape.highlight"] = 4, ["com.tldraw.shape.image"] = 7, ["com.tldraw.shape.line"] = 5, ["com.tldraw.shape.note"] = 15, ["com.tldraw.shape.text"] = 4,
	["com.tldraw.shape.video"] = 6, ["com.tldraw.binding.arrow"] = 1,
} --: is(M.KNOWN_VERSIONS, Map(String, Number))

-- From this version of a shape type on, its text is formatted (boards.tldraw.rich_text).
local FIRST_RICH_TEXT_VERSIONS = { geo = 10, note = 9, text = 3, arrow = 7 } --: is(FIRST_RICH_TEXT_VERSIONS, Map(String, Number))
-- The same for the scale of a shape. Texts have always had it.
local FIRST_SCALE_VERSIONS = { geo = 9, note = 7, text = 0, arrow = 5, draw = 2, highlight = 1, line = 5 } --: is(FIRST_SCALE_VERSIONS, Map(String, Number))
-- From these versions on, strokes have encoded points, and arrows are attached to shapes by records of their own.
local FIRST_ENCODED_POINTS_VERSIONS = { draw = 3, highlight = 2 } --: is(FIRST_ENCODED_POINTS_VERSIONS, Map(String, Number))
local FIRST_BINDING_RECORD_VERSION = 4

-- versions: Of each sequence, as the file's schema has it. tldraw takes records of a sequence that the schema doesn't have for the oldest
-- version, and only arrows for the newest.
function M.get_format_version(versions, sequence_name)
	--: is(versions, Map(String, Number)); is(sequence_name, String)
	--: returns(Number)
	local version = versions[sequence_name]
	if version then return version end
	return (sequence_name == "com.tldraw.shape.arrow" or sequence_name == "com.tldraw.store") and M.KNOWN_VERSIONS[sequence_name] or 0
end
function M.get_shape_version(versions, tldraw_shape_type)
	--: is(versions, Map(String, Number)); is(tldraw_shape_type, String)
	--: returns(Number)
	return M.get_format_version(versions, "com.tldraw.shape." .. tldraw_shape_type)
end
function M.can_shape_have_scale(versions, tldraw_shape_type)
	--: is(versions, Map(String, Number)); is(tldraw_shape_type, String)
	--: returns(Boolean)
	local first_version = FIRST_SCALE_VERSIONS[tldraw_shape_type]
	return first_version ~= nil and M.get_shape_version(versions, tldraw_shape_type) >= first_version
end
function M.has_rich_text(versions, tldraw_shape_type)
	--: is(versions, Map(String, Number)); is(tldraw_shape_type, String)
	--: returns(Boolean)
	return M.get_shape_version(versions, tldraw_shape_type) >= (FIRST_RICH_TEXT_VERSIONS[tldraw_shape_type] or math.huge)
end
function M.has_binding_records(versions)
	--: is(versions, Map(String, Number))
	--: returns(Boolean)
	return M.get_shape_version(versions, "arrow") >= FIRST_BINDING_RECORD_VERSION
end

function M.json_from_fields(fields)
	--: is(fields, Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end
function M.json_from_items(items)
	--: is(items, List(Json))
	--: returns(Json)
	return { discriminator = "list", items = items }
end
M.JSON_NULL = { discriminator = "null" } --: is(M.JSON_NULL, Json)

-- Returns the name and the value of the field with a shape's text.
function M.create_text_field(versions, tldraw_shape_type, text, link)
	--: is(versions, Map(String, Number)); is(tldraw_shape_type, String); is(text, String); is(link, Optional(String))
	--: returns(String, Json)
	if M.has_rich_text(versions, tldraw_shape_type) then return "richText", rich_text.create_rich_text(text, link) end
	return "text", text
end

local function json_from_point(point)
	--: is(point, Point)
	--: returns(Json)
	return M.json_from_fields({ x = point.x, y = point.y })
end

-- Returns the only segment of a new stroke.
function M.create_stroke_segments(versions, tldraw_shape_type, points)
	--: is(versions, Map(String, Number)); is(tldraw_shape_type, String); is(points, List(Point))
	--: returns(Json)
	local segment = { type = "free" } --: is(segment, Fields)
	if M.get_shape_version(versions, tldraw_shape_type) >= (FIRST_ENCODED_POINTS_VERSIONS[tldraw_shape_type] or 0) then segment.path = encoded_points.encode_points(points)
	else
		local point_list = {} --: is(point_list, List(Json))
		for i, point in ipairs(points) do point_list[i] = M.json_from_fields({ x = point.x, y = point.y, z = 0.5 }) end
		segment.points = M.json_from_items(point_list)
	end
	return M.json_from_items({ M.json_from_fields(segment) })
end

-- Returns the name and the value of the field with the points of a line. order_keys: one for each point.
function M.create_line_points_field(versions, points, order_keys)
	--: is(versions, Map(String, Number)); is(points, List(Point)); is(order_keys, List(String))
	--: returns(String, Json)
	local version = M.get_shape_version(versions, "line")
	if version == 3 then
		local point_list = {} --: is(point_list, List(Json))
		for i, point in ipairs(points) do point_list[i] = json_from_point(point) end
		return "points", M.json_from_items(point_list)
	end
	local points_by_key = {} --: is(points_by_key, Fields)
	for i, point in ipairs(points) do
		local order_key = order_keys[i] or ""
		local fields = { x = point.x, y = point.y } --: is(fields, Fields)
		if version >= 4 then fields.id, fields.index = order_key, order_key
		elseif version <= 1 then
			fields.id, fields.index, fields.type, fields.canBind = order_key, order_key, "vertex", false
			if version == 1 then fields.canSnap = true end
		else end
		points_by_key[order_key] = M.json_from_fields(fields)
	end
	return version >= 4 and "points" or "handles", M.json_from_fields(points_by_key)
end

-- Fields that a shape type has besides those that the caller gives, with their usual values. first_version, last_version: nil: no limit.
--: ShapeField = { prop_name = String, usual_value = Json, first_version = Optional(Number), last_version = Optional(Number) }
local function define_field(name, usual_value, first_version, last_version)
	--: is(name, String); is(usual_value, Json); is(first_version, Optional(Number)); is(last_version, Optional(Number))
	--: returns(ShapeField)
	return { prop_name = name, usual_value = usual_value, first_version = first_version, last_version = last_version }
end
local COLOR, SIZE, DASH, FILL, FONT = define_field("color", "black"), define_field("size", "m"), define_field("dash", "solid"), define_field("fill", "none"), define_field("font", "sans")
local SHAPE_FIELDS = {
	geo = { COLOR, SIZE, DASH, FILL, FONT, define_field("geo", "rectangle"), define_field("w", 1), define_field("h", 1), define_field("growY", 0), define_field("align", "middle"), define_field("url", "", 1), define_field("labelColor", "black", 2),
		define_field("verticalAlign", "middle", 5), define_field("scale", 1, 9), define_field("flipX", false, 12), define_field("flipY", false, 12) },
	note = { COLOR, SIZE, FONT, define_field("align", "middle"), define_field("growY", 0), define_field("url", "", 1), define_field("verticalAlign", "middle", 4), define_field("fontSizeAdjustment", 0, 6, 11),
		define_field("fontSizeAdjustment", 1, 12), define_field("scale", 1, 7), define_field("labelColor", "black", 8), define_field("textFirstEditedBy", M.JSON_NULL, 11, 12), define_field("textLastEditedBy", M.JSON_NULL, 13) },
	text = { COLOR, SIZE, FONT, define_field("w", 1), define_field("scale", 1), define_field("autoSize", true), define_field("align", "start", nil, 1), define_field("textAlign", "start", 2) },
	arrow = { COLOR, SIZE, DASH, FILL, FONT, define_field("arrowheadStart", "none"), define_field("arrowheadEnd", "arrow"), define_field("bend", 0), define_field("labelColor", "black", 1), define_field("labelPosition", 0.5, 3),
		define_field("scale", 1, 5), define_field("kind", "arc", 6), define_field("elbowMidPoint", 0.5, 6) },
	draw = { COLOR, SIZE, DASH, FILL, define_field("isComplete", true), define_field("isClosed", false), define_field("isPen", false, 1), define_field("scale", 1, 2), define_field("scaleX", 1, 3), define_field("scaleY", 1, 3) },
	highlight = { COLOR, SIZE, define_field("isComplete", true), define_field("isPen", false), define_field("scale", 1, 1), define_field("scaleX", 1, 2), define_field("scaleY", 1, 2) },
	line = { COLOR, SIZE, DASH, define_field("spline", "line"), define_field("scale", 1, 5) },
	image = { define_field("w", 1), define_field("h", 1), define_field("playing", true), define_field("assetId", M.JSON_NULL), define_field("url", "", 1), define_field("crop", M.JSON_NULL, 2), define_field("flipX", false, 4), define_field("flipY", false, 4),
		define_field("altText", "", 5) },
	bookmark = { define_field("w", 300), define_field("h", 320), define_field("assetId", M.JSON_NULL), define_field("url", "") },
	frame = { define_field("w", 1), define_field("h", 1), define_field("name", ""), define_field("color", "black", 1) },
	group = {},
} --: is(SHAPE_FIELDS, Map(String, List(ShapeField)))

-- Returns whether a shape of this type has this field in the file's version, apart from its text and its points.
function M.has_shape_field(versions, tldraw_shape_type, field_name)
	--: is(versions, Map(String, Number)); is(tldraw_shape_type, String); is(field_name, String)
	--: returns(Boolean)
	local version = M.get_shape_version(versions, tldraw_shape_type)
	for _, field in ipairs(SHAPE_FIELDS[tldraw_shape_type] or {}) do
		if field.prop_name == field_name and version >= (field.first_version or 0) and version <= (field.last_version or math.huge) then return true end
	end
	return false
end

-- Returns the fields "props" and, where the version has them, "isLocked", "opacity" and "meta" of a new shape. props: what differs from the
-- usual values, and the text and the points. Fields that the version doesn't have are left out.
function M.create_shape_fields(versions, tldraw_shape_type, props, opacity, is_locked)
	--: is(versions, Map(String, Number)); is(tldraw_shape_type, String); is(props, Fields); is(opacity, Number); is(is_locked, Boolean)
	--: returns(Fields)
	local version, shape_version, is_known = M.get_shape_version(versions, tldraw_shape_type), M.get_format_version(versions, "com.tldraw.shape"), {} --: is(is_known, Set(String))
	local all_props = {} --: is(all_props, Fields)
	for _, field in ipairs(SHAPE_FIELDS[tldraw_shape_type] or {}) do
		local value = props[field.prop_name]
		if value == nil then value = field.usual_value end
		if version >= (field.first_version or 0) and version <= (field.last_version or math.huge) then all_props[field.prop_name] = value end
		is_known[field.prop_name] = true
	end
	for name, value in pairs(props) do if not is_known[name] then all_props[name] = value end end
	local fields = { props = M.json_from_fields(all_props) } --: is(fields, Fields)
	if shape_version >= 1 then fields.isLocked = is_locked end
	if shape_version >= 2 then fields.opacity = opacity else all_props.opacity = M.get_old_opacity_name(opacity) end
	if shape_version >= 3 then fields.meta = M.json_from_fields({}) end
	return fields
end

-- Opacity was one of these texts in "props", before it was a number of the shape.
function M.get_old_opacity_name(opacity)
	--: is(opacity, Number)
	--: returns(String)
	return opacity < 0.175 and "0.1" or opacity < 0.375 and "0.25" or opacity < 0.625 and "0.5" or opacity < 0.875 and "0.75" or "1"
end

-- Returns the end of an arrow that isn't attached. In versions without binding records, an end also says what kind it is.
function M.create_free_arrow_end(versions, x, y)
	--: is(versions, Map(String, Number)); is(x, Number); is(y, Number)
	--: returns(Json)
	local fields = { x = x, y = y } --: is(fields, Fields)
	if not M.has_binding_records(versions) then fields.type = "point" end
	return M.json_from_fields(fields)
end
-- Returns the end of an arrow that is attached to a shape, in versions without binding records. is_fixed: whether it ends exactly at the anchor.
-- Otherwise it's aimed at the center of the shape, and ends where it meets the outline.
function M.create_old_attached_end(versions, shape_id, anchor_x, anchor_y, is_fixed)
	--: is(versions, Map(String, Number)); is(shape_id, String); is(anchor_x, Number); is(anchor_y, Number); is(is_fixed, Boolean)
	--: returns(Json)
	local fields = { type = "binding", boundShapeId = shape_id, normalizedAnchor = M.json_from_fields({ x = anchor_x, y = anchor_y }), isExact = is_fixed } --: is(fields, Fields)
	if M.get_shape_version(versions, "arrow") >= 2 then fields.isPrecise = is_fixed end
	return M.json_from_fields(fields)
end

-- terminal: "start" or "end": which end of the arrow it is. is_precise: whether the arrow is aimed at
-- the anchor instead of the center of the shape. is_exact: whether it goes on to that point instead of ending at the outline.
function M.create_binding_record(versions, binding_id, arrow_id, shape_id, terminal, anchor_x, anchor_y, is_precise, is_exact)
	--: is(versions, Map(String, Number)); is(binding_id, String); is(arrow_id, String); is(shape_id, String); is(terminal, String); is(anchor_x, Number); is(anchor_y, Number); is(is_precise, Boolean); is(is_exact, Boolean)
	--: returns(Fields)
	local props = { terminal = terminal, normalizedAnchor = M.json_from_fields({ x = anchor_x, y = anchor_y }), isExact = is_exact, isPrecise = is_precise } --: is(props, Fields)
	if M.get_format_version(versions, "com.tldraw.binding.arrow") >= 1 then props.snap = "none" end
	return { id = binding_id, typeName = "binding", type = "arrow", fromId = arrow_id, toId = shape_id, props = M.json_from_fields(props), meta = M.json_from_fields({}) }
end

function M.create_image_asset_record(versions, asset_id, image_data_url, width, height)
	--: is(versions, Map(String, Number)); is(asset_id, String); is(image_data_url, String); is(width, Number); is(height, Number)
	--: returns(Fields)
	local version = M.get_format_version(versions, "com.tldraw.asset.image")
	local mime_type = image_data_url:match("^data:([^;,]+)") or "image/png"
	local props = { name = "image." .. (mime_type:match("^image/(%w+)") or "png"), src = image_data_url, mimeType = mime_type, [version >= 2 and "w" or "width"] = width, [version >= 2 and "h" or "height"] = height } --: is(props, Fields)
	if version >= 1 then props.isAnimated = false end
	if version == 4 then props.fileSize = -1 end
	local fields = { id = asset_id, typeName = "asset", type = "image", props = M.json_from_fields(props) } --: is(fields, Fields)
	if M.get_format_version(versions, "com.tldraw.asset") >= 1 then fields.meta = M.json_from_fields({}) end
	return fields
end

-- Returns the text of a file in the newest version with these records, and the one that every file has.
function M.create_current_file_content(document_name, records)
	--: is(document_name, String); is(records, List(Json))
	--: returns(String)
	local sequences, all_records = {}, { M.json_from_fields({ id = "document:document", typeName = "document", gridSize = 10, name = document_name, meta = M.json_from_fields({}) }) } --: is(sequences, Fields); is(all_records, List(Json))
	for name, version in pairs(M.KNOWN_VERSIONS) do sequences[name] = version end
	for i, record in ipairs(records) do all_records[i + 1] = record end
	return json.serialize(M.json_from_fields({
		tldrawFileFormatVersion = 1, schema = M.json_from_fields({ schemaVersion = 2, sequences = M.json_from_fields(sequences) }), records = M.json_from_items(all_records),
	}))
end

function M.create_page_record(versions, page_id, page_name, order_key)
	--: is(versions, Map(String, Number)); is(page_id, String); is(page_name, String); is(order_key, String)
	--: returns(Fields)
	local fields = { id = page_id, typeName = "page", name = page_name, index = order_key } --: is(fields, Fields)
	if M.get_format_version(versions, "com.tldraw.page") >= 1 then fields.meta = M.json_from_fields({}) end
	return fields
end

return M
