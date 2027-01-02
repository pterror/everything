-- The width of characters in the cells of a terminal.
local data = require("unicode.cell_width_data")
local code_point_properties = require("unicode.code_point_properties")

local M = {}

local starts, values = data.starts, data.values

local get_cell_width_property_value = code_point_properties.create_code_point_property_value_lookup(starts, values, 1)

-- Returns the width in cells, 0, 1 or 2, and whether the code point can be part of the same grapheme cluster as the one before it (UAX
-- #29).
function M.get_cell_width(code_point)
	--: is(code_point, Number)
	--: returns(Number, Boolean)
	local value = get_cell_width_property_value(code_point)
	return value % 4, value >= 4
end

return M
