-- A UI element that shows a document as a browser engine (pages.web_engine) draws it. pages.document_element shows it in place of the
-- native rendering.
-- Styles for :hover don't appear, because the UI doesn't report pointer movement over an element here.
local layout_functions = require("ui.layout_functions")
local scroll_bars = require("ui.bar")
local change_tracking = require("object_store.change_tracking")
local ui_control = require("ui.control")
local elements = require("ui.elements")
local web_engine = require("pages.web_engine")
local html = require("pages.html")
local display_lists = require("draw.display_list")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local ui_search = require("ui.search")
local document_view = require("pages.document_view")

local M = {}

-- The length of the scroll bar's thumb relative to the bar. Constant, because engines only report how far the page is scrolled.
local THUMB_FRACTION = 0.15

-- when: "if needed": only for a page with features that lua/pages doesn't support.
-- load_page_resource, runs_scripts, font_size_px: see web_engine.EngineSource.
-- open_link(url): opens a link that leads out of the document, as it's written there.
--: Options = { engine = web_engine.WebEngine, when = OneOf("if needed", "always"), load_page_resource = Optional(web_engine.LoadPageResource), runs_scripts = Boolean, get_accessible_name = Function({}, { String }), is_dark = Function({}, { Boolean }), font_size_px = Number, open_link = Function({ String }, {}) }

local EngineElement = {}
EngineElement.__index = EngineElement

local function create_searchable_content(self)
	--: is(self, EngineElement)
	--: returns(ui_search.SearchableContent)
	local search_text = ""
	local search_state, pending_offset, searching_view = nil, nil, nil
	-- pending_offset: the offset that hasn't been requested yet. searching_view: the view that hasn't responded yet.
	--: is(search_state, Optional(web_engine.EngineSearchState)); is(pending_offset, Optional(Number)); is(searching_view, Optional(web_engine.EngineView))
	-- A search reads the whole page, so only one runs at a time, and input that arrives meanwhile is combined into one more.
	local function search()
		--: returns()
		local view, offset = self.engine_view, pending_offset
		if not view or not offset or searching_view == view then return end
		pending_offset, searching_view = nil, view
		view.find_text(search_text, offset, function(result)
			--: is(result, results.Result(web_engine.EngineSearchState))
			if searching_view ~= view then return end
			searching_view = nil
			if pending_offset then return search() end
			local no_match = { match_count = 0, current_match_index = nil, current_match_text = "" }
			--: is(no_match, web_engine.EngineSearchState)
			search_state = no_match
			if result.discriminator == "done" then search_state = result.value else end
			self.changes:record_change("found")
		end)
	end
	return { set_search_text = function(new_search_text)
		search_text, pending_offset, search_state = new_search_text, 0, nil
		search()
	end, move_by_matches = function(offset)
		pending_offset = (pending_offset or 0) + offset
		search()
	end, get_state = function()
		self.changes:record_read("found")
		local current_search_state = search_state
		if not current_search_state then return { match_count = 0, current_match_index = nil, is_complete = false, current_match_text = "" } end
		return { match_count = current_search_state.match_count, current_match_index = current_search_state.current_match_index, is_complete = true, current_match_text = current_search_state.current_match_text }
	end }
end

function M.create(viewed_document, options)
	--: is(viewed_document, document_view.ViewedDocument); is(options, Options)
	--: returns(EngineElement)
	local accessibility_nodes = {}
	--: is(accessibility_nodes, List(web_engine.AccessibilityNode))
	local self = setmetatable({ viewed_document = viewed_document, options = options, changes = change_tracking.create_change_log(), scroll_bar_state = scroll_bars.new(), engine_view = nil, frame = nil, open_operation = nil, shown_source = nil, error_message = nil, selected_text = "", accessibility_nodes = accessibility_nodes, draw_function = nil, layout_manager = nil, scrolling_layout = nil, frame_version = 0, width = 0, height = 0, device_pixel_ratio = 1, is_dark = false, searchable_content = nil }, EngineElement)
	--: is(self.layout_manager, Optional(elements.LayoutManager)); is(self.scrolling_layout, Optional(elements.ScrollingLayout)); is(self.draw_function, Optional(elements.DrawFunction)); is(self.engine_view, Optional(web_engine.EngineView)); is(self.frame, Optional(pixel_images.PixelImage)); is(self.open_operation, Optional(results.Operation)); is(self.shown_source, Optional(document_view.Source)); is(self.error_message, Optional(String)); is(self.searchable_content, Optional(ui_search.SearchableContent))
	self.searchable_content = create_searchable_content(self)
	return self
end

-- Ends the engine's process. create_element and set_viewport can start it again.
function EngineElement:close()
	--: returns()
	local engine_view, open_operation = self.engine_view, self.open_operation
	self.engine_view, self.open_operation, self.frame, self.shown_source, self.selected_text, self.accessibility_nodes = nil, nil, nil, nil, "", {}
	if open_operation then open_operation.cancel() end
	if engine_view then engine_view.close() end
end

local function get_viewport(self)
	--: is(self, EngineElement)
	--: returns(web_engine.EngineViewport)
	return { width = math.max(1, math.floor(self.width)), height = math.max(1, math.floor(self.height)), device_pixel_ratio = self.device_pixel_ratio, is_dark = self.is_dark }
end

local function update_content(self, engine_view)
	--: is(self, EngineElement); is(engine_view, web_engine.EngineView)
	--: returns()
	engine_view.read_selected_text(function(result)
		--: is(result, results.Result(String))
		if result.discriminator == "done" then if self.engine_view == engine_view then self.selected_text = result.value end else end
	end)
	engine_view.read_accessibility_tree(function(result)
		--: is(result, results.Result(web_engine.AccessibilityNode))
		if result.discriminator == "done" then
			if self.engine_view ~= engine_view then return end
			local reachable_nodes = {}
			--: is(reachable_nodes, List(web_engine.AccessibilityNode))
			local function add_node(node)
				--: is(node, web_engine.AccessibilityNode)
				--: returns()
				local is_single_item = #node.children == 0 or node.role == "link" or node.role == "heading" or node.role == "button"
				if is_single_item then if node.name ~= "" and node.rectangle then reachable_nodes[#reachable_nodes + 1] = node end
				else for _, child in ipairs(node.children) do add_node(child) end end
			end
			add_node(result.value)
			self.accessibility_nodes = reachable_nodes
			self.changes:record_change("")
		else end
	end)
end

local function open_page(self, source)
	--: is(self, EngineElement); is(source, document_view.Source)
	--: returns()
	self:close()
	self.shown_source, self.error_message = source, nil
	local options = self.options
	local html_text = nil
	--: is(html_text, Optional(String))
	if source.discriminator == "page" then html_text = source.html else html_text = "<!DOCTYPE html>" .. html.serialize(self.viewed_document:create_page().root) end
	local engine_view = nil
	--: is(engine_view, Optional(web_engine.EngineView))
	local function is_outdated() return self.shown_source ~= source end
	local callbacks = {
		on_frame = function(frame)
			--: is(frame, pixel_images.PixelImage)
			if is_outdated() then return end
			self.frame, self.frame_version = frame, self.frame_version + 1
			local current_view = self.engine_view
			if current_view then self.scroll_bar_state:set_visible_range("", current_view.get_scroll_fraction() * (1 - THUMB_FRACTION), current_view.get_scroll_fraction() * (1 - THUMB_FRACTION) + THUMB_FRACTION) end
			self.changes:record_change("")
		end,
		on_unloaded_request = function(request)
			--: is(request, web_engine.UnloadedRequest)
			if not is_outdated() and request.is_link then options.open_link(request.url) end
		end,
		on_content_changed = function()
			local current_view = self.engine_view
			if current_view and not is_outdated() then update_content(self, current_view) end
		end,
		on_ended = function(error_message)
			--: is(error_message, String)
			if is_outdated() then return end
			-- The native rendering is shown instead. The engine isn't started again for the same page.
			self.engine_view, self.frame, self.error_message = nil, nil, error_message
			self.changes:record_change("")
		end,
	}
	--: is(callbacks, web_engine.EngineCallbacks)
	local engine_source = { html = html_text, viewport = get_viewport(self), font_size_px = options.font_size_px, load_page_resource = options.load_page_resource, runs_scripts = options.runs_scripts }
	--: is(engine_source, web_engine.EngineSource)
	self.open_operation = options.engine.open_page(engine_source, callbacks, function(result)
		--: is(result, results.Result(web_engine.EngineView))
		if result.discriminator == "done" then
			engine_view = result.value
			if is_outdated() then return result.value.close() end
			self.engine_view, self.open_operation = result.value, nil
			result.value.resize(get_viewport(self))
			update_content(self, result.value)
		else
			if is_outdated() then return end
			self.error_message = results.error_message_from_result(result)
		end
		self.changes:record_change("")
	end)
end

-- Returns why the engine doesn't show the page although it's wanted, or nil.
function EngineElement:get_error_message()
	--: returns(Optional(String))
	self.changes:record_read("")
	return self.error_message
end

-- Whether create_element returns an element.
function EngineElement:is_shown()
	--: returns(Boolean)
	return self.engine_view ~= nil and self.frame ~= nil
end

-- Whether the options ask for the engine to show this page.
function EngineElement:is_wanted()
	--: returns(Boolean)
	return self.options.when == "always" or #self.viewed_document:find_unsupported_features().features > 0
end

-- Sets the size in logical pixels. Has to be called with the size at which the element is shown. Opens the page if that hasn't happened
-- yet.
function EngineElement:set_viewport(width, height, device_pixel_ratio)
	--: is(width, Number); is(height, Number); is(device_pixel_ratio, Number)
	--: returns()
	local is_dark = self.options.is_dark()
	if width == self.width and height == self.height and device_pixel_ratio == self.device_pixel_ratio and is_dark == self.is_dark then return end
	self.width, self.height, self.device_pixel_ratio, self.is_dark = width, height, device_pixel_ratio, is_dark
	local engine_view, source = self.engine_view, self.viewed_document:get_source()
	if engine_view then engine_view.resize(get_viewport(self))
	elseif source and self.shown_source ~= source and width > 0 and height > 0 and self:is_wanted() then open_page(self, source) end
end

local function send_pointer_input(self, pointer_action, x, y, press_count, press_event)
	--: is(self, EngineElement); is(pointer_action, OneOf("down", "up", "move")); is(x, Number); is(y, Number); is(press_count, Number); is(press_event, Optional(ui_control.PressEvent))
	--: returns()
	local engine_view = self.engine_view
	if engine_view then engine_view.send_pointer_input({ pointer_action = pointer_action, x = x, y = y, button = "left", press_count = press_count, scroll_x = 0, scroll_y = 0, is_shift_pressed = press_event ~= nil and press_event.is_shift_pressed, is_ctrl_pressed = press_event ~= nil and press_event.is_ctrl_pressed, is_alt_pressed = false }) end
end

local function on_press(self, x, y, press_event)
	--: is(self, EngineElement); is(x, Number); is(y, Number); is(press_event, ui_control.PressEvent)
	--: returns()
	send_pointer_input(self, "move", x, y, 0, press_event)
	-- press_count is 2 for the second press of a double-click. The engine already got the first one.
	send_pointer_input(self, "down", x, y, press_event.press_count, press_event)
	send_pointer_input(self, "up", x, y, press_event.press_count, press_event)
end

local function on_drag(self, x, y, drag_event)
	--: is(self, EngineElement); is(x, Number); is(y, Number); is(drag_event, ui_control.DragEvent)
	--: returns()
	send_pointer_input(self, drag_event.is_start and "down" or drag_event.is_end and "up" or "move", x, y, 1, nil)
end

local function draw_nothing() end
--: is(draw_nothing, elements.DrawFunction)

local FULL_SIZE_LAYOUT = layout_functions.create_padded_layout(0, 0)
-- For views whose only item is their single_element: what they are given as create_item_element and item_source.
local function create_empty_drawing_element()
	--: returns(elements.Element)
	return { discriminator = "drawing", width = 0, height = 0, draw = draw_nothing, draw_arguments = {} }
end
M.create_empty_drawing_element = create_empty_drawing_element
local SINGLE_EMPTY_ITEM_SOURCE = { count_items = function() return 1 end, find_key_at = function() return "all" end, find_index_of = function() return 1, true end, get_name = function() return "" end }
--: is(SINGLE_EMPTY_ITEM_SOURCE, ui_control.ItemSource)
M.SINGLE_EMPTY_ITEM_SOURCE = SINGLE_EMPTY_ITEM_SOURCE

-- Returns nil if the engine isn't wanted or has no image yet. Then the native rendering has to be shown. Records in `changes` what it
-- depends on.
function EngineElement:create_element()
	--: returns(Optional(elements.Element))
	self.changes:record_read("")
	self.scroll_bar_state.changes:record_read("wanted")
	local source = self.viewed_document:get_source()
	if not source or not self:is_wanted() then
		if self.shown_source then self:close() end
		return nil
	end
	-- Without a size, set_viewport opens the page later.
	if self.shown_source ~= source and self.width > 0 and self.height > 0 then open_page(self, source) end
	local engine_view, frame = self.engine_view, self.frame
	if not engine_view or not frame then return nil end
	local requested_position = self.scroll_bar_state.requested_visible_start
	if requested_position then
		self.scroll_bar_state.requested_visible_start = nil
		engine_view.scroll_to_fraction(math.min(1, requested_position / (1 - THUMB_FRACTION)))
	end
	local children = {}
	--: is(children, List(elements.Element))
	local draw_function = self.draw_function
	if not draw_function then
		draw_function = function(display_list, width, height)
			--: is(display_list, display_lists.DisplayList); is(width, Number); is(height, Number)
			local current_frame = self.frame
			if current_frame then display_list:image(current_frame, 0, 0, width, height) end
		end
		--: is(draw_function, elements.DrawFunction)
		self.draw_function = draw_function
	end
	children[1] = { discriminator = "drawing", width = 0, height = 0, draw = draw_function, draw_arguments = { self.frame_version } }
	local accessibility_nodes = self.accessibility_nodes
	for i, node in ipairs(accessibility_nodes) do
		local rectangle = node.rectangle
		children[i + 1] = { discriminator = "drawing", width = 0, height = 0, draw = draw_nothing, draw_arguments = {}, control = { role = node.role, name = node.name, press = function(press_event)
			--: is(press_event, ui_control.PressEvent)
			if press_event.device == "reader" then return engine_view.activate(node) end
			if rectangle then on_press(self, rectangle.x + press_event.x, rectangle.y + press_event.y, press_event) end
		end, on_drag = function(drag_event)
			--: is(drag_event, ui_control.DragEvent)
			if rectangle then on_drag(self, rectangle.x + drag_event.x, rectangle.y + drag_event.y, drag_event) end
		end } }
	end
	local layout_manager, scrolling_layout = self.layout_manager, self.scrolling_layout
	if not layout_manager or not scrolling_layout then
		-- The image fills the space. The other children are where their accessibility nodes are in the image.
		layout_manager = { measure_intrinsic_widths = function() return 0, 0 end, place_children = function(items, available_space)
			--: is(items, elements.LayoutChildren); is(available_space, elements.AvailableSpace)
			for child_index = 1, items.count do
				local child, node = items.get_child(child_index), self.accessibility_nodes[child_index - 1]
				local rectangle = node and node.rectangle
				child:measure(rectangle and rectangle.width or available_space.width, rectangle and rectangle.height or available_space.height)
				child:set_position(rectangle and rectangle.x or 0, rectangle and rectangle.y or 0)
			end
			return available_space.width, available_space.height or 0
		end }
		--: is(layout_manager, elements.LayoutManager)
		-- The scroll view itself never scrolls. Its offsets are sent to the engine as input of a mouse wheel in the middle of the view.
		scrolling_layout = { place_visible_items = function(items, available_space, _, offset)
			--: is(items, elements.LayoutChildren); is(available_space, elements.AvailableSpace); is(offset, Number)
			local child, scroll_x, height, current_view = items.get_child(1), available_space.horizontal_scroll_position or 0, available_space.height or 0, self.engine_view
			child:measure(available_space.width, height)
			child:set_position(0, 0)
			available_space.horizontal_scroll_position = 0
			if current_view and (offset ~= 0 or scroll_x ~= 0) and math.abs(offset) < math.huge then
				current_view.send_pointer_input({ pointer_action = "wheel", x = available_space.width / 2, y = height / 2, button = "none", press_count = 0, scroll_x = -scroll_x, scroll_y = -offset, is_shift_pressed = false, is_ctrl_pressed = false, is_alt_pressed = false })
			end
			return 1, 0
		end, find_item_delta_for_key = function() return nil end }
		--: is(scrolling_layout, elements.ScrollingLayout)
		self.layout_manager, self.scrolling_layout = layout_manager, scrolling_layout
	end
	local content = { discriminator = "group", children = children, layout_manager = layout_manager }
	--: is(content, elements.GroupElement)
	local scroll_view = { discriminator = "view", key = "engine", single_element = content, item_source = SINGLE_EMPTY_ITEM_SOURCE, create_item_element = create_empty_drawing_element, scrolling_layout = scrolling_layout }
	--: is(scroll_view, elements.ViewElement)
	return { discriminator = "group", children = { scroll_view }, layout_manager = FULL_SIZE_LAYOUT, control = { role = "document", name = self.options.get_accessible_name(), is_focusable = true,
		press = function(press_event) on_press(self, press_event.x, press_event.y, press_event) end, on_drag = function(drag_event) on_drag(self, drag_event.x, drag_event.y, drag_event) end,
		get_copied_text = function() return self.selected_text ~= "" and self.selected_text or nil end,
		on_key = function(key_event)
			--: is(key_event, ui_control.Key)
			local key_name = key_event.key_name
			-- Tab moves the focus out of the document.
			if not key_name or key_name == "tab" or key_event.is_super_pressed or key_event.is_alt_pressed then return false end
			if key_event.is_ctrl_pressed then
				if key_name ~= "a" then return false end
				engine_view.select_all()
				return true
			end
			engine_view.send_key_input({ key_name = key_name, text = key_event.text, is_shift_pressed = key_event.is_shift_pressed, is_ctrl_pressed = key_event.is_ctrl_pressed, is_alt_pressed = key_event.is_alt_pressed })
			return true
		end } }
end

M.EngineElement = EngineElement

return M
