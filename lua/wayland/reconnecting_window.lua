-- A window that survives a restart of the compositor: if the connection ends without a protocol error, it reconnects and opens the window
-- again. The program keeps the same Window object and only receives events.
--
-- While it's disconnected, can_draw_frame() returns false and there are no events. The size, title, cursor, input region and session are
-- restored after reconnecting. Popups are closed, and clipboard data that this window offers is lost. If the compositor isn't back in time,
-- the window gets the event "close", and disconnect_reason is set.
--
-- KWin's wrapper process keeps the socket open while KWin restarts (kwin/src/helpers/wayland_wrapper), so connecting works at once, and the
-- answer comes when KWin runs again. poll() waits for it without blocking and without a time limit, because the connection ends if KWin
-- doesn't come back.
local connections = require("wayland.connection")
local data_exchange = require("window.data_exchange")
local display_lists = require("draw.display_list")
local popups = require("window.popup")
local region = require("draw.region")
local saved_positions = require("window.saved_position")
local wayland_windows = require("wayland.window")
local window_roles = require("window.window_role")
local windows = require("window.window")

--: local Connection = connections.Connection
--: local WindowEvent = windows.WindowEvent
--: local WindowOptions = windows.WindowOptions
--: local WindowRole = window_roles.WindowRole
-- Receives a connection, the options and role of the window, and whether the compositor has restarted since the last call. Returns nil and
-- an error message if the window can't be opened.
--: OpenWindowFunction = Function({ Connection, WindowOptions, Optional(WindowRole), Boolean },
--:   { Optional(wayland_windows.Window), Optional(String) })
-- connect(): Returns a connection that may not be ready yet, or nil and an error message.
-- wait(duration_ms): As in linux.socket_event_loop. Only takes integers.
--: ReconnectingWindowSystem = {
--:   connect = Function({}, { Optional(Connection), Optional(String) }), open = OpenWindowFunction, now_ms = Function({}, { Number }),
--:   wait = Function({ Number }, { Boolean }),
--: }
--: is_data_type(ReconnectingWindowSystem)
-- What the compositor has reported last.
-- placement: For compositors without sessions.
--: SessionState = { desktop_session_id = Optional(String), placement = Optional(saved_positions.WindowPlacement) }

-- After a logout, a program that isn't ended otherwise continues to run for RECONNECT_TIMEOUT_MS.
local RECONNECT_TIMEOUT_MS, RECONNECT_INTERVAL_MS = 10000, 250
-- If the compositor ends again within this time after a reconnect, this window may be the reason, so it doesn't reconnect again.
local MIN_CONNECTED_MS = 5000

local DISCONNECTED_ERROR = "the compositor is gone"

-- Returns the options for opening the window again with its current size, title and session. The session's callbacks also update
-- session_state.
local function create_reopen_options(options, width, height, title, session_state)
	--: is(options, WindowOptions); is(width, Number); is(height, Number); is(title, String); is(session_state, SessionState)
	--: returns(WindowOptions)
	local session = options.session
	local reopen_session = nil --: is(reopen_session, Optional(windows.WindowSession))
	if session then
		local function on_session_id_received(desktop_session_id)
			--: is(desktop_session_id, String)
			--: returns()
			session_state.desktop_session_id = desktop_session_id
			session.on_session_id_received(desktop_session_id)
		end
		local function on_placement_changed(placement)
			--: is(placement, saved_positions.WindowPlacement)
			--: returns()
			session_state.placement = placement
			session.on_placement_changed(placement)
		end
		reopen_session = { desktop_session_id = session_state.desktop_session_id, on_session_id_received = on_session_id_received,
			saved_placement = session_state.placement, initial_position = not session_state.placement and session.initial_position or nil,
			on_placement_changed = on_placement_changed, on_placement_restored = session.on_placement_restored }
	end
	local reopen_options = { title = title, width = width, height = height, min_width = options.min_width, min_height = options.min_height,
		compute_initial_size = nil, constrain_size = options.constrain_size, session = reopen_session,
		should_report_touch_events = options.should_report_touch_events,
		is_undecorated_and_transparent = options.is_undecorated_and_transparent, prefers_floating = options.prefers_floating,
		should_request_close_on_press_outside_window = options.should_request_close_on_press_outside_window }
	--: is(reopen_options, WindowOptions)
	return reopen_options
end

local ReconnectingWindow = {}
ReconnectingWindow.__index = ReconnectingWindow

-- Copies the public fields of the current window, which callers read from this object.
function ReconnectingWindow:copy_public_fields()
	--: returns()
	local window = self.current_window
	self.device_width, self.device_height, self.scale = window.device_width, window.device_height, window.scale
	self.uses_client_side_decorations = window.uses_client_side_decorations
	self.needs_client_side_resize_edges = window.needs_client_side_resize_edges
	self.is_size_determined_by_desktop, self.is_maximized = window.is_size_determined_by_desktop, window.is_maximized
	self.can_blur, self.window_role, self.tag = window.can_blur, window.window_role, window.tag
	self.is_waiting_for_screen = window.is_waiting_for_screen or self.disconnected_at_ms ~= nil
end

-- A protocol error is a bug of this program and would only happen again.
local function should_reconnect_after(disconnect_reason)
	--: is(disconnect_reason, Optional(String))
	--: returns(Boolean)
	return disconnect_reason ~= nil and not disconnect_reason:find("^Wayland error")
end

function ReconnectingWindow:handle_disconnect()
	--: returns(List(WindowEvent))
	local window, now_ms = self.current_window, self.system.now_ms()
	self.disconnected_at_ms, self.next_attempt_at_ms = now_ms, now_ms
	self.reopen_width, self.reopen_height = window:get_unconstrained_size()
	local events = window:close_after_disconnect()
	self:copy_public_fields()
	return events
end

-- Returns whether the window is open again. If not, a connection that isn't ready yet is kept for the next call.
function ReconnectingWindow:try_reconnect()
	--: returns(Boolean)
	local system, connection, connect_error = self.system, self.pending_connection, nil --: is(connect_error, Optional(String))
	if not connection then
		connection, connect_error = system.connect()
		self.pending_connection = connection
	end
	self.next_attempt_at_ms = system.now_ms() + RECONNECT_INTERVAL_MS
	if connection and not connection.disconnect_reason and not connection.is_ready then connection:dispatch_events(0) end
	if not connection then
		self.last_connect_error = connect_error
		return false
	elseif connection.disconnect_reason then
		self.last_connect_error = connection.disconnect_reason
		connection:close()
		self.pending_connection = nil
		return false
	elseif not connection.is_ready then
		return false
	end
	self.pending_connection = nil
	local options = create_reopen_options(self.options, self.reopen_width, self.reopen_height, self.title, self.session_state)
	local window, open_error = system.open(connection, options, self.window_role, true)
	if not window then
		self.last_connect_error = open_error
		return false
	end
	self.current_window, self.disconnected_at_ms, self.reconnected_at_ms = window, nil, self.system.now_ms()
	local cursor_shape, input_region = self.cursor_shape, self.input_region
	if cursor_shape then window:set_cursor_shape(cursor_shape) else window:hide_cursor() end
	if input_region then window:set_input_region(input_region) end
	if self.is_borderless then window:set_borderless(true) end
	if self.has_aspect_ratio_lock then window:set_aspect_ratio_lock(true) end
	self:copy_public_fields()
	return true
end

function ReconnectingWindow:poll(timeout_ms)
	--: is(timeout_ms, Number)
	--: returns(List(WindowEvent))
	local disconnected_at_ms, now_ms = self.disconnected_at_ms, self.system.now_ms()
	if not disconnected_at_ms then
		local window_events = self.current_window:poll(timeout_ms)
		local reconnected_at_ms = self.reconnected_at_ms
		local has_just_reconnected = reconnected_at_ms and self.system.now_ms() - reconnected_at_ms < MIN_CONNECTED_MS
		if should_reconnect_after(self.current_window.disconnect_reason) and not has_just_reconnected then
			local events = {} --: is(events, List(WindowEvent))
			for _, event in ipairs(window_events) do
				if event.discriminator == "close" then
					-- This is only about the lost connection.
				else
					events[#events + 1] = event
				end
			end
			for _, event in ipairs(self:handle_disconnect()) do events[#events + 1] = event end
			return events
		end
		self.disconnect_reason = self.current_window.disconnect_reason
		self:copy_public_fields()
		return window_events
	end
	if now_ms >= self.next_attempt_at_ms or self.pending_connection then
		if self:try_reconnect() then
			return { { discriminator = "decoration", uses_client_side_decorations = self.uses_client_side_decorations },
				{ discriminator = "scale", scale = self.scale },
				{ discriminator = "resize", device_width = self.device_width, device_height = self.device_height } }
		elseif not self.pending_connection and now_ms - disconnected_at_ms >= RECONNECT_TIMEOUT_MS then
			self.disconnect_reason = self.last_connect_error or DISCONNECTED_ERROR
			return { { discriminator = "close" } }
		end
	end
	local remaining_ms = math.max(0, math.ceil(self.next_attempt_at_ms - self.system.now_ms()))
	self.system.wait(timeout_ms < 0 and remaining_ms or math.min(timeout_ms, remaining_ms))
	return {}
end

function ReconnectingWindow:get_next_poll_deadline_ms()
	--: returns(Optional(Number))
	if self.disconnected_at_ms then return self.next_attempt_at_ms end
	return self.current_window:get_next_poll_deadline_ms()
end

function ReconnectingWindow:can_draw_frame()
	--: returns(Boolean)
	return not self.disconnected_at_ms and self.current_window:can_draw_frame()
end

function ReconnectingWindow:present_frame(display_list, changed_rects)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(region.PixelBounds))
	--: returns()
	if not self.disconnected_at_ms then self.current_window:present_frame(display_list, changed_rects) end
end

function ReconnectingWindow:close()
	--: returns()
	-- handle_disconnect has already closed a window that is disconnected.
	if not self.disconnected_at_ms then self.current_window:close() end
	if self.pending_connection then self.pending_connection:close() end
end

function ReconnectingWindow:set_title(title)
	--: is(title, String)
	--: returns()
	self.title = title
	if not self.disconnected_at_ms then self.current_window:set_title(title) end
end

function ReconnectingWindow:set_cursor_shape(shape)
	--: is(shape, windows.MouseCursorShape)
	--: returns()
	self.cursor_shape = shape
	if not self.disconnected_at_ms then self.current_window:set_cursor_shape(shape) end
end

function ReconnectingWindow:hide_cursor()
	--: returns()
	self.cursor_shape = nil
	if not self.disconnected_at_ms then self.current_window:hide_cursor() end
end

function ReconnectingWindow:set_input_region(rects)
	--: is(rects, List(display_lists.LogicalRect))
	--: returns()
	self.input_region = rects
	if not self.disconnected_at_ms then self.current_window:set_input_region(rects) end
end

function ReconnectingWindow:reset_input_region()
	--: returns()
	self.input_region = nil
	if not self.disconnected_at_ms then self.current_window:reset_input_region() end
end

function ReconnectingWindow:set_borderless(is_borderless)
	--: is(is_borderless, Boolean)
	--: returns()
	self.is_borderless = is_borderless
	if not self.disconnected_at_ms then self.current_window:set_borderless(is_borderless) end
end

function ReconnectingWindow:set_aspect_ratio_lock(is_locked)
	--: is(is_locked, Boolean)
	--: returns()
	self.has_aspect_ratio_lock = is_locked
	if not self.disconnected_at_ms then self.current_window:set_aspect_ratio_lock(is_locked) end
end

function ReconnectingWindow:set_window_role(window_role)
	--: is(window_role, WindowRole)
	--: returns(Boolean, Optional(String))
	if self.disconnected_at_ms then return false, DISCONNECTED_ERROR end
	local has_succeeded, error_message = self.current_window:set_window_role(window_role)
	self:copy_public_fields()
	return has_succeeded, error_message
end

function ReconnectingWindow:find_role_error(window_role)
	--: is(window_role, WindowRole)
	--: returns(Optional(String))
	if self.disconnected_at_ms then return DISCONNECTED_ERROR end
	return self.current_window:find_role_error(window_role)
end

function ReconnectingWindow:resize(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(Boolean)
	if self.disconnected_at_ms then return false end
	local has_resized = self.current_window:resize(width, height)
	self:copy_public_fields()
	return has_resized
end

function ReconnectingWindow:open_popup(placement)
	--: is(placement, popups.PopupPlacement)
	--: returns(Optional(popups.Popup), Optional(String))
	if self.disconnected_at_ms then return nil, DISCONNECTED_ERROR end
	return self.current_window:open_popup(placement)
end

function ReconnectingWindow:create_activation_token()
	--: returns(Optional(String))
	if self.disconnected_at_ms then return nil end
	return self.current_window:create_activation_token()
end

function ReconnectingWindow:set_background_blur(rounded_rects)
	--: is(rounded_rects, List(popups.RoundedRect))
	--: returns(Boolean)
	return not self.disconnected_at_ms and self.current_window:set_background_blur(rounded_rects)
end

function ReconnectingWindow:set_pinned_gaps(left, top)
	--: is(left, Number); is(top, Number)
	--: returns()
	if not self.disconnected_at_ms then self.current_window:set_pinned_gaps(left, top) end
end

function ReconnectingWindow:list_visible_popups()
	--: returns(List(windows.VisiblePopup))
	if self.disconnected_at_ms then return {} end
	return self.current_window:list_visible_popups()
end

function ReconnectingWindow:begin_move()
	--: returns(Boolean)
	return not self.disconnected_at_ms and self.current_window:begin_move()
end

function ReconnectingWindow:start_drag(data_source, icon, popup)
	--: is(data_source, data_exchange.DataSource); is(icon, Optional(windows.DragIcon)); is(popup, Optional(popups.Popup))
	--: returns(Boolean)
	return not self.disconnected_at_ms and self.current_window:start_drag(data_source, icon, popup)
end

function ReconnectingWindow:get_data_offer(selection_name)
	--: is(selection_name, data_exchange.SelectionName)
	--: returns(Optional(data_exchange.DataOffer))
	if self.disconnected_at_ms then return nil end
	return self.current_window:get_data_offer(selection_name)
end

function ReconnectingWindow:read_clipboard_text(selection_name, callback)
	--: is(selection_name, data_exchange.SelectionName); is(callback, Function({ Optional(String) }, {}))
	--: returns()
	if self.disconnected_at_ms then return callback(nil) end
	self.current_window:read_clipboard_text(selection_name, callback)
end

function ReconnectingWindow:set_focused_text_field(text_field)
	--: is(text_field, Optional(windows.FocusedTextField))
	--: returns()
	if not self.disconnected_at_ms then self.current_window:set_focused_text_field(text_field) end
end

function ReconnectingWindow:set_data_source(selection_name, data_source)
	--: is(selection_name, data_exchange.SelectionName); is(data_source, data_exchange.DataSource)
	--: returns()
	if not self.disconnected_at_ms then self.current_window:set_data_source(selection_name, data_source) end
end

function ReconnectingWindow:clear_selection(selection_name)
	--: is(selection_name, data_exchange.SelectionName)
	--: returns()
	if not self.disconnected_at_ms then self.current_window:clear_selection(selection_name) end
end

function ReconnectingWindow:get_available_size()
	--: returns(Optional(Number), Optional(Number))
	return self.current_window:get_available_size()
end

function ReconnectingWindow:get_available_popup_size(can_span_monitors)
	--: is(can_span_monitors, Boolean)
	--: returns(Optional(Number), Optional(Number))
	return self.current_window:get_available_popup_size(can_span_monitors)
end

function ReconnectingWindow:get_unconstrained_size()
	--: returns(Number, Number)
	return self.current_window:get_unconstrained_size()
end

function ReconnectingWindow:get_pressed_modifiers()
	--: returns(data_exchange.PressedModifiers)
	return self.current_window:get_pressed_modifiers()
end

function ReconnectingWindow:discard_saved_position()
	--: returns()
	self.current_window:discard_saved_position()
end

function ReconnectingWindow:report_placement_change()
	--: returns()
	if not self.disconnected_at_ms then self.current_window:report_placement_change() end
end

function ReconnectingWindow:move_and_resize(compute_rect, on_unsupported)
	--: is(compute_rect, windows.WindowRectCallback); is(on_unsupported, Function({}, {}))
	--: returns()
	if self.disconnected_at_ms then return on_unsupported() end
	self.current_window:move_and_resize(compute_rect, on_unsupported)
end

function ReconnectingWindow:switch_to_window()
	--: returns()
	if not self.disconnected_at_ms then self.current_window:switch_to_window() end
end

function ReconnectingWindow:request_activation(token)
	--: is(token, String)
	--: returns()
	if not self.disconnected_at_ms then self.current_window:request_activation(token) end
end

function ReconnectingWindow:set_maximized(is_maximized)
	--: is(is_maximized, Boolean)
	--: returns()
	self.current_window:set_maximized(is_maximized)
end

function ReconnectingWindow:toggle_maximized()
	--: returns()
	self.current_window:toggle_maximized()
end

function ReconnectingWindow:show_window_menu(x, y)
	--: is(x, Number); is(y, Number)
	--: returns()
	self.current_window:show_window_menu(x, y)
end

function ReconnectingWindow:begin_resize(edge, aspect_ratio)
	--: is(edge, windows.ResizeEdge); is(aspect_ratio, Optional(Number))
	--: returns()
	self.current_window:begin_resize(edge, aspect_ratio)
end
--: extends(ReconnectingWindow, windows.Window)

-- Returns the window, or nil and an error message.
return function(system, options, window_role)
	--: is(system, ReconnectingWindowSystem); is(options, WindowOptions); is(window_role, Optional(WindowRole))
	--: returns(Optional(ReconnectingWindow), Optional(String))
	local session = options.session
	local session_state = { desktop_session_id = session and session.desktop_session_id, placement = session and session.saved_placement }
	--: is(session_state, SessionState)
	local open_options = create_reopen_options(options, options.width, options.height, options.title, session_state)
	open_options.compute_initial_size = options.compute_initial_size
	local connection, connect_error = system.connect()
	if not connection then return nil, connect_error end
	local window, open_error = system.open(connection, open_options, window_role, false)
	if not window then return nil, open_error end
	-- pending_connection: One that isn't ready yet.
	-- cursor_shape: nil: The cursor is hidden.
	-- disconnected_at_ms: nil: The window is connected.
	local self = setmetatable({ system = system, options = options, session_state = session_state, current_window = window,
		pending_connection = nil, disconnected_at_ms = nil, reconnected_at_ms = nil, next_attempt_at_ms = 0, last_connect_error = nil,
		reopen_width = options.width, reopen_height = options.height, title = options.title, cursor_shape = "default", input_region = nil,
		is_borderless = false, has_aspect_ratio_lock = false, disconnect_reason = nil, device_width = window.device_width,
		device_height = window.device_height, scale = window.scale, uses_client_side_decorations = window.uses_client_side_decorations,
		needs_client_side_resize_edges = window.needs_client_side_resize_edges,
		is_size_determined_by_desktop = window.is_size_determined_by_desktop, can_blur = window.can_blur, is_maximized = window.is_maximized,
		window_role = window.window_role, tag = window.tag, is_waiting_for_screen = window.is_waiting_for_screen }, ReconnectingWindow)
	--: is(self.pending_connection, Optional(Connection)); is(self.disconnected_at_ms, Optional(Number))
	--: is(self.reconnected_at_ms, Optional(Number)); is(self.last_connect_error, Optional(String))
	--: is(self.cursor_shape, Optional(windows.MouseCursorShape)); is(self.input_region, Optional(List(display_lists.LogicalRect)))
	--: is(self.disconnect_reason, Optional(String))
	return self, nil
end
