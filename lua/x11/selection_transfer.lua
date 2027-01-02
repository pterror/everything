-- Transfers data between X11 programs through selections (Inter-Client Communication Conventions Manual 2.0, section 2,
-- https://www.x.org/releases/X11R7.7/doc/xorg-docs/icccm/icccm.html): the clipboard, the primary selection, and the data of drag and drop.
-- Large data is transferred in parts (INCR).
local data_exchange = require("window.data_exchange")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local floor, min = math.floor, math.min
local u16, u32, read_u8, read_u32 = wire.u16, wire.u32, wire.read_u8, wire.read_u32
local OPCODES = server_connections.OPCODES

--: local DataSource = data_exchange.DataSource
--: local X11ServerConnection = server_connections.X11ServerConnection
--: TransferredBytesCallback = Function({ Optional(String) }, {})
-- selection_time: The server's time of the event that caused the transfer. 0: unknown.
-- receiving_property: The name of the property that the owner writes to.
-- is_answered_by_owner: Whether the owner has written something. is_sent_in_parts: Whether it sends the data in parts.
-- gives_up_at_ms: nil before the request.
--: SelectionReading = {
--:   read_selection_name = String, target_type_name = String, selection_time = Number, receiving_property = String,
--:   on_transferred = TransferredBytesCallback, received_parts = List(String), received_byte_count = Number, is_answered_by_owner = Boolean,
--:   transfer_byte_limit = Number, gives_up_at_ms = Optional(Number), is_sent_in_parts = Boolean,
--: }
-- Sends data in parts, each time the requestor has deleted the previous one.
--: IncrementalSending = {
--:   requestor_window = Number, requested_property_atom = Number, sent_type_atom = Number, bytes_to_send = String, sent_property_byte_count = Number,
--:   sending_gives_up_at_ms = Number,
--: }
-- on_selection_replaced: Called when another program or a later call has replaced the data.
--: ProvidedSelection = { provided_data_source = DataSource, owned_since_time = Number, on_selection_replaced = Function({}, {}) }
--: is_data_type(ProvidedSelection)

local M = {}

local SELECTION_CLEAR, SELECTION_REQUEST, SELECTION_NOTIFY, PROPERTY_NOTIFY = 29, 30, 31, 28
local CW_EVENT_MASK, PROPERTY_CHANGE_MASK, INPUT_ONLY = 2048, 0x400000, 2
-- How long the other program may take for each step.
local STEP_TIMEOUT_MS = 10000
-- Data that is larger than a part is sent incrementally.
local MAX_PART_BYTES, DEFAULT_MAX_BYTE_COUNT = 262144, 2 ^ 30
local RECEIVING_PROPERTY_COUNT = 4

-- transfer_window: An invisible window that owns the selections and receives the data.
-- readings: One at a time is requested, because some programs confuse several.
local X11SelectionTransfer = {}
X11SelectionTransfer.__index = X11SelectionTransfer

-- Reading

function X11SelectionTransfer:finish_reading(reading, bytes)
	--: is(reading, SelectionReading); is(bytes, Optional(String))
	--: returns()
	for index, other in ipairs(self.readings) do
		if other == reading then
			table.remove(self.readings, index)
			reading.on_transferred(bytes)
			break
		end
	end
	self:request_next_reading()
end

function X11SelectionTransfer:request_next_reading()
	--: returns()
	local reading, connection = self.readings[1], self.connection
	if not reading or reading.gives_up_at_ms then return end
	reading.gives_up_at_ms = self.now_ms() + STEP_TIMEOUT_MS
	connection:delete_property(self.transfer_window, reading.receiving_property)
	connection:request_atom(reading.target_type_name, function(target_atom)
		connection:send_request(OPCODES.convert_selection, 0, u32(self.transfer_window) .. u32(connection:get_atom(reading.read_selection_name))
			.. u32(target_atom) .. u32(connection:get_atom(reading.receiving_property)) .. u32(reading.selection_time))
	end)
end

-- Calls on_transferred while events are handled, with nil if it failed or if there is more data than max_byte_count. Returns a function that
-- stops this. on_transferred isn't called after that.
function X11SelectionTransfer:read_selection(selection_name, target_type_name, selection_time, max_byte_count, on_transferred)
	--: is(selection_name, String); is(target_type_name, String); is(selection_time, Number); is(max_byte_count, Optional(Number))
	--: is(on_transferred, TransferredBytesCallback)
	--: returns(Function({}, {}))
	local is_stopped = false
	self.reading_count = self.reading_count + 1
	local reading = { read_selection_name = selection_name, target_type_name = target_type_name, selection_time = selection_time,
		receiving_property = "PDOG_TRANSFER_" .. self.reading_count % RECEIVING_PROPERTY_COUNT, on_transferred = function(bytes)
			if not is_stopped then on_transferred(bytes) end
		end, received_parts = {}, received_byte_count = 0, is_answered_by_owner = false, transfer_byte_limit = max_byte_count or DEFAULT_MAX_BYTE_COUNT, gives_up_at_ms = nil,
		is_sent_in_parts = false }
	--: is(reading, SelectionReading)
	self.readings[#self.readings + 1] = reading
	self:request_next_reading()
	return function()
		is_stopped = true
		self:finish_reading(reading, nil)
	end
end

-- Takes what the owner has written to the property.
function X11SelectionTransfer:receive_part(reading)
	--: is(reading, SelectionReading)
	--: returns()
	local connection = self.connection
	reading.is_answered_by_owner = true
	connection:request_property(self.transfer_window, connection:get_atom(reading.receiving_property), true, function(property_value)
		--: is(property_value, Optional(server_connections.PropertyValue))
		if self.readings[1] ~= reading then return end
		if not property_value then
			-- A late event for a part that has already been taken.
			if not reading.is_sent_in_parts then self:finish_reading(reading, nil) end
			return
		end
		reading.gives_up_at_ms = self.now_ms() + STEP_TIMEOUT_MS
		if not reading.is_sent_in_parts and property_value.property_type_atom == connection:get_atom("INCR") then
			reading.is_sent_in_parts = true
			return
		end
		local bytes = property_value.property_bytes
		reading.received_parts[#reading.received_parts + 1] = bytes
		reading.received_byte_count = reading.received_byte_count + #bytes
		if reading.received_byte_count > reading.transfer_byte_limit then return self:finish_reading(reading, nil) end
		if not reading.is_sent_in_parts or #bytes == 0 then self:finish_reading(reading, table.concat(reading.received_parts)) end
	end)
end

-- Providing

-- Makes the data available under the selection until another program replaces it. nil: Withdraws it.
-- on_replaced: Called once when the data isn't available anymore.
function X11SelectionTransfer:provide_selection(selection_name, data_source, selection_time, on_replaced)
	--: is(selection_name, String); is(data_source, Optional(DataSource)); is(selection_time, Number); is(on_replaced, Function({}, {}))
	--: returns()
	local connection, old = self.connection, self.provided_selections[selection_name]
	if not old and not data_source then return end
	self.provided_selections[selection_name] = nil
	local selection_atom = connection:get_atom(selection_name)
	if data_source then
		for _, media_type in ipairs(data_source.media_types) do connection:request_atom(media_type, function() end) end
		local provided = { provided_data_source = data_source, owned_since_time = selection_time, on_selection_replaced = on_replaced }
		--: is(provided, ProvidedSelection)
		self.provided_selections[selection_name] = provided
	end
	connection:send_request(OPCODES.set_selection_owner, 0, u32(data_source and self.transfer_window or 0) .. u32(selection_atom)
		.. u32(selection_time))
	if old then old.on_selection_replaced() end
end

function X11SelectionTransfer:get_provided_data_source(selection_name)
	--: is(selection_name, String)
	--: returns(Optional(DataSource))
	local provided = self.provided_selections[selection_name]
	return provided and provided.provided_data_source
end

-- Writes the data to the requestor's property, incrementally if it's large. Calls on_written(whether it was possible).
function X11SelectionTransfer:write_converted_data(provided, target_name, requestor, property_atom, on_written)
	--: is(provided, ProvidedSelection); is(target_name, String); is(requestor, Number); is(property_atom, Number)
	--: is(on_written, Function({ Boolean }, {}))
	--: returns()
	local connection, data_source, is_offered = self.connection, provided.provided_data_source, false
	if target_name == "TIMESTAMP" then
		connection:change_property_by_atom(requestor, property_atom, connection:get_atom("INTEGER"), 32, u32(provided.owned_since_time))
		return on_written(true)
	elseif target_name == "TARGETS" then
		local atoms = { u32(connection:get_atom("TARGETS")), u32(connection:get_atom("TIMESTAMP")), u32(connection:get_atom("MULTIPLE")) }
		--: is(atoms, List(String))
		for _, media_type in ipairs(data_source.media_types) do atoms[#atoms + 1] = u32(connection:get_atom(media_type)) end
		connection:change_property_by_atom(requestor, property_atom, connection:get_atom("ATOM"), 32, table.concat(atoms))
		return on_written(true)
	end
	for _, media_type in ipairs(data_source.media_types) do is_offered = is_offered or media_type == target_name end
	if not is_offered then return on_written(false) end
	local is_answered = false
	data_source.provide_data(target_name, function(bytes)
		if is_answered then return end
		is_answered = true
		if not bytes then return on_written(false) end
		-- "TEXT" asks for any text encoding, whose name is then the type.
		local type_atom = connection:get_atom(target_name == "TEXT" and "UTF8_STRING" or target_name)
		if #bytes <= self.part_bytes then
			connection:change_property_by_atom(requestor, property_atom, type_atom, 8, bytes)
			return on_written(true)
		end
		local sending = { requestor_window = requestor, requested_property_atom = property_atom, sent_type_atom = type_atom,
			bytes_to_send = bytes, sent_property_byte_count = 0, sending_gives_up_at_ms = self.now_ms() + STEP_TIMEOUT_MS }
		--: is(sending, IncrementalSending)
		self.sendings[#self.sendings + 1] = sending
		connection:send_fallible_request(OPCODES.change_window_attributes, 0, u32(requestor) .. u32(CW_EVENT_MASK) .. u32(PROPERTY_CHANGE_MASK))
		connection:change_property_by_atom(requestor, property_atom, connection:get_atom("INCR"), 32, u32(#bytes))
		on_written(true)
	end)
end

function X11SelectionTransfer:stop_sending(sending)
	--: is(sending, IncrementalSending)
	--: returns()
	local is_requestor_needed = false
	for index = #self.sendings, 1, -1 do
		local other = self.sendings[index]
		if other == sending then
			table.remove(self.sendings, index)
		elseif other and other.requestor_window == sending.requestor_window then
			is_requestor_needed = true
		end
	end
	if not is_requestor_needed then
		self.connection:send_fallible_request(OPCODES.change_window_attributes, 0, u32(sending.requestor_window) .. u32(CW_EVENT_MASK) .. u32(0))
	end
end

function X11SelectionTransfer:send_next_part(sending)
	--: is(sending, IncrementalSending)
	--: returns()
	local part = sending.bytes_to_send:sub(sending.sent_property_byte_count + 1, sending.sent_property_byte_count + self.part_bytes)
	self.connection:change_property_by_atom(sending.requestor_window, sending.requested_property_atom, sending.sent_type_atom, 8, part)
	sending.sent_property_byte_count, sending.sending_gives_up_at_ms = sending.sent_property_byte_count + #part, self.now_ms() + STEP_TIMEOUT_MS
	-- An empty part ends the transfer.
	if #part == 0 then self:stop_sending(sending) end
end

-- MULTIPLE: The requestor's property contains pairs of a target and a property. Those that fail are replaced by 0.
function X11SelectionTransfer:answer_multiple_request(provided, requestor, property_atom, on_written)
	--: is(provided, ProvidedSelection); is(requestor, Number); is(property_atom, Number); is(on_written, Function({ Boolean }, {}))
	--: returns()
	local connection = self.connection
	connection:request_property(requestor, property_atom, false, function(property_value)
		local atoms = server_connections.list_property_numbers(property_value)
		local pair_count = floor(#atoms / 2)
		local remaining_count = pair_count
		if pair_count == 0 then return on_written(false) end
		local function finish_pair()
			--: returns()
			remaining_count = remaining_count - 1
			if remaining_count > 0 then return end
			local encoded = {} --: is(encoded, List(String))
			for index, atom in ipairs(atoms) do encoded[index] = u32(atom) end
			connection:change_property_by_atom(requestor, property_atom, connection:get_atom("ATOM_PAIR"), 32, table.concat(encoded))
			on_written(true)
		end
		for pair = 1, pair_count do
			local pair_property = atoms[pair * 2] or 0
			connection:request_atom_name(atoms[pair * 2 - 1] or 0, function(target_name)
				if not target_name or target_name == "MULTIPLE" then
					atoms[pair * 2] = 0
					return finish_pair()
				end
				self:write_converted_data(provided, target_name, requestor, pair_property, function(is_written)
					if not is_written then atoms[pair * 2] = 0 end
					finish_pair()
				end)
			end)
		end
	end)
end

function X11SelectionTransfer:answer_request(event)
	--: is(event, String)
	--: returns()
	local connection = self.connection
	local request_time, requestor, selection_atom = read_u32(event, 4), read_u32(event, 12), read_u32(event, 16)
	local target_atom, property_atom = read_u32(event, 20), read_u32(event, 24)
	-- Clients that follow an old convention leave the property out.
	if property_atom == 0 then property_atom = target_atom end
	local function notify_requestor(is_written)
		--: is(is_written, Boolean)
		--: returns()
		connection:send_fallible_request(OPCODES.send_event, 0, u32(requestor) .. u32(0) .. string.char(SELECTION_NOTIFY, 0) .. u16(0)
			.. u32(request_time) .. u32(requestor) .. u32(selection_atom) .. u32(target_atom) .. u32(is_written and property_atom or 0)
			.. ("\0"):rep(8))
	end
	local provided = nil --: is(provided, Optional(ProvidedSelection))
	for selection_name, candidate in pairs(self.provided_selections) do
		if connection:get_atom(selection_name) == selection_atom then provided = candidate end
	end
	local found = provided
	if not found then return notify_requestor(false) end
	connection:request_atom_name(target_atom, function(target_name)
		if not target_name then return notify_requestor(false) end
		if target_name == "MULTIPLE" then return self:answer_multiple_request(found, requestor, property_atom, notify_requestor) end
		self:write_converted_data(found, target_name, requestor, property_atom, notify_requestor)
	end)
end

-- Events and timeouts

-- Returns false if the event doesn't concern a transfer.
function X11SelectionTransfer:handle_transfer_event(event)
	--: is(event, String)
	--: returns(Boolean)
	local connection, event_type = self.connection, read_u8(event, 0) % 128
	if event_type == SELECTION_REQUEST then
		self:answer_request(event)
		return true
	elseif event_type == SELECTION_CLEAR then
		for selection_name, provided in pairs(self.provided_selections) do
			-- The event can be older than the current offer.
			if connection:get_atom(selection_name) == read_u32(event, 12) and (read_u32(event, 4) - provided.owned_since_time) % 2 ^ 32 < 2 ^ 31 then
				self.provided_selections[selection_name] = nil
				provided.on_selection_replaced()
				break
			end
		end
		return true
	elseif event_type == SELECTION_NOTIFY then
		local reading = self.readings[1]
		if reading and read_u32(event, 12) == connection:get_atom(reading.read_selection_name) and not reading.is_answered_by_owner then
			if read_u32(event, 20) == 0 then self:finish_reading(reading, nil) else self:receive_part(reading) end
		end
		return true
	elseif event_type ~= PROPERTY_NOTIFY then
		return false
	end
	local window, property_atom, is_deleted = read_u32(event, 4), read_u32(event, 8), read_u8(event, 16) == 1
	if window == self.transfer_window then
		local reading = self.readings[1]
		if not is_deleted and reading and reading.is_sent_in_parts and property_atom == connection:get_atom(reading.receiving_property) then
			self:receive_part(reading)
		end
		return true
	end
	for _, sending in ipairs(self.sendings) do
		if sending.requestor_window == window then
			if is_deleted and sending.requested_property_atom == property_atom then self:send_next_part(sending) end
			return true
		end
	end
	return false
end

-- Returns when run_timers has to be called, or nil.
function X11SelectionTransfer:get_next_deadline_ms()
	--: returns(Optional(Number))
	local deadline_ms = self.readings[1] and self.readings[1].gives_up_at_ms
	for _, sending in ipairs(self.sendings) do deadline_ms = min(deadline_ms or math.huge, sending.sending_gives_up_at_ms) end
	return deadline_ms
end

function X11SelectionTransfer:run_timers(now_ms)
	--: is(now_ms, Number)
	--: returns()
	local reading = self.readings[1]
	if reading and reading.gives_up_at_ms and now_ms >= reading.gives_up_at_ms then self:finish_reading(reading, nil) end
	for index = #self.sendings, 1, -1 do
		local sending = self.sendings[index]
		if sending and now_ms >= sending.sending_gives_up_at_ms then self:stop_sending(sending) end
	end
end

-- Call this when the connection doesn't have to stay open anymore.
function X11SelectionTransfer:close()
	--: returns()
	self.transfers_by_window[self.transfer_window] = nil
end

-- Returns whether another program can still request data from this one, or is receiving it.
function X11SelectionTransfer:is_providing()
	--: returns(Boolean)
	return next(self.provided_selections) ~= nil or #self.sendings > 0
end

-- transfers_by_window: Those of all windows of this program, by their transfer_window. Each window has its own connection, so a window that
-- waited for data of another one through the server would prevent that one from answering. This finds the data directly.
function M.create_selection_transfer(connection, transfers_by_window, now_ms)
	--: is(connection, X11ServerConnection); is(transfers_by_window, Map(Number, X11SelectionTransfer)); is(now_ms, Function({}, { Number }))
	--: returns(X11SelectionTransfer)
	local names = { "CLIPBOARD", "PRIMARY", "TARGETS", "TIMESTAMP", "MULTIPLE", "INCR", "UTF8_STRING", "ATOM", "ATOM_PAIR", "INTEGER" }
	--: is(names, List(String))
	for index = 0, RECEIVING_PROPERTY_COUNT - 1 do names[#names + 1] = "PDOG_TRANSFER_" .. index end
	connection:load_atoms(names)
	local transfer_window = connection:allocate_resource_id()
	connection:send_request(OPCODES.create_window, 0, u32(transfer_window) .. u32(connection.root_window) .. u16(0) .. u16(0) .. u16(1) .. u16(1)
		.. u16(0) .. u16(INPUT_ONLY) .. u32(0) .. u32(CW_EVENT_MASK) .. u32(PROPERTY_CHANGE_MASK))
	local self = setmetatable({ connection = connection, transfers_by_window = transfers_by_window, now_ms = now_ms,
		transfer_window = transfer_window,
		readings = {}, reading_count = 0, sendings = {}, provided_selections = {},
		part_bytes = min(MAX_PART_BYTES, connection.max_request_bytes - 1024) }, X11SelectionTransfer)
	--: is(self.readings, List(SelectionReading)); is(self.sendings, List(IncrementalSending))
	--: is(self.provided_selections, Map(String, ProvidedSelection))
	transfers_by_window[transfer_window] = self
	return self
end

M.X11SelectionTransfer = X11SelectionTransfer

return M
