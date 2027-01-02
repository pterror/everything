-- Sorts numbers without a comparison function. table.sort calls one for each comparison, which takes longer.
local min = math.min

local number_pair_sort = {}

-- Returns the keys in ascending order, and the carried numbers, one for each key, in the same order. Equal keys keep their order, as with
-- table.sort in the sandbox. Uses both lists as scratch memory, so their content is undefined afterwards.
function number_pair_sort.sort_number_pairs_by_key(sort_keys, carried_numbers)
	--: is(sort_keys, List(Number)); is(carried_numbers, List(Number))
	--: returns(List(Number), List(Number))
	local pair_count, source_keys, source_numbers = #sort_keys, sort_keys, carried_numbers
	local merged_keys, merged_numbers = {}, {} --: is(merged_keys, List(Number)); is(merged_numbers, List(Number))
	local run_length = 1
	while run_length < pair_count do
		for first = 1, pair_count, 2 * run_length do
			local middle, last = min(first + run_length, pair_count + 1), min(first + 2 * run_length - 1, pair_count)
			local left, right = first, middle
			for position = first, last do
				if left < middle and (right > last or (source_keys[left] or 0) <= (source_keys[right] or 0)) then
					merged_keys[position], merged_numbers[position] = source_keys[left] or 0, source_numbers[left] or 0
					left = left + 1
				else
					merged_keys[position], merged_numbers[position] = source_keys[right] or 0, source_numbers[right] or 0
					right = right + 1
				end
			end
		end
		source_keys, merged_keys, source_numbers, merged_numbers = merged_keys, source_keys, merged_numbers, source_numbers
		run_length = 2 * run_length
	end
	return source_keys, source_numbers
end

return number_pair_sort
