-- Items of a board (boards.board) on the clipboard, and on their way to another board, which may be of another kind.
--
--   copying.TYPE: the type under which they're offered to this program: a Board with only them, as boards.board_codec writes it. What an item has that no Board says, such as Excalidraw's hand-drawn look, isn't copied;
--     a duplicate doesn't have it either
--   copying.write(board) -> the text of that type. copying.read(text) -> the Board, or nil if it isn't one
--   copying.text_of(board) -> the texts on it, for other programs, or nil if it has none
--   copying.fit(source, board, new_id, x, y, letters) -> the edits that add the items of source to board, their ids, and how many were left out
--     x, y: where the middle of all of them is afterwards. letters: the size of a text that has none, where the board wants one
--     What the board can't have (its holds) is left out, or loses what it can't keep: a shape with a text becomes that text, a turned item is upright. Lines hold on to the copies, as changing.copies has it
--     Colors stay between boards that both have fills or both have none: where there are none, as in JSON Canvas, the color is that of the whole card, and the black of a line would make a black card
local boards = require("boards.board")
local circular_arcs = require("boards.circular_arcs")
local board_codec = require("boards.board_codec")
local carried = require("web.codec")
local changing = require("boards.dependent_edits")
local json = require("web.json")
local painting = require("boards.item_renderer")
local saved_board = require("boards.saved_board")

local M = {}

--: local Board = boards.Board
--: local Item = boards.Item
--: local Edit = boards.Edit

M.TYPE = "application/x-pdog-board"
-- In units of the board: what a card is larger than the text in it.
local CARD_EDGE = 32

local kind = board_codec.Board(carried.DATA_ONLY_ENDPOINT)

function M.write(board)
	--: is(board, Board)
	--: returns(String)
	return saved_board.write_text(kind.write(board, ""))
end

function M.read(text)
	--: is(text, String)
	--: returns(Optional(Board))
	local worked, board = pcall(function() return kind.read(saved_board.from_saved(json.parse(text) or error("no JSON", 0))) end)
	return worked and board or nil
end

function M.text_from_board(board)
	--: is(board, Board)
	--: returns(Optional(String))
	local out = {} --: is(out, List(String))
	for _, one in ipairs(board.items) do
		local what, text = one.content, nil --: is(text, Optional(String))
		if what.discriminator == "text" or what.discriminator == "group" then text = what.text elseif what.discriminator == "shape" or what.discriminator == "line" then text = what.text elseif what.discriminator == "address" or what.discriminator == "file" then text = what.address else end
		if text and text ~= "" then out[#out + 1] = text end
	end
	return out[1] and table.concat(out, "\n") or nil
end

-- The item as this board can have it, or nil.
local function suited(item, board, letters, has_colors)
	--: is(item, Item); is(board, Board); is(letters, Number); is(has_colors, Boolean)
	--: returns(Optional(Item))
	local function can(name)
		--: is(name, String)
		--: returns(Boolean)
		return boards.supports_feature(board, name)
	end
	local what, look, own, place = item.content, item.style, item.metadata, item.rectangle
	local new = what --: is(new, boards.ItemContent)
	if not can(what.discriminator) or what.discriminator == "unknown" then
		local shape = what.discriminator == "shape" and what or nil
		local words = shape and shape.text
		if not words or words == "" or not can("text") then return nil end
		new = { discriminator = "text", text = words, is_markdown = false, is_wrapped = true }
	else end
	local text, size, width, height = new.discriminator == "text" and new or nil, look.text_size, place.width, place.height
	if text then
		-- A board without sizes of letters has cards, whose text is Markdown.
		local is_card = not can("text_size")
		if is_card and not text.is_markdown then width, height = width + CARD_EDGE, height + CARD_EDGE end
		new = { discriminator = "text", text = text.text, is_markdown = is_card, is_wrapped = is_card or text.is_wrapped }
		size = size or letters
	end
	local shape = new.discriminator == "shape" and new or nil
	local color, line_width = look.color, look.line_width
	if shape then
		local is_kind_supported = can("all shape kinds") or shape.shape == "ellipse" or shape.shape == "diamond"
		-- A sticky note has no outline, and its color is that of its fill.
		if shape.shape == "sticky_note" and not is_kind_supported then color, line_width = look.label_text_color or look.fill, 1 end
		new = { discriminator = "shape", shape = is_kind_supported and shape.shape or "rectangle", text = can("shape text") and shape.text or nil, outline_mirroring = is_kind_supported and shape.outline_mirroring or nil }
	end
	local is_rounded, line = look.is_rounded, new.discriminator == "line" and new or nil
	if line and line.is_circular_arc and not can("circular arcs") then
		local corners = boards.copy_line(line)
		corners.is_circular_arc, is_rounded = nil, true
		new = corners
	elseif line and not line.is_circular_arc and #line.relative_points > 2 and not can("line corners") then
		-- An arc through the middle of the line.
		local first, middle, last = line.relative_points[1], line.relative_points[math.floor(#line.relative_points / 2) + 1], line.relative_points[#line.relative_points]
		if first and middle and last then
			local absolute_points = {} --: is(absolute_points, List(boards.Point))
			for i, point in ipairs({ first, circular_arcs.find_arc_middle(first, last, circular_arcs.measure_arc_bulge(first, middle, last)), last }) do absolute_points[i] = { x = place.x + point.x, y = place.y + point.y } end
			local rectangle, relative_points = changing.boxed(absolute_points)
			local arc = boards.copy_line(line)
			arc.relative_points, arc.is_square, arc.is_circular_arc = relative_points, false, true
			new, place, width, height = arc, rectangle, rectangle.width, rectangle.height
		end
	else end
	local groups = {} --: is(groups, List(String))
	return { id = item.id, rectangle = { x = place.x, y = place.y, width = width, height = height, turned_radians = can("turned") and place.turned_radians or 0 }, content = new,
		style = { color = has_colors and can("color") and color or nil, fill = can("fill") and look.fill or nil, line_width = can("line_width") and line_width or nil, opacity = can("opacity") and look.opacity or nil, text_size = can("text_size") and size or nil,
			dash = can("dash") and look.dash or nil, align = can("align") and look.align or nil, is_rounded = can("is_rounded") and is_rounded,
			label_text_color = can("label_text_color") and look.label_text_color or nil, vertical_text_align = can("vertical_text_align") and look.vertical_text_align or nil },
		metadata = { groups = can("groups") and own.groups or groups, frame = can("frames") and own.frame or nil, link = can("links") and own.link or nil, is_locked = can("locked") and own.is_locked } }
end

function M.fit(source, board, new_id, x, y, letters)
	--: is(source, Board); is(board, Board); is(new_id, Function({}, { String })); is(x, Number); is(y, Number); is(letters, Number)
	--: returns(List(Edit), List(String), Number)
	local items, ids, none = {}, {}, {} --: is(items, List(Item)); is(ids, List(String)); is(none, List(Edit))
	local has_colors = boards.supports_feature(source, "fill") == boards.supports_feature(board, "fill")
	for _, one in ipairs(source.items) do
		local new = suited(one, board, letters, has_colors)
		if new then items[#items + 1], ids[#ids + 1] = new, new.id end
	end
	local from = { items = items, supported_features = board.supported_features, background = nil } --: is(from, Board)
	local box = painting.find_bounding_box(from)
	if not box then return none, {}, #source.items end
	-- Whole units: a JSON Canvas has no others.
	local dx, dy = math.floor(x - box.x - box.w / 2 + 0.5), math.floor(y - box.y - box.h / 2 + 0.5)
	local edits, new = changing.copies(from, ids, new_id, dx, dy)
	local is_new = {} --: is(is_new, Set(String))
	for _, id in ipairs(new) do is_new[id] = true end
	for _, edit in ipairs(edits) do
		local item = edit.discriminator == "add" and edit.item or nil
		if not item then continue end
		local own, is = item.metadata, item.content.discriminator
		-- A frame that didn't come along is on another board, or elsewhere: it belongs to the one that it lies in now.
		if own.frame and not is_new[own.frame] or not own.frame and is ~= "group" and is ~= "line" then
			local new_metadata = boards.copy_item_metadata(own)
			new_metadata.frame = changing.frame_at(board, item.rectangle, nil)
			item.metadata = new_metadata
		end
	end
	return edits, new, #source.items - #new
end

return M
