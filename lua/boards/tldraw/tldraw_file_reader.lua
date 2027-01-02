-- Reads the text of a .tldr file, as tldraw has written it since version 2 (https://tldraw.dev/docs/persistence), into a board
-- (boards.board). boards.tldraw.version_1_files converts the files of version 1 to this form.
--
-- A file is a list of records: pages, shapes, bindings that attach arrows to shapes, and assets with the contents of images. The place of a
-- shape is relative to its parent, which is a page, a frame or a group. tldraw has changed the fields of shapes many times. Each form is
-- recognized by the fields that are there, because that also works for files whose schema is wrong.
--
-- Files can come from anyone: references can be circular, numbers can be extreme, and nothing may be loaded from the web.
local arrow_geometry = require("boards.tldraw.arrow_geometry")
local boards = require("boards.board")
local dependent_edits = require("boards.dependent_edits")
local displayed_text = require("boards.displayed_text")
local encoded_points = require("boards.tldraw.encoded_points")
local json = require("web.json")
local json_places = require("boards.json_places")
local json_schema = require("net.json_schema")
local record_formats = require("boards.tldraw.record_formats")
local results = require("results")
local rich_text = require("boards.tldraw.rich_text")
local shape_outlines = require("boards.shape_outlines")
local text_size_estimates = require("boards.tldraw.text_size_estimates")
local tldraw_styles = require("boards.tldraw.tldraw_styles")

local M = {}

--: local Json = json.Json
--: local Fields = json_schema.Fields
--: local Point = boards.Point

-- Where the origin of a shape's own coordinates is on the board, and how far they are rotated clockwise.
--: PlaneTransform = { plane_origin_x = Number, plane_origin_y = Number, plane_rotation_radians = Number }
-- What an end of an arrow is attached to.
-- attached_shape_id: nil: it isn't attached. anchor_x, anchor_y: Where in the box of that shape the end is attached, from 0 to 1.
-- binding_record_number: The record that attaches it. nil: it isn't attached, or the arrow's own record says it, as in older files.
--: ArrowEndAttachment = { attached_shape_id = Optional(String), anchor_x = Number, anchor_y = Number, binding_record_number = Optional(Number) }
-- x, y: In the arrow's own coordinates, for an end that isn't attached.
--: TldrawArrowEnd = {
--:   x = Number, y = Number, attached_shape_id = Optional(String), anchor_x = Number, anchor_y = Number,
--:   is_anchor_precise = Boolean, is_drawn_inside = Boolean, binding_record_number = Optional(Number),
--: }
--: extends(TldrawArrowEnd, ArrowEndAttachment); extends(TldrawArrowEnd, Point)
-- arrow_bend: How far the middle of the arrow is from the straight line between its ends. Positive: to the right of it, seen from the start.
-- right_angled_middle: nil, or for an arrow with right angles how far its middle part is along the way, from 0 to 1.
--: TldrawArrow = { arrow_start_end = TldrawArrowEnd, arrow_target_end = TldrawArrowEnd, arrow_bend = Number, right_angled_middle = Optional(Number), has_start_arrowhead = Boolean, has_target_arrowhead = Boolean }
--: TldrawShapeIdentity = { shape_id = String, tldraw_shape_type = String, parent_record_id = String }
-- What is kept of the record of a shape. Keeping all of a record would take too much memory for large files.
-- record_numbers: Of all records with this id. tldraw uses the last one.
-- box_x, box_y: The top left corner of the shape's box in its own coordinates.
-- item_content: nil for groups, and for strokes without points. A line's has no points yet.
-- page_placement, board_item: nil if the shape isn't on a page.
--: TldrawShape = {
--:   shape_id = String, record_numbers = List(Number), tldraw_shape_type = String, parent_record_id = String, order_key = String,
--:   local_transform = PlaneTransform, shape_opacity = Number, is_shape_locked = Boolean,
--:   box_x = Number, box_y = Number, box_width = Number, box_height = Number, tldraw_size_scale = Number,
--:   item_style = boards.ItemStyle, item_content = Optional(boards.ItemContent), item_link = Optional(String), tldraw_arrow = Optional(TldrawArrow),
--:   page_placement = Optional(TldrawPlacement), board_item = Optional(boards.Item),
--: }
--: extends(TldrawShape, TldrawShapeIdentity)
-- What the children of a shape or a page have from it.
--: TldrawInheritedState = { transform_to_page = PlaneTransform, accumulated_opacity = Number, is_locked_with_parents = Boolean }
-- What a shape has from the shapes that contain it.
-- group_item_ids: Ids of the groups around the shape, innermost first, up to the nearest frame.
--: TldrawPlacement = { transform_to_page = PlaneTransform, accumulated_opacity = Number, is_locked_with_parents = Boolean, group_item_ids = List(String), frame_item_id = Optional(String), containing_page_record_id = String, group_nesting_depth = Number }
--: extends(TldrawPlacement, TldrawInheritedState)
-- terminal_name: Which end of an arrow it attaches: "start" or "end".
--: TldrawBinding = { stored_binding_record_number = Number, from_shape_id = String, to_shape_id = String, terminal_name = Optional(String) }
--: TldrawPage = { page_record_id = String, page_order_key = String, page_name = String }
-- asset_id_by_content: The asset for each address of an embedded image.
-- format_versions: Of each sequence of changes to the format, by its name, such as "com.tldraw.shape.geo".
--: TldrawFile = {
--:   json_root = json_places.Place, parsed_board = boards.Board, shapes_by_id = Map(String, TldrawShape), shape_ids_by_parent_id = Map(String, List(String)),
--:   tldraw_bindings = List(TldrawBinding), tldraw_pages = List(TldrawPage), has_page_record = Boolean, format_versions = Map(String, Number), asset_id_by_content = Map(String, String),
--: }

local atan2, cos, huge, max, min, sin = math.atan2, math.cos, math.huge, math.max, math.min, math.sin

-- Larger numbers are mistakes or made to do harm, and differences between them would lose their digits.
local MAX_COORDINATE = 1e9
-- Of groups in groups: each item has a list of all groups around it. Groups that are deeper still aren't told apart.
local MAX_GROUP_DEPTH = 100
local SHAPE_ID_PREFIX = "shape:"
-- Of the page that a file without pages is shown with.
local DEFAULT_PAGE_ID = "page:page"
local STICKY_NOTE_SIZE = 200
-- Between an arrow with an arrowhead and the outline that it points to, and the shortest arrow with such gaps.
local ARROW_GAP, MIN_ARROW_LENGTH = 10, 10
-- An arrow that is bent less than this is drawn straight.
local MIN_ARROW_BEND = 8
-- For the outline of an ellipse.
local ELLIPSE_POINT_COUNT = 64

local SHAPE_KINDS = {
	rectangle = "rectangle", ellipse = "ellipse", diamond = "diamond", triangle = "triangle", pentagon = "pentagon", hexagon = "hexagon", octagon = "octagon", star = "star", cloud = "cloud",
	heart = "heart", oval = "stadium", trapezoid = "trapezoid", rhombus = "parallelogram_right", ["rhombus-2"] = "parallelogram_left", ["arrow-left"] = "arrow_left", ["arrow-right"] = "arrow_right",
	["arrow-up"] = "arrow_up", ["arrow-down"] = "arrow_down", ["x-box"] = "crossed_box", ["check-box"] = "checked_box",
} --: is(SHAPE_KINDS, Map(String, boards.ShapeKind))
M.SHAPE_KINDS = SHAPE_KINDS
-- "start-legacy" and the like are of files from before version 2.0, in which the text was aligned in another box.
local TEXT_ALIGNMENTS = { start = "left", middle = "center", ["end"] = "right", ["start-legacy"] = "left", ["middle-legacy"] = "center", ["end-legacy"] = "right", justify = "left" } --: is(TEXT_ALIGNMENTS, Map(String, boards.Align))
local VERTICAL_TEXT_ALIGNMENTS = { start = "top", ["end"] = "bottom" } --: is(VERTICAL_TEXT_ALIGNMENTS, Map(String, boards.VerticalTextAlign))
local DASHES = { dashed = "dashed", dotted = "dotted" } --: is(DASHES, Map(String, boards.Dash))

local ALL_SUPPORTED_FEATURES = {
	"text", "shape", "address", "group", "picture", "stroke", "line", "turned", "free ends", "shape text", "all shape kinds", "circular arcs", "frames", "groups", "links", "locked", "order",
	"color", "fill", "line_width", "opacity", "text_size", "dash", "align", "is_rounded", "label_text_color", "vertical_text_align",
} --: is(ALL_SUPPORTED_FEATURES, List(String))

-- What of a file isn't shown as in tldraw, in the order in which it's reported. is_uncountable: how many there
-- are is of no interest. is_item_still_shown: it's shown, but differently.
--: DisplayLossKind = { loss_kind = String, is_item_still_shown = Boolean, singular_loss_description = String, plural_loss_description = String, is_uncountable = Boolean, loss_reason = String }
local DISPLAY_LOSS_KINDS = {
	{ loss_kind = "shape without page", singular_loss_description = "shape that isn't on any page", plural_loss_description = "shapes that aren't on any page", is_item_still_shown = false, is_uncountable = false, loss_reason = "tldraw doesn't show them either." },
	{ loss_kind = "damaged record", singular_loss_description = "damaged shape", plural_loss_description = "damaged shapes", is_item_still_shown = false, is_uncountable = false, loss_reason = "Their data can't be read." },
	{ loss_kind = "unknown shape", singular_loss_description = "shape of an unknown type", plural_loss_description = "shapes of unknown types", is_item_still_shown = false, is_uncountable = false, loss_reason = "Only their places are shown." },
	{ loss_kind = "video", singular_loss_description = "video", plural_loss_description = "videos", is_item_still_shown = false, is_uncountable = false, loss_reason = "Boards can't play videos." },
	{ loss_kind = "image on the web", singular_loss_description = "image that is only on the web", plural_loss_description = "images that are only on the web", is_item_still_shown = false, is_uncountable = false, loss_reason = "Nothing is loaded from the web." },
	{ loss_kind = "missing image", singular_loss_description = "image without content", plural_loss_description = "images without content", is_item_still_shown = false, is_uncountable = false, loss_reason = "The file doesn't contain them." },
	{ loss_kind = "long text", singular_loss_description = "", plural_loss_description = "the ends of very long texts", is_item_still_shown = false, is_uncountable = true, loss_reason = "Only the first 50,000 characters of a text are shown." },
	{ loss_kind = "web page", singular_loss_description = "preview of a web page", plural_loss_description = "previews of web pages", is_item_still_shown = true, is_uncountable = false, loss_reason = "Only the addresses are shown." },
	{ loss_kind = "cut off by frame", singular_loss_description = "item that its frame cuts off", plural_loss_description = "items that their frames cut off", is_item_still_shown = true, is_uncountable = false, loss_reason = "All of each item is shown." },
	{ loss_kind = "circular image", singular_loss_description = "image cut out as a circle", plural_loss_description = "images cut out as circles", is_item_still_shown = true, is_uncountable = false, loss_reason = "They are shown as rectangles." },
	{ loss_kind = "right-angled arrow", singular_loss_description = "arrow with right angles", plural_loss_description = "arrows with right angles", is_item_still_shown = true, is_uncountable = false, loss_reason = "They are drawn straight." },
	{ loss_kind = "arrowhead", singular_loss_description = "arrowhead of another shape", plural_loss_description = "arrowheads of other shapes", is_item_still_shown = true, is_uncountable = false, loss_reason = "They are drawn as simple arrowheads." },
	{ loss_kind = "label position", singular_loss_description = "arrow text beside its middle", plural_loss_description = "arrow texts beside their middle", is_item_still_shown = true, is_uncountable = false, loss_reason = "They are shown in the middle." },
	{ loss_kind = "deep group", singular_loss_description = "deeply nested group", plural_loss_description = "deeply nested groups", is_item_still_shown = true, is_uncountable = false, loss_reason = "They aren't told apart when items are selected." },
	{ loss_kind = "unknown color", singular_loss_description = "unknown color", plural_loss_description = "unknown colors", is_item_still_shown = true, is_uncountable = false, loss_reason = "They are shown as black." },
	{ loss_kind = "text formatting", singular_loss_description = "", plural_loss_description = "text formatting", is_item_still_shown = true, is_uncountable = true, loss_reason = "Boards have plain text." },
	{ loss_kind = "partial link", singular_loss_description = "", plural_loss_description = "links in parts of texts", is_item_still_shown = true, is_uncountable = true, loss_reason = "Boards have links for whole items." },
	{ loss_kind = "hatched fill", singular_loss_description = "", plural_loss_description = "hatched fills", is_item_still_shown = true, is_uncountable = true, loss_reason = "They are filled evenly." },
	{ loss_kind = "pen pressure", singular_loss_description = "", plural_loss_description = "pen pressure", is_item_still_shown = true, is_uncountable = true, loss_reason = "Strokes have the same width everywhere." },
	{ loss_kind = "hand-drawn line", singular_loss_description = "", plural_loss_description = "hand-drawn look of lines", is_item_still_shown = true, is_uncountable = true, loss_reason = "They are drawn evenly." },
	{ loss_kind = "font", singular_loss_description = "", plural_loss_description = "fonts", is_item_still_shown = true, is_uncountable = true, loss_reason = "All text is shown in the font of pdog." },
} --: is(DISPLAY_LOSS_KINDS, List(DisplayLossKind))

local function get_text(fields, name)
	--: is(fields, Fields); is(name, String)
	--: returns(Optional(String))
	return json_schema.text_from_json(fields[name])
end
-- Returns default_number for a number that isn't there, isn't finite or is too large.
local function get_number(fields, name, default_number)
	--: is(fields, Fields); is(name, String); is(default_number, Number)
	--: returns(Number)
	local number = json_schema.number_from_json(fields[name])
	return number and number >= -MAX_COORDINATE and number <= MAX_COORDINATE and number or default_number
end
local function get_positive_number(fields, name, default_number)
	--: is(fields, Fields); is(name, String); is(default_number, Number)
	--: returns(Number)
	local number = get_number(fields, name, default_number)
	return number > 0 and number or default_number
end
local function get_fields(fields, name)
	--: is(fields, Fields); is(name, String)
	--: returns(Fields)
	return json_schema.fields_from_json(fields[name]) or {}
end

-- Transforms --------------------------------------------------------------------------------------------------

-- Returns where a point in the coordinates of this transform is on the board.
function M.transform_point(transform, x, y)
	--: is(transform, PlaneTransform); is(x, Number); is(y, Number)
	--: returns(Number, Number)
	local c, s = cos(transform.plane_rotation_radians), sin(transform.plane_rotation_radians)
	return transform.plane_origin_x + x * c - y * s, transform.plane_origin_y + x * s + y * c
end
-- Returns where a point of the board is in the coordinates of this transform.
function M.transform_point_back(transform, x, y)
	--: is(transform, PlaneTransform); is(x, Number); is(y, Number)
	--: returns(Number, Number)
	local c, s, dx, dy = cos(transform.plane_rotation_radians), sin(transform.plane_rotation_radians), x - transform.plane_origin_x, y - transform.plane_origin_y
	return dx * c + dy * s, dy * c - dx * s
end
function M.combine_transforms(outer, inner)
	--: is(outer, PlaneTransform); is(inner, PlaneTransform)
	--: returns(PlaneTransform)
	local x, y = M.transform_point(outer, inner.plane_origin_x, inner.plane_origin_y)
	return { plane_origin_x = x, plane_origin_y = y, plane_rotation_radians = outer.plane_rotation_radians + inner.plane_rotation_radians }
end

-- Returns the rectangle of an item, which is rotated around its center, for the box of a shape, which is rotated around its origin.
local function rectangle_from_box(transform, box_x, box_y, width, height)
	--: is(transform, PlaneTransform); is(box_x, Number); is(box_y, Number); is(width, Number); is(height, Number)
	--: returns(boards.RotatedRectangle)
	local center_x, center_y = M.transform_point(transform, box_x + width / 2, box_y + height / 2)
	return { x = center_x - width / 2, y = center_y - height / 2, width = width, height = height, turned_radians = transform.plane_rotation_radians % (2 * math.pi) }
end

-- Shapes ------------------------------------------------------------------------------------------------------

-- Reads the points of a freehand stroke or a highlighter stroke, in the shape's own coordinates.
local function read_stroke_points(props, pause)
	--: is(props, Fields); is(pause, Function({}, {}))
	--: returns(List(Point))
	local points, scale_x, scale_y = {}, get_number(props, "scaleX", 1), get_number(props, "scaleY", 1) --: is(points, List(Point))
	local function add(x, y)
		--: is(x, Number); is(y, Number)
		--: returns()
		x, y = x * scale_x, y * scale_y
		local last = points[#points]
		if not (x >= -MAX_COORDINATE and x <= MAX_COORDINATE and y >= -MAX_COORDINATE and y <= MAX_COORDINATE) or last and last.x == x and last.y == y then return end
		points[#points + 1] = { x = x, y = y }
	end
	for _, segment in ipairs(json_schema.items_from_json(props.segments) or {}) do
		pause()
		local segment_fields = json_schema.fields_from_json(segment)
		if not segment_fields then continue end
		local path, old_points = get_text(segment_fields, "path"), segment_fields.points
		local encoded_old_points = json_schema.text_from_json(old_points)
		if path then for _, point in ipairs(encoded_points.decode_points(path, segment_fields.dim == 2 and 2 or 3, pause)) do add(point.x, point.y) end
		elseif encoded_old_points then for _, point in ipairs(encoded_points.decode_half_precision_points(encoded_old_points, pause)) do add(point.x, point.y) end
		else
			for _, point in ipairs(json_schema.items_from_json(old_points) or {}) do
				local point_fields = json_schema.fields_from_json(point)
				if point_fields then add(get_number(point_fields, "x", 0), get_number(point_fields, "y", 0)) end
			end
		end
	end
	return points
end

-- Reads the points of a line, which older files have as a list, or call handles.
local function read_line_points(props)
	--: is(props, Fields)
	--: returns(List(Point))
	local points, point_list = {}, json_schema.items_from_json(props.points) --: is(points, List(Point))
	local function add(point_fields)
		--: is(point_fields, Optional(Fields))
		--: returns()
		if point_fields then points[#points + 1] = { x = get_number(point_fields, "x", 0), y = get_number(point_fields, "y", 0) } end
	end
	if point_list then
		for _, point in ipairs(point_list) do add(json_schema.fields_from_json(point)) end
		return points
	end
	local keyed_points = {} --: is(keyed_points, List({ point_order_key = String, point_fields = Fields }))
	for name, point in pairs(json_schema.fields_from_json(props.points) or get_fields(props, "handles")) do
		local point_fields = json_schema.fields_from_json(point)
		if point_fields then keyed_points[#keyed_points + 1] = { point_order_key = get_text(point_fields, "index") or name, point_fields = point_fields } end
	end
	table.sort(keyed_points, function(a, b) return a.point_order_key < b.point_order_key end)
	for _, keyed_point in ipairs(keyed_points) do add(keyed_point.point_fields) end
	return points
end

local function read_arrow_end(props, name)
	--: is(props, Fields); is(name, String)
	--: returns(TldrawArrowEnd)
	local fields = get_fields(props, name)
	local anchor, attached_shape_id = get_fields(fields, "normalizedAnchor"), fields.type == "binding" and get_text(fields, "boundShapeId") or nil
	local anchor_x, anchor_y = get_number(anchor, "x", 0.5), get_number(anchor, "y", 0.5)
	return {
		x = get_number(fields, "x", 0), y = get_number(fields, "y", 0), attached_shape_id = attached_shape_id, anchor_x = anchor_x, anchor_y = anchor_y, is_drawn_inside = fields.isExact == true,
		-- Before tldraw had isPrecise, every anchor beside the center was precise.
		is_anchor_precise = fields.isPrecise == true or fields.isPrecise == nil and (anchor_x ~= 0.5 or anchor_y ~= 0.5), binding_record_number = nil,
	}
end

-- Returns what the record of a shape says by itself, or nil if it isn't a shape. count_loss(loss_kind): as in DISPLAY_LOSS_KINDS.
local function read_shape(record_number, record, count_loss, pause)
	--: is(record_number, Number); is(record, Fields); is(count_loss, Function({ String }, {})); is(pause, Function({}, {}))
	--: returns(Optional(TldrawShape))
	local shape_id, shape_type, props = get_text(record, "id") or "", get_text(record, "type") or "", json_schema.fields_from_json(record.props)
	if shape_id:sub(1, #SHAPE_ID_PREFIX) ~= SHAPE_ID_PREFIX or #shape_id == #SHAPE_ID_PREFIX or not props then return nil end
	local opacity = json_schema.number_from_json(record.opacity) or tonumber(json_schema.text_from_json(props.opacity) or "") or 1
	local scale, size, color_name = get_positive_number(props, "scale", 1), tldraw_styles.find_tldraw_size(get_text(props, "size")), get_text(props, "color")
	local color, dash = tldraw_styles.find_tldraw_color(color_name), get_text(props, "dash")
	local label_color_name = get_text(props, "labelColor")
	-- tldraw shows the labels of files from before labelColor in black.
	local text_color = (label_color_name or shape_type == "geo" or shape_type == "arrow") and tldraw_styles.find_tldraw_color(label_color_name).tldraw_line_color or nil
	local style = {
		color = color.tldraw_line_color, fill = nil, line_width = size.tldraw_line_width * scale, opacity = nil, text_size = nil, dash = DASHES[dash or ""], align = nil, is_rounded = false,
		label_text_color = text_color, vertical_text_align = nil,
	} --: is(style, boards.ItemStyle)
	local content, link, arrow = nil, get_text(props, "url"), nil --: is(content, Optional(boards.ItemContent)); is(arrow, Optional(TldrawArrow))
	local box_x, box_y, width, height = 0, 0, get_positive_number(props, "w", 1), get_positive_number(props, "h", 1)
	if color_name and not tldraw_styles.is_tldraw_color_name(color_name) or label_color_name and not tldraw_styles.is_tldraw_color_name(label_color_name) then count_loss("unknown color") end

	local function read_label()
		--: returns(Optional(String), Optional(String))
		local plain_rich_text = rich_text.read_rich_text(props.richText)
		local text = props.richText ~= nil and rich_text.get_plain_text(plain_rich_text) or get_text(props, "text") or ""
		if plain_rich_text.has_formatting then count_loss("text formatting") end
		if plain_rich_text.has_partial_links then count_loss("partial link") end
		if text ~= "" then count_loss("font") end
		if displayed_text.get_displayed_text(text) ~= text then count_loss("long text") end
		return text ~= "" and text or nil, plain_rich_text.text_link
	end
	local function set_fill()
		--: returns()
		local fill_name = get_text(props, "fill")
		style.fill = tldraw_styles.find_fill_color(fill_name, color)
		if fill_name == "pattern" or fill_name == "lined-fill" then count_loss("hatched fill") end
	end
	local function set_text_alignment()
		--: returns()
		style.align = TEXT_ALIGNMENTS[get_text(props, "align") or "middle"] or "center"
		style.vertical_text_align = VERTICAL_TEXT_ALIGNMENTS[get_text(props, "verticalAlign") or ""]
	end
	local function set_line_look()
		--: returns()
		if dash == "draw" or dash == nil then count_loss("hand-drawn line") end
		if dash == "none" then style.line_width = 0 end
	end
	local function set_stroke(points, is_free)
		--: is(points, List(Point)); is(is_free, Boolean)
		--: returns()
		if #points == 0 then return end
		local box, relative_points = dependent_edits.boxed(points)
		box_x, box_y, width, height = box.x, box.y, box.width, box.height
		content = { discriminator = "stroke", relative_points = relative_points, is_free = is_free }
	end

	if shape_type == "geo" then
		local kind, label = SHAPE_KINDS[get_text(props, "geo") or "rectangle"], read_label()
		if not kind then count_loss("unknown shape") end
		local is_mirrored_horizontally, is_mirrored_vertically = props.flipX == true, props.flipY == true
		content = { discriminator = "shape", shape = kind or "rectangle", text = label, outline_mirroring = is_mirrored_horizontally and is_mirrored_vertically and "both" or is_mirrored_horizontally and "horizontal" or is_mirrored_vertically and "vertical" or nil }
		height, style.text_size = height + max(0, get_number(props, "growY", 0)), size.text_size_in_shape * scale
		set_fill()
		set_text_alignment()
		set_line_look()
	elseif shape_type == "note" then
		local label, adjustment = read_label(), get_number(props, "fontSizeAdjustment", 0)
		content = { discriminator = "shape", shape = "sticky_note", text = label, outline_mirroring = nil }
		width, height = STICKY_NOTE_SIZE * scale, (STICKY_NOTE_SIZE + max(0, get_number(props, "growY", 0))) * scale
		-- It was a number of pixels before it became a part of the usual size. 0: the usual size.
		style.text_size = (adjustment <= 0 and size.text_size_in_shape or adjustment <= 2 and size.text_size_in_shape * adjustment or adjustment) * scale
		style.color, style.fill, style.dash = color.sticky_note_color, color.sticky_note_color, nil
		if label_color_name == nil or label_color_name == "black" then style.label_text_color = tldraw_styles.STICKY_NOTE_TEXT_COLOR end
		set_text_alignment()
	elseif shape_type == "text" then
		local text, text_link = read_label()
		local is_wrapped = props.autoSize == false
		style.text_size, style.line_width, style.dash, link = size.tldraw_text_size * scale, nil, nil, text_link
		style.align = TEXT_ALIGNMENTS[get_text(props, "textAlign") or get_text(props, "align") or "start"] or "left"
		-- tldraw scales the whole shape, including its width.
		local estimated_width, estimated_height = text_size_estimates.estimate_text_size(text or "", style.text_size or 1, tldraw_styles.TEXT_LINE_HEIGHT_FACTOR, is_wrapped and width * scale or nil)
		width, height = is_wrapped and width * scale or max(1, estimated_width), estimated_height
		content = { discriminator = "text", text = text or "", is_markdown = false, is_wrapped = is_wrapped }
	elseif shape_type == "draw" or shape_type == "highlight" then
		local points = read_stroke_points(props, pause)
		if #points == 0 then count_loss("damaged record") end
		local first, last = points[1], points[#points]
		if shape_type == "highlight" then
			style.color, style.line_width, style.opacity = color.highlighter_color, tldraw_styles.get_highlighter_line_width(size) * scale, tldraw_styles.HIGHLIGHTER_OPACITY
		else
			style.line_width = tldraw_styles.get_freehand_line_width(size) * scale
			if props.isClosed == true and get_text(props, "fill") ~= "none" and first and last and #points > 2 then
				set_fill()
				if first.x ~= last.x or first.y ~= last.y then points[#points + 1] = { x = first.x, y = first.y } end
			end
			set_line_look()
		end
		if props.isPen == true then count_loss("pen pressure") end
		set_stroke(points, true)
	elseif shape_type == "line" then
		local points = read_line_points(props)
		if #points == 0 then count_loss("damaged record") end
		style.is_rounded = props.spline == "cubic"
		set_line_look()
		set_stroke(points, false)
	elseif shape_type == "arrow" then
		local label = read_label()
		local start_arrowhead, target_arrowhead = get_text(props, "arrowheadStart") or "none", get_text(props, "arrowheadEnd") or "arrow"
		for _, arrowhead in ipairs({ start_arrowhead, target_arrowhead }) do if arrowhead ~= "none" and arrowhead ~= "arrow" then count_loss("arrowhead") end end
		if label and math.abs(get_number(props, "labelPosition", 0.5) - 0.5) > 0.01 then count_loss("label position") end
		arrow = {
			arrow_start_end = read_arrow_end(props, "start"), arrow_target_end = read_arrow_end(props, "end"), arrow_bend = get_number(props, "bend", 0),
			right_angled_middle = props.kind == "elbow" and max(0, min(1, get_number(props, "elbowMidPoint", 0.5))) or nil, has_start_arrowhead = start_arrowhead ~= "none", has_target_arrowhead = target_arrowhead ~= "none",
		}
		style.text_size, width, height = size.text_size_on_line * scale, 0, 0
		set_line_look()
		content = {
			discriminator = "line", relative_points = {}, source_end = { connected_item_id = nil, has_arrow = start_arrowhead ~= "none", is_aimed = false },
			target_end = { connected_item_id = nil, has_arrow = target_arrowhead ~= "none", is_aimed = false }, text = label, is_square = false, is_circular_arc = nil,
		}
	elseif shape_type == "image" then
		style.line_width, style.color = nil, nil
		-- The content and the size of the image come from its asset, when all records have been read.
		local crop, visible_part = json_schema.fields_from_json(props.crop), nil --: is(visible_part, Optional(boards.Crop))
		if crop then
			local top_left, bottom_right = get_fields(crop, "topLeft"), get_fields(crop, "bottomRight")
			local left, top = max(0, min(1, get_number(top_left, "x", 0))), max(0, min(1, get_number(top_left, "y", 0)))
			local right, bottom = max(0, min(1, get_number(bottom_right, "x", 1))), max(0, min(1, get_number(bottom_right, "y", 1)))
			if right > left and bottom > top and (left > 0 or top > 0 or right < 1 or bottom < 1) then visible_part = { x = left, y = top, width = right - left, height = bottom - top, of_width = 1, of_height = 1 } end
			if crop.isCircle == true then count_loss("circular image") end
		end
		content = { discriminator = "picture", address = get_text(props, "assetId"), crop = visible_part, is_mirrored_across = props.flipX == true, is_mirrored_down = props.flipY == true }
	elseif shape_type == "frame" then
		content = { discriminator = "group", text = get_text(props, "name") or "" }
		-- With a line width, a frame isn't filled.
		style.color, style.line_width = color_name and color_name ~= "black" and color.frame_line_color or nil, 1
	elseif shape_type == "bookmark" or shape_type == "embed" then
		style.color, style.line_width, style.dash = nil, nil, nil
		content, link = { discriminator = "address", address = link or "" }, nil
		count_loss("web page")
	elseif shape_type == "group" then width, height = 0, 0
	else
		style.color, style.line_width = nil, nil
		if props.w == nil or props.h == nil then width, height = 100, 100 end
		content = { discriminator = "unknown", name = shape_type }
		count_loss(shape_type == "video" and "video" or "unknown shape")
	end
	return {
		shape_id = shape_id, record_numbers = { record_number }, tldraw_shape_type = shape_type, parent_record_id = get_text(record, "parentId") or "", order_key = get_text(record, "index") or "",
		local_transform = { plane_origin_x = get_number(record, "x", 0), plane_origin_y = get_number(record, "y", 0), plane_rotation_radians = get_number(record, "rotation", 0) % (2 * math.pi) },
		shape_opacity = opacity >= 0 and opacity <= 1 and opacity or 1, is_shape_locked = record.isLocked == true, box_x = box_x, box_y = box_y, box_width = width, box_height = height, tldraw_size_scale = scale,
		item_style = style, item_content = content, item_link = link ~= "" and link or nil, tldraw_arrow = arrow, page_placement = nil, board_item = nil,
	}
end

-- Returns the outline of a shape on the board, without repeating its first corner, as arrows are drawn up to it.
local function find_outline_on_board(shape, transform)
	--: is(shape, TldrawShape); is(transform, PlaneTransform)
	--: returns(List(Point))
	local content, width, height = shape.item_content, shape.box_width, shape.box_height
	local outline = { { x = 0, y = 0 }, { x = width, y = 0 }, { x = width, y = height }, { x = 0, y = height } } --: is(outline, List(Point))
	local shape_content = content and content.discriminator == "shape" and content or nil
	if shape_content then
		if shape_content.shape == "ellipse" then
			outline = {}
			for i = 1, ELLIPSE_POINT_COUNT do
				local angle = 2 * math.pi * i / ELLIPSE_POINT_COUNT
				outline[i] = { x = width / 2 * (1 + cos(angle)), y = height / 2 * (1 + sin(angle)) }
			end
		elseif shape_content.shape == "diamond" then outline = { { x = width / 2, y = 0 }, { x = width, y = height / 2 }, { x = width / 2, y = height }, { x = 0, y = height / 2 } }
		elseif shape_content.shape == "cloud" then
			-- Without its bumps, of which there can be very many.
			outline = shape_outlines.find_shape_outline({ discriminator = "shape", shape = "stadium", text = nil, outline_mirroring = nil }, width, height) or outline
		else outline = shape_outlines.find_shape_outline(shape_content, width, height) or outline end
	end
	local outline_on_board = {} --: is(outline_on_board, List(Point))
	for i, corner in ipairs(outline) do
		local x, y = M.transform_point(transform, shape.box_x + corner.x, shape.box_y + corner.y)
		outline_on_board[i] = { x = x, y = y }
	end
	return outline_on_board
end

-- Returns where an end of an arrow is attached, on the board.
function M.find_attachment_point(arrow_transform, arrow_end, attached_shape)
	--: is(arrow_transform, PlaneTransform); is(arrow_end, TldrawArrowEnd); is(attached_shape, Optional(TldrawShape))
	--: returns(Point)
	local placement = attached_shape and attached_shape.page_placement
	local x, y = M.transform_point(arrow_transform, arrow_end.x, arrow_end.y)
	if attached_shape and placement then
		local anchor_x, anchor_y = arrow_end.is_anchor_precise and arrow_end.anchor_x or 0.5, arrow_end.is_anchor_precise and arrow_end.anchor_y or 0.5
		x, y = M.transform_point(placement.transform_to_page, attached_shape.box_x + anchor_x * attached_shape.box_width, attached_shape.box_y + anchor_y * attached_shape.box_height)
	end
	return { x = x, y = y }
end

-- The file ------------------------------------------------------------------------------------------------------

-- Returns the version of each sequence of changes to the format. Older files have another form of it.
local function read_versions(schema)
	--: is(schema, Fields)
	--: returns(Map(String, Number))
	local versions = {} --: is(versions, Map(String, Number))
	for name, version in pairs(get_fields(schema, "sequences")) do versions[name] = json_schema.number_from_json(version) or 0 end
	if schema.schemaVersion == 1 then
		versions["com.tldraw.store"] = get_number(schema, "storeVersion", 0)
		for record_type, record_version in pairs(get_fields(schema, "recordVersions")) do
			local fields = json_schema.fields_from_json(record_version) or {}
			versions["com.tldraw." .. record_type] = get_number(fields, "version", 0)
			for subtype, version in pairs(get_fields(fields, "subTypeVersions")) do versions["com.tldraw." .. record_type .. "." .. subtype] = json_schema.number_from_json(version) or 0 end
		end
	end
	return versions
end

local function sort_by_order_key(shapes)
	--: is(shapes, List(TldrawShape))
	--: returns()
	table.sort(shapes, function(a, b) if a.order_key ~= b.order_key then return a.order_key < b.order_key end return a.shape_id < b.shape_id end)
end

-- Returns what is in the file, or nil and why it can't be read. A file with newer versions than record_formats.KNOWN_VERSIONS is read as far
-- as it's understood, but can't be changed. pause_function: as pause in boards.reader.
function M.read_tldraw_file(content, pause_function)
	--: is(content, String); is(pause_function, Optional(Function({}, {})))
	--: returns(Optional(TldrawFile), Optional(String))
	local pause = pause_function or function() end
	local loss_counts = {} --: is(loss_counts, Map(String, Number))
	local function count_loss(loss_kind)
		--: is(loss_kind, String)
		--: returns()
		loss_counts[loss_kind] = (loss_counts[loss_kind] or 0) + 1
	end
	--: ImageAsset = { image_width = Number, image_height = Number, image_address = String }
	--: ArrowBinding = { bound_arrow_id = String, is_at_arrow_start = Boolean, arrow_end = TldrawArrowEnd }
	local shapes_by_id, shape_ids, pages, page_by_id = {}, {}, {}, {} --: is(shapes_by_id, Map(String, TldrawShape)); is(shape_ids, List(String)); is(pages, List(TldrawPage)); is(page_by_id, Map(String, TldrawPage))
	local all_bindings = {} --: is(all_bindings, List(TldrawBinding))
	local image_assets, bindings, asset_id_by_content = {}, {}, {} --: is(image_assets, Map(String, ImageAsset)); is(bindings, List(ArrowBinding)); is(asset_id_by_content, Map(String, String))
	local root, error_message = json_places.outline(content, { records = function(record_number, value)
		local record = json_schema.fields_from_json(value)
		local record_type, record_id = record and get_text(record, "typeName"), record and get_text(record, "id")
		if not record or not record_id then return end
		if record_type == "shape" then
			local shape = read_shape(record_number, record, count_loss, pause)
			local earlier_shape = shapes_by_id[record_id]
			if not shape then return end
			if earlier_shape then
				shape.record_numbers = earlier_shape.record_numbers
				shape.record_numbers[#shape.record_numbers + 1] = record_number
			else shape_ids[#shape_ids + 1] = record_id end
			shapes_by_id[record_id] = shape
		elseif record_type == "page" then
			page_by_id[record_id] = { page_record_id = record_id, page_order_key = get_text(record, "index") or "", page_name = get_text(record, "name") or "" }
		elseif record_type == "binding" then
			all_bindings[#all_bindings + 1] = { stored_binding_record_number = record_number, from_shape_id = get_text(record, "fromId") or "", to_shape_id = get_text(record, "toId") or "", terminal_name = get_text(get_fields(record, "props"), "terminal") }
			if record.type ~= "arrow" then return end
			local props = get_fields(record, "props")
			local anchor = get_fields(props, "normalizedAnchor")
			bindings[#bindings + 1] = { bound_arrow_id = get_text(record, "fromId") or "", is_at_arrow_start = props.terminal == "start", arrow_end = {
				x = 0, y = 0, attached_shape_id = get_text(record, "toId"), anchor_x = get_number(anchor, "x", 0.5), anchor_y = get_number(anchor, "y", 0.5),
				is_anchor_precise = props.isPrecise == true, is_drawn_inside = props.isExact == true, binding_record_number = record_number,
			} }
		elseif record_type == "asset" and record.type == "image" then
			local props = get_fields(record, "props")
			local address = get_text(props, "src") or ""
			image_assets[record_id] = { image_address = address, image_width = get_positive_number(props, "w", get_positive_number(props, "width", 1)), image_height = get_positive_number(props, "h", get_positive_number(props, "height", 1)) }
			if address ~= "" then asset_id_by_content[address] = record_id end
		end
	end }, pause)
	if not root then return nil, error_message end
	local format_version = root.fields.tldrawFileFormatVersion
	if not format_version or not root.fields.records then return nil, "it isn't a tldraw file" end
	local schema = root.fields.schema and json_schema.fields_from_json(root.fields.schema.value) or {}
	local versions, read_only_reason = read_versions(schema), nil --: is(read_only_reason, Optional(String))
	for name, version in pairs(versions) do
		if version > (record_formats.KNOWN_VERSIONS[name] or huge) then read_only_reason = "This file was made by a newer version of tldraw, whose files pdog can't write yet." end
	end
	if json_schema.number_from_json(format_version.value) ~= 1 then read_only_reason = "This file has a newer format of tldraw, which pdog can't write yet." end
	for _, page in pairs(page_by_id) do pages[#pages + 1] = page end
	local has_page_record = #pages > 0
	if not has_page_record then pages[1] = { page_record_id = DEFAULT_PAGE_ID, page_order_key = "a1", page_name = "Page 1" } end
	table.sort(pages, function(a, b) if a.page_order_key ~= b.page_order_key then return a.page_order_key < b.page_order_key end return a.page_record_id < b.page_record_id end)

	for _, binding in ipairs(bindings) do
		local arrow_shape = shapes_by_id[binding.bound_arrow_id]
		local arrow = arrow_shape and arrow_shape.tldraw_arrow
		if arrow then
			local arrow_end = binding.is_at_arrow_start and arrow.arrow_start_end or arrow.arrow_target_end
			binding.arrow_end.x, binding.arrow_end.y = arrow_end.x, arrow_end.y
			if binding.is_at_arrow_start then arrow.arrow_start_end = binding.arrow_end else arrow.arrow_target_end = binding.arrow_end end
		end
	end

	-- From the pages on, so that shapes in a circle are never reached.
	local children_by_parent_id, shape_ids_by_parent_id = {}, {} --: is(children_by_parent_id, Map(String, List(TldrawShape))); is(shape_ids_by_parent_id, Map(String, List(String)))
	for _, shape_id in ipairs(shape_ids) do
		local shape = shapes_by_id[shape_id]
		if shape then
			local children = children_by_parent_id[shape.parent_record_id] or {}
			children_by_parent_id[shape.parent_record_id], children[#children + 1] = children, shape
		end
	end
	for parent_id, children in pairs(children_by_parent_id) do
		sort_by_order_key(children)
		local child_ids = {} --: is(child_ids, List(String))
		for i, child in ipairs(children) do child_ids[i] = child.shape_id end
		shape_ids_by_parent_id[parent_id] = child_ids
		pause()
	end
	local placed_shapes, pending_shapes = {}, {} --: is(placed_shapes, List(TldrawShape)); is(pending_shapes, List(TldrawShape))
	local function push_children(parent_id, get_placement)
		--: is(parent_id, String); is(get_placement, Function({ TldrawShape }, { TldrawPlacement }))
		--: returns()
		local children = children_by_parent_id[parent_id] or {}
		for i = #children, 1, -1 do
			local child = children[i]
			if child then
				child.page_placement = get_placement(child)
				pending_shapes[#pending_shapes + 1] = child
			end
		end
	end
	for page_number = #pages, 1, -1 do
		local page = pages[page_number]
		if page then
			push_children(page.page_record_id, function(child)
				return { transform_to_page = child.local_transform, accumulated_opacity = child.shape_opacity, is_locked_with_parents = child.is_shape_locked, group_item_ids = {}, frame_item_id = nil, containing_page_record_id = page.page_record_id, group_nesting_depth = 1 }
			end)
		end
	end
	while #pending_shapes > 0 do
		pause()
		local shape = table.remove(pending_shapes)
		local placement = shape and shape.page_placement
		if not shape or not placement then break end
		placed_shapes[#placed_shapes + 1] = shape
		local own_item_id, group_item_ids, frame_item_id = shape.shape_id:sub(#SHAPE_ID_PREFIX + 1), placement.group_item_ids, placement.frame_item_id
		if shape.tldraw_shape_type == "frame" then group_item_ids, frame_item_id = {}, own_item_id
		elseif shape.tldraw_shape_type == "group" then
			if #group_item_ids < MAX_GROUP_DEPTH then group_item_ids = { own_item_id, unpack(group_item_ids) } else count_loss("deep group") end
		end
		push_children(shape.shape_id, function(child)
			return { transform_to_page = M.combine_transforms(placement.transform_to_page, child.local_transform), accumulated_opacity = placement.accumulated_opacity * child.shape_opacity, is_locked_with_parents = placement.is_locked_with_parents or child.is_shape_locked,
				group_item_ids = group_item_ids, frame_item_id = frame_item_id, containing_page_record_id = placement.containing_page_record_id, group_nesting_depth = placement.group_nesting_depth + 1 }
		end)
	end
	for _ = #placed_shapes + 1, #shape_ids do count_loss("shape without page") end

	local items, outline_by_shape_id = {}, {} --: is(items, List(boards.Item)); is(outline_by_shape_id, Map(String, List(Point)))
	local function find_item_id_to_connect(arrow_end)
		--: is(arrow_end, TldrawArrowEnd)
		--: returns(Optional(String))
		local attached_shape = shapes_by_id[arrow_end.attached_shape_id or ""]
		return attached_shape and attached_shape.page_placement and attached_shape.item_content and attached_shape.shape_id:sub(#SHAPE_ID_PREFIX + 1) or nil
	end
	local function create_arrow_rectangle(shape, placement, arrow, line)
		--: is(shape, TldrawShape); is(placement, TldrawPlacement); is(arrow, TldrawArrow); is(line, boards.Line)
		--: returns(boards.RotatedRectangle)
		local function create_end_geometry(arrow_end, has_arrowhead)
			--: is(arrow_end, TldrawArrowEnd); is(has_arrowhead, Boolean)
			--: returns(arrow_geometry.ArrowEndGeometry)
			local attached_shape = shapes_by_id[arrow_end.attached_shape_id or ""]
			local attached_placement, outline, gap_length = attached_shape and attached_shape.page_placement, nil, 0 --: is(outline, Optional(List(Point)))
			if attached_shape and attached_placement and attached_shape.item_content and not arrow_end.is_drawn_inside then
				outline = outline_by_shape_id[attached_shape.shape_id] or find_outline_on_board(attached_shape, attached_placement.transform_to_page)
				outline_by_shape_id[attached_shape.shape_id] = outline
				local is_outlined = attached_shape.tldraw_shape_type == "geo" or attached_shape.tldraw_shape_type == "draw" or attached_shape.tldraw_shape_type == "line"
				if has_arrowhead then gap_length = ARROW_GAP * shape.tldraw_size_scale + (shape.item_style.line_width or 0) / 2 + (is_outlined and attached_shape.item_style.line_width or 0) / 2 end
			end
			return { attachment_point = M.find_attachment_point(placement.transform_to_page, arrow_end, attached_shape), shape_outline = outline, gap_length = gap_length }
		end
		local start_geometry, end_geometry = create_end_geometry(arrow.arrow_start_end, arrow.has_start_arrowhead), create_end_geometry(arrow.arrow_target_end, arrow.has_target_arrowhead)
		local points, right_angled_middle = nil, arrow.right_angled_middle --: is(points, Optional(List(Point)))
		if right_angled_middle then
			local function create_box(geometry)
				--: is(geometry, arrow_geometry.ArrowEndGeometry)
				--: returns(arrow_geometry.ArrowEndBox)
				local box = dependent_edits.boxed(geometry.shape_outline or { geometry.attachment_point })
				return { box_left = box.x, box_top = box.y, box_right = box.x + box.width, box_bottom = box.y + box.height }
			end
			points = arrow_geometry.find_right_angled_arrow_points(start_geometry.attachment_point, end_geometry.attachment_point, create_box(start_geometry), create_box(end_geometry), right_angled_middle, start_geometry.gap_length, end_geometry.gap_length)
			line.is_square = points ~= nil
			if not points then count_loss("right-angled arrow") end
		end
		local bend = not right_angled_middle and math.abs(arrow.arrow_bend) >= MIN_ARROW_BEND * shape.tldraw_size_scale and arrow.arrow_bend or 0
		points = points or arrow_geometry.find_arrow_points(start_geometry, end_geometry, -bend, MIN_ARROW_LENGTH * shape.tldraw_size_scale)
		if #points == 3 then line.is_circular_arc = true end
		line.source_end.connected_item_id, line.target_end.connected_item_id = find_item_id_to_connect(arrow.arrow_start_end), find_item_id_to_connect(arrow.arrow_target_end)
		line.source_end.is_aimed = line.source_end.connected_item_id ~= nil and not arrow.arrow_start_end.is_anchor_precise and not arrow.arrow_start_end.is_drawn_inside
		line.target_end.is_aimed = line.target_end.connected_item_id ~= nil and not arrow.arrow_target_end.is_anchor_precise and not arrow.arrow_target_end.is_drawn_inside
		local rectangle, relative_points = dependent_edits.boxed(points)
		line.relative_points = relative_points
		return rectangle
	end
	for _, shape in ipairs(placed_shapes) do
		pause()
		local item_content, placement, style, arrow = shape.item_content, shape.page_placement, shape.item_style, shape.tldraw_arrow
		if not item_content or not placement then continue end
		local rectangle = rectangle_from_box(placement.transform_to_page, shape.box_x, shape.box_y, shape.box_width, shape.box_height)
		if item_content.discriminator == "line" and arrow then rectangle = create_arrow_rectangle(shape, placement, arrow, item_content)
		elseif item_content.discriminator == "picture" then
			local asset, crop = image_assets[item_content.address or ""], item_content.crop
			local is_embedded = asset ~= nil and asset.image_address:find("^data:image/") ~= nil
			item_content.address = asset and is_embedded and asset.image_address or nil
			if not is_embedded then count_loss(asset and asset.image_address ~= "" and "image on the web" or "missing image") end
			if crop and asset then
				local image_width, image_height = asset.image_width, asset.image_height
				item_content.crop = { x = crop.x * image_width, y = crop.y * image_height, width = crop.width * image_width, height = crop.height * image_height, of_width = image_width, of_height = image_height }
			end
		else end
		local opacity = placement.accumulated_opacity * (style.opacity or 1)
		style.opacity = opacity < 1 and opacity or nil
		local frame = shapes_by_id[SHAPE_ID_PREFIX .. (placement.frame_item_id or "")]
		local frame_item = frame and frame.board_item
		if frame_item and frame_item.rectangle.turned_radians == 0 then
			local frame_rectangle = frame_item.rectangle
			if rectangle.x < frame_rectangle.x - 1 or rectangle.y < frame_rectangle.y - 1 or rectangle.x + rectangle.width > frame_rectangle.x + frame_rectangle.width + 1 or rectangle.y + rectangle.height > frame_rectangle.y + frame_rectangle.height + 1 then count_loss("cut off by frame") end
		end
		local item = { id = shape.shape_id:sub(#SHAPE_ID_PREFIX + 1), rectangle = rectangle, style = style, content = item_content,
			metadata = { groups = placement.group_item_ids, frame = placement.frame_item_id, link = shape.item_link, is_locked = placement.is_locked_with_parents, containing_board_page_id = placement.containing_page_record_id } } --: is(item, boards.Item)
		shape.board_item, items[#items + 1] = item, item
	end

	local board_pages, display_losses, display_differences = {}, {}, {} --: is(board_pages, List(boards.BoardPage)); is(display_losses, List(results.DataLoss)); is(display_differences, List(results.DataLoss))
	for i, page in ipairs(pages) do board_pages[i] = { board_page_id = page.page_record_id, board_page_name = page.page_name } end
	for _, kind in ipairs(DISPLAY_LOSS_KINDS) do
		local count = loss_counts[kind.loss_kind]
		if count then
			local description = kind.is_uncountable and kind.plural_loss_description or count == 1 and "1 " .. kind.singular_loss_description or ("%d %s"):format(count, kind.plural_loss_description)
			local loss = { recognized_cause = nil, lost_item_description = description, identifying_content = nil, reason = kind.loss_reason, changes_missing_since_unix_seconds = nil } --: is(loss, results.DataLoss)
			if kind.is_item_still_shown then display_differences[#display_differences + 1] = loss else display_losses[#display_losses + 1] = loss end
		end
	end
	local linkable_item_kinds = {} --: is(linkable_item_kinds, List(String))
	if record_formats.has_shape_field(versions, "geo", "url") then linkable_item_kinds[#linkable_item_kinds + 1] = "shape" end
	if record_formats.has_shape_field(versions, "image", "url") then linkable_item_kinds[#linkable_item_kinds + 1] = "picture" end
	if record_formats.has_rich_text(versions, "text") then linkable_item_kinds[#linkable_item_kinds + 1] = "text" end
	local supported_features, is_feature_missing = {}, {
		locked = record_formats.get_format_version(versions, "com.tldraw.shape") < 1, links = #linkable_item_kinds == 0, label_text_color = not record_formats.has_shape_field(versions, "geo", "labelColor"),
		vertical_text_align = not record_formats.has_shape_field(versions, "geo", "verticalAlign"),
	} --: is(supported_features, List(String)); is(is_feature_missing, Map(String, Boolean))
	for _, feature in ipairs(ALL_SUPPORTED_FEATURES) do if not is_feature_missing[feature] then supported_features[#supported_features + 1] = feature end end
	local board = {
		items = items, supported_features = supported_features, background = nil, board_pages = board_pages, display_losses = display_losses, display_differences = display_differences, shape_text_padding = tldraw_styles.SHAPE_TEXT_PADDING,
		storage_limits = tldraw_styles.create_tldraw_storage_limits(record_formats.can_shape_have_scale(versions, "geo"), linkable_item_kinds), read_only_reason = read_only_reason,
	} --: is(board, boards.Board)
	return { json_root = root, parsed_board = board, shapes_by_id = shapes_by_id, shape_ids_by_parent_id = shape_ids_by_parent_id, tldraw_bindings = all_bindings, tldraw_pages = pages, has_page_record = has_page_record, format_versions = versions, asset_id_by_content = asset_id_by_content }, nil
end

return M
