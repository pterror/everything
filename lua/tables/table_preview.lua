-- The beginning of the first table that there is somewhere, for a small look: a table in memory, so that nothing holds the file any longer.
--
--   first.read(tools, tables, told) -> Running: tells a Table with the first rows and columns of the one that is shown first, with their widths. Nothing else is read, so count_rows only counts these
local results = require("results")
local tables = require("tables.table")
local walked = require("tables.sequential_table")

local M = {}

-- As much as a small look has room for, and a little more: columns can be narrow, and rows can be hidden. Of a long text only so many bytes are kept.
local ROWS, COLUMNS, LONG, MOST_TRIED = 14, 10, 120, 5

local function short(value)
	--: is(value, tables.Value)
	--: returns(tables.Value)
	if type(value) == "string" then
		if #value > LONG then return (value:sub(1, LONG):gsub("[\192-\255]?[\128-\191]*$", "")) end
	end
	return value
end

-- Which one somebody sees first.
function M.find_default_table_name(listing)
	--: is(listing, tables.Listing)
	--: returns(Optional(String))
	local first = listing.tables[1]
	for i = #listing.tables, 1, -1 do
		local one = listing.tables[i]
		if one and not one.is_hidden then first = one end
	end
	return listing.active_table_name or first and first.name
end

local function in_memory(tools, from, rows, shape)
	--: is(tools, results.EventLoop); is(from, tables.Table); is(rows, List(tables.Row)); is(shape, Optional(tables.Shape))
	--: returns(tables.Table)
	local columns, at = {}, {}
	--: is(columns, List(tables.Column)); is(at, Map(String, Number))
	for i = 1, math.min(#from.columns, COLUMNS) do columns[i] = from.columns[i] end
	for i, row in ipairs(rows) do
		at[row.key] = i
		for k, value in ipairs(row.values) do row.values[k] = short(value) end
	end
	local blocks = walked.create_blocks_of_rows_in_memory(tools, rows, at)
	local own = walked.new({ event_loop = tools, columns = columns, blocks = blocks })
	local known = shape
	return { name = from.name, columns = columns, kinds = {}, removes = false, read_rows = own.read_rows, count_rows = own.count_rows, read_shape = known and function(told) return results.deliver_later(tools, told, results.success(known)) end or nil }
end

function M.read(tools, all, told)
	--: is(tools, results.EventLoop); is(all, tables.Tables); is(told, results.ResultCallback(tables.Table))
	--: returns(results.Operation)
	local steps = results.create_operation_sequence()
	steps.set_current_operation(all.list(function(listed)
		if listed.discriminator ~= "done" then return told(listed) end
		local first = M.find_default_table_name(listed.value)
		if not first then return told(results.failed("There is no table.")) end
		-- An empty one says little about a file that has others.
		local names = { first }
		--: is(names, List(String))
		for _, one in ipairs(listed.value.tables) do if #names < MOST_TRIED and one.name ~= first and not one.is_hidden then names[#names + 1] = one.name end end
		local function try(i)
			--: is(i, Number)
			--: returns()
			steps.set_current_operation(all.open(names[i] or first, function(opened)
				if opened.discriminator ~= "done" then return told(opened) end
				local table_ = opened.value
				local function read(shape)
					--: is(shape, Optional(tables.Shape))
					--: returns()
					steps.set_current_operation(table_.read_rows({ conditions = {}, order = {}, row_position = { discriminator = "first" }, count = ROWS, from_column = 1, to_column = math.min(#table_.columns, COLUMNS) }, function(rows)
						if rows.discriminator ~= "done" then return told(rows) end
						local all_rows, begins = rows.value.rows, {}
						--: is(begins, List(tables.Row))
						if #all_rows == 0 and i < #names then return try(i + 1) end
						for k = 1, math.min(ROWS, #all_rows) do begins[k] = all_rows[k] end
						told(results.success(in_memory(tools, table_, begins, shape)))
					end))
				end
				local read_shape = table_.read_shape
				if not read_shape then return read(nil) end
				steps.set_current_operation(read_shape(function(shape)
					if shape.discriminator == "stopped" then return told(shape) end
					read(shape.discriminator == "done" and shape.value or nil)
				end))
			end))
		end
		try(1)
	end))
	return steps.operation
end

return M
