-- Reads and writes Markdown: CommonMark 0.31.2 with tables, task lists, strikethrough, footnotes, citations, formulas and authors as in
-- GitHub and pandoc. Documents can be changed in place.
--
-- A MarkdownSyntax is a list of rules, so other kinds of Markdown are made by adding rules to it (lua/notes).
--
-- A soft line break is a space in the text of a block, and a hard one is "\n". Inline HTML that documents.html doesn't read as a mark or a
-- line break becomes an "unknown" mark, and an HTML comment a "comment" mark. Tabs within the indentation of a container and punctuation
-- beyond ASCII aren't always read as CommonMark demands.
local bit = require("bit")
local documents = require("documents.document")
local document_parsing_session = require("documents.document_parsing_session")
local html = require("documents.html")
local nested_markup = require("documents.nested_markup")
local results = require("results")
local source_mapped_document = require("documents.source_mapped_document")
local source_mapped_xml = require("documents.source_mapped_xml")
local html_serializers = require("documents.html_serializer")
local markdown_interfaces = require("documents.markdown_interfaces")

local M = {}

--: local Block = documents.DocumentBlock
--: local TextBlock = documents.TextBlock
--: local Mark = documents.InlineMark
--: local ParsedDocument = source_mapped_document.ParsedDocument
-- A line without the markup of the containers that it's in, such as "> ".
-- source_start_byte: Where the text begins in the source.
-- source_end_byte: Where the line ends in the source.
-- virtual_space_count: How many spaces at the beginning of the text aren't in the source, because they are the rest of a tab.
-- is_lazy_continuation: The line continues a paragraph without the markup of its container.
--: SourceLine = { text = String, source_start_byte = Number, virtual_space_count = Number, source_end_byte = Number, is_lazy_continuation = Optional(Boolean) }
--: LinkDefinition = { destination = String, title = Optional(String) }
--: FootnoteDefinition = { lines = List(SourceLine), source_start_byte = Number, source_end_byte = Number, is_used = Boolean }
-- An HTML element with blocks, such as <details>, whose end tag hasn't been found yet. An empty line ends an HTML block (CommonMark, 4.6),
-- so the content of such an element can be Markdown, and its end tag in another HTML block.
-- start_tag_byte: the offset in the source. html_block_count: how many blocks are from the HTML block with the start tag.
--: OpenHtmlGroup = { open_element_name = String, start_tag_byte = Number, group_block = Block, group_content = List(Block), html_block_count = Number, blocks_around_group = List(Block) }
-- What a BlockRule can use.
-- add_block(block, first_line_number, last_line_number)
-- queue_inline_parsing(block, lines, syntax_context): Sets the text and the marks of the block later, when all link definitions are known.
-- parse_blocks(lines, line_prefix): Returns the blocks in a container.
-- container_blocks: The blocks of the container itself. open_html_groups: From the outermost to the innermost, which add_block adds to.
-- get_separator_start_byte(line_number): Where the empty lines before this line begin in the source, or the line if there's nothing before it.
--: BlockParser = { add_block = Function({ Block, Number, Number }, {}), queue_inline_parsing = Function({ TextBlock, List(SourceLine), String }, {}), parse_blocks = Function({ List(SourceLine), String }, { List(Block) }), parsed_document = ParsedDocument, source = String, link_definitions = Map(String, LinkDefinition), footnote_definitions = Map(String, FootnoteDefinition), line_prefix = String, ends_paragraph = Function({ SourceLine }, { Boolean }), container_blocks = List(Block), open_html_groups = List(OpenHtmlGroup), get_separator_start_byte = Function({ Number }, { Number }) }
-- parse(lines, line_number, block_parser): Returns the number of the line after the block, or nil if none of this kind begins there.
-- ends_paragraph(line): Returns whether such a block can end a paragraph without an empty line before it.
local BlockRule = {} --: is_interface(BlockRule)
function BlockRule.parse(source_lines, first_line_number, block_parser)
	--: is(source_lines, List(SourceLine))
	--: is(first_line_number, Number)
	--: is(block_parser, BlockParser)
	--: returns(Optional(Number))
end
function BlockRule.ends_paragraph(source_line)
	--: is(source_line, SourceLine)
	--: returns(Boolean)
end
--: MarkFactory = Function({ Number, Number, String }, { Optional(Mark) })
-- What an InlineRule can use. Positions are those in `text`, from 1, and an end position is the one after the end.
-- text: The whole text of the block. first_parsed_position, last_parsed_position: The part that is parsed now: all of it, or the content of a mark.
-- add_inline_text(text, start_position, end_position, is_exact, segment_context): Adds a text that stands for this part. segment_context:
-- nil for normal text, "code", or another one if the text can only be changed as a whole, such as "formula".
-- add_inline_mark(create_mark, start_position, inner_start_position, inner_end_position, end_position): Adds a mark. Its content is parsed
-- next, unless the rule adds text itself.
-- add_delimiter_run(start_position, end_position, can_open, can_close): Adds a delimiter run such as "**". They are paired when the current
-- part is parsed completely.
--: InlineParser = { text = String, add_inline_text = Function({ String, Number, Number, Boolean, Optional(String) }, {}), add_inline_mark = Function({ MarkFactory, Number, Number, Number, Number }, {}), add_delimiter_run = Function({ Number, Number, Boolean, Boolean }, {}), get_source_byte = Function({ Number }, { Number }), first_parsed_position = Number, last_parsed_position = Number, block_parser = BlockParser, can_link = Boolean }
-- trigger_characters: The rule is tried at each of these characters.
-- parse(text, position, inline_parser): Returns the position after what it parsed, or nil.
local InlineRule = {} --: is_interface(InlineRule)
InlineRule.trigger_characters = {} --: is_interface_field(InlineRule.trigger_characters, String)
function InlineRule.parse(inline_text, text_position, inline_parser)
	--: is(inline_text, String)
	--: is(text_position, Number)
	--: is(inline_parser, InlineParser)
	--: returns(Optional(Number))
end
--: MarkSerializer = Function({ Mark, String, String, nested_markup.DataLossCallback }, { Optional(nested_markup.MarkMarkup) })
-- How to write what only this kind of Markdown has.
-- serialize_mark: Returns nil for marks that are written as in other Markdown.
-- escape_syntax_characters(text): Escapes the additional syntax in a text that is already escaped for other Markdown.
local MarkdownSerializerExtension = {} --: is_interface(MarkdownSerializerExtension)
MarkdownSerializerExtension.serialize_mark = {} --: is_interface_field(MarkdownSerializerExtension.serialize_mark, MarkSerializer)
function MarkdownSerializerExtension.escape_syntax_characters(escaped_markdown_text)
	--: is(escaped_markdown_text, String)
	--: returns(String)
end
-- block_rules: Tried in this order at each line where a block can begin. The last one has to accept any line: from the
-- 60th level of nesting on, it's the only one.
-- inline_rules: Tried in this order at each of their trigger characters.
-- is_front_matter_certain: The part between two "---" lines at the beginning is always front matter. Otherwise, it has to look like it.
--: MarkdownSyntax = { block_rules = List(BlockRule), inline_rules = List(InlineRule), serializer_extension = Optional(MarkdownSerializerExtension), is_front_matter_certain = Optional(Boolean) }

M.FORMAT = { name = "Markdown", file_extension = "md" } --: is(M.FORMAT, documents.DocumentFormat)

local PUNCTUATION_PATTERN = "[!-/:-@%[\\%]^_`{-~]"

local function is_blank(line)
	--: is(line, Optional(SourceLine))
	--: returns(Boolean)
	return not line or not line.text:find("[^ \t]")
end
local function count_indentation_columns(text)
	--: is(text, String)
	--: returns(Number)
	local column_count = 0
	for whitespace in text:gmatch("[ \t]") do
		if text:sub(1, 1) ~= " " and text:sub(1, 1) ~= "\t" then break end
		column_count = whitespace == "\t" and column_count + 4 - column_count % 4 or column_count + 1
		text = text:sub(2)
	end
	return column_count
end
local function remove_indentation(line, column_count)
	--: is(line, SourceLine); is(column_count, Number)
	--: returns(SourceLine)
	local text, source_start_byte, virtual_space_count, removed_column_count = line.text, line.source_start_byte, line.virtual_space_count, 0
	while removed_column_count < column_count do
		local first_character = text:sub(1, 1)
		if first_character == " " then
			text, removed_column_count = text:sub(2), removed_column_count + 1
			if virtual_space_count > 0 then virtual_space_count = virtual_space_count - 1 else source_start_byte = source_start_byte + 1 end
		elseif first_character == "\t" then
			local width = 4 - removed_column_count % 4
			text, source_start_byte, virtual_space_count = (" "):rep(width) .. text:sub(2), source_start_byte + 1, width
		else break end
	end
	return { text = text, source_start_byte = source_start_byte, virtual_space_count = virtual_space_count, source_end_byte = line.source_end_byte }
end
-- Returns the part of the line that begins at this position of its text.
local function slice_source_line_from_position(line, position)
	--: is(line, SourceLine); is(position, Number)
	--: returns(SourceLine)
	return { text = line.text:sub(position), source_start_byte = line.source_start_byte + math.max(0, position - 1 - line.virtual_space_count), virtual_space_count = math.max(0, line.virtual_space_count - position + 1), source_end_byte = line.source_end_byte }
end
-- Returns the line without the spaces and tabs at both ends.
local function trim_source_line(line)
	--: is(line, SourceLine)
	--: returns(SourceLine)
	local trimmed_line = slice_source_line_from_position(line, line.text:find("[^ \t]") or #line.text + 1)
	trimmed_line.text = trimmed_line.text:match("^(.-)[ \t]*$") or ""
	return trimmed_line
end
M.slice_source_line_from_position, M.trim_source_line = slice_source_line_from_position, trim_source_line
local slice_line, trim_line = slice_source_line_from_position, trim_source_line
-- Removes the markers of all block quotes and lists at the beginning.
local function remove_container_markers(line)
	--: is(line, SourceLine)
	--: returns(SourceLine)
	local text, previous_text = line.text, nil
	--: is(previous_text, Optional(String))
	while text ~= previous_text do
		previous_text = text
		text = text:gsub("^ ? ? ?> ?", "")
		if not text:find("^ ? ? ?[*_%-][ *_%-]*$") then text = text:gsub("^ ? ? ?[%-+*]%s", ""):gsub("^ ? ? ?%d+[.)]%s", "") end
	end
	return { text = text, source_start_byte = line.source_start_byte, virtual_space_count = 0, source_end_byte = line.source_end_byte }
end
local function create_lazy_continuation(line)
	--: is(line, SourceLine)
	--: returns(SourceLine)
	local trimmed_line = trim_line(line)
	trimmed_line.is_lazy_continuation = true
	return trimmed_line
end
local function never_ends_paragraph()
	--: returns(Boolean)
	return false
end

local function normalize_label(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("%s+", " "):match("^ ?(.-) ?$") or ""):lower()
end

local function decode_escapes(text)
	--: is(text, String)
	--: returns(String)
	local segments = {}
	--: is(segments, List(String))
	local position = 1
	while position <= #text do
		local special_position = text:find("[\\&]", position)
		if not special_position then break end
		segments[#segments + 1] = text:sub(position, special_position - 1)
		local decoded_character, end_position = nil, special_position
		if text:sub(special_position, special_position) == "&" then decoded_character, end_position = source_mapped_xml.decode_character_reference(text, special_position, true) end
		if decoded_character then segments[#segments + 1], position = decoded_character, end_position
		elseif text:find("^\\" .. PUNCTUATION_PATTERN, special_position) then segments[#segments + 1], position = text:sub(special_position + 1, special_position + 1), special_position + 2
		else segments[#segments + 1], position = text:sub(special_position, special_position), special_position + 1 end
	end
	segments[#segments + 1] = text:sub(position)
	return table.concat(segments)
end

-- Skips brackets in code spans and tags, and escaped ones.
local function find_closing_bracket(text, bracket_position)
	--: is(text, String); is(bracket_position, Number)
	--: returns(Optional(Number))
	local depth, position = 0, bracket_position
	while true do
		local special_position = text:find("[%[%]\\`<]", position)
		if not special_position then return nil end
		local character = text:sub(special_position, special_position)
		if character == "\\" then position = special_position + 2
		elseif character == "`" then
			local backticks = text:match("^`+", special_position) or "`"
			local search_position = special_position + #backticks
			local end_position = nil
			--: is(end_position, Optional(Number))
			while not end_position do
				local run_start, run_end = text:find("`+", search_position)
				if not run_start or not run_end then break end
				if run_end - run_start + 1 == #backticks then end_position = run_end + 1 end
				search_position = run_end + 1
			end
			position = end_position or special_position + #backticks
		elseif character == "<" then position = text:match("^<%a[%w+.%-]*:?[^<>]*>()", special_position) or special_position + 1
		else
			depth = depth + (character == "[" and 1 or -1)
			if depth == 0 then return special_position end
			position = special_position + 1
		end
	end
end

local BLOCK_RULES = {}
--: is(BLOCK_RULES, Map(String, BlockRule))

local function parse_atx_heading(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local line = lines[line_number]
	if not line then return nil end
	local opening_sequence, content_position = line.text:match("^ ? ? ?(#+)()")
	if not opening_sequence or not content_position or #opening_sequence > 6 or not line.text:find("^[ \t]", content_position) and content_position <= #line.text then return nil end
	local content_line = trim_line(slice_line(line, content_position))
	content_line.text = content_line.text:gsub("[ \t]+#+$", ""):gsub("^#+$", "")
	local name, attributes_position = content_line.text:match("%s*{#([%w_:.%-]+)[^{}]*}$"), content_line.text:find("%s*{#[%w_:.%-]+[^{}]*}$")
	if name and attributes_position then content_line.text = content_line.text:sub(1, attributes_position - 1) end
	local block = { discriminator = "heading", text = "", marks = {}, level = #opening_sequence, name = name }
	--: is(block, TextBlock)
	block_parser.queue_inline_parsing(block, { content_line }, "heading")
	block_parser.add_block(block, line_number, line_number)
	return line_number + 1
end
BLOCK_RULES.atx_heading = { parse = parse_atx_heading, ends_paragraph = function(line)
	local opening_sequence, content_position = line.text:match("^ ? ? ?(#+)()")
	return opening_sequence ~= nil and content_position ~= nil and #opening_sequence <= 6 and (content_position > #line.text or line.text:find("^[ \t]", content_position) ~= nil)
end }

local function is_thematic_break(text)
	--: is(text, String)
	--: returns(Boolean)
	local marker_character = text:match("^ ? ? ?([*_%-])")
	if not marker_character then return false end
	local marker_count = 0
	for character in text:gmatch("[^ \t]") do
		if character ~= marker_character then return false end
		marker_count = marker_count + 1
	end
	return marker_count >= 3
end
local function parse_thematic_break(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local line = lines[line_number]
	if not line or not is_thematic_break(line.text) then return nil end
	block_parser.add_block({ discriminator = "thematic break" }, line_number, line_number)
	return line_number + 1
end
BLOCK_RULES.thematic_break = { parse = parse_thematic_break, ends_paragraph = function(line) return is_thematic_break(line.text) end }

local function parse_code_fence(text)
	--: is(text, String)
	local spaces, create_backtick_fence, info_string = text:match("^( ? ? ?)([`~]+)(.*)$")
	if not spaces or not create_backtick_fence or not info_string or #create_backtick_fence < 3 or create_backtick_fence:find("`~", 1, true) or create_backtick_fence:find("~`", 1, true) then return nil end
	if create_backtick_fence:sub(1, 1) == "`" and info_string:find("`", 1, true) then return nil end
	return #spaces, create_backtick_fence, info_string
end
local function create_code_block(lines, first_line_number, last_line_number, language, block_parser, column_count)
	--: is(lines, List(SourceLine)); is(first_line_number, Number); is(last_line_number, Number); is(language, Optional(String)); is(block_parser, BlockParser); is(column_count, Number)
	--: returns(TextBlock)
	local text_builder = source_mapped_document.create_text_builder(1, block_parser.parsed_document.mark_places)
	local fence_line = lines[first_line_number - 1]
	local insertion_byte = fence_line and fence_line.source_end_byte or 0
	for line_index = first_line_number, last_line_number do
		local line = lines[line_index]
		if line then
			line = remove_indentation(line, column_count)
			if line.virtual_space_count > 0 then text_builder.add_text((" "):rep(line.virtual_space_count), line.source_start_byte - 1, line.source_start_byte, false, "tab") end
			text_builder.add_text(line.text:sub(line.virtual_space_count + 1), line.source_start_byte, line.source_start_byte + #line.text - line.virtual_space_count, true, "code")
			local next_line = lines[line_index + 1]
			if line_index < last_line_number and next_line then
				local next_content_line = remove_indentation(next_line, column_count)
				text_builder.add_text("\n", line.source_end_byte, next_content_line.source_start_byte - (next_content_line.virtual_space_count > 0 and 1 or 0), next_content_line.source_start_byte == line.source_end_byte + 1 and next_content_line.virtual_space_count == 0, "code")
			end
		end
	end
	local block = { discriminator = "code", text = text_builder.get_text(), marks = text_builder.marks, language = language }
	--: is(block, TextBlock)
	block_parser.parsed_document.text_places[block] = text_builder.create_text_place("fenced", first_line_number > last_line_number and insertion_byte or nil, block_parser.line_prefix)
	return block
end
local function parse_fenced_code(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local line = lines[line_number]
	if not line then return nil end
	local indentation_columns, create_backtick_fence, info_string = parse_code_fence(line.text)
	if not indentation_columns or not create_backtick_fence or not info_string then return nil end
	local closing_line_number = line_number
	while true do
		closing_line_number = closing_line_number + 1
		local next_line = lines[closing_line_number]
		if not next_line then break end
		local closing_fence = next_line.text:match("^ ? ? ?([`~]+)[ \t]*$")
		if closing_fence and #closing_fence >= #create_backtick_fence and closing_fence == create_backtick_fence:sub(1, 1):rep(#closing_fence) then break end
	end
	local language = decode_escapes(info_string:match("^%s*(%S*)") or "")
	local braced_language = info_string:match("^%s*{%s*%.([%w_%-+]+)")
	block_parser.add_block(create_code_block(lines, line_number + 1, math.min(closing_line_number - 1, #lines), braced_language or language ~= "" and language or nil, block_parser, indentation_columns), line_number, math.min(closing_line_number, #lines))
	return closing_line_number + 1
end
BLOCK_RULES.fenced_code = { parse = parse_fenced_code, ends_paragraph = function(line) return parse_code_fence(line.text) ~= nil end }

local function parse_formula_block(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local line = lines[line_number]
	if not line or not line.text:find("^ ? ? ?%$%$[ \t]*$") then return nil end
	local closing_line_number = line_number + 1
	while true do
		local next_line = lines[closing_line_number]
		if not next_line or is_blank(next_line) then return nil end
		if next_line.text:find("^ ? ? ?%$%$[ \t]*$") then break end
		closing_line_number = closing_line_number + 1
	end
	local opening_line, closing_line = lines[line_number], lines[closing_line_number]
	if not opening_line or not closing_line then return nil end
	local source_lines = {}
	--: is(source_lines, List(String))
	for i = line_number + 1, closing_line_number - 1 do source_lines[#source_lines + 1] = (lines[i] or line).text end
	local formula_source = table.concat(source_lines, "\n")
	local text_builder = source_mapped_document.create_text_builder(1, block_parser.parsed_document.mark_places)
	text_builder.add_text(formula_source, opening_line.source_start_byte, closing_line.source_end_byte, false, "formula")
	text_builder.add_mark({ discriminator = "formula", start_byte = 0, end_byte = #formula_source, notation = "TeX", source = formula_source, is_display = true }, opening_line.source_start_byte, closing_line.source_end_byte, closing_line.source_end_byte, closing_line.source_end_byte)
	local block = { discriminator = "paragraph", text = formula_source, marks = text_builder.marks }
	--: is(block, TextBlock)
	block_parser.parsed_document.text_places[block] = text_builder.create_text_place("paragraph", nil, block_parser.line_prefix)
	block_parser.add_block(block, line_number, closing_line_number)
	return closing_line_number + 1
end
BLOCK_RULES.formula_block = { parse = parse_formula_block, ends_paragraph = function(line) return line.text:find("^ ? ? ?%$%$[ \t]*$") ~= nil end }

local function parse_block_quote(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local content_lines, next_line_number = {}, line_number
	--: is(content_lines, List(SourceLine))
	while true do
		local line = lines[next_line_number]
		if not line then break end
		local content_position = line.text:match("^ ? ? ?>()")
		if content_position then
			local content_line = slice_line(line, content_position)
			if content_line.text:find("^[ \t]") then content_line = remove_indentation(content_line, 1) end
			content_lines[#content_lines + 1] = content_line
		else
			-- A line without "> " can continue a paragraph in the quote.
			local previous_line = content_lines[#content_lines]
			if is_blank(line) or not previous_line or block_parser.ends_paragraph(line) then break end
			previous_line = remove_container_markers(previous_line)
			if is_blank(previous_line) or block_parser.ends_paragraph(previous_line) or count_indentation_columns(previous_line.text) >= 4 then break end
			content_lines[#content_lines + 1] = create_lazy_continuation(line)
		end
		next_line_number = next_line_number + 1
	end
	if next_line_number == line_number then return nil end
	block_parser.add_block({ discriminator = "quote", blocks = block_parser.parse_blocks(content_lines, block_parser.line_prefix .. "> ") }, line_number, next_line_number - 1)
	return next_line_number
end
BLOCK_RULES.block_quote = { parse = parse_block_quote, ends_paragraph = function(line) return line.text:find("^ ? ? ?>") ~= nil end }

--: Marker = { sign = String, number = Optional(Number), width = Number, is_empty = Boolean }
local function parse_list_marker(text)
	--: is(text, String)
	--: returns(Optional(Marker))
	local spaces, number_digits, marker_character, content_position = text:match("^( ? ? ?)(%d*)([%-+*.)])()")
	if not spaces or not number_digits or not marker_character or not content_position then return nil end
	if (number_digits == "") == (marker_character == "." or marker_character == ")") or #number_digits > 9 then return nil end
	local text_after_marker = text:sub(content_position)
	if text_after_marker ~= "" and not text_after_marker:find("^[ \t]") or is_thematic_break(text) then return nil end
	local is_empty = not text_after_marker:find("[^ \t]")
	local space_count = count_indentation_columns(text_after_marker)
	if is_empty or space_count > 4 then space_count = 1 end
	return { sign = marker_character, number = tonumber(number_digits), width = #spaces + #number_digits + 1 + space_count, is_empty = is_empty }
end
local function parse_list(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local first_line = lines[line_number]
	local first_marker = first_line and parse_list_marker(first_line.text)
	if not first_line or not first_marker or first_line.is_lazy_continuation then return nil end
	local items, next_line_number, last_line_number = {}, line_number, line_number
	--: is(items, List(documents.ListItem))
	while true do
		local line = lines[next_line_number]
		local marker = line and parse_list_marker(line.text)
		if not line or not marker or marker.sign ~= first_marker.sign then break end
		local content_position = line.text:match("^ ? ? ?%d*[%-+*.)]()")
		local first_item_line = slice_line(line, content_position or 1)
		if first_item_line.text:find("[^ \t]") then first_item_line = remove_indentation(first_item_line, marker.width - (content_position or 1) + 1) else
			local empty_line = { text = "", source_start_byte = line.source_end_byte, virtual_space_count = 0, source_end_byte = line.source_end_byte } --: is(empty_line, SourceLine)
			first_item_line = empty_line
		end
		local item_lines = { first_item_line }
		--: is(item_lines, List(SourceLine))
		next_line_number, last_line_number = next_line_number + 1, next_line_number
		local trailing_blank_count = 0
		while true do
			local next_line = lines[next_line_number]
			if not next_line then break end
			if is_blank(next_line) then
				-- An item can begin with at most one empty line.
				if marker.is_empty and #item_lines == 1 then
					while lines[next_line_number] and is_blank(lines[next_line_number]) do next_line_number = next_line_number + 1 end
					break
				end
				trailing_blank_count = trailing_blank_count + 1
				item_lines[#item_lines + 1] = { text = "", source_start_byte = next_line.source_end_byte, virtual_space_count = 0, source_end_byte = next_line.source_end_byte }
			elseif count_indentation_columns(next_line.text) >= marker.width then
				item_lines[#item_lines + 1] = remove_indentation(next_line, marker.width)
				trailing_blank_count, last_line_number = 0, next_line_number
			else
				local previous_line = item_lines[#item_lines]
				if trailing_blank_count > 0 or not previous_line or parse_list_marker(next_line.text) and not next_line.is_lazy_continuation or block_parser.ends_paragraph(next_line) then break end
				previous_line = remove_container_markers(previous_line)
				if is_blank(previous_line) or block_parser.ends_paragraph(previous_line) or count_indentation_columns(previous_line.text) >= 4 then break end
				item_lines[#item_lines + 1] = create_lazy_continuation(next_line)
				last_line_number = next_line_number
			end
			next_line_number = next_line_number + 1
		end
		for _ = 1, trailing_blank_count do table.remove(item_lines) end
		local is_checked, first_content_line = nil, item_lines[1]
		--: is(is_checked, Optional(Boolean))
		if first_content_line then
			local checkbox_state = first_content_line.text:match("^%[([ xX])%][ \t]")
			if checkbox_state then
				is_checked = checkbox_state ~= " "
				item_lines[1] = slice_line(first_content_line, 5)
			end
		end
		items[#items + 1] = { blocks = block_parser.parse_blocks(item_lines, block_parser.line_prefix .. (" "):rep(marker.width)), is_checked = is_checked }
	end
	block_parser.add_block({ discriminator = "list", items = items, is_ordered = first_marker.number ~= nil, first_item_number = first_marker.number or 1 }, line_number, last_line_number)
	return last_line_number + 1
end
BLOCK_RULES.list = { parse = parse_list, ends_paragraph = function(line)
	local marker = parse_list_marker(line.text)
	return marker ~= nil and not marker.is_empty and (marker.number or 1) == 1
end }

local function parse_indented_code(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local line = lines[line_number]
	if not line or is_blank(line) or count_indentation_columns(line.text) < 4 then return nil end
	local last_line_number, next_line_number = line_number, line_number + 1
	while true do
		local next_line = lines[next_line_number]
		if not next_line then break end
		if count_indentation_columns(next_line.text) >= 4 and not is_blank(next_line) then last_line_number = next_line_number elseif not is_blank(next_line) then break end
		next_line_number = next_line_number + 1
	end
	block_parser.add_block(create_code_block(lines, line_number, last_line_number, nil, block_parser, 4), line_number, last_line_number)
	return last_line_number + 1
end
BLOCK_RULES.indented_code = { parse = parse_indented_code, ends_paragraph = never_ends_paragraph }

local HTML_BLOCK_ELEMENTS = {}
--: is(HTML_BLOCK_ELEMENTS, Set(String))
for element_name in ("address article aside base basefont blockquote body caption center col colgroup dd details dialog dir div dl dt fieldset figcaption figure footer form frame frameset h1 h2 h3 h4 h5 h6 head header hr html iframe legend li link main menu menuitem " ..
	"nav noframes ol optgroup option p param search section summary table tbody td tfoot th thead title tr track ul"):gmatch("%S+") do HTML_BLOCK_ELEMENTS[element_name] = true end
-- Returns the pattern that ends an HTML block, or "" if an empty line does, and whether the block can interrupt a paragraph
-- (CommonMark, 4.6).
local function get_html_block_end(text)
	--: is(text, String)
	--: returns(Optional(String), Boolean)
	local html_text = text:match("^ ? ? ?(<.*)$")
	if not html_text then return nil, false end
	local lowercase_text = html_text:lower()
	local raw_text_element = lowercase_text:match("^<(%a+)[%s>]") or lowercase_text:match("^<(%a+)$")
	if raw_text_element and (raw_text_element == "script" or raw_text_element == "pre" or raw_text_element == "style" or raw_text_element == "textarea") then return "</" .. raw_text_element .. ">", true end
	if html_text:find("^<!%-%-") then return "%-%->", true end
	if html_text:find("^<%?") then return "%?>", true end
	if html_text:find("^<!%a") then return ">", true end
	if html_text:find("^<!%[CDATA%[") then return "%]%]>", true end
	local name = lowercase_text:match("^</?([%a][%w%-]*)[%s/>]") or lowercase_text:match("^</?([%a][%w%-]*)$")
	if name and HTML_BLOCK_ELEMENTS[name] then return "", true end
	if html_text:find("^<%a[%w%-]*[^<>]*>[ \t]*$") or html_text:find("^</%a[%w%-]*%s*>[ \t]*$") then
		if html_text:find("^<%a[%w%-]*%s*/?>") or html_text:find("^</") or html_text:find("^<%a[%w%-]*%s+[%a_:][^<>]*>") then return "", false end
	end
	return nil, false
end
local function get_group_content(block)
	--: is(block, Block)
	--: returns(Optional(List(Block)))
	if block.discriminator == "group" then return block.blocks elseif block.discriminator == "quote" then return block.blocks else return nil end
end

-- Adds the blocks of an HTML block to open_html_groups or to container_blocks. html_document was read from html_source, in which
-- only the HTML block and the start tags of open_html_groups aren't blank. So its first block stands for the outermost open group, the
-- first block in that for the next one, and so on. An element without an end tag reaches to the end of html_source.
local function add_html_blocks(html_document, html_source, open_html_groups, container_blocks, parsed_document)
	--: is(html_document, ParsedDocument); is(html_source, String); is(open_html_groups, List(OpenHtmlGroup)); is(container_blocks, List(Block)); is(parsed_document, ParsedDocument)
	--: returns()
	local block_places, html_end_byte = html_document.block_places, #html_source
	local function add_new_blocks(html_blocks, first_index)
		--: is(html_blocks, List(Block)); is(first_index, Number)
		--: returns()
		if #html_blocks < first_index then return end
		local innermost_group = open_html_groups[#open_html_groups]
		local blocks_around_group = innermost_group and innermost_group.group_content or container_blocks
		for i = first_index, #html_blocks do blocks_around_group[#blocks_around_group + 1] = html_blocks[i] end
		local last_block = html_blocks[#html_blocks]
		while last_block do
			local block_place, group_content = block_places[last_block], get_group_content(last_block)
			if not block_place or not group_content or block_place.source_end_byte < html_end_byte then return end
			local start_tag_byte, element_name = html_source:match("^%s*()<([^%s/>]+)", block_place.source_start_byte + 1)
			if not start_tag_byte or not element_name then return end
			open_html_groups[#open_html_groups + 1] = { open_element_name = element_name, start_tag_byte = start_tag_byte - 1, group_block = last_block, group_content = group_content, html_block_count = #group_content, blocks_around_group = blocks_around_group }
			last_block, blocks_around_group = group_content[#group_content], group_content
		end
	end
	local function add_blocks_at_depth(html_blocks, depth)
		--: is(html_blocks, List(Block)); is(depth, Number)
		--: returns()
		local open_group, repeated_group = open_html_groups[depth], html_blocks[1]
		if not open_group or not repeated_group then return add_new_blocks(html_blocks, 1) end
		add_blocks_at_depth(get_group_content(repeated_group) or {}, depth + 1)
		local repeated_place = block_places[repeated_group]
		block_places[repeated_group] = nil
		if not repeated_place or repeated_place.source_end_byte == html_end_byte then return end
		while #open_html_groups >= depth do table.remove(open_html_groups) end
		local group_place = parsed_document.block_places[open_group.group_block]
		if group_place then group_place.source_end_byte = repeated_place.source_end_byte end
		add_new_blocks(html_blocks, 2)
	end
	add_blocks_at_depth(html_document.blocks, 1)
end

-- Without an end tag, only the HTML block with the start tag is in the group.
local function empty_open_html_groups(open_html_groups)
	--: is(open_html_groups, List(OpenHtmlGroup))
	--: returns()
	for depth = #open_html_groups, 1, -1 do
		local open_group = open_html_groups[depth]
		if open_group then
			local group_content, blocks_around_group = open_group.group_content, open_group.blocks_around_group
			for i = open_group.html_block_count + 1, #group_content do blocks_around_group[#blocks_around_group + 1] = group_content[i] end
			while #group_content > open_group.html_block_count do table.remove(group_content) end
		end
	end
end

local function parse_html_block(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local line = lines[line_number]
	local end_pattern = line and get_html_block_end(line.text)
	if not line or not end_pattern then return nil end
	local last_line_number = line_number
	while true do
		local next_line = lines[last_line_number]
		if not next_line then last_line_number = last_line_number - 1 break end
		if end_pattern == "" and is_blank(next_line) then last_line_number = last_line_number - 1 break end
		if end_pattern ~= "" and next_line.text:lower():find(end_pattern) then break end
		last_line_number = last_line_number + 1
	end
	local last_line = lines[last_line_number]
	if not last_line then return line_number + 1 end
	local text = block_parser.source:sub(line.source_start_byte + 1, last_line.source_end_byte)
	if text:find("^%s*<!%-%-.*%-%->%s*$") then return last_line_number + 1 end
	-- In a quote, the "> " of each line would be read as part of the HTML.
	if block_parser.line_prefix:find(">", 1, true) and last_line_number > line_number then
		block_parser.add_block({ discriminator = "unknown", description = "HTML" }, line_number, last_line_number)
		return last_line_number + 1
	end
	local html_document = source_mapped_document.create_parsed_document()
	-- The offsets in this text are those in the source. The line break at the end tells elements that end there from those without an end tag.
	local open_html_groups, text_segments, blank_start_byte = block_parser.open_html_groups, {}, 0
	--: is(text_segments, List(String))
	for _, open_group in ipairs(open_html_groups) do
		text_segments[#text_segments + 1] = (" "):rep(open_group.start_tag_byte - blank_start_byte) .. "<" .. open_group.open_element_name .. ">"
		blank_start_byte = open_group.start_tag_byte + #open_group.open_element_name + 2
	end
	text_segments[#text_segments + 1] = (" "):rep(line.source_start_byte - blank_start_byte) .. text .. "\n"
	local html_source = table.concat(text_segments)
	html.add_page(html_document, 1, html_source, false)
	local parsed_document, html_blocks = block_parser.parsed_document, html_document.blocks
	local last_block = html_blocks[#html_blocks]
	local last_place = last_block and get_group_content(last_block) and html_document.block_places[last_block]
	if #open_html_groups > 0 or last_place and last_place.source_end_byte == #html_source then
		add_html_blocks(html_document, html_source, open_html_groups, block_parser.container_blocks, parsed_document)
	elseif #html_blocks == 1 and last_block then block_parser.add_block(last_block, line_number, last_line_number)
	elseif #html_blocks > 1 then block_parser.add_block({ discriminator = "group", group_role = "HTML", blocks = html_blocks }, line_number, last_line_number) end
	local separator_start_byte = block_parser.get_separator_start_byte(line_number)
	for block, text_place in pairs(html_document.text_places) do parsed_document.text_places[block] = text_place end
	for mark, mark_place in pairs(html_document.mark_places) do parsed_document.mark_places[mark] = mark_place end
	for block, block_place in pairs(html_document.block_places) do
		if block_place.source_start_byte < separator_start_byte then block_place.source_start_byte, block_place.line_prefix = separator_start_byte, block_parser.line_prefix end
		block_place.source_end_byte = math.min(block_place.source_end_byte, last_line.source_end_byte)
		parsed_document.block_places[block] = block_place
	end
	return last_line_number + 1
end
BLOCK_RULES.html_block = { parse = parse_html_block, ends_paragraph = function(line)
	local _, ends_paragraph = get_html_block_end(line.text)
	return ends_paragraph
end }

-- Returns the content if the whole text is in quotes or parentheses.
local function get_quoted_text(text)
	--: is(text, String)
	--: returns(Optional(String))
	local opening_quote, quoted_text, closing_quote = text:match("^([\"'(])(.*)([\"')])$")
	if not opening_quote or not quoted_text or not closing_quote or closing_quote ~= (opening_quote == "(" and ")" or opening_quote) or quoted_text:gsub("\\.", ""):find(closing_quote, 1, true) then return nil end
	return quoted_text
end

local function parse_link_definition(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local line = lines[line_number]
	if not line then return nil end
	local bracket_position = line.text:match("^ ? ? ?()%[")
	local closing_position = bracket_position and find_closing_bracket(line.text, bracket_position)
	if not bracket_position or not closing_position then return nil end
	local label, text_after_label = line.text:sub(bracket_position + 1, closing_position - 1), line.text:match("^:[ \t]*(.-)[ \t]*$", closing_position + 1)
	if not text_after_label or not label:find("%S") or label:find("^%^") then return nil end
	local next_line = lines[line_number + 1]
	local last_line_number = line_number
	if text_after_label == "" and next_line and not is_blank(next_line) then text_after_label, last_line_number = trim_line(next_line).text, line_number + 1 end
	local destination, text_after_destination = text_after_label:match("^<([^<>]*)>(.*)$")
	if not destination then destination, text_after_destination = text_after_label:match("^(%S+)(.*)$") end
	if not destination or not text_after_destination then return nil end
	local title = get_quoted_text(text_after_destination:match("^%s+(.*)$") or "")
	if text_after_destination ~= "" and not title then return nil end
	next_line = lines[last_line_number + 1]
	if text_after_destination == "" and next_line then
		title = get_quoted_text(trim_line(next_line).text)
		if title then last_line_number = last_line_number + 1 end
	end
	local normalized_label = normalize_label(label)
	if not block_parser.link_definitions[normalized_label] then block_parser.link_definitions[normalized_label] = { destination = decode_escapes(destination), title = title and decode_escapes(title) } end
	return last_line_number + 1
end
BLOCK_RULES.link_definition = { parse = parse_link_definition, ends_paragraph = never_ends_paragraph }

local function parse_footnote_definition(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local line = lines[line_number]
	local label, content_position = (line and line.text or ""):match("^ ? ? ?%[%^([^%]%s]+)%]:[ \t]*()")
	if not line or not label or not content_position then return nil end
	local content_lines, next_line_number, last_line_number = { slice_line(line, content_position) }, line_number + 1, line_number
	--: is(content_lines, List(SourceLine))
	while true do
		local next_line = lines[next_line_number]
		if not next_line then break end
		if is_blank(next_line) then content_lines[#content_lines + 1] = { text = "", source_start_byte = next_line.source_end_byte, virtual_space_count = 0, source_end_byte = next_line.source_end_byte }
		elseif count_indentation_columns(next_line.text) >= 4 then
			content_lines[#content_lines + 1] = remove_indentation(next_line, 4)
			last_line_number = next_line_number
		elseif is_blank(lines[next_line_number - 1]) or block_parser.ends_paragraph(next_line) or next_line.text:find("^ ? ? ?%[%^?[^%]]+%]:") then break
		else
			content_lines[#content_lines + 1] = trim_line(next_line)
			last_line_number = next_line_number
		end
		next_line_number = next_line_number + 1
	end
	while #content_lines > last_line_number - line_number + 1 do table.remove(content_lines) end
	local last_line = lines[last_line_number]
	local source_start_byte = line.source_start_byte
	-- The definition includes the whitespace before it.
	while source_start_byte > 0 and block_parser.source:find("^%s", source_start_byte) do source_start_byte = source_start_byte - 1 end
	if not block_parser.footnote_definitions[label] then block_parser.footnote_definitions[label] = { lines = content_lines, source_start_byte = source_start_byte, source_end_byte = last_line and last_line.source_end_byte or line.source_end_byte, is_used = false } end
	return last_line_number + 1
end
BLOCK_RULES.footnote_definition = { parse = parse_footnote_definition, ends_paragraph = function(line) return line.text:find("^ ? ? ?%[%^[^%]%s]+%]:") ~= nil end }

local function split_table_row(line)
	--: is(line, SourceLine)
	--: returns(List(SourceLine))
	local row_line, cells = trim_line(line), {}
	--: is(cells, List(SourceLine))
	if row_line.text:sub(1, 1) == "|" then row_line = slice_line(row_line, 2) end
	local cell_position, search_position = 1, 1
	while true do
		local special_position = row_line.text:find("[|\\]", search_position)
		if not special_position then break end
		if row_line.text:sub(special_position, special_position) == "\\" then search_position = special_position + 2
		else
			local cell = slice_line(row_line, cell_position)
			cell.text = cell.text:sub(1, special_position - cell_position)
			cells[#cells + 1] = trim_line(cell)
			cell_position, search_position = special_position + 1, special_position + 1
		end
	end
	if cell_position <= #row_line.text then cells[#cells + 1] = trim_line(slice_line(row_line, cell_position)) end
	return cells
end
local function parse_table(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Optional(Number))
	local header_line, delimiter_line = lines[line_number], lines[line_number + 1]
	if not header_line or not delimiter_line or not header_line.text:find("|", 1, true) or not delimiter_line.text:find("^[ \t|:%-]+$") or not delimiter_line.text:find("-", 1, true) then return nil end
	local column_count = #split_table_row(header_line)
	local delimiter_cells = split_table_row(delimiter_line)
	if #delimiter_cells ~= column_count then return nil end
	local alignments = {} --: is(alignments, Map(Number, String))
	for i, delimiter_cell in ipairs(delimiter_cells) do
		if not delimiter_cell.text:find("^:?%-+:?$") then return nil end
		local is_left_flanking, is_right_flanking = delimiter_cell.text:sub(1, 1) == ":", delimiter_cell.text:sub(-1) == ":"
		alignments[i] = is_left_flanking and is_right_flanking and "center" or is_left_flanking and "left" or is_right_flanking and "right" or nil
	end
	local rows, next_line_number = {}, line_number
	--: is(rows, List(List(documents.DocumentTableCell)))
	while true do
		local line = lines[next_line_number]
		if not line or is_blank(line) or next_line_number > line_number and block_parser.ends_paragraph(line) then break end
		if next_line_number ~= line_number + 1 then
			local cell_lines, row = split_table_row(line), {}
			--: is(row, List(documents.DocumentTableCell))
			for i = 1, column_count do
				local block = { discriminator = "paragraph", text = "", marks = {} }
				--: is(block, TextBlock)
				local cell_line = cell_lines[i]
				if cell_line then block_parser.queue_inline_parsing(block, { cell_line }, "cell") end
				row[i] = { blocks = cell_line and cell_line.text ~= "" and { block } or {}, is_header = next_line_number == line_number, align = alignments[i], column_span = 1, row_span = 1 }
			end
			rows[#rows + 1] = row
		end
		next_line_number = next_line_number + 1
	end
	block_parser.add_block({ discriminator = "table", rows = rows }, line_number, next_line_number - 1)
	return next_line_number
end
BLOCK_RULES.table = { parse = parse_table, ends_paragraph = never_ends_paragraph }

local function parse_paragraph(lines, line_number, block_parser)
	--: is(lines, List(SourceLine)); is(block_parser, BlockParser)
	--: returns(Number)
	local content_lines, next_line_number, level = {}, line_number, nil
	--: is(content_lines, List(SourceLine)); is(level, Optional(Number))
	while true do
		local line = lines[next_line_number]
		if not line or is_blank(line) then break end
		if next_line_number > line_number and not line.is_lazy_continuation then
			local underline_character = line.text:match("^ ? ? ?([=%-])[=%-]*[ \t]*$")
			if underline_character and line.text:find("^ ? ? ?" .. (underline_character == "=" and "=+" or "%-+") .. "[ \t]*$") then
				level = underline_character == "=" and 1 or 2
				next_line_number = next_line_number + 1
				break
			end
			if block_parser.ends_paragraph(line) then break end
		end
		local content_line = slice_line(line, line.text:find("[^ \t]") or 1)
		content_lines[#content_lines + 1] = content_line
		next_line_number = next_line_number + 1
	end
	local last_content_line = content_lines[#content_lines]
	if last_content_line then last_content_line.text = last_content_line.text:match("^(.-)[ \t]*$") or "" end
	local block = { discriminator = "paragraph", text = "", marks = {} }
	--: is(block, TextBlock)
	if level then block = { discriminator = "heading", text = "", marks = {}, level = level, name = nil } end
	block_parser.queue_inline_parsing(block, content_lines, level and "heading" or "paragraph")
	block_parser.add_block(block, line_number, next_line_number - 1)
	return next_line_number
end
BLOCK_RULES.paragraph = { parse = parse_paragraph, ends_paragraph = never_ends_paragraph }

local function is_word_character(character)
	--: is(character, String)
	--: returns(Boolean)
	return character ~= "" and not character:find("%s") and not character:find("^" .. PUNCTUATION_PATTERN)
end

local function parse_backslash_escape(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Optional(Number))
	local following_character = text:sub(position + 1, position + 1)
	if following_character == "\n" then
		local next_position = text:match("^[ ]*()", position + 2) or position + 2
		inline_parser.add_inline_text("\n", position, next_position, false)
		return next_position
	end
	if not following_character:find("^" .. PUNCTUATION_PATTERN) then return nil end
	inline_parser.add_inline_text(following_character, position, position + 2, false)
	return position + 2
end

function M.parse_line_break(text, position, inline_parser)
	--: is(text, String); is(position, Number); is(inline_parser, InlineParser)
	--: returns(Optional(Number))
	-- Two or more spaces before the line break make it a hard one.
	local whitespace_position, next_position = text:match("^()[ ]*\n[ ]*()", position)
	if not whitespace_position or not next_position then return nil end
	inline_parser.add_inline_text(text:find("^  +\n", position) and "\n" or " ", position, next_position, false)
	return next_position
end

local function parse_character_reference(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Optional(Number))
	local decoded_character, next_position = source_mapped_xml.decode_character_reference(text, position, true)
	if not decoded_character then return nil end
	inline_parser.add_inline_text(decoded_character, position, next_position, false)
	return next_position
end

local function parse_code_span(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Number)
	local opening_backticks = text:match("^`+", position) or ""
	local content_position, search_position = position + #opening_backticks, position + #opening_backticks
	while true do
		local run_start, run_end = text:find("`+", search_position)
		if not run_start or not run_end then
			inline_parser.add_inline_text(opening_backticks, position, position + #opening_backticks, true)
			return position + #opening_backticks
		end
		if run_end - run_start + 1 == #opening_backticks then
			local content_end_position = run_start
			local content = text:sub(content_position, content_end_position - 1)
			if content:find("^[ \n]") and content:find("[ \n]$") and content:find("[^ \n]") then content_position, content_end_position = content_position + 1, content_end_position - 1 end
			inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "code", start_byte = start_byte, end_byte = end_byte } end, position, content_position, content_end_position, run_end + 1)
			-- The text that a rule adds after a mark is the content of the mark.
			local line_position = content_position
			while line_position < content_end_position do
				local newline_position = text:find("\n", line_position, true)
				if not newline_position or newline_position >= content_end_position then newline_position = content_end_position end
				if newline_position > line_position then inline_parser.add_inline_text(text:sub(line_position, newline_position - 1), line_position, newline_position, true, "code") end
				if newline_position < content_end_position then inline_parser.add_inline_text(" ", newline_position, newline_position + 1, false) end
				line_position = newline_position + 1
			end
			return run_end + 1
		end
		search_position = run_end + 1
	end
end

local function parse_autolink(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Optional(Number))
	local uri = text:match("^<(%a[%w+.%-]+:[^%s<>]*)>", position)
	local email_address = not uri and text:match("^<([%w.!#$%%&'*+/=?^_`{|}~%-]+@[%w.%-]+)>", position)
	local address = uri or email_address
	if not address then return nil end
	inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "link", start_byte = start_byte, end_byte = end_byte, destination = (email_address and "mailto:" or "") .. address, title = nil } end, position, position + 1, position + 1 + #address, position + #address + 2)
	inline_parser.add_inline_text(address, position + 1, position + 1 + #address, true, "address")
	return position + #address + 2
end

local function parse_raw_html(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Optional(Number))
	local comment, comment_end_position = text:match("^<!%-%-(.-)%-%->()", position)
	if comment and comment_end_position then
		inline_parser.add_inline_mark(function(start_byte) return { discriminator = "comment", start_byte = start_byte, end_byte = start_byte, author_name = nil, text = comment:match("^%s*(.-)%s*$") or "" } end, position, comment_end_position, comment_end_position, comment_end_position)
		return comment_end_position
	end
	local name, next_position = text:match("^<(%a[%w%-]*)%s*/?>()", position)
	if not name then
		-- The value of an attribute can contain ">".
		local element_name, attribute_position = text:match("^<(%a[%w%-]*)()%s+[%a_:]", position)
		while element_name and attribute_position do
			local attribute_end_position = text:match("^%s+[%a_:][%w_.:%-]*%s*=%s*\"[^\"]*\"()", attribute_position) or text:match("^%s+[%a_:][%w_.:%-]*%s*=%s*'[^']*'()", attribute_position) or text:match("^%s+[%a_:][%w_.:%-]*%s*=%s*[^%s\"'=<>`]+()", attribute_position)
				or text:match("^%s+[%a_:][%w_.:%-]*()", attribute_position)
			if attribute_end_position then attribute_position = attribute_end_position
			else
				next_position = text:match("^%s*/?>()", attribute_position)
				if next_position then name = element_name end
				break
			end
		end
	end
	if name and next_position then
		local lowercase_name = name:lower()
		local start_tag = text:sub(position, next_position - 1)
		local end_tag_position = text:lower():find("</" .. lowercase_name .. ">", next_position, true)
		local root = source_mapped_xml.parse(start_tag, "HTML")
		local element = root and source_mapped_xml.list_child_elements(root, nil)[1]
		if lowercase_name == "br" then
			local line_end_position = text:match("^\n()", next_position) or next_position
			inline_parser.add_inline_text("\n", position, line_end_position, false)
			return line_end_position
		end
		if lowercase_name == "img" and element then
			local html_document = source_mapped_document.create_parsed_document()
			html.add_page(html_document, 1, start_tag, false)
			local html_block = html_document.blocks[1]
			local html_text_block = html_block and documents.text_block_from_block(html_block)
			local html_mark = html_text_block and html_text_block.marks[1]
			if html_text_block and html_mark then
				inline_parser.add_inline_mark(function(start_byte, end_byte)
					html_mark.start_byte, html_mark.end_byte = start_byte, end_byte
					return html_mark
				end, position, next_position, next_position, next_position)
				if html_text_block.text ~= "" then inline_parser.add_inline_text(html_text_block.text, position, next_position, false, "picture") end
				return next_position
			end
		end
		if end_tag_position and element then
			local attributes = element.attributes
			local create_mark = nil
			--: is(create_mark, Optional(MarkFactory))
			-- html.add_page determines the mark for this element. The "x" shows whether the element keeps its text as it is.
			local html_document = source_mapped_document.create_parsed_document()
			html.add_page(html_document, 1, start_tag .. "x</" .. lowercase_name .. ">", false)
			local html_block = html_document.blocks[1]
			local html_text_block = html_block and documents.text_block_from_block(html_block)
			local html_mark = html_text_block and html_text_block.marks[1]
			if html_mark and (html_mark.discriminator ~= "link" or inline_parser.can_link) and html_text_block and html_text_block.text == "x" and attributes then
				create_mark = function(start_byte, end_byte)
					html_mark.start_byte, html_mark.end_byte = start_byte, end_byte
					return html_mark
				end
				inline_parser.add_inline_mark(create_mark, position, next_position, end_tag_position, end_tag_position + #lowercase_name + 3)
				return end_tag_position + #lowercase_name + 3
			end
		end
	end
	next_position = next_position or text:match("^</%a[%w%-]*%s*>()", position) or text:match("^<%?.-%?>()", position) or text:match("^<!%a[^>]*>()", position)
	if not next_position then return nil end
	local raw_html = text:sub(position, next_position - 1)
	inline_parser.add_inline_mark(function(start_byte) return { discriminator = "unknown", start_byte = start_byte, end_byte = start_byte, description = "HTML: " .. raw_html } end, position, next_position, next_position, next_position)
	return next_position
end

-- Returns the destination and title that follow the closing bracket or that the label refers to, and the position after them.
local function parse_link_target(text, opening_position, closing_position, block_parser)
	--: is(text, String); is(opening_position, Number); is(closing_position, Number); is(block_parser, BlockParser)
	--: returns(Optional(LinkDefinition), Number)
	if text:sub(closing_position + 1, closing_position + 1) == "(" then
		local destination_position = text:match("^[ \n\t]*()", closing_position + 2) or closing_position + 2
		local destination, next_position = nil, nil
		--: is(destination, Optional(String)); is(next_position, Optional(Number))
		if text:sub(destination_position, destination_position) == "<" then
			local search_position = destination_position + 1
			while true do
				local character = text:sub(search_position, search_position)
				if character == "" or character == "<" or character == "\n" then break end
				if character == ">" then
					destination, next_position = text:sub(destination_position + 1, search_position - 1), search_position + 1
					break
				end
				search_position = search_position + (character == "\\" and 2 or 1)
			end
		else
			local depth, search_position = 0, destination_position
			while true do
				local character = text:sub(search_position, search_position)
				if character == "" or character:find("[%s%c]") then break end
				if character == "\\" and text:find("^" .. PUNCTUATION_PATTERN, search_position + 1) then search_position = search_position + 1
				elseif character == "(" then depth = depth + 1
				elseif character == ")" then
					if depth == 0 then break end
					depth = depth - 1
				end
				search_position = search_position + 1
			end
			destination, next_position = depth == 0 and text:sub(destination_position, search_position - 1) or nil, search_position
		end
		if destination and next_position then
			local title, title_end_position = nil, nil
			--: is(title, Optional(String)); is(title_end_position, Optional(Number))
			local title_position = text:match("^[ \n\t]+()", next_position)
			if title_position then
				local opening_quote = text:sub(title_position, title_position)
				local closing_quote = opening_quote == "(" and ")" or opening_quote
				if opening_quote == '"' or opening_quote == "'" or opening_quote == "(" then
					local search_position = title_position + 1
					while true do
						local character = text:sub(search_position, search_position)
						if character == "" then break end
						if character == closing_quote then
							title, title_end_position = decode_escapes(text:sub(title_position + 1, search_position - 1)), search_position + 1
							break
						end
						search_position = search_position + (character == "\\" and 2 or 1)
					end
				end
			end
			local end_position = text:match("^[ \n\t]*%)()", title_end_position or next_position)
			if end_position then return { destination = decode_escapes(destination), title = title }, end_position end
		end
	end
	local label, end_position = nil, closing_position + 1
	--: is(label, Optional(String)); is(end_position, Number)
	if text:sub(closing_position + 1, closing_position + 1) == "[" then
		local label_end_position = text:find("]", closing_position + 1, true)
		if label_end_position then label, end_position = text:sub(closing_position + 2, label_end_position - 1), label_end_position + 1 end
	end
	if not label or label == "" then label = text:sub(opening_position + 1, closing_position - 1) end
	local link_definition = block_parser.link_definitions[normalize_label(label)]
	if not link_definition then return nil, closing_position end
	return link_definition, end_position
end

local function parse_cited_sources(bracketed_text)
	--: is(bracketed_text, String)
	--: returns(Optional(List(documents.CitedSource)))
	local cited_sources = {}
	--: is(cited_sources, List(documents.CitedSource))
	for source_text in (bracketed_text .. ";"):gmatch("([^;]*);") do
		local prefix, citation_key, text_after_key = source_text:match("^(.-)%-?@([%w_][%w_:.#$%%&%-+?<>~/]*)(.*)$")
		if not prefix or not citation_key or not text_after_key or prefix:find("%w$") then return nil end
		local trailing_punctuation = citation_key:match("[:.#$%%&%-+?<>~/]*$") or ""
		cited_sources[#cited_sources + 1] = { key = citation_key:sub(1, #citation_key - #trailing_punctuation), prefix = prefix:match("^%s*(.-)%s*$") or "", suffix = (trailing_punctuation .. text_after_key):match("^,?%s*(.-)%s*$") or "" }
	end
	return cited_sources
end
local function parse_citation(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Optional(Number))
	local closing_position = find_closing_bracket(text, position)
	if not closing_position then return nil end
	local cited_sources = text:find("@", position, true) and parse_cited_sources(text:sub(position + 1, closing_position - 1))
	if not cited_sources or text:find("^[%(%[]", closing_position + 1) then return nil end
	inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "citation", start_byte = start_byte, end_byte = end_byte, cited_sources = cited_sources } end, position, closing_position + 1, closing_position + 1, closing_position + 1)
	local citation_text = text:sub(position, closing_position):gsub("\n", " ")
	inline_parser.add_inline_text(citation_text, position, closing_position + 1, false, "citation")
	return closing_position + 1
end

local function parse_footnote_reference(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Optional(Number))
	local label, next_position = text:match("^%[%^([^%]%s]+)%]()", position)
	local footnote_definition = label and inline_parser.block_parser.footnote_definitions[label]
	if not footnote_definition or not next_position or footnote_definition.is_used then return nil end
	footnote_definition.is_used = true
	local blocks, parsed_document = inline_parser.block_parser.parse_blocks(footnote_definition.lines, inline_parser.block_parser.line_prefix .. "    "), inline_parser.block_parser.parsed_document
	inline_parser.add_inline_mark(function(start_byte)
		local mark = { discriminator = "footnote", start_byte = start_byte, end_byte = start_byte, blocks = blocks }
		--: is(mark, Mark)
		parsed_document.dependent_places[mark] = { { part_index = 1, source_start_byte = footnote_definition.source_start_byte, inner_start_byte = footnote_definition.source_start_byte, inner_end_byte = footnote_definition.source_end_byte, source_end_byte = footnote_definition.source_end_byte } }
		return mark
	end, position, next_position, next_position, next_position)
	return next_position
end

-- A link can't contain another link, so the inner one wins.
local function contains_link(text, start_position, end_position, block_parser)
	--: is(text, String); is(start_position, Number); is(end_position, Number); is(block_parser, BlockParser)
	--: returns(Boolean)
	local search_position = start_position
	while true do
		local special_position = text:find("[%[\\`<]", search_position)
		if not special_position or special_position >= end_position then return false end
		local character = text:sub(special_position, special_position)
		if character == "\\" then search_position = special_position + 2
		elseif character == "`" then
			local backticks = text:match("^`+", special_position) or "`"
			local _, closing_position = text:find("[^`]" .. backticks .. "%f[^`]", special_position + #backticks)
			search_position = (closing_position or special_position + #backticks - 1) + 1
		elseif character == "<" then
			if text:find("^<%a[%w+.%-]+:[^%s<>]*>", special_position) then return true end
			search_position = special_position + 1
		else
			local closing_position = find_closing_bracket(text, special_position)
			if closing_position and closing_position < end_position and text:sub(special_position - 1, special_position - 1) ~= "!" and parse_link_target(text, special_position, closing_position, block_parser) then return true end
			search_position = special_position + 1
		end
	end
end

local function parse_link_or_image(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Optional(Number))
	local is_image = text:sub(position, position) == "!"
	local opening_position = is_image and position + 1 or position
	if text:sub(opening_position, opening_position) ~= "[" or not is_image and not inline_parser.can_link then return nil end
	local closing_position = find_closing_bracket(text, opening_position)
	if not closing_position then return nil end
	local link_target, next_position = parse_link_target(text, opening_position, closing_position, inline_parser.block_parser)
	if not link_target or not is_image and contains_link(text, opening_position + 1, closing_position, inline_parser.block_parser) then return nil end
	if is_image then
		inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "image", start_byte = start_byte, end_byte = end_byte, destination = link_target.destination, title = link_target.title } end, position, opening_position + 1, closing_position, next_position)
	else inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "link", start_byte = start_byte, end_byte = end_byte, destination = link_target.destination, title = link_target.title } end, position, opening_position + 1, closing_position, next_position) end
	return next_position
end

-- The text from position to next_position is a formula, of which formula_source is the TeX.
local function add_tex_formula_to_inline_parser(inline_parser, formula_source, is_display, position, next_position)
	--: is(inline_parser, InlineParser); is(formula_source, String); is(is_display, Boolean); is(position, Number); is(next_position, Number)
	--: returns()
	inline_parser.add_inline_mark(function(start_byte, end_byte) return { discriminator = "formula", start_byte = start_byte, end_byte = end_byte, notation = "TeX", source = formula_source, is_display = is_display } end, position, next_position, next_position, next_position)
	inline_parser.add_inline_text(formula_source, position, next_position, false, "formula")
end
M.add_tex_formula_to_inline_parser = add_tex_formula_to_inline_parser

local function parse_formula(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Optional(Number))
	local is_display = text:sub(position, position + 1) == "$$"
	local formula_source, next_position = nil, nil
	--: is(formula_source, Optional(String)); is(next_position, Optional(Number))
	if is_display then formula_source, next_position = text:match("^%$%$([^$]+)%$%$()", position)
	else
		-- As in pandoc, there can't be a space next to the "$" on the inside or a digit after the last one, so "$5 and $6" isn't a formula.
		local inline_source, inline_end_position = text:match("^%$([^$]-[^\\$])%$()", position)
		if not inline_source or not inline_end_position or inline_source:find("^%s") or inline_source:find("%s$") or text:find("^%d", inline_end_position) then return nil end
		formula_source, next_position = inline_source, inline_end_position
	end
	local formula_text = formula_source
	if not formula_text or not next_position then return nil end
	add_tex_formula_to_inline_parser(inline_parser, formula_text, is_display, position, next_position)
	return next_position
end

local function parse_delimiter_run(text, position, inline_parser)
	--: is(text, String); is(inline_parser, InlineParser)
	--: returns(Number)
	local delimiter_character = text:sub(position, position)
	local delimiter_run = delimiter_character == "*" and text:match("^%*+", position) or delimiter_character == "_" and text:match("^_+", position) or text:match("^~+", position) or delimiter_character
	if delimiter_character == "~" and #delimiter_run > 2 then
		inline_parser.add_inline_text(delimiter_run, position, position + #delimiter_run, true)
		return position + #delimiter_run
	end
	local preceding_character, following_character = position > 1 and text:sub(position - 1, position - 1) or "", text:sub(position + #delimiter_run, position + #delimiter_run)
	-- CommonMark, 6.2. The only whitespace beyond ASCII that is recognized is the no-break space.
	local is_space_before, is_space_after = preceding_character == "" or preceding_character:find("%s") ~= nil or text:sub(position - 2, position - 1) == "\194\160", following_character == "" or following_character:find("%s") ~= nil or text:find("^\194\160", position + #delimiter_run) ~= nil
	local is_punctuation_before, is_punctuation_after = preceding_character:find("^" .. PUNCTUATION_PATTERN) ~= nil, following_character:find("^" .. PUNCTUATION_PATTERN) ~= nil
	local is_left_flanking = not is_space_after and (not is_punctuation_after or is_space_before or is_punctuation_before)
	local is_right_flanking = not is_space_before and (not is_punctuation_before or is_space_after or is_punctuation_after)
	if delimiter_character == "_" then inline_parser.add_delimiter_run(position, position + #delimiter_run, is_left_flanking and (not is_right_flanking or is_punctuation_before), is_right_flanking and (not is_left_flanking or is_punctuation_after))
	else inline_parser.add_delimiter_run(position, position + #delimiter_run, is_left_flanking, is_right_flanking) end
	return position + #delimiter_run
end

M.default_syntax = { block_rules = { BLOCK_RULES.fenced_code, BLOCK_RULES.formula_block, BLOCK_RULES.atx_heading, BLOCK_RULES.thematic_break, BLOCK_RULES.block_quote, BLOCK_RULES.list, BLOCK_RULES.indented_code, BLOCK_RULES.html_block, BLOCK_RULES.footnote_definition, BLOCK_RULES.link_definition, BLOCK_RULES.table, BLOCK_RULES.paragraph },
	inline_rules = { { trigger_characters = "\\", parse = parse_backslash_escape }, { trigger_characters = " \n", parse = M.parse_line_break }, { trigger_characters = "&", parse = parse_character_reference }, { trigger_characters = "`", parse = parse_code_span }, { trigger_characters = "<", parse = parse_autolink }, { trigger_characters = "<", parse = parse_raw_html }, { trigger_characters = "[", parse = parse_footnote_reference },
		{ trigger_characters = "[", parse = parse_citation }, { trigger_characters = "[!", parse = parse_link_or_image }, { trigger_characters = "$", parse = parse_formula }, { trigger_characters = "*_~", parse = parse_delimiter_run } } }
--: is(M.default_syntax, MarkdownSyntax)
M.block_rules = BLOCK_RULES

-- A part of the text, or a delimiter run such as "**", which is shortened from both sides while it's paired.
-- delimiter: The character of the run, or "" for text.
--: InlineSegment = { text = String, segment_context = String, source_start_byte = Number, source_end_byte = Number, is_exact = Boolean, delimiter = String, original_length = Number, can_open = Boolean, can_close = Boolean }
--: PendingMark = { create_mark = MarkFactory, first_segment_index = Number, last_segment_index = Number, source_start_byte = Number, inner_start_byte = Number, inner_end_byte = Number, source_end_byte = Number }

-- Implements "process emphasis" in the appendix of CommonMark, "A parsing strategy". Runs that aren't paired become text.
local function pair_delimiter_runs(segments, first_index, last_index, pending_marks)
	--: is(segments, List(InlineSegment)); is(first_index, Number); is(last_index, Number); is(pending_marks, List(PendingMark))
	--: returns()
	local inactive_indexes = {}
	--: is(inactive_indexes, Set(Number))
	for closer_index = first_index, last_index do
		local closer = segments[closer_index]
		while closer and closer.delimiter ~= "" and closer.can_close and closer.source_end_byte > closer.source_start_byte and not inactive_indexes[closer_index] do
			local opener_index, opener = nil, nil
			--: is(opener_index, Optional(Number)); is(opener, Optional(InlineSegment))
			for candidate_index = closer_index - 1, first_index, -1 do
				local candidate = segments[candidate_index]
				if candidate and candidate.delimiter == closer.delimiter and candidate.can_open and candidate.source_end_byte > candidate.source_start_byte and not inactive_indexes[candidate_index] then
					local is_mismatched = (candidate.can_close or closer.can_open) and (candidate.original_length + closer.original_length) % 3 == 0 and not (candidate.original_length % 3 == 0 and closer.original_length % 3 == 0)
					if closer.delimiter == "~" then is_mismatched = candidate.original_length ~= closer.original_length end
					if not is_mismatched then
						opener_index, opener = candidate_index, candidate
						break
					end
				end
			end
			if not opener_index or not opener then break end
			local used_length = closer.delimiter == "~" and closer.original_length or (opener.source_end_byte - opener.source_start_byte >= 2 and closer.source_end_byte - closer.source_start_byte >= 2) and 2 or 1
			local style = closer.delimiter == "~" and "struck" or used_length == 2 and "strong" or "emphasized"
			--: is(style, documents.InlineStyle)
			pending_marks[#pending_marks + 1] = { create_mark = function(start_byte, end_byte) return { discriminator = "style", start_byte = start_byte, end_byte = end_byte, text_style = style } end, first_segment_index = opener_index, last_segment_index = closer_index,
				source_start_byte = opener.source_end_byte - used_length, inner_start_byte = opener.source_end_byte, inner_end_byte = closer.source_start_byte, source_end_byte = closer.source_start_byte + used_length }
			opener.source_end_byte, closer.source_start_byte = opener.source_end_byte - used_length, closer.source_start_byte + used_length
			for inner_index = opener_index + 1, closer_index - 1 do inactive_indexes[inner_index] = true end
		end
	end
	for i = first_index, last_index do
		local segment = segments[i]
		if segment and segment.delimiter ~= "" then segment.text, segment.delimiter = segment.delimiter:rep(segment.source_end_byte - segment.source_start_byte), "" end
	end
end

local function parse_inline_text(block, lines, syntax_context, block_parser, syntax)
	--: is(block, TextBlock); is(lines, List(SourceLine)); is(syntax_context, String); is(block_parser, BlockParser); is(syntax, MarkdownSyntax)
	--: returns()
	local line_texts, line_offsets, joined_length = {}, {}, 0
	--: is(line_texts, List(String)); is(line_offsets, List(Number))
	for i, line in ipairs(lines) do
		line_offsets[i], line_texts[i] = joined_length, line.text
		joined_length = joined_length + #line.text + 1
	end
	local text = table.concat(line_texts, "\n")
	local line_number = 1
	local function get_source_byte(position)
		--: is(position, Number)
		--: returns(Number)
		while line_number > 1 and (line_offsets[line_number] or 0) >= position do line_number = line_number - 1 end
		while line_offsets[line_number + 1] and (line_offsets[line_number + 1] or 0) < position do line_number = line_number + 1 end
		local line = lines[line_number]
		if not line then return 0 end
		return line.source_start_byte + math.max(0, position - 1 - (line_offsets[line_number] or 0) - line.virtual_space_count)
	end
	local segments, pending_marks = {}, {}
	--: is(segments, List(InlineSegment)); is(pending_marks, List(PendingMark))
	local rules_by_character = {}
	--: is(rules_by_character, Map(String, List(InlineRule)))
	for _, rule in ipairs(syntax.inline_rules) do for character in rule.trigger_characters:gmatch(".") do
		local character_rules = rules_by_character[character] or {}
		character_rules[#character_rules + 1] = rule
		rules_by_character[character] = character_rules
	end end
	local function add_segment(segment_text, start_position, end_position, is_exact, segment_context)
		--: is(segment_text, String); is(start_position, Number); is(end_position, Number); is(is_exact, Boolean)
		--: is(segment_context, Optional(String))
		--: returns()
		segments[#segments + 1] = { text = segment_text, segment_context = segment_context or "text", source_start_byte = get_source_byte(start_position), source_end_byte = get_source_byte(end_position), is_exact = is_exact, delimiter = "", original_length = 0, can_open = false, can_close = false }
	end
	local function parse_range(start_position, end_position, can_link)
		--: is(start_position, Number); is(end_position, Number); is(can_link, Boolean)
		--: returns()
		local first_segment_index, position, unwritten_position = #segments + 1, start_position, start_position
		-- The mark that the current rule has added, if any.
		local open_mark = nil
		--: is(open_mark, Optional(PendingMark))
		local function add_plain_text(text_end_position)
			--: is(text_end_position, Number)
			--: returns()
			if text_end_position > unwritten_position then add_segment(text:sub(unwritten_position, text_end_position - 1), unwritten_position, text_end_position, true) end
		end
		local inline_parser = nil
		--: is(inline_parser, Optional(InlineParser))
		local function get_inline_parser()
			local existing_parser = inline_parser
			if existing_parser then return existing_parser end
			local new_parser = { text = text, add_inline_text = add_segment, get_source_byte = get_source_byte, first_parsed_position = start_position, last_parsed_position = end_position - 1, block_parser = block_parser, can_link = can_link, add_delimiter_run = function(delimiter_start, delimiter_end, can_open, can_close)
				--: is(delimiter_start, Number); is(delimiter_end, Number)
				segments[#segments + 1] = { text = "", segment_context = "text", source_start_byte = get_source_byte(delimiter_start), source_end_byte = get_source_byte(delimiter_end - 1) + 1, is_exact = true, delimiter = text:sub(delimiter_start, delimiter_start), original_length = delimiter_end - delimiter_start, can_open = can_open, can_close = can_close }
			end, add_inline_mark = function(create_mark, mark_start, inner_start_position, inner_end_position, mark_end)
				--: is(mark_start, Number); is(inner_start_position, Number); is(inner_end_position, Number); is(mark_end, Number)
				add_segment("", mark_start, mark_start, true)
				local pending_mark = { create_mark = create_mark, first_segment_index = #segments, last_segment_index = #segments + 1, source_start_byte = get_source_byte(mark_start), inner_start_byte = get_source_byte(inner_start_position), inner_end_byte = get_source_byte(inner_end_position), source_end_byte = get_source_byte(mark_end) }
				--: is(pending_mark, PendingMark)
				pending_marks[#pending_marks + 1] = pending_mark
				open_mark = pending_mark
			end }
			--: is(new_parser, InlineParser)
			inline_parser = new_parser
			return new_parser
		end
		while position < end_position do
			local rules = rules_by_character[text:sub(position, position)]
			local next_position = nil
			--: is(next_position, Optional(Number))
			if rules then
				local previous_unwritten_position, segment_count = unwritten_position, #segments
				add_plain_text(position)
				unwritten_position = position
				for _, rule in ipairs(rules) do
					open_mark = nil
					next_position = rule.parse(text, position, get_inline_parser())
					if next_position and next_position > end_position then next_position = nil end
					if next_position then break end
				end
				if next_position then
					local pending_mark = open_mark
					if pending_mark then
						-- The rule has added no text after the mark, so its content still has to be parsed.
						if pending_mark.first_segment_index == #segments and pending_mark.inner_start_byte < pending_mark.inner_end_byte then
							local inner_start_position, inner_end_position = position, next_position
							while inner_start_position < next_position and get_source_byte(inner_start_position) < pending_mark.inner_start_byte do inner_start_position = inner_start_position + 1 end
							while inner_end_position > inner_start_position and get_source_byte(inner_end_position) > pending_mark.inner_end_byte do inner_end_position = inner_end_position - 1 end
							local create_mark = pending_mark.create_mark
							local probe_mark = create_mark(0, 0, "")
							local is_link = probe_mark ~= nil and probe_mark.discriminator == "link"
							local parse_inner_range = parse_range
							if parse_inner_range then parse_inner_range(inner_start_position, inner_end_position, can_link and not is_link) end
						end
						add_segment("", next_position, next_position, true)
						pending_mark.last_segment_index = #segments
					end
					unwritten_position, position = next_position, next_position
				else
					-- No rule matches, so this character belongs to the text before it.
					while #segments > segment_count do table.remove(segments) end
					unwritten_position = previous_unwritten_position
				end
			end
			if not next_position then position = position + 1 end
		end
		add_plain_text(end_position)
		pair_delimiter_runs(segments, first_segment_index, #segments, pending_marks)
	end
	parse_range(1, #text + 1, true)

	local text_builder = source_mapped_document.create_text_builder(1, block_parser.parsed_document.mark_places)
	local segment_offsets = {}
	--: is(segment_offsets, List(Number))
	for i, segment in ipairs(segments) do
		segment_offsets[i] = text_builder.get_byte_length()
		text_builder.add_text(segment.text, segment.source_start_byte, segment.source_end_byte, segment.is_exact, segment.segment_context)
	end
	segment_offsets[#segments + 1] = text_builder.get_byte_length()
	local whole_text, created_marks = text_builder.get_text(), {}
	--: is(created_marks, List({ mark = Mark, of = PendingMark, number = Number }))
	for i, pending_mark in ipairs(pending_marks) do
		local start_byte, end_byte = segment_offsets[pending_mark.first_segment_index + 1] or 0, segment_offsets[pending_mark.last_segment_index] or 0
		local mark = pending_mark.create_mark(start_byte, math.max(start_byte, end_byte), whole_text)
		if mark then
			created_marks[#created_marks + 1] = { mark = mark, of = pending_mark, number = i }
		end
	end
	table.sort(created_marks, function(a, b)
		if a.mark.start_byte ~= b.mark.start_byte then return a.mark.start_byte < b.mark.start_byte end
		if a.mark.end_byte ~= b.mark.end_byte then return a.mark.end_byte > b.mark.end_byte end
		return a.of.source_start_byte == b.of.source_start_byte and a.number < b.number or a.of.source_start_byte < b.of.source_start_byte
	end)
	for _, created_mark in ipairs(created_marks) do text_builder.add_mark(created_mark.mark, created_mark.of.source_start_byte, created_mark.of.inner_start_byte, created_mark.of.inner_end_byte, created_mark.of.source_end_byte) end
	block.text, block.marks = whole_text, text_builder.marks
	local first_line = lines[1]
	block_parser.parsed_document.text_places[block] = text_builder.create_text_place(syntax_context, first_line and first_line.source_start_byte or nil, block_parser.line_prefix)
end

local function split_lines(text, pause_if_slice_is_over)
	--: is(text, String); is(pause_if_slice_is_over, Optional(Function({}, {})))
	--: returns(List(SourceLine))
	local lines, position = {}, 1
	--: is(lines, List(SourceLine))
	while position <= #text do
		if pause_if_slice_is_over then pause_if_slice_is_over() end
		local newline_start, newline_end = text:find("\r?\n", position)
		if not newline_start or not newline_end then newline_start, newline_end = #text + 1, #text end
		lines[#lines + 1] = { text = text:sub(position, newline_start - 1), source_start_byte = position - 1, virtual_space_count = 0, source_end_byte = newline_start - 1 }
		position = newline_end + 1
	end
	return lines
end

-- Reads only the title and the authors. Returns the number of the first line after the front matter.
local function read_front_matter(lines, parsed_document, is_front_matter_certain)
	--: is(lines, List(SourceLine)); is(parsed_document, ParsedDocument); is(is_front_matter_certain, Boolean)
	--: returns(Number)
	local first_line = lines[1]
	if not first_line or not first_line.text:find("^%-%-%-%s*$") then return 1 end
	local closing_line_number, current_key = 2, ""
	while true do
		local line = lines[closing_line_number]
		if not line then return 1 end
		if line.text:find("^%-%-%-%s*$") or line.text:find("^%.%.%.%s*$") then break end
		if closing_line_number == 2 and not is_front_matter_certain and not line.text:find("^[%w_%-]+%s*:") and not line.text:find("^#") then return 1 end
		closing_line_number = closing_line_number + 1
	end
	if closing_line_number == 2 and not is_front_matter_certain then return 1 end
	local function get_scalar_value(value)
		--: is(value, String)
		--: returns(String)
		return value:match('^"(.*)"%s*$') or value:match("^'(.*)'%s*$") or value:match("^(.-)%s*$") or value
	end
	for i = 2, closing_line_number - 1 do
		local line = lines[i] or first_line
		local name, value = line.text:match("^([%w_%-]+)%s*:%s*(.*)$")
		local list_item = line.text:match("^%s*%-%s+(.+)$")
		if name and value then
			current_key = name:lower()
			if current_key == "title" and value ~= "" then parsed_document.title = get_scalar_value(value) end
			if current_key == "author" and value ~= "" then
				local flow_sequence = value:match("^%[(.*)%]%s*$")
				if flow_sequence then for author_name in flow_sequence:gmatch("[^,]+") do parsed_document.author_names[#parsed_document.author_names + 1] = get_scalar_value(author_name:match("^%s*(.*)$") or author_name) end
				else parsed_document.author_names[#parsed_document.author_names + 1] = get_scalar_value(value) end
			end
		elseif list_item and current_key == "author" then parsed_document.author_names[#parsed_document.author_names + 1] = get_scalar_value(list_item) end
	end
	return closing_line_number + 1
end

local function create_parse_function(syntax)
	--: is(syntax, MarkdownSyntax)
	--: returns(Function({ List(String), Optional(Function({}, {})) }, { Optional(ParsedDocument), Optional(String) }))
	return function(texts, pause_if_slice_is_over)
		--: is(texts, List(String)); is(pause_if_slice_is_over, Optional(Function({}, {})))
		local text, parsed_document = texts[1] or "", source_mapped_document.create_parsed_document()
		if text:find("\0", 1, true) then return nil, "it isn't text" end
		local lines = split_lines(text, pause_if_slice_is_over)
		local first_content_line, content_lines = read_front_matter(lines, parsed_document, syntax.is_front_matter_certain == true), {}
		--: is(content_lines, List(SourceLine))
		for i = first_content_line, #lines do content_lines[#content_lines + 1] = lines[i] end
		local link_definitions, footnote_definitions, inline_parsing_queue = {}, {}, {}
		--: is(link_definitions, Map(String, LinkDefinition)); is(footnote_definitions, Map(String, FootnoteDefinition)); is(inline_parsing_queue, List(Function({}, {})))
		local depth = 0
		local function ends_paragraph(line)
			--: is(line, SourceLine)
			--: returns(Boolean)
			if line.is_lazy_continuation or count_indentation_columns(line.text) >= 4 then return false end
			for _, rule in ipairs(syntax.block_rules) do if rule.ends_paragraph(line) then return true end end
			return false
		end
		local function parse_blocks(block_lines, line_prefix)
			--: is(block_lines, List(SourceLine)); is(line_prefix, String)
			--: returns(List(Block))
			local blocks = {}
			--: is(blocks, List(Block))
			depth = depth + 1
			local open_html_groups = {} --: is(open_html_groups, List(OpenHtmlGroup))
			local function get_separator_start_byte(first_line_number)
				--: is(first_line_number, Number)
				--: returns(Number)
				local separator_line_number = first_line_number
				while separator_line_number > 1 and is_blank(block_lines[separator_line_number - 1]) do separator_line_number = separator_line_number - 1 end
				local first_line, previous_line = block_lines[first_line_number], block_lines[separator_line_number - 1]
				return previous_line and previous_line.source_end_byte or first_line and first_line.source_start_byte or 0
			end
			local block_parser = { container_blocks = blocks, open_html_groups = open_html_groups, get_separator_start_byte = get_separator_start_byte, parsed_document = parsed_document, source = text, link_definitions = link_definitions, footnote_definitions = footnote_definitions, line_prefix = line_prefix, ends_paragraph = ends_paragraph, parse_blocks = function(nested_lines, nested_prefix)
				local parse_nested_blocks = parse_blocks
				return parse_nested_blocks(nested_lines, nested_prefix)
			end, add_block = function(block, first_line_number, last_line_number)
				--: is(first_line_number, Number); is(last_line_number, Number)
				local innermost_group = open_html_groups[#open_html_groups]
				local sibling_blocks = innermost_group and innermost_group.group_content or blocks
				sibling_blocks[#sibling_blocks + 1] = block
				local last_line = block_lines[last_line_number]
				if last_line and block_lines[first_line_number] then parsed_document.block_places[block] = { part_index = 1, source_start_byte = get_separator_start_byte(first_line_number), source_end_byte = last_line.source_end_byte, line_prefix = line_prefix } end
			end, queue_inline_parsing = function() end }
			--: is(block_parser, BlockParser)
			block_parser.queue_inline_parsing = function(block, text_lines, syntax_context) inline_parsing_queue[#inline_parsing_queue + 1] = function() parse_inline_text(block, text_lines, syntax_context, block_parser, syntax) end end
			local next_line_number = 1
			while next_line_number <= #block_lines do
				if pause_if_slice_is_over then pause_if_slice_is_over() end
				if is_blank(block_lines[next_line_number]) then next_line_number = next_line_number + 1
				else
					local next_position = nil
					--: is(next_position, Optional(Number))
					for i, rule in ipairs(syntax.block_rules) do
						if not next_position and (depth < 60 or i == #syntax.block_rules) then next_position = rule.parse(block_lines, next_line_number, block_parser) end
					end
					next_line_number = math.max(next_position or 0, next_line_number + 1)
				end
			end
			empty_open_html_groups(open_html_groups)
			depth = depth - 1
			return blocks
		end
		parsed_document.blocks = parse_blocks(content_lines, "")
		local finished_count = 0
		-- Parsing a footnote adds to the queue.
		while finished_count < #inline_parsing_queue do
			if pause_if_slice_is_over then pause_if_slice_is_over() end
			finished_count = finished_count + 1
			local parse_queued_text = inline_parsing_queue[finished_count]
			if parse_queued_text then parse_queued_text() end
		end
		local first_line = content_lines[1]
		local content_start_byte = first_line and first_line.source_start_byte or #text
		parsed_document.start_place = { part_index = 1, source_start_byte = content_start_byte, source_end_byte = content_start_byte, line_prefix = "" }
		return parsed_document, nil
	end
end

-- Returns the function that parses the parts of a document, for callers that don't change the document.
function M.create_markdown_parse_function(syntax)
	--: is(syntax, MarkdownSyntax)
	--: returns(Function({ List(String), Optional(Function({}, {})) }, { Optional(ParsedDocument), Optional(String) }))
	return create_parse_function(syntax)
end

local function escape_text(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("[\\`*%[%]<$~|]", "\\%0"):gsub("&(#?%w+;)", "\\&%1"):gsub("()(_+)()", function(run_position, underscores, run_end_position)
		--: is(run_position, Number); is(run_end_position, Number); is(underscores, String)
		if is_word_character(text:sub(run_position - 1, run_position - 1)) and is_word_character(text:sub(run_end_position, run_end_position)) then return underscores end
		return (underscores:gsub("_", "\\_"))
	end))
end
-- Escapes what would begin another kind of block at the beginning of a line.
local function escape_line_start(line)
	--: is(line, String)
	--: returns(String)
	if line:find("^#+%s") or line:find("^#+$") or line:find("^[%-+]%s") or line:find("^[%-+]$") or line:find("^[=%-]+%s*$") or line:find("^>") or line:find("^:%s") then return "\\" .. line end
	return (line:gsub("^(%d+)([.)])(%s)", "%1\\%2%3"):gsub("^(%d+)([.)])$", "%1\\%2"))
end
local function serialize_text(text, line_prefix, serializer_extension)
	--: is(text, String); is(line_prefix, String); is(serializer_extension, Optional(MarkdownSerializerExtension))
	--: returns(String)
	local escaped_text = escape_text(text)
	if serializer_extension then escaped_text = serializer_extension.escape_syntax_characters(escaped_text) end
	return (escaped_text:gsub("\n([^\n]*)", function(line)
		--: is(line, String)
		return "\\\n" .. line_prefix .. escape_line_start(line)
	end))
end

local function serialize_destination(destination)
	--: is(destination, String)
	--: returns(String)
	if destination == "" or destination:find("[%s()<>]") then return "<" .. destination:gsub("[<>\\]", "\\%0"):gsub("\n", "%%0A") .. ">" end
	return destination
end
local function serialize_title(title)
	--: is(title, Optional(String))
	--: returns(String)
	return title and ' "' .. title:gsub('["\\]', "\\%0") .. '"' or ""
end
local DELIMITER_CELL_BY_ALIGNMENT = { left = ":---", center = ":---:", right = "---:" } --: is(DELIMITER_CELL_BY_ALIGNMENT, Map(String, String))
local DELIMITER_BY_STYLE = { emphasized = "*", strong = "**", struck = "~~" }
--: is(DELIMITER_BY_STYLE, Map(String, String))
local ELEMENT_NAME_BY_STYLE = { underlined = "u", raised = "sup", lowered = "sub", highlighted = "mark" }
--: is(ELEMENT_NAME_BY_STYLE, Map(String, String))
local function create_backtick_fence(text, minimum_length)
	--: is(text, String); is(minimum_length, Number)
	--: returns(String)
	local longest = minimum_length - 1
	for backticks in text:gmatch("`+") do longest = math.max(longest, #backticks) end
	return ("`"):rep(longest + 1)
end
-- Returns nil if Markdown can't express the mark.
local function serialize_mark_without_context(html_serializer, mark, marked_text, report_data_loss)
	--: is(html_serializer, html_serializers.HtmlSerializer)
	--: is(mark, Mark); is(marked_text, String); is(report_data_loss, nested_markup.DataLossCallback)
	--: returns(Optional(nested_markup.MarkMarkup))
	if mark.discriminator == "style" then
		local delimiter, element_name = DELIMITER_BY_STYLE[mark.text_style], ELEMENT_NAME_BY_STYLE[mark.text_style] or "u"
		return { opening = delimiter or "<" .. element_name .. ">", closing = delimiter or "</" .. element_name .. ">", replacement = nil }
	elseif mark.discriminator == "code" then
		local backticks = create_backtick_fence(marked_text, 1)
		local padding = (marked_text:find("^`") or marked_text:find("`$") or marked_text:find("^ .* $")) and " " or ""
		return { opening = backticks .. padding, closing = padding .. backticks, replacement = marked_text }
	elseif mark.discriminator == "link" then return { opening = "[", closing = "](" .. serialize_destination(mark.destination) .. serialize_title(mark.title) .. ")", replacement = nil }
	elseif mark.discriminator == "image" and (mark.html_width or mark.html_height) then
		-- Markdown has no syntax for a size, so this is HTML. In the attributes, "|" would end the table cell, and an empty line the paragraph.
		local html_markup = html_serializer.serialize_inline_mark_as_html(mark, marked_text, report_data_loss)
		if not html_markup then return nil end
		local image_tag = (html_markup.opening .. (html_markup.replacement or "") .. html_markup.closing):gsub("[|\n]", { ["|"] = "&#124;", ["\n"] = "&#10;" })
		return { opening = "", closing = "", replacement = image_tag }
	elseif mark.discriminator == "image" then return { opening = "![", closing = "](" .. serialize_destination(mark.destination) .. serialize_title(mark.title) .. ")", replacement = escape_text(marked_text) }
	elseif mark.discriminator == "formula" then
		if mark.notation == "TeX" then
			local delimiter = mark.is_display and "$$" or "$"
			return { opening = delimiter, closing = delimiter, replacement = mark.source }
		end
		report_data_loss("a formula", "Markdown only has formulas in TeX", marked_text)
	elseif mark.discriminator == "citation" then
		local serialized_sources = {}
		--: is(serialized_sources, List(String))
		for _, cited_source in ipairs(mark.cited_sources) do serialized_sources[#serialized_sources + 1] = (cited_source.prefix ~= "" and cited_source.prefix .. " " or "") .. "@" .. cited_source.key .. (cited_source.suffix ~= "" and ", " .. cited_source.suffix or "") end
		return { opening = "[", closing = "]", replacement = table.concat(serialized_sources, "; ") }
	elseif mark.discriminator == "comment" then
		if not mark.text:find("--", 1, true) then return { opening = "<!-- " .. mark.text .. " -->", closing = "", replacement = nil } end
		report_data_loss("a comment", "it has -- in it", mark.text)
	elseif mark.discriminator == "insertion" then return html_serializer.serialize_inline_mark_as_html(mark, marked_text, report_data_loss)
	elseif mark.discriminator == "deletion" then return html_serializer.serialize_inline_mark_as_html(mark, marked_text, report_data_loss)
	elseif mark.discriminator == "tag" then return html_serializer.serialize_inline_mark_as_html(mark, marked_text, report_data_loss)
	elseif mark.discriminator == "embed" then return html_serializer.serialize_inline_mark_as_html(mark, marked_text, report_data_loss)
	elseif mark.discriminator == "unknown" then
		local raw_html = mark.description:match("^HTML: (.*)$")
		if raw_html then return { opening = raw_html, closing = "", replacement = nil } end
		report_data_loss("something", "it wasn't understood when it was read", mark.description)
	else return nil end
	return nil
end
local function serialize_mark(html_serializer, mark, marked_text, text, report_data_loss)
	--: is(html_serializer, html_serializers.HtmlSerializer)
	--: is(mark, Mark); is(marked_text, String); is(text, String); is(report_data_loss, nested_markup.DataLossCallback)
	--: returns(Optional(nested_markup.MarkMarkup))
	local mark_markup = serialize_mark_without_context(html_serializer, mark, marked_text, report_data_loss)
	-- Next to a space or between punctuation and a letter, "**" isn't a delimiter, so this has to be HTML.
	if mark_markup and mark_markup.opening:find("^[*~]") then
		local preceding_character, following_character = text:sub(mark.start_byte, mark.start_byte), text:sub(mark.end_byte + 1, mark.end_byte + 1)
		local needs_html = marked_text:find("^%s") or marked_text:find("%s$") or marked_text:find("^" .. PUNCTUATION_PATTERN) and is_word_character(preceding_character) or marked_text:find(PUNCTUATION_PATTERN .. "$") and is_word_character(following_character)
		if needs_html then return html_serializer.serialize_inline_mark_as_html(mark, marked_text, report_data_loss) end
	end
	return mark_markup
end

local function join_blocks(blocks, serialize_block, is_loose)
	--: is(blocks, List(Block)); is(serialize_block, Function({ Block }, { Optional(String) })); is(is_loose, Boolean)
	--: returns(String)
	local serialized_blocks, previous_block = {}, nil
	--: is(serialized_blocks, List(String)); is(previous_block, Optional(Block))
	for _, block in ipairs(blocks) do
		-- Without something between them, two lists would be read as one.
		local was_previous_list, is_list = previous_block ~= nil and previous_block.discriminator == "list", block.discriminator == "list"
		if was_previous_list and is_list and #serialized_blocks > 0 then serialized_blocks[#serialized_blocks] = (serialized_blocks[#serialized_blocks] or "") .. "\n\n<!-- -->" end
		local text = serialize_block(block)
		if text then serialized_blocks[#serialized_blocks + 1] = text end
		previous_block = block
	end
	return table.concat(serialized_blocks, is_loose and "\n\n" or "\n")
end

local function serialize_blocks(serialize_text_with_marks, html_serializer, blocks, report_data_loss, first_footnote_number, serializer_extension)
	--: is(serialize_text_with_marks, nested_markup.TextWithMarksSerializer(Mark))
	--: is(html_serializer, html_serializers.HtmlSerializer)
	--: is(blocks, List(Block)); is(report_data_loss, nested_markup.DataLossCallback); is(first_footnote_number, Number); is(serializer_extension, Optional(MarkdownSerializerExtension))
	--: returns(String)
	local footnote_number = first_footnote_number - 1
	local function prefix_lines(text, first_prefix, other_prefix)
		--: is(text, String); is(first_prefix, String); is(other_prefix, String)
		--: returns(String)
		local lines, is_first = {}, true
		--: is(lines, List(String))
		for line in (text .. "\n"):gmatch("([^\n]*)\n") do
			lines[#lines + 1] = line == "" and (is_first and first_prefix or other_prefix):gsub("%s+$", "") or (is_first and first_prefix or other_prefix) .. line
			is_first = false
		end
		return table.concat(lines, "\n")
	end
	local function serialize_inline_content(text_block, footnotes, is_table_cell)
		--: is(text_block, TextBlock); is(footnotes, List(String)); is(is_table_cell, Boolean)
		--: returns(String)
		return serialize_text_with_marks(text_block.text, text_block.marks, function(text)
			local serialized_text = serialize_text(text, "", serializer_extension)
			return is_table_cell and serialized_text:gsub("\\\n", "<br>") or serialized_text
		end, function(mark, marked_text)
			if mark.discriminator == "footnote" then
				footnote_number = footnote_number + 1
				local name = "[^" .. footnote_number .. "]"
				local footnote_text = serialize_blocks(serialize_text_with_marks, html_serializer, mark.blocks, report_data_loss, 1000 * footnote_number, serializer_extension)
				footnotes[#footnotes + 1] = prefix_lines(footnote_text, name .. ": ", "    ")
				return { opening = name, closing = "", replacement = nil }
			else return serializer_extension and serializer_extension.serialize_mark(mark, marked_text, text_block.text, report_data_loss) or serialize_mark(html_serializer, mark, marked_text, text_block.text, report_data_loss) end
		end)
	end
	local function serialize_block(block)
		--: is(block, Block)
		--: returns(Optional(String))
		local footnotes, text = {}, nil
		--: is(footnotes, List(String)); is(text, Optional(String))
		local text_block = documents.text_block_from_block(block)
		if text_block and text_block.discriminator == "code" then
			if #text_block.marks > 0 then report_data_loss("marks in code", "Markdown has none there") end
			local code_fence = create_backtick_fence(text_block.text, 3)
			text = code_fence .. (text_block.language or "") .. "\n" .. text_block.text .. (text_block.text ~= "" and "\n" or "") .. code_fence
		elseif text_block and text_block.discriminator == "heading" then
			if text_block.level > 6 then report_data_loss(("level %d of a heading"):format(text_block.level), "Markdown has six", text_block.text) end
			text = ("#"):rep(math.min(text_block.level, 6)) .. " " .. serialize_inline_content(text_block, footnotes, false):gsub("\\\n", " "):gsub("(#+)$", "\\%1") .. (text_block.name and " {#" .. text_block.name .. "}" or "")
		elseif text_block then
			local first_mark = text_block.marks[1]
			if text_block.text == "" and #text_block.marks == 0 then return nil end
			text = serialize_inline_content(text_block, footnotes, false)
			if not first_mark or first_mark.start_byte > 0 then text = escape_line_start(text) end
			text = text:gsub("\\\n([^\n]*)", function(line)
				--: is(line, String)
				return "\\\n" .. escape_line_start(line)
			end)
		elseif block.discriminator == "list" then
			local items, is_loose = {}, false
			--: is(items, List(String))
			for _, item in ipairs(block.items) do for i, child_block in ipairs(item.blocks) do is_loose = is_loose or i > 1 and child_block.discriminator ~= "list" end end
			for i, item in ipairs(block.items) do
				local list_marker = block.is_ordered and block.first_item_number + i - 1 .. ". " or "- "
				items[i] = prefix_lines((item.is_checked ~= nil and (item.is_checked and "[x] " or "[ ] ") or "") .. join_blocks(item.blocks, serialize_block, is_loose), list_marker, (" "):rep(#list_marker))
			end
			text = table.concat(items, is_loose and "\n\n" or "\n")
		elseif block.discriminator == "quote" then text = prefix_lines(join_blocks(block.blocks, serialize_block, true), "> ", "> ")
		elseif block.discriminator == "group" then
			if block.group_role ~= "HTML" then report_data_loss("what a group is", "Markdown has nothing for that", block.group_role) end
			text = join_blocks(block.blocks, serialize_block, true)
		elseif block.discriminator == "table" then
			local header_row, column_count, is_simple = block.rows[1], 0, true
			for i, row in ipairs(block.rows) do
				column_count = math.max(column_count, #row)
				for _, cell in ipairs(row) do
					local first_block = cell.blocks[1]
					is_simple = is_simple and #cell.blocks <= 1 and (not first_block or first_block.discriminator == "paragraph") and cell.column_span == 1 and cell.row_span == 1 and (cell.is_header == (i == 1))
				end
			end
			if not is_simple or not header_row then
				-- An empty line would end the HTML block.
				text = html_serializer.serialize_document_blocks_as_html({ block }, report_data_loss, 1000 * (footnote_number + 1)):gsub("\n+$", ""):gsub("\n\n+", "\n")
			else
				local lines = {}
				--: is(lines, List(String))
				for i, row in ipairs(block.rows) do
					local cells = {}
					--: is(cells, List(String))
					for column_index = 1, column_count do
						local cell = row[column_index]
						local first_block = cell and cell.blocks[1]
						local cell_text_block = first_block and documents.text_block_from_block(first_block)
						cells[column_index] = cell_text_block and serialize_inline_content(cell_text_block, footnotes, true) or ""
					end
					lines[#lines + 1] = "| " .. table.concat(cells, " | ") .. " |"
					if i == 1 then
						local delimiter_cells = {} --: is(delimiter_cells, List(String))
						for column_index = 1, column_count do delimiter_cells[column_index] = " " .. (DELIMITER_CELL_BY_ALIGNMENT[row[column_index] and row[column_index].align or ""] or "---") .. " |" end
						lines[#lines + 1] = "|" .. table.concat(delimiter_cells)
					end
				end
				text = table.concat(lines, "\n")
			end
		elseif block.discriminator == "thematic break" then text = "***"
		elseif block.discriminator == "unknown" then report_data_loss("something", "it wasn't understood when it was read", block.description)
		else return nil end
		if not text then return nil end
		for _, footnote in ipairs(footnotes) do text = text .. "\n\n" .. footnote end
		return text
	end
	return join_blocks(blocks, serialize_block, true)
end

-- Adds the prefix to each line but the first.
local function indent_following_lines(text, line_prefix)
	--: is(text, String); is(line_prefix, String)
	--: returns(String)
	return (text:gsub("\n([^\n]*)", function(line)
		--: is(line, String)
		return "\n" .. (line == "" and line_prefix:gsub("%s+$", "") or line_prefix .. line)
	end))
end

function M.create_markdown_serializer(serialize_text_with_marks, html_serializer, markdown_syntax)
	--: is(serialize_text_with_marks, nested_markup.TextWithMarksSerializer(Mark)); is(html_serializer, html_serializers.HtmlSerializer)
	--: is(markdown_syntax, MarkdownSyntax)
	--: returns(markdown_interfaces.MarkdownSerializer)
	return { serialize_blocks_as_markdown = function(blocks, report_data_loss, first_footnote_number)
		return serialize_blocks(serialize_text_with_marks, html_serializer, blocks, report_data_loss, first_footnote_number, markdown_syntax.serializer_extension)
	end }
end

local function create_markdown_document_syntax(markdown_serializer, html_serializer, html_document_syntax, syntax)
	--: is(markdown_serializer, markdown_interfaces.MarkdownSerializer); is(html_serializer, html_serializers.HtmlSerializer)
	--: is(html_document_syntax, source_mapped_document.DocumentSyntax); is(syntax, MarkdownSyntax)
	--: returns(source_mapped_document.DocumentSyntax)
	local function is_html_text(place)
		--: is(place, source_mapped_document.TextPlace)
		--: returns(Boolean)
		return place.syntax_context == "text" or place.syntax_context == "code" or place.syntax_context == "pre-wrap"
	end
	local function serialize_without_losses(blocks, first_footnote_number)
		--: is(blocks, List(Block)); is(first_footnote_number, Number)
		--: returns(Optional(String), Optional(String))
		local text, data_loss_message = nested_markup.serialize_and_return_first_data_loss(function(report_data_loss) return markdown_serializer.serialize_blocks_as_markdown(blocks, report_data_loss, first_footnote_number) end)
		if data_loss_message then return nil, data_loss_message end
		return text, nil
	end
	local function find_free_footnote_number(text)
		--: is(text, String)
		--: returns(Number)
		local highest_number = 0
		for footnote_number in text:gmatch("%[%^(%d+)%]") do highest_number = math.max(highest_number, tonumber(footnote_number) or 0) end
		return highest_number + 1
	end
	local function serialize_new_text(text, place, segment_context)
		--: is(text, String); is(place, source_mapped_document.TextPlace); is(segment_context, String)
		--: returns(Optional(String), Optional(String))
		if place.syntax_context == "fenced" then return text:gsub("\n", "\n" .. place.line_prefix), nil end
		if segment_context == "code" then
			if text:find("[`\n]") then return nil, "this can't be in code in a line of text" end
			return text, nil
		end
		if segment_context ~= "text" then return nil, "this can only be changed as a whole: take the " .. segment_context .. " away and add another" end
		if text:find("\n", 1, true) then
			if place.syntax_context == "heading" then return nil, "a heading is one line" end
			if place.syntax_context == "cell" then return serialize_text(text, "", syntax.serializer_extension):gsub("\\\n", "<br>"), nil end
		end
		return serialize_text(text, place.line_prefix, syntax.serializer_extension), nil
	end
	local parse = create_parse_function(syntax)
	return {
		parse = parse,
		escape_text = function(text, place, source_segment)
			if is_html_text(place) then return html_document_syntax.escape_text(text, place, source_segment) end
			return serialize_new_text(text, place, source_segment.segment_context)
		end,
		escape_first_text = function(text, place)
			if is_html_text(place) then return html_document_syntax.escape_first_text(text, place) end
			return serialize_new_text(text, place, "text")
		end,
		create_mark_edits = function(texts, block, place, mark, parsed_document)
			if is_html_text(place) then return html_document_syntax.create_mark_edits(texts, block, place, mark, parsed_document) end
			if place.syntax_context == "fenced" then return nil, "a block of code has no marks in Markdown" end
			if mark.discriminator == "footnote" then
				local paragraph_place = parsed_document.block_places[block]
				if not paragraph_place then return nil, "no note can be put here" end
				local footnote_number = find_free_footnote_number(texts[1] or "")
				local footnote_reference = "[^" .. footnote_number .. "]"
				local text, error_message = serialize_without_losses(mark.blocks, footnote_number + 1)
				if not text then return nil, error_message end
				if mark.start_byte < mark.end_byte then return nil, "a note is at a place, and not on a text" end
				local edits, edit_error = source_mapped_document.create_wrapping_edits(texts, block, place, mark, parsed_document, footnote_reference, "")
				if not edits then return nil, edit_error end
				edits[#edits + 1] = { part_index = 1, source_start_byte = paragraph_place.source_end_byte, source_end_byte = paragraph_place.source_end_byte, text = indent_following_lines("\n\n" .. footnote_reference .. ": " .. indent_following_lines(text, "    "), paragraph_place.line_prefix) }
				return edits, nil
			end
			local marked_text = block.text:sub(mark.start_byte + 1, mark.end_byte)
			return source_mapped_document.create_edits_for_serialized_mark(texts, block, place, mark, parsed_document, "Markdown", function(report_data_loss)
				--: is(report_data_loss, nested_markup.DataLossCallback)
				local serializer_extension, mark_markup = syntax.serializer_extension, nil
				--: is(mark_markup, Optional(nested_markup.MarkMarkup))
				if serializer_extension then mark_markup = serializer_extension.serialize_mark(mark, marked_text, block.text, report_data_loss) end
				return mark_markup or serialize_mark(html_serializer, mark, marked_text, block.text, report_data_loss)
			end)
		end,
		create_unmark_edits = function(texts, block, place, mark, parsed_document, keeps_text)
			local mark_place = parsed_document.mark_places[mark]
			if not is_html_text(place) and mark_place and keeps_text and mark_place.inner_start_byte == mark_place.inner_end_byte and mark.start_byte < mark.end_byte then
				return { { part_index = 1, source_start_byte = mark_place.source_start_byte, source_end_byte = mark_place.source_end_byte, text = serialize_text(block.text:sub(mark.start_byte + 1, mark.end_byte), place.line_prefix, syntax.serializer_extension) } }, nil
			end
			return html.create_unmark_edits(texts, block, place, mark, parsed_document, keeps_text)
		end,
		serialize_blocks = function(texts, blocks, previous_block_place)
			local text, error_message = serialize_without_losses(blocks, find_free_footnote_number(texts[1] or ""))
			if not text then return nil, error_message end
			if not previous_block_place then return text .. "\n\n", nil end
			return indent_following_lines("\n\n" .. text, previous_block_place.line_prefix), nil
		end,
		create_suggestion_edits = function(_, _, place, replacement, suggestion)
			if place.syntax_context == "fenced" or place.syntax_context == "code" then return nil, "suggestions can't be added in code" end
			local serialized_text, error_message = serialize_new_text(replacement.replacement_text, place, "text")
			if is_html_text(place) then serialized_text, error_message = html_document_syntax.escape_first_text(replacement.replacement_text, place) end
			if not serialized_text then return nil, error_message end
			return html.create_suggestion_edits(place, replacement, suggestion, serialized_text)
		end,
		complete_edits = function(texts, edits)
			local text, seen_positions = texts[1] or "", {}
			--: is(seen_positions, Map(Number, Boolean))
			for _, edit in ipairs(edits) do
				local edit_byte = edit.source_start_byte
				if edit.syntax_context == "paragraph" and not seen_positions[edit_byte] then
					seen_positions[edit_byte] = true
					local line_start_byte = edit_byte
					while line_start_byte > 0 and text:sub(line_start_byte, line_start_byte) ~= "\n" do line_start_byte = line_start_byte - 1 end
					local text_before = text:sub(line_start_byte + 1, edit_byte):gsub("^[%s>]+", "")
					while true do
						local text_after_marker = text_before:match("^[%-+*]%s+(.*)$") or text_before:match("^%d+[.)]%s+(.*)$")
						if not text_after_marker then break end
						text_before = text_after_marker:gsub("^[%s>]+", "")
					end
					if text_before == "" then
						local text_after = edit.text:find("\n", 1, true) and "" or text:match("^[^\n]*", edit.source_end_byte + 1) or ""
						local line = (edit.text:match("^[^\n]*") or "") .. text_after
						local escaped_line = escape_line_start(line)
						if escaped_line ~= line then
							if escaped_line:sub(1, 1) == "\\" then edit.text = "\\" .. edit.text else edit.text = escape_line_start(edit.text) end
						end
					end
				end
			end
			return edits
		end,
	}
end

-- markdown_serializer: Writes what is added to a document. It has to be for the same syntax.
function M.create_markdown_parser(markdown_serializer, html_serializer, html_document_syntax, event_loop, markdown_syntax)
	--: is(markdown_serializer, markdown_interfaces.MarkdownSerializer); is(html_serializer, html_serializers.HtmlSerializer)
	--: is(html_document_syntax, source_mapped_document.DocumentSyntax); is(event_loop, results.EventLoop); is(markdown_syntax, MarkdownSyntax)
	--: returns(markdown_interfaces.MarkdownParser)
	local document_syntax = create_markdown_document_syntax(markdown_serializer, html_serializer, html_document_syntax, markdown_syntax)
	return { parse_markdown = source_mapped_document.create_parse_function_for_single_text_file(event_loop, M.FORMAT, document_syntax) }
end

function M.create_reader(markdown_parser, run_in_slices)
	--: is(markdown_parser, markdown_interfaces.MarkdownParser); is(run_in_slices, results.RunInSlices)
	--: returns(documents.DocumentReader)
	return { supported_formats = { M.FORMAT }, read_document = function(serialized_document, callback)
		--: is(serialized_document, documents.SerializedDocument)
		--: is(callback, results.ResultCallback(results.WithDataLosses(documents.Document)))
		return document_parsing_session.read_document_in_slices(run_in_slices, serialized_document.content, false, function(session, content)
			local document, _, error_message = markdown_parser.parse_markdown(content, session.pause_if_slice_is_over)
			if not document then return nil, error_message or "" end
			return document, nil
		end, callback)
	end }
end

function M.create_writer(markdown_serializer, event_loop)
	--: is(markdown_serializer, markdown_interfaces.MarkdownSerializer); is(event_loop, results.EventLoop)
	--: returns(documents.DocumentWriter)
	return { supported_formats = { M.FORMAT }, write_document = function(new_document, callback)
		--: is(new_document, documents.NewDocument)
		--: is(callback, results.ResultCallback(results.WithDataLosses(String)))
		local data_losses, title = {}, new_document.title
		--: is(data_losses, List(results.DataLoss))
		local text = markdown_serializer.serialize_blocks_as_markdown(new_document.blocks, nested_markup.create_data_loss_collecting_callback(data_losses), 1)
		if title then text = '---\ntitle: "' .. title:gsub('["\n]', " ") .. '"\n---\n\n' .. text end
		return results.deliver_later(event_loop, callback, results.success_with_data_losses(text .. "\n", data_losses))
	end }
end

M.BlockRule, M.InlineRule, M.MarkdownSerializerExtension = BlockRule, InlineRule, MarkdownSerializerExtension

return M
