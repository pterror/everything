-- Reads the property tables that lua/unicode/from_ucd makes: ranges of code points that have the same value of a property.
--
--   properties.create_code_point_property_value_lookup(range_first_code_points, range_values, value_outside_ranges) -> lookup(code_point) -> the value
--   properties.create_unicode_property_value_set_from_names(value_by_name, ...) -> a set of the values with these names
local binary_search = require("binary_search")

local M = {}

-- range_first_code_points: ascending. Range i ends before range i + 1 begins and has the value range_values[i].
function M.create_code_point_property_value_lookup(range_first_code_points, range_values, value_outside_ranges)
	--: is(range_first_code_points, List(Number)); is(range_values, List(Number)); is(value_outside_ranges, Number)
	--: returns(Function({ Number }, { Number }))
	local function search(code_point)
		--: is(code_point, Number)
		--: returns(Number)
		return range_values[binary_search.find_index_of_last_number_not_greater_than(range_first_code_points, code_point)] or value_outside_ranges
	end
	local value_by_code_point = {} --: is(value_by_code_point, Map(Number, Number))
	for code_point = 0, 255 do value_by_code_point[code_point] = search(code_point) end
	return function(code_point)
		--: is(code_point, Number)
		--: returns(Number)
		local value = value_by_code_point[code_point]
		if not value then
			value = search(code_point)
			value_by_code_point[code_point] = value
		end
		return value
	end
end

function M.create_unicode_property_value_set_from_names(value_by_name, ...)
	--: is(value_by_name, Map(String, Number)); is(..., String)
	--: returns(Set(Number))
	local value_set = {}
	--: is(value_set, Set(Number))
	for _, name in ipairs({ ... }) do value_set[assert(value_by_name[name], name)] = true end
	return value_set
end

return M
