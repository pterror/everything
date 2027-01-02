-- Creates unique names, for example for the headings of a document.
local M = {}

-- The generator returns the wanted name, or if it has returned that before, the name with the first free suffix "-1", "-2" and so on, like
-- GitHub's heading anchors.
function M.create_unique_name_generator()
	--: returns(Function({ String }, { String }))
	-- last_suffix_by_name: All smaller suffixes are taken, so many equal names don't take quadratic time.
	local taken_names, last_suffix_by_name = {}, {}
	--: is(taken_names, Set(String)); is(last_suffix_by_name, Map(String, Number))
	return function(wanted_name)
		local unique_name, count = wanted_name, last_suffix_by_name[wanted_name] or 0
		while taken_names[unique_name] do
			count = count + 1
			unique_name = wanted_name .. "-" .. ("%d"):format(count)
		end
		taken_names[unique_name], last_suffix_by_name[wanted_name] = true, count
		return unique_name
	end
end

return M
