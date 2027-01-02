-- A pdog.full_bar_value_tracker whose full bar is the highest value in the list, rounded up to a power of 2^(1/4): the longest bar takes up at least 84%, and the bars don't all have to
-- be drawn again each time the highest value changes a little.
-- Cost of an update: O(changed items) for each column that was asked for, and O(items) when the item with the highest value has a lower one or is gone.
local full_bar_value_trackers = require("pdog.full_bar_value_tracker")

local M = {}

--: local HighestColumnValue = { column_bar_scale = full_bar_value_trackers.ColumnBarScale, item_key = Optional(String), highest_value = Number, full_bar_value = Number }

local FULL_BAR_VALUE_STEPS_PER_DOUBLING = 4
-- In steps: this much above a step still counts as that step, as measured values vary. One processor in full is measured as 1.003 of one at times.
local FULL_BAR_VALUE_STEP_TOLERANCE = 0.1

local function calculate_full_bar_value(highest_value, column_bar_scale)
	--: is(highest_value, Number); is(column_bar_scale, full_bar_value_trackers.ColumnBarScale)
	--: returns(Number)
	local min_full_bar_value = column_bar_scale.min_full_bar_value
	if highest_value <= (min_full_bar_value or 0) then return min_full_bar_value or 1 end
	local rounded_up_value = 2 ^ (math.ceil(math.log(highest_value) / math.log(2) * FULL_BAR_VALUE_STEPS_PER_DOUBLING - FULL_BAR_VALUE_STEP_TOLERANCE) / FULL_BAR_VALUE_STEPS_PER_DOUBLING)
	return math.max(rounded_up_value, min_full_bar_value or 0)
end

function M.create_full_bar_value_tracker(list_item_keys, find_item_value)
	--: is(list_item_keys, Function({}, { List(String) })); is(find_item_value, Function({ String, String }, { Optional(OneOf(String, Number)) }))
	--: returns(full_bar_value_trackers.FullBarValueTracker)
	local highest_by_column_id = {} --: is(highest_by_column_id, Map(String, HighestColumnValue))
	local function include_item(highest, column_id, item_key)
		--: is(highest, HighestColumnValue); is(column_id, String); is(item_key, String)
		--: returns()
		local value = find_item_value(item_key, column_id)
		if type(value) == "number" and value > highest.highest_value then highest.item_key, highest.highest_value = item_key, value end
	end
	local function include_all_items(highest, column_id)
		--: is(highest, HighestColumnValue); is(column_id, String)
		--: returns()
		highest.item_key, highest.highest_value = nil, 0
		for _, item_key in ipairs(list_item_keys()) do include_item(highest, column_id, item_key) end
	end
	return { get_full_bar_value = function(column_id, column_bar_scale)
		local fixed_full_bar_value = column_bar_scale.fixed_full_bar_value
		if fixed_full_bar_value then return fixed_full_bar_value end
		local known = highest_by_column_id[column_id]
		if known then return known.full_bar_value end
		local highest = { column_bar_scale = column_bar_scale, item_key = nil, highest_value = 0, full_bar_value = 1 } --: is(highest, HighestColumnValue)
		include_all_items(highest, column_id)
		highest.full_bar_value = calculate_full_bar_value(highest.highest_value, column_bar_scale)
		highest_by_column_id[column_id] = highest
		return highest.full_bar_value
	end, update_full_bar_values = function(changed_item_keys)
		local changed_column_ids = {} --: is(changed_column_ids, List(String))
		for column_id, highest in pairs(highest_by_column_id) do
			local highest_item_key = highest.item_key
			local value_now = highest_item_key and find_item_value(highest_item_key, column_id)
			if not changed_item_keys or highest_item_key and (type(value_now) ~= "number" or value_now < highest.highest_value) then include_all_items(highest, column_id)
			else for _, item_key in ipairs(changed_item_keys) do include_item(highest, column_id, item_key) end end
			local full_bar_value = calculate_full_bar_value(highest.highest_value, highest.column_bar_scale)
			if full_bar_value ~= highest.full_bar_value then
				highest.full_bar_value = full_bar_value
				changed_column_ids[#changed_column_ids + 1] = column_id
			end
		end
		return changed_column_ids
	end }
end

return M
