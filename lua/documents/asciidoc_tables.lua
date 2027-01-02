-- Divides the tables of AsciiDoc into cells: https://docs.asciidoctor.org/asciidoc/latest/tables/build-a-basic-table/.
local document_parsing_session = require("documents.document_parsing_session")
local line_based_markup = require("documents.line_based_markup")

local M = {}

--: local MarkupLines = line_based_markup.MarkupLines
-- cell_style_letter: "a" for blocks, "d" for the usual paragraphs, "e", "h", "l", "m", "s" or "v".
--: AsciidocTableCell = { asciidoc_cell_lines = MarkupLines, asciidoc_cell_column_span = Number, asciidoc_cell_row_span = Number, asciidoc_cell_alignment = Optional(String), cell_style_letter = String, is_asciidoc_header_cell = Boolean }
-- The format of a cell or column, such as "2+^.^s". cell_repetition_count: From "3*".
--: AsciidocCellFormat = { format_column_span = Number, format_row_span = Number, cell_repetition_count = Number, format_alignment = Optional(String), format_style_letter = Optional(String) }
-- table_columns: The value of cols, or nil if there is none. table_separator: Between the cells.
-- is_separated_values: Each line is a row, as in CSV. quote_character: "" if the values aren't quoted.
--: AsciidocTableOptions = { table_columns = Optional(String), table_separator = String, is_separated_values = Boolean, has_quoted_values = Boolean, has_header_row = Boolean, has_no_header_row = Boolean }

local MAX_COLUMN_COUNT = 300
local MAX_ROW_SPAN = 1000
local MAX_CELL_COUNT = document_parsing_session.MAX_DOCUMENT_PARTS + 1
local MAX_CELL_FORMAT_BYTES = 20
-- In a table. A short format can repeat a long cell many times.
local MAX_REPEATED_BYTES = 2 ^ 18
local ALIGNMENT_BY_CHARACTER = { ["<"] = "left", ["^"] = "center", [">"] = "right" } --: is(ALIGNMENT_BY_CHARACTER, Map(String, String))

-- Returns nil if the text isn't a format.
local function parse_cell_format(text)
	--: is(text, String)
	--: returns(Optional(AsciidocCellFormat))
	local column_digits, row_digits, operator, rest = text:match("^(%d*)%.?(%d*)([*+])(.*)$")
	local alignment_character, style_letter = (rest or text):match("^([<^>]?)%.?[<^>]?([adehlmsv]?)$")
	if not alignment_character or not style_letter then return nil end
	local column_number, row_number = tonumber(column_digits or "") or 1, tonumber(row_digits or "") or 1
	return { format_column_span = operator == "+" and math.max(1, math.min(MAX_COLUMN_COUNT, column_number)) or 1, format_row_span = operator == "+" and math.max(1, math.min(MAX_ROW_SPAN, row_number)) or 1,
		cell_repetition_count = operator == "*" and math.max(1, math.min(MAX_COLUMN_COUNT, column_number)) or 1, format_alignment = ALIGNMENT_BY_CHARACTER[alignment_character], format_style_letter = style_letter ~= "" and style_letter or nil }
end

-- Parses the value of cols, such as "1,2a,^3".
local function parse_column_formats(columns_text)
	--: is(columns_text, String)
	--: returns(List(AsciidocCellFormat))
	local column_formats = {} --: is(column_formats, List(AsciidocCellFormat))
	columns_text = columns_text:gsub("%s", "")
	if columns_text:find("^%d+$") then columns_text = columns_text .. "*" end
	for column_text in (columns_text:gsub(";", ",") .. ","):gmatch("([^,]*),") do
		local repetition_digits, rest = column_text:match("^(%d+)%*(.*)$")
		local format_text = (rest or column_text):gsub("[%d~%%]+", "")
		if #column_formats >= MAX_COLUMN_COUNT then break end
		local column_format = parse_cell_format(format_text) or parse_cell_format("")
		for _ = 1, math.min(MAX_COLUMN_COUNT, tonumber(repetition_digits or "") or 1) do if column_format and #column_formats < MAX_COLUMN_COUNT then column_formats[#column_formats + 1] = column_format end end
	end
	return column_formats
end

-- cell_first_line: The number of the line in which the cell begins.
--: AsciidocUnplacedCell = { unplaced_cell_lines = MarkupLines, unplaced_cell_format = Optional(AsciidocCellFormat), cell_first_line = Number }

-- Each cell follows a separator, which can have a format before it. Cells extend over several lines.
local function parse_prefixed_cells(lines, separator, report_missing_cells, pause)
	--: is(lines, MarkupLines); is(separator, String); is(report_missing_cells, Function({}, {})); is(pause, Function({}, {}))
	--: returns(List(AsciidocUnplacedCell))
	local cells, line_texts, line_source_bytes = {}, {}, {} --: is(cells, List(AsciidocUnplacedCell)); is(line_texts, List(String)); is(line_source_bytes, List(Number))
	local cell_format, cell_first_line, has_cell, repeated_byte_count = nil, 1, false, 0 --: is(cell_format, Optional(AsciidocCellFormat)); is(repeated_byte_count, Number)
	local function finish_cell()
		--: returns()
		if not has_cell then return end
		local cell_byte_count = 0
		for _, line_text in ipairs(line_texts) do cell_byte_count = cell_byte_count + #line_text + 1 end
		local cell_lines = { line_texts = line_texts, line_source_bytes = line_source_bytes } --: is(cell_lines, MarkupLines)
		local repetition_count = math.min(cell_format and cell_format.cell_repetition_count or 1, 1 + math.floor((MAX_REPEATED_BYTES - repeated_byte_count) / cell_byte_count))
		repeated_byte_count = repeated_byte_count + (repetition_count - 1) * cell_byte_count
		if cell_format and repetition_count < cell_format.cell_repetition_count then report_missing_cells() end
		for _ = 1, repetition_count do cells[#cells + 1] = { unplaced_cell_lines = cell_lines, unplaced_cell_format = cell_format, cell_first_line = cell_first_line } end
	end
	for line, text in ipairs(lines.line_texts) do
		local source_byte, parts, part_start, position = lines.line_source_bytes[line] or 0, {}, 1, 1 --: is(parts, List(String)); is(part_start, Number); is(position, Number)
		local cell_start = 1
		while true do
			pause()
			local separator_position = text:find(separator, position, true)
			if not separator_position then break end
			position = separator_position + #separator
			if text:byte(separator_position - 1) == 92 then
				parts[#parts + 1], part_start = text:sub(part_start, separator_position - 2), separator_position
				continue
			end
			parts[#parts + 1] = text:sub(part_start, separator_position - 1)
			local cell_text = table.concat(parts)
			local format_text = cell_text:sub(-MAX_CELL_FORMAT_BYTES):match("%S*$") or ""
			local next_format = format_text ~= "" and (#format_text == #cell_text or cell_text:byte(-#format_text - 1) == 32) and parse_cell_format(format_text) or nil
			if next_format then cell_text = cell_text:sub(1, -#format_text - 1) end
			line_texts[#line_texts + 1], line_source_bytes[#line_source_bytes + 1] = line_based_markup.remove_trailing_space(cell_text), source_byte + cell_start - 1
			finish_cell()
			if #cells > MAX_CELL_COUNT then return cells end
			line_texts, line_source_bytes, parts, part_start, cell_start = {}, {}, {}, position, position
			cell_format, cell_first_line, has_cell = next_format, line, true
		end
		parts[#parts + 1] = text:sub(part_start)
		line_texts[#line_texts + 1], line_source_bytes[#line_source_bytes + 1] = table.concat(parts), source_byte + cell_start - 1
	end
	finish_cell()
	return cells
end

-- Returns the rows of the table with this content. report_missing_cells: Called if a cell should be repeated more often than it is.
function M.parse_asciidoc_table(lines, options, report_missing_cells, pause)
	--: is(lines, MarkupLines); is(options, AsciidocTableOptions); is(report_missing_cells, Function({}, {})); is(pause, Function({}, {}))
	--: returns(List(List(AsciidocTableCell)))
	local cells, first_row_cell_count = {}, 0 --: is(cells, List(AsciidocUnplacedCell)); is(first_row_cell_count, Number)
	local has_header_row, first_line = options.has_header_row, 1
	while first_line <= #lines.line_texts and lines.line_texts[first_line] == "" do first_line = first_line + 1 end
	-- Without the option, the first line is the header if an empty one follows it.
	if first_line == 1 and lines.line_texts[2] == "" and #lines.line_texts > 2 and not options.has_no_header_row then has_header_row = true end
	if options.is_separated_values then
		local joined_markup = line_based_markup.join_markup_lines(lines, first_line, #lines.line_texts, false, pause)
		for i, row in ipairs(line_based_markup.parse_separated_values(joined_markup, options.table_separator, options.has_quoted_values and '"' or "\1", options.has_quoted_values and "" or "\\", MAX_CELL_COUNT, pause)) do
			for _, cell_lines in ipairs(row) do cells[#cells + 1] = { unplaced_cell_lines = cell_lines, unplaced_cell_format = nil, cell_first_line = i } end
			if i == 1 then first_row_cell_count = #row end
		end
	else
		cells = parse_prefixed_cells(lines, options.table_separator, report_missing_cells, pause)
		local first_cell = cells[1]
		for _, cell in ipairs(cells) do
			if not first_cell or cell.cell_first_line ~= first_cell.cell_first_line then break end
			first_row_cell_count = first_row_cell_count + (cell.unplaced_cell_format and cell.unplaced_cell_format.format_column_span or 1)
		end
	end
	local column_formats = options.table_columns and parse_column_formats(options.table_columns) or {}
	local column_count = math.max(1, math.min(MAX_COLUMN_COUNT, #column_formats > 0 and #column_formats or first_row_cell_count))
	-- remaining_row_spans: How many further rows a cell above still takes in each column.
	local rows, row, column, remaining_row_spans = {}, {}, 1, {} --: is(rows, List(List(AsciidocTableCell))); is(row, List(AsciidocTableCell)); is(column, Number); is(remaining_row_spans, List(Number))
	for i = 1, column_count do remaining_row_spans[i] = 0 end
	local function skip_covered_columns()
		--: returns()
		while column <= column_count and (remaining_row_spans[column] or 0) > 0 do
			remaining_row_spans[column] = (remaining_row_spans[column] or 0) - 1
			column = column + 1
		end
	end
	for _, cell in ipairs(cells) do
		skip_covered_columns()
		while column > column_count do
			rows[#rows + 1], row, column = row, {}, 1
			skip_covered_columns()
		end
		local cell_format, column_format = cell.unplaced_cell_format, column_formats[column]
		local is_header, column_span, row_span = has_header_row and #rows == 0, 1, cell_format and cell_format.format_row_span or 1
		while column_span < (cell_format and cell_format.format_column_span or 1) and column + column_span <= column_count and (remaining_row_spans[column + column_span] or 0) == 0 do column_span = column_span + 1 end
		local style_letter = cell_format and cell_format.format_style_letter or column_format and column_format.format_style_letter or "d"
		local placed_cell = { asciidoc_cell_lines = cell.unplaced_cell_lines, asciidoc_cell_column_span = column_span, asciidoc_cell_row_span = row_span, asciidoc_cell_alignment = cell_format and cell_format.format_alignment or column_format and column_format.format_alignment,
			cell_style_letter = is_header and "d" or style_letter, is_asciidoc_header_cell = is_header or style_letter == "h" } --: is(placed_cell, AsciidocTableCell)
		row[#row + 1] = placed_cell
		for covered_column = column, column + column_span - 1 do remaining_row_spans[covered_column] = row_span - 1 end
		column = column + column_span
		pause()
	end
	if #row > 0 then rows[#rows + 1] = row end
	return rows
end

return M
