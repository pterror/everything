-- ui.desktop_keyboard_focus_mode against a settings portal within the test.
local support = ...

local call_errors = require("dbus.call_errors")
local desktop_keyboard_focus_mode = require("ui.desktop_keyboard_focus_mode")
local variant_values = require("dbus.variant_values")
local wire = require("dbus.marshaling")

local eq, memory = support.eq, support.memory

local T = {}

local function create_message(signature, write)
	local writer = wire.writer(memory)
	write(writer)
	return { message = { signature = signature }, body = wire.reader(memory, writer:bytes(), true, {}) }
end

local function create_focus_mode_variant(focus_mode) return variant_values.variant("s", variant_values.text(focus_mode)) end

-- Returns the watch, and the portal: its read_call_count, answer_focus_mode_read(focus_mode), fail_focus_mode_read() and change_portal_setting(key, focus_mode).
local function create_watch_of_portal()
	local portal = { read_call_count = 0 }
	local finish_focus_mode_read, hear_setting_changed
	local portal_object = {
		call = function(_, done)
			portal.read_call_count, finish_focus_mode_read = portal.read_call_count + 1, done
			return function() end
		end,
		hear = function(_, _, handler)
			hear_setting_changed = handler
			return function() end
		end,
	}
	function portal.answer_focus_mode_read(focus_mode)
		finish_focus_mode_read(create_message("v", function(writer) variant_values.write_variant(writer, create_focus_mode_variant(focus_mode)) end))
	end
	function portal.fail_focus_mode_read() finish_focus_mode_read(nil, call_errors.new("unfit", "")) end
	function portal.change_portal_setting(key, focus_mode)
		hear_setting_changed(create_message("ssv", function(writer)
			writer:s("org.gnome.desktop.wm.preferences")
			writer:s(key)
			variant_values.write_variant(writer, create_focus_mode_variant(focus_mode))
		end))
	end
	local watch = desktop_keyboard_focus_mode.create_keyboard_focus_mode_watch(function() return { object = function() return portal_object end } end)
	return watch, portal
end

function T.the_focus_moves_only_on_press_while_the_desktop_says_click()
	local watch, portal = create_watch_of_portal()
	eq(portal.read_call_count, 0, "nothing is asked before a window needs it")
	watch.start_watching_keyboard_focus_mode()
	watch.start_watching_keyboard_focus_mode()
	eq(portal.read_call_count, 1)
	eq(watch.does_keyboard_focus_move_only_on_press(), false, "before the answer")
	portal.answer_focus_mode_read("click")
	eq(watch.does_keyboard_focus_move_only_on_press(), true)
	portal.change_portal_setting("focus-mode", "sloppy")
	eq(watch.does_keyboard_focus_move_only_on_press(), false)
	portal.change_portal_setting("focus-mode", "click")
	portal.change_portal_setting("another-key", "mouse")
	eq(watch.does_keyboard_focus_move_only_on_press(), true)
end

function T.without_an_answer_the_pointer_may_move_the_focus()
	local watch, portal = create_watch_of_portal()
	watch.start_watching_keyboard_focus_mode()
	portal.fail_focus_mode_read()
	eq(watch.does_keyboard_focus_move_only_on_press(), false)
end

return T
