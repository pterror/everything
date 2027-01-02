-- Reads RTF documents (version 1.9.1 of the specification, https://interoperability.blob.core.windows.net/files/Archive_References/%5bMSFT-RTF%5d.pdf),
-- such as those of Word, LibreOffice, WordPad and TextEdit. They can't be changed.
--
-- Generated text, such as a page number or the number of a heading, is in the text. The blocks of a text box and floating images follow the
-- paragraph that contains them. Headings are found by the outline level or the name of their style, and code by the style or a fixed-width
-- font. Empty paragraphs are left out.
local character_sets = require("documents.rtf_character_sets")
local document_parsing_session = require("documents.document_parsing_session")
local documents = require("documents.document")
local long_block_division = require("documents.long_block_division")
local results = require("results")
local rtf_images = require("documents.rtf_images")
local rtf_tables = require("documents.rtf_tables")
local timestamps = require("documents.timestamps")
local utf8 = require("unicode.utf8")

local M = {}

--: local Block = documents.DocumentBlock
--: local Mark = documents.InlineMark

M.FORMAT = { name = "Rich Text (rtf)", file_extension = "rtf" } --: is(M.FORMAT, documents.DocumentFormat)

-- Groups inside more groups than this share the formatting of the group around them.
local MAX_GROUP_DEPTH = 2000
local MAX_TABLE_DEPTH = 8
-- Footnotes, comments and text boxes inside each other.
local MAX_TEXT_FLOW_DEPTH = 8
local MAX_LIST_LEVEL = 8
-- Longer lines in a fixed-width font are prose.
local MAX_CODE_LINE_BYTES = 200
local MAX_SEARCHED_CHUNK_BYTES = 2 ^ 15
local MAX_FONT_NAME_BYTES = 200
local TWIPS_PER_CSS_PIXEL = 15

local QUOTE_STYLE_NAMES = { quote = true, ["intense quote"] = true, quotations = true, ["block text"] = true, ["block quotation"] = true } --: is(QUOTE_STYLE_NAMES, Set(String))
local CODE_STYLE_NAMES = { ["html preformatted"] = true, ["preformatted text"] = true, ["source code"] = true } --: is(CODE_STYLE_NAMES, Set(String))
-- The characters of Wingdings that documents use in texts.
local WINGDINGS_CHARACTERS = { [" "] = " ", J = "☺", K = "😐", L = "☹", l = "●", n = "■", o = "□", q = "❑", r = "❒", u = "◆", v = "❖", ["\159"] = "•", ["\167"] = "▪", ["\168"] = "◻", ["\216"] = "➢", ["\223"] = "←", ["\224"] = "→", ["\225"] = "↑", ["\226"] = "↓", ["\232"] = "➔", ["\240"] = "⇨", ["\251"] = "✗", ["\252"] = "✓", ["\253"] = "☒", ["\254"] = "☑" } --: is(WINGDINGS_CHARACTERS, Map(String, String))

-- The destination of a HYPERLINK field. linked_bookmark_name: nil if it leads to another document.
--: RtfHyperlink = { hyperlink_destination = String, hyperlink_title = Optional(String), linked_bookmark_name = Optional(String) }
-- Values are never changed: a control word creates a new one, as groups share them.
-- text_styles: The names of documents.InlineStyle, and "code" for a fixed-width font. nil until it's needed.
--: RtfCharacterFormat = { has_bold_text = Boolean, has_italic_text = Boolean, is_underlined = Boolean, has_struck_text = Boolean, is_superscript = Boolean, is_subscript = Boolean, is_highlighted = Boolean, has_hidden_text = Boolean, font_number = Optional(Number), hyperlink = Optional(RtfHyperlink),
--:   is_suggested_insertion = Boolean, insertion_author_number = Number, insertion_date = Number, is_suggested_deletion = Boolean, deletion_author_number = Number, deletion_date = Number, text_styles = Optional(Set(String)) }
-- word_6_list: From \pn, which Word 6 and WordPad write instead of a list table.
--: RtfWord6List = { is_word_6_list_ordered = Boolean, first_word_6_list_number = Number }
-- outline_level: From 0. list_override_number: From \ls.
--: RtfParagraphFormat = { style_number = Number, outline_level = Optional(Number), is_in_table = Boolean, table_depth = Number, list_override_number = Number, list_level = Number, word_6_list = Optional(RtfWord6List), text_alignment = Optional(String), has_bottom_border = Boolean }
--: RtfParagraphStyle = { paragraph_style_name = String, style_outline_level = Optional(Number), style_list_override_number = Number }
--: RtfFont = { font_name = String, font_code_page = Optional(Number), is_fixed_width = Boolean, has_symbols = Boolean }
-- number_format: \levelnfc. 23 is a bullet, 255 is nothing.
--: RtfListLevel = { number_format = Number, first_number = Number }
--: RtfListDefinition = { list_levels = List(RtfListLevel) }
--: RtfListOverride = { overridden_list_id = Number, first_number_by_level = Map(Number, Number), override_level_count = Number }
-- field_checkbox_state: For FORMCHECKBOX.
--: RtfField = { instruction_parts = List(String), field_hyperlink = Optional(RtfHyperlink), has_field_result = Boolean, field_checkbox_state = Optional(Boolean) }
-- width_twips, height_twips, and the scales in percent: The size at which the image is shown.
--: extends(RtfOpenImage, rtf_images.RtfImage)
--: RtfOpenImage = { rtf_image_kind = String, image_data_ranges = List(rtf_images.RtfImageDataRange), width_twips = Optional(Number), height_twips = Optional(Number), horizontal_scale = Number, vertical_scale = Number }
--: RtfShape = { has_shape_content = Boolean }
-- What ends with the group.
-- fallback_character_count: How many characters after \u programs without Unicode show instead (\uc).
-- text_collector: Gets the text instead of the document.
-- shape_properties: The properties of the image or shape around, by name (\sn and \sv).
-- is_ignorable_destination: The next control word is the name of a destination that can be skipped.
--: RtfGroup = { character_format = RtfCharacterFormat, paragraph_format = RtfParagraphFormat, fallback_character_count = Number, text_collector = Optional(List(String)), on_group_end = Optional(Function({}, {})), group_field = Optional(RtfField), group_shape = Optional(RtfShape),
--:   shape_properties = Optional(Map(String, String)), open_rtf_image = Optional(RtfOpenImage), is_font_table = Boolean, is_color_table = Boolean, is_style_sheet = Boolean, is_formula = Boolean, skips_next_group = Boolean, is_ignorable_destination = Boolean }
-- open_styles: The byte at which each style begins.
-- open_hyperlink_start, open_insertion_start, open_deletion_start: Belong to open_format.
-- paragraph_bookmark_names: The bookmarks in it. is_horizontal_rule: It contains an image that is a line.
--: RtfOpenParagraph = { paragraph_text_parts = List(String), paragraph_byte_count = Number, paragraph_marks = List(Mark), open_format = RtfCharacterFormat, open_styles = Map(String, Number), open_hyperlink_start = Number, open_insertion_start = Number, open_deletion_start = Number,
--:   fixed_width_byte_count = Number, is_horizontal_rule = Boolean, list_marker_text = Optional(String), following_blocks = List(Block) }
-- list_key: Lists with the same key continue each other's numbers.
--: RtfListPosition = { list_key = String, list_nesting_level = Number, is_ordered_list = Boolean, list_item_number = Number }
--: RtfOpenList = { open_list_block = documents.ListBlock, open_list_position = RtfListPosition }
-- open_code_paragraphs: Paragraphs that become a code block if there are several.
-- is_certain_code: Their style says that they are code.
--: RtfBlockList = { listed_blocks = List(Block), open_lists = List(RtfOpenList), open_quote = Optional(documents.QuoteBlock), open_code_paragraphs = List(documents.ParagraphBlock), is_certain_code = Boolean }
--: RtfOpenTable = { table_rows = List(rtf_tables.RtfTableRow), row_cell_contents = List(rtf_tables.RtfCellContent), cell_block_list = RtfBlockList, open_cell_alignment = Optional(String) }
-- The body of the document, or the content of a footnote, comment or text box.
--: RtfTextFlow = { flow_block_list = RtfBlockList, open_rtf_tables = List(RtfOpenTable), open_paragraph = RtfOpenParagraph, flow_depth = Number }
--: RtfCommentStart = { commented_paragraph = RtfOpenParagraph, comment_start_byte = Number, comment_end_byte = Optional(Number) }
--: RtfLinkToBookmark = { link_mark = documents.LinkMark, target_bookmark_name = String }

local DEFAULT_CHARACTER_FORMAT = { has_bold_text = false, has_italic_text = false, is_underlined = false, has_struck_text = false, is_superscript = false, is_subscript = false, is_highlighted = false, has_hidden_text = false, font_number = nil, hyperlink = nil,
	is_suggested_insertion = false, insertion_author_number = 0, insertion_date = 0, is_suggested_deletion = false, deletion_author_number = 0, deletion_date = 0, text_styles = nil } --: is(DEFAULT_CHARACTER_FORMAT, RtfCharacterFormat)
local DEFAULT_PARAGRAPH_FORMAT = { style_number = 0, outline_level = nil, is_in_table = false, table_depth = 1, list_override_number = 0, list_level = 0, word_6_list = nil, text_alignment = nil, has_bottom_border = false } --: is(DEFAULT_PARAGRAPH_FORMAT, RtfParagraphFormat)

local function copy_character_format(format)
	--: is(format, RtfCharacterFormat)
	--: returns(RtfCharacterFormat)
	return { has_bold_text = format.has_bold_text, has_italic_text = format.has_italic_text, is_underlined = format.is_underlined, has_struck_text = format.has_struck_text, is_superscript = format.is_superscript, is_subscript = format.is_subscript, is_highlighted = format.is_highlighted, has_hidden_text = format.has_hidden_text,
		font_number = format.font_number, hyperlink = format.hyperlink, is_suggested_insertion = format.is_suggested_insertion, insertion_author_number = format.insertion_author_number, insertion_date = format.insertion_date, is_suggested_deletion = format.is_suggested_deletion,
		deletion_author_number = format.deletion_author_number, deletion_date = format.deletion_date, text_styles = nil }
end
local function copy_paragraph_format(format)
	--: is(format, RtfParagraphFormat)
	--: returns(RtfParagraphFormat)
	return { style_number = format.style_number, outline_level = format.outline_level, is_in_table = format.is_in_table, table_depth = format.table_depth, list_override_number = format.list_override_number, list_level = format.list_level, word_6_list = format.word_6_list,
		text_alignment = format.text_alignment, has_bottom_border = format.has_bottom_border }
end
local function create_open_paragraph()
	--: returns(RtfOpenParagraph)
	return { paragraph_text_parts = {}, paragraph_byte_count = 0, paragraph_marks = {}, open_format = DEFAULT_CHARACTER_FORMAT, open_styles = {}, open_hyperlink_start = 0, open_insertion_start = 0, open_deletion_start = 0, fixed_width_byte_count = 0, is_horizontal_rule = false, list_marker_text = nil, following_blocks = {} }
end
local function create_block_list()
	--: returns(RtfBlockList)
	return { listed_blocks = {}, open_lists = {}, open_quote = nil, open_code_paragraphs = {}, is_certain_code = false }
end
local function create_text_flow(flow_depth)
	--: is(flow_depth, Number)
	--: returns(RtfTextFlow)
	return { flow_block_list = create_block_list(), open_rtf_tables = {}, open_paragraph = create_open_paragraph(), flow_depth = flow_depth }
end

-- \revdttm: minutes, hours, days, months and years since 1900 as a bit field. Returns nil if there is no date.
local function unix_seconds_from_rtf_date(rtf_date)
	--: is(rtf_date, Number)
	--: returns(Optional(Number))
	if rtf_date < 0 then rtf_date = rtf_date + 2 ^ 32 end
	local minute, hour, day, month, year = rtf_date % 64, math.floor(rtf_date / 64) % 32, math.floor(rtf_date / 2048) % 32, math.floor(rtf_date / 65536) % 16, math.floor(rtf_date / 1048576) % 512
	if day == 0 or month == 0 or month > 12 then return nil end
	return timestamps.parse(("%04d-%02d-%02dT%02d:%02d:00Z"):format(1900 + year, month, day, hour, minute))
end

-- Lists of blocks ----------------------------------------------------------------------------------------------------------------------

local function has_indented_line(paragraphs)
	--: is(paragraphs, List(documents.ParagraphBlock))
	--: returns(Boolean)
	for _, paragraph in ipairs(paragraphs) do if paragraph.text:find("^[ \t]") or paragraph.text:find("%S  +%S") then return true end end
	return false
end

-- is_fixed_width_default: The usual text of the document has a fixed-width font, which then doesn't mean code by itself.
local function finish_open_code(block_list, is_fixed_width_default)
	--: is(block_list, RtfBlockList); is(is_fixed_width_default, Boolean)
	--: returns()
	local paragraphs, is_certain_code, blocks = block_list.open_code_paragraphs, block_list.is_certain_code, block_list.listed_blocks
	if #paragraphs == 0 then return end
	block_list.open_code_paragraphs, block_list.is_certain_code = {}, false
	if is_certain_code or #paragraphs > 1 and (not is_fixed_width_default or has_indented_line(paragraphs)) then
		local code_lines, code_marks, line_start_byte = {}, {}, 0 --: is(code_lines, List(String)); is(code_marks, List(Mark))
		for i, paragraph in ipairs(paragraphs) do
			code_lines[i] = paragraph.text
			for _, mark in ipairs(paragraph.marks) do
				mark.start_byte, mark.end_byte = mark.start_byte + line_start_byte, mark.end_byte + line_start_byte
				code_marks[#code_marks + 1] = mark
			end
			line_start_byte = line_start_byte + #paragraph.text + 1
		end
		blocks[#blocks + 1] = { discriminator = "code", text = table.concat(code_lines, "\n"), marks = code_marks, language = nil }
		return
	end
	for _, paragraph in ipairs(paragraphs) do
		if paragraph.text ~= "" or #paragraph.marks > 0 then
			if not is_fixed_width_default then paragraph.marks[#paragraph.marks + 1] = { discriminator = "code", start_byte = 0, end_byte = #paragraph.text } end
			blocks[#blocks + 1] = paragraph
		end
	end
end

local function add_block(block_list, block, is_fixed_width_default)
	--: is(block_list, RtfBlockList); is(block, Block); is(is_fixed_width_default, Boolean)
	--: returns()
	finish_open_code(block_list, is_fixed_width_default)
	block_list.open_lists, block_list.open_quote = {}, nil
	block_list.listed_blocks[#block_list.listed_blocks + 1] = block
end

local function add_list_paragraph(block_list, block, list_position, is_fixed_width_default)
	--: is(block_list, RtfBlockList); is(block, Block); is(list_position, RtfListPosition); is(is_fixed_width_default, Boolean)
	--: returns()
	finish_open_code(block_list, is_fixed_width_default)
	block_list.open_quote = nil
	local open_lists = block_list.open_lists
	local innermost_list = open_lists[#open_lists]
	while innermost_list and innermost_list.open_list_position.list_nesting_level > list_position.list_nesting_level do
		open_lists[#open_lists] = nil
		innermost_list = open_lists[#open_lists]
	end
	local innermost_position = innermost_list and innermost_list.open_list_position
	local item = { blocks = { block }, is_checked = nil } --: is(item, documents.ListItem)
	if innermost_list and innermost_position and innermost_position.list_nesting_level == list_position.list_nesting_level then
		if innermost_position.list_key == list_position.list_key and innermost_position.is_ordered_list == list_position.is_ordered_list and (not list_position.is_ordered_list or innermost_position.list_item_number + 1 == list_position.list_item_number) then
			local items = innermost_list.open_list_block.items
			items[#items + 1], innermost_list.open_list_position = item, list_position
			return
		end
		open_lists[#open_lists] = nil
		innermost_list = open_lists[#open_lists]
	end
	local list_block = { discriminator = "list", items = { item }, is_ordered = list_position.is_ordered_list, first_item_number = list_position.list_item_number } --: is(list_block, documents.ListBlock)
	local outer_items = innermost_list and innermost_list.open_list_block.items
	local outer_item = outer_items and outer_items[#outer_items]
	local containing_blocks = outer_item and outer_item.blocks or block_list.listed_blocks
	containing_blocks[#containing_blocks + 1] = list_block
	open_lists[#open_lists + 1] = { open_list_block = list_block, open_list_position = list_position }
end

-- The parser ---------------------------------------------------------------------------------------------------------------------------

local RtfParser = {}
RtfParser.__index = RtfParser
--: RtfControlWordHandler = Function({ RtfParser, Optional(Number) }, {})

function RtfParser.new(rtf_content, session)
	--: is(rtf_content, String); is(session, document_parsing_session.DocumentParsingSession)
	local group = { character_format = DEFAULT_CHARACTER_FORMAT, paragraph_format = DEFAULT_PARAGRAPH_FORMAT, fallback_character_count = 1, text_collector = nil, on_group_end = nil, group_field = nil, group_shape = nil, shape_properties = nil, open_rtf_image = nil,
		is_font_table = false, is_color_table = false, is_style_sheet = false, is_formula = false, skips_next_group = false, is_ignorable_destination = false } --: is(group, RtfGroup)
	local outer_groups, fonts, color_luminances, styles, list_definitions, list_overrides, revision_author_names, author_names = {}, {}, {}, {}, {}, {}, {}, {}
	--: is(outer_groups, List(RtfGroup)); is(fonts, Map(Number, RtfFont)); is(color_luminances, List(Number)); is(styles, Map(Number, RtfParagraphStyle)); is(list_definitions, Map(Number, RtfListDefinition)); is(list_overrides, Map(Number, RtfListOverride)); is(revision_author_names, List(String)); is(author_names, List(String))
	local item_numbers, pending_bookmark_names, block_by_bookmark_name, links_to_bookmarks, comment_starts, images, bitmap_files = {}, {}, {}, {}, {}, {}, {}
	--: is(item_numbers, Map(String, Map(Number, Number))); is(pending_bookmark_names, List(String)); is(block_by_bookmark_name, Map(String, documents.TextBlock)); is(links_to_bookmarks, List(RtfLinkToBookmark)); is(comment_starts, Map(String, RtfCommentStart)); is(images, Map(String, rtf_images.RtfImage)); is(bitmap_files, Map(String, String))
	local pending_bytes = {} --: is(pending_bytes, List(String))
	local self = setmetatable({ rtf_content = rtf_content, session = session, position = 1, is_stopped = false, group = group, outer_groups = outer_groups, unsaved_group_depth = 0, text_flow = create_text_flow(0),
		pending_bytes = pending_bytes, skipped_character_count = 0, high_surrogate = nil, default_code_page = 1252, default_font_number = 0, fonts = fonts, defined_font_number = nil, color_luminances = color_luminances, color_components = { 255, 255, 255 }, styles = styles,
		list_definitions = list_definitions, defined_list = nil, list_overrides = list_overrides, defined_list_override = nil, item_numbers = item_numbers, row_definition = rtf_tables.create_row_definition(), cell_definition = nil, pending_bookmark_names = pending_bookmark_names, block_by_bookmark_name = block_by_bookmark_name,
		links_to_bookmarks = links_to_bookmarks, comment_starts = comment_starts, comment_author_name = nil, revision_author_names = revision_author_names, images = images, bitmap_files = bitmap_files, image_count = 0, document_title = nil, author_names = author_names }, RtfParser)
	--: is(self.high_surrogate, Optional(Number)); is(self.defined_font_number, Optional(Number)); is(self.defined_list, Optional(RtfListDefinition)); is(self.defined_list_override, Optional(RtfListOverride)); is(self.cell_definition, Optional(rtf_tables.RtfCellDefinition)); is(self.comment_author_name, Optional(String)); is(self.document_title, Optional(String))
	return self
end

function RtfParser:count_parts(part_count)
	--: is(part_count, Number)
	--: returns()
	if not self.session.count_document_parts(part_count) then self.is_stopped = true end
end

function RtfParser:is_default_font_fixed_width()
	--: returns(Boolean)
	local default_font = self.fonts[self.default_font_number]
	return default_font ~= nil and default_font.is_fixed_width
end

-- Text ------------------------------------------------------------------------------------------------------------------------

function RtfParser:get_text_styles(format)
	--: is(format, RtfCharacterFormat)
	--: returns(Set(String))
	local known_styles = format.text_styles
	if known_styles then return known_styles end
	local styles = {} --: is(styles, Set(String))
	if format.has_bold_text then styles.strong = true end
	if format.has_italic_text then styles.emphasized = true end
	if format.has_struck_text then styles.struck = true end
	if format.is_superscript then styles.raised = true elseif format.is_subscript then styles.lowered = true end
	if format.is_highlighted then styles.highlighted = true end
	-- Links are underlined anyway.
	if format.is_underlined and not format.hyperlink then styles.underlined = true end
	local font = self.fonts[format.font_number or self.default_font_number]
	if font and font.is_fixed_width then styles.code = true end
	format.text_styles = styles
	return styles
end

local INLINE_STYLES = { "strong", "emphasized", "struck", "raised", "lowered", "highlighted", "underlined" } --: is(INLINE_STYLES, List(documents.InlineStyle))

-- Ends the marks that don't apply to the following text, and begins those that do.
function RtfParser:switch_character_format(paragraph, format)
	--: is(paragraph, RtfOpenParagraph); is(format, RtfCharacterFormat)
	--: returns()
	local open_format, end_byte, marks = paragraph.open_format, paragraph.paragraph_byte_count, paragraph.paragraph_marks
	if open_format == format then return end
	local styles, open_styles, previous_mark_count = self:get_text_styles(format), paragraph.open_styles, #marks
	for _, style in ipairs(INLINE_STYLES) do
		local start_byte = open_styles[style]
		if start_byte and not styles[style] then
			open_styles[style] = nil
			if end_byte > start_byte then marks[#marks + 1] = { discriminator = "style", start_byte = start_byte, end_byte = end_byte, text_style = style } end
		elseif not start_byte and styles[style] then open_styles[style] = end_byte end
	end
	local code_start_byte = open_styles.code
	if code_start_byte and not styles.code then
		open_styles.code = nil
		if end_byte > code_start_byte then marks[#marks + 1] = { discriminator = "code", start_byte = code_start_byte, end_byte = end_byte } end
	elseif not code_start_byte and styles.code then open_styles.code = end_byte end
	local open_hyperlink = open_format.hyperlink
	if open_hyperlink ~= format.hyperlink then
		if open_hyperlink and end_byte > paragraph.open_hyperlink_start then
			local link_mark = { discriminator = "link", start_byte = paragraph.open_hyperlink_start, end_byte = end_byte, destination = open_hyperlink.hyperlink_destination, title = open_hyperlink.hyperlink_title } --: is(link_mark, documents.LinkMark)
			marks[#marks + 1] = link_mark
			local linked_bookmark_name = open_hyperlink.linked_bookmark_name
			if linked_bookmark_name then
				local link_to_bookmark = { link_mark = link_mark, target_bookmark_name = linked_bookmark_name } --: is(link_to_bookmark, RtfLinkToBookmark)
				self.links_to_bookmarks[#self.links_to_bookmarks + 1] = link_to_bookmark
			end
		end
		paragraph.open_hyperlink_start = end_byte
	end
	if open_format.is_suggested_insertion ~= format.is_suggested_insertion or open_format.insertion_author_number ~= format.insertion_author_number or open_format.insertion_date ~= format.insertion_date then
		if open_format.is_suggested_insertion and end_byte > paragraph.open_insertion_start then
			marks[#marks + 1] = { discriminator = "insertion", start_byte = paragraph.open_insertion_start, end_byte = end_byte, author_name = self.revision_author_names[open_format.insertion_author_number + 1], suggested_at_unix_seconds = unix_seconds_from_rtf_date(open_format.insertion_date) }
		end
		paragraph.open_insertion_start = end_byte
	end
	if open_format.is_suggested_deletion ~= format.is_suggested_deletion or open_format.deletion_author_number ~= format.deletion_author_number or open_format.deletion_date ~= format.deletion_date then
		if open_format.is_suggested_deletion and end_byte > paragraph.open_deletion_start then
			marks[#marks + 1] = { discriminator = "deletion", start_byte = paragraph.open_deletion_start, end_byte = end_byte, author_name = self.revision_author_names[open_format.deletion_author_number + 1], suggested_at_unix_seconds = unix_seconds_from_rtf_date(open_format.deletion_date) }
		end
		paragraph.open_deletion_start = end_byte
	end
	paragraph.open_format = format
	if #marks > previous_mark_count then self:count_parts(#marks - previous_mark_count) end
end

function RtfParser:add_font_table_text(text)
	--: is(text, String)
	--: returns()
	local font = self.fonts[self.defined_font_number or -1]
	if not font then return end
	local name_end = text:find(";", 1, true)
	if #font.font_name < MAX_FONT_NAME_BYTES then font.font_name = font.font_name .. text:sub(1, math.min(name_end and name_end - 1 or #text, MAX_FONT_NAME_BYTES)) end
	if not name_end then return end
	local font_name = font.font_name:lower():match("^%s*(.-)%s*$") or ""
	if font_name:find("courier", 1, true) or font_name:find("consolas", 1, true) or font_name:find("menlo", 1, true) or font_name:find("monaco", 1, true) or font_name:find("lucida console", 1, true) or font_name:find("%f[%a]mono%f[%A]") or font_name:find("source code", 1, true) or font_name:find("fira code", 1, true) then font.is_fixed_width = true end
	if font.has_symbols and font_name == "symbol" then font.font_code_page, font.has_symbols = character_sets.SYMBOL_CODE_PAGE, false end
	self.defined_font_number = nil
end

-- Adds a text in UTF-8 to where the group puts its text.
function RtfParser:add_text(text)
	--: is(text, String)
	--: returns()
	local group = self.group
	if text == "" then return end
	local text_collector = group.text_collector
	if group.is_font_table then return self:add_font_table_text(text)
	elseif group.is_color_table then
		for _ in text:gmatch(";") do
			local components = self.color_components
			self.color_luminances[#self.color_luminances + 1], self.color_components = math.min(components[1] or 255, components[2] or 255, components[3] or 255), { 255, 255, 255 }
		end
		return
	elseif text_collector then
		text_collector[#text_collector + 1] = text
		return
	elseif group.open_rtf_image or group.is_style_sheet then return end
	local format = group.character_format
	if format.has_hidden_text then return self.session.report_unread_content("hidden text", "hidden texts", "Word doesn't show it either") end
	local field, shape, paragraph = group.group_field, group.group_shape, self.text_flow.open_paragraph
	if field then field.has_field_result = true end
	if shape then shape.has_shape_content = true end
	self:switch_character_format(paragraph, format)
	paragraph.paragraph_text_parts[#paragraph.paragraph_text_parts + 1], paragraph.paragraph_byte_count = text, paragraph.paragraph_byte_count + #text
	if self:get_text_styles(format).code then paragraph.fixed_width_byte_count = paragraph.fixed_width_byte_count + #text end
end

-- Decodes the bytes that were read so far. They are collected, as a character can have several.
function RtfParser:flush_pending_bytes()
	--: returns()
	if #self.pending_bytes == 0 then return end
	local bytes = table.concat(self.pending_bytes)
	self.pending_bytes, self.high_surrogate = {}, nil
	local font = not self.group.is_font_table and self.fonts[self.group.character_format.font_number or self.default_font_number] or nil
	if font and font.has_symbols then return self:add_symbols(bytes) end
	local code_page = font and font.font_code_page or self.default_code_page
	if not character_sets.is_code_page_supported(code_page) and bytes:find("[\128-\255]") then self.session.report_unread_content("a text in the code page " .. ("%d"):format(code_page), "texts in the code page " .. ("%d"):format(code_page), "it isn't supported, so some characters are wrong") end
	local text, is_valid = character_sets.decode_rtf_bytes(bytes, code_page)
	if not is_valid then self.session.report_unread_content("a text with invalid characters", "texts with invalid characters", "the code page doesn't have them") end
	self:add_text(text)
end

-- Adds characters of a font with symbols, such as Wingdings.
function RtfParser:add_symbols(bytes)
	--: is(bytes, String)
	--: returns()
	self:add_text((bytes:gsub(".", function(symbol_byte)
		--: is(symbol_byte, String)
		local character = WINGDINGS_CHARACTERS[symbol_byte]
		if not character then
			if not self.group.text_collector then self.session.report_unread_content("a symbol", "symbols", "the font has characters of its own") end
			return "\u{FFFD}"
		end
		return character
	end)))
end

function RtfParser:add_bytes(bytes)
	--: is(bytes, String)
	--: returns()
	local skipped_byte_count = math.min(self.skipped_character_count, #bytes)
	if skipped_byte_count > 0 then
		self.skipped_character_count = self.skipped_character_count - skipped_byte_count
		bytes = bytes:sub(skipped_byte_count + 1)
	end
	if bytes ~= "" then self.pending_bytes[#self.pending_bytes + 1] = bytes end
end

-- Adds the character of a control word. It counts as one of the characters that \u makes superfluous.
function RtfParser:add_character(character)
	--: is(character, String)
	--: returns()
	if self.skipped_character_count > 0 then
		self.skipped_character_count = self.skipped_character_count - 1
		return
	end
	self:flush_pending_bytes()
	self:add_text(character)
end

function RtfParser:add_utf16_code_unit(code_unit)
	--: is(code_unit, Number)
	--: returns()
	self:flush_pending_bytes()
	code_unit = code_unit % 65536
	local high_surrogate = self.high_surrogate
	self.high_surrogate, self.skipped_character_count = nil, self.group.fallback_character_count
	if code_unit >= 0xD800 and code_unit < 0xDC00 then self.high_surrogate = code_unit return end
	if code_unit >= 0xDC00 and code_unit < 0xE000 then
		if high_surrogate then return self:add_text(utf8.encode_code_point(0x10000 + (high_surrogate - 0xD800) * 1024 + code_unit - 0xDC00)) end
		code_unit = 0xFFFD
	end
	-- Fonts with symbols have their characters here.
	if code_unit >= 0xF020 and code_unit <= 0xF0FF then
		local font = self.fonts[self.group.character_format.font_number or self.default_font_number]
		if font and font.font_code_page == character_sets.SYMBOL_CODE_PAGE then return self:add_text((character_sets.decode_rtf_bytes(string.char(code_unit - 0xF000), character_sets.SYMBOL_CODE_PAGE))) end
		return self:add_symbols(string.char(code_unit - 0xF000))
	end
	if code_unit < 32 and code_unit ~= 9 then return end
	self:add_text(utf8.encode_code_point(code_unit))
end

-- Paragraphs ------------------------------------------------------------------------------------------------------------------

function RtfParser:close_innermost_table(flow)
	--: is(flow, RtfTextFlow)
	--: returns()
	local open_table = flow.open_rtf_tables[#flow.open_rtf_tables]
	if not open_table then return end
	finish_open_code(open_table.cell_block_list, self:is_default_font_fixed_width())
	if #open_table.cell_block_list.listed_blocks > 0 then open_table.row_cell_contents[#open_table.row_cell_contents + 1] = { cell_blocks = open_table.cell_block_list.listed_blocks, cell_alignment = open_table.open_cell_alignment } end
	if #open_table.row_cell_contents > 0 then open_table.table_rows[#open_table.table_rows + 1] = { row_definition = self.row_definition, cell_contents = open_table.row_cell_contents } end
	flow.open_rtf_tables[#flow.open_rtf_tables] = nil
	if #open_table.table_rows == 0 then return end
	local outer_table = flow.open_rtf_tables[#flow.open_rtf_tables]
	add_block(outer_table and outer_table.cell_block_list or flow.flow_block_list, rtf_tables.create_table_block(open_table.table_rows), self:is_default_font_fixed_width())
end

-- Returns where the blocks of this table depth go: into the current cell, or for 0 into the text itself. Ends deeper tables.
function RtfParser:get_block_list(flow, table_depth)
	--: is(flow, RtfTextFlow); is(table_depth, Number)
	--: returns(RtfBlockList)
	while #flow.open_rtf_tables > table_depth do self:close_innermost_table(flow) end
	while #flow.open_rtf_tables < table_depth do flow.open_rtf_tables[#flow.open_rtf_tables + 1] = { table_rows = {}, row_cell_contents = {}, cell_block_list = create_block_list(), open_cell_alignment = nil } end
	local open_table = flow.open_rtf_tables[table_depth]
	return open_table and open_table.cell_block_list or flow.flow_block_list
end

-- Returns the position of the paragraph in a list, or nil if it's in none.
function RtfParser:find_list_position(paragraph, format, style)
	--: is(paragraph, RtfOpenParagraph); is(format, RtfParagraphFormat); is(style, Optional(RtfParagraphStyle))
	--: returns(Optional(RtfListPosition))
	local marker_text, word_6_list = paragraph.list_marker_text, format.word_6_list
	local list_level, list_key, number_format, first_number = math.max(0, math.min(MAX_LIST_LEVEL, format.list_level)), "", nil, 1 --: is(list_key, String); is(number_format, Optional(Number)); is(first_number, Number)
	local override_number = format.list_override_number ~= 0 and format.list_override_number or style and style.style_list_override_number or 0
	local marker_number = tonumber(marker_text and marker_text:match("(%d+)[^%w]*$") or "")
	if override_number ~= 0 then
		local override = self.list_overrides[override_number]
		local list_definition = override and self.list_definitions[override.overridden_list_id]
		local list_level_definition = list_definition and list_definition.list_levels[list_level + 1]
		list_key = override and "list " .. override.overridden_list_id or "override " .. override_number
		if list_level_definition then number_format, first_number = list_level_definition.number_format, list_level_definition.first_number end
		local overridden_first_number = override and override.first_number_by_level[list_level]
		if overridden_first_number then list_key, first_number = "override " .. override_number, overridden_first_number end
	elseif word_6_list then list_key, number_format, first_number = "word 6", word_6_list.is_word_6_list_ordered and 0 or 23, word_6_list.first_word_6_list_number end
	if not number_format then
		if not marker_text then return nil end
		-- The marker that was generated by the program that wrote the file.
		number_format = marker_text:find("%w") and not marker_text:find("^%s*o%s*$") and 0 or 23
	end
	if number_format == 255 then return nil end
	local is_ordered_list = number_format ~= 23
	if is_ordered_list and number_format >= 1 and number_format <= 4 then self.session.report_unread_content("the kind of numbers of a list item", "kinds of numbers of list items", "letters and Roman numerals are shown as numbers") end
	local numbers_by_level = self.item_numbers[list_key] or {}
	local previous_number = numbers_by_level[list_level]
	local item_number = is_ordered_list and marker_number or previous_number and previous_number + 1 or first_number
	numbers_by_level[list_level] = item_number
	for deeper_level = list_level + 1, MAX_LIST_LEVEL do numbers_by_level[deeper_level] = nil end
	self.item_numbers[list_key] = numbers_by_level
	return { list_key = list_key, list_nesting_level = list_level, is_ordered_list = is_ordered_list, list_item_number = is_ordered_list and item_number or 1 }
end

-- min_table_depth: 1 at the end of a cell, as some programs don't mark its paragraphs.
function RtfParser:finish_paragraph(min_table_depth)
	--: is(min_table_depth, Number)
	--: returns()
	self:flush_pending_bytes()
	local flow, format = self.text_flow, self.group.paragraph_format
	local paragraph = flow.open_paragraph
	self:switch_character_format(paragraph, DEFAULT_CHARACTER_FORMAT)
	flow.open_paragraph = create_open_paragraph()
	local text, marks, is_fixed_width_default = table.concat(paragraph.paragraph_text_parts), paragraph.paragraph_marks, self:is_default_font_fixed_width()
	local table_depth = math.min(MAX_TABLE_DEPTH, math.max(min_table_depth, format.is_in_table and format.table_depth or 0))
	local style = self.styles[format.style_number]
	local style_name = style and style.paragraph_style_name or ""
	local is_empty = not text:find("[^ \t\n]") and not self:has_mark_without_text(marks)
	if is_empty and #paragraph.following_blocks == 0 and not paragraph.is_horizontal_rule and not format.has_bottom_border and not (CODE_STYLE_NAMES[style_name] or text ~= "") and #flow.open_rtf_tables <= table_depth and min_table_depth == 0 then
		-- An empty line within code belongs to it.
		local open_table = flow.open_rtf_tables[#flow.open_rtf_tables]
		local block_list = open_table and open_table.cell_block_list or flow.flow_block_list
		local open_code = block_list.open_code_paragraphs
		local empty_line = { discriminator = "paragraph", text = "", marks = {} } --: is(empty_line, documents.ParagraphBlock)
		if #open_code > 0 and self:get_text_styles(self.group.character_format).code then open_code[#open_code + 1] = empty_line end
		return
	end
	local block_list = self:get_block_list(flow, table_depth)
	self:count_parts(1)
	if paragraph.is_horizontal_rule or is_empty and format.has_bottom_border then add_block(block_list, { discriminator = "thematic break" }, is_fixed_width_default) end
	if not is_empty then
		local heading_level = format.outline_level or style and style.style_outline_level
		if heading_level and heading_level > 8 then heading_level = nil end
		local named_heading_level = tonumber(style_name:match("^heading (%d)$") or "")
		if not heading_level then heading_level = named_heading_level and named_heading_level - 1 or style_name == "title" and 0 or nil end
		local open_table = flow.open_rtf_tables[table_depth]
		if open_table then open_table.open_cell_alignment = open_table.open_cell_alignment or format.text_alignment
		elseif format.text_alignment and format.text_alignment ~= "left" then self.session.report_unread_content("the alignment of a paragraph", "alignments of paragraphs", "paragraphs are only shown with the usual alignment") end
		local is_code_style, is_fixed_width = CODE_STYLE_NAMES[style_name] == true, paragraph.fixed_width_byte_count == #text and #text > 0 and #text <= MAX_CODE_LINE_BYTES
		local other_marks = {} --: is(other_marks, List(Mark))
		for _, mark in ipairs(marks) do if mark.discriminator ~= "code" then other_marks[#other_marks + 1] = mark else end end
		local list_position = not heading_level and self:find_list_position(paragraph, format, style) or nil
		local is_code_line = not heading_level and not list_position and (is_code_style or is_fixed_width)
		local paragraph_block = { discriminator = "paragraph", text = text, marks = (is_code_line or is_fixed_width_default) and other_marks or marks } --: is(paragraph_block, documents.ParagraphBlock)
		local block = paragraph_block --: is(block, documents.TextBlock)
		if heading_level then
			local number_text = (paragraph.list_marker_text or ""):gsub("%s+$", "")
			local number_prefix = number_text:find("%w") and number_text .. " " or ""
			local heading_marks = {} --: is(heading_marks, List(Mark))
			for _, mark in ipairs(marks) do
				mark.start_byte, mark.end_byte = mark.start_byte + #number_prefix, mark.end_byte + #number_prefix
				-- Headings are bold anyway.
				if not (mark.discriminator == "style" and mark.text_style == "strong") then heading_marks[#heading_marks + 1] = mark end
			end
			block = { discriminator = "heading", text = number_prefix .. text, marks = heading_marks, level = heading_level + 1, name = nil }
		end
		for _, bookmark_name in ipairs(self.pending_bookmark_names) do self.block_by_bookmark_name[bookmark_name] = self.block_by_bookmark_name[bookmark_name] or block end
		self.pending_bookmark_names = {}
		if list_position then add_list_paragraph(block_list, block, list_position, is_fixed_width_default)
		elseif is_code_line then
			if is_code_style ~= block_list.is_certain_code then finish_open_code(block_list, is_fixed_width_default) end
			if #block_list.open_code_paragraphs == 0 then block_list.open_lists, block_list.open_quote, block_list.is_certain_code = {}, nil, is_code_style end
			block_list.open_code_paragraphs[#block_list.open_code_paragraphs + 1] = paragraph_block
		elseif QUOTE_STYLE_NAMES[style_name] then
			local open_quote = block_list.open_quote
			if open_quote and #block_list.open_code_paragraphs == 0 then open_quote.blocks[#open_quote.blocks + 1] = block
			else
				local quote_block = { discriminator = "quote", blocks = { block } } --: is(quote_block, documents.QuoteBlock)
				add_block(block_list, quote_block, is_fixed_width_default)
				block_list.open_quote = quote_block
			end
		else add_block(block_list, block, is_fixed_width_default) end
	end
	for _, following_block in ipairs(paragraph.following_blocks) do add_block(block_list, following_block, is_fixed_width_default) end
end

-- Whether there is a mark that stands for something itself, such as an image.
function RtfParser:has_mark_without_text(marks)
	--: is(marks, List(Mark))
	--: returns(Boolean)
	for _, mark in ipairs(marks) do if mark.discriminator ~= "style" and mark.discriminator ~= "code" and mark.discriminator ~= "link" then return true end end
	return false
end

function RtfParser:finish_cell(table_depth)
	--: is(table_depth, Number)
	--: returns()
	if self.skipped_character_count > 0 then self.skipped_character_count = 0 end
	local flow = self.text_flow
	self:finish_paragraph(table_depth)
	local block_list = self:get_block_list(flow, table_depth)
	local open_table = flow.open_rtf_tables[table_depth]
	if not open_table then return end
	finish_open_code(block_list, self:is_default_font_fixed_width())
	local cell_content = { cell_blocks = block_list.listed_blocks, cell_alignment = open_table.open_cell_alignment } --: is(cell_content, rtf_tables.RtfCellContent)
	open_table.row_cell_contents[#open_table.row_cell_contents + 1] = cell_content
	open_table.cell_block_list, open_table.open_cell_alignment = create_block_list(), nil
	self:count_parts(1)
end

function RtfParser:finish_row(table_depth)
	--: is(table_depth, Number)
	--: returns()
	self:flush_pending_bytes()
	local flow = self.text_flow
	if #flow.open_rtf_tables < table_depth then return end
	self:get_block_list(flow, table_depth)
	local open_table = flow.open_rtf_tables[table_depth]
	if not open_table or #open_table.row_cell_contents == 0 then return end
	local table_row = { row_definition = self.row_definition, cell_contents = open_table.row_cell_contents } --: is(table_row, rtf_tables.RtfTableRow)
	open_table.table_rows[#open_table.table_rows + 1] = table_row
	open_table.row_cell_contents = {}
end

-- Returns the blocks of the text flow, which ends here.
function RtfParser:finish_text_flow()
	--: returns(List(Block))
	local flow = self.text_flow
	self:finish_paragraph(0)
	local block_list = self:get_block_list(flow, 0)
	finish_open_code(block_list, self:is_default_font_fixed_width())
	return block_list.listed_blocks
end

-- Groups ----------------------------------------------------------------------------------------------------------------------

-- Returns the position of the next character of this pattern, or an earlier one after which the search has to go on, as the event loop mustn't
-- be blocked. Groups are often short, so it begins with a few bytes.
local function find_next_character(content, character_pattern, first_position)
	--: is(content, String); is(character_pattern, String); is(first_position, Number)
	--: returns(Number)
	local position, chunk_byte_count = first_position, 128
	while chunk_byte_count <= MAX_SEARCHED_CHUNK_BYTES do
		local chunk = content:sub(position, position + chunk_byte_count - 1)
		local found_position = chunk:find(character_pattern)
		if found_position then return position + found_position - 1 end
		position, chunk_byte_count = position + #chunk, chunk_byte_count * 2
	end
	return position
end

-- Goes to the end of the current group, without reading what's in it.
function RtfParser:skip_group()
	--: returns()
	local content, position, depth = self.rtf_content, self.position, 1
	while depth > 0 and position <= #content do
		self.session.pause_if_slice_is_over()
		position = find_next_character(content, "[{}\\]", position)
		local character = content:sub(position, position)
		if character == "{" then depth, position = depth + 1, position + 1
		elseif character == "}" then
			depth = depth - 1
			-- The last brace is read as the end of the group.
			if depth > 0 then position = position + 1 end
		elseif character == "\\" then
			local binary_byte_count, binary_position = content:match("^\\bin(%d+) ?()", position)
			position = math.min(binary_byte_count and type(binary_position) == "number" and binary_position + (tonumber(binary_byte_count) or 0) or position + 2, #content + 1)
		end
	end
	self.position = position
end

function RtfParser:begin_group()
	--: returns()
	self:flush_pending_bytes()
	self.skipped_character_count = 0
	local outer_group = self.group
	if #self.outer_groups >= MAX_GROUP_DEPTH then
		self.unsaved_group_depth = self.unsaved_group_depth + 1
		self.session.report_unread_content("the formatting of a text", "formattings of texts", "its groups are nested too deeply")
		return
	end
	self.outer_groups[#self.outer_groups + 1] = outer_group
	local group = { character_format = outer_group.character_format, paragraph_format = outer_group.paragraph_format, fallback_character_count = outer_group.fallback_character_count, text_collector = outer_group.text_collector, on_group_end = nil, group_field = outer_group.group_field, group_shape = outer_group.group_shape,
		shape_properties = outer_group.shape_properties, open_rtf_image = nil, is_font_table = outer_group.is_font_table, is_color_table = outer_group.is_color_table, is_style_sheet = false, is_formula = outer_group.is_formula, skips_next_group = false, is_ignorable_destination = false } --: is(group, RtfGroup)
	self.group = group
	if outer_group.skips_next_group then
		outer_group.skips_next_group = false
		return self:skip_group()
	end
	if outer_group.is_style_sheet then self:begin_style_definition() end
end

function RtfParser:end_group()
	--: returns()
	self:flush_pending_bytes()
	self.skipped_character_count = 0
	if self.unsaved_group_depth > 0 then
		self.unsaved_group_depth = self.unsaved_group_depth - 1
		return
	end
	local outer_group, on_group_end = self.outer_groups[#self.outer_groups], self.group.on_group_end
	-- While this is called, the group is still the current one.
	if on_group_end then on_group_end() end
	if not outer_group then
		self.is_stopped = true
		return
	end
	self.outer_groups[#self.outer_groups], self.group = nil, outer_group
end

-- Calls handle_text with the whole text of the group at its end.
function RtfParser:collect_group_text(handle_text)
	--: is(handle_text, Function({ String }, {}))
	--: returns()
	local text_parts = {} --: is(text_parts, List(String))
	self.group.text_collector = text_parts
	self.group.on_group_end = function() handle_text(table.concat(text_parts)) end
end

-- Reads the group as a text of its own, such as that of a footnote.
function RtfParser:begin_text_flow(handle_blocks)
	--: is(handle_blocks, Function({ List(Block) }, {}))
	--: returns()
	local outer_flow, group = self.text_flow, self.group
	if outer_flow.flow_depth >= MAX_TEXT_FLOW_DEPTH then
		self.session.report_unread_content("a footnote or text box", "footnotes or text boxes", "they are nested too deeply")
		return self:skip_group()
	end
	local outer_row_definition = self.row_definition
	self.text_flow = create_text_flow(outer_flow.flow_depth + 1)
	group.character_format, group.paragraph_format, group.text_collector, group.group_field, group.group_shape = DEFAULT_CHARACTER_FORMAT, DEFAULT_PARAGRAPH_FORMAT, nil, nil, nil
	group.on_group_end = function()
		local blocks = self:finish_text_flow()
		self.text_flow, self.row_definition = outer_flow, outer_row_definition
		handle_blocks(blocks)
	end
end

function RtfParser:begin_style_definition()
	--: returns()
	local group, name_parts = self.group, {} --: is(name_parts, List(String))
	group.text_collector, group.character_format, group.paragraph_format = name_parts, DEFAULT_CHARACTER_FORMAT, copy_paragraph_format(DEFAULT_PARAGRAPH_FORMAT)
	group.on_group_end = function()
		local format = group.paragraph_format
		local style_name = (table.concat(name_parts):match("^%s*([^;]*)") or ""):lower()
		-- Word writes alternative names after a comma.
		self.styles[format.style_number] = self.styles[format.style_number] or { paragraph_style_name = style_name:match("^([^,]*)") or style_name, style_outline_level = format.outline_level, style_list_override_number = format.list_override_number }
	end
end

-- Adds a mark that stands for something itself. shown_text: Is in the text of the paragraph.
function RtfParser:add_mark_with_text(shown_text, create_mark)
	--: is(shown_text, String); is(create_mark, Function({ Number, Number }, { Mark }))
	--: returns()
	self:flush_pending_bytes()
	local paragraph, format, field, shape = self.text_flow.open_paragraph, self.group.character_format, self.group.group_field, self.group.group_shape
	self:switch_character_format(paragraph, format)
	local start_byte = paragraph.paragraph_byte_count
	paragraph.paragraph_text_parts[#paragraph.paragraph_text_parts + 1], paragraph.paragraph_byte_count = shown_text, start_byte + #shown_text
	paragraph.paragraph_marks[#paragraph.paragraph_marks + 1] = create_mark(start_byte, start_byte + #shown_text)
	if field then field.has_field_result = true end
	if shape then shape.has_shape_content = true end
	self:count_parts(1)
end

function RtfParser:add_unread_object(shown_text, plural_description, reason)
	--: is(shown_text, String); is(plural_description, String); is(reason, String)
	--: returns()
	self.session.report_unread_content("a " .. shown_text, plural_description, reason)
	self:add_mark_with_text("[" .. shown_text .. "]", function(start_byte, end_byte) return { discriminator = "unknown", start_byte = start_byte, end_byte = end_byte, description = reason } end)
end

-- Images ----------------------------------------------------------------------------------------------------------------------

local function css_length_from_twips(twips, scale_percent)
	--: is(twips, Optional(Number)); is(scale_percent, Number)
	--: returns(Optional(String))
	if not twips or twips <= 0 or scale_percent <= 0 then return nil end
	return ("%d"):format(math.max(1, math.min(100000, math.floor(twips * scale_percent / 100 / TWIPS_PER_CSS_PIXEL + 0.5))))
end

function RtfParser:finish_image(image, shape_properties)
	--: is(image, RtfOpenImage); is(shape_properties, Map(String, String))
	--: returns()
	if self.group.character_format.has_hidden_text then return self.session.report_unread_content("a hidden image", "hidden images", "Word doesn't show it either") end
	if shape_properties.fHorizRule == "1" then self.text_flow.open_paragraph.is_horizontal_rule = true return end
	if #image.image_data_ranges == 0 then return self:add_unread_object("image", "images", "the file doesn't contain it") end
	local image_data = { rtf_image_kind = image.rtf_image_kind, image_data_ranges = image.image_data_ranges } --: is(image_data, rtf_images.RtfImage)
	self.image_count = self.image_count + 1
	local destination = ("image%d.%s"):format(self.image_count, image.rtf_image_kind == "pngblip" and "png" or image.rtf_image_kind == "jpegblip" and "jpg" or "bmp")
	if not rtf_images.is_image_kind_supported(image.rtf_image_kind) then
		local bitmap_file = rtf_images.decode_image_file(self.rtf_content, image_data, self.session.pause_if_slice_is_over)
		if not bitmap_file then return self:add_unread_object("drawing", "drawings", "metafiles and Macintosh pictures aren't supported") end
		self.bitmap_files[destination] = bitmap_file
	end
	self.images[destination] = image_data
	self:add_mark_with_text(shape_properties.wzDescription or "", function(start_byte, end_byte)
		return { discriminator = "image", start_byte = start_byte, end_byte = end_byte, destination = destination, title = nil, html_width = css_length_from_twips(image.width_twips, image.horizontal_scale), html_height = css_length_from_twips(image.height_twips, image.vertical_scale) }
	end)
end

-- The data of an image isn't read until the image is shown.
function RtfParser:skip_image_data(image, first_position)
	--: is(image, RtfOpenImage); is(first_position, Number)
	--: returns()
	local content, position = self.rtf_content, first_position
	while position <= #content do
		self.session.pause_if_slice_is_over()
		position = find_next_character(content, "[{}\\]", position)
		if content:find("^[{}\\]", position) then break end
	end
	if content:sub(first_position, math.min(position - 1, first_position + 200)):find("%x") then image.image_data_ranges[#image.image_data_ranges + 1] = { first_image_byte = first_position - 1, image_end_byte = position - 1, is_hexadecimal = true } end
	self.position = position
end

-- Fields ----------------------------------------------------------------------------------------------------------------------

-- Returns the words of a field instruction. In it, "\\" stands for a backslash.
local function split_field_instruction(instruction)
	--: is(instruction, String)
	--: returns(List(String))
	local words, position = {}, 1 --: is(words, List(String))
	while true do
		local word_position = instruction:find("%S", position)
		if not word_position then return words end
		if instruction:sub(word_position, word_position) == '"' then
			local quoted_text, end_position = instruction:match('^"([^"]*)"?()', word_position)
			words[#words + 1], position = (quoted_text or ""):gsub("\\\\", "\\"), type(end_position) == "number" and end_position or #instruction + 1
		else
			local word = instruction:match("^[^%s\"]+", word_position) or ""
			words[#words + 1], position = word, word_position + math.max(1, #word)
		end
	end
end

function RtfParser:finish_field_instruction(field, instruction)
	--: is(field, RtfField); is(instruction, String)
	--: returns()
	local words = split_field_instruction(instruction)
	local field_name = (words[1] or ""):upper()
	if field_name == "HYPERLINK" then
		local address, bookmark_name, title, i = "", nil, nil, 2 --: is(address, String); is(bookmark_name, Optional(String)); is(title, Optional(String))
		while i <= #words do
			local word = words[i] or ""
			if word == "\\l" then bookmark_name, i = words[i + 1], i + 2
			elseif word == "\\o" then title, i = words[i + 1], i + 2
			elseif word == "\\t" then i = i + 2
			elseif word:find("^\\%a$") then i = i + 1
			else address, i = address == "" and word or address, i + 1 end
		end
		if address ~= "" or bookmark_name then field.field_hyperlink = { hyperlink_destination = address .. (bookmark_name and "#" .. bookmark_name or ""), hyperlink_title = title, linked_bookmark_name = address == "" and bookmark_name or nil } end
	elseif field_name == "SYMBOL" then
		local code, font_name = tonumber(words[2] or ""), ""
		for i, word in ipairs(words) do if word == "\\f" then font_name = (words[i + 1] or ""):lower() end end
		if code and code >= 32 and code <= 255 then
			local symbol_byte = string.char(code)
			field.instruction_parts = { "SYMBOL", font_name == "symbol" and character_sets.decode_rtf_bytes(symbol_byte, character_sets.SYMBOL_CODE_PAGE) or font_name:find("^wingdings") and WINGDINGS_CHARACTERS[symbol_byte] or character_sets.decode_rtf_bytes(symbol_byte, 1252) }
			return
		end
	end
	field.instruction_parts = { field_name }
end

function RtfParser:finish_field(field)
	--: is(field, RtfField)
	--: returns()
	if field.has_field_result then return end
	local field_name, symbol = field.instruction_parts[1] or "", field.instruction_parts[2]
	if field_name == "SYMBOL" and symbol then return self:add_text(symbol) end
	if field_name == "FORMCHECKBOX" then return self:add_text(field.field_checkbox_state and "☑" or "☐") end
	-- These have no result that Word shows.
	if field_name == "" or field_name == "XE" or field_name == "TC" or field_name == "RD" or field_name == "TA" or field_name == "SET" or field_name == "ASK" or field_name == "PRIVATE" or field_name == "FORMTEXT" or field_name == "HYPERLINK" then return end
	self:add_unread_object("field", "fields", "the file doesn't contain its result")
end

-- Control words ------------------------------------------------------------------------------------------------------------------------

local CONTROL_WORD_HANDLERS = {} --: is(CONTROL_WORD_HANDLERS, Map(String, RtfControlWordHandler))
-- Destinations whose content is for programs, or is repeated elsewhere in the file.
local SKIPPED_DESTINATIONS = {} --: is(SKIPPED_DESTINATIONS, Set(String))
for destination in ("nonshppict objdata objalias objsect datafield generator filetbl shprslt leveltext levelnumbers listname pntxta pntxtb operator company category keywords comment doccomm creatim revtim printim buptim manager hlinkbase subject nonesttables " ..
	"ftnsep ftnsepc ftncn aftnsep aftnsepc aftncn mmathPict mmathPr xe tc txe rxe pgptbl themedata colorschememapping datastore latentstyles rsidtbl xmlnstbl wgrffmtfilter passwordhash blipuid falt panose fname fontemb fontfile template userprops docvar background " ..
	"atntime atndate atnicn atnref atnparent keycode listpicture picbullets ffname ffdeftext ffformat ffhelptext ffstattext ffentrymcr ffexitmcr ffl"):gmatch("%S+") do SKIPPED_DESTINATIONS[destination] = true end

-- Registers a control word for the formatting of characters. set_property: Gets whether it's switched on, and the parameter.
local function add_character_control_words(names, set_property)
	--: is(names, String); is(set_property, Function({ RtfCharacterFormat, Boolean, Optional(Number) }, {}))
	--: returns()
	for name in names:gmatch("%S+") do
		CONTROL_WORD_HANDLERS[name] = function(parser, parameter)
			local format = copy_character_format(parser.group.character_format)
			set_property(format, parameter ~= 0, parameter)
			parser.group.character_format = format
		end
	end
end
add_character_control_words("b", function(format, is_on) format.has_bold_text = is_on end)
add_character_control_words("i", function(format, is_on) format.has_italic_text = is_on end)
add_character_control_words("ul uld uldash uldashd uldashdd uldb ulhwave ulldash ulth ulthd ulthdash ulthdashd ulthdashdd ulthldash ululdbwave ulw ulwave", function(format, is_on) format.is_underlined = is_on end)
add_character_control_words("ulnone", function(format) format.is_underlined = false end)
add_character_control_words("strike striked", function(format, is_on) format.has_struck_text = is_on end)
add_character_control_words("super", function(format, is_on) format.is_superscript, format.is_subscript = is_on, false end)
add_character_control_words("sub", function(format, is_on) format.is_superscript, format.is_subscript = false, is_on end)
add_character_control_words("nosupersub", function(format) format.is_superscript, format.is_subscript = false, false end)
add_character_control_words("up", function(format, _, parameter) format.is_superscript, format.is_subscript = (parameter or 6) > 0, false end)
add_character_control_words("dn", function(format, _, parameter) format.is_superscript, format.is_subscript = false, (parameter or 6) > 0 end)
add_character_control_words("v", function(format, is_on) format.has_hidden_text = is_on end)
add_character_control_words("revised", function(format, is_on) format.is_suggested_insertion = is_on end)
add_character_control_words("revauth", function(format, _, parameter) format.insertion_author_number = parameter or 0 end)
add_character_control_words("revdttm", function(format, _, parameter) format.insertion_date = parameter or 0 end)
add_character_control_words("deleted", function(format, is_on) format.is_suggested_deletion = is_on end)
add_character_control_words("revauthdel", function(format, _, parameter) format.deletion_author_number = parameter or 0 end)
add_character_control_words("revdttmdel", function(format, _, parameter) format.deletion_date = parameter or 0 end)
CONTROL_WORD_HANDLERS.plain = function(parser)
	local hyperlink = parser.group.character_format.hyperlink
	local format = hyperlink and copy_character_format(DEFAULT_CHARACTER_FORMAT) or DEFAULT_CHARACTER_FORMAT
	if hyperlink then format.hyperlink = hyperlink end
	parser.group.character_format = format
end
local function set_highlight(parser, parameter)
	local format = copy_character_format(parser.group.character_format)
	-- White is the color of the paper. Texts from web pages often have it.
	format.is_highlighted = (parameter or 0) > 0 and (parser.color_luminances[(parameter or 0) + 1] or 0) < 250
	parser.group.character_format = format
end
--: is(set_highlight, RtfControlWordHandler)
CONTROL_WORD_HANDLERS.highlight, CONTROL_WORD_HANDLERS.cb, CONTROL_WORD_HANDLERS.chcbpat = set_highlight, set_highlight, set_highlight
local function report_appearance(parser)
	if not parser.group.text_collector then parser.session.report_unread_content("the font, size or color of a text", "fonts, sizes or colors of texts", "documents are shown in the style of the app") end
end
--: is(report_appearance, RtfControlWordHandler)
CONTROL_WORD_HANDLERS.fs = report_appearance
CONTROL_WORD_HANDLERS.cf = function(parser, parameter) if (parameter or 0) > 0 then report_appearance(parser) end end
CONTROL_WORD_HANDLERS.f = function(parser, parameter)
	local font_number = parameter or 0
	if parser.group.is_font_table then
		parser.defined_font_number = font_number
		local font = { font_name = "", font_code_page = nil, is_fixed_width = false, has_symbols = false } --: is(font, RtfFont)
		parser.fonts[font_number] = font
		return
	end
	if font_number ~= parser.default_font_number then report_appearance(parser) end
	local format = copy_character_format(parser.group.character_format)
	format.font_number = font_number
	parser.group.character_format = format
end

-- Paragraphs.
local function add_paragraph_control_word(name, set_property)
	--: is(name, String); is(set_property, Function({ RtfParagraphFormat, Number }, {}))
	--: returns()
	CONTROL_WORD_HANDLERS[name] = function(parser, parameter)
		local format = copy_paragraph_format(parser.group.paragraph_format)
		set_property(format, parameter or 0)
		parser.group.paragraph_format = format
	end
end
add_paragraph_control_word("s", function(format, parameter) format.style_number = parameter end)
add_paragraph_control_word("outlinelevel", function(format, parameter) format.outline_level = math.max(0, parameter) end)
add_paragraph_control_word("intbl", function(format) format.is_in_table = true end)
add_paragraph_control_word("itap", function(format, parameter) format.is_in_table, format.table_depth = parameter > 0, math.max(1, parameter) end)
add_paragraph_control_word("ilvl", function(format, parameter) format.list_level = parameter end)
add_paragraph_control_word("ql", function(format) format.text_alignment = "left" end)
add_paragraph_control_word("qc", function(format) format.text_alignment = "center" end)
add_paragraph_control_word("qr", function(format) format.text_alignment = "right" end)
add_paragraph_control_word("qj", function(format) format.text_alignment = nil end)
add_paragraph_control_word("brdrb", function(format) format.has_bottom_border = true end)
CONTROL_WORD_HANDLERS.pard = function(parser)
	parser.group.paragraph_format = DEFAULT_PARAGRAPH_FORMAT
end
CONTROL_WORD_HANDLERS.par = function(parser)
	parser.skipped_character_count = 0
	if not parser.group.text_collector then parser:finish_paragraph(0) end
end
CONTROL_WORD_HANDLERS.sect = CONTROL_WORD_HANDLERS.par
CONTROL_WORD_HANDLERS.cell = function(parser) if not parser.group.text_collector then parser:finish_cell(1) end end
CONTROL_WORD_HANDLERS.nestcell = function(parser) if not parser.group.text_collector then parser:finish_cell(math.max(2, math.min(MAX_TABLE_DEPTH, parser.group.paragraph_format.table_depth))) end end
CONTROL_WORD_HANDLERS.row = function(parser) if not parser.group.text_collector then parser:finish_row(1) end end
CONTROL_WORD_HANDLERS.nestrow = function(parser) parser:finish_row(math.max(2, #parser.text_flow.open_rtf_tables)) end

-- Tables.
CONTROL_WORD_HANDLERS.trowd = function(parser) parser.row_definition, parser.cell_definition = rtf_tables.create_row_definition(), nil end
CONTROL_WORD_HANDLERS.trhdr = function(parser) parser.row_definition.is_header_row = true end
local function get_cell_definition(parser)
	--: is(parser, RtfParser)
	--: returns(rtf_tables.RtfCellDefinition)
	local known_definition = parser.cell_definition
	if known_definition then return known_definition end
	local cell_definition = { right_edge_twips = nil, is_merged_with_previous_cell = false, is_merged_with_cell_above = false } --: is(cell_definition, rtf_tables.RtfCellDefinition)
	parser.cell_definition = cell_definition
	return cell_definition
end
CONTROL_WORD_HANDLERS.clmrg = function(parser) get_cell_definition(parser).is_merged_with_previous_cell = true end
CONTROL_WORD_HANDLERS.clvmrg = function(parser) get_cell_definition(parser).is_merged_with_cell_above = true end
CONTROL_WORD_HANDLERS.cellx = function(parser, parameter)
	local cell_definition, cell_definitions = get_cell_definition(parser), parser.row_definition.cell_definitions
	cell_definition.right_edge_twips, parser.cell_definition = parameter or 0, nil
	cell_definitions[#cell_definitions + 1] = cell_definition
end
CONTROL_WORD_HANDLERS.nesttableprops = function(parser)
	local outer_row_definition = parser.row_definition
	parser.group.on_group_end = function() parser.row_definition = outer_row_definition end
end

-- Characters.
for name, character in pairs({ tab = "\t", line = "\n", lbr = "\n", emdash = "—", endash = "–", emspace = "\u{2003}", enspace = "\u{2002}", qmspace = "\u{2005}", bullet = "•", lquote = "‘", rquote = "’", ldblquote = "“", rdblquote = "”",
	zwj = "\u{200D}", zwnj = "\u{200C}", zwbo = "\u{200B}", zwnbo = "\u{2060}", ltrmark = "\u{200E}", rtlmark = "\u{200F}" }) do
	CONTROL_WORD_HANDLERS[name] = function(parser) parser:add_character(character) end
end
CONTROL_WORD_HANDLERS.u = function(parser, parameter) parser:add_utf16_code_unit(parameter or 0) end
CONTROL_WORD_HANDLERS.uc = function(parser, parameter) parser.group.fallback_character_count = math.max(0, parameter or 1) end

-- The header of the file.
CONTROL_WORD_HANDLERS.ansicpg = function(parser, parameter) if (parameter or 0) > 0 then parser.default_code_page = parameter or 1252 end end
CONTROL_WORD_HANDLERS.mac = function(parser) parser.default_code_page = 10000 end
CONTROL_WORD_HANDLERS.pc = function(parser) parser.default_code_page = 437 end
CONTROL_WORD_HANDLERS.pca = function(parser) parser.default_code_page = 850 end
CONTROL_WORD_HANDLERS.deff = function(parser, parameter) parser.default_font_number = parameter or 0 end
CONTROL_WORD_HANDLERS.fonttbl = function(parser) parser.group.is_font_table = true end
local function change_defined_font(parser, change)
	--: is(parser, RtfParser); is(change, Function({ RtfFont }, {}))
	--: returns()
	local font = parser.group.is_font_table and parser.fonts[parser.defined_font_number or -1]
	if font then change(font) end
end
CONTROL_WORD_HANDLERS.fcharset = function(parser, parameter)
	change_defined_font(parser, function(font) font.font_code_page, font.has_symbols = character_sets.find_code_page_by_font_charset(parameter or 1), parameter == 2 end)
end
CONTROL_WORD_HANDLERS.cpg = function(parser, parameter) change_defined_font(parser, function(font) font.font_code_page = parameter end) end
CONTROL_WORD_HANDLERS.colortbl = function(parser) parser.group.is_color_table = true end
for component_index, name in ipairs({ "red", "green", "blue" }) do CONTROL_WORD_HANDLERS[name] = function(parser, parameter) parser.color_components[component_index] = parameter or 0 end end
CONTROL_WORD_HANDLERS.stylesheet = function(parser) parser.group.is_style_sheet = true end
CONTROL_WORD_HANDLERS.info = function(parser)
	local ignored_text_parts = {} --: is(ignored_text_parts, List(String))
	parser.group.text_collector = ignored_text_parts
end
CONTROL_WORD_HANDLERS.title = function(parser) parser:collect_group_text(function(title) if title:find("%S") then parser.document_title = title end end) end
CONTROL_WORD_HANDLERS.author = function(parser) parser:collect_group_text(function(author_name) if author_name:find("%S") then parser.author_names[1] = author_name end end) end
CONTROL_WORD_HANDLERS.revtbl = function(parser)
	parser:collect_group_text(function(author_names) for author_name in author_names:gmatch("([^;]*);") do parser.revision_author_names[#parser.revision_author_names + 1] = author_name end end)
end

-- Lists.
CONTROL_WORD_HANDLERS.list = function(parser)
	local list_definition = { list_levels = {} } --: is(list_definition, RtfListDefinition)
	parser.defined_list = list_definition
end
CONTROL_WORD_HANDLERS.listlevel = function(parser)
	local list_definition = parser.defined_list
	local list_level = { number_format = 0, first_number = 1 } --: is(list_level, RtfListLevel)
	if list_definition then list_definition.list_levels[#list_definition.list_levels + 1] = list_level end
end
local function set_number_format(parser, parameter)
	local list_definition = parser.defined_list
	local list_level = list_definition and list_definition.list_levels[#list_definition.list_levels]
	if list_level then list_level.number_format = parameter or 0 end
end
--: is(set_number_format, RtfControlWordHandler)
CONTROL_WORD_HANDLERS.levelnfc, CONTROL_WORD_HANDLERS.levelnfcn = set_number_format, set_number_format
CONTROL_WORD_HANDLERS.levelstartat = function(parser, parameter)
	local list_override, list_definition = parser.defined_list_override, parser.defined_list
	local list_level = list_definition and list_definition.list_levels[#list_definition.list_levels]
	if list_override then list_override.first_number_by_level[list_override.override_level_count - 1] = parameter or 1 elseif list_level then list_level.first_number = parameter or 1 end
end
CONTROL_WORD_HANDLERS.listid = function(parser, parameter)
	local list_override, list_definition = parser.defined_list_override, parser.defined_list
	if list_override then list_override.overridden_list_id = parameter or 0 elseif list_definition then parser.list_definitions[parameter or 0] = list_definition end
end
CONTROL_WORD_HANDLERS.listoverride = function(parser)
	local list_override = { overridden_list_id = 0, first_number_by_level = {}, override_level_count = 0 } --: is(list_override, RtfListOverride)
	parser.defined_list, parser.defined_list_override = nil, list_override
end
CONTROL_WORD_HANDLERS.lfolevel = function(parser)
	local list_override = parser.defined_list_override
	if list_override then list_override.override_level_count = list_override.override_level_count + 1 end
end
CONTROL_WORD_HANDLERS.ls = function(parser, parameter)
	local list_override = parser.defined_list_override
	if list_override then
		parser.list_overrides[parameter or 0], parser.defined_list_override = list_override, nil
		return
	end
	local format = copy_paragraph_format(parser.group.paragraph_format)
	format.list_override_number = parameter or 0
	parser.group.paragraph_format = format
end
local function collect_list_marker(parser)
	parser:collect_group_text(function(marker_text) parser.text_flow.open_paragraph.list_marker_text = marker_text end)
end
--: is(collect_list_marker, RtfControlWordHandler)
CONTROL_WORD_HANDLERS.listtext, CONTROL_WORD_HANDLERS.pntext = collect_list_marker, collect_list_marker
CONTROL_WORD_HANDLERS.pn = function(parser)
	local group, ignored_text_parts = parser.group, {} --: is(ignored_text_parts, List(String))
	local outer_group = parser.outer_groups[#parser.outer_groups]
	group.text_collector = ignored_text_parts
	group.paragraph_format = copy_paragraph_format(group.paragraph_format)
	group.paragraph_format.word_6_list = nil
	group.on_group_end = function()
		if not outer_group then return end
		outer_group.paragraph_format = copy_paragraph_format(outer_group.paragraph_format)
		outer_group.paragraph_format.word_6_list = group.paragraph_format.word_6_list
	end
end
local function set_word_6_list(parser, is_ordered_list)
	--: is(parser, RtfParser); is(is_ordered_list, Boolean)
	--: returns()
	parser.group.paragraph_format = copy_paragraph_format(parser.group.paragraph_format)
	local word_6_list = { is_word_6_list_ordered = is_ordered_list, first_word_6_list_number = 1 } --: is(word_6_list, RtfWord6List)
	parser.group.paragraph_format.word_6_list = word_6_list
end
CONTROL_WORD_HANDLERS.pnlvlblt = function(parser) set_word_6_list(parser, false) end
CONTROL_WORD_HANDLERS.pnlvlbody = function(parser) set_word_6_list(parser, true) end
CONTROL_WORD_HANDLERS.pnlvl = CONTROL_WORD_HANDLERS.pnlvlbody
CONTROL_WORD_HANDLERS.pnstart = function(parser, parameter)
	local word_6_list = parser.group.paragraph_format.word_6_list
	if word_6_list then word_6_list.first_word_6_list_number = parameter or 1 end
end

-- Fields, links and bookmarks.
CONTROL_WORD_HANDLERS.field = function(parser)
	local field = { instruction_parts = {}, field_hyperlink = nil, has_field_result = false, field_checkbox_state = nil } --: is(field, RtfField)
	local outer_field = parser.group.group_field
	parser.group.group_field = field
	parser.group.on_group_end = function()
		if parser.group.text_collector then return end
		parser.group.group_field = outer_field
		parser:finish_field(field)
		if field.has_field_result and outer_field then outer_field.has_field_result = true end
	end
end
CONTROL_WORD_HANDLERS.fldinst = function(parser)
	local field = parser.group.group_field
	if field then parser:collect_group_text(function(instruction) parser:finish_field_instruction(field, instruction) end) end
end
CONTROL_WORD_HANDLERS.fldrslt = function(parser)
	local field = parser.group.group_field
	local hyperlink = field and field.field_hyperlink
	if not hyperlink then return end
	local format = copy_character_format(parser.group.character_format)
	format.hyperlink = hyperlink
	parser.group.character_format = format
end
local function set_checkbox_state(parser, parameter)
	local field = parser.group.group_field
	if field and (parameter == 0 or parameter == 1) then field.field_checkbox_state = parameter == 1 end
end
--: is(set_checkbox_state, RtfControlWordHandler)
CONTROL_WORD_HANDLERS.ffres, CONTROL_WORD_HANDLERS.ffdefres = set_checkbox_state, function(parser, parameter)
	local field = parser.group.group_field
	if field and field.field_checkbox_state == nil then set_checkbox_state(parser, parameter) end
end
CONTROL_WORD_HANDLERS.formfield = function(parser)
	local ignored_text_parts = {} --: is(ignored_text_parts, List(String))
	parser.group.text_collector = ignored_text_parts
end
CONTROL_WORD_HANDLERS.bkmkstart = function(parser) parser:collect_group_text(function(bookmark_name) parser.pending_bookmark_names[#parser.pending_bookmark_names + 1] = bookmark_name end) end
CONTROL_WORD_HANDLERS.bkmkend = function(parser) parser:collect_group_text(function() end) end

-- Footnotes and comments.
CONTROL_WORD_HANDLERS.footnote = function(parser)
	parser:begin_text_flow(function(blocks)
		local paragraph = parser.text_flow.open_paragraph
		paragraph.paragraph_marks[#paragraph.paragraph_marks + 1] = { discriminator = "footnote", start_byte = paragraph.paragraph_byte_count, end_byte = paragraph.paragraph_byte_count, blocks = blocks }
		parser:count_parts(1)
	end)
end
CONTROL_WORD_HANDLERS.atrfstart = function(parser)
	parser:collect_group_text(function(comment_id)
		local paragraph = parser.text_flow.open_paragraph
		local comment_start = { commented_paragraph = paragraph, comment_start_byte = paragraph.paragraph_byte_count, comment_end_byte = nil } --: is(comment_start, RtfCommentStart)
		parser.comment_starts[comment_id] = comment_start
	end)
end
CONTROL_WORD_HANDLERS.atrfend = function(parser)
	parser:collect_group_text(function(comment_id)
		local comment_start, paragraph = parser.comment_starts[comment_id], parser.text_flow.open_paragraph
		if comment_start and comment_start.commented_paragraph == paragraph then comment_start.comment_end_byte = paragraph.paragraph_byte_count end
	end)
end
CONTROL_WORD_HANDLERS.atnid = function(parser) parser:collect_group_text(function(initials) parser.comment_author_name = initials end) end
CONTROL_WORD_HANDLERS.atnauthor = function(parser) parser:collect_group_text(function(author_name) parser.comment_author_name = author_name end) end
CONTROL_WORD_HANDLERS.annotation = function(parser)
	local comment_id = ""
	local comment_id_group = parser.rtf_content:match("^%s*{\\%*\\atnref ([^{}\\]*)}", parser.position)
	if comment_id_group then comment_id = comment_id_group end
	parser:begin_text_flow(function(blocks)
		local paragraph, comment_start = parser.text_flow.open_paragraph, parser.comment_starts[comment_id]
		local start_byte, end_byte = paragraph.paragraph_byte_count, paragraph.paragraph_byte_count
		if comment_start and comment_start.commented_paragraph == paragraph then start_byte, end_byte = comment_start.comment_start_byte, comment_start.comment_end_byte or end_byte end
		paragraph.paragraph_marks[#paragraph.paragraph_marks + 1] = { discriminator = "comment", start_byte = start_byte, end_byte = end_byte, author_name = parser.comment_author_name, text = documents.plain_text_from_blocks(blocks) }
		parser.comment_author_name = nil
		parser:count_parts(1)
	end)
end
local function read_header_or_footer(parser)
	local image_count = parser.image_count
	parser:begin_text_flow(function(blocks) if parser.image_count > image_count or documents.plain_text_from_blocks(blocks):find("%w") then parser.session.report_unread_content("a header or footer", "headers and footers", "the document is shown without pages") end end)
end
--: is(read_header_or_footer, RtfControlWordHandler)
for name in ("header headerl headerr headerf footer footerl footerr footerf"):gmatch("%S+") do CONTROL_WORD_HANDLERS[name] = read_header_or_footer end

-- Images, drawings and objects.
CONTROL_WORD_HANDLERS.pict = function(parser)
	local image = { rtf_image_kind = "", image_data_ranges = {}, width_twips = nil, height_twips = nil, horizontal_scale = 100, vertical_scale = 100 } --: is(image, RtfOpenImage)
	local group = parser.group
	local shape_properties = group.shape_properties or {} --: is(shape_properties, Map(String, String))
	-- An image can be the value of a property, whose text is collected.
	group.open_rtf_image, group.shape_properties, group.text_collector = image, shape_properties, nil
	group.on_group_end = function() parser:finish_image(image, shape_properties) end
end
for name in ("pngblip jpegblip emfblip wmetafile dibitmap wbitmap macpict pmmetafile"):gmatch("%S+") do
	CONTROL_WORD_HANDLERS[name] = function(parser)
		local image = parser.group.open_rtf_image
		if image then image.rtf_image_kind = name end
	end
end
local function add_image_control_word(name, set_property)
	--: is(name, String); is(set_property, Function({ RtfOpenImage, Number }, {}))
	--: returns()
	CONTROL_WORD_HANDLERS[name] = function(parser, parameter)
		local image = parser.group.open_rtf_image
		if image and parameter then set_property(image, parameter) end
	end
end
add_image_control_word("picwgoal", function(image, parameter) image.width_twips = parameter end)
add_image_control_word("pichgoal", function(image, parameter) image.height_twips = parameter end)
add_image_control_word("picscalex", function(image, parameter) image.horizontal_scale = parameter end)
add_image_control_word("picscaley", function(image, parameter) image.vertical_scale = parameter end)
-- TextEdit: the image is a file beside this one.
CONTROL_WORD_HANDLERS.NeXTGraphic = function(parser)
	parser:add_unread_object("image", "images", "the file doesn't contain it")
	parser:skip_group()
end
CONTROL_WORD_HANDLERS.picprop = function() end
CONTROL_WORD_HANDLERS.shppict = function() end
CONTROL_WORD_HANDLERS.shp = function(parser)
	local shape, outer_shape, group = { has_shape_content = false }, parser.group.group_shape, parser.group --: is(shape, RtfShape)
	local shape_properties = {} --: is(shape_properties, Map(String, String))
	group.group_shape, group.shape_properties = shape, shape_properties
	group.on_group_end = function()
		if outer_shape then outer_shape.has_shape_content = true end
		group.group_shape = outer_shape
		if not shape.has_shape_content and not group.text_collector then parser:add_unread_object("drawing", "drawings", "drawings aren't supported") end
	end
end
CONTROL_WORD_HANDLERS.shpinst = function() end
CONTROL_WORD_HANDLERS.shpgrp = function() end
CONTROL_WORD_HANDLERS.sp = function(parser)
	local group, ignored_text_parts = parser.group, {} --: is(ignored_text_parts, List(String))
	group.text_collector = ignored_text_parts
end
CONTROL_WORD_HANDLERS.sn = function(parser)
	local shape_properties = parser.group.shape_properties
	if shape_properties then parser:collect_group_text(function(property_name) shape_properties[""] = property_name end) end
end
CONTROL_WORD_HANDLERS.sv = function(parser)
	local shape_properties = parser.group.shape_properties
	if shape_properties then parser:collect_group_text(function(property_value) shape_properties[shape_properties[""] or ""] = property_value end) end
end
local function read_text_box(parser)
	local shape = parser.group.group_shape
	parser:begin_text_flow(function(blocks)
		local following_blocks = parser.text_flow.open_paragraph.following_blocks
		if shape and #blocks > 0 then shape.has_shape_content = true end
		for _, block in ipairs(blocks) do following_blocks[#following_blocks + 1] = block end
	end)
end
--: is(read_text_box, RtfControlWordHandler)
CONTROL_WORD_HANDLERS.shptxt, CONTROL_WORD_HANDLERS.dptxbxtext = read_text_box, read_text_box
CONTROL_WORD_HANDLERS["do"] = CONTROL_WORD_HANDLERS.shp
CONTROL_WORD_HANDLERS.object = function(parser)
	local embedded_object, outer_shape, group = { has_shape_content = false }, parser.group.group_shape, parser.group --: is(embedded_object, RtfShape)
	group.group_shape = embedded_object
	group.on_group_end = function()
		if outer_shape then outer_shape.has_shape_content = true end
		group.group_shape = outer_shape
		if not embedded_object.has_shape_content and not group.text_collector then parser:add_unread_object("embedded object", "embedded objects", "the file has no image of it") end
	end
end
CONTROL_WORD_HANDLERS.result = function() end
CONTROL_WORD_HANDLERS.objclass = function(parser) parser:collect_group_text(function() end) end
CONTROL_WORD_HANDLERS.objname = CONTROL_WORD_HANDLERS.objclass
-- The text in ANSI, and then the same one in Unicode.
CONTROL_WORD_HANDLERS.upr = function(parser) parser.group.skips_next_group = true end
CONTROL_WORD_HANDLERS.ud = function() end
CONTROL_WORD_HANDLERS.listtable = function() end
CONTROL_WORD_HANDLERS.listoverridetable = function() end
CONTROL_WORD_HANDLERS.mmath = function(parser)
	parser.group.is_formula = true
	parser.session.report_unread_content("the layout of a formula", "layouts of formulas", "only the characters of formulas are read")
end

-- Returns whether the control word begins with "m" and is that of a part of a formula with text.
local function is_formula_destination(name)
	--: is(name, String)
	--: returns(Boolean)
	return name:find("^m%l") ~= nil and name:sub(-2) ~= "Pr"
end

function RtfParser:handle_control_word(name, parameter)
	--: is(name, String); is(parameter, Optional(Number))
	--: returns()
	local group = self.group
	local is_ignorable_destination = group.is_ignorable_destination
	self:flush_pending_bytes()
	group.is_ignorable_destination = false
	local handler = CONTROL_WORD_HANDLERS[name]
	if SKIPPED_DESTINATIONS[name] and not group.open_rtf_image then return self:skip_group() end
	if group.is_formula and name:find("^m%l+Pr$") then return self:skip_group() end
	if handler then return handler(self, parameter) end
	if is_ignorable_destination and not (group.is_formula and is_formula_destination(name)) then self:skip_group() end
end

function RtfParser:handle_control_symbol(symbol)
	--: is(symbol, String)
	--: returns()
	if symbol == "'" then
		local digits = self.rtf_content:match("^%x%x", self.position)
		if not digits then return end
		self.position = self.position + 2
		if self.skipped_character_count > 0 then self.skipped_character_count = self.skipped_character_count - 1 else self.pending_bytes[#self.pending_bytes + 1] = string.char(tonumber(digits, 16) or 32) end
	elseif symbol == "*" then self.group.is_ignorable_destination = true
	elseif symbol == "\\" or symbol == "{" or symbol == "}" then self:add_bytes(symbol)
	elseif symbol == "~" then self:add_character("\u{A0}")
	elseif symbol == "-" then self:add_character("\u{AD}")
	elseif symbol == "_" then self:add_character("\u{2011}")
	elseif symbol == "\n" or symbol == "\r" then
		if symbol == "\r" and self.rtf_content:sub(self.position, self.position) == "\n" then self.position = self.position + 1 end
		CONTROL_WORD_HANDLERS.par?.(self, nil)
	elseif symbol == "\t" then self:add_character("\t") end
end

function RtfParser:parse_content()
	--: returns()
	local content, session = self.rtf_content, self.session
	while not self.is_stopped do
		session.pause_if_slice_is_over()
		local position = self.position
		local character = content:sub(position, position)
		if character == "" then
			self:flush_pending_bytes()
			if #self.outer_groups > 0 then session.report_unread_content("the end of the document", "the end of the document", "the file is incomplete") end
			self.unsaved_group_depth = 0
			while #self.outer_groups > 0 do self:end_group() end
			break
		elseif character == "{" then
			self.position = position + 1
			self:begin_group()
		elseif character == "}" then
			self.position = position + 1
			self:end_group()
			-- What follows the outermost group isn't part of the document.
			if #self.outer_groups == 0 and self.unsaved_group_depth == 0 then break end
		elseif character == "\\" then
			local name, parameter_digits, next_position = content:match("^(%a+)(%-?%d*) ?()", position + 1)
			if name and parameter_digits and type(next_position) == "number" then
				self.position = next_position
				local parameter = tonumber(parameter_digits)
				if name == "bin" then
					local byte_count = math.max(0, math.min(parameter or 0, #content - next_position + 1))
					local image = self.group.open_rtf_image
					if image and byte_count > 0 then image.image_data_ranges[#image.image_data_ranges + 1] = { first_image_byte = next_position - 1, image_end_byte = next_position - 1 + byte_count, is_hexadecimal = false } end
					self.position = next_position + byte_count
				elseif self.skipped_character_count > 0 and not (CONTROL_WORD_HANDLERS[name] or SKIPPED_DESTINATIONS[name]) then self.skipped_character_count = self.skipped_character_count - 1
				else self:handle_control_word(name, parameter and math.max(-2 ^ 31, math.min(2 ^ 32, parameter)) or nil) end
			else
				self.position = position + 2
				self:handle_control_symbol(content:sub(position + 1, position + 1))
			end
		elseif character == "\r" or character == "\n" or character == "\0" then self.position = content:match("^[\r\n%z]+()", position) or position + 1
		else
			local open_image = self.group.open_rtf_image
			if open_image then self:skip_image_data(open_image, position)
			else
				local end_position = find_next_character(content, "[{}\\\r\n%z]", position)
				self.position = end_position
				self:add_bytes(content:sub(position, end_position - 1))
			end
		end
	end
	while self.text_flow.flow_depth > 0 and #self.outer_groups > 0 do self:end_group() end
end

local function parse_document(rtf_content, event_loop, run_in_slices, session)
	--: is(rtf_content, String); is(event_loop, results.EventLoop); is(run_in_slices, results.RunInSlices); is(session, document_parsing_session.DocumentParsingSession)
	--: returns(documents.Document, Nil)
	--: returns(Nil, String)
	local first_position = rtf_content:match("^[%s\239\187\191]*(){\\u?rtf")
	if type(first_position) ~= "number" then return nil, "it isn't an RTF document" end
	local parser = RtfParser.new(rtf_content, session)
	parser.position = first_position
	parser:parse_content()
	local blocks, link_targets = parser:finish_text_flow(), {} --: is(link_targets, List(documents.LinkTarget))
	for _, link in ipairs(parser.links_to_bookmarks) do
		local block = parser.block_by_bookmark_name[link.target_bookmark_name]
		if block then link_targets[#link_targets + 1] = { link = link.link_mark, block = block } end
	end
	blocks = long_block_division.divide_long_blocks(blocks, link_targets, {}, session)
	local images, bitmap_files = parser.images, parser.bitmap_files
	return { format = M.FORMAT, content = rtf_content, title = parser.document_title, author_names = parser.author_names, blocks = blocks, create_changed_document = nil, suggest_changes = nil, read_embedded_image = function(image_mark, callback)
		local image, bitmap_file = images[image_mark.destination], bitmap_files[image_mark.destination]
		if bitmap_file then return results.deliver_later(event_loop, callback, results.success(bitmap_file)) end
		if not image then return results.deliver_later(event_loop, callback, results.failed("it isn't in the document")) end
		local decoded_image_file = nil --: is(decoded_image_file, Optional(String))
		return run_in_slices(function(yield) decoded_image_file = rtf_images.decode_image_file(rtf_content, image, yield) end, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			callback(decoded_image_file and results.success(decoded_image_file) or results.failed("the image is damaged"))
		end)
	end, find_source_range = nil, link_targets = link_targets }, nil
end

function M.create_reader(event_loop, run_in_slices)
	--: is(event_loop, results.EventLoop); is(run_in_slices, results.RunInSlices)
	--: returns(documents.DocumentReader)
	return { supported_formats = { M.FORMAT }, read_document = function(serialized_document, callback)
		return document_parsing_session.read_document_in_slices(run_in_slices, serialized_document.content, false, function(session, content) return parse_document(content, event_loop, run_in_slices, session) end, callback)
	end }
end

return M
