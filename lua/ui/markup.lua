-- Creates HTML elements from a page description (ui.page_description), as data. ui.page writes them to a file. In browsers, the same code
-- creates the elements, so that only the code that updates the DOM and handles events is written by hand. This file is therefore also
-- compiled to JavaScript, and can only use what lua/annotated_lua/page.lua supports.
--
-- The id of an HTML element is the path of its page element, as in windows: the keys of its ancestors and its own key, separated by "/",
-- and for table cells also the name of the cell. So ids are unique if siblings have different keys, and they stay the same when other
-- elements are added or removed. The prefixes "main:", "side:" and "dialog:" stand for these parts of the page, and "menu:" for the menu of
-- the element whose path follows. The parts of a menu come after "//". Encoded keys never contain ":" and are never empty.
--
-- Links, button menus, dialogs, collapsible sections, fields and checkboxes work without scripts. Context menus are part of the HTML but
-- need a script to open. Screen readers need a script to know that a checkbox is partly checked.
local documents = require("documents.document")
local object_fit_css = require("ui.object_fit_css")
local style_sheets = require("ui.style_sheets")
local zoomable_plane = require("ui.zoomable_plane")
local page_description = require("ui.page_description")
local syntax_highlighter = require("writing.syntax_highlighter")
local toolbar = require("ui.toolbar")

local M = {}

-- The URL for the browser, and the original size in CSS pixels.
--: local Picture = object_fit_css.PictureResource

-- The name and the value. The value is "" for attributes without one.
--: Attribute = { String, String }
--: ElementOrigin = OneOf(
--:   { discriminator = "thing", page_element = page_description.PageElement, id_prefix = String }, { discriminator = "item", item = page_description.MenuItem },
--:   { discriminator = "row", table = page_description.TableElement, id = String, id_prefix = String },
--:   { discriminator = "one", choice_element = page_description.SingleChoiceElement, key = String }, { discriminator = "dialog", dialog = page_description.DialogElement })
--: Element = {
--:   discriminator = "element", tag = String, attributes = List(Attribute), children = List(HtmlNode),
--:   element_origin = Optional(ElementOrigin),
--: }
--: HtmlText = { discriminator = "words", text = String }
--: HtmlNode = OneOf(Element, HtmlText)

-- Gets the destination, the alternative text and the title of an image.
--: CreateImageNode = Function({ String, String, Optional(String) }, { HtmlNode })
-- formatted_text_id: the id of the element around the text. The ids of the elements inside start with it.
--: FormattedTextMarkupOptions = { formatted_text_id = String, create_image_node = CreateImageNode }
--: is_data_type(FormattedTextMarkupOptions)
--: CreateFormattedTextNodes = Function({ List(documents.DocumentBlock), FormattedTextMarkupOptions }, { List(HtmlNode) })
-- Required if a page contains a FormattedTextElement.
--: FormattedTextPageOptions = { create_formatted_text_nodes = Optional(CreateFormattedTextNodes) }
--: is_data_type(FormattedTextPageOptions)

-- id_prefix: what all ids start with. A page with a prefix is written as an article, for documents with several pages.
-- get_picture_resource: returns the picture with a name. is_picture_tiled: returns whether the picture of a plane is available in tiles,
-- which a script adds to a <picture> element while the user scrolls.
-- get_document_url: returns the address of a frame with a document, on the same server (pages.sandboxed_iframe). is_canvas_document:
-- returns whether a script draws the document (page/drawn.js), so that it needs a canvas. is_script_document: returns whether a script
-- creates the elements of the document, so that it needs a <div>.
-- get_visible_rows: returns the first and the last row to include. The HTML also contains the total number.
-- is_unseen: passed to TableElement.create_row_cells.
--: MarkupOptions = {
--:   id_prefix = Optional(String), get_picture_resource = Optional(object_fit_css.GetPictureResource), is_picture_tiled = Optional(Function({ String }, { Boolean })),
--:   get_document_url = Optional(Function({ String }, { String })), is_canvas_document = Optional(Function({ String }, { Boolean })),
--:   is_script_document = Optional(Function({ String }, { Boolean })), get_visible_rows = Function({ page_description.TableElement }, { Number, Number }),
--:   is_unseen = Optional(Boolean), create_formatted_text_nodes = Optional(CreateFormattedTextNodes),
--: }
--: is_data_type(MarkupOptions)
--: extends(MarkupOptions, FormattedTextPageOptions)

-- Encodes a key as part of an id. The result is unique and contains no spaces, which ids don't support. Most keys stay the same. "\0" is
-- kept because HTML can't contain it anyway.
local function encode_key(key)
	--: is(key, String)
	--: returns(String)
	if key == "" then return "%" end
	if not key:find("[%s%c%%/:+]") then return key end
	return (key:gsub("%%", "%%25"):gsub("/", "%%2F"):gsub(":", "%%3A"):gsub("%+", "%%2B"):gsub(" ", "+")
		:gsub("\t", "%%09"):gsub("\n", "%%0A"):gsub("\v", "%%0B"):gsub("\f", "%%0C"):gsub("\r", "%%0D"))
end
local function format_dialog_id(options, key)
	--: is(options, MarkupOptions)
	--: is(key, String)
	--: returns(String)
	return (options.id_prefix or "") .. "dialog:" .. encode_key(key)
end

local KEYBOARD_EVENT_KEYS = { ctrl = "Control", alt = "Alt", shift = "Shift", super = "Meta", delete = "Delete", enter = "Enter", escape = "Escape",
	space = "Space", up = "ArrowUp", down = "ArrowDown", left = "ArrowLeft", right = "ArrowRight", page_up = "PageUp",
	page_down = "PageDown", home = "Home", ["end"] = "End", backspace = "Backspace", tab = "Tab", media_play = "MediaPlayPause", media_previous = "MediaTrackPrevious", media_next = "MediaTrackNext" }
--: is(KEYBOARD_EVENT_KEYS, Map(String, String))
for lowercase_letter, uppercase_letter in ("aA bB cC dD eE fF gG hH iI jJ kK lL mM nN oO pP qQ rR sS tT uU vV wW xX yY zZ"):gmatch("(%l)(%u)") do KEYBOARD_EVENT_KEYS[lowercase_letter] = uppercase_letter end
for i = 1, 12 do KEYBOARD_EVENT_KEYS[("f%d"):format(i)] = ("F%d"):format(i) end

-- Returns shortcuts in the format of aria-keyshortcuts: names from KeyboardEvent.key, with letters as on the keys.
local function format_aria_shortcuts(keys)
	--: is(keys, Optional(List(String)))
	--: returns(String)
	local shortcuts_text = {}
	--: is(shortcuts_text, List(String))
	for i, key in ipairs(keys or {}) do
		local parts = {}
		--: is(parts, List(String))
		for part in key:gmatch("[^+]+") do parts[#parts + 1] = KEYBOARD_EVENT_KEYS[part] or part end
		shortcuts_text[i] = table.concat(parts, "+")
	end
	return table.concat(shortcuts_text, " ")
end

local function create_text_node(text)
	--: is(text, String)
	--: returns(HtmlNode)
	return { discriminator = "words", text = text }
end


local function create_element(tag, attributes, children, element_origin)
	--: is(tag, String)
	--: is(attributes, List(Attribute))
	--: is(children, List(HtmlNode))
	--: is(element_origin, Optional(ElementOrigin))
	--: returns(HtmlNode)
	return { discriminator = "element", tag = tag, attributes = attributes, children = children, element_origin = element_origin }
end

local AttributeList = {}
AttributeList.__index = AttributeList
local function create_attribute_list()
	--: returns(AttributeList)
	local attributes = {}
	--: is(attributes, List(Attribute))
	return setmetatable({ list = attributes }, AttributeList)
end
-- Does nothing if the value is nil.
function AttributeList:add(name, value)
	--: is(name, String)
	--: is(value, Optional(String))
	--: returns(AttributeList)
	if value then
		local attribute = { name, value }
		--: is(attribute, Attribute)
		self.list[#self.list + 1] = attribute
	end
	return self
end

-- Adds an attribute without a value if is_present is true.
function AttributeList:add_if(name, is_present)
	--: is(name, String)
	--: is(is_present, Optional(Boolean))
	--: returns(AttributeList)
	return self:add(name, is_present and "" or nil)
end

-- Returns the class attribute: the names of the style rule and of the states.
local function format_class_names(style_rule, state_names)
	--: is(style_rule, Optional(style_sheets.StyleRule))
	--: is(state_names, Optional(List(String)))
	--: returns(Optional(String))
	local names = {}
	--: is(names, List(String))
	local name = style_rule and style_rule.name
	if name then names[1] = name end
	for _, state in ipairs(state_names or {}) do names[#names + 1] = state end
	return #names > 0 and table.concat(names, " ") or nil
end

-- ui.formatted_text_markup creates its HTML with these.
M.encode_key, M.create_text_node, M.create_element, M.create_attribute_list = encode_key, create_text_node, create_element, create_attribute_list

-- focused_attributes: the attributes of the last field that requests the focus. id_prefix: the prefix of the ids of the current children.
-- create_nodes: creates the nodes of any page element. It's a field because the functions for the element kinds call it for the elements
-- inside.
--: MarkupWriter = {
--:   style_sheet = style_sheets.StyleSheet, options = MarkupOptions, focused_attributes = Optional(AttributeList), id_prefix = String, is_in_list = Boolean,
--:   create_nodes = Function({ MarkupWriter, page_description.PageElement }, { List(HtmlNode) }),
--: }

local function create_field_element(writer, page_element, id)
	--: is(writer, MarkupWriter)
	--: is(page_element, page_description.FieldElement)
	--: is(id, String)
	--: returns(HtmlNode)
	local attributes, text = create_attribute_list():add("id", id):add("class", format_class_names(page_element.style_rule, page_element.state_names)), page_element.text_field:get_text()
	attributes:add_if("readonly", not page_element.text_field:is_editable())
	if page_element.text_field.is_focus_requested then writer.focused_attributes = attributes end
	if page_element.text_field:is_multiline() then return create_element("textarea", attributes:add("aria-label", page_element.accessible_name):add("data-letters", page_element.font_family).list, { create_text_node(text) }, { discriminator = "thing", page_element = page_element, id_prefix = writer.id_prefix }) end
	local input = create_element("input", attributes:add("type", page_element.text_field.edited_text.password and "password" or page_element.is_search_field and "search" or "text"):add("aria-label", page_element.accessible_name):add("value", text):add("autocomplete", "off").list, {}, { discriminator = "thing", page_element = page_element, id_prefix = writer.id_prefix })
	return page_element.is_search_field and create_element("search", {}, { input }) or input
end

-- element_origin: nil if the picture is a part of another element.
local function create_picture_element(writer, picture_name, attribute_list, alternative_text, element_origin)
	--: is(writer, MarkupWriter)
	--: is(picture_name, String)
	--: is(attribute_list, AttributeList)
	--: is(alternative_text, String)
	--: is(element_origin, Optional(ElementOrigin))
	--: returns(HtmlNode)
	local pictures = writer.options.get_picture_resource
	local picture = pictures and pictures(picture_name) or error("nobody handed over the picture " .. picture_name, 0)
	return create_element("img", attribute_list:add("src", picture.url):add("alt", alternative_text):add("width", ("%d"):format(picture.width)):add("height", ("%d"):format(picture.height)).list, {}, element_origin)
end

-- Returns the content of a button or link. The text only gets an element of its own if there is something beside it.
local function create_button_content(writer, text, picture_name, has_symbol)
	--: is(writer, MarkupWriter)
	--: is(text, String)
	--: is(picture_name, Optional(String))
	--: is(has_symbol, Boolean)
	--: returns(List(HtmlNode))
	if not picture_name and not has_symbol then return { create_text_node(text) } end
	if picture_name and text == "" and not has_symbol then return { create_picture_element(writer, picture_name, create_attribute_list(), "", nil) } end
	local span = create_element("span", {}, { create_text_node(text) })
	return picture_name and { create_picture_element(writer, picture_name, create_attribute_list(), "", nil), span } or { span }
end

-- outermost_menu_id: without a script, choosing an item closes this menu with all submenus, unless the item is disabled.
local function create_menu_element(writer, menu_items, accessible_name, menu_id, outermost_menu_id)
	--: is(writer, MarkupWriter)
	--: is(menu_items, List(page_description.MenuItem))
	--: is(accessible_name, String)
	--: is(menu_id, String)
	--: is(outermost_menu_id, String)
	--: returns(HtmlNode)
	local html_nodes, is_first = {}, true
	--: is(html_nodes, List(HtmlNode))
	for _, item in ipairs(menu_items) do
		if item.has_separator_above then html_nodes[#html_nodes + 1] = create_element("li", { { "role", "separator" } }, {}) end
		local attributes, submenu_items, opens, inner = create_attribute_list():add("class", format_class_names(nil, item.state_names)):add("role", item.checked_state and "menuitemcheckbox" or "menuitem"):add("type", "button"), item.list_submenu_items, item.opened_dialog_key, menu_id .. "//" .. encode_key(item.key)
		if item.checked_state then attributes:add("aria-checked", item.checked_state) end
		if item.is_disabled then attributes:add("aria-disabled", "true")
		elseif submenu_items then attributes:add("aria-haspopup", "menu"):add("popovertarget", inner)
		elseif opens then attributes:add("command", "show-modal"):add("commandfor", format_dialog_id(writer.options, opens))
		else attributes:add("popovertarget", outermost_menu_id):add("popovertargetaction", "hide") end
		-- The first item gets the focus when the menu opens, as in a window.
		attributes:add_if("autofocus", is_first)
		is_first = false
		local children = { create_element("button", attributes.list, create_button_content(writer, item.text, nil, (submenu_items or item.checked_state) ~= nil), { discriminator = "item", item = item }) }
		--: is(children, List(HtmlNode))
		if submenu_items and not item.is_disabled then children[2] = create_menu_element(writer, submenu_items(), item.text, inner, outermost_menu_id) end
		html_nodes[#html_nodes + 1] = create_element("li", { { "role", "none" } }, children)
	end
	return create_element("menu", { { "id", menu_id }, { "role", "menu" }, { "aria-label", accessible_name }, { "popover", "" } }, html_nodes)
end

-- Returns the nodes of an element with those of its menu.
local function create_nodes_with_menu(writer, html_node, list_menu_items, accessible_name, id)
	--: is(writer, MarkupWriter)
	--: is(html_node, HtmlNode)
	--: is(list_menu_items, Optional(Function({}, { List(page_description.MenuItem) })))
	--: is(accessible_name, String)
	--: is(id, String)
	--: returns(List(HtmlNode))
	if not list_menu_items then return { html_node } end
	return { html_node, create_menu_element(writer, list_menu_items(), accessible_name, "menu:" .. id, "menu:" .. id) }
end


-- The most recent waveforms. The shape of the same one is needed whenever its slider moves.
--: CachedWaveShape = {
--:   waveform = toolbar.Waveform,
--:   shape = String,
--: }
local cached_wave_shapes = {} --: is(cached_wave_shapes, List(CachedWaveShape))
-- Returns the shape of a waveform as a CSS polygon() relative to the size of the slider. Silence and the part that isn't known yet are a
-- thin line.
local function get_wave_shape(waveform)
	--: is(waveform, toolbar.Waveform)
	--: returns(String)
	for _, outline in ipairs(cached_wave_shapes) do
		if outline.waveform == waveform then return outline.shape end
	end
	local samples, top_points, bottom_points = waveform.samples or {}, {}, {} --: is(top_points, List(String)); is(bottom_points, List(String))
	local count = math.floor(#samples / 2)
	local function percent(fraction)
		--: is(fraction, Number)
		--: returns(String)
		return math.floor(fraction * 1000 + 0.5) / 10 .. "%"
	end
	for i = 1, count do
		local x = (i - 0.5) / count * waveform.known_fraction
		if x > 1 then break end
		local lowest_sample, highest_sample = samples[2 * i - 1] or 0, samples[2 * i] or 0
		top_points[#top_points + 1] = percent(x) .. " " .. percent(math.min(0.48, 0.5 - highest_sample / 254))
		bottom_points[#bottom_points + 1] = percent(x) .. " " .. percent(math.max(0.52, 0.5 - lowest_sample / 254))
	end
	local points = { "0% 48%" } --: is(points, List(String))
	for _, point in ipairs(top_points) do points[#points + 1] = point end
	if waveform.known_fraction < 1 then points[#points + 1] = percent(waveform.known_fraction) .. " 48%" end
	points[#points + 1] = "100% 48%"
	points[#points + 1] = "100% 52%"
	if waveform.known_fraction < 1 then points[#points + 1] = percent(waveform.known_fraction) .. " 52%" end
	for i = #bottom_points, 1, -1 do points[#points + 1] = bottom_points[i] or "" end
	points[#points + 1] = "0% 52%"
	local shape = "polygon(" .. table.concat(points, ", ") .. ")"
	if #cached_wave_shapes >= 4 then table.remove(cached_wave_shapes, 1) end
	cached_wave_shapes[#cached_wave_shapes + 1] = { waveform = waveform, shape = shape }
	return shape
end

-- Returns the `style` attribute of a plane for BASE_CSS (ui.style_sheet_css): its size, and the width at which it's displayed.
function M.format_plane_style(plane_element, get_picture_resource)
	--: is(plane_element, page_description.PlaneElement); is(get_picture_resource, Optional(object_fit_css.GetPictureResource))
	--: returns(String)
	local plane, width_declaration = plane_element.plane_view, ""
	local fitted_area = plane.fitted_area
	if fitted_area and plane.fit_mode then
		local width_for_view_width, width_for_view_height = ("100cqw * %d / %d"):format(plane_element.content_width, math.max(1, math.floor(fitted_area.width))), ("100cqh * %d / %d"):format(plane_element.content_width, math.max(1, math.floor(fitted_area.height)))
		if plane.fit_mode == "wide" then width_declaration = "; --wide: calc(" .. width_for_view_width .. ")"
		elseif plane.fit_mode == "original" then width_declaration = ("; --wide: %dpx"):format(plane_element.content_width)
		else width_declaration = "; --wide: " .. (plane.fit_mode == "cover" and "max(" or "min(") .. (plane.fit_mode == "whole" and ("%dpx, "):format(plane_element.content_width) or "") .. width_for_view_width .. ", " .. width_for_view_height .. ")" end
	elseif plane.fit_mode == "wide" then width_declaration = "; --wide: 100%"
	elseif plane.fit_mode == "all" then width_declaration = ("; --wide: min(100cqw, 100cqh * %d / %d)"):format(plane_element.content_width, plane_element.content_height)
	elseif plane.fit_mode == "cover" then width_declaration = ("; scrollbar-width: none; --wide: max(100cqw, 100cqh * %d / %d)"):format(plane_element.content_width, plane_element.content_height)
	elseif plane.fit_mode == "original" then width_declaration = ("; --wide: %dpx"):format(plane_element.content_width)
	elseif not plane.fit_mode then width_declaration = ("; --wide: calc(%dpx * %d / 1000000)"):format(plane_element.content_width, math.floor(plane.scale * 1000000 + 0.5)) end
	-- While the user selects an area, touches draw instead of scrolling.
	return ("--w: %d; --h: %d"):format(plane_element.content_width, plane_element.content_height) .. width_declaration .. (plane:is_selecting_area() and "; touch-action: none" or "") .. (plane_element.background_images and get_picture_resource and "; " .. object_fit_css.format_background_declarations(plane_element.background_images, get_picture_resource) or "")
end

-- Returns the `style` attribute that positions a box on a plane.
local function format_plane_position(plane_element, box)
	--: is(plane_element, page_description.PlaneElement)
	--: is(box, zoomable_plane.PlaneArea)
	--: returns(String)
	return ("margin-left: calc(100%% * %d / %d); margin-top: calc(100%% * %d / %d); width: calc(100%% * %d / %d); height: calc(100%% * %d / %d)")
		-- Percentages in margins always refer to the width.
		:format(box.x, plane_element.content_width, box.y, plane_element.content_width, box.width, plane_element.content_width, box.height, plane_element.content_height)
end

local function create_mark_element(plane_element, mark, id_prefix)
	--: is(plane_element, page_description.PlaneElement)
	--: is(mark, zoomable_plane.PlaneMark)
	--: is(id_prefix, String)
	--: returns(HtmlNode)
	local states, list_box = {}, plane_element.list_box
	--: is(states, List(String))
	for i, state in ipairs(mark.state_names or {}) do states[i] = state end
	-- ARIA has no equivalent, because the marks are hidden from screen readers.
	if list_box and list_box.list_options.list_selection:is_key_selected(mark.key) then states[#states + 1] = "is-chosen" end
	return create_element("span", create_attribute_list():add("id", id_prefix .. encode_key(mark.key)):add("class", format_class_names(mark.style_rule, states)):add("style", format_plane_position(plane_element, { x = mark.x, y = mark.y, width = mark.width, height = mark.height })).list, mark.text and mark.text ~= "" and { create_text_node(mark.text) } or {})
end

local function create_plane_element(writer, plane_element, attribute_list, element_origin, id)
	--: is(writer, MarkupWriter)
	--: is(plane_element, page_description.PlaneElement)
	--: is(attribute_list, AttributeList)
	--: is(element_origin, ElementOrigin)
	--: is(id, String)
	--: returns(HtmlNode)
	local name, child_nodes = plane_element.picture_name, {}
	--: is(child_nodes, List(HtmlNode))
	if plane_element.plane_view.is_focus_requested then writer.focused_attributes = attribute_list end
	local area = plane_element.plane_view:get_visible_selected_area()
	local is_stepped = writer.options.is_picture_tiled
	if name and is_stepped and is_stepped(name) then child_nodes[1] = create_element("picture", {}, {}) elseif name then child_nodes[1] = create_picture_element(writer, name, create_attribute_list(), "", nil) end
	-- browser_client.planes draws the overlay in this element.
	if plane_element.overlay then child_nodes[#child_nodes + 1] = create_element("svg", { { "aria-hidden", "true" } }, {}) end
	for _, mark in ipairs(plane_element.marks or {}) do child_nodes[#child_nodes + 1] = create_mark_element(plane_element, mark, id .. "/") end
	if area then child_nodes[#child_nodes + 1] = create_element("b", create_attribute_list():add("style", format_plane_position(plane_element, area)).list, {}) end
	return create_element("figure", attribute_list:add("role", "group"):add("aria-label", plane_element.accessible_name):add("tabindex", "0"):add("style", M.format_plane_style(plane_element, writer.options.get_picture_resource)).list, { create_element("span", {}, child_nodes) }, element_origin)
end

local function create_row_element(writer, table_element, row_key, row_index)
	--: is(writer, MarkupWriter)
	--: is(table_element, page_description.TableElement)
	--: is(row_key, String)
	--: is(row_index, Number)
	--: returns(HtmlNode)
	local cells, list_box, get_row_state_names, outer_id_prefix = {}, table_element.list_box, table_element.get_row_state_names, writer.id_prefix
	--: is(cells, List(HtmlNode))
	local row_id = outer_id_prefix .. encode_key(table_element.key) .. "/" .. encode_key(row_key)
	-- Tab moves to the active row, and not to each link in all rows.
	writer.is_in_list = list_box ~= nil
	for i, cell in ipairs(table_element.create_row_cells(row_key, writer.options.is_unseen or false)) do
		local page_element = cell.page_element
		writer.id_prefix = row_id .. "/" .. encode_key(cell.style_rule.name or "") .. "/"
		cells[i] = create_element("td", create_attribute_list():add("class", format_class_names(cell.style_rule, cell.state_names)).list, page_element and writer.create_nodes(writer, page_element) or { create_text_node(cell.text or "") })
	end
	writer.id_prefix, writer.is_in_list = outer_id_prefix, false
	local attributes = create_attribute_list():add("id", row_id):add("class", format_class_names(table_element.row_style_rule, get_row_state_names and get_row_state_names(row_key))):add("aria-rowindex", ("%d"):format(row_index + 1)):add("draggable", table_element.is_row_draggable and "true" or nil)
	if list_box then
		local level = list_box.list_options.get_tree_position
		if level then
			local tree_position, is_open = level(row_key)
			if tree_position then attributes:add("aria-level", ("%d"):format(tree_position.depth)):add("aria-posinset", ("%d"):format(tree_position.sibling_index)):add("aria-setsize", ("%d"):format(tree_position.sibling_count)) end
			if is_open ~= nil then attributes:add("aria-expanded", is_open and "true" or "false") end
		end
		attributes:add("aria-selected", list_box.list_options.list_selection:is_key_selected(row_key) and "true" or "false"):add("tabindex", list_box.list_options.list_selection.active_key == row_key and "0" or "-1")
	end
	return create_element("tr", attributes.list, cells, { discriminator = "row", table = table_element, id = row_key, id_prefix = outer_id_prefix })
end

local function create_table_nodes(writer, table_element)
	--: is(writer, MarkupWriter)
	--: is(table_element, page_description.TableElement)
	--: returns(List(HtmlNode))
	local header_cells, rows, row_count, list_box = {}, {}, table_element.item_source.count_items(), table_element.list_box
	--: is(header_cells, List(HtmlNode))
	--: is(rows, List(HtmlNode))
	for i, column in ipairs(table_element.columns) do header_cells[i] = create_element("th", { { "scope", "col" } }, { create_text_node(column.name) }) end
	local table_id, has_active_row, first_visible_row, last_visible_row = writer.id_prefix .. encode_key(table_element.key), false, writer.options.get_visible_rows(table_element)
	for i = first_visible_row, math.min(row_count, last_visible_row) do
		local id = table_element.item_source.find_key_at(i)
		if id then
			rows[#rows + 1] = create_row_element(writer, table_element, id, i)
			has_active_row = has_active_row or list_box ~= nil and list_box.list_options.list_selection.active_key == id
		end
	end
	local attributes = create_attribute_list():add("id", table_id):add("class", format_class_names(table_element.style_rule, table_element.state_names)):add("role", list_box and (list_box.list_options.get_tree_position and "treegrid" or "grid") or nil):add("aria-label", table_element.accessible_name)
		:add("aria-multiselectable", list_box and "true" or nil):add("aria-rowcount", ("%d"):format(row_count + 1))
	local keys = format_aria_shortcuts(table_element.shortcuts)
	-- Tab moves to the active row, or to the whole table if the page doesn't contain that row.
	attributes:add("aria-keyshortcuts", keys ~= "" and keys or nil):add("tabindex", list_box and (has_active_row and "-1" or "0") or nil)
	return create_nodes_with_menu(writer, create_element("table", attributes.list, { create_element("thead", {}, { create_element("tr", {}, header_cells) }), create_element("tbody", {}, rows) }, { discriminator = "thing", page_element = table_element, id_prefix = writer.id_prefix }),
		table_element.list_menu_items, table_element.accessible_name, table_id)
end

local function create_child_nodes(writer, page_elements, id_prefix)
	--: is(writer, MarkupWriter)
	--: is(page_elements, List(page_description.PageElement))
	--: is(id_prefix, String)
	--: returns(List(HtmlNode))
	local html_nodes, outer = {}, writer.id_prefix
	--: is(html_nodes, List(HtmlNode))
	writer.id_prefix = id_prefix
	for _, child in ipairs(page_elements) do
		for _, child_node in ipairs(writer.create_nodes(writer, child)) do html_nodes[#html_nodes + 1] = child_node end
	end
	writer.id_prefix = outer
	return html_nodes
end

-- Returns a checkbox or radio button with its label. accessible_name: nil if it's the same as the text.
local function create_checkbox_element(attribute_list, state_names, text, is_checked, is_disabled, radio_group_name, radio_value, element_origin, accessible_name)
	--: is(attribute_list, AttributeList)
	--: is(state_names, Optional(List(String)))
	--: is(text, String)
	--: is(is_checked, Boolean)
	--: is(is_disabled, Optional(Boolean))
	--: is(radio_group_name, Optional(String))
	--: is(radio_value, Optional(String))
	--: is(element_origin, ElementOrigin); is(accessible_name, Optional(String))
	--: returns(HtmlNode)
	return create_element("label", attribute_list.list, { create_element("input", create_attribute_list():add("aria-label", accessible_name):add("class", format_class_names(nil, state_names)):add("type", radio_group_name and "radio" or "checkbox"):add("name", radio_group_name)
		:add("value", radio_value):add_if("checked", is_checked):add_if("disabled", is_disabled).list, {}, element_origin), create_element("span", {}, { create_text_node(text) }) })
end

local function create_choice_element(writer, choice_element, id)
	--: is(writer, MarkupWriter)
	--: is(choice_element, page_description.SingleChoiceElement)
	--: is(id, String)
	--: returns(HtmlNode)
	local source, children, attributes = choice_element.item_source, {}, create_attribute_list():add("id", id):add("class", format_class_names(choice_element.style_rule, choice_element.state_names))
	--: is(children, List(HtmlNode))
	if page_description.shows_all_options(choice_element, writer.style_sheet) then
		for i = 1, source.count_items() do
			local key = source.find_key_at(i)
			if key then children[#children + 1] = create_checkbox_element(create_attribute_list(), nil, source.get_name(key), key == choice_element.selected_key, choice_element.is_disabled, id, key, { discriminator = "one", choice_element = choice_element, key = key }, nil) end
		end
		return create_element("fieldset", attributes:add("role", "radiogroup"):add("aria-label", choice_element.accessible_name):add_if("disabled", choice_element.is_disabled).list, children, { discriminator = "thing", page_element = choice_element, id_prefix = writer.id_prefix })
	end
	-- Otherwise, the browser would select the first option.
	if not choice_element.selected_key then children[1] = create_element("option", { { "value", "" }, { "hidden", "" }, { "selected", "" } }, {}) end
	for i = 1, source.count_items() do
		local key = source.find_key_at(i)
		if key then
			local value = { "value", key }
			--: is(value, Attribute)
			children[#children + 1] = create_element("option", key == choice_element.selected_key and { value, { "selected", "" } } or { value }, { create_text_node(source.get_name(key)) })
		end
	end
	return create_element("select", attributes:add("aria-label", choice_element.accessible_name):add_if("disabled", choice_element.is_disabled).list, children, { discriminator = "thing", page_element = choice_element, id_prefix = writer.id_prefix })
end


local function create_nodes_from_page_element(writer, page_element)
	--: is(writer, MarkupWriter)
	--: is(page_element, page_description.PageElement)
	--: returns(List(HtmlNode))
	local id = writer.id_prefix .. encode_key(page_element.key)
	local attributes, origin = create_attribute_list():add("id", id):add("class", format_class_names(page_element.style_rule, page_element.state_names)), { discriminator = "thing", page_element = page_element, id_prefix = writer.id_prefix }
	--: is(origin, ElementOrigin)
	if page_element.discriminator == "heading" then return { create_element(("h%d"):format(math.max(1, math.min(6, page_element.page_heading_level or 1))), attributes.list, { create_text_node(page_element.text) }, origin) }
	elseif page_element.discriminator == "text" then
		local progress = page_element.progress
		if progress then
			attributes:add("role", "progressbar"):add("aria-label", page_element.accessible_name):add("aria-valuenow", ("%d"):format(math.floor(progress * 100))):add("aria-valuetext", page_element.text)
		else attributes:add("role", page_element.live_region_politeness) end
		return { create_element(page_element.font_family == "fixed" and "pre" or "p", attributes.list, { create_text_node(page_element.text) }, origin) }
	elseif page_element.discriminator == "picture" then return { create_picture_element(writer, page_element.picture_name, attributes, page_element.alternative_text, origin) }
	elseif page_element.discriminator == "link" then
		if not page_description.is_allowed_link_url(page_element.target_url) then error("a link can't lead to " .. page_element.target_url, 0) end
		return { create_element("a", attributes:add("tabindex", writer.is_in_list and "-1" or nil):add("href", page_element.target_url):add("aria-label", page_element.accessible_name ~= page_element.text and page_element.accessible_name or nil).list, create_button_content(writer, page_element.text, page_element.picture_name, false), origin) }
	elseif page_element.discriminator == "button" then
		local keys, items, opens, closes = format_aria_shortcuts(page_element.shortcuts), page_element.list_menu_items, page_element.opened_dialog_key, page_element.closed_dialog_key
		attributes:add("type", "button"):add("tabindex", writer.is_in_list and "-1" or nil):add_if("disabled", page_element.is_disabled):add("aria-label", page_element.accessible_name ~= page_element.text and page_element.accessible_name or nil):add("title", page_element.text == "" and page_element.accessible_name or nil):add("aria-keyshortcuts", keys ~= "" and keys or nil)
		if items then attributes:add("aria-haspopup", "menu"):add("popovertarget", "menu:" .. id)
		elseif opens then attributes:add("command", "show-modal"):add("commandfor", format_dialog_id(writer.options, opens))
		elseif closes then attributes:add("command", "close"):add("commandfor", format_dialog_id(writer.options, closes)) end
		return create_nodes_with_menu(writer, create_element("button", attributes.list, create_button_content(writer, page_element.text, page_element.picture_name, items ~= nil), origin), items, page_element.accessible_name or page_element.text, id)
	elseif page_element.discriminator == "range" then
		-- With a maximum of 100, an arrow key changes the value by 1 in every browser.
		attributes:add("type", "range"):add("tabindex", writer.is_in_list and "-1" or nil):add("min", "0"):add("max", "100"):add("step", "any"):add("value", ("%d"):format(math.floor(page_element.value * 100)))
		-- The CSS clips the track with --wave and colors it up to --at.
		local wave = page_element.waveform
		if wave and wave.samples then attributes:add("data-wave", "1"):add("style", "--at: " .. math.floor(page_element.value * 1000 + 0.5) / 10 .. "%; --wave: " .. get_wave_shape(wave)) end
		return { create_element("input", attributes:add("aria-label", page_element.accessible_name):add("aria-valuetext", page_element.value_text):add_if("disabled", page_element.is_disabled).list, {}, origin) }
	elseif page_element.discriminator == "meter" then
		-- The CSS fills it up to --at.
		local fraction = math.max(0, math.min(1, page_element.value))
		attributes:add("role", "meter"):add("aria-label", page_element.accessible_name):add("aria-valuemin", "0"):add("aria-valuemax", "100"):add("aria-valuenow", ("%d"):format(math.floor(fraction * 100 + 0.5))):add("aria-valuetext", page_element.value_text)
		return { create_element("span", attributes:add("style", "--at: " .. math.floor(fraction * 1000 + 0.5) / 10 .. "%" .. (page_element.is_track_hidden and "; --track: transparent" or "")).list, {}, origin) }
	elseif page_element.discriminator == "field" then return { create_field_element(writer, page_element, id) }
	elseif page_element.discriminator == "check" then
		local states = {}
		--: is(states, List(String))
		if page_element.checked_state == "mixed" then states[1] = "mixed" end
		for _, state in ipairs(page_element.state_names or {}) do states[#states + 1] = state end
		return { create_checkbox_element(create_attribute_list():add("id", id):add("class", format_class_names(page_element.style_rule, states)), states, page_element.text, page_element.checked_state == "true", page_element.is_disabled, nil, nil, origin, page_element.accessible_name) }
	elseif page_element.discriminator == "one_of" then return { create_choice_element(writer, page_element, id) }
	elseif page_element.discriminator == "unfold" then
		local children = { create_element("summary", {}, { create_element("span", {}, { create_text_node(page_element.text) }) }) }
		--: is(children, List(HtmlNode))
		local outer = writer.id_prefix
		writer.id_prefix = id .. "/"
		for _, child_node in ipairs(writer.create_nodes(writer, page_element.content)) do children[#children + 1] = child_node end
		writer.id_prefix = outer
		return { create_element("details", attributes:add_if("open", page_element.is_open).list, children, origin) }
	elseif page_element.discriminator == "group" then
		local menu, menu_id_prefix = page_element.list_menu_items, id .. "/"
		if page_element.key == "" then
			if menu then error("a group with a menu needs a key", 0) end
			attributes, menu_id_prefix = create_attribute_list():add("class", format_class_names(page_element.style_rule, page_element.state_names)), writer.id_prefix
		end
		return create_nodes_with_menu(writer, create_element(page_element.is_navigation and "nav" or "div", attributes:add("role", (page_element.accessible_name or menu) and not page_element.is_navigation and "group" or nil):add("aria-label", page_element.accessible_name):add("tabindex", menu and "0" or nil).list,
			create_child_nodes(writer, page_element.children, menu_id_prefix), origin), menu, page_element.accessible_name or "", id)
	elseif page_element.discriminator == "plane" then return { create_plane_element(writer, page_element, attributes, origin, id) }
	elseif page_element.discriminator == "document" then
		local documents, is_drawn, is_written = writer.options.get_document_url, writer.options.is_canvas_document, writer.options.is_script_document
		-- A document without a name is a picture of what is named beside it.
		if is_written and is_written(page_element.document_name) and page_element.accessible_name == "" then return { create_element("div", attributes:add("role", "document"):add("aria-hidden", "true").list, {}, origin) } end
		if is_written and is_written(page_element.document_name) then return { create_element("div", attributes:add("role", "document"):add("aria-label", page_element.accessible_name):add("tabindex", "0").list, {}, origin) } end
		if is_drawn and is_drawn(page_element.document_name) then return { create_element("canvas", attributes:add("role", "img"):add("aria-label", page_element.accessible_name):add("tabindex", "0").list, {}, origin) } end
		if not documents then error("nobody has said where the document " .. page_element.document_name .. " is", 0) end
		if page_element.style_rule then error("the document " .. page_element.document_name .. " looks as it says itself, not as a look does", 0) end
		local address = documents(page_element.document_name)
		-- Another server could return anything.
		if address:find("^[/\\][/\\]") or address:find("^[%w+.-]*:") or address:find("[%z\1-\32]") then error("a document has to be on the same server, not at " .. address, 0) end
		-- The sandbox prevents scripts in the document from running.
		return { create_element("iframe", attributes:add("src", address):add("title", page_element.accessible_name):add("sandbox", "allow-same-origin"):add("referrerpolicy", "no-referrer").list, {}, origin) }
	elseif page_element.discriminator == "formatted_text" then
		local create_formatted_text_nodes, class_names = writer.options.create_formatted_text_nodes, format_class_names(page_element.style_rule, page_element.state_names)
		if not create_formatted_text_nodes then error("MarkupOptions.create_formatted_text_nodes is missing for the formatted text " .. page_element.key, 0) end
		return { create_element("div", { { "id", id }, { "class", class_names and "formatted_text " .. class_names or "formatted_text" } }, create_formatted_text_nodes(page_element.content_blocks, {
			formatted_text_id = id, create_image_node = function(picture_name, alternative_text, title) return create_picture_element(writer, picture_name, create_attribute_list():add("title", title), alternative_text, nil) end,
		}), origin) }
	else return create_table_nodes(writer, page_element) end
end

local function create_writer(page, options, id_prefix)
	--: is(page, page_description.Page)
	--: is(options, MarkupOptions)
	--: is(id_prefix, String)
	--: returns(MarkupWriter)
	return { style_sheet = page.style_sheet, options = options, focused_attributes = nil, id_prefix = id_prefix, is_in_list = false, create_nodes = create_nodes_from_page_element }
end

-- Returns the nodes of a single page element. id_prefix: that of the element's origin.
function M.create_nodes_from_page_element(page, page_element, options, id_prefix)
	--: is(page, page_description.Page)
	--: is(page_element, page_description.PageElement)
	--: is(options, MarkupOptions)
	--: is(id_prefix, String)
	--: returns(List(HtmlNode))
	return create_nodes_from_page_element(create_writer(page, options, id_prefix), page_element)
end

-- Returns a single row of a table. id_prefix: that of the table's origin.
function M.create_row_from_table(page, table_element, row_key, row_index, options, id_prefix)
	--: is(page, page_description.Page)
	--: is(table_element, page_description.TableElement)
	--: is(row_key, String)
	--: is(row_index, Number)
	--: is(options, MarkupOptions)
	--: is(id_prefix, String)
	--: returns(HtmlNode)
	return create_row_element(create_writer(page, options, id_prefix), table_element, row_key, row_index)
end

-- Returns the content of <body>.
function M.create_body_nodes(page, options)
	--: is(page, page_description.Page)
	--: is(options, MarkupOptions)
	--: returns(List(HtmlNode))
	local writer, id_prefix = create_writer(page, options, ""), options.id_prefix or ""
	-- An HTML document can only have one <main>.
	local html_nodes = { create_element("header", {}, create_child_nodes(writer, page.header_elements, id_prefix)), create_element(id_prefix == "" and "main" or "section", {}, create_child_nodes(writer, { page.main_element }, id_prefix .. "main:")) }
	--: is(html_nodes, List(HtmlNode))
	local side = page_description.get_sidebar(page)
	if side then html_nodes[#html_nodes + 1] = create_element("aside", {}, create_child_nodes(writer, { side }, id_prefix .. "side:")) end
	for _, dialog in ipairs(page.dialogs or {}) do
		html_nodes[#html_nodes + 1] = create_element("dialog", create_attribute_list():add("id", format_dialog_id(options, dialog.key)):add("class", format_class_names(dialog.style_rule, dialog.state_names)):add("aria-label", dialog.accessible_name):add_if("open", dialog.is_open).list,
			create_child_nodes(writer, dialog.children, format_dialog_id(options, dialog.key) .. "/"), { discriminator = "dialog", dialog = dialog })
	end
	local focused_attributes = writer.focused_attributes
	if focused_attributes then focused_attributes:add("autofocus", "") end
	return html_nodes
end

return M
