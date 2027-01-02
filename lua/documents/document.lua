-- The parts of a document that is read from a file or written to one: blocks such as paragraphs, lists and tables, whose texts have marks
-- such as links. Also the interfaces to read, change and write documents, and functions for the texts of any document.
--
-- Byte offsets in a text begin at 0, and end_byte is exclusive.
local search_folding = require("unicode.search_folding")
local results = require("results")

local M = {}

-- name: Shown to the user, and identifies the format.
-- file_extension: Without the dot.
--: DocumentFormat = { name = String, file_extension = String }
-- "spoken" is direct speech, including its quotation marks.
--: InlineStyle = OneOf("emphasized", "strong", "struck", "underlined", "raised", "lowered", "highlighted", "spoken")
--: FormulaNotation = OneOf("TeX", "MathML", "Office")
-- The types whose names contain "With" have parameters for what they contain: D is the type of a link's destination, B that of the blocks,
-- and K that of the marks. A library user can add kinds of blocks and marks with a OneOf of their own:
--   --: function ChartBlock(D) return { discriminator = "chart", caption_blocks = List(BlockOrChart(D)) } end
--   --: function BlockOrChart(D) return OneOf(documents.ParagraphBlockWithMarks(documents.InlineMarkWithDestination(D)), ChartBlock(D)) end
-- Functions that only support the kinds below take a BuiltInDocumentBlock or a BuiltInInlineMark, so passing them another kind is a type
-- error.
--
-- A mark describes the bytes from start_byte to end_byte of a block's text. If both are the same, it's at a position between two
-- characters, and nothing of it is in the text.
--: MarkedTextRange = { start_byte = Number, end_byte = Number }
--: StyleMark = { discriminator = "style", start_byte = Number, end_byte = Number, text_style = InlineStyle }
-- Code within a line of text.
--: CodeMark = { discriminator = "code", start_byte = Number, end_byte = Number }
-- destination: The URL or path as in the source.
--: function LinkMarkWithDestination(D) return { discriminator = "link", start_byte = Number, end_byte = Number, destination = D, title = Optional(results.Content(String)) } end
-- The text of the mark is the alternative text of the image.
-- destination: The URL or path as in the source.
-- html_width, html_height: The size at which the document wants the image to be shown, as in the attributes of HTML: "128" for CSS pixels
-- or "50%". nil if the document has none.
--: ImageMark = { discriminator = "image", start_byte = Number, end_byte = Number, destination = results.Content(String), title = Optional(results.Content(String)), html_width = Optional(String), html_height = Optional(String) }
-- source: The formula in its notation.
-- is_display: It's on a line of its own.
--: FormulaMark = { discriminator = "formula", start_byte = Number, end_byte = Number, notation = FormulaNotation, source = results.Content(String), is_display = Boolean }
--: function FootnoteMarkWithBlocks(B) return { discriminator = "footnote", start_byte = Number, end_byte = Number, blocks = List(B) } end
-- prefix, suffix: What the citation says before and after the source, such as "see" or "p. 3".
--: CitedSource = { key = results.Content(String), prefix = results.Content(String), suffix = results.Content(String) }
--: CitationMark = { discriminator = "citation", start_byte = Number, end_byte = Number, cited_sources = List(CitedSource) }
-- Suggested changes that are neither accepted nor rejected. The text has both the inserted and the deleted part.
-- author_name, suggested_at_unix_seconds: nil if the document doesn't say.
--: InsertionMark = { discriminator = "insertion", start_byte = Number, end_byte = Number, author_name = Optional(results.Content(String)), suggested_at_unix_seconds = Optional(Number) }
--: DeletionMark = { discriminator = "deletion", start_byte = Number, end_byte = Number, author_name = Optional(results.Content(String)), suggested_at_unix_seconds = Optional(Number) }
--: CommentMark = { discriminator = "comment", start_byte = Number, end_byte = Number, author_name = Optional(results.Content(String)), text = results.Content(String) }
-- name: Without the character that marks it as a tag. The text of the mark is the tag as written.
--: TagMark = { discriminator = "tag", start_byte = Number, end_byte = Number, name = results.Content(String) }
-- Content from another place that is shown here, such as a part of another document. The text of the mark is what is shown if that isn't
-- possible.
--: EmbedMark = { discriminator = "embed", start_byte = Number, end_byte = Number, destination = results.Content(String) }
-- The text of the mark is shown where the source has a placeholder.
-- placeholder: As in the source. Copying the text copies this.
--: PlaceholderMark = { discriminator = "placeholder", start_byte = Number, end_byte = Number, placeholder = results.Content(String) }
-- Something that the reader doesn't support.
-- description: Shown to the user.
--: UnknownMark = { discriminator = "unknown", start_byte = Number, end_byte = Number, description = results.Content(String) }
--: function BuiltInInlineMark(D, B) return OneOf(StyleMark, CodeMark, LinkMarkWithDestination(D), ImageMark, FormulaMark, FootnoteMarkWithBlocks(B), CitationMark, InsertionMark, DeletionMark, CommentMark, TagMark, EmbedMark, PlaceholderMark, UnknownMark) end
--: extends(StyleMark, MarkedTextRange)
--: extends(CodeMark, MarkedTextRange)
--: extends(LinkMarkWithDestination(D), MarkedTextRange)
--: extends(ImageMark, MarkedTextRange)
--: extends(FormulaMark, MarkedTextRange)
--: extends(FootnoteMarkWithBlocks(B), MarkedTextRange)
--: extends(CitationMark, MarkedTextRange)
--: extends(InsertionMark, MarkedTextRange)
--: extends(DeletionMark, MarkedTextRange)
--: extends(CommentMark, MarkedTextRange)
--: extends(TagMark, MarkedTextRange)
--: extends(EmbedMark, MarkedTextRange)
--: extends(PlaceholderMark, MarkedTextRange)
--: extends(UnknownMark, MarkedTextRange)
--: function ParagraphBlockWithMarks(K) return { discriminator = "paragraph", text = results.Content(String), marks = List(K) } end
-- level: 1 is the highest.
-- name: What links within the document use as their target.
--: function HeadingBlockWithMarks(K) return { discriminator = "heading", text = results.Content(String), marks = List(K), level = Number, name = Optional(String) } end
-- language: nil if the document doesn't say.
--: function CodeBlockWithMarks(K) return { discriminator = "code", text = results.Content(String), marks = List(K), language = Optional(String) } end
-- is_checked: nil if the item has no checkbox.
--: function ListItemWithBlocks(B) return { blocks = List(B), is_checked = Optional(Boolean) } end
--: function ListBlockWithBlocks(B) return { discriminator = "list", items = List(ListItemWithBlocks(B)), is_ordered = Boolean, first_item_number = Number } end
--: function QuoteBlockWithBlocks(B) return { discriminator = "quote", blocks = List(B) } end
-- group_role: Shown to the user, such as "footer". A group "details" is collapsed until the user expands it, except for a group "summary"
-- at its beginning.
--: function GroupBlockWithBlocks(B) return { discriminator = "group", group_role = results.Content(String), blocks = List(B) } end
-- align: "left", "center" or "right", or nil if the document doesn't say.
--: function DocumentTableCellWithBlocks(B) return { blocks = List(B), is_header = Boolean, align = Optional(String), column_span = Number, row_span = Number } end
--: function TableBlockWithBlocks(B) return { discriminator = "table", rows = List(List(DocumentTableCellWithBlocks(B))) } end
--: ThematicBreakBlock = { discriminator = "thematic break" }
-- Something that the reader doesn't support.
-- description: Shown to the user.
--: UnknownBlock = { discriminator = "unknown", description = results.Content(String) }
--: function BuiltInDocumentBlock(B, K) return OneOf(ParagraphBlockWithMarks(K), HeadingBlockWithMarks(K), CodeBlockWithMarks(K), ListBlockWithBlocks(B), QuoteBlockWithBlocks(B), GroupBlockWithBlocks(B), TableBlockWithBlocks(B), ThematicBreakBlock, UnknownBlock) end
--: function InlineMarkWithDestination(D) return BuiltInInlineMark(D, DocumentBlockWithDestination(D)) end
--: function DocumentBlockWithDestination(D) return BuiltInDocumentBlock(DocumentBlockWithDestination(D), InlineMarkWithDestination(D)) end
-- What readers return and writers take: the destination of a link is as in the source.
--: InlineMark = InlineMarkWithDestination(results.Content(String))
--: DocumentBlock = DocumentBlockWithDestination(results.Content(String))
--: LinkMark = LinkMarkWithDestination(results.Content(String))
--: FootnoteMark = FootnoteMarkWithBlocks(DocumentBlock)
--: ParagraphBlock = ParagraphBlockWithMarks(InlineMark)
--: HeadingBlock = HeadingBlockWithMarks(InlineMark)
--: CodeBlock = CodeBlockWithMarks(InlineMark)
--: TextBlock = OneOf(ParagraphBlock, HeadingBlock, CodeBlock)
--: ListItem = ListItemWithBlocks(DocumentBlock)
--: ListBlock = ListBlockWithBlocks(DocumentBlock)
--: QuoteBlock = QuoteBlockWithBlocks(DocumentBlock)
--: GroupBlock = GroupBlockWithBlocks(DocumentBlock)
--: DocumentTableCell = DocumentTableCellWithBlocks(DocumentBlock)
--: TableBlock = TableBlockWithBlocks(DocumentBlock)
--: Passage = { block = TextBlock, start_byte = Number, end_byte = Number }
-- A part of the content of a document.
--: SourceRange = { start_byte = Number, end_byte = Number }
-- A link to a place in the same document.
-- block: The first block with a text at or after this place.
--: LinkTarget = { link = LinkMark, block = TextBlock }
-- All changes refer to the document as it is before any of them, and their blocks and marks have to be those of this Document.
--
-- replacement_text replaces the bytes from start_byte to end_byte. It gets the style of the first character that it replaces, or of the character
-- before it if it replaces none. Marks at a position, such as footnotes, are kept.
--: ReplaceTextChange = { discriminator = "replace text", block = TextBlock, start_byte = Number, end_byte = Number, replacement_text = results.Content(String) }
--: AddMarkChange = { discriminator = "add mark", block = TextBlock, mark = InlineMark }
-- Removes the mark, but not its text.
--: RemoveMarkChange = { discriminator = "remove mark", block = TextBlock, mark = InlineMark }
--: RemoveBlockChange = { discriminator = "remove block", block = DocumentBlock }
-- previous_block: The new blocks follow this one. nil inserts them at the beginning.
--: InsertBlocksChange = { discriminator = "insert blocks", previous_block = Optional(DocumentBlock), blocks = List(DocumentBlock) }
-- mark: An insertion or a deletion.
--: AcceptSuggestionChange = { discriminator = "accept suggestion", block = TextBlock, mark = InlineMark }
--: RejectSuggestionChange = { discriminator = "reject suggestion", block = TextBlock, mark = InlineMark }
--: DocumentChange = OneOf(ReplaceTextChange, AddMarkChange, RemoveMarkChange, RemoveBlockChange, InsertBlocksChange, AcceptSuggestionChange, RejectSuggestionChange)
--: SuggestedReplacements = { author_name = String, suggested_at_unix_seconds = Optional(Number), text_replacements = List(ReplaceTextChange) }
-- A document that was read from `content`. It's immutable: a change creates another Document, and nothing is written to the file.
--
-- create_changed_document(changes, callback): Applies all of them or none. Everything else stays as it is, byte for byte if the content is text. The
-- data losses are those that nobody asked for, such as the style of a part of a word. nil if the document can't be changed in place, only
-- be written anew by a DocumentWriter.
-- suggest_changes(suggested_replacements, callback): Adds the replacements as suggestions, which can be accepted or rejected. The old text
-- stays, and the new text follows it. nil if the format doesn't support suggestions.
-- read_embedded_image(image, callback): Reads the bytes of an image that is in the document. nil if the reader can't do this.
-- find_source_range(passage, callback): Finds the passage in `content`. nil if `content` isn't text.
-- link_targets: nil if the reader can't determine them.
local Document = {} --: is_interface(Document)
Document.format = {} --: is_interface_field(Document.format, DocumentFormat)
Document.content = {} --: is_interface_field(Document.content, results.Content(String))
Document.title = {} --: is_interface_field(Document.title, Optional(results.Content(String)))
Document.author_names = {} --: is_interface_field(Document.author_names, List(results.Content(String)))
Document.blocks = {} --: is_interface_field(Document.blocks, List(DocumentBlock))
Document.create_changed_document = {} --: is_interface_field(Document.create_changed_document, Optional(Function({ List(DocumentChange), results.ResultCallback(results.WithDataLosses(Document)) }, { results.Operation })))
Document.suggest_changes = {} --: is_interface_field(Document.suggest_changes, Optional(Function({ SuggestedReplacements, results.ResultCallback(results.WithDataLosses(Document)) }, { results.Operation })))
Document.read_embedded_image = {} --: is_interface_field(Document.read_embedded_image, Optional(Function({ ImageMark, results.ResultCallback(results.Content(String)) }, { results.Operation })))
Document.find_source_range = {} --: is_interface_field(Document.find_source_range, Optional(Function({ Passage, results.ResultCallback(SourceRange) }, { results.Operation })))
Document.link_targets = {} --: is_interface_field(Document.link_targets, Optional(List(LinkTarget)))
--: SerializedDocument = { content = results.Content(String), format = DocumentFormat }
-- read_document(serialized_document, callback): Reads a document. The data losses are what the Document doesn't have of the original. Fails
-- if the content doesn't have this format.
local DocumentReader = {} --: is_interface(DocumentReader)
DocumentReader.supported_formats = {} --: is_interface_field(DocumentReader.supported_formats, List(DocumentFormat))
function DocumentReader.read_document(serialized_document, on_document_reader_read_document_result)
	--: is(serialized_document, SerializedDocument)
	--: is(on_document_reader_read_document_result, results.ResultCallback(results.WithDataLosses(Document)))
	--: returns(results.Operation)
end
--: NewDocument = { format = DocumentFormat, title = Optional(results.Content(String)), blocks = List(DocumentBlock) }
-- write_document(new_document, callback): Creates the content of a new file. The data losses are what the format can't express.
local DocumentWriter = {} --: is_interface(DocumentWriter)
DocumentWriter.supported_formats = {} --: is_interface_field(DocumentWriter.supported_formats, List(DocumentFormat))
function DocumentWriter.write_document(new_document, on_document_writer_write_document_result)
	--: is(new_document, NewDocument)
	--: is(on_document_writer_write_document_result, results.ResultCallback(results.WithDataLosses(results.Content(String))))
	--: returns(results.Operation)
end

-- Returns the block if it has a text of its own, otherwise nil.
function M.text_block_from_block(block)
	--: is(block, DocumentBlock)
	--: returns(Optional(TextBlock))
	if block.discriminator == "paragraph" then return block elseif block.discriminator == "heading" then return block elseif block.discriminator == "code" then return block else return nil end
end

-- Returns the blocks directly in a list, table, quote or group. Footnotes aren't included.
function M.list_child_blocks(block)
	--: is(block, DocumentBlock)
	--: returns(List(DocumentBlock))
	local child_blocks = {}
	--: is(child_blocks, List(DocumentBlock))
	if block.discriminator == "quote" then return block.blocks
	elseif block.discriminator == "group" then return block.blocks
	elseif block.discriminator == "list" then
		for _, item in ipairs(block.items) do for _, child_block in ipairs(item.blocks) do child_blocks[#child_blocks + 1] = child_block end end
	elseif block.discriminator == "table" then
		for _, row in ipairs(block.rows) do for _, cell in ipairs(row) do for _, child_block in ipairs(cell.blocks) do child_blocks[#child_blocks + 1] = child_block end end end
	else return child_blocks end
	return child_blocks
end

-- Returns all blocks with a text in document order, including those in lists, tables and footnotes.
function M.list_text_blocks(blocks)
	--: is(blocks, List(DocumentBlock))
	--: returns(List(TextBlock))
	local text_blocks = {}
	--: is(text_blocks, List(TextBlock))
	local function add_text_blocks(child_blocks)
		--: is(child_blocks, List(DocumentBlock))
		--: returns()
		for _, block in ipairs(child_blocks) do
			local text_block = M.text_block_from_block(block)
			if text_block then
				text_blocks[#text_blocks + 1] = text_block
				for _, mark in ipairs(text_block.marks) do if mark.discriminator == "footnote" then add_text_blocks(mark.blocks) else continue end end
			else add_text_blocks(M.list_child_blocks(block)) end
		end
	end
	add_text_blocks(blocks)
	return text_blocks
end

-- Returns the text blocks of a footnote. For any other mark, returns an empty list.
function M.list_footnote_text_blocks(mark)
	--: is(mark, InlineMark)
	--: returns(List(TextBlock))
	if mark.discriminator == "footnote" then return M.list_text_blocks(mark.blocks) else return {} end
end

-- Returns the texts without their marks, one text block per line.
function M.plain_text_from_blocks(blocks)
	--: is(blocks, List(DocumentBlock))
	--: returns(String)
	local lines = {}
	--: is(lines, List(String))
	for _, block in ipairs(M.list_text_blocks(blocks)) do lines[#lines + 1] = block.text end
	return table.concat(lines, "\n")
end

-- Returns the text of the block as if all suggestions in it were accepted.
function M.get_text_with_suggestions_accepted(block)
	--: is(block, TextBlock)
	--: returns(String)
	local text, deleted_ranges = block.text, {}
	--: is(deleted_ranges, List(SourceRange))
	for _, mark in ipairs(block.marks) do if mark.discriminator == "deletion" then deleted_ranges[#deleted_ranges + 1] = { start_byte = mark.start_byte, end_byte = mark.end_byte } else continue end end
	table.sort(deleted_ranges, function(a, b) return a.start_byte > b.start_byte end)
	for _, deleted_range in ipairs(deleted_ranges) do text = text:sub(1, deleted_range.start_byte) .. text:sub(deleted_range.end_byte + 1) end
	return text
end

-- Returns the position of the first byte of each code point, from 1, and the position after the last one.
local function list_code_point_starts(text)
	--: is(text, String)
	--: returns(List(Number))
	local start_positions = {}
	--: is(start_positions, List(Number))
	for position in text:gmatch("()[^\128-\191]") do if type(position) == "number" then start_positions[#start_positions + 1] = position end end
	start_positions[#start_positions + 1] = #text + 1
	return start_positions
end

-- Finds all occurrences of a text. An occurrence is always within one block.
-- ignores_case: Also ignore accents and the width of characters, as in unicode.search_folding.
function M.list_matching_passages(blocks, searched_text, ignores_case)
	--: is(blocks, List(DocumentBlock)); is(searched_text, String); is(ignores_case, Boolean)
	--: returns(List(Passage))
	local passages = {}
	--: is(passages, List(Passage))
	if ignores_case then searched_text = search_folding.fold_for_search(searched_text) end
	if searched_text == "" then return passages end
	for _, block in ipairs(M.list_text_blocks(blocks)) do
		local text = block.text
		if not ignores_case then
			local first_position, last_position = text:find(searched_text, 1, true)
			while first_position and last_position do
				passages[#passages + 1] = { block = block, start_byte = first_position - 1, end_byte = last_position }
				first_position, last_position = text:find(searched_text, last_position + 1, true)
			end
		elseif search_folding.fold_for_search(text):find(searched_text, 1, true) then
			-- Folding changes lengths, so each code point is folded separately to know where it came from. A code point that is folded to
			-- nothing belongs to the previous one.
			local start_positions, folded_code_points, code_point_by_folded_position, folded_length = list_code_point_starts(text), {}, {}, 0
			--: is(folded_code_points, List(String)); is(code_point_by_folded_position, Map(Number, Number))
			for i = 1, #start_positions - 1 do
				local folded_code_point = search_folding.fold_for_search(text:sub(start_positions[i] or 1, (start_positions[i + 1] or 1) - 1))
				folded_code_points[i] = folded_code_point
				for k = 1, #folded_code_point do code_point_by_folded_position[folded_length + k] = i end
				folded_length = folded_length + #folded_code_point
			end
			local folded_text = table.concat(folded_code_points)
			local first_position, last_position = folded_text:find(searched_text, 1, true)
			while first_position and last_position do
				local first_code_point, next_code_point = code_point_by_folded_position[first_position] or 1, (code_point_by_folded_position[last_position] or 1) + 1
				while folded_code_points[next_code_point] == "" do next_code_point = next_code_point + 1 end
				passages[#passages + 1] = { block = block, start_byte = (start_positions[first_code_point] or 1) - 1, end_byte = (start_positions[next_code_point] or 1) - 1 }
				first_position, last_position = folded_text:find(searched_text, last_position + 1, true)
			end
		end
	end
	return passages
end

local TYPE_LABELS = { style = "look", image = "picture", footnote = "note", embed = "embedded", placeholder = "substituted", ["thematic break"] = "line" } --: is(TYPE_LABELS, Map(String, String))

function M.get_type_label(discriminator)
	--: is(discriminator, String)
	--: returns(String)
	return TYPE_LABELS[discriminator] or discriminator
end

-- Returns why the range isn't a part of the block's text, or nil if it is.
function M.find_range_error(block, start_byte, end_byte)
	--: is(block, TextBlock); is(start_byte, Number); is(end_byte, Number)
	--: returns(Optional(String))
	local text = block.text
	if start_byte < 0 or end_byte < start_byte or end_byte > #text or start_byte % 1 ~= 0 or end_byte % 1 ~= 0 then return ("there is no part of this text from %s to %s"):format(start_byte, end_byte) end
	for _, byte_offset in ipairs({ start_byte, end_byte }) do
		local byte = text:byte(byte_offset + 1) or 0
		if byte >= 128 and byte < 192 then return ("byte %d is in the middle of a letter"):format(byte_offset) end
	end
	return nil
end

-- Creates a reader that supports the formats of all these readers. If several readers support a format, the first one reads it.
function M.create_combined_reader(event_loop, readers)
	--: is(event_loop, results.EventLoop); is(readers, List(DocumentReader))
	--: returns(DocumentReader)
	local formats, reader_by_format_name = {}, {}
	--: is(formats, List(DocumentFormat)); is(reader_by_format_name, Map(String, DocumentReader))
	for _, reader in ipairs(readers) do
		for _, format in ipairs(reader.supported_formats) do
			if not reader_by_format_name[format.name] then formats[#formats + 1], reader_by_format_name[format.name] = format, reader end
		end
	end
	return { supported_formats = formats, read_document = function(serialized_document, callback)
		local reader = reader_by_format_name[serialized_document.format.name]
		if not reader then return results.deliver_later(event_loop, callback, results.failed(serialized_document.format.name .. " isn't supported")) end
		return reader.read_document(serialized_document, callback)
	end }
end

function M.find_format_by_name(formats, name)
	--: is(formats, List(DocumentFormat)); is(name, String)
	--: returns(Optional(DocumentFormat))
	for _, format in ipairs(formats) do if format.name == name then return format end end
	return nil
end

M.Document, M.DocumentReader, M.DocumentWriter = Document, DocumentReader, DocumentWriter
M.document_interface_function_effects = {
	[Document.create_changed_document] = { changes_nothing_observable = true },
	[Document.suggest_changes] = { changes_nothing_observable = true },
	[Document.read_embedded_image] = { changes_nothing_observable = true },
	[Document.find_source_range] = { changes_nothing_observable = true },
	[DocumentReader.read_document] = { changes_nothing_observable = true },
	[DocumentWriter.write_document] = { changes_nothing_observable = true },
}
--: is(M.document_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
