-- documents.document_title_and_excerpt.
local document_title_and_excerpt = require("documents.document_title_and_excerpt")
local support = ...
local eq = support.eq
local T = {}

local function paragraph(text, marks) return { discriminator = "paragraph", text = text, marks = marks or {} } end
local function heading(text, marks) return { discriminator = "heading", text = text, marks = marks or {}, level = 2 } end
local function group(blocks) return { discriminator = "group", group_role = "div", blocks = blocks } end
local function quote(blocks) return { discriminator = "quote", blocks = blocks } end
local function mark(discriminator, start_byte, end_byte) return { discriminator = discriminator, start_byte = start_byte, end_byte = end_byte, destination = "a.png" } end

function T.a_title_is_the_stated_one_or_the_first_heading()
	local function find_title(title, blocks) return document_title_and_excerpt.find_title_or_first_heading_text({ title = title, blocks = blocks }) end
	eq(find_title("Stated", { heading("Heading") }), "Stated")
	eq(find_title(" ", { heading("Heading") }), "Heading")
	local footnote = { discriminator = "footnote", start_byte = 1, end_byte = 1, blocks = { heading("in a footnote") } }
	eq(find_title(nil, { paragraph("x", { footnote }), quote({ heading("quoted") }), group({ heading(" "), heading(" Two\n lines ") }), heading("later") }), "Two lines")
	eq(find_title(nil, { heading("Newold", { mark("insertion", 0, 3), mark("deletion", 3, 6) }) }), "New")
	eq(find_title(nil, { heading("Logo", { mark("image", 0, 4) }) }), "Logo", "the alternative text of an image")
	eq(find_title(nil, { paragraph("text") }), nil)
end

function T.an_excerpt_is_the_first_paragraph_with_text()
	local function find_excerpt(blocks, max_byte_count) return document_title_and_excerpt.find_first_paragraph_excerpt(blocks, max_byte_count or 100) end
	eq(find_excerpt({ heading("Heading"), paragraph("one two", { mark("image", 4, 7), mark("image", 0, 3) }), quote({ paragraph("quoted") }), group({ paragraph(" a\n  b ") }), paragraph("later") }), "a b")
	eq(find_excerpt({ paragraph("an icon", { mark("image", 3, 7) }) }), "an icon")
	eq(find_excerpt({ heading("Heading") }), nil)
end

function T.an_excerpt_ends_after_a_whole_word()
	for _, case in ipairs({
		{ "one two", 7, "one two" }, { "one two", 6, "one…" }, { "one two three", 7, "one two…" }, { "one two three", 8, "one two…" }, { "don't stop", 4, "…" }, { "endless", 3, "…" },
		{ "äöü äöü", 8, "äöü…" }, { "長い文章", 7, "長い…" },
	}) do eq(document_title_and_excerpt.find_first_paragraph_excerpt({ paragraph(case[1]) }, case[2]), case[3], case[1] .. " " .. case[2]) end
end

return T
