-- Reads and writes HTML documents, including the pages of EPUB files. Documents can be changed in place.
--
-- Footnotes and citations are written as pandoc does, with role="doc-noteref" and data-cites. epub:type is read as well. <del> is a
-- suggested deletion, and <s> is struck text. Scripts aren't run. White space that a browser collapses isn't in the texts. A change to a
-- text with two consecutive spaces therefore fails, except in paragraphs and headings with `white-space: pre-wrap`. A DocumentWriter gives
-- them that style if they would lose spaces otherwise, as the HTML standard recommends for editors (6.8.3).
local document_block_converters = require("documents.document_block_converters")
local documents = require("documents.document")
local document_parsing_session = require("documents.document_parsing_session")
local nested_markup = require("documents.nested_markup")
local results = require("results")
local source_mapped_document = require("documents.source_mapped_document")
local source_mapped_xml = require("documents.source_mapped_xml")
local timestamps = require("documents.timestamps")
local html_serializers = require("documents.html_serializer")

local M = {}

--: local Block = documents.DocumentBlock
--: local Mark = documents.InlineMark
--: local Element = source_mapped_xml.SourceElement
--: local ParsedDocument = source_mapped_document.ParsedDocument

M.FORMAT = { name = "HTML", file_extension = "html" } --: is(M.FORMAT, documents.DocumentFormat)

local STYLE_BY_ELEMENT_NAME = { em = "emphasized", i = "emphasized", strong = "strong", b = "strong", s = "struck", strike = "struck", u = "underlined", sup = "raised", sub = "lowered", mark = "highlighted" }
--: is(STYLE_BY_ELEMENT_NAME, Map(String, documents.InlineStyle))
local ELEMENT_NAME_BY_STYLE = { emphasized = "em", strong = "strong", struck = "s", underlined = "u", raised = "sup", lowered = "sub", highlighted = "mark" }
--: is(ELEMENT_NAME_BY_STYLE, Map(String, String))
local set_from_words = source_mapped_xml.create_word_set_from_space_separated_text
local CODE_ELEMENTS = set_from_words("code kbd samp tt")
local HIDDEN_ELEMENTS = set_from_words("script style template head title noscript")
local TRANSPARENT_ELEMENTS = set_from_words("html body div section article main center form fieldset hgroup search address")
local GROUP_ROLE_BY_ELEMENT_NAME = { header = "header", footer = "footer", nav = "navigation", aside = "aside", details = "details", summary = "summary", figure = "figure", figcaption = "caption", caption = "caption", dl = "definitions", dt = "term", dd = "definition", dialog = "dialog" }
--: is(GROUP_ROLE_BY_ELEMENT_NAME, Map(String, String))
local BLOCK_ELEMENTS = set_from_words("p h1 h2 h3 h4 h5 h6 pre ul ol menu blockquote table hr")
local UNSUPPORTED_ELEMENTS = set_from_words("object video audio iframe svg canvas input button select textarea embed progress meter")

local function is_block(name)
	--: is(name, String)
	--: returns(Boolean)
	return BLOCK_ELEMENTS[name] or TRANSPARENT_ELEMENTS[name] or GROUP_ROLE_BY_ELEMENT_NAME[name] ~= nil or false
end

-- Returns the roles of an element for ebooks and screen readers, such as "noteref" or "footnote", each between spaces.
local function get_role_words(element)
	--: is(element, Element)
	--: returns(String)
	return " " .. (element.attributes.role or ""):gsub("doc%-", "") .. " " .. (element.attributes["epub:type"] or "") .. " "
end
local function has_role(element, name)
	--: is(element, Element); is(name, String)
	--: returns(Boolean)
	return get_role_words(element):find(" " .. name .. " ", 1, true) ~= nil
end

-- Adds the content of a page to a ParsedDocument. Returns the reason if the page can't be parsed, otherwise nil.
-- is_xhtml, pause_if_slice_is_over: As in source_mapped_xml.parse().
function M.add_page(parsed_document, part_index, text, is_xhtml, pause_if_slice_is_over)
	--: is(parsed_document, ParsedDocument); is(part_index, Number); is(text, String); is(is_xhtml, Boolean); is(pause_if_slice_is_over, Optional(Function({}, {})))
	--: returns(Optional(String))
	local root, error_message = source_mapped_xml.parse(text, is_xhtml and "XHTML" or "HTML", pause_if_slice_is_over)
	if not root then return error_message end
	local element_by_id, footnote_elements, read_footnote_elements = {}, {}, {}
	--: is(element_by_id, Map(String, Element)); is(footnote_elements, Set(Element)); is(read_footnote_elements, Set(Element))
	local referenced_footnote_ids = {}
	--: is(referenced_footnote_ids, Set(String))
	local body = root
	local function collect_ids(element)
		--: is(element, Element)
		--: returns()
		for _, child in ipairs(source_mapped_xml.list_child_elements(element, nil)) do
			if pause_if_slice_is_over then pause_if_slice_is_over() end
			local id = child.attributes.id or child.name == "a" and child.attributes.name or nil
			if id and not element_by_id[id] then element_by_id[id] = child end
			if has_role(child, "footnote") or has_role(child, "endnote") or has_role(child, "rearnote") then footnote_elements[child] = true end
			if has_role(child, "noteref") then referenced_footnote_ids[(child.attributes.href or ""):match("^#(.+)$") or ""] = true end
			if child.name == "body" then body = child end
			if child.name == "title" and not parsed_document.title and child.prefix == "" then parsed_document.title = source_mapped_xml.get_text_content(text, child, true):gsub("%s+", " "):match("^ ?(.-) ?$") end
			if child.name == "meta" and (child.attributes.name or ""):lower() == "author" then parsed_document.author_names[#parsed_document.author_names + 1] = child.attributes.content end
			collect_ids(child)
		end
	end
	collect_ids(root)
	local id_positions = {} --: is(id_positions, Map(String, Number))
	for id, element in pairs(element_by_id) do id_positions[id] = element.start_byte end
	parsed_document.id_positions[part_index] = id_positions

	-- The white space before a block belongs to it, so that none is left after the block is removed.
	local function create_block_place(start_byte, end_byte)
		--: is(start_byte, Number); is(end_byte, Number)
		--: returns(source_mapped_document.BlockPlace)
		local position = start_byte
		while position > 0 and text:find("^%s", position) do position = position - 1 end
		return { part_index = part_index, source_start_byte = position, source_end_byte = end_byte, line_prefix = text:sub(position + 1, start_byte):match("\n([ \t]*)$") or "" }
	end

	-- preserves_spaces: The element is a <pre>, or has a style that keeps all white space.
	--: InlineContent = { text_builder = source_mapped_document.TextBuilder, is_after_space = Boolean, preserves_spaces = Boolean }
	local function create_inline_content(preserves_spaces)
		--: is(preserves_spaces, Boolean)
		--: returns(InlineContent)
		return { text_builder = source_mapped_document.create_text_builder(part_index, parsed_document.mark_places), is_after_space = true, preserves_spaces = preserves_spaces }
	end
	local function add_source_text(inline_content, start_byte, end_byte, segment_context)
		--: is(inline_content, InlineContent); is(start_byte, Number); is(end_byte, Number); is(segment_context, String)
		--: returns()
		source_mapped_xml.decode_text_segments(text, start_byte, end_byte, true, function(decoded_text, segment_start_byte, segment_end_byte, is_exact)
			if inline_content.preserves_spaces or not is_exact then
				if is_exact and decoded_text:find("\r", 1, true) then
					for line, newline in decoded_text:gmatch("([^\r]*)(\r?\n?)") do
						inline_content.text_builder.add_text(line, segment_start_byte, segment_start_byte + #line, true, segment_context)
						if newline ~= "" then inline_content.text_builder.add_text("\n", segment_start_byte + #line, segment_start_byte + #line + #newline, #newline == 1 and newline == "\n", segment_context) end
						segment_start_byte = segment_start_byte + #line + #newline
					end
					return
				end
				inline_content.is_after_space = false
				return inline_content.text_builder.add_text(decoded_text, segment_start_byte, segment_end_byte, is_exact, segment_context)
			end
			local position = 1
			while position <= #decoded_text do
				local space_start, space_end = decoded_text:find("[ \t\r\n\f]+", position)
				local word = decoded_text:sub(position, (space_start or #decoded_text + 1) - 1)
				if word ~= "" then
					inline_content.text_builder.add_text(word, segment_start_byte + position - 1, segment_start_byte + position - 1 + #word, true, segment_context)
					inline_content.is_after_space = false
				end
				if not space_start or not space_end then break end
				if not inline_content.is_after_space then
					inline_content.text_builder.add_text(" ", segment_start_byte + space_start - 1, segment_start_byte + space_end, space_start == space_end and decoded_text:sub(space_start, space_start) == " ", segment_context)
					inline_content.is_after_space = true
				end
				position = space_end + 1
			end
		end)
	end

	local read_blocks = nil
	--: is(read_blocks, Optional(Function({ Element, List(Block) }, {})))
	local read_inline_node = nil
	--: is(read_inline_node, Optional(Function({ InlineContent, source_mapped_xml.SourceNode }, {})))
	local function read_child_nodes(inline_content, element)
		--: is(inline_content, InlineContent); is(element, Element)
		--: returns()
		local read_node = read_inline_node
		if read_node then for _, node in ipairs(element.child_nodes) do read_node(inline_content, node) end end
	end
	read_inline_node = function(inline_content, node)
		--: is(inline_content, InlineContent); is(node, source_mapped_xml.SourceNode)
		--: returns()
		if node.discriminator == "text" then return add_source_text(inline_content, node.start_byte, node.end_byte, "text") end
		local name, text_builder, attributes = node.name, inline_content.text_builder, node.attributes
		if HIDDEN_ELEMENTS[name] then return end
		local start_byte = text_builder.get_byte_length()
		local function add_mark(inline_mark)
			--: is(inline_mark, Mark)
			--: returns()
			text_builder.add_mark(inline_mark, node.start_byte, node.inner_start_byte, node.inner_end_byte, node.end_byte)
		end
		if name == "br" then
			-- Browsers don't show the spaces around a line break.
			text_builder.add_text("\n", node.start_byte, node.end_byte, false, "text")
			inline_content.is_after_space = true
		elseif name == "img" then
			local value_start_byte, value_end_byte = source_mapped_xml.find_attribute_value(text, node, "alt", true)
			if value_start_byte and value_end_byte then add_source_text(inline_content, value_start_byte, value_end_byte, "attribute") end
			text_builder.add_mark({ discriminator = "image", start_byte = start_byte, end_byte = text_builder.get_byte_length(), destination = attributes.src or "", title = attributes.title, html_width = attributes.width, html_height = attributes.height }, node.start_byte, node.end_byte, node.end_byte, node.end_byte)
			inline_content.is_after_space = false
		elseif UNSUPPORTED_ELEMENTS[name] then text_builder.add_mark({ discriminator = "unknown", start_byte = start_byte, end_byte = start_byte, description = name }, node.start_byte, node.end_byte, node.end_byte, node.end_byte)
		elseif name == "math" then
			text_builder.add_text(source_mapped_xml.get_text_content(text, node, true):gsub("%s+", " "), node.start_byte, node.end_byte, false, "formula")
			text_builder.add_mark({ discriminator = "formula", start_byte = start_byte, end_byte = text_builder.get_byte_length(), notation = "MathML", source = text:sub(node.start_byte + 1, node.end_byte), is_display = attributes.display == "block" }, node.start_byte, node.end_byte, node.end_byte, node.end_byte)
			inline_content.is_after_space = false
		elseif has_role(node, "noteref") and element_by_id[(attributes.href or ""):match("^#(.+)$") or ""] then
			local footnote_element = element_by_id[(attributes.href or ""):match("^#(.+)$") or ""]
			local read_footnote_blocks = read_blocks
			local footnote_blocks = {}
			--: is(footnote_blocks, List(Block))
			-- A footnote with several references, or one that refers to itself, is read at the first reference.
			if footnote_element and read_footnote_blocks and not read_footnote_elements[footnote_element] then
				read_footnote_elements[footnote_element] = true
				read_footnote_blocks(footnote_element, footnote_blocks)
				local footnote_place = create_block_place(footnote_element.start_byte, footnote_element.end_byte)
				local footnote_mark = { discriminator = "footnote", start_byte = start_byte, end_byte = start_byte, blocks = footnote_blocks }
				--: is(footnote_mark, Mark)
				text_builder.add_mark(footnote_mark, node.start_byte, node.end_byte, node.end_byte, node.end_byte)
				parsed_document.dependent_places[footnote_mark] = { { part_index = part_index, source_start_byte = footnote_place.source_start_byte, inner_start_byte = footnote_place.source_start_byte, inner_end_byte = footnote_place.source_end_byte, source_end_byte = footnote_place.source_end_byte } }
			end
		elseif has_role(node, "backlink") then return
		else
			local class = " " .. (attributes.class or "") .. " "
			if name == "span" and class:find(" math ", 1, true) then
				local formula_source = source_mapped_xml.get_text_content(text, node, true):gsub("^%s*\\[%(%[]", ""):gsub("\\[%)%]]%s*$", "")
				text_builder.add_text(formula_source, node.start_byte, node.end_byte, false, "formula")
				inline_content.is_after_space = false
				return text_builder.add_mark({ discriminator = "formula", start_byte = start_byte, end_byte = text_builder.get_byte_length(), notation = "TeX", source = formula_source, is_display = class:find(" display ", 1, true) ~= nil }, node.start_byte, node.end_byte, node.end_byte, node.end_byte)
			end
			read_child_nodes(inline_content, node)
			local end_byte = text_builder.get_byte_length()
			local style = STYLE_BY_ELEMENT_NAME[name]
			if style then add_mark({ discriminator = "style", start_byte = start_byte, end_byte = end_byte, text_style = style })
			elseif CODE_ELEMENTS[name] then add_mark({ discriminator = "code", start_byte = start_byte, end_byte = end_byte })
			elseif name == "a" and attributes.href then add_mark({ discriminator = "link", start_byte = start_byte, end_byte = end_byte, destination = attributes.href, title = attributes.title })
			elseif name == "ins" then add_mark({ discriminator = "insertion", start_byte = start_byte, end_byte = end_byte, author_name = attributes["data-by"], suggested_at_unix_seconds = timestamps.parse(attributes.datetime or "") })
			elseif name == "del" then add_mark({ discriminator = "deletion", start_byte = start_byte, end_byte = end_byte, author_name = attributes["data-by"], suggested_at_unix_seconds = timestamps.parse(attributes.datetime or "") })
			elseif name == "span" and attributes["data-cites"] then
				local cited_sources = {}
				--: is(cited_sources, List(documents.CitedSource))
				for key in (attributes["data-cites"] or ""):gmatch("%S+") do cited_sources[#cited_sources + 1] = { key = key, prefix = "", suffix = "" } end
				add_mark({ discriminator = "citation", start_byte = start_byte, end_byte = end_byte, cited_sources = cited_sources })
			end
		end
	end

	local function finish_text_block(inline_content, create_block, block_place, syntax_context, insertion_byte)
		--: is(inline_content, InlineContent); is(create_block, Function({ String, List(Mark) }, { documents.TextBlock })); is(block_place, source_mapped_document.BlockPlace); is(syntax_context, String); is(insertion_byte, Optional(Number))
		-- Browsers don't show a space at the end, or the line break after the last line of code.
		if syntax_context ~= "pre-wrap" then inline_content.text_builder.remove_last_character(inline_content.preserves_spaces and "\n" or " ") end
		local block = create_block(inline_content.text_builder.get_text(), inline_content.text_builder.marks)
		parsed_document.text_places[block] = inline_content.text_builder.create_text_place(syntax_context, insertion_byte, "")
		return block, block_place
	end
	local function create_paragraph(block_text, marks)
		--: is(block_text, String); is(marks, List(Mark))
		--: returns(documents.TextBlock)
		return { discriminator = "paragraph", text = block_text, marks = marks }
	end
	local function add_block(blocks, block, block_place)
		--: is(blocks, List(Block)); is(block, Block); is(block_place, source_mapped_document.BlockPlace)
		--: returns()
		blocks[#blocks + 1] = block
		parsed_document.block_places[block] = block_place
	end

	local function read_table_rows(element, rows)
		--: is(element, Element); is(rows, List(List(documents.DocumentTableCell)))
		--: returns()
		for _, child in ipairs(source_mapped_xml.list_child_elements(element, nil)) do
			if child.name == "tr" then
				local cells = {}
				--: is(cells, List(documents.DocumentTableCell))
				for _, cell in ipairs(source_mapped_xml.list_child_elements(child, nil)) do
					if cell.name == "td" or cell.name == "th" then
						local cell_blocks = {}
						--: is(cell_blocks, List(Block))
						local read_cell_blocks = read_blocks
						if read_cell_blocks then read_cell_blocks(cell, cell_blocks) end
						cells[#cells + 1] = { blocks = cell_blocks, is_header = cell.name == "th", column_span = tonumber(cell.attributes.colspan or "") or 1, row_span = tonumber(cell.attributes.rowspan or "") or 1 }
					end
				end
				rows[#rows + 1] = cells
			elseif child.name == "thead" or child.name == "tbody" or child.name == "tfoot" then read_table_rows(child, rows) end
		end
	end

	-- Returns whether there is a block at any depth. Such an element can't be a part of a text.
	local function contains_blocks(element)
		--: is(element, Element)
		--: returns(Boolean)
		for _, child in ipairs(source_mapped_xml.list_child_elements(element, nil)) do if is_block(child.name) or contains_blocks(child) then return true end end
		return false
	end

	local function read_block(element, blocks)
		--: is(element, Element); is(blocks, List(Block))
		--: returns()
		local name, block_place, read_child_blocks = element.name, create_block_place(element.start_byte, element.end_byte), read_blocks
		if not read_child_blocks or footnote_elements[element] and referenced_footnote_ids[element.attributes.id or ""] then return end
		if has_role(element, "endnotes") or has_role(element, "footnotes") then
			local are_all_references_found = true
			for id in pairs(referenced_footnote_ids) do are_all_references_found = are_all_references_found and element_by_id[id] ~= nil end
			local footnote_elements_in_section = {}
			--: is(footnote_elements_in_section, List(Element))
			local function collect_footnote_elements(parent)
				--: is(parent, Element)
				--: returns()
				for _, child in ipairs(source_mapped_xml.list_child_elements(parent, nil)) do if footnote_elements[child] then footnote_elements_in_section[#footnote_elements_in_section + 1] = child else collect_footnote_elements(child) end end
			end
			collect_footnote_elements(element)
			local are_all_footnotes_referenced = #footnote_elements_in_section > 0
			for _, footnote_element in ipairs(footnote_elements_in_section) do are_all_footnotes_referenced = are_all_footnotes_referenced and referenced_footnote_ids[footnote_element.attributes.id or ""] == true end
			if are_all_references_found and are_all_footnotes_referenced then return end
		end
		local level = name:match("^h([1-6])$")
		if name == "p" or level or name == "pre" then
			local is_pre_wrap = name ~= "pre" and (element.attributes.style or ""):lower():find("%f[%w-]white%-space%s*:%s*pre%-wrap") ~= nil
			local inline_content = create_inline_content(name == "pre" or is_pre_wrap)
			local code_element, syntax = element, nil
			--: is(syntax, Optional(String))
			if name == "pre" then
				local first_node = element.child_nodes[1]
				local first_child = source_mapped_xml.list_child_elements(element, nil)[1]
				if #element.child_nodes == 1 and first_child and first_child.name == "code" then code_element = first_child end
				syntax = (" " .. (code_element.attributes.class or "") .. " " .. (element.attributes.class or "")):match("[ %-]language%-([^%s]+)") or (element.attributes.class or ""):match("^sourceCode ([^%s]+)")
				-- A line break right after the start tag isn't content (HTML standard, 13.1.2.5).
				local is_text = first_node ~= nil and first_node.discriminator == "text"
				if first_node and is_text and text:find("^\r?\n", first_node.start_byte + 1) then first_node.start_byte = (text:find("\n", first_node.start_byte + 1, true) or 1) end
			end
			read_child_nodes(inline_content, code_element)
			local block = finish_text_block(inline_content, function(block_text, marks)
				if name == "pre" then return { discriminator = "code", text = block_text, marks = marks, language = syntax } end
				if level then return { discriminator = "heading", text = block_text, marks = marks, level = tonumber(level) or 1, name = element.attributes.id } end
				return create_paragraph(block_text, marks)
			end, block_place, name == "pre" and "code" or is_pre_wrap and "pre-wrap" or "text", code_element.inner_start_byte)
			-- Many programs write empty paragraphs. They are kept.
			return add_block(blocks, block, block_place)
		elseif name == "ul" or name == "ol" or name == "menu" then
			local items = {}
			--: is(items, List(documents.ListItem))
			for _, item_element in ipairs(source_mapped_xml.list_child_elements(element, nil)) do
				if item_element.name == "li" and not (footnote_elements[item_element] and referenced_footnote_ids[item_element.attributes.id or ""]) then
					local item_blocks, is_checked = {}, nil
					--: is(item_blocks, List(Block)); is(is_checked, Optional(Boolean))
					local function find_checkbox(parent, depth)
						--: is(parent, Element); is(depth, Number)
						--: returns()
						for i, node in ipairs(parent.child_nodes) do
							if node.discriminator == "element" then
								if node.name == "input" and node.attributes.type == "checkbox" then
									is_checked = node.attributes.checked ~= nil
									table.remove(parent.child_nodes, i)
								elseif depth < 2 then find_checkbox(node, depth + 1) end
								return
							elseif text:find("^%s*%S", node.start_byte + 1) and (text:find("%S", node.start_byte + 1) or 0) <= node.end_byte then return end
						end
					end
					find_checkbox(item_element, 0)
					read_child_blocks(item_element, item_blocks)
					items[#items + 1] = { blocks = item_blocks, is_checked = is_checked }
				end
			end
			if #items > 0 then add_block(blocks, { discriminator = "list", items = items, is_ordered = name == "ol", first_item_number = tonumber(element.attributes.start or "") or 1 }, block_place) end
		elseif name == "blockquote" then
			local child_blocks = {}
			--: is(child_blocks, List(Block))
			read_child_blocks(element, child_blocks)
			add_block(blocks, { discriminator = "quote", blocks = child_blocks }, block_place)
		elseif name == "table" then
			local rows, caption = {}, source_mapped_xml.find_child_element(element, "caption")
			--: is(rows, List(List(documents.DocumentTableCell)))
			if caption then read_block(caption, blocks) end
			read_table_rows(element, rows)
			add_block(blocks, { discriminator = "table", rows = rows }, block_place)
		elseif name == "hr" then add_block(blocks, { discriminator = "thematic break" }, block_place)
		elseif GROUP_ROLE_BY_ELEMENT_NAME[name] then
			local child_blocks = {}
			--: is(child_blocks, List(Block))
			read_child_blocks(element, child_blocks)
			add_block(blocks, { discriminator = "group", group_role = GROUP_ROLE_BY_ELEMENT_NAME[name] or name, blocks = child_blocks }, block_place)
		else read_child_blocks(element, blocks) end
	end

	read_blocks = function(element, blocks)
		--: is(element, Element); is(blocks, List(Block))
		--: returns()
		local inline_content, first_byte, end_byte = nil, 0, 0
		--: is(inline_content, Optional(InlineContent))
		local function finish_paragraph()
			local finished_content = inline_content
			inline_content = nil
			if not finished_content then return end
			finished_content.text_builder.remove_last_character(" ")
			if finished_content.text_builder.get_byte_length() == 0 and #finished_content.text_builder.marks == 0 then return end
			local block_place = create_block_place(first_byte, end_byte)
			local block = finish_text_block(finished_content, create_paragraph, block_place, "text", nil)
			add_block(blocks, block, block_place)
		end
		for _, node in ipairs(element.child_nodes) do
			if pause_if_slice_is_over then pause_if_slice_is_over() end
			if node.discriminator == "element" and (is_block(node.name) or not HIDDEN_ELEMENTS[node.name] and contains_blocks(node)) then
				finish_paragraph()
				read_block(node, blocks)
			else
				local current_content = inline_content or create_inline_content(false)
				if not inline_content then inline_content, first_byte = current_content, node.start_byte end
				local previous_byte_length = current_content.text_builder.get_byte_length()
				local read_node = read_inline_node
				if read_node then read_node(current_content, node) end
				local is_element = node.discriminator == "element"
				if current_content.text_builder.get_byte_length() > previous_byte_length or is_element then end_byte = node.end_byte end
			end
		end
		finish_paragraph()
	end
	if not parsed_document.start_place then parsed_document.start_place = { part_index = part_index, source_start_byte = body.inner_start_byte, source_end_byte = body.inner_start_byte, line_prefix = "" } end
	local read_body = read_blocks
	if read_body then read_body(body, parsed_document.blocks) end
	return nil
end

local function serialize_text(text)
	--: is(text, String)
	--: returns(String)
	return (source_mapped_xml.escape_text(text):gsub("\n", "<br/>\n"))
end

-- The same for text in an element with `white-space: pre-wrap`, where a line break in the source is one in the text, too.
local function serialize_pre_wrap_text(text)
	--: is(text, String)
	--: returns(String)
	return (source_mapped_xml.escape_text(text):gsub("\n", "<br/>"))
end

local function serialize_text_in_place(text, place)
	--: is(text, String); is(place, source_mapped_document.TextPlace)
	--: returns(String)
	return place.syntax_context == "pre-wrap" and serialize_pre_wrap_text(text) or serialize_text(text)
end

-- Returns whether the text has white space that is collapsed or removed when a paragraph is shown or read.
local function has_collapsible_spaces(text)
	--: is(text, String)
	--: returns(Boolean)
	return text:find("[\t\f]") ~= nil or text:find("  ", 1, true) ~= nil or text:find("\n ", 1, true) ~= nil or text:sub(1, 1) == " " or text:sub(-1) == " "
end

local function serialize_author_attributes(mark)
	--: is(mark, Mark)
	--: returns(String)
	local author_name, suggested_at_unix_seconds = nil, nil
	--: is(author_name, Optional(String)); is(suggested_at_unix_seconds, Optional(Number))
	if mark.discriminator == "insertion" then author_name, suggested_at_unix_seconds = mark.author_name, mark.suggested_at_unix_seconds elseif mark.discriminator == "deletion" then author_name, suggested_at_unix_seconds = mark.author_name, mark.suggested_at_unix_seconds else return "" end
	return (author_name and ' data-by="' .. source_mapped_xml.escape_text(author_name) .. '"' or "") .. (suggested_at_unix_seconds and ' datetime="' .. timestamps.serialize(suggested_at_unix_seconds) .. '"' or "")
end

local function serialize_title_attribute(title)
	--: is(title, Optional(String))
	--: returns(String)
	return title and ' title="' .. source_mapped_xml.escape_text(title) .. '"' or ""
end

local function serialize_size_attributes(mark)
	--: is(mark, documents.ImageMark)
	--: returns(String)
	local width, height = mark.html_width, mark.html_height
	return (width and ' width="' .. source_mapped_xml.escape_text(width) .. '"' or "") .. (height and ' height="' .. source_mapped_xml.escape_text(height) .. '"' or "")
end

-- get_footnote_markup: returns the markup of the reference to a footnote, and remembers the footnote, whose text comes after the block.
--: function HtmlMarkContext(B) return { marked_text = String, get_footnote_markup = Function({ documents.FootnoteMarkWithBlocks(B) }, { Optional(nested_markup.MarkMarkup) }) } end
-- serialize_inner_blocks: gets the blocks and their indentation. serialize_marked_text: its callback escapes a text without marks.
--: function HtmlBlockContext(B, K) return { indentation = String, serialize_inner_blocks = Function({ List(B), String }, { String }), serialize_marked_text = Function({ String, List(K), Function({ String }, { String }) }, { String }) } end
-- serialize_footnote_text: gets the number, the footnote, the indentation and a function like serialize_inner_blocks.
--: function HtmlFootnoteSerializers(B) return { create_footnote_reference_markup = Function({ Number }, { nested_markup.MarkMarkup }), serialize_footnote_text = Function({ Number, documents.FootnoteMarkWithBlocks(B), String, Function({ List(B), String }, { String }) }, { String }) } end
-- Everything that depends on the kinds of blocks and marks in the document.
-- create_html_mark_markup: returns nil to write the text without the mark. serialize_text_with_marks: see documents.nested_markup.
--: function HtmlBlockSerialization(B, K) return { serialize_html_block = Function({ B, HtmlBlockContext(B, K) }, { String }), create_html_mark_markup = Function({ K, HtmlMarkContext(B) }, { Optional(nested_markup.MarkMarkup) }), serialize_text_with_marks = nested_markup.TextWithMarksSerializer(K), footnote_serializers = HtmlFootnoteSerializers(B) } end
--: is_data_type(HtmlBlockSerialization); is_data_type(HtmlMarkContext)
--: function NumberedHtmlFootnote(B) return { footnote_number = Number, footnote_mark = documents.FootnoteMarkWithBlocks(B) } end

local function create_element_markup(name, attributes)
	--: is(name, String); is(attributes, Optional(String))
	--: returns(nested_markup.MarkMarkup)
	return { opening = "<" .. name .. (attributes or "") .. ">", closing = "</" .. name .. ">", replacement = nil }
end

-- The converters return nil if HTML can't express a mark, and call report_data_loss if something is lost.
function M.create_html_mark_converters(report_data_loss)
	--: is(report_data_loss, nested_markup.DataLossCallback)
	--: returns(document_block_converters.InlineMarkConverters(results.Content(String), B, HtmlMarkContext(B), Optional(nested_markup.MarkMarkup)))
	return {
		convert_style_mark = function(mark) return create_element_markup(ELEMENT_NAME_BY_STYLE[mark.text_style] or "span") end,
		convert_code_mark = function() return create_element_markup("code") end,
		convert_link_mark = function(mark) return create_element_markup("a", ' href="' .. source_mapped_xml.escape_text(mark.destination) .. '"' .. serialize_title_attribute(mark.title)) end,
		convert_image_mark = function(mark, context) return { opening = '<img src="' .. source_mapped_xml.escape_text(mark.destination) .. '" alt="', closing = '"' .. serialize_title_attribute(mark.title) .. serialize_size_attributes(mark) .. "/>", replacement = source_mapped_xml.escape_text(context.marked_text) } end,
		convert_formula_mark = function(mark, context)
			if mark.notation == "MathML" then return { opening = "", closing = "", replacement = mark.source } end
			if mark.notation == "Office" then
				report_data_loss("a formula", "HTML has no such formulas", context.marked_text)
				return nil
			end
			return { opening = '<span class="math ' .. (mark.is_display and "display" or "inline") .. '">', closing = "</span>", replacement = source_mapped_xml.escape_text((mark.is_display and "\\[" or "\\(") .. mark.source .. (mark.is_display and "\\]" or "\\)")) }
		end,
		convert_footnote_mark = function(mark, context) return context.get_footnote_markup(mark) end,
		convert_citation_mark = function(mark, context)
			local keys = {}
			--: is(keys, List(String))
			for _, cited_source in ipairs(mark.cited_sources) do
				keys[#keys + 1] = cited_source.key
				if cited_source.prefix .. cited_source.suffix ~= "" and not context.marked_text:find(cited_source.suffix, 1, true) then report_data_loss("what is said with a citation", "HTML only has what is cited", cited_source.key) end
			end
			return create_element_markup("span", ' class="citation" data-cites="' .. source_mapped_xml.escape_text(table.concat(keys, " ")) .. '"')
		end,
		convert_insertion_mark = function(mark) return create_element_markup("ins", serialize_author_attributes(mark)) end,
		convert_deletion_mark = function(mark) return create_element_markup("del", serialize_author_attributes(mark)) end,
		convert_comment_mark = function(mark)
			report_data_loss("a comment", "HTML has no comments for readers", mark.text)
			return nil
		end,
		convert_tag_mark = function(mark)
			report_data_loss("that something is a tag", "HTML has none", mark.name)
			return nil
		end,
		convert_embed_mark = function(mark)
			report_data_loss("embedded content", "it can't be found without the original location", mark.destination)
			return nil
		end,
		convert_placeholder_mark = function() return nil end,
		convert_unknown_mark = function(mark)
			report_data_loss("something", "it wasn't understood when it was read", mark.description)
			return nil
		end,
	}
end

local function serialize_footnote_reference(name)
	--: is(name, String)
	--: returns(String)
	return '<a href="#' .. name .. '" role="doc-noteref"><sup>' .. (name:match("%d+$") or "*") .. "</sup></a>"
end

local function serialize_element_with_blocks(name, attributes, blocks, context)
	--: is(name, String); is(attributes, String); is(blocks, List(B)); is(context, HtmlBlockContext(B, K))
	--: returns(String)
	return context.indentation .. "<" .. name .. attributes .. ">\n" .. context.serialize_inner_blocks(blocks, context.indentation .. "\t") .. context.indentation .. "</" .. name .. ">\n"
end

-- Returns the style attribute and the escape function for the text of a paragraph or heading.
local function get_white_space_handling(text)
	--: is(text, String)
	--: returns(String, Function({ String }, { String }))
	if has_collapsible_spaces(text) then return ' style="white-space: pre-wrap"', serialize_pre_wrap_text end
	return "", serialize_text
end

function M.create_html_block_converters(report_data_loss)
	--: is(report_data_loss, nested_markup.DataLossCallback)
	--: returns(document_block_converters.DocumentBlockConverters(B, K, HtmlBlockContext(B, K), String))
	return {
		convert_paragraph_block = function(block, context)
			local style_attribute, escape_text = get_white_space_handling(block.text)
			return context.indentation .. "<p" .. style_attribute .. ">" .. context.serialize_marked_text(block.text, block.marks, escape_text) .. "</p>\n"
		end,
		convert_heading_block = function(block, context)
			local style_attribute, escape_text = get_white_space_handling(block.text)
			local text, level = context.serialize_marked_text(block.text, block.marks, escape_text), math.min(block.level, 6)
			if block.level > 6 then report_data_loss(("level %d of a heading"):format(block.level), "HTML has six", block.text) end
			return context.indentation .. "<h" .. level .. (block.name and ' id="' .. source_mapped_xml.escape_text(block.name) .. '"' or "") .. style_attribute .. ">" .. text .. "</h" .. level .. ">\n"
		end,
		convert_code_block = function(block, context)
			return context.indentation .. "<pre><code" .. (block.language and ' class="language-' .. source_mapped_xml.escape_text(block.language) .. '"' or "") .. ">" .. context.serialize_marked_text(block.text, block.marks, source_mapped_xml.escape_text) .. (block.text:sub(-1) == "\n" and "\n" or "") .. "</code></pre>\n"
		end,
		convert_list_block = function(block, context)
			local indentation, name = context.indentation, block.is_ordered and "ol" or "ul"
			local html_segments = { indentation .. "<" .. name .. (block.is_ordered and block.first_item_number ~= 1 and ' start="' .. block.first_item_number .. '"' or "") .. ">\n" }
			--: is(html_segments, List(String))
			for _, item in ipairs(block.items) do
				local checkbox = item.is_checked ~= nil and '<input type="checkbox" disabled=""' .. (item.is_checked and " checked=\"\"" or "") .. "/>" or ""
				html_segments[#html_segments + 1] = indentation .. "<li>" .. checkbox .. "\n" .. context.serialize_inner_blocks(item.blocks, indentation .. "\t") .. indentation .. "</li>\n"
			end
			return table.concat(html_segments) .. indentation .. "</" .. name .. ">\n"
		end,
		convert_quote_block = function(block, context) return serialize_element_with_blocks("blockquote", "", block.blocks, context) end,
		convert_group_block = function(block, context)
			local name = nil
			--: is(name, Optional(String))
			for element_name, group_role in pairs(GROUP_ROLE_BY_ELEMENT_NAME) do if group_role == block.group_role and (not name or element_name < name) then name = element_name end end
			if name == "caption" then name = "figcaption" end
			return serialize_element_with_blocks(name or "div", "", block.blocks, context)
		end,
		convert_table_block = function(block, context)
			local html_segments = { context.indentation .. "<table>\n" }
			--: is(html_segments, List(String))
			for _, row in ipairs(block.rows) do
				html_segments[#html_segments + 1] = context.indentation .. "<tr>\n"
				for _, cell in ipairs(row) do
					html_segments[#html_segments + 1] = serialize_element_with_blocks(cell.is_header and "th" or "td", (cell.column_span > 1 and ' colspan="' .. cell.column_span .. '"' or "") .. (cell.row_span > 1 and ' rowspan="' .. cell.row_span .. '"' or ""), cell.blocks, context)
				end
				html_segments[#html_segments + 1] = context.indentation .. "</tr>\n"
			end
			return table.concat(html_segments) .. context.indentation .. "</table>\n"
		end,
		convert_thematic_break_block = function(_, context) return context.indentation .. "<hr/>\n" end,
		convert_unknown_block = function(block)
			report_data_loss("something", "it wasn't understood when it was read", block.description)
			return ""
		end,
	}
end

function M.create_html_footnote_serializers()
	--: returns(HtmlFootnoteSerializers(B))
	return {
		create_footnote_reference_markup = function(footnote_number) return { opening = serialize_footnote_reference("note-" .. footnote_number), closing = "", replacement = nil } end,
		serialize_footnote_text = function(footnote_number, footnote, indentation, serialize_inner_blocks)
			return indentation .. '<aside id="note-' .. footnote_number .. '" role="doc-footnote">\n' .. serialize_inner_blocks(footnote.blocks, indentation .. "\t") .. indentation .. "</aside>\n"
		end,
	}
end

-- Writes each footnote after the block with its reference, as e-books do. Footnotes are numbered from first_footnote_number.
function M.serialize_blocks_as_html(blocks, html_block_serialization, first_footnote_number)
	--: is(blocks, List(B)); is(html_block_serialization, HtmlBlockSerialization(B, K)); is(first_footnote_number, Number)
	--: returns(String)
	local last_footnote_number, pending_footnotes = first_footnote_number - 1, {}
	--: is(pending_footnotes, List(NumberedHtmlFootnote(B)))
	local function get_footnote_markup(footnote_mark)
		--: is(footnote_mark, documents.FootnoteMarkWithBlocks(B))
		--: returns(Optional(nested_markup.MarkMarkup))
		last_footnote_number = last_footnote_number + 1
		local numbered_footnote = { footnote_number = last_footnote_number, footnote_mark = footnote_mark }
		--: is(numbered_footnote, NumberedHtmlFootnote(B))
		pending_footnotes[#pending_footnotes + 1] = numbered_footnote
		return html_block_serialization.footnote_serializers.create_footnote_reference_markup(last_footnote_number)
	end
	local function serialize_marked_text(text, marks, escape_text)
		--: is(text, String); is(marks, List(K)); is(escape_text, Function({ String }, { String }))
		--: returns(String)
		return html_block_serialization.serialize_text_with_marks(text, marks, escape_text, function(mark, marked_text)
			return html_block_serialization.create_html_mark_markup(mark, { marked_text = marked_text, get_footnote_markup = get_footnote_markup })
		end)
	end
	local function serialize_inner_blocks(inner_blocks, indentation)
		--: is(inner_blocks, List(B)); is(indentation, String)
		--: returns(String)
		-- The footnotes of the outer block come after that block.
		local outer_pending_footnotes, html_segments = pending_footnotes, {}
		--: is(html_segments, List(String))
		local context = { indentation = indentation, serialize_inner_blocks = serialize_inner_blocks, serialize_marked_text = serialize_marked_text }
		--: is(context, HtmlBlockContext(B, K))
		for _, block in ipairs(inner_blocks) do
			pending_footnotes = {}
			html_segments[#html_segments + 1] = html_block_serialization.serialize_html_block(block, context)
			for _, numbered_footnote in ipairs(pending_footnotes) do html_segments[#html_segments + 1] = html_block_serialization.footnote_serializers.serialize_footnote_text(numbered_footnote.footnote_number, numbered_footnote.footnote_mark, indentation, serialize_inner_blocks) end
		end
		pending_footnotes = outer_pending_footnotes
		return table.concat(html_segments)
	end
	return serialize_inner_blocks(blocks, "")
end

local function find_free_footnote_number(parts)
	--: is(parts, List(String))
	--: returns(Number)
	local highest_number = 0
	for _, text in ipairs(parts) do for number in text:gmatch("note%-(%d+)") do highest_number = math.max(highest_number, tonumber(number) or 0) end end
	return highest_number + 1
end

-- Creates the edits that suggest a replacement. Markdown uses the same markup.
-- escaped_text: The new text as it is written in the format.
function M.create_suggestion_edits(place, change, suggestion, escaped_text)
	--: is(place, source_mapped_document.TextPlace); is(change, documents.ReplaceTextChange); is(suggestion, documents.SuggestedReplacements); is(escaped_text, String)
	--: returns(Optional(List(source_mapped_document.SourceEdit)), Optional(String))
	local author_attributes = ' data-by="' .. source_mapped_xml.escape_text(suggestion.author_name) .. '"' .. (suggestion.suggested_at_unix_seconds and ' datetime="' .. timestamps.serialize(suggestion.suggested_at_unix_seconds) .. '"' or "")
	local insertion_markup, edits = "<ins" .. author_attributes .. ">" .. escaped_text .. "</ins>", {}
	--: is(edits, List(source_mapped_document.SourceEdit))
	if change.start_byte == change.end_byte then
		local source_byte, source_segment = source_mapped_document.find_source_position(place, change.start_byte)
		source_byte = source_byte or place.insertion_byte
		if not source_byte or source_segment and source_segment.segment_context ~= "text" then return nil, "suggestions can't be added there" end
		return { { part_index = place.part_index, source_start_byte = source_byte, source_end_byte = source_byte, text = insertion_markup } }, nil
	end
	local source_segments = source_mapped_document.list_source_segments(place, change.start_byte, change.end_byte)
	for i, source_segment in ipairs(source_segments) do
		if source_segment.segment_context ~= "text" then return nil, "suggestions can't be added there" end
		local is_first, is_last = i == 1, i == #source_segments
		local previous, following = source_segments[i - 1], source_segments[i + 1]
		-- Consecutive segments without a tag in between get one <del>.
		if is_first or previous and previous.source_end_byte ~= source_segment.source_start_byte then edits[#edits + 1] = { part_index = source_segment.part_index, source_start_byte = source_segment.source_start_byte, source_end_byte = source_segment.source_start_byte, text = "<del" .. author_attributes .. ">" } end
		if is_last or following and following.source_start_byte ~= source_segment.source_end_byte then
			edits[#edits + 1] = { part_index = source_segment.part_index, source_start_byte = source_segment.source_end_byte, source_end_byte = source_segment.source_end_byte, text = "</del>" .. (is_last and change.replacement_text ~= "" and insertion_markup or "") }
		end
	end
	return edits, nil
end

-- Creates the edits that remove a mark. Markdown and Org use it too. keeps_text: as in source_mapped_document.DocumentSyntax.
function M.create_unmark_edits(parts, block, place, mark, parsed_document, keeps_text)
	--: is(parts, List(String)); is(block, documents.TextBlock); is(place, source_mapped_document.TextPlace); is(mark, Mark); is(parsed_document, ParsedDocument); is(keeps_text, Boolean)
	--: returns(Optional(List(source_mapped_document.SourceEdit)), Optional(String))
	local mark_place = parsed_document.mark_places[mark]
	if mark_place and keeps_text and mark_place.inner_start_byte == mark_place.inner_end_byte and mark.start_byte < mark.end_byte then
		-- The text is from an attribute, or was made from the content.
		return { { part_index = mark_place.part_index, source_start_byte = mark_place.source_start_byte, source_end_byte = mark_place.source_end_byte, text = serialize_text_in_place(block.text:sub(mark.start_byte + 1, mark.end_byte), place) } }, nil
	end
	return source_mapped_document.create_unwrapping_edits(parts, block, place, mark, parsed_document, keeps_text)
end

-- Creates the DocumentSyntax for HTML. parse: Parses the parts of the document, because EPUB has several.
local function parse(parts, pause_if_slice_is_over)
	--: is(parts, List(String)); is(pause_if_slice_is_over, Optional(Function({}, {})))
	--: returns(Optional(ParsedDocument), Optional(String))
	local parsed_document, text = source_mapped_document.create_parsed_document(), parts[1] or ""
	local error_message = M.add_page(parsed_document, 1, text, text:find("^%s*<%?xml") ~= nil, pause_if_slice_is_over)
	if error_message then return nil, error_message end
	return parsed_document, nil
end

function M.create_html_document_syntax(html_serializer)
	--: is(html_serializer, html_serializers.HtmlSerializer)
	--: returns(source_mapped_document.DocumentSyntax)
	local function serialize_without_losses(blocks, first_footnote_number)
		--: is(blocks, List(Block)); is(first_footnote_number, Number)
		--: returns(Optional(String), Optional(String))
		local text, data_loss_message = nested_markup.serialize_and_return_first_data_loss(function(report_data_loss) return html_serializer.serialize_document_blocks_as_html(blocks, report_data_loss, first_footnote_number) end)
		if data_loss_message then return nil, data_loss_message end
		return text, nil
	end
	return {
		parse = parse,
		escape_text = function(text, place, source_segment)
			--: is(text, String)
			if source_segment.segment_context == "formula" then return nil, "a formula is changed as a whole: take it away and add another" end
			if place.syntax_context == "code" then return source_mapped_xml.escape_text(text), nil end
			if source_segment.segment_context == "attribute" then return source_mapped_xml.escape_text(text), nil end
			return serialize_text_in_place(text, place), nil
		end,
		escape_first_text = function(text, place)
			--: is(text, String)
			if place.syntax_context == "code" then return source_mapped_xml.escape_text(text), nil end
			return serialize_text_in_place(text, place), nil
		end,
		create_mark_edits = function(parts, block, place, mark, parsed_document)
			if mark.discriminator == "footnote" then
				local paragraph_place = parsed_document.block_places[block]
				if not paragraph_place then return nil, "no note can be put here" end
				local footnote_number = find_free_footnote_number(parts)
				local name = "note-" .. footnote_number
				local text, error_message = serialize_without_losses(mark.blocks, footnote_number + 1)
				if not text then return nil, error_message end
				local edits = source_mapped_document.create_wrapping_edits(parts, block, place, mark, parsed_document, serialize_footnote_reference(name), "")
				if not edits then return nil, "a note is at a place, and not on a text" end
				edits[#edits + 1] = { part_index = paragraph_place.part_index, source_start_byte = paragraph_place.source_end_byte, source_end_byte = paragraph_place.source_end_byte, text = "\n" .. paragraph_place.line_prefix .. '<aside id="' .. name .. '" role="doc-footnote">\n' .. text .. "</aside>" }
				return edits, nil
			end
			local data_loss_message = nil
			--: is(data_loss_message, Optional(String))
			local marked_text = block.text:sub(mark.start_byte + 1, mark.end_byte)
			local mark_markup = html_serializer.serialize_inline_mark_as_html(mark, marked_text, function(lost_item, reason) data_loss_message = data_loss_message or lost_item .. ": " .. reason end)
			if not mark_markup or data_loss_message then return nil, data_loss_message or "HTML has nothing for this" end
			local replacement = mark_markup.replacement
			if not replacement then return source_mapped_document.create_wrapping_edits(parts, block, place, mark, parsed_document, mark_markup.opening, mark_markup.closing) end
			return source_mapped_document.create_replacing_edits(parts, block, place, mark, parsed_document, mark_markup.opening .. replacement .. mark_markup.closing)
		end,
		create_unmark_edits = function(parts, block, place, mark, parsed_document, keeps_text) return M.create_unmark_edits(parts, block, place, mark, parsed_document, keeps_text) end,
		serialize_blocks = function(parts, blocks, block_place)
			local text, error_message = serialize_without_losses(blocks, find_free_footnote_number(parts))
			if not text then return nil, error_message end
			local line_prefix = block_place and block_place.line_prefix or ""
			-- Only the first line is indented, because line breaks and spaces in <pre> belong to the text.
			return "\n" .. line_prefix .. text:gsub("\n$", ""), nil
		end,
		create_suggestion_edits = function(_, _, place, change, suggestion) return M.create_suggestion_edits(place, change, suggestion, serialize_text_in_place(change.replacement_text, place)) end,
		complete_edits = function(_, edits) return edits end,
	}
end

function M.create_reader(html_document_syntax, event_loop, run_in_slices)
	--: is(html_document_syntax, source_mapped_document.DocumentSyntax); is(event_loop, results.EventLoop); is(run_in_slices, results.RunInSlices)
	--: returns(documents.DocumentReader)
	return { supported_formats = { M.FORMAT }, read_document = function(serialized_document, callback)
		--: is(serialized_document, documents.SerializedDocument)
		--: is(callback, results.ResultCallback(results.WithDataLosses(documents.Document)))
		return document_parsing_session.read_document_in_slices(run_in_slices, serialized_document.content, false, function(session, content)
			local parsed_document, error_message = html_document_syntax.parse({ content }, session.pause_if_slice_is_over)
			if not parsed_document then return nil, error_message or "" end
			return source_mapped_document.create_document(event_loop, M.FORMAT, html_document_syntax, { content = content, part_texts = { content }, parsed_document = parsed_document, pack_parts = source_mapped_document.pack_text(event_loop), add_format_functions = function(document, new_parsed_document) document.link_targets = source_mapped_document.find_link_targets(new_parsed_document, source_mapped_document.resolve_fragment) end, is_text = true }), nil
		end, callback)
	end }
end

function M.create_writer(html_serializer, event_loop)
	--: is(html_serializer, html_serializers.HtmlSerializer); is(event_loop, results.EventLoop)
	--: returns(documents.DocumentWriter)
	return { supported_formats = { M.FORMAT }, write_document = function(new_document, callback)
		--: is(new_document, documents.NewDocument)
		--: is(callback, results.ResultCallback(results.WithDataLosses(String)))
		local data_losses = {}
		--: is(data_losses, List(results.DataLoss))
		local text = html_serializer.serialize_document_blocks_as_html(new_document.blocks, nested_markup.create_data_loss_collecting_callback(data_losses), 1)
		return results.deliver_later(event_loop, callback, results.success_with_data_losses("<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n<title>" .. source_mapped_xml.escape_text(new_document.title or "") .. "</title>\n</head>\n<body>\n" .. text .. "</body>\n</html>\n", data_losses))
	end }
end

return M
