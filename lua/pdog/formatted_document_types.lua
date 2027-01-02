-- Which files are shown as formatted documents, for where they can't be read, such as in a page. pdog.document_formats reads them.
--
--   formatted.of(name) -> the format of a file with this name, as an id of documents.formats, or nil. formatted.PACKED: those that aren't text, but made from a file that holds them: an archive, RTF, or a character card or a chat, which no name tells. formatted.is_pdf(name)
local texts = require("unicode.text_operations")

local M = {}

local ENDINGS = { md = "markdown", markdown = "markdown", mdown = "markdown", mkd = "markdown", mkdn = "markdown", html = "html", htm = "html", xhtml = "html", org = "org", docx = "docx", docm = "docx", epub = "epub", odt = "odt", ott = "odt", rtf = "rtf", rst = "rst", adoc = "asciidoc", asciidoc = "asciidoc" } --: is(ENDINGS, Map(String, String))
M.PACKED = { docx = true, epub = true, odt = true, rtf = true, character_card = true, sillytavern_chat = true } --: is(M.PACKED, Set(String))

function M.format_from_file_name(name)
	--: is(name, String)
	--: returns(Optional(String))
	local ending = name:match("%.([^.]+)$")
	return ending and ENDINGS[texts.lowercase_ascii(ending)] or nil
end
function M.is_pdf(name)
	--: is(name, String)
	--: returns(Boolean)
	local ending = name:match("%.([^.]+)$")
	return ending ~= nil and texts.lowercase_ascii(ending) == "pdf"
end

return M
