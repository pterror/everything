-- A sorted set of texts that finds those with a given prefix without checking the others, such as the paths below a folder.
local binary_search = require("binary_search")

local M = {}

-- insert_all(texts): Inserts many texts and sorts only once.
-- find_exact_and_prefix_matches(text, prefix): Returns `text` if the set has it, then all other texts that start with `prefix`, sorted.
--: SortedTexts = {
--:   insert = Function({ String }, {}),
--:   remove = Function({ String }, {}),
--:   insert_all = Function({ List(String) }, {}),
--:   has_text = Function({ String }, { Boolean }),
--:   find_exact_and_prefix_matches = Function({ String, String }, { List(String) }),
--: }

function M.create_sorted_texts()
	--: returns(SortedTexts)
	local sorted = {} --: is(sorted, List(String))
	-- Returns the index of the first text that isn't less than `text`.
	local function find_index(text)
		--: is(text, String)
		--: returns(Number)
		return binary_search.find_index_of_first_text_not_less_than(sorted, text)
	end
	local sorted_texts = { insert = function(text)
		local index = find_index(text)
		if sorted[index] ~= text then table.insert(sorted, index, text) end
	end, remove = function(text)
		local index = find_index(text)
		if sorted[index] == text then table.remove(sorted, index) end
	end, insert_all = function(texts)
		for _, text in ipairs(texts) do sorted[#sorted + 1] = text end
		table.sort(sorted)
		local unique_texts = {} --: is(unique_texts, List(String))
		for _, text in ipairs(sorted) do if unique_texts[#unique_texts] ~= text then unique_texts[#unique_texts + 1] = text end end
		sorted = unique_texts
	end, has_text = function(text) return sorted[find_index(text)] == text end, find_exact_and_prefix_matches = function(text, prefix)
		local matches = {} --: is(matches, List(String))
		if sorted[find_index(text)] == text then matches[1] = text end
		local index = find_index(prefix)
		while true do
			local candidate = sorted[index]
			if not candidate or candidate:sub(1, #prefix) ~= prefix then return matches end
			if candidate ~= text then matches[#matches + 1] = candidate end
			index = index + 1
		end
	end } --: is(sorted_texts, SortedTexts)
	return sorted_texts
end

return M
