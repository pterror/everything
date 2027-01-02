-- Reads AsciiDoc as Asciidoctor does: https://docs.asciidoctor.org/asciidoc/latest/. Documents can't be changed.
--
-- Other files are never read, whatever an include says: the document has a link to them. Raw HTML is shown as code. Comments and entries of
-- an index aren't shown. Description lists are the same groups as in documents.html.
-- Lines are preprocessed first, then blocks and their targets are found, and inline markup is parsed afterwards, as a reference can precede
-- its target.
local document_parsing_session = require("documents.document_parsing_session")
local documents = require("documents.document")
local inline_markup = require("documents.asciidoc_inline_markup")
local line_based_markup = require("documents.line_based_markup")
local long_block_division = require("documents.long_block_division")
local preprocessing = require("documents.asciidoc_preprocessing")
local results = require("results")
local tables = require("documents.asciidoc_tables")

local M = {}

--: local Block = documents.DocumentBlock
--: local MarkupLines = line_based_markup.MarkupLines
--: local JoinedMarkup = line_based_markup.JoinedMarkup

M.FORMAT = { name = "AsciiDoc", file_extension = "adoc" } --: is(M.FORMAT, documents.DocumentFormat)

local MAX_BLOCK_DEPTH = 40
local MAX_CONTENTS_LISTS = 100
local MAX_LIST_MARKER_BYTES = 20
local MAX_TERM_BYTES = 2000
local ADMONITION_TITLES = { NOTE = "Note", TIP = "Tip", IMPORTANT = "Important", WARNING = "Warning", CAUTION = "Caution" } --: is(ADMONITION_TITLES, Map(String, String))
local DIAGRAM_STYLES = {} --: is(DIAGRAM_STYLES, Set(String))
for style in ("a2s actdiag barcode blockdiag bpmn bytefield d2 dbml diagrams ditaa dpic erd gnuplot graphviz lilypond mermaid meme msc nomnoml nwdiag packetdiag penrose pikchr plantuml rackdiag salt seqdiag shaape smcat structurizr svgbob symbolator syntrax tikz umlet vega vegalite wavedrom"):gmatch("%S+") do DIAGRAM_STYLES[style] = true end

-- A text whose inline markup is still to be parsed. Its attribute references are expanded.
-- keeps_line_breaks: Otherwise, lines are joined.
-- whole_text_style: That of the whole text, or "code".
--: extends(AsciidocPendingText, line_based_markup.PendingInlineMarkup)
--: AsciidocPendingText = { pending_text_block = documents.TextBlock, pending_markup = JoinedMarkup, pending_text_version = Number, keeps_line_breaks = Boolean, whole_text_style = Optional(String) }
-- What the lines before a block say about it, such as "[quote#id.role%option,Author]" and ".Title".
-- block_style: "" if there is none.
-- has_attributes: There is at least one such line.
--: AsciidocBlockMetadata = { block_style = String, block_ids = List(String), block_options = Set(String), block_title = Optional(JoinedMarkup), block_positional_values = Map(Number, String), block_named_values = Map(String, String), has_attributes = Boolean }
-- asciidoc_list_marker: Equal for the items of a list. marker_end: The position after it, and after the spaces that follow it.
-- explicit_item_number: nil if the marker has none.
--: AsciidocListMarker = { asciidoc_list_marker = String, list_kind = OneOf("bullets", "numbers", "callouts", "descriptions"), marker_start = Number, marker_end = Number, explicit_item_number = Optional(Number) }

local AsciidocParser = {}
AsciidocParser.__index = AsciidocParser

function AsciidocParser.new(session)
	--: is(session, document_parsing_session.DocumentParsingSession)
	local headings, pending_texts, pending_target_ids, text_source_maps, link_targets, contents_groups, discrete_headings = {}, {}, {}, {}, {}, {}, {}
	--: is(headings, List(documents.HeadingBlock)); is(pending_texts, List(AsciidocPendingText)); is(pending_target_ids, List(String)); is(text_source_maps, line_based_markup.TextSourceMaps); is(link_targets, List(documents.LinkTarget)); is(contents_groups, List(documents.GroupBlock)); is(discrete_headings, Set(Block))
	local attribute_definitions, inline_links, reference_targets_by_id, footnote_ids = {}, {}, {}, {} --: is(attribute_definitions, Map(String, List(inline_markup.AsciidocAttributeDefinition))); is(inline_links, List(inline_markup.AsciidocPendingLink)); is(reference_targets_by_id, Map(String, inline_markup.AsciidocTarget)); is(footnote_ids, Set(String))
	local inline_context = { inline_session = session, attribute_definitions = attribute_definitions, current_attribute_version = 0, expanded_byte_count = 0, inline_links = inline_links, reference_targets_by_id = reference_targets_by_id, footnote_ids = footnote_ids } --: is(inline_context, inline_markup.AsciidocInlineContext)
	return setmetatable({ session = session, is_stopped = false, headings = headings, discrete_headings = discrete_headings, pending_texts = pending_texts, pending_target_ids = pending_target_ids, text_source_maps = text_source_maps, link_targets = link_targets, contents_groups = contents_groups, inline_context = inline_context }, AsciidocParser)
end

-- Also adds it if the document has too many parts, as it can contain some of them. Nothing else is parsed then.
function AsciidocParser:add_block(block_list, block)
	--: is(block_list, List(Block)); is(block, Block)
	--: returns()
	if not self.session.count_document_parts(1) then self.is_stopped = true end
	block_list[#block_list + 1] = block
end

function AsciidocParser:copy_lines(lines, first_line, last_line, first_line_column, column)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(first_line_column, Number); is(column, Number)
	--: returns(MarkupLines)
	return line_based_markup.copy_markup_lines(lines, first_line, last_line, first_line_column, column, self.session.pause_if_slice_is_over)
end
-- Joins the lines of a paragraph.
function AsciidocParser:join_lines(lines, first_line, last_line)
	--: is(lines, MarkupLines); is(first_line, Number); is(last_line, Number)
	--: returns(JoinedMarkup)
	return line_based_markup.join_markup_lines(lines, first_line, last_line, true, self.session.pause_if_slice_is_over)
end

function AsciidocParser:expand_text(text, source_byte)
	--: is(text, String); is(source_byte, Number)
	--: returns(String)
	return inline_markup.expand_attribute_references(self.inline_context, { joined_text = text, joined_line_offsets = { 0 }, joined_line_source_bytes = { source_byte } }, source_byte).joined_text
end

-- Ids that precede this text lead to it.
function AsciidocParser:resolve_pending_target_ids(text_block)
	--: is(text_block, documents.TextBlock)
	--: returns()
	if #self.pending_target_ids == 0 then return end
	for _, id in ipairs(self.pending_target_ids) do
		local target = self.inline_context.reference_targets_by_id[id]
		if target and not target.target_text_block then target.target_text_block = text_block end
	end
	self.pending_target_ids = {}
end

-- Adds a block whose inline markup is parsed later.
function AsciidocParser:add_text_block(block_list, text_block, joined_markup, keeps_line_breaks, whole_text_style)
	--: is(block_list, List(Block)); is(text_block, documents.TextBlock); is(joined_markup, JoinedMarkup); is(keeps_line_breaks, Boolean); is(whole_text_style, Optional(String))
	--: returns()
	local source_byte = joined_markup.joined_line_source_bytes[1] or 0
	local expanded_markup = inline_markup.expand_attribute_references(self.inline_context, joined_markup, source_byte)
	self:resolve_pending_target_ids(text_block)
	inline_markup.register_anchors(self.inline_context, expanded_markup, text_block)
	local pending_text = { pending_text_block = text_block, pending_markup = expanded_markup, pending_text_version = source_byte, keeps_line_breaks = keeps_line_breaks or inline_markup.find_attribute_value(self.inline_context, "hardbreaks", source_byte) ~= nil or inline_markup.find_attribute_value(self.inline_context, "hardbreaks-option", source_byte) ~= nil, whole_text_style = whole_text_style } --: is(pending_text, AsciidocPendingText)
	self.pending_texts[#self.pending_texts + 1] = pending_text
	self:add_block(block_list, text_block)
end
function AsciidocParser:add_paragraph(block_list, joined_markup, keeps_line_breaks, whole_text_style)
	--: is(block_list, List(Block)); is(joined_markup, JoinedMarkup); is(keeps_line_breaks, Boolean); is(whole_text_style, Optional(String))
	--: returns()
	if joined_markup.joined_text:find("%S") then self:add_text_block(block_list, { discriminator = "paragraph", text = "", marks = {} }, joined_markup, keeps_line_breaks, whole_text_style) end
end
function AsciidocParser:add_title(block_list, metadata)
	--: is(block_list, List(Block)); is(metadata, AsciidocBlockMetadata)
	--: returns()
	if metadata.block_title then self:add_paragraph(block_list, metadata.block_title, false, "strong") end
end
function AsciidocParser:add_strong_text(block_list, text)
	--: is(block_list, List(Block)); is(text, String)
	--: returns()
	self:add_block(block_list, line_based_markup.create_strong_text_paragraph(text))
end
function AsciidocParser:add_caption(block_list, metadata)
	--: is(block_list, List(Block)); is(metadata, AsciidocBlockMetadata)
	--: returns()
	local block_title = metadata.block_title
	if not block_title then return end
	self.session.report_unread_content("the number of a caption", "the numbers of captions", "they aren't in the file")
	local blocks = {} --: is(blocks, List(Block))
	self:add_paragraph(blocks, block_title, false, nil)
	self:add_group(block_list, "caption", blocks)
end
function AsciidocParser:add_group(block_list, group_role, blocks)
	--: is(block_list, List(Block)); is(group_role, String); is(blocks, List(Block))
	--: returns()
	if #blocks > 0 then self:add_block(block_list, { discriminator = "group", group_role = group_role, blocks = blocks }) end
end
function AsciidocParser:add_quote(block_list, blocks)
	--: is(block_list, List(Block)); is(blocks, List(Block))
	--: returns()
	if #blocks > 0 then self:add_block(block_list, { discriminator = "quote", blocks = blocks }) end
end
function AsciidocParser:add_linked_text(block_list, text, destination)
	--: is(block_list, List(Block)); is(text, String); is(destination, String)
	--: returns()
	local link_mark = { discriminator = "link", start_byte = 0, end_byte = #text, destination = destination, title = nil } --: is(link_mark, documents.LinkMark)
	local paragraph = { discriminator = "paragraph", text = text, marks = { link_mark } } --: is(paragraph, documents.ParagraphBlock)
	self:resolve_pending_target_ids(paragraph)
	if text ~= "" then self:add_block(block_list, paragraph) end
end
function AsciidocParser:add_code(block_list, lines, first_line, last_line, language)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(language, Optional(String))
	--: returns()
	first_line, last_line = line_based_markup.find_line_range_without_empty_edge_lines(lines, first_line, last_line)
	if last_line < first_line then return end
	local pause = self.session.pause_if_slice_is_over
	local code_block = line_based_markup.create_code_block(lines, first_line, last_line, 0, language, self.text_source_maps, pause)
	self:resolve_pending_target_ids(code_block)
	self:add_block(block_list, code_block)
end
function AsciidocParser:add_unread_markup(block_list, lines, first_line, last_line, singular_description, plural_description, reason)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(last_line, Number); is(singular_description, String); is(plural_description, String); is(reason, String)
	--: returns()
	self.session.report_unread_content(singular_description, plural_description, reason)
	self:add_code(block_list, lines, first_line, last_line, "asciidoc")
end

-- Kinds of lines ---------------------------------------------------------------------------------------------------------------

local function is_attribute_line(text)
	--: is(text, String)
	--: returns(Boolean)
	return text:find("^%[%[[%a_:][^%s,%]]*%]%]$") ~= nil or text:find("^%[%[[%a_:][^%s,%]]*,[^%]]*%]%]$") ~= nil or text:find("^%[[%w_#.%%,{\"'].*%]$") ~= nil or text == "[]"
end
local function is_title_line(text)
	--: is(text, String)
	--: returns(Boolean)
	return text:find("^%.[^%s.]") ~= nil
end
local function is_file_inclusion(text)
	--: is(text, String)
	--: returns(Boolean)
	return text:find("^include::[^%[]") ~= nil and text:sub(-1) == "]"
end

local function create_marker(list_marker, list_kind, text, marker_start, marker_length, item_number)
	--: is(list_marker, String); is(list_kind, OneOf("bullets", "numbers", "callouts", "descriptions")); is(text, String); is(marker_start, Number); is(marker_length, Number); is(item_number, Optional(Number))
	--: returns(AsciidocListMarker)
	return { asciidoc_list_marker = list_marker, list_kind = list_kind, marker_start = marker_start, marker_end = text:find("[^ ]", marker_start + marker_length) or #text + 1, explicit_item_number = item_number }
end

-- Returns the marker of the list item that begins in this line, or nil if there is none.
local function match_list_marker(text)
	--: is(text, String)
	--: returns(Optional(AsciidocListMarker))
	local marker_start = text:find("[^ ]") or 1
	local marker = text:sub(marker_start, marker_start + MAX_LIST_MARKER_BYTES + 1):match("^(%S+) ")
	if marker and text:find("[^ ]", marker_start + #marker) then
		if marker == "-" or marker == "•" or marker == ("*"):rep(#marker) then return create_marker(marker, "bullets", text, marker_start, #marker, nil) end
		if marker == ("."):rep(#marker) then return create_marker(marker, "numbers", text, marker_start, #marker, nil) end
		local digits = marker:match("^(%d+)%.$")
		if digits then return create_marker("1.", "numbers", text, marker_start, #marker, tonumber(digits)) end
		if marker:find("^%l%.$") then return create_marker("a.", "numbers", text, marker_start, #marker, nil) end
		if marker:find("^%u%.$") then return create_marker("A.", "numbers", text, marker_start, #marker, nil) end
		if marker:find("^[ivx]+%)$") then return create_marker("i)", "numbers", text, marker_start, #marker, nil) end
		if marker:find("^[IVX]+%)$") then return create_marker("I)", "numbers", text, marker_start, #marker, nil) end
		if marker:find("^<%d+>$") or marker == "<.>" then return create_marker("<1>", "callouts", text, marker_start, #marker, tonumber(marker:match("%d+") or "")) end
	end
	-- The term of a description list ends with "::", ":::", "::::" or ";;".
	local position = marker_start + 1
	while position <= MAX_TERM_BYTES do
		local separator_position = text:find("[:;][:;]", position)
		if not separator_position then return nil end
		local separator = text:match("^::+", separator_position) or text:match("^;;", separator_position) or text:sub(separator_position, separator_position)
		local end_position = separator_position + #separator
		if #separator > 1 and #separator <= 4 and (end_position > #text or text:byte(end_position) == 32) then return { asciidoc_list_marker = separator, list_kind = "descriptions", marker_start = separator_position, marker_end = text:find("[^ ]", end_position) or #text + 1, explicit_item_number = nil } end
		position = end_position
	end
	return nil
end

-- Returns the last line of the text that begins in this line.
-- ends_at_list_items: A list item ends the text, as in other list items.
function AsciidocParser:find_text_end(lines, first_line, ends_at_list_items)
	--: is(lines, MarkupLines); is(first_line, Number); is(ends_at_list_items, Boolean)
	--: returns(Number)
	local line = first_line
	while true do
		local text = lines.line_texts[line + 1] or ""
		if text == "" or is_attribute_line(text) or is_file_inclusion(text) or preprocessing.find_closing_delimiter(text) or ends_at_list_items and (text == "+" or match_list_marker(text)) then return line end
		line = line + 1
		self.session.pause_if_slice_is_over()
	end
end

-- Returns the metadata, and the line of the block that it's for.
function AsciidocParser:read_metadata(lines, first_line)
	--: is(lines, MarkupLines); is(first_line, Number)
	--: returns(AsciidocBlockMetadata, Number)
	local block_ids, block_options, positional_values, named_values, line = {}, {}, {}, {}, first_line --: is(block_ids, List(String)); is(block_options, Set(String)); is(positional_values, Map(Number, String)); is(named_values, Map(String, String)); is(line, Number)
	local style, title, has_attributes = "", nil, false --: is(style, String); is(title, Optional(JoinedMarkup))
	while line <= #lines.line_texts do
		self.session.pause_if_slice_is_over()
		local text, source_byte = lines.line_texts[line] or "", lines.line_source_bytes[line] or 0
		if text == "" and has_attributes or text == "//" then line = line + 1 continue end
		local id = text:match("^%[%[([%a_:][^%s,%]]*)[,%]]")
		if id and is_attribute_line(text) then block_ids[#block_ids + 1] = id
		elseif is_attribute_line(text) then
			local attributes = inline_markup.parse_element_attributes(self:expand_text(text:sub(2, -2), source_byte))
			local first_value = attributes.positional_values[1] or ""
			for number, value in pairs(attributes.positional_values) do positional_values[number] = value end
			for name, value in pairs(attributes.named_values) do named_values[name] = value end
			if not first_value:find("%s") then
				style = first_value:match("^[^#.%%]+") or style
				for shorthand_id in first_value:gmatch("#([^#.%%]+)") do block_ids[#block_ids + 1] = shorthand_id end
				for option in first_value:gmatch("%%([^#.%%]+)") do block_options[option] = true end
				for role in first_value:gmatch("%.([^#.%%]+)") do self:report_role(role) end
			else style = first_value end
			for option in ((attributes.named_values.options or "") .. "," .. (attributes.named_values.opts or "")):gmatch("[^%s,]+") do block_options[option] = true end
			for role in (attributes.named_values.role or ""):gmatch("%S+") do self:report_role(role) end
			if attributes.named_values.id then block_ids[#block_ids + 1] = attributes.named_values.id end
		elseif is_title_line(text) then title = line_based_markup.create_joined_markup_from_line_part(lines, line, 2, #text)
		else break end
		line, has_attributes = line + 1, true
	end
	return { block_style = style, block_ids = block_ids, block_options = block_options, block_title = title, block_positional_values = positional_values, block_named_values = named_values, has_attributes = has_attributes }, line
end

function AsciidocParser:report_role(role)
	--: is(role, String)
	--: returns()
	self.session.report_unread_content("the role " .. role, "the role " .. role, "what it looks like isn't in the file")
end

function AsciidocParser:register_block_ids(metadata)
	--: is(metadata, AsciidocBlockMetadata)
	--: returns()
	local targets = self.inline_context.reference_targets_by_id
	for _, id in ipairs(metadata.block_ids) do
		if targets[id] then continue end
		local target = { target_text_block = nil, reference_text = metadata.block_title and metadata.block_title.joined_text } --: is(target, inline_markup.AsciidocTarget)
		targets[id] = target
		self.pending_target_ids[#self.pending_target_ids + 1] = id
	end
end

-- Lists ------------------------------------------------------------------------------------------------------------------------

-- outer_markers: Those of the lists that the item is in. Returns the line after everything that belongs to the item.
function AsciidocParser:parse_item_content(block_list, lines, first_line, has_text, outer_markers, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(has_text, Boolean); is(outer_markers, Map(String, Boolean)); is(depth, Number)
	--: returns(Number)
	local line, line_count, outer_marker_count = first_line, #lines.line_texts, 0 --: is(line, Number); is(outer_marker_count, Number)
	for _ in pairs(outer_markers) do outer_marker_count = outer_marker_count + 1 end
	while line <= line_count and not self.is_stopped do
		self.session.pause_if_slice_is_over()
		local content_line = line
		while lines.line_texts[content_line] == "" do content_line = content_line + 1 end
		local text = lines.line_texts[content_line] or ""
		if text == "" or text == "//" then return line end
		if text == "+" then
			-- Each empty line before it attaches the block to the next outer list.
			if content_line > line and outer_marker_count > 1 then return line + 1 end
			line = content_line + 1
			while lines.line_texts[line] == "" do line = line + 1 end
			if line <= line_count then line = self:parse_block(block_list, lines, line, depth + 1, outer_markers) end
			has_text = true
			continue
		end
		local metadata, marker_line = self:read_metadata(lines, content_line)
		local marker = match_list_marker(lines.line_texts[marker_line] or "")
		if marker then
			if outer_markers[marker.asciidoc_list_marker] then return line end
			self:register_block_ids(metadata)
			line, has_text = self:parse_list(block_list, lines, marker_line, metadata, outer_markers, depth + 1), true
		elseif metadata.has_attributes then return line
		elseif not has_text and not preprocessing.find_closing_delimiter(text) then
			-- The text of a description can follow the line of its term.
			local text_end = self:find_text_end(lines, content_line, true)
			self:add_paragraph(block_list, self:join_lines(lines, content_line, text_end), false, nil)
			line, has_text = text_end + 1, true
		elseif content_line > line and text:sub(1, 1) == " " then line = self:parse_indented_code(block_list, lines, content_line, true)
		else return line end
	end
	return line
end

function AsciidocParser:parse_list(block_list, lines, first_line, metadata, outer_markers, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(metadata, AsciidocBlockMetadata); is(outer_markers, Map(String, Boolean)); is(depth, Number)
	--: returns(Number)
	local first_marker = match_list_marker(lines.line_texts[first_line] or "")
	if not first_marker or depth > MAX_BLOCK_DEPTH then
		local last_line = self:find_text_end(lines, first_line, false)
		self:add_unread_markup(block_list, lines, first_line, last_line, "a part of the document", "parts of the document", "they are nested too deeply")
		return last_line + 1
	end
	self:add_title(block_list, metadata)
	local markers = {} --: is(markers, Map(String, Boolean))
	for list_marker in pairs(outer_markers) do markers[list_marker] = true end
	markers[first_marker.asciidoc_list_marker] = true
	local items, blocks, line, marker = {}, {}, first_line, first_marker --: is(items, List(documents.ListItem)); is(blocks, List(Block)); is(line, Number); is(marker, AsciidocListMarker)
	local kind = first_marker.list_kind
	while true do
		local text, item_blocks, is_checked, text_start = lines.line_texts[line] or "", {}, nil, marker.marker_end --: is(item_blocks, List(Block)); is(is_checked, Optional(Boolean))
		if kind == "bullets" then
			local check_mark = text:match("^%[([ xX*])%] ", text_start)
			if check_mark then is_checked, text_start = check_mark ~= " ", text_start + 4 end
		elseif kind == "descriptions" then
			local term_blocks = {} --: is(term_blocks, List(Block))
			local term_start = text:find("[^ ]") or 1
			self:add_paragraph(term_blocks, line_based_markup.create_joined_markup_from_line_part(lines, line, term_start, marker.marker_start - 1), false, nil)
			self:add_group(blocks, "term", term_blocks)
		end
		local has_text, next_line = text_start <= #text, line + 1
		if has_text then
			local text_end = self:find_text_end(lines, line, true)
			self:add_paragraph(item_blocks, self:join_lines(self:copy_lines(lines, line, text_end, text_start - 1, 0), 1, text_end - line + 1), false, nil)
			next_line = text_end + 1
		end
		line = self:parse_item_content(item_blocks, lines, next_line, has_text or kind ~= "descriptions", markers, depth)
		if kind == "descriptions" then self:add_group(blocks, "definition", item_blocks)
		else
			items[#items + 1] = { blocks = item_blocks, is_checked = is_checked }
			if not self.session.count_document_parts(1) then self.is_stopped = true end
		end
		local following_line = line
		while lines.line_texts[following_line] == "" do following_line = following_line + 1 end
		local following_marker = match_list_marker(lines.line_texts[following_line] or "")
		if self.is_stopped or not following_marker or following_marker.asciidoc_list_marker ~= first_marker.asciidoc_list_marker then break end
		line, marker = following_line, following_marker
	end
	if kind == "descriptions" then self:add_group(block_list, "definitions", blocks)
	else
		local is_ordered, start_number = kind ~= "bullets", tonumber(metadata.block_named_values.start or "") or first_marker.explicit_item_number or 1
		if is_ordered and (metadata.block_style:find("alpha$") or metadata.block_style:find("roman$") or metadata.block_style == "lowergreek" or first_marker.asciidoc_list_marker:find("%a")) then self.session.report_unread_content("the kind of numbers of a list", "kinds of numbers of lists", "letters and Roman numerals are shown as numbers") end
		if is_ordered and metadata.block_options.reversed then self.session.report_unread_content("the order of the numbers of a list", "orders of the numbers of lists", "they are shown in ascending order") end
		self:add_block(block_list, { discriminator = "list", items = items, is_ordered = is_ordered, first_item_number = math.max(0, math.min(1000000, math.floor(start_number))) })
	end
	return line
end

-- Blocks -----------------------------------------------------------------------------------------------------------------------

-- ends_at_list_items: Within a list item.
function AsciidocParser:parse_indented_code(block_list, lines, first_line, ends_at_list_items)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(ends_at_list_items, Boolean)
	--: returns(Number)
	local last_line = self:find_text_end(lines, first_line, ends_at_list_items)
	local column = line_based_markup.get_common_indentation(lines, first_line, last_line, self.session.pause_if_slice_is_over)
	self:add_code(block_list, self:copy_lines(lines, first_line, last_line, column, column), 1, last_line - first_line + 1, nil)
	return last_line + 1
end

function AsciidocParser:add_attribution(block_list, metadata, source_byte)
	--: is(block_list, List(Block)); is(metadata, AsciidocBlockMetadata); is(source_byte, Number)
	--: returns()
	local author = metadata.block_positional_values[2] or metadata.block_named_values.attribution or ""
	local title = metadata.block_positional_values[3] or metadata.block_named_values.citetitle or ""
	if author == "" and title == "" then return end
	self:add_paragraph(block_list, { joined_text = "— " .. author .. (author ~= "" and title ~= "" and ", " or "") .. title, joined_line_offsets = { 0 }, joined_line_source_bytes = { source_byte } }, false, nil)
end

-- Code whose markup is partly read, as the attribute subs says.
function AsciidocParser:add_styled_code(block_list, content, language, substitutions)
	--: is(block_list, List(Block)); is(content, MarkupLines); is(language, Optional(String)); is(substitutions, String)
	--: returns()
	local line_count, pause = #content.line_texts, self.session.pause_if_slice_is_over
	while content.line_texts[line_count] == "" do line_count = line_count - 1 end
	local has_markup = substitutions:find("quotes", 1, true) or substitutions:find("macros", 1, true) or substitutions:find("normal", 1, true)
	if not has_markup and not substitutions:find("attributes", 1, true) then return self:add_code(block_list, content, 1, line_count, language) end
	local joined_markup = line_based_markup.join_markup_lines(content, 1, line_count, false, pause)
	local code_block = { discriminator = "code", text = "", marks = {}, language = language } --: is(code_block, documents.CodeBlock)
	if has_markup then return self:add_text_block(block_list, code_block, joined_markup, true, nil) end
	local expanded_markup = inline_markup.expand_attribute_references(self.inline_context, joined_markup, joined_markup.joined_line_source_bytes[1] or 0)
	local are_exact = {} --: is(are_exact, List(Boolean))
	for i = 1, #expanded_markup.joined_line_offsets do are_exact[i] = true end
	code_block.text = expanded_markup.joined_text
	self.text_source_maps[code_block] = { text_offsets = expanded_markup.joined_line_offsets, source_byte_offsets = expanded_markup.joined_line_source_bytes, are_exact = are_exact }
	self:resolve_pending_target_ids(code_block)
	self:add_block(block_list, code_block)
end

function AsciidocParser:add_formula(block_list, content, notation)
	--: is(block_list, List(Block)); is(content, MarkupLines); is(notation, String)
	--: returns()
	local source = table.concat(content.line_texts, "\n")
	if notation ~= "latexmath" and notation ~= "tex" then
		self.session.report_unread_content("a formula", "formulas", "the notation AsciiMath isn't supported, so its source is shown")
		return self:add_code(block_list, content, 1, #content.line_texts, nil)
	end
	source = source:gsub("^%s*\\%[", ""):gsub("\\%]%s*$", "")
	local paragraph = { discriminator = "paragraph", text = source, marks = { { discriminator = "formula", start_byte = 0, end_byte = #source, notation = "TeX", source = source, is_display = true } } } --: is(paragraph, documents.ParagraphBlock)
	self:resolve_pending_target_ids(paragraph)
	if source:find("%S") then self:add_block(block_list, paragraph) end
end

-- Adds a block with this content. style: From the metadata, or that of the delimiter.
-- is_paragraph: The content is one paragraph. Otherwise, it consists of blocks.
function AsciidocParser:add_styled_block(block_list, style, content, metadata, is_paragraph, depth)
	--: is(block_list, List(Block)); is(style, String); is(content, MarkupLines); is(metadata, AsciidocBlockMetadata); is(is_paragraph, Boolean); is(depth, Number)
	--: returns()
	local source_byte, line_count, context = content.line_source_bytes[1] or 0, #content.line_texts, self.inline_context
	local function add_content(blocks)
		--: is(blocks, List(Block))
		--: returns()
		if is_paragraph then return self:add_paragraph(blocks, self:join_lines(content, 1, line_count), metadata.block_options.hardbreaks or style == "hardbreaks", nil) end
		for _, block in ipairs(self:parse_blocks(content, depth + 1)) do blocks[#blocks + 1] = block end
	end
	local blocks = {} --: is(blocks, List(Block))
	local uppercase_style = style:upper()
	if style == "source" or style == "listing" or style == "literal" or DIAGRAM_STYLES[style] then
		self:add_title(block_list, metadata)
		local language = style == "source" and (metadata.block_positional_values[2] or metadata.block_named_values.language or inline_markup.find_attribute_value(context, "source-language", source_byte)) or style == "listing" and metadata.block_positional_values[2] or nil
		if DIAGRAM_STYLES[style] then
			self.session.report_unread_content("a diagram", "diagrams", "their source is shown")
			language = style
		end
		self:add_styled_code(block_list, content, language and language:match("^[^%s,%%]+"), metadata.block_named_values.subs or "")
	elseif style == "verse" then
		self:add_title(blocks, metadata)
		self:add_paragraph(blocks, line_based_markup.join_markup_lines(content, 1, line_count, false, self.session.pause_if_slice_is_over), true, nil)
		self:add_attribution(blocks, metadata, source_byte)
		self:add_quote(block_list, blocks)
	elseif style == "quote" then
		self:add_title(blocks, metadata)
		add_content(blocks)
		self:add_attribution(blocks, metadata, source_byte)
		self:add_quote(block_list, blocks)
	elseif ADMONITION_TITLES[uppercase_style] then
		self:add_strong_text(blocks, ADMONITION_TITLES[uppercase_style] or "")
		self:add_title(blocks, metadata)
		add_content(blocks)
		self:add_quote(block_list, blocks)
	elseif style == "example" and metadata.block_options.collapsible then
		local summary_blocks = {} --: is(summary_blocks, List(Block))
		if metadata.block_title then self:add_paragraph(summary_blocks, metadata.block_title, false, nil) else self:add_block(summary_blocks, { discriminator = "paragraph", text = "Details", marks = {} }) end
		self:add_group(blocks, "summary", summary_blocks)
		add_content(blocks)
		self:add_group(block_list, "details", blocks)
	elseif uppercase_style == "EXAMPLE" or style == "sidebar" or style == "abstract" then
		self:add_title(blocks, metadata)
		add_content(blocks)
		self:add_quote(block_list, blocks)
	elseif style == "stem" or style == "latexmath" or style == "asciimath" then
		self:add_title(block_list, metadata)
		self:add_formula(block_list, content, style == "stem" and (inline_markup.find_attribute_value(context, "stem", source_byte) or "") or style)
	elseif style == "pass" then
		self:add_title(block_list, metadata)
		self.session.report_unread_content("raw HTML", "parts in raw HTML", "it's only shown as code")
		self:add_styled_code(block_list, content, "html", metadata.block_named_values.subs or "")
	elseif style ~= "comment" then
		self:add_title(block_list, metadata)
		add_content(block_list)
	end
end

local STYLE_BY_DELIMITER = { ["="] = "example", ["*"] = "sidebar", ["_"] = "quote", ["-"] = "listing", ["."] = "literal", ["+"] = "pass" } --: is(STYLE_BY_DELIMITER, Map(String, String))

function AsciidocParser:parse_delimited_block(block_list, lines, first_line, delimiter, metadata, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(delimiter, String); is(metadata, AsciidocBlockMetadata); is(depth, Number)
	--: returns(Number)
	local last_line, line_count = first_line + 1, #lines.line_texts
	while last_line <= line_count and lines.line_texts[last_line] ~= delimiter do
		last_line = last_line + 1
		self.session.pause_if_slice_is_over()
	end
	local content, character, style = self:copy_lines(lines, first_line + 1, last_line - 1, 0, 0), delimiter:sub(1, 1), metadata.block_style
	if delimiter == "--" then self:add_styled_block(block_list, style, content, metadata, false, depth)
	elseif delimiter == "```" then
		local language = (lines.line_texts[first_line] or ""):match("^```([^`%s,]+)")
		self:add_title(block_list, metadata)
		self:add_styled_code(block_list, content, language, metadata.block_named_values.subs or "")
	elseif delimiter:find("^[|,:!]") then self:add_table(block_list, content, character, metadata, depth)
	elseif character ~= "/" then
		local default_style = STYLE_BY_DELIMITER[character] or ""
		-- Only these styles change what the content of the block consists of.
		if default_style == "listing" or default_style == "literal" then
			if style == "" and metadata.block_positional_values[2] then style = "source" elseif style ~= "source" and style ~= "listing" and style ~= "literal" and style ~= "verse" and not DIAGRAM_STYLES[style] then style = default_style end
		elseif default_style == "pass" then if style ~= "stem" and style ~= "latexmath" and style ~= "asciimath" then style = default_style end
		elseif default_style == "quote" then if style ~= "verse" then style = default_style end
		elseif not ADMONITION_TITLES[style] then style = default_style end
		self:add_styled_block(block_list, style, content, metadata, false, depth)
	end
	return last_line + 1
end

function AsciidocParser:add_table(block_list, content, delimiter_character, metadata, depth)
	--: is(block_list, List(Block)); is(content, MarkupLines); is(delimiter_character, String); is(metadata, AsciidocBlockMetadata); is(depth, Number)
	--: returns()
	local named_values, options, pause = metadata.block_named_values, metadata.block_options, self.session.pause_if_slice_is_over
	local format = named_values.format or delimiter_character == "," and "csv" or delimiter_character == ":" and "dsv" or "psv"
	local separator = named_values.separator or format == "csv" and "," or format == "dsv" and ":" or format == "tsv" and "\t" or delimiter_character == "!" and "!" or "|"
	if separator == "\\t" then separator = "\t" elseif separator == "" then separator = "|" end
	local is_separated_values = format == "csv" or format == "dsv" or format == "tsv"
	if is_separated_values and (#separator ~= 1 or separator:find("%w")) then separator = "," end
	for i, text in ipairs(content.line_texts) do if text == "//" then content.line_texts[i] = "" end end
	local rows = {} --: is(rows, List(List(documents.DocumentTableCell)))
	self:add_caption(block_list, metadata)
	for i, parsed_row in ipairs(tables.parse_asciidoc_table(content, { table_columns = named_values.cols, table_separator = separator, is_separated_values = is_separated_values, has_quoted_values = format ~= "dsv", has_header_row = options.header == true or metadata.block_style == "header", has_no_header_row = options.noheader == true }, function() self.session.report_unread_content("repeated cells of a table", "repeated cells of tables", "they are too long") end, pause)) do
		if self.is_stopped then break end
		local cells = {} --: is(cells, List(documents.DocumentTableCell))
		for k, cell in ipairs(parsed_row) do
			if self.is_stopped then break end
			if not self.session.count_document_parts(cell.asciidoc_cell_column_span) then self.is_stopped = true end
			cells[k] = { blocks = self:parse_cell(cell, depth), is_header = cell.is_asciidoc_header_cell, align = cell.asciidoc_cell_alignment, column_span = cell.asciidoc_cell_column_span, row_span = cell.asciidoc_cell_row_span }
		end
		rows[i] = cells
	end
	for _, file_line in ipairs(content.line_texts) do if is_file_inclusion(file_line) then self.session.report_unread_content("the content of a file", "the content of files", "other files aren't read") end end
	if #rows > 0 then self:add_block(block_list, { discriminator = "table", rows = rows }) end
end

function AsciidocParser:parse_cell(cell, depth)
	--: is(cell, tables.AsciidocTableCell); is(depth, Number)
	--: returns(List(Block))
	local lines, letter, blocks = cell.asciidoc_cell_lines, cell.cell_style_letter, {} --: is(blocks, List(Block))
	if letter == "a" then return self:parse_blocks(lines, depth + 1) end
	local line_count = #lines.line_texts
	if letter == "l" then
		self:add_code(blocks, lines, 1, line_count, nil)
		return blocks
	elseif letter == "v" then
		self:add_paragraph(blocks, line_based_markup.join_markup_lines(lines, 1, line_count, false, self.session.pause_if_slice_is_over), true, nil)
		return blocks
	end
	local whole_text_style, line = letter == "s" and "strong" or letter == "e" and "emphasized" or letter == "m" and "code" or nil, 1 --: is(line, Number)
	while line <= line_count do
		local last_line = line
		while (lines.line_texts[last_line] or "") ~= "" and (lines.line_texts[last_line + 1] or "") ~= "" do last_line = last_line + 1 end
		self:add_paragraph(blocks, self:join_lines(lines, line, last_line), false, whole_text_style)
		line = last_line + 1
	end
	return blocks
end

-- Returns the level of the heading, and where its title begins and ends in the line, or nil if the line isn't one.
local function match_heading(text)
	--: is(text, String)
	--: returns(Optional(Number), Number, Number)
	local marker = text:match("^(=+) +%S") or text:match("^(#+) +%S")
	if not marker or #marker > 6 then return nil, 0, 0 end
	local title_start, title_end = text:find("[^ ]", #marker + 1) or 1, #text
	-- The title can have the same marker at its end.
	if text:sub(-#marker - 1) == " " .. marker and title_end - #marker - 1 > title_start then title_end = title_end - #marker - 1 end
	return #marker, title_start, title_end
end

local UNDERLINE_LEVELS = { ["="] = 1, ["-"] = 2, ["~"] = 3, ["^"] = 4, ["+"] = 5 } --: is(UNDERLINE_LEVELS, Map(String, Number))

function AsciidocParser:add_heading(block_list, level, title_markup, metadata)
	--: is(block_list, List(Block)); is(level, Number); is(title_markup, JoinedMarkup); is(metadata, AsciidocBlockMetadata)
	--: returns()
	local source_byte = title_markup.joined_line_source_bytes[1] or 0
	local level_offset = tonumber(((inline_markup.find_attribute_value(self.inline_context, "leveloffset", source_byte) or ""):gsub("^%+", ""))) or 0
	local heading = { discriminator = "heading", text = "", marks = {}, level = math.max(1, math.min(6, level + math.floor(level_offset))), name = nil } --: is(heading, documents.HeadingBlock)
	self:add_text_block(block_list, heading, title_markup, false, nil)
	self.headings[#self.headings + 1] = heading
	if metadata.block_style == "discrete" or metadata.block_style == "float" then self.discrete_headings[heading] = true
	elseif level > 1 and (inline_markup.find_attribute_value(self.inline_context, "sectnums", source_byte) or inline_markup.find_attribute_value(self.inline_context, "numbered", source_byte)) then self.session.report_unread_content("the number of a heading", "the numbers of headings", "they aren't in the file") end
end

function AsciidocParser:add_image(block_list, lines, line, target, metadata)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(line, Number); is(target, String); is(metadata, AsciidocBlockMetadata)
	--: returns()
	-- Parsed as an inline image, which has one colon less and no spaces.
	local text, source_byte, blocks = lines.line_texts[line] or "", lines.line_source_bytes[line] or 0, {} --: is(blocks, List(Block))
	local markup = "image:" .. target:gsub(" ", "%%20") .. text:sub(#"image::" + #target + 1)
	self:add_paragraph(blocks, { joined_text = markup, joined_line_offsets = { 0, 6 }, joined_line_source_bytes = { source_byte, source_byte + 7 } }, false, nil)
	local title = inline_markup.parse_element_attributes(text:sub(#"image::" + #target + 2, -2)).named_values.title
	if not metadata.block_title and title then metadata = { block_style = "", block_ids = {}, block_options = {}, block_title = { joined_text = title, joined_line_offsets = { 0 }, joined_line_source_bytes = { source_byte } }, block_positional_values = {}, block_named_values = {}, has_attributes = true } end
	if not metadata.block_title then
		for _, block in ipairs(blocks) do block_list[#block_list + 1] = block end
		return
	end
	self:add_caption(blocks, metadata)
	self:add_group(block_list, "figure", blocks)
end

-- Adds what the line name::target[attributes] stands for. Returns whether it's a macro.
function AsciidocParser:parse_block_macro(block_list, lines, line, metadata)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(line, Number); is(metadata, AsciidocBlockMetadata)
	--: returns(Boolean)
	local text = lines.line_texts[line] or ""
	if text:sub(-1) ~= "]" then return false end
	local name, raw_target = text:match("^(%l[%w_%-]*)::([^%s%[][^%[]*)%[")
	if not name then name, raw_target = text:match("^(toc)::()%[") end
	if not name then return false end
	if name == "toc" then
		self:add_contents(block_list)
		return true
	end
	local target = self:expand_text(type(raw_target) == "string" and raw_target or "", lines.line_source_bytes[line] or 0)
	if name == "image" then self:add_image(block_list, lines, line, type(raw_target) == "string" and raw_target or "", metadata)
	elseif name == "include" then
		self:add_title(block_list, metadata)
		self.session.report_unread_content("the content of a file", "the content of files", "other files aren't read, only linked")
		self:add_linked_text(block_list, target, target)
	elseif name == "video" or name == "audio" then
		self:add_title(block_list, metadata)
		self.session.report_unread_content(name == "video" and "a video" or "a sound", name == "video" and "videos" or "sounds", "there is only a link to them")
		local service = text:match("%[([%a]+)", #name + 3) or ""
		local destination = name == "video" and service == "youtube" and "https://www.youtube.com/watch?v=" .. target or name == "video" and service == "vimeo" and "https://vimeo.com/" .. target or inline_markup.get_image_destination(self.inline_context, target, lines.line_source_bytes[line] or 0)
		self:add_linked_text(block_list, destination, destination)
	else
		self:add_title(block_list, metadata)
		self:add_unread_markup(block_list, lines, line, line, "the macro " .. name, "macros " .. name, "they belong to an extension")
	end
	return true
end

-- Its entries are added at the end, as the headings aren't known yet.
function AsciidocParser:add_contents(block_list)
	--: is(block_list, List(Block))
	--: returns()
	local title, blocks = inline_markup.find_attribute_value(self.inline_context, "toc-title", math.huge) or "Table of Contents", {} --: is(blocks, List(Block))
	if title ~= "" then self:add_strong_text(blocks, title) end
	local group = { discriminator = "group", group_role = "contents", blocks = blocks } --: is(group, documents.GroupBlock)
	self.contents_groups[#self.contents_groups + 1] = group
	self:add_block(block_list, group)
end

function AsciidocParser:parse_paragraph(block_list, lines, first_line, metadata, outer_markers, depth)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(metadata, AsciidocBlockMetadata); is(outer_markers, Map(String, Boolean)); is(depth, Number)
	--: returns(Number)
	local last_line = self:find_text_end(lines, first_line, next(outer_markers) ~= nil)
	local text, style, column = lines.line_texts[first_line] or "", metadata.block_style, 0
	local admonition = text:match("^(%u+): ")
	if style == "" and metadata.block_positional_values[2] then style = "source" end
	if style == "" and admonition and ADMONITION_TITLES[admonition] then style, column = admonition, #admonition + 2 end
	if style == "" and text:find("^> ") then
		-- As in Markdown.
		local quoted_lines = self:copy_lines(lines, first_line, last_line, 0, 0)
		for i, quoted_text in ipairs(quoted_lines.line_texts) do
			local marker = quoted_text:match("^> ?") or ""
			quoted_lines.line_texts[i], quoted_lines.line_source_bytes[i] = quoted_text:sub(#marker + 1), (quoted_lines.line_source_bytes[i] or 0) + #marker
		end
		self:add_styled_block(block_list, "quote", quoted_lines, metadata, false, depth)
		return last_line + 1
	end
	local last_text = lines.line_texts[last_line] or ""
	local has_attribution = style == "" and last_line > first_line and text:sub(1, 1) == '"' and last_text:find("^%-%- %S") and (lines.line_texts[last_line - 1] or ""):sub(-1) == '"'
	if has_attribution then
		local blocks = {} --: is(blocks, List(Block))
		self:add_title(blocks, metadata)
		local quoted_markup = self:join_lines(self:copy_lines(lines, first_line, last_line - 1, 1, 0), 1, last_line - first_line)
		quoted_markup.joined_text = quoted_markup.joined_text:sub(1, -2)
		self:add_paragraph(blocks, quoted_markup, false, nil)
		self:add_paragraph(blocks, { joined_text = "— " .. last_text:sub(4), joined_line_offsets = { 0 }, joined_line_source_bytes = { lines.line_source_bytes[last_line] or 0 } }, false, nil)
		self:add_quote(block_list, blocks)
		return last_line + 1
	end
	self:add_styled_block(block_list, style, self:copy_lines(lines, first_line, last_line, column, 0), metadata, true, depth)
	return last_line + 1
end

-- Adds the block that begins in this line, with the lines before it that are about it. Returns the line after it.
-- outer_markers: Those of the lists around it, as their items end it.
function AsciidocParser:parse_block(block_list, lines, first_line, depth, outer_markers)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(first_line, Number); is(depth, Number); is(outer_markers, Map(String, Boolean))
	--: returns(Number)
	local metadata, line = self:read_metadata(lines, first_line)
	local text, next_text = lines.line_texts[line] or "", lines.line_texts[line + 1] or ""
	if text == "" then return line end
	self:register_block_ids(metadata)
	local marker = match_list_marker(text)
	if marker and not outer_markers[marker.asciidoc_list_marker] then
		if not ADMONITION_TITLES[metadata.block_style] then return self:parse_list(block_list, lines, line, metadata, outer_markers, depth) end
		local blocks = {} --: is(blocks, List(Block))
		self:add_strong_text(blocks, ADMONITION_TITLES[metadata.block_style] or "")
		local next_line = self:parse_list(blocks, lines, line, metadata, outer_markers, depth + 1)
		self:add_quote(block_list, blocks)
		return next_line
	end
	if text:sub(1, 1) == " " and metadata.block_style == "" then
		self:add_title(block_list, metadata)
		return self:parse_indented_code(block_list, lines, line, next(outer_markers) ~= nil)
	end
	local level, title_start, title_end = match_heading(text)
	if level then
		self:add_heading(block_list, level, line_based_markup.create_joined_markup_from_line_part(lines, line, title_start, title_end), metadata)
		return line + 1
	end
	if preprocessing.is_heading_underline(next_text, text) then
		self:add_heading(block_list, UNDERLINE_LEVELS[next_text:sub(1, 1)] or 2, line_based_markup.create_joined_markup_from_line_part(lines, line, 1, #text), metadata)
		return line + 2
	end
	local delimiter = preprocessing.find_closing_delimiter(text)
	if delimiter then return self:parse_delimited_block(block_list, lines, line, delimiter, metadata, depth) end
	if text == "'''" or text == "---" or text == "***" or text == "- - -" or text == "* * *" then
		self:add_block(block_list, { discriminator = "thematic break" })
		return line + 1
	end
	if text:find("^<<<+$") or self:parse_block_macro(block_list, lines, line, metadata) then return line + 1 end
	return self:parse_paragraph(block_list, lines, line, metadata, outer_markers, depth)
end

function AsciidocParser:parse_blocks(lines, depth)
	--: is(lines, MarkupLines); is(depth, Number)
	--: returns(List(Block))
	local block_list, line, line_count = {}, 1, #lines.line_texts --: is(block_list, List(Block)); is(line, Number)
	if depth > MAX_BLOCK_DEPTH then
		self:add_unread_markup(block_list, lines, 1, line_count, "a part of the document", "parts of the document", "they are nested too deeply")
		return block_list
	end
	while line <= line_count and not self.is_stopped do
		self.session.pause_if_slice_is_over()
		if lines.line_texts[line] == "" or lines.line_texts[line] == "//" then line = line + 1 else line = self:parse_block(block_list, lines, line, depth, {}) end
	end
	return block_list
end

-- The document -----------------------------------------------------------------------------------------------------------------

function AsciidocParser:parse_pending_text(pending_text)
	--: is(pending_text, AsciidocPendingText)
	--: returns()
	local block, style = pending_text.pending_text_block, pending_text.whole_text_style
	self.inline_context.current_attribute_version = pending_text.pending_text_version
	local text, marks, source_map = inline_markup.parse_inline_markup(self.inline_context, pending_text.pending_markup, pending_text.keeps_line_breaks)
	if text ~= "" and style and self.session.count_document_parts(1) then
		if style == "code" then marks[#marks + 1] = { discriminator = "code", start_byte = 0, end_byte = #text } else marks[#marks + 1] = { discriminator = "style", start_byte = 0, end_byte = #text, text_style = style == "emphasized" and "emphasized" or "strong" } end
	end
	block.text, block.marks, self.text_source_maps[block] = text, marks, source_map
end

-- Makes the id that Asciidoctor creates for a heading, and its text, lead to it.
function AsciidocParser:register_heading(heading, attribute_version)
	--: is(heading, documents.HeadingBlock); is(attribute_version, Number)
	--: returns()
	local context = self.inline_context
	local prefix, separator = inline_markup.find_attribute_value(context, "idprefix", attribute_version) or "_", inline_markup.find_attribute_value(context, "idseparator", attribute_version) or "_"
	local words = {} --: is(words, List(String))
	for word in heading.text:lower():gsub("[^%w_%s.\128-\255%-]", ""):gmatch("[^%s.%-]+") do words[#words + 1] = word end
	local id = prefix .. table.concat(words, separator)
	local target = { target_text_block = heading, reference_text = nil } --: is(target, inline_markup.AsciidocTarget)
	local targets = context.reference_targets_by_id
	for _, name in ipairs({ id, heading.text }) do targets[name] = targets[name] or target end
end

function AsciidocParser:resolve_links()
	--: returns()
	local unresolved_marks, has_unresolved_marks = {}, false --: is(unresolved_marks, Set(documents.InlineMark))
	for _, pending_link in ipairs(self.inline_context.inline_links) do
		local target, link_mark = self.inline_context.reference_targets_by_id[pending_link.reference_id], pending_link.pending_reference_mark
		local target_block = target and target.target_text_block
		if target_block then
			link_mark.destination = "#"
			self.link_targets[#self.link_targets + 1] = { link = link_mark, block = target_block }
		else
			unresolved_marks[link_mark], has_unresolved_marks = true, true
			self.session.report_unread_content("where a link leads", "where links lead", "the document doesn't contain the target")
		end
		self.session.pause_if_slice_is_over()
	end
	if not has_unresolved_marks then return end
	local function remove_unresolved_marks(block)
		--: is(block, documents.TextBlock)
		--: returns()
		local marks, is_changed = {}, false --: is(marks, List(documents.InlineMark))
		for _, mark in ipairs(block.marks) do
			if unresolved_marks[mark] then is_changed = true else marks[#marks + 1] = mark end
			if mark.discriminator == "footnote" then for _, footnote_text_block in ipairs(documents.list_text_blocks(mark.blocks)) do remove_unresolved_marks(footnote_text_block) end else continue end
		end
		if is_changed then block.marks = marks end
	end
	for _, pending_text in ipairs(self.pending_texts) do
		remove_unresolved_marks(pending_text.pending_text_block)
		self.session.pause_if_slice_is_over()
	end
end

-- Reads the title, authors and revision. Returns the line after them.
function AsciidocParser:parse_header(block_list, lines, author_names)
	--: is(block_list, List(Block)); is(lines, MarkupLines); is(author_names, List(String))
	--: returns(Number)
	local line, context = 1, self.inline_context
	while lines.line_texts[line] == "" or lines.line_texts[line] == "//" do line = line + 1 end
	local text = lines.line_texts[line] or ""
	local level, title_start, title_end = match_heading(text)
	local has_underline = not level and preprocessing.is_heading_underline(lines.line_texts[line + 1] or "", text) and (lines.line_texts[line + 1] or ""):sub(1, 1) == "="
	local metadata = self:read_metadata(lines, #lines.line_texts + 1)
	local has_author_line = false
	if level == 1 or has_underline then
		self:add_heading(block_list, 1, line_based_markup.create_joined_markup_from_line_part(lines, line, has_underline and 1 or title_start, has_underline and #text or title_end), metadata)
		line = line + (has_underline and 2 or 1)
		local author_line = lines.line_texts[line] or ""
		if author_line ~= "" and author_line:find("^[%w\128-\255]") and not author_line:find("::", 1, true) then
			has_author_line = true
			for author in author_line:gmatch("[^;]+") do
				local name = author:gsub("<[^<>]*>", ""):gsub("_", " "):gsub("^%s+", "")
				name = line_based_markup.remove_trailing_space(name)
				if name ~= "" and #author_names < 100 then author_names[#author_names + 1] = name end
			end
			local last_line = self:find_text_end(lines, line, false)
			self:add_paragraph(block_list, self:join_lines(lines, line, last_line), true, nil)
			line = last_line + 1
		end
	end
	local first_body_line = line
	while lines.line_texts[first_body_line] == "" do first_body_line = first_body_line + 1 end
	local body_version = lines.line_source_bytes[first_body_line] or math.huge
	local author = inline_markup.find_attribute_value(context, "author", body_version)
	if author and author ~= "" and not has_author_line then
		author_names[1] = author
		self:add_block(block_list, { discriminator = "paragraph", text = author, marks = {} })
	end
	local contents_place = inline_markup.find_attribute_value(context, "toc", body_version)
	if contents_place and contents_place ~= "macro" then self:add_contents(block_list) end
	return line
end

-- Returns the blocks and the title.
function AsciidocParser:parse_document(content, author_names)
	--: is(content, String); is(author_names, List(String))
	--: returns(List(Block), Optional(String))
	local session, context = self.session, self.inline_context
	local lines = preprocessing.preprocess_lines(context, line_based_markup.split_into_markup_lines(content, session.pause_if_slice_is_over))
	local blocks = {} --: is(blocks, List(Block))
	local body_line = self:parse_header(blocks, lines, author_names)
	local title_heading = blocks[1]
	for _, block in ipairs(self:parse_blocks(self:copy_lines(lines, body_line, #lines.line_texts, 0, 0), 0)) do blocks[#blocks + 1] = block end
	-- Headings first, as the links to them show their text.
	for _, is_heading_pass in ipairs({ true, false }) do
		for _, pending_text in ipairs(self.pending_texts) do
			local block = pending_text.pending_text_block
			if (block.discriminator == "heading") == is_heading_pass then self:parse_pending_text(pending_text) end
			if is_heading_pass and block.discriminator == "heading" then self:register_heading(block, pending_text.pending_text_version) else end
			session.pause_if_slice_is_over()
		end
	end
	self:resolve_links()
	local listed_headings = {} --: is(listed_headings, List(documents.HeadingBlock))
	for _, heading in ipairs(self.headings) do if heading ~= title_heading and not self.discrete_headings[heading] then listed_headings[#listed_headings + 1] = heading end end
	local level_count = tonumber(inline_markup.find_attribute_value(context, "toclevels", math.huge) or "") or 2
	for i, group in ipairs(self.contents_groups) do
		if i > MAX_CONTENTS_LISTS then
			session.report_unread_content("a table of contents", "tables of contents", "the document has too many")
			break
		end
		local list = line_based_markup.create_table_of_contents(listed_headings, 1, 1 + level_count, self.link_targets, session.count_document_parts)
		if list then group.blocks[#group.blocks + 1] = list end
		session.pause_if_slice_is_over()
	end
	local title = inline_markup.find_attribute_value(context, "title", math.huge) or title_heading and title_heading.discriminator == "heading" and title_heading.text or nil
	return long_block_division.divide_long_blocks(blocks, self.link_targets, self.text_source_maps, session), title
end

function M.create_reader(event_loop, run_in_slices)
	--: is(event_loop, results.EventLoop); is(run_in_slices, results.RunInSlices)
	--: returns(documents.DocumentReader)
	return { supported_formats = { M.FORMAT }, read_document = function(serialized_document, callback)
		local content = serialized_document.content
		return document_parsing_session.read_document_in_slices(run_in_slices, content, true, function(session, markup)
			local parser, author_names = AsciidocParser.new(session), {} --: is(author_names, List(String))
			local blocks, title = parser:parse_document(markup, author_names)
			local document = { format = M.FORMAT, content = content, title = title, author_names = author_names, blocks = blocks, create_changed_document = nil, suggest_changes = nil, read_embedded_image = nil,
				find_source_range = line_based_markup.create_source_range_finder(event_loop, content, parser.text_source_maps), link_targets = parser.link_targets } --: is(document, documents.Document)
			return document, nil
		end, callback)
	end }
end

return M
