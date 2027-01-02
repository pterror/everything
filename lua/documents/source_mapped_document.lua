-- Documents that know where in the source each part of them comes from, so that a change replaces as few bytes as possible. For formats
-- that are text or contain it, such as the XML in a docx file. A DocumentSyntax says how a format is read and written, and
-- create_document() makes a Document from it.
--
-- After a change, the new source is parsed again. If it doesn't have the expected content, the change fails.
local documents = require("documents.document")
local percent = require("web.percent_encoding")
local results = require("results")
--: local nested_markup = require("documents.nested_markup")

local M = {}

--: local Block = documents.DocumentBlock
--: local TextBlock = documents.TextBlock
--: local Mark = documents.InlineMark
--: local Document = documents.Document
-- A part of a block's text and the part of the source that it comes from.
-- is_exact: Each byte of the text is one of the source. Otherwise, the text stands for the whole part of the source, as "&" does for
-- "&amp;".
-- segment_context: What the format needs to know about the surroundings to write here.
--: SourceSegment = { start_byte = Number, end_byte = Number, part_index = Number, source_start_byte = Number, source_end_byte = Number, is_exact = Boolean, segment_context = String }
-- Where a mark is in the source. The inner bytes are its content, without the syntax around it.
--: MarkPlace = { part_index = Number, source_start_byte = Number, inner_start_byte = Number, inner_end_byte = Number, source_end_byte = Number }
-- source_segments: In the order of the text.
-- insertion_byte: Where to insert text if there is none yet.
-- syntax_context: What the format needs to know to write here, such as "heading".
-- line_prefix: What each line of the text begins with in the source, such as "> ".
--: TextPlace = { source_segments = List(SourceSegment), part_index = Number, insertion_byte = Optional(Number), syntax_context = String, line_prefix = String }
-- The block with what separates it from others. line_prefix: As in TextPlace.
--: BlockPlace = { part_index = Number, source_start_byte = Number, source_end_byte = Number, line_prefix = String }
-- syntax_context: That of the TextPlace if the edit writes text into it, otherwise nil.
--: SourceEdit = { part_index = Number, source_start_byte = Number, source_end_byte = Number, text = String, syntax_context = Optional(String) }
-- mark_places: A mark that isn't in it can't be removed.
-- block_places: A block that isn't in it can't be removed, and nothing can be inserted after it.
-- start_place: Where to insert blocks before all others. nil if that isn't possible.
-- dependent_places: What else is removed with a mark, such as the text of a footnote.
-- id_positions: For each part, the positions of the elements that links can lead to, by their ID.
--: ParsedDocument = { blocks = List(Block), title = Optional(String), author_names = List(String), text_places = Map(TextBlock, TextPlace), mark_places = Map(Mark, MarkPlace), block_places = Map(Block, BlockPlace), start_place = Optional(BlockPlace), dependent_places = Map(Mark, List(MarkPlace)), id_positions = Map(Number, Map(String, Number)) }
-- Creates the content of the document from its parts. The set has the indexes of the parts that changed.
--: PackParts = Function({ List(String), Set(Number), results.ResultCallback(String) }, { results.Operation })
-- How a format is read and written. Each function that can fail returns nil and the reason.
--
-- parse(part_texts, pause_if_slice_is_over): Parses the parts of a document. Calls pause_if_slice_is_over()
-- regularly, if it's given, so that a long document can be parsed in slices.
-- escape_text(text, text_place, source_segment): Returns the text as it's written in this segment.
-- escape_first_text(text, text_place): The same for a place that has no text yet.
-- create_mark_edits(part_texts, block, text_place, mark, parsed_document): Returns the edits that add the mark.
-- create_unmark_edits(part_texts, block, text_place, mark, parsed_document, keeps_text): Returns the edits that remove the mark, with or
-- without its text.
-- serialize_blocks(part_texts, blocks, previous_block_place): Returns new blocks with what separates them from others. The place is nil at the
-- beginning.
-- create_suggestion_edits(part_texts, block, text_place, change, suggested_replacements): nil if the format doesn't support suggestions.
-- complete_edits(part_texts, edits): Returns the edits with everything else that they require.
local DocumentSyntax = {} --: is_interface(DocumentSyntax)
function DocumentSyntax.parse(part_texts, pause_if_slice_is_over)
	--: is(part_texts, List(String)); is(pause_if_slice_is_over, Optional(Function({}, {})))
	--: returns(Optional(ParsedDocument), Optional(String))
end
function DocumentSyntax.escape_text(unescaped_text, text_place, source_segment)
	--: is(unescaped_text, String)
	--: is(text_place, TextPlace)
	--: is(source_segment, SourceSegment)
	--: returns(Optional(String), Optional(String))
end
function DocumentSyntax.escape_first_text(unescaped_text, text_place)
	--: is(unescaped_text, String)
	--: is(text_place, TextPlace)
	--: returns(Optional(String), Optional(String))
end
function DocumentSyntax.create_mark_edits(part_texts, text_block, text_place, text_mark, parsed_document)
	--: is(part_texts, List(String))
	--: is(text_block, TextBlock)
	--: is(text_place, TextPlace)
	--: is(text_mark, Mark)
	--: is(parsed_document, ParsedDocument)
	--: returns(Optional(List(SourceEdit)), Optional(String))
end
function DocumentSyntax.create_unmark_edits(part_texts, text_block, text_place, text_mark, parsed_document, keeps_marked_text)
	--: is(part_texts, List(String))
	--: is(text_block, TextBlock)
	--: is(text_place, TextPlace)
	--: is(text_mark, Mark)
	--: is(parsed_document, ParsedDocument)
	--: is(keeps_marked_text, Boolean)
	--: returns(Optional(List(SourceEdit)), Optional(String))
end
function DocumentSyntax.serialize_blocks(part_texts, new_blocks, previous_block_place)
	--: is(part_texts, List(String))
	--: is(new_blocks, List(Block))
	--: is(previous_block_place, Optional(BlockPlace))
	--: returns(Optional(String), Optional(String))
end
DocumentSyntax.create_suggestion_edits = {} --: is_interface_field(DocumentSyntax.create_suggestion_edits, Optional(Function({ List(String), TextBlock, TextPlace, documents.ReplaceTextChange, documents.SuggestedReplacements }, { Optional(List(SourceEdit)), Optional(String) })))
function DocumentSyntax.complete_edits(part_texts, source_edits)
	--: is(part_texts, List(String))
	--: is(source_edits, List(SourceEdit))
	--: returns(List(SourceEdit))
end
-- content: The bytes of the document.
-- part_texts: The texts in it. Most formats have one.
-- add_format_functions(document, parsed_document): Adds to the Document what only this format supports.
-- is_text: The content is the only part.
--: SourceMappedContent = { content = String, part_texts = List(String), parsed_document = ParsedDocument, pack_parts = PackParts, add_format_functions = Function({ Document, ParsedDocument }, {}), is_text = Boolean }
--: is_data_type(SourceMappedContent)
-- Collects the text of a block with its marks and source segments.
-- add_text(text, source_start_byte, source_end_byte, is_exact, segment_context)
-- add_mark(mark, source_start_byte, inner_start_byte, inner_end_byte, source_end_byte)
-- create_text_place(syntax_context, insertion_byte, line_prefix)
-- remove_last_character(character): Removes a " " or "\n" at the end of the text, if there is one.
--: TextBuilder = { add_text = Function({ String, Number, Number, Boolean, String }, {}), add_mark = Function({ Mark, Number, Number, Number, Number }, {}), get_byte_length = Function({}, { Number }), get_text = Function({}, { String }), marks = List(Mark), source_segments = List(SourceSegment), create_text_place = Function({ String, Optional(Number), String }, { TextPlace }), remove_last_character = Function({ String }, {}) }

function M.create_parsed_document()
	--: returns(ParsedDocument)
	return { blocks = {}, title = nil, author_names = {}, text_places = {}, mark_places = {}, block_places = {}, start_place = nil, dependent_places = {}, id_positions = {} }
end

function M.create_text_builder(part_index, mark_places)
	--: is(part_index, Number); is(mark_places, Map(Mark, MarkPlace))
	--: returns(TextBuilder)
	local segment_texts, source_segments, marks, byte_length = {}, {}, {}, 0
	--: is(segment_texts, List(String)); is(source_segments, List(SourceSegment)); is(marks, List(Mark))
	return { source_segments = source_segments, marks = marks, get_byte_length = function() return byte_length end, get_text = function() return table.concat(segment_texts) end, add_text = function(text, source_start_byte, source_end_byte, is_exact, segment_context)
		--: is(text, String)
		if text == "" then return end
		local last_segment = source_segments[#source_segments]
		if last_segment and last_segment.is_exact and is_exact and last_segment.source_end_byte == source_start_byte and last_segment.segment_context == segment_context then
			last_segment.source_end_byte, last_segment.end_byte = source_end_byte, last_segment.end_byte + #text
			segment_texts[#segment_texts] = (segment_texts[#segment_texts] or "") .. text
		else
			source_segments[#source_segments + 1] = { start_byte = byte_length, end_byte = byte_length + #text, part_index = part_index, source_start_byte = source_start_byte, source_end_byte = source_end_byte, is_exact = is_exact, segment_context = segment_context }
			segment_texts[#segment_texts + 1] = text
		end
		byte_length = byte_length + #text
	end, add_mark = function(mark, source_start_byte, inner_start_byte, inner_end_byte, source_end_byte)
		marks[#marks + 1] = mark
		mark_places[mark] = { part_index = part_index, source_start_byte = source_start_byte, inner_start_byte = inner_start_byte, inner_end_byte = inner_end_byte, source_end_byte = source_end_byte }
	end, remove_last_character = function(character)
		--: is(character, String)
		local last_segment = source_segments[#source_segments]
		if not last_segment or segment_texts[#segment_texts] ~= character or last_segment.is_exact then
			if not last_segment or not last_segment.is_exact or (segment_texts[#segment_texts] or ""):sub(-1) ~= character then return end
			segment_texts[#segment_texts] = (segment_texts[#segment_texts] or ""):sub(1, -2)
			last_segment.end_byte, last_segment.source_end_byte, byte_length = last_segment.end_byte - 1, last_segment.source_end_byte - 1, byte_length - 1
			if last_segment.end_byte == last_segment.start_byte then
				table.remove(source_segments)
				table.remove(segment_texts)
			end
		else
			table.remove(source_segments)
			table.remove(segment_texts)
			byte_length = byte_length - 1
		end
		for _, mark in ipairs(marks) do
			if mark.end_byte > byte_length then mark.end_byte = byte_length end
			if mark.start_byte > byte_length then mark.start_byte = byte_length end
		end
	end, create_text_place = function(syntax_context, insertion_byte, line_prefix) return { source_segments = source_segments, part_index = part_index, insertion_byte = insertion_byte, syntax_context = syntax_context, line_prefix = line_prefix } end }
end

local STYLES = { "emphasized", "strong", "struck", "underlined", "raised", "lowered", "highlighted" } --: is(STYLES, List(documents.InlineStyle))
-- Returns a function that sets which styles apply to the text that is added from now on: names of documents.InlineStyle and "code". Call it
-- with an empty set at the end, because a mark is only added when its style ends.
function M.create_style_tracker(text_builder)
	--: is(text_builder, TextBuilder)
	--: returns(Function({ Set(String) }, {}))
	local start_byte_by_style = {} --: is(start_byte_by_style, Map(String, Number))
	local function set_active_styles(styles)
		--: is(styles, Set(String))
		--: returns()
		for _, style in ipairs(STYLES) do
			local start_byte = start_byte_by_style[style]
			if start_byte and not styles[style] then
				start_byte_by_style[style] = nil
				if text_builder.get_byte_length() > start_byte then text_builder.marks[#text_builder.marks + 1] = { discriminator = "style", start_byte = start_byte, end_byte = text_builder.get_byte_length(), text_style = style } end
			end
		end
		local code_start_byte = start_byte_by_style.code
		if code_start_byte and not styles.code then
			start_byte_by_style.code = nil
			if text_builder.get_byte_length() > code_start_byte then text_builder.marks[#text_builder.marks + 1] = { discriminator = "code", start_byte = code_start_byte, end_byte = text_builder.get_byte_length() } end
		end
		for style in pairs(styles) do start_byte_by_style[style] = start_byte_by_style[style] or text_builder.get_byte_length() end
	end
	return set_active_styles
end

-- Returns the parts of the source segments that a range of the text comes from.
function M.list_source_segments(place, start_byte, end_byte)
	--: is(place, TextPlace); is(start_byte, Number); is(end_byte, Number)
	--: returns(List(SourceSegment))
	local covered_segments = {}
	--: is(covered_segments, List(SourceSegment))
	for _, source_segment in ipairs(place.source_segments) do
		local covered_start_byte, covered_end_byte = math.max(start_byte, source_segment.start_byte), math.min(end_byte, source_segment.end_byte)
		if covered_start_byte < covered_end_byte then
			local is_exact = source_segment.is_exact
			covered_segments[#covered_segments + 1] = { start_byte = covered_start_byte, end_byte = covered_end_byte, part_index = source_segment.part_index, is_exact = is_exact, segment_context = source_segment.segment_context, source_start_byte = is_exact and source_segment.source_start_byte + covered_start_byte - source_segment.start_byte or source_segment.source_start_byte,
				source_end_byte = is_exact and source_segment.source_start_byte + covered_end_byte - source_segment.start_byte or source_segment.source_end_byte }
		end
	end
	return covered_segments
end

-- Returns where in the source to insert text at a byte of the block's text, and the segment that it belongs to. Returns nil if that is
-- within a segment that isn't exact, or if there are no segments.
function M.find_source_position(place, text_byte)
	--: is(place, TextPlace); is(text_byte, Number)
	--: returns(Optional(Number), Optional(SourceSegment))
	local found_segment = nil
	--: is(found_segment, Optional(SourceSegment))
	for _, source_segment in ipairs(place.source_segments) do
		if not found_segment and source_segment.start_byte <= text_byte and text_byte <= source_segment.end_byte then found_segment = source_segment end
	end
	if not found_segment then return nil, nil end
	if text_byte == found_segment.end_byte then return found_segment.source_end_byte, found_segment end
	if text_byte == found_segment.start_byte then return found_segment.source_start_byte, found_segment end
	if not found_segment.is_exact then return nil, nil end
	return found_segment.source_start_byte + text_byte - found_segment.start_byte, found_segment
end

-- Creates edits that put markup around the range of a mark. Returns nil and the reason if the range only covers a part of another mark.
function M.create_wrapping_edits(_, block, place, mark, parsed_document, opening_markup, closing_markup)
	--: is(block, TextBlock); is(place, TextPlace); is(mark, Mark); is(parsed_document, ParsedDocument); is(opening_markup, String); is(closing_markup, String)
	--: is(_, List(String))
	--: returns(Optional(List(SourceEdit)), Optional(String))
	local start_byte, end_byte = mark.start_byte, mark.end_byte
	if start_byte == end_byte then
		local source_byte, source_segment = M.find_source_position(place, start_byte)
		source_byte = source_byte or place.insertion_byte
		if not source_byte then return nil, "nothing can be inserted there" end
		return { { part_index = source_segment and source_segment.part_index or place.part_index, source_start_byte = source_byte, source_end_byte = source_byte, text = opening_markup .. closing_markup } }, nil
	end
	local source_segments = M.list_source_segments(place, start_byte, end_byte)
	local first_segment, last_segment = source_segments[1], source_segments[#source_segments]
	if not first_segment or not last_segment then return nil, "there is no text" end
	local source_start_byte, source_end_byte = first_segment.source_start_byte, last_segment.source_end_byte
	-- What is on all or a part of it stays in it whole.
	for _, other_mark in ipairs(block.marks) do
		local mark_place = parsed_document.mark_places[other_mark]
		if mark_place and other_mark.start_byte < other_mark.end_byte then
			local is_continuation_byte, is_outside = other_mark.start_byte >= start_byte and other_mark.end_byte <= end_byte, other_mark.start_byte <= start_byte and other_mark.end_byte >= end_byte
			if is_continuation_byte then source_start_byte, source_end_byte = math.min(source_start_byte, mark_place.source_start_byte), math.max(source_end_byte, mark_place.source_end_byte)
			elseif not is_outside and other_mark.start_byte < end_byte and other_mark.end_byte > start_byte then return nil, "it would begin or end in the middle of something else that is marked" end
		end
	end
	return { { part_index = first_segment.part_index, source_start_byte = source_start_byte, source_end_byte = source_start_byte, text = opening_markup }, { part_index = first_segment.part_index, source_start_byte = source_end_byte, source_end_byte = source_end_byte, text = closing_markup } }, nil
end

-- Like create_wrapping_edits(), but replaces the text of the range.
function M.create_replacing_edits(parts, block, place, mark, parsed_document, text)
	--: is(text, String)
	--: is(parts, List(String)); is(block, TextBlock); is(place, TextPlace); is(mark, Mark); is(parsed_document, ParsedDocument)
	--: returns(Optional(List(SourceEdit)), Optional(String))
	if mark.start_byte == mark.end_byte then return M.create_wrapping_edits(parts, block, place, mark, parsed_document, text, "") end
	local edits, error_message = M.create_wrapping_edits(parts, block, place, mark, parsed_document, "", "")
	local opening_edit, closing_edit = edits and edits[1], edits and edits[2]
	if not opening_edit or not closing_edit then return nil, error_message end
	return { { part_index = opening_edit.part_index, source_start_byte = opening_edit.source_start_byte, source_end_byte = closing_edit.source_end_byte, text = text } }, nil
end

-- Creates the edits that remove a mark from the source, and its text unless keeps_text is set.
function M.create_unwrapping_edits(_, _, _, mark, parsed_document, keeps_text)
	--: is(mark, Mark); is(parsed_document, ParsedDocument); is(keeps_text, Boolean)
	--: is(_, List(String)); is(_, TextBlock); is(_, TextPlace)
	--: returns(Optional(List(SourceEdit)), Optional(String))
	local mark_place = parsed_document.mark_places[mark]
	if not mark_place then return nil, "it can't be taken away here" end
	local edits = {}
	--: is(edits, List(SourceEdit))
	if not keeps_text then edits[1] = { part_index = mark_place.part_index, source_start_byte = mark_place.source_start_byte, source_end_byte = mark_place.source_end_byte, text = "" }
	else edits[1], edits[2] = { part_index = mark_place.part_index, source_start_byte = mark_place.source_start_byte, source_end_byte = mark_place.inner_start_byte, text = "" }, { part_index = mark_place.part_index, source_start_byte = mark_place.inner_end_byte, source_end_byte = mark_place.source_end_byte, text = "" } end
	for _, dependent_place in ipairs(parsed_document.dependent_places[mark] or {}) do edits[#edits + 1] = { part_index = dependent_place.part_index, source_start_byte = dependent_place.source_start_byte, source_end_byte = dependent_place.source_end_byte, text = "" } end
	return edits, nil
end

-- Returns how many bytes both texts have in common at the beginning and at the end. Never splits a code point.
local function count_common_end_bytes(old_text, new_text)
	--: is(old_text, String); is(new_text, String)
	--: returns(Number, Number)
	local max_byte_count, prefix_byte_count = math.min(#old_text, #new_text), 0
	while prefix_byte_count < max_byte_count and old_text:byte(prefix_byte_count + 1) == new_text:byte(prefix_byte_count + 1) do prefix_byte_count = prefix_byte_count + 1 end
	local function is_continuation_byte(text, position)
		--: is(text, String); is(position, Number)
		--: returns(Boolean)
		local byte = text:byte(position) or 0
		return byte >= 128 and byte < 192
	end
	while prefix_byte_count > 0 and (is_continuation_byte(old_text, prefix_byte_count + 1) or is_continuation_byte(new_text, prefix_byte_count + 1)) do prefix_byte_count = prefix_byte_count - 1 end
	local suffix_byte_count = 0
	while suffix_byte_count < max_byte_count - prefix_byte_count and old_text:byte(#old_text - suffix_byte_count) == new_text:byte(#new_text - suffix_byte_count) do suffix_byte_count = suffix_byte_count + 1 end
	while suffix_byte_count > 0 and (is_continuation_byte(old_text, #old_text - suffix_byte_count + 1) or is_continuation_byte(new_text, #new_text - suffix_byte_count + 1)) do suffix_byte_count = suffix_byte_count - 1 end
	return prefix_byte_count, suffix_byte_count
end

local function create_replacement_edits(syntax, parsed_document, block, place, apply, losses)
	--: is(syntax, DocumentSyntax); is(parsed_document, ParsedDocument); is(block, TextBlock); is(place, TextPlace); is(apply, documents.ReplaceTextChange); is(losses, List(results.DataLoss))
	--: returns(Optional(List(SourceEdit)), Optional(String))
	local old_text = block.text:sub(apply.start_byte + 1, apply.end_byte)
	local prefix_byte_count, suffix_byte_count = count_common_end_bytes(old_text, apply.replacement_text)
	local start_byte, end_byte, text = apply.start_byte + prefix_byte_count, apply.end_byte - suffix_byte_count, apply.replacement_text:sub(prefix_byte_count + 1, #apply.replacement_text - suffix_byte_count)
	local edits = {}
	--: is(edits, List(SourceEdit))
	if start_byte == end_byte then
		if text == "" then return edits, nil end
		local source_byte, source_segment = M.find_source_position(place, start_byte)
		if source_byte and source_segment then
			local escaped_text, error_message = syntax.escape_text(text, place, source_segment)
			if not escaped_text then return nil, error_message end
			edits[1] = { part_index = source_segment.part_index, source_start_byte = source_byte, source_end_byte = source_byte, text = escaped_text, syntax_context = place.syntax_context }
			return edits, nil
		end
		local insertion_byte = place.insertion_byte
		if not insertion_byte or #place.source_segments > 0 then return nil, "no text can be put there" end
		local escaped_text, error_message = syntax.escape_first_text(text, place)
		if not escaped_text then return nil, error_message end
		edits[1] = { part_index = place.part_index, source_start_byte = insertion_byte, source_end_byte = insertion_byte, text = escaped_text, syntax_context = place.syntax_context }
		return edits, nil
	end
	local is_first = true
	for _, source_segment in ipairs(place.source_segments) do
		local covered_start_byte, covered_end_byte = math.max(start_byte, source_segment.start_byte), math.min(end_byte, source_segment.end_byte)
		if covered_start_byte < covered_end_byte then
			local kept_text_before, kept_text_after = "", ""
			local source_start_byte, source_end_byte = source_segment.source_start_byte, source_segment.source_end_byte
			if source_segment.is_exact then source_start_byte, source_end_byte = source_segment.source_start_byte + covered_start_byte - source_segment.start_byte, source_segment.source_start_byte + covered_end_byte - source_segment.start_byte
			else kept_text_before, kept_text_after = block.text:sub(source_segment.start_byte + 1, covered_start_byte), block.text:sub(covered_end_byte + 1, source_segment.end_byte) end
			local escaped_text, error_message = syntax.escape_text(kept_text_before .. (is_first and text or "") .. kept_text_after, place, source_segment)
			if not escaped_text then return nil, error_message end
			edits[#edits + 1] = { part_index = source_segment.part_index, source_start_byte = source_start_byte, source_end_byte = source_end_byte, text = escaped_text, syntax_context = place.syntax_context }
			is_first = false
		end
	end
	for _, mark in ipairs(block.marks) do
		local is_whole = mark.start_byte >= start_byte and mark.end_byte <= end_byte and mark.start_byte < mark.end_byte
		local is_plain = mark.discriminator == "style" or mark.discriminator == "code" or mark.discriminator == "link"
		if is_plain and is_whole and (mark.start_byte > start_byte or text == "") then
			local mark_place = parsed_document.mark_places[mark]
			if mark_place then
				edits[#edits + 1] = { part_index = mark_place.part_index, source_start_byte = mark_place.source_start_byte, source_end_byte = mark_place.inner_start_byte, text = "" }
				edits[#edits + 1] = { part_index = mark_place.part_index, source_start_byte = mark_place.inner_end_byte, source_end_byte = mark_place.source_end_byte, text = "" }
			end
			if text ~= "" then losses[#losses + 1] = { lost_item_description = mark.discriminator == "style" and "that something is " .. mark.text_style or "the " .. documents.get_type_label(mark.discriminator), identifying_content = block.text:sub(mark.start_byte + 1, mark.end_byte), reason = "the new text looks like the first letter that it replaced" } end
		end
	end
	return edits, nil
end

-- Returns the new parts and the indexes of those that changed. Returns nil and the reason if edits overlap.
function M.apply_edits(parts, edits)
	--: is(parts, List(String)); is(edits, List(SourceEdit))
	--: returns(Optional(List(String)), Optional(String), Optional(Set(Number)))
	local changed_parts, edits_by_part, edit_order = {}, {}, {}
	--: is(changed_parts, Set(Number)); is(edits_by_part, Map(Number, List(SourceEdit))); is(edit_order, Map(SourceEdit, Number))
	for i, edit in ipairs(edits) do
		edit_order[edit] = i
		local part_edits = edits_by_part[edit.part_index] or {}
		part_edits[#part_edits + 1] = edit
		edits_by_part[edit.part_index] = part_edits
	end
	local new_parts = {}
	--: is(new_parts, List(String))
	for part_index, text in ipairs(parts) do
		local part_edits = edits_by_part[part_index]
		if part_edits then
			table.sort(part_edits, function(a, b)
				if a.source_start_byte ~= b.source_start_byte then return a.source_start_byte < b.source_start_byte end
				if a.source_end_byte ~= b.source_end_byte then return a.source_end_byte < b.source_end_byte end
				return (edit_order[a] or 0) < (edit_order[b] or 0)
			end)
			local new_texts, copied_byte_count = {}, 0
			--: is(new_texts, List(String))
			for _, edit in ipairs(part_edits) do
				if edit.source_start_byte < copied_byte_count then return nil, "two of these edits overlap" end
				new_texts[#new_texts + 1] = text:sub(copied_byte_count + 1, edit.source_start_byte)
				new_texts[#new_texts + 1] = edit.text
				copied_byte_count = edit.source_end_byte
			end
			new_texts[#new_texts + 1] = text:sub(copied_byte_count + 1)
			new_parts[part_index] = table.concat(new_texts)
			if new_parts[part_index] ~= text then changed_parts[part_index] = true end
		else new_parts[part_index] = text end
	end
	return new_parts, nil, changed_parts
end

-- What a text block has to be after a change. marks: Their number, or nil if it isn't compared.
--: ExpectedText = { discriminator = String, text = String, marks = Optional(Number), block = Optional(TextBlock) }
local function get_block_kind(block)
	--: is(block, TextBlock)
	--: returns(String)
	if block.discriminator == "heading" then return "heading " .. block.level end
	return block.discriminator
end
local function describe_expected_text(block)
	--: is(block, TextBlock)
	--: returns(ExpectedText)
	return { discriminator = get_block_kind(block), text = block.text, marks = #block.marks, block = nil }
end

--: ReplacedRange = { from_byte = Number, to_byte = Number, text = String }

-- Returns how the parsed document differs from what is expected, or nil if it doesn't. The message doesn't quote the texts, because logs
-- include error messages but omit content.
local function find_difference(expected_texts, parsed_document)
	--: is(expected_texts, List(ExpectedText)); is(parsed_document, ParsedDocument)
	--: returns(Optional(String))
	local text_blocks, next_index = documents.list_text_blocks(parsed_document.blocks), 1
	for i, expected_text in ipairs(expected_texts) do
		local text_block = text_blocks[next_index]
		-- Where no text is left, some formats have nothing at all, as an empty cell has no paragraph.
		if expected_text.text == "" and (not text_block or text_block.text ~= "") then continue end
		next_index = next_index + 1
		if not text_block then return ("text %d would be gone"):format(i) end
		if text_block.text ~= expected_text.text then return ("text %d would say something else"):format(i) end
		if get_block_kind(text_block) ~= expected_text.discriminator then return ("text %d would be a %s instead of a %s"):format(i, get_block_kind(text_block), expected_text.discriminator) end
		if expected_text.marks and expected_text.marks ~= #text_block.marks then return ("text %d would look different"):format(i) end
	end
	local extra_text_block = text_blocks[next_index]
	if extra_text_block then return "there would be another text" end
	return nil
end

local function same_mark(a, b)
	--: is(a, Mark); is(b, Mark)
	--: returns(Boolean)
	if a.discriminator ~= b.discriminator then return false end
	if a.discriminator == "style" and b.discriminator == "style" then return a.text_style == b.text_style else return true end
end

function M.create_document(event_loop, format, syntax, mapped_content)
	--: is(event_loop, results.EventLoop); is(format, documents.DocumentFormat); is(syntax, DocumentSyntax); is(mapped_content, SourceMappedContent)
	--: returns(Document)
	local parsed_document, parts = mapped_content.parsed_document, mapped_content.part_texts
	local foreign_part_message = "this isn't a part of this document, or of how it was before"

	--: SourceChangePlan = { source_edits = List(SourceEdit), expected_texts = List(ExpectedText), added_marks = List(documents.AddMarkChange), removed_marks = List(documents.RemoveMarkChange) }
	local function plan_changes(changes, suggested_replacements, losses)
		--: is(changes, List(documents.DocumentChange)); is(suggested_replacements, Optional(documents.SuggestedReplacements)); is(losses, List(results.DataLoss))
		--: returns(Optional(SourceChangePlan), Optional(String))
		local source_edits, replaced_ranges_by_block, has_changed_marks, removed_text_blocks, inserted_text_blocks, added_marks, new_footnote_blocks = {}, {}, {}, {}, {}, {}, {}
		--: is(source_edits, List(SourceEdit)); is(replaced_ranges_by_block, Map(TextBlock, List(ReplacedRange))); is(has_changed_marks, Set(TextBlock)); is(removed_text_blocks, Set(TextBlock)); is(inserted_text_blocks, Map(Block, List(TextBlock))); is(added_marks, List(documents.AddMarkChange))
		--: is(new_footnote_blocks, Map(TextBlock, List(TextBlock)))
		local text_blocks_at_start, removed_marks = {}, {}
		--: is(removed_marks, List(documents.RemoveMarkChange))
		--: is(text_blocks_at_start, List(TextBlock))
		local function add_edits(new_edits, error_message)
			--: is(new_edits, Optional(List(SourceEdit))); is(error_message, Optional(String))
			--: returns(Optional(String))
			if not new_edits then return error_message or "it can't be done" end
			for _, edit in ipairs(new_edits) do source_edits[#source_edits + 1] = edit end
			return nil
		end
		local function add_replaced_range(block, start_byte, end_byte, text)
			--: is(block, TextBlock); is(start_byte, Number); is(end_byte, Number); is(text, String)
			--: returns()
			local replaced_ranges = replaced_ranges_by_block[block] or {}
			replaced_ranges[#replaced_ranges + 1] = { from_byte = start_byte, to_byte = end_byte, text = text }
			replaced_ranges_by_block[block], has_changed_marks[block] = replaced_ranges, true
		end
		local function has_mark(block, mark)
			--: is(block, TextBlock); is(mark, Mark)
			--: returns(Boolean)
			for _, block_mark in ipairs(block.marks) do if block_mark == mark then return true end end
			return false
		end
		local function plan_change(apply)
			--: is(apply, documents.DocumentChange)
			--: returns(Optional(String))
			if apply.discriminator == "replace text" then
				local block = apply.block
				local place, range_error = parsed_document.text_places[block], documents.find_range_error(block, apply.start_byte, apply.end_byte)
				if not place then return foreign_part_message end
				if range_error then return range_error end
				local create_suggestion_edits = syntax.create_suggestion_edits
				if suggested_replacements and create_suggestion_edits then
					local error_message = add_edits(create_suggestion_edits(parts, block, place, apply, suggested_replacements))
					add_replaced_range(block, apply.end_byte, apply.end_byte, apply.replacement_text)
					return error_message
				end
				local error_message = add_edits(create_replacement_edits(syntax, parsed_document, block, place, apply, losses))
				add_replaced_range(block, apply.start_byte, apply.end_byte, apply.replacement_text)
				return error_message
			elseif apply.discriminator == "add mark" then
				local block, mark = apply.block, apply.mark
				local place, range_error = parsed_document.text_places[block], documents.find_range_error(block, mark.start_byte, mark.end_byte)
				if not place then return foreign_part_message end
				if range_error then return range_error end
				has_changed_marks[block] = true
				added_marks[#added_marks + 1] = apply
				local footnote_blocks = documents.list_footnote_text_blocks(mark)
				if #footnote_blocks > 0 then new_footnote_blocks[block] = footnote_blocks end
				return add_edits(syntax.create_mark_edits(parts, block, place, mark, parsed_document))
			elseif apply.discriminator == "remove block" then
				local block_place = parsed_document.block_places[apply.block]
				if not block_place then return "this block isn't in this document, or it can't be taken out of what it's in" end
				for _, removed_block in ipairs(documents.list_text_blocks({ apply.block })) do removed_text_blocks[removed_block] = true end
				return add_edits({ { part_index = block_place.part_index, source_start_byte = block_place.source_start_byte, source_end_byte = block_place.source_end_byte, text = "" } }, nil)
			elseif apply.discriminator == "insert blocks" then
				local previous_block = apply.previous_block
				local block_place = parsed_document.start_place
				if previous_block then block_place = parsed_document.block_places[previous_block] end
				if not block_place then return previous_block and "nothing can be inserted after this block, or it isn't in this document" or "nothing can be inserted at the beginning" end
				local serialized_blocks, error_message = syntax.serialize_blocks(parts, apply.blocks, previous_block and block_place or nil)
				if not serialized_blocks then return error_message or "" end
				if previous_block then inserted_text_blocks[previous_block] = documents.list_text_blocks(apply.blocks) else text_blocks_at_start = documents.list_text_blocks(apply.blocks) end
				return add_edits({ { part_index = block_place.part_index, source_start_byte = block_place.source_end_byte, source_end_byte = block_place.source_end_byte, text = serialized_blocks } }, nil)
			else
				local block, mark = apply.block, apply.mark
				local place = parsed_document.text_places[block]
				if not place or not has_mark(block, mark) then return foreign_part_message end
				has_changed_marks[block] = true
				if apply.discriminator == "remove mark" then
					removed_marks[#removed_marks + 1] = apply
					for _, removed_block in ipairs(documents.list_footnote_text_blocks(mark)) do removed_text_blocks[removed_block] = true end
					return add_edits(syntax.create_unmark_edits(parts, block, place, mark, parsed_document, true))
				end
				if mark.discriminator ~= "insertion" and mark.discriminator ~= "deletion" then return "only an insertion or a deletion can be accepted or rejected" end
				local keeps_text = (mark.discriminator == "insertion") == (apply.discriminator == "accept suggestion")
				if not keeps_text then add_replaced_range(block, mark.start_byte, mark.end_byte, "") end
				return add_edits(syntax.create_unmark_edits(parts, block, place, mark, parsed_document, keeps_text))
			end
		end
		for _, apply in ipairs(changes) do
			local error_message = plan_change(apply)
			if error_message then return nil, error_message end
		end
		local expected_texts = {}
		--: is(expected_texts, List(ExpectedText))
		local function add_expected_texts(text_blocks)
			--: is(text_blocks, List(TextBlock))
			--: returns()
			for _, text_block in ipairs(text_blocks) do
				local expected_text = describe_expected_text(text_block)
				expected_text.marks = nil
				expected_texts[#expected_texts + 1] = expected_text
			end
		end
		local function add_expected_blocks(text_blocks)
			--: is(text_blocks, List(Block))
			--: returns()
			for _, block in ipairs(text_blocks) do
				local text_block = documents.text_block_from_block(block)
				if text_block then
					if not removed_text_blocks[text_block] then
						local text, replaced_ranges = text_block.text, replaced_ranges_by_block[text_block] or {}
						table.sort(replaced_ranges, function(a, b) return a.from_byte > b.from_byte end)
						for _, replaced_range in ipairs(replaced_ranges) do text = text:sub(1, replaced_range.from_byte) .. replaced_range.text .. text:sub(replaced_range.to_byte + 1) end
						expected_texts[#expected_texts + 1] = { discriminator = get_block_kind(text_block), text = text, marks = not has_changed_marks[text_block] and #text_block.marks or nil, block = text_block }
						-- A new note stands among those of this text where its place is; which one that is matters only if there are others.
						local footnote_blocks = new_footnote_blocks[text_block]
						local footnote_byte = nil
						--: is(footnote_byte, Optional(Number))
						if footnote_blocks then for _, added_mark in ipairs(added_marks) do if added_mark.block == text_block then footnote_byte = added_mark.mark.start_byte end end end
						for _, mark in ipairs(text_block.marks) do
							if footnote_blocks and footnote_byte and mark.start_byte > footnote_byte then
								add_expected_texts(footnote_blocks)
								footnote_blocks = nil
							end
							if mark.discriminator == "footnote" then add_expected_blocks(mark.blocks) else continue end
						end
						if footnote_blocks then add_expected_texts(footnote_blocks) end
					end
				else add_expected_blocks(documents.list_child_blocks(block)) end
				local inserted_blocks = inserted_text_blocks[block]
				if inserted_blocks then add_expected_texts(inserted_blocks) end
			end
		end
		add_expected_texts(text_blocks_at_start)
		add_expected_blocks(parsed_document.blocks)
		return { source_edits = source_edits, expected_texts = expected_texts, added_marks = added_marks, removed_marks = removed_marks }, nil
	end

	local function apply(changes, suggested_replacements, callback)
		--: is(changes, List(documents.DocumentChange)); is(suggested_replacements, Optional(documents.SuggestedReplacements)); is(callback, results.ResultCallback(results.WithDataLosses(Document)))
		--: returns(results.Operation)
		local losses = {}
		--: is(losses, List(results.DataLoss))
		local change_plan, error_message = plan_changes(changes, suggested_replacements, losses)
		if not change_plan then return results.deliver_later(event_loop, callback, results.failed(error_message or "")) end
		local new_parts, apply_error, changed_parts = M.apply_edits(parts, syntax.complete_edits(parts, change_plan.source_edits))
		if not new_parts or not changed_parts then return results.deliver_later(event_loop, callback, results.failed(apply_error or "")) end
		local new_parsed_document, parse_error = syntax.parse(new_parts)
		if not new_parsed_document then return results.deliver_later(event_loop, callback, results.failed("it couldn't be read any more: " .. (parse_error or ""))) end
		local mismatch = find_difference(change_plan.expected_texts, new_parsed_document)
		if mismatch then return results.deliver_later(event_loop, callback, results.failed("it wouldn't mean that here: " .. mismatch)) end
		-- What is read now has the same texts in the same order as what was expected.
		local text_blocks, next_index = documents.list_text_blocks(new_parsed_document.blocks), 1
		for _, expected_text in ipairs(change_plan.expected_texts) do
			local text_block, block = text_blocks[next_index], expected_text.block
			if text_block and text_block.text == expected_text.text then next_index = next_index + 1 end
			if text_block and block and text_block.text == block.text then
				local function has_equal_mark(mark, has_equal_range)
					--: is(mark, Mark); is(has_equal_range, Boolean)
					--: returns(Boolean)
					for _, other_mark in ipairs(text_block.marks) do
						if same_mark(mark, other_mark) and other_mark.start_byte <= mark.start_byte and other_mark.end_byte >= mark.end_byte and (not has_equal_range or other_mark.start_byte == mark.start_byte and other_mark.end_byte == mark.end_byte) then return true end
					end
					return false
				end
				for _, added_mark in ipairs(change_plan.added_marks) do
					if added_mark.block == block and not has_equal_mark(added_mark.mark, false) then return results.deliver_later(event_loop, callback, results.failed("it wouldn't mean that here: the mark isn't read as one")) end
				end
				for _, removed_mark in ipairs(change_plan.removed_marks) do
					-- One at a place can have others there.
					if removed_mark.block == block and removed_mark.mark.start_byte < removed_mark.mark.end_byte and has_equal_mark(removed_mark.mark, true) then return results.deliver_later(event_loop, callback, results.failed("it wouldn't mean that here: the mark is still there")) end
				end
			end
		end
		return mapped_content.pack_parts(new_parts, changed_parts, function(packed_content)
			if packed_content.discriminator ~= "done" then return callback(packed_content) end
			callback(results.success_with_data_losses(M.create_document(event_loop, format, syntax, { content = packed_content.value, part_texts = new_parts, parsed_document = new_parsed_document, pack_parts = mapped_content.pack_parts, add_format_functions = mapped_content.add_format_functions, is_text = mapped_content.is_text }), losses))
		end)
	end

	local document = { format = format, content = mapped_content.content, title = parsed_document.title, author_names = parsed_document.author_names, blocks = parsed_document.blocks, create_changed_document = function(changes, callback) return apply(changes, nil, callback) end,
		suggest_changes = syntax.create_suggestion_edits and function(suggested_replacements, callback)
			--: is(suggested_replacements, documents.SuggestedReplacements)
			local changes = {}
			--: is(changes, List(documents.DocumentChange))
			for i, replacement in ipairs(suggested_replacements.text_replacements) do changes[i] = replacement end
			return apply(changes, suggested_replacements, callback)
		end or nil, read_embedded_image = nil, find_source_range = mapped_content.is_text and function(passage, callback)
			--: is(passage, documents.Passage)
			local place, range_error = parsed_document.text_places[passage.block], documents.find_range_error(passage.block, passage.start_byte, passage.end_byte)
			if not place or range_error then return results.deliver_later(event_loop, callback, results.failed(range_error or foreign_part_message)) end
			local source_segments = M.list_source_segments(place, passage.start_byte, passage.end_byte)
			local first_segment, last_segment = source_segments[1], source_segments[#source_segments]
			local source_range = { start_byte = 0, end_byte = 0 }
			--: is(source_range, documents.SourceRange)
			if first_segment and last_segment then
				source_range.start_byte, source_range.end_byte = first_segment.source_start_byte, last_segment.source_end_byte
				return results.deliver_later(event_loop, callback, results.success(source_range))
			end
			local source_byte = M.find_source_position(place, passage.start_byte) or place.insertion_byte
			if not source_byte then return results.deliver_later(event_loop, callback, results.failed("this has no place of its own")) end
			source_range.start_byte, source_range.end_byte = source_byte, source_byte
			return results.deliver_later(event_loop, callback, results.success(source_range))
		end or nil, link_targets = nil }
	--: is(document, Document)
	mapped_content.add_format_functions(document, parsed_document)
	return document
end

--: TextEnd = { source_end_byte = Number, block = TextBlock }

-- Finds the first text block at or after the target of each link.
-- resolve_destination(part_index, destination): Returns the part that a link in this part leads to, and the ID in it, or nil for its
-- beginning. Returns nil if it leads elsewhere.
function M.find_link_targets(parsed_document, resolve_destination)
	--: is(parsed_document, ParsedDocument); is(resolve_destination, Function({ Number, String }, { Optional(Number), Optional(String) }))
	--: returns(List(documents.LinkTarget))
	local link_targets, text_ends_by_part = {}, {} --: is(link_targets, List(documents.LinkTarget)); is(text_ends_by_part, Map(Number, List(TextEnd)))
	local text_blocks = documents.list_text_blocks(parsed_document.blocks)
	for _, block in ipairs(text_blocks) do
		local place = parsed_document.text_places[block]
		local last_segment = place and place.source_segments[#place.source_segments]
		local source_end_byte = last_segment and last_segment.source_end_byte or place and place.insertion_byte
		if place and source_end_byte then
			local text_ends = text_ends_by_part[place.part_index] or {}
			local text_end = { source_end_byte = source_end_byte, block = block } --: is(text_end, TextEnd)
			text_ends[#text_ends + 1] = text_end
			text_ends_by_part[place.part_index] = text_ends
		end
	end
	for _, text_ends in pairs(text_ends_by_part) do table.sort(text_ends, function(a, b) return a.source_end_byte < b.source_end_byte end) end
	for _, block in ipairs(text_blocks) do for _, mark in ipairs(block.marks) do
		local text_place = parsed_document.text_places[block]
		if mark.discriminator ~= "link" or not text_place or mark.destination:find("^%a[%w+.-]*:") then continue end
		local part_index, name = resolve_destination(text_place.part_index, mark.destination)
		local id_positions = part_index and parsed_document.id_positions[part_index]
		local target_byte = name and id_positions and id_positions[name] or not name and 0 or nil
		local text_ends = part_index and text_ends_by_part[part_index]
		if not target_byte or not text_ends then continue end
		-- The first that isn't over there yet.
		local low_index, high_index = 1, #text_ends
		while low_index < high_index do
			local middle_index = math.floor((low_index + high_index) / 2)
			local text_end = text_ends[middle_index]
			if text_end and text_end.source_end_byte < target_byte then low_index = middle_index + 1 else high_index = middle_index end
		end
		local target_end = text_ends[low_index]
		if target_end then link_targets[#link_targets + 1] = { link = mark, block = target_end.block } end
	end end
	return link_targets
end

-- A resolve_destination for documents with one part: supports links such as "#id".
function M.resolve_fragment(part_index, destination)
	--: is(part_index, Number); is(destination, String)
	--: returns(Optional(Number), Optional(String))
	local name = destination:match("^#(.+)$")
	if not name then return nil, nil end
	return part_index, percent.decode(name)
end
-- Creates the PackParts of a format whose content is its only part.
-- serialize_mark(report_data_loss): the markup for the mark in the format of the document. format_name: for the message if the format has none.
function M.create_edits_for_serialized_mark(parts, block, place, mark, parsed_document, format_name, serialize_mark)
	--: is(parts, List(String)); is(block, documents.TextBlock); is(place, TextPlace); is(mark, documents.InlineMark); is(parsed_document, ParsedDocument); is(format_name, String)
	--: is(serialize_mark, Function({ nested_markup.DataLossCallback }, { Optional(nested_markup.MarkMarkup) }))
	--: returns(Optional(List(SourceEdit)), Optional(String))
	local data_loss_message = nil
	--: is(data_loss_message, Optional(String))
	local function report_data_loss(lost_item, reason) data_loss_message = data_loss_message or lost_item .. ": " .. reason end
	--: is(report_data_loss, nested_markup.DataLossCallback)
	local mark_markup = serialize_mark(report_data_loss)
	if not mark_markup or data_loss_message then return nil, data_loss_message or format_name .. " has nothing for this" end
	local replacement = mark_markup.replacement
	if replacement then return M.create_replacing_edits(parts, block, place, mark, parsed_document, mark_markup.opening .. replacement .. mark_markup.closing) end
	return M.create_wrapping_edits(parts, block, place, mark, parsed_document, mark_markup.opening, mark_markup.closing)
end

-- The function that a parser of a format with one text file hands out, which returns the document with its ParsedDocument, or nil, nil and why the text can't be read.
function M.create_parse_function_for_single_text_file(event_loop, format, document_syntax)
	--: is(event_loop, results.EventLoop); is(format, documents.DocumentFormat); is(document_syntax, DocumentSyntax)
	--: returns(Function({ String, Optional(Function({}, {})) }, { Optional(documents.Document), Optional(ParsedDocument), Optional(String) }))
	return function(text, pause_if_slice_is_over)
		--: is(text, String); is(pause_if_slice_is_over, Optional(Function({}, {})))
		local parsed_document, error_message = document_syntax.parse({ text }, pause_if_slice_is_over)
		if not parsed_document then return nil, nil, error_message end
		return M.create_document(event_loop, format, document_syntax, { content = text, part_texts = { text }, parsed_document = parsed_document, pack_parts = M.pack_text(event_loop), add_format_functions = function() end, is_text = true }), parsed_document, nil
	end
end

function M.pack_text(event_loop)
	--: is(event_loop, results.EventLoop)
	--: returns(PackParts)
	return function(parts, _, callback) return results.deliver_later(event_loop, callback, results.success(parts[1] or "")) end
end

M.DocumentSyntax = DocumentSyntax

return M
