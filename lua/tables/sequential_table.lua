-- For impls of tables that can only be read from the beginning on, such as files: any place in them, conditions and orders, without anybody else waiting while all rows are gone through.
--
--   walked.new({ tools, columns, blocks }) -> { read_rows, count_rows } of a Table, for these columns
--     Blocks: size: so many rows are in each but the last. read(i, told): the rows of block i, from 1 on, in their order, or nil if it's past the end. count(told): how many rows there are. guess() -> about the same, as far as it's known now, and whether it is that
--       index_of(key), which counts from 1, or nil: which row that key is; the row need not be there
--   walked.sign_of(conditions, order) -> the question as a text, to know it again
--   walked.in_slices(tools, steps, step, next): step(from) -> the next `from`, from 1 on, or nil once all is done; others have their turn in between. next() also if it was stopped
--   walked.reader(tools, advance, is_over) -> ensure(is_enough, next): for what is read from the beginning on, as far as somebody needs it. advance(next): reads one piece more. next() once is_enough() or is_over(), which can be at once
--   walked.sort(tools, steps, list, is_before, tell, next): tell(part): from 0 to 1. A list of Numbers, in place, in slices; those of which neither is before the other stay as they are
--
-- A question with conditions or an order goes through all rows once, and tells how far it is. Which rows it found is kept, so that whoever moves through them doesn't ask it again.
local property = require("search.property")
local results = require("results")
local tables = require("tables.table")

local M = {}

--: local Running = results.Operation
--: local Row = tables.Row
local Blocks = {} --: is_interface(Blocks)
Blocks.size = {} --: is_interface_field(Blocks.size, Number)
function Blocks.read(block_number, on_block_read)
	--: is(block_number, Number)
	--: is(on_block_read, results.ResultCallback(Optional(List(Row))))
	--: returns(Running)
end
function Blocks.count(on_rows_counted)
	--: is(on_rows_counted, results.ResultCallback(Number))
	--: returns(Running)
end
function Blocks.guess()
	--: returns(Number, Boolean)
end
function Blocks.find_row_index(row_key)
	--: is(row_key, String)
	--: returns(Optional(Number))
end
--: Options = { event_loop = results.EventLoop, columns = List(tables.Column), blocks = Blocks }
--: SequentialTableReader = { read_rows = Function({ tables.RowsRequest, results.ResultCallback(tables.RowPage) }, { Running }), count_rows = Function({ List(property.Condition), results.ResultCallback(Number) }, { Running }) }
-- at: the rows that were found, by their place in the table. place_of: the way back.
--: Found = { sign = String, at = List(Number), place_of = Map(Number, Number) }

-- So long others can wait. So many blocks and questions are kept.
local SLICE_MS, BLOCKS, QUESTIONS = 6, 64, 3
local RUN = 512
-- Which part of the time sorting takes to read the rows, about.
local READING = 0.55

-- How far two neighbors, list[a..a_end] and list[b..b_end], have come into one order.
--: Merging = { a = Number, a_end = Number, b = Number, b_end = Number }

-- Puts the next ones at the same places of `into`, up to `count` of them; whether all are there.
local function merge(list, into, own, count, is_before)
	--: is(list, List(Number)); is(into, List(Number)); is(own, Merging); is(count, Number); is(is_before, Function({ Number, Number }, { Boolean }))
	--: returns(Boolean)
	local a, a_end, b, b_end = own.a, own.a_end, own.b, own.b_end
	-- What is there already are those before a and those from the end of the first up to b.
	local to = a + b - a_end - 1
	for _ = 1, count do
		if a > a_end and b > b_end then break end
		local one, other = list[a] or 0, list[b] or 0
		if b > b_end or a <= a_end and not is_before(other, one) then
			into[to] = one
			a = a + 1
		else
			into[to] = other
			b = b + 1
		end
		to = to + 1
	end
	own.a, own.b = a, b
	return a > a_end and b > b_end
end

function M.in_slices(tools, steps, step, next_)
	--: is(tools, results.EventLoop); is(steps, results.OperationSequence); is(step, Function({ Number }, { Optional(Number) })); is(next_, Function({}, {}))
	--: returns()
	local at = 1
	local function go()
		--: returns()
		if steps.is_canceled() then return next_() end
		local ends_ms = tools.now_ms() + SLICE_MS
		repeat
			local following = step(at)
			if not following then return next_() end
			at = following
		until tools.now_ms() >= ends_ms
		tools.schedule(go, tools.now_ms())
	end
	go()
end

function M.sort(tools, steps, list, is_before, tell, next_)
	--: is(tools, results.EventLoop); is(steps, results.OperationSequence); is(list, List(Number)); is(is_before, Function({ Number, Number }, { Boolean })); is(tell, Function({ Number }, {})); is(next_, Function({}, {}))
	--: returns()
	local count = #list
	-- Passes over the whole list, of which there have been so many.
	local passes, passed = 1 + math.max(0, math.ceil(math.log(math.max(1, count) / RUN) / math.log(2))), 0
	local function pass(width, from_list, into)
		--: is(width, Number); is(from_list, List(Number)); is(into, List(Number))
		--: returns()
		if steps.is_canceled() then return next_() end
		if width >= count then
			if from_list == list then return next_() end
			return M.in_slices(tools, steps, function(from)
				if from > count then return nil end
				for i = from, math.min(count, from + RUN - 1) do list[i] = from_list[i] or 0 end
				return from + RUN
			end, next_)
		end
		local own = nil --: is(own, Optional(Merging))
		passed = passed + 1
		M.in_slices(tools, steps, function(from)
			if from > count then return nil end
			local now = own or { a = from, a_end = math.min(from + width - 1, count), b = math.min(from + width, count + 1), b_end = math.min(from + 2 * width - 1, count) } --: is(now, Merging)
			own = now
			tell((passed + from / count) / passes)
			if not merge(from_list, into, now, RUN, is_before) then return from end
			own = nil
			return from + 2 * width
		end, function() pass(width * 2, into, from_list) end)
	end
	M.in_slices(tools, steps, function(from)
		if from > count then return nil end
		tell(from / count / passes)
		local run, places = {}, {}
		--: is(run, List(Number)); is(places, Map(Number, Number))
		for i = from, math.min(count, from + RUN - 1) do
			local one = list[i] or 0
			run[#run + 1] = one
			places[one] = i
		end
		table.sort(run, function(a, b)
			if is_before(a, b) then return true elseif is_before(b, a) then return false end
			return (places[a] or 0) < (places[b] or 0)
		end)
		for i, one in ipairs(run) do list[from + i - 1] = one end
		return from + RUN
	end, function()
		local other = {} --: is(other, List(Number))
		pass(RUN, list, other)
	end)
end

--: Ensure = Function({ Function({}, { Boolean }), Function({}, {}) }, {})
-- What is known about a file that is read bit by bit. ensure(is_enough, next_): reads on until that. trouble: why it can't be read. count: the rows read.
--: FileReading = { ensure = Ensure, trouble = Optional(results.ErrorResult), count = Number }
--: is_data_type(FileReading)
--: Waiting = { is_enough = Function({}, { Boolean }), go = Function({}, {}) }
function M.reader(tools, advance, is_over)
	--: is(tools, results.EventLoop); is(advance, Function({ Function({}, {}) }, {})); is(is_over, Function({}, { Boolean }))
	--: returns(Ensure)
	local waiting, is_busy = {}, false
	--: is(waiting, List(Waiting))
	local function go_on()
		--: returns()
		local before = waiting
		waiting = {}
		for _, one in ipairs(before) do if is_over() or one.is_enough() then one.go() else waiting[#waiting + 1] = one end end
		is_busy = #waiting > 0
		if is_busy then advance(function() tools.schedule(go_on, tools.now_ms()) end) end
	end
	return function(is_enough, next_)
		--: is(is_enough, Function({}, { Boolean })); is(next_, Function({}, {}))
		if is_over() or is_enough() then return next_() end
		waiting[#waiting + 1] = { is_enough = is_enough, go = next_ }
		if is_busy then return end
		is_busy = true
		go_on()
	end
end

-- A question as a text, to know it again.
local function sign_of(conditions, order)
	--: is(conditions, List(property.Condition)); is(order, List(tables.Order))
	--: returns(String)
	local out = {}
	--: is(out, List(String))
	local function add(...)
		for _, one in ipairs({ ... }) do
			--: is(one, OneOf(String, Number, Boolean))
			local text = type(one) == "string" and one or type(one) == "number" and ("%.17g"):format(one) or tostring(one)
			out[#out + 1] = #text .. ":" .. text
		end
	end
	local function about(one)
		--: is(one, property.Condition)
		--: returns()
		add(one.discriminator)
		if one.discriminator == "not" then return about(one.condition) end
		if one.discriminator == "any of" then
			add(#one.conditions)
			for _, each in ipairs(one.conditions) do about(each) end
			return
		end
		add(one.name ~= nil, one.name or "")
		if one.discriminator == "text has" or one.discriminator == "text is" then add(one.text)
		elseif one.discriminator == "number from to" then add(one.min_number or "", one.max_number or "")
		elseif one.discriminator == "time from before" then add(one.from_unix_seconds or "", one.before_unix_seconds or "")
		elseif one.discriminator == "is so" then add(one.is_true)
		else add("") end
	end
	for _, one in ipairs(conditions) do about(one) end
	add("order")
	for _, one in ipairs(order) do add(one.column, one.is_descending) end
	return table.concat(out, " ")
end
M.sign_of = sign_of

-- Nobody is told before the function that they called has returned.
local function soon(tools, steps, start)
	--: is(tools, results.EventLoop); is(steps, results.OperationSequence); is(start, Function({}, {}))
	--: returns(results.OperationSequence)
	tools.schedule(start, tools.now_ms())
	return steps
end

-- Returns the blocks of a table whose rows are all in memory: one block with all of them.
function M.create_blocks_of_rows_in_memory(tools, rows, row_index_by_key)
	--: is(tools, results.EventLoop); is(rows, List(tables.Row)); is(row_index_by_key, Map(String, Number))
	--: returns(Blocks)
	local blocks = { size = math.max(1, #rows), guess = function() return #rows, true end, find_row_index = function(key) return row_index_by_key[key] end,
		count = function(told) return results.deliver_later(tools, told, results.success(#rows)) end,
		read = function(i, told)
			--: is(i, Number); is(told, results.ResultCallback(Optional(List(tables.Row))))
			if i > 1 then return results.deliver_later(tools, told, results.success(nil)) end
			return results.deliver_later(tools, told, results.success(rows))
		end } --: is(blocks, Blocks)
	return blocks
end

-- Returns the count function of the blocks of a file that is read bit by bit: it reads the rest of the file first.
-- skipped_row_count: rows of the file that aren't rows of the table, such as the row with the column names.
function M.create_row_count_function_of_file(tools, file_reading, skipped_row_count)
	--: is(tools, results.EventLoop); is(file_reading, FileReading); is(skipped_row_count, Number)
	--: returns(Function({ results.ResultCallback(Number) }, { results.Operation }))
	return function(told)
		--: is(told, results.ResultCallback(Number))
		tools.schedule(function()
			file_reading.ensure(function() return false end, function()
				local trouble = file_reading.trouble
				if trouble then return told(trouble) end
				told(results.success(math.max(0, file_reading.count - skipped_row_count)))
			end)
		end, tools.now_ms())
		return results.create_operation_sequence().operation
	end
end

function M.new(o)
	--: is(o, Options)
	--: returns(SequentialTableReader)
	local tools, blocks, columns = o.event_loop, o.blocks, o.columns
	local size = blocks.size
	local kept, order_of_use, questions = {}, {}, {}
	--: is(kept, Map(Number, List(Row))); is(order_of_use, List(Number)); is(questions, List(Found))
	-- next_(rows of the block, or nil past the end)
	local function block(steps, i, fail, next_)
		--: is(steps, results.OperationSequence); is(i, Number); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Optional(List(Row)) }, {}))
		--: returns()
		local known = kept[i]
		if known then return next_(known) end
		steps.set_current_operation(blocks.read(i, function(read)
			if read.discriminator ~= "done" then return fail(read) end
			local rows = read.value
			if rows then
				kept[i] = rows
				order_of_use[#order_of_use + 1] = i
				local oldest = order_of_use[#order_of_use - BLOCKS]
				if #order_of_use > BLOCKS and oldest then
					kept[oldest] = nil
					table.remove(order_of_use, 1)
				end
			end
			next_(rows)
		end))
	end

	local number_of = {}
	--: is(number_of, Map(String, Number))
	for i, column in ipairs(columns) do number_of[column.id] = i end

	-- Goes through all rows once.
	local function find(steps, conditions, order, tell, fail, next_)
		--: is(tell, Function({ results.Progress }, {}))
		--: is(steps, results.OperationSequence); is(conditions, List(property.Condition)); is(order, List(tables.Order)); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Found }, {}))
		--: returns()
		local sign = sign_of(conditions, order)
		for i, one in ipairs(questions) do
			if one.sign == sign then
				table.remove(questions, i)
				questions[#questions + 1] = one
				return next_(one)
			end
		end
		local at, by, wanted, fits = {}, {}, {}, tables.fitting(columns, conditions)
		--: is(at, List(Number)); is(by, List(Map(Number, tables.Value))); is(wanted, List(Number))
		for i, one in ipairs(order) do
			local number = number_of[one.column]
			if not number then return fail(results.failed("there is no column " .. one.column)) end
			by[i], wanted[i] = {}, number
		end
		local function finish()
			--: returns()
			if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
			local place_of = {}
			--: is(place_of, Map(Number, Number))
			M.in_slices(tools, steps, function(from)
				for i = from, from + RUN - 1 do
					local one = at[i]
					if not one then return nil end
					place_of[one] = i
				end
				return from + RUN
			end, function()
				if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
				local found = { sign = sign, at = at, place_of = place_of }
				--: is(found, Found)
				questions[#questions + 1] = found
				if #questions > QUESTIONS then table.remove(questions, 1) end
				next_(found)
			end)
		end
		local ends_ms = tools.now_ms() + SLICE_MS
		local function go(i)
			--: is(i, Number)
			--: returns()
			if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
			-- Not by way of what is kept, as this would drive out all that is in sight.
			local function look(rows)
				--: is(rows, Optional(List(Row)))
				--: returns()
				if not rows then
					if #order == 0 then return finish() end
					return M.sort(tools, steps, at, function(a, b)
						for k, one in ipairs(order) do
							local values = by[k]
							local how = values and tables.compare(tables.value_or_nothing(values[a]), tables.value_or_nothing(values[b])) or 0
							if how ~= 0 then
								-- Nothing comes last, whichever way it goes: whoever sorts wants to see what is there.
								local is_nothing = values and values[a] == nil or false
								if is_nothing or values and values[b] == nil then return not is_nothing end
								if one.is_descending then return how > 0 end
								return how < 0
							end
						end
						return false
					end, function(part) tell({ completed_count = math.floor((READING + (1 - READING) * part) * 1000), total_count = 1000, unit = "rows" }) end, finish)
				end
				for k, row in ipairs(rows) do
					if fits(row.values) then
						local index = (i - 1) * size + k
						at[#at + 1] = index
						for n, number in ipairs(wanted) do
							local values, column = by[n], columns[number]
							local value = tables.read(row.values[number], column and column.interpreted_type)
							if values and tables.get_value_type(value) ~= "nothing" then values[index] = value end
						end
					end
				end
				if tools.now_ms() < ends_ms then return go(i + 1) end
				tools.schedule(function()
					ends_ms = tools.now_ms() + SLICE_MS
					local all = blocks.guess()
					tell({ completed_count = math.floor(math.min(1, i * size / math.max(1, all)) * (#order > 0 and READING or 1) * 1000), total_count = 1000, unit = "rows" })
					go(i + 1)
				end, tools.now_ms())
			end
			local known = kept[i]
			if known then return look(known) end
			steps.set_current_operation(blocks.read(i, function(read)
				if read.discriminator ~= "done" then return fail(read) end
				look(read.value)
			end))
		end
		go(1)
	end

	local function sliced(row, at, from, to)
		--: is(row, Row); is(at, Number); is(from, Number); is(to, Number)
		--: returns(Row)
		local values, looks = row.values, row.cell_styles
		if from > 1 or to < #values then
			local own_values, own_looks = {}, {}
			--: is(own_values, List(tables.Value)); is(own_looks, List(tables.CellStyle))
			for i = from, math.min(to, #values) do
				own_values[#own_values + 1] = tables.value_or_nothing(values[i])
				own_looks[#own_looks + 1] = looks and looks[i] or {}
			end
			values, looks = own_values, looks and own_looks or nil
		end
		return { key = row.key, sort_position = at, number = row.number, values = values, cell_styles = looks, is_hidden = row.is_hidden, height_in_default_rows = row.height_in_default_rows, is_high_fixed = row.is_high_fixed }
	end

	local function read_rows(asked, told)
		--: is(asked, tables.RowsRequest); is(told, results.ResultCallback(tables.RowPage))
		--: returns(Running)
		local steps, place, count = results.create_operation_sequence_with_progress(), asked.row_position, math.max(1, asked.count)
		-- all: how many there are, or a guess. is_whole: whether it isn't one. row_at(i): the place in the table of the i-th row that was asked for
		local function tell(first, last, all, is_whole, row_at)
			--: is(first, Number); is(last, Number); is(all, Number); is(is_whole, Boolean); is(row_at, Function({ Number }, { Optional(Number) }))
			--: returns()
			first = math.max(1, first)
			local rows = {}
			--: is(rows, List(Row))
			local from, to = asked.from_column or 1, asked.to_column or math.huge
			local function go(i)
				--: is(i, Number)
				--: returns()
				local index = i <= last and row_at(i) or nil
				if not index then
					local ended, whole = i - 1, is_whole and all or math.max(all, i)
					local told_rows = { rows = rows, start_fraction = whole > 0 and (first - 1) / whole or 0, end_fraction = whole > 0 and math.min(1, ended / whole) or 1, is_first = first == 1, is_last = is_whole and ended >= all }
					--: is(told_rows, tables.RowPage)
					return told(results.success(told_rows))
				end
				block(steps, math.floor((index - 1) / size) + 1, told, function(own)
					local row = own and own[(index - 1) % size + 1]
					if not row then
						-- There are fewer than was guessed.
						all, is_whole = i - 1, true
						last = i - 1
						return go(i)
					end
					rows[#rows + 1] = sliced(row, i, from, to)
					go(i + 1)
				end)
			end
			go(first)
		end
		-- index_of(place in the table) -> the i-th that was asked for, or nil
		local function by_place(all, is_whole, row_at, index_of)
			--: is(all, Number); is(is_whole, Boolean); is(row_at, Function({ Number }, { Optional(Number) })); is(index_of, Function({ Number }, { Optional(Number) }))
			--: returns()
			if place.discriminator == "first" then return tell(1, count, all, is_whole, row_at)
			elseif place.discriminator == "last" then return tell(all - count + 1, all, all, is_whole, row_at)
			elseif place.discriminator == "about" then
				local first = math.floor((place.fraction or 0) * all) + 1
				return tell(math.min(first, all - count + 1), math.max(first, 1) + count - 1, all, is_whole, row_at)
			end
			local own = blocks.find_row_index(place.key or "")
			-- is_it: whether the one at that index is the row, or else the first behind it.
			local function beside(index, is_it)
				--: is(index, Number); is(is_it, Boolean)
				--: returns()
				if place.discriminator == "before" then return tell(index - count, index - 1, all, is_whole, row_at) end
				local first = place.discriminator == "after" and is_it and index + 1 or index
				tell(first, first + count - 1, all, is_whole, row_at)
			end
			local index = own and index_of(own)
			if index then return beside(index, true) end
			if not own or #asked.conditions == 0 then return told(results.failed("this row no longer exists")) end
			if #asked.order == 0 then
				local low, high = 1, all + 1
				while low < high do
					local middle = math.floor((low + high) / 2)
					if (row_at(middle) or 0) < own then low = middle + 1 else high = middle end
				end
				return beside(low, false)
			end
			find(steps, {}, asked.order, steps.report_progress, told, function(every)
				local at = every.place_of[own]
				if not at then return told(results.failed("this row no longer exists")) end
				while every.at[at] and not index_of(every.at[at] or 0) do at = at + 1 end
				beside(index_of(every.at[at] or 0) or all + 1, false)
			end)
		end
		local function as_it_is(i)
			--: is(i, Number)
			--: returns(Number)
			return i
		end
		if #asked.conditions == 0 and #asked.order == 0 then
			-- Where the end is has to be known only for these.
			if place.discriminator == "last" or place.discriminator == "about" then
				steps.set_current_operation(blocks.count(function(counted)
					if counted.discriminator ~= "done" then return told(counted) end
					by_place(counted.value, true, as_it_is, as_it_is)
				end))
			else soon(tools, steps, function()
				local all, is_whole = blocks.guess()
				by_place(all, is_whole, as_it_is, as_it_is)
			end) end
			return steps.operation
		end
		soon(tools, steps, function()
			find(steps, asked.conditions, asked.order, steps.report_progress, told, function(found)
				by_place(#found.at, true, function(i) return found.at[i] end, function(i) return found.place_of[i] end)
			end)
		end)
		return steps.operation
	end

	return { read_rows = read_rows, count_rows = function(conditions, told)
		--: is(conditions, List(property.Condition)); is(told, results.ResultCallback(Number))
		if #conditions == 0 then return blocks.count(told) end
		local steps = results.create_operation_sequence()
		soon(tools, steps, function()
			find(steps, conditions, {}, function() end, told, function(found) told(results.success(#found.at)) end)
		end)
		return steps.operation
	end }
end

M.Blocks = Blocks

return M
