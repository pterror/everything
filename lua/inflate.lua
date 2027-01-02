-- Decompresses zlib and gzip data and calculates CRC-32 checksums, without a C library. RFC 1950, RFC 1951 and RFC 1952.
--
-- inflate(memory) -> { decoder, decompress, crc32 }. memory: bind.memory
-- decoder(): Returns a decoder for data that arrives in chunks. It detects the format. Several gzip members can follow each other.
--   ignore_input_after_first_stream(): The first stream or member ends the data, and what follows it isn't looked at. Before the first push.
--   push(data, emit): Decodes the next chunk and calls emit(chunk) with the results. Returns true, or nil and an error message.
--   finish(): Has to be called after the last chunk. Returns true, or nil and an error message if the data is incomplete.
-- decompress(data, max_size): Returns the decoded data, or nil and an error message. More than max_size decoded bytes are an error.
-- crc32(crc, data): Returns the checksum of data. To calculate it in parts, pass the checksum of the previous part, otherwise 0.
local bit = require("bit")
local memories = require("bind.memory")

--: local Bytes = memories.Bytes
local band, bor, bxor, lshift, rshift = bit.band, bit.bor, bit.bxor, bit.lshift, bit.rshift

-- The maximum distance of a match, how much is decoded before it is emitted, and the maximum length of a match.
local WINDOW_SIZE, CHUNK_SIZE, MAX_MATCH_LENGTH = 32768, 65536, 258
-- How much input decompress decodes before it checks the size again. A byte of input can become 1,032 bytes.
local INPUT_CHUNK_SIZE = 4096
-- The order in which a block stores the lengths of the codes for code lengths.
local CODE_LENGTH_ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }
-- Flags in the header of a gzip member.
local HAS_CRC, HAS_EXTRA, HAS_NAME, HAS_COMMENT = 2, 4, 8, 16
-- The result of a step that has succeeded.
local CONTINUE = ""

return function(memory)
	--: is(memory, memories.Memory)
	local new_bytes, new_shorts, new_integers = memory.Bytes, memory.UInt16s, memory.Int32s
	local inflate = {}

	-- The lowest value and the number of extra bits, by symbol for a length (from 257) and symbol for a distance.
	local length_base, length_extra, distance_base, distance_extra = new_shorts(32), new_bytes(32), new_shorts(32), new_bytes(32)
	do
		local base = 3
		for symbol = 0, 27 do
			local extra = symbol < 8 and 0 or rshift(symbol, 2) - 1
			length_base:set(symbol, base)
			length_extra:set(symbol, extra)
			base = base + lshift(1, extra)
		end
		length_base:set(28, MAX_MATCH_LENGTH)
		base = 1
		for symbol = 0, 29 do
			local extra = symbol < 4 and 0 or rshift(symbol, 1) - 1
			distance_base:set(symbol, base)
			distance_extra:set(symbol, extra)
			base = base + lshift(1, extra)
		end
	end

	local crc_table = new_integers(256)
	for byte = 0, 255 do
		local value = byte
		for _ = 1, 8 do
			value = band(value, 1) ~= 0 and bxor(rshift(value, 1), 0xEDB88320) or rshift(value, 1)
		end
		crc_table:set(byte, bit.tobit(value))
	end

	function inflate.crc32(crc, data)
		--: is(crc, Number); is(data, String)
		--: returns(Number)
		local value = bit.bnot(crc)
		for index = 1, #data do
			value = bxor(rshift(value, 8), crc_table:get(band(bxor(value, data:byte(index) or 0), 255)))
		end
		return bit.bnot(value) % 2 ^ 32
	end

	-- Fills code_table for symbol_count symbols, whose code lengths start at start_index in code_lengths. By the next `width` bits of the
	-- input, the table has symbol * 16 + length of its code, or 0 if no code matches. Returns `width`, the length of the longest code, or nil
	-- if the lengths don't form a valid code.
	local function build_code_table(code_table, code_lengths, start_index, symbol_count)
		--: is(code_table, memories.UInt16s); is(code_lengths, Bytes); is(start_index, Number); is(symbol_count, Number)
		--: returns(Optional(Number))
		local length_counts, next_code = {}, {}
		--: is(length_counts, List(Number)); is(next_code, List(Number))
		for length = 1, 15 do
			length_counts[length] = 0
		end
		for index = start_index, start_index + symbol_count - 1 do
			local length = code_lengths:get(index)
			if length > 0 then
				length_counts[length] = (length_counts[length] or 0) + 1
			end
		end
		local code, width, unused_code_count, used_symbol_count = 0, 0, 1, 0
		for length = 1, 15 do
			local code_count = length_counts[length] or 0
			next_code[length] = code
			code = (code + code_count) * 2
			unused_code_count = unused_code_count * 2 - code_count
			if unused_code_count < 0 then
				return nil
			end
			used_symbol_count = used_symbol_count + code_count
			if code_count > 0 then
				width = length
			end
		end
		-- An incomplete code is only valid if it has no symbols, or a single one with a length of 1.
		if unused_code_count > 0 and (used_symbol_count > 1 or width > 1) then
			return nil
		end
		local table_size = lshift(1, width)
		for index = 0, table_size - 1 do
			code_table:set(index, 0)
		end
		for symbol = 0, symbol_count - 1 do
			local length = code_lengths:get(start_index + symbol)
			if length > 0 then
				local remaining_code, reversed_code = next_code[length] or 0, 0
				next_code[length] = remaining_code + 1
				for _ = 1, length do
					reversed_code = bor(lshift(reversed_code, 1), band(remaining_code, 1))
					remaining_code = rshift(remaining_code, 1)
				end
				for index = reversed_code, table_size - 1, lshift(1, length) do
					code_table:set(index, symbol * 16 + length)
				end
			end
		end
		return width
	end

	local fixed_lengths = new_bytes(320)
	for symbol = 0, 287 do
		fixed_lengths:set(symbol, symbol < 144 and 8 or symbol < 256 and 9 or symbol < 280 and 7 or 8)
	end
	for symbol = 288, 319 do
		fixed_lengths:set(symbol, 5)
	end

	-- Fields of a decoder:
	--   input, input_position: The input that was received, and the position of its next byte.
	--   bit_buffer, bit_count: Bits that were taken from the input but not used yet. Between steps they are fewer than 8, so whole bytes start
	--     at input_position.
	--   output, output_size: The last decoded bytes. emitted_size of them were passed to emit.
	--   total_size: How many bytes of the current member were emitted, modulo 2^32.
	--   step: What to decode next: "header", "block", "stored", "codes" or "trailer". "ignore": nothing, whatever follows.
	--   checksum, checksum_high: The CRC-32 of a gzip member, or the two sums of the Adler-32 of zlib data.
	--   literal_codes, distance_codes: Tables of build_code_table, with their widths.
	--   remaining_stored_bytes: Of the current stored block.
	--   is_finished: Whether the input can end here.
	local Decoder = {}
	Decoder.__index = Decoder

	function inflate.create_decoder()
		return setmetatable({ is_input_after_first_stream_ignored = false, input = "", input_position = 1, bit_buffer = 0, bit_count = 0, output = new_bytes(CHUNK_SIZE + WINDOW_SIZE + MAX_MATCH_LENGTH), output_size = 0,
			emitted_size = 0, total_size = 0, step = "header", is_gzip = false, is_last_block = false, checksum = 0, checksum_high = 0, remaining_stored_bytes = 0,
			code_lengths = new_bytes(320), literal_codes = new_shorts(32768), distance_codes = new_shorts(32768),
			literal_code_width = 0, distance_code_width = 0, is_finished = false, error_message = "" }, Decoder)
	end

	function Decoder:ignore_input_after_first_stream()
		--: returns()
		self.is_input_after_first_stream_ignored = true
	end

	-- Returns the next bits of the input, at most 16, or nil if the input ends before.
	function Decoder:read_bits(count)
		--: is(count, Number)
		--: returns(Optional(Number))
		local bit_buffer, bit_count = self.bit_buffer, self.bit_count
		while bit_count < count do
			local byte = self.input:byte(self.input_position)
			if not byte then
				self.bit_buffer, self.bit_count = bit_buffer, bit_count
				return nil
			end
			bit_buffer = bor(bit_buffer, lshift(byte, bit_count))
			bit_count = bit_count + 8
			self.input_position = self.input_position + 1
		end
		self.bit_buffer, self.bit_count = rshift(bit_buffer, count), bit_count - count
		return band(bit_buffer, lshift(1, count) - 1)
	end

	-- Emits the decoded bytes that weren't emitted yet, and keeps only as many as a match can refer to.
	function Decoder:flush(emit)
		--: is(emit, Function({ String }, {}))
		--: returns()
		local count = self.output_size - self.emitted_size
		if count > 0 then
			local output = self.output
			if self.is_gzip then
				local checksum = self.checksum
				for index = self.emitted_size, self.output_size - 1 do
					checksum = bxor(rshift(checksum, 8), crc_table:get(band(bxor(checksum, output:get(index)), 255)))
				end
				self.checksum = checksum
			else
				local low_sum, high_sum = self.checksum, self.checksum_high
				local index = self.emitted_size
				while index < self.output_size do
					-- Reduced often enough that the sums stay below 2^53.
					local end_index = math.min(index + 65536, self.output_size)
					for output_index = index, end_index - 1 do
						low_sum = low_sum + output:get(output_index)
						high_sum = high_sum + low_sum
					end
					low_sum, high_sum, index = low_sum % 65521, high_sum % 65521, end_index
				end
				self.checksum, self.checksum_high = low_sum, high_sum
			end
			self.total_size = (self.total_size + count) % 2 ^ 32
			emit(output:text(self.emitted_size, count))
		end
		if self.output_size > WINDOW_SIZE then
			self.output:copy(0, self.output, self.output_size - WINDOW_SIZE, WINDOW_SIZE)
			self.output_size = WINDOW_SIZE
		end
		self.emitted_size = self.output_size
	end

	-- The functions for the steps. They return CONTINUE, an error message, or nil if more input is needed. With more input, "stored" and
	-- "codes" continue where they stopped, and the other steps are repeated from their start.
	function Decoder:read_header()
		--: returns(Optional(String))
		local start_position = self.input_position
		local first_byte, second_byte = self:read_bits(8), self:read_bits(8)
		if not first_byte or not second_byte then
			return nil
		end
		self.output_size, self.emitted_size, self.total_size, self.is_last_block = 0, 0, 0, false
		if first_byte ~= 31 or second_byte ~= 139 then
			if band(first_byte, 15) ~= 8 or rshift(first_byte, 4) > 7 or (first_byte * 256 + second_byte) % 31 ~= 0 then
				return "incorrect header check"
			elseif band(second_byte, 32) ~= 0 then
				return "needs a dictionary"
			end
			self.is_gzip, self.checksum, self.checksum_high, self.step = false, 1, 0, "block"
			return CONTINUE
		end
		local method, flags = self:read_bits(8), self:read_bits(8)
		if not method or not flags then
			return nil
		elseif method ~= 8 then
			return "unknown compression method"
		elseif flags >= 32 then
			return "unknown header flags set"
		end
		-- Skips the modification time and two bytes about the compression and the operating system. bit_count is 0 here.
		local position = self.input_position + 6
		if band(flags, HAS_EXTRA) ~= 0 then
			local low_byte, high_byte = self.input:byte(position, position + 1)
			if not low_byte or not high_byte then
				return nil
			end
			position = position + 2 + low_byte + high_byte * 256
		end
		for _, flag in ipairs({ HAS_NAME, HAS_COMMENT }) do
			if band(flags, flag) ~= 0 then
				local terminator_position = self.input:find("\0", position, true)
				if not terminator_position then
					return nil
				end
				position = terminator_position + 1
			end
		end
		if band(flags, HAS_CRC) ~= 0 then
			local low_byte, high_byte = self.input:byte(position, position + 1)
			if not low_byte or not high_byte then
				return nil
			elseif low_byte + high_byte * 256 ~= inflate.crc32(0, self.input:sub(start_position, position - 1)) % 65536 then
				return "header crc mismatch"
			end
			position = position + 2
		end
		if position > #self.input + 1 then
			return nil
		end
		self.input_position, self.is_gzip, self.checksum, self.step = position, true, -1, "block"
		return CONTINUE
	end

	function Decoder:read_block_header()
		--: returns(Optional(String))
		local is_last_bit, block_type = self:read_bits(1), self:read_bits(2)
		if not is_last_bit or not block_type then
			return nil
		end
		self.is_last_block = is_last_bit == 1
		if block_type == 0 then
			self:read_bits(self.bit_count % 8)
			local byte_count, inverted_byte_count = self:read_bits(16), self:read_bits(16)
			if not byte_count or not inverted_byte_count then
				return nil
			elseif byte_count + inverted_byte_count ~= 65535 then
				return "invalid stored block lengths"
			end
			self.remaining_stored_bytes, self.step = byte_count, "stored"
			return CONTINUE
		elseif block_type == 1 then
			self.literal_code_width = build_code_table(self.literal_codes, fixed_lengths, 0, 288) or 0
			self.distance_code_width = build_code_table(self.distance_codes, fixed_lengths, 288, 32) or 0
			self.step = "codes"
			return CONTINUE
		elseif block_type == 3 then
			return "invalid block type"
		end
		local literal_count, distance_count, code_length_count = self:read_bits(5), self:read_bits(5), self:read_bits(4)
		if not literal_count or not distance_count or not code_length_count then
			return nil
		end
		literal_count, distance_count = literal_count + 257, distance_count + 1
		if literal_count > 286 or distance_count > 30 then
			return "too many length or distance symbols"
		end
		local code_lengths = self.code_lengths
		for index, symbol in ipairs(CODE_LENGTH_ORDER) do
			local length = index > code_length_count + 4 and 0 or self:read_bits(3)
			if not length then
				return nil
			end
			code_lengths:set(symbol, length)
		end
		local width = build_code_table(self.literal_codes, code_lengths, 0, 19)
		if not width or width == 0 then
			return "invalid code lengths set"
		end
		local index, previous_length = 0, 0
		while index < literal_count + distance_count do
			-- Near the end of the input there can be fewer than `width` bits, but still a complete code.
			local bit_buffer, bit_count = self.bit_buffer, self.bit_count
			while bit_count < width do
				local byte = self.input:byte(self.input_position)
				if not byte then
					break
				end
				bit_buffer = bor(bit_buffer, lshift(byte, bit_count))
				bit_count = bit_count + 8
				self.input_position = self.input_position + 1
			end
			local entry = self.literal_codes:get(band(bit_buffer, lshift(1, width) - 1))
			local length, symbol = band(entry, 15), rshift(entry, 4)
			if length > bit_count or entry == 0 and bit_count < width then
				return nil
			elseif entry == 0 then
				return "invalid code lengths set"
			end
			self.bit_buffer, self.bit_count = rshift(bit_buffer, length), bit_count - length
			local repeat_count = 1
			if symbol < 16 then
				previous_length = symbol
			else
				if symbol == 16 and index == 0 then
					return "invalid bit length repeat"
				end
				local extra_repeat_count = self:read_bits(symbol == 16 and 2 or symbol == 17 and 3 or 7)
				if not extra_repeat_count then
					return nil
				end
				repeat_count = extra_repeat_count + (symbol == 18 and 11 or 3)
				if symbol ~= 16 then
					previous_length = 0
				end
				if index + repeat_count > literal_count + distance_count then
					return "invalid bit length repeat"
				end
			end
			for _ = 1, repeat_count do
				code_lengths:set(index, previous_length)
				index = index + 1
			end
		end
		if code_lengths:get(256) == 0 then
			return "invalid code -- missing end-of-block"
		end
		local literal_code_width = build_code_table(self.literal_codes, code_lengths, 0, literal_count)
		if not literal_code_width then
			return "invalid literal/lengths set"
		end
		local distance_code_width = build_code_table(self.distance_codes, code_lengths, literal_count, distance_count)
		if not distance_code_width then
			return "invalid distances set"
		end
		self.literal_code_width, self.distance_code_width, self.step = literal_code_width, distance_code_width, "codes"
		return CONTINUE
	end

	function Decoder:copy_stored(emit)
		--: is(emit, Function({ String }, {}))
		--: returns(Optional(String))
		local input, output = self.input, self.output
		while self.remaining_stored_bytes > 0 do
			local byte_count = math.min(self.remaining_stored_bytes, #input - self.input_position + 1, WINDOW_SIZE)
			if byte_count == 0 then
				return nil
			end
			local source_position, destination_offset = self.input_position, self.output_size
			for index = 0, byte_count - 1 do
				output:set(destination_offset + index, input:byte(source_position + index) or 0)
			end
			self.input_position, self.output_size, self.remaining_stored_bytes = source_position + byte_count, destination_offset + byte_count, self.remaining_stored_bytes - byte_count
			if self.output_size >= CHUNK_SIZE then
				self:flush(emit)
			end
		end
		self.step = self.is_last_block and "trailer" or "block"
		return CONTINUE
	end

	function Decoder:decode_symbols(emit)
		--: is(emit, Function({ String }, {}))
		--: returns(Optional(String))
		local input, output, literal_codes, distance_codes = self.input, self.output, self.literal_codes, self.distance_codes
		local literal_mask, distance_mask = lshift(1, self.literal_code_width) - 1, lshift(1, self.distance_code_width) - 1
		local input_position, bit_buffer, bit_count, output_size = self.input_position, self.bit_buffer, self.bit_count, self.output_size
		local input_size = #input
		local error_message
		--: is(error_message, Optional(String))
		local is_block_finished = false
		while true do
			if output_size >= CHUNK_SIZE then
				self.output_size = output_size
				self:flush(emit)
				output_size = self.output_size
			end
			-- If the input ends within this symbol, decoding continues here.
			local saved_position, saved_bit_buffer, saved_bit_count = input_position, bit_buffer, bit_count
			while bit_count <= 24 and input_position <= input_size do
				bit_buffer = bor(bit_buffer, lshift(input:byte(input_position) or 0, bit_count))
				bit_count = bit_count + 8
				input_position = input_position + 1
			end
			local entry = literal_codes:get(band(bit_buffer, literal_mask))
			local length, symbol = band(entry, 15), rshift(entry, 4)
			if entry == 0 or length > bit_count then
				if entry == 0 and bit_count >= 15 then
					error_message = "invalid literal/length code"
				end
				input_position, bit_buffer, bit_count = saved_position, saved_bit_buffer, saved_bit_count
				break
			end
			bit_buffer, bit_count = rshift(bit_buffer, length), bit_count - length
			if symbol < 256 then
				output:set(output_size, symbol)
				output_size = output_size + 1
			elseif symbol == 256 then
				is_block_finished = true
				break
			elseif symbol > 285 then
				error_message = "invalid literal/length code"
				break
			else
				local extra_bits = length_extra:get(symbol - 257)
				local match_length = length_base:get(symbol - 257) + band(bit_buffer, lshift(1, extra_bits) - 1)
				bit_buffer, bit_count = rshift(bit_buffer, extra_bits), bit_count - extra_bits
				while bit_count >= 0 and bit_count <= 24 and input_position <= input_size do
					bit_buffer = bor(bit_buffer, lshift(input:byte(input_position) or 0, bit_count))
					bit_count = bit_count + 8
					input_position = input_position + 1
				end
				local distance_entry = distance_codes:get(band(bit_buffer, distance_mask))
				local distance_code_length, distance_symbol = band(distance_entry, 15), rshift(distance_entry, 4)
				if distance_entry == 0 or distance_code_length > bit_count then
					if distance_entry == 0 and bit_count >= 15 then
						error_message = "invalid distance code"
					end
					input_position, bit_buffer, bit_count = saved_position, saved_bit_buffer, saved_bit_count
					break
				elseif distance_symbol > 29 then
					error_message = "invalid distance code"
					break
				end
				bit_buffer, bit_count = rshift(bit_buffer, distance_code_length), bit_count - distance_code_length
				while bit_count <= 24 and input_position <= input_size do
					bit_buffer = bor(bit_buffer, lshift(input:byte(input_position) or 0, bit_count))
					bit_count = bit_count + 8
					input_position = input_position + 1
				end
				local distance_extra_bits = distance_extra:get(distance_symbol)
				if distance_extra_bits > bit_count then
					input_position, bit_buffer, bit_count = saved_position, saved_bit_buffer, saved_bit_count
					break
				end
				local distance = distance_base:get(distance_symbol) + band(bit_buffer, lshift(1, distance_extra_bits) - 1)
				bit_buffer, bit_count = rshift(bit_buffer, distance_extra_bits), bit_count - distance_extra_bits
				if distance > output_size then
					error_message = "invalid distance too far back"
					break
				end
				for index = output_size, output_size + match_length - 1 do
					output:set(index, output:get(index - distance))
				end
				output_size = output_size + match_length
			end
		end
		local unused_byte_count = rshift(bit_count, 3)
		self.input_position, self.bit_buffer, self.bit_count, self.output_size = input_position - unused_byte_count, band(bit_buffer, lshift(1, bit_count - unused_byte_count * 8) - 1), bit_count - unused_byte_count * 8, output_size
		if error_message then
			return error_message
		elseif not is_block_finished then
			return nil
		end
		self.step = self.is_last_block and "trailer" or "block"
		return CONTINUE
	end

	-- Returns the next four bytes as a number, or nil if the input ends before.
	function Decoder:read_uint32(is_big_endian)
		--: is(is_big_endian, Boolean)
		--: returns(Optional(Number))
		local byte_1, byte_2, byte_3, byte_4 = self:read_bits(8), self:read_bits(8), self:read_bits(8), self:read_bits(8)
		if not byte_1 or not byte_2 or not byte_3 or not byte_4 then
			return nil
		elseif is_big_endian then
			byte_1, byte_2, byte_3, byte_4 = byte_4, byte_3, byte_2, byte_1
		end
		return byte_1 + byte_2 * 2 ^ 8 + byte_3 * 2 ^ 16 + byte_4 * 2 ^ 24
	end

	function Decoder:read_trailer(emit)
		--: is(emit, Function({ String }, {}))
		--: returns(Optional(String))
		self:read_bits(self.bit_count % 8)
		local expected_checksum = self:read_uint32(not self.is_gzip)
		local expected_size = not self.is_gzip and 0 or self:read_uint32(false)
		if not expected_checksum or not expected_size then
			return nil
		end
		self:flush(emit)
		local actual_checksum = self.is_gzip and bit.bnot(self.checksum) % 2 ^ 32 or self.checksum_high * 65536 + self.checksum
		if expected_checksum ~= actual_checksum then
			return "incorrect data check"
		elseif self.is_gzip and expected_size ~= self.total_size then
			return "incorrect length check"
		end
		self.step, self.is_finished = self.is_input_after_first_stream_ignored and "ignore" or "header", true
		return CONTINUE
	end

	function Decoder:push(data, emit)
		--: is(data, String); is(emit, Function({ String }, {}))
		--: returns(Optional(Boolean), Optional(String))
		if self.error_message ~= "" then
			return nil, self.error_message
		end
		self.input = self.input:sub(self.input_position) .. data
		self.input_position = 1
		while self.input_position <= #self.input or self.bit_count > 0 or not self.is_finished do
			local step, saved_position, saved_bit_buffer, saved_bit_count = self.step, self.input_position, self.bit_buffer, self.bit_count
			if step == "ignore" then
				self.input_position, self.bit_buffer, self.bit_count = #self.input + 1, 0, 0
				break
			end
			if step == "header" and saved_position <= #self.input then
				self.is_finished = false
			end
			local step_result
			--: is(step_result, Optional(String))
			if step == "header" then
				step_result = self:read_header()
			elseif step == "block" then
				step_result = self:read_block_header()
			elseif step == "stored" then
				step_result = self:copy_stored(emit)
			elseif step == "codes" then
				step_result = self:decode_symbols(emit)
			else
				step_result = self:read_trailer(emit)
			end
			if step_result == nil then
				if step ~= "stored" and step ~= "codes" then
					self.input_position, self.bit_buffer, self.bit_count = saved_position, saved_bit_buffer, saved_bit_count
				end
				break
			elseif step_result ~= CONTINUE then
				self.error_message = "inflate: " .. step_result
				return nil, self.error_message
			end
		end
		if self.step == "codes" or self.step == "stored" then
			self:flush(emit)
		end
		return true
	end

	function Decoder:finish()
		--: returns(Optional(Boolean), Optional(String))
		if self.error_message ~= "" then
			return nil, self.error_message
		elseif not self.is_finished or self.input_position <= #self.input then
			return nil, "compressed data is truncated"
		end
		return true
	end

	function inflate.decompress(data, max_size)
		--: is(data, String); is(max_size, Number)
		--: returns(Optional(String), Optional(String))
		local decoder = inflate.create_decoder()
		local parts, size = {}, 0
		--: is(parts, List(String))
		local function add(chunk)
			--: is(chunk, String)
			size = size + #chunk
			if size <= max_size then parts[#parts + 1] = chunk end
		end
		for start_index = 1, #data, INPUT_CHUNK_SIZE do
			local is_ok, error_message = decoder:push(data:sub(start_index, start_index + INPUT_CHUNK_SIZE - 1), add)
			if not is_ok then return nil, error_message end
			if size > max_size then return nil, "decompressed data is larger than " .. max_size .. " bytes" end
		end
		local is_complete, error_message = decoder:finish()
		if not is_complete then return nil, error_message end
		if size > max_size then return nil, "decompressed data is larger than " .. max_size .. " bytes" end
		return table.concat(parts), nil
	end

	return inflate
end
