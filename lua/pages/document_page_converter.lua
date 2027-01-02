-- The interface for converting documents (documents.document) to pages.
local documents = require("documents.document")
local dom_tree = require("pages.dom_tree")
local syntax = require("documents.syntax")

local M = {}

-- get_syntax_tree: returns nil if the code can't be highlighted, or not yet.
-- get_image_replacement: without it, all images are shown.
-- pause_page_conversion: called regularly.
--: DocumentPageOptions = { pause_page_conversion = Optional(Function({}, {})), get_syntax_tree = Function({ documents.CodeBlock }, { Optional(syntax.SyntaxNode) }), get_image_replacement = Optional(GetImageReplacement) }
--: is_data_type(DocumentPageOptions)

-- Gets the address of an image. Returns what to show instead of it, or nil to show the image.
--: GetImageReplacement = Function({ String }, { Optional(ImageReplacementLink) })

-- label: comes after the text alternative of the image. target_url: without it, the replacement is plain text.
--: ImageReplacementLink = { label = String, target_url = Optional(String) }

-- Colors as CSS colors, font families as CSS font-family values.
-- is_embedded: the document is shown inside something else, such as a table cell, which has its own padding.
-- speech_color: for spoken text. Without it, spoken text has the accent color.
-- code_font_size_ratio: size of code relative to the text around it. Without it, 0.9.
--: DocumentStyle = { is_embedded = Optional(Boolean), speech_color = Optional(String), code_font_size_ratio = Optional(Number), text_color = String, secondary_text_color = String, background_color = String, raised_background_color = String, border_color = String, accent_color = String, font_size_px = Number, font_families = String, monospace_font_families = String, string_color = String, number_color = String, comment_color = String, name_color = String, insertion_color = String, deletion_color = String, comment_highlight_color = String }

local DocumentPageConverter = {} --: is_interface(DocumentPageConverter)
-- Also returns the block that each element was created from.
function DocumentPageConverter.convert_document_to_page(document, page_options)
	--: is(document, documents.Document); is(page_options, DocumentPageOptions)
	--: returns(dom_tree.Page, Map(dom_tree.Element, documents.DocumentBlock))
end
-- Returns the style sheet for the pages.
function DocumentPageConverter.create_document_css(document_style)
	--: is(document_style, DocumentStyle)
	--: returns(String)
end

-- For types with a field for the converter.
--: DocumentPageConverterDependency = { document_page_converter = DocumentPageConverter }
--: is_data_type(DocumentPageConverterDependency)

M.DocumentPageConverter = DocumentPageConverter

return M
