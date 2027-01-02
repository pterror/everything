-- Shows UIs in windows: passes the events of a window to ui.input, and draws the window when something has changed.
local bit = require("bit")
local backdrop_renderer = require("backdrop.backdrop_renderer")
local window_fade = require("ui.window_fade")
local atspi = require("ui.atspi")
local change_tracking = require("object_store.change_tracking")
local controls = require("ui.control")
local text_editors = require("text.editor")
local elements = require("ui.elements")
local text_fields = require("ui.text_field")
local input_handlers = require("ui.input")
local persistent_state = require("ui.persistent_state")
local style_sheets = require("ui.style_sheets")
local saved_positions = require("window.saved_position")
local window_roles = require("window.window_role")
local menu_popups = require("ui.menu_popup")
local window_borders = require("ui.window_border")
local popups = require("window.popup")
local regions = require("draw.region")
local display_lists = require("draw.display_list")
local data_exchange = require("window.data_exchange")
local page_description = require("ui.page_description")
local element_tree = require("ui.element_tree")
local text_field_renderer = require("ui.text_field_renderer")
local windows = require("window.window")


local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift
local ceil, floor, huge, max, min = math.ceil, math.floor, math.huge, math.max, math.min

local M = {}

-- What the operating system provides (linux.system).
-- create_idle_garbage_collector, collect_garbage_for_ms: give back memory while the program has nothing else to do.
local WindowSystem = {} --: is_interface(WindowSystem)
function WindowSystem.now_ms()
	--: returns(Number)
end
function WindowSystem.open_window(window_options, window_role)
	--: is(window_options, windows.WindowOptions); is(window_role, Optional(window_roles.WindowRole))
	--: returns(Optional(windows.Window), Optional(String))
end
WindowSystem.find_window_role_error = {} --: is_interface_field(WindowSystem.find_window_role_error, Optional(Function({ window_roles.WindowRole }, { Optional(String) })))
WindowSystem.create_idle_garbage_collector = {} --: is_interface_field(WindowSystem.create_idle_garbage_collector, Optional(Function({ Boolean }, { Optional(Function({ Number }, { Boolean })) })))
WindowSystem.collect_garbage_for_ms = {} --: is_interface_field(WindowSystem.collect_garbage_for_ms, Optional(Function({ Number }, { Boolean })))
-- A menu for the right button and the menu key where nothing else in the window uses them. It can extend beyond the window.
--: WindowMenu = { style_sheet = style_sheets.StyleSheet, list_items = Function({}, { List(page_description.MenuItem) }) }
-- The exchange of data with other programs. Element paths are listed from the inside out.
-- on_drag_moved: receives the position of what is being dragged over the window, before the functions below are called.
-- find_draggable_content: receives the paths of the elements where the pointer was pressed. Returns what to drag, and the path of the
-- element to show as its picture, "" for the whole window. Returns nil if nothing can be dragged.
-- create_clipboard_data_source: returns what Ctrl+C copies when no text is selected, or nil.
-- find_accepted_media_type: returns the type in which it accepts the data, or nil. The second argument is true for data that is being
-- dragged. In that case, it's called again after each movement.
-- on_drag_over_changed(is_acceptable_data_over_window, is_any_data_over_window): called after each movement, and when the pointer leaves or
-- the data is dropped. Text that a text field of the window would take counts as nothing.
-- on_drop_or_paste: receives the data, and the position for a drop. Must call done() of the data offer after reading it.
--: DataTransferCallbacks = {
--:   on_drag_moved = Optional(Function({ List(String), Number, Number }, {})),
--:   find_draggable_content = Function({ List(String) }, { Optional(data_exchange.DataSource), Optional(String) }),
--:   create_clipboard_data_source = Function({}, { Optional(data_exchange.DataSource) }),
--:   find_accepted_media_type = Function({ data_exchange.DataOffer, Boolean }, { Optional(String) }),
--:   on_drag_over_changed = Function({ Boolean, Boolean }, {}),
--:   on_drop_or_paste = Function({ data_exchange.DataOffer, Optional(Number), Optional(Number) }, {}),
--: }
--: is_data_type(DataTransferCallbacks)
-- Something that covers the whole window, such as a magnifier.
-- uses_pointer: whether it handles the pointer instead of the window.
-- on_unhandled_key: receives each key press that nothing in the window has handled. Returns whether it used the key.
-- choose_cursor_shape: receives the shape that the window wants. Returns the one to show.
-- filter_event: receives each event before anything else. Returns the event for the window, or nil to drop it.
-- draw_over: receives the window's display list and the areas that have changed, in device pixels. Returns both for the result.
-- is_redraw_needed: whether it has to be drawn again although the window's display list is the same.
local WindowOverlay = {} --: is_interface(WindowOverlay)
WindowOverlay.uses_pointer = {} --: is_interface_field(WindowOverlay.uses_pointer, Boolean)
function WindowOverlay.on_unhandled_key(key_press)
	--: is(key_press, windows.KeyPressEvent)
	--: returns(Boolean)
end
function WindowOverlay.choose_cursor_shape(wanted_shape)
	--: is(wanted_shape, windows.MouseCursorShape)
	--: returns(windows.MouseCursorShape)
end
function WindowOverlay.filter_event(window_event)
	--: is(window_event, windows.WindowEvent)
	--: returns(Optional(windows.WindowEvent))
end
function WindowOverlay.draw_over(display_list, changed_areas)
	--: is(display_list, display_lists.DisplayList); is(changed_areas, List(regions.PixelBounds))
	--: returns(display_lists.DisplayList, List(regions.PixelBounds))
end
function WindowOverlay.is_redraw_needed()
	--: returns(Boolean)
end
--: local Box = controls.Box
--: DataSourceCallback = Function({ data_exchange.DataSource }, { data_exchange.DataSource })
--: PendingUseCallbacks = { callbacks = List(Function({ windows.Window }, {})) }
-- What an extension can use of its window. Positions are in logical pixels, and element paths are listed from the inside out.
-- get_pixels_per_unit_at: returns get_pixels_per_unit() of the element at this point in device pixels, or nil if none has this function.
-- find_element_box, list_element_boxes: find elements whose path matches: the outermost one, or all.
-- copy_text: copies to the "clipboard" or the "primary" selection, and reports clipboard copies to the clipboard history.
-- set_cursor_shape: sets the shape of the pointer until it moves.
-- get_draw_count: how often the window was drawn. get_display_list: what the window shows, or nil before it was drawn.
-- start_drag: starts dragging, with a small picture of the whole window.
-- set_overlay: shows an overlay instead of the current one. nil removes it.
-- paste_data_offer: does the same as Ctrl+V, but with this data. Returns whether anything accepted it.
-- get_cursor_shape: returns the shape that the window wants.
-- dispatch_event: handles an event as if it had come from the desktop. Actions for which the desktop requires a real press, such as moving
-- the window, don't work.
--: WindowContext = {
--:   get_pixels_per_unit_at = Function({ Number, Number }, { Optional(Number) }), window = windows.Window, ui = element_tree.UI, input = input_handlers.Input,
--:   now_ms = Function({}, { Number }), list_element_paths_at = Function({ Number, Number }, { List(String) }),
--:   find_element_box = Function({ Function({ String }, { Boolean }) }, { Optional(Box) }),
--:   list_element_boxes = Function({ Function({ String }, { Boolean }) }, { List(Box) }), copy_text = Function({ data_exchange.SelectionName, String }, {}),
--:   set_cursor_shape = Function({ windows.MouseCursorShape }, {}), get_draw_count = Function({}, { Number }), get_display_list = Function({}, { Optional(display_lists.DisplayList) }),
--:   start_drag = Function({ data_exchange.DataSource, Optional(popups.Popup) }, { Boolean }), set_overlay = Function({ Optional(WindowOverlay) }, {}),
--:   has_pointer_overlay = Function({}, { Boolean }), paste_data_offer = Function({ data_exchange.DataOffer }, { Boolean }),
--:   get_cursor_shape = Function({}, { windows.MouseCursorShape }), dispatch_event = Function({ windows.WindowEvent }, {}),
--: }
-- Something that is added to a window from outside of its content, such as a menu around the pointer.
-- list_faded_areas: the areas where the content is fainter (ui.window_fade).
-- hide: called when the window shows other content. Nothing of the extension may be visible until draw_if_changed() is called again.
-- handle_event: receives each event before anything else. Returns whether the event was for the extension.
-- on_unhandled_event: receives each key press and button press that nothing else has handled.
-- draw_if_changed, is_drawn, get_ms_until_next_event: as in ui.attached_popup.
-- get_focused_text_field: returns the extension's text field that receives the keys, the position of its text, and the popup that contains
-- it.
-- list_backdrop_areas: where popups cover the window, and how the content there is changed.
local WindowExtension = {} --: is_interface(WindowExtension)
WindowExtension.list_faded_areas = {} --: is_interface_field(WindowExtension.list_faded_areas, Optional(Function({}, { List(window_fade.FadedArea) })))
WindowExtension.hide = {} --: is_interface_field(WindowExtension.hide, Optional(Function({}, {})))
function WindowExtension.handle_event(window_event)
	--: is(window_event, windows.WindowEvent)
	--: returns(Boolean)
end
function WindowExtension.on_unhandled_event(window_event)
	--: is(window_event, windows.WindowEvent)
	--: returns()
end
function WindowExtension.draw_if_changed()
	--: returns()
end
function WindowExtension.is_drawn()
	--: returns(Boolean)
end
function WindowExtension.get_ms_until_next_event()
	--: returns(Optional(Number))
end
function WindowExtension.close()
	--: returns()
end
function WindowExtension.get_focused_text_field()
	--: returns(Optional(text_fields.Field), Number, Number, Optional(popups.Popup))
end
WindowExtension.list_backdrop_areas = {} --: is_interface_field(WindowExtension.list_backdrop_areas, Optional(Function({}, { List(backdrop_renderer.BackdropArea) })))
--: InitialSize = { width = Number, height = Number }
-- wrap_in_frame(element, close, title): adds a title bar, for compositors that don't draw one. A press on an element with the role "title
-- bar" moves the window.
-- wrap_in_border(element, window_state): adds what separates an undecorated window from the windows behind it (ui.window_border). nil:
-- nothing is needed.
-- get_blur_corner_radius_px(window_state): returns the corner radius of the area behind the window that is to be blurred, or nil for no
-- blur.
-- on_focus_lost: called when the user switches to another window, which is a good time to save. on_events_handled: called after the user
-- did something in the window. on_closed: called when the window is gone. It receives the reason if the connection to the compositor was
-- lost.
-- closes_on_press_outside_window: as far as the system can tell when a button or finger is pressed outside of it (window.window's
--   should_request_close_on_press_outside_window). It's the first content's that counts.
-- log: receives errors.
-- compute_size(max_width, max_height): returns the preferred size in logical pixels. nil: the window gets the usual size. The arguments are
-- the space on the screen, nil if it isn't known. It's called again after each change, and the window gets the new size if it's different.
-- That ends when the user resizes the window, unless get_aspect_ratio is set. It also doesn't happen if the window started with a different
-- size.
-- initial_size: the size at the start, regardless of compute_size(). In logical pixels.
-- session: as in window.window.
-- get_aspect_ratio: returns the ratio of width to height to keep while the user resizes the window, or nil for any. The desktop can still
-- choose another size, such as for a maximized window.
-- receives_keys_before_focus: keys that the user presses in other windows before this one has the focus are meant for it.
-- is_undecorated: only show the root element, without a frame or a background. prefers_floating: as in window.window.
--: UiWindowOptions = {
--:   receives_keys_before_focus = Optional(Boolean), create_extension = Optional(Function({ WindowContext }, { WindowExtension })),
--:   compute_size = Optional(Function({ Optional(Number), Optional(Number) }, { Number, Number })), initial_size = Optional(InitialSize),
--:   session = Optional(windows.WindowSession), get_aspect_ratio = Optional(Function({}, { Optional(Number) })), min_width = Optional(Number),
--:   min_height = Optional(Number), is_undecorated = Optional(Boolean),
--:   wrap_in_border = Optional(window_borders.WrapInBorderFunction),
--:   get_blur_corner_radius_px = Optional(Function({ window_borders.UndecoratedWindowState }, { Optional(Number) })), prefers_floating = Optional(Boolean),
--:   closes_on_press_outside_window = Optional(Boolean),
--:   menu = Optional(WindowMenu), data_transfer_callbacks = Optional(DataTransferCallbacks), title = String, user_preferences = elements.UserPreferences, ui_state = persistent_state.UiState,
--:   create_root_element = Function({ String }, { elements.Element }),
--:   wrap_in_frame = Function({ elements.Element, Function({}, {}), String }, { elements.Element }), on_focus_lost = Function({}, {}),
--:   on_events_handled = Optional(Function({}, {})), on_closed = Function({ Optional(String) }, {}), log = Function({ String }, {}),
--: }
--: is_data_type(UiWindowOptions)

-- In logical pixels.
local WHEEL_STEP_PX = 108
-- The maximum size of the picture that is shown while dragging, in logical pixels.
local MAX_DRAG_PICTURE_SIZE_PX = 160
-- How close to its edge a window without a frame of the compositor can be resized.
local RESIZE_EDGE_PX = 6
-- Two presses on the title bar within this time and distance are a double click.
local DOUBLE_CLICK_INTERVAL_MS, DOUBLE_CLICK_DISTANCE_PX = 400, 8
-- How long to wait until a window has the keyboard focus and can read the clipboard.
local CLIPBOARD_FOCUS_TIMEOUT_MS = 1000
local BUTTONS = { "left", "middle", "right" }
--: is(BUTTONS, List(String))

local RESIZE_EDGES = { n = "n", ne = "ne", e = "e", se = "se", s = "s", sw = "sw", w = "w", nw = "nw" }
local RESIZE_CURSOR_SHAPES = { n = "n_resize", ne = "ne_resize", e = "e_resize", se = "se_resize", s = "s_resize", sw = "sw_resize", w = "w_resize", nw = "nw_resize" }
--: is(RESIZE_EDGES, Map(String, windows.ResizeEdge)); is(RESIZE_CURSOR_SHAPES, Map(String, windows.MouseCursorShape))

-- Returns the edge or corner at x, y, or nil if the point isn't at the edge.
local function find_resize_edge(x, y, width, height)
	--: is(x, Number)
	--: is(y, Number)
	--: is(width, Number)
	--: is(height, Number)
	--: returns(Optional(windows.ResizeEdge))
	return RESIZE_EDGES[(y < RESIZE_EDGE_PX and "n" or y >= height - RESIZE_EDGE_PX and "s" or "") .. (x < RESIZE_EDGE_PX and "w" or x >= width - RESIZE_EDGE_PX and "e" or "")]
end

-- Returns a picture of a part of a display list, reduced to at most MAX_DRAG_PICTURE_SIZE_PX in each direction.
local function create_drag_picture(display_list, x, y, width, height)
	--: is(display_list, display_lists.DisplayList)
	--: is(x, Number)
	--: is(y, Number)
	--: is(width, Number)
	--: is(height, Number)
	--: returns(Optional(windows.DragIcon))
	if width <= 0 or height <= 0 then return nil end
	local scale = 1 / max(1, width / MAX_DRAG_PICTURE_SIZE_PX, height / MAX_DRAG_PICTURE_SIZE_PX)
	local scaled_list = display_lists.new()
	scaled_list:group(display_list, { clip_rect = { x = x, y = y, width = width, height = height }, transform = { a = scale, b = 0, c = 0, d = scale, e = -x * scale, f = -y * scale } })
	return { width = ceil(width * scale), height = ceil(height * scale), display_list = scaled_list }
end

-- Returns the state of a text field in the format in which window.window passes it to input methods.
local function text_input_from_field(input)
	--: is(input, text_editors.InputMethodContext)
	--: returns(windows.FocusedTextField)
	local rect = input.caret_rectangle
	return { text = input.text, cursor_byte = input.cursor_byte, anchor_byte = input.anchor_byte, caret_rect = { x = rect.x, y = rect.y, width = rect.width, height = rect.height },
		is_multiline = input.multiline, purpose = input.purpose }
end

-- A clipboard read that waits until the window has the keyboard focus, because Wayland doesn't reveal the clipboard before.
--: PendingClipboardRead = { callback = data_exchange.DataOfferCallback, deadline_ms = Number }
-- How the window was when its content was replaced. pointer_x, pointer_y: in device pixels. nil if the pointer wasn't over the window.
--: WindowInputState = { has_keyboard = Boolean, pointer_x = Optional(Number), pointer_y = Optional(Number) }
-- What stays the same when a window shows other content.
-- options: those of the current content. content_count: the number of contents, of which one is shown.
-- is_closing: the desktop or the user is closing the window with all of its contents.
-- placement: where the desktop last said the window is. nil if it hasn't.
-- opens_behind: a content that is being opened replaces a hidden one, so it must not change the window.
--: SharedWindow = {
--:   opens_behind = Optional(Boolean),
--:   window = windows.Window,
--:   options = UiWindowOptions,
--:   input_state = WindowInputState,
--:   content_count = Number,
--:   is_closing = Boolean,
--:   placement = Optional(saved_positions.WindowPlacement),
--: }
-- A new window that receives the keys of the other windows until it has the focus or the time is up.
--: NewWindowAwaitingFocus = { window_content = WindowContent, deadline_ms = Number }
-- One of the contents of a window.
-- hidden_contents: the other contents of the same window. options: those of this content.
-- on_hidden: called when the window shows other content. on_shown: called when the window shows this content again.
-- can_wait_for_events: returns whether there is nothing left to draw.
--: WindowContent = {
--:   hidden_contents = Optional(List(WindowContent)), options = UiWindowOptions, on_hidden = Function({}, {}), on_shown = Function({ WindowInputState }, {}), is_closed = Boolean,
--:   shared_window = SharedWindow, get_input_state = Function({}, { WindowInputState }), window_context = Optional(WindowContext), ui = element_tree.UI, window = windows.Window,
--:   read_clipboard = Function({ data_exchange.DataOfferCallback }, {}), draw_if_changed = Function({}, {}),
--:   handle_events = Function({ List(windows.WindowEvent), Function({ windows.WindowEvent }, { Boolean }) }, { Boolean }),
--:   can_wait_for_events = Function({}, { Boolean }), on_closed = Function({}, {}), close = Function({}, {}), set_title = Function({ String }, {}),
--:   get_ms_until_next_event = Function({}, { Optional(Number) }),
--: }
-- What the code that opened a window can do with it. After replace(), the previous handle doesn't affect the window anymore.
-- add_content: opens further content in the same window and shows it. The previous content stays, hidden. Returns nil and an error message
-- if that fails.
-- show_content: shows this content of the window. is_content_shown: returns whether it's the one that is shown.
-- replace: closes this content and opens other content in its place. If the window has no other content, it gets the size that
-- `initial_size` or `compute_size` specifies. If the content isn't shown, the window keeps showing the current one. Returns nil and an
-- error message if the window was closed, or if this content was already replaced.
-- close: closes this content, and the window if it has no other content. Otherwise, the window shows another one.
-- switch_to_window, move_and_resize, get_size, discard_saved_position: as in window.window.
-- request_activation: moves the window in front of the others, if the desktop allows it, on behalf of the window that was used last.
-- allow_next_window_activation: lets the next window that opens or comes forward do so on behalf of this one, even if this one is closed
-- first.
-- set_window_role: turns the window into one with another role and keeps its content. Returns whether that is possible, and an error
-- message if it isn't.
-- set_title: also changes the title in the frame.
-- set_clipboard: copies to the clipboard.
-- read_clipboard: passes the content of the clipboard to the callback, or nil if it's empty, as soon as the window has the keyboard focus.
-- If it doesn't get the focus soon, the callback isn't called.
--: WindowContentHandle = {
--:   add_content = Function({ UiWindowOptions }, { Optional(WindowContentHandle), Optional(String) }), show_content = Function({}, {}),
--:   is_content_shown = Function({}, { Boolean }),
--:   replace = Function({ UiWindowOptions }, { Optional(WindowContentHandle), Optional(String) }), close = Function({}, {}),
--:   switch_to_window = Function({}, {}), move_and_resize = Function({ windows.WindowRectCallback, Function({}, {}) }, {}),
--:   get_size = Function({}, { Number, Number }), discard_saved_position = Function({}, {}), request_activation = Function({}, {}),
--:   allow_next_window_activation = Function({}, {}), set_window_role = Function({ window_roles.WindowRole }, { Boolean, Optional(String) }),
--:   set_title = Function({ String }, {}), set_clipboard = Function({ data_exchange.DataSource }, {}),
--:   read_clipboard = Function({ data_exchange.DataOfferCallback }, {}),
--: }

-- All copies to the clipboard must use this function, so that they are reported. Selected text ("primary") isn't reported.
local function set_data_source(window, on_data_copied, selection_name, data_source)
	--: is(window, windows.Window); is(on_data_copied, Optional(DataSourceCallback)); is(selection_name, data_exchange.SelectionName); is(data_source, data_exchange.DataSource)
	--: returns()
	window:set_data_source(selection_name, on_data_copied and selection_name == "clipboard" and on_data_copied(data_source) or data_source)
end

-- existing_window: the window in which the content opens. nil opens a new window.
local function open_content(system, options, window_role, on_data_copied, pending_use_callbacks, existing_window)
	--: is(existing_window, Optional(SharedWindow))
	--: is(pending_use_callbacks, PendingUseCallbacks)
	--: is(on_data_copied, Optional(DataSourceCallback))
	--: is(system, WindowSystem)
	--: is(options, UiWindowOptions)
	--: is(window_role, Optional(window_roles.WindowRole))
	--: returns(Optional(WindowContent), Optional(String))
	local first_width, first_height = 720, 640
	--: is(first_width, Number)
	--: is(first_height, Number)
	-- The last arguments of compute_size().
	local available_width, available_height = nil, nil --: is(available_width, Optional(Number)); is(available_height, Optional(Number))
	local compute_size = options.compute_size
	-- The edge that the user is dragging, "" for a corner and for a resize by the desktop.
	local dragged_edge = ""
	local shared_window = existing_window
	local function constrain_to_aspect_ratio(width, height)
		--: is(width, Number); is(height, Number)
		--: returns(Number, Number)
		-- The size belongs to the window and not to one of its contents.
		if shared_window and shared_window.content_count > 1 then return width, height end
		local shown_options = shared_window and shared_window.options or options
		local aspect_ratio = shown_options.get_aspect_ratio and shown_options.get_aspect_ratio()
		if not aspect_ratio then return width, height end
		if dragged_edge == "e" or dragged_edge == "w" then return width, max(1, floor(width / aspect_ratio + 0.5)) end
		if dragged_edge == "n" or dragged_edge == "s" then return max(1, floor(height * aspect_ratio + 0.5)), height end
		if width / height > aspect_ratio then return max(1, floor(height * aspect_ratio + 0.5)), height end
		return width, max(1, floor(width / aspect_ratio + 0.5))
	end
	local session = options.session
	local opened_window, open_error = existing_window and existing_window.window, nil --: is(opened_window, Optional(windows.Window)); is(open_error, Optional(String))
	local is_behind = existing_window ~= nil and existing_window.opens_behind == true
	if existing_window then
		if not is_behind then existing_window.options = options end
		first_width, first_height = existing_window.window:get_unconstrained_size()
	else opened_window, open_error = system.open_window({ title = options.title, width = first_width, height = first_height, min_width = options.min_width or 320, min_height = options.min_height or 240,
		compute_initial_size = compute_size and function(width, height)
			first_width, first_height = compute_size(width, height)
			available_width, available_height = width, height
			local initial_size = options.initial_size
			if initial_size then return initial_size.width, initial_size.height end
			return first_width, first_height
		end or nil, session = session and { initial_position = session.initial_position, desktop_session_id = session.desktop_session_id, saved_placement = session.saved_placement, on_session_id_received = function(id)
			local current_session = shared_window and shared_window.options.session or session
			current_session.on_session_id_received(id)
		end, on_placement_changed = function(placement)
			local current_session = shared_window and shared_window.options.session or session
			if shared_window then shared_window.placement = placement end
			current_session.on_placement_changed(placement)
		end, on_placement_restored = function(workspace)
			local current_session = shared_window and shared_window.options.session or session
			current_session.on_placement_restored(workspace)
		end } or nil, constrain_size = options.get_aspect_ratio and constrain_to_aspect_ratio or nil, is_undecorated_and_transparent = options.is_undecorated, prefers_floating = options.prefers_floating,
			should_request_close_on_press_outside_window = options.closes_on_press_outside_window }, window_role) end
	if not opened_window then return nil, open_error end
	local window, is_open, frame_tracker, title = opened_window, true, change_tracking.create_change_log(), options.title
	--: is(window, windows.Window)
	local window_state = shared_window or { window = window, options = options, input_state = { has_keyboard = false }, content_count = 0, is_closing = false, placement = nil --[=[ not heard yet ]=] } --: is(window_state, SharedWindow)
	-- The position belongs to the window, which may have moved while it showed other content.
	local function report_placement()
		--: returns()
		local placement, current_session = window_state.placement, options.session
		if placement and current_session then current_session.on_placement_changed(placement) end
	end
	shared_window = window_state
	window_state.content_count = window_state.content_count + 1
	if existing_window and not is_behind then window:set_title(title) end
	local function close() is_open = false end
	-- Whether the window shows this content.
	local is_front = not is_behind
	-- Returns whether the window draws its own corners: it doesn't touch anything, and the desktop doesn't draw a border with corners
	-- around it.
	local function get_window_state()
		--: returns(window_borders.UndecoratedWindowState)
		-- A window that is pinned in order to report presses outside of it has no border from the desktop either, and touches nothing.
		local is_pinned_to_close_on_press_outside_window = options.closes_on_press_outside_window and window.window_role.discriminator == "pinned"
		return { can_blur = window.can_blur,
			draws_own_corners = is_pinned_to_close_on_press_outside_window or window.uses_client_side_decorations and not window.is_size_determined_by_desktop,
			has_no_desktop_border = is_pinned_to_close_on_press_outside_window or window.uses_client_side_decorations }
	end
	local function create_root_element(path)
		--: is(path, String)
		frame_tracker:record_read("")
		local wrap_in_border = options.is_undecorated and options.wrap_in_border
		if wrap_in_border then
			local program = elements.create_part("program", options.create_root_element)
			program.key = nil
			return wrap_in_border(program, get_window_state())
		end
		if window.uses_client_side_decorations and not options.is_undecorated then
			local program = elements.create_part("program", options.create_root_element)
			program.key = nil
			return options.wrap_in_frame(program, close, title)
		end
		return options.create_root_element(path)
	end
	local data_transfer_callbacks = options.data_transfer_callbacks
	local extension = nil --: is(extension, Optional(WindowExtension))
	local ui = element_tree.new({ should_focus_first_element = true, user_preferences = options.user_preferences, ui_state = options.ui_state, create_root_element = create_root_element,
		width = window.device_width / window.scale, height = window.device_height / window.scale, scale = window.scale })
	-- is_overlay_new: the overlay was added, replaced or removed since the window was last drawn.
	local overlay, is_overlay_new = nil, false --: is(overlay, Optional(WindowOverlay)); is(is_overlay_new, Boolean)
	-- What the window last showed, without the overlay.
	local display_list = nil
	--: is(display_list, Optional(display_lists.DisplayList))
	local input = input_handlers.new(ui, system.now_ms, {
		set_text = function(selection_name, text) set_data_source(window, on_data_copied, selection_name, data_exchange.create_text_source(text)) end,
		read_text = function(selection_name, callback) window:read_clipboard_text(selection_name, callback) end,
		set_data_source = function(selection_name, data_source) set_data_source(window, on_data_copied, selection_name, data_source) end,
		get_data_offer = function(selection_name) return window:get_data_offer(selection_name) end,
	}, data_transfer_callbacks and function(dragged_content)
		--: is(dragged_content, input_handlers.DraggedContent)
		if dragged_content.text then return window:start_drag(data_exchange.create_text_source(dragged_content.text), nil) end
		local data_source, path = data_transfer_callbacks.find_draggable_content(dragged_content.element_paths)
		if not data_source then return false end
		local node = path and path ~= "" and ui.tree_state.nodes_by_path[path]
		local x, y, width, height = 0, 0, ui.width, ui.height
		if node then x, y, width, height = element_tree.compute_visible_box(node) end
		return window:start_drag(data_source, display_list and create_drag_picture(display_list, x, y, width, height) or nil)
	end or nil)
	local function list_element_paths_at(x, y)
		--: is(x, Number)
		--: is(y, Number)
		--: returns(List(String))
		local paths = {} --: is(paths, List(String))
		for i, node in ipairs(input:list_nodes_at(x, y)) do paths[i] = node.path end
		return paths
	end
	local menu = nil
	--: is(menu, Optional(menu_popups.MenuPopup))
	local function close_menu()
		if menu then menu:close() end
		menu = nil
	end
	-- x, y: in device pixels.
	local function open_menu(x, y)
		--: is(x, Number)
		--: is(y, Number)
		--: returns()
		local window_menu = options.menu
		if not window_menu then return end
		close_menu()
		local error_message
		menu, error_message = menu_popups.open({ window = window, user_preferences = options.user_preferences, now_ms = system.now_ms, style_sheet = window_menu.style_sheet, accessible_name = title,
			list_items = window_menu.list_items, anchor_rect = { x = x, y = y, width = 1, height = 1 } })
		if error_message then options.log(error_message) end
	end
	-- The last result of compute_size(), and the size that the window got for it.
	local wanted_width, wanted_height, given_width, given_height = first_width, first_height, first_width, first_height
	if existing_window and compute_size then
		available_width, available_height = window:get_available_size()
		wanted_width, wanted_height = compute_size(available_width, available_height)
	end
	local has_keyboard, pending_reads = false, {} --: is(pending_reads, List(PendingClipboardRead))
	local function read_clipboard(callback)
		--: is(callback, data_exchange.DataOfferCallback)
		--: returns()
		if has_keyboard then return callback(window:get_data_offer("clipboard")) end
		local clipboard_read = { callback = callback, deadline_ms = system.now_ms() + CLIPBOARD_FOCUS_TIMEOUT_MS } --: is(clipboard_read, PendingClipboardRead)
		pending_reads[#pending_reads + 1] = clipboard_read
	end
	-- Limits a size so that the window stays on the screen when it grows. The position of the window isn't known. Assume that it opened in
	-- the middle of the screen, because most desktops do that, and that it grows to the right and downward.
	local function limit_to_screen(wanted_size, available_size, first_size)
		--: is(wanted_size, Number); is(available_size, Optional(Number)); is(first_size, Number)
		--: returns(Number)
		return available_size and min(wanted_size, max(first_size, floor((available_size + first_size) / 2))) or wanted_size
	end
	local function resize()
		if not compute_size or window_state.content_count > 1 then return end
		-- Only content changes the size, not a move to another screen.
		local width, height = compute_size(available_width, available_height)
		if width == wanted_width and height == wanted_height then return end
		available_width, available_height = window:get_available_size()
		width, height = compute_size(available_width, available_height)
		local computed_width, computed_height = width, height
		if not options.get_aspect_ratio then width, height = limit_to_screen(width, available_width, first_width), limit_to_screen(height, available_height, first_height) end
		local current_width, current_height = window:get_unconstrained_size()
		local is_followed = options.get_aspect_ratio ~= nil or math.abs(current_width - given_width) < 1 and math.abs(current_height - given_height) < 1
		-- A tiled window keeps its size.
		if is_followed and window:resize(width, height) then ui:resize(window.device_width / window.scale, window.device_height / window.scale, window.scale) end
		wanted_width, wanted_height, given_width, given_height = computed_width, computed_height, width, height
	end
	-- Returns whether a key concerns the whole window and not the element with the focus.
	local function key_for_all(key_event)
		--: is(key_event, windows.KeyPressEvent)
		--: returns(Boolean)
		if not data_transfer_callbacks or key_event.is_alt_pressed or key_event.is_super_pressed or not (key_event.is_ctrl_pressed or key_event.is_shift_pressed) then return false end
		local field = input:get_focused_text_field()
		if key_event.is_ctrl_pressed and (key_event.key_name == "c" and not key_event.is_shift_pressed or key_event.key_name == "insert") then
			if field and field.edited_text:selected_text() then return false end
			local offered = data_transfer_callbacks.create_clipboard_data_source()
			if offered then set_data_source(window, on_data_copied, "clipboard", offered) end
			return offered ~= nil
		elseif key_event.is_ctrl_pressed and key_event.key_name == "v" or key_event.is_shift_pressed and not key_event.is_ctrl_pressed and key_event.key_name == "insert" then
			local data_offer = window:get_data_offer("clipboard")
			if not data_offer or field and data_exchange.find_text_type(data_offer.media_types) or not data_transfer_callbacks.find_accepted_media_type(data_offer, false) then return false end
			data_transfer_callbacks.on_drop_or_paste(data_offer)
			return true
		end
		return false
	end
	local function dragged(drag_event)
		--: is(drag_event, windows.DataDragEvent)
		if not data_transfer_callbacks or drag_event.popup then return drag_event.drag_phase == "drop" and drag_event.data_offer.finish_reading() end
		if drag_event.drag_phase == "leave" then
			input:end_drag_over()
			return data_transfer_callbacks.on_drag_over_changed(false, false)
		end
		local x, y, on_drag_moved = drag_event.x / window.scale, drag_event.y / window.scale, data_transfer_callbacks.on_drag_moved
		if on_drag_moved then on_drag_moved(list_element_paths_at(x, y), x, y) end
		local accepted_media_type = data_transfer_callbacks.find_accepted_media_type(drag_event.data_offer, true)
		-- Text fields accept text but not files, even if the files are also offered as text.
		local text = (not accepted_media_type or accepted_media_type == data_exchange.find_text_type(drag_event.data_offer.media_types)) and input:drag_over(x, y, drag_event.data_offer) or nil
		if text then
			data_transfer_callbacks.on_drag_over_changed(false, false)
			if drag_event.drag_phase == "drop" then return input:drop_data_offer(x, y, drag_event.data_offer) end
			return drag_event.data_offer.set_accepted_type(text)
		end
		input:end_drag_over()
		if drag_event.drag_phase == "drop" then
			data_transfer_callbacks.on_drag_over_changed(false, false)
			if accepted_media_type then return data_transfer_callbacks.on_drop_or_paste(drag_event.data_offer, x, y) end
			return drag_event.data_offer.finish_reading()
		end
		drag_event.data_offer.set_accepted_type(accepted_media_type)
		data_transfer_callbacks.on_drag_over_changed(accepted_media_type ~= nil, true)
	end
	-- has_pointer: the pointer is in this window and not in one of its popups (ui.attached_popup), which set the shape themselves.
	local cursor_shape, has_pointer = nil, false --: is(cursor_shape, Optional(windows.MouseCursorShape))
	local pointer_x, pointer_y = 0, 0
	-- Called after drawing, because the positions of elements are only known then.
	local function update_cursor_shape()
		if not has_pointer then return end
		local edge = (window.uses_client_side_decorations or window.needs_client_side_resize_edges) and not window.is_maximized and find_resize_edge(input.x, input.y, ui.width, ui.height)
		local wanted_shape = edge and RESIZE_CURSOR_SHAPES[edge] or input:get_cursor_shape()
		local current_overlay = overlay
		if current_overlay then wanted_shape = current_overlay.choose_cursor_shape(wanted_shape) end
		if wanted_shape ~= cursor_shape then
			cursor_shape = wanted_shape
			window:set_cursor_shape(wanted_shape)
		end
	end
	local last_title_press = nil --: is(last_title_press, Optional({ x = Number, y = Number, time = Number }))
	local function handle_button(button_event)
		--: is(button_event, windows.PointerButtonEvent)
		--: returns()
		local x, y, button_name = button_event.x / window.scale, button_event.y / window.scale, BUTTONS[button_event.button]
		if not button_name then return end
		if (window.uses_client_side_decorations or window.needs_client_side_resize_edges) and button_event.is_pressed then
			local edge = button_name == "left" and not window.is_maximized and find_resize_edge(x, y, ui.width, ui.height)
			if edge then
				dragged_edge = #edge == 1 and edge or ""
				return window:begin_resize(edge, options.get_aspect_ratio and options.get_aspect_ratio() or nil)
			end
			local node = input:list_nodes_at(x, y)[1]
			local control = node and node.element.control
			if control and control.role == "title bar" then
				local previous_press = last_title_press
				last_title_press = nil
				if button_name == "right" then return window:show_window_menu(button_event.x, button_event.y) end
				if button_name ~= "left" then return end
				if previous_press and (button_event.time_ms - previous_press.time) % 2 ^ 32 < DOUBLE_CLICK_INTERVAL_MS and math.abs(x - previous_press.x) + math.abs(y - previous_press.y) < DOUBLE_CLICK_DISTANCE_PX then return window:toggle_maximized() end
				last_title_press = { x = x, y = y, time = button_event.time_ms }
				window:begin_move()
				return
			end
		end
		if button_event.is_pressed then
			local is_menu_open = input:press_button(x, y, button_name, { device = "mouse", is_shift_pressed = button_event.is_shift_pressed, is_ctrl_pressed = button_event.is_ctrl_pressed, is_alt_pressed = button_event.is_alt_pressed, time_ms = button_event.time_ms })
			if button_name == "right" and not is_menu_open then
				open_menu(button_event.x, button_event.y)
				if extension then extension.on_unhandled_event(button_event) end
			end
		else input:release_button(x, y, button_name) end
	end
	local function handle_event(event)
		--: is(event, windows.WindowEvent)
		--: returns()
		local filtering_overlay = overlay
		if filtering_overlay then
			local remaining_event = filtering_overlay.filter_event(event)
			if not remaining_event then return update_cursor_shape() end
			event = remaining_event
		end
		-- Several events can arrive between two frames. Which element has the focus depends on the previous event and not on what was last
		-- drawn.
		local is_typed = event.discriminator == "key" or event.discriminator == "ime"
		local use_callbacks = pending_use_callbacks.callbacks
		local is_use = event.discriminator == "key" or event.discriminator == "pointer_button" and event.is_pressed
		if is_use and #use_callbacks > 0 then
			pending_use_callbacks.callbacks = {}
			for _, callback in ipairs(use_callbacks) do callback(window) end
		end
		if is_typed then ui:update() end
		if event.discriminator == "pointer_button" then
			if event.is_pressed and not event.popup then input:hide_focus_indicator() end
		else
			-- Only a press shows that the user has gone back to using the pointer.
		end
		if extension and extension.handle_event(event) then return end
		if menu and menu:handle_event(event) then
			if menu and menu.is_closed then close_menu() end
		elseif event.discriminator == "close" then
			is_open, window_state.is_closing = false, true
		elseif event.discriminator == "drag" then
			dragged(event)
		elseif event.discriminator == "resize" then
			ui:resize(window.device_width / window.scale, window.device_height / window.scale, window.scale)
		elseif event.discriminator == "decoration" then
			frame_tracker:record_change("")
		elseif event.discriminator == "focus" then
			ui:set_active(event.is_window_focused)
			has_keyboard = event.is_window_focused
			if has_keyboard then
				local due_reads = pending_reads
				pending_reads = {}
				for _, clipboard_read in ipairs(due_reads) do if system.now_ms() < clipboard_read.deadline_ms then clipboard_read.callback(window:get_data_offer("clipboard")) end end
			end
			if not event.is_window_focused then options.on_focus_lost() end
		elseif event.discriminator == "pointer_move" then
			-- While the desktop handles the pointer for resizing, the window doesn't receive its events.
			dragged_edge = ""
			has_pointer, pointer_x, pointer_y = true, event.x, event.y
			input:move_pointer(event.x / window.scale, event.y / window.scale)
			update_cursor_shape()
		elseif event.discriminator == "pointer_leave" then
			has_pointer = false
			input:leave_window()
		elseif event.discriminator == "pointer_button" then
			handle_button(event)
		elseif event.discriminator == "scroll" then
			local steps, across, pressed = event.steps_y, event.steps_x, window:get_pressed_modifiers()
			local shift, ctrl = pressed.is_shift_pressed, pressed.is_ctrl_pressed
			local dx, dy = across and across * WHEEL_STEP_PX or event.delta_x / window.scale, steps and steps * WHEEL_STEP_PX or event.delta_y / window.scale
			-- As in browsers, Shift makes the wheel scroll sideways.
			if shift and dx == 0 then dx, dy = dy, 0 end
			input:scroll_wheel(event.x / window.scale, event.y / window.scale, dy, dx, ctrl)
		elseif event.discriminator == "key" then
			local key = { key_name = event.key_name, text = event.text, is_shift_pressed = event.is_shift_pressed, is_ctrl_pressed = event.is_ctrl_pressed, is_alt_pressed = event.is_alt_pressed, is_super_pressed = event.is_super_pressed, is_repeat = event.is_repeat or false, time_ms = event.time_ms }
			--: is(key, controls.Key)
			if not input:does_focused_element_capture_key(key) and key_for_all(event) then return end
			local is_taken = input:press_key(key)
			if not is_taken and (event.key_name == "menu" or event.key_name == "f10" and event.is_shift_pressed) and not key.is_repeat then open_menu(window.device_width / 2, window.device_height / 2) end
			local current_overlay = overlay
			if not is_taken and not (current_overlay and current_overlay.on_unhandled_key(event)) and extension then extension.on_unhandled_event(event) end
		elseif event.discriminator == "ime" then
			local field = input:get_focused_text_field()
			if field then
				text_field_renderer.get_editor(field):handle_input_method_update(event)
				local committed, preedit = event.committed_text, event.preedit
				if committed and committed ~= "" and (not preedit or preedit.text == "") then field:apply_typed_text_replacers() end
				field:record_change()
			end
		else
			-- A frame may be drawn again, or a resize follows.
		end
	end
	local draw_count, backdrops, are_backdrops_new, fade = 0, backdrop_renderer.new(), false, window_fade.new()
	local function is_stale()
		--: returns(Boolean)
		local current_overlay = overlay
		return ui.tree_state.is_redraw_needed or display_list ~= nil and (is_overlay_new or are_backdrops_new or current_overlay ~= nil and current_overlay.is_redraw_needed())
	end
	local function draw_if_changed()
		if menu and menu.is_closed then close_menu() end
		if menu then menu:draw_if_changed() end
		if extension then extension.draw_if_changed() end
		resize()
		ui:update()
		local get_aspect_ratio = options.get_aspect_ratio
		if get_aspect_ratio then window:set_aspect_ratio_lock(window_state.content_count == 1 and get_aspect_ratio() ~= nil) end
		local get_blur_corner_radius_px = options.get_blur_corner_radius_px
		if get_blur_corner_radius_px then
			local corner_radius = get_blur_corner_radius_px(get_window_state())
			-- The blur takes effect with the next frame.
			if window:set_background_blur(corner_radius and { { x = 0, y = 0, width = ui.width, height = ui.height, corner_radius_px = corner_radius } } or {}) then ui.tree_state.is_redraw_needed = true end
		end
		local list_backdrop_areas = extension and extension.list_backdrop_areas
		if list_backdrop_areas and backdrops:update_areas(list_backdrop_areas()) then are_backdrops_new = true end
		local list_faded_areas = extension and extension.list_faded_areas
		if list_faded_areas and fade:set_faded_areas(list_faded_areas()) then are_backdrops_new = true end
		if is_stale() and window:can_draw_frame() then
			local drawn_list, changed_areas = display_list, {}
			--: is(drawn_list, Optional(display_lists.DisplayList)); is(changed_areas, List(regions.PixelBounds))
			if ui.tree_state.is_redraw_needed then
				local new_list, new_areas = ui:create_frame()
				if new_list then drawn_list, changed_areas = new_list, new_areas end
			end
			if drawn_list then
				display_list = drawn_list
				local current_overlay = overlay
				if is_overlay_new then changed_areas, is_overlay_new = { { 0, 0, window.device_width, window.device_height } }, false end
				if current_overlay then drawn_list, changed_areas = current_overlay.draw_over(drawn_list, changed_areas) end
				drawn_list, changed_areas = backdrops:wrap(drawn_list, changed_areas, window.device_width / window.scale, window.device_height / window.scale, window.scale)
				drawn_list, changed_areas = fade:apply_to_display_list(drawn_list, changed_areas, window.device_width / window.scale, window.device_height / window.scale, window.scale)
				are_backdrops_new = false
				window:present_frame(drawn_list, changed_areas)
				draw_count = draw_count + 1
				-- A different element may be under the pointer now.
				input:update_hover()
				update_cursor_shape()
			end
		end
		for _, message in ipairs(ui:take_errors()) do options.log(message) end
		local field, x, y = input:get_focused_text_field()
		local popup = nil --: is(popup, Optional(popups.Popup))
		if extension then
			local other_field, field_x, field_y, field_popup = extension.get_focused_text_field()
			if other_field then field, x, y, popup = other_field, field_x, field_y, field_popup end
		end
		local text_input_state = field and field.edited_text.can_change and text_input_from_field(text_field_renderer.get_editor(field):get_text_input_state(x * window.scale, y * window.scale, window.scale)) or nil
		if text_input_state then text_input_state.popup = popup end
		-- A field that was just created has no position until it's drawn. Report it then.
		if not text_input_state or math.abs(text_input_state.caret_rect.x) < math.huge and math.abs(text_input_state.caret_rect.y) < math.huge then window:set_focused_text_field(text_input_state) end
	end
	local window_content = { options = options, on_hidden = function() end, on_shown = function() end, is_closed = false, shared_window = window_state, get_input_state = function() return { has_keyboard = has_keyboard, pointer_x = has_pointer and pointer_x or nil, pointer_y = has_pointer and pointer_y or nil } end, ui = ui, window = window, read_clipboard = read_clipboard, draw_if_changed = draw_if_changed, close = close, set_title = function(new_title)
			if new_title == title then return end
			title = new_title
			if is_front then window:set_title(new_title) end
			frame_tracker:record_change("")
		end, get_ms_until_next_event = function()
			local menu_ms, extension_ms = menu and menu:get_ms_until_next_event(), extension and extension.get_ms_until_next_event()
			return menu_ms and extension_ms and min(menu_ms, extension_ms) or menu_ms or extension_ms
		end, on_closed = function()
			close_menu()
			if extension then extension.close() end
			options.on_closed(window.disconnect_reason)
			ui:close()
		end,
		-- goes_on(event): returns whether something else has handled the event.
		handle_events = function(events, goes_on)
			for _, event in ipairs(events) do if not goes_on(event) then handle_event(event) end end
			if #events > 0 and options.on_events_handled then options.on_events_handled() end
			return is_open
		end,
		-- An event announces the next frame, which draws the changes from hovering.
		can_wait_for_events = function() return not (is_stale() and window:can_draw_frame()) and (not menu or menu:is_drawn()) and (not extension or extension.is_drawn()) end }
	--: is(window_content, WindowContent)
	local window_context = { window = window, ui = ui, input = input, now_ms = system.now_ms, list_element_paths_at = list_element_paths_at, get_pixels_per_unit_at = function(x, y)
			for _, node in ipairs(input:list_nodes_at(x, y)) do
				local control = node.element.control
				if control and control.get_pixels_per_unit then return control.get_pixels_per_unit() end
			end
			return nil
		end, find_element_box = function(is_it)
			local best = nil --: is(best, Optional(String))
			for path in pairs(ui.tree_state.nodes_by_path) do if (not best or #path < #best) and is_it(path) then best = path end end
			local node = best and ui.tree_state.nodes_by_path[best]
			if not node then return nil end
			local x, y, width, height = element_tree.compute_visible_box(node)
			return { x = x, y = y, width = width, height = height }
		end, list_element_boxes = function(is_it)
			local boxes = {} --: is(boxes, List(Box))
			for path, node in pairs(ui.tree_state.nodes_by_path) do
				if not is_it(path) then continue end
				local x, y, width, height = element_tree.compute_visible_box(node)
				boxes[#boxes + 1] = { x = x, y = y, width = width, height = height }
			end
			return boxes
		end, copy_text = function(selection_name, text) set_data_source(window, on_data_copied, selection_name, data_exchange.create_text_source(text)) end, set_cursor_shape = function(wanted)
			if wanted == cursor_shape then return end
			cursor_shape = wanted
			window:set_cursor_shape(wanted)
		end, get_draw_count = function() return draw_count end, get_display_list = function() return display_list end, start_drag = function(offered, popup)
			return window:start_drag(offered, display_list and create_drag_picture(display_list, 0, 0, ui.width, ui.height) or nil, popup)
		end, set_overlay = function(new_overlay) overlay, is_overlay_new = new_overlay, true end, has_pointer_overlay = function() return overlay ~= nil and overlay.uses_pointer end, paste_data_offer = function(data_offer)
			if input:paste_data_offer(data_offer) then return true end
			if not data_transfer_callbacks or not data_transfer_callbacks.find_accepted_media_type(data_offer, false) then return false end
			data_transfer_callbacks.on_drop_or_paste(data_offer)
			return true
		end, get_cursor_shape = function() return cursor_shape or "default" end, dispatch_event = function(event)
			handle_event(event)
			if options.on_events_handled then options.on_events_handled() end
		end }
	--: is(window_context, WindowContext)
	window_content.window_context = window_context
	local create_extension = options.create_extension
	if create_extension then extension = create_extension(window_context) end
	local function restore_input_state(previous_input_state)
		--: is(previous_input_state, WindowInputState)
		--: returns()
		if previous_input_state.has_keyboard then handle_event({ discriminator = "focus", is_window_focused = true }) end
		local x, y = previous_input_state.pointer_x, previous_input_state.pointer_y
		if x and y then handle_event({ discriminator = "pointer_move", x = x, y = y }) end
	end
	window_content.on_hidden = function()
		if has_keyboard then handle_event({ discriminator = "focus", is_window_focused = false }) end
		if has_pointer then handle_event({ discriminator = "pointer_leave" }) end
		close_menu()
		local hide = extension and extension.hide
		if hide then hide() end
		is_front = false
	end
	window_content.on_shown = function(previous_input_state)
		is_front, window_state.options = true, options
		report_placement()
		window:set_title(title)
		-- The size of the window may have changed while it showed other content.
		ui:resize(window.device_width / window.scale, window.device_height / window.scale, window.scale)
		ui.tree_state.is_redraw_needed, is_overlay_new, cursor_shape = true, true, nil
		restore_input_state(previous_input_state)
	end
	if existing_window and not is_behind then restore_input_state(existing_window.input_state) end
	return window_content, nil
end

-- How long to wait until the desktop gives a new window the focus. After that, keys go to the window where they are pressed.
local NEW_WINDOW_FOCUS_TIMEOUT_MS = 1000
-- Memory is freed after IDLE_COLLECTION_DELAY_MS without events. If there is no such pause for MAX_COLLECTION_INTERVAL_MS, for example
-- while a film is playing, it's freed between frames, in steps of at most COLLECTION_STEP_MS.
local IDLE_COLLECTION_DELAY_MS, MAX_COLLECTION_INTERVAL_MS, COLLECTION_STEP_MS = 400, 10000, 3
-- How long after closing a window its memory is freed a second time.
local SECOND_COLLECTION_DELAY_MS = 2000

local Windows = {}
Windows.__index = Windows

-- on_data_copied: receives everything that is copied in any of the windows, such as for a clipboard history. Returns what to put on the
-- clipboard.
-- screen_reader: nil if there is no accessibility bus.
function M.new(system, screen_reader, on_data_copied)
	--: is(system, WindowSystem)
	--: is(on_data_copied, Optional(DataSourceCallback))
	--: is(screen_reader, Optional(atspi.AtspiServer))
	--: returns(Windows)
	local window_contents = {}
	--: is(window_contents, List(WindowContent))
	local pending_use_callbacks = { callbacks = {} } --: is(pending_use_callbacks, PendingUseCallbacks)
	local self = setmetatable({ system = system, reader = screen_reader, on_data_copied = on_data_copied, pending_use_callbacks = pending_use_callbacks, window_contents = window_contents, last_used_window = nil, activation_token = nil, new_window_awaiting_focus = nil, are_all_closed = false }, Windows)
	--: is(self.new_window_awaiting_focus, Optional(NewWindowAwaitingFocus))
	return self
end

-- Returns why this desktop can't show windows with a role, or nil if it can.
function Windows:find_window_role_error(window_role)
	--: is(window_role, window_roles.WindowRole)
	--: returns(Optional(String))
	local window_content = self.window_contents[1]
	if window_content then return window_content.window:find_role_error(window_role) end
	local find_window_role_error = self.system.find_window_role_error
	if find_window_role_error then return find_window_role_error(window_role) end
	return window_role.discriminator == "pinned" and "here are only ordinary windows" or nil
end

-- Copies the fields that belong to the content and not to the window, so that the content can be shown again later.
local function copy_content(window_content)
	--: is(window_content, WindowContent)
	--: returns(WindowContent)
	return { options = window_content.options, on_hidden = window_content.on_hidden, on_shown = window_content.on_shown, is_closed = false, shared_window = window_content.shared_window, get_input_state = window_content.get_input_state, window_context = window_content.window_context, ui = window_content.ui, window = window_content.window, read_clipboard = window_content.read_clipboard, draw_if_changed = window_content.draw_if_changed, handle_events = window_content.handle_events,
		can_wait_for_events = window_content.can_wait_for_events, on_closed = window_content.on_closed, close = window_content.close, set_title = window_content.set_title, get_ms_until_next_event = window_content.get_ms_until_next_event }
end

-- Shows a content in the window.
local function show_content(window_content, new_content)
	--: is(window_content, WindowContent); is(new_content, WindowContent)
	--: returns()
	window_content.options, window_content.on_hidden, window_content.on_shown = new_content.options, new_content.on_hidden, new_content.on_shown
	window_content.get_input_state, window_content.window_context, window_content.ui, window_content.read_clipboard, window_content.draw_if_changed, window_content.handle_events = new_content.get_input_state, new_content.window_context, new_content.ui, new_content.read_clipboard, new_content.draw_if_changed, new_content.handle_events
	window_content.can_wait_for_events, window_content.on_closed, window_content.close, window_content.set_title, window_content.get_ms_until_next_event = new_content.can_wait_for_events, new_content.on_closed, new_content.close, new_content.set_title, new_content.get_ms_until_next_event
end

-- own_content: the content that the handle is for. nil: the one that the window currently shows.
local function create_content_handle(self, window_content, title, own_content)
	--: is(self, Windows); is(window_content, WindowContent); is(title, String); is(own_content, Optional(WindowContent))
	--: returns(WindowContentHandle)
	local handled_content = own_content or window_content
	local ui, set_title, window = handled_content.ui, handled_content.set_title, window_content.window
	local function is_shown()
		--: returns(Boolean)
		return window_content.ui == ui
	end
	return { close = handled_content.close, switch_to_window = function() window:switch_to_window() end, move_and_resize = function(compute_rect, on_refused)
		-- The size belongs to the window and not to one of its contents.
		if is_shown() and window_content.shared_window.content_count == 1 then window:move_and_resize(compute_rect, on_refused) else on_refused() end
	end, get_size = function() return window:get_unconstrained_size() end, discard_saved_position = function() if is_shown() then window:discard_saved_position() end end, request_activation = function()
		local requesting_window = self.last_used_window or window
		local token = self.activation_token
		if not token and requesting_window ~= window then token = requesting_window:create_activation_token() end
		if token then window:request_activation(token) end
	end, allow_next_window_activation = function() self.activation_token = window:create_activation_token() end, set_window_role = function(window_role) return window:set_window_role(window_role) end, set_title = function(new_title)
		if not is_shown() then return end
		set_title(new_title)
		if self.reader then self.reader:set_window_title(ui, new_title) end
	end, set_clipboard = function(data_source) set_data_source(window, self.on_data_copied, "clipboard", data_source) end, read_clipboard = handled_content.read_clipboard, replace = function(new_options)
		if window_content.is_closed then return nil, "the window was closed" end
		if not is_shown() then
			-- The content isn't shown. Replace it among the hidden ones, and keep showing the current one.
			for i, hidden_content in ipairs(window_content.hidden_contents or {}) do
				if hidden_content.ui == ui then
					local native = window_content.shared_window
					native.opens_behind = true
					local new_content, error_message = open_content(self.system, new_options, nil, self.on_data_copied, self.pending_use_callbacks, native)
					native.opens_behind = nil
					if not new_content then return nil, error_message end
					new_content.on_hidden()
					local hidden_contents = window_content.hidden_contents
					if hidden_contents then hidden_contents[i] = new_content end
					local reader = self.reader
					if reader then
						reader:remove_window(ui)
						reader:add_window(new_content.ui, new_options.title)
					end
					hidden_content.is_closed = true
					hidden_content.on_closed()
					native.content_count = native.content_count - 1
					self.has_freed = true
					return create_content_handle(self, window_content, new_options.title, new_content), nil
				end
			end
			return nil, "something else is there by now"
		end
		window_content.shared_window.input_state = window_content.get_input_state()
		local on_closed = window_content.on_closed
		local new_content, error_message = open_content(self.system, new_options, nil, self.on_data_copied, self.pending_use_callbacks, window_content.shared_window)
		if not new_content then return nil, error_message end
		if self.reader then self.reader:remove_window(ui) end
		show_content(window_content, new_content)
		if self.reader then self.reader:add_window(new_content.ui, new_options.title) end
		on_closed()
		window_content.shared_window.content_count = window_content.shared_window.content_count - 1
		-- If the content is the only one in the window, it gets the size that it wants, as in a window of its own.
		local compute_size, initial_size = new_options.compute_size, new_options.initial_size
		if (compute_size or initial_size) and window_content.shared_window.content_count == 1 then
			local current_width, current_height = window:get_unconstrained_size()
			local width, height = current_width, current_height
			if initial_size then width, height = initial_size.width, initial_size.height elseif compute_size then width, height = compute_size(window:get_available_size()) end
			if width ~= current_width or height ~= current_height then window:move_and_resize(function() return { x = 0, y = 0, width = width, height = height } end, function() end) end
		end
		self.has_freed = true
		return create_content_handle(self, window_content, new_options.title, nil), nil
	end, add_content = function(new_options)
		if window_content.is_closed then return nil, "the window was closed" end
		local input_state = window_content.get_input_state()
		window_content.shared_window.input_state = input_state
		local previous_content = copy_content(window_content)
		local new_content, error_message = open_content(self.system, new_options, nil, self.on_data_copied, self.pending_use_callbacks, window_content.shared_window)
		if not new_content then
			window_content.shared_window.options = previous_content.options
			return nil, error_message
		end
		-- Do this after the new content is shown, so that the window always has something that receives the keys.
		previous_content.on_hidden()
		local hidden_contents = window_content.hidden_contents or {}
		hidden_contents[#hidden_contents + 1] = previous_content
		window_content.hidden_contents = hidden_contents
		show_content(window_content, new_content)
		-- The position belongs to the window, which may have moved before it had this content.
		local placement, session = window_content.shared_window.placement, new_options.session
		if placement and session then session.on_placement_changed(placement) end
		if self.reader then self.reader:add_window(new_content.ui, new_options.title) end
		return create_content_handle(self, window_content, new_options.title, nil), nil
	end, is_content_shown = is_shown, show_content = function()
		local hidden_contents = window_content.hidden_contents
		if window_content.is_closed or is_shown() or not hidden_contents then return end
		for i, hidden_content in ipairs(hidden_contents) do
			if hidden_content.ui == ui then
				local input_state, previous_content = window_content.get_input_state(), copy_content(window_content)
				previous_content.on_hidden()
				hidden_contents[i] = previous_content
				show_content(window_content, hidden_content)
				hidden_content.on_shown(input_state)
				return
			end
		end
	end }
end

-- Opens a window, also while run() is running. window_role: nil opens an ordinary window. Returns nil and an error message if that fails.
function Windows:open_window(options, window_role)
	--: is(options, UiWindowOptions)
	--: is(window_role, Optional(window_roles.WindowRole))
	--: returns(Optional(WindowContentHandle), Optional(String))
	if self.are_all_closed then return nil, "the app is ending" end
	local window_content, error_message = open_content(self.system, options, window_role, self.on_data_copied, self.pending_use_callbacks, nil)
	if not window_content then return nil, error_message end
	self.window_contents[#self.window_contents + 1] = window_content
	if options.receives_keys_before_focus then
		local awaiting = { window_content = window_content, deadline_ms = self.system.now_ms() + NEW_WINDOW_FOCUS_TIMEOUT_MS } --: is(awaiting, NewWindowAwaitingFocus)
		self.new_window_awaiting_focus = awaiting
	end
	if self.reader then self.reader:add_window(window_content.ui, options.title) end
	return create_content_handle(self, window_content, options.title, nil), nil
end

-- Activates the next window with a token that the desktop issued, for example to the program that started this one, instead of on behalf of
-- the window that was used last. Only applies until the next events are read.
function Windows:set_activation_token(token)
	--: is(token, String)
	--: returns()
	self.activation_token = token
end

-- Copies a text to the clipboard on behalf of the window that is being used.
function Windows:copy_text(text)
	--: is(text, String)
	--: returns()
	local last_used_window = self.last_used_window
	if last_used_window then set_data_source(last_used_window, self.on_data_copied, "clipboard", data_exchange.create_text_source(text)) end
end

-- Calls the callback once, before the next key or button press in any window is handled. Compositors only allow a window to set the
-- clipboard in response to one of these.
function Windows:run_at_next_use(callback)
	--: is(callback, Function({ windows.Window }, {}))
	--: returns()
	table.insert(self.pending_use_callbacks.callbacks, callback)
end

function Windows:clear_clipboard()
	--: returns()
	local last_used_window = self.last_used_window
	if not last_used_window then return end
	-- Only the owner of the clipboard can clear it.
	last_used_window:set_data_source("clipboard", data_exchange.create_text_source(""))
	last_used_window:clear_selection("clipboard")
end

-- Reports the position of each window again. Must be called before the program saves the positions for the last time.
function Windows:report_window_placements()
	--: returns()
	for _, window_content in ipairs(self.window_contents) do window_content.window:report_placement_change() end
end

-- Closes all windows as if the user did. No window can be opened after this, because something that is still loading could otherwise keep
-- the program running.
function Windows:close_all()
	--: returns()
	self.are_all_closed = true
	for _, window_content in ipairs(self.window_contents) do window_content.close() end
end

-- Returns the contexts of the current contents of all windows.
function Windows:list_window_contexts()
	--: returns(List(WindowContext))
	local window_contexts = {} --: is(window_contexts, List(WindowContext))
	for _, window_content in ipairs(self.window_contents) do
		local window_context = window_content.window_context
		if window_context then window_contexts[#window_contexts + 1] = window_context end
	end
	return window_contexts
end

-- Passes a key press to a new window that doesn't have the focus yet. Returns whether it did.
local function redirect_key_to_new_window(self, window_content, event)
	--: is(self, Windows)
	--: is(window_content, WindowContent)
	--: is(event, windows.WindowEvent)
	--: returns(Boolean)
	local awaiting_window = self.new_window_awaiting_focus
	if not awaiting_window then return false end
	if awaiting_window.window_content == window_content then
		local has_focus = false
		if event.discriminator == "focus" then has_focus = event.is_window_focused else
			-- Nothing else ends the wait.
		end
		if has_focus then self.new_window_awaiting_focus = nil end
		return false
	end
	if event.discriminator ~= "key" then return false end
	local window_context = awaiting_window.window_content.window_context
	if not window_context or self.system.now_ms() > awaiting_window.deadline_ms then
		self.new_window_awaiting_focus = nil
		return false
	end
	window_context.dispatch_event(event)
	return true
end

-- Returns whether there is a window. A window that is opened after run() has returned needs another call of run().
function Windows:has_open_windows()
	--: returns(Boolean)
	return #self.window_contents > 0
end

-- Frees memory before the next wait. Must be called when something large isn't needed anymore.
function Windows:request_memory_release()
	--: returns()
	self.has_freed = true
end

-- Handles events until the last window is closed.
function Windows:run()
	--: returns()
	-- last_collection_ms: when memory was last freed. is_clean: whether memory was freed since the last event.
	-- second_collection_ms: when to free memory a second time. The work that a closed window has started only ends at its next step and
	-- keeps its data until then.
	-- collect_garbage_step: frees memory in steps while there is nothing else to do.
	local collect_garbage_step = nil --: is(collect_garbage_step, Optional(Function({ Number }, { Boolean })))
	local was_window_closed, last_event_ms, last_collection_ms, is_clean, second_collection_ms = false, self.system.now_ms(), self.system.now_ms(), true, nil --: is(second_collection_ms, Optional(Number))
	while #self.window_contents > 0 do
		local ms_until_timer_by_index, frame_start_ms = {}, self.system.now_ms()
		--: is(ms_until_timer_by_index, Map(Number, Number))
		for i, window_content in ipairs(self.window_contents) do ms_until_timer_by_index[i] = window_content.ui:run_due_timers(frame_start_ms) end
		-- A change in one window can affect the others.
		for _, window_content in ipairs(self.window_contents) do window_content.draw_if_changed() end
		if self.reader then self.reader:report_changes() end
		-- Waiting for the events of one window also returns for those of the others, but not at the times when they have something to do.
		local max_wait_ms, now_ms = -1, self.system.now_ms()
		for i, window_content in ipairs(self.window_contents) do
			local next_poll_deadline_ms, ms_until_next_event = window_content.window:get_next_poll_deadline_ms(), ms_until_timer_by_index[i]
			local ms_until_content_event = window_content.get_ms_until_next_event()
			if ms_until_content_event then ms_until_next_event = min(ms_until_next_event or huge, ms_until_content_event) end
			if not window_content.can_wait_for_events() then max_wait_ms = 0 elseif next_poll_deadline_ms or ms_until_next_event then
				local remaining_ms = max(0, ceil(min(next_poll_deadline_ms and next_poll_deadline_ms - now_ms or huge, ms_until_next_event or huge)))
				max_wait_ms = max_wait_ms < 0 and remaining_ms or min(max_wait_ms, remaining_ms)
			end
		end
		local create_idle_garbage_collector = self.system.create_idle_garbage_collector
		if self.has_freed then self.has_freed, was_window_closed, is_clean = false, true, false end
		local collect_garbage_for_ms = self.system.collect_garbage_for_ms
		if collect_garbage_for_ms and not is_clean and now_ms - last_collection_ms >= MAX_COLLECTION_INTERVAL_MS and now_ms - last_event_ms < IDLE_COLLECTION_DELAY_MS and max_wait_ms ~= 0 then
			-- Use at most half of the remaining time, so that the next task isn't late.
			local start_ms = now_ms
			local is_finished = collect_garbage_for_ms(max_wait_ms < 0 and COLLECTION_STEP_MS or min(COLLECTION_STEP_MS, max_wait_ms / 2))
			now_ms = self.system.now_ms()
			if is_finished then last_collection_ms = now_ms end
			if max_wait_ms > 0 then max_wait_ms = max(0, ceil(max_wait_ms - (now_ms - start_ms))) end
		end
		-- This can take longer than a frame, so only do it during a pause.
		local collection_deadline_ms = second_collection_ms
		if not is_clean then collection_deadline_ms = last_event_ms + IDLE_COLLECTION_DELAY_MS end
		if max_wait_ms ~= 0 and create_idle_garbage_collector and collection_deadline_ms then
			local remaining_ms = max(0, ceil(collection_deadline_ms - now_ms))
			if remaining_ms == 0 then
				local is_second_collection_due = second_collection_ms ~= nil and now_ms >= second_collection_ms
				collect_garbage_step = create_idle_garbage_collector(was_window_closed or is_second_collection_due)
				if was_window_closed then second_collection_ms = now_ms + SECOND_COLLECTION_DELAY_MS elseif is_second_collection_due then second_collection_ms = nil end
				was_window_closed, last_collection_ms, is_clean = false, now_ms, true
			else max_wait_ms = max_wait_ms < 0 and remaining_ms or min(max_wait_ms, remaining_ms) end
		end
		if collect_garbage_step and max_wait_ms ~= 0 then
			if collect_garbage_step(COLLECTION_STEP_MS) then collect_garbage_step = nil else max_wait_ms = 0 end
		end
		-- The loop includes windows that are opened during it.
		local open_contents = {}
		--: is(open_contents, List(WindowContent))
		for i, window_content in ipairs(self.window_contents) do
			self.last_used_window, self.activation_token = window_content.window, nil
			local events = window_content.window:poll(i == 1 and max_wait_ms or 0)
			if #events > 0 then 
				last_event_ms = self.system.now_ms()
				if is_clean then last_collection_ms, is_clean = last_event_ms, false end
			end
			local handle_events, is_open = window_content.handle_events, true
			is_open = handle_events(events, function(event)
				-- An earlier event has changed the content of the window. The new content gets the remaining events.
				local new_window_context = window_content.handle_events ~= handle_events and window_content.window_context
				if new_window_context then
					new_window_context.dispatch_event(event)
					return true
				end
				return redirect_key_to_new_window(self, window_content, event)
			end)
			if window_content.handle_events ~= handle_events then is_open = window_content.handle_events({}, function() return true end) end
			local hidden_contents = window_content.hidden_contents
			if hidden_contents then
				local is_closing = window_content.shared_window.is_closing
				for j = #hidden_contents, 1, -1 do
					local hidden_content = hidden_contents[j]
					if hidden_content and (is_closing or not hidden_content.handle_events({}, function() return true end)) then
						table.remove(hidden_contents, j)
						if self.reader then self.reader:remove_window(hidden_content.ui) end
						hidden_content.is_closed = true
						hidden_content.on_closed()
						window_content.shared_window.content_count = window_content.shared_window.content_count - 1
						self.has_freed = true
					end
				end
				-- The current content was closed, so show another one.
				local next_content = not is_open and table.remove(hidden_contents)
				if next_content then
					local input_state, on_closed = window_content.get_input_state(), window_content.on_closed
					if self.reader then self.reader:remove_window(window_content.ui) end
					show_content(window_content, next_content)
					on_closed()
					window_content.shared_window.content_count = window_content.shared_window.content_count - 1
					next_content.on_shown(input_state)
					is_open, self.has_freed = true, true
				end
			end
			if is_open then
				open_contents[#open_contents + 1] = window_content
			else
				local awaiting_window = self.new_window_awaiting_focus
				if awaiting_window and awaiting_window.window_content == window_content then self.new_window_awaiting_focus = nil end
				if self.reader then self.reader:remove_window(window_content.ui) end
				window_content.is_closed = true
				window_content.on_closed()
				window_content.window:close()
				-- Don't keep a reference to the closed window, because that would keep all of its content in memory.
				self.last_used_window, was_window_closed, is_clean = nil, true, false
			end
		end
		self.window_contents = open_contents
	end
end

M.Windows = Windows

M.WindowSystem = WindowSystem
M.WindowOverlay = WindowOverlay
M.WindowExtension = WindowExtension

return M
