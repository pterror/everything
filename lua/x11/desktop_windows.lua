-- The windows of all programs, from what the window manager publishes about them (Extended Window Manager Hints 1.5), and the pointer.
local desktop_states = require("x11.desktop_state")
local desktop_window_positions = require("window.desktop_window_positions")
--: local other_windows = require("wayland.other_windows")
--: local program_windows = require("x11.program_windows")
local server_connections = require("x11.server_connection")
local window_properties = require("x11.window_properties")
local wire = require("x11.wire_format")

local u16, u32, read_u8, read_u16, read_i16 = wire.u16, wire.u32, wire.read_u8, wire.read_u16, wire.read_i16
local OPCODES = server_connections.OPCODES

--: local DesktopWindow = desktop_window_positions.DesktopWindow
--: local PropertyValue = server_connections.PropertyValue
--: local X11DesktopState = desktop_states.X11DesktopState
--: local X11ServerConnection = server_connections.X11ServerConnection

local M = {}

local PROPERTY_NOTIFY, VIEWABLE = 28, 2
-- What changes when windows open, close, or change their order or workspace.
local CHANGED_PROPERTIES = { "_NET_CLIENT_LIST", "_NET_CLIENT_LIST_STACKING", "_NET_CURRENT_DESKTOP" }

-- Calls on_windows with the ids of the windows that the window manager manages, from back to front, or with nil if it doesn't say.
local function request_window_ids(connection, on_windows)
	--: is(connection, X11ServerConnection); is(on_windows, Function({ Optional(List(Number)) }, {}))
	--: returns()
	connection:request_property(connection.root_window, connection:get_atom("_NET_CLIENT_LIST_STACKING"), false, function(stacking_list)
		if stacking_list then return on_windows(server_connections.list_property_numbers(stacking_list)) end
		connection:request_property(connection.root_window, connection:get_atom("_NET_CLIENT_LIST"), false, function(window_list)
			on_windows(window_list and server_connections.list_property_numbers(window_list) or nil)
		end)
	end)
end

-- Calls on_window with the window's position, or with nil if it isn't visible.
local function request_visible_window(connection, window_id, scale, on_window)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(scale, Number); is(on_window, Function({ Optional(DesktopWindow) }, {}))
	--: returns()
	local is_visible, width, height, tag = false, 0, 0, nil --: is(tag, Optional(String))
	connection:request_reply(OPCODES.get_window_attributes, 0, u32(window_id), function(reply)
		is_visible = reply ~= nil and read_u8(reply, 26) == VIEWABLE
	end)
	connection:request_reply(OPCODES.get_geometry, 0, u32(window_id), function(reply)
		if reply then width, height = read_u16(reply, 16), read_u16(reply, 18) end
	end)
	connection:request_property(window_id, connection:get_atom("_PDOG_WINDOW_TAG"), false, function(property_value)
		tag = property_value and property_value.property_bytes
	end)
	-- The replies arrive in the order of the requests.
	connection:request_reply(OPCODES.translate_coordinates, 0, u32(window_id) .. u32(connection.root_window) .. u16(0) .. u16(0), function(reply)
		if not reply or not is_visible then return on_window(nil) end
		on_window({ tag = tag, x = read_i16(reply, 12) / scale, y = read_i16(reply, 14) / scale, width = width / scale, height = height / scale })
	end)
end

-- Returns the service for the positions of windows, or nil if the window manager publishes none.
-- connection: Served by the event loop. Its events have to go to handle_event, which this also returns.
function M.create_desktop_window_service(connection, desktop_state, own_windows)
	--: is(connection, X11ServerConnection); is(desktop_state, X11DesktopState); is(own_windows, program_windows.X11ProgramWindows)
	--: returns(desktop_window_positions.DesktopWindowService, Function({ String }, {}))
	local change_callbacks = {} --: is(change_callbacks, List(Function({}, {})))
	connection:load_atoms(CHANGED_PROPERTIES)
	connection:request_atom("_PDOG_WINDOW_TAG", function() end)
	connection:roundtrip()

	local function read_desktop_snapshot(on_snapshot)
		--: is(on_snapshot, Function({ Optional(desktop_window_positions.DesktopSnapshot) }, {}))
		--: returns()
		request_window_ids(connection, function(window_ids)
			if not window_ids then return on_snapshot(nil) end
			local scale, screens, windows = desktop_state.display_scale, {}, {}
			--: is(screens, List(desktop_window_positions.DesktopScreen)); is(windows, List(DesktopWindow))
			for index, monitor in ipairs(desktop_state.connected_monitors) do
				local rect = monitor.monitor_rect
				screens[index] = { name = monitor.connector_name, x = rect.x / scale, y = rect.y / scale, width = rect.width / scale,
					height = rect.height / scale }
			end
			-- The window manager doesn't list windows that it ignores. Those are above all others.
			for _, open_window in ipairs(own_windows.open_windows) do window_ids[#window_ids + 1] = open_window:find_unmanaged_window_id() end
			local remaining_count = #window_ids
			if remaining_count == 0 then return on_snapshot({ screens = screens, windows = windows }) end
			for _, window_id in ipairs(window_ids) do
				request_visible_window(connection, window_id, scale, function(window)
					windows[#windows + 1], remaining_count = window, remaining_count - 1
					if remaining_count == 0 then
						on_snapshot(not connection.disconnect_reason and { screens = screens, windows = windows } or nil)
					end
				end)
			end
		end)
	end

	local function focus_window(window_tag)
		--: is(window_tag, String)
		--: returns()
		request_window_ids(connection, function(window_ids)
			for _, window_id in ipairs(window_ids or {}) do
				connection:request_property(window_id, connection:get_atom("_PDOG_WINDOW_TAG"), false, function(property_value)
					if not property_value or property_value.property_bytes ~= window_tag then return end
					window_properties.send_to_window_manager(connection, window_id, "_NET_ACTIVE_WINDOW", { window_properties.SOURCE_USER, 0, 0 })
				end)
			end
		end)
	end

	local function read_pointer_position(on_position)
		--: is(on_position, Function({ Optional(Number), Number }, {}))
		--: returns()
		connection:request_reply(OPCODES.query_pointer, 0, u32(connection.root_window), function(reply)
			if not reply then return on_position(nil, 0) end
			on_position(read_i16(reply, 16) / desktop_state.display_scale, read_i16(reply, 18) / desktop_state.display_scale)
		end)
	end

	local function handle_event(event)
		--: is(event, String)
		--: returns()
		if desktop_state:handle_desktop_event(event) then desktop_state:update_monitors() end
		if read_u8(event, 0) % 128 ~= PROPERTY_NOTIFY or wire.read_u32(event, 4) ~= connection.root_window then return end
		for _, property_name in ipairs(CHANGED_PROPERTIES) do
			if wire.read_u32(event, 8) == connection:get_atom(property_name) then
				for _, callback in ipairs(change_callbacks) do callback() end
				return
			end
		end
	end

	local desktop_window_service = { read_desktop_snapshot = read_desktop_snapshot, focus_window = focus_window,
		read_pointer_position = read_pointer_position, subscribe_to_window_changes = function(callback)
			--: is(callback, Function({}, {}))
			change_callbacks[#change_callbacks + 1] = callback
		end, set_windows_hidden = nil, has_press_relative_pointer_positions = false,
		-- Both have to bypass the window manager for that, so the last opened one is on top.
		has_popups_above_pinned_windows = true, animates_gap_changes = false }
	--: is(desktop_window_service, desktop_window_positions.DesktopWindowService)
	return desktop_window_service, handle_event
end

-- Calls on_windows with the windows of all programs, or with nil if the window manager doesn't publish them.
function M.list_desktop_windows(connection, on_windows)
	--: is(connection, X11ServerConnection); is(on_windows, Function({ Optional(List(other_windows.WindowIdentity)) }, {}))
	--: returns()
	connection:load_atoms({ "_NET_WM_NAME", "_NET_WM_PID" })
	request_window_ids(connection, function(window_ids)
		if not window_ids then return on_windows(nil) end
		local windows, remaining_count = {}, #window_ids --: is(windows, List(other_windows.WindowIdentity))
		if remaining_count == 0 then return on_windows(windows) end
		for index, window_id in ipairs(window_ids) do
			local title, process_id = "", nil --: is(process_id, Optional(Number))
			connection:request_property(window_id, connection:get_atom("_NET_WM_NAME"), false, function(property_value)
				title = property_value and property_value.property_bytes or ""
			end)
			connection:request_property(window_id, connection:get_atom("_NET_WM_PID"), false, function(property_value)
				process_id = server_connections.list_property_numbers(property_value)[1]
			end)
			-- The name of the instance, and the class, each with a zero byte at the end (ICCCM 4.1.2.5).
			connection:request_property(window_id, connection:get_atom("WM_CLASS"), false, function(property_value)
				windows[index] = { title = title, process_id = process_id,
					application_id = property_value and property_value.property_bytes:match("^%Z*%z(%Z+)") or nil }
				remaining_count = remaining_count - 1
				if remaining_count == 0 then on_windows(not connection.disconnect_reason and windows or nil) end
			end)
		end
	end)
end

return M
