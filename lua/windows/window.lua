-- The windows of window.window on Windows.
local bit = require("bit")
local window_events = require("windows.window_events")
local monitor_lists = require("windows.monitors")
local input_methods = require("input.input_method")
local utf8 = require("unicode.utf8")
local native_windows = require("windows.native_window")
local data_exchanges = require("windows.data_exchange")
local saved_positions = require("window.saved_position")
local window_roles = require("window.window_role")
local popups = require("window.popup")
local popup_groups = require("windows.popup")
local display_lists = require("draw.display_list")
local region = require("draw.region")
local buffer_strings = require("windows.buffer_strings")
local data_exchange_interface = require("window.data_exchange")
local win = require("c.win")
local windows = require("window.window")
--: local windows_os_window_hiding = require("windows.window_hiding")

--: local NativeWindow = native_windows.NativeWindow
--: local NativeWindowSystem = native_windows.NativeWindowSystem
--: local Popup = popup_groups.Popup
--: local WindowRole = window_roles.WindowRole
--: local PinnedWindow = window_roles.PinnedWindow
--: local WindowOptions = windows.WindowOptions
--: local WindowEvent = windows.WindowEvent
--: local FocusedTextField = windows.FocusedTextField
--: local DragIcon = windows.DragIcon
--: local DataSource = data_exchange_interface.DataSource
--: local DataOffer = data_exchange_interface.DataOffer
--: local NativeWindowEvent = window_events.NativeWindowEvent
--: local Monitor = monitor_lists.Monitor
-- The events that the next poll returns, and the functions that it calls.
--: WindowQueue = { events = List(WindowEvent), callbacks = List(Function({}, {})) }

local M = {}
local Window = {}
Window.__index = Window

-- Three lines, which is Windows' default for one step of the wheel.
local WHEEL_STEP_LOGICAL_PX = 48
-- The largest part of the work area that a window gets if its size is computed by the program.
local MAX_WORK_AREA_FRACTION = 0.9
-- Windows needs no token to activate a window. It requires that this program was used last, or that the program that was used last has
-- called AllowSetForegroundWindow. https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setforegroundwindow
local ACTIVATION_TOKEN = "windows"
-- The delay between a move or a focus change and the check whether the placement has changed.
local POSITION_CHECK_DELAY_MS = 400
-- The desktop_name of saved placements. Their workspace is the id of a virtual desktop.
local DESKTOP_NAME = "Windows"
-- A new window can only be moved to another virtual desktop after Windows has registered it, which takes a moment.
local DESKTOP_RETRY_MS, DESKTOP_TIMEOUT_MS = 30, 1000

-- https://learn.microsoft.com/en-us/windows/win32/inputdev/virtual-key-codes
local KEY_NAMES = {
	[0x08] = "backspace", [0x09] = "tab", [0x0D] = "enter", [0x1B] = "escape", [0x20] = "space", [0x21] = "page_up", [0x22] = "page_down", [0x23] = "end", [0x24] = "home",
	[0x25] = "left", [0x26] = "up", [0x27] = "right", [0x28] = "down", [0x2D] = "insert", [0x2E] = "delete", [0x5D] = "menu",
}
for function_key_number = 1, 24 do KEY_NAMES[0x6F + function_key_number] = "f" .. function_key_number end

-- The edge codes of win_window_grab and win_window_keep_free.
local RESIZE_EDGE_CODES = { w = 1, e = 2, n = 3, nw = 4, ne = 5, s = 6, sw = 7, se = 8 }
local APPBAR_EDGE_CODES = { left = 1, top = 2, right = 3, bottom = 4 } --: is(APPBAR_EDGE_CODES, Map(String, Number))

-- Returns all monitors, and the reference monitor. window.saved_position needs one coordinate system of logical pixels for all monitors,
-- but on Windows each monitor has its own scale, so all are converted with the scale of the reference monitor.
local function list_monitor_geometries(reference_monitor, monitors)
	--: is(reference_monitor, Monitor); is(monitors, List(Monitor))
	--: returns(List(saved_positions.MonitorGeometry), Optional(saved_positions.MonitorGeometry))
	local geometries, reference_geometry, scale = {}, nil, reference_monitor.scale --: is(geometries, List(saved_positions.MonitorGeometry)); is(reference_geometry, Optional(saved_positions.MonitorGeometry))
	for monitor_index, monitor in ipairs(monitors) do
		local bounds, work_area = monitor.bounds, monitor.work_area
		local geometry = { name = monitor.name, monitor_description = monitor.monitor_description, x = bounds.x / scale, y = bounds.y / scale, width = bounds.width / scale, height = bounds.height / scale, work_area = { x = work_area.x / scale, y = work_area.y / scale, width = work_area.width / scale, height = work_area.height / scale }, is_active = monitor_index == 1 }
		--: is(geometry, saved_positions.MonitorGeometry)
		geometries[monitor_index] = geometry
		if monitor.name == reference_monitor.name then reference_geometry = geometry end
	end
	return geometries, reference_geometry
end

local function push_event(queue, event)
	--: is(queue, WindowQueue)
	--: is(event, WindowEvent)
	--: returns()
	queue.events[#queue.events + 1] = event
end

-- Returns the cursors by their MouseCursorShape. Shapes that are missing here are shown as an arrow.
local function create_cursor_codes(c)
	--: is(c, win.Library)
	--: returns(Map(String, Number))
	local cursor_codes = {
		context_menu = c.WIN_POINTER_ARROW, help = c.WIN_POINTER_HELP, pointer = c.WIN_POINTER_HAND, progress = c.WIN_POINTER_PROGRESS, wait = c.WIN_POINTER_WAIT, cell = c.WIN_POINTER_CROSS,
		crosshair = c.WIN_POINTER_CROSS, text = c.WIN_POINTER_TEXT, vertical_text = c.WIN_POINTER_TEXT, move = c.WIN_POINTER_MOVE, no_drop = c.WIN_POINTER_NOT_ALLOWED,
		not_allowed = c.WIN_POINTER_NOT_ALLOWED, grab = c.WIN_POINTER_HAND, grabbing = c.WIN_POINTER_HAND, e_resize = c.WIN_POINTER_LEFT_RIGHT, w_resize = c.WIN_POINTER_LEFT_RIGHT,
		ew_resize = c.WIN_POINTER_LEFT_RIGHT, col_resize = c.WIN_POINTER_LEFT_RIGHT, n_resize = c.WIN_POINTER_UP_DOWN, s_resize = c.WIN_POINTER_UP_DOWN, ns_resize = c.WIN_POINTER_UP_DOWN,
		row_resize = c.WIN_POINTER_UP_DOWN, nw_resize = c.WIN_POINTER_FALLING, se_resize = c.WIN_POINTER_FALLING, nwse_resize = c.WIN_POINTER_FALLING, ne_resize = c.WIN_POINTER_RISING,
		sw_resize = c.WIN_POINTER_RISING, nesw_resize = c.WIN_POINTER_RISING, all_scroll = c.WIN_POINTER_MOVE,
	}
	--: is(cursor_codes, Map(String, Number))
	return cursor_codes
end

-- Returns why Windows doesn't support this role, or nil.
function M.find_role_error(system, window_role)
	--: is(system, NativeWindowSystem); is(window_role, WindowRole)
	--: returns(Optional(String))
	if window_role.discriminator == "pinned" and window_role.keyboard_focus_mode == "all" then return "Windows doesn't let a window keep the keyboard while another one is clicked" end
	return window_roles.find_validation_error(window_role)
end

-- Opens a window. requested_role: nil means an ordinary window. Returns nil and an error message if it can't be opened.
function M.open(system, options, requested_role)
	--: is(system, NativeWindowSystem); is(options, WindowOptions); is(requested_role, Optional(WindowRole))
	--: returns(Optional(Window), Optional(String))
	local window_role = requested_role or window_roles.ORDINARY --: is(window_role, WindowRole)
	local role_error = M.find_role_error(system, window_role)
	if role_error then return nil, role_error end
	local queue = { events = {}, callbacks = {} } --: is(queue, WindowQueue)
	local function schedule(callback)
		--: is(callback, Function({}, {}))
		queue.callbacks[#queue.callbacks + 1] = callback
	end
	--: is(schedule, data_exchanges.ScheduleCallback)
	local touch_flags = options.should_report_touch_events and system.c.WIN_FINGERS or 0
	local function ignore_popup(_)
		--: is(_, Popup)
	end
	-- The functions are replaced below, where self exists.
	local popup_listener = { on_popup_opened = ignore_popup, on_popup_resized = ignore_popup, on_popup_closed = ignore_popup, on_popup_dismissed = ignore_popup }
	--: is(popup_listener, popup_groups.PopupListener)
	local popup_group = popup_groups(system, touch_flags, popup_listener, schedule)
	-- logical_width, logical_height: The size in the normal state, also while the window is maximized.
	-- placement: The last known placement; nil for a window that was never placed.
	-- pending_desktop: The virtual desktop that the window is to be moved to. It's hidden until then.
	-- check_position: The function that schedule_position_check has passed to the event loop.
	-- focused_window_number: Of the native window with the keyboard focus, which can be a popup.
	-- icon_window: Shows the icon of a drag that this window has started.
	-- is_composing: Whether an input method has text that isn't committed yet.
	-- applied_monitor_layout: The describe_monitor_layout() for which a pinned window was positioned.
	-- last_monitor: The monitor that a pinned window was on last.
	local self = setmetatable({ system = system, options = options, queue = queue, schedule = schedule, touch_flags = touch_flags, cursor_codes = create_cursor_codes(system.c), window_role = window_role, title = options.title, native_window = nil, popups = popup_group,
		device_width = options.width, device_height = options.height, scale = 1, logical_width = options.width, logical_height = options.height, uses_client_side_decorations = options.is_undecorated_and_transparent or false, needs_client_side_resize_edges = false, lacks_key_release_events = true, is_size_determined_by_desktop = false, can_blur = false, is_maximized = false, placement = options.session and options.session.saved_placement, pending_desktop = nil, check_position = nil, is_waiting_for_screen = false, disconnect_reason = nil, cursor_code = system.c.WIN_POINTER_ARROW,
		is_focused = false, focused_window_number = nil, focused_text_field = nil, is_composing = false, icon_window = nil, applied_monitor_layout = nil, last_monitor = nil, input_region = nil, has_initial_size = false, is_aspect_ratio_locked = false, is_closed = false, tag = nil, pending_gaps = nil, pointer_origin = nil, hideable_window = nil, is_hidden_by_hide_all = false }, Window)
	--: is(self.hideable_window, Optional(windows_os_window_hiding.WindowsOsHideableWindow))
	--: is(self.tag, Optional(String)); is(self.pending_gaps, Optional(windows.PinnedWindowOrigin)); is(self.pointer_origin, Optional(windows.PinnedWindowOrigin))
	--: is(self.native_window, Optional(NativeWindow)); is(self.focused_window_number, Optional(Number)); is(self.focused_text_field, Optional(FocusedTextField)); is(self.icon_window, Optional(NativeWindow)); is(self.disconnect_reason, Optional(String))
	--: is(self.applied_monitor_layout, Optional(String)); is(self.last_monitor, Optional(Monitor)); is(self.placement, Optional(saved_positions.WindowPlacement)); is(self.pending_desktop, Optional(String)); is(self.check_position, Optional(Function({}, {}))); is(self.input_region, Optional(List(display_lists.LogicalRect)))
	function popup_listener.on_popup_opened(popup)
		--: is(popup, Popup)
		system.c.win_window_pointer(popup.native_window.win_window, self.cursor_code)
		system.window_events.set_event_handler(popup.native_window.window_number, function(event) self:handle_native_event(event, popup.native_window, popup) end)
		-- While another program is active, this one isn't told of presses outside of its windows, so the popup couldn't be dismissed.
		if popup.has_grab and not self.is_focused then system.c.win_window_take_keyboard(popup.native_window.win_window) end
	end
	function popup_listener.on_popup_resized(popup)
		--: is(popup, Popup)
		push_event(queue, { discriminator = "resize", device_width = popup.device_width, device_height = popup.device_height, popup = popup })
	end
	function popup_listener.on_popup_closed(popup)
		--: is(popup, Popup)
		if self.focused_window_number == popup.native_window.window_number then self.focused_window_number = nil end
	end
	function popup_listener.on_popup_dismissed(popup)
		--: is(popup, Popup)
		push_event(queue, { discriminator = "popup_closed", popup = popup })
	end
	local compute_initial_size = options.compute_initial_size
	if compute_initial_size then self.logical_width, self.logical_height = compute_initial_size(self:get_available_size()) end
	local error_message = self:create_role_window()
	if error_message then return nil, error_message end
	system.monitor_change_handlers[self] = function() self:handle_monitors_changed() end
	-- The window for searching, which can show hidden windows again, is never hidden, and so isn't the one to give the keyboard back to.
	if not options.should_request_close_on_press_outside_window then
		local hideable_window = { set_hidden_by_hide_all = function(is_hidden) self:set_hidden_by_hide_all(is_hidden) end,
			focus_after_showing = function() self:focus_after_showing() end } --: is(hideable_window, windows_os_window_hiding.WindowsOsHideableWindow)
		self.hideable_window = hideable_window
		system.window_hiding.add_hideable_window(hideable_window)
	end
	return self, nil
end

-- Position and size -------------------------------------------------------------------

-- Creates the native window for window_role, unless a pinned window has to wait for its monitor. Returns an error message, or nil.
function Window:create_role_window()
	--: returns(Optional(String))
	local window_role, system, options = self.window_role, self.system, self.options
	local c = system.c
	local window_flags = self.touch_flags + (options.is_undecorated_and_transparent and c.WIN_CLEAR or 0)
	if window_role.discriminator == "ordinary" then window_flags = window_flags + (options.is_undecorated_and_transparent and 0 or c.WIN_FRAMED)
	else
		self.is_waiting_for_screen = not self:find_monitor_for_role(window_role)
		if self.is_waiting_for_screen then return nil end
		window_flags = window_flags + c.WIN_PINNED + ((window_role.level == "above windows" or window_role.level == "above all") and c.WIN_TOPMOST or c.WIN_BOTTOM)
			+ (window_role.keyboard_focus_mode == "never" and c.WIN_NO_KEYBOARD or 0)
	end
	local native_window, error_message = native_windows(system, window_flags, nil, self.title)
	if not native_window then return error_message or "no window" end
	self.native_window, self.popups.root_window, self.applied_monitor_layout = native_window, native_window, nil
	-- A hidden window that gets a new native window stays hidden.
	if self.is_hidden_by_hide_all then c.win_window_set_hidden_by_program(native_window.win_window, 1) end
	self.tag = window_role.discriminator == "ordinary" and tostring(native_window.window_number) or nil
	system.window_events.set_event_handler(native_window.window_number, function(event) self:handle_native_event(event, native_window, nil) end)
	c.win_window_pointer(native_window.win_window, self.cursor_code)
	if window_role.discriminator == "ordinary" then
		local compute_initial_size = options.compute_initial_size
		if compute_initial_size and not self.has_initial_size then self.logical_width, self.logical_height = compute_initial_size(self:get_available_size()) end
		self.has_initial_size = true
		if not self:restore_position() then
			self:resize_within_work_area(self.logical_width, self.logical_height)
			self:move_into_work_area()
		end
		self:apply_min_size()
	else self:apply_pinned_position(window_role) end
	self:update_size(true)
	self:apply_input_region()
	local focused_text_field = self.focused_text_field
	if focused_text_field then self:set_focused_text_field(focused_text_field) end
	return nil
end

-- Moves a new window to its saved placement. Returns false if there is none that fits the monitors.
function Window:restore_position()
	--: returns(Boolean)
	local native_window, placement, monitors = self.native_window, self.placement, self.system.monitors.list_monitors()
	local first_monitor = monitors[1]
	if not native_window or not placement or not first_monitor then return false end
	local geometries = list_monitor_geometries(first_monitor, monitors)
	local target_geometry, target_monitor = saved_positions.find_screen(placement, geometries), first_monitor
	for _, monitor in ipairs(monitors) do if target_geometry and monitor.name == target_geometry.name then target_monitor = monitor end end
	local target_geometries, own_geometry = list_monitor_geometries(target_monitor, monitors)
	if not own_geometry then return false end
	local target_box, scale = saved_positions.compute_target_box(placement, target_geometries, own_geometry), target_monitor.scale
	-- If the first call moves the window to a monitor with another scale, Windows changes its size. The second call corrects that.
	for _ = 1, 2 do native_window:move_and_resize(target_box.x * scale, target_box.y * scale, target_box.width * scale, target_box.height * scale) end
	native_window:refresh_geometry()
	local desktop_id = saved_positions.adapt_to_desktop(placement, DESKTOP_NAME).workspace
	if desktop_id and self.system.c.win_window_hide(native_window.win_window, 1) then self.pending_desktop = desktop_id end
	return true
end

-- Moves the window to its virtual desktop as soon as Windows has registered it, and shows it. Windows stays on the current desktop; if
-- that's another one, calls on_placement_restored.
function Window:move_to_pending_desktop()
	--: returns()
	local desktop_id, system = self.pending_desktop, self.system
	if not desktop_id then return end
	self.pending_desktop = nil
	local c, timeout_at_ms = system.c, system.now_ms() + DESKTOP_TIMEOUT_MS
	local read_buffer_text = buffer_strings(c, system.memory).read_buffer_text
	local function try_to_move()
		local native_window, session = self.native_window, self.options.session
		if not native_window or self.is_closed then return end
		local current_desktop_id = read_buffer_text(function(buffer) return c.win_window_desktop(native_window.win_window, buffer) end)
		if not current_desktop_id and system.now_ms() < timeout_at_ms then return system.event_loop.schedule(try_to_move, system.now_ms() + DESKTOP_RETRY_MS) end
		-- If that desktop doesn't exist anymore, the window stays on the current one.
		if current_desktop_id and current_desktop_id ~= desktop_id then c.win_window_to_desktop(native_window.win_window, desktop_id) end
		c.win_window_hide(native_window.win_window, 0)
		if session and c.win_window_is_on_desktop(native_window.win_window) == 0 then
			local desktop_number = c.win_desktop_number(desktop_id)
			session.on_placement_restored(desktop_number > 0 and ("%d"):format(desktop_number) or "?")
		end
		self:schedule_position_check()
	end
	try_to_move()
end

-- Is also called on focus changes, because Windows doesn't report that a window was moved to another virtual desktop.
function Window:schedule_position_check()
	--: returns()
	if not self.options.session or self.pending_desktop then return end
	local check_position = self.check_position or function() self:report_placement_change() end
	self.check_position = check_position
	self.system.event_loop.schedule(check_position, self.system.now_ms() + POSITION_CHECK_DELAY_MS)
end

-- Calls on_placement_changed if the window has another placement now.
function Window:report_placement_change()
	--: returns()
	local native_window, session, monitor_list, c = self.native_window, self.options.session, self.system.monitors, self.system.c
	if not native_window or not session or self.is_closed or self.pending_desktop or self.window_role.discriminator ~= "ordinary" then return end
	native_window:refresh_geometry()
	local monitor = monitor_list.find_nearest_monitor(native_window.x + native_window.width / 2, native_window.y + native_window.height / 2)
	-- Only the normal state has a position worth saving.
	if not monitor or native_window.show_state ~= "normal" then return end
	local geometries, own_geometry = list_monitor_geometries(monitor, monitor_list.list_monitors())
	if not own_geometry then return end
	local desktop_id = buffer_strings(c, self.system.memory).read_buffer_text(function(buffer) return c.win_window_desktop(native_window.win_window, buffer) end)
	local box = { x = native_window.x / monitor.scale, y = native_window.y / monitor.scale, width = native_window.width / monitor.scale, height = native_window.height / monitor.scale } --: is(box, display_lists.LogicalRect)
	local placement = saved_positions.placement_from_box(box, geometries, own_geometry, { desktop_name = DESKTOP_NAME, workspace = desktop_id, is_floating = true, is_sticky = false })
	if saved_positions.is_same_placement(placement, self.placement) then return end
	self.placement = placement
	session.on_placement_changed(placement)
end

function Window:apply_min_size()
	--: returns()
	local native_window, options = self.native_window, self.options
	if native_window and self.window_role.discriminator == "ordinary" then
		self.system.c.win_window_least(native_window.win_window, math.ceil((options.min_width or 0) * native_window.scale), math.ceil((options.min_height or 0) * native_window.scale))
	end
end

-- For ordinary windows.
function Window:resize_within_work_area(logical_width, logical_height)
	--: is(logical_width, Number); is(logical_height, Number)
	--: returns()
	local native_window = self.native_window
	if not native_window then return end
	local width, height = logical_width * native_window.scale, logical_height * native_window.scale
	local monitor = self.system.monitors.find_nearest_monitor(native_window.x + native_window.width / 2, native_window.y + native_window.height / 2)
	if monitor then width, height = math.min(width, monitor.work_area.width - (native_window.outer_width - native_window.width)), math.min(height, monitor.work_area.height - (native_window.outer_height - native_window.height)) end
	native_window:move_and_resize(native_window.x, native_window.y, width, height)
end

-- Windows has chosen the position of a new window before the window got its size, so a part may be outside of the work area.
function Window:move_into_work_area()
	--: returns()
	local native_window = self.native_window
	if not native_window then return end
	native_window:refresh_geometry()
	local monitor = self.system.monitors.find_nearest_monitor(native_window.x + native_window.width / 2, native_window.y + native_window.height / 2)
	if not monitor or self.placement then return end
	-- The bottom border is as thick as the side borders. It can't be computed from the heights, because these also include the title bar.
	local work_area, border_width = monitor.work_area, (native_window.outer_width - native_window.width) / 2
	local x, y = math.max(work_area.x, math.min(native_window.x, work_area.x + work_area.width - native_window.width - border_width)), math.max(work_area.y, math.min(native_window.y, work_area.y + work_area.height - native_window.height - border_width))
	if x ~= native_window.x or y ~= native_window.y then native_window:move_and_resize(x, y, native_window.width, native_window.height) end
end

function Window:get_available_size()
	--: returns(Optional(Number), Optional(Number))
	local native_window = self.native_window
	local monitor = native_window and self.system.monitors.find_nearest_monitor(native_window.x + native_window.width / 2, native_window.y + native_window.height / 2) or self.system.monitors.list_monitors()[1]
	if not monitor then return nil, nil end
	return math.floor(monitor.work_area.width / monitor.scale * MAX_WORK_AREA_FRACTION), math.floor(monitor.work_area.height / monitor.scale * MAX_WORK_AREA_FRACTION)
end

-- windows.popup fits popups into the work area of one monitor.
function Window:get_available_popup_size(_)
	--: is(_, Boolean)
	--: returns(Optional(Number), Optional(Number))
	return self:get_available_size()
end

-- Windows also switches to the virtual desktop of the window.
function Window:switch_to_window()
	--: returns()
	-- Taking the keyboard doesn't bring back a window that "Hide all windows" hid.
	if self.is_hidden_by_hide_all then self:set_hidden_by_hide_all(false) end
	local native_window = self.native_window
	if native_window then self.system.c.win_window_take_keyboard(native_window.win_window) end
end

function Window:set_hidden_by_hide_all(is_hidden)
	--: is(is_hidden, Boolean)
	--: returns()
	-- Showing leaves alone a window that opened while the others were hidden.
	if is_hidden == self.is_hidden_by_hide_all then return end
	self.is_hidden_by_hide_all = is_hidden
	local native_window = self.native_window
	if not native_window then return end
	if is_hidden then self.popups:close_all(true) end
	self.system.c.win_window_set_hidden_by_program(native_window.win_window, is_hidden and 1 or 0)
end

function Window:focus_after_showing()
	--: returns()
	local native_window = self.native_window
	-- Taking the keyboard would bring a minimized window back.
	if native_window and native_window.show_state ~= "minimized" then self:switch_to_window() end
end

-- Takes effect with the next frame.
function Window:set_pinned_gaps(gap_left, gap_top)
	--: is(gap_left, Number); is(gap_top, Number)
	--: returns()
	local gaps = { left = gap_left, top = gap_top } --: is(gaps, windows.PinnedWindowOrigin)
	self.pending_gaps = gaps
end

-- Must be called before the frame is presented: win_window_shift moves the window together with its next frame.
function Window:apply_pinned_gaps()
	--: returns()
	local pending_gaps, window_role, native_window = self.pending_gaps, self.window_role, self.native_window
	self.pending_gaps = nil
	if not pending_gaps or not native_window or window_role.discriminator == "ordinary" then return end
	local monitor, old_gaps = self:find_monitor_for_role(window_role), window_role.gaps
	if not monitor or old_gaps and old_gaps.left == pending_gaps.left and old_gaps.top == pending_gaps.top then return end
	-- apply_pinned_position uses the gaps when monitors or app bars change.
	self.window_role = { discriminator = "pinned", level = window_role.level, edges = window_role.edges, gaps = { top = pending_gaps.top, right = old_gaps and old_gaps.right or 0, bottom = old_gaps and old_gaps.bottom or 0, left = pending_gaps.left }, width = window_role.width,
		height = window_role.height, reserved_space_mode = window_role.reserved_space_mode, screen = window_role.screen, keyboard_focus_mode = window_role.keyboard_focus_mode }
	local reference_area = window_role.reserved_space_mode.discriminator == "ignores" and monitor.bounds or monitor.work_area
	self.system.c.win_window_shift(native_window.win_window, math.floor(reference_area.x + pending_gaps.left * monitor.scale + 0.5), math.floor(reference_area.y + pending_gaps.top * monitor.scale + 0.5))
end

function Window:list_visible_popups()
	--: returns(List(windows.VisiblePopup))
	local visible_popups, scale = {}, self.scale --: is(visible_popups, List(windows.VisiblePopup))
	for _, popup in ipairs(self.popups.open_popups) do
		local display_list, margin = popup.native_window.displayed_list, popup.margin
		if display_list then
			local x, y = popup:get_position()
			visible_popups[#visible_popups + 1] = { has_grab = popup.has_grab, display_list = display_list, x = x / scale, y = y / scale,
				box = { x = (x + margin.left) / scale, y = (y + margin.top) / scale, width = (popup.device_width - margin.left - margin.right) / scale, height = (popup.device_height - margin.top - margin.bottom) / scale } }
		end
	end
	return visible_popups
end

function Window:get_unconstrained_size()
	--: returns(Number, Number)
	return self.logical_width, self.logical_height
end

-- Windows saves no window positions itself.
function Window:discard_saved_position()
	--: returns()
end

function Window:create_activation_token()
	--: returns(Optional(String))
	return ACTIVATION_TOKEN
end

function Window:request_activation(token)
	--: is(token, String)
	--: returns()
	local native_window = self.native_window
	if native_window and token == ACTIVATION_TOKEN and self.window_role.discriminator == "ordinary" then self.system.c.win_window_take_keyboard(native_window.win_window) end
end

-- Returns nil if the monitor that the role names isn't connected. Without a name, prefers the monitor that the window was on last.
function Window:find_monitor_for_role(window_role)
	--: is(window_role, PinnedWindow)
	--: returns(Optional(Monitor))
	local monitors = self.system.monitors.list_monitors()
	if window_role.screen then
		for _, monitor in ipairs(monitors) do
			if monitor.name == window_role.screen then return monitor end
		end
		return nil
	end
	local last_monitor = self.last_monitor
	for _, monitor in ipairs(monitors) do
		if last_monitor and monitor.name == last_monitor.name then return monitor end
	end
	return monitors[1]
end

-- Moves and resizes the window according to its edges and gaps, and reserves space for it as an app bar.
function Window:apply_pinned_position(window_role)
	--: is(window_role, PinnedWindow)
	--: returns()
	local native_window, monitor, c = self.native_window, self:find_monitor_for_role(window_role), self.system.c
	if not native_window or not monitor then return end
	self.last_monitor = monitor
	local scale, edges, reserved_space_mode = monitor.scale, window_role.edges, window_role.reserved_space_mode
	local gaps = window_role.gaps or { top = 0, right = 0, bottom = 0, left = 0 }
	local gap_by_edge = { top = gaps.top, right = gaps.right, bottom = gaps.bottom, left = gaps.left } --: is(gap_by_edge, Map(String, Number))
	local reference_area = reserved_space_mode.discriminator == "ignores" and monitor.bounds or monitor.work_area
	local width, height = math.ceil((window_role.width or self.logical_width) * scale), math.ceil((window_role.height or self.logical_height) * scale)
	local reserved_edge = reserved_space_mode.discriminator == "keeps free" and window_roles.find_reservable_edge(window_role)
	if reserved_edge and reserved_space_mode.discriminator == "keeps free" then
		local is_horizontal = reserved_edge == "top" or reserved_edge == "bottom"
		local thickness = math.ceil((reserved_space_mode.reserved_size or (is_horizontal and height or width) / scale) * scale + (gap_by_edge[reserved_edge] ?? 0) * scale)
		-- Reserving space changes the work area, which Windows reports to all app bars. applied_monitor_layout, which is set below,
		-- prevents an endless loop.
		native_window:move_and_resize(monitor.bounds.x, monitor.bounds.y, width, height)
		local appbar_rect = self.system.memory.Doubles(c.WIN_PLACE)
		local has_succeeded = c.win_window_keep_free(native_window.win_window, APPBAR_EDGE_CODES[reserved_edge] ?? 0, thickness, appbar_rect)
		reference_area = has_succeeded and { x = appbar_rect:get(0), y = appbar_rect:get(1), width = appbar_rect:get(2), height = appbar_rect:get(3) } or monitor.bounds
	else c.win_window_keep_free(native_window.win_window, 0, 0, self.system.memory.Doubles(c.WIN_PLACE)) end
	local function align_on_axis(area_start, area_size, window_size, is_at_start, is_at_end, start_gap, end_gap)
		--: is(area_start, Number); is(area_size, Number); is(window_size, Number); is(is_at_start, Boolean); is(is_at_end, Boolean); is(start_gap, Number); is(end_gap, Number)
		--: returns(Number, Number)
		if is_at_start and is_at_end then return area_start + start_gap * scale, math.max(1, area_size - (start_gap + end_gap) * scale) end
		if is_at_start then return area_start + start_gap * scale, window_size end
		if is_at_end then return area_start + area_size - window_size - end_gap * scale, window_size end
		return area_start + (area_size - window_size) / 2, window_size
	end
	local x, aligned_width = align_on_axis(reference_area.x, reference_area.width, width, edges.left, edges.right, gaps.left, gaps.right)
	local y, aligned_height = align_on_axis(reference_area.y, reference_area.height, height, edges.top, edges.bottom, gaps.top, gaps.bottom)
	native_window:move_and_resize(x, y, aligned_width, aligned_height)
	self.applied_monitor_layout = self:describe_monitor_layout()
end

-- Returns everything that the position of a pinned window depends on, as text to compare.
function Window:describe_monitor_layout()
	--: returns(String)
	local parts = {}
	--: is(parts, List(String))
	for _, monitor in ipairs(self.system.monitors.list_monitors()) do
		parts[#parts + 1] = table.concat({ monitor.name, monitor.scale, monitor.bounds.x, monitor.bounds.y, monitor.bounds.width, monitor.bounds.height, monitor.work_area.x, monitor.work_area.y, monitor.work_area.width, monitor.work_area.height }, " ")
	end
	return table.concat(parts, "\n")
end

-- Is called after monitors or app bars have changed.
function Window:handle_monitors_changed()
	--: returns()
	local window_role = self.window_role
	if self.is_closed or window_role.discriminator == "ordinary" or self:describe_monitor_layout() == self.applied_monitor_layout then return end
	if self.is_waiting_for_screen then
		self:create_role_window()
	elseif not self:find_monitor_for_role(window_role) then
		self:close_role_window()
		self.is_waiting_for_screen = true
	else
		self:apply_pinned_position(window_role)
		self:update_size(false)
	end
end

-- Closes the native window and its popups. The window itself stays open and can get another native window.
function Window:close_role_window()
	--: returns()
	local native_window = self.native_window
	self.popups:close_all(true)
	self.focused_window_number, self.is_composing = nil, false
	self:update_focus()
	push_event(self.queue, { discriminator = "pointer_leave" })
	self.native_window, self.popups.root_window, self.tag = nil, nil, nil
	if native_window then native_window:close() end
end

function Window:find_role_error(window_role)
	--: is(window_role, WindowRole)
	--: returns(Optional(String))
	return M.find_role_error(self.system, window_role)
end

function Window:set_window_role(window_role)
	--: is(window_role, WindowRole)
	--: returns(Boolean, Optional(String))
	local error_message = M.find_role_error(self.system, window_role)
	if error_message then return false, error_message end
	local old_role = self.window_role
	if old_role.discriminator == "ordinary" and window_role.discriminator == "ordinary" then return true, nil end
	self.window_role = window_role
	if self.native_window and old_role.discriminator == "pinned" and window_role.discriminator == "pinned" and old_role.level == window_role.level and old_role.keyboard_focus_mode == window_role.keyboard_focus_mode and self:find_monitor_for_role(window_role) then
		self:apply_pinned_position(window_role)
		self:update_size(false)
		return true, nil
	end
	self:close_role_window()
	error_message = self:create_role_window()
	return error_message == nil, error_message
end

-- Pushes events for changes of size, scale and maximized state. is_new_window: The native window is new, so it needs a frame even if the
-- size is the same.
function Window:update_size(is_new_window)
	--: is(is_new_window, Boolean)
	--: returns()
	local native_window = self.native_window
	if not native_window then return end
	local must_redraw = native_window:refresh_geometry() or is_new_window
	-- A minimized window is restored to its previous state.
	if native_window.show_state ~= "minimized" then
		local is_maximized = native_window.show_state == "maximized"
		if is_maximized ~= self.is_size_determined_by_desktop then push_event(self.queue, { discriminator = "decoration", uses_client_side_decorations = self.uses_client_side_decorations }) end
		self.is_maximized, self.is_size_determined_by_desktop = is_maximized, is_maximized
	end
	if native_window.scale ~= self.scale then
		self.scale, must_redraw = native_window.scale, true
		push_event(self.queue, { discriminator = "scale", scale = native_window.scale })
	end
	if not must_redraw and native_window.width == self.device_width and native_window.height == self.device_height then return end
	self.device_width, self.device_height = native_window.width, native_window.height
	local is_ordinary = self.window_role.discriminator == "ordinary"
	if is_ordinary and native_window.show_state == "normal" then self.logical_width, self.logical_height = native_window.width / native_window.scale, native_window.height / native_window.scale end
	push_event(self.queue, { discriminator = "resize", device_width = native_window.width, device_height = native_window.height })
end

function Window:resize(logical_width, logical_height)
	--: is(logical_width, Number); is(logical_height, Number)
	--: returns(Boolean)
	local window_role, native_window = self.window_role, self.native_window
	if window_role.discriminator == "pinned" then
		self.logical_width, self.logical_height = logical_width, logical_height
		self:apply_pinned_position(window_role)
		self:update_size(false)
		return false
	end
	if not native_window or native_window.show_state ~= "normal" then return false end
	self:resize_within_work_area(logical_width, logical_height)
	self:update_size(false)
	return true
end

function Window:move_and_resize(compute_rect, on_unsupported)
	--: is(compute_rect, windows.WindowRectCallback); is(on_unsupported, Function({}, {}))
	--: returns()
	local native_window = self.native_window
	if not native_window or native_window.show_state ~= "normal" or self.window_role.discriminator ~= "ordinary" then return on_unsupported() end
	local monitor, scale = self.system.monitors.find_nearest_monitor(native_window.x + native_window.width / 2, native_window.y + native_window.height / 2), native_window.scale
	if not monitor then return on_unsupported() end
	local work_area = monitor.work_area
	local requested_rect = compute_rect({ x = (work_area.x - native_window.x) / scale, y = (work_area.y - native_window.y) / scale, width = (work_area.width - (native_window.outer_width - native_window.width)) / scale, height = (work_area.height - (native_window.outer_height - native_window.height)) / scale })
	if not requested_rect then return end
	native_window:move_and_resize(native_window.x + requested_rect.x * scale, native_window.y + requested_rect.y * scale, requested_rect.width * scale, requested_rect.height * scale)
	self:update_size(false)
end

function Window:open_popup(placement)
	--: is(placement, popups.PopupPlacement)
	--: returns(Optional(Popup), Optional(String))
	return self.popups:open(nil, placement)
end

function Window:set_title(title)
	--: is(title, String)
	--: returns()
	self.title = title
	local native_window = self.native_window
	if native_window then self.system.c.win_window_name(native_window.win_window, title) end
end

function Window:apply_input_region()
	--: returns()
	local native_window, input_region = self.native_window, self.input_region
	if not native_window then return end
	local rect_count, scale = input_region and #input_region or 0, native_window.scale
	local rect_values = self.system.memory.Doubles(rect_count * 4)
	for rect_index, rect in ipairs(input_region or {}) do
		local left, top = math.floor(rect.x * scale), math.floor(rect.y * scale)
		for value_index, value in ipairs({ left, top, math.ceil((rect.x + rect.width) * scale) - left, math.ceil((rect.y + rect.height) * scale) - top }) do rect_values:set(rect_index * 4 - 5 + value_index, value) end
	end
	self.system.c.win_window_takes(native_window.win_window, rect_values, input_region and 0 or 1)
end

function Window:set_input_region(rects)
	--: is(rects, List(display_lists.LogicalRect))
	--: returns()
	self.input_region = rects
	self:apply_input_region()
end

function Window:reset_input_region()
	--: returns()
	self.input_region = nil
	self:apply_input_region()
end

-- Has no effect, because is_undecorated_and_transparent already determines on Windows whether the window has borders.
function Window:set_borderless(is_borderless)
	--: is(is_borderless, Boolean)
	--: returns()
	return
end

-- Also applies when the window is resized with the keyboard. Maximized and snapped windows don't keep the ratio.
function Window:set_aspect_ratio_lock(is_locked)
	--: is(is_locked, Boolean)
	--: returns()
	local native_window = self.native_window
	if self.is_aspect_ratio_locked == is_locked or not native_window then return end
	self.is_aspect_ratio_locked = is_locked
	self.system.c.win_window_shape(native_window.win_window, is_locked and native_window.width / native_window.height or 0)
end

function Window:begin_move()
	--: returns(Boolean)
	local native_window = self.native_window
	if not native_window or self.window_role.discriminator ~= "ordinary" then return false end
	self.system.c.win_window_grab(native_window.win_window, 0)
	return true
end

function Window:begin_resize(edge, aspect_ratio)
	--: is(edge, windows.ResizeEdge)
	--: is(aspect_ratio, Optional(Number))
	--: returns()
	local edge_code, native_window = RESIZE_EDGE_CODES[edge] or error("a window has no edge " .. edge), self.native_window
	if not native_window or self.window_role.discriminator ~= "ordinary" then return end
	-- The thread of win.dll that owns the windows has to answer WM_SIZING immediately and can't call Lua, so it gets the ratio beforehand.
	self.system.c.win_window_shape(native_window.win_window, aspect_ratio or 0)
	self.system.c.win_window_grab(native_window.win_window, edge_code)
end

function Window:toggle_maximized()
	--: returns()
	self:set_maximized(not self.is_maximized)
end

function Window:set_maximized(is_maximized)
	--: is(is_maximized, Boolean)
	--: returns()
	local native_window = self.native_window
	if not native_window or self.window_role.discriminator ~= "ordinary" then return end
	self.system.c.win_window_fill(native_window.win_window, is_maximized and 1 or 0)
	self:update_size(false)
end

function Window:show_window_menu(x, y)
	--: is(x, Number); is(y, Number)
	--: returns()
	local native_window = self.native_window
	if native_window and self.window_role.discriminator == "ordinary" then self.system.c.win_window_menu(native_window.win_window, math.floor(x), math.floor(y)) end
end

-- Events -----------------------------------------------------------------------------

-- Returns the origin of a pinned window at the time of a pointer event if it differs from that of the previous one, or nil.
function Window:update_pointer_origin(event_values)
	--: is(event_values, List(Number))
	--: returns(Optional(windows.PinnedWindowOrigin))
	local window_role, monitor, old_origin = self.window_role, self.last_monitor, self.pointer_origin
	if window_role.discriminator == "ordinary" or not monitor then return nil end
	local reference_area = window_role.reserved_space_mode.discriminator == "ignores" and monitor.bounds or monitor.work_area
	local new_origin = { left = ((event_values[5] or 0) - reference_area.x) / monitor.scale, top = ((event_values[6] or 0) - reference_area.y) / monitor.scale } --: is(new_origin, windows.PinnedWindowOrigin)
	if old_origin and old_origin.left == new_origin.left and old_origin.top == new_origin.top then return nil end
	self.pointer_origin = new_origin
	return new_origin
end

-- popup: The popup that native_window belongs to, or nil for the window itself.
function Window:handle_native_event(event, native_window, popup)
	--: is(event, NativeWindowEvent); is(native_window, NativeWindow); is(popup, Optional(Popup))
	--: returns()
	local c, queue, event_type, event_values, time_ms = self.system.c, self.queue, event.event_type, event.event_values, event.time_ms
	local x, y = event_values[1] or 0, event_values[2] or 0
	local is_shift_pressed, is_ctrl_pressed, is_alt_pressed, is_super_pressed = event.is_shift_pressed, event.is_ctrl_pressed, event.is_alt_pressed, event.is_super_pressed
	if not popup and (event_type == c.WIN_MOVED or event_type == c.WIN_BUTTON or event_type == c.WIN_WHEEL) then
		local new_origin = self:update_pointer_origin(event_values)
		-- Only pointer_move events have an origin, so report a window that has moved since the last one.
		if new_origin and event_type ~= c.WIN_MOVED then push_event(queue, { discriminator = "pointer_move", x = x, y = y, time_ms = time_ms, origin = new_origin }) end
	end
	if event_type == c.WIN_MOVED then push_event(queue, { discriminator = "pointer_move", x = x, y = y, time_ms = time_ms, popup = popup, origin = not popup and self.pointer_origin or nil })
	elseif event_type == c.WIN_LEFT then push_event(queue, { discriminator = "pointer_leave", popup = popup })
	elseif event_type == c.WIN_BUTTON then
		push_event(queue, { discriminator = "pointer_button", button = event_values[3] or 1, is_pressed = event_values[4] == 1, x = x, y = y, time_ms = time_ms, is_shift_pressed = is_shift_pressed, is_ctrl_pressed = is_ctrl_pressed, is_alt_pressed = is_alt_pressed, is_super_pressed = is_super_pressed, popup = popup })
	elseif event_type == c.WIN_WHEEL then
		local steps_x, steps_y = event_values[3] or 0, event_values[4] or 0
		local has_whole_steps = steps_x % 1 == 0 and steps_y % 1 == 0
		push_event(queue, { discriminator = "scroll", x = x, y = y, delta_x = steps_x * WHEEL_STEP_LOGICAL_PX * self.scale, delta_y = steps_y * WHEEL_STEP_LOGICAL_PX * self.scale, steps_x = steps_x ~= 0 and steps_x or nil, steps_y = steps_y ~= 0 and steps_y or nil,
			-- Windows doesn't report the device, so whole steps count as a wheel.
			source = has_whole_steps and "wheel" or nil, time_ms = time_ms, popup = popup })
	elseif event_type == c.WIN_FINGER then self:handle_touch_event(event, popup)
	elseif event_type == c.WIN_KEY then self:handle_key_event(event)
	elseif event_type == c.WIN_IME then self:handle_input_method_event(event)
	elseif event_type == c.WIN_FRAME then
		native_window:handle_frame_shown()
		if not popup then self:move_to_pending_desktop() end
		push_event(queue, { discriminator = "frame", popup = popup })
	elseif event_type == c.WIN_FOCUSED then
		if event_values[1] == 1 then self.focused_window_number = native_window.window_number elseif self.focused_window_number == native_window.window_number then self.focused_window_number = nil end
		self:schedule_position_check()
	elseif event_type == c.WIN_PRESSED_ELSEWHERE then self.popups:handle_outside_press()
	elseif event_type == c.WIN_DRAGGED_OVER then
		local drag_phase, data_offer = self.system.data_exchange.read_drag_event(event, self.schedule)
		if drag_phase and data_offer then push_event(queue, { discriminator = "drag", drag_phase = drag_phase, data_offer = data_offer, x = x, y = y, popup = popup }) end
	elseif popup then
		if event_type == c.WIN_SIZED then popup:update_size() end
	elseif event_type == c.WIN_SIZED then
		self:update_size(false)
		self.popups:update_positions()
		self:schedule_position_check()
	elseif event_type == c.WIN_SCALED then
		self:update_size(false)
		self:apply_input_region()
		self:apply_min_size()
	elseif event_type == c.WIN_WENT then
		native_window:refresh_geometry()
		self.popups:update_positions()
		self:schedule_position_check()
	elseif event_type == c.WIN_CLOSED then push_event(queue, { discriminator = "close" }) end
end

function Window:handle_touch_event(event, popup)
	--: is(event, NativeWindowEvent); is(popup, Optional(Popup))
	--: returns()
	local event_values, queue, time_ms = event.event_values, self.queue, event.time_ms
	local x, y, touch_id, touch_phase = event_values[1] or 0, event_values[2] or 0, event_values[3] or 0, event_values[4]
	if touch_phase == 0 then
		push_event(queue, { discriminator = "touch_down", id = touch_id, x = x, y = y, time_ms = time_ms, is_shift_pressed = event.is_shift_pressed, is_ctrl_pressed = event.is_ctrl_pressed, is_alt_pressed = event.is_alt_pressed, is_super_pressed = event.is_super_pressed, popup = popup })
	elseif touch_phase == 1 then push_event(queue, { discriminator = "touch_move", id = touch_id, x = x, y = y, time_ms = time_ms, popup = popup })
	elseif touch_phase == 2 then
		push_event(queue, { discriminator = "touch_up", id = touch_id, x = x, y = y, time_ms = time_ms, is_shift_pressed = event.is_shift_pressed, is_ctrl_pressed = event.is_ctrl_pressed, is_alt_pressed = event.is_alt_pressed, is_super_pressed = event.is_super_pressed, popup = popup })
	else push_event(queue, { discriminator = "touch_cancel", id = touch_id, popup = popup }) end
end

function Window:handle_key_event(event)
	--: is(event, NativeWindowEvent)
	--: returns()
	local virtual_key_code, base_code_point = event.event_values[1] or 0, event.event_values[2] or 0
	local key_name, text = KEY_NAMES[virtual_key_code] or base_code_point > 0 and utf8.encode_code_point(base_code_point):lower() or nil, event.text ~= "" and event.text or nil
	if not key_name and not text then return end
	push_event(self.queue, { discriminator = "key", key_name = key_name, text = text, time_ms = event.time_ms, is_shift_pressed = event.is_shift_pressed, is_ctrl_pressed = event.is_ctrl_pressed, is_alt_pressed = event.is_alt_pressed, is_super_pressed = event.is_super_pressed,
		is_repeat = event.event_values[3] == 1 or nil })
end

function Window:handle_input_method_event(event)
	--: is(event, NativeWindowEvent)
	--: returns()
	local event_values, text = event.event_values, event.text
	local committed_length, text_end, caret_offset, highlight_start, highlight_end = event_values[1] or -1, event_values[2] or -1, event_values[3] or -1, event_values[4] or 0, event_values[5] or 0
	if not self.focused_text_field or committed_length < 0 and text_end < 0 and not self.is_composing then return end
	self.is_composing = text_end >= 0
	local preedit_start, preedit = math.max(committed_length, 0), nil
	--: is(preedit, Optional(input_methods.InputMethodPreedit))
	if text_end >= 0 then
		local segments = {}
		--: is(segments, List(input_methods.PreeditSegment))
		local function add_segment(start_byte, end_byte, style)
			--: is(start_byte, Number); is(end_byte, Number); is(style, String)
			--: returns()
			if end_byte > start_byte then segments[#segments + 1] = { start_byte = start_byte, end_byte = end_byte, style = style } end
		end
		if highlight_end > highlight_start then
			add_segment(0, highlight_start, "underline")
			add_segment(highlight_start, highlight_end, "highlight")
			add_segment(highlight_end, text_end, "underline")
		else add_segment(0, text_end, "underline") end
		preedit = { text = text:sub(preedit_start + 1), cursor_start_byte = caret_offset >= 0 and caret_offset or nil, cursor_end_byte = caret_offset >= 0 and caret_offset or nil, segments = segments }
	end
	push_event(self.queue, { discriminator = "ime", preedit = preedit, committed_text = committed_length > 0 and text:sub(1, committed_length) or nil })
end

-- Is called after all pending native events were handled, so that a focus change between the window and its popups isn't reported.
function Window:update_focus()
	--: returns()
	local is_focused = self.focused_window_number ~= nil
	if is_focused == self.is_focused then return end
	self.is_focused = is_focused
	local hideable_window = self.hideable_window
	if is_focused and hideable_window then self.system.window_hiding.note_focused_window(hideable_window) end
	push_event(self.queue, { discriminator = "focus", is_window_focused = is_focused })
	-- Windows tells a program nothing of presses on other windows, but the press moves the focus there. With the setting "Activate a window
	-- by hovering over it with the mouse", the pointer moves it too, which isn't told apart here.
	if not is_focused and self.options.should_request_close_on_press_outside_window then
		push_event(self.queue, { discriminator = "close" })
	end
end

-- Input and output ---------------------------------------------------------------------

function Window:get_pressed_modifiers()
	--: returns(data_exchange_interface.PressedModifiers)
	local modifier_bits = self.system.c.win_modifiers()
	return { is_shift_pressed = bit.band(modifier_bits, 1) ~= 0, is_ctrl_pressed = bit.band(modifier_bits, 2) ~= 0, is_alt_pressed = bit.band(modifier_bits, 4) ~= 0, is_super_pressed = bit.band(modifier_bits, 8) ~= 0 }
end

function Window:get_next_poll_deadline_ms()
	--: returns(Optional(Number))
	return nil
end

-- Not supported on Windows; can_blur is false.
function Window:set_background_blur()
	--: returns(Boolean)
	return false
end

local function set_cursor_code(self, cursor_code)
	--: is(self, Window); is(cursor_code, Number)
	--: returns()
	if cursor_code == self.cursor_code then return end
	self.cursor_code = cursor_code
	local c, native_window = self.system.c, self.native_window
	if native_window then c.win_window_pointer(native_window.win_window, cursor_code) end
	for _, popup in ipairs(self.popups.open_popups) do c.win_window_pointer(popup.native_window.win_window, cursor_code) end
end

function Window:set_cursor_shape(shape)
	--: is(shape, windows.MouseCursorShape)
	--: returns()
	set_cursor_code(self, self.cursor_codes[shape] or self.system.c.WIN_POINTER_ARROW)
end

function Window:hide_cursor()
	--: returns()
	set_cursor_code(self, self.system.c.WIN_POINTER_NONE)
end

function Window:set_focused_text_field(focused_text_field)
	--: is(focused_text_field, Optional(FocusedTextField))
	--: returns()
	local native_window, x, y = self.native_window, 0, 0
	self.focused_text_field = focused_text_field
	if not focused_text_field then self.is_composing = false end
	if not native_window then return end
	local popup = focused_text_field and focused_text_field.popup and self.popups:find_popup(focused_text_field.popup)
	if popup then x, y = popup:get_position() end
	local caret_rect = focused_text_field and focused_text_field.caret_rect or { x = 0, y = 0, width = 0, height = 0 }
	self.system.c.win_window_typing(native_window.win_window, focused_text_field and focused_text_field.purpose ~= "password" and 1 or 0, math.floor(x + caret_rect.x), math.floor(y + caret_rect.y), math.ceil(caret_rect.width), math.ceil(caret_rect.height))
end

function Window:read_clipboard_text(selection_name, callback)
	--: is(selection_name, data_exchange_interface.SelectionName); is(callback, Function({ Optional(String) }, {}))
	--: returns()
	local data_offer = self.system.data_exchange.get_data_offer(selection_name, self.schedule)
	if data_offer then return data_exchange_interface.read_text(data_offer, callback) end
	self.schedule(function() callback(nil) end)
end

function Window:set_data_source(selection_name, data_source)
	--: is(selection_name, data_exchange_interface.SelectionName); is(data_source, DataSource)
	--: returns()
	self.system.data_exchange.set_data_source(selection_name, data_source)
end

function Window:clear_selection(selection_name)
	--: is(selection_name, data_exchange_interface.SelectionName)
	--: returns()
	self.system.data_exchange.clear_selection(selection_name)
end

function Window:get_data_offer(selection_name)
	--: is(selection_name, data_exchange_interface.SelectionName)
	--: returns(Optional(DataOffer))
	return self.system.data_exchange.get_data_offer(selection_name, self.schedule)
end

function Window:start_drag(data_source, drag_icon, popup)
	--: is(data_source, DataSource); is(drag_icon, Optional(DragIcon)); is(popup, Optional(popups.Popup))
	--: returns(Boolean)
	if self.icon_window then return false end
	local system = self.system
	local c = system.c
	local icon_window = drag_icon and native_windows(system, c.WIN_THROUGH + c.WIN_CLEAR, nil, "") or nil
	if icon_window and drag_icon then
		-- Outside of all monitors. While dragging, win.dll moves it to the pointer.
		icon_window:move_and_resize(-32000, -32000, drag_icon.width * self.scale, drag_icon.height * self.scale)
		icon_window:refresh_geometry()
	end
	if not system.data_exchange.start_drag(data_source, icon_window and icon_window.win_window, function()
		if icon_window then icon_window:close() end
		self.icon_window = nil
	end) then
		if icon_window then icon_window:close() end
		return false
	end
	self.icon_window = icon_window
	if icon_window and drag_icon then icon_window:present_frame(drag_icon.display_list, {}) end
	return true
end

function Window:can_draw_frame()
	--: returns(Boolean)
	local native_window = self.native_window
	return native_window ~= nil and native_window:can_draw_frame()
end

function Window:present_frame(display_list, changed_rects)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(region.PixelBounds))
	--: returns()
	local native_window = self.native_window
	if not native_window then return end
	self:apply_pinned_gaps()
	native_window:present_frame(display_list, changed_rects)
end

function Window:poll(timeout_ms)
	--: is(timeout_ms, Number)
	--: returns(List(WindowEvent))
	local system, queue = self.system, self.queue
	local timeout_at_ms = timeout_ms >= 0 and system.now_ms() + timeout_ms or nil
	local function is_empty() return #queue.events == 0 and #queue.callbacks == 0 end
	while is_empty() do
		local remaining_ms = timeout_at_ms and math.max(0, math.ceil(timeout_at_ms - system.now_ms())) or -1
		local has_called_handler = system.event_loop.wait(remaining_ms)
		self:update_focus()
		if has_called_handler or remaining_ms == 0 then break end
	end
	system.event_loop.wait(0)
	self:update_focus()
	local callbacks = queue.callbacks
	queue.callbacks = {}
	for _, callback in ipairs(callbacks) do callback() end
	local events = queue.events
	queue.events = {}
	return events
end

function Window:close()
	--: returns()
	if self.is_closed then return end
	self.is_closed = true
	local system, native_window, icon_window = self.system, self.native_window, self.icon_window
	local check_position = self.check_position
	if check_position then system.event_loop.schedule(check_position, nil) end
	self.popups:close_all(false)
	if icon_window then icon_window:close() end
	if native_window then native_window:close() end
	self.native_window, self.popups.root_window = nil, nil
	system.monitor_change_handlers[self] = nil
	local hideable_window = self.hideable_window
	if hideable_window then system.window_hiding.remove_hideable_window(hideable_window) end
	if next(system.monitor_change_handlers) == nil then system.data_exchange.render_all_formats() end
end
--: extends(Window, windows.Window)

return M
