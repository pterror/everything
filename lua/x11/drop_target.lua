-- What any program drags over the windows of this connection (XDND 5, https://www.freedesktop.org/wiki/Specifications/XDND/).
local data_exchange = require("window.data_exchange")
--: local selection_transfers = require("x11.selection_transfer")
local server_connections = require("x11.server_connection")
local windows = require("window.window")
local wire = require("x11.wire_format")

local u32, read_u32 = wire.u32, wire.read_u32

--: local DataOffer = data_exchange.DataOffer
--: local PressedModifiers = data_exchange.PressedModifiers
-- Receives the phase, the data, the X11 window that it's over, and the position in the root window in device pixels. After "drop", the
-- receiver has to call finish_reading of the data once.
--: X11DragHandler = Function({ windows.DragPhase, DataOffer, Number, Number, Number }, {})
-- source_window: The window that drags. dragged_over_window: The one of this connection that it's over.
-- dragged_data_offer: nil until the types are known. has_entered: Whether "enter" was reported.
-- needs_status: Whether the last position still has to be answered.
-- pointer_root_x, pointer_root_y: In device pixels of the root window.
--: IncomingDrag = {
--:   source_window = Number, dragged_over_window = Number, dragged_types = Map(String, Boolean),
--:   dragged_data_offer = Optional(DataOffer), has_entered = Boolean, pointer_root_x = Number, pointer_root_y = Number, last_position_time = Number, needs_status = Boolean, is_type_accepted = Boolean,
--:   is_move_offered = Boolean, has_been_dropped = Boolean, modifiers_at_drop = Optional(PressedModifiers),
--: }

local M = {}

local XDND_VERSION, TYPES_IN_MESSAGE, ATOM_BYTES = 5, 3, 4
local ATOM_NAMES = { "XdndSelection", "XdndAware", "XdndTypeList", "XdndActionList", "XdndEnter", "XdndPosition", "XdndStatus", "XdndLeave",
	"XdndDrop", "XdndFinished", "XdndActionCopy", "XdndActionMove" }

local X11DropTarget = {}
X11DropTarget.__index = X11DropTarget

-- Makes a window accept drops.
function X11DropTarget:watch_window(window_id)
	--: is(window_id, Number)
	--: returns()
	self.connection:change_property(window_id, "XdndAware", "ATOM", ATOM_BYTES * 8, u32(XDND_VERSION))
end

function X11DropTarget:report_drag(drag_phase, drag)
	--: is(drag_phase, windows.DragPhase); is(drag, IncomingDrag)
	--: returns()
	if drag.dragged_data_offer then self.on_drag(drag_phase, drag.dragged_data_offer, drag.dragged_over_window, drag.pointer_root_x, drag.pointer_root_y) end
end

function X11DropTarget:send_status(drag)
	--: is(drag, IncomingDrag)
	--: returns()
	drag.needs_status = false
	-- 2: Every further position has to be sent.
	self.connection:send_client_message(drag.source_window, 0, drag.source_window, "XdndStatus", { drag.dragged_over_window,
		(drag.is_type_accepted and 1 or 0) + 2, 0, 0, drag.is_type_accepted and self.connection:get_atom("XdndActionCopy") or 0 })
end

-- Call this once the program has processed the events of a poll. The source waits for the answer to each position.
function X11DropTarget:answer_last_position()
	--: returns()
	local drag = self.current_drag
	if drag and drag.needs_status and drag.has_entered then self:send_status(drag) end
end

function X11DropTarget:create_data_offer(drag)
	--: is(drag, IncomingDrag)
	--: returns(DataOffer)
	local connection, transfer = self.connection, self.transfer
	local own_transfer = transfer.transfers_by_window[drag.source_window]
	local own_source = own_transfer and own_transfer:get_provided_data_source("XdndSelection")
	local local_offer = own_source and data_exchange.create_local_offer(own_source, self.schedule)
	local function read_with_limit(media_type, max_byte_count, callback)
		--: is(media_type, String); is(max_byte_count, Optional(Number)); is(callback, selection_transfers.TransferredBytesCallback)
		--: returns(Function({}, {}))
		local is_stopped = false
		local function deliver(bytes) --: is(deliver, selection_transfers.TransferredBytesCallback)
			self.schedule(function()
				if not is_stopped then callback(bytes) end
			end)
		end
		local stop_transfer = nil --: is(stop_transfer, Optional(Function({}, {})))
		if local_offer then
			local_offer.read(media_type, function(bytes)
				if is_stopped then return end
				callback(bytes and #bytes <= (max_byte_count or math.huge) and bytes or nil)
			end)
		elseif drag.dragged_types[media_type] then
			stop_transfer = transfer:read_selection("XdndSelection", media_type, drag.last_position_time, max_byte_count, deliver)
		else
			deliver(nil)
		end
		return function()
			is_stopped = true
			if stop_transfer then stop_transfer() end
		end
	end
	local is_finished = false
	return { media_types = drag.dragged_types, read_with_limit = function(media_type, max_byte_count, callback)
			return read_with_limit(media_type, max_byte_count, function(bytes) callback(bytes) end)
		end, read = function(media_type, callback) read_with_limit(media_type, nil, function(bytes) callback(bytes) end) end,
		get_pressed_modifiers = function()
			if drag.has_been_dropped then return drag.modifiers_at_drop end
			return self.get_pressed_modifiers()
		end, is_move_allowed = function() return drag.is_move_offered end,
		set_accepted_type = function(media_type)
			local is_accepted = media_type ~= nil
			if drag.has_been_dropped or self.current_drag ~= drag or is_accepted == drag.is_type_accepted and not drag.needs_status then return end
			drag.is_type_accepted = is_accepted
			self:send_status(drag)
		end, finish_reading = function()
			if is_finished then return end
			is_finished = true
			connection:send_client_message(drag.source_window, 0, drag.source_window, "XdndFinished", { drag.dragged_over_window,
				drag.is_type_accepted and 1 or 0, drag.is_type_accepted and connection:get_atom("XdndActionCopy") or 0, 0, 0 })
		end }
end

-- Reports the first position once the types are known, which can be after it has arrived.
function X11DropTarget:report_entered(drag)
	--: is(drag, IncomingDrag)
	--: returns()
	if drag.has_entered or not drag.dragged_data_offer or drag.last_position_time == 0 or self.current_drag ~= drag then return end
	drag.has_entered = true
	self:report_drag("enter", drag)
end

function X11DropTarget:handle_enter(event)
	--: is(event, String)
	--: returns()
	local connection = self.connection
	self:handle_leave()
	local drag = { source_window = read_u32(event, 12), dragged_over_window = read_u32(event, 4), dragged_types = {}, dragged_data_offer = nil,
		has_entered = false, pointer_root_x = 0, pointer_root_y = 0, last_position_time = 0, needs_status = false, is_type_accepted = false,
		is_move_offered = false, has_been_dropped = false, modifiers_at_drop = nil }
	--: is(drag, IncomingDrag)
	self.current_drag = drag
	connection:request_property(drag.source_window, connection:get_atom("XdndActionList"), false, function(property_value)
		for _, action_atom in ipairs(server_connections.list_property_numbers(property_value)) do
			drag.is_move_offered = drag.is_move_offered or action_atom == connection:get_atom("XdndActionMove")
		end
	end)
	local function add_types(type_atoms)
		--: is(type_atoms, List(Number))
		--: returns()
		local remaining_count = #type_atoms
		local function finish_type()
			--: returns()
			remaining_count = remaining_count - 1
			if remaining_count > 0 then return end
			drag.dragged_data_offer = self:create_data_offer(drag)
			self:report_entered(drag)
		end
		for _, type_atom in ipairs(type_atoms) do
			connection:request_atom_name(type_atom, function(media_type)
				if media_type then drag.dragged_types[media_type] = true end
				finish_type()
			end)
		end
	end
	if read_u32(event, 16) % 2 == 1 then
		connection:request_property(drag.source_window, connection:get_atom("XdndTypeList"), false, function(property_value)
			add_types(server_connections.list_property_numbers(property_value))
		end)
		return
	end
	local type_atoms = {} --: is(type_atoms, List(Number))
	for index = 0, TYPES_IN_MESSAGE - 1 do
		local type_atom = read_u32(event, 20 + index * ATOM_BYTES)
		if type_atom ~= 0 then type_atoms[#type_atoms + 1] = type_atom end
	end
	add_types(type_atoms)
end

function X11DropTarget:handle_leave()
	--: returns()
	local drag = self.current_drag
	self.current_drag = nil
	if drag and drag.has_entered then self:report_drag("leave", drag) end
end

-- Call this when the modifiers change, because the effect of a drag can depend on them.
function X11DropTarget:on_modifiers_changed()
	--: returns()
	local drag = self.current_drag
	if drag and drag.has_entered then self:report_drag("move", drag) end
end

-- Returns false if the client message doesn't belong to a drag.
function X11DropTarget:handle_drag_message(event)
	--: is(event, String)
	--: returns(Boolean)
	local connection, drag, message_type = self.connection, self.current_drag, read_u32(event, 8)
	if message_type == connection:get_atom("XdndEnter") then
		self:handle_enter(event)
		return true
	end
	local is_position, is_leave = message_type == connection:get_atom("XdndPosition"), message_type == connection:get_atom("XdndLeave")
	if not is_position and not is_leave and message_type ~= connection:get_atom("XdndDrop") then return false end
	if not drag or drag.source_window ~= read_u32(event, 12) then return true end
	if is_position then
		local packed = read_u32(event, 20)
		drag.pointer_root_x, drag.pointer_root_y = math.floor(packed / 65536), packed % 65536
		drag.last_position_time, drag.needs_status = math.max(1, read_u32(event, 24)), true
		if read_u32(event, 28) == connection:get_atom("XdndActionMove") then drag.is_move_offered = true end
		if drag.has_entered then self:report_drag("move", drag) else self:report_entered(drag) end
	elseif is_leave then
		self:handle_leave()
	else
		drag.modifiers_at_drop, drag.has_been_dropped, self.current_drag = self.get_pressed_modifiers(), true, nil
		if drag.has_entered then self:report_drag("drop", drag) end
	end
	return true
end

-- transfer: Receives the data.
-- schedule: Calls a function during the window's poll.
-- get_pressed_modifiers(): Returns the modifiers even if the window doesn't have the focus.
function M.create_drop_target(connection, transfer, schedule, get_pressed_modifiers, on_drag)
	--: is(connection, server_connections.X11ServerConnection); is(transfer, selection_transfers.X11SelectionTransfer)
	--: is(schedule, Function({ Function({}, {}) }, {})); is(get_pressed_modifiers, Function({}, { Optional(PressedModifiers) }))
	--: is(on_drag, X11DragHandler)
	--: returns(X11DropTarget)
	connection:load_atoms(ATOM_NAMES)
	local self = setmetatable({ connection = connection, transfer = transfer, schedule = schedule,
		get_pressed_modifiers = get_pressed_modifiers, on_drag = on_drag, current_drag = nil }, X11DropTarget)
	--: is(self.current_drag, Optional(IncomingDrag))
	return self
end

M.X11DropTarget = X11DropTarget

return M
