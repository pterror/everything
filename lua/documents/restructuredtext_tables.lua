-- Divides the tables of reStructuredText into cells: https://docutils.sourceforge.io/docs/ref/rst/restructuredtext.html#tables.
local cell_width = require("unicode.cell_width")
local document_parsing_session = require("documents.document_parsing_session")
local line_based_markup = require("documents.line_based_markup")
local utf8 = require("unicode.utf8")

local M = {}

--: local MarkupLines = line_based_markup.MarkupLines
--: RstTableCell = { table_cell_lines = MarkupLines, table_cell_column_span = Number, table_cell_row_span = Number, is_table_header_cell = Boolean }
--: RstTableRows = List(List(RstTableCell))

-- How often each character of a table may be looked at. Finding the cells of a usual table takes less than five.
local MAX_STEPS_PER_CHARACTER = 20
local MAX_SIMPLE_TABLE_COLUMNS = 300
-- After more cells, the rest of the table is left out: the document has too many parts anyway.
local MAX_CELL_COUNT = document_parsing_session.MAX_DOCUMENT_PARTS + 1

-- A line of a table. East Asian characters take two columns. column_byte_positions: Where each column begins. nil if each is a byte.
--: RstTableLine = { table_line_text = String, column_byte_positions = Optional(List(Number)), table_line_source_byte = Number }
local function create_table_line(lines, line)
	--: is(lines, MarkupLines); is(line, Number)
	--: returns(RstTableLine)
	local text, column_byte_positions = lines.line_texts[line] or "", nil --: is(column_byte_positions, Optional(List(Number)))
	if text:find("[\128-\255]") then
		local byte_positions, position = {}, 1 --: is(byte_positions, List(Number))
		for character in text:gmatch("[%z\1-\127\192-\255][\128-\191]*") do
			for _ = 1, cell_width.get_cell_width(utf8.decode_lossy(character)[1] or 32) do byte_positions[#byte_positions + 1] = position end
			position = position + #character
		end
		byte_positions[#byte_positions + 1] = #text + 1
		column_byte_positions = byte_positions
	end
	return { table_line_text = text, column_byte_positions = column_byte_positions, table_line_source_byte = lines.line_source_bytes[line] or 0 }
end

-- Returns the text from the first column to the last one, both from 1, and the offset at which it begins.
local function get_columns(table_line, first_column, last_column)
	--: is(table_line, RstTableLine); is(first_column, Number); is(last_column, Number)
	--: returns(String, Number)
	local positions = table_line.column_byte_positions
	if not positions then return table_line.table_line_text:sub(first_column, last_column), first_column - 1 end
	local first_position = positions[first_column] or #table_line.table_line_text + 1
	return table_line.table_line_text:sub(first_position, (positions[last_column + 1] or #table_line.table_line_text + 1) - 1), first_position - 1
end

-- Returns the lines of a cell without trailing spaces and common indentation.
local function create_cell_lines(table_lines, first_line, last_line, first_column, last_column, pause)
	--: is(table_lines, List(RstTableLine)); is(first_line, Number); is(last_line, Number); is(first_column, Number); is(last_column, Number); is(pause, Function({}, {}))
	--: returns(MarkupLines)
	local line_texts, line_source_bytes = {}, {} --: is(line_texts, List(String)); is(line_source_bytes, List(Number))
	for line = first_line, last_line do
		local table_line = table_lines[line]
		if not table_line then break end
		local text, offset = get_columns(table_line, first_column, last_column)
		line_texts[#line_texts + 1], line_source_bytes[#line_source_bytes + 1] = text:match("^(.-) *$") or text, table_line.table_line_source_byte + offset
	end
	local cell_lines = { line_texts = line_texts, line_source_bytes = line_source_bytes } --: is(cell_lines, MarkupLines)
	local indentation = line_based_markup.get_common_indentation(cell_lines, 1, #line_texts, pause)
	return indentation > 0 and line_based_markup.copy_markup_lines(cell_lines, 1, #line_texts, indentation, indentation, pause) or cell_lines
end

function M.is_grid_table_border(line_text)
	--: is(line_text, String)
	--: returns(Boolean)
	return line_text:find("^%+%-[%-+]*%-%+$") ~= nil
end
function M.is_simple_table_border(line_text)
	--: is(line_text, String)
	--: returns(Boolean)
	return line_text:find("^=+ +=[= ]*$") ~= nil
end

-- Returns the rows, or nil if the lines aren't a correct table.
function M.parse_grid_table(lines, first_line, last_line, pause)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(pause, Function({}, {}))
	--: returns(Optional(RstTableRows))
	local table_lines, width, height, header_line = {}, #(lines.line_texts[first_line] or ""), last_line - first_line + 1, nil --: is(table_lines, List(RstTableLine)); is(header_line, Optional(Number))
	for i = 1, height do
		local text = lines.line_texts[first_line + i - 1] or ""
		if text:find("^%+=[=+]*%+$") then
			if header_line then return nil end
			header_line = i
		end
		local table_line = create_table_line(lines, first_line + i - 1)
		local column_byte_positions = table_line.column_byte_positions
		if (column_byte_positions and #column_byte_positions - 1 or #text) ~= width then return nil end
		table_lines[i] = table_line
		pause()
	end
	local remaining_step_count = MAX_STEPS_PER_CHARACTER * width * height
	local function get_character(line, column)
		--: is(line, Number); is(column, Number)
		--: returns(String)
		remaining_step_count = remaining_step_count - 1
		if remaining_step_count % 65536 == 0 then pause() end
		local table_line = table_lines[line]
		local character = table_line and get_columns(table_line, column, column) or ""
		return character == "=" and line == header_line and "-" or character
	end
	-- Whether the cell between these corners has borders on the left and at the bottom.
	local function has_other_borders(top, left, bottom, right)
		--: is(top, Number); is(left, Number); is(bottom, Number); is(right, Number)
		--: returns(Boolean)
		if get_character(bottom, left) ~= "+" then return false end
		for column = right - 1, left + 1, -1 do
			local character = get_character(bottom, column)
			if character ~= "+" and character ~= "-" or remaining_step_count < 0 then return false end
		end
		for line = bottom - 1, top + 1, -1 do
			local character = get_character(line, left)
			if character ~= "+" and character ~= "|" or remaining_step_count < 0 then return false end
		end
		return true
	end
	-- Returns the last line and the last column of the smallest cell that begins in this corner.
	local function find_opposite_corner(top, left)
		--: is(top, Number); is(left, Number)
		--: returns(Number, Number); returns(Nil, Nil)
		for right = left + 1, width do
			local character = get_character(top, right)
			if character == "+" then
				for bottom = top + 1, height do
					local side_character = get_character(bottom, right)
					if side_character == "+" then
						if has_other_borders(top, left, bottom, right) then return bottom, right end
					elseif side_character ~= "|" then break end
					if remaining_step_count < 0 then return nil, nil end
				end
			elseif character ~= "-" then return nil, nil end
			if remaining_step_count < 0 then return nil, nil end
		end
		return nil, nil
	end
	--: RstGridTableCorners = { cell_top = Number, cell_left = Number, cell_bottom = Number, cell_right = Number }
	local cells, covered_lines, is_row_start, is_column_start = {}, {}, {}, {} --: is(cells, List(RstGridTableCorners)); is(covered_lines, List(Number)); is(is_row_start, Set(Number)); is(is_column_start, Set(Number))
	for column = 1, width do covered_lines[column] = 0 end
	for top = 1, height - 1 do
		if #cells > MAX_CELL_COUNT then break end
		local left = 1
		while left < width do
			if (covered_lines[left] or 0) >= top then left = left + 1 continue end
			if get_character(top, left) ~= "+" then return nil end
			local bottom, right = find_opposite_corner(top, left)
			if not bottom or not right then return nil end
			cells[#cells + 1] = { cell_top = top, cell_left = left, cell_bottom = bottom, cell_right = right }
			is_row_start[top], is_column_start[left] = true, true
			for column = left, right - 1 do covered_lines[column] = bottom - 1 end
			left = right
		end
	end
	local row_numbers, column_numbers, row_count, column_count = {}, {}, 0, 0 --: is(row_numbers, List(Number)); is(column_numbers, List(Number)); is(row_count, Number); is(column_count, Number)
	for line = 1, height do
		if is_row_start[line] or line == height then row_count = row_count + 1 end
		row_numbers[line] = row_count
	end
	for column = 1, width do
		if is_column_start[column] or column == width then column_count = column_count + 1 end
		column_numbers[column] = column_count
	end
	local rows = {} --: is(rows, RstTableRows)
	for row = 1, row_count - 1 do rows[row] = {} end
	for _, cell in ipairs(cells) do
		local row = row_numbers[cell.cell_top] or 1
		local row_cells = rows[row]
		if row_cells then
			row_cells[#row_cells + 1] = { table_cell_lines = create_cell_lines(table_lines, cell.cell_top + 1, cell.cell_bottom - 1, cell.cell_left + 1, cell.cell_right - 1, pause), table_cell_column_span = (column_numbers[cell.cell_right] or 0) - (column_numbers[cell.cell_left] or 0),
				table_cell_row_span = (row_numbers[cell.cell_bottom] or 0) - row, is_table_header_cell = header_line ~= nil and cell.cell_top < header_line }
		end
		pause()
	end
	return rows
end

--: RstColumnRange = { first_table_column = Number, last_table_column = Number }
local function list_column_ranges(border_text)
	--: is(border_text, String)
	--: returns(List(RstColumnRange))
	local column_ranges = {} --: is(column_ranges, List(RstColumnRange))
	for first_column, next_column in border_text:gmatch("()[=%-]+()") do
		if type(first_column) == "number" and type(next_column) == "number" then column_ranges[#column_ranges + 1] = { first_table_column = first_column, last_table_column = next_column - 1 } end
	end
	return column_ranges
end

-- Returns the last line of the simple table that begins in this line, or nil if it has no end.
function M.find_simple_table_end(lines, first_line)
	--: is(lines, MarkupLines); is(first_line, Number)
	--: returns(Optional(Number))
	local border_count = 1
	for line = first_line + 1, #lines.line_texts do
		local text = lines.line_texts[line] or ""
		if text:find("^=[= ]*$") then
			border_count = border_count + 1
			if border_count == 3 or (lines.line_texts[line + 1] or "") == "" then return line end
		end
	end
	return nil
end

-- Returns the rows, or nil if the lines aren't a correct table.
function M.parse_simple_table(lines, first_line, last_line, pause)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(pause, Function({}, {}))
	--: returns(Optional(RstTableRows))
	local table_lines, columns = {}, list_column_ranges(lines.line_texts[first_line] or "") --: is(table_lines, List(RstTableLine))
	if #columns > MAX_SIMPLE_TABLE_COLUMNS then return nil end
	for line = first_line, last_line do
		table_lines[#table_lines + 1] = create_table_line(lines, line)
		pause()
	end
	local column_number_by_first_column = {} --: is(column_number_by_first_column, Map(Number, Number))
	for i, column in ipairs(columns) do column_number_by_first_column[column.first_table_column] = i end
	local rows, header_row_count = {}, 0 --: is(rows, RstTableRows); is(header_row_count, Number)
	-- underline_text: The line below the row if it says which columns are joined.
	local function add_row(row_first_line, row_last_line, underline_text)
		--: is(row_first_line, Number); is(row_last_line, Number); is(underline_text, Optional(String))
		--: returns(Boolean)
		if row_last_line < row_first_line then return true end
		local cells, next_column_number = {}, 1 --: is(cells, List(RstTableCell)); is(next_column_number, Number)
		local cell_columns = underline_text and list_column_ranges(underline_text) or columns
		for i, cell_column in ipairs(cell_columns) do
			local column_number = column_number_by_first_column[cell_column.first_table_column]
			if column_number ~= next_column_number then return false end
			while next_column_number <= #columns and (i == #cell_columns or ((columns[next_column_number] or cell_column).last_table_column <= cell_column.last_table_column)) do next_column_number = next_column_number + 1 end
			-- The text of the last column can be longer.
			local next_cell_column = cell_columns[i + 1]
			local last_column = next_cell_column and cell_column.last_table_column or 2 ^ 30
			if next_cell_column then
				for line = row_first_line, row_last_line do
					local table_line = table_lines[line]
					if table_line and get_columns(table_line, last_column + 1, next_cell_column.first_table_column - 1):find("%S") then return false end
				end
			end
			cells[i] = { table_cell_lines = create_cell_lines(table_lines, row_first_line, row_last_line, cell_column.first_table_column, last_column, pause), table_cell_column_span = math.max(1, next_column_number - (column_number or 1)), table_cell_row_span = 1, is_table_header_cell = false }
		end
		rows[#rows + 1] = cells
		return true
	end
	local row_first_line, has_text, first_column = 2, false, columns[1]
	if not first_column then return nil end
	for i = 2, #table_lines do
		local table_line = table_lines[i]
		if not table_line then break end
		local text = table_line.table_line_text
		pause()
		if #rows * #columns > MAX_CELL_COUNT then break end
		if text:find("^=[= ]*$") or text:find("^%-[- ]*$") then
			if not add_row(row_first_line, i - 1, text) then return nil end
			row_first_line, has_text = i + 1, false
			if text:sub(1, 1) == "=" and i < #table_lines then header_row_count = #rows end
		elseif get_columns(table_line, first_column.first_table_column, first_column.last_table_column):find("%S") then
			if has_text and i > row_first_line then
				if not add_row(row_first_line, i - 1, nil) then return nil end
				row_first_line = i
			end
			has_text = true
		elseif not has_text then row_first_line = i + 1 end
	end
	for i = 1, header_row_count do for _, cell in ipairs(rows[i] or {}) do cell.is_table_header_cell = true end end
	return rows
end

return M
