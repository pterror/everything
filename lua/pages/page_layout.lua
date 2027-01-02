-- Lays out a page (CSS 2.2, 8 to 10) as a sequence of leaves from top to bottom, such as paragraphs and tables. The boxes around them only
-- add space and backgrounds, so that a long page can be laid out leaf by leaf.
local box_tree = require("pages.box_tree")
local page_fonts = require("pages.fonts")
local inline_formatting = require("pages.inline_formatting")
local formula_layout = require("pages.formulas.formula_layout")
local box_fragments = require("pages.box_fragments")
local properties = require("pages.properties")
local tables = require("pages.tables")
local dom_tree = require("pages.dom_tree")
local values = require("pages.css_values")

local M = {}

local floor, max, min, huge = math.floor, math.max, math.min, math.huge

--: local Style = properties.Style
--: local Element = dom_tree.Element
--: local BoxFragment = box_fragments.BoxFragment
--: local Box = box_tree.Box
-- Min-content and max-content width.
--: WidthPair = { Number, Number }
-- Width and height in CSS pixels.
--: NaturalSize = { Number, Number }
-- get_natural_size: nil if the element's image isn't available (yet).
-- scales_limited_images: If max-width limits an image that has a width and a height, its height shrinks along, instead of staying as in
-- browsers.
-- is_image_missing: Whether the image of an element can't be loaded, as opposed to not having arrived yet.
--: Options = { fonts = page_fonts.Fonts, has_quirky_line_height = Boolean, is_quirks_mode = Boolean, scales_limited_images = Boolean, get_natural_size = Function({ Element }, { Optional(NaturalSize) }), is_image_missing = Function({ Element }, { Boolean }), get_formula_layout = Function({ Element, Style }, { formula_layout.FormulaLayout }) }
--: is_data_type(Options)
-- A box around leaves. space_before_first_leaf: from the box's top edge to the leaf's. space_after_last_leaf: from the leaf's bottom edge
-- to the box's.
--: Container = { style = Style, element = Optional(Element), has_own_style = Boolean, x = Number, width = Number, space_before_first_leaf = Number, space_after_last_leaf = Number, first_leaf_index = Number, last_leaf_index = Number }
-- space_above: from the bottom of the leaf before. containers: from the outermost to the innermost. first_text_block_index: greater than
-- last_text_block_index if there's no text block. layout: returns a fragment with x relative to the page and y relative to the leaf's top.
--: Leaf = { space_above = Number, x = Number, width = Number, containers = List(Container), layout = Function({}, { BoxFragment }), first_text_block_index = Number, last_text_block_index = Number, element = Optional(Element) }
-- The parts of a set of adjoining margins, which collapse to the sum of the largest positive and the most negative one. largest_quirky: the
-- largest margin from the quirks mode style sheet. ignores_quirky_margins: at the edge of <body> or of a table cell in quirks mode.
--: CollapsedMargin = { largest_positive = Number, most_negative = Number, largest_quirky = Number, ignores_quirky_margins = Boolean }
-- top_margin, bottom_margin: those that collapse with the container's margins, unless it contains them.
--: Flow = { leaves = List(Leaf), containers = List(Container), pending_markers = List(PendingMarker), space_below = Number, top_margin = CollapsedMargin, bottom_margin = CollapsedMargin }
-- layout_flow: gets the size of the viewport, and a function that is called regularly. layout_page: lays out all leaves at once in a width. get_formatting_context: by text block
-- index.
--: PageLayout = { layout_flow = Function({ Number, Number, Optional(Function({}, {})) }, { Flow }), layout_page = Function({ Flow, Number }, { BoxFragment }), get_formatting_context = Function({ Number }, { inline_formatting.InlineFormattingContext }) }
-- An outside marker that has to be placed at the first line box of its list item. edge_x: of the list item's border box. container_depth:
-- the number of containers up to and including the list item.
--: PendingMarker = { marker = box_tree.Marker, edge_x = Number, is_rtl = Boolean, container_depth = Number }

local function get_margin_size(margin)
	--: is(margin, CollapsedMargin)
	--: returns(Number)
	return (margin.ignores_quirky_margins and margin.largest_positive or max(margin.largest_positive, margin.largest_quirky)) + margin.most_negative
end

local function create_margin(ignores_quirky_margins)
	--: is(ignores_quirky_margins, Boolean)
	--: returns(CollapsedMargin)
	return { largest_positive = 0, most_negative = 0, largest_quirky = 0, ignores_quirky_margins = ignores_quirky_margins }
end

local function collapse_margins(margin, other)
	--: is(margin, CollapsedMargin); is(other, CollapsedMargin)
	--: returns()
	margin.largest_positive, margin.most_negative = max(margin.largest_positive, other.largest_positive), min(margin.most_negative, other.most_negative)
	if not other.ignores_quirky_margins then margin.largest_quirky = max(margin.largest_quirky, other.largest_quirky) end
end

local function add_margin(margin, value, is_quirky)
	--: is(margin, CollapsedMargin); is(value, Number); is(is_quirky, Boolean)
	--: returns()
	if is_quirky and value > 0 then margin.largest_quirky = max(margin.largest_quirky, value) elseif value > 0 then margin.largest_positive = max(margin.largest_positive, value) else margin.most_negative = min(margin.most_negative, value) end
end

-- Returns the parts of the containers' boxes that are behind a leaf, relative to its top.
function M.layout_container_backgrounds(flow, leaf_index, leaf_height)
	--: is(flow, Flow); is(leaf_index, Number); is(leaf_height, Number)
	--: returns(List(BoxFragment))
	local fragments, leaf = {}, flow.leaves[leaf_index]
	--: is(fragments, List(BoxFragment))
	if not leaf then return fragments end
	for _, container in ipairs(leaf.containers) do
		local top, bottom = -leaf.space_above, leaf_height
		if container.first_leaf_index == leaf_index then top = -container.space_before_first_leaf end
		if container.last_leaf_index == leaf_index then bottom = leaf_height + container.space_after_last_leaf end
		local fragment = box_fragments.create(container.x, top, container.width, bottom - top)
		fragment.style, fragment.element, fragment.has_top_edge, fragment.has_bottom_edge, fragment.is_visible = container.has_own_style and container.style or nil, container.element, container.first_leaf_index == leaf_index, container.last_leaf_index == leaf_index, container.style.is_visible
		fragments[#fragments + 1] = fragment
	end
	return fragments
end

-- Returns a box with the text alternative of an image that isn't available.
local function create_label_box(box, content)
	--: is(box, Box); is(content, box_tree.ReplacedElement)
	--: returns(Box)
	local label_style = properties.create_inherited_style(box.style)
	label_style.display = "block"
	local inline_content = { discriminator = "inline", items = { { discriminator = "text", text = content.label, style = label_style, element = box.element, is_wbr = false } }, text_block_index = 0 }
	--: is(inline_content, box_tree.InlineLevelContent)
	return { style = label_style, element = nil, has_own_style = false, content = inline_content, marker = nil }
end

-- Returns an anonymous box with the content of a box, without margins, border and padding.
local function create_content_box(box)
	--: is(box, Box)
	--: returns(Box)
	return { style = box.style, element = nil, has_own_style = false, content = box.content, marker = nil }
end

-- Returns a box with the same content and a fixed border box width, but without margins.
local function create_fixed_width_box(box, width)
	--: is(box, Box); is(width, Number)
	--: returns(Box)
	local fixed_style = properties.create_inherited_style(box.style)
	for _, name in ipairs(properties.list_property_names()) do properties.copy_value(name, fixed_style, box.style) end
	local none = { px = 0, percentage = 0 }
	--: is(none, values.Length)
	fixed_style.display, fixed_style.width, fixed_style.has_border_box, fixed_style.min_width, fixed_style.max_width, fixed_style.opacity, fixed_style.text_decorations = "inline-block", { px = width, percentage = 0 }, true, none, nil, box.style.opacity, box.style.text_decorations
	fixed_style.margin_left, fixed_style.margin_right, fixed_style.margin_top, fixed_style.margin_bottom = none, none, none, none
	return { style = fixed_style, element = box.element, has_own_style = true, content = box.content, marker = nil }
end

function M.create(page_boxes, options)
	--: is(page_boxes, box_tree.BoxTree); is(options, Options)
	--: returns(PageLayout)
	local formatting_contexts = weak_map()
	--: is(formatting_contexts, Map(box_tree.InlineLevelContent, inline_formatting.InlineFormattingContext))
	local fragments_by_atomic_inline = weak_map()
	--: is(fragments_by_atomic_inline, Map(inline_formatting.AtomicInline, BoxFragment))
	local layout_contents, create_atomic_inline, measure_block, measure_contents, create_replaced_fragment

	local function get_formatting_context(box, content)
		--: is(box, Box); is(content, box_tree.InlineLevelContent)
		--: returns(inline_formatting.InlineFormattingContext)
		local known_context = formatting_contexts[content]
		if known_context then return known_context end
		local items = {}
		--: is(items, List(inline_formatting.InlineItem))
		for i, item in ipairs(content.items) do
			if item.discriminator == "atomic_inline" then items[i] = { discriminator = "atomic_inline", style = item.style, element = item.element, atomic_inline = create_atomic_inline(item.box) } else items[i] = item end
		end
		local context = inline_formatting.create_formatting_context(items, box.style, { fonts = options.fonts, has_quirky_line_height = options.has_quirky_line_height, get_language = box_tree.get_language })
		formatting_contexts[content] = context
		return context
	end

	-- Sizes -------------------------------------------------------------------------------------------------------------------

	-- Resolves a value of `width`, `height` or their min and max variants to the size of the border box.
	local function resolve_border_box_size(style, length, percentage_base, border_and_padding)
		--: is(style, Style); is(length, values.Length); is(percentage_base, Number); is(border_and_padding, Number)
		--: returns(Number)
		local resolved = box_fragments.resolve_length(length, percentage_base)
		return style.has_border_box and max(resolved, border_and_padding) or max(0, resolved) + border_and_padding
	end

	-- Returns the border box size of a replaced element. available_width can be infinite.
	local function get_replaced_size(box, content, available_width)
		--: is(box, Box); is(content, box_tree.ReplacedElement); is(available_width, Number)
		--: returns(Number, Number)
		local style = box.style
		local edges = box_fragments.get_border_and_padding(style, available_width)
		local horizontal_edges, vertical_edges = edges.left + edges.right, edges.top + edges.bottom
		local natural_size, attributes, marker = nil, content.element.attributes, box.marker
		--: is(natural_size, Optional(NaturalSize))
		if marker then
			local font = options.fonts.find_font(style.font_families, style.font_weight, style.is_italic)
			local font_size = properties.get_used_font_size(style)
			local metrics = font.get_metrics(font_size)
			local is_arrow = marker.symbol == "disclosure-open" or marker.symbol == "disclosure-closed"
			local symbol_width = is_arrow and font_size * 0.66 + font_size * 0.4 or floor((floor(metrics.ascent * 2 / 3) + 1) / 2) + 1 + floor(font_size)
			return symbol_width, metrics.ascent + metrics.descent
		end
		if content.replaced_kind == "image" then natural_size = options.get_natural_size(content.element)
		elseif content.replaced_kind == "checkbox" then natural_size = { 13, 13 }
		elseif content.replaced_kind == "formula" then
			local layout = options.get_formula_layout(content.element, style)
			return layout.width + horizontal_edges, layout.ascent + layout.descent + vertical_edges
		else
			local attribute_width, attribute_height = tonumber((attributes.width or ""):match("^%s*([%d.]+)%s*p?x?%s*$") or ""), tonumber((attributes.height or ""):match("^%s*([%d.]+)%s*p?x?%s*$") or "")
			natural_size = { attribute_width or 300, attribute_height or content.element.name == "audio" and 54 or 150 }
		end
		local width, height, min_width = style.width, style.height, style.min_width
		if height and height.percentage ~= 0 then height = nil end
		if available_width == huge then
			if width and width.percentage ~= 0 then width = nil end
			if min_width.percentage ~= 0 then min_width = properties.ZERO end
		end
		local content_width = width and resolve_border_box_size(style, width, available_width, horizontal_edges) - horizontal_edges or nil
		local content_height = height and resolve_border_box_size(style, height, 0, vertical_edges) - vertical_edges or nil
		if not natural_size then
			-- The HTML standard, "Images": the alternative text of an image that can't be loaded is laid out like other text, so the size
			-- meant for the image doesn't apply.
			if content.replaced_kind == "image" and content.label ~= "" and options.is_image_missing(content.element) then content_width, content_height = nil, nil end
			-- The label determines the size.
			if not content_width or not content_height then
				local label = layout_contents(create_label_box(box, content), max(0, content_width or available_width - horizontal_edges))
				content_width, content_height = content_width or min(label.content_width, max(0, available_width - horizontal_edges)), content_height or label.height
			end
			return content_width + horizontal_edges, content_height + vertical_edges
		end
		local natural_width, natural_height = natural_size[1], natural_size[2]
		local aspect_ratio = natural_height > 0 and natural_width > 0 and natural_width / natural_height or nil
		local has_width, has_height = content_width ~= nil, content_height ~= nil
		if not content_width then content_width = content_height and aspect_ratio and content_height * aspect_ratio or natural_width end
		if not content_height then content_height = has_width and aspect_ratio and content_width / aspect_ratio or natural_height end
		local min_content_width, min_content_height = resolve_border_box_size(style, min_width, available_width, horizontal_edges) - horizontal_edges, resolve_border_box_size(style, style.min_height, 0, vertical_edges) - vertical_edges
		local max_content_width = style.max_width and resolve_border_box_size(style, style.max_width, available_width, horizontal_edges) - horizontal_edges or huge
		local max_content_height = style.max_height and style.max_height.percentage == 0 and resolve_border_box_size(style, style.max_height, 0, vertical_edges) - vertical_edges or huge
		if aspect_ratio and not has_width and not has_height then
			-- Min and max sizes keep the aspect ratio (CSS 2.2, 10.4).
			local factor = 1
			if content_width > max_content_width then factor = min(factor, max_content_width / content_width) end
			if content_height > max_content_height then factor = min(factor, max_content_height / content_height) end
			if factor == 1 then
				if content_width < min_content_width and content_width > 0 then factor = max(factor, min_content_width / content_width) end
				if content_height < min_content_height and content_height > 0 then factor = max(factor, min_content_height / content_height) end
			end
			content_width, content_height = content_width * factor, content_height * factor
		elseif aspect_ratio and not has_height then
			content_width = max(min_content_width, min(content_width, max_content_width))
			content_height = content_width / aspect_ratio
		elseif aspect_ratio and not has_width then
			content_height = max(min_content_height, min(content_height, max_content_height))
			content_width = content_height * aspect_ratio
		elseif options.scales_limited_images and content.replaced_kind == "image" and content_width > max_content_width then content_height = content_height * max_content_width / content_width end
		return max(min_content_width, min(content_width, max_content_width)) + horizontal_edges, max(min_content_height, min(content_height, max_content_height)) + vertical_edges
	end

	local content_widths_by_box, block_widths_by_box = weak_map(), weak_map()
	--: is(content_widths_by_box, Map(Box, WidthPair)); is(block_widths_by_box, Map(Box, WidthPair))

	local table_layout = nil
	--: is(table_layout, Optional(tables.TableLayout))
	local function get_table_layout()
		--: returns(tables.TableLayout)
		local known_layout = table_layout
		if known_layout then return known_layout end
		local new_layout = tables.create({ measure_contents = measure_contents, layout_contents = layout_contents, measure_block = measure_block, layout_block = function(box, width)
			--: is(box, Box); is(width, Number)
			local block_content = { discriminator = "block", boxes = { box } }
			--: is(block_content, box_tree.BlockContent)
			return layout_contents({ style = box.style, element = nil, has_own_style = false, content = block_content, marker = nil }, width)
		end })
		table_layout = new_layout
		return new_layout
	end

	function measure_contents(box)
		--: is(box, Box)
		--: returns(Number, Number)
		local known_widths = content_widths_by_box[box]
		if known_widths then return known_widths[1], known_widths[2] end
		local content, min_content_width, max_content_width = box.content, 0, 0
		if content.discriminator == "inline" then min_content_width, max_content_width = get_formatting_context(box, content).measure()
		elseif content.discriminator == "block" then
			for _, child_box in ipairs(content.boxes) do
				local child_min_width, child_max_width = measure_block(child_box)
				min_content_width, max_content_width = max(min_content_width, child_min_width), max(max_content_width, child_max_width)
			end
		elseif content.discriminator == "table" then min_content_width, max_content_width = get_table_layout().measure(box)
		else
			local replaced_width = get_replaced_size(box, content, huge)
			min_content_width, max_content_width = replaced_width, replaced_width
		end
		content_widths_by_box[box] = { min_content_width, max_content_width }
		return min_content_width, max_content_width
	end

	-- Returns the min-content and max-content contribution of a box, with margins.
	function measure_block(box)
		--: is(box, Box)
		--: returns(Number, Number)
		local known_widths = block_widths_by_box[box]
		if known_widths then return known_widths[1], known_widths[2] end
		local style, content = box.style, box.content
		if not box.has_own_style then return measure_contents(box) end
		local min_content_width, max_content_width = measure_contents(box)
		local margins = box_fragments.resolve_length(style.margin_left, 0) + box_fragments.resolve_length(style.margin_right, 0)
		local is_replaced, is_table = content.discriminator == "replaced", content.discriminator == "table"
		if is_replaced then
			if style.width and style.width.percentage ~= 0 or style.max_width and style.max_width.percentage ~= 0 then min_content_width = 0 end
		elseif not is_table then
			local edges = box_fragments.get_border_and_padding(style, 0)
			local border_and_padding = edges.left + edges.right
			min_content_width, max_content_width = min_content_width + border_and_padding, max_content_width + border_and_padding
			local width = style.width
			if width and width.percentage == 0 then
				min_content_width = resolve_border_box_size(style, width, 0, border_and_padding)
				max_content_width = min_content_width
			end
		end
		if not is_replaced then
			local border_and_padding = box_fragments.get_border_and_padding(style, 0)
			local max_width = style.max_width
			if max_width and max_width.percentage == 0 then
				local resolved = resolve_border_box_size(style, max_width, 0, border_and_padding.left + border_and_padding.right)
				min_content_width, max_content_width = min(min_content_width, resolved), min(max_content_width, resolved)
			end
			if style.min_width.percentage == 0 and style.min_width.px > 0 then
				local resolved = resolve_border_box_size(style, style.min_width, 0, border_and_padding.left + border_and_padding.right)
				min_content_width, max_content_width = max(min_content_width, resolved), max(max_content_width, resolved)
			end
		end
		min_content_width, max_content_width = max(0, min_content_width + margins), max(0, max_content_width + margins)
		block_widths_by_box[box] = { min_content_width, max_content_width }
		return min_content_width, max_content_width
	end

	-- Returns the height of a marker's line box and the baseline's distance from its top.
	local function get_marker_line(style)
		--: is(style, Style)
		--: returns(Number, Number)
		local font_size = properties.get_used_font_size(style)
		local metrics = options.fonts.find_font(style.font_families, style.font_weight, style.is_italic).get_metrics(font_size)
		local line_height = style.line_height_px or style.line_height_factor and style.line_height_factor * font_size or metrics.ascent + metrics.descent + floor(metrics.line_gap + 0.5)
		return line_height, metrics.ascent + floor((line_height - metrics.ascent - metrics.descent) / 2)
	end

	-- Adds outside markers to the fragment that has the first line box of the list item.
	local function add_markers(fragment, markers, baseline)
		--: is(fragment, BoxFragment); is(markers, List(PendingMarker)); is(baseline, Number)
		--: returns()
		for _, pending_marker in ipairs(markers) do
			local marker, style = pending_marker.marker, pending_marker.marker.style
			if marker.symbol == "" then
				local formatting_context = inline_formatting.create_formatting_context({ { discriminator = "text", text = marker.text, style = style, element = nil, is_wbr = false } }, style, { fonts = options.fonts, has_quirky_line_height = false, get_language = box_tree.get_language })
				local inline_layout = formatting_context.layout(huge)
				local marker_fragment = box_fragments.create(0, baseline - (inline_layout.first_baseline or 0), inline_layout.content_width, inline_layout.height)
				local text_width = 0
				for _, line in ipairs(inline_layout.lines) do for _, text_fragment in ipairs(line.text_fragments) do text_width = max(text_width, text_fragment.x + text_fragment.width) end end
				marker_fragment.x = pending_marker.is_rtl and pending_marker.edge_x - fragment.x or pending_marker.edge_x - fragment.x - text_width
				local content = { discriminator = "inline", inline_layout = inline_layout, text_block_index = 0, fragments_by_atomic_inline = {} }
				--: is(content, box_fragments.InlineFragments)
				marker_fragment.content, marker_fragment.style, marker_fragment.is_visible = content, nil, style.is_visible
				fragment.children[#fragment.children + 1] = marker_fragment
			else
				local font, font_size = options.fonts.find_font(style.font_families, style.font_weight, style.is_italic), properties.get_used_font_size(style)
				local ascent = font.get_metrics(font_size).ascent
				local is_arrow = marker.symbol == "disclosure-open" or marker.symbol == "disclosure-closed"
				local distance = is_arrow and font_size * 0.66 + 8 or floor(ascent * 2 / 3) + 8
				local marker_fragment = box_fragments.create(pending_marker.is_rtl and pending_marker.edge_x - fragment.x + distance - floor((floor(ascent * 2 / 3) + 1) / 2) - 2 or pending_marker.edge_x - fragment.x - distance, baseline, font_size, 0)
				local content = { discriminator = "marker_symbol", symbol = marker.symbol }
				--: is(content, box_fragments.MarkerSymbol)
				marker_fragment.content, marker_fragment.is_visible = content, style.is_visible
				local marker_style = properties.create_inherited_style(style)
				marker_fragment.style = marker_style
				fragment.children[#fragment.children + 1] = marker_fragment
			end
		end
	end

	-- Leaves ------------------------------------------------------------------------------------------------------------------

	local layout_leaves

	local function get_text_block_range(box)
		--: is(box, Box)
		--: returns(Number, Number)
		local first, last_index, content = huge, 0, box.content
		if content.discriminator == "inline" then
			first, last_index = content.text_block_index, content.text_block_index
			for _, item in ipairs(content.items) do
				if item.discriminator == "atomic_inline" then
					local _, last_in_item = get_text_block_range(item.box)
					last_index = max(last_index, last_in_item)
				else end
			end
		elseif content.discriminator == "block" then
			for _, child_box in ipairs(content.boxes) do
				local child_first, child_last = get_text_block_range(child_box)
				first, last_index = min(first, child_first), max(last_index, child_last)
			end
		elseif content.discriminator == "table" then
			for _, caption in ipairs(content.captions) do
				local caption_first, caption_last = get_text_block_range(caption)
				first, last_index = min(first, caption_first), max(last_index, caption_last)
			end
			for _, group in ipairs(content.row_groups) do
				for _, row in ipairs(group.rows) do
					for _, cell in ipairs(row.cells) do
						local cell_first, cell_last = get_text_block_range(cell.box)
						first, last_index = min(first, cell_first), max(last_index, cell_last)
					end
				end
			end
		else return first, last_index end
		return first, last_index
	end

	-- Whether the margins of a box's children don't collapse with its own.
	local function contains_margins(style)
		--: is(style, Style)
		--: returns(Boolean)
		return style.display == "flow-root" or style.overflow_x ~= "visible" and style.overflow_x ~= "clip" or style.overflow_y ~= "visible" and style.overflow_y ~= "clip" or style.display:find("^table") ~= nil or style.display == "inline-block"
	end

	local function get_quirky_margin_container(box)
		--: is(box, Box)
		--: returns(String)
		local name = options.is_quirks_mode and box.element and box.element.name or ""
		return name == "body" and name or (name == "td" or name == "th") and "cell" or ""
	end

	-- Creates the leaves for boxes, without laying out their contents. containing_block_height: nil if it depends on the content. markers:
	-- pending ones for the first line box. quirky_margin_container: "body" or "cell" if quirky margins are ignored at its edges, otherwise
	-- "".
	local function create_flow(child_boxes, width, containing_block_height, containing_style, markers, quirky_margin_container, pause)
		--: is(pause, Optional(Function({}, {}))); is(quirky_margin_container, String); is(child_boxes, List(Box)); is(width, Number); is(containing_block_height, Optional(Number)); is(containing_style, Style); is(markers, List(PendingMarker))
		--: returns(Flow)
		local flow = { leaves = {}, containers = {}, pending_markers = {}, space_below = 0, top_margin = create_margin(false), bottom_margin = create_margin(false) }
		--: is(flow, Flow)
		local leaves = flow.leaves
		local offset, margin, has_top_edge = 0, create_margin(quirky_margin_container ~= ""), false
		--: is(margin, CollapsedMargin)
		--: Open = { container = Container, y = Optional(Number), has_leaf = Boolean }
		local open_containers = {}
		--: is(open_containers, List(Open))

		local function finish_margin()
			if has_top_edge then offset = offset + get_margin_size(margin) else flow.top_margin = margin end
			margin, has_top_edge = create_margin(false), true
			for _, open_container in ipairs(open_containers) do open_container.y = open_container.y or offset end
		end
		-- Markers stay pending if the leaf has no text block.
		local function add_leaf(x, leaf_width, first_text_block_index, last_text_block_index, element, layout)
			--: is(x, Number); is(leaf_width, Number); is(first_text_block_index, Number); is(last_text_block_index, Number); is(element, Optional(Element)); is(layout, Function({}, { BoxFragment }))
			--: returns()
			finish_margin()
			local leaf_containers, known_fragment = {}, nil
			--: is(leaf_containers, List(Container)); is(known_fragment, Optional(BoxFragment))
			local leaf_index = #leaves + 1
			for i, open_container in ipairs(open_containers) do
				local container = open_container.container
				leaf_containers[i] = container
				if not open_container.has_leaf then container.space_before_first_leaf, container.first_leaf_index, open_container.has_leaf = offset - (open_container.y or 0), leaf_index, true end
				container.last_leaf_index = leaf_index
			end
			local leaf_markers = {}
			--: is(leaf_markers, List(PendingMarker))
			if first_text_block_index <= last_text_block_index then leaf_markers, markers = markers, leaf_markers end
			leaves[leaf_index] = { space_above = offset, x = x, width = leaf_width, containers = leaf_containers, first_text_block_index = first_text_block_index, last_text_block_index = last_text_block_index, element = element, layout = function()
				local fragment = known_fragment or layout()
				if not known_fragment then
					local marker_shift = 0
					local first_baseline = fragment.first_baseline or fragment.height
					for i = #leaf_markers, 1, -1 do
						local pending_marker = leaf_markers[i]
						if pending_marker then
							-- Move the list item's content down until its baseline is at the marker's.
							local _, marker_ascent = get_marker_line(pending_marker.marker.style)
							local inner_container = leaf_containers[pending_marker.container_depth + 1]
							local excess = max(0, marker_ascent - first_baseline - marker_shift - (inner_container and inner_container.space_before_first_leaf or 0))
							marker_shift = marker_shift + excess
							for container_index = pending_marker.container_depth + 1, #leaf_containers do
								local nested_container = leaf_containers[container_index]
								if nested_container then nested_container.space_before_first_leaf = nested_container.space_before_first_leaf - excess end
							end
						end
					end
					if marker_shift > 0 then
						local shifted_fragment = box_fragments.create(fragment.x, 0, fragment.width, fragment.height + marker_shift)
						shifted_fragment.children[1], fragment.x, fragment.y = fragment, 0, marker_shift
						shifted_fragment.first_baseline, shifted_fragment.last_baseline = first_baseline + marker_shift, fragment.last_baseline and fragment.last_baseline + marker_shift
						fragment, first_baseline = shifted_fragment, first_baseline + marker_shift
					end
					known_fragment = fragment
					if #leaf_markers > 0 then add_markers(fragment, leaf_markers, first_baseline) end
				end
				return fragment
			end }
			offset = 0
		end

		local function add_box(box, x, containing_width, containing_height, parent_style)
			--: is(box, Box); is(x, Number); is(containing_width, Number); is(containing_height, Optional(Number)); is(parent_style, Style)
			--: returns()
			if pause then pause() end
			local style, box_content = box.style, box.content
			if not box.has_own_style then
				if box_content.discriminator == "inline" then
					local first_text_block_index, last_text_block_index = get_text_block_range(box)
					add_leaf(x, containing_width, first_text_block_index, last_text_block_index, nil, function()
						local fragment = layout_contents(box, containing_width)
						fragment.x = x
						return fragment
					end)
				elseif box_content.discriminator == "block" then for _, child_box in ipairs(box_content.boxes) do add_box(child_box, x, containing_width, containing_height, parent_style) end else end
				return
			end
			local edges = box_fragments.get_border_and_padding(style, containing_width)
			local horizontal_edges, vertical_edges = edges.left + edges.right, edges.top + edges.bottom
			local margin_left, margin_right = style.margin_left and box_fragments.resolve_length(style.margin_left, containing_width), style.margin_right and box_fragments.resolve_length(style.margin_right, containing_width)
			local available_width = containing_width - (margin_left or 0) - (margin_right or 0)
			-- The width.
			local border_box_width, replaced_height = available_width, 0
			local fills_available_width = margin_left ~= nil and margin_right ~= nil and not parent_style.aligns_descendant_blocks and not parent_style.is_rtl
			if box_content.discriminator == "table" then
				-- Calculating the width needs the content of all cells, so skip that if the position doesn't depend on it.
				if not fills_available_width then border_box_width = get_table_layout().get_used_width(box, available_width) end
			elseif box_content.discriminator == "replaced" then border_box_width, replaced_height = get_replaced_size(box, box_content, containing_width)
			else
				border_box_width = style.width and resolve_border_box_size(style, style.width, containing_width, horizontal_edges) or max(horizontal_edges, available_width)
				local max_width = style.max_width
				if max_width then border_box_width = min(border_box_width, resolve_border_box_size(style, max_width, containing_width, horizontal_edges)) end
				border_box_width = max(border_box_width, resolve_border_box_size(style, style.min_width, containing_width, horizontal_edges))
			end
			-- The horizontal position.
			local free_width = containing_width - border_box_width - (margin_left or 0) - (margin_right or 0)
			local border_box_x = x + (margin_left or 0)
			if not margin_left and not margin_right then border_box_x = x + max(0, free_width / 2)
			elseif not margin_left then border_box_x = x + max(0, free_width)
			elseif margin_right and free_width ~= 0 then
				if parent_style.aligns_descendant_blocks then
					if parent_style.text_align == "center" then border_box_x = border_box_x + max(0, free_width / 2) elseif parent_style.text_align == "right" then border_box_x = border_box_x + max(0, free_width) end
				elseif parent_style.is_rtl then border_box_x = border_box_x + free_width end
			elseif not margin_right and parent_style.is_rtl and free_width < 0 then border_box_x = border_box_x + free_width end
			-- A block-level formula is centered (MathML Core, 2.1.2).
			local is_formula = false
			if box_content.discriminator == "replaced" then is_formula = box_content.replaced_kind == "formula" else end
			if is_formula and fills_available_width then border_box_x = border_box_x + max(0, free_width / 2) end

			add_margin(margin, box_fragments.resolve_length(style.margin_top, containing_width), style.has_quirky_margin_top)
			local marker = box.marker
			if marker then
				local pending_marker = { marker = marker, edge_x = style.is_rtl and border_box_x + border_box_width or border_box_x, is_rtl = style.is_rtl, container_depth = #open_containers + 1 }
				--: is(pending_marker, PendingMarker)
				markers[#markers + 1] = pending_marker
			end

			local height = style.height
			if height and height.percentage ~= 0 and not containing_height then height = nil end
			local is_leaf = box_content.discriminator == "table" or box_content.discriminator == "replaced" or height ~= nil or style.min_height.px > 0 or style.min_height.percentage > 0 and containing_height ~= nil or style.max_height ~= nil or style.opacity < 1 or contains_margins(style)
			if is_leaf then
				local first_text_block_index, last_text_block_index = get_text_block_range(box)
				if box_content.discriminator == "table" then
					add_leaf(border_box_x, border_box_width, first_text_block_index, last_text_block_index, box.element, function()
						local fragment = get_table_layout().layout(box, available_width)
						fragment.x, fragment.opacity = border_box_x, style.opacity
						return fragment
					end)
				elseif box_content.discriminator == "replaced" then
					add_leaf(border_box_x, border_box_width, first_text_block_index, last_text_block_index, box.element, function()
						local fragment = create_replaced_fragment(box, box_content, border_box_width, replaced_height, containing_width)
						fragment.x = border_box_x
						return fragment
					end)
				else
					local specified_height = height and resolve_border_box_size(style, height, containing_height or 0, vertical_edges) or nil
					local min_height, max_height = resolve_border_box_size(style, style.min_height, containing_height or 0, vertical_edges), style.max_height and (style.max_height.percentage == 0 or containing_height) and resolve_border_box_size(style, style.max_height, containing_height or 0, vertical_edges) or huge
					if not (style.min_height.px > 0 or style.min_height.percentage > 0 and containing_height) then min_height = 0 end
					local has_contained_margins = contains_margins(style)
					local own_markers = {}
					--: is(own_markers, List(PendingMarker))
					if marker then
						-- The marker that was added above.
						table.remove(markers)
						local own_marker = { marker = marker, edge_x = (style.is_rtl and border_box_width or 0) - edges.left, is_rtl = style.is_rtl, container_depth = 0 }
						--: is(own_marker, PendingMarker)
						own_markers[1] = own_marker
					end
					local inner_flow = create_flow({ create_content_box(box) }, border_box_width - horizontal_edges, specified_height and max(0, max(min_height, min(specified_height, max_height)) - vertical_edges) or nil, style, own_markers, get_quirky_margin_container(box))
					if #inner_flow.leaves == 0 and not marker and not has_contained_margins and vertical_edges == 0 and min_height == 0 and (specified_height or 0) == 0 then
						-- The top and bottom margin of an empty box collapse.
						for _, inner_margin in ipairs({ inner_flow.top_margin, inner_flow.bottom_margin }) do
							collapse_margins(margin, inner_margin)
						end
						add_margin(margin, box_fragments.resolve_length(style.margin_bottom, containing_width), style.has_quirky_margin_bottom)
						return
					end
					local collapses_top, collapses_bottom = not has_contained_margins and edges.top == 0, not has_contained_margins and edges.bottom == 0
					if collapses_top then
						collapse_margins(margin, inner_flow.top_margin)
					end
					add_leaf(border_box_x, border_box_width, first_text_block_index, last_text_block_index, box.element, function()
						local content_fragment = layout_leaves(inner_flow, border_box_width - horizontal_edges, not collapses_top, not collapses_bottom)
						local border_box_height = max(min_height, min(specified_height or content_fragment.height + vertical_edges, max_height))
						local fragment = box_fragments.create(border_box_x, 0, border_box_width, border_box_height)
						fragment.style, fragment.element, fragment.opacity, fragment.is_visible = style, box.element, style.opacity, style.is_visible
						fragment.clips_overflow = style.overflow_x ~= "visible" or style.overflow_y ~= "visible"
						content_fragment.x, content_fragment.y = edges.left, edges.top
						fragment.children[1] = content_fragment
						if #inner_flow.pending_markers > 0 then
							-- The list item has no line box.
							local line_height, ascent = get_marker_line(style)
							if not specified_height then fragment.height = max(fragment.height, min(line_height + vertical_edges, max_height)) end
							add_markers(content_fragment, inner_flow.pending_markers, ascent)
						end
						fragment.first_baseline, fragment.last_baseline = content_fragment.first_baseline and content_fragment.first_baseline + edges.top, content_fragment.last_baseline and content_fragment.last_baseline + edges.top
						-- The last baseline of a scroll container is its bottom margin edge (CSS Align 3, 9.1).
						if style.overflow_x ~= "visible" and style.overflow_x ~= "clip" then fragment.last_baseline = border_box_height + box_fragments.resolve_length(style.margin_bottom, containing_width) end
						return fragment
					end)
					if collapses_bottom and not specified_height then
						collapse_margins(margin, inner_flow.bottom_margin)
					end
				end
				add_margin(margin, box_fragments.resolve_length(style.margin_bottom, containing_width), style.has_quirky_margin_bottom)
				return
			end

			local container = { style = style, element = box.element, has_own_style = true, x = border_box_x, width = border_box_width, space_before_first_leaf = 0, space_after_last_leaf = 0, first_leaf_index = 0, last_leaf_index = 0 }
			--: is(container, Container)
			local new_container = { container = container, y = nil, has_leaf = false }
			--: is(new_container, Open)
			local container_index = #open_containers + 1
			open_containers[container_index] = new_container
			local open_container = open_containers[container_index]
			-- The root box contains the margins of its children, but isn't a leaf.
			local is_root = box == page_boxes.root
			if edges.top > 0 or is_root then
				finish_margin()
				offset = offset + edges.top
			end
			if not margin.ignores_quirky_margins and get_quirky_margin_container(box) ~= "" then margin.ignores_quirky_margins, margin.largest_quirky = true, 0 end
			local inner_x, inner_w = border_box_x + edges.left, border_box_width - horizontal_edges
			if box_content.discriminator == "inline" then
				local first_text_block_index, last_text_block_index = get_text_block_range(box)
				add_leaf(inner_x, inner_w, first_text_block_index, last_text_block_index, nil, function()
					local fragment = layout_contents(box, inner_w)
					fragment.x = inner_x
					return fragment
				end)
			elseif box_content.discriminator == "block" then for _, child_box in ipairs(box_content.boxes) do add_box(child_box, inner_x, inner_w, nil, style) end else end
			if marker and not open_container.has_leaf then
				-- An empty list item has the height of its marker's line box.
				local line_height, ascent = get_marker_line(style)
				add_leaf(inner_x, inner_w, huge, 0, nil, function()
					local fragment = box_fragments.create(inner_x, 0, inner_w, line_height)
					fragment.first_baseline = ascent
					return fragment
				end)
			end
			if marker then
				-- No leaf in the list item has a line box: the item is at least as high as the marker's.
				for i, pending_marker in ipairs(markers) do
					if pending_marker.marker == marker then
						table.remove(markers, i)
						local line_height, ascent = get_marker_line(style)
						local content_height = container.space_before_first_leaf
						for leaf_index = container.first_leaf_index, #leaves do
							local leaf = leaves[leaf_index]
							if leaf then content_height = content_height + (leaf_index > container.first_leaf_index and leaf.space_above or 0) + leaf.layout().height end
						end
						offset = offset + max(0, line_height + edges.top - content_height)
						local leaf = leaves[container.first_leaf_index]
						if leaf then add_markers(leaf.layout(), { pending_marker }, ascent + edges.top - container.space_before_first_leaf) end
						break
					end
				end
			end
			if edges.bottom > 0 or is_root or edges.top > 0 and not open_container.has_leaf then
				if not open_container.has_leaf then add_leaf(inner_x, inner_w, huge, 0, nil, function() return box_fragments.create(inner_x, 0, inner_w, 0) end) else finish_margin() end
				offset = offset + edges.bottom
			end
			open_container.container.space_after_last_leaf = offset
			if open_container.has_leaf then flow.containers[#flow.containers + 1] = container end
			for i = #open_containers, 1, -1 do
				if open_containers[i] == open_container then
					table.remove(open_containers, i)
					break
				end
			end
			add_margin(margin, box_fragments.resolve_length(style.margin_bottom, containing_width), style.has_quirky_margin_bottom)
		end

		for _, box in ipairs(child_boxes) do add_box(box, 0, width, containing_block_height, containing_style) end
		flow.space_below, flow.bottom_margin, flow.pending_markers = offset, margin, markers
		if quirky_margin_container == "cell" then flow.bottom_margin.ignores_quirky_margins = true end
		if not has_top_edge then flow.top_margin, flow.bottom_margin = margin, create_margin(false) end
		return flow
	end

	-- Lays out all leaves of a flow and returns them in one fragment.
	function layout_leaves(flow, width, includes_top_margin, includes_bottom_margin)
		--: is(flow, Flow); is(width, Number); is(includes_top_margin, Boolean); is(includes_bottom_margin, Boolean)
		--: returns(BoxFragment)
		local fragment = box_fragments.create(0, 0, width, 0)
		local y = includes_top_margin and get_margin_size(flow.top_margin) or 0
		local content_width = 0
		local container_fragments = {}
		--: is(container_fragments, Map(Container, BoxFragment))
		for leaf_index, leaf in ipairs(flow.leaves) do
			y = y + leaf.space_above
			-- This comes first, as it can change space_before_first_leaf of the containers.
			local leaf_fragment = leaf.layout()
			for _, container in ipairs(leaf.containers) do
				if container.first_leaf_index == leaf_index then
					local container_fragment = box_fragments.create(container.x, y - container.space_before_first_leaf, container.width, 0)
					container_fragment.style, container_fragment.element, container_fragment.is_visible = container.style, container.element, container.style.is_visible
					container_fragments[container] = container_fragment
					fragment.children[#fragment.children + 1] = container_fragment
				end
			end
			local own = leaf_fragment
			own.y = y
			fragment.children[#fragment.children + 1] = own
			if own.first_baseline and not fragment.first_baseline then fragment.first_baseline = y + own.first_baseline end
			if own.last_baseline then fragment.last_baseline = y + own.last_baseline end
			content_width = max(content_width, own.x + own.content_width)
			y = y + own.height
			for _, container in ipairs(leaf.containers) do
				local container_fragment = container.last_leaf_index == leaf_index and container_fragments[container]
				if container_fragment then container_fragment.height = y + container.space_after_last_leaf - container_fragment.y end
			end
		end
		y = y + flow.space_below
		if includes_bottom_margin and #flow.leaves > 0 then y = y + get_margin_size(flow.bottom_margin) end
		fragment.height, fragment.content_height, fragment.content_width = max(0, y), max(0, y), content_width
		return fragment
	end

	-- Lays out the content of a box in a width. The result includes the margins of its children.
	function layout_contents(box, width)
		--: is(box, Box); is(width, Number)
		--: returns(BoxFragment)
		local box_content = box.content
		if box_content.discriminator == "inline" then
			local inline_layout = get_formatting_context(box, box_content).layout(width)
			local fragment = box_fragments.create(0, 0, width, inline_layout.height)
			local inline_fragments = { discriminator = "inline", inline_layout = inline_layout, text_block_index = box_content.text_block_index, fragments_by_atomic_inline = {} }
			--: is(inline_fragments, box_fragments.InlineFragments)
			for _, line_box in ipairs(inline_layout.lines) do
				for _, atomic_fragment in ipairs(line_box.atomic_fragments) do
					local placed_fragment = fragments_by_atomic_inline[atomic_fragment.atomic_inline]
					if placed_fragment then inline_fragments.fragments_by_atomic_inline[atomic_fragment] = placed_fragment end
				end
			end
			fragment.content, fragment.content_width, fragment.first_baseline, fragment.last_baseline = inline_fragments, inline_layout.content_width, inline_layout.first_baseline, inline_layout.last_baseline
			return fragment
		end
		local child_boxes = box_content.discriminator == "block" and box_content.boxes or { box }
		--: is(child_boxes, List(Box))
		return layout_leaves(create_flow(child_boxes, width, nil, box.style, {}, get_quirky_margin_container(box)), width, true, true)
	end

	-- Returns the fragment of a replaced element or of its text alternative. width, height: of the border box.
	function create_replaced_fragment(box, box_content, width, height, available_width)
		--: is(box, Box); is(box_content, box_tree.ReplacedElement); is(width, Number); is(height, Number); is(available_width, Number)
		--: returns(BoxFragment)
		local style = box.style
		local fragment = box_fragments.create(0, 0, width, height)
		local edges = box_fragments.get_border_and_padding(style, available_width)
		fragment.style, fragment.element, fragment.opacity, fragment.is_visible = style, box.element, style.opacity, style.is_visible
		fragment.content_x, fragment.content_y, fragment.content_width, fragment.content_height = edges.left, edges.top, width - edges.left - edges.right, height - edges.top - edges.bottom
		local marker = box.marker
		if marker then
			local font = options.fonts.find_font(style.font_families, style.font_weight, style.is_italic)
			local marker_symbol = { discriminator = "marker_symbol", symbol = marker.symbol }
			--: is(marker_symbol, box_fragments.MarkerSymbol)
			fragment.content, fragment.first_baseline, fragment.last_baseline = marker_symbol, font.get_metrics(properties.get_used_font_size(style)).ascent, font.get_metrics(properties.get_used_font_size(style)).ascent
			fragment.content_x, fragment.content_y = -1, fragment.first_baseline or 0
			return fragment
		end
		if box_content.replaced_kind == "image" and not options.get_natural_size(box_content.element) then
			local label = layout_contents(create_label_box(box, box_content), max(0, fragment.content_width))
			label.x, label.y, fragment.clips_overflow = edges.left, edges.top, true
			fragment.children[1] = label
			if label.first_baseline then fragment.first_baseline, fragment.last_baseline = label.first_baseline + edges.top, (label.last_baseline or label.first_baseline) + edges.top end
			return fragment
		end
		local replaced_content = { discriminator = "replaced", replaced_kind = box_content.replaced_kind, element = box_content.element, label = box_content.label }
		--: is(replaced_content, box_fragments.ReplacedContent)
		fragment.content = replaced_content
		if box_content.replaced_kind == "formula" then
			local layout = options.get_formula_layout(box_content.element, style)
			fragment.first_baseline, fragment.last_baseline = edges.top + layout.ascent, edges.top + layout.ascent
		end
		return fragment
	end

	function create_atomic_inline(box)
		--: is(box, Box)
		--: returns(inline_formatting.AtomicInline)
		local style, content = box.style, box.content
		local self = nil
		--: is(self, Optional(inline_formatting.AtomicInline))
		local function lay(available_width)
			--: is(available_width, Number)
			--: returns(inline_formatting.AtomicInlineSize)
			local margin_left, margin_right, margin_top, margin_bottom = box_fragments.resolve_length(style.margin_left, available_width), box_fragments.resolve_length(style.margin_right, available_width), box_fragments.resolve_length(style.margin_top, available_width), box_fragments.resolve_length(style.margin_bottom, available_width)
			if box.marker then margin_left, margin_right, margin_top, margin_bottom = 0, 0, 0, 0 end
			local fragment = nil
			--: is(fragment, Optional(BoxFragment))
			local uses_bottom_as_baseline = false
			if content.discriminator == "replaced" then
				local width, height = get_replaced_size(box, content, available_width)
				fragment = create_replaced_fragment(box, content, width, height, available_width)
				uses_bottom_as_baseline = content.replaced_kind ~= "formula" and not box.marker and #fragment.children == 0
			elseif content.discriminator == "table" then
				fragment = get_table_layout().layout(box, max(0, available_width - margin_left - margin_right))
				fragment.last_baseline = fragment.first_baseline
			else
				local edges = box_fragments.get_border_and_padding(style, available_width)
				local horizontal_edges = edges.left + edges.right
				local min_content_width, max_content_width = measure_contents(box)
				local width = style.width and resolve_border_box_size(style, style.width, available_width, horizontal_edges) or min(max(min_content_width, available_width - margin_left - margin_right - horizontal_edges), max_content_width) + horizontal_edges
				if style.max_width then width = min(width, resolve_border_box_size(style, style.max_width, available_width, horizontal_edges)) end
				width = max(width, resolve_border_box_size(style, style.min_width, available_width, horizontal_edges))
				local empty_fragment = box_fragments.create(0, 0, 0, 0)
				local flow = create_flow({ create_fixed_width_box(box, width) }, width, nil, style, {}, "")
				local first_leaf = flow.leaves[1]
				fragment = first_leaf and first_leaf.layout() or empty_fragment
				uses_bottom_as_baseline = style.overflow_x ~= "visible" and style.overflow_x ~= "clip" or fragment.last_baseline == nil
			end
			local margin_box = box_fragments.create(0, 0, fragment.width + margin_left + margin_right, fragment.height + margin_top + margin_bottom)
			fragment.x, fragment.y = margin_left, margin_top
			margin_box.children[1] = fragment
			local atomic_inline_key = self
			if atomic_inline_key then fragments_by_atomic_inline[atomic_inline_key] = margin_box end
			-- The baseline of a checkbox is its bottom border edge, not its margin edge.
			local is_check = false
			if content.discriminator == "replaced" then is_check = content.replaced_kind == "checkbox" else end
			return { width = margin_box.width, height = margin_box.height, baseline = is_check and margin_box.height - margin_bottom or uses_bottom_as_baseline and margin_box.height or margin_top + (fragment.last_baseline or fragment.height) }
		end
		local atomic_inline = { measure = function() return measure_block(box) end, layout = lay }
		--: is(atomic_inline, inline_formatting.AtomicInline)
		self = atomic_inline
		return atomic_inline
	end

	return {
		layout_flow = function(width, height, pause)
			--: is(width, Number); is(height, Number); is(pause, Optional(Function({}, {})))
			return create_flow({ page_boxes.root }, width, height, page_boxes.root.style, {}, "", pause)
		end,
		layout_page = function(flow, width)
			--: is(flow, Flow); is(width, Number)
			return layout_leaves(flow, width, true, true)
		end,
		get_formatting_context = function(text_block_index)
			--: is(text_block_index, Number)
			local text_block = page_boxes.text_blocks[text_block_index]
			if not text_block then error("there is no text " .. text_block_index, 0) end
			return get_formatting_context(text_block.box, text_block.content)
		end,
	}
end

return M
