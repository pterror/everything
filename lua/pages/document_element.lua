-- Shows a pages.document_view as an element of our UI (ui.elements), which scrolls by itself. ui.window_renderer takes a ScrollableDocument
-- as its DocumentView. Only visible leaves become elements, so a long document costs no more than a short one.
local layout_functions = require("ui.layout_functions")
local scroll_bars = require("ui.bar")
local engine_element = require("pages.engine_element")
local inline_formatting = require("pages.inline_formatting")
local ui_control = require("ui.control")
local elements = require("ui.elements")
local persistent_state = require("ui.persistent_state")
local display_lists = require("draw.display_list")
local box_fragments = require("pages.box_fragments")
local scroll_positions = require("ui.scroll_position")
local ui_search = require("ui.search")
local timers = require("ui.timer")
local dom_tree = require("pages.dom_tree")
local document_view = require("pages.document_view")

local M = {}

local huge, max, min = math.huge, math.max, math.min

-- While the pointer is dragged beyond the view, each interval scrolls by this fraction of its distance from the edge.
local AUTOSCROLL_INTERVAL_MS, AUTOSCROLL_FRACTION = 30, 0.2
-- Each cell needs an element. A table with more cells is a single text for screen readers.
local MAX_ACCESSIBLE_CELLS = 400

--: Screen = { width = Number, height = Number, device_pixel_ratio = Number }
-- scroll_position_key: the key of the scroll position in ui_state.
-- focus_ring_color: for the ring around the link that has the keyboard focus.
-- engine_element: shown and searched instead of our own drawing as soon as it's ready.
-- scroll_to_leaf_in_outer_view(leaf_key, must_be_at_top): with this, the element is as high as its content and doesn't scroll by itself. The
-- function scrolls the view around it until the leaf is visible, or at the top.
--: Options = { get_accessible_name = Function({}, { String }), ui_state = persistent_state.UiState, scroll_position_key = String, get_screen = Function({}, { Screen }), focus_ring_color = Number, engine_element = Optional(engine_element.EngineElement), scroll_to_leaf_in_outer_view = Optional(Function({ String, Boolean }, {})) }
--: is_data_type(Options)
--: LeafPosition = { y = Number, height = Number }
-- The layout managers that belong to a version of a leaf's layout.
--: LeafLayoutManagers = { leaf_layout = Optional(document_view.LeafLayout), layout_managers = Map(String, elements.LayoutManager) }
-- Positions relative to the leaf.
--: local Rectangle = inline_formatting.Rectangle
--: AccessibleTableCell = { name = String, is_heading = Boolean, x = Number, y = Number, width = Number, height = Number }
--: AccessibleTableRow = { cells = List(AccessibleTableCell), x = Number, y = Number, width = Number, height = Number }

local ScrollableDocument = {}
ScrollableDocument.__index = ScrollableDocument

local create_searchable_content

function M.create(viewed_document, options)
	--: is(viewed_document, document_view.ViewedDocument); is(options, Options)
	--: returns(ScrollableDocument)
	local leaf_positions, draw_functions, leaf_layout_managers, sideways_layouts = {}, {}, {}, {}
	--: is(leaf_positions, Map(String, LeafPosition)); is(draw_functions, Map(String, elements.DrawFunction)); is(leaf_layout_managers, Map(String, LeafLayoutManagers)); is(sideways_layouts, Map(String, elements.ScrollingLayout))
	local elements_by_key = {}
	--: is(elements_by_key, Map(String, elements.Element))
	local control_properties = {} --: is(control_properties, List(ui_control.ControlProperties))
	local self = setmetatable({ has_fixed_size = false, requests_focus = false, controls = control_properties, scroll_bar_state = options.engine_element and options.engine_element.scroll_bar_state or scroll_bars.new(), elements_by_key = elements_by_key, viewed_document = viewed_document, options = options, leaf_positions = leaf_positions, draw_functions = draw_functions, leaf_layout_managers = leaf_layout_managers, sideways_layouts = sideways_layouts, view_height = 0, drag_start = nil, autoscroll_timer = nil, pending_search_start = nil, search_start = nil, search_timer = nil, searchable_content = nil }, ScrollableDocument)
	--: is(self.has_fixed_size, Optional(Boolean)); is(self.drag_start, Optional(document_view.TextBlockPosition)); is(self.autoscroll_timer, Optional(timers.Timer)); is(self.pending_search_start, Optional(document_view.TextBlockPosition)); is(self.search_start, Optional(document_view.TextBlockPosition)); is(self.search_timer, Optional(timers.Timer)); is(self.searchable_content, Optional(ui_search.SearchableContent))
	self.searchable_content = create_searchable_content(self)
	return self
end

local function draw_nothing() end
--: is(draw_nothing, elements.DrawFunction)
local function draw_canvas(display_list, width, height, draw_arguments) display_list:fill(0, 0, width, height, draw_arguments[1] or 0xFFFFFFFF) end
--: is(draw_canvas, elements.DrawFunction)

-- Records in leaf_position where the layout puts a child.
local ObservedChild = {}
ObservedChild.__index = ObservedChild
function ObservedChild:measure_intrinsic_widths() return self.child:measure_intrinsic_widths() end
function ObservedChild:get_min_and_empty_width() return self.child:get_min_and_empty_width() end
function ObservedChild:get_content_height() return self.child:get_content_height() end
function ObservedChild:measure(width, height)
	--: is(width, Number); is(height, Optional(Number))
	--: returns(Number, Number)
	local measured_width, measured_height = self.child:measure(width, height)
	self.leaf_position.height = measured_height
	return measured_width, measured_height
end
function ObservedChild:set_position(x, y)
	--: is(x, Number); is(y, Number)
	--: returns()
	self.leaf_position.y = y
	self.child:set_position(x, y)
end
local function observe_child(child, leaf_position)
	--: is(child, elements.LayoutChild); is(leaf_position, LeafPosition)
	--: returns(ObservedChild)
	return setmetatable({ child = child, leaf_position = leaf_position }, ObservedChild)
end
--: extends(ObservedChild, elements.LayoutChild)

local function set_scroll_anchor(self, leaf_key, leaf_index, offset)
	--: is(self, ScrollableDocument); is(leaf_key, Optional(String)); is(leaf_index, Number); is(offset, Number)
	--: returns()
	local scroll_position, scroll_anchor = self.options.ui_state:get_scroll_position(self.options.scroll_position_key), { item_key = leaf_key, item_index = leaf_index, item_offset_px = offset, horizontal_offset_px = nil }
	--: is(scroll_anchor, scroll_positions.ScrollAnchor)
	scroll_position:set_scroll_anchor(scroll_anchor)
	scroll_position.changes:record_change("")
end

-- Returns the same function each time, as an element with another function is drawn again.
local function get_draw_function(self, leaf_key, leaf_part)
	--: is(self, ScrollableDocument); is(leaf_key, String); is(leaf_part, document_view.LeafPart)
	--: returns(elements.DrawFunction)
	local name = leaf_key .. " " .. leaf_part
	local draw_function = self.draw_functions[name]
	if not draw_function then
		draw_function = function(display_list)
			--: is(display_list, display_lists.DisplayList)
			self.viewed_document:draw_leaf(leaf_key, display_list, leaf_part)
		end
		--: is(draw_function, elements.DrawFunction)
		self.draw_functions[name] = draw_function
	end
	return draw_function
end

-- Selection -----------------------------------------------------------------------------------------------------------------------

local function stop_autoscroll(self)
	--: is(self, ScrollableDocument)
	--: returns()
	local timer = self.autoscroll_timer
	if timer then
		self.options.ui_state:get_timer_queue():cancel_timer(timer)
		self.autoscroll_timer = nil
	end
end

-- Returns the text position nearest to a point in the view.
local function find_position_at_point(self, x, y)
	--: is(self, ScrollableDocument); is(x, Number); is(y, Number)
	--: returns(Optional(document_view.TextBlockPosition))
	local nearest_key, nearest_distance, leaf_y = nil, huge, 0
	--: is(nearest_key, Optional(String))
	for key, leaf_position in pairs(self.leaf_positions) do
		local distance = max(leaf_position.y - y, y - leaf_position.y - leaf_position.height, 0)
		if distance < nearest_distance and self.viewed_document:has_text(key) then nearest_key, nearest_distance, leaf_y = key, distance, y - leaf_position.y end
	end
	return nearest_key and self.viewed_document:find_position_at_point(nearest_key, x, leaf_y)
end

local function scroll_by(self, distance)
	--: is(self, ScrollableDocument); is(distance, Number)
	--: returns()
	local scroll_position = self.options.ui_state:get_scroll_position(self.options.scroll_position_key)
	local scroll_anchor = scroll_position:get_scroll_anchor()
	scroll_anchor.item_offset_px = scroll_anchor.item_offset_px - distance
	scroll_position:set_scroll_anchor(scroll_anchor)
	scroll_position.changes:record_change("")
end

local function on_drag(self, leaf_key, event)
	--: is(self, ScrollableDocument); is(leaf_key, String); is(event, ui_control.DragEvent)
	--: returns()
	stop_autoscroll(self)
	if event.device == "touch" then return end
	local leaf_position = self.leaf_positions[leaf_key]
	local x, y = event.x, (leaf_position and leaf_position.y or 0) + event.y
	if event.is_start then self.drag_start = self.viewed_document:find_position_at_point(leaf_key, event.x, event.y) end
	local drag_start = self.drag_start
	if not drag_start then return end
	local function extend_selection()
		local focus = find_position_at_point(self, x, y)
		if focus then self.viewed_document:set_selection(drag_start, focus) end
	end
	extend_selection()
	if event.is_end then
		self.drag_start = nil
		return
	end
	local function autoscroll()
		local overshoot = y < 0 and y or y > self.view_height and y - self.view_height or 0
		if overshoot == 0 then return end
		scroll_by(self, overshoot * AUTOSCROLL_FRACTION)
		extend_selection()
		self.autoscroll_timer = self.options.ui_state:get_timer_queue():schedule_after(AUTOSCROLL_INTERVAL_MS, autoscroll)
	end
	if y < 0 or y > self.view_height then self.autoscroll_timer = self.options.ui_state:get_timer_queue():schedule_after(AUTOSCROLL_INTERVAL_MS, autoscroll) end
end

local function activate(self, activatable)
	--: is(self, ScrollableDocument); is(activatable, document_view.Activatable)
	--: returns()
	local leaf_key = self.viewed_document:activate(activatable)
	if leaf_key then self:scroll_to_leaf(leaf_key) end
end

local function on_press(self, leaf_key, event)
	--: is(self, ScrollableDocument); is(leaf_key, String); is(event, ui_control.PressEvent)
	local viewed_document = self.viewed_document
	local activatable = viewed_document:find_activatable_at_point(leaf_key, event.x, event.y)
	if activatable and event.press_count == 1 and not event.is_shift_pressed then return activate(self, activatable) end
	local position = viewed_document:find_position_at_point(leaf_key, event.x, event.y)
	if not position then return viewed_document:clear_selection() end
	if event.press_count == 2 then viewed_document:select_word(position) elseif event.press_count > 2 then viewed_document:select_text_block(position)
	elseif event.is_shift_pressed and viewed_document.selection_anchor then viewed_document:set_selection(viewed_document.selection_anchor, position) else viewed_document:set_selection(position, position) end
end

-- Returns whether there is a selection.
local function move_selection_focus(self, direction)
	--: is(self, ScrollableDocument); is(direction, document_view.Direction)
	--: returns(Boolean)
	local viewed_document = self.viewed_document
	local anchor, focus = viewed_document.selection_anchor, viewed_document.selection_focus
	if not anchor or not focus then return false end
	local new_focus = viewed_document:find_adjacent_position(focus, direction)
	if new_focus then
		viewed_document:set_selection(anchor, new_focus)
		local leaf_key = viewed_document:find_leaf_key_of_text_block(new_focus.text_block_index)
		if leaf_key then self:scroll_into_view(leaf_key) end
	end
	return true
end

local function set_requests_focus(self, requests_focus)
	--: is(self, ScrollableDocument); is(requests_focus, Boolean)
	--: returns()
	self.requests_focus = requests_focus
	for _, control in ipairs(self.controls) do control.is_focus_requested = requests_focus end
end
-- Gives the document the keyboard focus as soon as its element is there.
function ScrollableDocument:request_focus()
	--: returns()
	set_requests_focus(self, true)
end
function ScrollableDocument:cancel_focus_request()
	--: returns()
	set_requests_focus(self, false)
end

function ScrollableDocument:scroll_to_leaf(leaf_key)
	--: is(leaf_key, String)
	--: returns()
	local scroll_to_leaf_in_outer_view = self.options.scroll_to_leaf_in_outer_view
	if scroll_to_leaf_in_outer_view then return scroll_to_leaf_in_outer_view(leaf_key, true) end
	local index = self.viewed_document:find_leaf_index(leaf_key)
	set_scroll_anchor(self, leaf_key, index, 0)
end

-- Scrolls no further than it takes to show the leaf.
function ScrollableDocument:scroll_into_view(leaf_key)
	--: is(leaf_key, String)
	--: returns()
	local scroll_to_leaf_in_outer_view = self.options.scroll_to_leaf_in_outer_view
	if scroll_to_leaf_in_outer_view then return scroll_to_leaf_in_outer_view(leaf_key, false) end
	local leaf_position = self.leaf_positions[leaf_key]
	if leaf_position and leaf_position.y >= 0 and leaf_position.y + leaf_position.height <= self.view_height then return end
	local index = self.viewed_document:find_leaf_index(leaf_key)
	-- Leaves just above the view go to its top, leaves just below to its bottom, and others to a third of its height.
	local offset = leaf_position and leaf_position.y < 0 and 0 or leaf_position and max(0, self.view_height - leaf_position.height) or self.view_height / 3
	set_scroll_anchor(self, leaf_key, index, offset)
end

-- Search --------------------------------------------------------------------------------------------------------------------------

-- Returns the start of the selection, or else of the first visible text.
local function find_search_start(self)
	--: is(self, ScrollableDocument)
	--: returns(document_view.TextBlockPosition)
	local viewed_document = self.viewed_document
	local position = viewed_document:get_selection_start() or { text_block_index = 1, byte_offset = 0 }
	--: is(position, document_view.TextBlockPosition)
	if viewed_document:get_selection_start() then return position end
	local scroll_position = self.options.ui_state:get_scroll_position(self.options.scroll_position_key)
	local keys, first = viewed_document:list_leaf_keys(), scroll_position.item_key and viewed_document:find_leaf_index(scroll_position.item_key) or 1
	for i = first, #keys do
		local leaf_key = keys[i] or ""
		if viewed_document:has_text(leaf_key) then
			local leaf_layout = viewed_document:get_leaf_layout(leaf_key)
			if leaf_layout then position.text_block_index = leaf_layout.first_text_block_index end
			return position
		end
	end
	return position
end

-- Searches in steps until the search is complete. Selects the first match after pending_search_start as soon as it's found.
local function continue_search(self)
	--: is(self, ScrollableDocument)
	--: returns()
	self.search_timer = nil
	local viewed_document = self.viewed_document
	local is_done, search_start = viewed_document:continue_search(), self.pending_search_start
	if search_start and (is_done or viewed_document:has_match_from(search_start)) then
		self.pending_search_start = nil
		local leaf_key = viewed_document:select_match(0, search_start)
		if leaf_key then self:scroll_into_view(leaf_key) end
	end
	if not is_done then self.search_timer = self.options.ui_state:get_timer_queue():schedule_after(0, function() continue_search(self) end) end
end

function create_searchable_content(self)
	--: is(self, ScrollableDocument)
	--: returns(ui_search.SearchableContent)
	local search_text = ""
	-- Returns nil while our own drawing is shown.
	local function get_engine_content()
		--: returns(Optional(ui_search.SearchableContent))
		local web_element = self.options.engine_element
		return web_element and web_element:is_shown() and web_element.searchable_content or nil
	end
	local previous_engine_content = nil
	--: is(previous_engine_content, Optional(ui_search.SearchableContent))
	local function set_search_text(text)
		--: is(text, String)
		--: returns()
		local engine_content = get_engine_content()
		search_text, previous_engine_content = text, engine_content
		if engine_content then return engine_content.set_search_text(text) end
		-- While the user types, each search starts where the first one started.
		local search_start = text ~= "" and (self.search_start or find_search_start(self)) or nil
		self.search_start, self.pending_search_start = search_start, search_start
		self.viewed_document:set_search_text(text, true)
		local search_timer = self.search_timer
		if search_timer then self.options.ui_state:get_timer_queue():cancel_timer(search_timer) end
		continue_search(self)
	end
	return { set_search_text = set_search_text, move_by_matches = function(offset)
		local engine_content = get_engine_content()
		if engine_content then return engine_content.move_by_matches(offset) end
		self.search_start = nil
		local leaf_key = self.viewed_document:select_match(offset, find_search_start(self))
		if leaf_key then self:scroll_into_view(leaf_key) end
	end, get_state = function()
		local web_element, engine_content = self.options.engine_element, get_engine_content()
		if web_element then web_element.changes:record_read("") end
		if engine_content ~= previous_engine_content then
			-- The web engine has just become ready or has ended.
			previous_engine_content = engine_content
			self.options.ui_state:get_timer_queue():schedule_after(0, function() set_search_text(search_text) end)
		end
		if engine_content then return engine_content.get_state() end
		local match_count, match_index, is_done = self.viewed_document:get_search_state()
		-- After the document changes, its search starts again.
		if not is_done and not self.search_timer then self.search_timer = self.options.ui_state:get_timer_queue():schedule_after(0, function() continue_search(self) end) end
		return { match_count = match_count, current_match_index = match_index, is_complete = is_done, current_match_text = match_index and self.viewed_document:get_match_context(match_index) or "" }
	end }
end

-- Returns whether the document has an element with this id.
function ScrollableDocument:scroll_to_element_id(element_id)
	--: is(element_id, String)
	--: returns(Boolean)
	local leaf_key = self.viewed_document:find_leaf_key_of_element_id(element_id)
	if leaf_key then self:scroll_to_leaf(leaf_key) end
	return leaf_key ~= nil
end

-- Elements ------------------------------------------------------------------------------------------------------------------------

-- Returns nil if the leaf isn't a table or if the table is too large.
local function list_table_rows(leaf_layout)
	--: is(leaf_layout, document_view.LeafLayout)
	--: returns(Optional(List(AccessibleTableRow)))
	if leaf_layout.accessibility.role ~= "table" then return nil end
	local rows, cell_count = {}, 0
	--: is(rows, List(AccessibleTableRow))
	local function walk(fragment, x, y, row)
		--: is(fragment, box_fragments.BoxFragment); is(x, Number); is(y, Number); is(row, Optional(AccessibleTableRow))
		--: returns()
		x, y = x + fragment.x, y + fragment.y
		local element = fragment.element
		if element and element.name == "tr" then
			row = { cells = {}, x = x, y = y, width = fragment.width, height = fragment.height }
			--: is(row, AccessibleTableRow)
			rows[#rows + 1] = row
		elseif element and (element.name == "td" or element.name == "th") then
			cell_count = cell_count + 1
			-- In the fragment tree, cells can be siblings of their row instead of its children, so the row is found by position.
			local parent = row or rows[#rows]
			for _, candidate in ipairs(rows) do if y >= candidate.y - 0.5 and y < candidate.y + candidate.height then parent = candidate end end
			if parent then parent.cells[#parent.cells + 1] = { name = dom_tree.get_text_content(element):gsub("%s+", " "):match("^%s*(.-)%s*$") or "", is_heading = element.name == "th", x = x, y = y, width = fragment.width, height = fragment.height } end
			return
		end
		for _, child in ipairs(fragment.children) do walk(child, x, y, row) end
	end
	walk(leaf_layout.fragment, 0, leaf_layout.space_above, nil)
	if cell_count == 0 or cell_count > MAX_ACCESSIBLE_CELLS then return nil end
	return rows
end

-- Puts each child into its rectangle. The first rectangle is also the size of the whole.
local function create_fixed_layout_manager(get_rectangles)
	--: is(get_rectangles, Function({}, { List(Rectangle) }))
	--: returns(elements.LayoutManager)
	return {
		measure_intrinsic_widths = function() return 0, 0 end,
		place_children = function(children, available_space)
			--: is(children, elements.LayoutChildren); is(available_space, elements.AvailableSpace)
			local rectangles = get_rectangles()
			local first_rectangle = rectangles[1]
			for i = 1, children.count do
				local child, rectangle = children.get_child(i), rectangles[i]
				if rectangle then
					child:measure(rectangle.width, rectangle.height)
					child:set_position(rectangle.x, rectangle.y)
				end
			end
			return first_rectangle and first_rectangle.width or available_space.width, first_rectangle and first_rectangle.height or 0
		end,
	}
end

-- Returns the same layout manager as long as the leaf's layout is the same, as an element with another layout manager is laid out again.
-- That way a leaf gets its new height as soon as an image in it is loaded.
local function get_layout_manager(self, leaf_key, name, get_rectangles)
	--: is(self, ScrollableDocument); is(leaf_key, String); is(name, String); is(get_rectangles, Function({}, { List(Rectangle) }))
	--: returns(elements.LayoutManager)
	local leaf_layout, leaf_layout_managers = self.viewed_document:get_leaf_layout(leaf_key), self.leaf_layout_managers
	local entry = leaf_layout_managers[leaf_key]
	if not entry or entry.leaf_layout ~= leaf_layout then
		local new_entry = { leaf_layout = leaf_layout, layout_managers = {} } --: is(new_entry, LeafLayoutManagers)
		leaf_layout_managers[leaf_key] = new_entry
		entry = leaf_layout_managers[leaf_key]
	end
	local layout_manager = entry.layout_managers[name]
	if not layout_manager then
		layout_manager = create_fixed_layout_manager(get_rectangles)
		entry.layout_managers[name] = layout_manager
	end
	return layout_manager
end

-- For a leaf that is wider than the view.
local function create_sideways_layout(get_width, get_height)
	--: is(get_width, Function({}, { Number })); is(get_height, Function({}, { Number }))
	--: returns(elements.ScrollingLayout)
	return { place_visible_items = function(items, available_space)
		--: is(items, elements.LayoutChildren); is(available_space, elements.AvailableSpace)
		local width, height = max(available_space.width, get_width()), get_height()
		-- In a right-to-left UI, scroll positions start at the right edge. Pages overflow to the right, so they always start at the left
		-- edge.
		local x = max(min(available_space.horizontal_scroll_position or 0, 0), available_space.width - width)
		if available_space.is_right_to_left then x = -max(min(-(available_space.horizontal_scroll_position or 0), 0), available_space.width - width) end
		available_space.horizontal_scroll_position = x
		if items.count > 0 then
			local child = items.get_child(1)
			child:measure(width, height)
			child:set_position(available_space.is_right_to_left and -x or x, 0)
		end
		return 1, 0
	end, find_item_delta_for_key = function() return nil end }
end

local function get_bounding_box(activatable)
	--: is(activatable, Optional(document_view.Activatable))
	--: returns(Rectangle)
	local left, top, right, bottom = huge, huge, 0, 0
	for _, rectangle in ipairs(activatable and activatable.rectangles or {}) do left, top, right, bottom = min(left, rectangle.x), min(top, rectangle.y), max(right, rectangle.x + rectangle.width), max(bottom, rectangle.y + rectangle.height) end
	if left == huge then return { x = 0, y = 0, width = 0, height = 0 } end
	return { x = left, y = top, width = right - left, height = bottom - top }
end

local function create_leaf_element(self, leaf_key)
	--: is(self, ScrollableDocument); is(leaf_key, String)
	--: returns(elements.Element)
	local viewed_document = self.viewed_document
	local leaf_layout = viewed_document:get_leaf_layout(leaf_key)
	if not leaf_layout then return { discriminator = "drawing", width = 0, height = 0, draw = draw_nothing, draw_arguments = {} } end
	local leaf_version, viewport_width = viewed_document:get_leaf_version(leaf_key), viewed_document.viewport.width
	local needs_sideways_scrolling = leaf_layout.scrollable_width > viewport_width + 1
	-- Functions that outlive this layout use the one that is current when they're called.
	local function get_current_layout()
		--: returns(document_view.LeafLayout)
		return viewed_document:get_leaf_layout(leaf_key) or leaf_layout
	end
	local function get_leaf_rectangle()
		--: returns(Rectangle)
		return { x = 0, y = 0, width = viewed_document.viewport.width, height = get_current_layout().height }
	end
	local children = {}
	--: is(children, List(elements.Element))
	if needs_sideways_scrolling then
		local sideways_layout = self.sideways_layouts[leaf_key]
		if not sideways_layout then
			sideways_layout = create_sideways_layout(function() return get_current_layout().scrollable_width end, function() return get_current_layout().height end)
			self.sideways_layouts[leaf_key] = sideways_layout
		end
		local content_drawing = { discriminator = "drawing", width = 0, height = 0, draw = get_draw_function(self, leaf_key, "content"), draw_arguments = leaf_version }
		--: is(content_drawing, elements.DrawingElement)
		children[1] = { discriminator = "drawing", width = 0, height = 0, draw = get_draw_function(self, leaf_key, "container backgrounds"), draw_arguments = leaf_version }
		children[2] = { discriminator = "view", key = "wide", single_element = content_drawing, item_source = engine_element.SINGLE_EMPTY_ITEM_SOURCE, create_item_element = engine_element.create_empty_drawing_element, should_fit_content = true, scrolling_layout = sideways_layout }
	else children[1] = { discriminator = "drawing", width = 0, height = 0, draw = get_draw_function(self, leaf_key, "all"), draw_arguments = leaf_version } end
	local rows = list_table_rows(leaf_layout)
	if rows then
		local row_elements = {}
		--: is(row_elements, List(elements.Element))
		for row_index, row in ipairs(rows) do
			local cell_elements = {}
			--: is(cell_elements, List(elements.Element))
			for cell_index, cell in ipairs(row.cells) do
				cell_elements[cell_index] = { discriminator = "drawing", width = 0, height = 0, draw = draw_nothing, draw_arguments = {}, control = { role = cell.is_heading and "columnheader" or "cell", name = cell.name } }
			end
			row_elements[row_index] = { discriminator = "group", control = { role = "row", name = "" }, children = cell_elements, layout_manager = get_layout_manager(self, leaf_key, "row " .. row_index, function()
				local current_rows = list_table_rows(get_current_layout())
				local current_row, rectangles = current_rows and current_rows[row_index], {}
				--: is(rectangles, List(Rectangle))
				for cell_index, cell in ipairs(current_row and current_row.cells or {}) do rectangles[cell_index] = { x = cell.x - (current_row and current_row.x or 0), y = cell.y - (current_row and current_row.y or 0), width = cell.width, height = cell.height } end
				return rectangles
			end) }
		end
		children[#children + 1] = { discriminator = "group", control = { role = "table", name = "" }, children = row_elements, layout_manager = get_layout_manager(self, leaf_key, "table", function()
			local rectangles = {}
			--: is(rectangles, List(Rectangle))
			for row_index, row in ipairs(list_table_rows(get_current_layout()) or {}) do rectangles[row_index] = { x = row.x, y = row.y, width = row.width, height = row.height } end
			return rectangles
		end) }
	end
	for activatable_index, activatable in ipairs(leaf_layout.activatables) do
		local function get_activatable_box()
			--: returns(Rectangle)
			return get_bounding_box(get_current_layout().activatables[activatable_index])
		end
		local draw_key = leaf_key .. "\0" .. activatable_index
		local draw_focus_ring = self.draw_functions[draw_key]
		if not draw_focus_ring then
			draw_focus_ring = function(display_list, _, _, _, status)
				--: is(display_list, display_lists.DisplayList); is(status, elements.DrawingStatus)
				if not status.is_focused or not status.is_focused_by_keyboard then return end
				local current_activatable, bounding_box = (viewed_document:get_leaf_layout(leaf_key) or leaf_layout).activatables[activatable_index], get_activatable_box()
				for _, rectangle in ipairs(current_activatable and current_activatable.rectangles or {}) do display_list:shape({ x = rectangle.x - bounding_box.x - 2, y = rectangle.y - bounding_box.y - 2, width = rectangle.width + 4, height = rectangle.height + 4, corner_radius = 3, border = 2 }, self.options.focus_ring_color) end
			end
			--: is(draw_focus_ring, elements.DrawFunction)
			self.draw_functions[draw_key] = draw_focus_ring
		end
		children[#children + 1] = { discriminator = "drawing", key = "link " .. activatable_index, width = 0, height = 0, draw = draw_focus_ring, draw_arguments = { viewed_document.version }, control = { role = activatable.url and "link" or "button", name = activatable.accessible_name, is_expanded = activatable.is_expanded, is_focusable = true, should_preserve_focus = nil, cursor_shape = "pointer",
			press = function(event)
				--: is(event, ui_control.PressEvent)
				local current_activatable = get_current_layout().activatables[activatable_index] or activatable
				if event.device == "keyboard" or event.device == "reader" then return activate(self, current_activatable) end
				-- The bounding box can contain other text from the same lines.
				local bounding_box = get_activatable_box()
				on_press(self, leaf_key, { x = event.x + bounding_box.x, y = event.y + bounding_box.y, element_width = event.element_width, element_height = event.element_height, press_count = event.press_count, is_shift_pressed = event.is_shift_pressed, is_ctrl_pressed = event.is_ctrl_pressed, device = event.device })
			end,
			on_key = function(event)
				--: is(event, ui_control.Key)
				if event.key_name ~= "enter" and (activatable.url or event.key_name ~= " " and event.key_name ~= "space") or event.is_ctrl_pressed or event.is_alt_pressed or event.is_super_pressed then return false end
				if not event.is_repeat then activate(self, get_current_layout().activatables[activatable_index] or activatable) end
				return true
			end } }
	end
	return { discriminator = "group", children = children, layout_manager = get_layout_manager(self, leaf_key, (needs_sideways_scrolling and "wide" or "") .. (rows and " rows" or ""), function()
		local rectangles = { get_leaf_rectangle() }
		--: is(rectangles, List(Rectangle))
		if needs_sideways_scrolling then rectangles[#rectangles + 1] = get_leaf_rectangle() end
		if rows then rectangles[#rectangles + 1] = get_leaf_rectangle() end
		for _, activatable in ipairs(get_current_layout().activatables) do rectangles[#rectangles + 1] = get_bounding_box(activatable) end
		return rectangles
	end), control = { role = rows and "group" or leaf_layout.accessibility.role, name = rows and "" or leaf_layout.accessibility.name, cursor_shape = leaf_layout.last_text_block_index >= leaf_layout.first_text_block_index and "text" or nil,
		press = function(event) on_press(self, leaf_key, event) end, on_drag = function(event) on_drag(self, leaf_key, event) end } }
end

local SELECTION_DIRECTIONS_BY_KEY = { left = "before", right = "after", up = "above", down = "below", home = "first", ["end"] = "last" }
--: is(SELECTION_DIRECTIONS_BY_KEY, Map(String, document_view.Direction))

-- Returns the same element each time for the same arguments. Its content updates by itself.
-- fits_content: the element is no higher than its content.
-- Lays out all leaves, for a document that doesn't scroll by itself.
local function place_all_leaves(observed_items, available_space)
	--: is(observed_items, elements.LayoutChildren); is(available_space, elements.AvailableSpace)
	--: returns(Number, Number)
	local y = 0
	for i = 1, observed_items.count do
		local child = observed_items.get_child(i)
		local _, height = child:measure(available_space.width, nil)
		child:set_position(0, y)
		y = y + height
	end
	return 1, 0
end

function ScrollableDocument:create_element(key, fits_content)
	--: is(key, String); is(fits_content, Boolean)
	--: returns(elements.Element)
	local element_key = key .. (fits_content and "\0grows" or "")
	local known_element = self.elements_by_key[element_key]
	if known_element then return known_element end
	local viewed_document, options = self.viewed_document, self.options
	local item_source = { count_items = function() return #viewed_document:list_leaf_keys() end, find_key_at = function(i) return viewed_document:list_leaf_keys()[i] end, find_index_of = function(name) return viewed_document:find_leaf_index(name) end, get_name = function() return "" end }
	--: is(item_source, ui_control.ItemSource)
	-- Records the position of each visible leaf, for selections across leaves.
	local leaf_list_layout = { place_visible_items = function(items, available_space, index, offset)
		--: is(items, elements.LayoutChildren); is(available_space, elements.AvailableSpace); is(index, Number); is(offset, Number)
		self.leaf_positions, self.view_height = {}, options.scroll_to_leaf_in_outer_view and huge or available_space.height or 0
		local leaf_keys = viewed_document:list_leaf_keys()
		local observed_items = { count = items.count, get_child = function(i)
			--: is(i, Number)
			local child, leaf_key = items.get_child(i), leaf_keys[i] or ""
			local leaf_position = { y = huge, height = 0 }
			--: is(leaf_position, LeafPosition)
			self.leaf_positions[leaf_key] = leaf_position
			return observe_child(child, leaf_position)
		end }
		--: is(observed_items, elements.LayoutChildren)
		if options.scroll_to_leaf_in_outer_view then return place_all_leaves(observed_items, available_space) end
		return layout_functions.scrolling_list_layout.place_visible_items(observed_items, available_space, index, offset)
	end, find_item_delta_for_key = function() return nil end }
	--: is(leaf_list_layout, elements.ScrollingLayout)
	local layout_manager = {
		measure_intrinsic_widths = function() return 0, 600 end,
		place_children = function(children, available_space)
			--: is(children, elements.LayoutChildren); is(available_space, elements.AvailableSpace)
			if options.scroll_to_leaf_in_outer_view then
				local unlimited_viewport = { width = available_space.width, height = 0, screen_width = 0, screen_height = 0, device_pixel_ratio = 1 } --: is(unlimited_viewport, document_view.Viewport)
				viewed_document:set_viewport(unlimited_viewport)
				local _, content_height = children.get_child(2):measure(available_space.width, nil)
				children.get_child(2):set_position(0, 0)
				children.get_child(1):measure(available_space.width, content_height)
				children.get_child(1):set_position(0, 0)
				return available_space.width, content_height
			end
			local screen = options.get_screen()
			local viewport = { width = available_space.width, height = available_space.height or 0, screen_width = screen.width, screen_height = screen.height, device_pixel_ratio = screen.device_pixel_ratio } --: is(viewport, document_view.Viewport)
			viewed_document:set_viewport(viewport)
			local canvas_child, view_child = children.get_child(1), children.get_child(2)
			local _, view_height = view_child:measure(available_space.width, available_space.height or 0)
			if not fits_content then view_height = available_space.height or 0 end
			view_child:set_position(0, 0)
			canvas_child:measure(available_space.width, view_height)
			canvas_child:set_position(0, 0)
			return available_space.width, view_height
		end,
	}
	--: is(layout_manager, elements.LayoutManager)
	local control = { role = "document", name = options.get_accessible_name(), is_focusable = true, is_focus_requested = self.requests_focus,
		on_focus_change = function() self:cancel_focus_request() end,
		get_copied_text = function()
			local text = viewed_document:get_selected_text()
			return text ~= "" and text or nil
		end,
		on_key = function(event)
			--: is(event, ui_control.Key)
			if event.is_alt_pressed or event.is_super_pressed then return false end
			if event.is_ctrl_pressed then
				if event.key_name == "a" and not event.is_shift_pressed then
					viewed_document:select_all()
					return true
				end
				if event.key_name ~= "home" and event.key_name ~= "end" then return false end
			end
			if event.key_name == "escape" and viewed_document.selection_anchor then
				viewed_document:clear_selection()
				return true
			end
			local direction = event.is_shift_pressed and SELECTION_DIRECTIONS_BY_KEY[event.key_name or ""]
			if direction then return move_selection_focus(self, direction) end
			if not options.scroll_to_leaf_in_outer_view and (event.key_name == "home" or event.key_name == "end") then
				local leaf_count = #viewed_document:list_leaf_keys()
				if event.key_name == "home" then set_scroll_anchor(self, nil, 1, 0) else set_scroll_anchor(self, viewed_document:list_leaf_keys()[leaf_count], max(1, leaf_count), -huge) end
				return true
			end
			return false
		end } --: is(control, ui_control.ControlProperties)
	self.controls[#self.controls + 1] = control
	local view = { discriminator = "view", key = "pieces", scroll_position = options.ui_state:get_scroll_position(options.scroll_position_key), scroll_bar_state = self.scroll_bar_state, should_fit_content = fits_content, item_source = item_source, scrolling_layout = leaf_list_layout, create_item_element = function(name) return create_leaf_element(self, name) end, control = control }
	--: is(view, elements.ViewElement)
	local document_group = { discriminator = "group", key = key, layout_manager = layout_manager, children = { elements.create_part("canvas", function()
		return { discriminator = "drawing", width = 0, height = 0, draw = draw_canvas, draw_arguments = { viewed_document:get_canvas_color() } }
	end, ""), view } }
	--: is(document_group, elements.GroupElement)
	local web_element, shown_element = options.engine_element, document_group
	--: is(shown_element, elements.Element)
	if web_element then
		local engine_layout_manager = { measure_intrinsic_widths = layout_manager.measure_intrinsic_widths, place_children = function(children, available_space)
			--: is(children, elements.LayoutChildren); is(available_space, elements.AvailableSpace)
			local child = children.get_child(1)
			web_element:set_viewport(available_space.width, available_space.height or 0, options.get_screen().device_pixel_ratio)
			local _, height = child:measure(available_space.width, available_space.height or 0)
			child:set_position(0, 0)
			return available_space.width, height
		end }
		--: is(engine_layout_manager, elements.LayoutManager)
		shown_element = { discriminator = "group", key = key, layout_manager = engine_layout_manager, children = { elements.create_part("way", function() return web_element:create_element() or document_group end, "") } }
	end
	self.elements_by_key[element_key] = shown_element
	return shown_element
end

M.ScrollableDocument = ScrollableDocument

return M
