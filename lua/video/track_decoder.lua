-- Decodes one track of the file that a sandboxed process has as its input file, frame by frame. video.sandboxed_video_decoder describes the
-- process.
local ffmpeg = require("c.ffmpeg")
local sandboxed_child = require("sandboxed_process.child")
local stream_codec_context = require("video.stream_codec_context")
local memories = require("bind.memory")
local sandbox_message = require("sandboxed_process.message")

--: DecoderLibraries = { ffmpeg = ffmpeg.Library }
--: DecoderPlatform = sandboxed_child.ModulePlatform(DecoderLibraries)

-- This is earlier than any timestamp in a file. Up to 2^53, a Number represents every integer exactly.
local EARLIEST_TIMESTAMP = -2 ^ 53 + 1
-- More threads aren't worth their memory: each one has a frame of its own.
local DECODER_THREADS = 4
-- A frame of 8192x8192 has this many pixels, which are 268 MB as RGBA.
local MAX_PIXELS = 2 ^ 26
-- One frame that can't be decoded is normal in a damaged file. This limit is for a decoder that has nothing left to read and never reports
-- the end.
local MAX_DRAIN_ATTEMPTS = 100

local M = {}

-- Skips the packets of the other tracks while reading, as far as the format supports that.
local function select_streams(f, format_context, stream_index, clock_stream_index)
	--: is(f, ffmpeg.Library)
	--: is(format_context, ffmpeg.AVFormatContext)
	--: is(stream_index, Number)
	--: is(clock_stream_index, Optional(Number))
	--: returns()
	for i = 0, f.AVFormatContext_nb_streams(format_context) - 1 do
		local stream = f.AVFormatContext_streams(format_context, i)
		if stream then f.AVStream_set_discard(stream, (i == stream_index or i == clock_stream_index) and f.AVDISCARD_DEFAULT or f.AVDISCARD_ALL) end
	end
end

-- What all functions of a process need. Errors are raised with FFmpeg's error text.
-- - `open_container` opens the file and examines its tracks. `open_container_without_stream_info` only knows what the header of the file
-- says.
-- - `get_known_timestamp` receives pts and dts and returns pts, or dts if pts is unknown.
-- - `read_packet_timestamps` returns pts, dts and the duration, which is at least 1.
-- - `read_message_number` returns the value of a function, or the fallback if it's too large for a sandbox message. A damaged file can
-- contain such values, and reading a value of more than 2^53 raises an error.
--: TrackOpener = {
--:   open_container = Function({}, { ffmpeg.AVFormatContext }),
--:   open_container_without_stream_info = Function({}, { ffmpeg.AVFormatContext }),
--:   read_file_bytes = Function({ Number, Number }, { String }),
--:   check = Function({ Optional(OneOf(Boolean, Number)), String, Optional(Number) }, {}),
--:   get_known_timestamp = Function({ Number, Number }, { Optional(Number) }),
--:   read_packet_timestamps = Function({ ffmpeg.AVPacket }, { Number, Number, Number }),
--:   read_message_number = Function({ Function({}, { Number }), Number }, { Number }),
--:   describe_error = Function({ String, Optional(Number) }, { String }),
--: }
-- Has to be called before the process enters the sandbox.
function M.create_track_opener(sys)
	--: is(sys, DecoderPlatform)
	--: returns(TrackOpener)
	local f, input_file = sys.libraries.ffmpeg, assert(sys.input_file, "there is no film")

	local function describe_error(error_label, error_number)
		--: is(error_label, String)
		--: is(error_number, Optional(Number))
		--: returns(String)
		if not error_number then return error_label end
		local message_bytes = sys.memory.Bytes(200)
		f.av_strerror(error_number, message_bytes)
		return error_label .. ": " .. (message_bytes:text(0, 200):match("^%Z*") or "")
	end
	local function check(has_succeeded, error_label, error_number)
		--: is(has_succeeded, Optional(OneOf(Boolean, Number)))
		--: is(error_label, String)
		--: is(error_number, Optional(Number))
		--: returns()
		if not has_succeeded then error(describe_error(error_label, error_number), 0) end
	end

	local function open_container_without_stream_info()
		--: returns(ffmpeg.AVFormatContext)
		input_file.rewind()
		local has_succeeded, format_context, error_number = f.avformat_open_input("fd:")
		if not has_succeeded or not format_context then error(describe_error("this file can't be read", error_number), 0) end
		return format_context
	end

	local function open_container()
		--: returns(ffmpeg.AVFormatContext)
		local format_context = open_container_without_stream_info()
		local has_stream_info, error_number = f.avformat_find_stream_info(format_context)
		check(has_stream_info, "its content can't be recognized", error_number)
		return format_context
	end

	-- Returns fewer bytes if the file ends before that.
	local function read_file_bytes(position, byte_count)
		--: is(position, Number)
		--: is(byte_count, Number)
		--: returns(String)
		local parts, part_bytes = {}, sys.memory.Bytes(math.min(byte_count, 2 ^ 16))
		--: is(parts, List(String))
		while byte_count > 0 and position >= 0 and position < 2 ^ 53 do
			local read_count = input_file.read(position, part_bytes:subarray(0, math.min(byte_count, part_bytes:size())))
			if not read_count then error("the file can't be read", 0) end
			if read_count == 0 then break end
			parts[#parts + 1] = part_bytes:text(0, read_count)
			position, byte_count = position + read_count, byte_count - read_count
		end
		return table.concat(parts)
	end

	local function read_message_number(read_value, fallback)
		--: is(read_value, Function({}, { Number }))
		--: is(fallback, Number)
		--: returns(Number)
		local has_succeeded, value = pcall(read_value)
		if not has_succeeded then value = nil end
		return value and math.abs(value) <= sandbox_message.MAX_INTEGER and value or fallback
	end

	local function get_known_timestamp(pts, dts)
		--: is(pts, Number)
		--: is(dts, Number)
		--: returns(Optional(Number))
		if pts ~= f.AV_NOPTS_VALUE then return pts end
		return dts ~= f.AV_NOPTS_VALUE and dts or nil
	end

	local function read_packet_timestamps(packet)
		--: is(packet, ffmpeg.AVPacket)
		--: returns(Number, Number, Number)
		local UNKNOWN = f.AV_NOPTS_VALUE
		return read_message_number(function() return f.AVPacket_pts(packet) end, UNKNOWN), read_message_number(function() return f.AVPacket_dts(packet) end, UNKNOWN),
			math.max(1, read_message_number(function() return f.AVPacket_duration(packet) end, 1))
	end

	return { open_container = open_container, open_container_without_stream_info = open_container_without_stream_info, read_file_bytes = read_file_bytes, check = check, 
		get_known_timestamp = get_known_timestamp, read_packet_timestamps = read_packet_timestamps, read_message_number = read_message_number, describe_error = describe_error }
end

local TrackDecoder = {}
TrackDecoder.__index = TrackDecoder

-- Records a problem that doesn't stop the decoding. `error_number` is the one of FFmpeg, or nil.
function TrackDecoder:record_problem(error_label, error_number, timestamp)
	--: is(error_label, String)
	--: is(error_number, Optional(Number))
	--: is(timestamp, Optional(Number))
	--: returns()
	self.problem_count = self.problem_count + 1
	self.last_error_message, self.last_problem_timestamp = self.opener.describe_error(error_label, error_number), timestamp
end

-- Returns the time at which the frame is shown, or nil. AVI only states when packets are decoded (dts), and FFmpeg uses that time for some
-- frames. It assigns the dts of the packet after which the frame came out, which is too late by the number of frames that the decoder holds
-- back. FFmpeg's best_effort_timestamp depends on what was decoded before, and so on the position of the last seek.
function TrackDecoder:get_frame_timestamp(frame)
	--: is(frame, ffmpeg.AVFrame)
	--: returns(Optional(Number))
	local f = self.ffmpeg
	local UNKNOWN = f.AV_NOPTS_VALUE
	local pts, dts = self.opener.read_message_number(function() return f.AVFrame_pts(frame) end, UNKNOWN), self.opener.read_message_number(function() return f.AVFrame_pkt_dts(frame) end, UNKNOWN)
	local first_dts_values = self.first_dts_values
	if #first_dts_values == 0 or dts == f.AV_NOPTS_VALUE then return self.opener.get_known_timestamp(pts, dts) end
	if not self.decoder_delay_ticks then
		-- These are the packets that were read before the frame came out. They are counted because the timestamps of the first ones can
		-- have gaps.
		local earlier_packet_count = 0
		for _, earlier_dts in ipairs(first_dts_values) do
			if earlier_dts <= dts then earlier_packet_count = earlier_packet_count + 1 end
		end
		self.decoder_delay_ticks = math.max(0, earlier_packet_count - 1) * self.first_packet_duration
	end
	return dts - self.decoder_delay_ticks
end

-- Returns the duration that the file states for the frame, or 0.
function TrackDecoder:get_frame_duration(frame)
	--: is(frame, ffmpeg.AVFrame)
	--: returns(Number)
	local f = self.ffmpeg
	return math.max(0, self.opener.read_message_number(function() return f.AVFrame_duration(frame) end, 0))
end

-- Reads a packet and sends it to the decoder if it belongs to this track.
local function send_next_packet(self)
	--: is(self, TrackDecoder)
	--: returns()
	local f = self.ffmpeg
	local packet = self.packet
	local has_packet, error_number = f.av_read_frame(self.format_context, packet)
	if not has_packet then
		if error_number ~= f.AVERROR_EOF then self:record_problem("the rest of the file can't be read", error_number, self.last_packet_timestamp) end
		self.is_draining = true
		f.avcodec_send_packet(self.codec_context, nil)
		return
	end
	if f.AVPacket_stream_index(packet) == self.stream_index then
		local pts, dts, duration = self.opener.read_packet_timestamps(packet)
		local timestamp = self.opener.get_known_timestamp(pts, dts)
		if not self.has_read_packet then
			self.has_read_packet = true
			self.has_only_dts = pts == f.AV_NOPTS_VALUE
			self.first_packet_duration = duration
		end
		if self.has_only_dts and not self.decoder_delay_ticks then self.first_dts_values[#self.first_dts_values + 1] = timestamp end
		-- MPEG program streams only state the timestamps of packets that have a position in the file, and Ogg only the one of the last
		-- packet in a page. FFmpeg counts the others from there. After a seek, the count is wrong at first, because it starts at the target
		-- of the seek and at the rest of a packet that began before it.
		if self.are_timestamps_unreliable then
			local position = f.AVPacket_pos(packet)
			self.first_packet_position = self.first_packet_position or position
			if position >= 0 and position ~= self.first_packet_position then self.are_timestamps_unreliable = false end
		end
		if self.is_waiting_for_key_frame and not self.are_timestamps_unreliable and f.AVPacket_flags(packet) % (2 * f.AV_PKT_FLAG_KEY) >= f.AV_PKT_FLAG_KEY then
			self.is_waiting_for_key_frame, self.key_frame_timestamp = false, timestamp
			self.is_key_frame_timestamp_unknown = timestamp == nil
		end
		if not self.is_waiting_for_key_frame then
			local has_succeeded
			has_succeeded, error_number = f.avcodec_send_packet(self.codec_context, packet)
			-- After a seek into the middle of a packet, an error is expected.
			if not has_succeeded and not self.is_first_packet_after_seek then self:record_problem("something can't be decoded", error_number, timestamp) end
			self.last_packet_timestamp, self.is_first_packet_after_seek = timestamp, false
		end
	end
	f.av_packet_unref(packet)
end

-- Returns the next frame, or nil if there is none yet. This reads at most one packet, so that the caller can check the time in between.
-- After the last frame, `has_reached_end` is true.
function TrackDecoder:read_next_frame()
	--: returns(Optional(ffmpeg.AVFrame))
	local f = self.ffmpeg
	if self.has_reached_end then return nil end
	local frame = self.spare_frame
	if not frame then
		frame = f.av_frame_alloc()
		if not frame then error("there isn't enough memory", 0) end
		self.spare_frame = frame
	end
	local has_succeeded, error_number = f.avcodec_receive_frame(self.codec_context, frame)
	if has_succeeded then
		self.spare_frame = nil
		return frame
	elseif error_number == f.AVERROR_EOF then
		self.has_reached_end = true
		return nil
	elseif error_number ~= -f.EAGAIN then
		self:record_problem("something can't be decoded", error_number, self.last_packet_timestamp)
	end
	if self.is_draining then
		self.drain_attempt_count = self.drain_attempt_count + 1
		if self.drain_attempt_count > MAX_DRAIN_ATTEMPTS or error_number == -f.EAGAIN then self.has_reached_end = true end
		return nil
	end
	send_next_packet(self)
	return nil
end

local function reset_decoder(self)
	--: is(self, TrackDecoder)
	--: returns()
	local f = self.ffmpeg
	f.avcodec_flush_buffers(self.codec_context)
	self.has_reached_end, self.is_draining, self.drain_attempt_count = false, false, 0
	self.key_frame_timestamp, self.is_key_frame_timestamp_unknown, self.last_packet_timestamp = nil, false, nil
end

-- Continues at a key frame at or before this time, if the file is correct. Returns whether the seek succeeded. `key_frame_timestamp` is the
-- time of that frame, as soon as it's known.
function TrackDecoder:seek_to_key_frame(timestamp)
	--: is(timestamp, Number)
	--: returns(Boolean)
	local f = self.ffmpeg
	if not (f.avformat_seek_file(self.format_context, self.clock_stream_index or self.stream_index, EARLIEST_TIMESTAMP, timestamp, timestamp, 0)) then return false end
	reset_decoder(self)
	self.is_first_packet_after_seek = true
	self.is_waiting_for_key_frame, self.are_timestamps_unreliable, self.first_packet_position = true, self.has_sparse_timestamps, nil
	return true
end

-- Continues at the first frame. This opens the file again, because not every format finds its start again by seeking.
function TrackDecoder:restart()
	--: returns()
	local f = self.ffmpeg
	f.avformat_close_input(self.format_context)
	local format_context = self.opener.open_container()
	if self.stream_index >= f.AVFormatContext_nb_streams(format_context) then error("the film has changed", 0) end
	self.format_context = format_context
	select_streams(f, format_context, self.stream_index, self.clock_stream_index)
	reset_decoder(self)
	self.is_waiting_for_key_frame, self.are_timestamps_unreliable = false, false
end

-- From now on, the format context belongs to the track decoder. `clock_stream_index` is another track whose packets are read too and whose
-- timestamps are used for seeking, or nil.
function M.create_track_decoder(sys, opener, format_context, stream_index, clock_stream_index)
	--: is(sys, DecoderPlatform)
	--: is(opener, TrackOpener)
	--: is(format_context, ffmpeg.AVFormatContext)
	--: is(stream_index, Number)
	--: is(clock_stream_index, Optional(Number))
	--: returns(TrackDecoder)
	local f, check = sys.libraries.ffmpeg, opener.check
	local stream = f.AVFormatContext_streams(format_context, stream_index)
	local codec_parameters = stream and f.AVStream_codecpar(stream)
	if not stream or not codec_parameters then error("there is no such track", 0) end
	local codec_context, codec = stream_codec_context.create_codec_context_from_parameters(f, codec_parameters, check)
	local time_base_numerator, time_base_denominator = f.AVStream_time_base_num(stream), f.AVStream_time_base_den(stream)
	if time_base_numerator <= 0 or time_base_denominator <= 0 then error("its time unit is invalid", 0) end
	f.AVCodecContext_set_thread_count(codec_context, DECODER_THREADS)
	f.AVCodecContext_set_max_pixels(codec_context, MAX_PIXELS)
	f.AVCodecContext_pkt_timebase_set_num(codec_context, time_base_numerator)
	f.AVCodecContext_pkt_timebase_set_den(codec_context, time_base_denominator)
	local is_open, error_number = f.avcodec_open2(codec_context, codec)
	check(is_open, "it can't be decoded", error_number)
	select_streams(f, format_context, stream_index, clock_stream_index)
	local packet = f.av_packet_alloc()
	if not packet then error("there isn't enough memory", 0) end
	local first_dts_values, format_name = {}, f.AVFormatContext_iformat_name(format_context)
	--: is(first_dts_values, List(Number))
	-- `is_waiting_for_key_frame`: frames before the next key frame can't be decoded. `is_draining`: the decoder has received all packets.
	-- `has_only_dts`: the file only states when packets are decoded, not when frames are shown. In that case, `first_dts_values` are the
	-- first of these times and `decoder_delay_ticks` is how much later the frames come out. `are_timestamps_unreliable`: the timestamps
	-- after a seek aren't correct yet, which only happens in formats with `has_sparse_timestamps`. `first_packet_position` is the position
	-- of the first packet after a seek.
	return setmetatable({ ffmpeg = f, opener = opener, format_context = format_context, stream_index = stream_index, clock_stream_index = clock_stream_index, codec_context = codec_context, packet = packet, spare_frame = nil, time_base_numerator = time_base_numerator, time_base_denominator = time_base_denominator,
		has_reached_end = false, is_draining = false, drain_attempt_count = 0, is_waiting_for_key_frame = false, key_frame_timestamp = nil, is_key_frame_timestamp_unknown = false, last_packet_timestamp = nil,
		has_read_packet = false, has_only_dts = false, first_dts_values = first_dts_values, first_packet_duration = 1, decoder_delay_ticks = nil, are_timestamps_unreliable = false, first_packet_position = nil, is_first_packet_after_seek = false,
		has_sparse_timestamps = format_name == "mpeg" or format_name == "ogg",
		problem_count = 0, last_error_message = "", last_problem_timestamp = nil }, TrackDecoder)
end

return M
