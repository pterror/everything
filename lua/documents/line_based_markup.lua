-- What the readers of markup languages with a structure of lines share: lines and texts that know where in the document they come from, and
-- tables of contents.
local documents = require("documents.document")
local results = require("results")

local M = {}

--: local TextBlock = documents.TextBlock
--: local Mark = documents.InlineMark

local TAB_WIDTH = 8
local MAX_LENGTH_BYTES = 40

-- Without trailing whitespace and line ends. Indentation consists of spaces.
-- line_source_bytes: The byte of the document that the first character of each line comes from. If a tab was replaced by spaces, it's the one
-- at which the line would begin if its text had that many spaces before it, so it can be before the line.
--: MarkupLines = { line_texts = List(String), line_source_bytes = List(Number) }
-- Several lines as one text, separated by "\n".
-- joined_line_offsets: The offset of each line in the text.
--: JoinedMarkup = { joined_text = String, joined_line_offsets = List(Number), joined_line_source_bytes = List(Number) }
-- Which parts of a text come from where in the document: the part from text_offsets[i] on comes from source_byte_offsets[i] on, and consists of
-- the same bytes if are_exact[i].
--: TextSourceMap = { text_offsets = List(Number), source_byte_offsets = List(Number), are_exact = List(Boolean) }
--: TextSourceMaps = Map(TextBlock, TextSourceMap)
-- A text whose inline markup is still to be parsed. keeps_line_breaks: Each line is parsed by itself.
--: PendingInlineMarkup = { pending_text_block = TextBlock, pending_markup = JoinedMarkup, keeps_line_breaks = Boolean }

-- From the end, as a pattern such as "%s+$" takes quadratic time for long runs of spaces within a text.
function M.remove_trailing_space(text)
	--: is(text, String)
	--: returns(String)
	local text_end = #text
	while text_end > 0 and (text:byte(text_end) or 0) <= 32 do text_end = text_end - 1 end
	return text:sub(1, text_end)
end

-- pause: Called regularly.
function M.split_into_markup_lines(content, pause)
	--: is(content, String); is(pause, Function({}, {}))
	--: returns(MarkupLines)
	local line_texts, line_source_bytes, position = {}, {}, content:sub(1, 3) == "\239\187\191" and 4 or 1 --: is(line_texts, List(String)); is(line_source_bytes, List(Number)); is(position, Number)
	while position <= #content do
		local end_position = content:find("\n", position, true) or #content + 1
		local text = M.remove_trailing_space(content:sub(position, end_position - 1))
		local source_byte, indentation = position - 1, text:match("^[ \t\v\f]+")
		if indentation and indentation:find("[^ ]") then
			local column = 0
			for character in indentation:gmatch(".") do column = character == "\t" and column + TAB_WIDTH - column % TAB_WIDTH or column + 1 end
			text, source_byte = (" "):rep(column) .. text:sub(#indentation + 1), source_byte + #indentation - column
		end
		line_texts[#line_texts + 1], line_source_bytes[#line_source_bytes + 1] = text, source_byte
		position = end_position + 1
		pause()
	end
	return { line_texts = line_texts, line_source_bytes = line_source_bytes }
end

function M.get_indentation(line_text)
	--: is(line_text, String)
	--: returns(Number)
	return (line_text:find("[^ ]") or #line_text + 1) - 1
end

-- Returns some lines without their first characters. first_line_column: How many characters to leave out of the first line, and column of the
-- others. Lines are empty if they are shorter.
function M.copy_markup_lines(lines, first_line, last_line, first_line_column, column, pause)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(first_line_column, Number); is(column, Number); is(pause, Function({}, {}))
	--: returns(MarkupLines)
	local line_texts, line_source_bytes = {}, {} --: is(line_texts, List(String)); is(line_source_bytes, List(Number))
	for line = first_line, last_line do
		local omitted_count = line == first_line and first_line_column or column
		line_texts[#line_texts + 1], line_source_bytes[#line_source_bytes + 1] = (lines.line_texts[line] or ""):sub(omitted_count + 1), (lines.line_source_bytes[line] or 0) + omitted_count
		pause()
	end
	return { line_texts = line_texts, line_source_bytes = line_source_bytes }
end

-- Returns the indentation of the line that has the least, without empty lines.
function M.get_common_indentation(lines, first_line, last_line, pause)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(pause, Function({}, {}))
	--: returns(Number)
	local common_indentation = nil --: is(common_indentation, Optional(Number))
	for line = first_line, last_line do
		local line_text = lines.line_texts[line] or ""
		if line_text ~= "" then common_indentation = math.min(common_indentation or #line_text, M.get_indentation(line_text)) end
		pause()
	end
	return common_indentation or 0
end

-- removes_indentation: Leaves out the spaces at the beginning of each line.
function M.join_markup_lines(lines, first_line, last_line, removes_indentation, pause)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(removes_indentation, Boolean); is(pause, Function({}, {}))
	--: returns(JoinedMarkup)
	local line_texts, line_offsets, line_source_bytes, offset = {}, {}, {}, 0 --: is(line_texts, List(String)); is(line_offsets, List(Number)); is(line_source_bytes, List(Number)); is(offset, Number)
	for line = first_line, last_line do
		local line_text = lines.line_texts[line] or ""
		local indentation = removes_indentation and M.get_indentation(line_text) or 0
		line_text = line_text:sub(indentation + 1)
		line_texts[#line_texts + 1], line_offsets[#line_offsets + 1], line_source_bytes[#line_source_bytes + 1] = line_text, offset, (lines.line_source_bytes[line] or 0) + indentation
		offset = offset + #line_text + 1
		pause()
	end
	return { joined_text = table.concat(line_texts, "\n"), joined_line_offsets = line_offsets, joined_line_source_bytes = line_source_bytes }
end

-- A part of a line. first_position: From 1.
function M.create_joined_markup_from_line_part(lines, line, first_position, last_position)
	--: is(lines, MarkupLines); is(line, Number); is(first_position, Number); is(last_position, Number)
	--: returns(JoinedMarkup)
	return { joined_text = (lines.line_texts[line] or ""):sub(first_position, last_position), joined_line_offsets = { 0 }, joined_line_source_bytes = { (lines.line_source_bytes[line] or 0) + first_position - 1 } }
end

-- Returns the last item that isn't greater, or 1. The list has to be in ascending order.
local function find_last_index_up_to(sorted_numbers, number)
	--: is(sorted_numbers, List(Number)); is(number, Number)
	--: returns(Number)
	local low, high = 1, #sorted_numbers
	while low < high do
		local middle = math.floor((low + high + 1) / 2)
		if (sorted_numbers[middle] or 0) <= number then low = middle else high = middle - 1 end
	end
	return low
end

local function source_byte_from_joined_offset(joined_markup, offset)
	--: is(joined_markup, JoinedMarkup); is(offset, Number)
	--: returns(Number)
	local line = find_last_index_up_to(joined_markup.joined_line_offsets, offset)
	return (joined_markup.joined_line_source_bytes[line] or 0) + offset - (joined_markup.joined_line_offsets[line] or 0)
end

-- Collects the text and the marks of a block from its markup.
local MarkedTextBuilder = {}
MarkedTextBuilder.__index = MarkedTextBuilder

function MarkedTextBuilder.new(joined_markup)
	--: is(joined_markup, JoinedMarkup)
	--: returns(MarkedTextBuilder)
	local text_parts, marks, text_offsets, source_bytes, are_exact = {}, {}, {}, {}, {} --: is(text_parts, List(String)); is(marks, List(Mark)); is(text_offsets, List(Number)); is(source_bytes, List(Number)); is(are_exact, List(Boolean))
	local source_map = { text_offsets = text_offsets, source_byte_offsets = source_bytes, are_exact = are_exact } --: is(source_map, TextSourceMap)
	return setmetatable({ source_markup = joined_markup, marked_text_parts = text_parts, built_marks = marks, built_byte_count = 0, source_map = source_map }, MarkedTextBuilder)
end

function MarkedTextBuilder:add_text_part(text, first_position, is_exact)
	--: is(text, String); is(first_position, Number); is(is_exact, Boolean)
	--: returns()
	if text == "" then return end
	local source_map, source_byte = self.source_map, source_byte_from_joined_offset(self.source_markup, first_position - 1)
	local last_part = #source_map.text_offsets
	local is_continuation = is_exact and source_map.are_exact[last_part] and (source_map.source_byte_offsets[last_part] or 0) + self.built_byte_count - (source_map.text_offsets[last_part] or 0) == source_byte
	if not is_continuation then source_map.text_offsets[last_part + 1], source_map.source_byte_offsets[last_part + 1], source_map.are_exact[last_part + 1] = self.built_byte_count, source_byte, is_exact end
	self.marked_text_parts[#self.marked_text_parts + 1], self.built_byte_count = text, self.built_byte_count + #text
end

-- Adds a part of the markup as it is. It has to be within a line. Positions are from 1, and the last one is included.
function MarkedTextBuilder:add_markup_part(first_position, last_position)
	--: is(first_position, Number); is(last_position, Number)
	--: returns()
	self:add_text_part(self.source_markup.joined_text:sub(first_position, last_position), first_position, true)
end

-- Adds a text that stands for the markup at this position.
function MarkedTextBuilder:add_replacement_text(text, position)
	--: is(text, String); is(position, Number)
	--: returns()
	self:add_text_part(text, position, false)
end

-- Adds a mark for the text since start_byte. Does nothing if that is none, unless the mark can stand for itself.
function MarkedTextBuilder:add_built_mark(mark)
	--: is(mark, Mark)
	--: returns()
	if mark.start_byte == mark.end_byte and (mark.discriminator == "style" or mark.discriminator == "code" or mark.discriminator == "link") then return end
	self.built_marks[#self.built_marks + 1] = mark
end

function MarkedTextBuilder:get_built_text()
	--: returns(String)
	return table.concat(self.marked_text_parts)
end
M.MarkedTextBuilder, M.find_last_index_up_to = MarkedTextBuilder, find_last_index_up_to

-- Lines without markup, such as code.
-- Returns the first and last of the lines without the empty ones at both ends. The first is after the last if all are empty.
function M.find_line_range_without_empty_edge_lines(lines, first_line, last_line)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number)
	--: returns(Number, Number)
	while first_line <= last_line and (lines.line_texts[first_line] or "") == "" do first_line = first_line + 1 end
	while last_line >= first_line and (lines.line_texts[last_line] or "") == "" do last_line = last_line - 1 end
	return first_line, last_line
end

-- A paragraph that is all in strong style.
function M.create_strong_text_paragraph(text)
	--: is(text, String)
	--: returns(documents.ParagraphBlock)
	return { discriminator = "paragraph", text = text, marks = { { discriminator = "style", start_byte = 0, end_byte = #text, text_style = "strong" } } }
end

function M.create_code_block(lines, first_line, last_line, column, language, text_source_maps, pause)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(column, Number); is(language, Optional(String)); is(text_source_maps, TextSourceMaps); is(pause, Function({}, {}))
	--: returns(documents.CodeBlock)
	local code_lines = M.copy_markup_lines(lines, first_line, last_line, column, column, pause)
	local joined_code = M.join_markup_lines(code_lines, 1, #code_lines.line_texts, false, pause)
	local are_exact = {} --: is(are_exact, List(Boolean))
	for i = 1, #joined_code.joined_line_offsets do are_exact[i] = true end
	local code_block = { discriminator = "code", text = joined_code.joined_text, marks = {}, language = language } --: is(code_block, documents.CodeBlock)
	text_source_maps[code_block] = { text_offsets = joined_code.joined_line_offsets, source_byte_offsets = joined_code.joined_line_source_bytes, are_exact = are_exact }
	return code_block
end

-- Returns the rows of values that are separated by a character, such as commas. escape_character: "" if there is none, as quotes are doubled.
-- max_cell_count: What follows them is left out.
function M.parse_separated_values(joined_markup, delimiter, quote_character, escape_character, max_cell_count, pause)
	--: is(joined_markup, JoinedMarkup); is(delimiter, String); is(quote_character, String); is(escape_character, String); is(max_cell_count, Number); is(pause, Function({}, {}))
	--: returns(List(List(MarkupLines)))
	local text, position, rows, row, cell_count = joined_markup.joined_text .. "\n", 1, {}, {}, 0 --: is(rows, List(List(MarkupLines))); is(row, List(MarkupLines))
	local source_byte = joined_markup.joined_line_source_bytes[1] or 0
	local special_characters = "[\n%" .. delimiter .. (escape_character ~= "" and "%" .. escape_character or "") .. "]"
	while position <= #text and cell_count <= max_cell_count do
		pause()
		cell_count = cell_count + 1
		if delimiter ~= " " then position = text:match("^ *()", position) or position end
		if type(position) ~= "number" then break end
		local parts, first_position = {}, position --: is(parts, List(String))
		if text:sub(position, position) == quote_character then
			position = position + 1
			first_position = position
			while position <= #text do
				local end_position = text:find(escape_character ~= "" and "[%" .. quote_character .. "%" .. escape_character .. "]" or quote_character, position, escape_character == "") or #text
				parts[#parts + 1] = text:sub(position, end_position - 1)
				local character, next_character = text:sub(end_position, end_position), text:sub(end_position + 1, end_position + 1)
				if character == escape_character and character ~= "" or character == quote_character and next_character == quote_character then
					parts[#parts + 1] = next_character
					position = end_position + 2
				else
					position = end_position + 1
					break
				end
			end
		end
		while true do
			local end_position = text:find(special_characters, position) or #text + 1
			parts[#parts + 1] = text:sub(position, end_position - 1)
			position = end_position + 1
			if escape_character == "" or text:sub(end_position, end_position) ~= escape_character then break end
			parts[#parts + 1] = text:sub(position, position)
			position = position + 1
		end
		local cell_lines = M.split_into_markup_lines(table.concat(parts), pause)
		local line_source_bytes = {} --: is(line_source_bytes, List(Number))
		for i, line_start in ipairs(cell_lines.line_source_bytes) do line_source_bytes[i] = source_byte + first_position - 1 + line_start end
		row[#row + 1] = { line_texts = cell_lines.line_texts, line_source_bytes = line_source_bytes }
		if text:sub(position - 1, position - 1) ~= delimiter then
			if #row > 1 or #cell_lines.line_texts > 0 then rows[#rows + 1] = row end
			row = {}
		end
	end
	return rows
end

-- Returns a function for Document.find_source_range.
function M.create_source_range_finder(event_loop, content, text_source_maps)
	--: is(event_loop, results.EventLoop); is(content, String); is(text_source_maps, TextSourceMaps)
	--: returns(Function({ documents.Passage, results.ResultCallback(documents.SourceRange) }, { results.Operation }))
	return function(passage, callback)
		local source_map = text_source_maps[passage.block]
		if not source_map or #source_map.text_offsets == 0 then return results.deliver_later(event_loop, callback, results.failed("this text isn't in the file as it's shown")) end
		local function find_source_byte(text_offset)
			--: is(text_offset, Number)
			--: returns(Number)
			local part = find_last_index_up_to(source_map.text_offsets, text_offset)
			local source_byte = (source_map.source_byte_offsets[part] or 0) + (source_map.are_exact[part] and text_offset - (source_map.text_offsets[part] or 0) or 0)
			return math.max(0, math.min(#content, source_byte))
		end
		local start_byte = find_source_byte(passage.start_byte)
		-- From the last character, as the next one can be far away.
		local source_range = { start_byte = start_byte, end_byte = passage.end_byte > passage.start_byte and math.max(start_byte, find_source_byte(passage.end_byte - 1) + 1) or start_byte } --: is(source_range, documents.SourceRange)
		return results.deliver_later(event_loop, callback, results.success(source_range))
	end
end

-- Returns a list of links to the headings, with a list inside for each level. link_targets: The links are added to them.
function M.create_table_of_contents(headings, highest_level, lowest_level, link_targets, count_document_parts)
	--: is(headings, List(documents.HeadingBlock)); is(highest_level, Number); is(lowest_level, Number); is(link_targets, List(documents.LinkTarget)); is(count_document_parts, Function({ Number }, { Boolean }))
	--: returns(Optional(documents.ListBlock))
	local lists_by_depth, levels_by_depth, outermost_list = {}, {}, nil --: is(lists_by_depth, List(documents.ListBlock)); is(levels_by_depth, List(Number)); is(outermost_list, Optional(documents.ListBlock))
	for _, heading in ipairs(headings) do
		if heading.level < highest_level or heading.level > lowest_level or heading.text == "" then continue end
		if not count_document_parts(3) then break end
		while #levels_by_depth > 1 and (levels_by_depth[#levels_by_depth] or 0) > heading.level do lists_by_depth[#lists_by_depth], levels_by_depth[#levels_by_depth] = nil, nil end
		local link_mark = { discriminator = "link", start_byte = 0, end_byte = #heading.text, destination = "#", title = nil } --: is(link_mark, documents.LinkMark)
		link_targets[#link_targets + 1] = { link = link_mark, block = heading }
		local entry = { discriminator = "paragraph", text = heading.text, marks = { link_mark } } --: is(entry, documents.ParagraphBlock)
		local item = { blocks = { entry }, is_checked = nil } --: is(item, documents.ListItem)
		local innermost_list = lists_by_depth[#lists_by_depth]
		if innermost_list and (levels_by_depth[#levels_by_depth] or 0) >= heading.level then innermost_list.items[#innermost_list.items + 1] = item continue end
		local list = { discriminator = "list", items = { item }, is_ordered = false, first_item_number = 1 } --: is(list, documents.ListBlock)
		if innermost_list then
			local outer_item = innermost_list.items[#innermost_list.items]
			if outer_item then outer_item.blocks[#outer_item.blocks + 1] = list end
		else outermost_list = list end
		lists_by_depth[#lists_by_depth + 1], levels_by_depth[#levels_by_depth + 1] = list, heading.level
	end
	return outermost_list
end

-- Returns the length in CSS pixels or percent as in the attributes of HTML, or nil if it has another unit.
function M.html_length_from_css_length(css_length)
	--: is(css_length, String)
	--: returns(Optional(String))
	if #css_length > MAX_LENGTH_BYTES then return nil end
	local digits, unit = css_length:match("^%s*(%d*%.?%d+)%s*([%a%%]*)%s*$")
	local number = tonumber(digits or "")
	if not number or number <= 0 or number > 100000 then return nil end
	if unit == "%" then return ("%g%%"):format(number) end
	local pixels_per_unit = ({ [""] = 1, px = 1, pt = 4 / 3, pc = 16, ["in"] = 96, cm = 96 / 2.54, mm = 96 / 25.4, em = 16, rem = 16, ex = 8 })[unit or ""] --: is(pixels_per_unit, Optional(Number))
	return pixels_per_unit and ("%d"):format(math.max(1, math.floor(number * pixels_per_unit + 0.5))) or nil
end

return M
