-- Creates the readers for the formats of documents that this program shows formatted.
local asciidoc = require("documents.asciidoc")
local character_cards = require("character_cards.card")
local chat_markdown = require("documents.chat_markdown")
local document_formats = require("pdog.document_formats")
local documents = require("documents.document")
local docx = require("documents.docx")
local epub = require("documents.epub")
local html = require("documents.html")
local html_serializers = require("documents.html_serializer")
local markdown = require("documents.markdown")
local markup_parsers_and_serializers = require("pdog.startup.markup_parsers_and_serializers")
local markdown_from_card = require("character_cards.markdown_from_card")
local odt = require("documents.odt")
local org = require("documents.org")
local restructuredtext = require("documents.restructuredtext")
local results = require("results")
local rtf = require("documents.rtf")
local sliced_computations = require("pdog.startup.sliced_computations")
local zip_format = require("files.formats.zip")

local M = {}

-- Returns a reader for PNG and JSON files with a character card, which reads the card as Markdown.
local function create_character_card_reader(event_loop, chat_markdown_reader)
	--: is(event_loop, results.EventLoop); is(chat_markdown_reader, documents.DocumentReader)
	--: returns(documents.DocumentReader)
	return { supported_formats = chat_markdown_reader.supported_formats, read_document = function(serialized_document, callback)
		local character_card, error_message = character_cards.read(serialized_document.content)
		if not character_card then return results.deliver_later(event_loop, callback, results.failed(error_message or "No character card.")) end
		return chat_markdown_reader.read_document({ content = markdown_from_card.markdown(character_card), format = serialized_document.format }, callback)
	end }
end

-- Returns the readers by the ids of documents.formats.
function M.create_document_readers(html_serializer, zip_dependencies)
	--: is(html_serializer, html_serializers.HtmlSerializer); is(zip_dependencies, zip_format.ZipFormatDependencies)
	--: returns(Map(String, document_formats.DocumentReaderWithFormat))
	local run_in_slices = sliced_computations.create_run_in_slices(zip_dependencies)
	local function create_markdown_reader(markdown_syntax)
		--: is(markdown_syntax, markdown.MarkdownSyntax)
		--: returns(documents.DocumentReader)
		return markdown.create_reader(markup_parsers_and_serializers.create_markdown_parser(html_serializer, zip_dependencies, markdown_syntax), run_in_slices)
	end
	local html_document_syntax, chat_markdown_reader = html.create_html_document_syntax(html_serializer), chat_markdown.create_reader(create_markdown_reader(chat_markdown.create_chat_markdown_syntax()))
	local readers_by_format_id = {
		markdown = { reader_for_document_format = create_markdown_reader(markdown.default_syntax), document_format = markdown.FORMAT }, html = { reader_for_document_format = html.create_reader(html_document_syntax, zip_dependencies, run_in_slices), document_format = html.FORMAT },
		org = { reader_for_document_format = org.create_reader(markup_parsers_and_serializers.create_org_parser(zip_dependencies), run_in_slices), document_format = org.FORMAT }, docx = { reader_for_document_format = docx.create_reader(zip_dependencies, run_in_slices), document_format = docx.FORMAT },
		epub = { reader_for_document_format = epub.create_reader(html_document_syntax, zip_dependencies, run_in_slices), document_format = epub.FORMAT }, odt = { reader_for_document_format = odt.create_reader(zip_dependencies, run_in_slices), document_format = odt.FORMAT },
		rtf = { reader_for_document_format = rtf.create_reader(zip_dependencies, run_in_slices), document_format = rtf.FORMAT },
		rst = { reader_for_document_format = restructuredtext.create_reader(zip_dependencies, run_in_slices), document_format = restructuredtext.FORMAT },
		asciidoc = { reader_for_document_format = asciidoc.create_reader(zip_dependencies, run_in_slices), document_format = asciidoc.FORMAT },
		chat_markdown = { reader_for_document_format = chat_markdown_reader, document_format = chat_markdown.FORMAT },
		character_card = { reader_for_document_format = create_character_card_reader(zip_dependencies, chat_markdown_reader), document_format = chat_markdown.FORMAT },
	}
	--: is(readers_by_format_id, Map(String, document_formats.DocumentReaderWithFormat))
	return readers_by_format_id
end

return M
