-- A client connection in PulseAudio's native protocol, which PipeWire's server supports, too.
--
-- The protocol is only specified by PulseAudio's source, here version 17: the frames in src/pulsecore/pstream.c, the encoding of values in tagstruct.c, the commands in native-common.h, and their arguments in protocol-native.c.
local sound_server_socket = require("audio_io.sound_server_socket")
local memories = require("bind.memory")
local socket_event_loops = require("linux.socket_event_loop")
local libc = require("c.libc")

local char, floor = string.char, math.floor

--: local View = memories.View

--: PropertyListEntry = { key = String, text = String }

local M = {}

-- pa_command_t, without the prefix PA_COMMAND_
M.COMMANDS = { error = 0, reply = 2, create_playback_stream = 3, delete_playback_stream = 4, create_record_stream = 5, delete_record_stream = 6, auth = 8, set_client_name = 9, drain_playback_stream = 12, get_playback_latency = 14,
	get_server_info = 20, kill_source_output = 50, request = 61, playback_stream_killed = 64, playback_stream_moved = 78, started = 86 }

-- PulseAudio 1.0 introduced this version, which has everything that is needed here. PipeWire only reports killed streams to clients of this version or later.
local PROTOCOL_VERSION = 23
local CONTROL_CHANNEL = 0xffffffff
-- PA_INVALID_INDEX. As an argument, it leaves the choice to the server.
M.INVALID_INDEX = 0xffffffff
local FRAME_HEADER_BYTES, MAX_MESSAGE_BYTES, COOKIE_BYTES = 20, 65536, 256
-- How many bytes of samples one call of send_samples() can send.
M.MAX_SAMPLE_BLOCK_BYTES = 65536
local RECEIVE_BYTES = 4096
-- PA_SAMPLE_FLOAT32LE
local FLOAT32_LITTLE_ENDIAN = 5
-- PA_VOLUME_NORM
local FULL_VOLUME = 0x10000

-- pa_error_code in src/pulse/def.h
local ERROR_MESSAGES = { "access denied", "unknown command", "invalid argument", "it exists already", "there is no such thing",
	"connection refused", "protocol error", "it took too long", "no key", "internal error", "connection ended", "it was ended",
	"invalid server", "a module failed", "bad state", "no data", "incompatible version", "too large", "not supported" }

-- Encoding --------------------------------------------------------------------

local function encode_uint32(value)
	--: is(value, Number)
	--: returns(String)
	return char(floor(value / 16777216) % 256, floor(value / 65536) % 256, floor(value / 256) % 256, value % 256)
end
function M.encode_number(value)
	--: is(value, Number)
	--: returns(String)
	return "L" .. encode_uint32(value)
end
function M.encode_boolean(value)
	--: is(value, Boolean)
	--: returns(String)
	return value and "1" or "0"
end
function M.encode_text(text)
	--: is(text, Optional(String))
	--: returns(String)
	return text and "t" .. text .. "\0" or "N"
end
-- For 32-bit float samples.
function M.encode_sample_spec(samples_per_second, channels)
	--: is(samples_per_second, Number); is(channels, Number)
	--: returns(String)
	return "a" .. char(FLOAT32_LITTLE_ENDIAN, channels) .. encode_uint32(samples_per_second)
end
-- channel_positions: pa_channel_position in src/pulse/channelmap.h.
function M.encode_channel_map(channel_positions)
	--: is(channel_positions, List(Number))
	--: returns(String)
	local parts = { "m", char(#channel_positions) }
	for _, channel_position in ipairs(channel_positions) do parts[#parts + 1] = char(channel_position) end
	return table.concat(parts)
end
-- 100% for each channel.
function M.encode_full_volume(channels)
	--: is(channels, Number)
	--: returns(String)
	return "v" .. char(channels) .. encode_uint32(FULL_VOLUME):rep(channels)
end
function M.encode_property_list(properties)
	--: is(properties, List(PropertyListEntry))
	--: returns(String)
	local parts = {}
	for index, property in ipairs(properties) do
		local value = property.text .. "\0"
		parts[index] = M.encode_text(property.key) .. M.encode_number(#value) .. "x" .. encode_uint32(#value) .. value
	end
	return "P" .. table.concat(parts) .. "N"
end
-- For get_playback_latency, which only returns this time unchanged.
M.ENCODED_ZERO_TIME = "T" .. encode_uint32(0) .. encode_uint32(0)

-- The arguments of create_playback_stream, for 32-bit float samples to the default sink. The buffer attributes are in bytes; INVALID_INDEX leaves one to the server. The server includes the sink's latency in target_buffer_bytes
-- (adjust_latency). Streams of one connection with the same synchronization_id start together. media_name: what mixers show.
--: PlaybackStreamRequest = { requested_samples_per_second = Number, channel_positions = List(Number), target_buffer_bytes = Number, prebuffer_bytes = Number, minimum_request_bytes = Number, synchronization_id = Number, media_name = String }
function M.encode_playback_stream_request(request)
	--: is(request, PlaybackStreamRequest)
	--: returns(String)
	local channels, encoded_false = #request.channel_positions, M.encode_boolean(false)
	return table.concat({
		M.encode_sample_spec(request.requested_samples_per_second, channels), M.encode_channel_map(request.channel_positions),
		M.encode_number(M.INVALID_INDEX), M.encode_text(nil), -- sink index and name: the default sink
		M.encode_number(M.INVALID_INDEX), encoded_false, -- maxlength: the server's maximum; corked
		M.encode_number(request.target_buffer_bytes), -- tlength
		M.encode_number(request.prebuffer_bytes), M.encode_number(request.minimum_request_bytes), -- prebuf, minreq
		M.encode_number(request.synchronization_id), M.encode_full_volume(channels),
		encoded_false:rep(7), encoded_false, M.encode_boolean(true), -- the last one is adjust_latency
		M.encode_property_list({ { key = "media.name", text = request.media_name } }),
		encoded_false:rep(7), "B\0",
	})
end

-- Decoding --------------------------------------------------------------------

-- Reads the arguments of a message in their order. Every method raises an error if the next value has another type.
local Reader = {}
Reader.__index = Reader

-- Returns the position of the value's first byte after the type tag.
function Reader:take_value(type_tag, byte_count)
	--: is(type_tag, String); is(byte_count, Number)
	--: returns(Number)
	local message, position = self.message, self.position
	if message:sub(position, position) ~= type_tag or #message < position + byte_count then error("a message isn't as the protocol says") end
	self.position = position + 1 + byte_count
	return position + 1
end

local function decode_uint32(bytes, position)
	--: is(bytes, String); is(position, Number)
	--: returns(Number)
	local a, b, c, d = bytes:byte(position, position + 3)
	if not (a and b and c and d) then error("a message is incomplete") end
	return a * 16777216 + b * 65536 + c * 256 + d
end

function Reader:read_number()
	--: returns(Number)
	return decode_uint32(self.message, self:take_value("L", 4))
end
function Reader:read_boolean()
	--: returns(Boolean)
	if self.message:sub(self.position, self.position) == "1" then
		self:take_value("1", 0)
		return true
	end
	self:take_value("0", 0)
	return false
end
-- The two 64-bit numbers are exact up to 2^53.
function Reader:read_microseconds()
	--: returns(Number)
	local position = self:take_value("U", 8)
	return decode_uint32(self.message, position) * 4294967296 + decode_uint32(self.message, position + 4)
end
function Reader:read_int64()
	--: returns(Number)
	local position = self:take_value("r", 8)
	local high_word = decode_uint32(self.message, position)
	if high_word >= 2147483648 then high_word = high_word - 4294967296 end
	return high_word * 4294967296 + decode_uint32(self.message, position + 4)
end
function Reader:read_text()
	--: returns(Optional(String))
	local message, position = self.message, self.position
	if message:sub(position, position) == "N" then
		self:take_value("N", 0)
		return nil
	end
	local end_position = message:find("\0", position, true)
	if not end_position then error("a message is incomplete") end
	position = self:take_value("t", end_position - position)
	return message:sub(position, end_position - 1)
end
function Reader:skip_time()
	--: returns()
	self:take_value("T", 8)
end
function Reader:skip_sample_spec()
	--: returns()
	self:take_value("a", 6)
end
function Reader:skip_channel_map()
	--: returns()
	local channel_count = self.message:byte(self:take_value("m", 1))
	self.position = self.position + (channel_count or 0)
end

local function create_reader(message)
	--: is(message, String)
	--: returns(Reader)
	return setmetatable({ message = message, position = 1 }, Reader)
end

-- Connection ------------------------------------------------------------------

-- Gets the reply's arguments, or nil and an error message if the server refused the command.
--: ReplyCallback = Function({ Optional(Reader), Optional(String) }, {})
-- socket: connected to the server. watch: as in linux.socket_event_loop.
-- cookie: COOKIE_BYTES bytes with which the server authenticates its user's programs, nil if there is none.
-- app_name, app_id: what the server shows to the user and to other programs.
-- on_server_message(command, arguments): for messages that aren't replies.
-- on_authenticated(): commands can be sent from now on.
-- on_client_name_set(): PipeWire's server only finds the streams of other programs from now on.
-- on_captured_bytes(channel, bytes): samples of a record stream. If it is nil, such a message ends the connection.
-- on_disconnected(reason): can be called before connect() returns. Not called after close().
--: PulseConnectionOptions = { socket = socket_event_loops.Socket, watch = Function({ libc.Descriptor, Optional(Function({}, {})), Optional(String) }, {}), memory = memories.Memory, cookie = Optional(String), app_name = String, app_id = String, on_server_message = Function({ Number, Reader }, {}), on_authenticated = Function({}, {}), on_client_name_set = Optional(Function({}, {})), on_captured_bytes = Optional(Function({ Number, String }, {})), on_disconnected = Function({ String }, {}) }
--: is_data_type(PulseConnectionOptions)

-- is_authenticated: whether commands can be sent.
local Connection = {}
Connection.__index = Connection

local function enqueue(self, block)
	--: is(self, Connection); is(block, View)
	--: returns()
	self.server_socket.queue_block_for_sound_server(block)
end

local function encode_frame_header(byte_count, channel)
	--: is(byte_count, Number); is(channel, Number)
	--: returns(String)
	return encode_uint32(byte_count) .. encode_uint32(channel) .. ("\0"):rep(12)
end

-- encoded_arguments: concatenated results of the encode functions. callback isn't called if the connection ends first.
function Connection:send_command(command, encoded_arguments, callback)
	--: is(command, Number); is(encoded_arguments, String); is(callback, ReplyCallback)
	--: returns()
	if self.server_socket.is_sound_server_connection_ended() then return end
	self.last_request_id = self.last_request_id + 1
	self.reply_callbacks[self.last_request_id] = callback
	local message = M.encode_number(command) .. M.encode_number(self.last_request_id) .. encoded_arguments
	enqueue(self, self.options.memory.view(encode_frame_header(#message, CONTROL_CHANNEL) .. message))
	self.server_socket.send_queued_blocks_to_sound_server()
end

-- Appends to a playback stream. samples: at most M.MAX_SAMPLE_BLOCK_BYTES. They must not be changed afterwards.
function Connection:send_samples(channel, samples)
	--: is(channel, Number); is(samples, View)
	--: returns()
	if self.server_socket.is_sound_server_connection_ended() then return end
	enqueue(self, self.options.memory.view(encode_frame_header(samples:size(), channel)))
	enqueue(self, samples)
	self.server_socket.send_queued_blocks_to_sound_server()
end

local function handle_message(self, message)
	--: is(self, Connection); is(message, String)
	--: returns()
	local reader = create_reader(message)
	local command, request_id = reader:read_number(), reader:read_number()
	if command ~= M.COMMANDS.reply and command ~= M.COMMANDS.error then
		if self.is_authenticated then self.options.on_server_message(command, reader) end
		return
	end
	local callback = self.reply_callbacks[request_id]
	if not callback then error("an answer to nothing") end
	self.reply_callbacks[request_id] = nil
	if command == M.COMMANDS.reply then return callback(reader) end
	local error_code = reader:read_number()
	callback(nil, ERROR_MESSAGES[error_code] or "error " .. error_code)
end

-- Reads part of what has arrived. If there is more, on_ready is called again.
local function receive(self)
	--: is(self, Connection)
	--: returns()
	local received, error_message = self.socket:receive(RECEIVE_BYTES, 0)
	if not received then return self.server_socket.disconnect_from_sound_server(error_message == "closed" and "the sound server went away" or error_message or "receiving failed") end
	self.received_bytes = self.received_bytes .. received.data
	while #self.received_bytes >= FRAME_HEADER_BYTES and not self.server_socket.is_sound_server_connection_ended() do
		local message_bytes, channel = decode_uint32(self.received_bytes, 1), decode_uint32(self.received_bytes, 5)
		local on_captured_bytes = self.options.on_captured_bytes
		if channel ~= CONTROL_CHANNEL and not on_captured_bytes or message_bytes > MAX_MESSAGE_BYTES then error("a message isn't as the protocol says") end
		if #self.received_bytes < FRAME_HEADER_BYTES + message_bytes then break end
		local message = self.received_bytes:sub(FRAME_HEADER_BYTES + 1, FRAME_HEADER_BYTES + message_bytes)
		self.received_bytes = self.received_bytes:sub(FRAME_HEADER_BYTES + message_bytes + 1)
		if channel ~= CONTROL_CHANNEL and on_captured_bytes then on_captured_bytes(channel, message) else handle_message(self, message) end
	end
end

function Connection:close()
	--: returns()
	self.server_socket.close_sound_server_socket()
end

function M.connect(options)
	--: is(options, PulseConnectionOptions)
	--: returns(Connection)
	local reply_callbacks = {}
	--: is(reply_callbacks, Map(Number, ReplyCallback))
	local self = setmetatable({ options = options, socket = options.socket, received_bytes = "", server_socket = sound_server_socket.create_sound_server_socket(options.socket, options.watch, options.on_disconnected), last_request_id = 0, reply_callbacks = reply_callbacks,
		is_authenticated = false }, Connection)
	self.server_socket.watch_sound_server_input(function() receive(self) end)
	-- PipeWire's server, and usually PulseAudio's, accept the user who is at the other end of the socket, whatever the cookie is (command_auth).
	local cookie = options.cookie
	if not cookie or #cookie ~= COOKIE_BYTES then cookie = ("\0"):rep(COOKIE_BYTES) end
	self:send_command(M.COMMANDS.auth, M.encode_number(PROTOCOL_VERSION) .. "x" .. encode_uint32(COOKIE_BYTES) .. cookie, function(reply, error_message)
		if not reply then return self.server_socket.disconnect_from_sound_server("the sound server doesn't let this program in: " .. (error_message or "")) end
		-- The upper bits are flags for shared memory.
		local server_version = reply:read_number() % 65536
		if server_version < PROTOCOL_VERSION then return self.server_socket.disconnect_from_sound_server("the sound server is too old: its protocol is " .. server_version .. ", " .. PROTOCOL_VERSION .. " is needed") end
		self:send_command(M.COMMANDS.set_client_name, M.encode_property_list({ { key = "application.name", text = options.app_name }, { key = "application.id", text = options.app_id } }),
			function() if options.on_client_name_set then options.on_client_name_set() end end)
		self.is_authenticated = true
		options.on_authenticated()
	end)
	return self
end

return M
