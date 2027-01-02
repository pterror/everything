-- Converts between UTF-8 and code points.
local M = {}

-- A range in a list of code points. Both indices are inclusive.
--: CodePointRange = { first_code_point_index = Number, last_code_point_index = Number }

local byte, char, floor = string.byte, string.char, math.floor

local REPLACEMENT_CHARACTER = 0xFFFD

-- Returns the UTF-8 bytes of a code point.
function M.encode_code_point(code_point)
	--: is(code_point, Number)
	--: returns(String)
	if code_point < 0x80 then return char(code_point) end
	if code_point < 0x800 then return char(0xC0 + floor(code_point / 0x40), 0x80 + code_point % 0x40) end
	if code_point < 0x10000 then
		return char(0xE0 + floor(code_point / 0x1000), 0x80 + floor(code_point / 0x40) % 0x40, 0x80 + code_point % 0x40)
	end
	return char(0xF0 + floor(code_point / 0x40000), 0x80 + floor(code_point / 0x1000) % 0x40, 0x80 + floor(code_point / 0x40) % 0x40,
		0x80 + code_point % 0x40)
end

-- Returns the length of the UTF-8 sequence that begins with this byte, and the least and greatest value of its second byte (Unicode,
-- table 3-7). The length is nil if no sequence begins with this byte.
function M.get_utf8_sequence_length_and_second_byte_range(first_byte)
	--: is(first_byte, Number)
	--: returns(Optional(Number), Number, Number)
	if first_byte < 0x80 then return 1, 0x80, 0xBF end
	if first_byte >= 0xC2 and first_byte <= 0xDF then return 2, 0x80, 0xBF end
	if first_byte >= 0xE0 and first_byte <= 0xEF then return 3, first_byte == 0xE0 and 0xA0 or 0x80, first_byte == 0xED and 0x9F or 0xBF end
	if first_byte >= 0xF0 and first_byte <= 0xF4 then return 4, first_byte == 0xF0 and 0x90 or 0x80, first_byte == 0xF4 and 0x8F or 0xBF end
	return nil, 0, 0
end

-- Returns the code point whose first byte is at a position, and the position after it.
local function decode_at(text, position, first_byte)
	--: is(text, String); is(position, Number); is(first_byte, Number)
	--: returns(Number, Number)
	if first_byte < 0x80 then return first_byte, position + 1 end
	local continuation_count, code_point, min_code_point
	if first_byte >= 0xF0 and first_byte < 0xF5 then
		continuation_count, code_point, min_code_point = 3, first_byte - 0xF0, 0x10000
	elseif first_byte >= 0xE0 and first_byte < 0xF0 then
		continuation_count, code_point, min_code_point = 2, first_byte - 0xE0, 0x800
	elseif first_byte >= 0xC2 and first_byte < 0xE0 then
		continuation_count, code_point, min_code_point = 1, first_byte - 0xC0, 0x80
	else
		return REPLACEMENT_CHARACTER, position + 1
	end
	for index = 1, continuation_count do
		local continuation_byte = byte(text, position + index)
		if not continuation_byte or continuation_byte < 0x80 or continuation_byte >= 0xC0 then return REPLACEMENT_CHARACTER, position + 1 end
		code_point = code_point * 64 + (continuation_byte - 0x80)
	end
	if code_point < min_code_point or code_point > 0x10FFFF or (code_point >= 0xD800 and code_point < 0xE000) then
		return REPLACEMENT_CHARACTER, position + 1
	end
	return code_point, position + continuation_count + 1
end

-- Returns the code points of a text, and the 0-based byte offset of each. The list of offsets has one more item, the length of the text.
-- Each invalid byte becomes one U+FFFD, as in HarfBuzz, so every byte is part of exactly one code point.
function M.decode_lossy(text)
	--: is(text, String)
	--: returns(List(Number), List(Number))
	local code_points, byte_offsets = {}, {}
	local position, count = 1, 0
	local first_byte = byte(text, 1)
	while first_byte do
		count = count + 1
		byte_offsets[count] = position - 1
		code_points[count], position = decode_at(text, position, first_byte)
		first_byte = byte(text, position)
	end
	byte_offsets[count + 1] = #text
	return code_points, byte_offsets
end

return M
