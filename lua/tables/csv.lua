-- Tables in files with commas or the like between the values (RFC 4180).
--
--   csv.file(tools, look, options) -> a table.Tables of the one table in a file. look(told): tells the file, a file.File, as it is now (folder.find). options: { name, separator, has_names }
--     separator: "," or whatever one sign is there instead. has_names: whether the first row has the names of the columns. nil for either: guessed from how the file begins
--   csv.tables(tools, folder, options) -> a table.Tables: each file of a folder whose name ends in ".csv" is one, by what is before that. Only one of them can be changed at a time
--   csv.edits(tools, content, options, changes, told) -> tells what has to be replaced in the text to make these changes, and what the rows are called then: for whoever has the text open. csv.with(content, parts) -> the text with that
--   csv.guess(content) -> options, of which has_names is only a guess
--
-- All values are texts, and nothing else can be written: what "007" or "1/2" means the file doesn't say. Column.reads is a guess by the first rows, for sorting and looking for something. A change writes only the fields that are others then:
-- all else stays byte by byte, and so does how it's quoted.
-- Only what is asked for is read, but where the rows are is only known from the beginning on, as each quotation mark can change what the next line end means. That is found out once, beside everything else, as far as somebody asks. A row's
-- key is its number, counting the one with the names, but not lines with nothing in them.
local edits = require("text.edit")
local files = require("files.file")
local folders = require("folders.folder")
local results = require("results")
local tables = require("tables.table")
local walked = require("tables.sequential_table")

local M = {}

--: Options = { name = String, separator = Optional(String), has_names = Optional(Boolean) }
--: Guess = { name = String, separator = String, has_names = Boolean }
-- Where a row and its fields are in the content: the first byte, and that after the last.
--: Field = { from = Number, to = Number, is_quoted = Boolean }
--: Line = { from = Number, to = Number, next_at = Number, fields = List(Field) }
-- parts: in their order, none within another; each says where it is in the text as it was.
--: Edits = { parts = List(edits.TextReplacement), called = tables.Called }
-- How many rows are in a block, and by how many the kinds of columns are guessed; how much is read of a file at once, to find its rows and for a block.
local BLOCK, GUESSED_BY, PIECE, AHEAD = 64, 1000, 2 ^ 20, 2 ^ 18
local KINDS = { "text" } --: is(KINDS, List(tables.ValueType))

-- Reads on from where it stopped, and stops again after so many bytes. at: past the end if that was all
--: Reading = { at = Number, lines = List(Line) }
local function read_on(content, separator, reading, most_bytes)
	--: is(content, String); is(separator, String); is(reading, Reading); is(most_bytes, Number)
	--: returns(Optional(String))
	local lines, at = reading.lines, reading.at
	local last = at + most_bytes
	-- The mark of the byte order that Excel begins with isn't a part of the first field.
	if at == 1 and content:sub(1, 3) == "\239\187\191" then at = 4 end
	local stop = "[\r\n%" .. separator .. "]"
	while at <= #content and at < last do
		local line = { from = at, to = at, next_at = at, fields = {} }
		--: is(line, Line)
		while true do
			local from, is_quoted = at, content:sub(at, at) == '"'
			if is_quoted then
				at = at + 1
				while true do
					local ends = content:find('"', at, true)
					if not ends then return ("the quotation mark at byte %d is never closed"):format(from - 1) end
					at = ends + 1
					if content:sub(at, at) ~= '"' then break end
					at = at + 1
				end
				-- With more behind it, it isn't what the RFC allows. Then the field says what is written there, marks and all.
				if at <= #content and not content:find("^[\r\n]", at) and content:sub(at, at) ~= separator then
					is_quoted = false
					at = content:find(stop, at) or #content + 1
				end
			else at = content:find(stop, at) or #content + 1 end
			line.fields[#line.fields + 1] = { from = from, to = at, is_quoted = is_quoted }
			if content:sub(at, at) ~= separator then break end
			at = at + 1
		end
		line.to = at
		if content:sub(at, at + 1) == "\r\n" then at = at + 2 elseif at <= #content then at = at + 1 end
		line.next_at = at
		-- An empty line has no values.
		if line.to > line.from then lines[#lines + 1] = line end
	end
	reading.at = at
	return nil
end
-- Where the row at `at` is over: the first byte of the next one. nil: it goes on past the content, or perhaps does.
local function next_row(content, separator, at, is_whole)
	--: is(content, String); is(separator, String); is(at, Number); is(is_whole, Boolean)
	--: returns(Optional(Number))
	local from = at
	while true do
		local found = content:find('[\r\n"]', at)
		if not found then return is_whole and #content + 1 or nil end
		local byte = content:byte(found)
		if byte == 34 then
			-- Only at the beginning of a field does it say that line ends are a part of it.
			at = found + 1
			if found == from or content:sub(found - 1, found - 1) == separator then
				while true do
					local ends = content:find('"', at, true)
					if not ends then return nil end
					at = ends + 1
					if content:sub(at, at) ~= '"' then break end
					at = at + 1
				end
			end
		elseif byte == 13 then
			if found == #content and not is_whole then return nil end
			return content:sub(found + 1, found + 1) == "\n" and found + 2 or found + 1
		else return found + 1 end
	end
end
local MARK = "\239\187\191"

local function read(content, separator)
	--: is(content, String); is(separator, String)
	--: returns(Optional(List(Line)), Optional(String))
	local reading = { at = 1, lines = {} } --: is(reading, Reading)
	local why = read_on(content, separator, reading, math.huge)
	if why then return nil, why end
	return reading.lines, nil
end

local function value_of(content, field)
	--: is(content, String); is(field, Field)
	--: returns(String)
	if field.is_quoted then return (content:sub(field.from + 1, field.to - 2):gsub('""', '"')) end
	return content:sub(field.from, field.to - 1)
end

local function written(value, separator, is_quoted)
	--: is(value, tables.Value); is(separator, String); is(is_quoted, Boolean)
	--: returns(String)
	local text = type(value) == "string" and value or ""
	if is_quoted or text:find('[\r\n"]') or text:find(separator, 1, true) or text:find("^%s") or text:find("%s$") then return '"' .. text:gsub('"', '""') .. '"' end
	return text
end

local function line_of(values, separator)
	--: is(values, List(tables.Value)); is(separator, String)
	--: returns(String)
	local out = {}
	--: is(out, List(String))
	for i, value in ipairs(values) do out[i] = written(value, separator, false) end
	-- One empty value alone would be an empty line, which is nothing.
	return #out == 1 and out[1] == "" and '""' or table.concat(out, separator)
end

function M.guess(content)
	--: is(content, String)
	--: returns(Guess)
	local best, most = ",", 0
	for _, separator in ipairs({ ",", ";", "\t", "|" }) do
		local lines = read(content:sub(1, 65536):gsub("[^\r\n]*$", ""), separator) or read(content, separator)
		local first = lines and lines[1]
		local count = first and #first.fields or 0
		-- As many in the first rows, or it's only a sign in a text.
		for i = 2, math.min(10, lines and #lines or 0) do
			local line = lines and lines[i]
			if line and #line.fields ~= count then count = 0 end
		end
		if count > most then best, most = separator, count end
	end
	local lines = read(content:sub(1, 65536):gsub("[^\r\n]*$", ""), best) or read(content, best)
	local first, has_names = lines and lines[1], false
	if first and lines and #lines > 1 then
		has_names = true
		for _, field in ipairs(first.fields) do
			local value = value_of(content, field)
			if value == "" or tonumber(value) then has_names = false end
		end
	end
	return { name = "", separator = best, has_names = has_names }
end

--: Texts = List(String)
-- Where the rows of a file are, as far as that is known. marks: the byte where each block begins, from 0. count: of rows so far, also those with the names. at: from where on nobody has looked yet.
-- piece: what was read last, from the byte from_byte on. parsed: the last blocks that somebody asked for, by number: whoever goes through all of them needs each twice.
--: Held = { piece = { from_byte = Number, content = String }, parsed = Map(Number, List(Texts)), file = files.File, separator = String, marks = List(Number), count = Number, at = Number, is_whole = Boolean, trouble = Optional(results.ErrorResult), ensure = walked.Ensure }
--: extends(Held, walked.FileReading)
local function split(content, separator)
	--: is(content, String); is(separator, String)
	--: returns(Optional(List(Texts)), Optional(String))
	local out = {}
	--: is(out, List(Texts))
	if not content:find('"', 1, true) then
		for line in content:gmatch("[^\r\n]+") do
			local values, at, count = {}, 1, 0
			--: is(values, Texts)
			while true do
				local found = line:find(separator, at, true)
				count = count + 1
				if not found then break end
				values[count] = line:sub(at, found - 1)
				at = found + 1
			end
			values[count] = line:sub(at)
			out[#out + 1] = values
		end
		return out, nil
	end
	local lines, why = read(content, separator)
	if not lines then return nil, why or "" end
	for k, line in ipairs(lines) do
		local values = {}
		--: is(values, Texts)
		for n, field in ipairs(line.fields) do values[n] = value_of(content, field) end
		out[k] = values
	end
	return out, nil
end

local function hold(tools, file, separator)
	--: is(tools, results.EventLoop); is(file, files.File); is(separator, String)
	--: returns(Held)
	local left, held = "", nil
	--: is(held, Optional(Held))
	local ensure = walked.reader(tools, function(next_)
		local own = held
		if not own then return end
		local begins = own.at
		-- What was left over of the last piece belongs to a row that goes on in this one.
		file.read_part({ from_byte = begins + #left, byte_count = PIECE }, function(part)
			if part.discriminator ~= "done" then
				own.trouble = part
				return next_()
			end
			local is_last = #part.value < PIECE
			local content, at = left .. part.value, 1
			own.piece = { from_byte = begins, content = content }
			if begins == 0 and content:sub(1, 3) == MARK then at = 4 end
			local count = own.count
			while at <= #content do
				local following = next_row(content, separator, at, is_last)
				if not following then break end
				-- An empty line has no values.
				if not content:find("^[\r\n]", at) then
					if count % BLOCK == 0 then own.marks[count / BLOCK + 1] = begins + at - 1 end
					count = count + 1
				end
				at = following
			end
			own.count, own.at, left = count, begins + at - 1, content:sub(at)
			if is_last then
				if left ~= "" then own.trouble = results.failed(("the quotation mark in row %d is never closed"):format(count + 1)) else own.is_whole = true end
			end
			next_()
		end)
	end, function() return held ~= nil and (held.is_whole or held.trouble ~= nil) end)
	local made = { piece = { from_byte = 0, content = "" }, parsed = {}, file = file, separator = separator, marks = {}, count = 0, at = 0, is_whole = false, trouble = nil, ensure = ensure } --: is(made, Held)
	held = made
	return made
end

-- The rows of a block, or nil past the end.
local function read_block(tools, held, i, told)
	--: is(tools, results.EventLoop); is(held, Held); is(i, Number); is(told, results.ResultCallback(Optional(List(Texts))))
	--: returns(results.Operation)
	local steps = results.create_operation_sequence()
	tools.schedule(function()
		held.ensure(function() return held.count > i * BLOCK end, function()
			local trouble, from = held.trouble, held.marks[i]
			if trouble and not (from and held.marks[i + 1]) then return told(trouble) end
			if not from then return told(results.success(nil)) end
			local known = held.parsed[i]
			if known then return told(results.success(known)) end
			local to = held.marks[i + 1] or held.at
			local function tell()
				local piece = held.piece
				local lines, why = split(piece.content:sub(from - piece.from_byte + 1, to - piece.from_byte), held.separator)
				if not lines then return told(results.failed(why or "")) end
				-- The last one goes on when there is more of the file.
				if held.marks[i + 1] then held.parsed = { [i - 1] = held.parsed[i - 1], [i] = lines } end
				told(results.success(lines))
			end
			local function is_there() return from >= held.piece.from_byte and to <= held.piece.from_byte + #held.piece.content end
			if is_there() then return tell() end
			steps.set_current_operation(held.file.read_part({ from_byte = from, byte_count = math.max(to - from, AHEAD) }, function(part)
				if part.discriminator ~= "done" then return told(part) end
				held.piece = { from_byte = from, content = part.value }
				if not is_there() then return told(results.failed("the file has become shorter")) end
				tell()
			end))
		end)
	end, tools.now_ms())
	return steps.operation
end

-- How it's seen: whether its first row is names, and what columns are read as where the person said so; as: nil: as texts.
--: Said = { as = Optional(tables.Reads) }
--: Seen = { has_names = Boolean, reads = Map(String, Said) }
local function make(tools, held, name, first, seen)
	--: is(tools, results.EventLoop); is(held, Held); is(name, String); is(first, List(Texts)); is(seen, Seen)
	--: returns(tables.Table)
	local skipped, names, count = seen.has_names and 1 or 0, {}, 0
	--: is(names, List(String))
	for _, values in ipairs(first) do count = math.max(count, #values) end
	local heading = seen.has_names and first[1] or nil
	for i = 1, count do names[i] = heading and heading[i] or "" end
	local columns = tables.columns(names, false)
	for i, column in ipairs(columns) do
		local said = seen.reads[column.id]
		if said then column.interpreted_type = said.as
		else
			local texts = {}
			--: is(texts, List(String))
			for k = skipped + 1, #first do texts[#texts + 1] = first[k] and first[k][i] or "" end
			column.interpreted_type = tables.guess_reads(texts)
		end
	end
	-- Blocks begin with the first row that isn't names, so each is made of two of those of the file.
	local function read(i, told)
		--: is(i, Number); is(told, results.ResultCallback(Optional(List(tables.Row))))
		--: returns(results.Operation)
		local steps = results.create_operation_sequence()
		steps.set_current_operation(read_block(tools, held, i, function(own)
			if own.discriminator ~= "done" then return told(own) end
			local lines = own.value
			if not lines then return told(results.success(nil)) end
			local function tell(following)
				--: is(following, Optional(List(Texts)))
				--: returns()
				local rows = {}
				--: is(rows, List(tables.Row))
				local function add(values, number)
					--: is(values, Texts); is(number, Number)
					--: returns()
					local all = {}
					--: is(all, List(tables.Value))
					for n, value in ipairs(values) do all[n] = value end
					rows[#rows + 1] = { key = ("%d"):format(number), number = number, values = all }
				end
				for k = skipped + 1, #lines do
					local values = lines[k]
					if values then add(values, (i - 1) * BLOCK + k) end
				end
				local next_values = following and following[1]
				if skipped == 1 and next_values then add(next_values, i * BLOCK + 1) end
				if #rows == 0 then return told(results.success(nil)) end
				told(results.success(rows))
			end
			if skipped == 0 or #lines < BLOCK then return tell(nil) end
			steps.set_current_operation(read_block(tools, held, i + 1, function(others)
				if others.discriminator ~= "done" then return told(others) end
				tell(others.value)
			end))
		end))
		return steps.operation
	end
	local ways = walked.new({ event_loop = tools, columns = columns, blocks = { size = BLOCK, read = read, count = walked.create_row_count_function_of_file(tools, held, skipped), guess = function()
		if held.is_whole then return math.max(0, held.count - skipped), true end
		local size = held.file.size_bytes
		if not size or held.at == 0 then return held.count, false end
		return math.floor(held.count * size / held.at), false
	end, find_row_index = function(key)
		local number = tonumber(key)
		return number and number - skipped or nil
	end } })
	local function again(new)
		--: is(new, Seen)
		--: returns(tables.Table)
		return make(tools, held, name, first, new)
	end
	local result = { name = name, columns = columns, kinds = KINDS, adds = "anywhere", removes = true, are_keys_places = true, read_rows = ways.read_rows, count_rows = ways.count_rows, read_shape = nil, is_first_row_names = seen.has_names,
		first_row_as_names = function(are_names, told)
			--: is(told, results.ResultCallback(tables.Table))
			return results.deliver_later(tools, told, results.success(again({ has_names = are_names, reads = {} })))
		end, read_column_as = function(id, as, told)
			--: is(id, String); is(as, Optional(tables.Reads)); is(told, results.ResultCallback(tables.Table))
			local reads = {}
			--: is(reads, Map(String, Said))
			for one, how in pairs(seen.reads) do reads[one] = how end
			reads[id] = { as = as }
			return results.deliver_later(tools, told, results.success(again({ has_names = seen.has_names, reads = reads })))
		end }
	--: is(result, tables.Table)
	return result
end

--: GetCurrentFile = Function({ results.ResultCallback(files.File) }, { results.Operation })
local function open(tools, look, options, told)
	--: is(tools, results.EventLoop); is(look, GetCurrentFile); is(options, Options); is(told, results.ResultCallback(tables.Table))
	--: returns(results.Operation)
	local given = options.separator
	if given and (#given ~= 1 or given:find('[\r\n"]')) then return results.deliver_later(tools, told, results.failed("invalid separator")) end
	local steps = results.create_operation_sequence()
	steps.set_current_operation(look(function(found)
		if found.discriminator ~= "done" then return told(found) end
		local file = found.value
		steps.set_current_operation(file.read_part({ from_byte = 0, byte_count = 65536 }, function(begins)
			if begins.discriminator ~= "done" then return told(begins) end
			local guess = M.guess(begins.value)
			local held = hold(tools, file, given or guess.separator)
			local first = {}
			--: is(first, List(Texts))
			local function go(i)
				--: is(i, Number)
				--: returns()
				steps.set_current_operation(read_block(tools, held, i, function(read_now)
					if read_now.discriminator ~= "done" then return told(read_now) end
					for _, values in ipairs(read_now.value or {}) do first[#first + 1] = values end
					if read_now.value and #first < GUESSED_BY then return go(i + 1) end
					local has_names = options.has_names
					if has_names == nil then has_names = guess.has_names end
					told(results.success(make(tools, held, options.name, first, { has_names = has_names, reads = {} })))
				end))
			end
			go(1)
		end))
	end))
	return steps.operation
end

function M.apply_text_edits(content, parts)
	--: is(content, String); is(parts, List(edits.TextReplacement))
	--: returns(String)
	local out, at = {}, 1
	--: is(out, List(String))
	for _, one in ipairs(parts) do
		out[#out + 1] = content:sub(at, one.pos)
		out[#out + 1] = one.inserted
		at = one.pos + #one.removed + 1
	end
	out[#out + 1] = content:sub(at)
	return table.concat(out)
end

function M.calculate_text_edits(tools, content, options, changes, told)
	--: is(tools, results.EventLoop); is(content, String); is(options, Options); is(changes, tables.TableChanges); is(told, results.ResultCallback(Edits))
	--: returns(results.Operation)
	local OLD = "a row was changed or removed since"
	local steps = results.create_operation_sequence()
	-- What is to be done with a row, by its number.
	--: Work = { cells = List(tables.CellChange), is_removed = Boolean, before = List(Number) }
	local work, at_end, last_number = {}, {}, 0
	--: is(work, Map(Number, Work)); is(at_end, List(Number))
	local function of(key)
		--: is(key, String)
		--: returns(Work)
		local number = tonumber(key) or 0
		local own = work[number] or { cells = {}, is_removed = false, before = {} }
		--: is(own, Work)
		work[number], last_number = own, math.max(last_number, number)
		return own
	end
	for _, row in ipairs(changes.changed) do
		local own = of(row.key)
		for _, cell in ipairs(row.cells) do
			own.cells[#own.cells + 1] = cell
			local problem = tables.problem_of(options.name, KINDS, { cell.value })
			if problem then return results.deliver_later(tools, told, results.failed(problem)) end
		end
	end
	for _, row in ipairs(changes.removed) do
		local own = of(row.key)
		own.is_removed = true
		for _, cell in ipairs(row.cells) do own.cells[#own.cells + 1] = cell end
	end
	for i, row in ipairs(changes.added) do
		local problem = tables.problem_of(options.name, KINDS, row.values)
		if problem then return results.deliver_later(tools, told, results.failed(problem)) end
		local into = row.before and of(row.before).before or at_end
		into[#into + 1] = i
	end
	local separator = options.separator or M.guess(content:sub(1, 65536)).separator
	local ending = content:match("\r?\n") or "\r\n"
	local at, number, by, out = content:sub(1, 3) == MARK and 4 or 1, 0, 0, { parts = {}, called = { added = {}, moved = {}, others = {} } }
	--: is(out, Edits)
	local called = out.called
	-- from: the first byte that goes, to: the one after the last.
	local function replace(from, to, text)
		--: is(from, Number); is(to, Number); is(text, String)
		--: returns()
		out.parts[#out.parts + 1] = { pos = from - 1, removed = content:sub(from, to - 1), inserted = text }
	end
	local function new_row(i, place, into, before)
		--: is(i, Number); is(place, Number); is(into, Number); is(before, String)
		--: returns()
		local row = changes.added[i]
		replace(place, place, before .. line_of(row and row.values or {}, separator) .. ending)
		called.added[i] = ("%d"):format(into)
	end
	-- What is wrong with it, or nil.
	local function put(own, from, to)
		--: is(own, Work); is(from, Number); is(to, Number)
		--: returns(Optional(String))
		local text = content:sub(from, to - 1)
		local lines = read(text, separator)
		local line = lines and lines[1]
		if not line then return OLD end
		for _, cell in ipairs(own.cells) do
			local field = line.fields[cell.column]
			if (field and value_of(text, field) or "") ~= tables.text(cell.was) then return OLD end
		end
		for _, i in ipairs(own.before) do
			new_row(i, from, number + by, "")
			by = by + 1
		end
		if #own.before > 0 then called.moved[#called.moved + 1] = { from = number, by = by } end
		if own.is_removed then
			by = by - 1
			called.moved[#called.moved + 1] = { from = number + 1, by = by }
			replace(from, to, "")
			return nil
		end
		local new, last = {}, #line.fields
		--: is(new, Map(Number, String))
		for _, cell in ipairs(own.cells) do
			if tables.text(cell.value) == tables.text(cell.was) then continue end
			local field = line.fields[cell.column]
			new[cell.column], last = written(cell.value, separator, field ~= nil and field.is_quoted), math.max(last, cell.column)
		end
		-- A line with nothing in it isn't a row.
		if last == 1 and new[1] == "" then new[1] = '""' end
		for k, field in ipairs(line.fields) do
			local now = new[k]
			if now then replace(from - 1 + field.from, from - 1 + field.to, now) end
		end
		if last > #line.fields then
			local more = {}
			--: is(more, List(String))
			for k = #line.fields + 1, last do more[#more + 1] = separator .. (new[k] or "") end
			replace(from - 1 + line.to, from - 1 + line.to, table.concat(more))
		end
		return nil
	end
	local function go()
		--: returns()
		if steps.is_canceled() then return told({ discriminator = "stopped" }) end
		local slice = at + PIECE
		while at <= #content and at < slice do
			local following = next_row(content, separator, at, true)
			if not following then return told(results.failed("unclosed quotation mark")) end
			if not content:find("^[\r\n]", at) then
				number = number + 1
				local own = work[number]
				local why = own and put(own, at, following)
				if why then return told(results.failed(why)) end
			end
			at = following
		end
		if at <= #content and (number < last_number or #at_end > 0) then return tools.schedule(go, tools.now_ms()) end
		if number < last_number then return told(results.failed(OLD)) end
		local has_end = content == "" or content:find("[\r\n]$") ~= nil
		for k, i in ipairs(at_end) do new_row(i, #content + 1, number + by + k, k == 1 and not has_end and ending or "") end
		told(results.success(out))
	end
	tools.schedule(go, tools.now_ms())
	return steps.operation
end

local function change(tools, look, options, changes, told)
	--: is(tools, results.EventLoop); is(look, GetCurrentFile); is(options, Options); is(changes, tables.TableChanges); is(told, results.ResultCallback(tables.Called))
	--: returns(results.Operation)
	local steps = results.create_operation_sequence()
	steps.set_current_operation(look(function(found)
		if found.discriminator ~= "done" then return told(found) end
		local replace = found.value.replace
		if not replace then return told(results.failed("this file can't be changed here")) end
		steps.set_current_operation(found.value.read(function(whole)
			if whole.discriminator ~= "done" then return told(whole) end
			steps.set_current_operation(M.calculate_text_edits(tools, whole.value, options, changes, function(made)
				--: is(made, results.Result(Edits))
				if made.discriminator ~= "done" then return told(made) end
				local called = made.value.called
				steps.set_current_operation(replace(M.apply_text_edits(whole.value, made.value.parts), function(replaced)
					if replaced.discriminator ~= "done" then return told(replaced) end
					told(results.success(called))
				end))
			end))
		end))
	end))
	return steps.operation
end

function M.file(tools, look, options)
	--: is(tools, results.EventLoop); is(look, GetCurrentFile); is(options, Options)
	--: returns(tables.Tables)
	local result = { list = function(told)
		--: is(told, results.ResultCallback(tables.Listing))
		local listing = { tables = { { name = options.name, is_hidden = false } }, active_table_name = nil } --: is(listing, tables.Listing)
		return results.deliver_later(tools, told, results.success(listing))
	end, open = function(_, told) return open(tools, look, options, told) end, change = function(all, told)
		--: is(all, List(tables.TableChanges)); is(told, results.ResultCallback(List(tables.Called)))
		local first = all[1]
		if not first or #all > 1 then return results.deliver_later(tools, told, results.failed("there is one table in this file")) end
		return change(tools, look, options, first, function(changed)
			if changed.discriminator ~= "done" then return told(changed) end
			told(results.success({ changed.value }))
		end)
	end } --: is(result, tables.Tables)
	return result
end

function M.tables(tools, folder, options)
	--: is(tools, results.EventLoop); is(folder, folders.Folder); is(options, Options)
	--: returns(tables.Tables)
	local function is_named(name)
		--: is(name, String)
		--: returns(Boolean)
		return name:lower():find("%.csv$") ~= nil
	end
	local function look_for(table_name)
		--: is(table_name, String)
		--: returns(GetCurrentFile)
		local name = is_named(table_name) and table_name or table_name .. ".csv"
		return function(heard)
			--: is(heard, results.ResultCallback(files.File))
			return folders.get_entry_by_name(folder, name, function(found)
				if found.discriminator ~= "done" then return heard(found) end
				local entry = found.value
				if entry.discriminator == "file" then return heard(results.success(entry.file)) else return heard(results.failed(name .. " isn't a file")) end
			end)
		end
	end
	local function open_table(name, told)
		--: is(name, String); is(told, results.ResultCallback(tables.Table))
		--: returns(results.Operation)
		return open(tools, look_for(name), { name = name, separator = options.separator, has_names = options.has_names }, told)
	end
	local add_file = folder.add_file
	return { list = function(told)
		--: is(told, results.ResultCallback(tables.Listing))
		return results.list_all_ignoring_data_losses(folder.list, function(listed)
			--: is(listed, results.Result(List(folders.Entry)))
			if listed.discriminator ~= "done" then return told(listed) end
			local names, all = {}, {}
			--: is(names, List(String)); is(all, List(tables.Named))
			-- "a.csv.csv" keeps all of it, so that it isn't taken for "a.csv".
			local function add(name)
				--: is(name, String)
				--: returns()
				local short = name:gsub("%.csv$", "")
				names[#names + 1] = is_named(short) and name or short
			end
			for _, entry in ipairs(listed.value) do if entry.discriminator == "file" then if is_named(entry.name) then add(entry.name) end else continue end end
			table.sort(names)
			for i, name in ipairs(names) do all[i] = { name = name, is_hidden = false } end
			local listing = { tables = all, active_table_name = nil } --: is(listing, tables.Listing)
			told(results.success(listing))
		end)
	end, open = open_table, change = function(all, told)
		--: is(all, List(tables.TableChanges)); is(told, results.ResultCallback(List(tables.Called)))
		local first = all[1]
		if not first or #all > 1 then return results.deliver_later(tools, told, results.failed("only one table can be changed at a time: each is a separate file")) end
		return change(tools, look_for(first.table_name), { name = first.table_name, separator = options.separator, has_names = options.has_names }, first, function(changed)
			if changed.discriminator ~= "done" then return told(changed) end
			told(results.success({ changed.value }))
		end)
	end, add_table = options.has_names and add_file and function(new, told)
		--: is(new, tables.NewTable); is(told, results.ResultCallback(tables.Table))
		if #new.column_names == 0 then return results.deliver_later(tools, told, results.failed("a table needs a column")) end
		local values = {}
		--: is(values, List(tables.Value))
		for i, name in ipairs(new.column_names) do values[i] = name end
		local steps = results.create_operation_sequence()
		steps.set_current_operation(add_file({ name = new.name .. ".csv", content = line_of(values, options.separator or ",") .. "\r\n" }, function(added)
			if added.discriminator ~= "done" then return told(added) end
			steps.set_current_operation(open_table(new.name, told))
		end))
		return steps.operation
	end or nil }
end

return M
