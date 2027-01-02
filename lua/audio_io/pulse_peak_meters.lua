-- Measures the peak levels of streams and devices, through PulseAudio's protocol. The server sends only the largest sample of each interval (PA_STREAM_PEAK_DETECT), like for pavucontrol.
--
-- Each meter is a record stream. It doesn't keep devices awake (PA_STREAM_DONT_INHIBIT_AUTO_SUSPEND, "node.passive" in PipeWire), and has the property PEAK_METER_PROPERTY, so that it can be told from recordings that a user started.
local libc = require("c.libc")
local memories = require("bind.memory")
local pulse_protocol = require("audio_io.pulse_protocol")
local results = require("results")
local socket_event_loops = require("linux.socket_event_loop")
local sound_graph = require("audio_io.sound_graph")

-- endpoint_key: for the reported PeakLevel.
-- serial: PipeWire's "object.serial" of the node, which its PulseAudio server uses as the index. node_name: its "node.name".
-- source_type: "program" for what a program plays, "device" for a microphone, "monitor" for what a device plays.
--: MeterTarget = {
--:   endpoint_key = String,
--:   serial = Number,
--:   node_name = String,
--:   source_type = OneOf("program", "device", "monitor"),
--: }
-- As in audio_io.pulse_sound_output.
--: Options = {
--:   connect = Function({}, { Optional(socket_event_loops.Socket), Optional(String) }),
--:   read_cookie = Function({}, { Optional(String) }),
--:   watch = Function({ libc.Descriptor, Optional(Function({}, {})), Optional(String) }, {}),
--:   memory = memories.Memory,
--:   app_name = String,
--:   app_id = String,
--: }
--: is_data_type(Options)
-- channels: by endpoint key, for the record streams that the server has created.
--: MeterSubscription = {
--:   listener = results.EventListener(List(sound_graph.PeakLevel)),
--:   targets = List(MeterTarget),
--:   channels = Map(String, Number),
--:   is_ended = Boolean,
--: }
--: MeterStream = {
--:   endpoint_key = String,
--:   subscription = MeterSubscription,
--: }

local M = {}

M.PEAK_METER_PROPERTY = "pdog.level_meter"
local LEVELS_PER_SECOND = 25
local BYTES_PER_SAMPLE = 4

-- Decodes a little-endian 32-bit float. Infinity, NaN and subnormal numbers become 0.
local function decode_float32(bytes, position)
	--: is(bytes, String); is(position, Number)
	--: returns(Number)
	local a, b, c, d = bytes:byte(position, position + 3)
	if not (a and b and c and d) then return 0 end
	local exponent, fraction = (d % 128) * 2 + math.floor(c / 128), (c % 128) * 65536 + b * 256 + a
	if exponent == 0 or exponent == 255 then return 0 end
	return (1 + fraction / 8388608) * 2 ^ (exponent - 127)
end

-- The arguments of PA_COMMAND_CREATE_RECORD_STREAM in the version that audio_io.pulse_protocol uses (command_create_record_stream in protocol-native.c).
local function encode_record_stream_arguments(target)
	--: is(target, MeterTarget)
	--: returns(String)
	local encode_boolean, encode_number, any = pulse_protocol.encode_boolean, pulse_protocol.encode_number, pulse_protocol.INVALID_INDEX
	return pulse_protocol.encode_sample_spec(LEVELS_PER_SECOND, 1) .. pulse_protocol.encode_channel_map({ 0 })
		.. encode_number(target.source_type == "device" and target.serial or any) .. pulse_protocol.encode_text(target.source_type == "monitor" and target.node_name .. ".monitor" or nil) -- source index, source name
		.. encode_number(any) .. encode_boolean(false) .. encode_number(BYTES_PER_SAMPLE) -- maximum buffer length, corked, fragment size
		.. encode_boolean(false) .. encode_boolean(false) .. encode_boolean(false) .. encode_boolean(false) .. encode_boolean(false) .. encode_boolean(true) .. encode_boolean(false) -- the 6th: don't move
		.. encode_boolean(true) .. encode_boolean(true) -- peak detection, adjust latency
		.. pulse_protocol.encode_property_list({ { key = "media.name", text = "Level meter" }, { key = M.PEAK_METER_PROPERTY, text = "true" } })
		.. encode_number(target.source_type == "program" and target.serial or any) -- direct on input
		.. encode_boolean(false) .. encode_boolean(true) .. encode_boolean(false) -- the 2nd: don't inhibit auto suspend
		.. "B\0" .. pulse_protocol.encode_full_volume(1) .. encode_boolean(false) .. encode_boolean(false) .. encode_boolean(false) .. encode_boolean(false) .. encode_boolean(false)
end

-- Returns subscribe_to_peak_levels(targets, listener). Each event is a list with one level. on_interrupted means that the server is gone or refused all targets. Then nothing follows until the next subscription.
function M.create_peak_meters(options)
	--: is(options, Options)
	--: returns(Function({ List(MeterTarget), results.EventListener(List(sound_graph.PeakLevel)) }, { results.Operation }))
	local connection = nil --: is(connection, Optional(pulse_protocol.Connection))
	-- connection_generation: increases with each connection, so that callbacks of an earlier one are recognized.
	local is_authenticated, connection_generation = false, 0
	local subscriptions = {} --: is(subscriptions, Set(MeterSubscription))
	local stream_by_channel = {} --: is(stream_by_channel, Map(Number, MeterStream))

	local function ignore_reply() end --: is(ignore_reply, pulse_protocol.ReplyCallback)
	local function delete_record_stream(open_connection, channel)
		--: is(open_connection, pulse_protocol.Connection); is(channel, Number)
		--: returns()
		open_connection:send_command(pulse_protocol.COMMANDS.delete_record_stream, pulse_protocol.encode_number(channel), ignore_reply)
	end

	local function create_record_streams(open_connection, subscription)
		--: is(open_connection, pulse_protocol.Connection); is(subscription, MeterSubscription)
		--: returns()
		local remaining_reply_count = #subscription.targets
		for _, target in ipairs(subscription.targets) do
			open_connection:send_command(pulse_protocol.COMMANDS.create_record_stream, encode_record_stream_arguments(target), function(reply)
				remaining_reply_count = remaining_reply_count - 1
				if reply then
					local channel = reply:read_number()
					if subscription.is_ended then delete_record_stream(open_connection, channel) else
						local meter_stream = { endpoint_key = target.endpoint_key, subscription = subscription } --: is(meter_stream, MeterStream)
						subscription.channels[target.endpoint_key] = channel
						stream_by_channel[channel] = meter_stream
					end
				end
				if remaining_reply_count == 0 and not next(subscription.channels) and not subscription.is_ended then subscription.listener.on_interrupted("the sound server has no level for these") end
			end)
		end
	end

	local function on_disconnected(reason)
		--: is(reason, String)
		--: returns()
		connection, is_authenticated, stream_by_channel, connection_generation = nil, false, {}, connection_generation + 1
		local interrupted_subscriptions = subscriptions
		subscriptions = {}
		for subscription in pairs(interrupted_subscriptions) do
			subscription.is_ended = true
			subscription.listener.on_interrupted(reason)
		end
	end

	local function connect()
		local socket, error_message = options.connect()
		if not socket then return on_disconnected(error_message or "no sound server") end
		connection_generation = connection_generation + 1
		local own_generation = connection_generation
		local new_connection = pulse_protocol.connect({ socket = socket, watch = options.watch, memory = options.memory, cookie = options.read_cookie(), app_name = options.app_name, app_id = options.app_id, on_server_message = function() end, on_authenticated = function()
			local open_connection = connection
			if not open_connection or own_generation ~= connection_generation then return end
			is_authenticated = true
			for subscription in pairs(subscriptions) do
				subscription.listener.on_started({ can_have_missed_events = false })
				create_record_streams(open_connection, subscription)
			end
		end, on_client_name_set = nil, on_disconnected = function(reason) if own_generation == connection_generation then on_disconnected(reason) end end, on_captured_bytes = function(channel, bytes)
			local meter_stream = stream_by_channel[channel]
			if not meter_stream or #bytes < BYTES_PER_SAMPLE then return end
			local peak = 0
			for position = 1, #bytes - BYTES_PER_SAMPLE + 1, BYTES_PER_SAMPLE do peak = math.max(peak, decode_float32(bytes, position)) end
			meter_stream.subscription.listener.on_event({ { endpoint_key = meter_stream.endpoint_key, peak = math.min(peak, 1) } })
		end })
		if not new_connection.server_socket.is_sound_server_connection_ended() then connection = new_connection end
	end

	return function(targets, listener)
		--: is(targets, List(MeterTarget)); is(listener, results.EventListener(List(sound_graph.PeakLevel)))
		--: returns(results.Operation)
		local subscription = { listener = listener, targets = targets, channels = {}, is_ended = false } --: is(subscription, MeterSubscription)
		subscriptions[subscription] = true
		local open_connection = connection
		if open_connection and is_authenticated then
			listener.on_started({ can_have_missed_events = false })
			create_record_streams(open_connection, subscription)
		elseif not open_connection then connect() end
		return { cancel = function()
			if subscription.is_ended then return end
			subscription.is_ended, subscriptions[subscription] = true, nil
			local current_connection = connection
			if not current_connection then return end
			for _, channel in pairs(subscription.channels) do
				stream_by_channel[channel] = nil
				delete_record_stream(current_connection, channel)
			end
			if not next(subscriptions) then
				current_connection:close()
				connection, is_authenticated, stream_by_channel, connection_generation = nil, false, {}, connection_generation + 1
			end
		end, subscribe_to_progress = nil }
	end
end

return M
