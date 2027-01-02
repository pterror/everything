-- Reads reStructuredText, as specified by Docutils (https://docutils.sourceforge.io/docs/ref/rst/restructuredtext.html and directives.html),
-- with the directives and roles of Sphinx (https://www.sphinx-doc.org/en/master/usage/restructuredtext/). Documents can't be changed.
--
-- Other files are never read, whatever a directive says: the document has a link to them. Raw HTML is shown as code. Comments and directives
-- that only make entries in an index aren't shown. Definition lists, field lists and option lists are the same groups as in documents.html.
-- Blocks and their targets are found first, and inline markup is parsed afterwards, as a reference can precede its target.
local document_parsing_session = require("documents.document_parsing_session")
local documents = require("documents.document")
local inline_markup = require("documents.restructuredtext_inline_markup")
local line_based_markup = require("documents.line_based_markup")
local long_block_division = require("documents.long_block_division")
local results = require("results")
local tables = require("documents.restructuredtext_tables")
local utf8 = require("unicode.utf8")

local M = {}

--: local Block = documents.DocumentBlock
--: local MarkupLines = line_based_markup.MarkupLines
--: local JoinedMarkup = line_based_markup.JoinedMarkup

M.FORMAT = { name = "reStructuredText", file_extension = "rst" } --: is(M.FORMAT, documents.DocumentFormat)

local MAX_BLOCK_DEPTH = 40
local MAX_CONTENTS_LISTS = 100
local BULLET_CHARACTERS = { ["*"] = true, ["+"] = true, ["-"] = true, ["•"] = true, ["‣"] = true, ["⁃"] = true } --: is(BULLET_CHARACTERS, Set(String))
-- Fields at the beginning of a document that Sphinx reads and doesn't show.
local SPHINX_METADATA_FIELDS = { orphan = true, tocdepth = true, nocomments = true, nosearch = true } --: is(SPHINX_METADATA_FIELDS, Set(String))

-- is_title_text: The whole text is a title.
--: extends(RstPendingText, line_based_markup.PendingInlineMarkup)
--: RstPendingText = { pending_text_block = documents.TextBlock, pending_markup = JoinedMarkup, keeps_line_breaks = Boolean, is_title_text = Boolean }
-- directive_argument: The text before the options. directive_content: The text after them. whole_directive_content: All but the options, for
-- directives without an argument.
-- directive_first_line, directive_last_line: All of it.
--: RstDirective = { directive_name = String, directive_argument = JoinedMarkup, directive_options = Map(String, String), directive_option_lines = Map(String, Number), directive_content = MarkupLines, whole_directive_content = MarkupLines, directive_lines = MarkupLines, directive_first_line = Number, directive_last_line = Number }
--: RstContentsList = { contents_group = documents.GroupBlock, contents_depth = Number, contents_first_heading = Number, is_local_contents = Boolean }
-- footnote_group: Shown where the footnote is defined if nothing refers to it. containing_block_list: The list that it's in.
--: RstFootnoteGroup = { grouped_footnote = inline_markup.RstFootnote, footnote_group = documents.GroupBlock, containing_block_list = List(Block) }

local RstParser = {}
RstParser.__index = RstParser
--: RstDirectiveHandler = Function({ RstParser, RstDirective, List(Block), Number }, {})

function RstParser.new(session)
	--: is(session, document_parsing_session.DocumentParsingSession)
	local headings, pending_texts, targets, anonymous_targets, pending_target_names, text_source_maps, link_targets, contents_lists, footnote_groups, section_styles, author_names = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
	--: is(headings, List(documents.HeadingBlock)); is(pending_texts, List(RstPendingText)); is(targets, Map(String, inline_markup.RstTarget)); is(anonymous_targets, List(inline_markup.RstTarget)); is(pending_target_names, List(inline_markup.RstTarget)); is(text_source_maps, line_based_markup.TextSourceMaps); is(link_targets, List(documents.LinkTarget))
	--: is(contents_lists, List(RstContentsList)); is(footnote_groups, List(RstFootnoteGroup)); is(section_styles, List(String)); is(author_names, List(String))
	local substitutions, footnotes_by_label, unlabeled_footnotes, symbol_footnotes, citations, base_roles, pending_links = {}, {}, {}, {}, {}, {}, {}
	--: is(substitutions, Map(String, inline_markup.RstSubstitution)); is(footnotes_by_label, Map(String, inline_markup.RstFootnote)); is(unlabeled_footnotes, List(inline_markup.RstFootnote)); is(symbol_footnotes, List(inline_markup.RstFootnote)); is(citations, Map(String, Boolean)); is(base_roles, Map(String, String)); is(pending_links, List(inline_markup.RstPendingLink))
	local inline_context = { inline_parsing_session = session, reference_targets = targets, inline_text_block = nil, substitutions = substitutions, footnotes_by_label = footnotes_by_label, unlabeled_footnotes = unlabeled_footnotes, symbol_footnotes = symbol_footnotes, citations = citations, base_roles = base_roles,
		pending_links = pending_links, substituted_byte_count = 0, substitution_depth = 0 } --: is(inline_context, inline_markup.RstInlineContext)
	local self = setmetatable({ session = session, is_stopped = false, headings = headings, pending_texts = pending_texts, targets = targets, anonymous_targets = anonymous_targets, pending_targets = pending_target_names, text_source_maps = text_source_maps, link_targets = link_targets, contents_lists = contents_lists,
		footnote_groups = footnote_groups, section_styles = section_styles, author_names = author_names, document_title = nil, code_language = nil, inline_context = inline_context }, RstParser)
	--: is(self.document_title, Optional(String)); is(self.code_language, Optional(String))
	return self
end

-- Also adds it if the document has too many parts, as it can contain some of them. Nothing else is parsed then.
function RstParser:add_block(block_list, block)
	--: is(block_list, List(Block)); is(block, Block)
	--: returns()
	if not self.session.count_document_parts(1) then self.is_stopped = true end
	block_list[#block_list + 1] = block
end

function RstParser:copy_lines(lines, first_line, last_line, first_line_column, column)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(first_line_column, Number); is(column, Number)
	--: returns(MarkupLines)
	return line_based_markup.copy_markup_lines(lines, first_line, last_line, first_line_column, column, self.session.pause_if_slice_is_over)
end
function RstParser:join_lines(lines, first_line, last_line, removes_indentation)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(removes_indentation, Boolean)
	--: returns(JoinedMarkup)
	return line_based_markup.join_markup_lines(lines, first_line, last_line, removes_indentation, self.session.pause_if_slice_is_over)
end
function RstParser:get_common_indentation(lines, first_line, last_line)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number)
	--: returns(Number)
	return line_based_markup.get_common_indentation(lines, first_line, last_line, self.session.pause_if_slice_is_over)
end

-- Targets that precede this text lead to it.
function RstParser:resolve_pending_targets(text_block)
	--: is(text_block, documents.TextBlock)
	--: returns()
	if #self.pending_targets == 0 then return end
	for _, target in ipairs(self.pending_targets) do target.target_block = text_block end
	self.pending_targets = {}
end

-- Adds a block whose inline markup is parsed later.
function RstParser:add_text_block(block_list, text_block, joined_markup, keeps_line_breaks)
	--: is(block_list, List(Block)); is(text_block, documents.TextBlock); is(joined_markup, JoinedMarkup); is(keeps_line_breaks, Boolean)
	--: returns()
	self:resolve_pending_targets(text_block)
	local pending_text = { pending_text_block = text_block, pending_markup = joined_markup, keeps_line_breaks = keeps_line_breaks, is_title_text = false } --: is(pending_text, RstPendingText)
	self.pending_texts[#self.pending_texts + 1] = pending_text
	self:add_block(block_list, text_block)
end
function RstParser:add_paragraph(block_list, joined_markup)
	--: is(block_list, List(Block)); is(joined_markup, JoinedMarkup)
	--: returns()
	if joined_markup.joined_text:find("%S") then self:add_text_block(block_list, { discriminator = "paragraph", text = "", marks = {} }, joined_markup, false) end
end
-- Adds a title that isn't a heading.
function RstParser:add_title(block_list, joined_markup)
	--: is(block_list, List(Block)); is(joined_markup, JoinedMarkup)
	--: returns()
	self:add_paragraph(block_list, joined_markup)
	local pending_text = self.pending_texts[#self.pending_texts]
	if pending_text and pending_text.pending_markup == joined_markup then pending_text.is_title_text = true end
end
function RstParser:add_group(block_list, group_role, blocks)
	--: is(block_list, List(Block)); is(group_role, String); is(blocks, List(Block))
	--: returns()
	if #blocks > 0 then self:add_block(block_list, { discriminator = "group", group_role = group_role, blocks = blocks }) end
end
function RstParser:add_strong_text(block_list, text)
	--: is(block_list, List(Block)); is(text, String)
	--: returns()
	self:add_block(block_list, line_based_markup.create_strong_text_paragraph(text))
end
function RstParser:add_code(block_list, lines, first_line, last_line, column, language)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(column, Number); is(language, Optional(String))
	--: returns()
	first_line, last_line = line_based_markup.find_line_range_without_empty_edge_lines(lines, first_line, last_line)
	if last_line < first_line then return end
	local code_block = line_based_markup.create_code_block(lines, first_line, last_line, column, language, self.text_source_maps, self.session.pause_if_slice_is_over)
	self:resolve_pending_targets(code_block)
	self:add_block(block_list, code_block)
end
function RstParser:add_unread_markup(block_list, lines, first_line, last_line, singular_description, plural_description, reason)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(singular_description, String); is(plural_description, String); is(reason, String)
	--: returns()
	self.session.report_unread_content(singular_description, plural_description, reason)
	self:add_code(block_list, lines, first_line, last_line, 0, "rst")
end

-- Lines that belong together ---------------------------------------------------------------------------------------------------

-- Returns the last line before one with less indentation, without empty lines at the end. first_line itself always belongs to it.
function RstParser:find_indented_end(lines, first_line, indentation)
	--: is(lines, MarkupLines); is(first_line, Number); is(indentation, Number)
	--: returns(Number)
	local last_line = first_line
	for line = first_line + 1, #lines.line_texts do
		local text = lines.line_texts[line] or ""
		if text ~= "" then
			if line_based_markup.get_indentation(text) < indentation then break end
			last_line = line
		end
		self.session.pause_if_slice_is_over()
	end
	return last_line
end

-- Returns the content of an item whose first line has a marker before this column. next_line: The line after it.
function RstParser:get_item_lines(lines, first_line, column)
	--: is(lines, MarkupLines); is(first_line, Number); is(column, Number)
	--: returns(MarkupLines, Number)
	local last_line = self:find_indented_end(lines, first_line, column)
	return self:copy_lines(lines, first_line, last_line, column, column), last_line + 1
end

-- The same if the following lines have an indentation of their own, as in directives, footnotes and fields.
function RstParser:get_explicit_item_lines(lines, first_line, column)
	--: is(lines, MarkupLines); is(first_line, Number); is(column, Number)
	--: returns(MarkupLines, Number)
	local last_line = self:find_indented_end(lines, first_line, 1)
	return self:copy_lines(lines, first_line, last_line, column, self:get_common_indentation(lines, first_line + 1, last_line)), last_line + 1
end

-- Returns the last line before an empty one.
function RstParser:find_paragraph_end(lines, first_line)
	--: is(lines, MarkupLines); is(first_line, Number)
	--: returns(Number)
	local line = first_line
	while (lines.line_texts[line + 1] or "") ~= "" do
		line = line + 1
		self.session.pause_if_slice_is_over()
	end
	return line
end

-- Lists ------------------------------------------------------------------------------------------------------------------------

-- Returns the bullet and the column at which the text begins.
local function match_bullet(text)
	--: is(text, String)
	--: returns(Optional(String), Number)
	local bullet = text:match("^[*+%-]") or text:match("^\226[\128-\191][\128-\191]")
	if not bullet or not BULLET_CHARACTERS[bullet] then return nil, 0 end
	if #text == #bullet then return bullet, #bullet + 1 end
	local spaces = text:match("^ +", #bullet + 1)
	return spaces and bullet or nil, #bullet + #(spaces or "")
end

local ROMAN_DIGITS = { i = 1, v = 5, x = 10, l = 50, c = 100, d = 500, m = 1000 } --: is(ROMAN_DIGITS, Map(String, Number))
local function number_from_roman_numeral(numeral)
	--: is(numeral, String)
	--: returns(Optional(Number))
	local value, previous_digit = 0, 0
	for i = #numeral, 1, -1 do
		local digit = ROMAN_DIGITS[numeral:sub(i, i)]
		if not digit then return nil end
		if digit < previous_digit then value = value - digit else value, previous_digit = value + digit, digit end
	end
	return value
end

-- enumerator_format: The punctuation and the kind of numbers, which are the same for all items of a list.
-- enumerator_number: nil for "#".
--: RstEnumerator = { enumerator_format = String, enumerator_number = Optional(Number), enumerator_column = Number }
-- previous_format: That of the item before, as "i" can be a letter or a numeral.
local function match_enumerator(text, previous_format)
	--: is(text, String); is(previous_format, Optional(String))
	--: returns(Optional(RstEnumerator))
	local opening, label, closing, spaces = text:match("^(%(?)([%w#]+)([.)])( *)")
	if not opening or not label or not closing or not spaces or #label > 12 or opening == "(" and closing ~= ")" or spaces == "" and #text > #opening + #label + 1 then return nil end
	local punctuation, number, kind = opening .. closing, nil, "" --: is(number, Optional(Number)); is(kind, String)
	local lowercase_label = label:lower()
	local is_uniform = label == lowercase_label or label == label:upper()
	local case = label == lowercase_label and "lower" or "upper"
	if label == "#" then kind = previous_format and previous_format:sub(#punctuation + 1) or "arabic"
	elseif label:find("^%d+$") then kind, number = "arabic", tonumber(label)
	elseif not is_uniform or not label:find("^%a+$") then return nil
	elseif #label == 1 and (previous_format and previous_format == punctuation .. case .. "letter" or not previous_format and lowercase_label ~= "i" or previous_format and not number_from_roman_numeral(lowercase_label)) then kind, number = case .. "letter", (lowercase_label:byte() or 97) - 96
	else
		kind, number = case .. "roman", number_from_roman_numeral(lowercase_label)
		if not number then return nil end
	end
	return { enumerator_format = punctuation .. kind, enumerator_number = number, enumerator_column = #opening + #label + 1 + math.max(1, #spaces) }
end

-- A line such as "A. Einstein was a physicist" only begins a list if the next one fits.
local function begins_enumerated_item(lines, line, enumerator)
	--: is(lines, MarkupLines); is(line, Number); is(enumerator, RstEnumerator)
	--: returns(Boolean)
	local next_text = lines.line_texts[line + 1] or ""
	if next_text == "" or next_text:sub(1, 1) == " " then return true end
	local next_enumerator = match_enumerator(next_text, enumerator.enumerator_format)
	return next_enumerator ~= nil and next_enumerator.enumerator_format == enumerator.enumerator_format and (not next_enumerator.enumerator_number or next_enumerator.enumerator_number == (enumerator.enumerator_number or 1) + 1)
end

-- Adds the item of a list that begins in this line to `items`. Returns the next line that isn't empty.
function RstParser:parse_list_item(items, lines, line, text_column, depth)
	--: is(items, List(documents.ListItem)); is(lines, MarkupLines); is(line, Number); is(text_column, Number); is(depth, Number)
	--: returns(Number)
	local item_lines, next_line = self:get_item_lines(lines, line, text_column)
	items[#items + 1] = { blocks = self:parse_blocks(item_lines, depth + 1), is_checked = nil }
	if not self.session.count_document_parts(1) then self.is_stopped = true end
	while next_line <= #lines.line_texts and lines.line_texts[next_line] == "" do next_line = next_line + 1 end
	return next_line
end

function RstParser:parse_bullet_list(block_list, lines, first_line, bullet, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(bullet, String); is(depth, Number)
	--: returns(Number)
	local items, line = {}, first_line --: is(items, List(documents.ListItem))
	while not self.is_stopped do
		local item_bullet, column = match_bullet(lines.line_texts[line] or "")
		if item_bullet ~= bullet then break end
		line = self:parse_list_item(items, lines, line, column, depth)
	end
	self:add_block(block_list, { discriminator = "list", items = items, is_ordered = false, first_item_number = 1 })
	return line
end

function RstParser:parse_enumerated_list(block_list, lines, first_line, first_enumerator, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(first_enumerator, RstEnumerator); is(depth, Number)
	--: returns(Number)
	local items, line, enumerator, first_number = {}, first_line, first_enumerator, first_enumerator.enumerator_number or 1 --: is(items, List(documents.ListItem)); is(enumerator, RstEnumerator)
	if first_enumerator.enumerator_format:find("%a+") and not first_enumerator.enumerator_format:find("arabic", 1, true) then self.session.report_unread_content("the kind of numbers of a list", "kinds of numbers of lists", "letters and Roman numerals are shown as numbers") end
	while not self.is_stopped do
		line = self:parse_list_item(items, lines, line, enumerator.enumerator_column, depth)
		local next_enumerator = match_enumerator(lines.line_texts[line] or "", first_enumerator.enumerator_format)
		if not next_enumerator or next_enumerator.enumerator_format ~= first_enumerator.enumerator_format or next_enumerator.enumerator_number and next_enumerator.enumerator_number ~= first_number + #items or not begins_enumerated_item(lines, line, next_enumerator) then break end
		enumerator = next_enumerator
	end
	self:add_block(block_list, { discriminator = "list", items = items, is_ordered = true, first_item_number = first_number })
	return line
end

-- Returns the name of a field such as ":author: text", and the column at which its text begins.
local function match_field(text)
	--: is(text, String)
	--: returns(Optional(String), Number)
	if not text:find("^:[^: `]") and not text:find("^:[^: ]") then return nil, 0 end
	local position = 2
	while true do
		local colon_position = text:find("[:\\]", position)
		if not colon_position then return nil, 0 end
		if text:byte(colon_position) == 92 then position = colon_position + 2
		else
			local spaces = text:match("^ +", colon_position + 1)
			if (spaces or colon_position == #text) and text:byte(colon_position - 1) ~= 32 then return text:sub(2, colon_position - 1), colon_position + math.max(1, #(spaces or "")) end
			position = colon_position + 1
		end
	end
end

-- Returns the options such as "-a FILE, --all=FILE", and the column at which the description begins.
local function match_options(text)
	--: is(text, String)
	--: returns(Optional(String), Number)
	if not text:find("^[%-/]") or not (text:find("^%-%w") or text:find("^%-%-%w") or text:find("^/%u") or text:find("^%+%w")) then return nil, 0 end
	local options, next_column = text:match("^(.-)  +()%S")
	if not options or type(next_column) ~= "number" then options, next_column = text, #text + 1 end
	for option in (options .. ", "):gmatch("(.-), ") do
		local argument = option:match("^%-[%w?] ?(.*)$") or option:match("^%-%-?[%w][%w_%-]*[ =]?(.*)$") or option:match("^/%u%w*[ =]?(.*)$")
		if not argument or not (argument == "" or argument:find("^%a[%w_%-]*$") or argument:find("^<[^<>]+>$")) then return nil, 0 end
	end
	return options, next_column - 1
end

-- Reads a list of names with a description each. match_name: Returns the name, and the column at which the description begins.
function RstParser:parse_described_names(block_list, lines, first_line, match_name, is_code, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(match_name, Function({ String }, { Optional(String), Number })); is(is_code, Boolean); is(depth, Number)
	--: returns(Number)
	local blocks, line, is_document_start = {}, first_line, depth == 0 and #self.pending_texts <= 1 and not is_code --: is(blocks, List(Block))
	while not self.is_stopped do
		local name, column = match_name(lines.line_texts[line] or "")
		if not name then break end
		local description_lines, next_line = self:get_explicit_item_lines(lines, line, column)
		if is_document_start and name:lower() == "author" or name:lower() == "authors" then
			local author_name = line_based_markup.remove_trailing_space((description_lines.line_texts[1] or ""):gsub("[<;,].*$", ""))
			if is_document_start and author_name ~= "" then self.author_names[#self.author_names + 1] = author_name end
		end
		if not (is_document_start and SPHINX_METADATA_FIELDS[name:lower()]) then
			local term_blocks = {} --: is(term_blocks, List(Block))
			local name_markup = line_based_markup.create_joined_markup_from_line_part(lines, line, is_code and 1 or 2, is_code and #name or #name + 1)
			if is_code then self:add_block(term_blocks, { discriminator = "paragraph", text = name, marks = { { discriminator = "code", start_byte = 0, end_byte = #name } } }) else self:add_paragraph(term_blocks, name_markup) end
			self:add_group(blocks, "term", term_blocks)
			self:add_group(blocks, "definition", self:parse_blocks(description_lines, depth + 1))
		end
		line = next_line
		while line <= #lines.line_texts and lines.line_texts[line] == "" do line = line + 1 end
	end
	self:add_group(block_list, "definitions", blocks)
	return line
end

function RstParser:parse_definition_list(block_list, lines, first_line, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(depth, Number)
	--: returns(Number)
	local blocks, line = {}, first_line --: is(blocks, List(Block))
	while not self.is_stopped do
		local text, next_text = lines.line_texts[line] or "", lines.line_texts[line + 1] or ""
		if line > first_line and (text == "" or text:sub(1, 1) == " " or next_text:sub(1, 1) ~= " " or text:find("^%.%. ") or match_bullet(text)) then break end
		local term_blocks, last_line = {}, self:find_indented_end(lines, line + 1, 1) --: is(term_blocks, List(Block))
		-- A classifier follows " : ".
		self:add_paragraph(term_blocks, line_based_markup.create_joined_markup_from_line_part(lines, line, 1, #text))
		self:add_group(blocks, "term", term_blocks)
		local indentation = self:get_common_indentation(lines, line + 1, last_line)
		self:add_group(blocks, "definition", self:parse_blocks(self:copy_lines(lines, line + 1, last_line, indentation, indentation), depth + 1))
		line = last_line + 1
		while line <= #lines.line_texts and lines.line_texts[line] == "" do line = line + 1 end
	end
	self:add_group(block_list, "definitions", blocks)
	return line
end

-- "| " before each line. The lines aren't joined, and indentation is kept.
function RstParser:parse_line_block(block_list, lines, first_line)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number)
	--: returns(Number)
	local last_line, line_texts, line_source_bytes = self:find_paragraph_end(lines, first_line), {}, {} --: is(line_texts, List(String)); is(line_source_bytes, List(Number))
	local next_line = last_line + 1
	for line = first_line, last_line do
		local text, source_byte = lines.line_texts[line] or "", lines.line_source_bytes[line] or 0
		if text:find("^| ") or text == "|" then
			local content = text:sub(3)
			local indentation = line_based_markup.get_indentation(content)
			-- An escaped space after the line break keeps the lines apart, which inline markup would join.
			line_texts[#line_texts + 1], line_source_bytes[#line_source_bytes + 1] = ("\u{A0}"):rep(indentation) .. content:sub(indentation + 1), source_byte + 2 - indentation
		elseif text:sub(1, 1) == " " and #line_texts > 0 then
			local indentation = line_based_markup.get_indentation(text)
			line_texts[#line_texts] = (line_texts[#line_texts] or "") .. " " .. text:sub(indentation + 1)
		else
			next_line = line
			break
		end
		self.session.pause_if_slice_is_over()
	end
	local lines_of_text = { line_texts = line_texts, line_source_bytes = line_source_bytes } --: is(lines_of_text, MarkupLines)
	self:add_text_block(block_list, { discriminator = "paragraph", text = "", marks = {} }, self:join_lines(lines_of_text, 1, #line_texts, false), true)
	return next_line
end

-- Sections and paragraphs ------------------------------------------------------------------------------------------------------

-- Returns the character that the line consists of, or nil.
local function match_adornment(text)
	--: is(text, String)
	--: returns(Optional(String))
	local character = text:match("^%p")
	if not character then return nil end
	return text == character:rep(#text) and character or nil
end

local function get_display_width(text)
	--: is(text, String)
	--: returns(Number)
	local _, character_count = text:gsub("[^\128-\191]", "")
	return character_count
end

function RstParser:add_heading(block_list, section_style, lines, line)
	--: is(block_list, List(Block)); is(section_style, String); is(lines, MarkupLines); is(line, Number)
	--: returns()
	local level = nil --: is(level, Optional(Number))
	for i, known_style in ipairs(self.section_styles) do if known_style == section_style then level = i end end
	if not level then
		level = #self.section_styles + 1
		self.section_styles[level] = section_style
	end
	local heading = { discriminator = "heading", text = "", marks = {}, level = level, name = nil } --: is(heading, documents.HeadingBlock)
	self.headings[#self.headings + 1] = heading
	local text = lines.line_texts[line] or ""
	self:add_text_block(block_list, heading, line_based_markup.create_joined_markup_from_line_part(lines, line, line_based_markup.get_indentation(text) + 1, #text), false)
end

-- Returns the line after the title or the transition, or nil if there is none.
function RstParser:parse_adornment(block_list, lines, line)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(line, Number)
	--: returns(Optional(Number))
	local text = lines.line_texts[line] or ""
	local character, title = match_adornment(text), lines.line_texts[line + 1] or ""
	if not character then return nil end
	local underline = lines.line_texts[line + 2] or ""
	if title ~= "" and match_adornment(underline) == character and (#text >= 4 or #text >= get_display_width(title:match("^ *(.*)$") or "")) and #underline >= math.min(4, #text) then
		self:add_heading(block_list, character .. character, lines, line + 1)
		return line + 3
	end
	if #text < 4 or title ~= "" then return nil end
	self:add_block(block_list, { discriminator = "thematic break" })
	return line + 1
end

-- Adds the paragraph. After "::", it's followed by a literal block. Returns the line after them.
function RstParser:parse_paragraph(block_list, lines, first_line)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number)
	--: returns(Number)
	local last_line = first_line
	while true do
		local next_text = lines.line_texts[last_line + 1] or ""
		if next_text == "" or next_text:sub(1, 1) == " " then break end
		last_line = last_line + 1
		self.session.pause_if_slice_is_over()
	end
	local joined_markup, next_line = self:join_lines(lines, first_line, last_line, false), last_line + 1
	local text = joined_markup.joined_text
	if text:sub(-2) ~= "::" or text:sub(-3) == "\\::" then
		self:add_paragraph(block_list, joined_markup)
		return next_line
	end
	local shown_text = (text == "::" or text:find("%s::$")) and line_based_markup.remove_trailing_space(text:sub(1, -3)) or text:sub(1, -2)
	self:add_paragraph(block_list, { joined_text = shown_text, joined_line_offsets = joined_markup.joined_line_offsets, joined_line_source_bytes = joined_markup.joined_line_source_bytes })
	while next_line <= #lines.line_texts and lines.line_texts[next_line] == "" do next_line = next_line + 1 end
	local code_text = lines.line_texts[next_line] or ""
	local quote_character = code_text:match("^%p")
	if code_text:sub(1, 1) == " " then
		local code_end = self:find_indented_end(lines, next_line, 1)
		self:add_code(block_list, lines, next_line, code_end, self:get_common_indentation(lines, next_line, code_end), self.code_language)
		return code_end + 1
	elseif quote_character then
		local code_end = next_line
		while (lines.line_texts[code_end + 1] or ""):sub(1, 1) == quote_character do code_end = code_end + 1 end
		self:add_code(block_list, lines, next_line, code_end, 0, self.code_language)
		return code_end + 1
	end
	return next_line
end

-- Indented paragraphs. "-- name" at the end is who is quoted, and begins another quote after it.
function RstParser:parse_block_quote(block_list, lines, first_line, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(depth, Number)
	--: returns(Number)
	local last_line = self:find_indented_end(lines, first_line, 1)
	local indentation = self:get_common_indentation(lines, first_line, last_line)
	local quoted_lines = self:copy_lines(lines, first_line, last_line, indentation, indentation)
	self:add_quote_blocks(block_list, quoted_lines, depth)
	return last_line + 1
end

function RstParser:add_quote_blocks(block_list, quoted_lines, depth)
	--: is(block_list, List(Block)); is(quoted_lines, MarkupLines); is(depth, Number)
	--: returns()
	local first_line, line, line_count = 1, 1, #quoted_lines.line_texts
	while line <= line_count and not self.is_stopped do
		local text = quoted_lines.line_texts[line] or ""
		local dashes = text:match("^%-%-%-? *%f[^ %-]") or text:match("^— *%f[^ ]")
		if dashes and line > first_line and quoted_lines.line_texts[line - 1] == "" then
			local attribution_end = self:find_paragraph_end(quoted_lines, line)
			local blocks = self:parse_blocks(self:copy_lines(quoted_lines, first_line, line - 1, 0, 0), depth + 1)
			local attribution_lines = self:copy_lines(quoted_lines, line, attribution_end, #dashes, 0)
			attribution_lines.line_texts[1] = "— " .. (attribution_lines.line_texts[1] or "")
			self:add_paragraph(blocks, self:join_lines(attribution_lines, 1, #attribution_lines.line_texts, true))
			self:add_block(block_list, { discriminator = "quote", blocks = blocks })
			first_line, line = attribution_end + 1, attribution_end + 1
		else line = line + 1 end
		self.session.pause_if_slice_is_over()
	end
	if first_line > line_count then return end
	local blocks = self:parse_blocks(first_line == 1 and quoted_lines or self:copy_lines(quoted_lines, first_line, line_count, 0, 0), depth + 1)
	if #blocks > 0 then self:add_block(block_list, { discriminator = "quote", blocks = blocks }) end
end

-- Tables -----------------------------------------------------------------------------------------------------------------------

function RstParser:add_table(block_list, rows, depth)
	--: is(block_list, List(Block)); is(rows, tables.RstTableRows); is(depth, Number)
	--: returns()
	local table_rows = {} --: is(table_rows, List(List(documents.DocumentTableCell)))
	for i, row in ipairs(rows) do
		local cells = {} --: is(cells, List(documents.DocumentTableCell))
		for k, cell in ipairs(row) do
			if self.is_stopped then break end
			if not self.session.count_document_parts(cell.table_cell_column_span) then self.is_stopped = true end
			cells[k] = { blocks = self:parse_blocks(cell.table_cell_lines, depth + 1), is_header = cell.is_table_header_cell, align = nil, column_span = cell.table_cell_column_span, row_span = cell.table_cell_row_span }
		end
		table_rows[i] = cells
	end
	self:add_block(block_list, { discriminator = "table", rows = table_rows })
end

-- Returns the line after the table, or nil if there is none.
function RstParser:parse_table(block_list, lines, first_line, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(depth, Number)
	--: returns(Optional(Number))
	local text, last_line, rows = lines.line_texts[first_line] or "", nil, nil --: is(last_line, Optional(Number)); is(rows, Optional(tables.RstTableRows))
	if tables.is_grid_table_border(text) then
		local table_end = first_line
		while (lines.line_texts[table_end + 1] or ""):find("^[+|]") do table_end = table_end + 1 end
		last_line, rows = table_end, tables.parse_grid_table(lines, first_line, table_end, self.session.pause_if_slice_is_over)
	elseif tables.is_simple_table_border(text) then
		last_line = tables.find_simple_table_end(lines, first_line)
		if not last_line then return nil end
		rows = tables.parse_simple_table(lines, first_line, last_line, self.session.pause_if_slice_is_over)
	end
	if not last_line then return nil end
	if rows then self:add_table(block_list, rows, depth) else self:add_unread_markup(block_list, lines, first_line, last_line, "a table", "tables", "the cells aren't divided correctly") end
	return last_line + 1
end

-- Footnotes, targets and comments ----------------------------------------------------------------------------------------------

function RstParser:add_footnote(block_list, label, blocks, is_citation)
	--: is(block_list, List(Block)); is(label, String); is(blocks, List(Block)); is(is_citation, Boolean)
	--: returns()
	local label_text = "[" .. label .. "]"
	local term, context = { discriminator = "paragraph", text = label_text, marks = {} }, self.inline_context --: is(term, documents.ParagraphBlock)
	local group = { discriminator = "group", group_role = "definitions", blocks = { { discriminator = "group", group_role = "term", blocks = { term } }, { discriminator = "group", group_role = "definition", blocks = blocks } } } --: is(group, documents.GroupBlock)
	if is_citation then
		local name = inline_markup.normalize_reference_name(label)
		context.citations[name], self.targets[name] = true, inline_markup.create_block_target(term)
		return self:add_block(block_list, group)
	end
	local footnote = { footnote_label = label, footnote_blocks = blocks, is_referenced = false } --: is(footnote, inline_markup.RstFootnote)
	if label == "#" then context.unlabeled_footnotes[#context.unlabeled_footnotes + 1] = footnote
	elseif label == "*" then context.symbol_footnotes[#context.symbol_footnotes + 1] = footnote
	else
		local name = label:gsub("^#", ""):lower()
		context.footnotes_by_label[name] = context.footnotes_by_label[name] or footnote
	end
	local footnote_group = { grouped_footnote = footnote, footnote_group = group, containing_block_list = block_list } --: is(footnote_group, RstFootnoteGroup)
	self.footnote_groups[#self.footnote_groups + 1] = footnote_group
	self:add_block(block_list, group)
end

-- ".. _name: destination" and "__ destination". name: nil for an anonymous target.
function RstParser:add_target(name, destination_lines)
	--: is(name, Optional(String)); is(destination_lines, MarkupLines)
	--: returns()
	local destination = line_based_markup.remove_trailing_space(table.concat(destination_lines.line_texts, "\n"):gsub("%f[\n]\n%s*", ""):gsub("^%s+", ""))
	local target = inline_markup.create_block_target(nil)
	if destination == "" then self.pending_targets[#self.pending_targets + 1] = target
	else
		local referenced_name = destination:match("^`(.*)`_$") or destination:match("^([%w\128-\255][^%s/:]*)_$")
		target.target_destination, target.is_destination_a_name = inline_markup.remove_backslash_escapes(referenced_name or destination), referenced_name ~= nil
	end
	if name then self.targets[inline_markup.normalize_reference_name(inline_markup.remove_backslash_escapes(name))] = target else self.anonymous_targets[#self.anonymous_targets + 1] = target end
end

-- What follows ".. ". Returns the line after it.
function RstParser:parse_explicit_markup(block_list, lines, first_line, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(depth, Number)
	--: returns(Number)
	local text = lines.line_texts[first_line] or ""
	local column = #(text:match("^%.%. *") or "")
	local rest = text:sub(column + 1)
	if rest == "" and (lines.line_texts[first_line + 1] or "") == "" then return first_line + 1 end
	local footnote_label = rest:match("^%[([#*]?[%w\128-\255%-_.:+]*)%]%f[ %z]")
	if footnote_label and footnote_label ~= "" then
		local content_column = column + #footnote_label + 2
		local footnote_lines, next_line = self:get_explicit_item_lines(lines, first_line, content_column + #(text:match("^ *", content_column + 1) or ""))
		self:add_footnote(block_list, footnote_label, self:parse_blocks(footnote_lines, depth + 1), not footnote_label:find("^[#*]") and not footnote_label:find("^%d+$"))
		return next_line
	end
	local target_name, target_end = rest:match("^_`([^`]+)`:()")
	if not target_name and rest:sub(1, 1) == "_" and rest:sub(1, 2) ~= "_ " then
		local position = 2
		while true do
			local colon_position = rest:find("[:\\]", position)
			if not colon_position then break end
			if rest:byte(colon_position) == 92 then position = colon_position + 2
			elseif colon_position == #rest or rest:byte(colon_position + 1) == 32 then
				target_name, target_end = rest:sub(2, colon_position - 1), colon_position + 1
				break
			else position = colon_position + 1 end
		end
	end
	if target_name and type(target_end) == "number" then
		local target_lines, next_line = self:get_explicit_item_lines(lines, first_line, column + target_end - 1)
		self:add_target(target_name ~= "_" and target_name or nil, target_lines)
		return next_line
	end
	local substitution_name, directive_column = rest:match("^|([^|]+)| +()")
	if substitution_name and type(directive_column) == "number" then
		local directive, next_line = self:match_directive(lines, first_line, column + directive_column - 1)
		if directive then
			self:add_substitution_definition(substitution_name, directive)
			return next_line
		end
	end
	local directive, next_line = self:match_directive(lines, first_line, column)
	if directive then
		self:parse_directive(directive, block_list, depth)
		return next_line
	end
	-- A comment.
	return self:find_indented_end(lines, first_line, 1) + 1
end

-- Directives -------------------------------------------------------------------------------------------------------------------

-- Returns the directive whose name begins at this column, and the line after it.
function RstParser:match_directive(lines, first_line, column)
	--: is(lines, MarkupLines); is(first_line, Number); is(column, Number)
	--: returns(Optional(RstDirective), Number)
	local text = (lines.line_texts[first_line] or ""):sub(column + 1)
	local name = text:sub(1, 100):match("^([%w\128-\255][%w\128-\255%-_.:+]-) ?::%f[ %z]")
	if not name then return nil, first_line end
	local content_column = column + #(text:match("^[^ ]- ?:: *", 1) or text)
	local directive_lines, next_line = self:get_explicit_item_lines(lines, first_line, content_column)
	local line_count, options, option_lines = #directive_lines.line_texts, {}, {} --: is(options, Map(String, String)); is(option_lines, Map(String, Number))
	-- The argument extends to the options or an empty line.
	local argument_end, line = 0, 1
	while line <= line_count and directive_lines.line_texts[line] ~= "" and not match_field(directive_lines.line_texts[line] or "") do
		argument_end, line = line, line + 1
		self.session.pause_if_slice_is_over()
	end
	if line == 1 and (directive_lines.line_texts[1] or "") == "" then line = 2 end
	local options_start = line
	while line <= line_count do
		local option_name, option_column = match_field(directive_lines.line_texts[line] or "")
		if not option_name then break end
		local option_end = self:find_indented_end(directive_lines, line, 1)
		local value_lines = self:copy_lines(directive_lines, line, option_end, option_column, 0)
		options[option_name:lower()], option_lines[option_name:lower()] = self:join_lines(value_lines, 1, #value_lines.line_texts, true).joined_text, line
		line = option_end + 1
		if (directive_lines.line_texts[line] or "") == "" then break end
	end
	local content = self:copy_lines(directive_lines, line, line_count, 0, 0)
	local whole_content = content
	if argument_end > 0 then
		-- The options are between the first lines and the others, so they have to be left out.
		whole_content = self:copy_lines(directive_lines, 1, options_start - 1, 0, 0)
		for i = 1, #content.line_texts do whole_content.line_texts[#whole_content.line_texts + 1], whole_content.line_source_bytes[#whole_content.line_source_bytes + 1] = content.line_texts[i] or "", content.line_source_bytes[i] or 0 end
	end
	return { directive_name = name:lower(), directive_argument = self:join_lines(directive_lines, 1, argument_end, true), directive_options = options, directive_option_lines = option_lines, directive_content = content, whole_directive_content = whole_content,
		directive_lines = lines, directive_first_line = first_line, directive_last_line = next_line - 1 }, next_line
end

local DIRECTIVE_HANDLERS = {} --: is(DIRECTIVE_HANDLERS, Map(String, RstDirectiveHandler))

local function add_directive_handler(names, handler)
	--: is(names, String); is(handler, RstDirectiveHandler)
	--: returns()
	for name in names:gmatch("%S+") do DIRECTIVE_HANDLERS[name] = handler end
end

function RstParser:add_unread_directive(directive, block_list, reason)
	--: is(directive, RstDirective); is(block_list, List(Block)); is(reason, String)
	--: returns()
	self:add_unread_markup(block_list, directive.directive_lines, directive.directive_first_line, directive.directive_last_line, "a directive " .. directive.directive_name, "directives " .. directive.directive_name, reason)
end

function RstParser:parse_directive(directive, block_list, depth)
	--: is(directive, RstDirective); is(block_list, List(Block)); is(depth, Number)
	--: returns()
	local name = directive.directive_name
	-- Such as "py:function". Sphinx finds the domain itself if it's left out.
	local handler = DIRECTIVE_HANDLERS[name] or DIRECTIVE_HANDLERS[name:match("^%l+:(.+)$") or ""]
	if handler then return handler(self, directive, block_list, depth) end
	self:add_unread_directive(directive, block_list, "it isn't supported")
end

-- A name without spaces, so that it isn't mistaken for a link to somewhere else.
local function get_destination(joined_markup)
	--: is(joined_markup, JoinedMarkup)
	--: returns(String)
	return (joined_markup.joined_text:gsub("%s*\n%s*", ""))
end

function RstParser:create_image(directive)
	--: is(directive, RstDirective)
	--: returns(inline_markup.RstImage)
	local options, scale = directive.directive_options, 100 --: is(scale, Number)
	scale = tonumber((options.scale or ""):match("^%s*(%d+)%s*%%?$") or "") or 100
	local function scale_length(css_length)
		--: is(css_length, Optional(String))
		--: returns(Optional(String))
		local html_length = css_length and line_based_markup.html_length_from_css_length(css_length)
		local number, unit = (html_length or ""):match("^([%d.]+)(%%?)$")
		if not number then return nil end
		return ("%d%s"):format(math.max(1, math.floor((tonumber(number) or 0) * scale / 100 + 0.5)), unit or "")
	end
	local width, height = scale_length(options.width), scale_length(options.height)
	if (options.width or options.height or options.scale) and not width and not height then self.session.report_unread_content("the size of an image", "sizes of images", "only a length in a known unit is supported, not a scale by itself") end
	local target_line = directive.directive_option_lines.target
	local link = nil --: is(link, Optional(JoinedMarkup))
	if options.target and target_line then link = { joined_text = options.target, joined_line_offsets = { 0 }, joined_line_source_bytes = directive.directive_argument.joined_line_source_bytes } end
	return { image_destination = get_destination(directive.directive_argument), image_alternative_text = (options.alt or ""):gsub("\n", " "), image_html_width = width, image_html_height = height, image_link = link }
end

function RstParser:add_image(block_list, directive)
	--: is(block_list, List(Block)); is(directive, RstDirective)
	--: returns()
	local image, name = self:create_image(directive), ("\0%d"):format(#self.pending_texts)
	if image.image_destination == "" then return self:add_unread_directive(directive, block_list, "it has no file") end
	-- Read like a substitution, as its link has to be resolved as well.
	local substitution = { substitution_markup = directive.directive_argument, substitution_image = image } --: is(substitution, inline_markup.RstSubstitution)
	self.inline_context.substitutions[name] = substitution
	self:add_text_block(block_list, { discriminator = "paragraph", text = "", marks = {} }, { joined_text = "|" .. name .. "|", joined_line_offsets = { 0 }, joined_line_source_bytes = directive.directive_argument.joined_line_source_bytes }, false)
end
-- A file that the document would contain.
function RstParser:add_file_link(block_list, title, destination)
	--: is(block_list, List(Block)); is(title, String); is(destination, String)
	--: returns()
	self.session.report_unread_content("the content of a file", "the content of files", "other files aren't read, only linked")
	local link_mark = { discriminator = "link", start_byte = 0, end_byte = #title, destination = destination, title = nil } --: is(link_mark, documents.LinkMark)
	if title ~= "" then self:add_block(block_list, { discriminator = "paragraph", text = title, marks = { link_mark } }) end
end

function RstParser:add_substitution_definition(name, directive)
	--: is(name, String); is(directive, RstDirective)
	--: returns()
	local content, markup, image = directive.whole_directive_content, directive.directive_argument, nil --: is(markup, JoinedMarkup); is(image, Optional(inline_markup.RstImage))
	local directive_name = directive.directive_name
	if directive_name == "image" then image = self:create_image(directive)
	elseif directive_name == "replace" then markup = self:join_lines(content, 1, #content.line_texts, true)
	elseif directive_name == "unicode" then
		local characters = {} --: is(characters, List(String))
		for word in directive.directive_argument.joined_text:gsub("%s%.%. .*$", ""):gmatch("%S+") do
			local digits = word:match("^[Uu]%+?(%x+)$") or word:match("^0[xX](%x+)$") or word:match("^\\[xuU](%x+)$") or word:match("^&#[xX](%x+);$")
			local code_point = digits and tonumber(digits, 16) or word:find("^%d+$") and tonumber(word)
			if code_point and code_point < 0x110000 and not (code_point >= 0xD800 and code_point < 0xE000) and code_point > 0 then characters[#characters + 1] = utf8.encode_code_point(code_point) else characters[#characters + 1] = word:gsub("[*`|_\\]", "\\%0") end
		end
		markup = { joined_text = table.concat(characters), joined_line_offsets = { 0 }, joined_line_source_bytes = directive.directive_argument.joined_line_source_bytes }
	else return end
	local substitution = { substitution_markup = markup, substitution_image = image } --: is(substitution, inline_markup.RstSubstitution)
	self.inline_context.substitutions[name] = substitution
	local normalized_name = inline_markup.normalize_reference_name(name)
	self.inline_context.substitutions[normalized_name] = self.inline_context.substitutions[normalized_name] or substitution
end

-- Blocks -----------------------------------------------------------------------------------------------------------------------

-- Adds the block that begins in this line. Returns the line after it.
function RstParser:parse_block(block_list, lines, line, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(line, Number); is(depth, Number)
	--: returns(Number)
	local text, next_text = lines.line_texts[line] or "", lines.line_texts[line + 1] or ""
	local first_character = text:sub(1, 1)
	if first_character == " " then return self:parse_block_quote(block_list, lines, line, depth) end
	if first_character:find("[%w\128-\255]") == nil or text:byte() == 0xE2 then
		local bullet = match_bullet(text)
		if bullet then return self:parse_bullet_list(block_list, lines, line, bullet, depth) end
		if text:find("^%.%. ") or text == ".." then return self:parse_explicit_markup(block_list, lines, line, depth) end
		if text:find("^__ ") or text == "__" and next_text:sub(1, 1) == " " then
			local target_lines, next_line = self:get_explicit_item_lines(lines, line, 3)
			self:add_target(nil, target_lines)
			return next_line
		end
		if first_character == ":" and match_field(text) then return self:parse_described_names(block_list, lines, line, match_field, false, depth) end
		if text:find("^>>>%f[ %z]") then
			local last_line = self:find_paragraph_end(lines, line)
			self:add_code(block_list, lines, line, last_line, 0, "python")
			return last_line + 1
		end
		if text:find("^| ") or text == "|" then return self:parse_line_block(block_list, lines, line) end
		if (first_character == "-" or first_character == "/") and match_options(text) then return self:parse_described_names(block_list, lines, line, match_options, true, depth) end
		local next_line = self:parse_table(block_list, lines, line, depth) or self:parse_adornment(block_list, lines, line)
		if next_line then return next_line end
	end
	local enumerator = match_enumerator(text, nil)
	if enumerator and begins_enumerated_item(lines, line, enumerator) then return self:parse_enumerated_list(block_list, lines, line, enumerator, depth) end
	local underline_character = match_adornment(next_text)
	if underline_character and (#next_text >= 4 or #next_text >= get_display_width(text)) and not next_text:find("^::$") then
		self:add_heading(block_list, underline_character, lines, line)
		return line + 2
	end
	if next_text:sub(1, 1) == " " and text:sub(-2) ~= "::" then return self:parse_definition_list(block_list, lines, line, depth) end
	return self:parse_paragraph(block_list, lines, line)
end

function RstParser:parse_blocks(lines, depth)
	--: is(lines, MarkupLines); is(depth, Number)
	--: returns(List(Block))
	local block_list, line, line_count = {}, 1, #lines.line_texts --: is(block_list, List(Block)); is(line, Number)
	if depth > MAX_BLOCK_DEPTH then
		self:add_unread_markup(block_list, lines, 1, line_count, "a part of the document", "parts of the document", "they are nested too deeply")
		return block_list
	end
	while line <= line_count and not self.is_stopped do
		self.session.pause_if_slice_is_over()
		if lines.line_texts[line] == "" then line = line + 1 else line = self:parse_block(block_list, lines, line, depth) end
	end
	return block_list
end

-- After all blocks were found --------------------------------------------------------------------------------------------------

function RstParser:parse_pending_text(pending_text)
	--: is(pending_text, RstPendingText)
	--: returns()
	local block, joined_markup = pending_text.pending_text_block, pending_text.pending_markup
	self.inline_context.inline_text_block = block
	if not pending_text.keeps_line_breaks then
		local text, marks, source_map = inline_markup.parse_inline_markup(self.inline_context, joined_markup)
		if pending_text.is_title_text and text ~= "" then marks[#marks + 1] = { discriminator = "style", start_byte = 0, end_byte = #text, text_style = "strong" } end
		block.text, block.marks, self.text_source_maps[block] = text, marks, source_map
		return
	end
	-- Each line by itself.
	local text_parts, text_offsets, source_bytes, are_exact, byte_count = {}, {}, {}, {}, 0 --: is(text_parts, List(String)); is(text_offsets, List(Number)); is(source_bytes, List(Number)); is(are_exact, List(Boolean)); is(byte_count, Number)
	local marks = {} --: is(marks, List(documents.InlineMark))
	for i, offset in ipairs(joined_markup.joined_line_offsets) do
		local next_offset = joined_markup.joined_line_offsets[i + 1] or #joined_markup.joined_text + 1
		local line_text = joined_markup.joined_text:sub(offset + 1, next_offset - 1)
		local text, line_marks, source_map = inline_markup.parse_inline_markup(self.inline_context, { joined_text = line_text, joined_line_offsets = { 0 }, joined_line_source_bytes = { joined_markup.joined_line_source_bytes[i] or 0 } })
		for k, text_offset in ipairs(source_map.text_offsets) do text_offsets[#text_offsets + 1], source_bytes[#source_bytes + 1], are_exact[#are_exact + 1] = text_offset + byte_count, source_map.source_byte_offsets[k] or 0, source_map.are_exact[k] or false end
		for _, mark in ipairs(line_marks) do
			mark.start_byte, mark.end_byte = mark.start_byte + byte_count, mark.end_byte + byte_count
			marks[#marks + 1] = mark
		end
		text_parts[i], byte_count = text, byte_count + #text + 1
	end
	block.text, block.marks = table.concat(text_parts, "\n"), marks
	self.text_source_maps[block] = { text_offsets = text_offsets, source_byte_offsets = source_bytes, are_exact = are_exact }
end

-- Returns the target at the end of a chain of names, or nil.
function RstParser:find_target(first_target)
	--: is(first_target, Optional(inline_markup.RstTarget))
	--: returns(Optional(inline_markup.RstTarget))
	local target, remaining_steps = first_target, 20
	while target and target.is_destination_a_name and remaining_steps > 0 do target, remaining_steps = self.targets[inline_markup.normalize_reference_name(target.target_destination or "")], remaining_steps - 1 end
	return target and not target.is_destination_a_name and target or nil
end

function RstParser:resolve_links()
	--: returns()
	local anonymous_links, unresolved_marks, has_unresolved_marks = {}, {}, false --: is(anonymous_links, List(inline_markup.RstPendingLink)); is(unresolved_marks, Set(documents.InlineMark))
	local function resolve_link(link_mark, first_target)
		--: is(link_mark, documents.LinkMark); is(first_target, Optional(inline_markup.RstTarget))
		--: returns()
		local target = self:find_target(first_target)
		local target_block = target and target.target_block
		if target and target.target_destination then link_mark.destination = target.target_destination
		elseif target_block then
			link_mark.destination = "#"
			self.link_targets[#self.link_targets + 1] = { link = link_mark, block = target_block }
		else
			unresolved_marks[link_mark], has_unresolved_marks = true, true
			self.session.report_unread_content("where a link leads", "where links lead", "the document doesn't contain the target")
		end
		self.session.pause_if_slice_is_over()
	end
	for _, pending_link in ipairs(self.inline_context.pending_links) do
		local name = pending_link.reference_name
		if name then resolve_link(pending_link.pending_link_mark, self.targets[name]) else anonymous_links[#anonymous_links + 1] = pending_link end
	end
	table.sort(anonymous_links, function(link, other_link) return link.reference_source_byte < other_link.reference_source_byte end)
	for i, pending_link in ipairs(anonymous_links) do resolve_link(pending_link.pending_link_mark, self.anonymous_targets[i]) end
	if not has_unresolved_marks then return end
	for _, pending_text in ipairs(self.pending_texts) do
		local block, marks, is_changed = pending_text.pending_text_block, {}, false --: is(marks, List(documents.InlineMark))
		for _, mark in ipairs(block.marks) do if unresolved_marks[mark] then is_changed = true else marks[#marks + 1] = mark end end
		if is_changed then block.marks = marks end
	end
end

-- The headings between two with at most this level, for a table of contents of a section.
function RstParser:list_section_headings(first_heading)
	--: is(first_heading, Number)
	--: returns(List(documents.HeadingBlock))
	local headings, section_heading = {}, self.headings[first_heading - 1] --: is(headings, List(documents.HeadingBlock))
	for i = first_heading, #self.headings do
		local heading = self.headings[i]
		if not heading or section_heading and heading.level <= section_heading.level then break end
		headings[#headings + 1] = heading
	end
	return headings
end

-- Their references show them.
function RstParser:remove_referenced_footnotes()
	--: returns()
	local removed_blocks, changed_block_lists = {}, {} --: is(removed_blocks, Set(Block)); is(changed_block_lists, Set(List(Block)))
	for _, footnote_group in ipairs(self.footnote_groups) do
		if footnote_group.grouped_footnote.is_referenced then removed_blocks[footnote_group.footnote_group], changed_block_lists[footnote_group.containing_block_list] = true, true end
	end
	for block_list in pairs(changed_block_lists) do
		local kept_block_count = 0
		for i = 1, #block_list do
			local block = block_list[i]
			block_list[i] = nil
			if block and not removed_blocks[block] then kept_block_count, block_list[kept_block_count + 1] = kept_block_count + 1, block end
		end
		self.session.pause_if_slice_is_over()
	end
end

function RstParser:parse_document(content)
	--: is(content, String)
	--: returns(List(Block))
	local session = self.session
	local blocks = self:parse_blocks(line_based_markup.split_into_markup_lines(content, session.pause_if_slice_is_over), 0)
	-- References take footnotes from the end.
	for _, footnotes in ipairs({ self.inline_context.unlabeled_footnotes, self.inline_context.symbol_footnotes }) do
		for i = 1, math.floor(#footnotes / 2) do footnotes[i], footnotes[#footnotes + 1 - i] = footnotes[#footnotes + 1 - i], footnotes[i] end
	end
	-- Headings first, as other texts can contain them.
	for _, pending_text in ipairs(self.pending_texts) do
		local block = pending_text.pending_text_block
		if block.discriminator == "heading" then
			self:parse_pending_text(pending_text)
			local name = inline_markup.normalize_reference_name(block.text)
			self.targets[name] = self.targets[name] or inline_markup.create_block_target(block)
		else end
		session.pause_if_slice_is_over()
	end
	for _, pending_text in ipairs(self.pending_texts) do
		if pending_text.pending_text_block.discriminator == "heading" then else self:parse_pending_text(pending_text) end
		session.pause_if_slice_is_over()
	end
	self:resolve_links()
	for i, contents_list in ipairs(self.contents_lists) do
		if i > MAX_CONTENTS_LISTS then
			session.report_unread_content("a table of contents", "tables of contents", "the document has too many")
			break
		end
		local is_whole_document = not contents_list.is_local_contents
		local headings = is_whole_document and self.headings or self:list_section_headings(contents_list.contents_first_heading)
		local highest_level = 100 --: is(highest_level, Number)
		-- The title of the document isn't an entry.
		for k, heading in ipairs(headings) do if not (is_whole_document and k == 1 and heading == blocks[1]) then highest_level = math.min(highest_level, heading.level) end end
		local list = line_based_markup.create_table_of_contents(headings, highest_level, highest_level + contents_list.contents_depth - 1, self.link_targets, session.count_document_parts)
		if list then contents_list.contents_group.blocks[#contents_list.contents_group.blocks + 1] = list end
		session.pause_if_slice_is_over()
	end
	self:remove_referenced_footnotes()
	return long_block_division.divide_long_blocks(blocks, self.link_targets, self.text_source_maps, session)
end

-- The directives ------------------------------------------------------------------------------------------------------------

add_directive_handler("image", function(parser, directive, block_list) parser:add_image(block_list, directive) end)
add_directive_handler("figure", function(parser, directive, block_list, depth)
	local blocks = {} --: is(blocks, List(Block))
	parser:add_image(blocks, directive)
	-- The first paragraph is the caption. An empty comment leaves it out.
	local content_blocks = parser:parse_blocks(directive.directive_content, depth + 1)
	parser:add_group(blocks, "caption", content_blocks)
	parser:add_group(block_list, "figure", blocks)
end)

-- explanation: Precedes the content.
function RstParser:add_admonition(block_list, title, title_markup, explanation, content, depth)
	--: is(block_list, List(Block)); is(title, String); is(title_markup, Optional(JoinedMarkup)); is(explanation, Optional(JoinedMarkup)); is(content, MarkupLines); is(depth, Number)
	--: returns()
	local blocks = {} --: is(blocks, List(Block))
	if title_markup then self:add_title(blocks, title_markup) else self:add_strong_text(blocks, title) end
	if explanation then self:add_paragraph(blocks, explanation) end
	for _, block in ipairs(self:parse_blocks(content, depth + 1)) do blocks[#blocks + 1] = block end
	self:add_block(block_list, { discriminator = "quote", blocks = blocks })
end
for name, title in pairs({ attention = "Attention", caution = "Caution", danger = "Danger", error = "Error", hint = "Hint", important = "Important", note = "Note", tip = "Tip", warning = "Warning", seealso = "See also", todo = "To do" }) do
	DIRECTIVE_HANDLERS[name] = function(parser, directive, block_list, depth) parser:add_admonition(block_list, title, nil, nil, directive.whole_directive_content, depth) end
end
add_directive_handler("admonition topic sidebar collapse dropdown card", function(parser, directive, block_list, depth) parser:add_admonition(block_list, "", directive.directive_argument.joined_text ~= "" and directive.directive_argument or nil, nil, directive.directive_content, depth) end)
for name, title in pairs({ versionadded = "Added in version", versionchanged = "Changed in version", deprecated = "Deprecated since version", ["deprecated-removed"] = "Deprecated since version", versionremoved = "Removed in version" }) do
	DIRECTIVE_HANDLERS[name] = function(parser, directive, block_list, depth)
		local version, explanation = directive.directive_argument.joined_text:match("^(%S*)%s*(.*)$")
		parser:add_admonition(block_list, title .. " " .. (version or ""), nil, { joined_text = explanation or "", joined_line_offsets = { 0 }, joined_line_source_bytes = directive.directive_argument.joined_line_source_bytes }, directive.directive_content, depth)
	end
end

add_directive_handler("code code-block sourcecode prompt ipython ipython3 jupyter-execute doctest testcode testoutput testsetup command-output", function(parser, directive, block_list)
	local caption = directive.directive_options.caption
	if caption then parser:add_strong_text(block_list, caption) end
	local name = directive.directive_name
	local language = (name:find("^code") or name == "sourcecode" or name == "prompt") and directive.directive_argument.joined_text:match("^[^%s{]+") or name:find("^ipython") and "python" or parser.code_language
	parser:add_code(block_list, directive.directive_content, 1, #directive.directive_content.line_texts, 0, language ~= "none" and language ~= "text" and language or nil)
end)
add_directive_handler("productionlist", function(parser, directive, block_list) parser:add_code(block_list, directive.whole_directive_content, 1, #directive.whole_directive_content.line_texts, 0, nil) end)
add_directive_handler("highlight highlightlang", function(parser, directive) parser.code_language = directive.directive_argument.joined_text:match("^%S+") end)
add_directive_handler("parsed-literal", function(parser, directive, block_list)
	local content = directive.whole_directive_content
	parser:add_text_block(block_list, { discriminator = "code", text = "", marks = {}, language = nil }, parser:join_lines(content, 1, #content.line_texts, false), true)
end)
add_directive_handler("math displaymath", function(parser, directive, block_list)
	local content = directive.whole_directive_content
	local first_line, line_count = 1, #content.line_texts
	for line = 1, line_count + 1 do
		if parser.is_stopped then break end
		if (content.line_texts[line] or "") ~= "" then continue end
		if line > first_line then
			local source = table.concat(content.line_texts, "\n", first_line, line - 1)
			parser:add_block(block_list, { discriminator = "paragraph", text = source, marks = { { discriminator = "formula", start_byte = 0, end_byte = #source, notation = "TeX", source = source, is_display = true } } })
		end
		first_line = line + 1
	end
end)
add_directive_handler("raw", function(parser, directive, block_list)
	local file, format = directive.directive_options.file or directive.directive_options.url, directive.directive_argument.joined_text
	if file then return parser:add_file_link(block_list, file, file) end
	parser.session.report_unread_content("raw " .. format, "parts in raw " .. format, "it's only shown as code")
	parser:add_code(block_list, directive.directive_content, 1, #directive.directive_content.line_texts, 0, format)
end)

add_directive_handler("include literalinclude graphviz-file figure-md plantuml-file", function(parser, directive, block_list)
	local destination = get_destination(directive.directive_argument)
	parser:add_file_link(block_list, destination, destination)
end)

-- Directives that only have a meaning for how their content is arranged.
add_directive_handler("container compound only centered hlist rst-class cssclass tab-set tabs grid grid-item grid-item-card card-body div", function(parser, directive, block_list, depth)
	local name = directive.directive_name
	local content = (name == "compound" or name == "centered" or name == "tabs") and directive.whole_directive_content or directive.directive_content
	if name == "only" then parser.session.report_unread_content("a condition", "conditions", "the content of the directive only is always shown") end
	for _, block in ipairs(parser:parse_blocks(content, depth + 1)) do block_list[#block_list + 1] = block end
end)
add_directive_handler("tab tab-item group-tab code-tab", function(parser, directive, block_list, depth)
	if directive.directive_name == "code-tab" then
		parser:add_strong_text(block_list, directive.directive_argument.joined_text)
		return parser:add_code(block_list, directive.directive_content, 1, #directive.directive_content.line_texts, 0, directive.directive_argument.joined_text:match("^%S+"))
	end
	parser:add_admonition(block_list, "", directive.directive_argument, nil, directive.directive_content, depth)
end)
add_directive_handler("epigraph highlights pull-quote", function(parser, directive, block_list, depth) parser:add_quote_blocks(block_list, directive.whole_directive_content, depth) end)
add_directive_handler("rubric", function(parser, directive, block_list) parser:add_title(block_list, directive.directive_argument) end)

-- Tables from other directives.
function RstParser:add_table_title(block_list, directive)
	--: is(block_list, List(Block)); is(directive, RstDirective)
	--: returns()
	local blocks = {} --: is(blocks, List(Block))
	self:add_paragraph(blocks, directive.directive_argument)
	self:add_group(block_list, "caption", blocks)
end
add_directive_handler("table", function(parser, directive, block_list, depth)
	parser:add_table_title(block_list, directive)
	for _, block in ipairs(parser:parse_blocks(directive.directive_content, depth + 1)) do block_list[#block_list + 1] = block end
end)
local function get_count_option(directive, name)
	--: is(directive, RstDirective); is(name, String)
	--: returns(Number)
	return tonumber((directive.directive_options[name] or ""):match("^%d+$") or "") or 0
end
add_directive_handler("csv-table", function(parser, directive, block_list, depth)
	local options, rows = directive.directive_options, {} --: is(rows, tables.RstTableRows)
	parser:add_table_title(block_list, directive)
	local file = options.file or options.url
	local delimiter = ({ tab = "\t", space = " " })[options.delim or ""] or options.delim or ","
	if #delimiter ~= 1 or delimiter:find("%w") then delimiter = "," end
	local quote_character, escape_character = options.quote or '"', options.escape or ""
	if #quote_character ~= 1 or quote_character:find("%w") then quote_character = '"' end
	if #escape_character ~= 1 or escape_character:find("%w") then escape_character = "" end
	local pause, header_row_count, stub_column_count = parser.session.pause_if_slice_is_over, get_count_option(directive, "header-rows"), get_count_option(directive, "stub-columns")
	local value_rows = {} --: is(value_rows, List(List(MarkupLines)))
	if options.header then
		value_rows = line_based_markup.parse_separated_values({ joined_text = options.header, joined_line_offsets = { 0 }, joined_line_source_bytes = directive.directive_argument.joined_line_source_bytes }, delimiter, quote_character, escape_character, document_parsing_session.MAX_DOCUMENT_PARTS, pause)
		header_row_count = header_row_count + #value_rows
	end
	local content = directive.directive_content
	while (content.line_texts[1] or "x") == "" do content = parser:copy_lines(content, 2, #content.line_texts, 0, 0) end
	for _, row in ipairs(line_based_markup.parse_separated_values(parser:join_lines(content, 1, #content.line_texts, false), delimiter, quote_character, escape_character, document_parsing_session.MAX_DOCUMENT_PARTS, pause)) do value_rows[#value_rows + 1] = row end
	for i, value_row in ipairs(value_rows) do
		local row = {} --: is(row, List(tables.RstTableCell))
		for k, cell_lines in ipairs(value_row) do row[k] = { table_cell_lines = cell_lines, table_cell_column_span = 1, table_cell_row_span = 1, is_table_header_cell = i <= header_row_count or k <= stub_column_count } end
		rows[i] = row
	end
	if #rows > 0 then parser:add_table(block_list, rows, depth) end
	if file then parser:add_file_link(block_list, file, file) end
end)
add_directive_handler("list-table", function(parser, directive, block_list, depth)
	local header_row_count, stub_column_count = get_count_option(directive, "header-rows"), get_count_option(directive, "stub-columns")
	local content_blocks, rows = parser:parse_blocks(directive.directive_content, depth + 1), {} --: is(rows, List(List(documents.DocumentTableCell)))
	local row_list = content_blocks[1]
	if not row_list or row_list.discriminator ~= "list" or #content_blocks > 1 then return parser:add_unread_directive(directive, block_list, "its content isn't a list with a list for each row") end
	for i, row_item in ipairs(row_list.items) do
		local cell_list, cells = row_item.blocks[1], {} --: is(cells, List(documents.DocumentTableCell))
		if not cell_list or cell_list.discriminator ~= "list" then return parser:add_unread_directive(directive, block_list, "its content isn't a list with a list for each row") end
		for k, cell_item in ipairs(cell_list.items) do cells[k] = { blocks = cell_item.blocks, is_header = i <= header_row_count or k <= stub_column_count, align = nil, column_span = 1, row_span = 1 } end
		rows[i] = cells
	end
	parser:add_table_title(block_list, directive)
	parser:add_block(block_list, { discriminator = "table", rows = rows })
end)

-- Tables of contents. Their entries are added at the end, as the headings aren't known yet.
add_directive_handler("contents", function(parser, directive, block_list)
	local options, blocks = directive.directive_options, {} --: is(blocks, List(Block))
	if directive.directive_argument.joined_text ~= "" then parser:add_strong_text(blocks, directive.directive_argument.joined_text) end
	local group = { discriminator = "group", group_role = "contents", blocks = blocks } --: is(group, documents.GroupBlock)
	local depth = get_count_option(directive, "depth")
	local contents_list = { contents_group = group, contents_depth = depth > 0 and depth or 100, contents_first_heading = #parser.headings + 1, is_local_contents = options["local"] ~= nil } --: is(contents_list, RstContentsList)
	parser.contents_lists[#parser.contents_lists + 1] = contents_list
	parser:add_block(block_list, group)
end)
add_directive_handler("toctree", function(parser, directive, block_list)
	local caption, items = directive.directive_options.caption, {} --: is(items, List(documents.ListItem))
	if caption then parser:add_strong_text(block_list, caption) end
	for _, text in ipairs(directive.directive_content.line_texts) do
		if text == "" or text == "self" then continue end
		local title, destination = text:match("^(.-)%s*<([^<>]*)>$")
		destination = destination or text
		if destination:find("[*?%[]") then
			parser.session.report_unread_content("the documents of a pattern", "the documents of patterns", "folders aren't read")
			items[#items + 1] = { blocks = { { discriminator = "paragraph", text = text, marks = {} } }, is_checked = nil }
			continue
		end
		local shown_text = title and title ~= "" and title or destination
		local link_destination = (destination:find("^%a[%w+.%-]*:") or destination:find("%.%w+$") or destination:sub(-1) == "/") and destination or destination .. ".rst"
		items[#items + 1] = { blocks = { { discriminator = "paragraph", text = shown_text, marks = { { discriminator = "link", start_byte = 0, end_byte = #shown_text, destination = link_destination, title = nil } } } }, is_checked = nil }
		if not parser.session.count_document_parts(3) then parser.is_stopped = true break end
	end
	if #items > 0 then parser:add_block(block_list, { discriminator = "list", items = items, is_ordered = false, first_item_number = 1 }) end
end)

add_directive_handler("glossary", function(parser, directive, block_list, depth)
	for _, block in ipairs(parser:parse_blocks(directive.directive_content, depth + 1)) do block_list[#block_list + 1] = block end
end)

-- Descriptions of functions and other objects: each line of the argument is a signature.
local function add_object_description(parser, directive, block_list, depth)
	local argument, blocks, lines = directive.directive_argument, {}, directive.directive_lines --: is(blocks, List(Block))
	for i, offset in ipairs(argument.joined_line_offsets) do
		local signature = argument.joined_text:sub(offset + 1, (argument.joined_line_offsets[i + 1] or #argument.joined_text + 2) - 1):gsub("\n$", "")
		if directive.directive_name:find("class$") or directive.directive_name:find("exception$") then signature = (directive.directive_name:match("%l+$") or "") .. " " .. signature end
		if signature ~= "" then
			local term = { discriminator = "paragraph", text = signature, marks = { { discriminator = "code", start_byte = 0, end_byte = #signature } } } --: is(term, documents.ParagraphBlock)
			parser:resolve_pending_targets(term)
			parser:add_group(blocks, "term", { term })
		end
	end
	parser:add_group(blocks, "definition", parser:parse_blocks(directive.directive_content, depth + 1))
	parser:add_group(block_list, "definitions", blocks)
end
--: is(add_object_description, RstDirectiveHandler)
add_directive_handler("function method classmethod staticmethod attribute property data exception decorator decoratormethod py:class py:type cpp:class js:class member var macro struct union enum enumerator type concept alias option cmdoption envvar confval describe object directive role program-option opcode pdbcommand c:function " ..
	"setting django-admin django-admin-option templatetag templatefilter fieldlookup http:get http:post http:put http:delete http:patch", add_object_description)
-- Docutils has a directive of the same name, which sets the class of its content or of the next block.
DIRECTIVE_HANDLERS.class = function(parser, directive, block_list, depth)
	if directive.directive_argument.joined_text:find("[(.%u]") then return add_object_description(parser, directive, block_list, depth) end
	for _, block in ipairs(parser:parse_blocks(directive.directive_content, depth + 1)) do block_list[#block_list + 1] = block end
end

add_directive_handler("automodule autoclass autofunction autodata automethod autoattribute autoexception autosummary autoproperty autodecorator", function(parser, directive, block_list)
	local description = ("%s: %s"):format(directive.directive_name, directive.directive_argument.joined_text)
	parser.session.report_unread_content("a description from the source code of a program", "descriptions from the source code of a program", "other files aren't read")
	parser:add_block(block_list, { discriminator = "unknown", description = description })
end)
add_directive_handler("sectnum section-numbering", function(parser) parser.session.report_unread_content("the numbers of the headings", "the numbers of the headings", "they aren't in the file") end)
add_directive_handler("header footer", function(parser, directive, block_list, depth)
	parser.session.report_unread_content("the header or footer", "headers and footers", "the document is shown without pages")
end)
add_directive_handler("title", function(parser, directive) parser.document_title = directive.directive_argument.joined_text end)
add_directive_handler("default-role", function(parser, directive) parser.inline_context.base_roles[""] = directive.directive_argument.joined_text ~= "" and directive.directive_argument.joined_text or nil end)
add_directive_handler("role", function(parser, directive)
	local name, base_role = directive.directive_argument.joined_text:match("^%s*([^%s()]+)%s*%(%s*([^%s()]+)%s*%)")
	name = name or directive.directive_argument.joined_text:match("^%S+")
	if name and name ~= base_role then parser.inline_context.base_roles[name:lower()] = base_role or "inline" end
end)
-- These show nothing: entries for an index, and settings.
add_directive_handler("index meta currentmodule module py:module py:currentmodule sectionauthor moduleauthor codeauthor tabularcolumns default-domain program namespace cpp:namespace date acks testcleanup restructuredtext-test-directive", function() end)

function M.create_reader(event_loop, run_in_slices)
	--: is(event_loop, results.EventLoop); is(run_in_slices, results.RunInSlices)
	--: returns(documents.DocumentReader)
	return { supported_formats = { M.FORMAT }, read_document = function(serialized_document, callback)
		local content = serialized_document.content
		return document_parsing_session.read_document_in_slices(run_in_slices, content, true, function(session, markup)
			local parser = RstParser.new(session)
			local blocks = parser:parse_document(markup)
			local first_block = blocks[1]
			local title = parser.document_title or first_block and first_block.discriminator == "heading" and first_block.text or nil
			local document = { format = M.FORMAT, content = content, title = title, author_names = parser.author_names, blocks = blocks, create_changed_document = nil, suggest_changes = nil, read_embedded_image = nil,
				find_source_range = line_based_markup.create_source_range_finder(event_loop, content, parser.text_source_maps), link_targets = parser.link_targets } --: is(document, documents.Document)
			return document, nil
		end, callback)
	end }
end

return M
