-- A client connection in PipeWire's native protocol, for everything that needs no shared memory: listing, creating and removing objects, and properties. Samples need shared memory.
--
-- The protocol is only specified by PipeWire's source, here version 1.6: the frames in src/modules/module-protocol-native/connection.c, and the methods and events in protocol-native.c there and in the extensions.
local sound_server_socket = require("audio_io.sound_server_socket")
local libc = require("c.libc")
local memories = require("bind.memory")
local socket_event_loops = require("linux.socket_event_loop")
local spa_pod = require("audio_io.spa_pod")

--: local View = memories.View
-- on_event(opcode, arguments)
--: EventCallback = Function({ Number, spa_pod.Reader }, {})
-- socket: connected to the server. watch: as in linux.socket_event_loop. close_descriptor: for descriptors that the server sends.
-- client_properties: what the server shows to other programs, such as "application.name".
-- on_disconnected(reason): not called after close().
--: PipewireConnectionOptions = {
--:   socket = socket_event_loops.Socket,
--:   watch = Function({ libc.Descriptor, Optional(Function({}, {})), Optional(String) }, {}),
--:   memory = memories.Memory,
--:   close_descriptor = Function({ libc.Descriptor }, {}),
--:   client_properties = Map(String, String),
--:   on_disconnected = Function({ String }, {}),
--: }
--: is_data_type(PipewireConnectionOptions)

local M = {}

local FRAME_HEADER_BYTES, RECEIVE_BYTES = 16, 65536
-- A frame's second word has the opcode in its highest byte and the size of the message below.
local OPCODE_FACTOR = 16777216
-- Object IDs that every connection has.
M.CORE_ID = 0
local CLIENT_ID = 1
-- Opcodes. Opcode 0 adds a listener within a process and is never sent.
M.CORE_METHODS = { hello = 1, sync = 2, pong = 3, get_registry = 5, create_object = 6 }
local CLIENT_UPDATE_PROPERTIES = 2
local CORE_EVENTS = { done = 1, ping = 2, error = 3, remove_id = 4 }
-- PW_VERSION_REGISTRY, PW_VERSION_NODE and PW_VERSION_LINK in PipeWire 1.6. PW_VERSION_CORE is 4 there, which is only needed for the event bound_props (core.h). It isn't used here, so 3 is sent for the core, too.
M.INTERFACE_VERSION = 3

local Connection = {}
Connection.__index = Connection

-- encoded_arguments: results of spa_pod's encode functions.
function Connection:call_method(object_id, opcode, encoded_arguments)
	--: is(object_id, Number); is(opcode, Number); is(encoded_arguments, List(String))
	--: returns()
	if self.server_socket.is_sound_server_connection_ended() then return end
	local message = spa_pod.encode_struct(encoded_arguments)
	self.last_sequence_number = self.last_sequence_number + 1
	self.server_socket.queue_block_for_sound_server(self.options.memory.view(spa_pod.encode_uint32(object_id) .. spa_pod.encode_uint32(opcode * OPCODE_FACTOR + #message) .. spa_pod.encode_uint32(self.last_sequence_number) .. spa_pod.encode_uint32(0) .. message))
	self.server_socket.send_queued_blocks_to_sound_server()
end

-- Returns an ID for a new object, for the method that creates it. The server requires IDs without gaps, so an ID must be used once it is allocated. It becomes free when the server removes the object.
-- on_error(error_message): the server refused a method of this object. If it is nil, errors are ignored.
function Connection:allocate_object_id(on_event, on_error)
	--: is(on_event, EventCallback); is(on_error, Optional(Function({ String }, {})))
	--: returns(Number)
	local object_id = table.remove(self.free_object_ids)
	if not object_id then
		object_id = self.next_object_id
		self.next_object_id = object_id + 1
	end
	self.event_callbacks[object_id], self.error_callbacks[object_id] = on_event, on_error
	return object_id
end

-- Calls back once the server has processed everything that was sent before.
function Connection:sync(callback)
	--: is(callback, Function({}, {}))
	--: returns()
	self.last_sync_id = self.last_sync_id + 1
	self.sync_callbacks[self.last_sync_id] = callback
	self:call_method(M.CORE_ID, M.CORE_METHODS.sync, { spa_pod.encode_int(M.CORE_ID), spa_pod.encode_int(self.last_sync_id) })
end

local function handle_core_event(self, opcode, arguments)
	--: is(self, Connection); is(opcode, Number); is(arguments, spa_pod.Reader)
	--: returns()
	if opcode == CORE_EVENTS.done then
		local object_id, sync_id = arguments:read_int(), arguments:read_int()
		local callback = object_id == M.CORE_ID and self.sync_callbacks[sync_id]
		if callback then
			self.sync_callbacks[sync_id] = nil
			callback()
		end
	elseif opcode == CORE_EVENTS.ping then
		local object_id, ping_id = arguments:read_int(), arguments:read_int()
		self:call_method(M.CORE_ID, M.CORE_METHODS.pong, { spa_pod.encode_int(object_id), spa_pod.encode_int(ping_id) })
	elseif opcode == CORE_EVENTS.error then
		local object_id = arguments:read_int()
		arguments:skip_value() -- sequence number
		arguments:skip_value() -- error code
		local error_message = arguments:read_text() or "the server refused"
		-- The server ends the connection after such an error.
		if object_id == M.CORE_ID or object_id == CLIENT_ID then return self.server_socket.disconnect_from_sound_server(error_message) end
		local on_error = self.error_callbacks[object_id]
		if on_error then on_error(error_message) end
	elseif opcode == CORE_EVENTS.remove_id then
		local object_id = arguments:read_int()
		if self.event_callbacks[object_id] then
			self.event_callbacks[object_id], self.error_callbacks[object_id] = nil, nil
			self.free_object_ids[#self.free_object_ids + 1] = object_id
		end
	end
end

local function receive(self)
	--: is(self, Connection)
	--: returns()
	local received, error_message = self.socket:receive(RECEIVE_BYTES, 0)
	if not received then return self.server_socket.disconnect_from_sound_server(error_message == "closed" and "the sound server went away" or error_message or "receiving failed") end
	-- Descriptors are for shared memory, which isn't used here.
	for _, descriptor in ipairs(received.received_descriptors) do self.options.close_descriptor(descriptor) end
	self.received_bytes = self.received_bytes .. received.data
	local position = 1
	while #self.received_bytes - position + 1 >= FRAME_HEADER_BYTES and not self.server_socket.is_sound_server_connection_ended() do
		local object_id, opcode_and_size = spa_pod.decode_uint32(self.received_bytes, position), spa_pod.decode_uint32(self.received_bytes, position + 4)
		local message_bytes, opcode = opcode_and_size % OPCODE_FACTOR, math.floor(opcode_and_size / OPCODE_FACTOR)
		if #self.received_bytes - position + 1 < FRAME_HEADER_BYTES + message_bytes then break end
		local message = self.received_bytes:sub(position + FRAME_HEADER_BYTES, position + FRAME_HEADER_BYTES + message_bytes - 1)
		position = position + FRAME_HEADER_BYTES + message_bytes
		local on_event = self.event_callbacks[object_id]
		-- A second struct with footers can follow the arguments. It is ignored.
		if object_id == M.CORE_ID then handle_core_event(self, opcode, spa_pod.create_reader(message):read_struct()) elseif on_event then on_event(opcode, spa_pod.create_reader(message):read_struct()) end
	end
	self.received_bytes = self.received_bytes:sub(position)
end

function Connection:close()
	--: returns()
	self.server_socket.close_sound_server_socket()
end

function M.connect(options)
	--: is(options, PipewireConnectionOptions)
	--: returns(Connection)
	local sync_callbacks, event_callbacks, error_callbacks, free_object_ids = {}, {}, {}, {}
	--: is(sync_callbacks, Map(Number, Function({}, {}))); is(event_callbacks, Map(Number, EventCallback)); is(error_callbacks, Map(Number, Function({ String }, {}))); is(free_object_ids, List(Number))
	local self = setmetatable({ options = options, socket = options.socket, received_bytes = "", server_socket = sound_server_socket.create_sound_server_socket(options.socket, options.watch, options.on_disconnected), last_sequence_number = 0, last_sync_id = 0, sync_callbacks = sync_callbacks,
		event_callbacks = event_callbacks, error_callbacks = error_callbacks, free_object_ids = free_object_ids, next_object_id = CLIENT_ID + 1 }, Connection)
	self.server_socket.watch_sound_server_input(function() receive(self) end)
	self:call_method(M.CORE_ID, M.CORE_METHODS.hello, { spa_pod.encode_int(M.INTERFACE_VERSION) })
	self:call_method(CLIENT_ID, CLIENT_UPDATE_PROPERTIES, { spa_pod.encode_dictionary(options.client_properties) })
	return self
end

return M
