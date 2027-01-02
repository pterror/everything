-- A client connection to an X server: requests, replies, errors, events, atoms and extensions (X Window System Protocol, version 11,
-- release 7.7, https://www.x.org/releases/X11R7.7/doc/xproto/x11protocol.html).
local libc = require("c.libc")
local socket_event_loops = require("linux.socket_event_loop")
local wire = require("x11.wire_format")

local floor, max, min = math.floor, math.max, math.min
local u16, u32, pad = wire.u16, wire.u32, wire.pad
local read_u8, read_u16, read_u32 = wire.read_u8, wire.read_u16, wire.read_u32

--: local Descriptor = libc.Descriptor
-- Receives the whole reply, or nil and the error code.
--: ReplyHandler = Function({ Optional(String), Number }, {})
-- request_number: Counts all requests of the connection from 1. has_reply: nil if the server only answers with an error, if at all.
--: PendingServerRequest = { request_number = Number, on_reply = ReplyHandler, has_reply = Boolean }
--: ServerExtension = { major_opcode = Number, first_event_code = Number, first_error_code = Number }
-- property_item_bits: 8, 16 or 32.
--: PropertyValue = { property_type_atom = Number, property_item_bits = Number, property_bytes = String }

local M = {}

-- Core requests (appendix B).
local OPCODES = { create_window = 1, change_window_attributes = 2, get_window_attributes = 3, destroy_window = 4, map_window = 8,
	unmap_window = 10, configure_window = 12, get_geometry = 14, query_tree = 15, intern_atom = 16, get_atom_name = 17,
	change_property = 18, delete_property = 19, get_property = 20, set_selection_owner = 22, get_selection_owner = 23,
	convert_selection = 24, send_event = 25, grab_server = 36, ungrab_server = 37, query_pointer = 38, translate_coordinates = 40,
	set_input_focus = 42, get_input_focus = 43, open_font = 45, close_font = 46, create_pixmap = 53, free_pixmap = 54, create_gc = 55, free_gc = 60, clear_area = 61,
	copy_area = 62, put_image = 72, get_image = 73, create_colormap = 78, create_glyph_cursor = 94, free_cursor = 95, query_extension = 98 }
M.OPCODES = OPCODES

-- Predefined atoms (appendix A) and other constants.
M.ATOM, M.CARDINAL, M.STRING, M.WINDOW = 4, 6, 31, 33
local ATOM_FORMAT_BYTES = { [8] = 1, [16] = 2, [32] = 4 } --: is(ATOM_FORMAT_BYTES, Map(Number, Number))

local ERROR, REPLY, GENERIC_EVENT = 0, 1, 35
local RECEIVE_BYTES = 262144
-- The content of other programs' properties and of images. Anything above would only fill the memory.
local MAX_MESSAGE_BYTES = 2 ^ 28
-- After this many requests without a reply, one with a reply follows, because messages only contain the lower 16 bits of the number.
local MAX_REQUESTS_WITHOUT_REPLY = 30000
local ERROR_NAMES = { "BadRequest", "BadValue", "BadWindow", "BadPixmap", "BadAtom", "BadCursor", "BadFont", "BadMatch", "BadDrawable",
	"BadAccess", "BadAlloc", "BadColor", "BadGC", "BadIDChoice", "BadName", "BadLength", "BadImplementation" }

-- disconnect_reason: Set when the connection has ended.
-- owns_clipboard: Whether it stays open because the clipboard still has what was copied in its window. The program can't exit until then.
-- max_request_bytes: Including the header.
-- rgb_visual, argb_visual: Visuals of 24 bits, and of 32 bits with an alpha channel; nil if the server has none.
local X11ServerConnection = {}
X11ServerConnection.__index = X11ServerConnection

local function ignore_reply() end --: is(ignore_reply, ReplyHandler)
local function do_nothing()
	--: returns()
end

function X11ServerConnection:disconnect(reason)
	--: is(reason, String)
	--: returns()
	if self.disconnect_reason then return end
	self.disconnect_reason = reason
	local pending = self.pending_requests
	self.pending_requests = {}
	for _, request in ipairs(pending) do
		if request.has_reply then request.on_reply(nil, 0) end
	end
end

-- Sends a request without a reply. If on_reply is set, errors are passed to it instead of being logged.
function X11ServerConnection:send_request(major_opcode, data_byte, body, descriptors, on_reply, has_reply)
	--: is(major_opcode, Number); is(data_byte, Number); is(body, String); is(descriptors, Optional(List(Descriptor)))
	--: is(on_reply, Optional(ReplyHandler)); is(has_reply, Optional(Boolean))
	--: returns()
	if self.disconnect_reason then
		if on_reply and has_reply then on_reply(nil, 0) end
		return
	end
	body = pad(body)
	local word_count = 1 + #body / 4
	self.request_count = self.request_count + 1
	if on_reply then
		local pending_request = { request_number = self.request_count, on_reply = on_reply, has_reply = has_reply or false }
		--: is(pending_request, PendingServerRequest)
		self.pending_requests[#self.pending_requests + 1] = pending_request
	end
	if has_reply then self.last_request_with_reply = self.request_count end
	-- A length of 0 says that the real one follows (BIG-REQUESTS).
	local length = word_count < 65536 and u16(word_count) or u16(0) .. u32(word_count + 1)
	local is_sent, error_message = self.socket:send(string.char(major_opcode, data_byte) .. length .. body, descriptors)
	if not is_sent then return self:disconnect(error_message or "the X server is gone") end
	if self.request_count - self.last_request_with_reply >= MAX_REQUESTS_WITHOUT_REPLY then self:call_after_sync(do_nothing) end
end

-- Sends a request that refers to an object of another program, which may no longer exist.
function X11ServerConnection:send_fallible_request(major_opcode, data_byte, body)
	--: is(major_opcode, Number); is(data_byte, Number); is(body, String)
	--: returns()
	self:send_request(major_opcode, data_byte, body, nil, ignore_reply, false)
end

-- Sends a request with a reply.
function X11ServerConnection:request_reply(major_opcode, data_byte, body, on_reply)
	--: is(major_opcode, Number); is(data_byte, Number); is(body, String); is(on_reply, ReplyHandler)
	--: returns()
	self:send_request(major_opcode, data_byte, body, nil, on_reply, true)
end

-- Sends a request and waits for its reply. Returns nil after an error. Events that arrive meanwhile are kept for dispatch_events.
function X11ServerConnection:wait_for_reply(major_opcode, data_byte, body)
	--: is(major_opcode, Number); is(data_byte, Number); is(body, String)
	--: returns(Optional(String))
	local result, is_answered = nil, false --: is(result, Optional(String))
	self:request_reply(major_opcode, data_byte, body, function(reply)
		result, is_answered = reply, true
	end)
	while not is_answered and not self.disconnect_reason do self:receive_messages(-1) end
	return result
end

-- Waits until the server has processed everything that was sent.
function X11ServerConnection:roundtrip()
	--: returns()
	self:wait_for_reply(OPCODES.get_input_focus, 0, "")
end

-- Calls on_processed when the server has processed everything that was sent.
function X11ServerConnection:call_after_sync(on_processed)
	--: is(on_processed, Function({}, {}))
	--: returns()
	self:request_reply(OPCODES.get_input_focus, 0, "", function() on_processed() end)
end

-- Receiving

function X11ServerConnection:log_error(message)
	--: is(message, String)
	--: returns()
	local code = read_u8(message, 1)
	self.log(("X11 error %s in the request %d.%d for 0x%x"):format(ERROR_NAMES[code] or tostring(code), read_u8(message, 10),
		read_u16(message, 8), read_u32(message, 4)))
end

function X11ServerConnection:handle_message(message)
	--: is(message, String)
	--: returns()
	local message_type = read_u8(message, 0) % 128
	-- KeymapNotify has no number, but nobody asks for it.
	local number = self.last_answered_request + (read_u16(message, 2) - self.last_answered_request) % 65536
	self.last_answered_request = number
	local pending = self.pending_requests
	while pending[1] and pending[1].request_number < number do
		local request = table.remove(pending, 1)
		if request and request.has_reply then request.on_reply(nil, 0) end
	end
	if message_type ~= ERROR and message_type ~= REPLY then
		self.queued_events[#self.queued_events + 1] = message
		return
	end
	local request = pending[1]
	if not request or request.request_number ~= number then
		if message_type == ERROR then self:log_error(message) end
		return
	end
	table.remove(pending, 1)
	if message_type == REPLY then request.on_reply(message, 0) else request.on_reply(nil, read_u8(message, 1)) end
end

-- Receives what arrives within timeout_ms, calls the handlers of replies, and queues the events. Returns whether anything arrived, and
-- whether linux.socket_event_loop served other descriptors meanwhile.
function X11ServerConnection:receive_messages(timeout_ms)
	--: is(timeout_ms, Number)
	--: returns(Boolean, Boolean)
	local received, error_message = self.socket:receive(RECEIVE_BYTES, timeout_ms)
	if not received then
		self:disconnect(error_message == "closed" and "the X server has ended the connection" or error_message or "the X server is gone")
		return false, false
	end
	for _, descriptor in ipairs(received.received_descriptors) do self.received_descriptors[#self.received_descriptors + 1] = descriptor end
	if received.data == "" then return false, received.has_served_others end
	self.input_chunks[#self.input_chunks + 1] = received.data
	self.input_byte_count = self.input_byte_count + #received.data
	-- A large message is only put together when it's complete.
	if self.input_byte_count < self.next_message_bytes then return true, received.has_served_others end
	local input, offset = table.concat(self.input_chunks), 0
	self.input_chunks = {}
	self.next_message_bytes = 32
	while #input - offset >= 32 do
		local message_type = read_u8(input, offset) % 128
		local size = 32
		if message_type == REPLY or message_type == GENERIC_EVENT then size = 32 + read_u32(input, offset + 4) * 4 end
		if size > MAX_MESSAGE_BYTES then
			self:disconnect("the X server sent a message that is too large")
			return true, received.has_served_others
		end
		self.next_message_bytes = size
		if #input - offset < size then break end
		local message = input:sub(offset + 1, offset + size)
		offset = offset + size
		self.next_message_bytes = 32
		self:handle_message(message)
	end
	-- A handler may have received more meanwhile.
	local rest = input:sub(offset + 1)
	table.insert(self.input_chunks, 1, rest)
	self.input_byte_count = 0
	for _, chunk in ipairs(self.input_chunks) do self.input_byte_count = self.input_byte_count + #chunk end
	return true, received.has_served_others
end

-- Calls the event handler for the queued events.
function X11ServerConnection:dispatch_queued_events()
	--: returns(Boolean)
	local has_dispatched = false
	while not self.disconnect_reason do
		local event = table.remove(self.queued_events, 1)
		if not event then break end
		has_dispatched = true
		self.event_handler(event)
	end
	return has_dispatched
end

-- Handles what arrives within timeout_ms. -1: Waits until something arrives.
-- Returns whether anything arrived, and whether linux.socket_event_loop served other descriptors meanwhile.
function X11ServerConnection:dispatch_events(timeout_ms)
	--: is(timeout_ms, Number)
	--: returns(Boolean, Boolean)
	if self:dispatch_queued_events() then return true, false end
	local has_received, has_served_others = self:receive_messages(timeout_ms)
	self:dispatch_queued_events()
	return has_received, has_served_others
end

-- on_event receives each event with its 32-byte header. The highest bit of the first byte says that a client has sent it.
function X11ServerConnection:set_event_handler(on_event)
	--: is(on_event, Function({ String }, {}))
	--: returns()
	self.event_handler = on_event
end

-- Returns a descriptor that came with the current reply.
function X11ServerConnection:take_received_descriptor()
	--: returns(Optional(Descriptor))
	local descriptor = table.remove(self.received_descriptors, 1)
	return descriptor
end

-- Resources, atoms and extensions

-- Returns an id for a new window, pixmap or the like.
function X11ServerConnection:allocate_resource_id()
	--: returns(Number)
	local free_id = table.remove(self.free_resource_ids)
	if free_id then return free_id end
	self.last_resource_number = self.last_resource_number + 1
	return self.resource_id_base + self.last_resource_number
end

-- Call this after the request that destroys the resource.
function X11ServerConnection:release_resource_id(resource_id)
	--: is(resource_id, Number)
	--: returns()
	self.free_resource_ids[#self.free_resource_ids + 1] = resource_id
end

-- Requests the atoms of names that get_atom will be called with, all at once.
function X11ServerConnection:load_atoms(names)
	--: is(names, List(String))
	--: returns()
	for _, name in ipairs(names) do self:request_atom(name, do_nothing) end
end

-- Calls on_atom with the atom, or with 0 if the connection has ended, immediately if it's known.
function X11ServerConnection:request_atom(name, on_atom)
	--: is(name, String); is(on_atom, Function({ Number }, {}))
	--: returns()
	local known_atom = self.atoms_by_name[name]
	if known_atom then return on_atom(known_atom) end
	self:request_reply(OPCODES.intern_atom, 0, u16(#name) .. u16(0) .. name, function(reply)
		local atom = reply and read_u32(reply, 8) or 0
		if atom ~= 0 then self.atoms_by_name[name], self.names_by_atom[atom] = atom, name end
		on_atom(atom)
	end)
end

-- Waits for the server if the atom isn't known yet.
function X11ServerConnection:get_atom(name)
	--: is(name, String)
	--: returns(Number)
	local known_atom = self.atoms_by_name[name]
	if known_atom then return known_atom end
	local result = 0
	self:request_atom(name, function(atom) result = atom end)
	while not self.atoms_by_name[name] and not self.disconnect_reason do self:receive_messages(-1) end
	return result
end

-- Calls on_name with nil if there is no such atom.
function X11ServerConnection:request_atom_name(atom, on_name)
	--: is(atom, Number); is(on_name, Function({ Optional(String) }, {}))
	--: returns()
	local known_name = self.names_by_atom[atom]
	if known_name then return on_name(known_name) end
	self:request_reply(OPCODES.get_atom_name, 0, u32(atom), function(reply)
		local name = reply and reply:sub(33, 32 + read_u16(reply, 8)) or nil
		if name then self.atoms_by_name[name], self.names_by_atom[atom] = atom, name end
		on_name(name)
	end)
end

function X11ServerConnection:wait_for_atom_names(atoms)
	--: is(atoms, List(Number))
	--: returns(List(String))
	local names, remaining_count = {}, #atoms --: is(names, List(String))
	for index, atom in ipairs(atoms) do
		names[index] = ""
		self:request_atom_name(atom, function(name)
			names[index], remaining_count = name or "", remaining_count - 1
		end)
	end
	while remaining_count > 0 and not self.disconnect_reason do self:receive_messages(-1) end
	return names
end

-- Asks for extensions at once, and waits for the answers. find_extension returns them afterwards.
function X11ServerConnection:load_extensions(names)
	--: is(names, List(String))
	--: returns()
	for _, name in ipairs(names) do
		self:request_reply(OPCODES.query_extension, 0, u16(#name) .. u16(0) .. name, function(reply)
			if reply and read_u8(reply, 8) == 1 then
				local extension = { major_opcode = read_u8(reply, 9), first_event_code = read_u8(reply, 10), first_error_code = read_u8(reply, 11) }
				--: is(extension, ServerExtension)
				self.extensions[name] = extension
			end
		end)
	end
	self:roundtrip()
end

function X11ServerConnection:find_extension(name)
	--: is(name, String)
	--: returns(Optional(ServerExtension))
	return self.extensions[name]
end

-- Returns the major opcode of an extension that is known to exist. 0: It doesn't, and the request will fail.
function X11ServerConnection:get_extension_opcode(name)
	--: is(name, String)
	--: returns(Number)
	local extension = self.extensions[name]
	return extension and extension.major_opcode or 0
end

-- Properties

-- property_item_bits: 8, 16 or 32.
function X11ServerConnection:change_property(window, property_name, type_name, property_item_bits, property_bytes)
	--: is(window, Number); is(property_name, String); is(type_name, String); is(property_item_bits, Number); is(property_bytes, String)
	--: returns()
	self:change_property_by_atom(window, self:get_atom(property_name), self:get_atom(type_name), property_item_bits, property_bytes)
end

function X11ServerConnection:change_property_by_atom(window, property_atom, type_atom, property_item_bits, property_bytes)
	--: is(window, Number); is(property_atom, Number); is(type_atom, Number); is(property_item_bits, Number); is(property_bytes, String)
	--: returns()
	self:send_fallible_request(OPCODES.change_property, 0, u32(window) .. u32(property_atom) .. u32(type_atom)
		.. string.char(property_item_bits, 0, 0, 0) .. u32(#property_bytes / (ATOM_FORMAT_BYTES[property_item_bits] or 1)) .. property_bytes)
end

function X11ServerConnection:delete_property(window, property_name)
	--: is(window, Number); is(property_name, String)
	--: returns()
	self:send_fallible_request(OPCODES.delete_property, 0, u32(window) .. u32(self:get_atom(property_name)))
end

local function read_property_reply(reply)
	--: is(reply, Optional(String))
	--: returns(Optional(PropertyValue))
	if not reply then return nil end
	local property_type_atom, property_item_bits = read_u32(reply, 8), read_u8(reply, 1)
	if property_type_atom == 0 then return nil end
	return { property_type_atom = property_type_atom, property_item_bits = property_item_bits,
		property_bytes = reply:sub(33, 32 + read_u32(reply, 16) * (ATOM_FORMAT_BYTES[property_item_bits] or 0)) }
end

-- Calls on_value with nil if the window or the property doesn't exist. is_deleted: Deletes it after reading.
function X11ServerConnection:request_property(window, property_atom, is_deleted, on_value)
	--: is(window, Number); is(property_atom, Number); is(is_deleted, Boolean); is(on_value, Function({ Optional(PropertyValue) }, {}))
	--: returns()
	self:request_reply(OPCODES.get_property, is_deleted and 1 or 0, u32(window) .. u32(property_atom) .. u32(0) .. u32(0)
		.. u32(MAX_MESSAGE_BYTES / 8), function(reply) on_value(read_property_reply(reply)) end)
end

function X11ServerConnection:wait_for_property(window, property_name)
	--: is(window, Number); is(property_name, String)
	--: returns(Optional(PropertyValue))
	return read_property_reply(self:wait_for_reply(OPCODES.get_property, 0, u32(window) .. u32(self:get_atom(property_name)) .. u32(0)
		.. u32(0) .. u32(MAX_MESSAGE_BYTES / 8)))
end

-- Returns the items of a property with 32-bit items, or an empty list.
function M.list_property_numbers(property_value)
	--: is(property_value, Optional(PropertyValue))
	--: returns(List(Number))
	local numbers = {} --: is(numbers, List(Number))
	if not property_value or property_value.property_item_bits ~= 32 then return numbers end
	for offset = 0, #property_value.property_bytes - 4, 4 do numbers[#numbers + 1] = read_u32(property_value.property_bytes, offset) end
	return numbers
end

-- Sends a ClientMessage with five 32-bit values.
-- event_mask: 0: To the program that created the destination window.
function X11ServerConnection:send_client_message(destination_window, event_mask, event_window, message_type, values)
	--: is(destination_window, Number); is(event_mask, Number); is(event_window, Number); is(message_type, String); is(values, List(Number))
	--: returns()
	local data = {} --: is(data, List(String))
	for index = 1, 5 do data[index] = u32(values[index] or 0) end
	self:send_fallible_request(OPCODES.send_event, 0, u32(destination_window) .. u32(event_mask) .. string.char(33, 32) .. u16(0)
		.. u32(event_window) .. u32(self:get_atom(message_type)) .. table.concat(data))
end

-- Closing

-- Call this instead of close if the connection still has to answer other programs, such as for the clipboard. It closes when is_needed()
-- returns false.
function X11ServerConnection:keep_open_while(is_needed)
	--: is(is_needed, Function({}, { Boolean }))
	--: returns()
	self.should_stay_connected = is_needed
end

-- Handles the events that have arrived if keep_open_while was called. Call this when the socket is readable.
function X11ServerConnection:dispatch_while_kept_open()
	--: returns()
	local is_needed = self.should_stay_connected
	if not is_needed then return end
	self:dispatch_events(0)
	if self.disconnect_reason or not is_needed() then
		self.should_stay_connected = nil
		self:close()
	end
end

function X11ServerConnection:close()
	--: returns()
	for _, descriptor in ipairs(self.received_descriptors) do self.close_descriptor(descriptor) end
	self.received_descriptors = {}
	self.socket:close()
	self:disconnect("closed")
	-- The handler references the window, which would otherwise live as long as the connection.
	self.event_handler, self.queued_events = do_nothing, {}
end

-- Setup

-- Finds the first TrueColor visual of this depth whose colors are laid out as 0xRRGGBB, with the alpha channel, if any, above.
local function find_rgb_visual(setup, depths_offset, depth_count, visual_depth)
	--: is(setup, String); is(depths_offset, Number); is(depth_count, Number); is(visual_depth, Number)
	--: returns(Optional(Number))
	local offset = depths_offset
	for _ = 1, depth_count do
		local depth, visual_count = read_u8(setup, offset), read_u16(setup, offset + 2)
		for index = 0, visual_count - 1 do
			local visual_offset = offset + 8 + index * 24
			if depth == visual_depth and read_u8(setup, visual_offset + 4) == 4 and read_u32(setup, visual_offset + 8) == 0xff0000
				and read_u32(setup, visual_offset + 12) == 0xff00 and read_u32(setup, visual_offset + 16) == 0xff then
				return read_u32(setup, visual_offset)
			end
		end
		offset = offset + 8 + visual_count * 24
	end
	return nil
end

-- Waits for the answer to the connection setup. Returns it, or nil and an error message.
local function receive_setup(socket)
	--: is(socket, socket_event_loops.Socket)
	--: returns(Optional(String), Optional(String))
	local setup = ""
	while #setup < 8 or #setup < 8 + read_u16(setup, 6) * 4 do
		local received, error_message = socket:receive(RECEIVE_BYTES, -1)
		if not received then return nil, error_message == "closed" and "the X server refused the connection" or error_message end
		setup = setup .. received.data
	end
	if read_u8(setup, 0) ~= 1 then
		local refusal = setup:sub(9, 8 + read_u8(setup, 1)):gsub("%s+$", "")
		return nil, "the X server refused the connection: " .. refusal
	end
	return setup, nil
end

-- Returns the cookie for a display ("0") in the content of an authority file (Xau), or "".
function M.find_authorization_cookie(authority_file, display_number)
	--: is(authority_file, String); is(display_number, String)
	--: returns(String)
	local position = 1
	local function read_counted_string()
		--: returns(String)
		local high, low = authority_file:byte(position, position + 1)
		local size = (high or 0) * 256 + (low or 0)
		local text = authority_file:sub(position + 2, position + 1 + size)
		position = position + 2 + size
		return text
	end
	while position + 1 < #authority_file do
		position = position + 2
		local _, number, name, cookie = read_counted_string(), read_counted_string(), read_counted_string(), read_counted_string()
		if (number == display_number or number == "") and name == "MIT-MAGIC-COOKIE-1" then return cookie end
	end
	return ""
end

-- socket: Connected to the server. This function closes it if it fails.
-- cookie: From find_authorization_cookie.
-- Waits for the server. Returns nil and an error message if it refuses the connection.
function M.create_server_connection(socket, close_descriptor, cookie, log)
	--: is(socket, socket_event_loops.Socket); is(close_descriptor, Function({ Descriptor }, {})); is(cookie, String)
	--: is(log, Function({ String }, {}))
	--: returns(Optional(X11ServerConnection), Optional(String))
	local authorization_name = cookie ~= "" and "MIT-MAGIC-COOKIE-1" or ""
	local is_sent, send_error = socket:send("l\0" .. u16(11) .. u16(0) .. u16(#authorization_name) .. u16(#cookie) .. u16(0)
		.. pad(authorization_name) .. pad(cookie))
	local setup, setup_error = nil, send_error --: is(setup, Optional(String)); is(setup_error, Optional(String))
	if is_sent then setup, setup_error = receive_setup(socket) end
	if not setup then
		socket:close()
		return nil, setup_error or "the X server refused the connection"
	end
	local vendor_bytes = read_u16(setup, 24)
	local screen_offset = 40 + vendor_bytes + (4 - vendor_bytes % 4) % 4 + 8 * read_u8(setup, 29)
	local self = setmetatable({ socket = socket, close_descriptor = close_descriptor, log = log, disconnect_reason = nil,
		request_count = 0, last_answered_request = 0, last_request_with_reply = 0, pending_requests = {}, queued_events = {},
		received_descriptors = {}, input_chunks = {}, input_byte_count = 0, next_message_bytes = 32, event_handler = do_nothing,
		resource_id_base = read_u32(setup, 12), last_resource_number = 0, free_resource_ids = {}, atoms_by_name = {}, names_by_atom = {},
		extensions = {}, max_request_bytes = read_u16(setup, 26) * 4, root_window = read_u32(setup, screen_offset),
		root_visual = read_u32(setup, screen_offset + 32), rgb_visual = find_rgb_visual(setup, screen_offset + 40,
			read_u8(setup, screen_offset + 39), 24), argb_visual = find_rgb_visual(setup, screen_offset + 40, read_u8(setup, screen_offset + 39), 32),
		should_stay_connected = nil, owns_clipboard = false }, X11ServerConnection)
	--: is(self.pending_requests, List(PendingServerRequest)); is(self.queued_events, List(String)); is(self.disconnect_reason, Optional(String))
	--: is(self.received_descriptors, List(Descriptor)); is(self.input_chunks, List(String)); is(self.free_resource_ids, List(Number))
	--: is(self.event_handler, Function({ String }, {})); is(self.atoms_by_name, Map(String, Number)); is(self.names_by_atom, Map(Number, String))
	--: is(self.extensions, Map(String, ServerExtension)); is(self.should_stay_connected, Optional(Function({}, { Boolean })))
	self:load_extensions({ "BIG-REQUESTS", "MIT-SHM", "Present", "DRI3", "XInputExtension", "XFIXES", "RANDR", "SHAPE", "SYNC", "XKEYBOARD",
		"RENDER" })
	-- The server refuses the other requests of this extension until a client has told its version.
	local xfixes = self:find_extension("XFIXES")
	if xfixes then self:wait_for_reply(xfixes.major_opcode, 0, u32(5) .. u32(0)) end
	local big_requests = self:find_extension("BIG-REQUESTS")
	local big_requests_reply = big_requests and self:wait_for_reply(big_requests.major_opcode, 0, "")
	if big_requests_reply then self.max_request_bytes = min(read_u32(big_requests_reply, 8) * 4, 2 ^ 24) end
	self.max_request_bytes = max(4096, floor(self.max_request_bytes / 4) * 4)
	if self.disconnect_reason then
		socket:close()
		return nil, self.disconnect_reason
	end
	return self, nil
end

M.X11ServerConnection = X11ServerConnection

return M
