-- For stores of calendars, people and tasks in a folder that has one readable item titled "Whole" and an entry that can't be read:
-- check_that_search_reports_unreadable_entry(world, findable, unreadable_entry_name) raises an error unless a search through findable, whatever it finds, also says that
-- the entry couldn't be looked at.
local property = require("search.property")

return function(support)
	local eq = support.eq
	return function(world, findable, unreadable_entry_name)
		for _, words in ipairs({ "whole", "nothing like it" }) do
			local found = world.value(function(told) return findable.find_items(property.conditions_from_search_text(words), told) end)
			eq(#found.items, words == "whole" and 1 or 0)
			eq(#found.data_losses, 1)
			assert(found.data_losses[1].lost_item_description:find(unreadable_entry_name, 1, true), found.data_losses[1].lost_item_description)
		end
	end
end
