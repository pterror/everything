-- Rows and columns, wherever they are: in a file, a spreadsheet or a database. There can be more rows than fit into memory, so only those are read that somebody asks for, and from any place.
--
--   Tables: list(told): the names of all that are there. is_hidden: whoever made it doesn't want to see it. at_first: which one they had before them last, if it says so. open(name, told). add_table(new, told): an empty one. nil where that can't be done
--     change(changes, told): all of it in one step, or nothing; tells the same table's rows that are called otherwise now, in the order of `changes`. Fails if a cell or a row that it's about isn't as it `was`,
--       so nothing is lost that nobody has seen. nil: they can only be read. Then the tables have to be opened again: one that was opened before tells what was there, or fails.
--       what_is_lost(changes, told): what else will be gone then, without changing anything
--   Table: name. columns: id: which one it is, and what conditions call it: its name, or with more to it if that is "" or there twice. name: as it's written there. letter: what formulas call it. reads: "number" or "moment": all its
--     values are texts, but they are compared and looked for as that. is_fixed: it's calculated and can't be changed. holds: "text": it makes a text of each number. A row can have more values than there are columns
--     kinds: of values that this table can hold; one of another kind fails, and nothing is changed into another silently. adds: where rows can be added: "at the end", "anywhere", or nil. removes: whether rows can be removed. are_keys_places: a key says where a row is, so another one is called so once something is put before it
--     read_rows(asked, told): conditions: all of search.property that a row has to meet, each column being a property (tables.properties). order: by which columns, the first one first, and rows that have nothing there come last, whichever way it goes; {}: as they are there. place: "first", "last"; "after",
--       "before", "from" a row: that many next to it, or beginning with it, or next to where it would be if it doesn't meet the conditions; "about": near that part of all of them, 0 to 1. count: how many rows, or a few more or less. from_column, to_column: only these, nil: all
--     count_rows(conditions, told): can take long where nothing but going through them tells
--     read_shape(told): how it's laid out, where the file says so. Known once the table is open, so it can be used for the first frame. nil: the file has no layout
--     read_extras(told): the layout that can only be known after reading all rows
--     first_row_as_names, read_column_as: the same table seen another way, where the file doesn't say which is right. is_first_row_names: how it is now. nil: there's no doubt
--   Rows: from, to: which part of all rows these are, 0 to 1, or about. is_first, is_last: none is before the first of them, none after the last. They are in the order that was asked for, whatever the place
--   Row: key: which one it is, until something is changed. at: more than that of each row before it, for the same question; nothing else can be known by it. Always there in Rows. number: what formulas and people call it, nil: nothing. values: those of the columns that were asked for. It is as it was when it was read. looks: for each value how it's shown there,
--     high: how high it is, in usual rows; is_high_fixed: also if what is in it needs more. is_hidden: not at all. unsaved: what is another one here than in the file (tables.table_edits)
--     values can be private, also the numbers, which have no type of their own for that: nothing here tells one in a `why`, and a wrapper for logs has to leave `values` out as a whole
--   Look: text: the value as the format there writes it. typing: what somebody finds there to change, such as 1.0, if it isn't as tables.typing has it. fill, ink: colors, 0xAARRGGBB. align: "start", "middle", "end". upright: where a text stands in a higher row; nil: at its bottom. is_wrapped: goes on in the next line where the column ends. format: how other values are written there (tables.number_format). is_old: a result that may be another one by now, as something was changed that isn't saved. of_text: a part of the row's text is written so, and not all of it
--   Shape: widths: of columns, in letters. rows_in_sight, columns_in_sight: how many of the first ones are frozen. hidden: columns
--   Extras: merged: areas shown as one cell, that of their first row and column; rows by their number. left_out: what else the file has that isn't shown
--   Writes: what takes the changes that somebody makes in a table that they see (ui.grid); each call is one step to undo. nil and why, if it can't be
--     set(what, puts, added): these cells, and these rows at the end. what: what the step is called, such as "typing". add(what, before, rows) -> their keys. before: nil: at the end. remove(what, rows, next_key): with all their columns; next_key: of the row behind them
--     table(): as it is to be shown now. renew(row): the same row as it is now. called(key): what it's called now, after it was saved; nil: it isn't there any more
--     Put: row, as the table told it. first: the column that its values begin with. text: what somebody has typed for this value, as they wrote it; nil: it wasn't typed, such as when pasted
--   Changes: changed: cells: of which column, what it was and what it's to be; one that is to be what it was is only looked at, whether it still is. added: values, from the first column on, and the key of the row that they come before, nil: at the end. removed: with some cells as they were
--   Value: a String (UTF-8), a Number, a Boolean, or by `discriminator`: "nothing"; "bytes": size: how many there are if they weren't read, and `bytes` is "" then: nobody can write or copy such a value; "integer": one that a Number can't hold exactly, with its digits; "moment": a date and a time as they are written,
--     "2024-01-31T08:00:00", without a time zone; "null": written there as null, where a missing one ("nothing") is something else; "nested": a record or a list, which a cell can't change: text: a short look at it, never all of it, so two of them are never known to be the same; "formula": source: as it's written there. result: its value when it was calculated last, or nil if nobody has done that since something changed
--   All values have an order: nothing, null, false, true, numbers, moments, texts by their bytes, bytes, nested. A formula counts as its result. A row that has no such column has nothing there
--
-- For any Table:
--   tables.open_all(tables, told): a list of them, opened
--   tables.list_rows(table, conditions) -> a function that lists all of them in parts (results.Part)
--   tables.compare(a, b) -> less than 0, 0 or more: the order of two values
--   tables.properties(columns, values, from_column) -> what finding knows of a row: a formula as its result, a moment as if it were UTC, nothing not at all. tables.fits(columns, values, conditions) -> whether it meets them
--   tables.fitting(columns, conditions) -> fits(values): the same for many rows, looking only at the columns that the conditions are about
--   tables.sort(rows, column, is_descending): a list of Rows, in place; those that are the same stay in their order
--   tables.group(table, conditions, by, told): a Group for each value in the column `by`, or one for all if it's nil: how many rows, and the sum, lowest and highest of the numbers of each column
--   tables.text(value) -> how a person would read it. tables.NOTHING
--   tables.typed(text, column, kinds, before) -> the value that somebody means who types this where `before` was, or nil and why it can't be there. tables.typing(value) -> what they find there to change, or nil: it can't be typed
--   tables.same(a, b) -> whether nobody could tell them apart: a formula by its source, "1" isn't 1
-- For impls:
--   tables.kind(value), tables.problem_of(name, kinds, values) -> why this can't be a row of it, or nil
--   tables.columns(names, letters) -> Columns with ids of their own. tables.letters(number): 28 is "AB"
--   tables.read(value, reads) -> what it's compared as, where a column reads as numbers or moments
local property = require("search.property")
local results = require("results")
local days = require("times.days")

local M = {}

--: local Running = results.Operation
--: Nothing = { discriminator = "nothing" }
--: Bytes = { discriminator = "bytes", bytes = results.Content(String), size = Optional(Number) }
--: Integer = { discriminator = "integer", digits = results.Content(String) }
--: Moment = { discriminator = "moment", text = results.Content(String) }
--: Null = { discriminator = "null" }
--: Nested = { discriminator = "nested", text = results.Content(String) }
--: Formula = { discriminator = "formula", source = results.Content(String), cached_value = Optional(Value) }
--: Special = OneOf(Nothing, Null, Bytes, Integer, Moment, Nested, Formula)
--: Value = OneOf(results.Content(String), Number, Boolean, Special)
--: ValueType = OneOf("text", "number", "boolean", "nothing", "null", "bytes", "integer", "moment", "nested", "formula")
--: Reads = OneOf("number", "moment")
--: Column = { id = String, name = String, letter = Optional(String), interpreted_type = Optional(Reads), is_fixed = Optional(Boolean), holds = Optional(ValueType) }
--: CellStyle = { text = Optional(String), typing = Optional(String), fill = Optional(Number), ink = Optional(Number), is_bold = Optional(Boolean), is_slanted = Optional(Boolean), align = Optional(String), upright = Optional(OneOf("top", "middle")), is_wrapped = Optional(Boolean), format = Optional(String), is_outdated = Optional(Boolean) }
-- columns: those with another value here. others: what somebody else has written there since, by column; it has to be settled before saving.
--: Unsaved = { discriminator = OneOf("changed", "new", "removed"), columns = Set(Number), conflicting_values_by_column = Map(Number, Value) }
--: Row = { key = results.Key(String), sort_position = Optional(Number), number = Optional(Number), values = List(Value), cell_styles = Optional(List(CellStyle)), is_hidden = Optional(Boolean), height_in_default_rows = Optional(Number), is_high_fixed = Optional(Boolean), unsaved = Optional(Unsaved) }
--: RowPage = { rows = List(Row), start_fraction = Number, end_fraction = Number, is_first = Boolean, is_last = Boolean }
-- key: for "after", "before" and "from". part: for "about".
--: RowPosition = { discriminator = OneOf("first", "last", "after", "before", "from", "about"), key = Optional(String), fraction = Optional(Number) }
--: Order = { column = String, is_descending = Boolean }
--: RowsRequest = { conditions = List(property.Condition), order = List(Order), row_position = RowPosition, count = Number, from_column = Optional(Number), to_column = Optional(Number) }
--: MergedCellRange = { from_number = Number, to_number = Number, from_column = Number, to_column = Number }
--: Shape = { column_widths_in_characters = Map(Number, Number), frozen_row_count = Number, columns_in_sight = Number, hidden = Set(Number) }
--: TableLayoutDetails = { merged = List(MergedCellRange), omitted_content_labels = List(String) }
local Table = {} --: is_interface(Table)
Table.name = {} --: is_interface_field(Table.name, results.Key(String))
Table.columns = {} --: is_interface_field(Table.columns, List(Column))
Table.kinds = {} --: is_interface_field(Table.kinds, List(ValueType))
Table.adds = {} --: is_interface_field(Table.adds, Optional(OneOf("at the end", "anywhere")))
Table.removes = {} --: is_interface_field(Table.removes, Boolean)
Table.are_keys_places = {} --: is_interface_field(Table.are_keys_places, Optional(Boolean))
function Table.read_rows(rows_request, on_rows_read)
	--: is(rows_request, RowsRequest)
	--: is(on_rows_read, results.ResultCallback(RowPage))
	--: returns(Running)
end
function Table.count_rows(row_conditions, on_rows_counted)
	--: is(row_conditions, List(property.Condition))
	--: is(on_rows_counted, results.ResultCallback(Number))
	--: returns(Running)
end
Table.read_shape = {} --: is_interface_field(Table.read_shape, Optional(Function({ results.ResultCallback(Shape) }, { Running })))
Table.read_extras = {} --: is_interface_field(Table.read_extras, Optional(Function({ results.ResultCallback(TableLayoutDetails) }, { Running })))
Table.is_first_row_names = {} --: is_interface_field(Table.is_first_row_names, Optional(Boolean))
Table.first_row_as_names = {} --: is_interface_field(Table.first_row_as_names, Optional(Function({ Boolean, results.ResultCallback(Table) }, { Running })))
Table.read_column_as = {} --: is_interface_field(Table.read_column_as, Optional(Function({ String, Optional(Reads), results.ResultCallback(Table) }, { Running })))
--: CellChange = { column = Number, was = Value, value = Value }
--: ChangedRow = { key = String, cells = List(CellChange) }
--: AddedRow = { before = Optional(String), values = List(Value) }
--: TableChanges = { table_name = String, changed = List(ChangedRow), added = List(AddedRow), removed = List(ChangedRow) }
-- added: their keys. moved: rows whose key was a number of at least `from` are called `by` more now, by the last of these that holds. others: rows that are called otherwise
-- for another reason, such as another value in what says which one it is.
--: CellEdit = { row = Row, first_value_column = Number, column = Number, value = Value, text = Optional(String) }
local TableEditor = {} --: is_interface(TableEditor)
function TableEditor.set(undo_step_label, cell_edits, appended_rows_values)
	--: is(undo_step_label, String)
	--: is(cell_edits, List(CellEdit))
	--: is(appended_rows_values, List(List(Value)))
	--: returns(Optional(Boolean), Optional(String))
end
function TableEditor.insert_rows(undo_step_label, before_row, inserted_rows_values)
	--: is(undo_step_label, String)
	--: is(before_row, Optional(Row))
	--: is(inserted_rows_values, List(List(Value)))
	--: returns(Optional(List(String)), Optional(String))
end
function TableEditor.remove(undo_step_label, removed_rows, next_row_key)
	--: is(undo_step_label, String)
	--: is(removed_rows, List(Row))
	--: is(next_row_key, Optional(String))
	--: returns(Optional(Boolean), Optional(String))
end
function TableEditor.table()
	--: returns(Table)
end
function TableEditor.renew(outdated_row)
	--: is(outdated_row, Row)
	--: returns(Row)
end
function TableEditor.find_current_key(previous_row_key)
	--: is(previous_row_key, String)
	--: returns(Optional(String))
end
--: Moved = { from = Number, by = Number }
--: Called = { added = List(String), moved = List(Moved), others = Map(String, String) }
--: NewTable = { name = String, column_names = List(String) }
--: Named = { name = results.Key(String), is_hidden = Boolean }
--: Listing = { tables = List(Named), active_table_name = Optional(String) }
local Tables = {} --: is_interface(Tables)
function Tables.list(on_tables_listed)
	--: is(on_tables_listed, results.ResultCallback(Listing))
	--: returns(Running)
end
function Tables.open(table_name, on_table_opened)
	--: is(table_name, String)
	--: is(on_table_opened, results.ResultCallback(Table))
	--: returns(Running)
end
Tables.add_table = {} --: is_interface_field(Tables.add_table, Optional(Function({ NewTable, results.ResultCallback(Table) }, { Running })))
Tables.change = {} --: is_interface_field(Tables.change, Optional(Function({ List(TableChanges), results.ResultCallback(List(Called)) }, { Running })))
Tables.preview_data_losses = {} --: is_interface_field(Tables.preview_data_losses, Optional(Function({ List(TableChanges), results.ResultCallback(List(results.DataLoss)) }, { Running })))
--: Summary = { count_of_numbers = Number, sum = Number, lowest = Optional(Number), highest = Optional(Number) }
--: Group = { value = Value, count_of_rows = Number, columns = List(Summary) }

M.NOTHING = { discriminator = "nothing" } --: is(M.NOTHING, Value)

-- What isn't there is nothing. (`or` would take false for that, too.)
function M.value_or_nothing(value)
	--: is(value, Optional(Value))
	--: returns(Value)
	if value == nil then return M.NOTHING else return value end
end

function M.get_value_type(value)
	--: is(value, Value)
	--: returns(ValueType)
	if type(value) == "string" then return "text"
	elseif type(value) == "number" then return "number"
	elseif type(value) == "boolean" then return "boolean"
	else return value.discriminator end
end

-- What counts when it's compared: a formula as its result.
local function plain(value)
	--: is(value, Optional(Value))
	--: returns(Value)
	if value == nil then return M.NOTHING end
	if type(value) == "table" then
		if value.discriminator == "formula" then return plain(value.cached_value) else return value end
	end
	return value
end
-- The text by which moments and bytes are compared.
local function inside(value)
	--: is(value, Value)
	--: returns(Optional(String))
	if type(value) == "string" then return value
	elseif type(value) == "table" then
		if value.discriminator == "bytes" then return value.bytes elseif value.discriminator == "moment" or value.discriminator == "nested" then return value.text else return nil end
	else return nil end
end

local RANKS = { nothing = 1, null = 2, boolean = 3, number = 4, integer = 4, moment = 5, text = 6, bytes = 7, nested = 8, formula = 0 } --: is(RANKS, Map(ValueType, Number))

-- Compares numbers by their digits, for those that a Number can't hold.
local function compare_integers(a, b)
	--: is(a, String); is(b, String)
	--: returns(Number)
	local is_a_below, is_b_below = a:sub(1, 1) == "-", b:sub(1, 1) == "-"
	if is_a_below ~= is_b_below then return is_a_below and -1 or 1 end
	local first, second = a:gsub("^%-?0*", ""), b:gsub("^%-?0*", "")
	local order = #first ~= #second and #first - #second or first < second and -1 or first > second and 1 or 0
	return is_a_below and -order or order
end

local function digits_of(value)
	--: is(value, Value)
	--: returns(Optional(String))
	if type(value) == "number" then return value % 1 == 0 and ("%.0f"):format(value) or nil end
	if type(value) == "table" then if value.discriminator == "integer" then return value.digits else return nil end end
	return nil
end

function M.compare(a, b)
	--: is(a, Value); is(b, Value)
	--: returns(Number)
	-- Most of all are those, and whoever sorts asks very often.
	if type(a) == "number" and type(b) == "number" then return a == b and 0 or a < b and -1 or 1 end
	if type(a) == "string" and type(b) == "string" then return a == b and 0 or a < b and -1 or 1 end
	a, b = plain(a), plain(b)
	local first, second = RANKS[M.get_value_type(a)] or 0, RANKS[M.get_value_type(b)] or 0
	if first ~= second then return first - second end
	local whole, other = digits_of(a), digits_of(b)
	if whole and other then return compare_integers(whole, other) end
	if type(a) == "boolean" and type(b) == "boolean" then return a == b and 0 or a and 1 or -1 end
	local x, y = inside(a), inside(b)
	if x and y then return x == y and 0 or x < y and -1 or 1 end
	local left, right = type(a) == "number" and a or tonumber(whole or "") or 0, type(b) == "number" and b or tonumber(other or "") or 0
	return left < right and -1 or left > right and 1 or 0
end

function M.is_same_value(a, b)
	--: is(a, Optional(Value)); is(b, Optional(Value))
	--: returns(Boolean)
	local first, second = a == nil and M.NOTHING or a, b == nil and M.NOTHING or b
	if first == nil or second == nil or M.get_value_type(first) ~= M.get_value_type(second) then return false end
	if type(first) == "table" and type(second) == "table" then
		if first.discriminator == "formula" and second.discriminator == "formula" then return first.source == second.source end
		if first.discriminator == "nested" then return false end
		if first.discriminator == "bytes" and second.discriminator == "bytes" then return first.size == second.size and first.bytes == second.bytes end
	end
	return M.compare(first, second) == 0
end

function M.letters(number)
	--: is(number, Number)
	--: returns(String)
	local text = ""
	while number > 0 do
		text = string.char(65 + (number - 1) % 26) .. text
		number = math.floor((number - 1) / 26)
	end
	return text
end

function M.columns(names, has_letters)
	--: is(names, List(String)); is(has_letters, Boolean)
	--: returns(List(Column))
	local columns, count, is_taken = {}, {}, {}
	--: is(columns, List(Column)); is(count, Map(String, Number)); is(is_taken, Set(String))
	for _, name in ipairs(names) do count[name] = (count[name] or 0) + 1 end
	for i, name in ipairs(names) do
		local id = name
		if name == "" then id = M.letters(i) elseif count[name] ~= 1 then id = ("%s (%s)"):format(name, M.letters(i)) end
		while is_taken[id] or id ~= name and count[id] do id = id .. "'" end
		is_taken[id] = true
		columns[i] = { id = id, name = name, letter = has_letters and M.letters(i) or nil }
	end
	return columns
end

M.date_of = days.date_from_day_number

-- "2024-01-31", with a time behind it or without, as a moment; nil if there is no such day or time.
local function moment_of(text)
	--: is(text, String)
	--: returns(Optional(Value))
	local year, month, day, rest = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$")
	local y, m, d = tonumber(year or ""), tonumber(month or ""), tonumber(day or "")
	if not y or not m or not d or not rest or m < 1 or m > 12 or d < 1 then return nil end
	local _, real_month, real_day = M.date_of(days.day_number_from_date(y, m, d))
	if real_month ~= m or real_day ~= d then return nil end
	local time = "00:00:00"
	if rest ~= "" then
		local hour, minute, second = rest:match("^[T ](%d%d):(%d%d)(.*)$")
		if not hour or not minute or not second or second ~= "" and not second:find("^:%d%d$") then return nil end
		time = hour .. ":" .. minute .. (second ~= "" and second or ":00")
		if (tonumber(hour) or 99) > 23 or (tonumber(minute) or 99) > 59 or (tonumber(time:sub(7)) or 99) > 59 then return nil end
	end
	local moment = { discriminator = "moment", text = text:sub(1, 10) .. "T" .. time } --: is(moment, Value)
	return moment
end

-- A number as a person writes it in a file for programs. Not what tonumber takes besides, such as "0x10" and "nan", nor "007", which is a name.
local function number_of(text)
	--: is(text, String)
	--: returns(Optional(Number))
	if not text:find("^[%+%-]?%d*%.?%d*[eE]?[%+%-]?%d*$") or not text:find("%d") or text:find("^[%+%-]?0%d") then return nil end
	local number = tonumber(text)
	if number and number > -math.huge and number < math.huge then return number end
	return nil
end

function M.read(value, reads)
	--: is(value, Optional(Value)); is(reads, Optional(Reads))
	--: returns(Value)
	local own = plain(value)
	if reads == nil or type(own) ~= "string" then return own end
	-- An empty field is nothing among numbers.
	if own == "" then return M.NOTHING end
	if reads == "number" then
		local number = number_of(own)
		if number and number % 1 == 0 and math.abs(number) >= 2 ^ 53 and own:find("^%-?%d+$") then
			local whole = { discriminator = "integer", digits = own } --: is(whole, Value)
			return whole
		end
		return number or own
	end
	return moment_of(own) or own
end

-- What these texts can all be read as, if they can.
function M.guess_reads(texts)
	--: is(texts, List(String))
	--: returns(Optional(Reads))
	local are_numbers, are_moments, count = true, true, 0
	for _, text in ipairs(texts) do
		if text ~= "" then
			count = count + 1
			are_numbers = are_numbers and number_of(text) ~= nil
			are_moments = are_moments and moment_of(text) ~= nil
			if not are_numbers and not are_moments then return nil end
		end
	end
	if count == 0 then return nil end
	return are_numbers and "number" or "moment"
end

local function seconds_of(text)
	--: is(text, String)
	--: returns(Number)
	local year, month, day, hour, minute, second = text:match("^(%d+)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)")
	return days.day_number_from_date(tonumber(year or "") or 1970, tonumber(month or "") or 1, tonumber(day or "") or 1) * 86400 + (tonumber(hour or "") or 0) * 3600 + (tonumber(minute or "") or 0) * 60 + (tonumber(second or "") or 0)
end

function M.properties(columns, values, from_column)
	--: is(columns, List(Column)); is(values, List(Value)); is(from_column, Optional(Number))
	--: returns(List(property.Property))
	local all, first = {}, (from_column or 1) - 1
	--: is(all, List(property.Property))
	local function add(one)
		--: is(one, property.Property)
		--: returns()
		all[#all + 1] = one
	end
	for i, given in ipairs(values) do
		local column = columns[first + i]
		local name = column and column.id or M.letters(first + i)
		local value = plain(given)
		local seen = M.read(value, column and column.interpreted_type)
		if type(seen) == "number" then add({ discriminator = "number", name = name, number = seen })
		elseif type(seen) == "boolean" then add({ discriminator = "yes or no", name = name, is_true = seen })
		elseif type(seen) == "table" then
			if seen.discriminator == "integer" then add({ discriminator = "number", name = name, number = tonumber(seen.digits) or 0 })
			elseif seen.discriminator == "moment" then add({ discriminator = "time", name = name, unix_seconds = seconds_of(seen.text) }) else name = name end
		end
		-- Whoever looks for "12" finds it, whatever kind of value it is.
		local kind = M.get_value_type(value)
		if kind ~= "nothing" and kind ~= "bytes" then add({ discriminator = "text", name = name, text = M.text(value) }) end
	end
	return all
end

function M.fits(columns, values, conditions)
	--: is(columns, List(Column)); is(values, List(Value)); is(conditions, List(property.Condition))
	--: returns(Boolean)
	return #conditions == 0 or property.matches_conditions(M.properties(columns, values), conditions) == true
end

local function is_about(condition, name)
	--: is(condition, property.Condition); is(name, String)
	--: returns(Boolean)
	if condition.discriminator == "not" then return is_about(condition.condition, name) end
	if condition.discriminator == "any of" then
		for _, one in ipairs(condition.conditions) do if is_about(one, name) then return true end end
		return false
	end
	return condition.name == nil or condition.name == name
end
function M.fitting(columns, conditions)
	--: is(columns, List(Column)); is(conditions, List(property.Condition))
	--: returns(Function({ List(Value) }, { Boolean }))
	local folded, wanted, own = property.case_fold_conditions(conditions), {}, {}
	--: is(wanted, List(Number)); is(own, List(Column))
	for i, column in ipairs(columns) do
		for _, one in ipairs(conditions) do
			if is_about(one, column.id) then
				wanted[#wanted + 1], own[#own + 1] = i, column
				break
			end
		end
	end
	return function(values)
		--: is(values, List(Value))
		if #folded == 0 then return true end
		local some = {} --: is(some, List(Value))
		for i, index in ipairs(wanted) do some[i] = M.value_or_nothing(values[index]) end
		return property.matches_case_folded_conditions(property.case_fold_properties(M.properties(own, some)), folded) == true
	end
end

function M.open_all(these, told)
	--: is(these, Tables); is(told, results.ResultCallback(List(Table)))
	--: returns(Running)
	local steps = results.create_operation_sequence()
	steps.set_current_operation(these.list(function(listed)
		if listed.discriminator ~= "done" then return told(listed) end
		local all, names = {}, listed.value.tables
		--: is(all, List(Table))
		local function go(i)
			--: is(i, Number)
			--: returns()
			local one = names[i]
			if not one then return told(results.success(all)) end
			steps.set_current_operation(these.open(one.name, function(opened)
				if opened.discriminator ~= "done" then return told(opened) end
				all[i] = opened.value
				go(i + 1)
			end))
		end
		go(1)
	end))
	return steps.operation
end

local AT_ONCE = 500
function M.list_rows(table_, conditions)
	--: is(table_, Table); is(conditions, List(property.Condition))
	--: returns(Function({ results.ResultCallback(results.ListPage(Row)) }, { Running }))
	local function list_from(place)
		--: is(place, RowPosition)
		--: returns(Function({ results.ResultCallback(results.ListPage(Row)) }, { Running }))
		return function(told)
			--: is(told, results.ResultCallback(results.ListPage(Row)))
			return table_.read_rows({ conditions = conditions, order = {}, row_position = place, count = AT_ONCE }, function(read)
				if read.discriminator ~= "done" then return told(read) end
				local rows = read.value.rows
				local last = rows[#rows]
				told(results.success_with_list_page(rows, not read.value.is_last and last and list_from({ discriminator = "after", key = last.key }) or nil))
			end)
		end
	end
	return list_from({ discriminator = "first" })
end

function M.sort(rows, column, is_descending)
	--: is(rows, List(Row)); is(column, Number); is(is_descending, Boolean)
	--: returns()
	local order = {}
	--: is(order, Map(Row, Number))
	for i, row in ipairs(rows) do order[row] = i end
	table.sort(rows, function(a, b)
		local how = M.compare(M.value_or_nothing(a.values[column]), M.value_or_nothing(b.values[column]))
		if how == 0 then return (order[a] or 0) < (order[b] or 0) end
		if is_descending then return how > 0 else return how < 0 end
	end)
end

function M.text(value)
	--: is(value, Value)
	--: returns(String)
	if type(value) == "string" then return value
	elseif type(value) == "number" then return value % 1 == 0 and math.abs(value) < 2 ^ 53 and ("%.0f"):format(value) or ("%.15g"):format(value)
	elseif type(value) == "boolean" then return tostring(value)
	elseif value.discriminator == "nothing" then return ""
	elseif value.discriminator == "null" then return "null"
	elseif value.discriminator == "nested" then return value.text
	elseif value.discriminator == "bytes" then return ("%d bytes"):format(value.size or #value.bytes)
	elseif value.discriminator == "integer" then return value.digits
	elseif value.discriminator == "moment" then return (value.text:gsub("T00:00:00$", ""):gsub("T", " "))
	else return M.text(M.value_or_nothing(value.cached_value)) end
end

function M.group(table_, conditions, by, told)
	--: is(table_, Table); is(conditions, List(property.Condition)); is(by, Optional(Number)); is(told, results.ResultCallback(List(Group)))
	--: returns(Running)
	local groups, known, steps = {}, {}, results.create_operation_sequence()
	--: is(groups, List(Group)); is(known, Map(String, Group))
	local function add(row)
		--: is(row, Row)
		--: returns()
		local value = M.NOTHING
		if by then value = plain(row.values[by]) end
		local key = M.get_value_type(value) .. "\0" .. (inside(value) or type(value) == "number" and ("%.17g"):format(value) or M.text(value))
		local before = known[key]
		local group = before or { value = value, count_of_rows = 0, columns = {} } --: is(group, Group)
		group.count_of_rows = group.count_of_rows + 1
		for i = 1, math.max(#row.values, #table_.columns) do
			local own = group.columns[i] or { count_of_numbers = 0, sum = 0, lowest = nil, highest = nil }
			--: is(own, Summary)
			local number = plain(row.values[i])
			if type(number) == "number" then
				own.count_of_numbers, own.sum = own.count_of_numbers + 1, own.sum + number
				own.lowest, own.highest = math.min(own.lowest or number, number), math.max(own.highest or number, number)
			end
			group.columns[i] = own
		end
		if not before then known[key], groups[#groups + 1] = group, group end
	end
	local function hear(part)
		--: is(part, results.Result(results.ListPage(Row)))
		if part.discriminator ~= "done" then return told(part) end
		for _, row in ipairs(part.value.items) do add(row) end
		local more = part.value.list_more
		if more then return steps.set_current_operation(more(hear)) end
		table.sort(groups, function(a, b) return M.compare(a.value, b.value) < 0 end)
		told(results.success(groups))
	end
	--: is(hear, results.ResultCallback(results.ListPage(Row)))
	steps.set_current_operation(M.list_rows(table_, conditions)(hear))
	return steps.operation
end

function M.problem_of(name, kinds, values)
	--: is(name, String); is(kinds, List(ValueType)); is(values, List(Value))
	--: returns(Optional(String))
	for _, value in ipairs(values) do
		local kind, is_there = M.get_value_type(value), false
		for _, one in ipairs(kinds) do is_there = is_there or one == kind end
		if not is_there then return ("%s can't hold a value of the kind %s"):format(name, kind) end
		if type(value) == "table" then
			if value.discriminator == "bytes" then if value.size then return "bytes that weren't read can't be written" end else continue end
		end
		if type(value) == "number" and (value ~= value or value == math.huge or value == -math.huge) then return "this isn't a number that can be written" end
	end
	return nil
end

function M.typing(value)
	--: is(value, Value)
	--: returns(Optional(String))
	if type(value) == "number" then
		if value % 1 == 0 and math.abs(value) < 2 ^ 53 then return ("%.0f"):format(value) end
		local short = ("%.15g"):format(value)
		return tonumber(short) == value and short or ("%.17g"):format(value)
	elseif type(value) == "table" then
		if value.discriminator == "bytes" or value.discriminator == "nested" then return nil elseif value.discriminator == "formula" then return "=" .. value.source else return M.text(value) end
	end
	return M.text(value)
end

-- The number that a text is, in the way in which spreadsheets and databases take it: 007 isn't one, as it would lose its zeros.
local function number_in(text)
	--: is(text, String)
	--: returns(Optional(Value))
	local whole = text:match("^[+-]?(%d+)$") or text:match("^[+-]?(%d+)%.%d*$") or text:match("^[+-]?(%d+)%.?%d*[eE][+-]?%d+$") or text:match("^[+-]?(%d*)%.%d+$")
	if not whole or whole:find("^0%d") then return nil end
	local number = tonumber((text:gsub("^%+", "")))
	if not number or number == math.huge or number == -math.huge then return nil end
	if text:find("^[+-]?%d+$") and math.abs(number) >= 2 ^ 53 then return { discriminator = "integer", digits = (text:gsub("^%+", "")) } end
	return number
end
local function moment_in(text)
	--: is(text, String)
	--: returns(Optional(Value))
	local year, month, day, rest = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)(.*)$")
	if not year or not month or not day or not rest then return nil end
	local number = days.day_number_from_date(tonumber(year) or 0, tonumber(month) or 0, tonumber(day) or 0)
	local again_year, again_month, again_day = M.date_of(number)
	if ("%04d%02d%02d"):format(again_year, again_month, again_day) ~= year .. month .. day then return nil end
	local hours, minutes, seconds = rest:match("^[T ](%d%d):(%d%d)$"), rest:match("^[T ]%d%d:(%d%d)$"), "00"
	if not hours then hours, minutes, seconds = rest:match("^[T ](%d%d):(%d%d):(%d%d)$") end
	if rest == "" then hours, minutes, seconds = "00", "00", "00" end
	if not hours or not minutes or not seconds or hours > "23" or minutes > "59" or seconds > "59" then return nil end
	return { discriminator = "moment", text = ("%s-%s-%sT%s:%s:%s"):format(year, month, day, hours, minutes, seconds) }
end

function M.parse_input(text, column, kinds, before)
	--: is(text, String); is(column, Column); is(kinds, List(ValueType)); is(before, Value)
	--: returns(Optional(Value), Optional(String))
	if column.is_fixed then return nil, "“" .. column.name .. "” is a calculated column" end
	if M.get_value_type(before) == "nested" then return nil, "a nested value can't be changed in its cell" end
	local holds = {}
	--: is(holds, Set(ValueType))
	for _, kind in ipairs(kinds) do holds[kind] = true end
	-- Nothing but texts, so what is typed is one.
	if not holds.number then return text, nil end
	if M.typing(before) == text then return before, nil end
	if text == "" then return holds.nothing and M.NOTHING or text, nil end
	-- As in spreadsheets: what comes behind it is a text, whatever it looks like.
	if text:sub(1, 1) == "'" then return text:sub(2), nil end
	if text:sub(1, 1) == "=" and #text > 1 and holds.formula then return { discriminator = "formula", source = text:sub(2), cached_value = nil }, nil end
	if column.holds == "text" then return text, nil end
	local meant, plain_text = nil, text:match("^%s*(.-)%s*$") or ""
	--: is(meant, Optional(Value))
	if holds.null and plain_text == "null" then return { discriminator = "null" }, nil end
	local lower = plain_text:lower()
	if holds.boolean and (lower == "true" or lower == "false") then return lower == "true", nil end
	meant = number_in(plain_text)
	if meant ~= nil and not holds[M.get_value_type(meant)] then return nil, "this number is too large to be kept exactly" end
	if meant == nil and holds.moment then meant = moment_in(plain_text) end
	if meant == nil then return text, nil end
	-- Where a text was that looks like a number, such as a postcode, the next one is a text, too.
	if type(before) == "string" and (number_in(before) ~= nil or before:find("^0%d+$")) then return text, nil end
	return meant, nil
end

M.Table, M.TableEditor, M.Tables = Table, TableEditor, Tables
M.data_table_function_effects = {
	[Table.read_rows] = { changes_nothing_observable = true },
	[Table.count_rows] = { changes_nothing_observable = true },
	[Table.read_shape] = { changes_nothing_observable = true },
	[Table.read_extras] = { changes_nothing_observable = true },
	[Table.first_row_as_names] = { changes_nothing_observable = true },
	[Table.read_column_as] = { changes_nothing_observable = true },
}
--: is(M.data_table_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))
M.table_collection_function_effects = {
	[Tables.list] = { changes_nothing_observable = true },
	[Tables.open] = { changes_nothing_observable = true },
	[Tables.preview_data_losses] = { changes_nothing_observable = true },
}
--: is(M.table_collection_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
