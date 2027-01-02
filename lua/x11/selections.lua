-- The clipboard and the primary selection of a window.
local data_exchange = require("window.data_exchange")
--: local selection_transfers = require("x11.selection_transfer")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local u32, read_u8, read_u32 = wire.u32, wire.read_u8, wire.read_u32

--: local DataOffer = data_exchange.DataOffer
--: local DataSource = data_exchange.DataSource
--: local SelectionName = data_exchange.SelectionName
--: local X11SelectionTransfer = selection_transfers.X11SelectionTransfer
-- selection_owner_window: 0: none. owner_change_number: Counts the changes of the owner.
-- available_types: nil until they're known.
--: FollowedSelection = {
--:   selection_atom_name = String, selection_owner_window = Number, owner_change_number = Number,
--:   available_types = Optional(Map(String, Boolean)), is_requesting_types = Boolean,
--: }

local M = {}

local XFIXES_SELECT_SELECTION_INPUT, XFIXES_ALL_SELECTION_EVENTS = 2, 7
local SELECTION_ATOM_NAMES = { clipboard = "CLIPBOARD", primary = "PRIMARY" } --: is(SELECTION_ATOM_NAMES, Map(String, String))
-- How long get_data_offer waits for the types if they aren't known yet.
local TYPES_TIMEOUT_MS = 300
-- Targets that describe the selection, or have a side effect, instead of being a type of the data.
local NON_DATA_TARGETS = { TARGETS = true, TIMESTAMP = true, MULTIPLE = true, SAVE_TARGETS = true, DELETE = true, INSERT_SELECTION = true,
	INSERT_PROPERTY = true }
--: is(NON_DATA_TARGETS, Set(String))

-- followed_selections: By "clipboard" and "primary".
local X11Selections = {}
X11Selections.__index = X11Selections

local function do_nothing() end

-- Returns what this program offers as the selection, or nil if another program owns it.
function X11Selections:find_own_data_source(selection)
	--: is(selection, FollowedSelection)
	--: returns(Optional(DataSource))
	local owner = self.transfer.transfers_by_window[selection.selection_owner_window]
	return owner and owner:get_provided_data_source(selection.selection_atom_name)
end

local function set_owner_window(selection, owner_window)
	--: is(selection, FollowedSelection); is(owner_window, Number)
	--: returns()
	selection.selection_owner_window, selection.available_types = owner_window, nil
	selection.owner_change_number, selection.is_requesting_types = selection.owner_change_number + 1, false
end

-- Reads which types the owner offers, unless this program is the owner.
function X11Selections:request_types(selection)
	--: is(selection, FollowedSelection)
	--: returns()
	if selection.is_requesting_types or selection.available_types or selection.selection_owner_window == 0
		or self:find_own_data_source(selection) then
		return
	end
	selection.is_requesting_types = true
	local change_number = selection.owner_change_number
	self.transfer:read_selection(selection.selection_atom_name, "TARGETS", self.get_last_server_time(), nil, function(bytes)
		if selection.owner_change_number ~= change_number then return end
		local atoms, types = {}, {} --: is(atoms, List(Number)); is(types, Map(String, Boolean))
		for index = 1, math.floor(#(bytes or "") / 4) do atoms[index] = read_u32(bytes or "", index * 4 - 4) end
		for _, target_name in ipairs(self.connection:wait_for_atom_names(atoms)) do
			if not NON_DATA_TARGETS[target_name] then types[target_name] = true end
		end
		-- Some old programs refuse TARGETS, but offer Latin-1 text.
		if not bytes then types.STRING = true end
		selection.available_types, selection.is_requesting_types = types, false
	end)
end

-- Call this when the window gets the focus, so that get_data_offer doesn't have to wait.
function X11Selections:request_all_types()
	--: returns()
	for _, selection in pairs(self.followed_selections) do self:request_types(selection) end
end

-- Returns the current content, also if it's from this program, or nil if there is none.
function X11Selections:get_data_offer(selection_name)
	--: is(selection_name, SelectionName)
	--: returns(Optional(DataOffer))
	local selection = self.followed_selections[selection_name]
	if not selection or selection.selection_owner_window == 0 then return nil end
	local own_source = self:find_own_data_source(selection)
	if own_source then return data_exchange.create_local_offer(own_source, self.schedule) end
	self:request_types(selection)
	local deadline_ms = self.now_ms() + TYPES_TIMEOUT_MS
	while not selection.available_types and not self.connection.disconnect_reason do
		local remaining_ms = deadline_ms - self.now_ms()
		if remaining_ms <= 0 then break end
		self.connection:dispatch_events(math.ceil(remaining_ms))
	end
	local types = selection.available_types
	if not types or not next(types) then return nil end
	return { media_types = types, set_accepted_type = do_nothing, finish_reading = do_nothing, read = function(media_type, callback)
		local function deliver(bytes) --: is(deliver, selection_transfers.TransferredBytesCallback)
			self.schedule(function() callback(bytes) end)
		end
		if not types[media_type] then return deliver(nil) end
		self.transfer:read_selection(selection.selection_atom_name, media_type, self.get_last_server_time(), nil, deliver)
	end }
end

-- Calls the callback with the text, or nil if there is none, during the window's poll.
function X11Selections:read_text(selection_name, callback)
	--: is(selection_name, SelectionName); is(callback, Function({ Optional(String) }, {}))
	--: returns()
	local data_offer = self:get_data_offer(selection_name)
	if data_offer then return data_exchange.read_text(data_offer, callback) end
	self.schedule(function() callback(nil) end)
end

-- data_source: nil: Withdraws the data of this window.
function X11Selections:set_data_source(selection_name, data_source)
	--: is(selection_name, SelectionName); is(data_source, Optional(DataSource))
	--: returns()
	local selection, transfer = self.followed_selections[selection_name], self.transfer
	if not selection or not data_source and not transfer:get_provided_data_source(selection.selection_atom_name) then return end
	transfer:provide_selection(selection.selection_atom_name, data_source, self.get_last_server_time(), function()
		local on_offer_ended = data_source and data_source.on_offer_ended
		if on_offer_ended then on_offer_ended("replaced") end
	end)
	set_owner_window(selection, data_source and transfer.transfer_window or 0)
end

-- Returns whether data of this window is still on the clipboard. The primary selection doesn't count, because nobody expects a program to
-- keep running for it.
function X11Selections:owns_clipboard()
	--: returns(Boolean)
	return self.transfer:get_provided_data_source("CLIPBOARD") ~= nil
end

-- Returns false for events that don't concern the clipboard or the primary selection.
function X11Selections:handle_owner_change(event)
	--: is(event, String)
	--: returns(Boolean)
	local connection = self.connection
	local xfixes = connection:find_extension("XFIXES")
	if not xfixes or read_u8(event, 0) % 128 ~= xfixes.first_event_code then return false end
	local owner_window, selection_atom = read_u32(event, 8), read_u32(event, 12)
	for _, selection in pairs(self.followed_selections) do
		if connection:get_atom(selection.selection_atom_name) == selection_atom then
			set_owner_window(selection, owner_window)
			if self.is_window_focused() then self:request_types(selection) end
			return true
		end
	end
	return false
end

-- Waits for the server.
-- schedule: Calls a function during the window's poll.
-- get_last_server_time(): Returns the server's time of the last event.
-- is_window_focused(): Returns whether the window has the keyboard focus.
function M.create_selections(connection, transfer, schedule, now_ms, get_last_server_time, is_window_focused)
	--: is(connection, server_connections.X11ServerConnection); is(transfer, X11SelectionTransfer)
	--: is(schedule, Function({ Function({}, {}) }, {})); is(now_ms, Function({}, { Number })); is(get_last_server_time, Function({}, { Number }))
	--: is(is_window_focused, Function({}, { Boolean }))
	--: returns(X11Selections)
	local self = setmetatable({ connection = connection, transfer = transfer, schedule = schedule, now_ms = now_ms,
		get_last_server_time = get_last_server_time, is_window_focused = is_window_focused, followed_selections = {} }, X11Selections)
	--: is(self.followed_selections, Map(String, FollowedSelection))
	for selection_name, atom_name in pairs(SELECTION_ATOM_NAMES) do
		local selection_atom = connection:get_atom(atom_name)
		connection:send_request(connection:get_extension_opcode("XFIXES"), XFIXES_SELECT_SELECTION_INPUT,
			u32(transfer.transfer_window) .. u32(selection_atom) .. u32(XFIXES_ALL_SELECTION_EVENTS))
		local reply = connection:wait_for_reply(server_connections.OPCODES.get_selection_owner, 0, u32(selection_atom))
		local selection = { selection_atom_name = atom_name, selection_owner_window = reply and read_u32(reply, 8) or 0, owner_change_number = 0,
			available_types = nil, is_requesting_types = false }
		--: is(selection, FollowedSelection)
		self.followed_selections[selection_name] = selection
	end
	return self
end

M.X11Selections = X11Selections

return M
