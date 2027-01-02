-- Watches whether the keyboard focus of the desktop moves only when something is pressed, or also with the pointer. GNOME says it in
-- org.gnome.desktop.wm.preferences, key focus-mode: "click", "sloppy" or "mouse". The settings portal (org.freedesktop.portal.Settings)
-- of xdg-desktop-portal-gnome passes it on.
local settings_portal = require("dbus.made.org_freedesktop_portal_Settings")
local services = require("dbus.service")
local values = require("dbus.variant_values")

local M = {}

local PORTAL_OBJECT_PATH, SETTING_NAMESPACE, SETTING_KEY = "/org/freedesktop/portal/desktop", "org.gnome.desktop.wm.preferences", "focus-mode"
local READ_CALL_OPTIONS = { timeout_ms = 10000 } --: is(READ_CALL_OPTIONS, services.CallOptions)

-- start_watching_keyboard_focus_mode(): Asks for the setting and follows its changes. Calls after the first one do nothing.
-- does_keyboard_focus_move_only_on_press(): false until the desktop has said so.
--: KeyboardFocusModeWatch = { start_watching_keyboard_focus_mode = Function({}, {}), does_keyboard_focus_move_only_on_press = Function({}, { Boolean }) }

-- Before version 2 of the portal, the value was wrapped in an additional variant.
local function unwrap_variant(value)
	--: is(value, values.Value)
	--: returns(values.Value)
	if value.discriminator == "variant" then return unwrap_variant(value.value) end
	return value
end

-- get_portal_service(): "org.freedesktop.portal.Desktop" on the session bus.
function M.create_keyboard_focus_mode_watch(get_portal_service)
	--: is(get_portal_service, Function({}, { services.Service }))
	--: returns(KeyboardFocusModeWatch)
	local is_watching, moves_only_on_press = false, false
	local function set_focus_mode(value)
		--: is(value, values.Value)
		--: returns()
		moves_only_on_press = values.as_text(unwrap_variant(value)) == "click"
	end
	return { start_watching_keyboard_focus_mode = function()
		if is_watching then return end
		is_watching = true
		local object = get_portal_service().object(PORTAL_OBJECT_PATH)
		settings_portal.hear.SettingChanged(object, function(setting_changed_signal)
			if setting_changed_signal and setting_changed_signal.namespace == SETTING_NAMESPACE and setting_changed_signal.key == SETTING_KEY then
				set_focus_mode(setting_changed_signal.value)
			end
		end)
		settings_portal.call.Read(object, SETTING_NAMESPACE, SETTING_KEY, READ_CALL_OPTIONS, function(read_answer) if read_answer then set_focus_mode(read_answer.value) end end)
	end, does_keyboard_focus_move_only_on_press = function() return moves_only_on_press end }
end

return M
