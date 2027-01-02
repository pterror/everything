-- Reads OpenDocument texts (version 1.3, part 3), such as those of LibreOffice.
--
-- Generated content, such as a table of contents or a page number, is in the text. The blocks of a text frame follow the paragraph that
-- contains the frame. Headers, footers, drawings and charts are left out, except for the replacement image of a chart.
local zip_archive = require("documents.archive")
local timestamps = require("documents.timestamps")
local documents = require("documents.document")
local document_parsing_session = require("documents.document_parsing_session")
local percent_encoding = require("web.percent_encoding")
local results = require("results")
local source_mapped_document = require("documents.source_mapped_document")
local source_mapped_xml = require("documents.source_mapped_xml")
local zip_format = require("files.formats.zip")

local M = {}

--: local Block = documents.DocumentBlock
--: local Element = source_mapped_xml.SourceElement
--: local ParsedDocument = source_mapped_document.ParsedDocument
-- What a style sets itself.
-- is_named: The user can choose the style. Otherwise, a program created it for the formatting of one text.
-- inline_styles: false means that the style turns this off.
--: Style = { name = String, parent_style_key = Optional(String), is_named = Boolean, inline_styles = Map(String, Boolean), list_style_name = Optional(String), heading_level = Optional(Number) }
--: ListLevel = { is_ordered = Boolean, first_item_number = Number }
--: TrackedChange = { is_deletion = Boolean, author_name = Optional(String), changed_at_unix_seconds = Optional(Number), element = Element }
-- object_xml_by_folder: The content.xml of each embedded object.
--: OdtParts = { content_xml = String, styles_xml = Optional(String), metadata_xml = Optional(String), object_xml_by_folder = Map(String, String) }

M.FORMAT = { name = "OpenDocument text (odt)", file_extension = "odt" } --: is(M.FORMAT, documents.DocumentFormat)

-- Limits repeated cells and rows, with which spreadsheets fill the rest of a sheet.
local MAX_REPEAT_COUNT = 200
local MAX_STYLE_DEPTH = 20
local QUOTE_STYLE_NAMES = { quotations = true, quote = true, ["block text"] = true, ["block quotation"] = true } --: is(QUOTE_STYLE_NAMES, Set(String))
local CODE_STYLE_NAMES = { ["preformatted text"] = true, ["source code"] = true, ["html preformatted"] = true } --: is(CODE_STYLE_NAMES, Set(String))
-- Links and footnotes have marks of their own, so the formatting of these styles isn't read.
local IGNORED_TEXT_STYLE_NAMES = { ["internet link"] = true, ["visited internet link"] = true, ["footnote symbol"] = true, ["footnote anchor"] = true, ["endnote symbol"] = true, ["endnote anchor"] = true, ["index link"] = true } --: is(IGNORED_TEXT_STYLE_NAMES, Set(String))
-- Elements whose content isn't part of the text around them.
local SKIPPED_ELEMENT_NAMES = { ["tracked-changes"] = true, ["sequence-decls"] = true, ["variable-decls"] = true, ["user-field-decls"] = true, forms = true, number = true, ["annotation-end"] = true, ["ruby-text"] = true, title = true, desc = true,
	["soft-page-break"] = true, ["event-listeners"] = true, ["bookmark-end"] = true, ["reference-mark-end"] = true, ["dde-connection-decls"] = true, ["alphabetical-index-auto-mark-file"] = true } --: is(SKIPPED_ELEMENT_NAMES, Set(String))

local find_child_element, list_child_elements, find_attribute = source_mapped_xml.find_child_element, source_mapped_xml.list_child_elements, source_mapped_xml.find_attribute_by_local_name

-- Section 19.498: characters that aren't allowed in XML names are written as "_20_".
local function decode_style_name(name)
	--: is(name, String)
	--: returns(String)
	return name:gsub("_(%x%x?)_", function(hexadecimal_code) return string.char(tonumber(hexadecimal_code, 16) or 32) end):lower()
end

local function parse_number_attribute(element, name)
	--: is(element, Element); is(name, String)
	--: returns(Optional(Number))
	local text = find_attribute(element, name)
	return text and tonumber(text:match("^%d+$") or "") or nil
end

local function parse_root_element(text, name, pause_if_slice_is_over)
	--: is(text, String); is(name, String); is(pause_if_slice_is_over, Optional(Function({}, {})))
	--: returns(Optional(Element), Optional(String))
	local document_node, error_message = source_mapped_xml.parse(text, "XML", pause_if_slice_is_over)
	local root_element = document_node and find_child_element(document_node, name)
	return root_element, error_message or not root_element and "there is no " .. name .. " in it" or nil
end

local function parse_inline_styles(properties, fixed_width_font_names)
	--: is(properties, Optional(Element)); is(fixed_width_font_names, Set(String))
	--: returns(Map(String, Boolean))
	local inline_styles = {} --: is(inline_styles, Map(String, Boolean))
	if not properties then return inline_styles end
	local function set_style(inline_style, name, is_value_on)
		--: is(inline_style, String); is(name, String); is(is_value_on, Function({ String }, { Boolean }))
		--: returns()
		local value = find_attribute(properties, name)
		if value then inline_styles[inline_style] = is_value_on(value) end
	end
	local function is_visible(value)
		--: is(value, String)
		--: returns(Boolean)
		return value ~= "none" and value ~= "transparent"
	end
	set_style("emphasized", "font-style", function(value) return value ~= "normal" end)
	set_style("strong", "font-weight", function(value) return value == "bold" or (tonumber(value) or 0) >= 600 end)
	set_style("underlined", "text-underline-style", is_visible)
	set_style("struck", "text-line-through-style", is_visible)
	set_style("struck", "text-line-through-type", is_visible)
	set_style("highlighted", "background-color", is_visible)
	set_style("raised", "text-position", function(value) return value:find("^super") ~= nil or (tonumber(value:match("^(-?[%d.]+)%%") or "") or 0) > 0 end)
	set_style("lowered", "text-position", function(value) return value:find("^sub") ~= nil or (tonumber(value:match("^(-?[%d.]+)%%") or "") or 0) < 0 end)
	set_style("code", "font-name", function(value) return fixed_width_font_names[value] == true end)
	return inline_styles
end

local function parse_document(odt_parts, pause_if_slice_is_over)
	--: is(odt_parts, OdtParts); is(pause_if_slice_is_over, Function({}, {}))
	--: returns(Optional(ParsedDocument), Optional(String))
	local content_xml, parsed_document, content_element, error_message = odt_parts.content_xml, source_mapped_document.create_parsed_document(), parse_root_element(odt_parts.content_xml, "document-content", pause_if_slice_is_over)
	if not content_element then return nil, error_message end
	local style_by_key, list_levels_by_style, fixed_width_font_names = {}, {}, {} --: is(style_by_key, Map(String, Style)); is(list_levels_by_style, Map(String, Map(Number, ListLevel))); is(fixed_width_font_names, Set(String))
	local change_by_id = {} --: is(change_by_id, Map(String, TrackedChange))

	local function add_styles(root_element)
		--: is(root_element, Element)
		--: returns()
		for _, font_face in ipairs(list_child_elements(find_child_element(root_element, "font-face-decls") or root_element, "font-face")) do
			if find_attribute(font_face, "font-pitch") == "fixed" or (find_attribute(font_face, "font-family-generic") or "") == "modern" then fixed_width_font_names[find_attribute(font_face, "name") or ""] = true end
		end
		for _, style_group in ipairs(list_child_elements(root_element, nil)) do
			-- The automatic styles in styles.xml are for headers and footers, and can have the same names as those in content.xml.
			local is_named = style_group.name == "styles"
			if not is_named and not (style_group.name == "automatic-styles" and root_element == content_element) then continue end
			for _, style_element in ipairs(list_child_elements(style_group, nil)) do
				local name = find_attribute(style_element, "name") or ""
				if style_element.name == "style" then
					local family = find_attribute(style_element, "family") or ""
					local parent_style_name = find_attribute(style_element, "parent-style-name")
					local style = { name = decode_style_name(name), parent_style_key = parent_style_name and family .. ":" .. parent_style_name, is_named = is_named, inline_styles = parse_inline_styles(find_child_element(style_element, "text-properties"), fixed_width_font_names), list_style_name = find_attribute(style_element, "list-style-name"),
						heading_level = parse_number_attribute(style_element, "default-outline-level") } --: is(style, Style)
					style_by_key[family .. ":" .. name] = style
				elseif style_element.name == "list-style" then
					local list_levels = {} --: is(list_levels, Map(Number, ListLevel))
					for _, level_element in ipairs(list_child_elements(style_element, nil)) do
						list_levels[parse_number_attribute(level_element, "level") or 1] = { is_ordered = level_element.name == "list-level-style-number" and (find_attribute(level_element, "num-format") or "") ~= "", first_item_number = parse_number_attribute(level_element, "start-value") or 1 }
					end
					list_levels_by_style[name] = list_levels
				end
			end
		end
	end
	local styles_element = odt_parts.styles_xml and parse_root_element(odt_parts.styles_xml, "document-styles", pause_if_slice_is_over)
	if styles_element then add_styles(styles_element) end
	add_styles(content_element)

	-- Visits a style and its ancestors, the nearest first, until `visit` returns false.
	local function visit_styles(family, name, visit)
		--: is(family, String); is(name, Optional(String)); is(visit, Function({ Style }, { Boolean }))
		--: returns()
		local style, depth = name and style_by_key[family .. ":" .. name], 0
		while style and depth < MAX_STYLE_DEPTH and visit(style) do style, depth = style.parent_style_key and style_by_key[style.parent_style_key] or nil, depth + 1 end
	end

	local metadata_element = odt_parts.metadata_xml and parse_root_element(odt_parts.metadata_xml, "document-meta", pause_if_slice_is_over)
	local last_author, first_author = nil, nil --: is(last_author, Optional(String)); is(first_author, Optional(String))
	for _, metadata_item in ipairs(metadata_element and list_child_elements(find_child_element(metadata_element, "meta") or metadata_element, nil) or {}) do
		local item_text = source_mapped_xml.get_text_content(odt_parts.metadata_xml or "", metadata_item, false):match("^%s*(.-)%s*$") or ""
		if item_text ~= "" then
			if metadata_item.name == "title" then parsed_document.title = item_text elseif metadata_item.name == "creator" then last_author = item_text elseif metadata_item.name == "initial-creator" then first_author = item_text end
		end
	end
	parsed_document.author_names[1] = first_author or last_author

	local text_element = find_child_element(find_child_element(content_element, "body") or content_element, "text")
	if not text_element then return nil, "it has no text content" end
	local position_by_id = {} --: is(position_by_id, Map(String, Number))
	parsed_document.id_positions[1] = position_by_id

	local function get_paragraphs_text(element)
		--: is(element, Element)
		--: returns(String)
		local paragraph_texts = {} --: is(paragraph_texts, List(String))
		for _, child_element in ipairs(list_child_elements(element, nil)) do
			pause_if_slice_is_over()
			if child_element.name == "p" or child_element.name == "h" then paragraph_texts[#paragraph_texts + 1] = source_mapped_xml.get_text_content(content_xml, child_element, false) elseif child_element.name == "list" or child_element.name == "list-item" then paragraph_texts[#paragraph_texts + 1] = get_paragraphs_text(child_element) end
		end
		return table.concat(paragraph_texts, "\n")
	end
	local function get_child_text(element, name)
		--: is(element, Element); is(name, String)
		--: returns(Optional(String))
		local child_element = find_child_element(element, name)
		return child_element and source_mapped_xml.get_text_content(content_xml, child_element, false) or nil
	end
	for _, changed_region in ipairs(list_child_elements(find_child_element(text_element, "tracked-changes") or text_element, "changed-region")) do
		local change_element = list_child_elements(changed_region, nil)[1]
		local change_info = change_element and find_child_element(change_element, "change-info")
		if change_element and (change_element.name == "insertion" or change_element.name == "deletion") then
			change_by_id[find_attribute(changed_region, "id") or ""] = { is_deletion = change_element.name == "deletion", author_name = change_info and get_child_text(change_info, "creator"), changed_at_unix_seconds = change_info and timestamps.parse(get_child_text(change_info, "date") or "") or nil, element = change_element }
		end
	end
	-- Insertions that aren't closed yet, with the byte where they begin in the current paragraph. They can extend over several paragraphs.
	local insertion_start_by_id = {} --: is(insertion_start_by_id, Map(String, Number))
	local add_blocks = nil --: is(add_blocks, Optional(Function({ Element, List(Block), Optional(String), Number }, {})))
	-- For lists that continue the numbering of an earlier one with the same style and depth.
	local item_count_by_list = {} --: is(item_count_by_list, Map(String, Number))

	-- Returns the name of the first bookmark in the paragraph.
	-- following_blocks: The blocks in frames are added to this list.
	local function add_inline_text(text_builder, element, inherited_styles, following_blocks)
		--: is(text_builder, source_mapped_document.TextBuilder); is(element, Element); is(inherited_styles, Set(String)); is(following_blocks, List(Block))
		--: returns(Optional(String))
		local set_active_styles, is_after_space, first_bookmark_name = source_mapped_document.create_style_tracker(text_builder), true, nil --: is(is_after_space, Boolean); is(first_bookmark_name, Optional(String))
		local open_comment_by_id = {} --: is(open_comment_by_id, Map(String, { start_byte = Number, element = Element }))
		for id in pairs(insertion_start_by_id) do insertion_start_by_id[id] = text_builder.get_byte_length() end
		local function end_insertion(id, end_element)
			--: is(id, String); is(end_element, Element)
			--: returns()
			local start_byte, tracked_change = insertion_start_by_id[id], change_by_id[id]
			if start_byte and tracked_change and text_builder.get_byte_length() > start_byte then
				text_builder.add_mark({ discriminator = "insertion", start_byte = start_byte, end_byte = text_builder.get_byte_length(), author_name = tracked_change.author_name, suggested_at_unix_seconds = tracked_change.changed_at_unix_seconds }, end_element.start_byte, end_element.start_byte, end_element.end_byte, end_element.end_byte)
			end
		end
		local function add_frame_content(frame, active_styles)
			--: is(frame, Element); is(active_styles, Set(String))
			--: returns(Boolean)
			local object_element, image_element = find_child_element(frame, "object"), find_child_element(frame, "image")
			local start_byte = text_builder.get_byte_length()
			local object_folder = object_element and (find_attribute(object_element, "href") or ""):gsub("^%./", "") or ""
			local formula_xml = object_element and (odt_parts.object_xml_by_folder[object_folder] or find_child_element(object_element, "math") and content_xml) or nil
			local math_element = formula_xml and (formula_xml == content_xml and object_element and find_child_element(object_element, "math") or parse_root_element(formula_xml, "math", pause_if_slice_is_over)) or nil
			set_active_styles(active_styles)
			if math_element and formula_xml then
				local semantics = find_child_element(math_element, "semantics")
				local presentation_element = semantics and list_child_elements(semantics, nil)[1] or math_element
				text_builder.add_text(source_mapped_xml.get_text_content(formula_xml, presentation_element, false):gsub("%s+", " "), frame.start_byte, frame.end_byte, false, "formula")
				text_builder.add_mark({ discriminator = "formula", start_byte = start_byte, end_byte = text_builder.get_byte_length(), notation = "MathML", source = formula_xml:sub(math_element.start_byte + 1, math_element.end_byte), is_display = false }, frame.start_byte, frame.end_byte, frame.end_byte, frame.end_byte)
			elseif image_element then
				text_builder.add_text(get_child_text(frame, "desc") or get_child_text(frame, "title") or "", frame.start_byte, frame.end_byte, false, "picture")
				text_builder.add_mark({ discriminator = "image", start_byte = start_byte, end_byte = text_builder.get_byte_length(), destination = (find_attribute(image_element, "href") or ""):gsub("^%./", ""), title = nil }, frame.start_byte, frame.end_byte, frame.end_byte, frame.end_byte)
			else return false end
			is_after_space = false
			return true
		end
		local function add_inline_nodes(parent_element, active_styles)
			--: is(parent_element, Element); is(active_styles, Set(String))
			--: returns()
			for _, node in ipairs(parent_element.child_nodes) do
				if node.discriminator == "text" then
					source_mapped_xml.decode_text_segments(content_xml, node.start_byte, node.end_byte, false, function(decoded_text, segment_start_byte, segment_end_byte)
						-- Section 6.1.2: whitespace is collapsed.
						local collapsed = decoded_text:gsub("[ \t\r\n]+", " ")
						if is_after_space then collapsed = collapsed:gsub("^ ", "") end
						if collapsed == "" then return end
						is_after_space = collapsed:sub(-1) == " "
						set_active_styles(active_styles)
						text_builder.add_text(collapsed, segment_start_byte, segment_end_byte, false, "")
					end)
					continue
				end
				local element_node, start_byte = node, text_builder.get_byte_length() --: is(element_node, Element)
				local element_name = element_node.name
				local function add_generated_text(generated_text)
					--: is(generated_text, String)
					--: returns()
					set_active_styles(active_styles)
					text_builder.add_text(generated_text, element_node.start_byte, element_node.end_byte, false, "")
					is_after_space = generated_text == "\n"
				end
				local function add_element_mark(inline_mark)
					--: is(inline_mark, documents.InlineMark)
					--: returns()
					text_builder.add_mark(inline_mark, element_node.start_byte, element_node.inner_start_byte, element_node.inner_end_byte, element_node.end_byte)
				end
				if element_name == "s" then add_generated_text((" "):rep(math.min(parse_number_attribute(element_node, "c") or 1, 1000)))
				elseif element_name == "tab" then add_generated_text("\t")
				elseif element_name == "line-break" then add_generated_text("\n")
				elseif element_name == "span" then
					local span_styles, decided_styles = {}, {} --: is(span_styles, Set(String)); is(decided_styles, Set(String))
					for inline_style in pairs(active_styles) do span_styles[inline_style] = true end
					visit_styles("text", find_attribute(element_node, "style-name"), function(style)
						if IGNORED_TEXT_STYLE_NAMES[style.name] then return true end
						for inline_style, is_on in pairs(style.inline_styles) do
							if not decided_styles[inline_style] then
								decided_styles[inline_style] = true
								if is_on then span_styles[inline_style] = true else span_styles[inline_style] = nil end
							end
						end
						if style.name == "source text" then decided_styles.code, span_styles.code = true, true end
						return true
					end)
					add_inline_nodes(element_node, span_styles)
				elseif element_name == "a" then
					add_inline_nodes(element_node, active_styles)
					add_element_mark({ discriminator = "link", start_byte = start_byte, end_byte = text_builder.get_byte_length(), destination = find_attribute(element_node, "href") or "", title = find_attribute(element_node, "title") })
				elseif element_name == "bookmark" or element_name == "bookmark-start" or element_name == "reference-mark" or element_name == "reference-mark-start" then
					local bookmark_name = find_attribute(element_node, "name")
					first_bookmark_name = first_bookmark_name or bookmark_name
					if bookmark_name then position_by_id[bookmark_name] = element_node.start_byte end
				elseif element_name == "note" then
					local footnote_blocks, add_note_blocks, note_body = {}, add_blocks, find_child_element(element_node, "note-body") --: is(footnote_blocks, List(Block))
					if note_body and add_note_blocks then add_note_blocks(note_body, footnote_blocks, nil, 0) end
					text_builder.add_mark({ discriminator = "footnote", start_byte = start_byte, end_byte = start_byte, blocks = footnote_blocks }, element_node.start_byte, element_node.end_byte, element_node.end_byte, element_node.end_byte)
				elseif element_name == "annotation" then
					local id = find_attribute(element_node, "name")
					if id then open_comment_by_id[id] = { start_byte = start_byte, element = element_node }
					else add_element_mark({ discriminator = "comment", start_byte = start_byte, end_byte = start_byte, author_name = get_child_text(element_node, "creator"), text = get_paragraphs_text(element_node) }) end
				elseif element_name == "annotation-end" then
					local id = find_attribute(element_node, "name") or ""
					local open_comment = open_comment_by_id[id]
					if open_comment then
						open_comment_by_id[id] = nil
						text_builder.add_mark({ discriminator = "comment", start_byte = open_comment.start_byte, end_byte = start_byte, author_name = get_child_text(open_comment.element, "creator"), text = get_paragraphs_text(open_comment.element) }, open_comment.element.start_byte, open_comment.element.end_byte, element_node.start_byte, element_node.end_byte)
					end
				elseif element_name == "change-start" then insertion_start_by_id[find_attribute(element_node, "change-id") or ""] = start_byte
				elseif element_name == "change-end" then
					local id = find_attribute(element_node, "change-id") or ""
					end_insertion(id, element_node)
					insertion_start_by_id[id] = nil
				elseif element_name == "change" then
					local tracked_change = change_by_id[find_attribute(element_node, "change-id") or ""]
					local deleted_text = tracked_change and tracked_change.is_deletion and get_paragraphs_text(tracked_change.element) or ""
					if tracked_change and deleted_text ~= "" then
						add_generated_text(deleted_text)
						add_element_mark({ discriminator = "deletion", start_byte = start_byte, end_byte = text_builder.get_byte_length(), author_name = tracked_change.author_name, suggested_at_unix_seconds = tracked_change.changed_at_unix_seconds })
					end
				elseif element_name == "bibliography-mark" then
					add_inline_nodes(element_node, active_styles)
					add_element_mark({ discriminator = "citation", start_byte = start_byte, end_byte = text_builder.get_byte_length(), cited_sources = { { key = find_attribute(element_node, "identifier") or "", prefix = "", suffix = "" } } })
				elseif element_name == "frame" then
					local add_frame_blocks = add_blocks
					if not add_frame_content(element_node, active_styles) and add_frame_blocks then add_frame_blocks(element_node, following_blocks, nil, 0) end
				elseif element_name == "custom-shape" or element_name == "g" or element_name == "rect" or element_name == "ellipse" then
					local add_shape_blocks = add_blocks
					if add_shape_blocks then add_shape_blocks(element_node, following_blocks, nil, 0) end
				elseif not SKIPPED_ELEMENT_NAMES[element_name] then add_inline_nodes(element_node, active_styles) end
			end
		end
		add_inline_nodes(element, inherited_styles)
		set_active_styles({})
		for _, id in ipairs((function()
			local insertion_ids = {} --: is(insertion_ids, List(String))
			for id in pairs(insertion_start_by_id) do insertion_ids[#insertion_ids + 1] = id end
			table.sort(insertion_ids)
			return insertion_ids
		end)()) do end_insertion(id, element) end
		for _, open_comment in pairs(open_comment_by_id) do
			text_builder.add_mark({ discriminator = "comment", start_byte = open_comment.start_byte, end_byte = open_comment.start_byte, author_name = get_child_text(open_comment.element, "creator"), text = get_paragraphs_text(open_comment.element) }, open_comment.element.start_byte, open_comment.element.start_byte, open_comment.element.end_byte, open_comment.element.end_byte)
		end
		text_builder.remove_last_character(" ")
		return first_bookmark_name
	end

	--: ParagraphKind = { is_quote = Boolean, is_code = Boolean, is_title = Boolean, is_horizontal_line = Boolean, heading_level = Optional(Number), inline_styles = Set(String) }
	--: OpenCode = { code_block = documents.CodeBlock, text_builder = source_mapped_document.TextBuilder }
	local function classify_paragraph(name)
		--: is(name, Optional(String))
		--: returns(ParagraphKind)
		local paragraph_kind, is_automatic_style = { is_quote = false, is_code = false, is_title = false, is_horizontal_line = false, heading_level = nil, inline_styles = {} }, true --: is(paragraph_kind, ParagraphKind); is(is_automatic_style, Boolean)
		local decided_styles = {} --: is(decided_styles, Set(String))
		visit_styles("paragraph", name, function(style)
			-- The formatting of a named style, such as that of a heading, follows from what the paragraph is. That of an automatic style was
			-- applied to this paragraph.
			is_automatic_style = is_automatic_style and not style.is_named
			for inline_style, is_on in pairs(style.inline_styles) do
				if is_automatic_style and not decided_styles[inline_style] then
					decided_styles[inline_style] = true
					if is_on then paragraph_kind.inline_styles[inline_style] = true end
				end
			end
			if style.is_named then
				if QUOTE_STYLE_NAMES[style.name] then paragraph_kind.is_quote = true elseif CODE_STYLE_NAMES[style.name] then paragraph_kind.is_code = true elseif style.name == "title" then paragraph_kind.is_title = true elseif style.name == "horizontal line" then paragraph_kind.is_horizontal_line = true end
				paragraph_kind.heading_level = paragraph_kind.heading_level or tonumber(style.name:match("^heading (%d+)$") or "") or style.heading_level
			end
			return true
		end)
		if paragraph_kind.is_code then paragraph_kind.inline_styles.code = nil end
		return paragraph_kind
	end

	local function contains_heading(list_element)
		--: is(list_element, Element)
		--: returns(Boolean)
		for _, item in ipairs(list_child_elements(list_element, nil)) do for _, item_child in ipairs(list_child_elements(item, nil)) do if item_child.name == "h" or item_child.name == "list" and contains_heading(item_child) then return true end end end
		return false
	end

	-- list_style_name, list_depth: Those of the list that contains the element.
	add_blocks = function(element, block_list, list_style_name, list_depth)
		--: is(element, Element); is(block_list, List(Block)); is(list_style_name, Optional(String)); is(list_depth, Number)
		--: returns()
		local add_child_blocks = add_blocks
		if not add_child_blocks then return end
		-- Each line of code is a paragraph of its own, so the next paragraph can continue the block.
		local open_code = nil --: is(open_code, Optional(OpenCode))
		-- Each paragraph of a quote is on its own, too.
		local open_quote_index = nil --: is(open_quote_index, Optional(Number))
		local function parse_table(table_element)
			--: is(table_element, Element)
			--: returns(documents.TableBlock)
			local rows = {} --: is(rows, List(List(documents.DocumentTableCell)))
			local function add_rows(row_group, is_header)
				--: is(row_group, Element); is(is_header, Boolean)
				--: returns()
				for _, row in ipairs(list_child_elements(row_group, nil)) do
					if row.name == "table-row" then
						local cells = {} --: is(cells, List(documents.DocumentTableCell))
						for _, cell in ipairs(list_child_elements(row, "table-cell")) do
							for _ = 1, math.min(parse_number_attribute(cell, "number-columns-repeated") or 1, MAX_REPEAT_COUNT) do
								local cell_blocks = {} --: is(cell_blocks, List(Block))
								add_child_blocks(cell, cell_blocks, nil, 0)
								cells[#cells + 1] = { blocks = cell_blocks, is_header = is_header, column_span = parse_number_attribute(cell, "number-columns-spanned") or 1, row_span = parse_number_attribute(cell, "number-rows-spanned") or 1 }
							end
						end
						for _ = 1, math.min(parse_number_attribute(row, "number-rows-repeated") or 1, MAX_REPEAT_COUNT) do rows[#rows + 1] = cells end
					elseif row.name == "table-header-rows" then add_rows(row, true)
					elseif row.name == "table-rows" or row.name == "table-row-group" then add_rows(row, is_header) end
				end
			end
			add_rows(table_element, false)
			return { discriminator = "table", rows = rows }
		end
		local function parse_list(list_element)
			--: is(list_element, Element)
			--: returns()
			local effective_style_name = find_attribute(list_element, "style-name") or list_style_name
			if contains_heading(list_element) then
				-- This list only numbers the headings in it.
				for _, item in ipairs(list_child_elements(list_element, nil)) do add_child_blocks(item, block_list, effective_style_name, list_depth + 1) end
				return
			end
			local list_level = (list_levels_by_style[effective_style_name or ""] or {})[list_depth + 1]
			local list_block, list_key = { discriminator = "list", items = {}, is_ordered = list_level ~= nil and list_level.is_ordered, first_item_number = list_level and list_level.first_item_number or 1 }, (effective_style_name or "") .. " " .. list_depth --: is(list_block, documents.ListBlock)
			local continues_numbering = find_attribute(list_element, "continue-numbering") == "true" or find_attribute(list_element, "continue-list") ~= nil
			if continues_numbering then list_block.first_item_number = list_block.first_item_number + (item_count_by_list[list_key] or 0) end
			for _, item in ipairs(list_child_elements(list_element, nil)) do
				if item.name == "list-item" or item.name == "list-header" then
					local item_blocks = {} --: is(item_blocks, List(Block))
					if #list_block.items == 0 then list_block.first_item_number = parse_number_attribute(item, "start-value") or list_block.first_item_number end
					add_child_blocks(item, item_blocks, effective_style_name, list_depth + 1)
					list_block.items[#list_block.items + 1] = { blocks = item_blocks, is_checked = nil }
				end
			end
			item_count_by_list[list_key] = (continues_numbering and item_count_by_list[list_key] or 0) + #list_block.items
			block_list[#block_list + 1] = list_block
		end
		for _, child_element in ipairs(list_child_elements(element, nil)) do
			pause_if_slice_is_over()
			if child_element.name == "p" or child_element.name == "h" then
				local paragraph_kind, following_blocks = classify_paragraph(find_attribute(child_element, "style-name")), {} --: is(following_blocks, List(Block))
				local heading_level = child_element.name == "h" and (parse_number_attribute(child_element, "outline-level") or 1) or paragraph_kind.is_title and 1 or paragraph_kind.heading_level
				local previous_code = open_code
				if paragraph_kind.is_code and not heading_level and previous_code then
					previous_code.text_builder.add_text("\n", child_element.start_byte, child_element.start_byte, false, "")
					add_inline_text(previous_code.text_builder, child_element, {}, following_blocks)
					previous_code.code_block.text = previous_code.text_builder.get_text()
				else
					open_code = nil
					local text_builder = source_mapped_document.create_text_builder(1, parsed_document.mark_places)
					local bookmark_name = add_inline_text(text_builder, child_element, heading_level and {} or paragraph_kind.inline_styles, following_blocks)
					local block = { discriminator = "paragraph", text = text_builder.get_text(), marks = text_builder.marks } --: is(block, documents.TextBlock)
					if heading_level then
						block = { discriminator = "heading", text = text_builder.get_text(), marks = text_builder.marks, level = heading_level, name = bookmark_name }
						-- LibreOffice links to headings by this name.
						position_by_id[text_builder.get_text() .. "|outline"] = child_element.start_byte
					elseif paragraph_kind.is_code then
						local code_block = { discriminator = "code", text = text_builder.get_text(), marks = text_builder.marks, language = nil } --: is(code_block, documents.CodeBlock)
						block, open_code = code_block, { code_block = code_block, text_builder = text_builder }
					end
					parsed_document.text_places[block] = text_builder.create_text_place("text", not child_element.is_single_tag and child_element.inner_end_byte or nil, "")
					local is_empty = text_builder.get_byte_length() == 0 and #text_builder.marks == 0
					if is_empty and paragraph_kind.is_horizontal_line then block_list[#block_list + 1] = { discriminator = "thematic break" }
					elseif is_empty and #following_blocks > 0 then -- The paragraph only contains the frame.
					elseif paragraph_kind.is_quote and not heading_level then
						local open_quote = open_quote_index and block_list[open_quote_index]
						if open_quote and open_quote.discriminator == "quote" then open_quote.blocks[#open_quote.blocks + 1] = block
						else
							open_quote_index = #block_list + 1
							block_list[open_quote_index] = { discriminator = "quote", blocks = { block } }
						end
					else block_list[#block_list + 1] = block end
				end
				if #following_blocks > 0 then open_code = nil end
				if not paragraph_kind.is_quote or #following_blocks > 0 then open_quote_index = nil end
				for _, following_block in ipairs(following_blocks) do block_list[#block_list + 1] = following_block end
			else
				if not SKIPPED_ELEMENT_NAMES[child_element.name] then open_code, open_quote_index = nil, nil end
				if child_element.name == "list" then parse_list(child_element)
				elseif child_element.name == "table" then block_list[#block_list + 1] = parse_table(child_element)
				elseif child_element.name == "frame" then
					local text_builder, following_blocks = source_mapped_document.create_text_builder(1, parsed_document.mark_places), {} --: is(following_blocks, List(Block))
					local paragraph_element = { discriminator = "element", name = "p", prefix = "", attributes = {}, child_nodes = { child_element }, start_byte = child_element.start_byte, inner_start_byte = child_element.start_byte, inner_end_byte = child_element.end_byte, end_byte = child_element.end_byte, is_single_tag = false } --: is(paragraph_element, Element)
					add_inline_text(text_builder, paragraph_element, {}, following_blocks)
					if #text_builder.marks > 0 then
						local block = { discriminator = "paragraph", text = text_builder.get_text(), marks = text_builder.marks } --: is(block, documents.ParagraphBlock)
						parsed_document.text_places[block] = text_builder.create_text_place("text", child_element.end_byte, "")
						block_list[#block_list + 1] = block
					end
					for _, following_block in ipairs(following_blocks) do block_list[#block_list + 1] = following_block end
				elseif child_element.name == "change-start" then insertion_start_by_id[find_attribute(child_element, "change-id") or ""] = 0
				elseif child_element.name == "change-end" then insertion_start_by_id[find_attribute(child_element, "change-id") or ""] = nil
				elseif child_element.name == "section" or child_element.name == "index-body" or child_element.name == "index-title" or child_element.name == "text-box" or child_element.name == "numbered-paragraph" or child_element.name == "page-sequence" or child_element.name == "custom-shape" or child_element.name == "g" then add_child_blocks(child_element, block_list, list_style_name, list_depth)
				elseif find_child_element(child_element, "index-body") then add_child_blocks(child_element, block_list, list_style_name, list_depth) end
			end
		end
	end
	add_blocks(text_element, parsed_document.blocks, nil, 0)
	return parsed_document, nil
end

-- "#3.1.Name|outline" is a link to a heading by its text, with its number if it has one. "#Name" is one to a bookmark.
local function create_link_resolver(position_by_id)
	--: is(position_by_id, Map(String, Number))
	--: returns(Function({ Number, String }, { Optional(Number), Optional(String) }))
	return function(part_index, destination)
		--: is(part_index, Number); is(destination, String)
		local fragment = destination:match("^#(.+)$")
		if not fragment then return nil, nil end
		fragment = percent_encoding.decode(fragment)
		if not position_by_id[fragment] then fragment = fragment:gsub("^[%d.]+%s*", "") end
		return part_index, fragment
	end
end

-- The documents can't be changed.
function M.create_reader(dependencies, run_in_slices)
	--: is(dependencies, zip_format.ZipFormatDependencies); is(run_in_slices, results.RunInSlices)
	--: returns(documents.DocumentReader)
	return { supported_formats = { M.FORMAT }, read_document = function(serialized_document, callback)
		--: is(serialized_document, documents.SerializedDocument)
		--: is(callback, results.ResultCallback(results.WithDataLosses(documents.Document)))
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(zip_archive.open_zip_content(dependencies, serialized_document.content, function(opening_result)
			if opening_result.discriminator ~= "done" then return callback(opening_result) end
			local archive, text_by_path = opening_result.value, {} --: is(text_by_path, Map(String, String))
			local function finish()
				--: returns()
				local object_xml_by_folder = {} --: is(object_xml_by_folder, Map(String, String))
				for path, text in pairs(text_by_path) do
					local folder = path:match("^(.+)/content%.xml$")
					if folder then object_xml_by_folder[folder] = text end
				end
				operation_sequence.set_current_operation(document_parsing_session.read_document_in_slices(run_in_slices, serialized_document.content, false, function(session, content)
					local parsed_document, error_message = parse_document({ content_xml = text_by_path["content.xml"] or "", styles_xml = text_by_path["styles.xml"], metadata_xml = text_by_path["meta.xml"], object_xml_by_folder = object_xml_by_folder }, session.pause_if_slice_is_over)
					if not parsed_document then return nil, error_message or "" end
					local document = { format = M.FORMAT, content = content, title = parsed_document.title, author_names = parsed_document.author_names, blocks = parsed_document.blocks, create_changed_document = nil, suggest_changes = nil, read_embedded_image = function(image_mark, read_callback)
						return archive.read(percent_encoding.decode(image_mark.destination), read_callback)
					end, find_source_range = nil, link_targets = source_mapped_document.find_link_targets(parsed_document, create_link_resolver(parsed_document.id_positions[1] or {})) } --: is(document, documents.Document)
					return document, nil
				end, function(result)
					if result.discriminator == "failed" then return callback(results.failed("it isn't a readable OpenDocument text: " .. result.error_message)) end
					callback(result)
				end))
			end
			local wanted_paths = { "META-INF/manifest.xml", "content.xml", "styles.xml", "meta.xml" } --: is(wanted_paths, List(String))
			local function read_next(path_index)
				--: is(path_index, Number)
				--: returns()
				local path = wanted_paths[path_index]
				if not path then return finish() end
				if not archive.file_by_path[path] then
					if path == "content.xml" then return callback(results.failed("it has no text content")) end
					return read_next(path_index + 1)
				end
				operation_sequence.set_current_operation(archive.read(path, function(reading_result)
					if reading_result.discriminator ~= "done" then return callback(reading_result) end
					text_by_path[path] = reading_result.value
					if path_index == 1 and reading_result.value:find("encryption-data", 1, true) then return callback(results.failed("it's password-protected")) end
					if path == "content.xml" then
						-- A formula is an embedded object with a content.xml of its own.
						local known_objects = {} --: is(known_objects, Set(String))
						for object in reading_result.value:gmatch("<draw:object%s[^>]*xlink:href=\"%.?/?([^\"]+)\"") do
							if not known_objects[object] then
								known_objects[object] = true
								wanted_paths[#wanted_paths + 1] = source_mapped_xml.decode_character_references(object, false) .. "/content.xml"
							end
						end
					end
					read_next(path_index + 1)
				end))
			end
			read_next(1)
		end))
		return operation_sequence.operation
	end }
end

return M
