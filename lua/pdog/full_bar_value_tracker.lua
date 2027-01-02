-- Says which value of a list's column a full bar stands for (pdog.list_sorting's Part): a fixed one, such as 1 for a share of a whole, or one that follows the values in the list, so
-- that the items can be compared where nothing says what would be full, as for bytes per second.
local M = {}

-- fixed_full_bar_value: always this one; nil: it depends on the values in the list. min_full_bar_value: then it's at least this one.
--: ColumnBarScale = { fixed_full_bar_value = Optional(Number), min_full_bar_value = Optional(Number) }

local FullBarValueTracker = {} --: is_interface(FullBarValueTracker)
-- Always above 0. A column has the same scale each time.
function FullBarValueTracker.get_full_bar_value(column_id, column_bar_scale)
	--: is(column_id, String); is(column_bar_scale, ColumnBarScale)
	--: returns(Number)
end
-- Has to be called after each change of the items. changed_item_keys: also of new items and those that are gone; nil: it isn't known which changed.
-- Returns the IDs of the columns that have another full bar value than before.
function FullBarValueTracker.update_full_bar_values(changed_item_keys)
	--: is(changed_item_keys, Optional(List(String)))
	--: returns(List(String))
end

-- The arguments: a function that lists the keys of all items, and one that returns the value of an item, by its key, in a column, by its ID.
--: FullBarValueTrackerConstructorDependency = {
--:   create_full_bar_value_tracker = Function({ Function({}, { List(String) }), Function({ String, String }, { Optional(OneOf(String, Number)) }) }, { FullBarValueTracker }),
--: }
--: is_data_type(FullBarValueTrackerConstructorDependency)

M.FullBarValueTracker = FullBarValueTracker
return M
