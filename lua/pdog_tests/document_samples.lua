-- The same document in each format whose parts can be changed, made up here, and what tests need to look into archives.
local html = require("documents.html")
local markdown = require("documents.markdown")
local chosen_html_serializer = require("pdog.startup.html_serializer")
local markup_parsers_and_serializers = require("pdog.startup.markup_parsers_and_serializers")
local sliced_computations = require("pdog.startup.sliced_computations")
return function(support)
local M = { FORMATS = {} }

-- Archives are made with our own ZIP, from an empty one.
local NO_ARCHIVE = "PK\5\6" .. ("\0"):rep(18)
function M.archive_tools(world)
	return { now_ms = world.tools.now_ms, schedule = world.tools.schedule, now_unix_seconds = world.tools.now_unix_seconds, memory = support.memory }
end
function M.archived(world, files)
	local archives, tools = require("documents.archive"), M.archive_tools(world)
	local empty = world.value(function(told) return archives.open_zip_content(tools, NO_ARCHIVE, told) end)
	return world.value(function(told) return empty.write(files, told) end)
end
-- The files in it that aren't the same in both.
function M.changed_files(world, before, after)
	local archives, tools, changed = require("documents.archive"), M.archive_tools(world), {}
	local a = world.value(function(told) return archives.open_zip_content(tools, before, told) end)
	local b = world.value(function(told) return archives.open_zip_content(tools, after, told) end)
	for path in pairs(b.file_by_path) do
		local new = world.value(function(told) return b.read(path, told) end)
		local old = a.file_by_path[path] and world.value(function(told) return a.read(path, told) end) or ""
		if new ~= old then changed[#changed + 1] = { path = path, before = old, after = new } end
	end
	for path in pairs(a.file_by_path) do assert(b.file_by_path[path], path .. " is gone") end
	return changed
end

M.FORMATS.markdown = function(world)
	return { reader = markdown.create_reader(markup_parsers_and_serializers.create_markdown_parser(chosen_html_serializer.create_html_serializer(), world.tools, markdown.default_syntax), sliced_computations.create_run_in_slices(world.tools)), format = "Markdown", is_text = true, has_suggestions = true, content = [[
---
title: Made up
---

# First part

Some *wor*ld, a **strong** word and [a link](https://example.org/a "There").[^1]
As somebody wrote [see @doe99, p. 3], and `code` too.

- one
- two

| Name | Count |
|------|-------|
| Pear | 3     |

> Quoted words.

```lua
return 1
```

[^1]: The note.

<!-- kept as it is -->
Last words & more.
]] }
end

local HTML_BODY = [[
<h1 id="first">First part</h1>
<p>Some <em>wor</em>ld, a <strong>strong</strong> word and <a href="https://example.org/a" title="There">a link</a>.<a href="#n1" role="doc-noteref"><sup>1</sup></a>
As somebody wrote <span class="citation" data-cites="doe99">(Doe 1999, p. 3)</span>, and <code>code</code> too.</p>
<ul>
  <li>one</li>
  <li>two</li>
</ul>
<table><tr><th>Name</th><th>Count</th></tr>
<tr><td>Pear</td><td>3</td></tr></table>
<blockquote><p>Quoted words.</p></blockquote>
<pre><code class="language-lua">return 1
</code></pre>
<aside id="n1" role="doc-footnote"><p>The note.</p></aside>
<!-- kept   as it is -->
<p   class='odd'>Last words &amp; more.</p>
]]
M.FORMATS.html = function(world)
	return { reader = html.create_reader(html.create_html_document_syntax(chosen_html_serializer.create_html_serializer()), world.tools, sliced_computations.create_run_in_slices(world.tools)), format = "HTML", is_text = true, has_suggestions = true, content = '<!DOCTYPE html>\n<html><head><title>Made up</title><script>if (a < b) {}</script></head><body>\n' .. HTML_BODY .. "</body></html>\n" }
end

M.FORMATS.epub = function(world)
	local cut = HTML_BODY:find("<blockquote>", 1, true)
	local function chapter(text) return '<?xml version="1.0" encoding="UTF-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml"><head><title>c</title></head><body>\n' .. text .. "</body></html>\n" end
	local first, second = HTML_BODY:sub(1, cut - 1), HTML_BODY:sub(cut)
	local note = second:match("<aside.-</aside>\n")
	second = second:gsub("<aside.-</aside>\n", "")
	return { reader = require("documents.epub").create_reader(html.create_html_document_syntax(chosen_html_serializer.create_html_serializer()), M.archive_tools(world), sliced_computations.create_run_in_slices(world.tools)), format = "EPUB", has_suggestions = true, note_is_early = true, content = M.archived(world, { mimetype = "application/epub+zip",
		["META-INF/container.xml"] = '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
		["OPS/package.opf"] = '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">x</dc:identifier><dc:title>Made up</dc:title><dc:language>en</dc:language></metadata>' ..
			'<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="a" href="text/one.xhtml" media-type="application/xhtml+xml"/><item id="b" href="text/two%20.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>',
		["OPS/nav.xhtml"] = chapter('<nav><ol><li><a href="text/one.xhtml">First part</a></li></ol></nav>'), ["OPS/text/one.xhtml"] = chapter(first .. note), ["OPS/text/two .xhtml"] = chapter(second) }) }
end

local W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"'
M.FORMATS.docx = function(world)
	local function r(text, properties) return "<w:r>" .. (properties and "<w:rPr>" .. properties .. "</w:rPr>" or "") .. '<w:t xml:space="preserve">' .. text .. "</w:t></w:r>" end
	local function p(inner, properties) return "<w:p>" .. (properties and "<w:pPr>" .. properties .. "</w:pPr>" or "") .. inner .. "</w:p>" end
	local function cell(text) return "<w:tc><w:tcPr/>" .. p(r(text)) .. "</w:tc>" end
	local item = '<w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr>'
	-- As Word does it, a word is in several runs for no visible reason.
	local body = p(r("First ") .. r("part"), '<w:pStyle w:val="Heading1"/>') ..
		p(r("So") .. r("me ") .. r("wor", "<w:i/>") .. r("ld, a ") .. r("strong", "<w:b/>") .. r(" word and ") .. '<w:hyperlink r:id="rId9" w:tooltip="There">' .. r("a link") .. "</w:hyperlink>" .. r(".") ..
			'<w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:footnoteReference w:id="2"/></w:r>' .. r(" As somebody wrote ") ..
			'<w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> CITATION doe99 \\p 3 \\l 1033 </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r>' .. r("(Doe 1999, p. 3)") .. '<w:r><w:fldChar w:fldCharType="end"/></w:r>' ..
			r(", and ") .. r("code", '<w:rFonts w:ascii="Courier New" w:hAnsi="Courier New"/>') .. r(" too.")) ..
		p(r("one"), item) .. p(r("two"), item) ..
		'<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="2400"/><w:gridCol w:w="2400"/></w:tblGrid><w:tr><w:trPr><w:tblHeader/></w:trPr>' .. cell("Name") .. cell("Count") .. "</w:tr><w:tr>" .. cell("Pear") .. cell("3") .. "</w:tr></w:tbl>" ..
		p(r("Quoted words."), '<w:pStyle w:val="Quote"/>') .. p(r("return 1"), '<w:pStyle w:val="SourceCode"/>') .. "<!-- kept as it is -->" .. '<w:p w:rsidR="00AB12CD"><w:r><w:t>Last words &amp; more.</w:t></w:r></w:p><w:sectPr/>'
	local OFFICE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
	return { reader = require("documents.docx").create_reader(M.archive_tools(world), sliced_computations.create_run_in_slices(world.tools)), format = "Word (docx)", has_suggestions = true, content = M.archived(world, {
		["[Content_Types].xml"] = '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
		["_rels/.rels"] = '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="' .. OFFICE .. 'officeDocument" Target="word/document.xml"/></Relationships>',
		["docProps/core.xml"] = '<?xml version="1.0"?><cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Made up</dc:title></cp:coreProperties>',
		["word/_rels/document.xml.rels"] = '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId2" Type="' .. OFFICE .. 'styles" Target="styles.xml"/><Relationship Id="rId3" Type="' .. OFFICE .. 'numbering" Target="numbering.xml"/><Relationship Id="rId4" Type="' .. OFFICE .. 'footnotes" Target="footnotes.xml"/><Relationship Id="rId9" Type="' .. OFFICE .. 'hyperlink" Target="https://example.org/a" TargetMode="External"/></Relationships>',
		["word/styles.xml"] = "<w:styles " .. W .. '><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:rPr><w:b/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/></w:style><w:style w:type="paragraph" w:styleId="SourceCode"><w:name w:val="Source Code"/></w:style></w:styles>',
		["word/numbering.xml"] = "<w:numbering " .. W .. '><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="-"/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>',
		["word/footnotes.xml"] = "<w:footnotes " .. W .. '><w:footnote w:type="separator" w:id="0"><w:p/></w:footnote><w:footnote w:id="2">' .. p(r("The note.")) .. "</w:footnote></w:footnotes>",
		["word/document.xml"] = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<w:document ' .. W .. "><w:body>" .. body .. "</w:body></w:document>" }) }
end


return M
end
