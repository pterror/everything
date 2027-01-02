-- The names of the tables that there are somewhere, as a table: for looking for one and going to it. The key of a row is the name of its table.
--
--   listed.table(tools, listing, name) -> Table. name: what it's called itself; hidden ones come last, and are written so
local results = require("results")
local tables = require("tables.table")
local walked = require("tables.sequential_table")

local M = {}

function M.table(tools, listing, name)
	--: is(tools, results.EventLoop); is(listing, tables.Listing); is(name, String)
	--: returns(tables.Table)
	local rows, at, has_hidden = {}, {}, false
	--: is(rows, List(tables.Row)); is(at, Map(String, Number))
	for _, is_hidden in ipairs({ false, true }) do
		for _, one in ipairs(listing.tables) do
			if one.is_hidden == is_hidden then
				local values = { one.name } --: is(values, List(tables.Value))
				if is_hidden then values[2], has_hidden = "hidden", true end
				rows[#rows + 1] = { key = one.name, values = values }
				at[one.name] = #rows
			end
		end
	end
	local names = { "Table" }
	if has_hidden then names[2] = "Visibility" end
	local columns = tables.columns(names, false)
	local blocks = walked.create_blocks_of_rows_in_memory(tools, rows, at)
	local own = walked.new({ event_loop = tools, columns = columns, blocks = blocks })
	return { name = name, columns = columns, kinds = {}, removes = false, read_rows = own.read_rows, count_rows = own.count_rows }
end

return M
