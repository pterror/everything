-- Hiding windows by minimizing them (wayland.window_hiding_by_minimizing), on the tests' own compositor with the toplevel protocols of
-- labwc and of COSMIC.
local handed = require("pdog_tests.handed")
local window_hiding_by_minimizing = require("wayland.window_hiding_by_minimizing")
local wire = require("wayland.wire_format")

local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)

local u32, read_u32, read_string, eq = wire.u32, wire.read_u32, wire.read_string, support.eq

local MINIMIZED, ACTIVATED = 1, 2

-- What the values are joined to, as eq compares no tables.
local function join_as_text(...)
	local texts = {}
	for index = 1, select("#", ...) do texts[index] = tostring((select(index, ...))) end
	return table.concat(texts, " ")
end

local function encode_toplevel_states(window)
	local states = (window.is_minimized and u32(MINIMIZED) or "") .. (window.is_activated and u32(ACTIVATED) or "")
	return u32(#states) .. states
end

-- A compositor that lists toplevel toplevel_windows and does what it's asked to with them. protocol: "wlr", "cosmic" or "none".
-- ignores_minimize: As niri and river do.
local function create_toplevel_compositor(protocol, ignores_minimize)
	local globals = { wl_seat = 1 }
	if protocol == "wlr" then globals.zwlr_foreign_toplevel_manager_v1 = 3 end
	if protocol == "cosmic" then globals.ext_foreign_toplevel_list_v1, globals.zcosmic_toplevel_info_v1, globals.zcosmic_toplevel_manager_v1 = 1, 3, 4 end
	-- Set below, once there is something to answer with.
	local answer_request = function() end --: is(answer_request, Function({ String, Number, Number, String }, {}))
	local comp = support.compositor.new({ globals = globals, on_request = function(interface, id, opcode, payload) answer_request(interface, id, opcode, payload) end })
	-- by_handle: The toplevel_windows by the id of the object that the requests about them name.
	local toplevel_windows, by_handle, activated, timers = {}, {}, {}, {}
	local listing_object_id, last_server_id = nil, 0xff000000

	local function send_state(window)
		if protocol == "wlr" then
			comp:event(window.id, 4, encode_toplevel_states(window))
			comp:event(window.id, 5)
		elseif window.cosmic_id then
			comp:event(window.cosmic_id, 8, encode_toplevel_states(window))
		end
	end

	local function announce_toplevel(window)
		last_server_id = last_server_id + 1
		window.id = last_server_id
		comp:add_server_object(window.id, protocol == "wlr" and "zwlr_foreign_toplevel_handle_v1" or "ext_foreign_toplevel_handle_v1")
		comp:event(listing_object_id, 0, u32(window.id))
		comp:event(window.id, protocol == "wlr" and 0 or 2, wire.string(window.name))
		comp:event(window.id, protocol == "wlr" and 1 or 3, wire.string(window.app_id))
		if protocol == "wlr" then
			by_handle[window.id] = window
			send_state(window)
		end
	end

	local function set_minimized(handle_id, is_minimized)
		local window = by_handle[handle_id]
		window.asked[#window.asked + 1] = is_minimized
		if ignores_minimize then return end
		window.is_minimized = is_minimized
		send_state(window)
	end

	answer_request = function(interface, id, opcode, payload)
		local listing_interface = protocol == "wlr" and "zwlr_foreign_toplevel_manager_v1" or "ext_foreign_toplevel_list_v1"
		local bound_interface, bound_interface_end = nil, 0
		if interface == "wl_registry" then bound_interface, bound_interface_end = read_string(payload, 4) end
		if bound_interface == listing_interface then
			-- The version comes between the name of the interface and the new object's id.
			listing_object_id = read_u32(payload, bound_interface_end + 4)
			for _, window in ipairs(toplevel_windows) do announce_toplevel(window) end
		elseif interface == "zwlr_foreign_toplevel_handle_v1" then
			if opcode == 2 or opcode == 3 then set_minimized(id, opcode == 2) end
			if opcode == 4 then activated[#activated + 1] = by_handle[id].name end
		elseif interface == "zcosmic_toplevel_info_v1" and opcode == 1 then
			local cosmic_id, toplevel_id = read_u32(payload, 0), read_u32(payload, 4)
			for _, window in ipairs(toplevel_windows) do
				if window.id == toplevel_id then
					window.cosmic_id, by_handle[cosmic_id] = cosmic_id, window
					send_state(window)
				end
			end
		elseif interface == "zcosmic_toplevel_manager_v1" then
			if opcode == 5 or opcode == 6 then set_minimized(read_u32(payload, 0), opcode == 5) end
			if opcode == 2 then activated[#activated + 1] = by_handle[read_u32(payload, 0)].name end
		end
	end

	local connection = nil
	local hiding = window_hiding_by_minimizing.create_window_hiding_by_minimizing(function()
		connection = comp:connect_without_window()
		return connection
	end, "org.example.Test", function(run, at) timers[run] = at end, function() return comp.now end)

	-- As the event loop: delivers what was sent, and runs the timers that are due.
	local function deliver_messages()
		repeat
			while comp:has_unreceived_events() and connection do
				connection:dispatch_while_kept_open()
				if connection.disconnect_reason or not connection.should_stay_connected then break end
			end
			local due = nil
			for run, at in pairs(timers) do
				if at <= comp.now then due = run end
			end
			if due then
				timers[due] = nil
				due()
			end
		until not due
	end

	local function open_toplevel(name, fields)
		local window = { name = name, app_id = "org.example.Test", is_minimized = false, is_activated = false, asked = {} }
		for key, value in pairs(fields or {}) do window[key] = value end
		toplevel_windows[#toplevel_windows + 1] = window
		if listing_object_id then announce_toplevel(window) end
		return window
	end

	local function set_windows_hidden_and_wait(should_hide)
		local outcome = {}
		hiding.set_windows_hidden_by_minimizing(should_hide, function(has_succeeded, failure_reason) outcome.has_succeeded, outcome.failure_reason = has_succeeded, failure_reason end)
		deliver_messages()
		if outcome.has_succeeded == nil then
			comp.now = comp.now + 1000
			deliver_messages()
		end
		return outcome
	end

	local function show_hidden_toplevel(window)
		hiding.show_window_hidden_by_minimizing(" #" .. window.name, function(title_marker)
			window.title_marker = title_marker
			comp:event(window.id, protocol == "wlr" and 0 or 2, wire.string(window.name .. (title_marker or "")))
			if protocol == "wlr" then send_state(window) end
		end)
		deliver_messages()
	end

	return { show_hidden_toplevel = show_hidden_toplevel, open_toplevel = open_toplevel, set_windows_hidden_and_wait = set_windows_hidden_and_wait, deliver_messages = deliver_messages, activated = activated, 
		is_connection_closed = function() return comp:is_connection_closed() end }
end

local function hides_and_shows(protocol)
	local compositor = create_toplevel_compositor(protocol)
	local front = compositor.open_toplevel("front", { is_activated = true })
	local back = compositor.open_toplevel("back")
	local minimized_before = compositor.open_toplevel("minimized before", { is_minimized = true })
	local other_program = compositor.open_toplevel("of another program", { app_id = "org.example.Other" })

	eq(compositor.set_windows_hidden_and_wait(true).has_succeeded, true)
	eq(join_as_text(front.is_minimized, back.is_minimized, other_program.is_minimized), "true true false")
	eq(join_as_text(#minimized_before.asked, #other_program.asked), "0 0")

	local opened_meanwhile = compositor.open_toplevel("opened meanwhile")
	compositor.deliver_messages()
	eq(join_as_text(opened_meanwhile.is_minimized, #opened_meanwhile.asked), "false 0")

	eq(compositor.set_windows_hidden_and_wait(false).has_succeeded, true)
	eq(join_as_text(front.is_minimized, back.is_minimized, minimized_before.is_minimized), "false false true")
	eq(#opened_meanwhile.asked, 0)
	eq(table.concat(compositor.activated, ", "), "front")
	eq(compositor.is_connection_closed(), true)
end

local function shows_one_hidden_window(protocol)
	local compositor = create_toplevel_compositor(protocol)
	local front = compositor.open_toplevel("front", { is_activated = true })
	local back = compositor.open_toplevel("back")
	eq(compositor.set_windows_hidden_and_wait(true).has_succeeded, true)

	compositor.show_hidden_toplevel(back)
	eq(join_as_text(back.is_minimized, front.is_minimized, back.title_marker), "false true nil")
	eq(table.concat(compositor.activated, ", "), "back")

	-- Minimized again by the user, it stays so when the others are shown.
	back.is_minimized = true
	eq(compositor.set_windows_hidden_and_wait(false).has_succeeded, true)
	eq(join_as_text(front.is_minimized, back.is_minimized), "false true")
end

local function shows_the_rest_after_every_window_was_shown_one_at_a_time()
	local compositor = create_toplevel_compositor("wlr")
	local window = compositor.open_toplevel("only")
	eq(compositor.set_windows_hidden_and_wait(true).has_succeeded, true)
	compositor.show_hidden_toplevel(window)
	eq(compositor.set_windows_hidden_and_wait(false).has_succeeded, true)
	eq(window.is_minimized, false)
end

local function fails_as_unsupported(protocol, ignores_minimize)
	local compositor = create_toplevel_compositor(protocol, ignores_minimize)
	compositor.open_toplevel("front", { is_activated = true })
	local outcome = compositor.set_windows_hidden_and_wait(true)
	eq(join_as_text(outcome.has_succeeded, outcome.failure_reason), "false not supported on this desktop")
end

return {
	["hides and shows with wlr-foreign-toplevel-management"] = function() hides_and_shows("wlr") end,
	["hides and shows with COSMIC's protocols"] = function() hides_and_shows("cosmic") end,
	["shows one hidden window with wlr-foreign-toplevel-management"] = function() shows_one_hidden_window("wlr") end,
	["shows one hidden window with COSMIC's protocols"] = function() shows_one_hidden_window("cosmic") end,
	["succeeds in showing the rest when none is still hidden"] = shows_the_rest_after_every_window_was_shown_one_at_a_time,
	["fails where minimizing is ignored"] = function() fails_as_unsupported("wlr", true) end,
	["fails without a protocol for it"] = function() fails_as_unsupported("none") end,
}
