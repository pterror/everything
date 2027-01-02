-- How much of the texts on a board is laid out. Laying out takes about 1 KB of memory for each character, so a file with a text of several
-- megabytes, or with many large texts on top of each other, could use up the memory. These limits are far above what can be read on a screen.
local boards = require("boards.board")
local texts = require("unicode.text_operations")

local M = {}

local MAX_CODE_POINTS_PER_TEXT = 50000
-- Of all texts that are visible at the same time, in UTF-8.
local MAX_VISIBLE_TEXT_BYTES = 200000
-- Of the laid out texts that are kept, whether they are visible or not.
M.MAX_KEPT_TEXT_BYTES = 3 * MAX_VISIBLE_TEXT_BYTES

-- Returns the text as it's shown: if it's very long, only its beginning and "…".
function M.get_displayed_text(text)
	--: is(text, String)
	--: returns(String)
	if texts.utf8_byte_count(text) <= MAX_CODE_POINTS_PER_TEXT then return text end
	local beginning = texts.first_code_points(text, MAX_CODE_POINTS_PER_TEXT)
	return beginning == text and text or beginning .. "…"
end

-- Returns the length of an item's text in UTF-8 as it's shown, or 0 if the item has none of its own.
function M.count_displayed_text_bytes(item)
	--: is(item, boards.Item)
	--: returns(Number)
	local content, text = item.content, nil --: is(text, Optional(String))
	if content.discriminator == "text" or content.discriminator == "group" or content.discriminator == "shape" or content.discriminator == "line" then text = content.text else return 0 end
	return text and math.min(texts.utf8_byte_count(text), 4 * MAX_CODE_POINTS_PER_TEXT) or 0
end

-- Returns the ids of the items whose texts are too much in addition to those of the items in front of them. items: the visible ones, from
-- back to front. is_text_too_small(item): its text isn't laid out anyway.
function M.find_items_with_too_much_text(items, is_text_too_small)
	--: is(items, List(boards.Item)); is(is_text_too_small, Function({ boards.Item }, { Boolean }))
	--: returns(Set(String))
	local item_ids, text_bytes = {}, 0 --: is(item_ids, Set(String))
	for i = #items, 1, -1 do
		local item = items[i]
		local item_text_bytes = item and not is_text_too_small(item) and M.count_displayed_text_bytes(item) or 0
		if item and item_text_bytes > 0 then
			-- The first one is always shown.
			if text_bytes > 0 and text_bytes + item_text_bytes > MAX_VISIBLE_TEXT_BYTES then item_ids[item.id] = true else text_bytes = text_bytes + item_text_bytes end
		end
	end
	return item_ids
end

return M
