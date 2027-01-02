-- The data model of a board (also called a canvas or whiteboard): items on a plane, and lines between them. docs/boards.md has the
-- reasons for this design.
--
-- Boards, items and edits are plain data that can be converted to JSON. Don't modify a board: change() returns a new one that shares
-- items with the old one, and numbers() caches its result for each board.
--
-- Lengths are in pixels at 100 % zoom. x increases to the right and y downwards. Both can be negative.
local results = require("results")
local weak = require("web.weak_map")

local M = {}

-- x, y, width, height: The rectangle before it's rotated; x and y are its top left corner.
-- turned_radians: Clockwise rotation around its center.
--: RotatedRectangle = { x = Number, y = Number, width = Number, height = Number, turned_radians = Number }
--: Point = { x = Number, y = Number }
--: Dash = OneOf("dashed", "dotted")
--: Align = OneOf("left", "center", "right")
-- nil means unspecified, so the renderer uses its default. For fill that is no fill, and for dash a solid line.
-- color: Of lines and text. color and fill are "#rrggbb" or a name such as "red". Values from a file aren't validated.
-- opacity: From 0 to 1.
-- text_size: Font size.
-- label_text_color: Of the text in a shape or on a line. nil: the same as color.
-- vertical_text_align: Of the text in a shape. nil: in the middle.
--: VerticalTextAlign = OneOf("top", "bottom")
--: ItemStyle = { color = Optional(String), fill = Optional(String), line_width = Optional(Number), opacity = Optional(Number), text_size = Optional(Number), dash = Optional(Dash), align = Optional(Align), is_rounded = Boolean, label_text_color = Optional(String), vertical_text_align = Optional(VerticalTextAlign) }
-- groups: Ids of the groups that contain the item, innermost first. Items in the same group are selected and moved together.
-- frame: Id of the "group" item that contains this item. If the board doesn't support "frames", this is nil, and a "group" item
--   contains the items that lie completely inside its rectangle, except lines.
-- link: Address that is opened by double-clicking the item. Files and web pages open their own address instead.
-- containing_board_page_id: The page that the item is on, one of Board.board_pages. nil if the board has no pages.
--: ItemMetadata = { groups = List(String), frame = Optional(String), link = Optional(results.Content(String)), is_locked = Boolean, containing_board_page_id = Optional(String) }
-- "stadium": a rectangle whose two shorter sides are semicircles. "parallelogram_right", "parallelogram_left": its upper side is shifted
-- to that side. "crossed_box", "checked_box": a rectangle with a cross or a check mark in it. "sticky_note": a filled rectangle without an
-- outline; its color and fill are the same. boards.shape_outlines has the outlines.
--: ShapeKind = OneOf("rectangle", "ellipse", "diamond", "triangle", "pentagon", "hexagon", "octagon", "star", "cloud", "heart", "stadium", "trapezoid", "parallelogram_right", "parallelogram_left", "arrow_left", "arrow_right", "arrow_up", "arrow_down", "crossed_box", "checked_box", "sticky_note")
-- is_markdown: The text is Markdown instead of plain text.
-- is_wrapped: The width is fixed and lines are wrapped to fit.
--: Text = { discriminator = "text", text = results.Content(String), is_markdown = Boolean, is_wrapped = Boolean }
-- text: Text inside the shape, or nil if it has none.
-- outline_mirroring: How the outline is mirrored. The text isn't. nil: not at all.
--: OutlineMirroring = OneOf("horizontal", "vertical", "both")
--: Shape = { discriminator = "shape", shape = ShapeKind, text = Optional(results.Content(String)), outline_mirroring = Optional(OutlineMirroring) }
-- A file that is shown on the board.
-- address: Path of the file as written in the board's file.
-- subpath: Heading or block within the file, in the notation of the app that wrote it, without the leading "#". nil: the whole file.
--: FileThere = { discriminator = "file", address = results.Content(String), subpath = Optional(results.Content(String)) }
-- A web page. address: Its URL.
--: Address = { discriminator = "address", address = results.Content(String) }
-- A frame around other items; see ItemMetadata.frame. text: Its name, or "" if it has none.
--: Group = { discriminator = "group", text = results.Content(String) }
-- The visible part of an image, in pixels of the image.
-- of_width, of_height: Size of the whole image.
--: Crop = { x = Number, y = Number, width = Number, height = Number, of_width = Number, of_height = Number }
-- address: The image as a data: URL, or nil if the board's file doesn't contain it.
-- crop: nil if the whole image is visible.
-- is_mirrored_across: Mirrored horizontally. is_mirrored_down: Mirrored vertically.
--: Picture = { discriminator = "picture", address = Optional(results.Content(String)), crop = Optional(Crop), is_mirrored_across = Boolean, is_mirrored_down = Boolean }
-- relative_points: Relative to the top left corner of the item's rectangle, which is the bounding box of the points.
-- is_free: Whether this is what Excalidraw calls "freedraw", which is drawn wider than ItemStyle.line_width, instead of "line".
--: Stroke = { discriminator = "stroke", relative_points = List(Point), is_free = Boolean }
-- connected_item_id: The item that this end is attached to. The end follows when that item moves (boards.dependent_edits).
--   nil if it isn't attached.
-- is_aimed: Whether this end is placed where the line between the centers of the two connected items crosses the edge of its item
--   (get_line_endpoints). This only applies to lines with two points.
--: LineEnd = { connected_item_id = Optional(String), has_arrow = Boolean, is_aimed = Boolean }
-- A line or arrow between two ends. Its rectangle is never rotated.
-- relative_points: As in Stroke, from the source to the target.
-- is_square: All segments are horizontal or vertical.
-- is_circular_arc: The line has three points and is the arc of a circle through them. nil: false.
--: Line = { discriminator = "line", relative_points = List(Point), source_end = LineEnd, target_end = LineEnd, text = Optional(results.Content(String)), is_square = Boolean, is_circular_arc = Optional(Boolean) }
-- An item of a type that isn't supported. name: Its type in the board's file.
--: Unknown = { discriminator = "unknown", name = String }
--: ItemContent = OneOf(Text, Shape, FileThere, Address, Group, Picture, Stroke, Line, Unknown)
-- id: Unique on the board.
--: Item = { id = String, rectangle = RotatedRectangle, style = ItemStyle, metadata = ItemMetadata, content = ItemContent }
-- Edits. Each one contains the complete new value, not a difference. An edit changes only its own item: boards.dependent_edits
-- creates the edits for other items that have to change too, such as connected lines.

-- above_item_id: The item is inserted directly in front of the item with this id. "": behind all items. nil, or an id that isn't on
--   the board: in front of all items.
--: Add = { discriminator = "add", item = Item, above_item_id = Optional(String) }
--: Remove = { discriminator = "remove", id = String }
--: RectangleEdit = { discriminator = "place", id = String, rectangle = RotatedRectangle }
--: ContentEdit = { discriminator = "what", id = String, content = ItemContent }
--: StyleEdit = { discriminator = "look", id = String, style = ItemStyle }
--: MetadataEdit = { discriminator = "belongs", id = String, metadata = ItemMetadata }
-- Moves an item in the stacking order. above_item_id: As in Add.
--: OrderEdit = { discriminator = "order", id = String, above_item_id = Optional(String) }
--: Edit = OneOf(Add, Remove, RectangleEdit, ContentEdit, StyleEdit, MetadataEdit, OrderEdit)
-- items: Ordered from back to front.
-- supported_features: What the board's file format can store:
--   each supported discriminator of ItemContent;
--   each supported field of ItemStyle;
--   "turned": rotated items;
--   "free ends": lines whose ends aren't attached to an item;
--   "shape text": text inside shapes;
--   "all shape kinds": every ShapeKind. Without it, "shape" means only "rectangle", "ellipse" and "diamond";
--   "line corners": lines with more than two points that aren't a circular arc;
--   "circular arcs": lines that are a circular arc;
--   "frames", "groups", "links", "locked": the fields frame, groups, link and is_locked of ItemMetadata;
--   "order": the stacking order.
-- background: Background color, in the same format as ItemStyle.color. nil if unspecified. No edit can change it yet.
-- board_pages: The pages of the board in their order, if its file has pages. Only the items of one are shown at a time (get_page_board).
-- display_losses: What the file contains that the board doesn't show. display_differences: What the board shows differently than the app
--   that the file format is from. nil: nothing is known.
-- shape_text_padding: Text in a shape can use the whole rectangle of the shape, and text that is aligned to one of its edges keeps this
--   distance from it. nil: the text can only use the largest rectangle within the outline.
-- storage_limits: What the file format can store of the features that it supports, if that isn't everything. nil: everything.
--   boards.storage_limits applies them.
-- read_only_reason: Why the board can't be saved, as a sentence. nil: it can be.
--: BoardPage = { board_page_id = String, board_page_name = results.Content(String) }
-- line_and_fill_colors: Each line color with each fill color that it can be combined with. fill_kind: the same for those that go together,
--   such as "solid" for each line color with itself as the fill. An item keeps its fill kind when it gets another line color.
-- highlighter_colors: For strokes, besides the line colors.
-- text_sizes_in_shapes, text_sizes_on_lines: The size of a text depends on the width of the line, or of the outline around it.
-- freehand_line_widths: Of strokes with is_free. highlighter_line_widths: Of those with one of the highlighter colors, which can't be dashed.
-- can_scale_sizes: Whether all these sizes can be multiplied by any factor, both sizes of a pair by the same one.
-- has_rounded_rectangles: Whether shapes can have rounded corners.
-- linkable_item_kinds: The discriminators of ItemContent for which ItemMetadata.link can be stored.
-- link_prefixes: What such a link can begin with.
--: LineAndFillColor = { storable_line_color = String, storable_fill_color = String, fill_kind = String }
--: LineWidthWithTextSize = { storable_line_width = Number, storable_text_size = Number }
--: StorageLimits = {
--:   line_and_fill_colors = List(LineAndFillColor), sticky_note_colors = List(String), highlighter_colors = List(String),
--:   text_sizes_in_shapes = List(LineWidthWithTextSize), text_sizes_on_lines = List(LineWidthWithTextSize), freehand_line_widths = List(Number), highlighter_line_widths = List(Number), can_scale_sizes = Boolean,
--:   has_rounded_rectangles = Boolean, linkable_item_kinds = List(String), link_prefixes = List(String),
--: }
--: Board = {
--:   items = List(Item), supported_features = List(String), background = Optional(String), board_pages = Optional(List(BoardPage)),
--:   display_losses = Optional(List(results.DataLoss)), display_differences = Optional(List(results.DataLoss)), shape_text_padding = Optional(Number), storage_limits = Optional(StorageLimits), read_only_reason = Optional(String),
--: }
-- The result of change().
-- inverse_edits: Edits that undo the change when they are applied to the new board in this order.
-- unfit: Edits that weren't applied, because their item doesn't exist, or, for "add", because the id is already used or empty.
--: Changed = { board = Board, inverse_edits = List(Edit), unfit = List(Edit) }
-- format: Name of the file format, such as "excalidraw".
-- content: The text of the file that the board was read from or will be saved as.
--: File = { format = String, content = results.Content(String), board = Board }

-- Returns the two points where the straight line between the centers of two rectangles crosses their edges, first the one on `from`.
-- Ignores their rotation. If a rectangle contains the center of the other one, its point is that center.
function M.get_line_endpoints(from, to)
	--: is(from, RotatedRectangle); is(to, RotatedRectangle)
	--: returns(Point, Point)
	local x, y, far_x, far_y = from.x + from.width / 2, from.y + from.height / 2, to.x + to.width / 2, to.y + to.height / 2
	local dx, dy = far_x - x, far_y - y
	local function out_of(place, sign)
		--: is(place, RotatedRectangle); is(sign, Number)
		--: returns(Point)
		local scale = 1
		if dx ~= 0 then scale = math.min(scale, place.width / 2 / math.abs(dx)) end
		if dy ~= 0 then scale = math.min(scale, place.height / 2 / math.abs(dy)) end
		return { x = place.x + place.width / 2 + sign * dx * scale, y = place.y + place.height / 2 + sign * dy * scale }
	end
	return out_of(from, 1), out_of(to, -1)
end

-- Returns whether the board's file format can store a feature. name: One of Board.supported_features.
function M.supports_feature(board, name)
	--: is(board, Board); is(name, String)
	--: returns(Boolean)
	for _, one in ipairs(board.supported_features) do if one == name then return true end end
	return false
end

local known = weak.create() --: is(known, weak.WeakTable(Board, Map(String, Number)))
-- Returns a map from the id of each item to its index in board.items. The map is cached for each board.
function M.numbers(board)
	--: is(board, Board)
	--: returns(Map(String, Number))
	local cached = known.get(board)
	if cached then return cached end
	local all = {} --: is(all, Map(String, Number))
	for i, one in ipairs(board.items) do all[one.id] = i end
	known.set(board, all)
	return all
end

-- Returns a new style with the same values.
function M.copy_item_style(style)
	--: is(style, ItemStyle)
	--: returns(ItemStyle)
	return { color = style.color, fill = style.fill, line_width = style.line_width, opacity = style.opacity, text_size = style.text_size, dash = style.dash, align = style.align, is_rounded = style.is_rounded, label_text_color = style.label_text_color, vertical_text_align = style.vertical_text_align }
end

-- Returns new metadata with the same values.
function M.copy_item_metadata(metadata)
	--: is(metadata, ItemMetadata)
	--: returns(ItemMetadata)
	return { groups = metadata.groups, frame = metadata.frame, link = metadata.link, is_locked = metadata.is_locked, containing_board_page_id = metadata.containing_board_page_id }
end

-- Returns a new line with the same values.
function M.copy_line(line)
	--: is(line, Line)
	--: returns(Line)
	return { discriminator = "line", relative_points = line.relative_points, source_end = line.source_end, target_end = line.target_end, text = line.text, is_square = line.is_square, is_circular_arc = line.is_circular_arc }
end

-- Returns a board with these items and everything else from `board`.
function M.replace_board_items(board, items)
	--: is(board, Board); is(items, List(Item))
	--: returns(Board)
	return { items = items, supported_features = board.supported_features, background = board.background, board_pages = board.board_pages, display_losses = board.display_losses, display_differences = board.display_differences, shape_text_padding = board.shape_text_padding, storage_limits = board.storage_limits, read_only_reason = board.read_only_reason }
end

-- Returns the board with only the items of one page, or the board itself if it has no pages.
function M.get_page_board(board, page_id)
	--: is(board, Board); is(page_id, Optional(String))
	--: returns(Board)
	if not board.board_pages then return board end
	local items = {} --: is(items, List(Item))
	for _, item in ipairs(board.items) do if item.metadata.containing_board_page_id == page_id then items[#items + 1] = item end end
	return M.replace_board_items(board, items)
end

-- Returns a copy of the item with one field replaced by the edit, and the edit that undoes this.
local function with(item, edit)
	--: is(item, Item); is(edit, OneOf(RectangleEdit, ContentEdit, StyleEdit, MetadataEdit))
	--: returns(Item, Edit)
	local new = { id = item.id, rectangle = item.rectangle, style = item.style, metadata = item.metadata, content = item.content } --: is(new, Item)
	if edit.discriminator == "place" then
		new.rectangle = edit.rectangle
		return new, { discriminator = "place", id = item.id, rectangle = item.rectangle }
	elseif edit.discriminator == "what" then
		new.content = edit.content
		return new, { discriminator = "what", id = item.id, content = item.content }
	elseif edit.discriminator == "look" then
		new.style = edit.style
		return new, { discriminator = "look", id = item.id, style = item.style }
	end
	new.metadata = edit.metadata
	return new, { discriminator = "belongs", id = item.id, metadata = item.metadata }
end

-- Applies edits in order and returns the new board. It shares all unchanged items with the old board.
function M.change(board, edits)
	--: is(board, Board); is(edits, List(Edit))
	--: returns(Changed)
	-- The stacking order as a doubly linked list of ids, so that items can be moved without shifting the others. above[id] is the
	-- next item in front, below[id] the next one behind. "" marks both ends: above[""] is the backmost item, below[""] the frontmost.
	local all, above, below, last = {}, {}, {}, ""
	--: is(all, Map(String, Item)); is(above, Map(String, String)); is(below, Map(String, String))
	for _, one in ipairs(board.items) do
		all[one.id], above[last], below[one.id], last = one, one.id, last, one.id
	end
	above[last], below[""] = "", last
	local function take_out(id)
		--: is(id, String)
		--: returns(String)
		local up, down = above[id] or "", below[id] or ""
		above[down], below[up] = up, down
		return down
	end
	local function put_in(id, down)
		--: is(id, String); is(down, Optional(String))
		--: returns()
		if not down or down ~= "" and not all[down] or down == id then down = below[""] or "" end
		local up = above[down] or ""
		above[down], below[id], above[id], below[up] = id, down, up, id
	end
	local undone, unfit = {}, {} --: is(undone, List(Edit)); is(unfit, List(Edit))
	for _, edit in ipairs(edits) do
		if edit.discriminator == "add" then
			local id = edit.item.id
			if id == "" or all[id] then unfit[#unfit + 1] = edit continue end
			put_in(id, edit.above_item_id)
			all[id] = edit.item
			undone[#undone + 1] = { discriminator = "remove", id = id }
			continue
		end
		local id = edit.id
		local item = all[id]
		if not item then unfit[#unfit + 1] = edit
		elseif edit.discriminator == "remove" then
			undone[#undone + 1] = { discriminator = "add", item = item, above_item_id = take_out(id) }
			all[id] = nil
		elseif edit.discriminator == "order" then
			undone[#undone + 1] = { discriminator = "order", id = id, above_item_id = take_out(id) }
			put_in(id, edit.above_item_id)
		else all[id], undone[#undone + 1] = with(item, edit) end
	end
	local items, back, id = {}, {}, above[""] or "" --: is(items, List(Item)); is(back, List(Edit))
	while id ~= "" do
		local one = all[id]
		if one then items[#items + 1] = one end
		id = above[id] or ""
	end
	for i = #undone, 1, -1 do
		local one = undone[i]
		if one then back[#back + 1] = one end
	end
	return { board = M.replace_board_items(board, items), inverse_edits = back, unfit = unfit }
end

-- Returns a shorter list of edits with the same result. For each item, only the last "place", "what", "look" and "belongs" edit is
-- kept. All other edits are kept.
function M.merged(edits)
	--: is(edits, List(Edit))
	--: returns(List(Edit))
	local later, back, out = {}, {}, {} --: is(later, Set(String)); is(back, List(Edit)); is(out, List(Edit))
	for i = #edits, 1, -1 do
		local one = edits[i]
		if not one then break end
		if one.discriminator == "place" or one.discriminator == "what" or one.discriminator == "look" or one.discriminator == "belongs" then
			local key = one.discriminator .. " " .. one.id
			if later[key] then continue end
			later[key] = true
		else end
		back[#back + 1] = one
	end
	for i = #back, 1, -1 do
		local one = back[i]
		if one then out[#out + 1] = one end
	end
	return out
end

return M
