-- audio_io.pcm_stream's PlaybackDevice on a sound server that speaks PulseAudio's protocol, as PipeWire's does, too: one stream to the default sink, which the program mixes into itself (audio_io.mixed_sound_output).
--
--   pulse_playback_device.create_pulse_playback_device(dependencies) -> a PlaybackDevice whose streams have the given sample rate
--
-- It uses no cookie, so that no file in the user's folders is read: both servers let in the user who is at the other end of the socket. For PulseAudio's, connect() has to give a socket with SO_PASSCRED set: otherwise
-- what is sent right after connecting can arrive without the sender's user, and is refused. It doesn't report the stream's delay.
local memories = require("bind.memory")
local pcm_stream = require("audio_io.pcm_stream")
--: local pulse_sound_output = require("audio_io.pulse_sound_output")
local pulse_protocol = require("audio_io.pulse_protocol")
local results = require("results")
local socket_event_loops = require("linux.socket_event_loop")
local libc = require("c.libc")

local floor, max, min = math.floor, math.max, math.min

--: local Floats = memories.Floats
--: local PlaybackStream = pcm_stream.PlaybackStream
--: local PlaybackEvent = pcm_stream.PlaybackEvent

-- sound_server_access: as audio_io.pulse_sound_output takes it. read_cookie() may give nil, as said above. stream_samples_per_second: of each stream.
--: PulsePlaybackDependencies = { sound_server_access = pulse_sound_output.Options, stream_samples_per_second = Number }
--: is_data_type(PulsePlaybackDependencies)

local CHANNEL_POSITIONS = { { 0 }, { 1, 2 } } --: is(CHANNEL_POSITIONS, List(List(Number)))
-- How much is asked for at once. Together with the buffer (PcmStreamOptions.max_delay_ms) it decides how soon a sound that starts while another plays is heard.
local REQUEST_MS = 5
local COMMANDS = pulse_protocol.COMMANDS

local M = {}

local function open_pulse_playback_stream(dependencies, pcm_stream_options, on_result)
	--: is(dependencies, PulsePlaybackDependencies); is(pcm_stream_options, pcm_stream.PcmStreamOptions); is(on_result, results.ResultCallback(PlaybackStream))
	--: returns(results.Operation)
	local channel_count, samples_per_second = min(pcm_stream_options.channels, 2), dependencies.stream_samples_per_second
	local bytes_per_frame = 4 * channel_count
	local buffer_samples = floor(pcm_stream_options.max_delay_ms * samples_per_second / 1000)
	local connection, channel = nil, nil --: is(connection, Optional(pulse_protocol.Connection)); is(channel, Optional(Number))
	-- The samples that the server has asked for and not got yet.
	local requested_samples, is_open_result_reported, is_closed = 0, false, false
	local listener = nil --: is(listener, Optional(results.EventListener(PlaybackEvent)))

	local function close_connection()
		--: returns()
		is_closed = true
		if connection then connection:close() end
	end

	local function report_open_result(result)
		--: is(result, results.Result(PlaybackStream))
		--: returns()
		if is_open_result_reported then return end
		is_open_result_reported = true
		on_result(result)
	end

	local function end_stream_with_reason(reason)
		--: is(reason, String)
		--: returns()
		if is_closed then return end
		close_connection()
		if not is_open_result_reported then return report_open_result({ discriminator = "not now", error_message = reason, retry_after_ms = nil }) end
		local current_listener = listener
		if current_listener then current_listener.on_interrupted(reason) end
	end

	local function report_writable()
		--: returns()
		local current_listener = listener
		if is_closed or not current_listener or requested_samples <= 0 then return end
		-- A server that asks for more than its buffer holds would make sounds that start later wait for that much.
		current_listener.on_event({ discriminator = "writable", writable_samples = min(requested_samples, buffer_samples) })
	end

	local stream = { samples_per_second = samples_per_second, channels = channel_count, has_exclusive_access = false, get_delay_samples = function() return 0 end, is_delay_complete = function() return false end, set_delay = nil,
		subscribe = function(new_listener)
			--: is(new_listener, results.EventListener(PlaybackEvent))
			--: returns(results.Operation)
			listener = new_listener
			new_listener.on_started({ can_have_missed_events = false })
			dependencies.sound_server_access.schedule(report_writable, dependencies.sound_server_access.now_ms())
			return { cancel = function() listener = nil end, subscribe_to_progress = nil }
		end,
		write = function(samples, sample_count)
			--: is(samples, Floats); is(sample_count, Number)
			--: returns(Number)
			local current_connection, current_channel = connection, channel
			if is_closed or not current_connection or not current_channel then return 0 end
			local accepted_count = min(sample_count, floor(pulse_protocol.MAX_SAMPLE_BLOCK_BYTES / bytes_per_frame))
			current_connection:send_samples(current_channel, samples:bytes():view(0, accepted_count * bytes_per_frame))
			requested_samples = requested_samples - accepted_count
			return accepted_count
		end,
		mark_samples_complete = function() end,
		close = close_connection,
	} --: is(stream, PlaybackStream)

	local function on_server_message(command, arguments)
		--: is(command, Number); is(arguments, pulse_protocol.Reader)
		--: returns()
		if command ~= COMMANDS.request and command ~= COMMANDS.playback_stream_killed then return end
		if arguments:read_number() ~= channel then return end
		if command == COMMANDS.playback_stream_killed then return end_stream_with_reason("the sound server ended the stream") end
		requested_samples = max(requested_samples, 0) + floor(arguments:read_number() / bytes_per_frame)
		report_writable()
	end

	local function create_stream()
		--: returns()
		local current_connection = connection
		if not current_connection then return end
		current_connection:send_command(COMMANDS.create_playback_stream, pulse_protocol.encode_playback_stream_request({
			requested_samples_per_second = samples_per_second, channel_positions = CHANNEL_POSITIONS[channel_count] or {}, target_buffer_bytes = buffer_samples * bytes_per_frame,
			-- One sample starts the playback, also again after the silence between two sounds.
			prebuffer_bytes = bytes_per_frame, minimum_request_bytes = floor(REQUEST_MS * samples_per_second / 1000) * bytes_per_frame,
			synchronization_id = 0, media_name = dependencies.sound_server_access.app_name,
		}), function(reply, error_message)
			--: is(reply, Optional(pulse_protocol.Reader))
			if is_closed then return end
			if not reply then return end_stream_with_reason("the sound server refuses the stream: " .. (error_message or "")) end
			channel = reply:read_number()
			reply:read_number()
			requested_samples = floor(reply:read_number() / bytes_per_frame)
			report_open_result(results.success(stream))
		end)
	end

	local socket, connect_error = dependencies.sound_server_access.connect()
	if not socket then
		dependencies.sound_server_access.schedule(function() report_open_result({ discriminator = "not now", error_message = connect_error or "there's no sound server", retry_after_ms = nil }) end, dependencies.sound_server_access.now_ms())
	else
		connection = pulse_protocol.connect({ socket = socket, watch = dependencies.sound_server_access.watch, memory = dependencies.sound_server_access.memory, cookie = dependencies.sound_server_access.read_cookie(), app_name = dependencies.sound_server_access.app_name, app_id = dependencies.sound_server_access.app_id,
			on_server_message = on_server_message,
			-- Called from inside connect() if the reply is already there, when `connection` isn't set yet.
			on_authenticated = function() dependencies.sound_server_access.schedule(create_stream, dependencies.sound_server_access.now_ms()) end,
			on_disconnected = function(reason) dependencies.sound_server_access.schedule(function() end_stream_with_reason(reason) end, dependencies.sound_server_access.now_ms()) end })
	end
	return { cancel = function()
		if is_open_result_reported then return end
		close_connection()
		dependencies.sound_server_access.schedule(function() report_open_result({ discriminator = "stopped" }) end, dependencies.sound_server_access.now_ms())
	end, subscribe_to_progress = nil }
end

function M.create_pulse_playback_device(dependencies)
	--: is(dependencies, PulsePlaybackDependencies)
	--: returns(pcm_stream.PlaybackDevice)
	return { name = "Default output", open_stream = function(pcm_stream_options, on_result) return open_pulse_playback_stream(dependencies, pcm_stream_options, on_result) end }
end

return M
