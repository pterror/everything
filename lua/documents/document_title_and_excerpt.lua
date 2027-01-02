-- Finds what a list of documents, a search result or a web page shows of a document: its title, and the beginning of its text.
local documents = require("documents.document")
local segmentation = require("unicode.segmentation")
local utf8 = require("unicode.utf8")

local M = {}

-- Returns the first block for which get_text returns a text with something other than whitespace, as that text in one line. Searches groups, but
-- not lists, tables, quotes and footnotes, because a heading or paragraph there only belongs to that part of the document.
local function find_first_line(blocks, get_text)
	--: is(blocks, List(documents.DocumentBlock)); is(get_text, Function({ documents.DocumentBlock }, { Optional(String) }))
	--: returns(Optional(String))
	for _, block in ipairs(blocks) do
		local text = nil --: is(text, Optional(String))
		if block.discriminator == "group" then text = find_first_line(block.blocks, get_text) else text = get_text(block) end
		local line = text and text:gsub("%s+", " "):match("^ ?(.-) ?$") or ""
		if line ~= "" then return line end
	end
	return nil
end

-- Returns the title that the document states, such as in its metadata, otherwise the text of its first heading in one line.
function M.find_title_or_first_heading_text(document)
	--: is(document, documents.Document)
	--: returns(Optional(String))
	local title = document.title
	if title and title:find("%S") then return title end
	return find_first_line(document.blocks, function(block)
		if block.discriminator ~= "heading" then return nil end
		return documents.get_text_with_suggestions_accepted(block)
	end)
end

local function consists_of_images(paragraph)
	--: is(paragraph, documents.ParagraphBlock)
	--: returns(Boolean)
	local text, image_marks, checked_byte_count = paragraph.text, {}, 0 --: is(image_marks, List(documents.ImageMark))
	for _, mark in ipairs(paragraph.marks) do if mark.discriminator == "image" then image_marks[#image_marks + 1] = mark else continue end end
	table.sort(image_marks, function(a, b) return a.start_byte < b.start_byte end)
	for _, image_mark in ipairs(image_marks) do
		if text:sub(checked_byte_count + 1, image_mark.start_byte):find("%S") then return false end
		checked_byte_count = math.max(checked_byte_count, image_mark.end_byte)
	end
	return not text:sub(checked_byte_count + 1):find("%S")
end

-- Returns the text of the first paragraph in one line. If it has more than max_byte_count bytes, returns as many whole words of it as fit, followed
-- by "…", which isn't counted. Skips paragraphs that only consist of images.
function M.find_first_paragraph_excerpt(blocks, max_byte_count)
	--: is(blocks, List(documents.DocumentBlock)); is(max_byte_count, Number)
	--: returns(Optional(String))
	local line = find_first_line(blocks, function(block)
		if block.discriminator ~= "paragraph" or consists_of_images(block) then return nil end
		return documents.get_text_with_suggestions_accepted(block)
	end)
	if not line or #line <= max_byte_count then return line end
	local code_points, byte_offsets = utf8.decode_lossy(line)
	local excerpt_byte_count = 0
	for i, is_word_boundary in ipairs(segmentation.find_word_boundaries(code_points)) do
		local end_byte = byte_offsets[i + 1] or #line
		if end_byte > max_byte_count then break end
		if is_word_boundary then excerpt_byte_count = end_byte end
	end
	return line:sub(1, excerpt_byte_count):gsub(" $", "") .. "…"
end

return M
