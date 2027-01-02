-- The SoundOutput of a sound server that speaks PulseAudio's protocol, as PipeWire's does, too.
--
-- Each sound is a playback stream, so the server mixes them and converts their sample rates. The volume is applied to the samples and not to the stream, because PulseAudio saves a stream's volume for the next stream of the same program
-- (module-stream-restore.c), and that volume belongs to the user.
local libc = require("c.libc")
local memories = require("bind.memory")
local pulse_protocol = require("audio_io.pulse_protocol")
local socket_event_loops = require("linux.socket_event_loop")
local sound_output = require("audio_io.sound_output")

local floor, min, max = math.floor, math.min, math.max

--: local Floats = memories.Floats
--: local Sound = sound_output.Sound
--: local PlaybackOptions = sound_output.PlaybackOptions
-- connect(): returns a socket to the server, or nil and an error message.
-- read_cookie(): returns what the server authenticates this user's programs with, or nil. See audio_io.pulse_protocol.
-- schedule(callback, time_ms): as results.EventLoop's.
-- app_name, app_id: shown to the user by the server's mixers.
--: Options = { connect = Function({}, { Optional(socket_event_loops.Socket), Optional(String) }), read_cookie = Function({}, { Optional(String) }), watch = Function({ libc.Descriptor, Optional(Function({}, {})), Optional(String) }, {}), schedule = Function({ Function({}, {}), Optional(Number) }, {}), now_ms = Function({}, { Number }), memory = memories.Memory, log = Function({ String }, {}), app_name = String, app_id = String }
--: is_data_type(Options)

-- How much the server buffers. It gets all of a short sound at once, so that delays of this program can't cause gaps.
local LONG_SOUND_BUFFER_MS, SHORT_SOUND_BUFFER_MS = 200, 50
-- The limits of a short sound.
local MAX_SHORT_SOUND_SECONDS, MAX_SHORT_SOUND_BYTES = 1, 1048576
-- MAX_START_DELAY_MS: how long a sound waits for the server before its time continues without it. SERVER_TIMEOUT_MS: when a server that doesn't reply counts as gone.
local MAX_START_DELAY_MS, RETRY_MS, SERVER_TIMEOUT_MS = 1000, 1000, 5000
-- FAST_UPDATE_INTERVAL_MS: while a sound's samples aren't ready or its latency is measured.
local UPDATE_INTERVAL_MS, FAST_UPDATE_INTERVAL_MS = 100, 10
-- The length of the silence that measures the latency.
local LATENCY_TEST_SECONDS = 0.2
-- How long the start of a short sound is observed to measure its latency. The server is asked every FAST_UPDATE_INTERVAL_MS, because some of its replies are wrong.
local LATENCY_MEASUREMENT_MS = 150
-- The server counts samples as played that haven't been heard yet: PipeWire takes up to 43 ms at once (pulse-server.c, do_process_done). So the lowest positions that it reports are right. The local clock is corrected by a large fraction of the
-- difference to a lower position and by a small one to a higher position. If the difference exceeds MAX_CLOCK_DIFFERENCE_MS, it is set to the reported position. Replies that took longer than MAX_REPLY_TIME_MS are too inexact.
local MAX_CLOCK_DIFFERENCE_MS, MAX_REPLY_TIME_MS, BACKWARD_CORRECTION, FORWARD_CORRECTION = 100, 20, 0.5, 0.02

-- By channel count. The numbers are pa_channel_position (src/pulse/channelmap.h).
local CHANNEL_POSITIONS = { { 0 }, { 1, 2 }, [6] = { 1, 2, 3, 7, 5, 6 }, [8] = { 1, 2, 3, 7, 5, 6, 10, 11 } }
--: is(CHANNEL_POSITIONS, Map(Number, List(Number)))

local COMMANDS = pulse_protocol.COMMANDS

local M = {}

function M.sound_from_samples(samples, samples_per_second, channels)
	--: is(samples, Floats)
	--: is(samples_per_second, Number); is(channels, Number)
	--: returns(Sound)
	return { samples_per_second = samples_per_second, channels = channels, sample_count = floor(samples:size() / channels), read_samples = function(first_sample, sample_count)
		return samples:subarray(first_sample * channels, sample_count * channels)
	end }
end

local sound_from_samples = M.sound_from_samples

local Playback = {}
Playback.__index = Playback

local PulseSoundOutput = {}
PulseSoundOutput.__index = PulseSoundOutput

-- Both servers create a sink with this name when there is no output device (module-always-sink.c, DEFAULT_SINK_NAME; module-fallback-sink.c). PulseAudio's delays each sound by two seconds, so its positions aren't used.
local NULL_SINK_NAME = "auto_null"

-- The position by the local clock.
local function calculate_position(self)
	--: is(self, Playback)
	--: returns(Number)
	local current_position, clock_start_ms = self.clock_position, self.clock_start_ms
	if clock_start_ms then current_position = current_position + (self.output.options.now_ms() - clock_start_ms) * self.sound.samples_per_second / 1000 end
	return min(current_position, self.sound.sample_count or current_position)
end

local function request_position(self)
	--: is(self, Playback)
	--: returns()
	local output, channel = self.output, self.channel
	local connection = output.connection
	if not connection or not channel or self.position_request_ms or self.is_on_null_sink then return end
	local rate, get_now_ms = self.sound.samples_per_second, output.options.now_ms
	local requested_ms = get_now_ms()
	self.position_request_ms = requested_ms
	connection:send_command(COMMANDS.get_playback_latency, pulse_protocol.encode_number(channel) .. pulse_protocol.ENCODED_ZERO_TIME, function(reply)
		--: is(reply, Optional(pulse_protocol.Reader))
		if self.channel ~= channel or output.connection ~= connection then return end
		self.position_request_ms = nil
		if not reply or self.is_on_null_sink then return end
		local reply_ms = get_now_ms()
		if self.clock_start_ms and reply_ms - requested_ms > MAX_REPLY_TIME_MS then return end
		self.position_measured_ms = reply_ms
		local delay = reply:read_microseconds()
		reply:read_microseconds()
		local is_playing = reply:read_boolean()
		reply:skip_time()
		reply:skip_time()
		reply:read_int64()
		local played_bytes = reply:read_int64()
		local server_position = self.stream_start_position + played_bytes / self.bytes_per_frame - delay * rate / 1e6
		server_position = min(server_position + (is_playing and (reply_ms - requested_ms) / 2 * rate / 1000 or 0), self.sent_position)
		local latency_start_ms = self.latency_start_ms
		if latency_start_ms and is_playing and server_position > self.stream_start_position and server_position < self.sent_position then
			-- The lowest positions are right, see MAX_CLOCK_DIFFERENCE_MS.
			self.measured_latency_ms = max(self.measured_latency_ms, reply_ms - (server_position - self.stream_start_position) * 1000 / rate - latency_start_ms)
			output.latency_ms = self.measured_latency_ms
		end
		local local_position = calculate_position(self)
		if not is_playing then
			self.clock_position, self.clock_start_ms = server_position, nil
		elseif not self.clock_start_ms or math.abs(server_position - local_position) > MAX_CLOCK_DIFFERENCE_MS * rate / 1000 then
			self.clock_position, self.clock_start_ms, self.max_reported_position = server_position, reply_ms, server_position
		else
			self.clock_position, self.clock_start_ms = local_position + (server_position - local_position) * (server_position < local_position and BACKWARD_CORRECTION or FORWARD_CORRECTION), reply_ms
		end
	end)
end

function Playback:get_position_samples()
	local measured_ms = self.position_measured_ms
	if self.channel and (not measured_ms or self.output.options.now_ms() - measured_ms > UPDATE_INTERVAL_MS) then request_position(self) end
	self.max_reported_position = max(self.max_reported_position, calculate_position(self))
	return max(self.max_reported_position, self.stream_start_position)
end

-- Runs the update at that time or earlier.
local function schedule_update(output, time_ms)
	--: is(output, PulseSoundOutput)
	--: returns()
	local scheduled_ms = output.next_update_ms
	if scheduled_ms and scheduled_ms <= time_ms then return end
	output.next_update_ms = time_ms
	output.options.schedule(output.update, time_ms)
end

local function end_playback(self)
	--: is(self, Playback)
	--: returns()
	if self.has_ended then return end
	local output, channel = self.output, self.channel
	self.has_ended = true
	self.clock_position, self.clock_start_ms = max(calculate_position(self), self.stream_start_position), nil
	output.playbacks[self] = nil
	local connection = output.connection
	if connection and channel then
		output.playback_by_channel[channel] = nil
		connection:send_command(COMMANDS.delete_playback_stream, pulse_protocol.encode_number(channel), function() end)
	end
	self.channel = nil
end

-- Clips the samples to -1 and 1 and replaces NaN with silence. Returns nil if the samples aren't ready.
local function read_scaled_samples(self, first_sample, sample_count)
	--: is(self, Playback)
	--: is(first_sample, Number); is(sample_count, Number)
	--: returns(Optional(memories.View))
	local samples = self.sound.read_samples(first_sample, sample_count)
	if not samples then return nil end
	local value_count, volume = sample_count * self.sound.channels, self.volume * self.output.master_volume
	local scaled_samples = self.output.options.memory.Floats(value_count)
	for index = 0, value_count - 1 do
		local value = samples:get(index)
		if value > 1 then value = 1 elseif value < -1 then value = -1 elseif value ~= value then value = 0 end
		scaled_samples:set(index, value * volume)
	end
	return scaled_samples:bytes():view(0, value_count * 4)
end

-- Sends as much as the server has requested.
local function send_samples(self)
	--: is(self, Playback)
	--: returns()
	local output, channel = self.output, self.channel
	local connection, sample_count = output.connection, self.sound.sample_count
	self.needs_samples = false
	if not connection or not channel or self.is_draining or self.is_on_null_sink then return end
	while not (sample_count and self.sent_position >= sample_count) do
		local block_samples = min(self.requested_samples, floor(pulse_protocol.MAX_SAMPLE_BLOCK_BYTES / self.bytes_per_frame), sample_count and sample_count - self.sent_position or self.requested_samples)
		if block_samples <= 0 then return end
		local succeeded, samples = pcall(function() return read_scaled_samples(self, self.sent_position, block_samples) end)
		if not succeeded then
			self.error_message = samples
			output.options.log("a sound can't be read: " .. samples)
			return end_playback(self)
		end
		if not samples then
			self.needs_samples = true
			schedule_update(output, output.options.now_ms() + FAST_UPDATE_INTERVAL_MS)
			return
		end
		connection:send_samples(channel, samples)
		if self.channel ~= channel then return end
		self.sent_position, self.requested_samples = self.sent_position + block_samples, self.requested_samples - block_samples
	end
	self.is_draining = true
	-- The reply comes when everything was heard.
	connection:send_command(COMMANDS.drain_playback_stream, pulse_protocol.encode_number(channel), function()
		if self.channel ~= channel or output.connection ~= connection then return end
		self.clock_position, self.clock_start_ms = self.sent_position, nil
		end_playback(self)
	end)
end

-- On the null sink, time continues as without a server.
local function on_sink_changed(self, sink_name)
	--: is(self, Playback)
	--: is(sink_name, Optional(String))
	--: returns()
	self.is_on_null_sink = sink_name == NULL_SINK_NAME
	if not self.is_on_null_sink then return end
	self.clock_start_ms = self.clock_start_ms or self.output.options.now_ms()
	self.error_message = "there's no audio output device"
end

-- Plays silence to measure the latency.
local function start_latency_test(output)
	--: is(output, PulseSoundOutput)
	--: returns()
	local silence = output.options.memory.Floats(floor(48000 * LATENCY_TEST_SECONDS))
	output:play(sound_from_samples(silence, 48000, 1))
end

local function create_stream(self)
	--: is(self, Playback)
	--: returns()
	local output, sound, bytes_per_frame = self.output, self.sound, self.bytes_per_frame
	local connection = output.connection
	if not connection or not connection.is_authenticated or self.is_refused or self.requested_connection == connection then return end
	self.requested_connection = connection
	output.last_sync_id = output.last_sync_id + 1
	connection:send_command(COMMANDS.create_playback_stream, pulse_protocol.encode_playback_stream_request({
		requested_samples_per_second = sound.samples_per_second, channel_positions = CHANNEL_POSITIONS[sound.channels] or {},
		target_buffer_bytes = floor((self.is_short and SHORT_SOUND_BUFFER_MS or LONG_SOUND_BUFFER_MS) * sound.samples_per_second / 1000) * bytes_per_frame,
		-- How much starts the playback. By default, the target length without one request.
		prebuffer_bytes = self.is_short and bytes_per_frame or pulse_protocol.INVALID_INDEX, minimum_request_bytes = pulse_protocol.INVALID_INDEX,
		synchronization_id = output.last_sync_id, media_name = output.options.app_name,
	}), function(reply, error_message)
		--: is(reply, Optional(pulse_protocol.Reader))
		if output.connection ~= connection then return end
		if not reply then
			self.is_refused, self.clock_start_ms = true, self.clock_start_ms or output.options.now_ms()
			self.error_message = "the sound server refuses it: " .. (error_message or "")
			return
		end
		self.error_message, output.is_failing_to_start = nil, false
		local channel = reply:read_number()
		reply:read_number()
		if self.has_ended then return connection:send_command(COMMANDS.delete_playback_stream, pulse_protocol.encode_number(channel), function() end) end
		local start_position = max(self.stream_start_position, floor(calculate_position(self)))
		self.channel, self.stream_start_position, self.sent_position, self.position_request_ms, self.position_measured_ms = channel, start_position, start_position, nil, nil
		local requested_bytes = reply:read_number()
		self.requested_samples = self.is_short and pulse_protocol.INVALID_INDEX or min(floor(requested_bytes / bytes_per_frame), sound.samples_per_second)
		self.is_draining = false
		output.playback_by_channel[channel] = self
		for _ = 1, 4 do reply:read_number() end -- the buffer attributes that it chose
		reply:skip_sample_spec()
		reply:skip_channel_map()
		reply:read_number()
		on_sink_changed(self, reply:read_text())
		send_samples(self)
	end)
end

local function on_stream_moved(self, sink_name)
	--: is(self, Playback)
	--: is(sink_name, Optional(String))
	--: returns()
	local output, channel, was_on_null_sink = self.output, self.channel, self.is_on_null_sink
	on_sink_changed(self, sink_name)
	local connection = output.connection
	if not was_on_null_sink or self.is_on_null_sink or not connection or not channel then return end
	-- Nothing was sent to the null sink, so the device gets a new stream, which starts at the current position.
	output.playback_by_channel[channel] = nil
	connection:send_command(COMMANDS.delete_playback_stream, pulse_protocol.encode_number(channel), function() end)
	self.channel, self.requested_connection, self.start_deadline_ms = nil, nil, output.options.now_ms() + MAX_START_DELAY_MS
	create_stream(self)
end

local function on_server_message(output, command, arguments)
	--: is(output, PulseSoundOutput)
	--: is(arguments, pulse_protocol.Reader)
	--: returns()
	if command ~= COMMANDS.request and command ~= COMMANDS.started and command ~= COMMANDS.playback_stream_moved and command ~= COMMANDS.playback_stream_killed then return end
	local channel = arguments:read_number()
	local playback = output.playback_by_channel[channel]
	if not playback then return end
	if command == COMMANDS.request then
		-- At most a second, regardless of what the server requests.
		playback.requested_samples = min(playback.requested_samples + floor(arguments:read_number() / playback.bytes_per_frame), max(playback.requested_samples, playback.sound.samples_per_second))
		send_samples(playback)
	elseif command == COMMANDS.started then
		request_position(playback)
	elseif command == COMMANDS.playback_stream_moved then
		arguments:read_number()
		on_stream_moved(playback, arguments:read_text())
	else
		output.playback_by_channel[channel] = nil
		playback.channel, playback.is_refused, playback.error_message = nil, true, "the sound server ended it"
	end
end

local function set_error_message(output, error_message)
	--: is(output, PulseSoundOutput)
	--: is(error_message, String)
	--: returns()
	if output.error_message ~= error_message then output.options.log("no sound: " .. error_message) end
	output.error_message = error_message
end

local function on_connection_lost(output, reason)
	--: is(output, PulseSoundOutput)
	--: is(reason, String)
	--: returns()
	output.connection, output.playback_by_channel, output.ping_ms, output.is_failing_to_start = nil, {}, nil, false
	set_error_message(output, reason)
	local now_ms = output.options.now_ms()
	output.latency_ms = nil
	if output.is_kept_ready then schedule_update(output, now_ms + RETRY_MS) end
	for playback in pairs(output.playbacks) do
		playback.channel, playback.needs_samples, playback.start_deadline_ms = nil, false, now_ms + MAX_START_DELAY_MS
	end
end

local function open_connection(output)
	--: is(output, PulseSoundOutput)
	--: returns()
	local options = output.options
	output.last_connect_ms = options.now_ms()
	local socket, error_message = options.connect()
	if not socket then return set_error_message(output, error_message or "there's no sound server") end
	local new_connection = pulse_protocol.connect({
		socket = socket, watch = options.watch, memory = options.memory, cookie = options.read_cookie(), app_name = options.app_name, app_id = options.app_id,
		on_server_message = function(command, reader) on_server_message(output, command, reader) end,
		on_authenticated = function()
			output.error_message = nil
			if output.is_kept_ready and not next(output.playbacks) then return start_latency_test(output) end
			for playback in pairs(output.playbacks) do create_stream(playback) end
		end,
		on_disconnected = function(reason) on_connection_lost(output, reason) end,
	})
	if not new_connection.server_socket.is_sound_server_connection_ended() then output.connection = new_connection end
end

-- Does what depends on time and not on the server's messages.
local function update(output)
	--: is(output, PulseSoundOutput)
	--: returns()
	local now_ms, connection = output.options.now_ms(), output.connection
	output.next_update_ms = nil
	if not next(output.playbacks) and (connection and connection.is_authenticated or not connection and not output.is_kept_ready) then return end
	if not connection then
		if now_ms - output.last_connect_ms >= RETRY_MS then open_connection(output) end
	elseif now_ms - (output.ping_ms or connection.is_authenticated and now_ms or output.last_connect_ms) > SERVER_TIMEOUT_MS then
		connection:close()
		on_connection_lost(output, "the sound server doesn't answer")
	elseif connection.is_authenticated and not output.ping_ms and now_ms - output.last_reply_ms >= RETRY_MS then
		-- Only the arrival of a reply matters.
		output.ping_ms = now_ms
		connection:send_command(COMMANDS.get_server_info, "", function() output.ping_ms, output.last_reply_ms = nil, output.options.now_ms() end)
	end
	local current_playbacks, needs_samples, is_measuring_latency = {}, false, false
	--: is(current_playbacks, List(Playback))
	for playback in pairs(output.playbacks) do current_playbacks[#current_playbacks + 1] = playback end
	for _, playback in ipairs(current_playbacks) do
		if playback.channel and not playback.is_on_null_sink then
			local measured_ms, latency_start_ms = playback.position_measured_ms, playback.latency_start_ms
			local is_measuring = latency_start_ms ~= nil and now_ms - latency_start_ms < LATENCY_MEASUREMENT_MS
			is_measuring_latency = is_measuring_latency or is_measuring
			if is_measuring or not (playback.clock_start_ms and measured_ms and now_ms - measured_ms < RETRY_MS) then request_position(playback) end
			if playback.needs_samples then send_samples(playback) end
			needs_samples = needs_samples or playback.needs_samples
		else
			if not playback.clock_start_ms and (playback.is_refused or now_ms >= playback.start_deadline_ms) then playback.clock_start_ms = now_ms end
			-- PipeWire waits if no session manager, such as WirePlumber, connects the stream to a sink.
			if connection and not playback.channel and playback.requested_connection == connection and not playback.is_refused and now_ms >= playback.start_deadline_ms then
				playback.error_message, output.is_failing_to_start = "the sound server hasn't started playback", true
			end
			local sample_count = playback.sound.sample_count
			if sample_count and calculate_position(playback) >= sample_count then end_playback(playback) end
		end
	end
	schedule_update(output, now_ms + ((needs_samples or is_measuring_latency) and FAST_UPDATE_INTERVAL_MS or UPDATE_INTERVAL_MS))
end

local function check_volume(volume)
	--: is(volume, Number)
	--: returns(Number)
	if not (volume >= 0 and volume <= 1) then error("a volume is from 0 to 1, not " .. volume) end
	return volume
end

function Playback:set_volume(volume) self.volume = check_volume(volume) end

function Playback:stop() end_playback(self) end

function PulseSoundOutput:play(sound, options)
	--: is(sound, Sound)
	--: is(options, Optional(PlaybackOptions))
	--: returns(Playback)
	local samples_per_second, channels, sample_count = sound.samples_per_second, sound.channels, sound.sample_count
	if not CHANNEL_POSITIONS[channels] then error("a sound has 1, 2, 6 or 8 channels, not " .. channels) end
	if not (samples_per_second >= 1 and samples_per_second <= 384000 and samples_per_second % 1 == 0) then error("a sound can't have " .. samples_per_second .. " samples a second") end
	local start_position = options and options.start_sample or 0
	if start_position < 0 or start_position % 1 ~= 0 then error("a sound can't begin at sample " .. start_position) end
	local now_ms, bytes_per_frame = self.options.now_ms(), 4 * channels
	local playback = setmetatable({
		output = self, sound = sound, bytes_per_frame = bytes_per_frame, volume = check_volume(options and options.volume or 1),
		is_short = sample_count ~= nil and sample_count <= MAX_SHORT_SOUND_SECONDS * samples_per_second and sample_count * bytes_per_frame <= MAX_SHORT_SOUND_BYTES,
		-- The local clock was at clock_position at clock_start_ms, and is stopped while that is nil. max_reported_position: the last result of get_position_samples().
		clock_position = start_position, clock_start_ms = nil, max_reported_position = start_position, start_deadline_ms = now_ms + MAX_START_DELAY_MS,
		-- The server's stream started with the sample stream_start_position and got all samples before sent_position. position_request_ms: set while a request for the position has no reply. position_measured_ms: when the last reply came.
		channel = nil, requested_connection = nil, stream_start_position = start_position, sent_position = start_position, requested_samples = 0, position_request_ms = nil, position_measured_ms = nil,
		-- latency_start_ms: when play() was called, only set for sounds that measure the latency.
		latency_start_ms = nil, measured_latency_ms = 0,
		is_on_null_sink = false, needs_samples = false, is_draining = false, is_refused = false, has_ended = false, error_message = nil,
	}, Playback)
	self.playbacks[playback] = true
	if not self.connection and now_ms - self.last_connect_ms >= RETRY_MS then open_connection(self) end
	local connection = self.connection
	if playback.is_short and connection and connection.is_authenticated then playback.latency_start_ms = now_ms end
	-- Doesn't wait for a server that is missing, hasn't replied for MAX_START_DELAY_MS, or hasn't started the previous sound in that time.
	if not connection or self.is_failing_to_start or not connection.is_authenticated and now_ms - self.last_connect_ms >= MAX_START_DELAY_MS then playback.clock_start_ms = now_ms end
	create_stream(playback)
	schedule_update(self, now_ms + (playback.latency_start_ms and FAST_UPDATE_INTERVAL_MS or UPDATE_INTERVAL_MS))
	return playback
end

function PulseSoundOutput:set_master_volume(volume) self.master_volume = check_volume(volume) end

function PulseSoundOutput:set_kept_ready(is_kept_ready)
	--: is(is_kept_ready, Boolean)
	--: returns()
	self.is_kept_ready = is_kept_ready
	schedule_update(self, self.options.now_ms())
end

function PulseSoundOutput:estimate_latency_ms() return self.latency_ms end

function PulseSoundOutput:close()
	for playback in pairs(self.playbacks) do playback.has_ended = true end
	self.playbacks, self.playback_by_channel = {}, {}
	self.options.schedule(self.update, nil)
	self.next_update_ms = nil
	if self.connection then self.connection:close() end
	self.connection = nil
end

--: extends(Playback, sound_output.Playback)
--: extends(PulseSoundOutput, sound_output.SoundOutput)

function M.create_sound_output(options)
	--: is(options, Options)
	--: returns(sound_output.SoundOutput)
	local playbacks, playback_by_channel = {}, {}
	--: is(playbacks, Map(Playback, Boolean))
	--: is(playback_by_channel, Map(Number, Playback))
	-- ping_ms: set while a ping has no reply. is_failing_to_start: the server replies, but a sound didn't start within MAX_START_DELAY_MS.
	-- update: one function per output, because options.schedule identifies a timer by its function.
	local self = setmetatable({ options = options, playbacks = playbacks, playback_by_channel = playback_by_channel, connection = nil, error_message = nil, master_volume = 1, last_connect_ms = -RETRY_MS, last_reply_ms = 0,
		ping_ms = nil, is_failing_to_start = false, is_kept_ready = false, latency_ms = nil, next_update_ms = nil, last_sync_id = 0,
		update = function() end }, PulseSoundOutput)
	function self.update() update(self) end
	return self
end

return M
