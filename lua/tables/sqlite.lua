-- The tables of an SQLite database.
--
--   sqlite.tables({ tools, asking }) -> a table.Tables. asking: who asks the database, such as tables.sqlite_apart. One that isn't there is made when something is added
--
--   Asking: ask(lane, statements, steps, fail, next): each statement is one text. next: gets an Answer for each. "change": all of them are one transaction, and nothing happens if one of them fails; another program that writes means "not now"
--       Lanes, in each of which one is asked after the other: "quick": what somebody waits for who moves through a table. "long": what may go through all rows
--   Answer: next(): its next row, or nil
--
-- A part of a table is found by its key, so any place in it is as near as the first one. For a condition, or an order other than that of the keys, the keys of all rows that are meant are asked for once, and kept as long as the Table is.
-- Each column can hold any kind of value here, whatever type it was given, and what a column with a type makes of a value counts: "1" becomes 1 in a column of whole numbers. A change fails then.
-- What a view shows can be read, but not changed. Of large bytes only the size is read.
local search_folding = require("unicode.search_folding")
local property = require("search.property")
local results = require("results")
local tables = require("tables.table")
local walked = require("tables.sequential_table")
local hash = require("web.hash")

local M = {}

--: local Value = tables.Value
--: LaneName = OneOf("quick", "long", "change")
local Answer = {} --: is_interface(Answer)
function Answer.next()
	--: returns(Optional(List(Value)))
end
local DatabaseClient = {} --: is_interface(DatabaseClient)
function DatabaseClient.ask(lane_name, sql_statements, operation_sequence, on_statement_error, on_statements_answered)
	--: is(lane_name, LaneName)
	--: is(sql_statements, List(String))
	--: is(operation_sequence, results.OperationSequence)
	--: is(on_statement_error, Function({ results.ErrorResult }, {}))
	--: is(on_statements_answered, Function({ List(Answer) }, {}))
	--: returns()
end
--: Lane = { waiting = List(Function({}, {})), is_running = Boolean }
--: Options = { event_loop = results.EventLoop, database_client = DatabaseClient }
-- What is known of a table. has_number: whether SQLite counts its rows, and the key is that number. keys: the columns that say which row it is: a hidden one for most. A view has none, and is_view is also so of the rare table whose rows nothing tells apart: they are counted, and can't be changed. can_change: not what is calculated. are_texts: whether the type of the column makes texts of numbers (sqlite.org/datatype3.html, 3.1)
--: Shape = { name = String, columns = List(String), are_texts = List(Boolean), can_change = List(Boolean), keys = List(String), has_number = Boolean, is_view = Boolean }

-- What the count of a view's rows is called, and how many questions are kept.
local COUNTED, QUESTIONS = '"which row of it"', 3
local EXACT = 2 ^ 53
-- Of more bytes only the size is read. A row of an answer can have 2000 values, and this takes two for a column.
local LARGE, MOST_SIZED = 16384, 900
M.KINDS = { "text", "number", "nothing", "bytes", "integer" } --: is(M.KINDS, List(tables.ValueType))

local function hex(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub(".", function(one) return ("%02X"):format(one:byte() or 0) end))
end
local function unhex(text)
	--: is(text, String)
	--: returns(String)
	return (hash.bytes_from_hex(text))
end
local function named(name)
	--: is(name, String)
	--: returns(String)
	return '"' .. name:gsub('"', '""') .. '"'
end

local function literal(value)
	--: is(value, Value)
	--: returns(String)
	if type(value) == "string" then return value == "" and "''" or "CAST(X'" .. hex(value) .. "' AS TEXT)"
	elseif type(value) == "number" then
		if value % 1 == 0 and math.abs(value) < EXACT then return ("%.0f"):format(value) end
		if value ~= value then return "NULL" elseif value == math.huge then return "9e999" elseif value == -math.huge then return "-9e999" end
		-- A number with a point stays one.
		local text = ("%.17g"):format(value)
		return text:find("[.e]") and text or text .. ".0"
	elseif type(value) == "boolean" then return "NULL"
	elseif value.discriminator == "bytes" then return "X'" .. hex(value.bytes) .. "'"
	elseif value.discriminator == "integer" then return value.digits
	else return "NULL" end
end

local function problem_of(shape, values)
	--: is(shape, Shape); is(values, List(Value))
	--: returns(Optional(String))
	for _, value in ipairs(values) do
		if type(value) == "table" then
			if value.discriminator == "integer" then
				if not value.digits:find("^%-?%d+$") or tables.compare(value, { discriminator = "integer", digits = "9223372036854775807" }) > 0 or tables.compare(value, { discriminator = "integer", digits = "-9223372036854775808" }) < 0 then return "an integer doesn't fit into 64 bits" end
			else continue end
		end
	end
	return tables.problem_of(shape.name, M.KINDS, values)
end

-- A value of a key, with its kind before it, in digits that nothing in it can be mistaken for.
local function sign_of(value)
	--: is(value, Value)
	--: returns(String)
	if type(value) == "string" then return "t" .. hex(value)
	elseif type(value) == "number" then return "r" .. ("%.17g"):format(value)
	elseif type(value) == "boolean" then return "n"
	elseif value.discriminator == "bytes" then return "b" .. hex(value.bytes)
	elseif value.discriminator == "integer" then return "i" .. value.digits
	else return "n" end
end
local function value_of(sign)
	--: is(sign, String)
	--: returns(Value)
	local kind, inside = sign:sub(1, 1), sign:sub(2)
	if kind == "t" then return unhex(inside)
	elseif kind == "r" then return tonumber(inside) or 0
	elseif kind == "i" then return { discriminator = "integer", digits = inside }
	elseif kind == "b" then return { discriminator = "bytes", bytes = unhex(inside) } end
	return tables.NOTHING
end
local function digits_of(value)
	--: is(value, Optional(Value))
	--: returns(String)
	if type(value) == "number" then return ("%.0f"):format(value) end
	if type(value) == "table" then if value.discriminator == "integer" then return value.digits else return "" end end
	return ""
end
local function text_of(value)
	--: is(value, Optional(Value))
	--: returns(String)
	return type(value) == "string" and value or ""
end

-- Whether what is there is this value and nobody could tell them apart. Without the plus sign the type of the column would turn it into another one first.
local function is_it(name, value)
	--: is(name, String); is(value, Value)
	--: returns(String)
	local x = "(+" .. named(name) .. ")"
	local size = nil
	--: is(size, Optional(Number))
	if type(value) == "table" then if value.discriminator == "bytes" then size = value.size else size = nil end end
	if size then return ("typeof(%s)='blob' AND length(%s)=%d"):format(x, x, size) end
	local wanted = literal(value)
	return "typeof(" .. x .. ")=typeof(" .. wanted .. ") AND " .. x .. " COLLATE BINARY IS " .. wanted
end

local function all_of(answer)
	--: is(answer, Optional(Answer))
	--: returns(List(List(Value)))
	local rows = {}
	--: is(rows, List(List(Value)))
	if not answer then return rows end
	local row = answer.next()
	while row do rows[#rows + 1], row = row, answer.next() end
	return rows
end

-- What a condition is in SQL. SQLite knows nothing of folding beyond ASCII, so there are two: whether a row can meet it, and whether it surely does. What is only the first is looked at here.
local function condition_of(shape, ids, one)
	--: is(shape, Shape); is(ids, List(String)); is(one, property.Condition)
	--: returns(String, String)
	if one.discriminator == "not" then
		local may, must = condition_of(shape, ids, one.condition)
		return "(NOT " .. must .. ")", "(NOT " .. may .. ")"
	end
	local mays, musts = {}, {}
	--: is(mays, List(String)); is(musts, List(String))
	if one.discriminator == "any of" then
		for i, each in ipairs(one.conditions) do mays[i], musts[i] = condition_of(shape, ids, each) end
	else
		for i, id in ipairs(ids) do
			if one.name and one.name ~= id then continue end
			-- Without the plus sign the type of the column would turn a value into another one first.
			local x = "(+" .. named(shape.columns[i] or "") .. ")"
			local may, must = "0", "0"
			if one.discriminator == "has" then
				may = "typeof(" .. x .. ") IN ('text','integer','real')"
				must = may
			elseif one.discriminator == "number from to" then
				may = "(typeof(" .. x .. ") IN ('integer','real')" .. (one.min_number and " AND " .. x .. ">=" .. literal(one.min_number) or "") .. (one.max_number and " AND " .. x .. "<=" .. literal(one.max_number) or "") .. ")"
				must = may
			elseif one.discriminator == "text has" or one.discriminator == "text is" then
				local wanted, is_part = search_folding.fold_for_search(one.text), one.discriminator == "text has"
				local as = literal(wanted)
				local function fits(text)
					--: is(text, String)
					--: returns(String)
					return is_part and "instr(" .. text .. "," .. as .. ")>0" or text .. "=" .. as
				end
				-- As tables.text writes it, but for "Inf".
				local real = "(typeof(" .. x .. ")='real' AND " .. fits("lower(iif(" .. x .. "=CAST(" .. x .. " AS INTEGER) AND abs(" .. x .. ")<9007199254740992,CAST(CAST(" .. x .. " AS INTEGER) AS TEXT),format('%.15g'," .. x .. ")))") .. ")"
				local other = "(" .. x .. " GLOB '*[^ -~]*' OR instr(" .. x .. ",'  ')>0)"
				local number, own = "(typeof(" .. x .. ")='integer' AND " .. fits("CAST(" .. x .. " AS TEXT)") .. ")", fits("lower(" .. x .. ")")
				may = "((typeof(" .. x .. ")='text' AND (" .. own .. " OR " .. other .. ")) OR " .. number .. " OR " .. real .. ")"
				must = "((typeof(" .. x .. ")='text' AND " .. own .. " AND NOT " .. other .. ") OR " .. number .. " OR " .. real .. ")"
			else may = "0" end
			mays[#mays + 1], musts[#musts + 1] = may, must
		end
	end
	if #mays == 0 then return "0", "0" end
	return "(" .. table.concat(mays, " OR ") .. ")", "(" .. table.concat(musts, " OR ") .. ")"
end

-- What is to be done, and who gets which answer.
--: Doing = { statements = List(String), hears = Map(Number, Function({ Answer }, {})) }
--: Own = { table_ = tables.Table, add_changes = Function({ tables.TableChanges, tables.Called, Doing }, { Optional(String) }) }
-- keys: of the rows that were found, in their order.
--: Found = { sign = String, keys = List(String), index_of = Map(String, Number) }

function M.tables(options)
	--: is(options, Options)
	--: returns(tables.Tables)
	local tools, ask = options.event_loop, options.database_client.ask
	local function lane()
		--: returns(Lane)
		return { waiting = {}, is_running = false }
	end
	local quick, long, change_lane = lane(), lane(), lane()
	-- Starts when all that was asked before in this lane is over. start(steps, done)
	local function queued(name, start, told)
		--: is(name, LaneName)
		--: is(start, Function({ results.OperationSequence, results.ResultCallback(T) }, {})); is(told, results.ResultCallback(T))
		--: returns(results.Operation)
		local own, steps, has_begun, is_over = name == "quick" and quick or name == "long" and long or change_lane, results.create_operation_sequence(), false, false
		local function go_on()
			local following = table.remove(own.waiting, 1)
			own.is_running = following ~= nil
			if following then following() end
		end
		own.waiting[#own.waiting + 1] = function()
			if is_over then return go_on() end
			has_begun = true
			start(steps, function(result)
				-- Before the next: whoever hears it can ask for something else first.
				told(result)
				go_on()
			end)
		end
		if not own.is_running then
			own.is_running = true
			tools.schedule(go_on, tools.now_ms())
		end
		return { cancel = function()
			if has_begun then return steps.operation.cancel() end
			if is_over then return end
			is_over = true
			tools.schedule(function() told({ discriminator = "stopped" }) end, tools.now_ms())
		end }
	end

	local function table_of(shape)
		--: is(shape, Shape)
		--: returns(Own)
		local names, ids, key_count = shape.columns, {}, #shape.keys
		--: is(ids, List(String))
		local columns = tables.columns(names, false)
		for i, column in ipairs(columns) do
			ids[i] = column.id
			column.is_fixed, column.holds = not shape.can_change[i] or nil, shape.are_texts[i] and "text" or nil
		end
		local from = " FROM main." .. named(shape.name)
		if shape.is_view then from = " FROM (SELECT row_number() OVER () AS " .. COUNTED .. ",*" .. from .. ")" end
		local by_number = shape.has_number or shape.is_view
		local key_order = table.concat(shape.keys, ",")
		-- What the key is called whose values are these, from the first one of a row on.
		local function key_of(row)
			--: is(row, List(Value))
			--: returns(String)
			if by_number then return digits_of(row[1]) end
			local parts = {}
			--: is(parts, List(String))
			for i = 1, key_count do parts[i] = sign_of(tables.value_or_nothing(row[i])) end
			return table.concat(parts, "|")
		end

		local function key_values(key)
			--: is(key, String)
			--: returns(List(Value))
			local values = {}
			--: is(values, List(Value))
			if by_number then values[1] = { discriminator = "integer", digits = key:match("^%-?%d+$") or "0" } else for one in (key .. "|"):gmatch("([^|]*)|") do values[#values + 1] = value_of(one) end end
			return values
		end
		local function key_literals(key)
			--: is(key, String)
			--: returns(List(String))
			local out = {}
			--: is(out, List(String))
			for i, value in ipairs(key_values(key)) do out[i] = literal(value) end
			return out
		end
		local function where_key(literals)
			--: is(literals, List(String))
			--: returns(String)
			local parts = {}
			--: is(parts, List(String))
			for i, key in ipairs(shape.keys) do parts[i] = key .. " IS " .. (literals[i] or "NULL") end
			return " WHERE " .. table.concat(parts, " AND ")
		end

		-- Which columns are asked for.
		local function span(asked)
			--: is(asked, tables.RowsRequest)
			--: returns(Number, Number)
			return math.max(1, asked.from_column or 1), math.min(#names, asked.to_column or #names)
		end
		local function is_sized(first, last)
			--: is(first, Number); is(last, Number)
			--: returns(Boolean)
			return last - first < MOST_SIZED
		end
		local function row_of(line, first, last)
			--: is(line, List(Value)); is(first, Number); is(last, Number)
			--: returns(tables.Row)
			local values, count = {}, last - first + 1
			--: is(values, List(Value))
			for i = 1, count do
				values[i] = tables.value_or_nothing(line[key_count + i])
				local size = is_sized(first, last) and line[key_count + count + i] or nil
				if type(size) == "number" then values[i] = { discriminator = "bytes", bytes = "", size = size } end
			end
			return { key = key_of(line), sort_position = 0, number = nil, values = values, cell_styles = nil, is_hidden = nil }
		end
		local function selection(first, last)
			--: is(first, Number); is(last, Number)
			--: returns(String)
			local out, sizes = { key_order }, {}
			--: is(out, List(String)); is(sizes, List(String))
			for i = first, last do
				local x = named(names[i] or "")
				local is_large = ("typeof(%s)='blob' AND length(%s)>%d"):format(x, x, LARGE)
				if is_sized(first, last) then out[#out + 1], sizes[#sizes + 1] = "iif(" .. is_large .. ",NULL," .. x .. ")", "iif(" .. is_large .. ",length(" .. x .. "),NULL)" else out[#out + 1] = x end
			end
			for _, size in ipairs(sizes) do out[#out + 1] = size end
			return table.concat(out, ",")
		end

		-- By the hidden number, which any place among them can be found by.
		local function by_key(lane, asked, steps, done)
			--: is(lane, LaneName); is(asked, tables.RowsRequest); is(steps, results.OperationSequence); is(done, results.ResultCallback(tables.RowPage))
			--: returns()
			local place, key, count = asked.row_position, shape.keys[1] or "", ("%d"):format(math.max(1, asked.count))
			local first, last = span(asked)
			local lowest, highest = "(SELECT min(" .. key .. ")" .. from .. ")", "(SELECT max(" .. key .. ")" .. from .. ")"
			local own, how, is_down = key_literals(place.key or "0")[1] or "0", "", false
			if place.discriminator == "after" then how = " WHERE " .. key .. ">" .. own
			elseif place.discriminator == "from" then how = " WHERE " .. key .. ">=" .. own
			elseif place.discriminator == "before" then how, is_down = " WHERE " .. key .. "<" .. own, true
			elseif place.discriminator == "last" then is_down = true
			elseif place.discriminator == "about" then how = (" WHERE %s>=CAST(%s+(%s-%s)*%.17g AS INTEGER)"):format(key, lowest, highest, lowest, place.fraction or 0) end
			ask(lane, { "SELECT " .. lowest .. "," .. highest, "SELECT " .. selection(first, last) .. from .. how .. " ORDER BY " .. key .. (is_down and " DESC" or "") .. " LIMIT " .. count }, steps, done, function(answers)
				local ends, lines, rows = all_of(answers[1])[1] or {}, all_of(answers[2]), {}
				--: is(rows, List(tables.Row))
				for i = 1, #lines do
					local line = lines[is_down and #lines + 1 - i or i]
					if line then
						local row = row_of(line, first, last)
						row.sort_position, rows[#rows + 1] = tonumber(row.key), row
					end
				end
				local lowest_key, highest_key = digits_of(ends[1]), digits_of(ends[2])
				local low, high = tonumber(lowest_key) or 0, tonumber(highest_key) or 0
				local function part_of(row, by)
					--: is(row, Optional(tables.Row)); is(by, Number)
					--: returns(Number)
					if not row then return (place.discriminator == "after" or place.discriminator == "about") and 1 or 0 end
					return ((tonumber(row.key) or 0) - low + by) / (high - low + 1)
				end
				local top, bottom = rows[1], rows[#rows]
				local told = { rows = rows, start_fraction = part_of(top, 0), end_fraction = part_of(bottom, 1), is_first = top and top.key == lowest_key or not top and (lowest_key == "" or place.discriminator == "before"), is_last = bottom and bottom.key == highest_key or not bottom and (highest_key == "" or place.discriminator ~= "before") }
				--: is(told, tables.RowPage)
				done(results.success(told))
			end)
		end

		local questions = {}
		--: is(questions, List(Found))
		local function known(conditions, order)
			--: is(conditions, List(property.Condition)); is(order, List(tables.Order))
			--: returns(Boolean)
			local sign = walked.sign_of(conditions, order)
			for _, one in ipairs(questions) do if one.sign == sign then return true end end
			return false
		end
		local function find(lane, conditions, order, steps, fail, next_)
			--: is(lane, LaneName); is(conditions, List(property.Condition)); is(order, List(tables.Order)); is(steps, results.OperationSequence); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Found }, {}))
			--: returns()
			local sign = walked.sign_of(conditions, order)
			for i, one in ipairs(questions) do
				if one.sign == sign then
					table.remove(questions, i)
					questions[#questions + 1] = one
					return next_(one)
				end
			end
			local sorted, mays, musts, looked_at = {}, {}, {}, {}
			--: is(sorted, List(String)); is(mays, List(String)); is(musts, List(String)); is(looked_at, List(Number))
			for _, one in ipairs(order) do
				local name = nil
				--: is(name, Optional(String))
				for i, id in ipairs(ids) do if id == one.column then name = names[i] end end
				if not name then return fail(results.failed("there is no column " .. one.column)) end
				sorted[#sorted + 1] = "(+" .. named(name) .. ") IS NULL,(+" .. named(name) .. ") COLLATE BINARY" .. (one.is_descending and " DESC" or "")
			end
			sorted[#sorted + 1] = key_order
			for i, one in ipairs(conditions) do mays[i], musts[i] = condition_of(shape, ids, one) end
			local sql = "SELECT " .. key_order
			if #conditions > 0 then
				-- Of those that aren't sure, what the conditions are about.
				local sure = "(" .. table.concat(musts, " AND ") .. ")"
				sql = sql .. "," .. sure
				for i, id in ipairs(ids) do
					local is_meant = false
					for _, one in ipairs(conditions) do is_meant = is_meant or property.condition_depends_on_text(one, id) end
					if is_meant then
						looked_at[#looked_at + 1] = i
						sql = sql .. ",iif(" .. sure .. " OR typeof(" .. named(names[i] or "") .. ")='blob',NULL," .. named(names[i] or "") .. ")"
					end
				end
				sql = sql .. from .. " WHERE " .. table.concat(mays, " AND ")
			else sql = sql .. from end
			ask(lane, { sql .. " ORDER BY " .. table.concat(sorted, ",") }, steps, fail, function(answers)
				local answer = answers[1]
				local found = { sign = sign, keys = {}, index_of = {} } --: is(found, Found)
				walked.in_slices(tools, steps, function(at)
					for _ = 1, 1000 do
						local line = answer and answer.next()
						if not line then return nil end
						local is_meant = #conditions == 0 or line[key_count + 1] == 1
						if not is_meant then
							local values = {}
							--: is(values, List(Value))
							for k = 1, #names do values[k] = tables.NOTHING end
							for k, number in ipairs(looked_at) do values[number] = tables.value_or_nothing(line[key_count + 1 + k]) end
							is_meant = tables.fits(columns, values, conditions)
						end
						if is_meant then
							local key = key_of(line)
							found.keys[#found.keys + 1] = key
							found.index_of[key] = #found.keys
						end
					end
					return at + 1000
				end, function()
					if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
					questions[#questions + 1] = found
					if #questions > QUESTIONS then table.remove(questions, 1) end
					next_(found)
				end)
			end)
		end

		local function read_rows(asked, told)
			--: is(asked, tables.RowsRequest); is(told, results.ResultCallback(tables.RowPage))
			--: returns(results.Operation)
			local is_by_key = shape.has_number and #asked.conditions == 0 and #asked.order == 0
			local lane = (is_by_key or known(asked.conditions, asked.order)) and "quick" or "long" --: is(lane, LaneName)
			return queued(lane, function(steps, done)
				--: is(steps, results.OperationSequence); is(done, results.ResultCallback(tables.RowPage))
				if is_by_key then return by_key(lane, asked, steps, done) end
				find(lane, asked.conditions, asked.order, steps, done, function(found)
					local place, count, all = asked.row_position, math.max(1, asked.count), #found.keys
					local function tell_from(from_row, to_row)
						--: is(from_row, Number); is(to_row, Number)
						--: returns()
						from_row, to_row = math.max(1, from_row), math.min(all, to_row)
						local first, last = span(asked)
						local wanted = {}
						--: is(wanted, List(String))
						for i = from_row, to_row do wanted[#wanted + 1] = "(" .. table.concat(key_literals(found.keys[i] or ""), ",") .. ")" end
						local function tell(lines)
							--: is(lines, List(List(Value)))
							--: returns()
							local by_name, rows = {}, {}
							--: is(by_name, Map(String, tables.Row)); is(rows, List(tables.Row))
							for _, line in ipairs(lines) do
								local row = row_of(line, first, last)
								by_name[row.key] = row
							end
							-- One that was removed since is left out.
							for i = from_row, to_row do
								local row = by_name[found.keys[i] or ""]
									if row then row.sort_position, rows[#rows + 1] = i, row end
							end
							local part = { rows = rows, start_fraction = all > 0 and (from_row - 1) / all or 0, end_fraction = all > 0 and to_row / all or 1, is_first = from_row <= 1, is_last = to_row >= all } --: is(part, tables.RowPage)
							done(results.success(part))
						end
						if #wanted == 0 then return tell({}) end
						ask(lane, { "SELECT " .. selection(first, last) .. from .. " WHERE (" .. key_order .. ") IN (VALUES " .. table.concat(wanted, ",") .. ")" }, steps, done, function(answers) tell(all_of(answers[1])) end)
					end
					-- is_it: whether the one at that index is the row, or else the first behind it.
					local function beside(own, is_it)
						--: is(own, Number); is(is_it, Boolean)
						--: returns()
						if place.discriminator == "before" then return tell_from(own - count, own - 1) end
						local from_row = place.discriminator == "after" and is_it and own + 1 or own
						tell_from(from_row, from_row + count - 1)
					end
					if place.discriminator == "first" then return tell_from(1, count)
					elseif place.discriminator == "last" then return tell_from(all - count + 1, all)
					elseif place.discriminator == "about" then
						local from_row = math.max(1, math.min(math.floor((place.fraction or 0) * all) + 1, all - count + 1))
						return tell_from(from_row, from_row + count - 1)
					end
					local key = place.key or ""
					local own = found.index_of[key]
					if own then return beside(own, true) end
					if #asked.conditions == 0 then return done(results.failed("this row no longer exists")) end
					if shape.has_number and #asked.order == 0 then
						local low, high, wanted = 1, all + 1, tonumber(key) or 0
						while low < high do
							local middle = math.floor((low + high) / 2)
							if (tonumber(found.keys[middle] or "") or 0) < wanted then low = middle + 1 else high = middle end
						end
						return beside(low, false)
					end
					find(lane, {}, asked.order, steps, done, function(every)
						local at = every.index_of[key]
						if not at then return done(results.failed("this row no longer exists")) end
						while every.keys[at] and not found.index_of[every.keys[at] or ""] do at = at + 1 end
						beside(found.index_of[every.keys[at] or ""] or all + 1, false)
					end)
				end)
			end, told)
		end

		local result = { name = shape.name, columns = columns, kinds = M.KINDS, adds = not shape.is_view and "at the end" or nil, removes = not shape.is_view, read_rows = read_rows, count_rows = function(conditions, told)
			--: is(conditions, List(property.Condition)); is(told, results.ResultCallback(Number))
			local lane = #conditions > 0 and known(conditions, {}) and "quick" or "long" --: is(lane, LaneName)
			return queued(lane, function(steps, done)
				--: is(steps, results.OperationSequence); is(done, results.ResultCallback(Number))
				if #conditions > 0 then return find(lane, conditions, {}, steps, done, function(found) done(results.success(#found.keys)) end) end
				ask(lane, { "SELECT count(*)" .. from }, steps, done, function(answers) done(results.success(tonumber(digits_of((all_of(answers[1])[1] or {})[1])) or 0)) end)
			end, told)
		end, read_shape = nil, first_row_as_names = nil, read_column_as = nil } --: is(result, tables.Table)

		-- Adds what changes this table, or says why it can't.
		local function add_changes(changes, called, doing)
			--: is(changes, tables.TableChanges); is(called, tables.Called); is(doing, Doing)
			--: returns(Optional(String))
			if shape.is_view then return shape.name .. " is a view and can't be changed" end
			local itself, out = "main." .. named(shape.name), doing.statements
			local problem = nil
			--: is(problem, Optional(String))
			local function hear_key(hear)
				--: is(hear, Function({ String }, {}))
				--: returns()
				doing.hears[#out] = function(answer) hear(key_of(answer.next() or {})) end
			end
			local function as_it_was(row)
				--: is(row, tables.ChangedRow)
				--: returns(String)
				local where = where_key(key_literals(row.key))
				for _, cell in ipairs(row.cells) do where = where .. " AND " .. is_it(names[cell.column] or "", cell.was) end
				return where
			end
			for _, row in ipairs(changes.removed) do
				out[#out + 1] = "DELETE FROM " .. itself .. as_it_was(row)
				out[#out + 1] = "INSERT INTO temp.was SELECT changes()"
			end
			for _, row in ipairs(changes.changed) do
				local sets, new_key, checks = {}, key_literals(row.key), {}
				--: is(sets, List(String)); is(checks, List(String))
				local is_renamed = false
				for _, cell in ipairs(row.cells) do
					local name = names[cell.column]
					if not name then return "there is no such column" end
					if tables.is_same_value(cell.value, cell.was) then continue end
					problem = problem or problem_of(shape, { cell.value })
					if not shape.can_change[cell.column] then problem = problem or name .. " is a generated column" end
					sets[#sets + 1] = named(name) .. "=" .. literal(cell.value)
					checks[#checks + 1] = " AND " .. is_it(name, cell.value)
					for k, key in ipairs(shape.keys) do if key == named(name) then new_key[k], is_renamed = literal(cell.value), true end end
				end
				if #sets > 0 then
					out[#out + 1] = "UPDATE " .. itself .. " SET " .. table.concat(sets, ",") .. as_it_was(row)
					out[#out + 1] = "INSERT INTO temp.was SELECT changes()"
					-- What is the hidden key itself changes with it, so the row is found by that.
					out[#out + 1] = "INSERT INTO temp.made SELECT count(*)" .. from .. where_key(new_key) .. table.concat(checks)
				end
				if is_renamed then
					out[#out + 1] = "SELECT " .. key_order .. from .. where_key(new_key)
					hear_key(function(key) called.others[row.key] = key end)
				end
			end
			for number, row in ipairs(changes.added) do
				local given, written, checks = {}, {}, {}
				--: is(given, List(String)); is(written, List(String)); is(checks, List(String))
				if #row.values > #names then problem = problem or ("this table has %d columns, not %d"):format(#names, #row.values) end
				problem = problem or problem_of(shape, row.values)
				for i, value in ipairs(row.values) do
					local name = names[i]
					if name and tables.get_value_type(value) ~= "nothing" then
						if not shape.can_change[i] then problem = problem or name .. " is a generated column: it must be empty in a new row" end
						given[#given + 1], written[#written + 1] = named(name), literal(value)
						checks[#checks + 1] = " AND " .. is_it(name, value)
					end
				end
				-- What nothing is said of is what the table has for that, such as the next number.
				out[#out + 1] = "INSERT INTO " .. itself .. (#given > 0 and "(" .. table.concat(given, ",") .. ") VALUES(" .. table.concat(written, ",") .. ")" or " DEFAULT VALUES")
				local where = shape.has_number and " WHERE " .. (shape.keys[1] or "") .. "=last_insert_rowid()" or " WHERE 1"
				-- The key first: once a line is in "made", last_insert_rowid is its number.
				out[#out + 1] = "SELECT " .. key_order .. from .. where .. table.concat(checks) .. " LIMIT 1"
				hear_key(function(key) called.added[number] = key end)
				out[#out + 1] = "INSERT INTO temp.made SELECT count(*)>0" .. from .. where .. table.concat(checks)
			end
			return problem
		end
		return { table_ = result, add_changes = add_changes }
	end

	-- What there is of these tables, in their order. One that isn't there is left out.
	local function read_own(names, steps, done)
		--: is(names, List(String)); is(steps, results.OperationSequence); is(done, results.ResultCallback(List(Own)))
		--: returns()
		local statements = {}
		--: is(statements, List(String))
		for i, name in ipairs(names) do statements[i] = "SELECT t.name,t.type,t.wr,c.name,c.pk,c.hidden,upper(c.type) FROM pragma_table_list AS t JOIN pragma_table_xinfo(" .. literal(name) .. ") AS c WHERE t.schema='main' AND t.name=" .. literal(name) .. " ORDER BY c.cid" end
		ask("quick", statements, steps, done, function(answers)
			local shapes, marks, numbers = {}, {}, {}
			--: is(shapes, List(Shape)); is(marks, Map(Shape, List(String))); is(numbers, Map(Shape, List(String)))
			for _, answer in ipairs(answers) do
				local shape = nil
				--: is(shape, Optional(Shape))
				for _, line in ipairs(all_of(answer)) do
					local column, hidden = text_of(line[4]), line[6]
					if not shape then
						local new = { name = text_of(line[1]), columns = {}, are_texts = {}, can_change = {}, keys = {}, has_number = false, is_view = line[2] == "view" } --: is(new, Shape)
						local place = #shapes + 1
						shapes[place], marks[new], numbers[new] = new, {}, {}
						shape = shapes[place]
					end
					-- 1: a column that a virtual table hides; 2 and 3: calculated.
					local kind = text_of(line[7])
					if hidden ~= 1 then shape.are_texts[#shape.are_texts + 1] = not kind:find("INT", 1, true) and (kind:find("CHAR", 1, true) or kind:find("CLOB", 1, true) or kind:find("TEXT", 1, true)) ~= nil end
					if hidden ~= 1 then shape.columns[#shape.columns + 1], shape.can_change[#shape.can_change + 1] = column, hidden == 0 end
					local place, own, number = tonumber(digits_of(line[5])) or 0, marks[shape], numbers[shape]
					if line[3] == 1 and place > 0 and own then own[#own + 1] = named(column) end
					-- "INTEGER PRIMARY KEY" is another name for the hidden key, unless there are more than one.
					if line[3] == 0 and place > 0 and number then number[#number + 1] = line[7] == "INTEGER" and named(column) or "" end
				end
			end
			local all = {}
			--: is(all, List(Own))
			for i, shape in ipairs(shapes) do
				local own = marks[shape] or {}
				for k = 1, #own do shape.keys[k] = own[k] end
				local number = numbers[shape] or {}
				if #number == 1 and number[1] ~= "" then shape.keys[1] = number[1] end
				if #own == 0 and #shape.keys == 0 and not shape.is_view then
					-- A column can take one of the names of the hidden key, but hardly all three.
					for _, name in ipairs({ "rowid", "_rowid_", "oid" }) do
						local is_taken = false
						for _, column in ipairs(shape.columns) do is_taken = is_taken or column:lower() == name end
						if not is_taken and #shape.keys == 0 then shape.keys[1] = name end
					end
				end
				shape.has_number = #own == 0 and #shape.keys == 1
				if #shape.keys == 0 then shape.is_view, shape.keys[1] = true, COUNTED end
				all[i] = table_of(shape)
			end
			done(results.success(all))
		end)
	end
	local function list(told)
		--: is(told, results.ResultCallback(tables.Listing))
		--: returns(results.Operation)
		return queued("quick", function(steps, done)
			--: is(steps, results.OperationSequence); is(done, results.ResultCallback(tables.Listing))
			-- Tables that belong to a virtual one are "shadow", and SQLite's own are called sqlite_…
			ask("quick", { "SELECT name FROM pragma_table_list WHERE schema='main' AND type IN ('table','view','virtual') AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name" }, steps, done, function(answers)
				local all = {}
				--: is(all, List(tables.Named))
				for i, line in ipairs(all_of(answers[1])) do all[i] = { name = text_of(line[1]), is_hidden = false } end
				local listing = { tables = all, active_table_name = nil } --: is(listing, tables.Listing)
				done(results.success(listing))
			end)
		end, told)
	end
	local function open(name, told)
		--: is(name, String); is(told, results.ResultCallback(tables.Table))
		--: returns(results.Operation)
		return queued("quick", function(steps, done)
			--: is(steps, results.OperationSequence); is(done, results.ResultCallback(tables.Table))
			read_own({ name }, steps, function(read)
				if read.discriminator ~= "done" then return done(read) end
				local own = read.value[1]
				done(own and results.success(own.table_) or results.failed("there is no table " .. name))
			end)
		end, told)
	end
	local function change(all, told)
		--: is(all, List(tables.TableChanges)); is(told, results.ResultCallback(List(tables.Called)))
		--: returns(results.Operation)
		return queued("change", function(steps, done)
			--: is(steps, results.OperationSequence); is(done, results.ResultCallback(List(tables.Called)))
			local names = {}
			--: is(names, List(String))
			for i, changes in ipairs(all) do names[i] = changes.table_name end
			read_own(names, steps, function(listed)
				if listed.discriminator ~= "done" then return done(listed) end
				-- What is said of a row that isn't there as it was, or twice, is an error in the transaction, so that nothing of it happens.
				local doing, called = { statements = { 'CREATE TEMP TABLE was(count INTEGER CONSTRAINT "as it was" CHECK (count=1))', 'CREATE TEMP TABLE made(count INTEGER CONSTRAINT "as it is" CHECK (count=1))' }, hears = {} }, {}
				--: is(doing, Doing); is(called, List(tables.Called))
				for i, changes in ipairs(all) do
					local own = nil
					--: is(own, Optional(Own))
					for _, one in ipairs(listed.value) do if one.table_.name == changes.table_name then own = one end end
					if not own then return done(results.failed("the table " .. changes.table_name .. " no longer exists")) end
					called[i] = { added = {}, moved = {}, others = {} }
					local problem = own.add_changes(changes, called[i], doing)
					if problem then return done(results.failed(problem)) end
				end
				ask("change", doing.statements, steps, function(trouble)
					if trouble.discriminator == "failed" and trouble.error_message:find("as it was", 1, true) then return done(results.failed("a row has been changed or removed since it was loaded")) end
					if trouble.discriminator == "failed" and trouble.error_message:find("as it is", 1, true) then return done(results.failed("the table would convert one of these values to a different one")) end
					done(trouble)
				end, function(answers)
					for i, answer in ipairs(answers) do
						local hear = doing.hears[i]
						if hear then hear(answer) end
					end
					done(results.success(called))
				end)
			end)
		end, told)
	end
	return { list = list, open = open, change = change, add_table = function(new, told)
		--: is(new, tables.NewTable); is(told, results.ResultCallback(tables.Table))
		local names = {}
		--: is(names, List(String))
		for i, name in ipairs(new.column_names) do names[i] = named(name) end
		if #names == 0 then return results.deliver_later(tools, told, results.failed("a table needs a column")) end
		local steps = results.create_operation_sequence()
		steps.set_current_operation(queued("change", function(own_steps, done)
			--: is(own_steps, results.OperationSequence); is(done, results.ResultCallback(results.NoValue))
			ask("change", { "CREATE TABLE main." .. named(new.name) .. "(" .. table.concat(names, ",") .. ")" }, own_steps, done, function() done(results.success_without_value) end)
		end, function(added)
			if added.discriminator ~= "done" then return told(added) end
			steps.set_current_operation(open(new.name, told))
		end))
		return steps.operation
	end }
end

M.Answer, M.DatabaseClient = Answer, DatabaseClient

return M
