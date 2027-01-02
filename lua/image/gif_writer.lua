-- Writes GIF (https://www.w3.org/Graphics/GIF/spec-gif89a.txt). Each frame of an animation has colors of its own, unless it has none but
-- those of the first. Where a frame is the same as the one before, it's transparent and lets that one show, and it only covers the rows
-- and columns in which something changed.
--
-- A pixel in here is its 4 bytes read as one little-endian number: alpha * 2^24 + blue * 2^16 + green * 2^8 + red. It's transparent below
-- half alpha.
local memories = require("bind.memory")
local number_pair_sort = require("data.number_pair_sort")
--: local image_encoder = require("image.image_encoder")
local bit = require("bit")

local arshift, band, bor, bxor, lshift, rshift = bit.arshift, bit.band, bit.bor, bit.bxor, bit.lshift, bit.rshift
local floor, min, max = math.floor, math.min, math.max

local M = {}

-- add_gif_frame(pixels, duration_ms): pixels: RGBA, one byte each; copied. finish_gif_file(): Returns the file. Call it once, after the
-- last frame.
--: GifWriter = { add_gif_frame = Function({ memories.Bytes, Number }, {}), finish_gif_file = Function({}, { memories.Bytes }) }
--: is_data_type(GifWriter)

local HALF_ALPHA = 2 ^ 31
-- The table that counts the colors of a frame: its places, and how many colors it counts before it counts less exactly.
local COLOR_PLACES, MAX_COUNTED_COLORS = 2 ^ 17, 2 ^ 16
-- LZW's table of codes, its places and the number of codes that GIF allows.
local CODE_PLACES, MAX_LZW_CODES = 8192, 4096
-- How much a difference in red, green and blue counts.
local RED_WEIGHT, GREEN_WEIGHT, BLUE_WEIGHT = 2, 4, 1

-- What becomes of a frame when the next one comes (the disposal method).
local NOTHING_FOLLOWS, FRAME_STAYS, FRAME_IS_CLEARED = 0, 1, 2

-- The high bits of the product with 2654435761 (2^32 divided by the golden ratio), which is split so that it stays exact.
local function multiplicative_hash(key, dropped_bit_count)
	--: is(key, Number); is(dropped_bit_count, Number)
	--: returns(Number)
	return floor((key * 0x79B1 + (key * 0x9E37) % 0x10000 * 0x10000) % 2 ^ 32 / 2 ^ dropped_bit_count)
end

-- For choosing colors: the mean color of pixels, and how many they are.
--: ColorPoint = { point_pixel_count = Number, mean_red = Number, mean_green = Number, mean_blue = Number }
-- widest_channel: "red", "green" or "blue". weighted_variance: how far the points are apart on that channel, times their number of
--   pixels; below 0 if the box can't be split.
--: ColorBox = { boxed_points = List(ColorPoint), widest_channel = String, weighted_variance = Number }

local function create_color_box(boxed_points)
	--: is(boxed_points, List(ColorPoint))
	--: returns(ColorBox)
	local total, red, green, blue, red_squares, green_squares, blue_squares = 0, 0, 0, 0, 0, 0, 0
	for _, point in ipairs(boxed_points) do
		local count = point.point_pixel_count
		total = total + count
		red, green, blue = red + count * point.mean_red, green + count * point.mean_green, blue + count * point.mean_blue
		red_squares, green_squares, blue_squares = red_squares + count * point.mean_red * point.mean_red, green_squares + count * point.mean_green * point.mean_green, blue_squares + count * point.mean_blue * point.mean_blue
	end
	local color_box = { boxed_points = boxed_points, widest_channel = "red", weighted_variance = -1 } --: is(color_box, ColorBox)
	if #boxed_points < 2 then return color_box end
	local red_variance, green_variance, blue_variance = (red_squares - red * red / total) * RED_WEIGHT, (green_squares - green * green / total) * GREEN_WEIGHT, (blue_squares - blue * blue / total) * BLUE_WEIGHT
	if red_variance > color_box.weighted_variance then color_box.weighted_variance, color_box.widest_channel = red_variance, "red" end
	if green_variance > color_box.weighted_variance then color_box.weighted_variance, color_box.widest_channel = green_variance, "green" end
	if blue_variance > color_box.weighted_variance then color_box.weighted_variance, color_box.widest_channel = blue_variance, "blue" end
	return color_box
end

-- Halves the pixels of a box along its widest channel. Each half has at least one point.
local function split_color_box(color_box)
	--: is(color_box, ColorBox)
	--: returns(ColorBox, ColorBox)
	local unsorted_points, channel = color_box.boxed_points, color_box.widest_channel
	local channel_values, point_indices, boxed_points = {}, {}, {} --: is(channel_values, List(Number)); is(point_indices, List(Number)); is(boxed_points, List(ColorPoint))
	for index, point in ipairs(unsorted_points) do
		channel_values[index], point_indices[index] = channel == "red" and point.mean_red or channel == "green" and point.mean_green or point.mean_blue, index
	end
	local _, sorted_point_indices = number_pair_sort.sort_number_pairs_by_key(channel_values, point_indices)
	for position, point_index in ipairs(sorted_point_indices) do boxed_points[position] = unsorted_points[point_index] end
	local half_pixel_count = 0
	for _, point in ipairs(boxed_points) do half_pixel_count = half_pixel_count + point.point_pixel_count / 2 end
	local lower_points, upper_points, lower_pixel_count = {}, {}, 0 --: is(lower_points, List(ColorPoint)); is(upper_points, List(ColorPoint))
	for index, point in ipairs(boxed_points) do
		local is_first = index == 1
		if #upper_points == 0 and index < #boxed_points and (is_first or lower_pixel_count < half_pixel_count) then
			lower_points[#lower_points + 1] = point
			lower_pixel_count = lower_pixel_count + point.point_pixel_count
		else
			upper_points[#upper_points + 1] = point
		end
	end
	return create_color_box(lower_points), create_color_box(upper_points)
end

-- Returns a function that returns the index of the palette color closest to a red, green and blue, each a whole number from 0 to 255; of
-- equally close ones, the lowest index. frame_palette: red, green and blue of each color, copied.
local function create_closest_palette_index_finder(frame_palette, color_count)
	--: is(frame_palette, memories.Bytes); is(color_count, Number)
	--: returns(Function({ Number, Number, Number }, { Number }))
	-- The palette sorted by green.
	local sorted_palette_indices, sorted_reds, sorted_greens, sorted_blues = {}, {}, {}, {}
	--: is(sorted_palette_indices, List(Number)); is(sorted_reds, List(Number)); is(sorted_greens, List(Number)); is(sorted_blues, List(Number))
	for palette_index = 0, color_count - 1 do sorted_palette_indices[palette_index + 1] = palette_index end
	table.sort(sorted_palette_indices, function(one, other) return frame_palette:get(3 * one + 1) < frame_palette:get(3 * other + 1) end)
	for position, palette_index in ipairs(sorted_palette_indices) do
		sorted_reds[position], sorted_greens[position], sorted_blues[position] = frame_palette:get(3 * palette_index), frame_palette:get(3 * palette_index + 1), frame_palette:get(3 * palette_index + 2)
	end
	-- For each green + 1, the first position whose color has at least as much of it.
	local first_position_by_green, first_position = {}, 1 --: is(first_position_by_green, List(Number))
	for green = 0, 255 do
		while first_position <= color_count and (sorted_greens[first_position] or 0) < green do first_position = first_position + 1 end
		first_position_by_green[green + 1] = first_position
	end
	return function(red, green, blue)
		--: is(red, Number); is(green, Number); is(blue, Number)
		--: returns(Number)
		local closest_index, closest_distance = 0, math.huge
		local middle_position = first_position_by_green[green + 1] or 1
		-- Each loop ends at the first color whose green alone is too far away, as it is for all that follow.
		for position = middle_position, color_count do
			local green_difference = (sorted_greens[position] or 0) - green
			local green_distance = GREEN_WEIGHT * green_difference * green_difference
			if green_distance > closest_distance then break end
			local red_difference, blue_difference, palette_index = red - (sorted_reds[position] or 0), blue - (sorted_blues[position] or 0), sorted_palette_indices[position] or 0
			local distance = RED_WEIGHT * red_difference * red_difference + green_distance + BLUE_WEIGHT * blue_difference * blue_difference
			if distance < closest_distance or distance == closest_distance and palette_index < closest_index then closest_index, closest_distance = palette_index, distance end
		end
		for position = middle_position - 1, 1, -1 do
			local green_difference = green - (sorted_greens[position] or 0)
			local green_distance = GREEN_WEIGHT * green_difference * green_difference
			if green_distance > closest_distance then break end
			local red_difference, blue_difference, palette_index = red - (sorted_reds[position] or 0), blue - (sorted_blues[position] or 0), sorted_palette_indices[position] or 0
			local distance = RED_WEIGHT * red_difference * red_difference + green_distance + BLUE_WEIGHT * blue_difference * blue_difference
			if distance < closest_distance or distance == closest_distance and palette_index < closest_index then closest_index, closest_distance = palette_index, distance end
		end
		return closest_index
	end
end

-- Chooses up to max_colors colors for the points, into colors: median cut, which halves the pixels of the group that is spread the widest
-- until there are enough groups, and then k-means `passes` times, which gives each point to the closest color and moves each color to the
-- middle of its points. Returns how many.
local function choose_palette(memory, points, max_colors, passes, frame_palette)
	--: is(memory, memories.Memory); is(points, List(ColorPoint)); is(max_colors, Number); is(passes, Number); is(frame_palette, memories.Bytes)
	--: returns(Number)
	local boxes = { create_color_box(points) } --: is(boxes, List(ColorBox))
	while #boxes < max_colors do
		local widest_index, widest_variance = 0, 0
		for index, color_box in ipairs(boxes) do
			if color_box.weighted_variance > widest_variance then widest_index, widest_variance = index, color_box.weighted_variance end
		end
		local widest_box = boxes[widest_index]
		if not widest_box then break end
		local lower_box, upper_box = split_color_box(widest_box)
		boxes[widest_index] = lower_box
		boxes[#boxes + 1] = upper_box
	end
	local color_count = #boxes
	local cluster_color_sums = memory.Doubles(4 * color_count)
	local function add_to_color(k, point)
		--: is(k, Number); is(point, ColorPoint)
		--: returns()
		local count = point.point_pixel_count
		cluster_color_sums:set(4 * k, cluster_color_sums:get(4 * k) + count)
		cluster_color_sums:set(4 * k + 1, cluster_color_sums:get(4 * k + 1) + count * point.mean_red)
		cluster_color_sums:set(4 * k + 2, cluster_color_sums:get(4 * k + 2) + count * point.mean_green)
		cluster_color_sums:set(4 * k + 3, cluster_color_sums:get(4 * k + 3) + count * point.mean_blue)
	end
	local function move_colors_to_middles()
		--: returns()
		for k = 0, color_count - 1 do
			local count = cluster_color_sums:get(4 * k)
			if count > 0 then
				for c = 0, 2 do frame_palette:set(3 * k + c, floor(cluster_color_sums:get(4 * k + c + 1) / count + 0.5)) end
			end
		end
	end
	local all_points = {} --: is(all_points, List(ColorPoint))
	for index, color_box in ipairs(boxes) do
		for _, point in ipairs(color_box.boxed_points) do
			add_to_color(index - 1, point)
			all_points[#all_points + 1] = point
		end
	end
	move_colors_to_middles()
	for _ = 1, color_count > 1 and passes or 0 do
		cluster_color_sums:fill(0, 4 * color_count, 0)
		local find_closest_palette_index = create_closest_palette_index_finder(frame_palette, color_count)
		for _, point in ipairs(all_points) do
			add_to_color(find_closest_palette_index(floor(point.mean_red), floor(point.mean_green), floor(point.mean_blue)), point)
		end
		move_colors_to_middles()
	end
	return color_count
end

function M.create_gif_writer(memory, requested_image, is_animation)
	--: is(memory, memories.Memory); is(requested_image, image_encoder.ImageEncodingRequest); is(is_animation, Boolean)
	--: returns(GifWriter)
	local width, height, quality = requested_image.width, requested_image.height, requested_image.quality
	local pixel_count = width * height

	-- The file so far.
	local file_bytes, file_byte_count = memory.Bytes(2 ^ 16), 0
	local function reserve_file_bytes(byte_count)
		--: is(byte_count, Number)
		--: returns()
		if byte_count <= file_bytes:size() - file_byte_count then return end
		local larger = memory.Bytes((file_byte_count + byte_count) * 2)
		larger:copy(0, file_bytes, 0, file_byte_count)
		file_bytes = larger
	end
	local function append_byte(byte)
		--: is(byte, Number)
		--: returns()
		reserve_file_bytes(1)
		file_bytes:set(file_byte_count, byte)
		file_byte_count = file_byte_count + 1
	end
	local function append_uint16(number)
		--: is(number, Number)
		--: returns()
		append_byte(number % 256)
		append_byte(floor(number / 256))
	end
	local function append_bytes(bytes, from, byte_count)
		--: is(bytes, memories.Bytes); is(from, Number); is(byte_count, Number)
		--: returns()
		reserve_file_bytes(byte_count)
		file_bytes:copy(file_byte_count, bytes, from, byte_count)
		file_byte_count = file_byte_count + byte_count
	end
	local function append_text(text)
		--: is(text, String)
		--: returns()
		reserve_file_bytes(#text)
		file_bytes:write_string(file_byte_count, text)
		file_byte_count = file_byte_count + #text
	end

	-- What waits is written when the next one comes, as it has to say what becomes of it then.
	local shown_frame_pixels, pending_frame_pixels = memory.UInt32s(pixel_count), memory.UInt32s(pixel_count)
	local next_frame_pixels = memory.UInt32s(pixel_count)
	local has_shown_frame, has_pending_frame, was_shown_frame_cleared, written_frame_count = false, false, false, 0
	local pending_frame_duration_ms, unwritten_duration_ms = 0, 0 -- late_ms: how much longer the frames so far should have been shown than they say
	local frame_palette_indices = memory.Bytes(pixel_count)

	-- The colors that pixels have, or several colors that are the same in the bits that count. A place is used if its count isn't 0.
	--: ColorTable = { color_keys = memories.Int32s, color_pixel_counts = memories.Doubles, color_channel_sums = memories.Doubles, distinct_color_count = Number }
	local function create_color_table()
		--: returns(ColorTable)
		return { color_keys = memory.Int32s(COLOR_PLACES), color_pixel_counts = memory.Doubles(COLOR_PLACES), color_channel_sums = memory.Doubles(3 * COLOR_PLACES), distinct_color_count = 0 }
	end
	local counted_colors, spare_counted_colors = create_color_table(), create_color_table()
	local palette_index_by_table_place = memory.Bytes(COLOR_PLACES) -- which color of the frame's stands for a place, if all have one of their own
	local dropped_low_bit_count = 0 -- how many low bits of red, green and blue don't count
	local function find_color_place(searched_table, key)
		--: is(searched_table, ColorTable); is(key, Number)
		--: returns(Number)
		local place = multiplicative_hash(key, 15)
		while searched_table.color_pixel_counts:get(place) > 0 and searched_table.color_keys:get(place) ~= key do place = band(place + 1, COLOR_PLACES - 1) end
		return place
	end
	local function color_key_of_pixel(pixel)
		--: is(pixel, Number)
		--: returns(Number)
		return bor(lshift(rshift(band(pixel, 0xFF), dropped_low_bit_count), 16), lshift(rshift(band(rshift(pixel, 8), 0xFF), dropped_low_bit_count), 8), rshift(band(rshift(pixel, 16), 0xFF), dropped_low_bit_count))
	end
	-- Once there are more colors than MAX_COUNTED_COLORS, the lowest bit that still counted doesn't any more.
	local function count_less_exactly()
		--: returns()
		local from, to = counted_colors, spare_counted_colors
		to.color_pixel_counts:fill(0, COLOR_PLACES, 0)
		to.color_channel_sums:fill(0, 3 * COLOR_PLACES, 0)
		to.distinct_color_count = 0
		for i = 0, COLOR_PLACES - 1 do
			local count = from.color_pixel_counts:get(i)
			if count > 0 then
				local key = band(rshift(from.color_keys:get(i), 1), 0x7F7F7F)
				local place = find_color_place(to, key)
				if to.color_pixel_counts:get(place) == 0 then
					to.color_keys:set(place, key)
					to.distinct_color_count = to.distinct_color_count + 1
				end
				to.color_pixel_counts:set(place, to.color_pixel_counts:get(place) + count)
				for c = 0, 2 do to.color_channel_sums:set(3 * place + c, to.color_channel_sums:get(3 * place + c) + from.color_channel_sums:get(3 * i + c)) end
			end
		end
		counted_colors, spare_counted_colors = to, from
		dropped_low_bit_count = dropped_low_bit_count + 1
	end

	local frame_palette = memory.Bytes(768)
	local first_frame_palette = memory.Bytes(768) -- the colors of the first frame, which every frame can use
	local first_palette_color_count, first_palette_index_bit_count = 0, 0

	-- for each color's upper 6 bits each, the color of the frame that is closest, or -1
	local closest_palette_index_by_color = memory.Int16s(2 ^ 18)
	local dither_error_sums = memory.Int32s(6 * (width + 2))

	-- Whether the frame before is left to show here: nothing is to be seen, or the same as before. before: nil if there's nothing.
	local function is_pixel_unchanged(pixel, before)
		--: is(pixel, Number); is(before, Optional(Number))
		--: returns(Boolean)
		return pixel < HALF_ALPHA or before ~= nil and before >= HALF_ALPHA and band(pixel, 0xFFFFFF) == band(before, 0xFFFFFF)
	end

	local lzw_output_block, lzw_output_block_byte_count, lzw_pending_bits, lzw_pending_bit_count = memory.Bytes(255), 0, 0, 0
	local function append_lzw_code(code, code_size)
		--: is(code, Number); is(code_size, Number)
		--: returns()
		lzw_pending_bits = bor(lzw_pending_bits, lshift(code, lzw_pending_bit_count))
		lzw_pending_bit_count = lzw_pending_bit_count + code_size
		while lzw_pending_bit_count >= 8 do
			lzw_output_block:set(lzw_output_block_byte_count, band(lzw_pending_bits, 0xFF))
			lzw_output_block_byte_count = lzw_output_block_byte_count + 1
			lzw_pending_bits = rshift(lzw_pending_bits, 8)
			lzw_pending_bit_count = lzw_pending_bit_count - 8
			if lzw_output_block_byte_count == 255 then
				append_byte(255)
				append_bytes(lzw_output_block, 0, 255)
				lzw_output_block_byte_count = 0
			end
		end
	end
	local lzw_string_keys, lzw_codes = memory.Int32s(CODE_PLACES), memory.UInt16s(CODE_PLACES)
	-- LZW as GIF has it: codes grow from one bit more than the colors need to 12 bits, and then begin anew.
	local function append_lzw_compressed_indices(index_count, color_bits)
		--: is(index_count, Number); is(color_bits, Number)
		--: returns()
		local clear_code = 2 ^ color_bits
		local next_code, code_size, previous = clear_code + 2, color_bits + 1, frame_palette_indices:get(0)
		append_byte(color_bits)
		lzw_string_keys:fill(0, CODE_PLACES, -1)
		append_lzw_code(clear_code, code_size)
		for i = 1, index_count - 1 do
			local index = frame_palette_indices:get(i)
			local key = previous * 256 + index
			local place = multiplicative_hash(key, 19)
			local stored = lzw_string_keys:get(place)
			while stored >= 0 and stored ~= key do
				place = band(place + 1, CODE_PLACES - 1)
				stored = lzw_string_keys:get(place)
			end
			if stored == key then
				previous = lzw_codes:get(place)
			else
				append_lzw_code(previous, code_size)
				lzw_string_keys:set(place, key)
				lzw_codes:set(place, next_code)
				if next_code == 2 ^ code_size then code_size = code_size + 1 end
				next_code = next_code + 1
				if next_code == MAX_LZW_CODES then
					append_lzw_code(clear_code, code_size)
					lzw_string_keys:fill(0, CODE_PLACES, -1)
					next_code, code_size = clear_code + 2, color_bits + 1
				end
				previous = index
			end
		end
		append_lzw_code(previous, code_size)
		-- Whoever reads it has as many codes by now as were made here, one more than at any time before.
		if next_code == 2 ^ code_size then code_size = code_size + 1 end
		append_lzw_code(clear_code + 1, code_size)
		if lzw_pending_bit_count > 0 then append_lzw_code(0, 8 - lzw_pending_bit_count) end
		if lzw_output_block_byte_count > 0 then
			append_byte(lzw_output_block_byte_count)
			append_bytes(lzw_output_block, 0, lzw_output_block_byte_count)
			lzw_output_block_byte_count = 0
		end
		append_byte(0)
	end

	-- Gives each pixel of the rectangle the closest color, and spreads what is missing to its neighbors that come later
	-- (Floyd-Steinberg), in rows that go right and left in turn. strength: how much of it, of 256.
	local function dither(x0, y0, w, h, color_count, transparent_palette_index, strength, has_before)
		--: is(x0, Number); is(y0, Number); is(w, Number); is(h, Number); is(color_count, Number); is(transparent_palette_index, Number); is(strength, Number); is(has_before, Boolean)
		--: returns()
		local row, below = 0, 3 * (w + 2)
		-- Where a picture's colors lie outside of the chosen ones, what is missing adds up without end and comes out as specks further on.
		-- So a pixel is moved by no more than about as far as the colors are apart: 16 of 255 for 256 colors, more for fewer.
		local limit = min(floor(4096 / color_count), 128)
		local find_closest_palette_index = create_closest_palette_index_finder(frame_palette, color_count)
		closest_palette_index_by_color:fill(0, 2 ^ 18, -1)
		dither_error_sums:fill(0, 6 * (w + 2), 0)
		local function moved(value, error_index)
			--: is(value, Number); is(error_index, Number)
			--: returns(Number)
			-- errors * strength / 4096, rounded toward zero, without a branch: the sign of an error is random, which compiled code pays for.
			local product = dither_error_sums:get(error_index) * strength
			local sign = arshift(product, 31)
			local more = bxor(rshift(bxor(product, sign) - sign, 12), sign) - sign
			return max(0, min(255, value + max(-limit, min(limit, more))))
		end
		local function spread_error(step, x, channel, missing)
			--: is(step, Number); is(x, Number); is(channel, Number); is(missing, Number)
			--: returns()
			local i = row + 3 * (x + 1 + step) + channel
			dither_error_sums:set(i, dither_error_sums:get(i) + 7 * missing)
			i = below + 3 * (x + 1 - step) + channel
			dither_error_sums:set(i, dither_error_sums:get(i) + 3 * missing)
			i = below + 3 * (x + 1) + channel
			dither_error_sums:set(i, dither_error_sums:get(i) + 5 * missing)
			i = below + 3 * (x + 1 + step) + channel
			dither_error_sums:set(i, dither_error_sums:get(i) + missing)
		end
		for y = 0, h - 1 do
			local step = y % 2 == 1 and -1 or 1
			local x = step > 0 and 0 or w - 1
			for _ = 1, w do
				local at = (y0 + y) * width + x0 + x
				local pixel = pending_frame_pixels:get(at)
				if is_pixel_unchanged(pixel, has_before and shown_frame_pixels:get(at) or nil) then
					frame_palette_indices:set(y * w + x, transparent_palette_index)
				else
					local error_at = row + 3 * (x + 1)
					local red, green, blue = moved(band(pixel, 0xFF), error_at), moved(band(rshift(pixel, 8), 0xFF), error_at + 1), moved(band(rshift(pixel, 16), 0xFF), error_at + 2)
					local place = rshift(red, 2) * 4096 + rshift(green, 2) * 64 + rshift(blue, 2)
					local chosen = closest_palette_index_by_color:get(place)
					if chosen < 0 then
						chosen = find_closest_palette_index(red, green, blue)
						closest_palette_index_by_color:set(place, chosen)
					end
					frame_palette_indices:set(y * w + x, chosen)
					spread_error(step, x, 0, red - frame_palette:get(3 * chosen))
					spread_error(step, x, 1, green - frame_palette:get(3 * chosen + 1))
					spread_error(step, x, 2, blue - frame_palette:get(3 * chosen + 2))
				end
				x = x + step
			end
			row, below = below, row
			dither_error_sums:fill(below, 3 * (w + 2), 0)
		end
	end

	local function append_gif_header()
		--: returns()
		append_text("GIF89a")
		append_uint16(width)
		append_uint16(height)
		append_byte(0xF0 + first_palette_index_bit_count - 1)
		append_uint16(0)
		append_bytes(first_frame_palette, 0, 3 * 2 ^ first_palette_index_bit_count)
		-- Programs take this number as how often it's played again, and none as once.
		if is_animation and requested_image.loop_count ~= 1 then
			append_text("\33\255\11NETSCAPE2.0\3\1")
			append_uint16(requested_image.loop_count > 0 and requested_image.loop_count - 1 or 0)
			append_byte(0)
		end
		-- https://www.color.org/specification/ICC.1-2022-05.pdf, B.6
		local icc_profile = requested_image.icc_profile
		if icc_profile then
			append_text("\33\255\11ICCRGBG1012")
			for from = 1, #icc_profile, 255 do
				local part = icc_profile:sub(from, from + 254)
				append_byte(#part)
				append_text(part)
			end
			append_byte(0)
		end
		-- XMP Specification Part 3, 1.1.2: it isn't in blocks, so a program that doesn't know it takes its bytes for their lengths, and
		-- the 258 bytes after it lead any such reading to their end. A zero byte in it would end it early.
		local xmp_packet = requested_image.xmp_packet
		if xmp_packet and not xmp_packet:find("\0", 1, true) then
			append_text("\33\255\11XMP DataXMP")
			append_text(xmp_packet)
			append_byte(1)
			for i = 255, 0, -1 do append_byte(i) end
			append_byte(0)
		end
	end

	local function color_bits_for(color_count)
		--: is(color_count, Number)
		--: returns(Number)
		local bit_count = 1
		while 2 ^ bit_count < color_count do bit_count = bit_count + 1 end
		return bit_count
	end

	-- Writes the frame that waits. disposal: what becomes of it when the next one comes.
	local function write_pending_frame(disposal)
		--: is(disposal, Number)
		--: returns()
		local has_before = has_shown_frame and not was_shown_frame_cleared
		local function is_unchanged_at(at)
			--: is(at, Number)
			--: returns(Boolean)
			return is_pixel_unchanged(pending_frame_pixels:get(at), has_before and shown_frame_pixels:get(at) or nil)
		end
		local x0, y0, w, h = 0, 0, width, height
		-- A frame that is cleared afterwards has to cover everything, as only what it covers is.
		if has_before and disposal ~= FRAME_IS_CLEARED then
			local x1, y1 = -1, -1
			x0, y0 = width, height
			for y = 0, height - 1 do
				for x = 0, width - 1 do
					if not is_unchanged_at(y * width + x) then
						x0, x1, y0, y1 = min(x0, x), max(x1, x), min(y0, y), y
					end
				end
			end
			if x1 < 0 then x0, y0, x1, y1 = 0, 0, 0, 0 end
			w, h = x1 - x0 + 1, y1 - y0 + 1
		end

		counted_colors.color_pixel_counts:fill(0, COLOR_PLACES, 0)
		counted_colors.color_channel_sums:fill(0, 3 * COLOR_PLACES, 0)
		counted_colors.distinct_color_count, dropped_low_bit_count = 0, 0
		local has_unchanged_pixels, last_key, last_place = false, -1, 0
		for y = y0, y0 + h - 1 do
			for x = x0, x0 + w - 1 do
				local at = y * width + x
				if is_unchanged_at(at) then
					has_unchanged_pixels = true
				else
					local pixel = pending_frame_pixels:get(at)
					local key = color_key_of_pixel(pixel)
					if key ~= last_key then
						local place = find_color_place(counted_colors, key)
						while counted_colors.color_pixel_counts:get(place) == 0 and counted_colors.distinct_color_count == MAX_COUNTED_COLORS do
							count_less_exactly()
							key = color_key_of_pixel(pixel)
							place = find_color_place(counted_colors, key)
						end
						if counted_colors.color_pixel_counts:get(place) == 0 then
							counted_colors.color_keys:set(place, key)
							counted_colors.distinct_color_count = counted_colors.distinct_color_count + 1
						end
						last_key, last_place = key, place
					end
					counted_colors.color_pixel_counts:set(last_place, counted_colors.color_pixel_counts:get(last_place) + 1)
					local sums, sum_at = counted_colors.color_channel_sums, 3 * last_place
					sums:set(sum_at, sums:get(sum_at) + band(pixel, 0xFF))
					sums:set(sum_at + 1, sums:get(sum_at + 1) + band(rshift(pixel, 8), 0xFF))
					sums:set(sum_at + 2, sums:get(sum_at + 2) + band(rshift(pixel, 16), 0xFF))
				end
			end
		end
		local max_colors = 16 + floor(240 * quality / 100)
		if has_unchanged_pixels then max_colors = min(max_colors, 255) end

		local color_count, transparent_palette_index, has_own_colors = 0, 0, true
		if dropped_low_bit_count == 0 and counted_colors.distinct_color_count <= max_colors then
			-- Each color has a place of its own, so the frame is exact.
			for i = 0, COLOR_PLACES - 1 do
				if counted_colors.color_pixel_counts:get(i) > 0 then
					local key = counted_colors.color_keys:get(i)
					palette_index_by_table_place:set(i, color_count)
					frame_palette:set(3 * color_count, rshift(key, 16))
					frame_palette:set(3 * color_count + 1, band(rshift(key, 8), 0xFF))
					frame_palette:set(3 * color_count + 2, band(key, 0xFF))
					color_count = color_count + 1
				end
			end
			if written_frame_count > 0 then
				local first_index_by_key = {} --: is(first_index_by_key, Map(Number, Number))
				for k = first_palette_color_count - 1, 0, -1 do
					first_index_by_key[first_frame_palette:get(3 * k) * 65536 + first_frame_palette:get(3 * k + 1) * 256 + first_frame_palette:get(3 * k + 2)] = k
				end
				local are_all_in_first = not has_unchanged_pixels or first_palette_color_count < 2 ^ first_palette_index_bit_count
				for i = 0, COLOR_PLACES - 1 do
					if counted_colors.color_pixel_counts:get(i) > 0 and not first_index_by_key[counted_colors.color_keys:get(i)] then are_all_in_first = false end
				end
				if are_all_in_first then
					has_own_colors = false
					for i = 0, COLOR_PLACES - 1 do
						if counted_colors.color_pixel_counts:get(i) > 0 then palette_index_by_table_place:set(i, first_index_by_key[counted_colors.color_keys:get(i)] or 0) end
					end
					color_count = first_palette_color_count
				end
			end
			transparent_palette_index = color_count
			for y = 0, h - 1 do
				for x = 0, w - 1 do
					local at = (y0 + y) * width + x0 + x
					frame_palette_indices:set(y * w + x, is_unchanged_at(at) and transparent_palette_index or palette_index_by_table_place:get(find_color_place(counted_colors, color_key_of_pixel(pending_frame_pixels:get(at)))))
				end
			end
		else
			local points = {} --: is(points, List(ColorPoint))
			for i = 0, COLOR_PLACES - 1 do
				local count = counted_colors.color_pixel_counts:get(i)
				if count > 0 then
					points[#points + 1] = { point_pixel_count = count, mean_red = counted_colors.color_channel_sums:get(3 * i) / count, mean_green = counted_colors.color_channel_sums:get(3 * i + 1) / count, mean_blue = counted_colors.color_channel_sums:get(3 * i + 2) / count }
				end
			end
			color_count = choose_palette(memory, points, max_colors, floor(requested_image.effort / 2), frame_palette)
			transparent_palette_index = color_count
			dither(x0, y0, w, h, color_count, transparent_palette_index, floor(quality * 256 / 100), has_before)
		end

		local transparent_color_count = has_unchanged_pixels and 1 or 0
		local color_bits = first_palette_index_bit_count
		if written_frame_count == 0 then
			first_frame_palette:fill(0, 768, 0)
			first_frame_palette:copy(0, frame_palette, 0, 3 * color_count)
			first_palette_color_count = color_count
			first_palette_index_bit_count = color_bits_for(color_count + transparent_color_count)
			color_bits = first_palette_index_bit_count
			append_gif_header()
			has_own_colors = false
		elseif has_own_colors then
			color_bits = color_bits_for(color_count + transparent_color_count)
		end

		local hundredths = 0
		if is_animation then
			-- Rounded, and what that leaves is made up for by the frames after it.
			local ms = pending_frame_duration_ms + unwritten_duration_ms
			hundredths = min(floor((ms + 5) / 10), 65535)
			unwritten_duration_ms = (hundredths < 2 or hundredths == 65535) and 0 or ms - 10 * hundredths
			hundredths = max(hundredths, 2)
		end
		append_text("\33\249\4")
		append_byte(disposal * 4 + transparent_color_count)
		append_uint16(hundredths)
		append_byte(has_unchanged_pixels and transparent_palette_index or 0)
		append_byte(0)
		append_byte(0x2C)
		append_uint16(x0)
		append_uint16(y0)
		append_uint16(w)
		append_uint16(h)
		append_byte(has_own_colors and 0x80 + color_bits - 1 or 0)
		if has_own_colors then
			append_bytes(frame_palette, 0, 3 * color_count)
			for _ = 1, 3 * (2 ^ color_bits - color_count) do append_byte(0) end
		end
		append_lzw_compressed_indices(w * h, max(color_bits, 2))

		shown_frame_pixels, pending_frame_pixels = pending_frame_pixels, shown_frame_pixels
		has_shown_frame, has_pending_frame = true, false
		was_shown_frame_cleared = disposal == FRAME_IS_CLEARED
		written_frame_count = written_frame_count + 1
	end

	local gif_writer = { add_gif_frame = function(pixels, duration_ms)
		next_frame_pixels:bytes():copy(0, pixels, 0, 4 * pixel_count)
		if has_pending_frame then
			-- It can only stay if the next one hides it or shows it everywhere, as a frame can't make transparent what is there.
			local disposal = FRAME_STAYS
			for i = 0, pixel_count - 1 do
				if next_frame_pixels:get(i) < HALF_ALPHA and pending_frame_pixels:get(i) >= HALF_ALPHA then
					disposal = FRAME_IS_CLEARED
					break
				end
			end
			write_pending_frame(disposal)
		end
		pending_frame_pixels, next_frame_pixels = next_frame_pixels, pending_frame_pixels
		pending_frame_duration_ms, has_pending_frame = duration_ms, true
	end, finish_gif_file = function()
		write_pending_frame(NOTHING_FOLLOWS)
		append_byte(0x3B)
		return file_bytes:subarray(0, file_byte_count)
	end } --: is(gif_writer, GifWriter)
	return gif_writer
end

return M
