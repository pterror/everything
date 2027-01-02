-- Converters from the blocks and marks of a document to the elements of a page, for documents.document_conversion, so that the same code
-- shows documents and HTML.
-- The text of a document becomes text nodes and is never parsed as HTML.
local document_block_converters = require("documents.document_block_converters")
local document_content_kinds = require("documents.document_content_kinds")
local document_conversion = require("documents.document_conversion")
local documents = require("documents.document")
local formulas = require("pages.formulas")
local nested_text_marks = require("documents.nested_text_marks")
local results = require("results")
local syntax = require("documents.syntax")
local dom_tree = require("pages.dom_tree")
local unique_names = require("documents.unique_names")
--: local document_page_converter = require("pages.document_page_converter")

local M = {}

--: local Element = dom_tree.Element
--: local Block = documents.DocumentBlock
local ELEMENTS_BY_TEXT_STYLE = { emphasized = "em", strong = "strong", struck = "s", underlined = "u", raised = "sup", lowered = "sub" }
--: is(ELEMENTS_BY_TEXT_STYLE, Map(String, String))

function M.create_style_sheet(document_style)
	--: is(document_style, document_page_converter.DocumentStyle)
	--: returns(String)
	return (([[
html { color: TEXT; background: BACK; font: SIZEpx/1.5 FAMILIES }
body { margin: 0 auto; max-width: 46em; padding: AROUND }
h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.4em 0 0.6em }
h1 { font-size: 1.8em } h2 { font-size: 1.45em } h3 { font-size: 1.2em } h4 { font-size: 1em } h5, h6 { font-size: 0.9em }
p, ul, ol, pre, table, blockquote { margin: 0.8em 0 }
li > ul, li > ol { margin: 0.2em 0 }
li { margin: 0.2em 0 }
a { color: ACCENT }
blockquote { padding: 0 0 0 1em; border-left: 3px solid LINE; color: FAINT }
code, pre { font-family: FIXED; font-size: PARTem }
code { background: RAISED; border-radius: 3px; padding: 0.1em 0.3em }
pre { background: RAISED; border-radius: 6px; padding: 0.8em 1em; overflow-x: auto; direction: ltr; text-align: left }
pre code { background: none; padding: 0; font-size: 1em }
table { border-collapse: collapse }
td, th { border: 1px solid LINE; padding: 0.3em 0.7em; vertical-align: top }
td:not([align]), th:not([align]) { text-align: start }
th { background: RAISED }
hr { border: 0; border-top: 1px solid LINE; margin: 1.5em 0 }
img { max-width: 100% }
ins { text-decoration-color: ADDED; background: ADDED }
del { background: REMOVED }
.comment-on { background: MARKED }
.said { color: FAINT; font-size: 0.9em }
.spoken { color: SPOKEN }
.substituted { display: inline-block; border-bottom: 1px dotted FAINT }
details { margin: 0.8em 0 }
.group[title="term"] { font-weight: bold }
.group[title="term"] > p { margin-bottom: 0 }
.group[title="definition"] { margin-left: 2em }
.group[title="definition"] > :first-child { margin-top: 0.2em }
summary { cursor: pointer; color: FAINT }
summary > p { display: inline; margin: 0 }
.unknown { color: FAINT; border: 1px dashed LINE; padding: 0.3em 0.7em }
.notes { border-top: 1px solid LINE; margin-top: 2em; font-size: 0.9em }
.task { list-style-type: none }
.s-text { color: WORD } .s-number { color: NUMBER } .s-comment { color: COMMENT; font-style: italic } .s-name { color: NAME }
INSIDE]]):gsub("%u%u%u%u+", { AROUND = document_style.is_embedded and "0" or "1.5em", INSIDE = document_style.is_embedded and "body > :first-child { margin-top: 0 }\nbody > :last-child { margin-bottom: 0 }\n" or "", PART = ("%g"):format(document_style.code_font_size_ratio or 0.9), TEXT = document_style.text_color, BACK = document_style.background_color, SIZE = ("%g"):format(document_style.font_size_px), FAMILIES = document_style.font_families, ACCENT = document_style.accent_color, LINE = document_style.border_color, FAINT = document_style.secondary_text_color, SPOKEN = document_style.speech_color or document_style.accent_color, FIXED = document_style.monospace_font_families, RAISED = document_style.raised_background_color, ADDED = document_style.insertion_color,
		REMOVED = document_style.deletion_color, MARKED = document_style.comment_highlight_color, WORD = document_style.string_color, NUMBER = document_style.number_color, COMMENT = document_style.comment_color, NAME = document_style.name_color }))
end

local function create_element(name, attributes, child_nodes)
	--: is(name, String); is(attributes, Map(String, String)); is(child_nodes, List(dom_tree.Node))
	--: returns(Element)
	local element = dom_tree.create_element(name, attributes, -1)
	for _, child_node in ipairs(child_nodes) do dom_tree.append_child(element, child_node) end
	return element
end

-- Marks --------------------------------------------------------------------------------

-- The converters return an element without the marked text, except where something replaces that text. get_link_url: returns the value of href.
function M.create_dom_mark_converters(get_link_url, get_image_replacement)
	--: is(get_link_url, Function({ documents.LinkMarkWithDestination(D) }, { String })); is(get_image_replacement, Optional(document_page_converter.GetImageReplacement))
	--: returns(document_block_converters.InlineMarkConverters(D, B, document_conversion.MarkConversionContext(B, dom_tree.Node), Element))
	return {
		convert_style_mark = function(mark, context) return create_element(ELEMENTS_BY_TEXT_STYLE[mark.text_style] or "span", mark.text_style == "spoken" and { class = "spoken" } or {}, {}) end,
		convert_code_mark = function(_, context) return create_element("code", {}, {}) end,
		convert_link_mark = function(mark, context) return create_element("a", { href = get_link_url(mark), title = mark.title }, {}) end,
		convert_image_mark = function(mark, context)
			local text = context.get_marked_text(mark)
			local replacement = get_image_replacement and get_image_replacement(mark.destination)
			if not replacement then return create_element("img", { src = mark.destination, alt = text, title = mark.title, width = mark.html_width, height = mark.html_height }, {}) end
			local target_url = replacement.target_url
			return create_element(target_url and "a" or "span", target_url and { href = target_url, title = mark.destination } or { class = "said", title = mark.destination }, { dom_tree.create_text((text ~= "" and text .. " · " or "") .. replacement.label) })
		end,
		-- If pages.formulas can't parse the formula, its source is shown.
		convert_formula_mark = function(mark) return formulas.parse_formula(mark.source, mark.notation, mark.is_display) or create_element("code", {}, { dom_tree.create_text(mark.source) }) end,
		convert_footnote_mark = function(mark, context)
			local footnote_number = ("%d"):format(context.get_footnote_number(mark))
			return create_element("sup", {}, { create_element("a", { href = "#note-" .. footnote_number, id = "note-back-" .. footnote_number, role = "doc-noteref" }, { dom_tree.create_text(footnote_number) }) })
		end,
		convert_citation_mark = function(mark)
			local citation_texts = {}
			--: is(citation_texts, List(String))
			for i, cited_source in ipairs(mark.cited_sources) do
				local prefix, suffix = cited_source.prefix, cited_source.suffix
				citation_texts[i] = (prefix ~= "" and prefix .. " " or "") .. cited_source.key .. (suffix ~= "" and " " .. suffix or "")
			end
			return create_element("span", { class = "said" }, { dom_tree.create_text("[" .. table.concat(citation_texts, "; ") .. "]") })
		end,
		convert_insertion_mark = function(_, context) return create_element("ins", {}, {}) end,
		convert_deletion_mark = function(_, context) return create_element("del", {}, {}) end,
		convert_comment_mark = function(mark, context) return create_element("span", { class = "comment-on", title = mark.text }, {}) end,
		convert_tag_mark = function(mark, context) return create_element("span", { class = "said", title = mark.name }, {}) end,
		convert_embed_mark = function(mark, context) return create_element("span", { class = "said", title = mark.destination }, {}) end,
		-- data-written: pages.document_view and page/pdog/drawing_documents.js copy this text instead of the element's text.
		convert_placeholder_mark = function(mark, context) return create_element("span", { class = "substituted", title = mark.placeholder, ["data-written"] = mark.placeholder }, {}) end,
		convert_unknown_mark = function(mark, context) return create_element("span", { class = "said", title = mark.description }, {}) end,
	}
end

-- Adds the nodes of a marked text to the list. create_mark_element: called for each piece of a mark.
function M.create_dom_marked_text_handler(text_nodes, convert_text_segment, create_mark_element)
	--: is(text_nodes, List(dom_tree.Node)); is(convert_text_segment, Function({ String, Number }, { List(dom_tree.Node) })); is(create_mark_element, Function({ K }, { Element }))
	--: returns(nested_text_marks.MarkedTextHandler(K))
	local innermost_element = nil --: is(innermost_element, Optional(Element))
	return {
		start_inline_mark_piece = function(mark)
			local element = create_mark_element(mark)
			if innermost_element then dom_tree.append_child(innermost_element, element) else text_nodes[#text_nodes + 1] = element end
			innermost_element = element
		end,
		add_text_segment = function(segment_text, segment_start_byte)
			for _, node in ipairs(convert_text_segment(segment_text, segment_start_byte)) do
				if innermost_element then dom_tree.append_child(innermost_element, node) else text_nodes[#text_nodes + 1] = node end
			end
		end,
		end_inline_mark_piece = function(_, is_first_piece_of_mark)
			local element = innermost_element
			if not element then return end
			innermost_element = element.parent
			if is_first_piece_of_mark or #element.child_nodes > 0 then return end
			if innermost_element then dom_tree.remove_node(element) else text_nodes[#text_nodes] = nil end
		end,
	}
end

-- Blocks -------------------------------------------------------------------------------

local function create_plain_text_nodes(text)
	--: is(text, String)
	--: returns(List(dom_tree.Node))
	return { dom_tree.create_text(text) }
end

-- Line breaks in the text of a paragraph are forced line breaks.
local function create_text_nodes_with_line_breaks(text)
	--: is(text, String)
	--: returns(List(dom_tree.Node))
	local nodes = {}
	--: is(nodes, List(dom_tree.Node))
	for line, line_break in text:gmatch("([^\n]*)(\n?)") do
		if line ~= "" then nodes[#nodes + 1] = dom_tree.create_text(line) end
		if line_break ~= "" then nodes[#nodes + 1] = create_element("br", {}, {}) end
	end
	return nodes
end

local function create_highlighted_code_nodes(text, syntax_tree)
	--: is(text, String); is(syntax_tree, syntax.SyntaxNode)
	--: returns(List(dom_tree.Node))
	local nodes, end_of_added = {}, 0
	--: is(nodes, List(dom_tree.Node))
	local function add_span(start_byte, end_byte, class)
		--: is(start_byte, Number); is(end_byte, Number); is(class, String)
		--: returns()
		if start_byte < end_of_added or end_byte <= start_byte or end_byte > #text then return end
		if start_byte > end_of_added then nodes[#nodes + 1] = dom_tree.create_text(text:sub(end_of_added + 1, start_byte)) end
		nodes[#nodes + 1] = create_element("span", { class = class }, { dom_tree.create_text(text:sub(start_byte + 1, end_byte)) })
		end_of_added = end_byte
	end
	local function walk(syntax_node, depth)
		--: is(syntax_node, syntax.SyntaxNode); is(depth, Number)
		--: returns()
		if syntax_node.node_type == "text" or syntax_node.node_type == "number" or syntax_node.node_type == "comment" then add_span(syntax_node.start_byte, syntax_node.end_byte, "s-" .. syntax_node.node_type) return end
		if syntax_node.node_type == "function" or syntax_node.node_type == "type" then
			local defined_name = syntax_node.name and syntax_node.name
			local name_position = defined_name and defined_name ~= "" and text:find(defined_name, syntax_node.start_byte + 1, true)
			if defined_name and name_position and name_position + #defined_name - 1 <= syntax_node.end_byte then add_span(name_position - 1, name_position - 1 + #defined_name, "s-name") end
		end
		-- Limits the recursion. Code written by hand isn't nested this deeply.
		if depth < 200 then for _, child_node in ipairs(syntax_node.child_nodes) do walk(child_node, depth + 1) end end
	end
	walk(syntax_tree, 0)
	if end_of_added < #text then nodes[#nodes + 1] = dom_tree.create_text(text:sub(end_of_added + 1)) end
	return nodes
end

-- Returns whether the list is tight, as in CommonMark: its items have no paragraphs of their own.
local function is_tight_list(list_block, get_built_in_document_block)
	--: is(list_block, documents.ListBlockWithBlocks(B)); is(get_built_in_document_block, Function({ B }, { Optional(documents.BuiltInDocumentBlock(B, K)) }))
	--: returns(Boolean)
	local is_tight = true
	for _, list_item in ipairs(list_block.items) do
		for i, item_block in ipairs(list_item.blocks) do
			local built_in_block = get_built_in_document_block(item_block)
			local is_plain = built_in_block ~= nil and (built_in_block.discriminator == "list" or built_in_block.discriminator == "paragraph" and i == 1)
			is_tight = is_tight and is_plain
		end
	end
	return is_tight
end

local function append_children(element, child_nodes)
	--: is(element, Element); is(child_nodes, List(dom_tree.Node))
	--: returns()
	for _, child_node in ipairs(child_nodes) do dom_tree.append_child(element, child_node) end
end

-- get_heading_id: returns the id of the element, which links lead to.
-- get_syntax_tree: returns nil if the code can't be highlighted, or not yet.
-- record_source_block: called if an element shows the text of a block that has no element of its own, such as the only paragraph of a cell.
function M.create_dom_block_converters(get_heading_id, get_syntax_tree, record_source_block)
	--: is(get_heading_id, Function({ documents.HeadingBlockWithMarks(K) }, { String })); is(record_source_block, Function({ Element, B }, {})); is(get_syntax_tree, Function({ documents.CodeBlockWithMarks(K) }, { Optional(syntax.SyntaxNode) }))
	--: returns(document_block_converters.DocumentBlockConverters(B, K, document_conversion.BlockConversionContext(B, K, dom_tree.Node), Element))
	return {
		convert_paragraph_block = function(block, context) return create_element("p", { dir = "auto" }, context.convert_marked_text(block.text, block.marks, create_text_nodes_with_line_breaks)) end,
		convert_heading_block = function(block, context)
			-- Called before the text is converted, because a link in the text can lead to another heading with the same name.
			local id = get_heading_id(block)
			return create_element("h" .. math.max(1, math.min(6, block.level)), { dir = "auto", id = id }, context.convert_marked_text(block.text, block.marks, create_text_nodes_with_line_breaks))
		end,
		convert_code_block = function(block, context)
			local language, syntax_tree = block.language, get_syntax_tree(block)
			local nodes = syntax_tree and #block.marks == 0 and create_highlighted_code_nodes(block.text, syntax_tree) or context.convert_marked_text(block.text, block.marks, create_plain_text_nodes)
			return create_element("pre", {}, { create_element("code", { class = language and "language-" .. language }, nodes) })
		end,
		convert_list_block = function(block, context)
			local list_element, is_tight = create_element(block.is_ordered and "ol" or "ul", { start = block.is_ordered and block.first_item_number ~= 1 and ("%d"):format(block.first_item_number) or nil }, {}), is_tight_list(block, context.get_built_in_document_block)
			for _, list_item in ipairs(block.items) do
				local has_checkbox = list_item.is_checked ~= nil
				local item_element = create_element("li", { dir = "auto", class = has_checkbox and "task" or nil }, {})
				dom_tree.append_child(list_element, item_element)
				if has_checkbox then append_children(item_element, { create_element("input", { type = "checkbox", disabled = "", checked = list_item.is_checked and "" or nil }, {}), dom_tree.create_text(" ") }) end
				for i, item_block in ipairs(list_item.blocks) do
					local built_in_block = i == 1 and (is_tight or has_checkbox) and context.get_built_in_document_block(item_block) or nil
					if built_in_block and built_in_block.discriminator == "paragraph" then
						append_children(item_element, context.convert_marked_text(built_in_block.text, built_in_block.marks, create_text_nodes_with_line_breaks))
						record_source_block(item_element, item_block)
					else append_children(item_element, context.convert_inner_blocks({ item_block })) end
				end
			end
			return list_element
		end,
		convert_quote_block = function(block, context) return create_element("blockquote", {}, context.convert_inner_blocks(block.blocks)) end,
		convert_group_block = function(block, context)
			-- Browsers and pages.box_tree collapse <details> by themselves.
			local is_collapsible = block.group_role == "details" or block.group_role == "summary"
			return create_element(is_collapsible and block.group_role or "div", is_collapsible and {} or { class = "group", title = block.group_role }, context.convert_inner_blocks(block.blocks))
		end,
		convert_table_block = function(block, context)
			local table_element = create_element("table", {}, {})
			for _, row in ipairs(block.rows) do
				local row_element = create_element("tr", {}, {})
				dom_tree.append_child(table_element, row_element)
				for _, cell in ipairs(row) do
					local cell_element = create_element(cell.is_header and "th" or "td", { dir = "auto", align = cell.align, colspan = cell.column_span > 1 and ("%d"):format(cell.column_span) or nil, rowspan = cell.row_span > 1 and ("%d"):format(cell.row_span) or nil }, {})
					dom_tree.append_child(row_element, cell_element)
					local first_block, only_block = cell.blocks[1], nil
					--: is(only_block, Optional(documents.BuiltInDocumentBlock(B, K)))
					if first_block and #cell.blocks == 1 then only_block = context.get_built_in_document_block(first_block) end
					if first_block and only_block and only_block.discriminator == "paragraph" then
						append_children(cell_element, context.convert_marked_text(only_block.text, only_block.marks, create_text_nodes_with_line_breaks))
						record_source_block(cell_element, first_block)
					else append_children(cell_element, context.convert_inner_blocks(cell.blocks)) end
				end
			end
			return table_element
		end,
		convert_thematic_break_block = function() return create_element("hr", {}, {}) end,
		convert_unknown_block = function(block) return create_element("p", { class = "unknown" }, { dom_tree.create_text(block.description) }) end,
	}
end

-- Pages --------------------------------------------------------------------------------

-- Returns the name of a heading for links. Headings without a name get one by the same rules as on GitHub, so that links in a table of
-- contents work.
function M.get_heading_name(heading_block)
	--: is(heading_block, documents.HeadingBlockWithMarks(K))
	--: returns(String)
	return heading_block.name or (heading_block.text:lower():gsub("[%z\1-\31!-,./:-@%[-%^`{-~]", ""):gsub(" ", "-"))
end

-- Returns the list of footnotes at the end of the page, each with a link back to its reference.
function M.create_dom_footnote_nodes(footnotes, convert_inner_blocks)
	--: is(footnotes, List(documents.FootnoteMarkWithBlocks(B))); is(convert_inner_blocks, Function({ List(B) }, { List(dom_tree.Node) }))
	--: returns(List(dom_tree.Node))
	local list_element = create_element("ol", {}, {})
	for i, footnote in ipairs(footnotes) do
		local footnote_number = ("%d"):format(i)
		local item_element = create_element("li", { id = "note-" .. footnote_number }, convert_inner_blocks(footnote.blocks))
		dom_tree.append_child(list_element, item_element)
		local last_child = item_element.child_nodes[#item_element.child_nodes]
		append_children(last_child and last_child.discriminator == "element" and last_child.name == "p" and last_child or item_element,
			{ dom_tree.create_text(" "), create_element("a", { href = "#note-back-" .. footnote_number, role = "doc-backlink" }, { dom_tree.create_text("↩") }) })
	end
	return { create_element("div", { class = "notes", role = "doc-endnotes" }, { list_element }) }
end

function M.create_page_from_nodes(body_nodes)
	--: is(body_nodes, List(dom_tree.Node))
	--: returns(dom_tree.Page)
	local page = { root = create_element("html", {}, { create_element("head", {}, {}), create_element("body", { dir = "auto" }, body_nodes) }), quirks_mode = "no" }
	--: is(page, dom_tree.Page)
	return page
end

-- The link targets that the reader of a document has found (documents.LinkTarget).
-- get_block_id: returns the id for the element of a block, which is unique in the page.
-- set_target_ids: sets the ids of the elements that links lead to. Called after all links are converted, because they can lead to earlier blocks.
--: DocumentLinks = { get_document_link_url = Function({ documents.LinkMark }, { String }), get_block_id = Function({ documents.TextBlock }, { String }), set_target_ids = Function({ Map(Element, Block) }, {}) }

function M.create_document_links(link_targets)
	--: is(link_targets, List(documents.LinkTarget))
	--: returns(DocumentLinks)
	local target_blocks_by_link, ids_by_block, create_unique_name = {}, {}, unique_names.create_unique_name_generator()
	--: is(target_blocks_by_link, Map(documents.LinkMark, documents.TextBlock)); is(ids_by_block, Map(Block, String))
	for _, link_target in ipairs(link_targets) do target_blocks_by_link[link_target.link] = link_target.block end
	local function get_block_id(block)
		--: is(block, documents.TextBlock)
		--: returns(String)
		local id = ids_by_block[block] or create_unique_name(block.discriminator == "heading" and M.get_heading_name(block) or "place")
		ids_by_block[block] = id
		return id
	end
	return { get_block_id = get_block_id, get_document_link_url = function(link)
		local target_block = target_blocks_by_link[link]
		return target_block and "#" .. get_block_id(target_block) or link.destination
	end, set_target_ids = function(blocks_by_element)
		for element, block in pairs(blocks_by_element) do element.attributes.id = element.attributes.id or ids_by_block[block] end
	end }
end

return M
