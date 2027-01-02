-- For boards whose file format can't store everything that an edit can say (Board.storage_limits in boards.board), such as only some colors:
-- changes edits so that the board looks right away as it will after it was saved and read again.
local boards = require("boards.board")
local style_sheets = require("ui.style_sheets")
local text_operations = require("unicode.text_operations")

local M = {}

--: local Item = boards.Item
--: local ItemStyle = boards.ItemStyle
--: local StorageLimits = boards.StorageLimits

local abs, floor, log, max = math.abs, math.floor, math.log, math.max

-- Of two sizes that are the same but for rounding, one is at most this many times the other.
local MAX_ROUNDING_FACTOR = 1.001

-- Returns how different two colors look, from 0 on. nil, and names, are black.
local function measure_color_difference(color, other_color)
	--: is(color, Optional(String)); is(other_color, Optional(String))
	--: returns(Number)
	local a, b = style_sheets.parse_hex_color(color or "") or 0, style_sheets.parse_hex_color(other_color or "") or 0
	local red, green, blue = floor(a / 65536) % 256 - floor(b / 65536) % 256, floor(a / 256) % 256 - floor(b / 256) % 256, a % 256 - b % 256
	return 0.3 * red * red + 0.59 * green * green + 0.11 * blue * blue
end

-- Returns the one of these colors that looks most like `color`. nil only if there are none.
function M.find_nearest_color(colors, color)
	--: is(colors, List(String)); is(color, Optional(String))
	--: returns(Optional(String))
	local nearest, least_difference = nil, math.huge --: is(nearest, Optional(String))
	for _, candidate in ipairs(colors) do
		local difference = measure_color_difference(candidate, color)
		if difference < least_difference then nearest, least_difference = candidate, difference end
	end
	return nearest
end

-- Returns every line color once.
function M.list_line_colors(storage_limits)
	--: is(storage_limits, StorageLimits)
	--: returns(List(String))
	local colors, is_listed = {}, {} --: is(colors, List(String)); is(is_listed, Set(String))
	for _, pair in ipairs(storage_limits.line_and_fill_colors) do
		if not is_listed[pair.storable_line_color] then
			is_listed[pair.storable_line_color] = true
			colors[#colors + 1] = pair.storable_line_color
		end
	end
	return colors
end

-- style_before: nil for a new item.
local function fit_line_and_fill_color(storage_limits, style, style_before)
	--: is(storage_limits, StorageLimits); is(style, ItemStyle); is(style_before, Optional(ItemStyle))
	--: returns()
	local color, fill = style.color, style.fill
	if not fill then
		style.color = color and M.find_nearest_color(M.list_line_colors(storage_limits), color)
		return
	end
	local pairs_to_choose_from = storage_limits.line_and_fill_colors
	-- What was changed counts more than what has to go along.
	local has_only_line_changed = style_before ~= nil and style_before.fill == fill and style_before.color ~= color
	local color_weight, fill_weight = has_only_line_changed and 1000 or 1, has_only_line_changed and 1 or 1000
	if has_only_line_changed and style_before then
		local fill_kind = nil --: is(fill_kind, Optional(String))
		for _, pair in ipairs(pairs_to_choose_from) do if pair.storable_fill_color == fill and pair.storable_line_color == style_before.color then fill_kind = pair.fill_kind end end
		if fill_kind then
			local same_kind = {} --: is(same_kind, List(boards.LineAndFillColor))
			for _, pair in ipairs(pairs_to_choose_from) do if pair.fill_kind == fill_kind then same_kind[#same_kind + 1] = pair end end
			pairs_to_choose_from = same_kind
		end
	end
	local nearest, least_difference = nil, math.huge --: is(nearest, Optional(boards.LineAndFillColor))
	for _, pair in ipairs(pairs_to_choose_from) do
		local difference = color_weight * measure_color_difference(pair.storable_line_color, color) + fill_weight * measure_color_difference(pair.storable_fill_color, fill)
		if difference < least_difference then nearest, least_difference = pair, difference end
	end
	if nearest then style.color, style.fill = nearest.storable_line_color, nearest.storable_fill_color end
end

local function fit_sizes(sizes, can_scale_sizes, style)
	--: is(sizes, List(boards.LineWidthWithTextSize)); is(can_scale_sizes, Boolean); is(style, ItemStyle)
	--: returns()
	local line_width, text_size = style.line_width, style.text_size
	if not line_width or line_width <= 0 then return end
	local nearest, least_difference = nil, math.huge --: is(nearest, Optional(boards.LineWidthWithTextSize))
	for _, size in ipairs(sizes) do
		local factor = line_width / size.storable_line_width
		if can_scale_sizes and text_size and abs(log(size.storable_text_size * factor / text_size)) < log(MAX_ROUNDING_FACTOR) then return end
		if abs(log(factor)) < least_difference then nearest, least_difference = size, abs(log(factor)) end
	end
	if not nearest then return end
	local factor = can_scale_sizes and line_width / nearest.storable_line_width or 1
	style.line_width, style.text_size = nearest.storable_line_width * factor, nearest.storable_text_size * factor
end

-- Returns the style that can be stored for an item with this content. style_before: nil for a new item.
local function fit_style(storage_limits, content, style, style_before)
	--: is(storage_limits, StorageLimits); is(content, boards.ItemContent); is(style, ItemStyle); is(style_before, Optional(ItemStyle))
	--: returns(ItemStyle)
	local fitted = boards.copy_item_style(style)
	local is_shape = content.discriminator == "shape"
	if is_shape and not storage_limits.has_rounded_rectangles then fitted.is_rounded = false end
	local is_color_new = not style_before or style_before.color ~= style.color or style_before.fill ~= style.fill
	local is_line_width_new = not style_before or style_before.line_width ~= style.line_width
	local line_colors = M.list_line_colors(storage_limits)
	if style.label_text_color and (not style_before or style_before.label_text_color ~= style.label_text_color) then fitted.label_text_color = M.find_nearest_color(line_colors, style.label_text_color) end
	if content.discriminator == "shape" and content.shape == "sticky_note" then
		if is_color_new then
			local has_fill_changed = not style_before or style_before.fill ~= style.fill
			fitted.fill = M.find_nearest_color(storage_limits.sticky_note_colors, has_fill_changed and style.fill or style.color)
			fitted.color = fitted.fill
		end
		if is_line_width_new then fit_sizes(storage_limits.text_sizes_in_shapes, storage_limits.can_scale_sizes, fitted) end
	elseif content.discriminator == "shape" then
		if is_color_new then fit_line_and_fill_color(storage_limits, fitted, style_before) end
		if is_line_width_new then fit_sizes(storage_limits.text_sizes_in_shapes, storage_limits.can_scale_sizes, fitted) end
	elseif content.discriminator == "line" then
		if is_color_new and style.color then fitted.color = M.find_nearest_color(line_colors, style.color) end
		if is_line_width_new then fit_sizes(storage_limits.text_sizes_on_lines, storage_limits.can_scale_sizes, fitted) end
	elseif content.discriminator == "stroke" then
		local function is_highlighter_color(color)
			--: is(color, Optional(String))
			--: returns(Boolean)
			for _, highlighter_color in ipairs(storage_limits.highlighter_colors) do if highlighter_color == color then return true end end
			return false
		end
		local can_be_highlighter = content.is_free
		if can_be_highlighter and style_before and is_highlighter_color(style_before.color) then
			if is_color_new then fitted.color = M.find_nearest_color(storage_limits.highlighter_colors, style.color) end
		elseif is_color_new and not (can_be_highlighter and is_highlighter_color(style.color)) then fit_line_and_fill_color(storage_limits, fitted, style_before) end
		if can_be_highlighter and is_highlighter_color(fitted.color) then fitted.dash = nil end
		local line_width = style.line_width
		if is_line_width_new and not storage_limits.can_scale_sizes and line_width and line_width > 0 then
			local widths = {} --: is(widths, List(Number))
			if can_be_highlighter and is_highlighter_color(fitted.color) then widths = storage_limits.highlighter_line_widths elseif content.is_free then widths = storage_limits.freehand_line_widths else for i, size in ipairs(storage_limits.text_sizes_in_shapes) do widths[i] = size.storable_line_width end end
			local least_difference = math.huge
			for _, width in ipairs(widths) do
				local difference = abs(log(width / line_width))
				if difference < least_difference then fitted.line_width, least_difference = width, difference end
			end
		end
	elseif content.discriminator == "text" then
		if is_color_new and style.color then fitted.color = M.find_nearest_color(line_colors, style.color) end
	else return style end
	return fitted
end

-- A sticky note is as wide as its scale says, and at least as high as wide. Returns its new rectangle, and by how much its text and its
-- line grow.
local function fit_sticky_note(storage_limits, rectangle, rectangle_before)
	--: is(storage_limits, StorageLimits); is(rectangle, boards.RotatedRectangle); is(rectangle_before, boards.RotatedRectangle)
	--: returns(boards.RotatedRectangle, Number)
	local width = storage_limits.can_scale_sizes and rectangle.width or rectangle_before.width
	local height = max(width, rectangle.height)
	local fitted = { x = rectangle.x, y = rectangle.y, width = width, height = height, turned_radians = rectangle.turned_radians } --: is(fitted, boards.RotatedRectangle)
	return fitted, rectangle_before.width > 0 and width / rectangle_before.width or 1
end

local function fit_metadata(storage_limits, content, metadata)
	--: is(storage_limits, StorageLimits); is(content, boards.ItemContent); is(metadata, boards.ItemMetadata)
	--: returns(boards.ItemMetadata)
	local link, is_linkable, has_known_prefix = metadata.link, false, false
	if not link then return metadata end
	for _, item_kind in ipairs(storage_limits.linkable_item_kinds) do if item_kind == content.discriminator then is_linkable = true end end
	for _, prefix in ipairs(storage_limits.link_prefixes) do if text_operations.starts_with(link, prefix) then has_known_prefix = true end end
	if is_linkable and has_known_prefix and not link:find("%s") then return metadata end
	local fitted = boards.copy_item_metadata(metadata)
	fitted.link = nil
	return fitted
end

-- Returns the edits as the board's file format can store them. On a board without storage_limits they stay as they are.
-- Don't use it for edits that undo others: what they restore can already be stored.
function M.fit_edits_to_storage_limits(board, edits)
	--: is(board, boards.Board); is(edits, List(boards.Edit))
	--: returns(List(boards.Edit))
	local storage_limits = board.storage_limits
	if not storage_limits then return edits end
	local index_by_id, fitted_edits = boards.numbers(board), {} --: is(fitted_edits, List(boards.Edit))
	local function find_item(id)
		--: is(id, String)
		--: returns(Optional(Item))
		return board.items[index_by_id[id] or 0]
	end
	for _, edit in ipairs(edits) do
		if edit.discriminator == "add" then
			local item = edit.item
			local fitted_item = { id = item.id, rectangle = item.rectangle, content = item.content, metadata = fit_metadata(storage_limits, item.content, item.metadata), style = fit_style(storage_limits, item.content, item.style, nil) } --: is(fitted_item, Item)
			fitted_edits[#fitted_edits + 1] = { discriminator = "add", item = fitted_item, above_item_id = edit.above_item_id }
		elseif edit.discriminator == "look" then
			local item = find_item(edit.id)
			fitted_edits[#fitted_edits + 1] = item and { discriminator = "look", id = edit.id, style = fit_style(storage_limits, item.content, edit.style, item.style) } or edit
		elseif edit.discriminator == "place" then
			local item = find_item(edit.id)
			local content = item and item.content
			local is_note = content ~= nil and content.discriminator == "shape" and content.shape == "sticky_note"
			if not item or not is_note or edit.rectangle.width == item.rectangle.width and edit.rectangle.height == item.rectangle.height then
				fitted_edits[#fitted_edits + 1] = edit
				continue
			end
			local rectangle, factor = fit_sticky_note(storage_limits, edit.rectangle, item.rectangle)
			fitted_edits[#fitted_edits + 1] = { discriminator = "place", id = edit.id, rectangle = rectangle }
			if factor ~= 1 then
				local style = boards.copy_item_style(item.style)
				style.text_size, style.line_width = style.text_size and style.text_size * factor, style.line_width and style.line_width * factor
				fitted_edits[#fitted_edits + 1] = { discriminator = "look", id = edit.id, style = style }
			end
		elseif edit.discriminator == "belongs" then
			local item = find_item(edit.id)
			fitted_edits[#fitted_edits + 1] = item and edit.metadata.link ~= item.metadata.link and { discriminator = "belongs", id = edit.id, metadata = fit_metadata(storage_limits, item.content, edit.metadata) } or edit
		else fitted_edits[#fitted_edits + 1] = edit end
	end
	return fitted_edits
end

return M
