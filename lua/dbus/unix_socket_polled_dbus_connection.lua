-- Implements dbus.polled_connection over a Unix socket, with the wire protocol of the D-Bus Specification: SASL EXTERNAL authentication,
-- little-endian marshaling, method calls and signals, both sent and received.
local memories = require("bind.memory")
local polled_connections = require("dbus.polled_connection")
local socket_event_loops = require("linux.socket_event_loop")
local value = require("dbus.variant_values")

local floor = math.floor

--: local IncomingCall = polled_connections.IncomingCall
--: local IncomingReply = polled_connections.IncomingReply
--: local MethodCallHandler = polled_connections.MethodCallHandler
--: local PolledConnectionOptions = polled_connections.PolledConnectionOptions
--: local SignalListener = polled_connections.SignalListener
--: local SignalMatchRule = polled_connections.SignalMatchRule
--: local Socket = socket_event_loops.Socket
--: SignalSubscription = { match_rule = SignalMatchRule, on_signal = SignalListener }

local UnixSocketPolledDbusConnection = {}
UnixSocketPolledDbusConnection.__index = UnixSocketPolledDbusConnection

local METHOD_CALL, METHOD_RETURN, ERROR, SIGNAL = 1, 2, 3, 4
local NO_REPLY_EXPECTED = 1
local PATH_FIELD, INTERFACE_FIELD, MEMBER_FIELD, ERROR_NAME_FIELD, REPLY_SERIAL_FIELD, DESTINATION_FIELD, SENDER_FIELD, SIGNATURE_FIELD = 1, 2, 3, 4, 5, 6, 7, 8
local LITTLE_ENDIAN = 108 -- "l"

local BUS_NAME, BUS_PATH = "org.freedesktop.DBus", "/org/freedesktop/DBus"

local ALIGNMENTS = { y = 1, b = 4, n = 2, q = 2, i = 4, u = 4, x = 8, t = 8, d = 8, s = 4, o = 4, g = 1, v = 1, a = 4,
	["("] = 8, ["{"] = 8, h = 4 }
--: is(ALIGNMENTS, Map(String, Number))
-- In bytes.
local INTEGER_SIZES = { y = 1, n = 2, q = 2, i = 4, u = 4, h = 4, x = 8, t = 8 }
--: is(INTEGER_SIZES, Map(String, Number))

local function get_alignment(value_type)
	--: is(value_type, String)
	--: returns(Number)
	return ALIGNMENTS[value_type:sub(1, 1)] or 1
end

-- Returns the single complete type that starts at start_position, and the position after it.
local function read_complete_type(signature, start_position)
	--: is(signature, String)
	--: is(start_position, Number)
	--: returns(String, Number)
	local type_code = signature:sub(start_position, start_position)
	if type_code == "a" then
		local _, end_position = read_complete_type(signature, start_position + 1)
		return signature:sub(start_position, end_position - 1), end_position
	elseif type_code == "(" or type_code == "{" then
		local closing_bracket = type_code == "(" and ")" or "}"
		local position = start_position + 1
		while signature:sub(position, position) ~= closing_bracket do
			if position > #signature then error("bad D-Bus signature " .. signature) end
			local _, next_position = read_complete_type(signature, position)
			position = next_position
		end
		return signature:sub(start_position, position), position + 1
	end
	return type_code, start_position + 1
end

local function split_signature(signature)
	--: is(signature, String)
	--: returns(List(String))
	local value_types, position = {}, 1
	while position <= #signature do
		local value_type, next_position = read_complete_type(signature, position)
		value_types[#value_types + 1] = value_type
		position = next_position
	end
	return value_types
end

local Writer = {}
Writer.__index = Writer

-- start_offset: The offset in the message, which determines the alignment.
local function create_writer(memory, start_offset)
	--: is(memory, memories.Memory)
	--: returns(Writer)
	local parts = {}
	--: is(parts, List(String))
	return setmetatable({ memory = memory, parts = parts, offset = start_offset }, Writer)
end

function Writer:append_bytes(bytes)
	--: is(bytes, String)
	--: returns()
	self.parts[#self.parts + 1] = bytes
	self.offset = self.offset + #bytes
end

function Writer:align(alignment)
	local padding_byte_count = (alignment - self.offset % alignment) % alignment
	if padding_byte_count > 0 then self:append_bytes(string.rep("\0", padding_byte_count)) end
end

function Writer:write_integer(integer, byte_count)
	local bytes = {}
	for position = 1, byte_count do
		bytes[position] = string.char(integer % 256)
		integer = floor(integer / 256)
	end
	self:append_bytes(table.concat(bytes))
end

-- A dictionary is a list of entries, and each entry is a list of its key and its value.
function Writer:write_value(value_type, written_value)
	--: is(value_type, String)
	--: is(written_value, value.Value)
	--: returns()
	local type_code = value_type:sub(1, 1)
	self:align(get_alignment(value_type))
	local integer_size = INTEGER_SIZES[type_code]
	if integer_size and written_value.discriminator == "number" then
		self:write_integer(written_value.number, integer_size)
	elseif type_code == "b" and written_value.discriminator == "flag" then
		self:write_integer(written_value.flag and 1 or 0, 4)
	elseif type_code == "d" and written_value.discriminator == "number" then
		local double = self.memory.Doubles(1)
		double:set(0, written_value.number)
		self:append_bytes(double:bytes():text(0, 8))
	elseif (type_code == "s" or type_code == "o") and written_value.discriminator == "text" then
		self:write_integer(#written_value.text, 4)
		self:append_bytes(written_value.text .. "\0")
	elseif type_code == "g" and written_value.discriminator == "text" then
		self:write_integer(#written_value.text, 1)
		self:append_bytes(written_value.text .. "\0")
	elseif type_code == "v" and written_value.discriminator == "variant" then
		self:write_value("g", value.text(written_value.signature))
		self:write_value(written_value.signature, written_value.value)
	elseif type_code == "a" and written_value.discriminator == "items" then
		-- The length of an array doesn't include the padding before the first element.
		local element_type = value_type:sub(2)
		local element_alignment = get_alignment(element_type)
		local elements_start = self.offset + 4
		elements_start = elements_start + (element_alignment - elements_start % element_alignment) % element_alignment
		local element_writer = create_writer(self.memory, elements_start)
		for _, element in ipairs(written_value.items) do element_writer:write_value(element_type, element) end
		self:write_integer(element_writer.offset - elements_start, 4)
		self:align(element_alignment)
		self:append_bytes(element_writer:get_bytes())
	elseif (type_code == "(" or type_code == "{") and written_value.discriminator == "items" then
		self:write_values(value_type:sub(2, -2), written_value.items)
	else
		error("cannot marshal a " .. written_value.discriminator .. " as D-Bus type " .. value_type)
	end
end

function Writer:write_values(signature, written_values)
	--: is(written_values, List(value.Value))
	--: returns()
	for position, value_type in ipairs(split_signature(signature)) do
		local written_value = written_values[position]
		if not written_value then error("too few values for D-Bus signature " .. signature) end
		self:write_value(value_type, written_value)
	end
end

function Writer:get_bytes() return table.concat(self.parts) end

-- Its functions raise an error if the message is incomplete or has invalid types.
local Reader = {}
Reader.__index = Reader

local function create_reader(memory, message, start_offset)
	--: is(memory, memories.Memory)
	--: is(message, String)
	--: returns(Reader)
	return setmetatable({ memory = memory, message = message, offset = start_offset }, Reader)
end

function Reader:align(alignment) self.offset = self.offset + (alignment - self.offset % alignment) % alignment end

function Reader:read_bytes(byte_count)
	local bytes = self.message:sub(self.offset + 1, self.offset + byte_count)
	if #bytes < byte_count then error("a D-Bus message is incomplete") end
	self.offset = self.offset + byte_count
	return bytes
end

function Reader:read_integer(byte_count)
	local integer, place_value = 0, 1
	for _, byte in ipairs({ self:read_bytes(byte_count):byte(1, -1) }) do
		integer = integer + byte * place_value
		place_value = place_value * 256
	end
	return integer
end

local function signed_from_unsigned(unsigned, byte_count) return unsigned >= 2 ^ (8 * byte_count - 1) and unsigned - 2 ^ (8 * byte_count) or unsigned end

-- length_size: How many bytes the length of the text has.
function Reader:read_text(length_size)
	local text = self:read_bytes(self:read_integer(length_size))
	self:read_bytes(1)
	return text
end

function Reader:read_variant()
	local signature = self:read_text(1)
	return value.variant(signature, self:read_value(signature))
end

-- Reads the length of an array, and returns the offset of its end.
function Reader:read_array_end(element_type)
	local byte_count = self:read_integer(4)
	self:align(get_alignment(element_type))
	return self.offset + byte_count
end

function Reader:read_value(value_type)
	--: is(value_type, String)
	--: returns(value.Value)
	local type_code = value_type:sub(1, 1)
	self:align(get_alignment(value_type))
	local integer_size = INTEGER_SIZES[type_code]
	if integer_size == 8 then
		-- Read as two halves, since a small negative number would lose precision as an unsigned 64-bit one.
		local low, high = self:read_integer(4), self:read_integer(4)
		return value.number(low + (type_code == "x" and signed_from_unsigned(high, 4) or high) * 2 ^ 32)
	elseif integer_size then
		local unsigned = self:read_integer(integer_size)
		return value.number((type_code == "n" or type_code == "i") and signed_from_unsigned(unsigned, integer_size) or unsigned)
	elseif type_code == "b" then
		return value.flag(self:read_integer(4) ~= 0)
	elseif type_code == "d" then
		local double = self.memory.Doubles(1)
		double:bytes():write_string(0, self:read_bytes(8))
		return value.number(double:get(0))
	elseif type_code == "s" or type_code == "o" then
		return value.text(self:read_text(4))
	elseif type_code == "g" then
		return value.text(self:read_text(1))
	elseif type_code == "v" then
		return self:read_variant()
	elseif type_code == "a" then
		self:align(4)
		local element_type = value_type:sub(2)
		local end_offset = self:read_array_end(element_type)
		local elements = {}
		--: is(elements, List(value.Value))
		while self.offset < end_offset do
			local previous_offset = self.offset
			elements[#elements + 1] = self:read_value(element_type)
			if self.offset == previous_offset then error("a D-Bus array of nothing") end
		end
		return value.items(elements)
	elseif type_code == "(" or type_code == "{" then
		return value.items(self:read_values(value_type:sub(2, -2)))
	end
	error("cannot unmarshal D-Bus type " .. value_type)
end

function Reader:read_values(signature)
	local read_values = {}
	--: is(read_values, List(value.Value))
	for position, value_type in ipairs(split_signature(signature)) do read_values[position] = self:read_value(value_type) end
	return read_values
end

-- message_serial: Of this message. reply_serial: Of the method call that this message answers.
--: ParsedMessage = {
--:   message_type = Number, body = List(value.Value), object_path = Optional(String), interface_name = Optional(String),
--:   member_name = Optional(String), error_name = Optional(String), message_serial = Number, is_reply_unwanted = Boolean,
--:   reply_serial = Optional(Number), sender_name = Optional(String),
--: }

local function read_message(memory, message)
	--: is(memory, memories.Memory); is(message, String)
	--: returns(ParsedMessage)
	local message_reader = create_reader(memory, message, 1)
	local message_type = message_reader:read_integer(1)
	local is_reply_unwanted = message_reader:read_integer(1) % 2 == NO_REPLY_EXPECTED
	message_reader.offset = 8
	local message_serial = message_reader:read_integer(4)
	local header_fields = {}
	--: is(header_fields, Map(Number, value.Value))
	local end_offset = message_reader:read_array_end("(yv)")
	while message_reader.offset < end_offset do
		message_reader:align(8)
		local field_code = message_reader:read_integer(1)
		header_fields[field_code] = message_reader:read_variant().value
	end
	message_reader:align(8)
	local signature = value.as_text(header_fields[SIGNATURE_FIELD])
	return { message_type = message_type, message_serial = message_serial, is_reply_unwanted = is_reply_unwanted, body = message_reader:read_values(signature or ""), object_path = value.as_text(header_fields[PATH_FIELD]),
		interface_name = value.as_text(header_fields[INTERFACE_FIELD]), member_name = value.as_text(header_fields[MEMBER_FIELD]),
		error_name = value.as_text(header_fields[ERROR_NAME_FIELD]), reply_serial = value.as_number(header_fields[REPLY_SERIAL_FIELD]),
		sender_name = value.as_text(header_fields[SENDER_FIELD]) }
end

-- Authenticates with SASL EXTERNAL, and then calls Hello, which returns the unique name of the connection.
local function authenticate(options, socket, timeout_ms)
	--: is(options, PolledConnectionOptions)
	--: is(socket, Socket)
	local user_id_parts = {}
	for digit in tostring(options.user_id):gmatch("%d") do user_id_parts[#user_id_parts + 1] = "3" .. digit end
	local is_sent, error_message = socket:send("\0AUTH EXTERNAL " .. table.concat(user_id_parts) .. "\r\n")
	if not is_sent then return nil, error_message end
	local response, answer_deadline_ms = "", options.now_ms() + timeout_ms
	while not response:find("\r\n") do
		local remaining_ms = math.max(0, math.ceil(answer_deadline_ms - options.now_ms()))
		local received, receive_error = socket:receive(512, remaining_ms)
		if not received then return nil, receive_error end
		if received.data == "" and (not received.has_served_others or remaining_ms == 0) then return nil, "no answer to authentication" end
		response = response .. received.data
	end
	if not response:find("^OK ") then return nil, "authentication refused: " .. response:gsub("%s+$", "") end
	socket:send("BEGIN\r\n")
	local reply_callbacks, subscriptions = {}, {}
	--: is(reply_callbacks, Map(Number, Function({ IncomingReply }, {})))
	--: is(subscriptions, List(SignalSubscription))
	local connection = setmetatable({ options = options, socket = socket, received_bytes = "", last_serial = 0, reply_callbacks = reply_callbacks,
		subscriptions = subscriptions, unique_dbus_connection_name = "", handle_method_call = nil, dbus_disconnect_reason = nil }, UnixSocketPolledDbusConnection)
	local hello_state = { answered = false, named = false }
	connection:call_method(BUS_NAME, BUS_PATH, BUS_NAME, "Hello", "", {}, function(reply)
		local unique_name = reply.is_success and value.as_text(reply.body[1]) or nil
		connection.unique_dbus_connection_name = unique_name or ""
		hello_state.answered, hello_state.named = true, unique_name ~= nil
	end)
	connection:dispatch_until(function() return hello_state.answered end, timeout_ms)
	if not hello_state.named then return nil, "the bus did not answer Hello" end
	return connection
end

local BYTES_BY_HEX = {}
for byte = 0, 255 do BYTES_BY_HEX[("%02x"):format(byte)] = string.char(byte) end

local function connect_to_address(options, address_list, timeout_ms)
	--: is(options, PolledConnectionOptions)
	--: is(address_list, String)
	local error_messages = {}
	for address in address_list:gmatch("[^;]+") do
		local transport, key_value_text = address:match("^(%w+):(.*)$")
		local address_values = {}
		--: is(address_values, Map(String, String))
		for key, escaped_value in (key_value_text or ""):gmatch("([^,=]+)=([^,]*)") do
			address_values[key] = escaped_value:gsub("%%(%x%x)", function(hex) return BYTES_BY_HEX[hex:lower()] end)
		end
		local error_message = "unsupported address " .. address
		local socket_path = address_values.path or address_values.abstract
		if transport == "unix" and socket_path then
			local socket, connect_error = options.connect_socket(socket_path, not address_values.path)
			if socket then
				local connection
				connection, connect_error = authenticate(options, socket, timeout_ms)
				if connection then return connection end
				socket:close()
			end
			error_message = connect_error
		end
		error_messages[#error_messages + 1] = error_message
	end
	return nil, #error_messages > 0 and table.concat(error_messages, "; ") or "empty bus address"
end

-- header_texts: By field code.
local function send_message(connection, message_type, flags, header_texts, signature, arguments)
	--: is(connection, UnixSocketPolledDbusConnection)
	--: is(header_texts, Map(Number, String))
	--: is(signature, String)
	--: is(arguments, List(value.Value))
	--: returns()
	connection.last_serial = connection.last_serial + 1
	local memory = connection.options.memory
	local body_writer = create_writer(memory, 0)
	body_writer:write_values(signature, arguments)
	local header_fields = {}
	--: is(header_fields, List(value.Value))
	local function add_header_field(field_code, value_type)
		--: is(value_type, String)
		--: returns()
		local text = header_texts[field_code]
		if text then header_fields[#header_fields + 1] = value.items({ value.number(field_code), value.variant(value_type, value.text(text)) }) end
	end
	add_header_field(PATH_FIELD, "o")
	add_header_field(INTERFACE_FIELD, "s")
	add_header_field(MEMBER_FIELD, "s")
	add_header_field(ERROR_NAME_FIELD, "s")
	add_header_field(DESTINATION_FIELD, "s")
	local reply_serial = tonumber(header_texts[REPLY_SERIAL_FIELD])
	if reply_serial then header_fields[#header_fields + 1] = value.items({ value.number(REPLY_SERIAL_FIELD), value.variant("u", value.number(reply_serial)) }) end
	if signature ~= "" then header_fields[#header_fields + 1] = value.items({ value.number(SIGNATURE_FIELD), value.variant("g", value.text(signature)) }) end
	local header_writer = create_writer(memory, 0)
	header_writer:write_integer(LITTLE_ENDIAN, 1)
	header_writer:write_integer(message_type, 1)
	header_writer:write_integer(flags, 1)
	header_writer:write_integer(1, 1) -- The protocol version.
	header_writer:write_integer(body_writer.offset, 4)
	header_writer:write_integer(connection.last_serial, 4)
	header_writer:write_value("a(yv)", value.items(header_fields))
	header_writer:align(8)
	local is_sent, error_message = connection.socket:send(header_writer:get_bytes() .. body_writer:get_bytes())
	if not is_sent then connection.dbus_disconnect_reason = error_message end
end

-- on_reply: nil: Tells the service not to reply.
function UnixSocketPolledDbusConnection:call_method(destination, object_path, interface_name, method_name, signature, arguments, on_reply)
	--: is(destination, String); is(object_path, String); is(interface_name, String); is(method_name, String)
	--: is(signature, String)
	--: is(arguments, List(value.Value))
	--: is(on_reply, Optional(Function({ IncomingReply }, {})))
	--: returns()
	self.reply_callbacks[self.last_serial + 1] = on_reply
	send_message(self, METHOD_CALL, on_reply and 0 or NO_REPLY_EXPECTED,
		{ [PATH_FIELD] = object_path, [INTERFACE_FIELD] = interface_name, [MEMBER_FIELD] = method_name, [DESTINATION_FIELD] = destination }, signature, arguments)
end

function UnixSocketPolledDbusConnection:emit_signal(object_path, interface_name, signal_name, signature, arguments)
	--: is(object_path, String); is(interface_name, String); is(signal_name, String)
	--: is(signature, String)
	--: is(arguments, List(value.Value))
	--: returns()
	send_message(self, SIGNAL, NO_REPLY_EXPECTED, { [PATH_FIELD] = object_path, [INTERFACE_FIELD] = interface_name, [MEMBER_FIELD] = signal_name }, signature, arguments)
end

-- handle_method_call: If it raises an error, the caller gets an error reply.
function UnixSocketPolledDbusConnection:set_method_call_handler(handle_method_call)
	--: is(handle_method_call, MethodCallHandler)
	--: returns()
	self.handle_method_call = handle_method_call
end

local function answer_method_call(connection, message)
	--: is(connection, UnixSocketPolledDbusConnection)
	--: is(message, ParsedMessage)
	--: returns()
	local handle_method_call, sender_name = connection.handle_method_call, message.sender_name
	local incoming_call = { object_path = message.object_path or "", interface_name = message.interface_name, method_name = message.member_name or "", arguments = message.body,
		sender_name = sender_name }
	--: is(incoming_call, IncomingCall)
	local reply, error_message = nil, "nothing is served here"
	if handle_method_call then
		local is_success, reply_or_error = pcall(function() return handle_method_call(incoming_call) end)
		if is_success then reply, error_message = reply_or_error, "" else error_message = reply_or_error end
	end
	if message.is_reply_unwanted or not sender_name then return end
	local header_texts = { [DESTINATION_FIELD] = sender_name, [REPLY_SERIAL_FIELD] = tostring(message.message_serial) }
	--: is(header_texts, Map(Number, String))
	if not reply then
		header_texts[ERROR_NAME_FIELD] = BUS_NAME .. (handle_method_call and ".Error.Failed" or ".Error.UnknownObject")
		send_message(connection, ERROR, NO_REPLY_EXPECTED, header_texts, "s", { value.text(error_message) })
	else
		header_texts[ERROR_NAME_FIELD] = reply.error_name
		send_message(connection, reply.error_name and ERROR or METHOD_RETURN, NO_REPLY_EXPECTED, header_texts, reply.signature, reply.body)
	end
end

-- bus_method_name: "AddMatch" or "RemoveMatch".
function UnixSocketPolledDbusConnection:update_match_rule(bus_method_name, match_rule)
	--: is(bus_method_name, String)
	--: is(match_rule, SignalMatchRule)
	--: returns()
	local rule_parts = { "type='signal'" }
	local function add_condition(key, expected_value)
		--: is(expected_value, Optional(String))
		--: returns()
		if expected_value then rule_parts[#rule_parts + 1] = key .. "='" .. expected_value .. "'" end
	end
	add_condition("sender", match_rule.sender_name)
	add_condition("path", match_rule.object_path)
	add_condition("interface", match_rule.interface_name)
	add_condition("member", match_rule.signal_name)
	for position, expected_argument in ipairs(match_rule.string_arguments or {}) do add_condition("arg" .. (position - 1), expected_argument) end
	self:call_method(BUS_NAME, BUS_PATH, BUS_NAME, bus_method_name, "s", { value.text(table.concat(rule_parts, ",")) })
end

-- Returns a function that ends the subscription.
function UnixSocketPolledDbusConnection:subscribe_to_signal(match_rule, on_signal)
	--: is(match_rule, SignalMatchRule)
	--: is(on_signal, SignalListener)
	--: returns(Function({}, {}))
	local subscription = { match_rule = match_rule, on_signal = on_signal }
	--: is(subscription, SignalSubscription)
	self:update_match_rule("AddMatch", match_rule)
	self.subscriptions[#self.subscriptions + 1] = subscription
	return function()
		for position, other_subscription in ipairs(self.subscriptions) do
			if other_subscription == subscription then
				table.remove(self.subscriptions, position)
				self:update_match_rule("RemoveMatch", match_rule)
				return
			end
		end
	end
end

local function does_message_match(match_rule, message)
	--: is(match_rule, SignalMatchRule)
	--: is(message, ParsedMessage)
	--: returns(Boolean)
	local function is_unset_or_equal(expected_value, actual_value)
		--: is(expected_value, Optional(String))
		--: is(actual_value, Optional(String))
		--: returns(Boolean)
		return expected_value == nil or expected_value == actual_value
	end
	for position, expected_argument in ipairs(match_rule.string_arguments or {}) do
		if value.as_text(message.body[position]) ~= expected_argument then return false end
	end
	return is_unset_or_equal(match_rule.sender_name, message.sender_name) and is_unset_or_equal(match_rule.object_path, message.object_path)
		and is_unset_or_equal(match_rule.interface_name, message.interface_name) and is_unset_or_equal(match_rule.signal_name, message.member_name)
end

function UnixSocketPolledDbusConnection:dispatch_message(message_bytes)
	--: is(message_bytes, String)
	--: returns()
	local is_readable, message = pcall(function() return read_message(self.options.memory, message_bytes) end)
	if not is_readable then message = nil end
	-- Messages that can't be read are ignored.
	if not message then return end
	local message_type, reply_serial = message.message_type, message.reply_serial
	if reply_serial and (message_type == METHOD_RETURN or message_type == ERROR) then
		local on_reply = self.reply_callbacks[reply_serial]
		self.reply_callbacks[reply_serial] = nil
		local reply = { is_success = message_type == METHOD_RETURN, body = message.body, error_name = message.error_name }
		--: is(reply, IncomingReply)
		if on_reply then on_reply(reply) end
	elseif message_type == METHOD_CALL then
		answer_method_call(self, message)
	elseif message_type == SIGNAL then
		for _, subscription in ipairs({ unpack(self.subscriptions) }) do
			if does_message_match(subscription.match_rule, message) then subscription.on_signal(message.body) end
		end
	end
end

-- Waits up to timeout_ms for data, and dispatches all complete messages. Returns whether there was data. After an error, sets
-- dbus_disconnect_reason.
function UnixSocketPolledDbusConnection:read_and_dispatch(timeout_ms)
	--: is(timeout_ms, Number)
	--: returns(Boolean)
	if self.dbus_disconnect_reason then return false end
	local received, error_message = self.socket:receive(65536, timeout_ms)
	if not received then
		self.dbus_disconnect_reason = error_message
		return false
	end
	self.received_bytes = self.received_bytes .. received.data
	while #self.received_bytes >= 16 do
		local header_reader = create_reader(self.options.memory, self.received_bytes, 0)
		if header_reader:read_integer(1) ~= LITTLE_ENDIAN then
			self.dbus_disconnect_reason = "big-endian D-Bus messages are not supported"
			return false
		end
		header_reader.offset = 4
		local body_byte_count = header_reader:read_integer(4)
		header_reader.offset = 12
		local fields_byte_count = header_reader:read_integer(4)
		local message_byte_count = 16 + fields_byte_count + (8 - fields_byte_count % 8) % 8 + body_byte_count
		if #self.received_bytes < message_byte_count then break end
		local message_bytes = self.received_bytes:sub(1, message_byte_count)
		self.received_bytes = self.received_bytes:sub(message_byte_count + 1)
		self:dispatch_message(message_bytes)
	end
	return received.data ~= ""
end

function UnixSocketPolledDbusConnection:dispatch_until(is_done, timeout_ms)
	--: is(is_done, Function({}, { Boolean })); is(timeout_ms, Number)
	--: returns()
	local start_ms = self.options.now_ms()
	while not is_done() and not self.dbus_disconnect_reason do
		local remaining_ms = timeout_ms - (self.options.now_ms() - start_ms)
		if remaining_ms <= 0 then break end
		self:read_and_dispatch(math.max(1, floor(math.min(remaining_ms, 50))))
	end
end

-- on_readable: Called when data arrives while the program waits for any of its sockets; nil: removes the callback.
function UnixSocketPolledDbusConnection:set_readable_callback(on_readable)
	--: is(on_readable, Optional(Function({}, {})))
	--: returns()
	local descriptor = self.socket.fd
	if descriptor then self.options.watch_descriptor(descriptor, on_readable) end
end

function UnixSocketPolledDbusConnection:close_polled_dbus_connection()
	--: returns()
	self.socket:close()
	self.dbus_disconnect_reason = self.dbus_disconnect_reason or "closed"
end

--: extends(UnixSocketPolledDbusConnection, polled_connections.PolledConnection)

local M = {}

function M.create_unix_socket_polled_dbus_connector(options)
	--: is(options, PolledConnectionOptions)
	--: returns(polled_connections.PolledConnector)
	return { open_connection = function(address_list, timeout_ms) return connect_to_address(options, address_list, timeout_ms) end }
end

return M
