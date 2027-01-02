-- Dragging data from a window of this program to any window (XDND 5, https://www.freedesktop.org/wiki/Specifications/XDND/). The window
-- passes the positions of the pointer or finger here.
local data_exchange = require("window.data_exchange")
--: local selection_transfers = require("x11.selection_transfer")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local u16, u32, read_u32 = wire.u16, wire.u32, wire.read_u32
local OPCODES = server_connections.OPCODES

--: local DataSource = data_exchange.DataSource
-- drop_protocol_version: nil if the window doesn't accept drops. message_window: Receives the messages, which can be a proxy.
--: PossibleDropWindow = { supported_drop_version = Optional(Number), message_window = Number, is_desktop_background = Boolean }
-- is_waiting_for_status: Whether the answer to the last position is missing. The next position is only sent after it.
--: CurrentDropWindow = {
--:   drop_window_id = Number, drop_message_window = Number, drop_protocol_version = Number, is_waiting_for_status = Boolean,
--:   is_drop_accepted = Boolean,
--: }

--: DraggedPosition = { root_x = Number, root_y = Number, position_time = Number }

local M = {}

local XDND_VERSION, MIN_XDND_VERSION = 5, 3
-- Each message contains up to 3 types. More are in a property.
local TYPES_IN_MESSAGE = 3
-- How long the other program may take to answer a position after the button was released, and to read the data after the drop.
local STATUS_TIMEOUT_MS, FINISH_TIMEOUT_MS = 2000, 30000
local MAX_WINDOW_DEPTH = 32
local ATOM_NAMES = { "XdndSelection", "XdndAware", "XdndProxy", "XdndTypeList", "XdndActionList", "XdndEnter", "XdndPosition",
	"XdndStatus", "XdndLeave", "XdndDrop", "XdndFinished", "XdndActionCopy", "XdndActionMove", "_NET_WM_WINDOW_TYPE",
	"_NET_WM_WINDOW_TYPE_DESKTOP" }

local function do_nothing() end

-- phase: "dragging", "released" (waits for the answer to the last position), "dropped" (waits until the data was read), or "ended".
-- windows_by_id: What is known about the windows that the pointer was on.
-- is_position_outdated: Whether the target doesn't know the latest position yet.
local X11DragSource = {}
X11DragSource.__index = X11DragSource

function X11DragSource:send_drag_message(message_type, values)
	--: is(message_type, String); is(values, List(Number))
	--: returns()
	local target = self.current_target
	if target then
		self.connection:send_client_message(target.drop_message_window, 0, target.drop_window_id, message_type, values)
	end
end

function X11DragSource:end_drag(end_reason)
	--: is(end_reason, data_exchange.OfferEndReason)
	--: returns()
	if self.phase == "ended" then return end
	self.phase, self.current_target = "ended", nil
	self.transfer:provide_selection("XdndSelection", nil, self.start_time, do_nothing)
	self.on_drag_ended(end_reason)
end

-- Ends the drag without a drop.
function X11DragSource:cancel()
	--: returns()
	if self.phase ~= "dropped" then self:send_drag_message("XdndLeave", { self.transfer.transfer_window, 0, 0, 0, 0 }) end
	self:end_drag("canceled")
end

-- Finding the window

-- Calls on_known(the window's properties), immediately if they're known.
function X11DragSource:look_up_window(window_id, on_known)
	--: is(window_id, Number); is(on_known, Function({ PossibleDropWindow }, {}))
	--: returns()
	local known, connection = self.windows_by_id[window_id], self.connection
	if known then return on_known(known) end
	local version, proxy_window, is_desktop = nil, window_id, false --: is(version, Optional(Number))
	connection:request_property(window_id, connection:get_atom("_NET_WM_WINDOW_TYPE"), false, function(property_value)
		for _, type_atom in ipairs(server_connections.list_property_numbers(property_value)) do
			is_desktop = is_desktop or type_atom == connection:get_atom("_NET_WM_WINDOW_TYPE_DESKTOP")
		end
	end)
	local function read_version()
		--: returns()
		connection:request_property(proxy_window, connection:get_atom("XdndAware"), false, function(property_value)
			version = server_connections.list_property_numbers(property_value)[1]
			if version and version < MIN_XDND_VERSION then version = nil end
			local possible = { supported_drop_version = version, message_window = proxy_window, is_desktop_background = is_desktop }
			--: is(possible, PossibleDropWindow)
			self.windows_by_id[window_id] = possible
			on_known(possible)
		end)
	end
	connection:request_property(window_id, connection:get_atom("XdndProxy"), false, function(property_value)
		local candidate = server_connections.list_property_numbers(property_value)[1]
		if not candidate or candidate == 0 then return read_version() end
		-- The property can be left over from a program that has ended. A valid proxy names itself.
		connection:request_property(candidate, connection:get_atom("XdndProxy"), false, function(confirmation)
			if server_connections.list_property_numbers(confirmation)[1] == candidate then proxy_window = candidate end
			read_version()
		end)
	end)
end

-- Calls on_found(the window that accepts drops or nil, its properties, whether there is only the desktop's background).
function X11DragSource:find_window_at(position, on_found)
	--: is(position, DraggedPosition); is(on_found, Function({ Optional(Number), Optional(PossibleDropWindow), Boolean }, {}))
	--: returns()
	local connection, is_background = self.connection, true
	local function search_children(parent_window, depth)
		--: is(parent_window, Number); is(depth, Number)
		--: returns()
		connection:request_reply(OPCODES.translate_coordinates, 0, u32(connection.root_window) .. u32(parent_window) .. u16(position.root_x)
			.. u16(position.root_y), function(reply)
				local child = reply and read_u32(reply, 8) or 0
				if child == 0 or depth > MAX_WINDOW_DEPTH then return on_found(nil, nil, is_background) end
				self:look_up_window(child, function(possible)
					if possible.supported_drop_version then return on_found(child, possible, false) end
					-- The window of the desktop's background can be a child of a frame.
					is_background = possible.is_desktop_background
					search_children(child, depth + 1)
				end)
			end)
	end
	search_children(connection.root_window, 0)
end

-- Positions

function X11DragSource:enter_window(window_id, possible)
	--: is(window_id, Optional(Number)); is(possible, Optional(PossibleDropWindow))
	--: returns()
	local target = self.current_target
	if (target and target.drop_window_id) == window_id then return end
	self:send_drag_message("XdndLeave", { self.transfer.transfer_window, 0, 0, 0, 0 })
	self.current_target = nil
	self.on_acceptance_changed(false)
	local version = possible and possible.supported_drop_version
	if not window_id or not possible or not version then return end
	local new_target = { drop_window_id = window_id, drop_message_window = possible.message_window,
		drop_protocol_version = math.min(version, XDND_VERSION), is_waiting_for_status = false, is_drop_accepted = false }
	--: is(new_target, CurrentDropWindow)
	self.current_target = new_target
	local types, connection = self.data_source.media_types, self.connection
	local values = { self.transfer.transfer_window, math.min(version, XDND_VERSION) * 2 ^ 24 + (#types > TYPES_IN_MESSAGE and 1 or 0) }
	--: is(values, List(Number))
	for index = 1, TYPES_IN_MESSAGE do
		local media_type = types[index]
		values[#values + 1] = media_type and connection:get_atom(media_type) or 0
	end
	self:send_drag_message("XdndEnter", values)
end

function X11DragSource:send_position()
	--: returns()
	local target, position = self.current_target, self.latest_position
	if not target then return end
	if target.is_waiting_for_status then
		self.is_position_outdated = true
		return
	end
	target.is_waiting_for_status, self.is_position_outdated = true, false
	self:send_drag_message("XdndPosition", { self.transfer.transfer_window, 0, position.root_x % 65536 * 65536 + position.root_y % 65536,
		position.position_time, self.connection:get_atom(self.allows_move and "XdndActionMove" or "XdndActionCopy") })
end

-- Finds the window at the latest position and informs it. Only one search runs at a time.
function X11DragSource:update_target()
	--: returns()
	if self.is_searching or self.phase == "ended" or self.phase == "dropped" then return end
	self.is_searching, self.is_position_outdated = true, false
	local position = self.latest_position
	self:find_window_at(position, function(window_id, possible, is_background)
		self.is_searching = false
		if self.phase ~= "dragging" and self.phase ~= "released" then return end
		if self.latest_position ~= position then return self:update_target() end
		self.is_over_background = is_background
		self:enter_window(window_id, possible)
		self:send_position()
		self:drop_if_possible()
	end)
end

-- Call this when the pointer moves. In device pixels of the root window.
function X11DragSource:move_to(root_x, root_y, position_time)
	--: is(root_x, Number); is(root_y, Number); is(position_time, Number)
	--: returns()
	if self.phase ~= "dragging" then return end
	local position = { root_x = math.floor(root_x), root_y = math.floor(root_y), position_time = position_time } --: is(position, DraggedPosition)
	self.latest_position, self.is_position_outdated = position, true
	self:update_target()
end

-- Drop

-- Call this when the button is released.
function X11DragSource:release()
	--: returns()
	if self.phase ~= "dragging" then return end
	self.phase, self.drag_deadline_ms = "released", self.now_ms() + STATUS_TIMEOUT_MS
	self:drop_if_possible()
end

-- Drops the data after the release, once the target has answered the last position.
function X11DragSource:drop_if_possible()
	--: returns()
	local target = self.current_target
	if self.phase ~= "released" or self.is_searching or target and target.is_waiting_for_status then return end
	if not target then return self:end_drag(self.is_over_background and "dropped outside" or "canceled") end
	if not target.is_drop_accepted then return self:cancel() end
	self.phase, self.drag_deadline_ms = "dropped", self.now_ms() + FINISH_TIMEOUT_MS
	self:send_drag_message("XdndDrop", { self.transfer.transfer_window, 0, self.latest_position.position_time, 0, 0 })
end

-- Returns false if the client message doesn't belong to this drag.
function X11DragSource:handle_drag_answer(event)
	--: is(event, String)
	--: returns(Boolean)
	local connection, target, message_type = self.connection, self.current_target, read_u32(event, 8)
	local is_status = message_type == connection:get_atom("XdndStatus")
	if read_u32(event, 4) ~= self.transfer.transfer_window or not is_status and message_type ~= connection:get_atom("XdndFinished") then
		return false
	end
	if not target or read_u32(event, 12) ~= target.drop_window_id then return true end
	if is_status then
		local is_accepted = read_u32(event, 16) % 2 == 1
		target.is_waiting_for_status = false
		if is_accepted ~= target.is_drop_accepted then
			target.is_drop_accepted = is_accepted
			self.on_acceptance_changed(is_accepted)
		end
		if self.is_position_outdated then self:update_target() else self:drop_if_possible() end
	elseif self.phase == "dropped" then
		-- Before version 5, the message doesn't say whether the data was accepted.
		self:end_drag((target.drop_protocol_version < 5 or read_u32(event, 16) % 2 == 1) and "accepted" or "canceled")
	end
	return true
end

-- Returns when run_timers has to be called, or nil.
function X11DragSource:get_next_deadline_ms()
	--: returns(Optional(Number))
	return (self.phase == "released" or self.phase == "dropped") and self.drag_deadline_ms or nil
end

function X11DragSource:run_timers(now_ms)
	--: is(now_ms, Number)
	--: returns()
	local deadline_ms = self:get_next_deadline_ms()
	if deadline_ms and now_ms >= deadline_ms then self:cancel() end
end

-- transfer: Its window is the source, and owns the dragged data.
-- allows_move: Whether the target may move files.
-- on_acceptance_changed(is_accepted): Called when the window at the pointer starts or stops accepting the data.
-- on_drag_ended(end_reason): Called once.
function M.start_drag(connection, transfer, data_source, start_time, allows_move, now_ms, on_acceptance_changed, on_drag_ended)
	--: is(connection, server_connections.X11ServerConnection); is(transfer, selection_transfers.X11SelectionTransfer)
	--: is(data_source, DataSource); is(start_time, Number); is(allows_move, Boolean); is(now_ms, Function({}, { Number }))
	--: is(on_acceptance_changed, Function({ Boolean }, {})); is(on_drag_ended, Function({ data_exchange.OfferEndReason }, {}))
	--: returns(X11DragSource)
	connection:load_atoms(ATOM_NAMES)
	local start_position = { root_x = 0, root_y = 0, position_time = start_time } --: is(start_position, DraggedPosition)
	local self = setmetatable({ connection = connection, transfer = transfer, data_source = data_source, start_time = start_time,
		allows_move = allows_move, now_ms = now_ms, on_acceptance_changed = on_acceptance_changed, on_drag_ended = on_drag_ended,
		phase = "dragging", windows_by_id = {}, current_target = nil, latest_position = start_position,
		is_position_outdated = false, is_searching = false, is_over_background = false, drag_deadline_ms = 0 }, X11DragSource)
	--: is(self.phase, OneOf("dragging", "released", "dropped", "ended")); is(self.windows_by_id, Map(Number, PossibleDropWindow))
	--: is(self.current_target, Optional(CurrentDropWindow))
	transfer:provide_selection("XdndSelection", data_source, start_time, do_nothing)
	local type_atoms = {} --: is(type_atoms, List(String))
	for index, media_type in ipairs(data_source.media_types) do type_atoms[index] = u32(connection:get_atom(media_type)) end
	connection:change_property(transfer.transfer_window, "XdndTypeList", "ATOM", 32, table.concat(type_atoms))
	connection:change_property(transfer.transfer_window, "XdndActionList", "ATOM", 32, u32(connection:get_atom("XdndActionCopy"))
		.. (allows_move and u32(connection:get_atom("XdndActionMove")) or ""))
	return self
end

M.X11DragSource = X11DragSource

return M
