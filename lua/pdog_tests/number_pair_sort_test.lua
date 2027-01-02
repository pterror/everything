-- data.number_pair_sort orders pairs as table.sort does, which is stable in the sandbox. Files of image.gif_writer depend on that.
local support = ...
local number_pair_sort = require("data.number_pair_sort")

local T = {}

function T.pairs_are_in_the_order_of_table_sort()
	-- The same numbers each run.
	local state = 1
	local function random(greatest)
		state = (state * 48271) % 2147483647
		return state % greatest + 1
	end
	for trial = 1, 2000 do
		local pair_count, distinct_key_count = trial <= 20 and trial - 1 or random(200), random(60)
		local records, sort_keys, carried_numbers = {}, {}, {}
		for index = 1, pair_count do
			local key = (random(distinct_key_count) - 20) / 4
			records[index] = { key = key, carried_number = index }
			sort_keys[index], carried_numbers[index] = key, index
		end
		table.sort(records, function(one, other) return one.key < other.key end)
		local sorted_keys, sorted_numbers = number_pair_sort.sort_number_pairs_by_key(sort_keys, carried_numbers)
		support.eq(#sorted_keys, pair_count)
		for index, record in ipairs(records) do
			support.eq(sorted_keys[index], record.key, "key " .. index .. " of trial " .. trial)
			support.eq(sorted_numbers[index], record.carried_number, "number " .. index .. " of trial " .. trial)
		end
	end
end

return T
