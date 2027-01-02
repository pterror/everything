-- The readers of RTF, reStructuredText and AsciiDoc (lua/documents/rtf.lua, restructuredtext.lua, asciidoc.lua), and showing long documents
-- in slices.
local document_page_converter = require("pdog.startup.document_page_converter")
local document_readers = require("pdog.startup.document_readers")
local document_view = require("pages.document_view")
local documents = require("documents.document")
local fonts = require("pages.fonts")
local html_serializer = require("pdog.startup.html_serializer")
local describe_document_blocks = require("pdog_tests.document_block_descriptions")
local neighbors = require("pdog_tests.neighbors")
local sliced_computations = require("pdog.startup.sliced_computations")
local support = ...
local samples = require("pdog_tests.document_samples")(support)
local eq = support.eq

local tests = {}
local function test(name, run) tests[name] = neighbors.create_test_in_new_neighbors_world(support, run) end

local function read(world, format_id, content)
	local entry = document_readers.create_document_readers(html_serializer.create_html_serializer(), world.tools)[format_id]
	return world.ask(function(callback) return entry.reader_for_document_format.read_document({ content = content, format = entry.document_format }, callback) end)
end

local function describe_document(result)
	if result.discriminator ~= "done" then return result.discriminator .. " " .. tostring(result.error_message) end
	local lines = { "title " .. tostring(result.value.value.title), describe_document_blocks(result.value.value.blocks, "") }
	for _, loss in ipairs(result.value.data_losses) do lines[#lines + 1] = "loss " .. loss.lost_item_description .. ": " .. loss.reason end
	return table.concat(lines, "\n")
end

local PNG = "\137PNG\r\n\26\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\8\0\0\0\0:~\155U\0\0\0\nIDATx\156c`\0\0\0\2\0\1H\175\164q\0\0\0\0IEND\174B`\130"

local SAMPLES = {
	rtf = [[{\rtf1\ansi\ansicpg1252\deff0{\fonttbl{\f0 Arial;}{\f1\fmodern Courier New;}}{\stylesheet{\s1\outlinelevel0 heading 1;}}
{\info{\title Made up}}{\*\unknowndestination hidden}
\pard\s1 First part\par
\pard Some {\b wor}ld, {\i caf\'e9} \u8364? {\f1 code}\line next {\field{\*\fldinst HYPERLINK "https://example.org/a"}{\fldrslt a link}}.{\footnote Note}\par
{\field{\*\fldinst INCLUDEPICTURE "/etc/passwd"}{\fldrslt }}\par
\pard{\pntext\bullet\tab}{\*\pn\pnlvlblt}one\par
{\pntext\bullet\tab}two\par
\pard\trowd\cellx1000\cellx2000\intbl a\cell b\cell\row
\pard {\pict\pngblip\picwgoal15\pichgoal15 ]] .. PNG:gsub(".", function(character) return ("%02x"):format(character:byte()) end) .. [[}\par
{\object{\*\objdata 00}{\result shown}}\par}]],
	rst = [[
Made up
=======

First part
----------

Some *wor*\ ld, **strong**, ``co*de``, `a link <https://example.org/a>`_ and sub_. [1]_

.. [1] Note

.. _sub:

Second part
-----------

- one

  more
- two

1. first

term
  meaning

.. code:: lua

   local x = 1

.. image:: img/dot.png
   :alt: a dot

.. include:: /etc/passwd
.. raw:: html

   <script>alert(1)</script>

===== =====
a     b
===== =====
1     2
===== =====

| line
| line

.. note:: Careful
]],
	asciidoc = [=[
= Made up
Ann Example
:word: value

== First part

Some *wor*ld, _slanted_, `code`, {word}, https://example.org/a[a link] and <<sub>>.footnote:[Note] +
next

[[sub]]
=== Second part

* one
** deep
* [x] done

. first

term:: meaning

[source,lua]
----
local x = 1
----

image::img/dot.png[a dot]

include::/etc/passwd[]

|===
|a |b

2+|c
|===

NOTE: Careful

++++
<script>alert(1)</script>
++++
]=],
}

local EXPECTED_DOCUMENTS = {
	asciidoc = [=[
title Made up
heading1 "Made up"
paragraph "Ann Example"
heading2 "First part"
paragraph "Some *wor*ld, slanted, code, value, a link and Second part.\
next" emphasized(slanted) code(code) link(a link https://example.org/a) link(Second part #) footnote()
heading3 "Second part"
list
 item
  paragraph "one"
  list
   item
    paragraph "deep"
 item true
  paragraph "done"
  list numbered
   item
    paragraph "first"
    group definitions
      group term
        paragraph "term"
      group definition
        paragraph "meaning"
code lua "local x = 1"
paragraph "a dot" image(a dot img/dot.png)
paragraph "/etc/passwd" link(/etc/passwd /etc/passwd)
table
 head
  paragraph "a"
 head
  paragraph "b"
 cell 2 wide
  paragraph "c"
quote
  paragraph "Note" strong(Note)
  paragraph "Careful"
code html "<script>alert(1)</script>"
loss the content of a file: other files aren't read, only linked
loss raw HTML: it's only shown as code]=],
	rtf = [=[
title Made up
heading1 "First part"
paragraph "Some world, café € code\
next a link." strong(wor) emphasized(café) code(code) link(a link https://example.org/a) footnote()
paragraph "[field]" unknown([field])
list
 item
  paragraph "one"
 item
  paragraph "two"
table
 cell
  paragraph "a"
 cell
  paragraph "b"
paragraph "" image( image1.png)
paragraph "shown"
loss the font, size or color of a text: documents are shown in the style of the app
loss a field: the file doesn't contain its result]=],
	rst = [=[
title Made up
heading1 "Made up"
heading2 "First part"
paragraph "Some world, strong, co*de, a link and sub. " emphasized(wor) strong(strong) code(co*de) link(a link https://example.org/a) link(sub #) footnote()
heading2 "Second part"
list
 item
  paragraph "one"
  paragraph "more"
 item
  paragraph "two"
list numbered
 item
  paragraph "first"
group definitions
  group term
    paragraph "term"
  group definition
    paragraph "meaning"
code lua "local x = 1"
paragraph "a dot" image(a dot img/dot.png)
paragraph "/etc/passwd" link(/etc/passwd /etc/passwd)
code html "<script>alert(1)</script>"
table
 head
  paragraph "a"
 head
  paragraph "b"
 cell
  paragraph "1"
 cell
  paragraph "2"
paragraph "line\
line"
quote
  paragraph "Note" strong(Note)
  paragraph "Careful"
loss the content of a file: other files aren't read, only linked
loss raw html: it's only shown as code]=],
}

test("reads_all_parts_and_reports_the_rest", function(world)
	for format_id, content in pairs(SAMPLES) do eq(describe_document(read(world, format_id, content)), EXPECTED_DOCUMENTS[format_id], format_id) end
end)

test("reads_an_image_within_rtf", function(world)
	local document = read(world, "rtf", SAMPLES.rtf).value.value
	local image_mark = nil
	for _, block in ipairs(document.blocks) do for _, mark in ipairs(block.marks or {}) do if mark.discriminator == "image" then image_mark = mark end end end
	eq(world.value(function(callback) return document.read_embedded_image(image_mark, callback) end), PNG, "image file")
end)

-- Each is a case that took quadratic time or deep recursion in a reader of these formats, or is broken.
test("reads_broken_and_hostile_documents_in_time", function(world)
	local LENGTH = 2 ^ 20
	local function repeat_text(text) return text:rep(math.floor(LENGTH / #text)) end
	local contents_by_format_id = {
		rtf = { "{\\rtf1", "{\\rtf1 a}}}}", "{\\rtf1" .. repeat_text("{"), "{\\rtf1" .. repeat_text("{\\b a"), "{\\rtf1{\\pict\\wbitmap0\\picw99999999\\pich99999999 00}}", "{\\rtf1\\bin99999999999 a}", "{\\rtf1" .. repeat_text("\\trowd\\cellx1\\intbl a\\cell\\row"), "{\\rtf1\\u-99999999999 \\'zz\\'" },
		rst = { "", "\0\255", repeat_text("*a "), repeat_text("`"), repeat_text("- "), repeat_text("> "), repeat_text("|a|_ "), ".. |a| replace:: |a|\n\n|a|", ".. |a| replace:: |b||b|\n.. |b| replace:: |a||a|\n\n|a|", repeat_text("+-"), repeat_text("a_ ") },
		asciidoc = { "", "\0\255", repeat_text("*a "), repeat_text("[["), repeat_text("{a}"), ":a: {b}{b}\n:b: {a}{a}\n\n{a}", repeat_text("footnote:["), repeat_text("|===\n"), "[cols=999999999*]\n|===\n|a\n|===", "|===\n999999999*|a\n|===", repeat_text("****\n"), repeat_text("ifdef::a[]\n") },
	}
	for format_id, contents in pairs(contents_by_format_id) do
		for i, content in ipairs(contents) do
			local start_ms, result = world.tools.now_ms(), read(world, format_id, content)
			assert(result.discriminator == "done", format_id .. " " .. i .. ": " .. tostring(result.error_message))
			local duration_ms = world.tools.now_ms() - start_ms
			assert(duration_ms < 10000, format_id .. " " .. i .. " took " .. duration_ms .. " ms")
		end
	end
end)

test("divides_long_blocks", function(world)
	local function total_text(blocks)
		local texts = {}
		for i, block in ipairs(blocks) do
			assert(#block.text <= 2 ^ 15, "a block is too long")
			for _, mark in ipairs(block.marks) do assert(mark.start_byte >= 0 and mark.start_byte <= mark.end_byte and mark.end_byte <= #block.text, "a mark is outside of its block") end
			texts[i] = block.text
		end
		return texts
	end
	local long_text = ("w\195\182rd "):rep(20000):sub(1, -2)
	local paragraph = read(world, "rst", "**" .. long_text .. "**").value
	assert(#paragraph.value.blocks > 1)
	eq(table.concat(total_text(paragraph.value.blocks), " "), long_text, "paragraph")
	for _, block in ipairs(paragraph.value.blocks) do eq(block.marks[1].end_byte, #block.text, "strong") end
	eq(#paragraph.data_losses, 1, "reported")
	local code_lines = ("some code\n"):rep(20000):sub(1, -2)
	eq(table.concat(total_text(read(world, "asciidoc", "----\n" .. code_lines .. "\n----\n").value.value.blocks), "\n"), code_lines, "code")
	local row_count = 0
	for _, block in ipairs(read(world, "asciidoc", "|===\n" .. ("|a |b\n"):rep(5000) .. "|===\n").value.value.blocks) do row_count = row_count + #block.rows end
	eq(row_count, 5000, "rows")
end)

test("reads_long_documents_of_all_formats_in_slices", function(world)
	local function repeat_paragraph(paragraph) return (paragraph .. "\n"):rep(6000) end
	local function create_archive(files) return samples.archived(world, files) end
	local html_body = "<body>" .. repeat_paragraph("<p>one <b>word</b></p>") .. "</body>"
	local content_by_format = {
		markdown = repeat_paragraph("one **word**\n"), org = repeat_paragraph("one *word*\n"), html = "<!DOCTYPE html><html>" .. html_body .. "</html>",
		rst = repeat_paragraph("one **word**\n"), asciidoc = repeat_paragraph("one *word*\n"), rtf = "{\\rtf1 " .. repeat_paragraph("one {\\b word}\\par") .. "}",
		docx = create_archive({
			["_rels/.rels"] = '<Relationships><Relationship Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
			["word/document.xml"] = '<w:document xmlns:w="w"><w:body>' .. repeat_paragraph("<w:p><w:r><w:t>one word</w:t></w:r></w:p>") .. "</w:body></w:document>",
		}),
		odt = create_archive({
			["content.xml"] = "<office:document-content><office:body><office:text>" .. repeat_paragraph("<text:p>one word</text:p>") .. "</office:text></office:body></office:document-content>",
		}),
		epub = create_archive({
			["META-INF/container.xml"] = '<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>',
			["book.opf"] = '<package><manifest><item id="a" href="a.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/></spine></package>',
			["a.xhtml"] = "<html>" .. html_body .. "</html>",
		}),
	}
	for format_id, content in pairs(content_by_format) do
		-- Each look at the clock takes a millisecond, so the number of slices doesn't depend on the computer.
		local tools_with_advancing_clock, clock_ms, slice_count = samples.archive_tools(world), 0, 0
		tools_with_advancing_clock.now_ms = function()
			clock_ms = clock_ms + 1
			return clock_ms
		end
		tools_with_advancing_clock.schedule = function(callback)
			slice_count = slice_count + 1
			return world.tools.schedule(callback, world.tools.now_ms())
		end
		local entry = document_readers.create_document_readers(html_serializer.create_html_serializer(), tools_with_advancing_clock)[format_id]
		local result, is_stopped = nil, false
		entry.reader_for_document_format.read_document({ content = content, format = entry.document_format }, function(reading_result) result = reading_result end)
		world.run(function() return result ~= nil end)
		eq(result.discriminator, "done", format_id)
		eq(#result.value.value.blocks, 6000, format_id)
		assert(slice_count > 50, format_id .. " was read in " .. slice_count .. " slices")
		entry.reader_for_document_format.read_document({ content = content, format = entry.document_format }, function(reading_result) is_stopped = reading_result.discriminator == "stopped" end).cancel()
		world.run(function() return is_stopped end)
	end
end)

test("prepares_a_long_document_in_slices", function(world)
	local all_fonts = support.fonts("C")
	local own_fonts = fonts.create(all_fonts, { system_fonts = nil, generic_families = {}, last_resort_face = assert(all_fonts.load_face(support.BUNDLED)) })
	local run_in_slices, slice_count = sliced_computations.create_run_in_slices(world.tools), 0
	local function run_counted_slices(calculate, callback)
		return run_in_slices(function(yield)
			calculate(function()
				slice_count = slice_count + 1
				yield()
			end)
		end, callback)
	end
	local document_css_style = { text_color = "#000000", secondary_text_color = "#000000", background_color = "#ffffff", raised_background_color = "#ffffff", border_color = "#000000", accent_color = "#000000", font_size_px = 16, font_families = "sans-serif", monospace_font_families = "monospace", string_color = "#000000",
		number_color = "#000000", comment_color = "#000000", name_color = "#000000", insertion_color = "#ffffff", deletion_color = "#ffffff", comment_highlight_color = "#ffffff" }
	local viewed_document = document_view.create({ fonts = own_fonts, math_font_families = {}, is_dark = function() return false end, run_document_preparation_in_slices = run_counted_slices })
	viewed_document:set_viewport({ width = 500, height = 300, screen_width = 1920, screen_height = 1080, device_pixel_ratio = 1 })
	local page_converter = document_page_converter.create_document_page_converter()
	local function create_source(content)
		return { discriminator = "document", document = read(world, "rst", content).value.value, document_page_converter = page_converter, document_page_options = { get_syntax_tree = function() return nil end }, get_document_style = function() return document_css_style end }
	end
	local function show(source, on_shown) viewed_document:set_document_source_in_slices(source, false, on_shown) end
	local first_source, long_source, last_source, was_shown, shown_error = create_source("one"), create_source(("paragraph\n\n"):rep(6000)), create_source("two"), false, nil
	show(first_source, function() error("a source that another one replaced was shown") end)
	show(long_source, function(error_message) was_shown, shown_error = true, error_message end)
	eq(viewed_document:get_source(), nil, "nothing is shown before it's prepared")
	-- The new styles apply to what is being prepared.
	viewed_document:reload_styles()
	world.run(function() return was_shown end)
	eq(shown_error, nil)
	eq(viewed_document:get_source(), long_source)
	eq(#viewed_document:list_leaf_keys(), 6000)
	local function get_second_leaf_width() return viewed_document:get_leaf_layout(viewed_document:list_leaf_keys()[2]).fragment.width end
	local old_width = get_second_leaf_width()
	viewed_document:set_viewport({ width = 300, height = 300, screen_width = 1920, screen_height = 1080, device_pixel_ratio = 1 })
	eq(get_second_leaf_width(), old_width, "the previous layout stays until the new one is done")
	local function get_second_leaf_version() return viewed_document:get_leaf_version(viewed_document:list_leaf_keys()[2])[1] end
	local old_version = get_second_leaf_version()
	world.run(function() return get_second_leaf_width() ~= old_width end)
	eq(old_width - get_second_leaf_width(), 200, "the new width")
	assert(get_second_leaf_version() ~= old_version, "the leaf is drawn again, although its height is the same")
	assert(slice_count > 100, "it ran in " .. slice_count .. " slices")
	show(last_source, function() error("a canceled source was shown") end)
	viewed_document:cancel_source_preparation()
	local has_time_passed = false
	world.tools.schedule(function() has_time_passed = true end, world.tools.now_ms() + 50)
	world.run(function() return has_time_passed end)
	eq(viewed_document:get_source(), long_source, "canceled")
	viewed_document:set_source(create_source(("word "):rep(200)), false)
	local narrow_height, wide_height = viewed_document:measure_content_height(200, 10000), viewed_document:measure_content_height(1000, 10000)
	assert(narrow_height > wide_height and wide_height > 0, "heights " .. narrow_height .. " and " .. wide_height)
	eq(viewed_document:measure_content_height(200, 50), 50, "at most")
	eq(viewed_document.viewport.width, 300, "measuring doesn't change the viewport")
end)

return tests
