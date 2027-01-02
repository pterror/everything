-- Generates the box tree of a page from its elements and their styles (CSS 2.2, 9.2; CSS Display 3; CSS Tables 3, 2).
local inline_formatting = require("pages.inline_formatting")
local properties = require("pages.properties")
local styles = require("pages.styles")
local dom_tree = require("pages.dom_tree")
local utf8 = require("unicode.utf8")
local values = require("pages.css_values")

local M = {}

local floor = math.floor

--: local Element = dom_tree.Element
--: local Style = properties.Style

-- The marker of a list item. symbol: the counter style, if it's one of SYMBOLIC_COUNTER_STYLES, otherwise "".
--: Marker = { text = String, symbol = String, style = Style }
-- A replaced element, or with the kind "empty" a box that we leave empty: for elements that we don't render and for markers inside a list
-- item.
-- label: the text alternative.
--: ReplacedElement = { discriminator = "replaced", replaced_kind = OneOf("image", "formula", "checkbox", "empty"), element = Element, label = String }
--: BlockContent = { discriminator = "block", boxes = List(Box) }
-- text_block_index: in BoxTree.text_blocks.
--: InlineLevelContent = { discriminator = "inline", items = List(InlineItem), text_block_index = Number }
--: Cell = { box = Box, column_span = Number, row_span = Number }
--: Row = { style = Style, element = Optional(Element), cells = List(Cell) }
--: RowGroup = { style = Style, element = Optional(Element), rows = List(Row), display = OneOf("table-header-group", "table-row-group", "table-footer-group") }
--: Column = { style = Style, span = Number, column_group_style = Optional(Style) }
--: TableContent = { discriminator = "table", captions = List(Box), columns = List(Column), row_groups = List(RowGroup) }
-- element: nil for anonymous boxes and pseudo-elements. has_own_style: false if only the inherited properties of `style` apply to this box,
-- as the others belong to an enclosing box.
--: Box = { style = Style, element = Optional(Element), has_own_style = Boolean, content = OneOf(BlockContent, InlineLevelContent, TableContent, ReplacedElement), marker = Optional(Marker) }
--: AtomicInlineItem = { discriminator = "atomic_inline", style = Style, element = Optional(Element), box = Box }
--: InlineItem = OneOf(inline_formatting.TextItem, inline_formatting.BoxStartItem, inline_formatting.BoxEndItem, inline_formatting.ForcedBreakItem, AtomicInlineItem)
-- A block container with inline content.
--: TextBlockBox = { box = Box, content = InlineLevelContent }
-- text_blocks: in document order.
--: BoxTree = { root = Box, text_blocks = List(TextBlockBox) }
-- is_details_open: overrides the `open` attribute of <details>.
-- pause_box_creation: called regularly.
--: Options = { is_details_open = Optional(Function({ Element }, { Boolean })), pause_box_creation = Optional(Function({}, {})) }
--: is_data_type(Options)

-- Counter styles --------------------------------------------------------------------------------------------------------------

local ROMAN_NUMERALS = { { 1000, "m" }, { 900, "cm" }, { 500, "d" }, { 400, "cd" }, { 100, "c" }, { 90, "xc" }, { 50, "l" }, { 40, "xl" }, { 10, "x" }, { 9, "ix" }, { 5, "v" }, { 4, "iv" }, { 1, "i" } }
--: RomanNumeral = { Number, String }
--: is(ROMAN_NUMERALS, List(RomanNumeral))
local LOWER_GREEK_LETTERS = "αβγδεζηθικλμνξοπρστυφχψω"

local function format_alphabetic(value, letter_count, get_letter)
	--: is(value, Number); is(letter_count, Number); is(get_letter, Function({ Number }, { String }))
	--: returns(String)
	local result = ""
	while value > 0 do
		result = get_letter((value - 1) % letter_count) .. result
		value = floor((value - 1) / letter_count)
	end
	return result
end

-- Formats a list item's number, without the suffix. Numbers that the counter style doesn't cover are formatted as decimal (CSS Counter
-- Styles 3, 6).
local function format_counter(value, counter_style)
	--: is(value, Number); is(counter_style, String)
	--: returns(String)
	local digits = ("%d"):format(value)
	if counter_style == "decimal-leading-zero" then return math.abs(value) < 10 and (value < 0 and "-0" or "0") .. math.abs(value) or digits end
	if value > 0 then
		if counter_style == "lower-alpha" or counter_style == "lower-latin" then return format_alphabetic(value, 26, function(letter_index) return string.char(97 + letter_index) end) end
		if counter_style == "upper-alpha" or counter_style == "upper-latin" then return format_alphabetic(value, 26, function(letter_index) return string.char(65 + letter_index) end) end
		if counter_style == "lower-greek" then return format_alphabetic(value, 24, function(letter_index) return LOWER_GREEK_LETTERS:sub(letter_index * 2 + 1, letter_index * 2 + 2) end) end
		if (counter_style == "lower-roman" or counter_style == "upper-roman") and value < 4000 then
			local numerals = ""
			for _, numeral in ipairs(ROMAN_NUMERALS) do
				while value >= numeral[1] do numerals, value = numerals .. numeral[2], value - numeral[1] end
			end
			return counter_style == "upper-roman" and numerals:upper() or numerals
		end
	end
	return digits
end

local SYMBOLIC_COUNTER_STYLES = { disc = true, circle = true, square = true, ["disclosure-open"] = true, ["disclosure-closed"] = true }
--: is(SYMBOLIC_COUNTER_STYLES, Set(String))

-- Quotation marks for `quotes: auto`, by language (CLDR). Other languages get the English ones.
local QUOTES_BY_LANGUAGE = { de = "„“‚‘", fr = "«»«»", es = "«»“”", it = "«»“”", pl = "„”«»", ru = "«»„“", uk = "«»„“", cs = "„“‚‘", sv = "””’’", fi = "””’’", da = "“”‘’", nl = "‘’“”", pt = "“”‘’", ja = "「」『』", zh = "“”‘’", hu = "„”»«" }
--: is(QUOTES_BY_LANGUAGE, Map(String, String))
local function list_auto_quotes(language)
	--: is(language, Optional(String))
	--: returns(List(String))
	local quotes = {}
	--: is(quotes, List(String))
	local quote_characters = QUOTES_BY_LANGUAGE[language and language:lower():match("^%a+") or ""] or "“”‘’"
	for _, code_point in ipairs((utf8.decode_lossy(quote_characters))) do quotes[#quotes + 1] = utf8.encode_code_point(code_point) end
	return quotes
end

-- Box generation --------------------------------------------------------------------------------------------------------------

local IS_ATOMIC_OR_INLINE = { inline = true, ["inline-block"] = true, ["inline-table"] = true }
--: is(IS_ATOMIC_OR_INLINE, Set(String))
local IS_ROW_GROUP = { ["table-header-group"] = true, ["table-row-group"] = true, ["table-footer-group"] = true }
--: is(IS_ROW_GROUP, Set(String))
local IS_LIST_ELEMENT = { ol = true, ul = true, menu = true, dir = true }
--: is(IS_LIST_ELEMENT, Set(String))

function M.get_language(element)
	--: is(element, Optional(Element))
	--: returns(Optional(String))
	local ancestor = element
	while ancestor do
		local language = ancestor.attributes.lang or ancestor.attributes["xml:lang"]
		if language then return language ~= "" and language or nil end
		ancestor = ancestor.parent
	end
	return nil
end

local function parse_span(text, max_span)
	--: is(text, Optional(String)); is(max_span, Number)
	--: returns(Number)
	local digits = text and text:match("^%s*%+?(%d+)")
	local value = type(digits) == "string" and tonumber(digits) or 1
	return math.min(max_span, math.max(1, value))
end

function M.create(page, styling, options)
	--: is(page, dom_tree.Page); is(styling, styles.Styling); is(options, Options)
	--: returns(BoxTree)
	local text_blocks, quote_depth, pause = {}, 0, options.pause_box_creation
	--: is(text_blocks, List(TextBlockBox))
	local last_value_by_list = {}
	--: is(last_value_by_list, Map(Element, Number))

	-- Returns the style of an anonymous box, which only has the inherited properties.
	local anonymous_styles = weak_map()
	--: is(anonymous_styles, Map(Style, Style))
	local function get_anonymous_style(style, display)
		--: is(style, Style); is(display, properties.Display)
		--: returns(Style)
		local anonymous_style = anonymous_styles[style]
		if not anonymous_style or anonymous_style.display ~= display then
			anonymous_style = properties.create_inherited_style(style)
			anonymous_style.display, anonymous_style.text_decorations, anonymous_style.unicode_bidi = display, style.text_decorations, style.unicode_bidi == "plaintext" and "plaintext" or "normal"
			anonymous_styles[style] = anonymous_style
		end
		return anonymous_style
	end

	local function count_list_item(element)
		--: is(element, Element)
		--: returns(Number)
		local list_element = element.parent
		while list_element and not IS_LIST_ELEMENT[list_element.name] do list_element = list_element.parent end
		list_element = list_element or element.parent or element
		local own_value = tonumber(element.attributes.value or "")
		local step = list_element.name == "ol" and list_element.attributes.reversed and -1 or 1
		local value = last_value_by_list[list_element]
		if own_value and element.name == "li" then value = floor(own_value)
		elseif value then value = value + step
		else
			local start_value = list_element.name == "ol" and tonumber(list_element.attributes.start or "") or nil
			if start_value then value = floor(start_value)
			elseif step < 0 then
				value = 0
				for _, list_item in ipairs(dom_tree.list_descendant_elements_by_name(list_element, "li")) do
					local ancestor = list_item.parent
					while ancestor and not IS_LIST_ELEMENT[ancestor.name] do ancestor = ancestor.parent end
					if ancestor == list_element and styling.get_computed_style(list_item).style.display == "list-item" then value = value + 1 end
				end
			else value = 1 end
		end
		last_value_by_list[list_element] = value
		return value
	end

	local function create_marker(element, style)
		--: is(element, Element); is(style, Style)
		--: returns(Optional(Marker))
		local value = count_list_item(element)
		if style.list_style_type == "none" then return nil end
		local marker_style = properties.create_inherited_style(style)
		marker_style.white_space, marker_style.text_transform, marker_style.text_indent, marker_style.unicode_bidi = "pre", "none", { px = 0, percentage = 0 }, "isolate"
		if style.list_style_type == "text" then return { text = style.list_style_text, symbol = "", style = marker_style } end
		local is_symbol = SYMBOLIC_COUNTER_STYLES[style.list_style_type]
		if is_symbol then return { text = "", symbol = style.list_style_type, style = marker_style } end
		return { text = format_counter(value, style.list_style_type) .. ". ", symbol = "", style = marker_style }
	end

	-- Collects the children of a box, and wraps consecutive inline content in anonymous block boxes. is_blank: `items` has only collapsible
	-- spaces.
	-- open_items: the inline boxes that aren't closed yet.
	--: BoxBuilder = { boxes = List(Box), items = List(InlineItem), open_items = List(inline_formatting.BoxStartItem), has_blocks = Boolean, style = Style, is_blank = Boolean, table_parts = Optional(List(TablePart)) }
	-- A child of a table, row group or row, or one that needs an anonymous table around it. display: "anonymous-cell" for a box with the
	-- content that isn't in a cell.
	--: TablePart = { display = String, style = Style, element = Optional(Element), box = Optional(Box) }

	local function create_builder(style)
		--: is(style, Style)
		--: returns(BoxBuilder)
		return { boxes = {}, items = {}, open_items = {}, has_blocks = false, style = style, is_blank = true, table_parts = nil }
	end

	local function has_horizontal_edges(style)
		--: is(style, Style)
		--: returns(Boolean)
		local function is_nonzero(length)
			--: is(length, Optional(values.Length))
			--: returns(Boolean)
			return length ~= nil and (length.px ~= 0 or length.percentage ~= 0)
		end
		return is_nonzero(style.margin_left) or is_nonzero(style.margin_right) or is_nonzero(style.padding_left) or is_nonzero(style.padding_right) or style.border_left.style ~= "none" and style.border_left.width > 0
			or style.border_right.style ~= "none" and style.border_right.width > 0
	end

	local function create_anonymous_inline_box(style, items)
		--: is(style, Style); is(items, List(InlineItem))
		--: returns(Box, InlineLevelContent)
		local content = { discriminator = "inline", items = items, text_block_index = 0 }
		--: is(content, InlineLevelContent)
		local box = { style = style, element = nil, has_own_style = false, content = content, marker = nil }
		--: is(box, Box)
		return box, content
	end

	-- Puts the collected inline content in an anonymous block box. Inline boxes that are still open continue in the next one.
	local function finish_inline_content(builder)
		--: is(builder, BoxBuilder)
		--: returns()
		local items = builder.items
		for _ = 1, #builder.open_items do items[#items + 1] = { discriminator = "box_end", is_last_fragment = false } end
		if not builder.is_blank then
			local style = get_anonymous_style(builder.style, "block")
			-- text-indent only applies to the first line of the block container (CSS 2.2, 16.1).
			if #builder.boxes > 0 and (style.text_indent.px ~= 0 or style.text_indent.percentage ~= 0) then
				style = properties.create_inherited_style(style)
				style.display, style.text_decorations, style.unicode_bidi, style.text_indent = "block", builder.style.text_decorations, builder.style.unicode_bidi == "plaintext" and "plaintext" or "normal", { px = 0, percentage = 0 }
			end
			builder.boxes[#builder.boxes + 1] = (create_anonymous_inline_box(style, items))
		end
		builder.items, builder.is_blank = {}, true
		for i, open_item in ipairs(builder.open_items) do
			local continued_item = { discriminator = "box_start", style = open_item.style, element = open_item.element, is_first_fragment = false }
			--: is(continued_item, inline_formatting.BoxStartItem)
			builder.open_items[i], builder.items[i] = continued_item, continued_item
		end
	end
	local create_table_box

	-- Wraps the collected table parts in an anonymous table.
	local function finish_table_parts(builder)
		--: is(builder, BoxBuilder)
		--: returns()
		local table_parts = builder.table_parts
		builder.table_parts = nil
		if not table_parts then return end
		local box = create_table_box(get_anonymous_style(builder.style, "table"), nil, table_parts)
		finish_inline_content(builder)
		builder.boxes[#builder.boxes + 1], builder.has_blocks = box, true
	end
	local function add_block(builder, box)
		--: is(builder, BoxBuilder); is(box, Box)
		--: returns()
		finish_table_parts(builder)
		finish_inline_content(builder)
		builder.boxes[#builder.boxes + 1], builder.has_blocks = box, true
	end
	local function add_text(builder, text, style, element, is_wbr)
		--: is(is_wbr, Optional(Boolean)); is(builder, BoxBuilder); is(text, String); is(style, Style); is(element, Optional(Element))
		--: returns()
		if text == "" then return end
		local is_blank = not text:find("[^ \t\r\n\f]") and (style.white_space == "normal" or style.white_space == "nowrap" or style.white_space == "pre-line" and not text:find("\n", 1, true))
		if builder.table_parts then
			if is_blank then return end
			finish_table_parts(builder)
		end
		if not is_blank then builder.is_blank = false end
		builder.items[#builder.items + 1] = { discriminator = "text", text = text, style = style, element = element, is_wbr = is_wbr or false }
	end
	local function add_item(builder, item)
		--: is(builder, BoxBuilder); is(item, InlineItem)
		--: returns()
		finish_table_parts(builder)
		builder.items[#builder.items + 1], builder.is_blank = item, false
	end

	local function finish_box(builder, style, element)
		--: is(builder, BoxBuilder); is(style, Style); is(element, Optional(Element))
		--: returns(Box)
		finish_table_parts(builder)
		if not builder.has_blocks then
			local items = builder.items
			if builder.is_blank then
				local empty_content = { discriminator = "block", boxes = {} }
				--: is(empty_content, BlockContent)
				return { style = style, element = element, has_own_style = true, content = empty_content, marker = nil }
			end
			local inline_content = { discriminator = "inline", items = items, text_block_index = 0 }
			--: is(inline_content, InlineLevelContent)
			return { style = style, element = element, has_own_style = true, content = inline_content, marker = nil }
		end
		finish_inline_content(builder)
		local block_content = { discriminator = "block", boxes = builder.boxes }
		--: is(block_content, BlockContent)
		return { style = style, element = element, has_own_style = true, content = block_content, marker = nil }
	end

	local add_nodes, add_element, create_table_element_box

	local function add_pseudo_element(builder, element, pseudo_element)
		--: is(builder, BoxBuilder); is(element, Element); is(pseudo_element, OneOf("before", "after"))
		--: returns()
		local computed = styling.get_pseudo_element_style(element, pseudo_element)
		if not computed or computed.style.display == "none" then return end
		local style = computed.style
		local text = ""
		for _, content_item in ipairs(style.content_items or {}) do
			if content_item.discriminator == "text" then text = text .. content_item.text
			else
				local quotes = style.quotes or list_auto_quotes(M.get_language(element))
				if content_item.discriminator == "close-quote" and quote_depth > 0 then quote_depth = quote_depth - 1 end
				local level = math.min(quote_depth, #quotes / 2 - 1)
				if level >= 0 then text = text .. (quotes[level * 2 + (content_item.discriminator == "open-quote" and 1 or 2)] or "") end
				if content_item.discriminator == "open-quote" then quote_depth = quote_depth + 1 end
			end
		end
		if style.display == "inline" or style.display == "contents" then
			if style.display == "inline" then
				finish_table_parts(builder)
				if has_horizontal_edges(style) then builder.is_blank = false end
				builder.items[#builder.items + 1] = { discriminator = "box_start", style = style, element = nil, is_first_fragment = true }
			end
			add_text(builder, text, style, nil)
			if style.display == "inline" then builder.items[#builder.items + 1] = { discriminator = "box_end", is_last_fragment = true } end
			return
		end
		local inner_builder = create_builder(style)
		add_text(inner_builder, text, style, nil)
		local box = finish_box(inner_builder, style, nil)
		if IS_ATOMIC_OR_INLINE[style.display] then add_item(builder, { discriminator = "atomic_inline", style = style, element = nil, box = box }) else add_block(builder, box) end
	end

	-- Adds the content of an element, with ::before and ::after.
	local function add_contents(builder, element, style)
		--: is(builder, BoxBuilder); is(element, Element); is(style, Style)
		--: returns()
		add_pseudo_element(builder, element, "before")
		add_nodes(builder, element, style)
		add_pseudo_element(builder, element, "after")
	end

	local function create_box(element, style)
		--: is(element, Element); is(style, Style)
		--: returns(Box)
		if pause then pause() end
		if style.display == "table" or style.display == "inline-table" then return create_table_element_box(element, style) end
		local builder = create_builder(style)
		local marker = style.display == "list-item" and create_marker(element, style) or nil
		if marker and style.is_marker_inside then
			if marker.symbol == "" then
				builder.items[1] = { discriminator = "box_start", style = marker.style, element = nil, is_first_fragment = true }
				add_text(builder, marker.text, marker.style, nil)
				builder.items[#builder.items + 1] = { discriminator = "box_end", is_last_fragment = true }
			else
				local marker_content = { discriminator = "replaced", replaced_kind = "empty", element = element, label = "" }
				--: is(marker_content, ReplacedElement)
				local box = { style = marker.style, element = nil, has_own_style = false, content = marker_content, marker = marker }
				--: is(box, Box)
				add_item(builder, { discriminator = "atomic_inline", style = marker.style, element = nil, box = box })
			end
			marker = nil
		end
		add_contents(builder, element, style)
		local box = finish_box(builder, style, element)
		box.marker = marker
		return box
	end

	local function create_replaced_box(element, style)
		--: is(element, Element); is(style, Style)
		--: returns(Optional(Box))
		local name, attributes = element.name, element.attributes
		local replaced_kind, label = nil, ""
		--: is(replaced_kind, Optional(OneOf("image", "formula", "checkbox", "empty")))
		if element.element_namespace == "math" then replaced_kind = "formula"
		elseif element.element_namespace == "svg" then replaced_kind = "empty"
		elseif name == "img" then replaced_kind, label = "image", attributes.alt or ""
		elseif name == "input" and (attributes.type or ""):lower() == "checkbox" or name == "input" and (attributes.type or ""):lower() == "radio" then replaced_kind = "checkbox"
		elseif name == "input" and (attributes.type or ""):lower() == "image" then replaced_kind, label = "image", attributes.alt or ""
		elseif name == "video" or name == "iframe" or name == "embed" or name == "audio" then replaced_kind, label = "empty", attributes.title or attributes["aria-label"] or "" end
		if not replaced_kind then return nil end
		local content = { discriminator = "replaced", replaced_kind = replaced_kind, element = element, label = label }
		--: is(content, ReplacedElement)
		return { style = style, element = element, has_own_style = true, content = content, marker = nil }
	end

	function add_element(builder, element)
		--: is(builder, BoxBuilder); is(element, Element)
		--: returns()
		if pause then pause() end
		local style = styling.get_computed_style(element).style
		local display = style.display
		if display == "none" then return end
		if element.element_namespace == "html" then
			if element.name == "br" then
				finish_table_parts(builder)
				builder.items[#builder.items + 1], builder.is_blank = { discriminator = "forced_break", element = element }, false
				return
			elseif element.name == "wbr" then
				add_text(builder, "\226\128\139", style, element, true)
				return
			end
		end
		local replaced_box = create_replaced_box(element, style)
		if replaced_box then
			local is_block_level = display == "block" or display == "list-item" or display == "flow-root" or display == "table" or element.name == "math" and element.attributes.display == "block"
			if is_block_level then add_block(builder, replaced_box) else add_item(builder, { discriminator = "atomic_inline", style = style, element = element, box = replaced_box }) end
			return
		end
		if display == "contents" then add_contents(builder, element, style)
		elseif display == "inline" then
			finish_table_parts(builder)
			local open_item = { discriminator = "box_start", style = style, element = element, is_first_fragment = true }
			--: is(open_item, inline_formatting.BoxStartItem)
			if has_horizontal_edges(style) then builder.is_blank = false end
			builder.items[#builder.items + 1], builder.open_items[#builder.open_items + 1] = open_item, open_item
			if element.name == "input" then add_text(builder, element.attributes.value or element.attributes.placeholder or "", style, element) end
			add_contents(builder, element, style)
			finish_table_parts(builder)
			builder.open_items[#builder.open_items] = nil
			builder.items[#builder.items + 1] = { discriminator = "box_end", is_last_fragment = true }
		elseif IS_ATOMIC_OR_INLINE[display] then
			if element.name == "input" then
				local inner_builder = create_builder(style)
				add_text(inner_builder, element.attributes.value or element.attributes.placeholder or "", style, element)
				add_item(builder, { discriminator = "atomic_inline", style = style, element = element, box = finish_box(inner_builder, style, element) })
			else add_item(builder, { discriminator = "atomic_inline", style = style, element = element, box = create_box(element, style) }) end
		elseif IS_ROW_GROUP[display] or display == "table-row" or display == "table-cell" or display == "table-caption" or display == "table-column" or display == "table-column-group" then
			local table_parts = builder.table_parts or {}
			--: is(table_parts, List(TablePart))
			table_parts[#table_parts + 1] = { display = display, style = style, element = element, box = nil }
			builder.table_parts = table_parts
		else add_block(builder, create_box(element, style)) end
	end

	function add_nodes(builder, element, style)
		--: is(builder, BoxBuilder); is(element, Element); is(style, Style)
		--: returns()
		local is_closed, summary = false, nil
		--: is(summary, Optional(Element))
		if element.name == "details" and element.element_namespace == "html" then
			local is_details_open = options.is_details_open
			if is_details_open then is_closed = not is_details_open(element) else is_closed = element.attributes.open == nil end
			for _, node in ipairs(element.child_nodes) do
				if node.discriminator == "element" and node.name == "summary" then summary = summary or node else end
			end
			if summary then add_element(builder, summary) end
			if is_closed then return end
		end
		for _, node in ipairs(element.child_nodes) do
			if node.discriminator == "text" then add_text(builder, node.text, style, element) else if node ~= summary then add_element(builder, node) end end
		end
	end

	-- Tables ------------------------------------------------------------------------------------------------------------------

	-- Lists the children of a table, row group or row. Content that isn't a table part is wrapped in anonymous cells.
	local function list_table_parts(element, style)
		--: is(element, Element); is(style, Style)
		--: returns(List(TablePart))
		local table_parts, cell_builder = {}, create_builder(get_anonymous_style(style, "block"))
		--: is(table_parts, List(TablePart))
		local function finish_anonymous_cell()
			if not cell_builder.is_blank or cell_builder.has_blocks then
				table_parts[#table_parts + 1] = { display = "anonymous-cell", style = cell_builder.style, element = nil, box = finish_box(cell_builder, get_anonymous_style(style, "table-cell"), nil) }
			end
			cell_builder = create_builder(get_anonymous_style(style, "block"))
		end
		local function add_children(parent, parent_style)
			--: is(parent, Element); is(parent_style, Style)
			--: returns()
			for _, node in ipairs(parent.child_nodes) do
				if node.discriminator == "text" then add_text(cell_builder, node.text, parent_style, parent)
				else
					local child_style = styling.get_computed_style(node).style
					local display = child_style.display
					if display == "contents" and not create_replaced_box(node, child_style) then add_children(node, child_style)
					elseif display:find("^table%-") and not create_replaced_box(node, child_style) then
						finish_anonymous_cell()
						table_parts[#table_parts + 1] = { display = display, style = child_style, element = node, box = nil }
					elseif display ~= "none" then add_element(cell_builder, node) end
				end
			end
		end
		add_pseudo_element(cell_builder, element, "before")
		add_children(element, style)
		add_pseudo_element(cell_builder, element, "after")
		finish_anonymous_cell()
		return table_parts
	end

	local function create_cell(table_part)
		--: is(table_part, TablePart)
		--: returns(Cell)
		local element = table_part.element
		local box = table_part.box or element and create_box(element, table_part.style)
		if not box then error("a cell without anything", 0) end
		local attributes = element and element.attributes or {}
		--: is(attributes, Map(String, String))
		local row_span = attributes.rowspan
		return { box = box, column_span = parse_span(attributes.colspan, 1000), row_span = row_span and row_span:match("^%s*0+%s*$") and 0 or parse_span(row_span, 65534) }
	end

	local function create_row(style, element, table_parts)
		--: is(style, Style); is(element, Optional(Element)); is(table_parts, List(TablePart))
		--: returns(Row)
		local row = { style = style, element = element, cells = {} }
		--: is(row, Row)
		for _, table_part in ipairs(table_parts) do
			if table_part.display == "table-cell" or table_part.display == "anonymous-cell" then row.cells[#row.cells + 1] = create_cell(table_part)
			else
				-- Another table part in a row is wrapped in an anonymous table in an anonymous cell.
				local table_box = create_table_box(get_anonymous_style(style, "table"), nil, { table_part })
				local block_content = { discriminator = "block", boxes = { table_box } }
				--: is(block_content, BlockContent)
				row.cells[#row.cells + 1] = { box = { style = get_anonymous_style(style, "table-cell"), element = nil, has_own_style = true, content = block_content, marker = nil }, column_span = 1, row_span = 1 }
			end
		end
		return row
	end

	local function create_row_group(style, element, table_parts, display)
		--: is(style, Style); is(element, Optional(Element)); is(table_parts, List(TablePart)); is(display, OneOf("table-header-group", "table-row-group", "table-footer-group"))
		--: returns(RowGroup)
		local row_group = { style = style, element = element, rows = {}, display = display }
		--: is(row_group, RowGroup)
		local cell_parts = {}
		--: is(cell_parts, List(TablePart))
		local function finish_anonymous_row()
			if #cell_parts > 0 then row_group.rows[#row_group.rows + 1] = create_row(get_anonymous_style(style, "table-row"), nil, cell_parts) end
			cell_parts = {}
		end
		for _, table_part in ipairs(table_parts) do
			local part_element = table_part.element
			if table_part.display == "table-row" and part_element then
				finish_anonymous_row()
				row_group.rows[#row_group.rows + 1] = create_row(table_part.style, part_element, list_table_parts(part_element, table_part.style))
			else cell_parts[#cell_parts + 1] = table_part end
		end
		finish_anonymous_row()
		return row_group
	end

	function create_table_box(style, element, table_parts)
		--: is(style, Style); is(element, Optional(Element)); is(table_parts, List(TablePart))
		--: returns(Box)
		local table_content = { discriminator = "table", captions = {}, columns = {}, row_groups = {} }
		--: is(table_content, TableContent)
		local row_parts, has_header, has_footer = {}, false, false
		--: is(row_parts, List(TablePart))
		local function finish_anonymous_row_group()
			if #row_parts > 0 then table_content.row_groups[#table_content.row_groups + 1] = create_row_group(get_anonymous_style(style, "table-row-group"), nil, row_parts, "table-row-group") end
			row_parts = {}
		end
		for _, table_part in ipairs(table_parts) do
			local part_element, display = table_part.element, table_part.display
			if part_element and display == "table-caption" then
				table_content.captions[#table_content.captions + 1] = create_box(part_element, table_part.style)
			elseif part_element and display == "table-column" then table_content.columns[#table_content.columns + 1] = { style = table_part.style, span = parse_span(part_element.attributes.span, 1000), column_group_style = nil }
			elseif part_element and display == "table-column-group" then
				local has_columns = false
				for _, node in ipairs(part_element.child_nodes) do
					local column_style = node.discriminator == "element" and styling.get_computed_style(node).style
					if node.discriminator == "element" then
						if column_style and column_style.display == "table-column" then
							table_content.columns[#table_content.columns + 1], has_columns = { style = column_style, span = parse_span(node.attributes.span, 1000), column_group_style = table_part.style }, true
						end
					else end
				end
				if not has_columns then table_content.columns[#table_content.columns + 1] = { style = table_part.style, span = parse_span(part_element.attributes.span, 1000), column_group_style = table_part.style } end
			elseif part_element and (display == "table-header-group" or display == "table-row-group" or display == "table-footer-group") then
				finish_anonymous_row_group()
				-- Only the first header group moves to the top, and only the first footer group to the bottom.
				local group_display = "table-row-group"
				--: is(group_display, OneOf("table-header-group", "table-row-group", "table-footer-group"))
				if display == "table-header-group" and not has_header then group_display, has_header = "table-header-group", true
				elseif display == "table-footer-group" and not has_footer then group_display, has_footer = "table-footer-group", true end
				table_content.row_groups[#table_content.row_groups + 1] = create_row_group(table_part.style, part_element, list_table_parts(part_element, table_part.style), group_display)
			else row_parts[#row_parts + 1] = table_part end
		end
		finish_anonymous_row_group()
		local ordered_row_groups = {}
		--: is(ordered_row_groups, List(RowGroup))
		for _, row_group in ipairs(table_content.row_groups) do if row_group.display == "table-header-group" then ordered_row_groups[#ordered_row_groups + 1] = row_group end end
		for _, row_group in ipairs(table_content.row_groups) do if row_group.display == "table-row-group" then ordered_row_groups[#ordered_row_groups + 1] = row_group end end
		for _, row_group in ipairs(table_content.row_groups) do if row_group.display == "table-footer-group" then ordered_row_groups[#ordered_row_groups + 1] = row_group end end
		table_content.row_groups = ordered_row_groups
		return { style = style, element = element, has_own_style = true, content = table_content, marker = nil }
	end

	function create_table_element_box(element, style)
		--: is(element, Element); is(style, Style)
		--: returns(Box)
		return create_table_box(style, element, list_table_parts(element, style))
	end

	local function collect_text_blocks(box)
		--: is(box, Box)
		--: returns()
		if pause then pause() end
		local content = box.content
		if content.discriminator == "inline" then
			text_blocks[#text_blocks + 1] = { box = box, content = content }
			content.text_block_index = #text_blocks
			for _, item in ipairs(content.items) do
				if item.discriminator == "atomic_inline" then collect_text_blocks(item.box) else end
			end
		elseif content.discriminator == "block" then for _, child_box in ipairs(content.boxes) do collect_text_blocks(child_box) end
		elseif content.discriminator == "table" then
			for _, caption in ipairs(content.captions) do collect_text_blocks(caption) end
			for _, row_group in ipairs(content.row_groups) do for _, row in ipairs(row_group.rows) do for _, cell in ipairs(row.cells) do collect_text_blocks(cell.box) end end end
		else return end
	end

	local root = create_box(page.root, styling.get_computed_style(page.root).style)
	collect_text_blocks(root)
	return { root = root, text_blocks = text_blocks }
end

return M
