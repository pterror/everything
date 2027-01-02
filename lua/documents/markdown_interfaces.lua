-- The interfaces for reading and writing Markdown. An object of them reads or writes one kind of Markdown, such as that of Obsidian:
-- documents.markdown creates them for a MarkdownSyntax.
local documents = require("documents.document")
local nested_markup = require("documents.nested_markup")
--: local source_mapped_document = require("documents.source_mapped_document")

local MarkdownParser = {} --: is_interface(MarkdownParser)
-- Returns a Document that can be changed in place, and where its blocks and marks are in the text. Returns nil, nil and the reason if the
-- text can't be parsed.
-- pause_if_slice_is_over: Called regularly, if it's given, so that a long text can be parsed in slices.
function MarkdownParser.parse_markdown(markdown_text, pause_if_slice_is_over)
	--: is(markdown_text, String); is(pause_if_slice_is_over, Optional(Function({}, {})))
	--: returns(Optional(documents.Document), Optional(source_mapped_document.ParsedDocument), Optional(String))
end

local MarkdownSerializer = {} --: is_interface(MarkdownSerializer)
-- Footnotes are numbered from first_footnote_number.
function MarkdownSerializer.serialize_blocks_as_markdown(blocks, report_data_loss, first_footnote_number)
	--: is(blocks, List(documents.DocumentBlock)); is(report_data_loss, nested_markup.DataLossCallback); is(first_footnote_number, Number)
	--: returns(String)
end

-- For options of constructors that read and write the same kind of Markdown.
--: MarkdownParserAndSerializer = { markdown_parser = MarkdownParser, markdown_serializer = MarkdownSerializer }
--: is_data_type(MarkdownParserAndSerializer)

return { MarkdownParser = MarkdownParser, MarkdownSerializer = MarkdownSerializer }
