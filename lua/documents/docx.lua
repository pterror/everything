-- Reads Word documents (docx; ECMA-376, part 1), which can be changed in place: only the XML around a change is rewritten.
--
-- Generated text, such as a table of contents or a page number, is in the text, but can't be changed. Suggestions are Word's tracked
-- changes. Those of formatting and of whole paragraphs or rows aren't read.
-- These can't be added: images, citations, TeX formulas, and lists if the document has no numbering for them.
local zip_archive = require("documents.archive")
local timestamps = require("documents.timestamps")
local documents = require("documents.document")
local document_parsing_session = require("documents.document_parsing_session")
local json = require("web.json")
local results = require("results")
local source_mapped_document = require("documents.source_mapped_document")
local source_mapped_xml = require("documents.source_mapped_xml")
local json_schema = require("net.json_schema")
local zip_format = require("files.formats.zip")

local M = {}

--: local Block = documents.DocumentBlock
--: local TextBlock = documents.TextBlock
--: local Mark = documents.InlineMark
--: local Element = source_mapped_xml.SourceElement
--: local ParsedDocument = source_mapped_document.ParsedDocument
--: local SourceEdit = source_mapped_document.SourceEdit

M.FORMAT = { name = "Word (docx)", file_extension = "docx" } --: is(M.FORMAT, documents.DocumentFormat)

-- Indexes of the part texts.
local BODY_PART, FOOTNOTES_PART, ENDNOTES_PART, COMMENTS_PART, RELATIONSHIPS_PART, STYLES_PART, NUMBERING_PART, CORE_PROPERTIES_PART, CONTENT_TYPES_PART = 1, 2, 3, 4, 5, 6, 7, 8, 9
local PART_NAMES = { [FOOTNOTES_PART] = "footnotes", [ENDNOTES_PART] = "endnotes", [COMMENTS_PART] = "comments", [STYLES_PART] = "styles", [NUMBERING_PART] = "numbering" }
--: is(PART_NAMES, Map(Number, String))
local WORDPROCESSINGML_NAMESPACE = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
-- For parts that a change can add to the file.
local EMPTY_PART_XML = { [FOOTNOTES_PART] = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<w:footnotes xmlns:w="' .. WORDPROCESSINGML_NAMESPACE .. '"></w:footnotes>', [COMMENTS_PART] = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<w:comments xmlns:w="' .. WORDPROCESSINGML_NAMESPACE .. '"></w:comments>' }
--: is(EMPTY_PART_XML, Map(Number, String))

-- The order in section 17.3.2.28, which a program can insist on.
local RUN_PROPERTY_ORDER = {}
--: is(RUN_PROPERTY_ORDER, Map(String, Number))
do
	local count = 0
	for name in ("rStyle rFonts b bCs i iCs caps smallCaps strike dstrike outline shadow emboss imprint noProof snapToGrid vanish webHidden color spacing w kern position sz szCs highlight u effect bdr shd fitText vertAlign rtl cs em lang " ..
		"eastAsianLayout specVanish oMath"):gmatch("%S+") do
		count = count + 1
		RUN_PROPERTY_ORDER[name] = count
	end
end
local FIXED_WIDTH_FONTS = { ["Courier New"] = true, Consolas = true, Courier = true, ["Liberation Mono"] = true, Menlo = true, ["DejaVu Sans Mono"] = true }
--: is(FIXED_WIDTH_FONTS, Set(String))
local RUN_PROPERTY_XML_BY_STYLE = { emphasized = "<w:i/>", strong = "<w:b/>", struck = "<w:strike/>", underlined = '<w:u w:val="single"/>', raised = '<w:vertAlign w:val="superscript"/>', lowered = '<w:vertAlign w:val="subscript"/>', highlighted = '<w:highlight w:val="yellow"/>', code = '<w:rFonts w:ascii="Courier New" w:hAnsi="Courier New" w:cs="Courier New"/>' }
--: is(RUN_PROPERTY_XML_BY_STYLE, Map(String, String))
local PROPERTY_NAMES_BY_STYLE = { emphasized = "i iCs", strong = "b bCs", struck = "strike dstrike", underlined = "u", raised = "vertAlign", lowered = "vertAlign", highlighted = "highlight", code = "rFonts" }
--: is(PROPERTY_NAMES_BY_STYLE, Map(String, String))

local NO_FIELDS = {} --: is(NO_FIELDS, json_schema.Fields)
local find_child_element, list_child_elements = source_mapped_xml.find_child_element, source_mapped_xml.list_child_elements
local function find_child_value(element, name)
	--: is(element, Optional(Element)); is(name, String)
	--: returns(Optional(String))
	local child_element = element and find_child_element(element, name)
	return child_element and source_mapped_xml.find_attribute_by_local_name(child_element, "val")
end
local function is_property_on(element, name)
	--: is(element, Optional(Element)); is(name, String)
	--: returns(Boolean)
	local child_element = element and find_child_element(element, name)
	if not child_element then return false end
	local value = source_mapped_xml.find_attribute_by_local_name(child_element, "val")
	return value ~= "0" and value ~= "false" and value ~= "none" and value ~= "off"
end

--: Style = { name = String, parent_style_id = Optional(String), heading_level = Optional(Number), numbering_id = Optional(String), numbering_level = Number, inline_styles = Set(String) }
--: NumberingLevel = { is_ordered = Boolean, first_item_number = Number }
--: ComplexField = { instruction = String, is_result = Boolean, start_byte = Number, source_start_byte = Number, inner_start_byte = Number }

local function update_inline_styles(properties, inline_styles)
	--: is(properties, Optional(Element)); is(inline_styles, Set(String))
	--: returns()
	for _, property_style in ipairs({ { "i", "emphasized" }, { "b", "strong" }, { "strike", "struck" }, { "dstrike", "struck" }, { "u", "underlined" }, { "highlight", "highlighted" } }) do
		local name, inline_style = property_style[1] or "", property_style[2] or ""
		if properties and find_child_element(properties, name) then
			if is_property_on(properties, name) then inline_styles[inline_style] = true else inline_styles[inline_style] = nil end
		end
	end
	local vertical_alignment = find_child_value(properties, "vertAlign")
	if vertical_alignment == "superscript" then inline_styles.raised = true elseif vertical_alignment == "subscript" then inline_styles.lowered = true end
	local fonts = properties and find_child_element(properties, "rFonts")
	if fonts and FIXED_WIDTH_FONTS[source_mapped_xml.find_attribute_by_local_name(fonts, "ascii") or ""] then inline_styles.code = true end
end

local function parse_parts(part_texts, pause_if_slice_is_over)
	--: is(part_texts, List(String)); is(pause_if_slice_is_over, Optional(Function({}, {})))
	--: returns(Optional(ParsedDocument), Optional(String))
	local parsed_document = source_mapped_document.create_parsed_document()
	local root_elements = {}
	--: is(root_elements, List(Element))
	for part_index, text in ipairs(part_texts) do
		local document_node, error_message = source_mapped_xml.parse(text, "XML", pause_if_slice_is_over)
		if not document_node then return nil, error_message end
		root_elements[part_index] = list_child_elements(document_node, nil)[1] or document_node
	end
	local function get_root_element(part_index)
		--: is(part_index, Number)
		--: returns(Element)
		return root_elements[part_index] or error("a part is missing", 0)
	end

	local style_by_id, target_by_relationship_id, numbering_levels_by_id = {}, {}, {}
	--: is(style_by_id, Map(String, Style)); is(target_by_relationship_id, Map(String, String)); is(numbering_levels_by_id, Map(String, Map(String, NumberingLevel)))
	local default_style_id = nil
	--: is(default_style_id, Optional(String))
	for _, style_element in ipairs(list_child_elements(get_root_element(STYLES_PART), "style")) do
		local id, paragraph_properties = source_mapped_xml.find_attribute_by_local_name(style_element, "styleId") or "", find_child_element(style_element, "pPr")
		local numbering_properties = paragraph_properties and find_child_element(paragraph_properties, "numPr")
		local inline_styles = {}
		--: is(inline_styles, Set(String))
		update_inline_styles(find_child_element(style_element, "rPr"), inline_styles)
		local name, outline_level = find_child_value(style_element, "name") or id, find_child_value(paragraph_properties, "outlineLvl")
		style_by_id[id] = { name = name, parent_style_id = find_child_value(style_element, "basedOn"), heading_level = tonumber(name:lower():match("^heading (%d)$") or "") or outline_level and (tonumber(outline_level) or 9) < 9 and (tonumber(outline_level) or 0) + 1 or nil,
			numbering_id = find_child_value(numbering_properties, "numId"), numbering_level = tonumber(find_child_value(numbering_properties, "ilvl") or "") or 0, inline_styles = inline_styles }
		if source_mapped_xml.find_attribute_by_local_name(style_element, "default") and source_mapped_xml.find_attribute_by_local_name(style_element, "type") == "paragraph" then default_style_id = id end
	end
	-- Returns the first value in the style and its ancestors.
	local function find_in_styles(id, get_value)
		--: is(id, Optional(String)); is(get_value, Function({ Style }, { Optional(T) }))
		--: returns(Optional(T))
		local depth = 0
		while id and depth < 20 do
			local style = style_by_id[id]
			if not style then return nil end
			local value = get_value(style)
			if value ~= nil then return value end
			id, depth = style.parent_style_id, depth + 1
		end
		return nil
	end
	for _, relationship in ipairs(list_child_elements(get_root_element(RELATIONSHIPS_PART), nil)) do target_by_relationship_id[source_mapped_xml.find_attribute_by_local_name(relationship, "Id") or ""] = source_mapped_xml.find_attribute_by_local_name(relationship, "Target") end
	do
		local levels_by_abstract_id = {}
		--: is(levels_by_abstract_id, Map(String, Map(String, NumberingLevel)))
		for _, abstract_numbering in ipairs(list_child_elements(get_root_element(NUMBERING_PART), "abstractNum")) do
			local levels = {}
			--: is(levels, Map(String, NumberingLevel))
			for _, level in ipairs(list_child_elements(abstract_numbering, "lvl")) do
				levels[source_mapped_xml.find_attribute_by_local_name(level, "ilvl") or "0"] = { is_ordered = (find_child_value(level, "numFmt") or "decimal") ~= "bullet" and find_child_value(level, "numFmt") ~= "none", first_item_number = tonumber(find_child_value(level, "start") or "") or 1 }
			end
			levels_by_abstract_id[source_mapped_xml.find_attribute_by_local_name(abstract_numbering, "abstractNumId") or ""] = levels
		end
		for _, numbering in ipairs(list_child_elements(get_root_element(NUMBERING_PART), "num")) do
			local levels = {}
			--: is(levels, Map(String, NumberingLevel))
			for level, numbering_level in pairs(levels_by_abstract_id[find_child_value(numbering, "abstractNumId") or ""] or {}) do levels[level] = numbering_level end
			for _, level_override in ipairs(list_child_elements(numbering, "lvlOverride")) do
				local level = source_mapped_xml.find_attribute_by_local_name(level_override, "ilvl") or "0"
				local start_override, numbering_level = tonumber(find_child_value(level_override, "startOverride") or ""), levels[level]
				if start_override then levels[level] = { is_ordered = not numbering_level or numbering_level.is_ordered, first_item_number = start_override } end
			end
			numbering_levels_by_id[source_mapped_xml.find_attribute_by_local_name(numbering, "numId") or ""] = levels
		end
	end
	for _, property_element in ipairs(list_child_elements(get_root_element(CORE_PROPERTIES_PART), nil)) do
		local property_text = source_mapped_xml.get_text_content(part_texts[CORE_PROPERTIES_PART] or "", property_element, false)
		if property_element.name == "title" and property_text ~= "" then parsed_document.title = property_text end
		if property_element.name == "creator" then for name in property_text:gmatch("[^;]+") do parsed_document.author_names[#parsed_document.author_names + 1] = name:match("^%s*(.-)%s*$") end end
	end
	local note_by_key, comment_by_id = {}, {}
	--: is(note_by_key, Map(String, { part_index = Number, element = Element })); is(comment_by_id, Map(String, Element))
	for part_index, name in pairs({ [FOOTNOTES_PART] = "footnote", [ENDNOTES_PART] = "endnote" }) do
		for _, note_element in ipairs(list_child_elements(get_root_element(part_index), name)) do note_by_key[name .. (source_mapped_xml.find_attribute_by_local_name(note_element, "id") or "")] = { part_index = part_index, element = note_element } end
	end
	for _, comment_element in ipairs(list_child_elements(get_root_element(COMMENTS_PART), "comment")) do comment_by_id[source_mapped_xml.find_attribute_by_local_name(comment_element, "id") or ""] = comment_element end

	local add_blocks = nil
	--: is(add_blocks, Optional(Function({ Number, Element, List(Block) }, {})))

	--: OpenList = { list_block = documents.ListBlock, numbering_id = String, numbering_level = Number, block_place = source_mapped_document.BlockPlace }
	--: ParsedParagraph = { block = Block, numbering_id = Optional(String), numbering_level = Number, is_quote = Boolean }
	local function parse_paragraph(part_index, element)
		--: is(part_index, Number); is(element, Element)
		--: returns(ParsedParagraph)
		local part_text, text_builder = part_texts[part_index] or "", source_mapped_document.create_text_builder(part_index, parsed_document.mark_places)
		local paragraph_properties = find_child_element(element, "pPr")
		local style_id = find_child_value(paragraph_properties, "pStyle") or default_style_id
		local set_active_styles, first_bookmark_name, is_thematic_break = source_mapped_document.create_style_tracker(text_builder), nil, false
		--: is(first_bookmark_name, Optional(String))
		local open_fields, comment_start_by_id = {}, {}
		--: is(open_fields, List(ComplexField)); is(comment_start_by_id, Map(String, Element))
		local comment_start_byte_by_id = {}
		--: is(comment_start_byte_by_id, Map(String, Number))

		local function add_field_mark(field, end_source_start_byte, end_source_end_byte)
			--: is(field, ComplexField); is(end_source_start_byte, Number); is(end_source_end_byte, Number)
			--: returns()
			local instruction = field.instruction:match("^%s*(.-)%s*$") or ""
			local field_type, field_arguments = instruction:match("^(%S*)%s*(.*)$")
			field_arguments = field_arguments or ""
			local function add_mark(inline_mark)
				--: is(inline_mark, Mark)
				--: returns()
				text_builder.add_mark(inline_mark, field.source_start_byte, field.inner_start_byte, end_source_start_byte, end_source_end_byte)
			end
			local start_byte, end_byte = field.start_byte, text_builder.get_byte_length()
			if field_type == "HYPERLINK" then
				local anchor = field_arguments:match('\\l%s+"([^"]*)"')
				local url = field_arguments:match('^"([^"]*)"') or not anchor and field_arguments:match("^(%S+)") or ""
				return add_mark({ discriminator = "link", start_byte = start_byte, end_byte = end_byte, destination = url .. (anchor and "#" .. anchor or ""), title = field_arguments:match('\\o%s+"([^"]*)"') })
			end
			local cited_sources = {}
			--: is(cited_sources, List(documents.CitedSource))
			if field_type == "CITATION" then
				cited_sources[1] = { key = field_arguments:match("^(%S+)") or "", prefix = field_arguments:match('\\f%s+"([^"]*)"') or "", suffix = field_arguments:match('\\s%s+"([^"]*)"') or (field_arguments:match("\\p%s+(%S+)") and "p. " .. (field_arguments:match("\\p%s+(%S+)") or "")) or "" }
				for key in field_arguments:gmatch("\\m%s+(%S+)") do cited_sources[#cited_sources + 1] = { key = key, prefix = "", suffix = "" } end
			elseif instruction:find("CSL_CITATION", 1, true) then
				-- Zotero and Mendeley store the citation as JSON.
				local csl_citation = json_schema.fields_from_json(json.parse(instruction:match("(%{.*%})") or "", 50)) or NO_FIELDS
				for _, citation_item in ipairs(json_schema.items_from_json(csl_citation.citationItems) or {}) do
					local item = json_schema.fields_from_json(citation_item) or NO_FIELDS
					local item_data = json_schema.fields_from_json(item.itemData) or NO_FIELDS
					local key, locator = item_data["citation-key"] or item_data.id or item.id, json_schema.text_from_json(item.locator)
					cited_sources[#cited_sources + 1] = { key = (type(key) == "string" or type(key) == "number") and tostring(key) or "?", prefix = json_schema.text_from_json(item.prefix) or "", suffix = (locator and "p. " .. locator or "") .. (json_schema.text_from_json(item.suffix) or "") }
				end
			end
			if #cited_sources > 0 then return add_mark({ discriminator = "citation", start_byte = start_byte, end_byte = end_byte, cited_sources = cited_sources }) end
			add_mark({ discriminator = "unknown", start_byte = start_byte, end_byte = end_byte, description = "field " .. (field_type or "") })
		end

		-- Returns "field" for generated text, which can't be changed. Otherwise, the name of the element with the text ("element" for a tab or
		-- line break) and where the properties of its run are in the source, such as "t:120:133".
		local function get_segment_context(run, text_element_name)
			--: is(run, Element); is(text_element_name, String)
			--: returns(String)
			for _, field in ipairs(open_fields) do
				if field.is_result and not field.instruction:find("^%s*HYPERLINK") then return "field" end
			end
			local run_properties = find_child_element(run, "rPr")
			return ("%s:%d:%d"):format(text_element_name, run_properties and run_properties.start_byte or run.inner_start_byte, run_properties and run_properties.end_byte or run.inner_start_byte)
		end

		local add_inline_content = nil
		--: is(add_inline_content, Optional(Function({ Element }, {})))
		local function add_run(run_element)
			--: is(run_element, Element)
			--: returns()
			local run_properties, inline_styles = find_child_element(run_element, "rPr"), {}
			--: is(inline_styles, Set(String))
			local run_style_id = find_child_value(run_properties, "rStyle")
			for inline_style in pairs(find_in_styles(style_id, function(one) return next(one.inline_styles) and one.inline_styles or nil end) or {}) do
				-- The other formatting of a paragraph style, such as a bold heading, follows from what the paragraph is.
				if inline_style == "code" then inline_styles[inline_style] = true end
			end
			local run_style = run_style_id and style_by_id[run_style_id]
			if run_style then
				local lowercase_style_name = run_style.name:lower()
				if lowercase_style_name:find("hyperlink", 1, true) or lowercase_style_name:find("note reference", 1, true) or lowercase_style_name:find("footnote", 1, true) or lowercase_style_name:find("annotation", 1, true) then
					-- Links, notes and comments have marks of their own.
					inline_styles.raised = nil
				else
					for inline_style in pairs(find_in_styles(run_style_id, function(one) return next(one.inline_styles) and one.inline_styles or nil end) or {}) do inline_styles[inline_style] = true end
				end
				if lowercase_style_name:find("verbatim", 1, true) or lowercase_style_name == "source text" or lowercase_style_name == "html code" or lowercase_style_name:find("code", 1, true) then inline_styles.code = true end
			end
			update_inline_styles(run_properties, inline_styles)
			local is_instruction = false
			for _, one in ipairs(list_child_elements(run_element, nil)) do is_instruction = is_instruction or one.name == "fldChar" or one.name == "instrText" end
			local is_reference = find_child_element(run_element, "footnoteReference") ~= nil or find_child_element(run_element, "endnoteReference") ~= nil or find_child_element(run_element, "commentReference") ~= nil
			if not is_instruction and not is_reference then set_active_styles(inline_styles) end
			for _, run_child in ipairs(list_child_elements(run_element, nil)) do
				local start_byte = text_builder.get_byte_length()
				if run_child.name == "t" or run_child.name == "delText" then
					local is_hidden = false
					for _, field in ipairs(open_fields) do is_hidden = is_hidden or not field.is_result end
					if not is_hidden then
						for _, node in ipairs(run_child.child_nodes) do
							if node.discriminator == "text" then
								source_mapped_xml.decode_text_segments(part_text, node.start_byte, node.end_byte, false, function(decoded_text, segment_start_byte, segment_end_byte, is_exact) text_builder.add_text(decoded_text, segment_start_byte, segment_end_byte, is_exact, get_segment_context(run_element, run_child.name)) end)
							else continue end
						end
					end
				elseif run_child.name == "tab" or run_child.name == "ptab" then text_builder.add_text("\t", run_child.start_byte, run_child.end_byte, false, get_segment_context(run_element, "element"))
				elseif run_child.name == "br" or run_child.name == "cr" then
					if (source_mapped_xml.find_attribute_by_local_name(run_child, "type") or "") ~= "page" then text_builder.add_text("\n", run_child.start_byte, run_child.end_byte, false, get_segment_context(run_element, "element")) end
				elseif run_child.name == "noBreakHyphen" then text_builder.add_text("\226\128\145", run_child.start_byte, run_child.end_byte, false, get_segment_context(run_element, "element"))
				elseif run_child.name == "fldChar" then
					local field_character_type, field = source_mapped_xml.find_attribute_by_local_name(run_child, "fldCharType"), open_fields[#open_fields]
					if field_character_type == "begin" then open_fields[#open_fields + 1] = { instruction = "", is_result = false, start_byte = start_byte, source_start_byte = run_element.start_byte, inner_start_byte = run_element.end_byte }
					elseif field_character_type == "separate" and field then field.is_result, field.start_byte, field.inner_start_byte = true, start_byte, run_element.end_byte
					elseif field_character_type == "end" and field then
						table.remove(open_fields)
						add_field_mark(field, run_element.start_byte, run_element.end_byte)
					end
				elseif run_child.name == "instrText" then
					local field = open_fields[#open_fields]
					if field then field.instruction = field.instruction .. source_mapped_xml.get_text_content(part_text, run_child, false) end
				elseif run_child.name == "footnoteReference" or run_child.name == "endnoteReference" then
					local note = note_by_key[run_child.name:gsub("Reference$", "") .. (source_mapped_xml.find_attribute_by_local_name(run_child, "id") or "")]
					local add_note_blocks = add_blocks
					if note and add_note_blocks then
						local note_blocks = {}
						--: is(note_blocks, List(Block))
						add_note_blocks(note.part_index, note.element, note_blocks)
						local footnote_mark = { discriminator = "footnote", start_byte = start_byte, end_byte = start_byte, blocks = note_blocks }
						--: is(footnote_mark, Mark)
						text_builder.add_mark(footnote_mark, run_element.start_byte, run_element.end_byte, run_element.end_byte, run_element.end_byte)
						parsed_document.dependent_places[footnote_mark] = { { part_index = note.part_index, source_start_byte = note.element.start_byte, inner_start_byte = note.element.start_byte, inner_end_byte = note.element.end_byte, source_end_byte = note.element.end_byte } }
					end
				elseif run_child.name == "drawing" or run_child.name == "pict" or run_child.name == "object" then
					local image_target, alt_text, is_horizontal_rule = "", nil, false
					--: is(alt_text, Optional(String))
					local function inspect_drawing(inner)
						--: is(inner, Element)
						--: returns()
						for _, descendant in ipairs(list_child_elements(inner, nil)) do
							if descendant.name == "blip" or descendant.name == "imagedata" then image_target = target_by_relationship_id[source_mapped_xml.find_attribute_by_local_name(descendant, "embed") or source_mapped_xml.find_attribute_by_local_name(descendant, "id") or source_mapped_xml.find_attribute_by_local_name(descendant, "link") or ""] or image_target end
							if descendant.name == "docPr" then alt_text = alt_text or source_mapped_xml.find_attribute_by_local_name(descendant, "descr") end
							if source_mapped_xml.find_attribute_by_local_name(descendant, "hr") == "t" then is_horizontal_rule = true end
							inspect_drawing(descendant)
						end
					end
					inspect_drawing(run_child)
					if is_horizontal_rule then is_thematic_break = true
					elseif image_target == "" then text_builder.add_mark({ discriminator = "unknown", start_byte = start_byte, end_byte = start_byte, description = run_child.name }, run_element.start_byte, run_element.end_byte, run_element.end_byte, run_element.end_byte)
					else
						text_builder.add_text(alt_text or "", run_child.start_byte, run_child.end_byte, false, "picture")
						text_builder.add_mark({ discriminator = "image", start_byte = start_byte, end_byte = text_builder.get_byte_length(), destination = image_target, title = nil }, run_element.start_byte, run_element.end_byte, run_element.end_byte, run_element.end_byte)
					end
				elseif run_child.name == "sym" then text_builder.add_mark({ discriminator = "unknown", start_byte = start_byte, end_byte = start_byte, description = "a letter of the font " .. (source_mapped_xml.find_attribute_by_local_name(run_child, "font") or "") }, run_child.start_byte, run_child.end_byte, run_child.end_byte, run_child.end_byte) end
			end
		end

		add_inline_content = function(parent_element)
			--: is(parent_element, Element)
			--: returns()
			local add_child_content = add_inline_content
			for _, child_element in ipairs(list_child_elements(parent_element, nil)) do
				if pause_if_slice_is_over then pause_if_slice_is_over() end
				local start_byte = text_builder.get_byte_length()
				local function add_element_mark(inline_mark)
					--: is(inline_mark, Mark)
					--: returns()
					text_builder.add_mark(inline_mark, child_element.start_byte, child_element.inner_start_byte, child_element.inner_end_byte, child_element.end_byte)
				end
				if child_element.name == "r" then add_run(child_element)
				elseif child_element.name == "hyperlink" then
					local anchor, relationship_target = source_mapped_xml.find_attribute_by_local_name(child_element, "anchor"), target_by_relationship_id[source_mapped_xml.find_attribute_by_local_name(child_element, "id") or ""] or ""
					if add_child_content then add_child_content(child_element) end
					add_element_mark({ discriminator = "link", start_byte = start_byte, end_byte = text_builder.get_byte_length(), destination = relationship_target .. (anchor and "#" .. anchor or ""), title = source_mapped_xml.find_attribute_by_local_name(child_element, "tooltip") })
				elseif child_element.name == "ins" or child_element.name == "moveTo" or child_element.name == "del" or child_element.name == "moveFrom" then
					local is_insertion = child_element.name == "ins" or child_element.name == "moveTo"
					if add_child_content then add_child_content(child_element) end
					local end_byte, author_name = text_builder.get_byte_length(), source_mapped_xml.find_attribute_by_local_name(child_element, "author")
					local suggested_at = timestamps.parse(source_mapped_xml.find_attribute_by_local_name(child_element, "date") or "")
					if is_insertion then add_element_mark({ discriminator = "insertion", start_byte = start_byte, end_byte = end_byte, author_name = author_name, suggested_at_unix_seconds = suggested_at })
					else add_element_mark({ discriminator = "deletion", start_byte = start_byte, end_byte = end_byte, author_name = author_name, suggested_at_unix_seconds = suggested_at }) end
				elseif child_element.name == "fldSimple" then
					local field = { instruction = source_mapped_xml.find_attribute_by_local_name(child_element, "instr") or "", is_result = true, start_byte = start_byte, source_start_byte = child_element.start_byte, inner_start_byte = child_element.inner_start_byte }
					--: is(field, ComplexField)
					open_fields[#open_fields + 1] = field
					if add_child_content then add_child_content(child_element) end
					table.remove(open_fields)
					add_field_mark(field, child_element.inner_end_byte, child_element.end_byte)
				elseif child_element.name == "oMath" or child_element.name == "oMathPara" then
					text_builder.add_text(source_mapped_xml.get_text_content(part_text, child_element, false), child_element.start_byte, child_element.end_byte, false, "formula")
					add_element_mark({ discriminator = "formula", start_byte = start_byte, end_byte = text_builder.get_byte_length(), notation = "Office", source = part_text:sub(child_element.start_byte + 1, child_element.end_byte), is_display = child_element.name == "oMathPara" })
				elseif child_element.name == "commentRangeStart" then
					local id = source_mapped_xml.find_attribute_by_local_name(child_element, "id") or ""
					comment_start_by_id[id], comment_start_byte_by_id[id] = child_element, start_byte
				elseif child_element.name == "commentRangeEnd" then
					local id = source_mapped_xml.find_attribute_by_local_name(child_element, "id") or ""
					local comment, range_start = comment_by_id[id], comment_start_by_id[id]
					if comment and range_start then
						local comment_mark = { discriminator = "comment", start_byte = comment_start_byte_by_id[id] or start_byte, end_byte = start_byte, author_name = source_mapped_xml.find_attribute_by_local_name(comment, "author"), text = source_mapped_xml.get_text_content(part_texts[COMMENTS_PART] or "", comment, false) }
						--: is(comment_mark, Mark)
						text_builder.add_mark(comment_mark, range_start.start_byte, range_start.end_byte, child_element.start_byte, child_element.end_byte)
						local dependent_places = { { part_index = COMMENTS_PART, source_start_byte = comment.start_byte, inner_start_byte = comment.start_byte, inner_end_byte = comment.end_byte, source_end_byte = comment.end_byte } }
						--: is(dependent_places, List(source_mapped_document.MarkPlace))
						for _, run_element in ipairs(list_child_elements(parent_element, "r")) do
							local reference = find_child_element(run_element, "commentReference")
							if reference and source_mapped_xml.find_attribute_by_local_name(reference, "id") == id then dependent_places[#dependent_places + 1] = { part_index = part_index, source_start_byte = run_element.start_byte, inner_start_byte = run_element.start_byte, inner_end_byte = run_element.end_byte, source_end_byte = run_element.end_byte } end
						end
						parsed_document.dependent_places[comment_mark] = dependent_places
					end
				elseif child_element.name == "bookmarkStart" then
					local bookmark_name, position_by_id = source_mapped_xml.find_attribute_by_local_name(child_element, "name"), parsed_document.id_positions[part_index] or {}
					first_bookmark_name = first_bookmark_name or bookmark_name
					if bookmark_name then position_by_id[bookmark_name] = child_element.start_byte end
					parsed_document.id_positions[part_index] = position_by_id
				elseif child_element.name == "sdt" then
					local content_element = find_child_element(child_element, "sdtContent")
					if content_element and add_child_content then add_child_content(content_element) end
				elseif child_element.name == "smartTag" or child_element.name == "customXml" or child_element.name == "dir" or child_element.name == "bdo" then if add_child_content then add_child_content(child_element) end end
			end
		end
		local add_root_content = add_inline_content
		if add_root_content then add_root_content(element) end
		set_active_styles({})
		-- A field can continue in the next paragraph, as a table of contents does.
		for field_index = #open_fields, 1, -1 do
			local field = open_fields[field_index]
			if field then text_builder.marks[#text_builder.marks + 1] = { discriminator = "unknown", start_byte = field.start_byte, end_byte = text_builder.get_byte_length(), description = "field " .. (field.instruction:match("%S+") or "") } end
		end

		local style_name = (find_in_styles(style_id, function(one) return one.name end) or ""):lower()
		local outline_level = tonumber(find_child_value(paragraph_properties, "outlineLvl") or "")
		local numbering_properties = paragraph_properties and find_child_element(paragraph_properties, "numPr")
		local numbering_id, numbering_level = find_child_value(numbering_properties, "numId"), tonumber(find_child_value(numbering_properties, "ilvl") or "")
		if not numbering_properties then
			numbering_id, numbering_level = find_in_styles(style_id, function(one) return one.numbering_id end), find_in_styles(style_id, function(one) return one.numbering_id and one.numbering_level or nil end)
		end
		local heading_level = outline_level and outline_level < 9 and outline_level + 1 or find_in_styles(style_id, function(one) return one.heading_level end)
		if style_name == "title" then heading_level = 1 end
		if numbering_id == "0" or heading_level then numbering_id = nil end
		if is_thematic_break and text_builder.get_byte_length() == 0 then return { block = { discriminator = "thematic break" }, numbering_id = nil, numbering_level = 0, is_quote = false } end
		local block = { discriminator = "paragraph", text = text_builder.get_text(), marks = text_builder.marks }
		--: is(block, TextBlock)
		if heading_level then block = { discriminator = "heading", text = text_builder.get_text(), marks = text_builder.marks, level = heading_level, name = first_bookmark_name }
		elseif style_name == "source code" or style_name == "html preformatted" or style_name == "preformatted text" or style_name == "code" then
			-- The whole block is code already.
			local other_marks = {}
			--: is(other_marks, List(Mark))
			for _, inline_mark in ipairs(text_builder.marks) do if inline_mark.discriminator == "code" then continue else other_marks[#other_marks + 1] = inline_mark end end
			block = { discriminator = "code", text = text_builder.get_text(), marks = other_marks, language = nil }
		end
		parsed_document.text_places[block] = text_builder.create_text_place("text", not element.is_single_tag and element.inner_end_byte or nil, "")
		local is_quote = style_name == "block text" or style_name == "quote" or style_name == "intense quote" or style_name == "quotations" or style_name == "block quotation"
		return { block = block, numbering_id = numbering_id, numbering_level = numbering_level or 0, is_quote = is_quote }
	end

	add_blocks = function(part_index, element, block_list)
		--: is(part_index, Number); is(element, Element); is(block_list, List(Block))
		--: returns()
		-- The outermost list comes first.
		local open_lists = {}
		--: is(open_lists, List(OpenList))
		-- Each paragraph of a quote is on its own, so the next one can continue it.
		local open_quote_index = nil --: is(open_quote_index, Optional(Number))
		local function add_child_blocks(parent_element)
			--: is(parent_element, Element)
			--: returns()
			for _, child_element in ipairs(list_child_elements(parent_element, nil)) do
				if pause_if_slice_is_over then pause_if_slice_is_over() end
				local block_place = { part_index = part_index, source_start_byte = child_element.start_byte, source_end_byte = child_element.end_byte, line_prefix = "" }
				--: is(block_place, source_mapped_document.BlockPlace)
				if child_element.name == "p" then
					local parsed_paragraph = parse_paragraph(part_index, child_element)
					local numbering_id = parsed_paragraph.numbering_id
					parsed_document.block_places[parsed_paragraph.block] = block_place
					if numbering_id then
						open_quote_index = nil
						while true do
							local innermost_list = open_lists[#open_lists]
							if not innermost_list or innermost_list.numbering_level < parsed_paragraph.numbering_level or innermost_list.numbering_level == parsed_paragraph.numbering_level and innermost_list.numbering_id == numbering_id then break end
							table.remove(open_lists)
						end
						local innermost_list = open_lists[#open_lists]
						if not innermost_list or innermost_list.numbering_level < parsed_paragraph.numbering_level then
							local numbering_levels = numbering_levels_by_id[numbering_id] or {}
							local level_definition = numbering_levels[tostring(parsed_paragraph.numbering_level)]
							local list_block = { discriminator = "list", items = {}, is_ordered = level_definition ~= nil and level_definition.is_ordered, first_item_number = level_definition and level_definition.first_item_number or 1 }
							--: is(list_block, documents.ListBlock)
							local parent_item = innermost_list and innermost_list.list_block.items[#innermost_list.list_block.items]
							if parent_item then parent_item.blocks[#parent_item.blocks + 1] = list_block else block_list[#block_list + 1] = list_block end
							local list_place = { part_index = part_index, source_start_byte = child_element.start_byte, source_end_byte = child_element.end_byte, line_prefix = "" }
							--: is(list_place, source_mapped_document.BlockPlace)
							parsed_document.block_places[list_block] = list_place
							local new_list = { list_block = list_block, numbering_id = numbering_id, numbering_level = parsed_paragraph.numbering_level, block_place = list_place } --: is(new_list, OpenList)
							local list_index = #open_lists + 1
							open_lists[list_index] = new_list
							innermost_list = open_lists[list_index]
						end
						for _, open_list in ipairs(open_lists) do open_list.block_place.source_end_byte = child_element.end_byte end
						innermost_list.list_block.items[#innermost_list.list_block.items + 1] = { blocks = { parsed_paragraph.block }, is_checked = nil }
					else
						open_lists = {}
						if parsed_paragraph.is_quote then
							local open_quote = open_quote_index and block_list[open_quote_index]
							if open_quote and open_quote.discriminator == "quote" then
								local quote_place = parsed_document.block_places[open_quote]
								if quote_place then quote_place.source_end_byte = child_element.end_byte end
								open_quote.blocks[#open_quote.blocks + 1] = parsed_paragraph.block
							else
								local quote_block = { discriminator = "quote", blocks = { parsed_paragraph.block } } --: is(quote_block, documents.QuoteBlock)
								local quote_place = { part_index = part_index, source_start_byte = child_element.start_byte, source_end_byte = child_element.end_byte, line_prefix = "" } --: is(quote_place, source_mapped_document.BlockPlace)
								open_quote_index = #block_list + 1
								block_list[open_quote_index], parsed_document.block_places[quote_block] = quote_block, quote_place
							end
						else
							open_quote_index = nil
							block_list[#block_list + 1] = parsed_paragraph.block
						end
					end
				elseif child_element.name == "tbl" then
					open_lists, open_quote_index = {}, nil
					local rows = {}
					--: is(rows, List(List(documents.DocumentTableCell)))
					local cell_above_by_column = {}
					--: is(cell_above_by_column, Map(Number, documents.DocumentTableCell))
					local function add_rows(row_group)
						--: is(row_group, Element)
						--: returns()
						for _, row in ipairs(list_child_elements(row_group, nil)) do
							if row.name == "tr" then
								local cells, is_header, column = {}, is_property_on(find_child_element(row, "trPr"), "tblHeader"), 0
								--: is(cells, List(documents.DocumentTableCell))
								for _, cell in ipairs(list_child_elements(row, nil)) do
									local inner_cell = cell.name == "sdt" and find_child_element(cell, "sdtContent")
									cell = inner_cell and find_child_element(inner_cell, "tc") or cell
									if cell.name == "tc" then
										local cell_properties = find_child_element(cell, "tcPr")
										local column_span = tonumber(find_child_value(cell_properties, "gridSpan") or "") or 1
										local vertical_merge = cell_properties and find_child_element(cell_properties, "vMerge")
										local cell_above = cell_above_by_column[column]
										if vertical_merge and (source_mapped_xml.find_attribute_by_local_name(vertical_merge, "val") or "continue") == "continue" and cell_above then cell_above.row_span = cell_above.row_span + 1
										else
											local cell_blocks = {}
											--: is(cell_blocks, List(Block))
											local add_cell_blocks = add_blocks
											if add_cell_blocks then add_cell_blocks(part_index, cell, cell_blocks) end
											local table_cell = { blocks = cell_blocks, is_header = is_header, column_span = column_span, row_span = 1 }
											--: is(table_cell, documents.DocumentTableCell)
											cells[#cells + 1], cell_above_by_column[column] = table_cell, table_cell
										end
										column = column + column_span
									end
								end
								rows[#rows + 1] = cells
							elseif row.name == "sdt" or row.name == "sdtContent" then add_rows(row) end
						end
					end
					add_rows(child_element)
					local block = { discriminator = "table", rows = rows }
					--: is(block, Block)
					block_list[#block_list + 1] = block
					parsed_document.block_places[block] = block_place
				elseif child_element.name == "sdt" then
					local content_element = find_child_element(child_element, "sdtContent")
					if content_element then add_child_blocks(content_element) end
				elseif child_element.name == "ins" or child_element.name == "customXml" then add_child_blocks(child_element)
				elseif child_element.name == "altChunk" then block_list[#block_list + 1] = { discriminator = "unknown", description = "an embedded document" } end
			end
		end
		add_child_blocks(element)
	end
	local body_element = find_child_element(get_root_element(BODY_PART), "body")
	if not body_element then return nil, "it has no document body" end
	parsed_document.start_place = { part_index = BODY_PART, source_start_byte = body_element.inner_start_byte, source_end_byte = body_element.inner_start_byte, line_prefix = "" }
	local add_body_blocks = add_blocks
	if add_body_blocks then add_body_blocks(BODY_PART, body_element, parsed_document.blocks) end
	return parsed_document, nil
end

local function escape_text(text)
	--: is(text, String)
	--: returns(String)
	-- XML can't contain these control characters, not even escaped.
	return source_mapped_xml.escape_text((text:gsub("[%z\1-\8\11\12\14-\31]", "")))
end
-- Serializes the content of a <w:t>, which is closed and opened again for a line break or tab.
local function serialize_text_content(text, text_element_name)
	--: is(text, String); is(text_element_name, String)
	--: returns(String)
	return (escape_text(text):gsub("[\n\t]", function(character) return "</w:" .. text_element_name .. "><w:" .. (character == "\n" and "br" or "tab") .. "/><w:" .. text_element_name .. ' xml:space="preserve">' end))
end
local function serialize_text(text)
	--: is(text, String)
	--: returns(String)
	return '<w:t xml:space="preserve">' .. serialize_text_content(text, "t") .. "</w:t>"
end

-- Returns the XML of the run properties with or without the style.
local function change_run_properties(run_properties, inline_style, is_wanted)
	--: is(run_properties, String); is(inline_style, String); is(is_wanted, Boolean)
	--: returns(String)
	local document_node = run_properties ~= "" and source_mapped_xml.parse(run_properties, "XML") or nil
	local properties_element = document_node and list_child_elements(document_node, nil)[1]
	local ordered_properties, replaced_names = {}, " " .. (PROPERTY_NAMES_BY_STYLE[inline_style] or "") .. " "
	--: is(ordered_properties, List({ order = Number, text = String }))
	for i, property_element in ipairs(properties_element and list_child_elements(properties_element, nil) or {}) do
		if not replaced_names:find(" " .. property_element.name .. " ", 1, true) then ordered_properties[#ordered_properties + 1] = { order = (RUN_PROPERTY_ORDER[property_element.name] or 100) + i / 1000, text = run_properties:sub(property_element.start_byte + 1, property_element.end_byte) } end
	end
	if is_wanted then ordered_properties[#ordered_properties + 1] = { order = RUN_PROPERTY_ORDER[(PROPERTY_NAMES_BY_STYLE[inline_style] or ""):match("%S+") or ""] or 100, text = RUN_PROPERTY_XML_BY_STYLE[inline_style] or "" } end
	table.sort(ordered_properties, function(a, b) return a.order < b.order end)
	local property_texts = {}
	--: is(property_texts, List(String))
	for i, ordered_property in ipairs(ordered_properties) do property_texts[i] = ordered_property.text end
	return #property_texts > 0 and "<w:rPr>" .. table.concat(property_texts) .. "</w:rPr>" or ""
end

-- source_start_byte, source_end_byte: A part of the text element of one run.
--: RunRange = { part_index = Number, source_start_byte = Number, source_end_byte = Number, text_element_name = String, run_properties = String }
-- Returns the parts of runs that contain this passage, or nil if some of it can't be split.
local function list_run_ranges(part_texts, text_place, start_byte, end_byte)
	--: is(part_texts, List(String)); is(text_place, source_mapped_document.TextPlace); is(start_byte, Number); is(end_byte, Number)
	--: returns(Optional(List(RunRange)))
	local ranges, last_segment_context = {}, ""
	--: is(ranges, List(RunRange))
	for _, source_segment in ipairs(source_mapped_document.list_source_segments(text_place, start_byte, end_byte)) do
		local text_element_name, properties_start, properties_end = source_segment.segment_context:match("^(%a+):(%d+):(%d+)$")
		if not text_element_name or not properties_start or not properties_end then return nil end
		local last_range = ranges[#ranges]
		if last_range and last_segment_context == source_segment.segment_context and last_range.source_end_byte == source_segment.source_start_byte then last_range.source_end_byte = source_segment.source_end_byte
		else ranges[#ranges + 1] = { part_index = source_segment.part_index, source_start_byte = source_segment.source_start_byte, source_end_byte = source_segment.source_end_byte, text_element_name = text_element_name, run_properties = (part_texts[source_segment.part_index] or ""):sub((tonumber(properties_start) or 0) + 1, tonumber(properties_end) or 0) } end
		last_segment_context = source_segment.segment_context
	end
	return ranges
end
local function serialize_run_end(range)
	--: is(range, RunRange)
	--: returns(String)
	return range.text_element_name == "element" and "</w:r>" or "</w:" .. range.text_element_name .. "></w:r>"
end
local function serialize_run_start(range, run_properties)
	--: is(range, RunRange); is(run_properties, String)
	--: returns(String)
	return "<w:r>" .. run_properties .. (range.text_element_name == "element" and "" or "<w:" .. range.text_element_name .. ' xml:space="preserve">')
end
-- Splits the run around the range, so that the text in the range gets the style added or removed and the text after it keeps its properties.
local function append_text_run_style_change_edits(edits, range, inline_style, is_style_added)
	--: is(edits, List(SourceEdit)); is(range, RunRange); is(inline_style, String); is(is_style_added, Boolean)
	--: returns()
	edits[#edits + 1] = { part_index = range.part_index, source_start_byte = range.source_start_byte, source_end_byte = range.source_start_byte, text = serialize_run_end(range) .. serialize_run_start(range, change_run_properties(range.run_properties, inline_style, is_style_added)), syntax_context = "run" }
	edits[#edits + 1] = { part_index = range.part_index, source_start_byte = range.source_end_byte, source_end_byte = range.source_end_byte, text = serialize_run_end(range) .. serialize_run_start(range, range.run_properties), syntax_context = "run" }
end

local function find_free_number(part_texts, pattern)
	--: is(part_texts, List(String)); is(pattern, String)
	--: returns(Number)
	local highest_number = 0
	for part_index = BODY_PART, COMMENTS_PART do for digits in (part_texts[part_index] or ""):gmatch(pattern) do if type(digits) == "string" then highest_number = math.max(highest_number, tonumber(digits) or 0) end end end
	return highest_number + 1
end
local function serialize_change_attributes(author_name, changed_at_unix_seconds)
	--: is(author_name, Optional(String)); is(changed_at_unix_seconds, Optional(Number))
	--: returns(String)
	return ' w:author="' .. escape_text(author_name or "") .. '"' .. (changed_at_unix_seconds and ' w:date="' .. timestamps.serialize(changed_at_unix_seconds) .. '"' or "")
end

-- Puts an element that can contain runs around a passage.
-- is_deleted: Writes the text as deleted. text_after_last: XML that follows the last element.
local function create_run_wrapping_edits(part_texts, text_place, start_byte, end_byte, opening, closing, is_deleted, text_after_last)
	--: is(part_texts, List(String)); is(text_place, source_mapped_document.TextPlace); is(start_byte, Number); is(end_byte, Number); is(opening, String); is(closing, String); is(is_deleted, Boolean); is(text_after_last, String)
	--: returns(Optional(List(SourceEdit)), Optional(String))
	local ranges, edits = list_run_ranges(part_texts, text_place, start_byte, end_byte), {}
	--: is(edits, List(SourceEdit))
	if not ranges or #ranges == 0 then return nil, "a part of this is calculated, or isn't text" end
	for i, range in ipairs(ranges) do
		if range.text_element_name == "delText" then return nil, "a part of this is deleted already" end
		local source_text = (part_texts[range.part_index] or ""):sub(range.source_start_byte + 1, range.source_end_byte)
		local run_xml = serialize_run_start(range, range.run_properties) .. source_text .. serialize_run_end(range)
		if is_deleted and range.text_element_name == "t" then run_xml = "<w:r>" .. range.run_properties .. '<w:delText xml:space="preserve">' .. source_text .. "</w:delText></w:r>" end
		edits[#edits + 1] = { part_index = range.part_index, source_start_byte = range.source_start_byte, source_end_byte = range.source_end_byte, text = serialize_run_end(range) .. opening .. run_xml .. closing .. (i == #ranges and text_after_last or "") .. serialize_run_start(range, range.run_properties), syntax_context = "run" }
	end
	return edits, nil
end

-- Inserts runs or elements beside runs.
local function create_insertion_edits(part_texts, text_place, text_byte, inserted_xml)
	--: is(part_texts, List(String)); is(text_place, source_mapped_document.TextPlace); is(text_byte, Number); is(inserted_xml, String)
	--: returns(Optional(List(SourceEdit)), Optional(String))
	local source_byte, source_segment = source_mapped_document.find_source_position(text_place, text_byte)
	if not source_byte or not source_segment then
		local insertion_byte = text_place.insertion_byte
		if not insertion_byte or #text_place.source_segments > 0 then return nil, "nothing can be inserted there" end
		return { { part_index = text_place.part_index, source_start_byte = insertion_byte, source_end_byte = insertion_byte, text = inserted_xml, syntax_context = "run" } }, nil
	end
	local text_element_name, properties_start, properties_end = source_segment.segment_context:match("^(%a+):(%d+):(%d+)$")
	if not text_element_name or not properties_start or not properties_end then return nil, "nothing can be inserted there, because the text is calculated" end
	local range = { part_index = source_segment.part_index, source_start_byte = source_byte, source_end_byte = source_byte, text_element_name = text_element_name, run_properties = (part_texts[source_segment.part_index] or ""):sub((tonumber(properties_start) or 0) + 1, tonumber(properties_end) or 0) }
	--: is(range, RunRange)
	return { { part_index = source_segment.part_index, source_start_byte = source_byte, source_end_byte = source_byte, text = serialize_run_end(range) .. inserted_xml .. serialize_run_start(range, range.run_properties), syntax_context = "run" } }, nil
end

local function find_style_id(part_texts, lowercase_name)
	--: is(part_texts, List(String)); is(lowercase_name, String)
	--: returns(Optional(String))
	local document_node = source_mapped_xml.parse(part_texts[STYLES_PART] or "", "XML")
	local styles_element = document_node and list_child_elements(document_node, nil)[1]
	for _, style_element in ipairs(styles_element and list_child_elements(styles_element, "style") or {}) do
		if (find_child_value(style_element, "name") or ""):lower() == lowercase_name then return source_mapped_xml.find_attribute_by_local_name(style_element, "styleId") end
	end
	return nil
end

local function serialize_runs(block)
	--: is(block, TextBlock)
	--: returns(Optional(String), Optional(String))
	local boundaries, known_boundaries = {}, {}
	--: is(boundaries, List(Number)); is(known_boundaries, Set(Number))
	local function add_boundary(byte_position)
		--: is(byte_position, Number)
		--: returns()
		if not known_boundaries[byte_position] then
			known_boundaries[byte_position] = true
			boundaries[#boundaries + 1] = byte_position
		end
	end
	add_boundary(0)
	add_boundary(#block.text)
	for _, mark in ipairs(block.marks) do
		add_boundary(mark.start_byte)
		add_boundary(mark.end_byte)
		if mark.discriminator ~= "style" and mark.discriminator ~= "code" and mark.discriminator ~= "link" then return nil, documents.get_type_label(mark.discriminator) .. ": this can only be added once the text is there" end
	end
	table.sort(boundaries)
	local serialized_runs = {}
	--: is(serialized_runs, List(String))
	for i = 1, #boundaries - 1 do
		local start_byte, end_byte = boundaries[i] or 0, boundaries[i + 1] or 0
		local run_properties, destination = "", nil
		--: is(destination, Optional(String))
		for _, mark in ipairs(block.marks) do
			if mark.start_byte <= start_byte and mark.end_byte >= end_byte then
				if mark.discriminator == "style" then run_properties = change_run_properties(run_properties, mark.text_style, true) elseif mark.discriminator == "code" then run_properties = change_run_properties(run_properties, "code", true) elseif mark.discriminator == "link" then destination = mark.destination else continue end
			end
		end
		local run_xml = "<w:r>" .. run_properties .. serialize_text(block.text:sub(start_byte + 1, end_byte)) .. "</w:r>"
		serialized_runs[#serialized_runs + 1] = destination and '<w:fldSimple w:instr=" HYPERLINK &quot;' .. escape_text(destination:gsub('"', "%%22")) .. '&quot; ">' .. run_xml .. "</w:fldSimple>" or run_xml
	end
	return table.concat(serialized_runs), nil
end

local function serialize_blocks(part_texts, blocks, paragraph_properties)
	--: is(part_texts, List(String)); is(blocks, List(Block)); is(paragraph_properties, String)
	--: returns(Optional(String), Optional(String))
	local serialized_blocks = {}
	--: is(serialized_blocks, List(String))
	for _, block in ipairs(blocks) do
		local text_block = documents.text_block_from_block(block)
		if text_block then
			local runs_xml, error_message = serialize_runs(text_block)
			if not runs_xml then return nil, error_message end
			local own_properties = paragraph_properties
			if text_block.discriminator == "heading" then
				local style_id = find_style_id(part_texts, "heading " .. text_block.level)
				own_properties = (style_id and '<w:pStyle w:val="' .. escape_text(style_id) .. '"/>' or "") .. '<w:outlineLvl w:val="' .. text_block.level - 1 .. '"/>'
			elseif text_block.discriminator == "code" then
				local style_id = find_style_id(part_texts, "source code") or find_style_id(part_texts, "html preformatted") or find_style_id(part_texts, "preformatted text")
				if not style_id then return nil, "this document has no style for code" end
				own_properties = '<w:pStyle w:val="' .. escape_text(style_id) .. '"/>'
			else own_properties = paragraph_properties end
			serialized_blocks[#serialized_blocks + 1] = "<w:p>" .. (own_properties ~= "" and "<w:pPr>" .. own_properties .. "</w:pPr>" or "") .. runs_xml .. "</w:p>"
		elseif block.discriminator == "quote" then
			local style_id = find_style_id(part_texts, "quote") or find_style_id(part_texts, "block text") or find_style_id(part_texts, "quotations")
			if not style_id then return nil, "this document has no style for quotes" end
			local quote_xml, error_message = serialize_blocks(part_texts, block.blocks, '<w:pStyle w:val="' .. escape_text(style_id) .. '"/>')
			if not quote_xml then return nil, error_message end
			serialized_blocks[#serialized_blocks + 1] = quote_xml
		elseif block.discriminator == "table" then
			local column_count = 0
			for _, row in ipairs(block.rows) do column_count = math.max(column_count, #row) end
			serialized_blocks[#serialized_blocks + 1] = '<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/></w:tblPr><w:tblGrid>' .. ('<w:gridCol w:w="2400"/>'):rep(column_count) .. "</w:tblGrid>"
			for _, row in ipairs(block.rows) do
				local first_cell = row[1]
				serialized_blocks[#serialized_blocks + 1] = "<w:tr>" .. (first_cell and first_cell.is_header and "<w:trPr><w:tblHeader/></w:trPr>" or "")
				for _, cell in ipairs(row) do
					if cell.row_span > 1 then return nil, "a cell over several rows isn't written here" end
					local cell_xml, error_message = serialize_blocks(part_texts, cell.blocks, "")
					if not cell_xml then return nil, error_message end
					serialized_blocks[#serialized_blocks + 1] = "<w:tc><w:tcPr>" .. (cell.column_span > 1 and '<w:gridSpan w:val="' .. cell.column_span .. '"/>' or "") .. "</w:tcPr>" .. (cell_xml ~= "" and cell_xml or "<w:p></w:p>") .. "</w:tc>"
				end
				serialized_blocks[#serialized_blocks + 1] = "</w:tr>"
			end
			serialized_blocks[#serialized_blocks + 1] = "</w:tbl>"
		elseif block.discriminator == "list" then
			-- Uses a numbering that the document has already.
			local document_node, numbering_id = source_mapped_xml.parse(part_texts[NUMBERING_PART] or "", "XML"), nil
			--: is(numbering_id, Optional(String))
			local numbering_element = document_node and list_child_elements(document_node, nil)[1]
			for _, numbering in ipairs(numbering_element and list_child_elements(numbering_element, "num") or {}) do
				for _, abstract_numbering in ipairs(numbering_element and list_child_elements(numbering_element, "abstractNum") or {}) do
					local level = find_child_element(abstract_numbering, "lvl")
					if source_mapped_xml.find_attribute_by_local_name(abstract_numbering, "abstractNumId") == find_child_value(numbering, "abstractNumId") and level and ((find_child_value(level, "numFmt") or "") == "decimal") == block.is_ordered then numbering_id = source_mapped_xml.find_attribute_by_local_name(numbering, "numId") end
				end
			end
			if not numbering_id then return nil, "this document has no such list whose signs could be used" end
			for _, item in ipairs(block.items) do
				if #item.blocks ~= 1 or item.is_checked ~= nil then return nil, "only items with one paragraph are written here" end
				local item_xml, error_message = serialize_blocks(part_texts, item.blocks, '<w:numPr><w:ilvl w:val="0"/><w:numId w:val="' .. escape_text(numbering_id) .. '"/></w:numPr>')
				if not item_xml then return nil, error_message end
				serialized_blocks[#serialized_blocks + 1] = item_xml
			end
		else return nil, documents.get_type_label(block.discriminator) .. ": this isn't written here" end
	end
	return table.concat(serialized_blocks), nil
end

-- Adds the relationship and the content type of a part that wasn't in the file.
local function add_part_registration(part_texts, part_index, edits)
	--: is(part_texts, List(String)); is(part_index, Number); is(edits, List(SourceEdit))
	--: returns()
	local part_name, relationships_xml, content_types_xml = PART_NAMES[part_index] or "", part_texts[RELATIONSHIPS_PART] or "", part_texts[CONTENT_TYPES_PART] or ""
	if relationships_xml:find("/" .. part_name .. '"', 1, true) then return end
	local relationships_end, types_end = relationships_xml:find("</[%w:]*Relationships>"), content_types_xml:find("</[%w:]*Types>")
	if not relationships_end or not types_end then return end
	edits[#edits + 1] = { part_index = RELATIONSHIPS_PART, source_start_byte = relationships_end - 1, source_end_byte = relationships_end - 1, text = '<Relationship Id="rIdOur' .. part_name .. '" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/' .. part_name .. '" Target="' .. part_name .. '.xml"/>' }
	edits[#edits + 1] = { part_index = CONTENT_TYPES_PART, source_start_byte = types_end - 1, source_end_byte = types_end - 1, text = '<Override PartName="/word/' .. part_name .. '.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.' .. part_name .. '+xml"/>' }
end

local function create_syntax()
	--: returns(source_mapped_document.DocumentSyntax)
	local syntax = { parse = parse_parts, escape_text = function(text, _, source_segment)
		local text_element_name = source_segment.segment_context:match("^(%a+):")
		if not text_element_name then return nil, source_segment.segment_context == "field" and "a program calculates this text" or "this can only be changed as a whole: take the " .. source_segment.segment_context .. " away and add another" end
		if text_element_name == "element" and source_segment.is_exact == false then return text ~= "" and serialize_text(text) or "", nil end
		return serialize_text_content(text, text_element_name), nil
	end, escape_first_text = function(text) return "<w:r>" .. serialize_text(text) .. "</w:r>", nil end, create_mark_edits = function(part_texts, _, text_place, mark)
		local start_byte, end_byte = mark.start_byte, mark.end_byte
		if mark.discriminator == "style" or mark.discriminator == "code" then
			local inline_style = mark.discriminator == "style" and mark.text_style or "code"
			local ranges, edits = list_run_ranges(part_texts, text_place, start_byte, end_byte), {}
			--: is(edits, List(SourceEdit))
			if not ranges or #ranges == 0 then return nil, "a part of this is calculated, or isn't text" end
			for _, range in ipairs(ranges) do
				append_text_run_style_change_edits(edits, range, inline_style, true)
			end
			return edits, nil
		elseif mark.discriminator == "link" then return create_run_wrapping_edits(part_texts, text_place, start_byte, end_byte, '<w:fldSimple w:instr=" HYPERLINK &quot;' .. escape_text(mark.destination:gsub('"', "%%22")) .. '&quot; ">', "</w:fldSimple>", false, "")
		elseif mark.discriminator == "insertion" then return create_run_wrapping_edits(part_texts, text_place, start_byte, end_byte, '<w:ins w:id="' .. find_free_number(part_texts, 'w:id="(%d+)"') .. '"' .. serialize_change_attributes(mark.author_name, mark.suggested_at_unix_seconds) .. ">", "</w:ins>", false, "")
		elseif mark.discriminator == "deletion" then return create_run_wrapping_edits(part_texts, text_place, start_byte, end_byte, '<w:del w:id="' .. find_free_number(part_texts, 'w:id="(%d+)"') .. '"' .. serialize_change_attributes(mark.author_name, mark.suggested_at_unix_seconds) .. ">", "</w:del>", true, "")
		elseif mark.discriminator == "footnote" then
			if start_byte < end_byte then return nil, "a note is at a place, and not on a text" end
			local footnote_number = find_free_number(part_texts, 'w:id="(%d+)"')
			local footnote_xml, error_message = serialize_blocks(part_texts, mark.blocks, "")
			if not footnote_xml then return nil, error_message end
			local edits, edit_error = create_insertion_edits(part_texts, text_place, start_byte, '<w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:footnoteReference w:id="' .. footnote_number .. '"/></w:r>')
			if not edits then return nil, edit_error end
			local footnotes_end = (part_texts[FOOTNOTES_PART] or ""):find("</w:footnotes>", 1, true)
			if not footnotes_end then return nil, "its notes are written in a way that isn't known here" end
			-- The number of the note comes before its text.
			footnote_xml = footnote_xml:gsub("^(<w:p>)", '%1<w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:footnoteRef/></w:r>'):gsub("^(<w:p><w:r>.-</w:r>)(<w:pPr>.-</w:pPr>)", "<w:p>%2")
			edits[#edits + 1] = { part_index = FOOTNOTES_PART, source_start_byte = footnotes_end - 1, source_end_byte = footnotes_end - 1, text = '<w:footnote w:id="' .. footnote_number .. '">' .. footnote_xml .. "</w:footnote>" }
			add_part_registration(part_texts, FOOTNOTES_PART, edits)
			return edits, nil
		elseif mark.discriminator == "comment" then
			if start_byte == end_byte then return nil, "a comment here is on a text, and not only at a place" end
			local comment_number = find_free_number(part_texts, 'w:id="(%d+)"')
			local edits, error_message = create_insertion_edits(part_texts, text_place, start_byte, '<w:commentRangeStart w:id="' .. comment_number .. '"/>')
			local end_edits = create_insertion_edits(part_texts, text_place, end_byte, '<w:commentRangeEnd w:id="' .. comment_number .. '"/><w:r><w:commentReference w:id="' .. comment_number .. '"/></w:r>')
			local comments_end = (part_texts[COMMENTS_PART] or ""):find("</w:comments>", 1, true)
			if not edits or not end_edits or not comments_end then return nil, error_message or "a comment can't be put there" end
			for _, end_edit in ipairs(end_edits) do edits[#edits + 1] = end_edit end
			local comment_edit = { part_index = COMMENTS_PART, source_start_byte = comments_end - 1, source_end_byte = comments_end - 1, text = '<w:comment w:id="' .. comment_number .. '"' .. serialize_change_attributes(mark.author_name, nil) .. "><w:p><w:r>" .. serialize_text(mark.text) .. "</w:r></w:p></w:comment>" }
			--: is(comment_edit, SourceEdit)
			edits[#edits + 1] = comment_edit
			add_part_registration(part_texts, COMMENTS_PART, edits)
			return edits, nil
		elseif mark.discriminator == "formula" then
			if mark.notation ~= "Office" then return nil, "Word has its own notation for formulas" end
			return create_insertion_edits(part_texts, text_place, start_byte, mark.source)
		else return nil, documents.get_type_label(mark.discriminator) .. ": this can't be added here" end
	end, create_unmark_edits = function(part_texts, block, text_place, mark, parsed_document, keeps_text)
		if mark.discriminator == "style" or mark.discriminator == "code" then
			local inline_style = mark.discriminator == "style" and mark.text_style or "code"
			local ranges, edits = list_run_ranges(part_texts, text_place, mark.start_byte, mark.end_byte), {}
			--: is(edits, List(SourceEdit))
			if not ranges or #ranges == 0 then return nil, "a part of this is calculated, or isn't text" end
			for _, range in ipairs(ranges) do
				if range.run_properties == "" then return nil, "this look comes from the style of the paragraph" end
				append_text_run_style_change_edits(edits, range, inline_style, false)
			end
			return edits, nil
		end
		local mark_place = parsed_document.mark_places[mark]
		if mark.discriminator == "image" and mark_place and keeps_text then
			return { { part_index = mark_place.part_index, source_start_byte = mark_place.source_start_byte, source_end_byte = mark_place.source_end_byte, text = "<w:r>" .. serialize_text(block.text:sub(mark.start_byte + 1, mark.end_byte)) .. "</w:r>" } }, nil
		end
		local edits, error_message = source_mapped_document.create_unwrapping_edits(part_texts, block, text_place, mark, parsed_document, keeps_text)
		if not edits then return nil, error_message end
		local is_deletion = mark.discriminator == "deletion"
		if is_deletion and mark_place and keeps_text then
			-- The text isn't deleted anymore.
			local part_text, search_position = part_texts[mark_place.part_index] or "", mark_place.inner_start_byte + 1
			while true do
				local tag_start, tag_end, slash = part_text:find("<(/?)w:delText", search_position)
				if not tag_start or not tag_end or tag_start > mark_place.inner_end_byte then break end
				edits[#edits + 1] = { part_index = mark_place.part_index, source_start_byte = tag_start - 1, source_end_byte = tag_end, text = "<" .. (slash or "") .. "w:t" }
				search_position = tag_end + 1
			end
		end
		return edits, nil
	end, serialize_blocks = function(parts, blocks)
		return serialize_blocks(parts, blocks, "")
	end, create_suggestion_edits = function(part_texts, _, text_place, text_replacement, suggested_replacements)
		local change_attributes, change_id = serialize_change_attributes(suggested_replacements.author_name, suggested_replacements.suggested_at_unix_seconds), find_free_number(part_texts, 'w:id="(%d+)"')
		local function serialize_insertion(run_properties)
			--: is(run_properties, String)
			--: returns(String)
			return text_replacement.replacement_text ~= "" and '<w:ins w:id="' .. change_id + 1 .. '"' .. change_attributes .. "><w:r>" .. run_properties .. serialize_text(text_replacement.replacement_text) .. "</w:r></w:ins>" or ""
		end
		if text_replacement.start_byte == text_replacement.end_byte then
			local _, source_segment = source_mapped_document.find_source_position(text_place, text_replacement.start_byte)
			local properties_start, properties_end = (source_segment and source_segment.segment_context or ""):match("^%a+:(%d+):(%d+)$")
			return create_insertion_edits(part_texts, text_place, text_replacement.start_byte, serialize_insertion(source_segment and properties_start and properties_end and (part_texts[source_segment.part_index] or ""):sub((tonumber(properties_start) or 0) + 1, tonumber(properties_end) or 0) or ""))
		end
		local ranges = list_run_ranges(part_texts, text_place, text_replacement.start_byte, text_replacement.end_byte)
		local first_range = ranges and ranges[1]
		return create_run_wrapping_edits(part_texts, text_place, text_replacement.start_byte, text_replacement.end_byte, '<w:del w:id="' .. change_id .. '"' .. change_attributes .. ">", "</w:del>", true, serialize_insertion(first_range and first_range.run_properties or ""))
	end, complete_edits = function(part_texts, edits)
		-- Without xml:space, Word drops the spaces at both ends of the text.
		local all_edits, changed_tags_by_part = {}, {}
		--: is(all_edits, List(SourceEdit)); is(changed_tags_by_part, Map(Number, Set(Number)))
		for i, edit in ipairs(edits) do
			all_edits[i] = edit
			local part_text = part_texts[edit.part_index] or ""
			if edit.syntax_context then
				local tag_start = edit.source_start_byte
				while tag_start > 0 and part_text:sub(tag_start, tag_start) ~= "<" do tag_start = tag_start - 1 end
				local tag_name_end = part_text:match("^<w:t()>", tag_start)
				local changed_tags = changed_tags_by_part[edit.part_index] or {}
				if tag_name_end and not changed_tags[tag_name_end] then
					changed_tags[tag_name_end] = true
					changed_tags_by_part[edit.part_index] = changed_tags
					all_edits[#all_edits + 1] = { part_index = edit.part_index, source_start_byte = tag_name_end - 1, source_end_byte = tag_name_end - 1, text = ' xml:space="preserve"' }
				end
			end
		end
		return all_edits
	end }
	--: is(syntax, source_mapped_document.DocumentSyntax)
	return syntax
end

-- The relationships that a .rels file of the package lists.
local function list_package_relationship_xml_elements(relationships_xml)
	--: is(relationships_xml, String)
	--: returns(List(source_mapped_xml.SourceElement))
	local document_node = source_mapped_xml.parse(relationships_xml, "XML")
	local relationships_element = document_node and list_child_elements(document_node, nil)[1]
	return relationships_element and list_child_elements(relationships_element, nil) or {}
end

function M.create_reader(dependencies, run_in_slices)
	--: is(dependencies, zip_format.ZipFormatDependencies); is(run_in_slices, results.RunInSlices)
	--: returns(documents.DocumentReader)
	return { supported_formats = { M.FORMAT }, read_document = function(serialized_document, callback)
		--: is(serialized_document, documents.SerializedDocument)
		--: is(callback, results.ResultCallback(results.WithDataLosses(documents.Document)))
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(zip_archive.open_zip_content(dependencies, serialized_document.content, function(opening_result)
			if opening_result.discriminator ~= "done" then return callback(opening_result) end
			local archive = opening_result.value
			local path_by_part_index, part_texts = { [RELATIONSHIPS_PART] = "", [CONTENT_TYPES_PART] = "[Content_Types].xml" }, {}
			--: is(path_by_part_index, Map(Number, String)); is(part_texts, List(String))
			local function read_parts(document_path)
				--: is(document_path, String)
				--: returns()
				local folder = document_path:match("^(.*/)") or ""
				local function finish()
					local syntax = create_syntax()
					local function create_part_packer(packed_archive)
						--: is(packed_archive, zip_archive.ZipArchive)
						--: returns(source_mapped_document.PackParts)
						return function(new_parts, _, pack_callback)
							--: is(new_parts, List(String)); is(pack_callback, results.ResultCallback(String))
							local content_by_path = {}
							--: is(content_by_path, Map(String, String))
							-- Includes the earlier changes, because the archive is the one that was opened first.
							for part_index, text in ipairs(new_parts) do
								if text ~= part_texts[part_index] then content_by_path[path_by_part_index[part_index] or folder .. (PART_NAMES[part_index] or "") .. ".xml"] = text end
							end
							return packed_archive.write(content_by_path, pack_callback)
						end
					end
					local pack_parts = create_part_packer(archive)
					operation_sequence.set_current_operation(document_parsing_session.read_document_in_slices(run_in_slices, serialized_document.content, false, function(session, content)
						local initial_parsed_document, error_message = syntax.parse(part_texts, session.pause_if_slice_is_over)
						if not initial_parsed_document then return nil, error_message or "" end
						return source_mapped_document.create_document(dependencies, M.FORMAT, syntax, { content = content, part_texts = part_texts, parsed_document = initial_parsed_document, pack_parts = pack_parts, is_text = false, add_format_functions = function(document, parsed_document)
							document.link_targets = source_mapped_document.find_link_targets(parsed_document, source_mapped_document.resolve_fragment)
							document.read_embedded_image = function(image_mark, read_callback)
								local image_path = image_mark.destination:gsub("^/", "")
								return archive.read(archive.file_by_path[folder .. image_path] and folder .. image_path or image_path, read_callback)
							end
						end }), nil
					end, function(result)
						if result.discriminator == "failed" then return callback(results.failed("it isn't a readable Word document: " .. result.error_message)) end
						callback(result)
					end))
				end
				local function read_next(part_index)
					--: is(part_index, Number)
					--: returns()
					if part_index > CONTENT_TYPES_PART then return finish() end
					local path = path_by_part_index[part_index]
					local empty_xml = EMPTY_PART_XML[part_index] or "<none></none>"
					if not path or not archive.file_by_path[path] then
						if part_index == BODY_PART then return callback(results.failed("it has no document body")) end
						part_texts[part_index] = empty_xml
						return read_next(part_index + 1)
					end
					operation_sequence.set_current_operation(archive.read(path, function(reading_result)
						if reading_result.discriminator ~= "done" then return callback(reading_result) end
						part_texts[part_index] = reading_result.value
						read_next(part_index + 1)
					end))
				end
				-- The relationships have the paths of the other parts.
				path_by_part_index[BODY_PART], path_by_part_index[RELATIONSHIPS_PART], path_by_part_index[CORE_PROPERTIES_PART] = document_path, folder .. "_rels/" .. (document_path:match("[^/]*$") or "") .. ".rels", "docProps/core.xml"
				if not archive.file_by_path[path_by_part_index[RELATIONSHIPS_PART] or ""] then return read_next(BODY_PART) end
				operation_sequence.set_current_operation(archive.read(path_by_part_index[RELATIONSHIPS_PART] or "", function(reading_result)
					if reading_result.discriminator ~= "done" then return callback(reading_result) end
					for _, relationship in ipairs(list_package_relationship_xml_elements(reading_result.value)) do
						local relationship_type, target = (source_mapped_xml.find_attribute_by_local_name(relationship, "Type") or ""):match("([^/]+)$"), source_mapped_xml.find_attribute_by_local_name(relationship, "Target") or ""
						for part_index, name in pairs(PART_NAMES) do if name == relationship_type then path_by_part_index[part_index] = target:find("^/") and target:sub(2) or folder .. target end end
					end
					read_next(BODY_PART)
				end))
			end
			operation_sequence.set_current_operation(archive.read("_rels/.rels", function(reading_result)
				if reading_result.discriminator ~= "done" then return callback(results.failed("it isn't a Word document")) end
				for _, relationship in ipairs(list_package_relationship_xml_elements(reading_result.value)) do
					if (source_mapped_xml.find_attribute_by_local_name(relationship, "Type") or ""):find("/officeDocument$") then return read_parts(((source_mapped_xml.find_attribute_by_local_name(relationship, "Target") or ""):gsub("^/", ""))) end
				end
				callback(results.failed("it isn't a Word document"))
			end))
		end))
		return operation_sequence.operation
	end }
end

return M
