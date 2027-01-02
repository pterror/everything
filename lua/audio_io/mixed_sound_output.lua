-- The SoundOutput of a device that plays a single stream (audio_io.pcm_stream). Mixes the sounds and converts them to the sample rate and channels of the stream.
--
-- Nothing is buffered while nothing plays, so that the next sound is heard at once. The stream is opened for the first sound, and closed IDLE_MS after the last one unless it is kept ready, because other programs may not be able to use the
-- device in between. If the stream can't be opened or ends, it is opened again every RETRY_MS.
local memories = require("bind.memory")
local pcm_stream = require("audio_io.pcm_stream")
local results = require("results")
local sound_output = require("audio_io.sound_output")

local floor, min, max = math.floor, math.min, math.max

--: local Floats = memories.Floats
--: local PlaybackStream = pcm_stream.PlaybackStream
-- A part of a sound that is played without interruption. stream_position: where it starts in the stream. sound_position: where it starts in the sound. sound_end: where it ends in the sound, because the following samples weren't ready. nil if it
-- hasn't ended so.
--: SoundSegment = { stream_position = Number, sound_position = Number, sound_end = Optional(Number) }
-- Measures the delay that the stream doesn't report: when the sample at stream_position was written, and the delay that was known then.
--: DelayMeasurement = { stream_position = Number, start_ms = Number, known_delay_ms = Number }
-- Samples that the stream hasn't accepted yet.
--: PendingSamples = { samples = Floats, sample_count = Number }
-- channels: 1 or 2.
-- max_delay_ms: how much to buffer. A larger buffer bridges longer delays of this program: 100 has no gaps with delays of 36 ms (docs/media.md, "Sound output"). But a sound that starts while others play is heard that much later, and more than 50
-- is too late for feedback to a key.
-- keeps_idle_stream: don't close the stream after IDLE_MS. Nothing is written to it while nothing plays, and it is only opened by a sound, unlike with set_kept_ready().
--: Options = { playback_device = pcm_stream.PlaybackDevice, event_loop = results.EventLoop, memory = memories.Memory, log = Function({ String }, {}), channels = Number, max_delay_ms = Number, keeps_idle_stream = Optional(Boolean) }
--: is_data_type(Options)

-- FAST_UPDATE_INTERVAL_MS: while the samples of a sound aren't ready.
local RETRY_MS, UPDATE_INTERVAL_MS, FAST_UPDATE_INTERVAL_MS, IDLE_MS = 1000, 50, 10, 2000
-- How long a sound waits for the stream before its time continues without it.
local MAX_START_DELAY_MS = 1000
-- The mixer adds blocks of a hundredth of a second, so that a sound that isn't ready is only silent for a short time.
local BLOCKS_PER_SECOND = 100
local MAX_SEGMENTS = 64
-- The resampling filter: how many samples on each side of a position it uses, and for how many positions between two samples its weights are precomputed.
local FILTER_RADIUS, FILTER_PHASES = 16, 256
-- The gain of each channel on the left and on the right: ITU-R BS.775-3, table 2. The low-frequency channel is left out.
local HALF_POWER = math.sqrt(0.5)
local STEREO_GAINS_BY_CHANNEL_COUNT = { { { HALF_POWER, HALF_POWER } }, { { 1, 0 }, { 0, 1 } }, [6] = { { 1, 0 }, { 0, 1 }, { HALF_POWER, HALF_POWER }, { 0, 0 }, { HALF_POWER, 0 }, { 0, HALF_POWER } },
	[8] = { { 1, 0 }, { 0, 1 }, { HALF_POWER, HALF_POWER }, { 0, 0 }, { HALF_POWER, 0 }, { 0, HALF_POWER }, { HALF_POWER, 0 }, { 0, HALF_POWER } } }
--: is(STEREO_GAINS_BY_CHANNEL_COUNT, Map(Number, List(List(Number))))

-- A low-pass filter (sinc with a Blackman window) that removes the frequencies that the lower of the two sample rates can't represent. rate_ratio: the sample rate of the sound divided by that of the stream.
local function create_filter_weights(memory, rate_ratio)
	--: is(memory, memories.Memory); is(rate_ratio, Number)
	--: returns(Floats)
	local cutoff, weights = min(1, 1 / rate_ratio), memory.Floats((FILTER_PHASES + 1) * FILTER_RADIUS * 2)
	for phase = 0, FILTER_PHASES do
		local sum = 0
		for index = 0, 2 * FILTER_RADIUS - 1 do
			local distance = index - FILTER_RADIUS + 1 - phase / FILTER_PHASES
			local angle = math.pi * distance * cutoff
			local weight = (angle == 0 and 1 or math.sin(angle) / angle) * (0.42 + 0.5 * math.cos(math.pi * distance / FILTER_RADIUS) + 0.08 * math.cos(2 * math.pi * distance / FILTER_RADIUS))
			if math.abs(distance) >= FILTER_RADIUS then weight = 0 end
			weights:set(phase * FILTER_RADIUS * 2 + index, weight)
			sum = sum + weight
		end
		for index = 0, 2 * FILTER_RADIUS - 1 do weights:set(phase * FILTER_RADIUS * 2 + index, weights:get(phase * FILTER_RADIUS * 2 + index) / sum) end
	end
	return weights
end

local Playback = {}
Playback.__index = Playback

local MixedSoundOutput = {}
MixedSoundOutput.__index = MixedSoundOutput

-- Returns the position in the stream that is heard now.
local function calculate_stream_position(output, stream)
	--: is(output, MixedSoundOutput); is(stream, PlaybackStream)
	--: returns(Number)
	return output.written_samples - (output.pending_samples and output.pending_samples.sample_count or 0) - stream.get_delay_samples()
end

-- Returns the position in the sound that is heard now, or that the clock has reached if there is no stream.
local function update_position(self)
	--: is(self, Playback)
	--: returns(Number)
	if self.has_ended then return self.max_reported_position end
	local output = self.output
	local stream, position = output.stream, self.clock_position
	if stream and self.is_in_stream then
		local stream_position = calculate_stream_position(output, stream)
		-- The last segment that has started counts.
		for _, segment in ipairs(self.segments) do
			if segment.stream_position <= stream_position then
				position = segment.sound_position + (stream_position - segment.stream_position) * self.sound.samples_per_second / stream.samples_per_second
				position = min(position, segment.sound_end or position)
			end
		end
	else
		local clock_start_ms = self.clock_start_ms
		if clock_start_ms then position = position + (output.options.event_loop.now_ms() - clock_start_ms) * self.sound.samples_per_second / 1000 end
	end
	position = max(position, self.max_reported_position)
	local sample_count = self.sound.sample_count
	self.max_reported_position = sample_count and min(position, max(sample_count, self.start_sample)) or position
	return self.max_reported_position
end

-- Returns how loud a channel of a sound is in a channel of the stream.
local function get_channel_gain(sound_channels, sound_channel, stream_channels, stream_channel)
	--: is(sound_channels, Number); is(sound_channel, Number); is(stream_channels, Number); is(stream_channel, Number)
	--: returns(Number)
	if sound_channels == 1 then return 1 end
	local stereo_gains = (STEREO_GAINS_BY_CHANNEL_COUNT[sound_channels] or {})[sound_channel] or { 0, 0 }
	return stream_channels == 1 and ((stereo_gains[1] or 0) + (stereo_gains[2] or 0)) / 2 or stereo_gains[stream_channel] or 0
end

local function end_playback(self)
	--: is(self, Playback)
	--: returns()
	if self.has_ended then return end
	update_position(self)
	self.has_ended = true
	self.output.playbacks[self] = nil
	if not next(self.output.playbacks) then self.output.idle_since_ms = self.output.options.event_loop.now_ms() end
end

-- Makes self.buffer contain these samples of the sound, and discards those before them. Returns false if they aren't ready. Each sample is only read once from the sound, in order.
local function fill_buffer(self, first_sample, sample_count)
	--: is(self, Playback); is(first_sample, Number); is(sample_count, Number)
	--: returns(Boolean)
	local channels, sound_sample_count = self.sound.channels, self.sound.sample_count
	local end_sample = first_sample + sample_count
	local buffer_end = self.buffer_start + self.buffer_sample_count
	if end_sample <= buffer_end then return true end
	local new_start = max(first_sample, self.buffer_start)
	local reused_count = max(0, buffer_end - new_start)
	local new_buffer = self.output.options.memory.Floats((end_sample - new_start) * channels)
	if reused_count > 0 then new_buffer:copy(0, self.buffer, (new_start - self.buffer_start) * channels, reused_count * channels) end
	local read_start = max(buffer_end, new_start)
	-- After the end of the sound, the buffer is silent.
	local read_end = sound_sample_count and min(end_sample, sound_sample_count) or end_sample
	if read_end > read_start then
		local samples = self.sound.read_samples(read_start, read_end - read_start)
		if not samples then return false end
		new_buffer:copy((read_start - new_start) * channels, samples, 0, (read_end - read_start) * channels)
	end
	self.buffer, self.buffer_start, self.buffer_sample_count = new_buffer, new_start, end_sample - new_start
	return true
end

-- Adds the next samples of the sound to a block for the stream. Returns false if they aren't ready.
local function mix_into_block(self, block, sample_count, stream_samples_per_second)
	--: is(self, Playback); is(block, Floats); is(sample_count, Number); is(stream_samples_per_second, Number)
	--: returns(Boolean)
	local sound, stream_channels = self.sound, self.output.options.channels
	local rate_ratio, channels, volume = sound.samples_per_second / stream_samples_per_second, sound.channels, self.volume * self.output.master_volume
	local first_sample = floor(self.next_position)
	if rate_ratio == 1 and self.next_position == first_sample then
		if not fill_buffer(self, first_sample, sample_count) then return false end
		local buffer, buffer_offset = self.buffer, (first_sample - self.buffer_start) * channels
		for channel = 1, channels do
			for stream_channel = 1, stream_channels do
				local gain = get_channel_gain(channels, channel, stream_channels, stream_channel) * volume
				if gain ~= 0 then
					for index = 0, sample_count - 1 do
						local block_index = index * stream_channels + stream_channel - 1
						local value = buffer:get(buffer_offset + index * channels + channel - 1)
						-- Leaves out NaN.
						if value == value then block:set(block_index, block:get(block_index) + value * gain) end
					end
				end
			end
		end
	else
		local weights = self.filter_weights
		if not weights then
			weights = create_filter_weights(self.output.options.memory, rate_ratio)
			self.filter_weights = weights
		end
		local filter_start = max(0, first_sample - FILTER_RADIUS + 1)
		if not fill_buffer(self, filter_start, floor(self.next_position + sample_count * rate_ratio) + FILTER_RADIUS + 1 - filter_start) then return false end
		local buffer, buffer_start = self.buffer, self.buffer_start
		for channel = 1, channels do
			for stream_channel = 1, stream_channels do
				local gain = get_channel_gain(channels, channel, stream_channels, stream_channel) * volume
				if gain ~= 0 then
					for index = 0, sample_count - 1 do
						local position = self.next_position + index * rate_ratio
						local whole_position = floor(position)
						local weights_offset, sum = floor((position - whole_position) * FILTER_PHASES + 0.5) * FILTER_RADIUS * 2, 0
						local buffer_offset = whole_position - FILTER_RADIUS + 1 - buffer_start
						for weight_index = max(0, -buffer_offset), FILTER_RADIUS * 2 - 1 do sum = sum + buffer:get((buffer_offset + weight_index) * channels + channel - 1) * weights:get(weights_offset + weight_index) end
						local block_index = index * stream_channels + stream_channel - 1
						-- Leaves out NaN.
						if sum == sum then block:set(block_index, block:get(block_index) + sum * gain) end
					end
				end
			end
		end
	end
	self.next_position = self.next_position + sample_count * rate_ratio
	return true
end

-- Runs the update at that time or earlier.
local function schedule_update(output, time_ms)
	--: is(output, MixedSoundOutput); is(time_ms, Number)
	--: returns()
	local scheduled_ms = output.next_update_ms
	if scheduled_ms and scheduled_ms <= time_ms then return end
	output.next_update_ms = time_ms
	output.options.event_loop.schedule(output.update, time_ms)
end

local function calculate_known_delay_ms(output, stream)
	--: is(output, MixedSoundOutput); is(stream, PlaybackStream)
	--: returns(Number)
	return ((output.pending_samples and output.pending_samples.sample_count or 0) + stream.get_delay_samples()) * 1000 / stream.samples_per_second
end

local function start_delay_measurement(output, stream)
	--: is(output, MixedSoundOutput); is(stream, PlaybackStream)
	--: returns()
	local delay_measurement = { stream_position = output.written_samples, start_ms = output.options.event_loop.now_ms(), known_delay_ms = calculate_known_delay_ms(output, stream) } --: is(delay_measurement, DelayMeasurement)
	output.delay_measurement = delay_measurement
end

-- Starts the sound in the stream, at its current position.
local function join_stream(self)
	--: is(self, Playback)
	--: returns()
	local position = floor(update_position(self))
	self.clock_position, self.next_position, self.clock_start_ms, self.is_in_stream, self.is_waiting_for_samples, self.stream_end_position = position, position, nil, true, false, nil
	local segment = { stream_position = self.output.written_samples, sound_position = position, sound_end = nil } --: is(segment, SoundSegment)
	self.segments = { segment }
	self.buffer_start, self.buffer_sample_count = max(0, position - FILTER_RADIUS), 0
end

-- Writes as much as the stream accepts.
local function write_samples(output)
	--: is(output, MixedSoundOutput)
	--: returns()
	local stream = output.stream
	if not stream then return end
	local channels = output.options.channels
	local pending_samples = output.pending_samples
	if pending_samples then
		local accepted_count = stream.write(pending_samples.samples, pending_samples.sample_count)
		output.writable_samples = output.writable_samples - accepted_count
		if accepted_count < pending_samples.sample_count then
			local remaining_count = pending_samples.sample_count - accepted_count
			local remaining_samples = { samples = pending_samples.samples:subarray(accepted_count * channels, remaining_count * channels), sample_count = remaining_count } --: is(remaining_samples, PendingSamples)
			output.pending_samples = remaining_samples
			return
		end
		output.pending_samples = nil
	end
	while output.stream == stream and output.writable_samples > 0 do
		local has_more = output.needs_test_silence
		for playback in pairs(output.playbacks) do has_more = has_more or playback.is_in_stream and not playback.stream_end_position end
		if not has_more then
			if not output.is_marked_complete then stream.mark_samples_complete() end
			output.is_marked_complete = true
			return
		end
		output.is_marked_complete, output.needs_test_silence = false, false
		local block_samples = min(output.writable_samples, floor(stream.samples_per_second / BLOCKS_PER_SECOND))
		local block, current_playbacks = output.options.memory.Floats(block_samples * channels), {}
		--: is(current_playbacks, List(Playback))
		for playback in pairs(output.playbacks) do current_playbacks[#current_playbacks + 1] = playback end
		for _, playback in ipairs(current_playbacks) do
			if playback.is_in_stream and not playback.stream_end_position and not playback.has_ended then
				local succeeded, is_ready = pcall(function() return mix_into_block(playback, block, block_samples, stream.samples_per_second) end)
				if not succeeded then
					playback.error_message = is_ready
					output.options.log("a sound can't be read: " .. is_ready)
					end_playback(playback)
				elseif not is_ready then
					local segment = playback.segments[#playback.segments]
					if segment and not segment.sound_end then segment.sound_end = playback.next_position end
					playback.is_waiting_for_samples = true
				else
					if playback.is_waiting_for_samples then
						playback.is_waiting_for_samples = false
						local segment = { stream_position = output.written_samples, sound_position = playback.next_position - block_samples * playback.sound.samples_per_second / stream.samples_per_second, sound_end = nil } --: is(segment, SoundSegment)
						playback.segments[#playback.segments + 1] = segment
						-- The oldest one was heard long ago.
						if #playback.segments > MAX_SEGMENTS then table.remove(playback.segments, 1) end
					end
					local sample_count = playback.sound.sample_count
					if sample_count and playback.next_position >= sample_count then playback.stream_end_position = output.written_samples + block_samples end
				end
			end
		end
		for index = 0, block_samples * channels - 1 do
			local value = block:get(index)
			if value > 1 then block:set(index, 1) elseif value < -1 then block:set(index, -1) end
		end
		local accepted_count = stream.write(block, block_samples)
		output.written_samples, output.writable_samples = output.written_samples + block_samples, output.writable_samples - accepted_count
		if accepted_count < block_samples then
			local remaining_samples = { samples = block:subarray(accepted_count * channels, (block_samples - accepted_count) * channels), sample_count = block_samples - accepted_count } --: is(remaining_samples, PendingSamples)
			output.pending_samples = remaining_samples
			return
		end
	end
end

local function on_stream_ended(output, error_message)
	--: is(output, MixedSoundOutput); is(error_message, String)
	--: returns()
	local now_ms = output.options.event_loop.now_ms()
	for playback in pairs(output.playbacks) do
		playback.clock_position = update_position(playback)
		playback.is_in_stream, playback.clock_start_ms = false, now_ms
	end
	output.stream, output.pending_samples, output.writable_samples, output.delay_measurement = nil, nil, 0, nil
	if output.is_kept_ready then schedule_update(output, now_ms + RETRY_MS) end
	if output.error_message ~= error_message then output.options.log("no sound: " .. error_message) end
	output.error_message = error_message
end

local function open_stream(output)
	--: is(output, MixedSoundOutput)
	--: returns()
	local event_loop = output.options.event_loop
	if output.open_operation or output.is_closed then return end
	output.last_open_ms = event_loop.now_ms()
	local stream_options = { channels = output.options.channels, max_delay_ms = output.options.max_delay_ms } --: is(stream_options, pcm_stream.PcmStreamOptions)
	output.open_operation = output.options.playback_device.open_stream(stream_options, function(result)
		--: is(result, results.Result(PlaybackStream))
		output.open_operation = nil
		if result.discriminator ~= "done" then
			if not output.is_closed then on_stream_ended(output, results.error_message_from_result(result)) end
			return
		end
		local stream = result.value
		if output.is_closed then return stream.close() end
		output.stream, output.error_message, output.written_samples, output.writable_samples, output.pending_samples, output.is_marked_complete = stream, nil, 0, 0, nil, false
		-- If nothing plays, silence measures the delay.
		output.needs_test_silence = not next(output.playbacks)
		start_delay_measurement(output, stream)
		for playback in pairs(output.playbacks) do join_stream(playback) end
		output.stream_subscription = stream.subscribe({ on_started = function() end, on_interrupted = function(reason)
			if output.stream ~= stream then return end
			on_stream_ended(output, reason)
			stream.close()
		end, on_event = function(event)
			if output.stream ~= stream then return end
			if event.discriminator == "underrun" then return output.options.log("sound had a gap: this program was too slow") end
			local delay_measurement = output.delay_measurement
			if delay_measurement and output.written_samples > delay_measurement.stream_position then
				output.unreported_delay_ms = max(event_loop.now_ms() - delay_measurement.start_ms + (delay_measurement.stream_position - calculate_stream_position(output, stream)) * 1000 / stream.samples_per_second - delay_measurement.known_delay_ms, 0)
				output.delay_measurement = nil
			end
			output.writable_samples = event.writable_samples
			write_samples(output)
		end })
	end)
end

-- Does what depends on time and not on the stream's events.
local function update(output)
	--: is(output, MixedSoundOutput)
	--: returns()
	output.next_update_ms = nil
	local current_playbacks, is_waiting_for_samples = {}, false
	--: is(current_playbacks, List(Playback))
	local now_ms, stream = output.options.event_loop.now_ms(), output.stream
	for playback in pairs(output.playbacks) do current_playbacks[#current_playbacks + 1] = playback end
	if not current_playbacks[1] then
		if output.is_kept_ready then
			if stream or output.open_operation then return end
			if now_ms - output.last_open_ms < RETRY_MS then return schedule_update(output, output.last_open_ms + RETRY_MS) end
			return open_stream(output)
		end
		if not stream then return end
		if output.options.keeps_idle_stream then return end
		if now_ms - output.idle_since_ms < IDLE_MS then return schedule_update(output, output.idle_since_ms + IDLE_MS) end
		output.stream, output.pending_samples, output.writable_samples = nil, nil, 0
		local stream_subscription = output.stream_subscription
		if stream_subscription then stream_subscription.cancel() end
		return stream.close()
	end
	if not stream and now_ms - output.last_open_ms >= RETRY_MS then open_stream(output) end
	for _, playback in ipairs(current_playbacks) do
		if playback.is_in_stream and output.stream then
			local stream_end_position = playback.stream_end_position
			if stream_end_position and calculate_stream_position(output, output.stream) >= stream_end_position then
				playback.max_reported_position = max(playback.max_reported_position, playback.sound.sample_count or 0)
				end_playback(playback)
			end
			is_waiting_for_samples = is_waiting_for_samples or playback.is_waiting_for_samples
		else
			if not playback.clock_start_ms and now_ms - playback.play_ms >= MAX_START_DELAY_MS then playback.clock_start_ms = now_ms end
			local sample_count = playback.sound.sample_count
			if sample_count and update_position(playback) >= sample_count then end_playback(playback) end
		end
	end
	schedule_update(output, now_ms + (is_waiting_for_samples and FAST_UPDATE_INTERVAL_MS or UPDATE_INTERVAL_MS))
end

local function check_volume(volume)
	--: is(volume, Number)
	--: returns(Number)
	if not (volume >= 0 and volume <= 1) then error("a volume is from 0 to 1, not " .. volume) end
	return volume
end

function Playback:get_position_samples()
	--: returns(Number)
	return update_position(self)
end

function Playback:set_volume(volume)
	--: is(volume, Number)
	--: returns()
	self.volume = check_volume(volume)
end

function Playback:stop()
	--: returns()
	end_playback(self)
end

function MixedSoundOutput:play(sound, options)
	--: is(sound, sound_output.Sound); is(options, Optional(sound_output.PlaybackOptions))
	--: returns(Playback)
	local samples_per_second, start_sample, now_ms = sound.samples_per_second, options and options.start_sample or 0, self.options.event_loop.now_ms()
	if not STEREO_GAINS_BY_CHANNEL_COUNT[sound.channels] then error("a sound has 1, 2, 6 or 8 channels, not " .. sound.channels) end
	if not (samples_per_second >= 1 and samples_per_second <= 384000 and samples_per_second % 1 == 0) then error("a sound can't have " .. samples_per_second .. " samples a second") end
	if start_sample < 0 or start_sample % 1 ~= 0 then error("a sound can't begin at sample " .. start_sample) end
	local segments = {} --: is(segments, List(SoundSegment))
	local playback = setmetatable({ output = self, sound = sound, volume = check_volume(options and options.volume or 1), has_ended = false, error_message = nil, start_sample = start_sample, play_ms = now_ms,
		-- Without a stream, the sound was at clock_position at clock_start_ms, and hasn't started while that is nil. next_position: the first position in the sound that isn't in the stream yet.
		clock_position = start_sample, clock_start_ms = nil, max_reported_position = start_sample, next_position = start_sample,
		-- stream_end_position: where the sound ends in the stream, once all of it is written.
		is_in_stream = false, is_waiting_for_samples = false, segments = segments, stream_end_position = nil,
		buffer = self.options.memory.Floats(1), buffer_start = start_sample, buffer_sample_count = 0, filter_weights = nil }, Playback)
	--: is(playback.clock_start_ms, Optional(Number)); is(playback.error_message, Optional(String)); is(playback.stream_end_position, Optional(Number)); is(playback.filter_weights, Optional(Floats))
	self.playbacks[playback] = true
	local stream = self.stream
	if stream then
		if self.is_marked_complete then start_delay_measurement(self, stream) end
		join_stream(playback)
		-- The stream reports writable samples only after a write.
		write_samples(self)
	elseif self.error_message and now_ms - self.last_open_ms < RETRY_MS then playback.clock_start_ms = now_ms else open_stream(self) end
	schedule_update(self, now_ms + UPDATE_INTERVAL_MS)
	return playback
end

function MixedSoundOutput:set_master_volume(volume)
	--: is(volume, Number)
	--: returns()
	self.master_volume = check_volume(volume)
end

function MixedSoundOutput:set_kept_ready(is_kept_ready)
	--: is(is_kept_ready, Boolean)
	--: returns()
	self.is_kept_ready = is_kept_ready
	schedule_update(self, self.options.event_loop.now_ms())
end

function MixedSoundOutput:estimate_latency_ms()
	--: returns(Optional(Number))
	local stream, unreported_delay_ms = self.stream, self.unreported_delay_ms
	if not stream or not unreported_delay_ms or not stream.is_delay_complete() then return nil end
	return calculate_known_delay_ms(self, stream) + unreported_delay_ms
end

function MixedSoundOutput:close()
	--: returns()
	self.is_closed = true
	for playback in pairs(self.playbacks) do playback.has_ended = true end
	self.playbacks = {}
	self.options.event_loop.schedule(self.update, nil)
	local open_operation, stream, stream_subscription = self.open_operation, self.stream, self.stream_subscription
	if open_operation then open_operation.cancel() end
	if stream_subscription then stream_subscription.cancel() end
	self.stream = nil
	if stream then stream.close() end
end

--: extends(Playback, sound_output.Playback)
--: extends(MixedSoundOutput, sound_output.SoundOutput)

return function(options)
	--: is(options, Options)
	--: returns(sound_output.SoundOutput)
	local playbacks = {} --: is(playbacks, Map(Playback, Boolean))
	local self = setmetatable({ options = options, playbacks = playbacks, master_volume = 1, stream = nil, stream_subscription = nil, open_operation = nil, error_message = nil, last_open_ms = -RETRY_MS, idle_since_ms = 0, next_update_ms = nil, is_closed = false,
		-- written_samples: the length of the stream so far, including pending_samples.
		written_samples = 0, writable_samples = 0, pending_samples = nil,
		-- needs_test_silence: whether to write a block of silence to measure the delay. unreported_delay_ms: the result of the last measurement.
		is_kept_ready = false, is_marked_complete = false, needs_test_silence = false, delay_measurement = nil, unreported_delay_ms = nil,
		-- One function per output, because the event loop identifies a timer by its function.
		update = function() end }, MixedSoundOutput)
	--: is(self.stream, Optional(PlaybackStream)); is(self.stream_subscription, Optional(results.Operation)); is(self.open_operation, Optional(results.Operation)); is(self.error_message, Optional(String)); is(self.next_update_ms, Optional(Number)); is(self.pending_samples, Optional(PendingSamples)); is(self.delay_measurement, Optional(DelayMeasurement)); is(self.unreported_delay_ms, Optional(Number))
	function self.update() update(self) end
	return self
end
