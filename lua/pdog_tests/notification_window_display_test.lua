-- Notifications in windows of the app (pdog.notification_window_display, pdog.startup.notification_window), with its theme, on the tests' own
-- compositor.
local handed = require("pdog_tests.handed")
local coroutine_condition_variable = require("coroutine_condition_variable")
local coroutine_tasks = require("coroutine_tasks")
local appearances = require("pdog.appearance")
local layered_settings = require("pdog.layered_settings")
local own_settings = require("pdog.settings")
local persons = require("ui.user_preferences")
local shipped = require("pdog.default_configuration")
local shows = require("ui.window")
local notification_window_display = require("pdog.notification_window_display")
local notification_windows = require("pdog.notification_window")
local pinned_notification_window = require("pdog.startup.notification_window")
local wire = require("wayland.wire_format")

local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)

local u32, eq = wire.u32, support.eq

-- Shows a notification, does one step per frame, and returns what became of it: the response, or nil if it's still shown after the last step.
-- create_steps(press, expire, remove) -> the steps
local function respond(urgency, display_duration, create_steps)
	local comp = support.compositor.new({ globals = { wl_seat = 8 } })
	local response, displayed, continue_timer, duration_ms, window_role, display = nil, nil, nil, nil, nil, nil
	local function press(x, y)
		comp:event(comp:id("wl_pointer"), 2, u32(0) .. u32(x * 256) .. u32(y * 256))
		comp:event(comp:id("wl_pointer"), 5, "")
		comp:click_left_pointer_button()
	end
	local steps = create_steps(press, function() if continue_timer then continue_timer(true) end end, function() coroutine_tasks.start_task(function() display.remove_displayed_notification(displayed) end) end)
	local at, still_shown = 0, {}
	comp.waiting = function()
		comp:frame()
		comp:release()
		at = at + 1
		if at == 1 then comp:event(comp:id("wl_seat"), 0, u32(1))
		elseif at == 2 then comp:event(comp:id("wl_pointer"), 0, u32(7) .. u32(comp.surface) .. u32(0) .. u32(0))
		elseif steps[at - 2] then steps[at - 2]()
		elseif at > #steps + 6 then error(still_shown, 0) end
		return true
	end
	local windows = shows.new({ now_ms = function() return comp.now end, find_window_role_error = function() return nil end, open_window = function(options, role)
		window_role = role
		return comp:open({ width = options.width, height = options.height }), nil
	end, garbage_collection_scheduler = support.never_collecting_garbage_collection_scheduler })
	local function nothing() end
	local settings = own_settings.new({ description = { names = {}, initially_expanded_paths = {}, has_all = true }, now_ms = function() return 0 end, wake = nothing, told = nothing, problem = nothing,
		read = function() return "" end, write = nothing })
	local layered, settings_document_store = layered_settings.create_layered_settings({ settings_for_everything = settings, settings_of_device = settings, show_changed_layer = function() end })
	local look = appearances.new({ first = shipped.default_appearance, settings = layered, settings_document_store = settings_document_store, usual_font = support.style(16).fonts })
	local function fail(message) error(message, 0) end
	display = notification_window_display.create_notification_window_display({ create_notification_window = function(description)
			return pinned_notification_window.create_pinned_notification_window({ app_windows = windows, notification_user_preferences = persons.new(support.style(16).fonts, 1, false), notification_key_bindings = {},
				get_notification_theme = function() return look.get_theme(nil, nil) end, log_notification_window_error = fail }, description)
		end, create_condition_variable = coroutine_condition_variable.create_condition_variable, log_notification_display_error = fail,
		delay_timer = { wait_for_duration = function(ms)
			duration_ms = ms
			return coroutine_tasks.await(function(continue) continue_timer = continue end), nil
		end } })
	coroutine_tasks.start_task(function()
		displayed = display.display_notification({ notification_sender_name = "Mail", notification_title = "Title", notification_body = "Two\nlines", notification_urgency = urgency, notification_action_labels = { "Yes", "No" },
			notification_display_duration = display_duration })
		response = display.await_displayed_notification_response(displayed)
	end)
	local ok, why = pcall(windows.run, windows)
	if not ok and why ~= still_shown then error(why, 0) end
	return response, duration_ms, window_role
end

-- Where the buttons are depends on the font, so these press upward from the window's lower edge until one is hit.
local function press_upward(x)
	return function(press)
		local steps = {}
		for y = 205, 110, -8 do steps[#steps + 1] = function() press(x, y) end end
		return steps
	end
end

local T = {}

function T.a_press_on_the_text_activates_it_and_the_window_is_pinned()
	local response, _, window_role = respond("critical", "decided by notifier", function(press)
		local steps = {}
		for y = 50, 100, 12 do steps[#steps + 1] = function() press(60, y) end end
		return steps
	end)
	assert(response and response.discriminator == "activated")
	assert(window_role.discriminator == "pinned" and window_role.keyboard_focus_mode == "when clicked")
end

function T.its_buttons_choose_an_action_or_dismiss_it()
	local found = {}
	for x = 40, 340, 20 do
		local response = respond("critical", "decided by notifier", press_upward(x))
		if response and response.discriminator == "action chosen" then found[response.chosen_action_index] = true end
		if response and response.discriminator == "dismissed" then found.dismissed = true end
	end
	assert(found[1] and found[2] and found.dismissed)
end

function T.it_expires_when_it_should_and_never_if_it_is_critical_or_stays_until_closed()
	local function expire_it(_, expire) return { expire } end
	local response, duration_ms = respond("normal", "decided by notifier", expire_it)
	assert(response and response.discriminator == "expired" and duration_ms == 10000)
	response, duration_ms = respond("normal", 5000, expire_it)
	assert(response and response.discriminator == "expired" and duration_ms == 5000)
	response, duration_ms = respond("normal", "until closed", expire_it)
	assert(response == nil and duration_ms == nil)
	response, duration_ms = respond("critical", "decided by notifier", expire_it)
	assert(response == nil and duration_ms == nil)
end

function T.the_windows_below_a_closed_one_move_up()
	local opened_windows = {} --: is(opened_windows, List({ opened_window_description = notification_windows.NotificationWindowDescription, opened_window_top_px = Number }))
	local display = notification_window_display.create_notification_window_display({ create_notification_window = function(description)
			local opened_window = { opened_window_description = description, opened_window_top_px = description.notification_window_top_px }
			opened_windows[#opened_windows + 1] = opened_window
			return { move_notification_window = function(top_px) opened_window.opened_window_top_px = top_px end, find_screen_height_for_notification_windows_px = function() return nil end, close_notification_window = function() end }, nil
		end, create_condition_variable = coroutine_condition_variable.create_condition_variable, log_notification_display_error = function() end,
		delay_timer = { wait_for_duration = function() return true, nil end } })
	local function show_notification(body)
		--: is(body, String)
		display.display_notification({ notification_sender_name = "Mail", notification_title = "Title", notification_body = body, notification_urgency = "normal", notification_action_labels = {},
			notification_display_duration = "until closed" })
	end
	for _, body in ipairs({ "One", "Two\nTwo\nTwo", "Three" }) do show_notification(body) end
	local first, second, third = assert(opened_windows[1]), assert(opened_windows[2]), assert(opened_windows[3])
	local first_top_px, second_top_px = first.opened_window_top_px, second.opened_window_top_px
	assert(first_top_px < second_top_px and second_top_px < third.opened_window_top_px)
	second.opened_window_description.on_notification_window_dismissed()
	assert(first.opened_window_top_px == first_top_px and third.opened_window_top_px == second_top_px)
	first.opened_window_description.on_notification_window_dismissed()
	assert(third.opened_window_top_px == first_top_px)
	show_notification("Four")
	assert(assert(opened_windows[4]).opened_window_top_px > third.opened_window_top_px)
end

function T.those_that_dont_fit_on_the_screen_wait_and_their_time_begins_when_they_open()
	local opened_descriptions = {} --: is(opened_descriptions, List(notification_windows.NotificationWindowDescription))
	local begun_waits = {} --: is(begun_waits, List(Number))
	local display = notification_window_display.create_notification_window_display({ create_notification_window = function(description)
			opened_descriptions[#opened_descriptions + 1] = description
			return { move_notification_window = function() end, find_screen_height_for_notification_windows_px = function() return 400 end, close_notification_window = function() end }, nil
		end, create_condition_variable = coroutine_condition_variable.create_condition_variable, log_notification_display_error = function() end,
		delay_timer = { wait_for_duration = function(ms)
			begun_waits[#begun_waits + 1] = ms
			return coroutine_tasks.await(function() end), nil
		end } })
	local function show_notification(title)
		--: is(title, String)
		return display.display_notification({ notification_sender_name = "Mail", notification_title = title, notification_body = "", notification_urgency = "normal", notification_action_labels = {},
			notification_display_duration = 5000 })
	end
	local function dismiss(number)
		--: is(number, Number)
		assert(opened_descriptions[number]).on_notification_window_dismissed()
	end
	-- Two windows without a body fit above 400.
	show_notification("One") show_notification("Two")
	local third = assert(show_notification("Three"))
	show_notification("Four")
	eq(#opened_descriptions, 2) eq(#begun_waits, 2)
	display.remove_displayed_notification(third)
	eq(#opened_descriptions, 2, "nothing opens without space")
	dismiss(1)
	eq(#opened_descriptions, 3) eq(#begun_waits, 3)
	eq(assert(opened_descriptions[3]).notification_window_title, "Four")
	eq(assert(opened_descriptions[3]).notification_window_top_px, assert(opened_descriptions[2]).notification_window_top_px)
end

function T.it_can_be_removed()
	local response = respond("critical", "decided by notifier", function(_, _, remove) return { remove } end)
	assert(response and response.discriminator == "withdrawn")
end

return T
