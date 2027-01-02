-- Which settings count for what the windows show, so that a view beside a window can show and change them, including those of the window's tab.
local changes = require("object_store.change_tracking")
--: local settings_editors = require("pdog.settings_editor")

local M = {}

-- find_settings_subject(address): of the tab that showed this last, or nil if none does. Reads are recorded, as the tabs change.
-- add_window(get_shown_address, get_settings_subject): returns what removes it again. get_settings_subject: returns nil while the window shows nothing yet.
-- report_change(): a window shows something else, or was used.
--: SettingsSubjectsOfWindows = {
--:   find_settings_subject = Function({ String }, { Optional(settings_editors.SettingsSubject) }),
--:   add_window = Function({ Function({}, { String }), Function({}, { Optional(settings_editors.SettingsSubject) }) }, { Function({}, {}) }),
--:   report_change = Function({}, {}),
--: }
--: is_data_type(SettingsSubjectsOfWindows)
--: SettingsSubjectsOfWindowsDependency = { settings_subjects_of_windows = SettingsSubjectsOfWindows }
--: is_data_type(SettingsSubjectsOfWindowsDependency)

function M.create_settings_subjects_of_windows()
	--: returns(SettingsSubjectsOfWindows)
	--: WindowWithSettings = { get_shown_address = Function({}, { String }), get_settings_subject = Function({}, { Optional(settings_editors.SettingsSubject) }) }
	--: is_data_type(WindowWithSettings)
	local change_log, windows = changes.create_change_log(), {} --: is(windows, List(WindowWithSettings))
	local function report_change()
		--: returns()
		change_log:record_change("windows")
	end
	return { report_change = report_change, find_settings_subject = function(address)
		change_log:record_read("windows")
		for i = #windows, 1, -1 do
			local window = windows[i]
			if window and window.get_shown_address() == address then
				local subject = window.get_settings_subject()
				if subject then return subject end
			end
		end
		return nil
	end, add_window = function(get_shown_address, get_settings_subject)
		local added_window = { get_shown_address = get_shown_address, get_settings_subject = get_settings_subject } --: is(added_window, WindowWithSettings)
		windows[#windows + 1] = added_window
		report_change()
		return function()
			for i, window in ipairs(windows) do
				if window == added_window then
					table.remove(windows, i)
					break
				end
			end
			report_change()
		end
	end }
end

return M
