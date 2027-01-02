-- The value that a full bar of a list's column stands for (pdog.full_bar_value_tracker_by_rounded_maximum).
local full_bar_value_trackers_by_rounded_maximum = require("pdog.full_bar_value_tracker_by_rounded_maximum")
local support = ...
local eq = support.eq
local T = {}

local function create_tracker(value_by_item_key)
	return full_bar_value_trackers_by_rounded_maximum.create_full_bar_value_tracker(function()
		local item_keys = {}
		for item_key in pairs(value_by_item_key) do item_keys[#item_keys + 1] = item_key end
		return item_keys
	end, function(item_key) return value_by_item_key[item_key] end)
end

function T.updates_give_the_same_as_looking_at_all_items()
	local value_by_item_key = {}
	local tracker, scale = create_tracker(value_by_item_key), { min_full_bar_value = 1 }
	local previous_full_bar_value = tracker.get_full_bar_value("column", scale)
	eq(previous_full_bar_value, 1)
	local random_state = 1
	local function next_random(limit)
		random_state = (random_state * 16807) % 2147483647
		return random_state % limit
	end
	for _ = 1, 2000 do
		local changed_item_keys = {}
		for _ = 1, 1 + next_random(3) do
			local item_key = "item " .. next_random(8)
			value_by_item_key[item_key] = next_random(4) > 0 and 2 ^ next_random(20) / 8 or nil
			changed_item_keys[#changed_item_keys + 1] = item_key
		end
		local changed_column_ids = tracker.update_full_bar_values(changed_item_keys)
		local full_bar_value, highest_value = tracker.get_full_bar_value("column", scale), 0
		eq(full_bar_value, create_tracker(value_by_item_key).get_full_bar_value("column", scale))
		eq(#changed_column_ids, full_bar_value ~= previous_full_bar_value and 1 or 0)
		previous_full_bar_value = full_bar_value
		for _, value in pairs(value_by_item_key) do highest_value = math.max(highest_value, value) end
		if highest_value > 1 then assert(highest_value / full_bar_value > 0.84 and highest_value / full_bar_value < 1.02, highest_value .. " of " .. full_bar_value) end
	end
end

function T.a_processor_measured_as_slightly_more_than_full_is_full()
	eq(create_tracker({ busy = 1.003 }).get_full_bar_value("column", { min_full_bar_value = 1 }), 1)
	eq(create_tracker({ small = 0.02 }).get_full_bar_value("column", { min_full_bar_value = 1 }), 1)
	eq(create_tracker({ share = 0.02 }).get_full_bar_value("column", { fixed_full_bar_value = 1 }), 1)
end

return T
