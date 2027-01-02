-- The formatted text of tldraw's shapes, which is a document of ProseMirror in JSON (https://tiptap.dev/docs/editor/core-concepts/schema),
-- as the plain text of a board (boards.board), and back.
local json = require("web.json")
local json_schema = require("net.json_schema")

local M = {}

--: local Json = json.Json
-- text_lines: The lines of the plain text that stand for this block.
--: RichTextBlock = { text_lines = List(String), block_json = Json }
-- text_link: The address that all of the text links to. nil: there is none, or only a part of the text is a link.
-- has_formatting: Whether the plain text leaves something out, such as bold letters.
-- has_partial_links: Whether only a part of the text is a link, or parts of it link to different addresses.
--: PlainRichText = { rich_text_blocks = List(RichTextBlock), text_link = Optional(String), has_formatting = Boolean, has_partial_links = Boolean }

local LIST_TYPES = { bulletList = true, orderedList = true, taskList = true } --: is(LIST_TYPES, Set(String))

local function json_from_fields(fields)
	--: is(fields, Map(String, Json))
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end
local function json_from_items(items)
	--: is(items, List(Json))
	--: returns(Json)
	return { discriminator = "list", items = items }
end

-- Reads a document. nil, and what isn't one: an empty text.
function M.read_rich_text(rich_text)
	--: is(rich_text, Optional(Json))
	--: returns(PlainRichText)
	local text_link, has_text_without_link, has_formatting, has_partial_links = nil, false, false, false --: is(text_link, Optional(String))
	local lines = {} --: is(lines, List(String))
	local function add_text_to_last_line(text)
		--: is(text, String)
		--: returns()
		local is_first = true
		for line in (text .. "\n"):gmatch("([^\n]*)\n") do
			if is_first then lines[#lines] = (lines[#lines] or "") .. line else lines[#lines + 1] = line end
			is_first = false
		end
	end
	local function read_inline_nodes(nodes)
		--: is(nodes, List(Json))
		--: returns()
		for _, node in ipairs(nodes) do
			local fields = json_schema.fields_from_json(node)
			if not fields then continue end
			local text = json_schema.text_from_json(fields.text)
			if json_schema.text_from_json(fields.type) == "hardBreak" then lines[#lines + 1] = ""
			elseif text then
				local link = nil --: is(link, Optional(String))
				for _, mark in ipairs(json_schema.items_from_json(fields.marks) or {}) do
					local mark_fields = json_schema.fields_from_json(mark)
					local attributes = mark_fields and json_schema.fields_from_json(mark_fields.attrs)
					if mark_fields and mark_fields.type == "link" and attributes then link = json_schema.text_from_json(attributes.href) else has_formatting = true end
				end
				if link and (has_text_without_link or text_link and text_link ~= link) or not link and text_link then has_partial_links = true end
				if link then text_link = text_link or link else has_text_without_link = true end
				add_text_to_last_line(text)
			else has_formatting = true end
		end
	end
	-- The depth is limited by that of the JSON (boards.json_places).
	local function read_block(block, indentation, marker)
		--: is(block, Json); is(indentation, String); is(marker, String)
		--: returns()
		local fields = json_schema.fields_from_json(block)
		if not fields then return end
		local block_type, content = json_schema.text_from_json(fields.type) or "", json_schema.items_from_json(fields.content) or {}
		if LIST_TYPES[block_type] then
			for i, list_item in ipairs(content) do
				local item_fields = json_schema.fields_from_json(list_item)
				local attributes = item_fields and json_schema.fields_from_json(item_fields.attrs)
				local item_marker = block_type == "orderedList" and ("%d. "):format(i) or block_type == "bulletList" and "• " or attributes and attributes.checked == true and "☑ " or "☐ "
				for j, item_block in ipairs(item_fields and json_schema.items_from_json(item_fields.content) or {}) do read_block(item_block, indentation .. (j == 1 and "" or "  "), j == 1 and item_marker or "") end
			end
			return
		end
		if block_type ~= "paragraph" then has_formatting = true end
		local first_content = json_schema.fields_from_json(content[1])
		if block_type == "blockquote" or first_content and (first_content.type == "paragraph" or LIST_TYPES[json_schema.text_from_json(first_content.type) or ""]) then
			for _, inner_block in ipairs(content) do read_block(inner_block, indentation .. "  ", "") end
			return
		end
		lines[#lines + 1] = indentation .. marker
		read_inline_nodes(content)
	end
	local blocks, document = {}, json_schema.fields_from_json(rich_text) --: is(blocks, List(RichTextBlock))
	for _, block in ipairs(document and json_schema.items_from_json(document.content) or {}) do
		lines = {}
		read_block(block, "", "")
		blocks[#blocks + 1] = { text_lines = lines, block_json = block }
	end
	return { rich_text_blocks = blocks, text_link = not has_partial_links and text_link or nil, has_formatting = has_formatting, has_partial_links = has_partial_links }
end

local function list_text_lines(text)
	--: is(text, String)
	--: returns(List(String))
	local lines = {} --: is(lines, List(String))
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
	return lines
end

function M.get_plain_text(plain_rich_text)
	--: is(plain_rich_text, PlainRichText)
	--: returns(String)
	local lines = {} --: is(lines, List(String))
	for _, block in ipairs(plain_rich_text.rich_text_blocks) do for _, line in ipairs(block.text_lines) do lines[#lines + 1] = line end end
	return table.concat(lines, "\n")
end

local function create_paragraph(line, marks)
	--: is(line, String); is(marks, Optional(Json))
	--: returns(Json)
	if line == "" then return json_from_fields({ type = "paragraph" }) end
	local text = { type = "text", text = line, marks = marks } --: is(text, Map(String, Json))
	return json_from_fields({ type = "paragraph", content = json_from_items({ json_from_fields(text) }) })
end

-- link: An address that all of the text links to.
function M.create_rich_text(text, link)
	--: is(text, String); is(link, Optional(String))
	--: returns(Json)
	local paragraphs = {} --: is(paragraphs, List(Json))
	for i, line in ipairs(list_text_lines(text)) do paragraphs[i] = create_paragraph(line, link and json_from_items({ json_from_fields({ type = "link", attrs = json_from_fields({ href = link }) }) })) end
	return json_from_fields({ type = "doc", content = json_from_items(paragraphs) })
end

-- The marks of a block that is a paragraph with a single text, which a new text in its place keeps.
local function get_marks_of_whole_paragraph(block)
	--: is(block, Json)
	--: returns(Optional(Json))
	local fields = json_schema.fields_from_json(block)
	local content = fields and fields.type == "paragraph" and json_schema.items_from_json(fields.content) or {}
	local text = not content[2] and json_schema.fields_from_json(content[1]) or nil
	return text and text.marks
end

-- Returns the document with this text. The blocks before the first and after the last changed line stay as they are.
function M.replace_plain_text(rich_text, text)
	--: is(rich_text, Json); is(text, String)
	--: returns(Json)
	local document = json_schema.fields_from_json(rich_text)
	local blocks, lines = M.read_rich_text(rich_text).rich_text_blocks, list_text_lines(text)
	if not document then return M.create_rich_text(text, nil) end
	local first_line, last_line, first_block, last_block = 1, #lines, 1, #blocks
	local function is_block_at(block, line_number)
		--: is(block, RichTextBlock); is(line_number, Number)
		--: returns(Boolean)
		if line_number < first_line or line_number + #block.text_lines - 1 > last_line then return false end
		for i, line in ipairs(block.text_lines) do if lines[line_number + i - 1] ~= line then return false end end
		return true
	end
	while first_block <= last_block do
		local block = blocks[first_block]
		if not block or not is_block_at(block, first_line) then break end
		first_line, first_block = first_line + #block.text_lines, first_block + 1
	end
	while last_block >= first_block do
		local block = blocks[last_block]
		if not block or not is_block_at(block, last_line - #block.text_lines + 1) then break end
		last_line, last_block = last_line - #block.text_lines, last_block - 1
	end
	local content = {} --: is(content, List(Json))
	for i = 1, first_block - 1 do
		local block = blocks[i]
		if block then content[#content + 1] = block.block_json end
	end
	for i = first_line, last_line do
		local replaced_block = blocks[first_block + i - first_line]
		content[#content + 1] = create_paragraph(lines[i] or "", replaced_block and first_block + i - first_line <= last_block and get_marks_of_whole_paragraph(replaced_block.block_json) or nil)
	end
	for i = last_block + 1, #blocks do
		local block = blocks[i]
		if block then content[#content + 1] = block.block_json end
	end
	local fields = {} --: is(fields, Map(String, Json))
	for name, value in pairs(document) do fields[name] = value end
	fields.content = json_from_items(content)
	return json_from_fields(fields)
end

-- Returns the document with all of its text linked to this address, or without links if link is nil.
function M.replace_text_link(rich_text, link)
	--: is(rich_text, Json); is(link, Optional(String))
	--: returns(Json)
	local fields, new_fields = json_schema.fields_from_json(rich_text), {} --: is(new_fields, Map(String, Json))
	if not fields then return rich_text end
	for name, value in pairs(fields) do new_fields[name] = value end
	local content, new_content = json_schema.items_from_json(fields.content), {} --: is(new_content, List(Json))
	if content then
		for i, node in ipairs(content) do new_content[i] = M.replace_text_link(node, link) end
		new_fields.content = json_from_items(new_content)
	end
	if json_schema.text_from_json(fields.text) then
		local marks = {} --: is(marks, List(Json))
		for _, mark in ipairs(json_schema.items_from_json(fields.marks) or {}) do
			local mark_fields = json_schema.fields_from_json(mark)
			if mark_fields and mark_fields.type ~= "link" then marks[#marks + 1] = mark end
		end
		if link then marks[#marks + 1] = json_from_fields({ type = "link", attrs = json_from_fields({ href = link }) }) end
		new_fields.marks = #marks > 0 and json_from_items(marks) or nil
	end
	return json_from_fields(new_fields)
end

return M
