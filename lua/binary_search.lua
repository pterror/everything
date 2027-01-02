-- Binary searches in sorted lists.
local floor, ceil = math.floor, math.ceil

local M = {}

-- Returns the index of the last number that isn't greater than the value, or 0 if all are greater.
function M.find_index_of_last_number_not_greater_than(sorted_numbers, value)
	--: is(sorted_numbers, List(Number)); is(value, Number)
	--: returns(Number)
	local low, high = 0, #sorted_numbers
	while low < high do
		local middle = ceil((low + high) / 2)
		if (sorted_numbers[middle] or 0) <= value then low = middle else high = middle - 1 end
	end
	return low
end

-- Returns the index of the first text that isn't less than the given one, or one more than the number of texts if all are less.
function M.find_index_of_first_text_not_less_than(sorted_texts, text)
	--: is(sorted_texts, List(String)); is(text, String)
	--: returns(Number)
	local low, high = 1, #sorted_texts + 1
	while low < high do
		local middle = floor((low + high) / 2)
		if (sorted_texts[middle] or "") < text then low = middle + 1 else high = middle end
	end
	return low
end

return M
