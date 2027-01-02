-- The parts that every PNG file is made of (PNG, third edition: https://www.w3.org/TR/png-3/), for the modules that write one.
local create_inflate = require("inflate")
local memories = require("bind.memory")

local floor = math.floor

local M = {}

-- data: without the length and the checksum.
--: PngChunk = { chunk_type = String, data = String }
--: PngChunkEncoder = { encode_chunk = Function({ String, String }, { String }) }

-- The bytes that a PNG file begins with (5.2).
M.SIGNATURE = "\137PNG\r\n\26\n"

-- The types of the chunks that say what the colors mean (11.3.2). A file that has one of them must not get a contradicting sRGB chunk.
local COLOR_CHUNK_TYPES = { gAMA = true, cHRM = true, sRGB = true, iCCP = true, cICP = true, mDCV = true, cLLI = true }
--: is(COLOR_CHUNK_TYPES, Set(String))

-- The four bytes of an integer, the most significant one first (7.1).
function M.encode_u32(value)
	--: is(value, Number)
	--: returns(String)
	return string.char(floor(value / 2 ^ 24) % 256, floor(value / 65536) % 256, floor(value / 256) % 256, value % 256)
end

-- RFC 1950, section 8.2: the largest prime below 65536, and the number of bytes after which the sums have to be reduced modulo it.
local ADLER_PRIME, MAX_BYTES_PER_REDUCTION = 65521, 5552

-- Continues an Adler-32 checksum with `count` bytes from this offset on. Its two sums begin as 1 and 0.
function M.update_adler32(byte_sum, sum_of_sums, bytes, first_byte_offset, count)
	--: is(byte_sum, Number); is(sum_of_sums, Number); is(bytes, memories.View); is(first_byte_offset, Number); is(count, Number)
	--: returns(Number, Number)
	local offset, end_offset = first_byte_offset, first_byte_offset + count
	while offset < end_offset do
		local stop = math.min(end_offset, offset + MAX_BYTES_PER_REDUCTION)
		for index = offset, stop - 1 do
			byte_sum = byte_sum + bytes:get(index)
			sum_of_sums = sum_of_sums + byte_sum
		end
		byte_sum, sum_of_sums, offset = byte_sum % ADLER_PRIME, sum_of_sums % ADLER_PRIME, stop
	end
	return byte_sum, sum_of_sums
end

-- The checksum at the end of a zlib stream.
function M.encode_adler32(byte_sum, sum_of_sums)
	--: is(byte_sum, Number); is(sum_of_sums, Number)
	--: returns(String)
	return M.encode_u32(sum_of_sums * 65536 + byte_sum)
end

function M.create_encoder(memory)
	--: is(memory, memories.Memory)
	--: returns(PngChunkEncoder)
	local crc32 = create_inflate(memory).crc32
	return { encode_chunk = function(chunk_type, data)
		return M.encode_u32(#data) .. chunk_type .. data .. M.encode_u32(crc32(crc32(0, chunk_type), data) % 2 ^ 32)
	end }
end

-- The given chunks, encoded. They come after an sRGB chunk, unless one of them says what the colors mean.
function M.encode_leading_chunks(encoder, chunks)
	--: is(encoder, PngChunkEncoder); is(chunks, List(PngChunk))
	--: returns(String)
	local parts, has_color_chunk = {}, false --: is(parts, List(String))
	for index, chunk in ipairs(chunks) do
		parts[index] = encoder.encode_chunk(chunk.chunk_type, chunk.data)
		has_color_chunk = has_color_chunk or COLOR_CHUNK_TYPES[chunk.chunk_type] == true
	end
	return (has_color_chunk and "" or encoder.encode_chunk("sRGB", "\0")) .. table.concat(parts)
end

return M
