-- "Hide all windows" on compositors that let a program minimize windows and bring them back: labwc and others with
-- wlr-foreign-toplevel-management-unstable-v1, and COSMIC with cosmic-toplevel-management-unstable-v1 and ext-foreign-toplevel-list-v1.
-- xdg-shell alone isn't enough: xdg_toplevel.set_toplevel_minimized has no counterpart that shows the window again.
--
--   create_window_hiding_by_minimizing(connect_to_wayland, app_id, schedule, now_ms) -> WindowHidingByMinimizing
--     connect_to_wayland(): a new connection that the event loop serves (wayland.connection's keep_open_while). schedule:
--     linux.socket_event_loop's. app_id: of this program's windows, which is how they are told from those of other programs.
--   set_windows_hidden_by_minimizing(should_hide, report_result): report_result(true), or report_result(false, failure_reason).
--     failure_reason: for a person; nil: unknown.
--   show_window_hidden_by_minimizing(title_marker, set_title_marker): shows one window while the windows are hidden, and gives it the
--     keyboard. The others stay hidden. As all windows have the same app_id, the window is found in the list by its title:
--     set_title_marker(title_marker) makes the title end with it, and set_title_marker(nil) removes it again. Does nothing while the
--     windows aren't hidden.
--
-- Windows of the layer shell, such as the search window and notifications, aren't listed by these protocols, so they stay. Only the
-- windows that hiding minimized are shown again: one that was minimized before stays minimized, and one that opens while the others are
-- hidden is shown as usual.
--
-- niri and river list windows with wlr-foreign-toplevel-management but ignore its requests to minimize, so hiding fails there.
local connections = require("wayland.connection")
local wire = require("wayland.wire_format")

local u32, read_u32, read_string = wire.u32, wire.read_u32, wire.read_string

local M = {}

local UNSUPPORTED_DESKTOP_REASON = "not supported on this desktop"
-- Long enough for COSMIC, which sends the state of windows at most every 150 ms (cosmic-comp, src/lib.rs, refresh).
local COMPOSITOR_ANSWER_TIMEOUT_MS = 1000

local WLR_TOPLEVEL_MANAGER_INTERFACE = "zwlr_foreign_toplevel_manager_v1"
local EXT_TOPLEVEL_LIST_INTERFACE = "ext_foreign_toplevel_list_v1"
local COSMIC_TOPLEVEL_INFO_INTERFACE = "zcosmic_toplevel_info_v1"
local COSMIC_TOPLEVEL_MANAGER_INTERFACE = "zcosmic_toplevel_manager_v1"
-- zcosmic_toplevel_info_v1.get_cosmic_toplevel is there from this version on.
local COSMIC_TOPLEVEL_INFO_VERSION = 2
-- Values in the array of the event "state", the same in both protocols.
local MINIMIZED_STATE, ACTIVATED_STATE = 1, 2

-- A window of any program, as the compositor lists it.
-- is_toplevel_state_known: Whether is_toplevel_minimized and is_toplevel_activated are known.
--: ListedToplevel = {
--:   toplevel_app_id = Optional(String), toplevel_title = Optional(String), is_toplevel_state_known = Boolean, is_toplevel_minimized = Boolean, is_toplevel_activated = Boolean, is_toplevel_closed = Boolean,
--:   set_toplevel_minimized = Function({ Boolean }, {}), activate_toplevel = Function({}, {}),
--: }

--: SingleWindowShowRequest = { title_marker = String, set_title_marker = Function({ Optional(String) }, {}) }
--: WindowHidingByMinimizing = {
--:   set_windows_hidden_by_minimizing = Function({ Boolean, Function({ Boolean, Optional(String) }, {}) }, {}),
--:   show_window_hidden_by_minimizing = Function({ String, Function({ Optional(String) }, {}) }, {}),
--: }
local function has_state_value(payload, wanted)
	--: is(payload, String); is(wanted, Number)
	--: returns(Boolean)
	for offset = 4, read_u32(payload, 0), 4 do
		if read_u32(payload, offset) == wanted then return true end
	end
	return false
end

local function create_listed_toplevel()
	--: returns(ListedToplevel)
	return { toplevel_app_id = nil, toplevel_title = nil, is_toplevel_state_known = false, is_toplevel_minimized = false, is_toplevel_activated = false, is_toplevel_closed = false,
		set_toplevel_minimized = function() end, activate_toplevel = function() end }
end

-- Lists the windows with wlr-foreign-toplevel-management: add_listed_toplevel for each, handle_toplevel_change after each change.
local function list_wlr_toplevels(connection, manager_global, seat_id, add_listed_toplevel, handle_toplevel_change)
	--: is(connection, connections.Connection); is(manager_global, wire.Global); is(seat_id, Optional(Number))
	--: is(add_listed_toplevel, Function({ ListedToplevel }, {})); is(handle_toplevel_change, Function({}, {}))
	--: returns()
	connection:bind(manager_global, 1, function(manager_opcode, manager_payload)
		if manager_opcode ~= 0 then return end -- toplevel
		local toplevel_handle_id = read_u32(manager_payload, 0)
		local toplevel = create_listed_toplevel()
		toplevel.set_toplevel_minimized = function(is_toplevel_minimized)
			connection:send(toplevel_handle_id, is_toplevel_minimized and 2 or 3) -- set_minimized, unset_minimized
		end
		toplevel.activate_toplevel = function()
			if seat_id then connection:send(toplevel_handle_id, 4, u32(seat_id)) end -- activate
		end
		add_listed_toplevel(toplevel)
		-- The state is complete with the event "done".
		local is_toplevel_minimized, is_toplevel_activated = false, false
		connection:set_event_handler(toplevel_handle_id, function(opcode, payload)
			if opcode == 0 then -- title
				toplevel.toplevel_title = read_string(payload, 0)
			elseif opcode == 1 then -- app_id
				toplevel.toplevel_app_id = read_string(payload, 0)
			elseif opcode == 4 then -- state
				is_toplevel_minimized, is_toplevel_activated = has_state_value(payload, MINIMIZED_STATE), has_state_value(payload, ACTIVATED_STATE)
			elseif opcode == 5 then -- done
				toplevel.is_toplevel_minimized, toplevel.is_toplevel_activated, toplevel.is_toplevel_state_known = is_toplevel_minimized, is_toplevel_activated, true
				handle_toplevel_change()
			elseif opcode == 6 then -- closed
				toplevel.is_toplevel_closed = true
				connection:destroy(toplevel_handle_id, 7) -- destroy
				handle_toplevel_change()
			end
		end)
	end)
end

-- The same with COSMIC's protocols, which add the state and the requests to the list of ext-foreign-toplevel-list.
local function list_cosmic_toplevels(connection, toplevel_list_global, cosmic_info_global, manager_global, seat_id, add_listed_toplevel, handle_toplevel_change)
	--: is(connection, connections.Connection); is(toplevel_list_global, wire.Global); is(cosmic_info_global, wire.Global); is(manager_global, wire.Global)
	--: is(seat_id, Optional(Number)); is(add_listed_toplevel, Function({ ListedToplevel }, {})); is(handle_toplevel_change, Function({}, {}))
	--: returns()
	local cosmic_info_id = connection:bind(cosmic_info_global, COSMIC_TOPLEVEL_INFO_VERSION, function() end)
	local cosmic_manager_id = connection:bind(manager_global, 1, function() end)
	connection:bind(toplevel_list_global, 1, function(list_opcode, list_payload)
		if list_opcode ~= 0 then return end -- toplevel
		local toplevel_handle_id = read_u32(list_payload, 0)
		local toplevel = create_listed_toplevel()
		local cosmic_handle_id = connection:new_id()
		connection:send(cosmic_info_id, 1, u32(cosmic_handle_id) .. u32(toplevel_handle_id)) -- get_cosmic_toplevel
		toplevel.set_toplevel_minimized = function(is_toplevel_minimized)
			connection:send(cosmic_manager_id, is_toplevel_minimized and 5 or 6, u32(cosmic_handle_id)) -- set_minimized, unset_minimized
		end
		toplevel.activate_toplevel = function()
			if seat_id then connection:send(cosmic_manager_id, 2, u32(cosmic_handle_id) .. u32(seat_id)) end -- activate
		end
		add_listed_toplevel(toplevel)
		connection:set_event_handler(cosmic_handle_id, function(opcode, payload)
			if opcode ~= 8 then return end -- state
			toplevel.is_toplevel_minimized, toplevel.is_toplevel_activated = has_state_value(payload, MINIMIZED_STATE), has_state_value(payload, ACTIVATED_STATE)
			toplevel.is_toplevel_state_known = true
			handle_toplevel_change()
		end)
		connection:set_event_handler(toplevel_handle_id, function(opcode, payload)
			if opcode == 2 then -- title
				toplevel.toplevel_title = read_string(payload, 0)
				handle_toplevel_change()
			elseif opcode == 3 then -- app_id
				toplevel.toplevel_app_id = read_string(payload, 0)
				handle_toplevel_change()
			elseif opcode == 0 then -- closed
				toplevel.is_toplevel_closed = true
				connection:destroy(cosmic_handle_id, 0) -- destroy
				connection:destroy(toplevel_handle_id, 0) -- destroy
				handle_toplevel_change()
			end
		end)
	end)
end

function M.create_window_hiding_by_minimizing(connect_to_wayland, app_id, schedule, now_ms)
	--: is(connect_to_wayland, Function({}, { Optional(connections.Connection), Optional(String) })); is(app_id, String)
	--: is(schedule, Function({ Function({}, {}), Optional(Number) }, {})); is(now_ms, Function({}, { Number }))
	--: returns(WindowHidingByMinimizing)
	-- The connection exists from when hiding begins until the windows are shown.
	local connection = nil --: is(connection, Optional(connections.Connection))
	local listed_toplevels = {} --: is(listed_toplevels, List(ListedToplevel))
	local are_windows_hidden_now = false
	-- The windows that hiding minimized, in that order, and the one of them that was active, which is the last.
	local toplevels_minimized_by_hiding = {} --: is(toplevels_minimized_by_hiding, List(ListedToplevel))
	local toplevel_active_before_hiding = nil --: is(toplevel_active_before_hiding, Optional(ListedToplevel))
	-- Evaluates what is waited for, after each change.
	local check_awaited_answer = nil --: is(check_awaited_answer, Optional(Function({}, {})))
	-- The callbacks of the calls that arrived while hiding or showing.
	local callbacks_during_hiding_or_showing = nil --: is(callbacks_during_hiding_or_showing, Optional(List(Function({ Boolean, Optional(String) }, {}))))

	-- The windows that are to be shown one at a time, by the markers that their titles end with.
	local pending_single_window_show_requests = {} --: is(pending_single_window_show_requests, List(SingleWindowShowRequest))

	local function list_own_toplevels()
		--: returns(List(ListedToplevel))
		local own_toplevels = {} --: is(own_toplevels, List(ListedToplevel))
		for _, toplevel in ipairs(listed_toplevels) do
			if toplevel.toplevel_app_id == app_id and not toplevel.is_toplevel_closed then own_toplevels[#own_toplevels + 1] = toplevel end
		end
		return own_toplevels
	end

	local function show_toplevels_of_pending_requests()
		--: returns()
		for index = #pending_single_window_show_requests, 1, -1 do
			local show_request = pending_single_window_show_requests[index]
			for _, toplevel in ipairs(list_own_toplevels()) do
				local title = toplevel.toplevel_title
				if show_request and title and title:sub(-#show_request.title_marker) == show_request.title_marker then
					table.remove(pending_single_window_show_requests, index)
					-- It's no longer one of those that hiding minimized: if the user minimizes it again, showing the others leaves it.
					for hidden_index = #toplevels_minimized_by_hiding, 1, -1 do
						if toplevels_minimized_by_hiding[hidden_index] == toplevel then table.remove(toplevels_minimized_by_hiding, hidden_index) end
					end
					toplevel.set_toplevel_minimized(false)
					toplevel.activate_toplevel()
					show_request.set_title_marker(nil)
					show_request = nil
				end
			end
		end
	end

	local function handle_toplevel_change()
		--: returns()
		show_toplevels_of_pending_requests()
		local check_answer = check_awaited_answer
		if check_answer then check_answer() end
	end

	-- Calls on_answer(true) once is_answered() returns true, or on_answer(false) if it doesn't in time.
	local function wait_until(is_answered, on_answer)
		--: is(is_answered, Function({}, { Boolean })); is(on_answer, Function({ Boolean }, {}))
		--: returns()
		local is_waiting = true
		local function end_waiting(is_answered_in_time)
			--: is(is_answered_in_time, Boolean)
			--: returns()
			is_waiting, check_awaited_answer = false, nil
			on_answer(is_answered_in_time)
		end
		local function report_timeout()
			if is_waiting then end_waiting(false) end
		end
		schedule(report_timeout, now_ms() + COMPOSITOR_ANSWER_TIMEOUT_MS)
		check_awaited_answer = function()
			if not is_waiting or not is_answered() then return end
			schedule(report_timeout, nil)
			end_waiting(true)
		end
		check_awaited_answer()
	end

	local function disconnect_from_compositor()
		--: returns()
		local old_connection = connection
		connection, listed_toplevels, are_windows_hidden_now, check_awaited_answer = nil, {}, false, nil
		toplevels_minimized_by_hiding, toplevel_active_before_hiding = {}, nil
		for _, show_request in ipairs(pending_single_window_show_requests) do show_request.set_title_marker(nil) end
		pending_single_window_show_requests = {}
		-- This can run while the connection dispatches an event, so it's closed afterwards, as no longer needed.
		if old_connection then schedule(function() old_connection:dispatch_while_kept_open() end, now_ms()) end
	end

	local function report_to_all_callers(report_result, has_succeeded, failure_reason)
		--: is(report_result, Function({ Boolean, Optional(String) }, {})); is(has_succeeded, Boolean); is(failure_reason, Optional(String))
		--: returns()
		local waiting_callbacks = callbacks_during_hiding_or_showing or {}
		callbacks_during_hiding_or_showing = nil
		report_result(has_succeeded, failure_reason)
		for _, waiting_callback in ipairs(waiting_callbacks) do waiting_callback(has_succeeded, failure_reason) end
	end

	local function minimize_own_toplevels(report_result)
		--: is(report_result, Function({ Boolean, Optional(String) }, {}))
		--: returns()
		local toplevels_to_change = {} --: is(toplevels_to_change, List(ListedToplevel))
		for _, toplevel in ipairs(list_own_toplevels()) do
			if not toplevel.is_toplevel_minimized then
				if toplevel.is_toplevel_activated then
					toplevel_active_before_hiding = toplevel
				else
					toplevels_to_change[#toplevels_to_change + 1] = toplevel
				end
			end
		end
		-- Last, so that the compositor doesn't activate another of them meanwhile.
		if toplevel_active_before_hiding then toplevels_to_change[#toplevels_to_change + 1] = toplevel_active_before_hiding end
		for _, toplevel in ipairs(toplevels_to_change) do toplevel.set_toplevel_minimized(true) end
		wait_until(function()
			for _, toplevel in ipairs(toplevels_to_change) do
				if not toplevel.is_toplevel_minimized and not toplevel.is_toplevel_closed then return false end
			end
			return true
		end, function(are_all_minimized)
			if are_all_minimized then
				are_windows_hidden_now, toplevels_minimized_by_hiding = true, toplevels_to_change
				return report_to_all_callers(report_result, true)
			end
			local is_any_minimized = false
			for _, toplevel in ipairs(toplevels_to_change) do
				if toplevel.is_toplevel_minimized and not toplevel.is_toplevel_closed then
					is_any_minimized = true
					toplevel.set_toplevel_minimized(false)
				end
			end
			disconnect_from_compositor()
			report_to_all_callers(report_result, false, not is_any_minimized and UNSUPPORTED_DESKTOP_REASON or nil)
		end)
	end

	local function hide_windows(report_result)
		--: is(report_result, Function({ Boolean, Optional(String) }, {}))
		--: returns()
		local new_connection, connect_error = connect_to_wayland()
		if not new_connection then return report_to_all_callers(report_result, false, connect_error) end
		new_connection:wait_until_ready()
		local wlr_manager_global = new_connection:find_global(WLR_TOPLEVEL_MANAGER_INTERFACE)
		local toplevel_list_global, cosmic_info_global, manager_global = new_connection:find_global(EXT_TOPLEVEL_LIST_INTERFACE), new_connection:find_global(COSMIC_TOPLEVEL_INFO_INTERFACE), new_connection:find_global(COSMIC_TOPLEVEL_MANAGER_INTERFACE)
		local has_cosmic_protocols = toplevel_list_global ~= nil and cosmic_info_global ~= nil and manager_global ~= nil and cosmic_info_global.version >= COSMIC_TOPLEVEL_INFO_VERSION
		if not wlr_manager_global and not has_cosmic_protocols then
			new_connection:close()
			return report_to_all_callers(report_result, false, UNSUPPORTED_DESKTOP_REASON)
		end
		connection = new_connection
		new_connection:keep_open_while(function() return connection == new_connection end)
		local seat_global = new_connection:find_global("wl_seat")
		local seat_id = seat_global and (new_connection:bind(seat_global, 1, function() end)) or nil
		local function add_listed_toplevel(toplevel)
			--: is(toplevel, ListedToplevel)
			listed_toplevels[#listed_toplevels + 1] = toplevel
		end
		if wlr_manager_global then
			list_wlr_toplevels(new_connection, wlr_manager_global, seat_id, add_listed_toplevel, handle_toplevel_change)
		elseif toplevel_list_global and cosmic_info_global and manager_global then
			list_cosmic_toplevels(new_connection, toplevel_list_global, cosmic_info_global, manager_global, seat_id, add_listed_toplevel, handle_toplevel_change)
		end
		local are_all_listed = false
		new_connection:call_after_sync(function()
			are_all_listed = true
			handle_toplevel_change()
		end)
		wait_until(function()
			if not are_all_listed then return false end
			for _, toplevel in ipairs(list_own_toplevels()) do
				if not toplevel.is_toplevel_state_known then return false end
			end
			return true
		end, function(are_states_known)
			if are_states_known then return minimize_own_toplevels(report_result) end
			disconnect_from_compositor()
			report_to_all_callers(report_result, false)
		end)
	end

	local function show_windows(report_result)
		--: is(report_result, Function({ Boolean, Optional(String) }, {}))
		--: returns()
		local toplevels_to_change, toplevel_to_activate = {}, toplevel_active_before_hiding --: is(toplevels_to_change, List(ListedToplevel))
		-- The order stays, so the one that was active is the last: labwc raises and focuses each window that it brings back.
		for _, toplevel in ipairs(toplevels_minimized_by_hiding) do
			if toplevel.is_toplevel_minimized and not toplevel.is_toplevel_closed then toplevels_to_change[#toplevels_to_change + 1] = toplevel end
		end
		are_windows_hidden_now = false
		for _, toplevel in ipairs(toplevels_to_change) do toplevel.set_toplevel_minimized(false) end
		if toplevel_to_activate and not toplevel_to_activate.is_toplevel_closed then toplevel_to_activate.activate_toplevel() end
		wait_until(function()
			for _, toplevel in ipairs(toplevels_to_change) do
				if toplevel.is_toplevel_minimized and not toplevel.is_toplevel_closed then return false end
			end
			return true
		end, function(are_all_shown)
			if are_all_shown then
				disconnect_from_compositor()
				return report_to_all_callers(report_result, true)
			end
			are_windows_hidden_now = true
			report_to_all_callers(report_result, false)
		end)
	end

	local function set_windows_hidden(should_hide, report_result)
		--: is(should_hide, Boolean); is(report_result, Function({ Boolean, Optional(String) }, {}))
		--: returns()
		local queued_callbacks = callbacks_during_hiding_or_showing
		if queued_callbacks then
			queued_callbacks[#queued_callbacks + 1] = report_result
			return
		end
		-- The windows went away with the compositor.
		local old_connection = connection
		if old_connection and old_connection.disconnect_reason then disconnect_from_compositor() end
		if should_hide == are_windows_hidden_now then return report_result(true) end
		callbacks_during_hiding_or_showing = {}
		if should_hide then hide_windows(report_result) else show_windows(report_result) end
	end

	local function show_one_hidden_window(title_marker, set_title_marker)
		--: is(title_marker, String); is(set_title_marker, Function({ Optional(String) }, {}))
		--: returns()
		local current_connection = connection
		if not are_windows_hidden_now or not current_connection or current_connection.disconnect_reason then return end
		local show_request = { title_marker = title_marker, set_title_marker = set_title_marker } --: is(show_request, SingleWindowShowRequest)
		pending_single_window_show_requests[#pending_single_window_show_requests + 1] = show_request
		schedule(function()
			for index, pending_request in ipairs(pending_single_window_show_requests) do
				if pending_request == show_request then
					table.remove(pending_single_window_show_requests, index)
					return set_title_marker(nil)
				end
			end
		end, now_ms() + COMPOSITOR_ANSWER_TIMEOUT_MS)
		set_title_marker(title_marker)
	end

	return { set_windows_hidden_by_minimizing = set_windows_hidden, show_window_hidden_by_minimizing = show_one_hidden_window }
end

return M
