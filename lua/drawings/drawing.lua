-- What is drawn over something with a width and a height, such as an image: a board (boards.board) in units of what is drawn on, whose
-- items stay objects until they become part of it.
local boards = require("boards.board")
local board_codec = require("boards.board_codec")
local codec = require("web.codec")
local dependent_edits = require("boards.dependent_edits")
local chooser = require("ui.chooser")
local clipboard = require("drawings.clipboard")
local json = require("web.json")
local style_sheets = require("ui.style_sheets")
local zoomable_plane = require("ui.zoomable_plane")
local saved_board = require("boards.saved_board")
local json_validation = require("web.json_validation")

local M = {}

local abs, max, min = math.abs, math.max, math.min

--: local Json = json.Json
--: local Item = boards.Item
--: local Edit = boards.Edit
-- id: that of the action that selects the tool. usage_hint: instructions for the user.
-- press(key): returns whether the tool used the key, before it means anything else in the window.
-- is_active_after_undo: undo doesn't end the tool, because each use of it is one step.
-- yields_escape: Escape only ends the tool if nothing in the view has a use for that key.
-- finish(): ends the tool and keeps the changes.
-- cancel_current_operation(): returns whether there was one. Earlier changes are kept.
local DrawingTool = {} --: is_interface(DrawingTool)
DrawingTool.id = {} --: is_interface_field(DrawingTool.id, String)
DrawingTool.usage_hint = {} --: is_interface_field(DrawingTool.usage_hint, String)
DrawingTool.is_active_after_undo = {} --: is_interface_field(DrawingTool.is_active_after_undo, Optional(Boolean))
DrawingTool.yields_escape = {} --: is_interface_field(DrawingTool.yields_escape, Optional(Boolean))
DrawingTool.press = {} --: is_interface_field(DrawingTool.press, Optional(Function({ String }, { Boolean })))
function DrawingTool.activate()
	--: returns()
end
function DrawingTool.finish()
	--: returns()
end
function DrawingTool.cancel_current_operation()
	--: returns(Boolean)
end
-- (label, text, area, callback): asks the user to edit the text. area: where the text is going to be, in units of the plane; nil: nowhere.
--: TextPrompt = Function({ String, String, Optional(zoomable_plane.PlaneArea), Function({ String }, {}) }, {})
-- change_line_width_by_steps(step_count): takes a wider one of LINE_WIDTHS, or a thinner one if step_count is negative.
-- create_overlay(width): what is seen over a plane of this width.
-- list_choosers(): for the colors and the line width of what is selected, and of what is drawn next.
-- serialize_state(): the settings of the tools, for ImageDrawingOptions.saved_state.
-- list_item_bounds(): in units of the plane, including the width of the lines.
-- handle_held_key(id, is_down, input): is called when a key that may be held for a drag goes down or up. Returns whether it was used.
local ImageDrawing = {} --: is_interface(ImageDrawing)
ImageDrawing.tools = {} --: is_interface_field(ImageDrawing.tools, List(DrawingTool))
ImageDrawing.clipboard = {} --: is_interface_field(ImageDrawing.clipboard, clipboard.DrawingClipboard)
function ImageDrawing.create_overlay(plane_width)
	--: is(plane_width, Number)
	--: returns(zoomable_plane.PlaneOverlay)
end
function ImageDrawing.list_choosers()
	--: returns(List(chooser.Chooser))
end
function ImageDrawing.change_line_width_by_steps(step_count)
	--: is(step_count, Number)
	--: returns()
end
function ImageDrawing.serialize_state()
	--: returns(Json)
end
function ImageDrawing.is_tool_active()
	--: returns(Boolean)
end
function ImageDrawing.is_selection_tool_active()
	--: returns(Boolean)
end
function ImageDrawing.has_selection()
	--: returns(Boolean)
end
function ImageDrawing.select_all()
	--: returns()
end
function ImageDrawing.duplicate_selection()
	--: returns()
end
function ImageDrawing.list_item_bounds()
	--: returns(List(zoomable_plane.PlaneArea))
end
function ImageDrawing.handle_held_key(key_id, is_down, input)
	--: is(key_id, String); is(is_down, Boolean); is(input, Optional(String))
	--: returns(Boolean)
end
-- (text, text_size) -> width, height.
--: TextMeasurer = Function({ String, Number }, { Number, Number })
--: ReversibleEdits = { redo_edits = List(Edit), undo_edits = List(Edit) }

-- The font size of a text, relative to the line width that is chosen for it.
M.TEXT_SIZE_PER_LINE_WIDTH = 6
-- The widths that the user can choose, in units of the board.
local LINE_WIDTHS = { 1, 2, 4, 8, 16, 32, 64 } --: is(LINE_WIDTHS, List(Number))
M.LINE_WIDTHS = LINE_WIDTHS

local SUPPORTED_FEATURES = { "text", "shape", "stroke", "line", "turned", "free ends", "shape text", "line corners", "circular arcs", "all shape kinds", "label_text_color", "vertical_text_align", "groups", "order", "color", "fill", "line_width", "opacity", "text_size", "dash", "align", "is_rounded" } --: is(SUPPORTED_FEATURES, List(String))

function M.create_board(items)
	--: is(items, List(Item))
	--: returns(boards.Board)
	return { items = items, supported_features = SUPPORTED_FEATURES, background = nil }
end

local item_codec, edit_codec = board_codec.Item(codec.DATA_ONLY_ENDPOINT), board_codec.Edit(codec.DATA_ONLY_ENDPOINT)
function M.serialize_items(items)
	--: is(items, List(Item))
	--: returns(Json)
	local out = {} --: is(out, List(Json))
	for _, item in ipairs(items) do out[#out + 1] = saved_board.to_saved(item_codec.write(item, "")) end
	return { discriminator = "list", items = out }
end
function M.parse_items(value)
	--: is(value, Optional(Json))
	--: returns(List(Item))
	local items = {} --: is(items, List(Item))
	for index, json_item in ipairs(json_validation.expect_items(value)) do items[index] = item_codec.read(saved_board.from_saved(json_item)) end
	return items
end
function M.serialize_edits(edits)
	--: is(edits, List(Edit))
	--: returns(Json)
	local out = {} --: is(out, List(Json))
	for _, edit in ipairs(edits) do out[#out + 1] = saved_board.to_saved(edit_codec.write(edit, "")) end
	return { discriminator = "list", items = out }
end
function M.parse_edits(value)
	--: is(value, Optional(Json))
	--: returns(List(Edit))
	local edits = {} --: is(edits, List(Edit))
	for index, json_edit in ipairs(json_validation.expect_items(value)) do edits[index] = edit_codec.read(saved_board.from_saved(json_edit)) end
	return edits
end

-- The format from before boards ---------------------------------------------------------------------------------

-- Reads a shape as earlier versions of the program saved it. Its fields:
--   id: a number. is: "pen", "rectangle", "ellipse", "arrow" or "text". text: that of a text.
--   points: x1, y1, x2, y2, ...: the way of the pointer, two opposite corners, the start and the tip, or the top left corner.
--   stroke, fill: 0xAARRGGBB. A fill without alpha means none.
--   size: the line width. Lines lay inside of the corners. The font size of a text is TEXT_SIZE_PER_LINE_WIDTH times as large.

local function item_from_legacy_shape(value, measure)
	--: is(value, Optional(Json)); is(measure, TextMeasurer)
	--: returns(Item)
	local fields, points = json_validation.expect_fields(value), {} --: is(points, List(boards.Point))
	local items, shape_kind, line_width, fill, text = json_validation.expect_items(fields.points), json_validation.expect_text(fields.is), json_validation.expect_number(fields.size), json_validation.expect_number(fields.fill), json_validation.expect_text(fields.text)
	for index = 1, #items - 1, 2 do points[#points + 1] = { x = json_validation.expect_number(items[index]), y = json_validation.expect_number(items[index + 1]) } end
	local first_point, second_point = points[1], points[2]
	if not first_point then json_validation.reject("a shape") end
	local start = first_point or { x = 0, y = 0 }
	local stop = second_point or start
	local rectangle, relative_points = dependent_edits.boxed(points) --: is(rectangle, boards.RotatedRectangle)
	local content = nil --: is(content, Optional(boards.ItemContent))
	local style = { color = style_sheets.format_hex_color(json_validation.expect_number(fields.stroke)), fill = nil, line_width = line_width, opacity = nil, text_size = nil, dash = nil, align = nil, is_rounded = false } --: is(style, boards.ItemStyle)
	if shape_kind == "pen" then content = { discriminator = "stroke", relative_points = relative_points, is_free = false }
	elseif shape_kind == "rectangle" or shape_kind == "ellipse" then
		local width, height = abs(start.x - stop.x), abs(start.y - stop.y)
		-- In a board, the middle of the line is on the edge.
		local inset = min(line_width, width, height) / 2
		rectangle = { x = min(start.x, stop.x) + inset, y = min(start.y, stop.y) + inset, width = max(0, width - 2 * inset), height = max(0, height - 2 * inset), turned_radians = 0 }
		content = { discriminator = "shape", shape = shape_kind == "ellipse" and "ellipse" or "rectangle", text = nil }
		style.fill = fill >= 2 ^ 24 and style_sheets.format_hex_color(fill) or nil
	elseif shape_kind == "arrow" and second_point then
		content = { discriminator = "line", relative_points = relative_points, source_end = { connected_item_id = nil, has_arrow = false, is_aimed = false }, target_end = { connected_item_id = nil, has_arrow = true, is_aimed = false }, text = nil, is_square = false }
	elseif shape_kind == "text" then
		local text_size = line_width * M.TEXT_SIZE_PER_LINE_WIDTH
		local width, height = measure(text, text_size)
		rectangle = { x = start.x, y = start.y, width = width, height = height, turned_radians = 0 }
		style.text_size, style.line_width = text_size, nil
		content = { discriminator = "text", text = text, is_markdown = false, is_wrapped = false }
	end
	if not content then json_validation.reject("a shape") end
	return { id = ("shape %d"):format(json_validation.expect_number(fields.id)), rectangle = rectangle, style = style, metadata = { groups = {}, frame = nil, link = nil, is_locked = false }, content = content or { discriminator = "unknown", name = shape_kind } }
end

function M.parse_legacy_shapes(value, measure)
	--: is(value, Optional(Json)); is(measure, TextMeasurer)
	--: returns(List(Item))
	local items = {} --: is(items, List(Item))
	for _, shape in ipairs(json_validation.expect_items(value)) do items[#items + 1] = item_from_legacy_shape(shape, measure) end
	return items
end

-- Reads the edits of a saved change: `from` and `to` are the shapes before and after it.
function M.parse_legacy_change(value, measure)
	--: is(value, Optional(Json)); is(measure, TextMeasurer)
	--: returns(ReversibleEdits)
	local fields = json_validation.expect_fields(value)
	local function create_edits(old_shapes, new_shapes)
		--: is(old_shapes, Optional(Json)); is(new_shapes, Optional(Json))
		--: returns(List(Edit))
		local resulting_edits, old_items_by_id = {}, {} --: is(resulting_edits, List(Edit)); is(old_items_by_id, Map(String, Item))
		for _, shape in ipairs(json_validation.expect_items(old_shapes)) do
			local item = item_from_legacy_shape(json_validation.expect_fields(shape).shape, measure)
			old_items_by_id[item.id] = item
		end
		-- What was only changed keeps its place in the stacking order.
		for _, shape in ipairs(json_validation.expect_items(new_shapes)) do
			local item = item_from_legacy_shape(json_validation.expect_fields(shape).shape, measure)
			if old_items_by_id[item.id] then
				old_items_by_id[item.id] = nil
				resulting_edits[#resulting_edits + 1] = { discriminator = "place", id = item.id, rectangle = item.rectangle }
				resulting_edits[#resulting_edits + 1] = { discriminator = "what", id = item.id, content = item.content }
				resulting_edits[#resulting_edits + 1] = { discriminator = "look", id = item.id, style = item.style }
			else resulting_edits[#resulting_edits + 1] = { discriminator = "add", item = item, above_item_id = nil } end
		end
		for id in pairs(old_items_by_id) do resulting_edits[#resulting_edits + 1] = { discriminator = "remove", id = id } end
		return resulting_edits
	end
	return { redo_edits = create_edits(fields.from, fields.to), undo_edits = create_edits(fields.to, fields.from) }
end

-- Returns the one of LINE_WIDTHS that suits something of this size.
function M.choose_line_width(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(Number)
	local chosen_width = 1
	for _, line_width in ipairs(LINE_WIDTHS) do if line_width <= max(2, max(width, height) / 250) then chosen_width = line_width end end
	return chosen_width
end

M.DrawingTool = DrawingTool
M.ImageDrawing = ImageDrawing

return M
