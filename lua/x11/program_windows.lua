-- The open windows of this program on an X server. Each has its own connection, and they share what is here.
--: local selection_transfers = require("x11.selection_transfer")
--: local server_connections = require("x11.server_connection")
--: local window_roles = require("window.window_role")
local window_properties = require("x11.window_properties")

-- set_hidden_by_program(is_hidden, takes_focus): Hides the window without closing it, or shows it again where it was. takes_focus: Whether it
--   gets the keyboard focus when it's shown.
-- last_input_time: The server's time of the last key press or click.
-- find_unmanaged_window_id(): Returns the X11 window's id if the window manager ignores the window, or nil.
-- find_pinned_level(): Returns nil for an ordinary window.
-- list_window_ids_from_bottom(): Returns the ids of the X11 windows of the window and its popups.
--: OpenX11Window = {
--:   set_hidden_by_program = Method({ Boolean, Boolean }, {}), last_input_time = Number,
--:   find_unmanaged_window_id = Method({}, { Optional(Number) }), find_pinned_level = Method({}, { Optional(window_roles.PinnedLevel) }),
--:   list_window_ids_from_bottom = Method({}, { List(Number) }),
--: }
--: is_data_type(OpenX11Window)
-- transfers_by_window: For copying and dragging between windows of this program.
--: X11ProgramWindows = { transfers_by_window = Map(Number, selection_transfers.X11SelectionTransfer), open_windows = List(OpenX11Window) }

local M = {}

function M.create_program_windows()
	--: returns(X11ProgramWindows)
	return { transfers_by_window = {}, open_windows = {} }
end

-- Hides all windows without closing them, or shows them where they were, with the last used one focused.
function M.set_windows_hidden(program_windows, is_hidden)
	--: is(program_windows, X11ProgramWindows); is(is_hidden, Boolean)
	--: returns()
	local last_used_window = nil --: is(last_used_window, Optional(OpenX11Window))
	for _, open_window in ipairs(program_windows.open_windows) do
		if not last_used_window or open_window.last_input_time > last_used_window.last_input_time then last_used_window = open_window end
	end
	for _, open_window in ipairs(program_windows.open_windows) do
		open_window:set_hidden_by_program(is_hidden, open_window == last_used_window)
	end
end

-- Puts the pinned windows of this program on their levels, above or below all ordinary windows. Only without a window manager, which does
-- this otherwise.
-- connection: One for all windows, so that the server gets the requests in this order.
function M.restack_pinned_windows(program_windows, connection)
	--: is(program_windows, X11ProgramWindows); is(connection, server_connections.X11ServerConnection)
	--: returns()
	for _, level in ipairs({ "behind windows", "behind all" }) do
		for _, open_window in ipairs(program_windows.open_windows) do
			if open_window:find_pinned_level() == level then
				local window_ids = open_window:list_window_ids_from_bottom()
				-- The popups go below the other windows before the window goes below them.
				for index = #window_ids, 1, -1 do
					local window_id = window_ids[index]
					if window_id then window_properties.lower_window(connection, window_id) end
				end
			end
		end
	end
	for _, level in ipairs({ "above windows", "above all" }) do
		for _, open_window in ipairs(program_windows.open_windows) do
			if open_window:find_pinned_level() == level then
				for _, window_id in ipairs(open_window:list_window_ids_from_bottom()) do window_properties.restack_window(connection, window_id, nil) end
			end
		end
	end
end

return M
