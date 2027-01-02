-- Decodes images with FFmpeg. Runs in a sandboxed process, which image.image_reader starts. The image reader must check everything that
-- comes from here, because a broken file can have taken over this process.
--
-- All pixels are as stored: not rotated, and with the colors of the file, not premultiplied. The image reader does the rest, because Lua
-- is slow in the sandbox (docs/media.md, "Images").
--
-- Requests are texts with numbers. Results are written to the shared memory:
--
--   "read_info" MAX_WIDTH, MAX_HEIGHT, HAS_MINIMAL_LIBRARY -> INFO_BYTES, PROFILE_BYTES, MISSING_LIBRARY_CODE
--     Opens the image. Writes texts, each followed by a zero byte, which image.image_reader parses, and then the ICC profile.
--     MAX_WIDTH, MAX_HEIGHT: The size that is needed, or 0 if it isn't known. The image may be decoded at a smaller size then.
--     HAS_MINIMAL_LIBRARY: 1 if this process has the minimal FFmpeg.
--     MISSING_LIBRARY_CODE: 1 if the minimal FFmpeg doesn't support the format, or 2 if it doesn't support the codec. Nothing is written
--     then.
--   "select_part" FRAME_NUMBER, X, Y, WIDTH, HEIGHT, OUTPUT_WIDTH, OUTPUT_HEIGHT, FLAGS
--     Selects what "read_rows" returns. The rectangle is in pixels of the full size, even if the image was decoded at a smaller size.
--     FLAGS: The sum of 1 to keep the stored colors, 2 to average the pixels that each new one covers, and 4 for 16 bits per channel.
--   "read_rows" FIRST_ROW, ROW_COUNT, IS_ALPHA -> BYTE_COUNT
--     Writes blue, green, red and alpha of each pixel, or with 16 bits per channel red, green, blue and alpha, little-endian.
--     IS_ALPHA: 1 to only write the alpha, from the separate alpha image.
local ffmpeg = require("c.ffmpeg")
local heif_properties = require("image.heif_properties")
local memories = require("bind.memory")
local sandbox_child = require("sandboxed_process.child")
local stream_codec_context = require("video.stream_codec_context")
local video_track = require("video.track_decoder")

-- The limit for a single allocation by FFmpeg, which is also the maximum of an int.
local MAX_ALLOCATION_BYTES = 2 ^ 31 - 1
-- FFmpeg has lower limits for most formats: see docs/media.md.
local MAX_PIXELS = 2 ^ 29
local THREADS = 4
-- How many rows around the requested ones are converted as well, because the color of a pixel can depend on its neighbors.
local NEIGHBOR_ROWS = 16
-- MAX_TILES: With tiles of 256 x 256 pixels, this is enough for an image with MAX_PIXELS.
local MAX_FRAMES, MAX_PROFILE_BYTES, MAX_TILES = 2 ^ 20, 2 ^ 24, 2 ^ 16
-- MAX_TILE_DECODERS: How many tiles are decoded at the same time. THREADS_PER_TILE: FFmpeg needs 2 to decode a tile while the next one
-- starts.
local MAX_TILE_DECODERS, THREADS_PER_TILE = 4, 2
-- How much of the previous frames of an animation is kept. Frames are requested in advance, so another part of an earlier frame can still
-- be needed, but decoding only goes forward.
local MAX_PAST_FRAME_BYTES = 2 ^ 25
-- By the names of the demuxers in FFmpeg.
local ANIMATED_FORMATS = { gif = true, apng = true, webp_anim = true }

-- Returns whether the curve is so similar to the one of sRGB that browsers don't convert it either.
local function is_close_to_srgb_curve(f, transfer_characteristics)
	--: is(f, ffmpeg.Library)
	--: returns(Boolean)
	return transfer_characteristics == f.AVCOL_TRC_UNSPECIFIED or transfer_characteristics == f.AVCOL_TRC_BT709 or transfer_characteristics == f.AVCOL_TRC_SMPTE170M or transfer_characteristics == f.AVCOL_TRC_BT2020_10
		or transfer_characteristics == f.AVCOL_TRC_BT2020_12 or transfer_characteristics == f.AVCOL_TRC_IEC61966_2_1 or transfer_characteristics == f.AVCOL_TRC_GAMMA22
end

return function(sys)
	--: is(sys, video_track.DecoderPlatform)
	--: returns(sandbox_child.PrepareRequestHandler)
	local f, memory = sys.libraries.ffmpeg, sys.memory

	return function()
		local opener = video_track.create_track_opener(sys)
		local check_result = opener.check
		f.av_log_set_level(f.AV_LOG_QUIET)
		f.av_max_alloc(MAX_ALLOCATION_BYTES)

		-- Decodes the frames of one track in order.
		--   frame, frame_number: The current frame and its number from 0, or -1 before the first one. halving_count: How often the size is
		--   halved while decoding.
		--   past_frames: The earlier frames that are still in memory, the oldest first.
		--   profile, matrix: The ICC profile and the display matrix of an image made of tiles. Such an image has no contexts, only a frame.
		--: PastFrame = { frame_number = Number, frame = ffmpeg.AVFrame, byte_count = Number }
		--: ImageTrackDecoder = { past_frames = List(PastFrame), track_index = Number, format_context = Optional(ffmpeg.AVFormatContext), codec_context = Optional(ffmpeg.AVCodecContext), frame = Optional(ffmpeg.AVFrame), frame_number = Number, halving_count = Number, has_read_all = Boolean, properties = Optional(heif_properties.HeifImageProperties), profile = Optional(memories.Bytes), matrix = Optional(memories.Bytes) }
		-- track_indices: The track of each tile, in the order in which they are drawn. tile_x, tile_y: Where each tile goes in the
		-- displayed image. Can be negative.
		-- background_rgba: From 0 to 255. colors_by_track: What the file says about the colors of the tiles.
		-- display_warning: What can't be shown, or nil.
		--: TileLayout = { track_indices = List(Number), tile_x = List(Number), tile_y = List(Number), width = Number, height = Number, background_rgba = List(Number), colors_by_track = Map(Number, heif_properties.HeifColors), display_warning = Optional(String), profile = Optional(memories.Bytes), matrix = Optional(memories.Bytes) }
		-- properties: The HEIF properties of the image, or nil for other formats.
		--: DecodedImageSource = { track_index = Number, tile_layout = Optional(TileLayout), properties = Optional(heif_properties.HeifImageProperties) }

		local function allocate_packet()
			--: returns(ffmpeg.AVPacket)
			local packet = f.av_packet_alloc()
			if not packet then error("there isn't enough memory", 0) end
			return packet
		end

		local function allocate_frame()
			--: returns(ffmpeg.AVFrame)
			local frame = f.av_frame_alloc()
			if not frame then error("there isn't enough memory", 0) end
			return frame
		end

		-- is_strict: Fail if something seems to be damaged. Otherwise FFmpeg decodes as much as possible.
		local function open_codec_context(format_context, track_index, halving_count, is_strict, thread_count)
			--: is(format_context, ffmpeg.AVFormatContext)
			--: is(track_index, Number)
			--: is(halving_count, Number)
			--: is(is_strict, Boolean)
			--: is(thread_count, Number)
			--: returns(ffmpeg.AVCodecContext)
			local stream = track_index < f.AVFormatContext_nb_streams(format_context) and f.AVFormatContext_streams(format_context, track_index)
			local codec_parameters = stream and f.AVStream_codecpar(stream)
			if not stream or not codec_parameters then error("the file has changed", 0) end
			local context, codec = stream_codec_context.create_codec_context_from_parameters(f, codec_parameters, check_result)
			f.AVCodecContext_set_thread_count(context, thread_count)
			f.AVCodecContext_set_max_pixels(context, MAX_PIXELS)
			f.AVCodecContext_set_lowres(context, halving_count)
			if is_strict then f.AVCodecContext_set_err_recognition(context, f.AV_EF_CRCCHECK + f.AV_EF_EXPLODE) end
			local is_open, reason = f.avcodec_open2(context, codec)
			check_result(is_open, "it can't be decoded", reason)
			return context
		end

		-- FFmpeg uses the color information in the encoded data. But in HEIF, the property "colr" takes precedence.
		local function set_frame_colors(frame, colors)
			--: is(frame, ffmpeg.AVFrame)
			--: is(colors, Optional(heif_properties.HeifColors))
			--: returns()
			if not colors then return end
			f.AVFrame_set_color_range(frame, colors.is_full_range and f.AVCOL_RANGE_JPEG or f.AVCOL_RANGE_MPEG)
			-- 2 means unspecified, and FFmpeg refuses unknown numbers. In both cases, keep what the encoded data says.
			if colors.primaries ~= 2 then pcall(function() f.AVFrame_set_color_primaries(frame, colors.primaries) end) end
			if colors.transfer_characteristics ~= 2 then pcall(function() f.AVFrame_set_color_trc(frame, colors.transfer_characteristics) end) end
			if colors.matrix ~= 2 then pcall(function() f.AVFrame_set_colorspace(frame, colors.matrix) end) end
		end

		-- Crops the frame to the part that is displayed.
		local function crop_frame(frame, image_properties)
			--: is(frame, ffmpeg.AVFrame)
			--: is(image_properties, heif_properties.HeifImageProperties)
			--: returns()
			if image_properties.left + image_properties.top + image_properties.right + image_properties.bottom == 0 then return end
			f.AVFrame_set_crop_left(frame, image_properties.left)
			f.AVFrame_set_crop_top(frame, image_properties.top)
			f.AVFrame_set_crop_right(frame, image_properties.right)
			f.AVFrame_set_crop_bottom(frame, image_properties.bottom)
			local ok, reason = f.av_frame_apply_cropping(frame, f.AV_FRAME_CROP_UNALIGNED)
			check_result(ok, "its crop area is invalid", reason)
		end

		local function create_track_decoder(source, halving_count, is_strict)
			--: is(is_strict, Boolean)
			--: is(source, DecodedImageSource)
			--: is(halving_count, Number)
			--: returns(ImageTrackDecoder)
			local film, track = opener.open_container_without_stream_info(), source.track_index
			local context = open_codec_context(film, track, halving_count, is_strict, THREADS)
			local past = {} --: is(past, List(PastFrame))
			local decoder = { past_frames = past, track_index = track, format_context = film, codec_context = context, frame = nil, frame_number = -1, halving_count = halving_count, has_read_all = false,
				properties = source.properties, profile = nil, matrix = nil }
			--: is(decoder, ImageTrackDecoder)
			return decoder
		end

		local function close_decoder(decoder)
			--: is(decoder, ImageTrackDecoder)
			--: returns()
			local format_context, codec_context, frame = decoder.format_context, decoder.codec_context, decoder.frame
			if format_context then f.avformat_close_input(format_context) end
			if codec_context then f.avcodec_free_context(codec_context) end
			if frame then f.av_frame_free(frame) end
			for _, past_frame in ipairs(decoder.past_frames) do f.av_frame_free(past_frame.frame) end
		end

		local decoding_problem = nil
		--: is(decoding_problem, Optional(String))
		-- Decodes the next frame. Returns false if there is none.
		local function decode_next_frame(decoder)
			--: is(decoder, ImageTrackDecoder)
			--: returns(Boolean)
			local format_context, codec_context = decoder.format_context, decoder.codec_context
			if not format_context or not codec_context then return false end
			local frame = decoder.frame or allocate_frame()
			decoder.frame = frame
			f.av_frame_unref(frame)
			while true do
				local ok, reason = f.avcodec_receive_frame(codec_context, frame)
				if ok then
					decoder.frame_number = decoder.frame_number + 1
					local image_properties = decoder.properties
					if image_properties then
						set_frame_colors(frame, image_properties.heif_colors)
						crop_frame(frame, image_properties)
					end
					return true
				end
				if reason ~= -f.EAGAIN and reason ~= f.AVERROR_EOF then decoding_problem = opener.describe_error("it can't be decoded", reason) end
				if decoder.has_read_all then return false end
				local packet = allocate_packet()
				local has_packet
				has_packet, reason = f.av_read_frame(format_context, packet)
				if not has_packet then
					if reason ~= f.AVERROR_EOF then decoding_problem = opener.describe_error("the rest of the file can't be read", reason) end
					decoder.has_read_all = true
					f.avcodec_send_packet(codec_context, nil)
				elseif f.AVPacket_stream_index(packet) == decoder.track_index then
					ok, reason = f.avcodec_send_packet(codec_context, packet)
					if not ok then decoding_problem = opener.describe_error("it can't be decoded", reason) end
				else
					-- The packet belongs to another track.
				end
				f.av_packet_free(packet)
			end
		end

		-- Opening --------------------------------------------------------------

		-- alpha: The separate image that contains the alpha, or nil. width, height: The full size, even if the image is decoded at a
		-- smaller size.
		--: OpenedImageFile = { source = DecodedImageSource, alpha = Optional(DecodedImageSource), width = Number, height = Number, format = String }
		local opened_file, image_decoder, alpha_decoder = nil, nil, nil
		--: is(opened_file, Optional(OpenedImageFile))
		--: is(image_decoder, Optional(ImageTrackDecoder))
		--: is(alpha_decoder, Optional(ImageTrackDecoder))

		local function get_track_pixel_count(format_context, track_index)
			--: is(format_context, ffmpeg.AVFormatContext)
			--: is(track_index, Number)
			--: returns(Number)
			local stream = f.AVFormatContext_streams(format_context, track_index)
			local codec_parameters = stream and f.AVStream_codecpar(stream)
			if not codec_parameters or f.AVCodecParameters_codec_type(codec_parameters) ~= f.AVMEDIA_TYPE_VIDEO then return -1 end
			return f.AVCodecParameters_width(codec_parameters) * f.AVCodecParameters_height(codec_parameters)
		end

		-- Reads how the image is composed of tiles.
		local function read_tile_layout(group, find_item_properties)
			--: is(group, ffmpeg.AVStreamGroup)
			--: is(find_item_properties, Optional(Function({ Number }, { Optional(heif_properties.HeifImageProperties) })))
			--: returns(TileLayout)
			local tile_layout = { track_indices = {}, tile_x = {}, tile_y = {}, width = f.AVStreamGroup_params_tile_grid_width(group) or 0,
				height = f.AVStreamGroup_params_tile_grid_height(group) or 0, background_rgba = {}, colors_by_track = {}, display_warning = nil, profile = nil, matrix = nil }
			--: is(tile_layout, TileLayout)
			if tile_layout.width < 1 or tile_layout.height < 1 or tile_layout.width * tile_layout.height > MAX_PIXELS then error("pictures of this size aren't supported", 0) end
			local left, top = f.AVStreamGroup_params_tile_grid_horizontal_offset(group) or 0, f.AVStreamGroup_params_tile_grid_vertical_offset(group) or 0
			for i = 0, math.min(f.AVStreamGroup_params_tile_grid_nb_tiles(group) or 0, MAX_TILES) - 1 do
				local entry_index = f.AVStreamGroup_params_tile_grid_offsets_idx(group, i) or 0
				if entry_index >= f.AVStreamGroup_nb_entries(group) then error("a tile is missing", 0) end
				if f.AVStreamGroup_entries_type(group, entry_index) ~= f.AV_STREAM_GROUP_ENTRY_STREAM then error("nested tiles aren't supported", 0) end
				local stream = f.AVStreamGroup_entries_stream(group, entry_index)
				local track_index = stream and f.AVStream_index(stream) or -1
				tile_layout.track_indices[i + 1] = track_index
				local item_properties = stream and find_item_properties and not tile_layout.colors_by_track[track_index] and find_item_properties(f.AVStream_id(stream))
				if item_properties then tile_layout.colors_by_track[track_index] = item_properties.heif_colors end
				local x, y = f.AVStreamGroup_params_tile_grid_offsets_horizontal(group, i) or 0, f.AVStreamGroup_params_tile_grid_offsets_vertical(group, i) or 0
				-- FFmpeg 9.1 reads signed 16-bit offsets as unsigned (read_image_iovl in libavformat/mov.c). As positive numbers, they are
				-- outside of any image that isn't larger than 2^15.
				if x >= 2 ^ 15 and x < 2 ^ 16 and tile_layout.width <= 2 ^ 15 then x = x - 2 ^ 16 end
				if y >= 2 ^ 15 and y < 2 ^ 16 and tile_layout.height <= 2 ^ 15 then y = y - 2 ^ 16 end
				tile_layout.tile_x[i + 1], tile_layout.tile_y[i + 1] = x - left, y - top
			end
			for i = 0, 3 do tile_layout.background_rgba[i + 1] = f.AVStreamGroup_params_tile_grid_background(group, i) or 0 end
			for i = 0, f.AVStreamGroup_nb_coded_side_data(group) - 1 do
				local data_type = f.AVStreamGroup_coded_side_data_type(group, i)
				if data_type == f.AV_PKT_DATA_ICC_PROFILE then tile_layout.profile = f.AVStreamGroup_coded_side_data_data(group, i) end
				if data_type == f.AV_PKT_DATA_DISPLAYMATRIX then tile_layout.matrix = f.AVStreamGroup_coded_side_data_data(group, i) end
			end
			return tile_layout
		end

		local function choose_image(format_context)
			--: is(format_context, ffmpeg.AVFormatContext)
			--: returns(DecodedImageSource, Optional(DecodedImageSource), String)
			local format, track_count = f.AVFormatContext_iformat_name(format_context) or "", f.AVFormatContext_nb_streams(format_context)
			local track_index = f.av_find_best_stream(format_context, f.AVMEDIA_TYPE_VIDEO, -1, -1, 0)
			if not track_index then error("it contains no picture", 0) end
			-- An icon contains the same image in several sizes. Use the largest.
			if format == "ico" then
				for i = 0, track_count - 1 do
					if get_track_pixel_count(format_context, i) > get_track_pixel_count(format_context, track_index) then track_index = i end
				end
			end
			-- Returns the track index of this entry of the group, or nil and the index of the inner group.
			local function find_group_entry(group, entry_index)
				--: is(group, ffmpeg.AVStreamGroup)
				--: is(entry_index, Number)
				--: returns(Optional(Number), Optional(Number))
				if entry_index >= f.AVStreamGroup_nb_entries(group) then return nil, nil end
				if f.AVStreamGroup_entries_type(group, entry_index) == f.AV_STREAM_GROUP_ENTRY_STREAM then
					local stream = f.AVStreamGroup_entries_stream(group, entry_index)
					return stream and f.AVStream_index(stream), nil
				end
				local inner = f.AVStreamGroup_entries_stream_group(group, entry_index)
				return nil, inner and f.AVStreamGroup_index(inner)
			end
			-- The primary image can be a group of tiles. If no group is marked as the default, use the one that contains the found track,
			-- if any.
			local tile_group_index, group_count, found_stream = nil, f.AVFormatContext_nb_stream_groups(format_context), f.AVFormatContext_streams(format_context, track_index)
			--: is(tile_group_index, Optional(Number))
			local is_default_track = found_stream and f.AVStream_disposition(found_stream) % (2 * f.AV_DISPOSITION_DEFAULT) >= f.AV_DISPOSITION_DEFAULT
			for i = 0, group_count - 1 do
				local group = f.AVFormatContext_stream_groups(format_context, i)
				if group and f.AVStreamGroup_type(group) == f.AV_STREAM_GROUP_PARAMS_TILE_GRID then
					if f.AVStreamGroup_disposition(group) % (2 * f.AV_DISPOSITION_DEFAULT) >= f.AV_DISPOSITION_DEFAULT then
						tile_group_index = i
						break
					end
					for k = 0, f.AVStreamGroup_nb_entries(group) - 1 do
						if not is_default_track and find_group_entry(group, k) == track_index then tile_group_index = tile_group_index or i end
					end
				end
			end
			-- In FFmpeg, the ID of a track or group is the ID of its item (mov_read_infe and mov_parse_tiles in libavformat/mov.c).
			local find_item_properties = format:find("mov", 1, true) and heif_properties.create_property_finder(opener.read_file_bytes) or nil
			local function create_source(source_track_index, source_group_index)
				--: is(source_track_index, Optional(Number))
				--: is(source_group_index, Optional(Number))
				--: returns(DecodedImageSource)
				local group = source_group_index and f.AVFormatContext_stream_groups(format_context, source_group_index)
				local stream = source_track_index and f.AVFormatContext_streams(format_context, source_track_index)
				local item_id = group and f.AVStreamGroup_id(group) or stream and f.AVStream_id(stream)
				local properties = find_item_properties and item_id and find_item_properties(item_id) or nil
				if not group then return { track_index = source_track_index or -1, tile_layout = nil, properties = properties } end
				if f.AVStreamGroup_type(group) ~= f.AV_STREAM_GROUP_PARAMS_TILE_GRID then error("this way of combining pictures isn't supported", 0) end
				return { track_index = -1, tile_layout = read_tile_layout(group, find_item_properties), properties = properties }
			end
			local alpha_source = nil
			--: is(alpha_source, Optional(DecodedImageSource))
			for i = 0, group_count - 1 do
				local group = f.AVFormatContext_stream_groups(format_context, i)
				if group and f.AVStreamGroup_type(group) == f.AV_STREAM_GROUP_PARAMS_ALPHA then
					local base_track_index, base_group_index = find_group_entry(group, 0)
					if tile_group_index and base_group_index == tile_group_index or not tile_group_index and base_track_index == track_index then alpha_source = create_source(find_group_entry(group, 1)) end
				end
			end
			local source = create_source(track_index, tile_group_index)
			local tile_layout = source.tile_layout
			for i = 0, tile_layout and group_count - 1 or -1 do
				local group = f.AVFormatContext_stream_groups(format_context, i)
				if tile_layout and group and f.AVStreamGroup_type(group) == f.AV_STREAM_GROUP_PARAMS_ALPHA then
					local transparent_track_index = find_group_entry(group, 0)
					for _, tile_track in ipairs(tile_layout.track_indices) do
						if tile_track == transparent_track_index then tile_layout.display_warning = "some of its parts are transparent, but are shown as opaque" end
					end
				end
			end
			local image_properties, alpha_properties = source.properties, alpha_source and alpha_source.properties
			-- The alpha image has the size of the stored image. So crop it in the same way, even if only the image itself has this
			-- property.
			if image_properties and alpha_properties and alpha_properties.left + alpha_properties.top + alpha_properties.right + alpha_properties.bottom == 0 then
				alpha_properties.left, alpha_properties.top, alpha_properties.right, alpha_properties.bottom = image_properties.left, image_properties.top, image_properties.right, image_properties.bottom
			end
			return source, alpha_source, format
		end

		-- Reads the size from the header, without decoding the image. For formats that can be decoded at a smaller size.
		local function read_coded_size(track_index)
			--: is(track_index, Number)
			--: returns(Number, Number)
			local decoder = create_track_decoder({ track_index = track_index, tile_layout = nil, properties = nil }, 0, false)
			local context = assert(decoder.codec_context)
			f.AVCodecContext_set_skip_frame(context, f.AVDISCARD_ALL)
			decode_next_frame(decoder)
			local w, h = f.AVCodecContext_coded_width(context), f.AVCodecContext_coded_height(context)
			close_decoder(decoder)
			return w, h
		end

		-- Returns the duration of each frame in seconds, as texts.
		local function read_frame_durations(track_index)
			--: is(track_index, Number)
			--: returns(List(String))
			local format_context, durations = opener.open_container_without_stream_info(), {}
			--: is(durations, List(String))
			local stream = f.AVFormatContext_streams(format_context, track_index)
			local time_base_seconds = stream and f.AVStream_time_base_num(stream) / math.max(1, f.AVStream_time_base_den(stream)) or 0
			local packet = allocate_packet()
			while (f.av_read_frame(format_context, packet)) and #durations < MAX_FRAMES do
				if f.AVPacket_stream_index(packet) == track_index then
					local _, _, duration = opener.read_packet_timestamps(packet)
					durations[#durations + 1] = ("%.6f"):format(duration * time_base_seconds)
				end
				f.av_packet_unref(packet)
			end
			f.av_packet_free(packet)
			f.avformat_close_input(format_context)
			return durations
		end

		-- Returns the side data of a frame, or nil.
		local function find_side_data(frame, data_type)
			--: is(frame, ffmpeg.AVFrame)
			--: is(data_type, Number)
			--: returns(Optional(memories.Bytes))
			for i = 0, f.AVFrame_nb_side_data(frame) - 1 do
				if f.AVFrame_side_data_type(frame, i) == data_type then return f.AVFrame_side_data_data(frame, i) end
			end
			return nil
		end

		-- Each tile can have a profile of its own, but the orientation is only defined for the whole image.
		local function find_profile(decoder, frame)
			--: is(decoder, ImageTrackDecoder)
			--: is(frame, ffmpeg.AVFrame)
			--: returns(Optional(memories.Bytes))
			return decoder.profile or find_side_data(frame, f.AV_FRAME_DATA_ICC_PROFILE)
		end

		-- Returns the EXIF orientation. The display matrix is described in libavutil/display.h.
		local function get_exif_orientation(decoder, frame)
			--: is(decoder, ImageTrackDecoder)
			--: is(frame, ffmpeg.AVFrame)
			--: returns(Number)
			local matrix_bytes, image_properties = decoder.matrix, decoder.properties
			if image_properties then return image_properties.exif_orientation end
			if decoder.format_context then matrix_bytes = find_side_data(frame, f.AV_FRAME_DATA_DISPLAYMATRIX) end
			if not matrix_bytes or matrix_bytes:size() < 36 then return 1 end
			local matrix = memory.uint32s_from_string(matrix_bytes:text(0, 20))
			local function get_sign(i)
				--: is(i, Number)
				--: returns(Number)
				local v = matrix:get(i)
				return v == 0 and 0 or v < 2 ^ 31 and 1 or -1
			end
			local a, b, d, e = get_sign(0), get_sign(1), get_sign(3), get_sign(4)
			if a ~= 0 and e ~= 0 then return a > 0 and (e > 0 and 1 or 4) or (e > 0 and 2 or 3) end
			if b ~= 0 and d ~= 0 then return b > 0 and (d > 0 and 5 or 6) or (d > 0 and 8 or 7) end
			return 1
		end

		local function write_to_shared_memory(bytes, offset)
			--: is(bytes, memories.Bytes)
			--: is(offset, Number)
			--: returns()
			if not sys.shared_memory.write(offset, bytes) then error("the shared memory can't be written", 0) end
		end

		local scaler = f.sws_alloc_context()
		if not scaler then error("there isn't enough memory", 0) end
		f.SwsContext_set_threads(scaler, THREADS)

		-- Creates a frame that refers to a part of this one, without copying pixels.
		local function clone_cropped_frame(frame, x, y, w, h)
			--: is(frame, ffmpeg.AVFrame)
			--: is(x, Number)
			--: is(y, Number)
			--: is(w, Number)
			--: is(h, Number)
			--: returns(ffmpeg.AVFrame)
			local cropped_frame = f.av_frame_clone(frame)
			if not cropped_frame then error("there isn't enough memory", 0) end
			f.AVFrame_set_crop_left(cropped_frame, x)
			f.AVFrame_set_crop_top(cropped_frame, y)
			f.AVFrame_set_crop_right(cropped_frame, f.AVFrame_width(frame) - x - w)
			f.AVFrame_set_crop_bottom(cropped_frame, f.AVFrame_height(frame) - y - h)
			local ok, reason = f.av_frame_apply_cropping(cropped_frame, f.AV_FRAME_CROP_UNALIGNED)
			check_result(ok, "this part can't be shown", reason)
			return cropped_frame
		end

		-- Tiles ----------------------------------------------------------------

		-- Tiles in these pixel formats are copied into the image directly. Other formats are converted to 16 bits per channel.
		local COMBINABLE_PIXEL_FORMATS = {}
		--: is(COMBINABLE_PIXEL_FORMATS, Map(Number, Boolean))
		for _, format in ipairs({ f.AV_PIX_FMT_YUV420P, f.AV_PIX_FMT_YUVJ420P, f.AV_PIX_FMT_YUV422P, f.AV_PIX_FMT_YUV444P, f.AV_PIX_FMT_YUV420P10LE,
			f.AV_PIX_FMT_YUV422P10LE, f.AV_PIX_FMT_YUV444P10LE, f.AV_PIX_FMT_YUV420P12LE, f.AV_PIX_FMT_YUV422P12LE, f.AV_PIX_FMT_YUV444P12LE,
			f.AV_PIX_FMT_GRAY8, f.AV_PIX_FMT_GRAY10LE, f.AV_PIX_FMT_GRAY12LE, f.AV_PIX_FMT_GBRP, f.AV_PIX_FMT_GBRP10LE, f.AV_PIX_FMT_GBRP12LE }) do
			COMBINABLE_PIXEL_FORMATS[format] = true
		end

		-- Creates an empty frame with the color information of another one.
		local function create_similar_frame(frame, w, h, format)
			--: is(frame, ffmpeg.AVFrame)
			--: is(w, Number)
			--: is(h, Number)
			--: is(format, Number)
			--: returns(ffmpeg.AVFrame)
			local target = allocate_frame()
			local ok, reason = f.av_frame_copy_props(target, frame)
			check_result(ok, "the tiles can't be combined", reason)
			f.AVFrame_set_width(target, w)
			f.AVFrame_set_height(target, h)
			f.AVFrame_set_format(target, format)
			-- convert_frame explains why. Nothing is lost, because the colors of tiles are only copied.
			local primaries = f.AVFrame_color_primaries(target)
			if primaries > f.AVCOL_PRI_SMPTE432 then f.AVFrame_set_color_primaries(target, f.AVCOL_PRI_UNSPECIFIED) end
			return target
		end

		local function create_tile_canvas(tile_layout, frame)
			--: is(tile_layout, TileLayout)
			--: is(frame, ffmpeg.AVFrame)
			--: returns(ffmpeg.AVFrame)
			local format = f.AVFrame_format(frame)
			local small_frame, canvas = create_similar_frame(frame, 16, 16, f.AV_PIX_FMT_RGBA), create_similar_frame(frame, tile_layout.width, tile_layout.height, COMBINABLE_PIXEL_FORMATS[format] and format or f.AV_PIX_FMT_RGBA64LE)
			local ok, reason = f.av_frame_get_buffer(small_frame, 0)
			check_result(ok, "the tiles can't be combined", reason)
			local color = memory.UInt32s(4)
			for i = 0, 3 do color:set(i, tile_layout.background_rgba[i + 1] or 0) end
			ok, reason = f.av_image_fill_color(small_frame, color, 0)
			check_result(ok, "the tiles can't be combined", reason)
			ok, reason = f.sws_scale_frame(scaler, canvas, small_frame)
			check_result(ok, "the tiles can't be combined", reason)
			f.av_frame_free(small_frame)
			return canvas
		end

		local function draw_tile(canvas, frame, x, y)
			--: is(canvas, ffmpeg.AVFrame)
			--: is(frame, ffmpeg.AVFrame)
			--: is(x, Number)
			--: is(y, Number)
			--: returns()
			local tile_left, tile_top = math.max(0, -x), math.max(0, -y)
			local w = math.min(f.AVFrame_width(frame) - tile_left, f.AVFrame_width(canvas) - math.max(0, x))
			local h = math.min(f.AVFrame_height(frame) - tile_top, f.AVFrame_height(canvas) - math.max(0, y))
			if w < 1 or h < 1 then return end
			local source_frame, converted_frame = frame, nil
			--: is(converted_frame, Optional(ffmpeg.AVFrame))
			if f.AVFrame_format(frame) ~= f.AVFrame_format(canvas) then
				converted_frame = create_similar_frame(canvas, f.AVFrame_width(frame), f.AVFrame_height(frame), f.AVFrame_format(canvas))
				if f.AVFrame_color_primaries(frame) > f.AVCOL_PRI_SMPTE432 then f.AVFrame_set_color_primaries(frame, f.AVCOL_PRI_UNSPECIFIED) end
				local ok, reason = f.sws_scale_frame(scaler, converted_frame, frame)
				check_result(ok, "the tiles can't be combined", reason)
				source_frame = converted_frame
			end
			local tile_part, canvas_part = clone_cropped_frame(source_frame, tile_left, tile_top, w, h), clone_cropped_frame(canvas, math.max(0, x), math.max(0, y), w, h)
			local ok, reason = f.av_frame_copy(canvas_part, tile_part)
			check_result(ok, "the tiles can't be combined", reason)
			f.av_frame_free(tile_part)
			f.av_frame_free(canvas_part)
			if converted_frame then f.av_frame_free(converted_frame) end
		end

		-- Decodes the whole image. If a tile is damaged or missing, sets decoding_problem, and the background is visible in its place.
		local function decode_tiles(source, tile_layout, is_strict)
			--: is(source, DecodedImageSource)
			--: is(tile_layout, TileLayout)
			--: is(is_strict, Boolean)
			--: returns(ImageTrackDecoder)
			-- last_tile_by_track: The last tile that uses the track. After it, the frame is freed.
			local last_tile_by_track, frames_by_track = {}, {}
			--: is(last_tile_by_track, Map(Number, Number))
			--: is(frames_by_track, Map(Number, ffmpeg.AVFrame))
			local is_track_decoded = {}
			--: is(is_track_decoded, Map(Number, Boolean))
			for i, stream in ipairs(tile_layout.track_indices) do last_tile_by_track[stream] = i end
			local canvas, next_tile_index = nil, 1
			--: is(canvas, Optional(ffmpeg.AVFrame))
			--: PendingTile = { track_index = Number, codec_context = ffmpeg.AVCodecContext }
			local pending_tiles, has_track_begun = {}, {}
			--: is(pending_tiles, List(PendingTile))
			--: is(has_track_begun, Map(Number, Boolean))
			local image_properties = source.properties
			-- Tiles can overlap, so they are drawn in the order of the layout and not of the file.
			local function draw_decoded_tiles()
				while next_tile_index <= #tile_layout.track_indices do
					local track_index = tile_layout.track_indices[next_tile_index] or -1
					local frame = frames_by_track[track_index]
					if not is_track_decoded[track_index] then return end
					if frame then
						canvas = canvas or create_tile_canvas(tile_layout, frame)
						draw_tile(canvas, frame, tile_layout.tile_x[next_tile_index] or 0, tile_layout.tile_y[next_tile_index] or 0)
						if last_tile_by_track[track_index] == next_tile_index then
							f.av_frame_free(frame)
							frames_by_track[track_index] = nil
						end
					end
					next_tile_index = next_tile_index + 1
				end
			end
			local function finish_oldest_tile()
				local pending_tile = table.remove(pending_tiles, 1)
				if not pending_tile then return end
				local frame = allocate_frame()
				local ok, reason = f.avcodec_receive_frame(pending_tile.codec_context, frame)
				is_track_decoded[pending_tile.track_index] = true
				if ok then
					set_frame_colors(frame, tile_layout.colors_by_track[pending_tile.track_index] or image_properties and image_properties.heif_colors)
					frames_by_track[pending_tile.track_index] = frame
				else
					decoding_problem = opener.describe_error("a tile can't be decoded", reason)
					f.av_frame_free(frame)
				end
				f.avcodec_free_context(pending_tile.codec_context)
				draw_decoded_tiles()
			end
			local format_context, packet = opener.open_container_without_stream_info(), allocate_packet()
			while next_tile_index <= #tile_layout.track_indices do
				local has_packet, reason = f.av_read_frame(format_context, packet)
				if not has_packet then
					if reason ~= f.AVERROR_EOF then decoding_problem = opener.describe_error("the rest of the file can't be read", reason) end
					break
				end
				local track_index = f.AVPacket_stream_index(packet)
				if last_tile_by_track[track_index] and not has_track_begun[track_index] then
					has_track_begun[track_index] = true
					if #pending_tiles >= MAX_TILE_DECODERS then finish_oldest_tile() end
					local codec_context = open_codec_context(format_context, track_index, 0, is_strict, THREADS_PER_TILE)
					local ok
					ok, reason = f.avcodec_send_packet(codec_context, packet)
					if ok then
						f.avcodec_send_packet(codec_context, nil)
						local pending_tile = { track_index = track_index, codec_context = codec_context }
						--: is(pending_tile, PendingTile)
						pending_tiles[#pending_tiles + 1] = pending_tile
					else
						decoding_problem = opener.describe_error("a tile can't be decoded", reason)
						is_track_decoded[track_index] = true
						f.avcodec_free_context(codec_context)
					end
				end
				f.av_packet_unref(packet)
			end
			while #pending_tiles > 0 do finish_oldest_tile() end
			for track_index in pairs(last_tile_by_track) do
				if not is_track_decoded[track_index] then
					decoding_problem, is_track_decoded[track_index] = decoding_problem or "a tile is missing", true
				end
			end
			draw_decoded_tiles()
			f.av_packet_free(packet)
			f.avformat_close_input(format_context)
			if canvas and image_properties then crop_frame(canvas, image_properties) end
			local past = {} --: is(past, List(PastFrame))
			local decoder = { past_frames = past, track_index = -1, format_context = nil, codec_context = nil, frame = canvas, frame_number = canvas and 0 or -1, halving_count = 0, has_read_all = true,
				properties = image_properties, profile = tile_layout.profile, matrix = tile_layout.matrix }
			--: is(decoder, ImageTrackDecoder)
			return decoder
		end

		-- Returns the decoder, and whether it has a frame.
		local function decode_first_frame(source, halving_count, is_strict)
			--: is(source, DecodedImageSource)
			--: is(halving_count, Number)
			--: is(is_strict, Boolean)
			--: returns(ImageTrackDecoder, Boolean)
			local tile_layout = source.tile_layout
			if tile_layout then
				local decoder = decode_tiles(source, tile_layout, is_strict)
				return decoder, decoder.frame ~= nil
			end
			local decoder = create_track_decoder(source, halving_count, is_strict)
			return decoder, decode_next_frame(decoder)
		end

		-- Returns how often the size can be halved while decoding, so that the image is still at least as large as requested.
		local function count_halvings(w, h, requested_width, requested_height)
			--: is(w, Number)
			--: is(h, Number)
			--: is(requested_width, Number)
			--: is(requested_height, Number)
			--: returns(Number)
			-- The orientation isn't known yet, so both are considered.
			local scale, halving_count = math.max(math.min(requested_width / w, requested_height / h), math.min(requested_width / h, requested_height / w)), 0
			while scale > 0 and halving_count < 3 and scale <= 0.5 ^ (halving_count + 1) do halving_count = halving_count + 1 end
			return halving_count
		end

		-- Returns the primaries and the transfer characteristics as in ITU-T H.273, for the chunk cICP of PNG. Returns "" if the colors are
		-- sRGB or unknown.
		local function get_cicp_color_codes(frame)
			--: is(frame, ffmpeg.AVFrame)
			--: returns(String)
			local primaries, transfer_characteristics = f.AVFrame_color_primaries(frame), f.AVFrame_color_trc(frame)
			local has_srgb_primaries = primaries == f.AVCOL_PRI_UNSPECIFIED or primaries == f.AVCOL_PRI_BT709
			if primaries > f.AVCOL_PRI_SMPTE432 and primaries < f.AVCOL_PRI_JEDEC_P22 or has_srgb_primaries and is_close_to_srgb_curve(f, transfer_characteristics) then return "" end
			return ("%d %d"):format(has_srgb_primaries and f.AVCOL_PRI_BT709 or primaries, is_close_to_srgb_curve(f, transfer_characteristics) and f.AVCOL_TRC_IEC61966_2_1 or transfer_characteristics)
		end

		-- Returns the bits per channel, and whether the image is grayscale. Floating-point numbers count as 32 bits.
		local function get_bits_per_channel(pixel_format)
			--: is(pixel_format, Optional(ffmpeg.AVPixFmtDescriptor))
			--: returns(Number, Boolean)
			if not pixel_format then return 8, false end
			local flags = f.AVPixFmtDescriptor_flags(pixel_format)
			if flags % (2 * f.AV_PIX_FMT_FLAG_PAL) >= f.AV_PIX_FMT_FLAG_PAL then return 8, false end
			local is_gray = f.AVPixFmtDescriptor_nb_components(pixel_format) <= 2
			if flags % (2 * f.AV_PIX_FMT_FLAG_FLOAT) >= f.AV_PIX_FMT_FLAG_FLOAT then return 32, is_gray end
			return f.AVPixFmtDescriptor_comp_depth(pixel_format, 0), is_gray
		end

		local function open_image(arguments)
			--: is(arguments, List(Number))
			--: returns(Optional(List(Number)))
			local requested_width, requested_height = arguments[1] or 0, arguments[2] or 0
			local has_reduced_ffmpeg = arguments[3] == 1
			local format_context = nil
			if has_reduced_ffmpeg then
				local worked, opened = pcall(function() return opener.open_container_without_stream_info() end)
				format_context = worked and opened or nil
			else format_context = opener.open_container_without_stream_info() end
			if not format_context then return { 0, 0, 1 } end
			local source, alpha_source, format = choose_image(format_context)
			local track_index, tile_layout = source.track_index, source.tile_layout
			local stream = f.AVFormatContext_streams(format_context, tile_layout and tile_layout.track_indices[1] or track_index)
			local codec_parameters = stream and f.AVStream_codecpar(stream)
			local codec_id = codec_parameters and f.AVCodecParameters_codec_id(codec_parameters) or 0
			f.avformat_close_input(format_context)
			if has_reduced_ffmpeg and not f.avcodec_find_decoder(codec_id) then return { 0, 0, 2 } end
			local durations = { "0" }
			--: is(durations, List(String))
			if not tile_layout and (ANIMATED_FORMATS[format] or format:find("mov", 1, true)) then durations = read_frame_durations(track_index) end
			local w, h, halving_count = 0, 0, 0
			if codec_id == f.AV_CODEC_ID_MJPEG and #durations == 1 then
				w, h = read_coded_size(track_index)
				if w > 0 and h > 0 then halving_count = count_halvings(w, h, requested_width > 0 and requested_width or 1, requested_height > 0 and requested_height or 1) end
			end
			-- Don't be strict for TIFF, because FFmpeg then rejects valid files with tags that it doesn't know.
			local decoder, has_frame = decode_first_frame(source, halving_count, codec_id ~= f.AV_CODEC_ID_TIFF)
			if not has_frame or decoding_problem then
				close_decoder(decoder)
				decoding_problem = nil
				decoder, has_frame = decode_first_frame(source, halving_count, false)
				if not has_frame then error(decoding_problem or "it contains no picture", 0) end
				-- "May", because FFmpeg "may misdetect some more or less valid parts as errors" (err_recognition in avcodec.h).
				decoding_problem = "a part of it may be damaged"
			end
			local frame = decoder.frame
			if not frame then return nil end
			if halving_count == 0 then w, h = f.AVFrame_width(frame), f.AVFrame_height(frame) end
			image_decoder = decoder
			opened_file = { source = source, alpha = alpha_source, width = w, height = h, format = format }
			local pixel_format = f.av_pix_fmt_desc_get(f.AVFrame_format(frame))
			local flags = pixel_format and f.AVPixFmtDescriptor_flags(pixel_format) or 0
			local has_alpha = alpha_source ~= nil or flags % (2 * f.AV_PIX_FMT_FLAG_ALPHA) >= f.AV_PIX_FMT_FLAG_ALPHA
				or flags % (2 * f.AV_PIX_FMT_FLAG_PAL) >= f.AV_PIX_FMT_FLAG_PAL
			local profile = find_profile(decoder, frame)
			if profile and profile:size() > MAX_PROFILE_BYTES then profile = nil end
			local bits_per_channel, is_gray = get_bits_per_channel(pixel_format)
			local text = table.concat({ ("%d"):format(w), ("%d"):format(h), ("%d"):format(get_exif_orientation(decoder, frame)), has_alpha and "1" or "0", alpha_source and "1" or "0",
				f.avcodec_get_name(codec_id), decoding_problem or tile_layout and tile_layout.display_warning or "", table.concat(durations, " "), ("%d"):format(bits_per_channel), is_gray and "1" or "0", bits_per_channel < 32 and get_cicp_color_codes(frame) or "" }, "\0") .. "\0"
			local bytes = memory.Bytes(#text)
			bytes:write_string(0, text)
			write_to_shared_memory(bytes, 0)
			if profile then write_to_shared_memory(profile, #text) end
			return { #text, profile and profile:size() or 0 }
		end

		-- Reading --------------------------------------------------------------

		local function keep_past_frame(decoder)
			--: is(decoder, ImageTrackDecoder)
			--: returns()
			local frame, past_frames, byte_count = decoder.frame, decoder.past_frames, 0
			if not frame or decoder.frame_number < 0 or f.AVFrame_width(frame) == 0 then return end
			for i = #past_frames, 1, -1 do
				local past_frame = past_frames[i]
				if past_frame and past_frame.frame_number == decoder.frame_number then
					f.av_frame_free(past_frame.frame)
					table.remove(past_frames, i)
				end
			end
			past_frames[#past_frames + 1] = { frame_number = decoder.frame_number, frame = frame, byte_count = f.AVFrame_width(frame) * f.AVFrame_height(frame) * 4 }
			decoder.frame = nil
			for i = #past_frames, 1, -1 do
				local past_frame = past_frames[i]
				byte_count = byte_count + (past_frame and past_frame.byte_count or 0)
				if past_frame and byte_count > MAX_PAST_FRAME_BYTES then
					f.av_frame_free(past_frame.frame)
					table.remove(past_frames, i)
				end
			end
		end

		-- Returns the decoder, whose current frame is the requested one, unless the second result is it.
		local function decode_frame(decoder, source, frame_number, halving_count)
			--: is(decoder, Optional(ImageTrackDecoder))
			--: is(source, DecodedImageSource)
			--: is(frame_number, Number)
			--: is(halving_count, Number)
			--: returns(ImageTrackDecoder, Optional(PastFrame))
			if source.tile_layout then
				if not decoder then
					decoding_problem = nil
					decoder = decode_first_frame(source, 0, false)
				end
				if not decoder.frame or frame_number > 0 then error(decoding_problem or "it has no picture with this number", 0) end
				return decoder
			end
			if decoder then for _, past_frame in ipairs(decoder.past_frames) do if past_frame.frame_number == frame_number then return decoder, past_frame end end end
			if not decoder or decoder.halving_count > halving_count or decoder.frame_number > frame_number then
				local past_frames = {} --: is(past_frames, List(PastFrame))
				if decoder and decoder.halving_count == halving_count then
					keep_past_frame(decoder)
					past_frames, decoder.past_frames = decoder.past_frames, past_frames
				end
				if decoder then close_decoder(decoder) end
				decoding_problem = nil
				decoder = create_track_decoder(source, halving_count, false)
				decoder.past_frames = past_frames
			end
			while decoder.frame_number < frame_number do
				keep_past_frame(decoder)
				if not decode_next_frame(decoder) then error(decoding_problem or "it has no picture with this number", 0) end
			end
			return decoder
		end

		local function has_16_bit_channels(format)
			--: is(format, Number)
			--: returns(Boolean)
			return format == f.AV_PIX_FMT_RGBA64LE or format == f.AV_PIX_FMT_GRAY16LE
		end
		-- Converts the pixels, and scales them if w and h differ. Colors that the file defines by numbers (CICP) are converted to sRGB.
		-- Other colors aren't changed.
		local function convert_frame(frame, w, h, format, should_keep_stored_colors, should_average_pixels)
			--: is(should_keep_stored_colors, Boolean)
			--: is(should_average_pixels, Boolean)
			--: is(frame, ffmpeg.AVFrame)
			--: is(w, Number)
			--: is(h, Number)
			--: is(format, Number)
			--: returns(ffmpeg.AVFrame)
			local target = allocate_frame()
			f.SwsContext_set_flags(scaler, should_average_pixels and f.SWS_AREA or has_16_bit_channels(format) and f.SWS_BICUBIC + f.SWS_ACCURATE_RND + f.SWS_FULL_CHR_H_INT or f.SWS_BICUBIC)
			f.AVFrame_set_flags(frame, 0)
			local primaries, transfer_characteristics = f.AVFrame_color_primaries(frame), f.AVFrame_color_trc(frame)
			-- Floating-point formats such as Radiance HDR store linear light, but FFmpeg only reports this for EXR.
			local pixel_format = f.av_pix_fmt_desc_get(f.AVFrame_format(frame))
			if transfer_characteristics == f.AVCOL_TRC_UNSPECIFIED and pixel_format and f.AVPixFmtDescriptor_flags(pixel_format) % (2 * f.AV_PIX_FMT_FLAG_FLOAT) >= f.AV_PIX_FMT_FLAG_FLOAT then
				transfer_characteristics = f.AVCOL_TRC_LINEAR
				f.AVFrame_set_color_trc(frame, transfer_characteristics)
			end
			-- Linear light can be brighter than 1, which integers can't represent, so it's always converted.
			if transfer_characteristics == f.AVCOL_TRC_LINEAR and pixel_format and f.AVPixFmtDescriptor_flags(pixel_format) % (2 * f.AV_PIX_FMT_FLAG_FLOAT) >= f.AV_PIX_FMT_FLAG_FLOAT then should_keep_stored_colors = false end
			local should_copy_colors = is_close_to_srgb_curve(f, transfer_characteristics) and (primaries == f.AVCOL_PRI_UNSPECIFIED or primaries == f.AVCOL_PRI_BT709)
				-- These numbers aren't assigned yet, and FFmpeg 9.1 ends the process if it gets them.
				or primaries > f.AVCOL_PRI_SMPTE432 and primaries < f.AVCOL_PRI_JEDEC_P22
				or find_side_data(frame, f.AV_FRAME_DATA_ICC_PROFILE) ~= nil or format == f.AV_PIX_FMT_GRAY8 or format == f.AV_PIX_FMT_GRAY16LE or should_keep_stored_colors
			local function try_conversion(should_copy)
				--: is(should_copy, Boolean)
				--: returns(Optional(Number), Optional(Number))
				f.av_frame_unref(target)
				f.AVFrame_set_width(target, w)
				f.AVFrame_set_height(target, h)
				f.AVFrame_set_format(target, format)
				if should_copy then
					f.AVFrame_set_color_primaries(frame, f.AVCOL_PRI_UNSPECIFIED)
					f.AVFrame_set_color_trc(frame, f.AVCOL_TRC_UNSPECIFIED)
				else
					if is_close_to_srgb_curve(f, transfer_characteristics) then f.AVFrame_set_color_trc(frame, f.AVCOL_TRC_IEC61966_2_1) end
					f.AVFrame_set_color_primaries(target, f.AVCOL_PRI_BT709)
					f.AVFrame_set_color_trc(target, f.AVCOL_TRC_IEC61966_2_1)
				end
				return f.sws_scale_frame(scaler, target, frame)
			end
			local ok, reason = try_conversion(should_copy_colors)
			if not ok then
				f.AVFrame_set_colorspace(frame, f.AVCOL_SPC_UNSPECIFIED)
				ok, reason = try_conversion(true)
			end
			check_result(ok, "the picture can't be shown", reason)
			return target
		end

		--: ImagePart = { frame_number = Number, x = Number, y = Number, width = Number, height = Number, output_width = Number, output_height = Number, should_keep_stored_colors = Boolean, should_average_pixels = Boolean, should_read_16_bit_channels = Boolean }
		local requested_part, scaled_frame, scaled_alpha_frame = nil, nil, nil
		--: is(requested_part, Optional(ImagePart))
		--: is(scaled_frame, Optional(ffmpeg.AVFrame))
		--: is(scaled_alpha_frame, Optional(ffmpeg.AVFrame))

		local function request_part(arguments)
			--: is(arguments, List(Number))
			local image_part = { frame_number = arguments[1] or 0, x = arguments[2] or 0, y = arguments[3] or 0, width = arguments[4] or 0, height = arguments[5] or 0,
				output_width = arguments[6] or 0, output_height = arguments[7] or 0,
				-- The profile of an image made of tiles isn't in the frame, so FFmpeg doesn't know that there is one.
				should_keep_stored_colors = (arguments[8] or 0) % 2 == 1 or image_decoder ~= nil and image_decoder.profile ~= nil,
				should_average_pixels = math.floor((arguments[8] or 0) / 2) % 2 == 1, should_read_16_bit_channels = (arguments[8] or 0) >= 4 }
			--: is(image_part, ImagePart)
			requested_part = image_part
			if scaled_frame then f.av_frame_free(scaled_frame) end
			if scaled_alpha_frame then f.av_frame_free(scaled_alpha_frame) end
			scaled_frame, scaled_alpha_frame = nil, nil
			return {}
		end

		local function convert_part(image_file, image_part, frame, format, scale)
			--: is(image_file, OpenedImageFile)
			--: is(image_part, ImagePart)
			--: is(frame, ffmpeg.AVFrame)
			--: is(format, Number)
			--: is(scale, Number)
			--: returns(ffmpeg.AVFrame)
			-- The frame can have been decoded at a smaller size.
			local x, y = math.floor(image_part.x / scale), math.floor(image_part.y / scale)
			local right, bottom = math.min(f.AVFrame_width(frame), math.ceil((image_part.x + image_part.width) / scale)), math.min(f.AVFrame_height(frame), math.ceil((image_part.y + image_part.height) / scale))
			if x == 0 and y == 0 and image_part.width == image_file.width and image_part.height == image_file.height then return convert_frame(frame, image_part.output_width, image_part.output_height, format, image_part.should_keep_stored_colors, image_part.should_average_pixels) end
			local cropped_frame = clone_cropped_frame(frame, x, y, right - x, bottom - y)
			local target = convert_frame(cropped_frame, image_part.output_width, image_part.output_height, format, image_part.should_keep_stored_colors, image_part.should_average_pixels)
			f.av_frame_free(cropped_frame)
			return target
		end

		-- Converts only some rows, for a part that isn't scaled, so that a large image is never in memory twice.
		local function convert_rows(image_file, image_part, frame, format, first_row, row_count)
			--: is(image_file, OpenedImageFile)
			--: is(image_part, ImagePart)
			--: is(frame, ffmpeg.AVFrame)
			--: is(format, Number)
			--: is(first_row, Number)
			--: is(row_count, Number)
			--: returns(ffmpeg.AVFrame)
			local x, y = math.max(0, image_part.x - NEIGHBOR_ROWS), math.max(0, image_part.y + first_row - NEIGHBOR_ROWS)
			-- Two pixels often share their color.
			x, y = x - x % 2, y - y % 2
			local right, bottom = math.min(image_file.width, image_part.x + image_part.width + NEIGHBOR_ROWS), math.min(image_file.height, image_part.y + first_row + row_count + NEIGHBOR_ROWS)
			local cropped_frame = clone_cropped_frame(frame, x, y, right - x, bottom - y)
			local frame_with_neighbors = convert_frame(cropped_frame, right - x, bottom - y, format, image_part.should_keep_stored_colors, false)
			f.av_frame_free(cropped_frame)
			local target = clone_cropped_frame(frame_with_neighbors, image_part.x - x, image_part.y + first_row - y, image_part.width, row_count)
			f.av_frame_free(frame_with_neighbors)
			return target
		end

		local function read_rows(arguments)
			--: is(arguments, List(Number))
			--: returns(List(Number))
			local first_row, row_count, is_alpha = arguments[1] or 0, arguments[2] or 0, arguments[3] == 1
			local image_file, image_part = assert(opened_file, "nothing was asked"), assert(requested_part, "no piece was asked for")
			local has_same_size = image_part.width == image_part.output_width and image_part.height == image_part.output_height
			local halving_count = has_same_size and 0 or image_file.format:find("jpeg", 1, true) and count_halvings(image_file.width, image_file.height, image_part.output_width / image_part.width * image_file.width, image_part.output_height / image_part.height * image_file.height) or 0
			local decoder, past_frame
			if is_alpha then
				decoder, past_frame = decode_frame(alpha_decoder, assert(image_file.alpha, "it has no alpha of its own"), image_part.frame_number, 0)
				alpha_decoder = decoder
			else
				decoder, past_frame = decode_frame(image_decoder, image_file.source, image_part.frame_number, halving_count)
				image_decoder = decoder
			end
			--: is(decoder, ImageTrackDecoder); is(past_frame, Optional(PastFrame))
			local frame, format = assert(past_frame and past_frame.frame or decoder.frame), image_part.should_read_16_bit_channels and (is_alpha and f.AV_PIX_FMT_GRAY16LE or f.AV_PIX_FMT_RGBA64LE) or is_alpha and f.AV_PIX_FMT_GRAY8 or f.AV_PIX_FMT_BGRA
			local w, h, scale = f.AVFrame_width(frame), f.AVFrame_height(frame), 2 ^ decoder.halving_count
			if math.ceil(image_file.width / scale) ~= w or math.ceil(image_file.height / scale) ~= h then error("the pictures of it have different sizes", 0) end
			-- With less than one byte per pixel, a part can't start at any pixel, so convert the whole frame first.
			local pixel_format = f.av_pix_fmt_desc_get(f.AVFrame_format(frame))
			if pixel_format and f.AVPixFmtDescriptor_flags(pixel_format) % (2 * f.AV_PIX_FMT_FLAG_BITSTREAM) >= f.AV_PIX_FMT_FLAG_BITSTREAM then
				local target = convert_frame(frame, w, h, f.AV_PIX_FMT_BGRA, image_part.should_keep_stored_colors, false)
				f.av_frame_free(frame)
				if past_frame then past_frame.frame = target else decoder.frame = target end
				frame = target
			end
			local target
			if has_same_size then
				target = convert_rows(image_file, image_part, frame, format, first_row, row_count)
			else
				local converted_frame = is_alpha and scaled_alpha_frame or not is_alpha and scaled_frame or convert_part(image_file, image_part, frame, format, scale)
				if is_alpha then scaled_alpha_frame = converted_frame else scaled_frame = converted_frame end
				target = clone_cropped_frame(converted_frame, 0, first_row, image_part.output_width, row_count)
			end
			local bytes = memory.Bytes(image_part.output_width * row_count * (is_alpha and 1 or 4) * (image_part.should_read_16_bit_channels and 2 or 1))
			local ok, reason = f.av_image_copy_to_buffer(bytes, target, 1)
			check_result(ok, "the picture can't be shown", reason)
			f.av_frame_free(target)
			write_to_shared_memory(bytes, 0)
			return { bytes:size() }
		end

		local request_handlers = { read_info = open_image, select_part = request_part, read_rows = read_rows }
		--: is(request_handlers, Map(String, Function({ List(Number) }, { Optional(List(Number)) })))
		return function(numbers, text)
			return assert(request_handlers[text], "nobody asks that")(numbers) or {}, ""
		end
	end
end
