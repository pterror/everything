-- "Hide all windows" on Windows: takes the program's windows off the screen and out of the task bar, and shows them again. A window that
-- opens while the others are hidden is shown as usual. The search window is never hidden, as the windows can be shown again from it.
--
--   create_windows_os_window_hiding() -> WindowsOsWindowHiding

-- set_hidden_by_hide_all: Closes the popups when it hides. focus_after_showing: Gives the keyboard to the window unless it's minimized.
--: WindowsOsHideableWindow = { set_hidden_by_hide_all = Function({ Boolean }, {}), focus_after_showing = Function({}, {}) }
--: is_data_type(WindowsOsHideableWindow)
-- set_all_windows_hidden(is_hidden, done): As computer.platform_interface's set_windows_hidden.
--: WindowsOsWindowHiding = {
--:   add_hideable_window = Function({ WindowsOsHideableWindow }, {}), remove_hideable_window = Function({ WindowsOsHideableWindow }, {}),
--:   note_focused_window = Function({ WindowsOsHideableWindow }, {}),
--:   set_all_windows_hidden = Function({ Boolean, Function({ Boolean, Optional(String) }, {}) }, {}),
--: }

local M = {}

function M.create_windows_os_window_hiding()
	--: returns(WindowsOsWindowHiding)
	local open_windows = {} --: is(open_windows, List(WindowsOsHideableWindow))
	local are_windows_hidden = false
	local last_focused_window, window_focused_before_hiding = nil, nil
	--: is(last_focused_window, Optional(WindowsOsHideableWindow)); is(window_focused_before_hiding, Optional(WindowsOsHideableWindow))
	return {
		add_hideable_window = function(window) open_windows[#open_windows + 1] = window end,
		remove_hideable_window = function(window)
			for index, open_window in ipairs(open_windows) do
				if open_window == window then table.remove(open_windows, index) break end
			end
			if last_focused_window == window then last_focused_window = nil end
			if window_focused_before_hiding == window then window_focused_before_hiding = nil end
		end,
		note_focused_window = function(window) last_focused_window = window end,
		set_all_windows_hidden = function(is_hidden, done)
			if is_hidden == are_windows_hidden then return done(true) end
			are_windows_hidden = is_hidden
			-- Hiding one window moves the focus to another, so the last used one is remembered first.
			if is_hidden then window_focused_before_hiding = last_focused_window end
			for _, open_window in ipairs(open_windows) do open_window.set_hidden_by_hide_all(is_hidden) end
			local window_to_focus = window_focused_before_hiding
			if not is_hidden and window_to_focus then window_to_focus.focus_after_showing() end
			done(true)
		end,
	}
end

return M
