-- Decodes texts in the encodings of https://encoding.spec.whatwg.org/ to UTF-8, and encodes them again to the same bytes.
--
-- The standard replaces what can't be decoded. Here it's preserved: each byte that is invalid in the encoding becomes a character from
-- U+F780 to U+F7FF, as in the standard's x-user-defined, and is encoded to the same byte again. In UTF-16, a lone surrogate becomes a
-- character from U+10D800 to U+10DFFF, and a single byte at the end one from U+10E000 to U+10E0FF. If a text itself contains one of these
-- characters, its bytes or surrogates are treated as invalid, too.
--
-- Invalid bytes and the text that a user types next to them can form a valid character together. So before writing, check that decoding
-- the encoded text returns the same text.
local binary_search = require("binary_search")
local charsets = require("pages.charsets")
local encoding_detection = require("unicode.encoding_detection")
local lists = require("unicode.encoding_lists")
local utf8 = require("unicode.utf8")

local M = {}

local byte, char, floor = string.byte, string.char, math.floor

--: local Encoding = lists.Encoding
-- What is needed to encode a text to the same bytes that it was decoded from.
-- encoding_id: The `id` of an Encoding.
-- code_by_character: For characters with several codes in the encoding, the one that this text uses.
-- invalid_code_unit_count: The number of invalid code units: bytes, or in UTF-16 surrogates, and a single byte at the end.
--: EncodingInfo = { encoding_id = String, code_by_character = Map(String, String), invalid_code_unit_count = Number }
-- decode_chunk(bytes, is_last): Returns the text of the next bytes. Characters that aren't complete yet are returned with a later chunk.
-- encoding_info: Is complete after the last chunk.
--: EncodedTextDecoder = { decode_chunk = Function({ String, Boolean }, { String }), encoding_info = EncodingInfo }
-- The characters of an encoding, without those of ASCII and the four-byte codes of GB 18030.
-- written_code_by_character: The code that is written if the text doesn't use another one.
-- characters_with_other_codes: Characters that have more than one code, or one that is only read.
--: CharacterCodes = { character_by_code = Map(String, String), written_code_by_character = Map(String, String), characters_with_other_codes = Set(String) }

-- All encodings, in the order in which to show them.
M.encoding_list = lists.encoding_list

local label_by_encoding_id = {} --: is(label_by_encoding_id, Map(String, String))
for _, encoding in ipairs(M.encoding_list) do label_by_encoding_id[encoding.id] = encoding.label end

-- Returns the name of an encoding for the user, or the ID if it isn't in encoding_list.
function M.get_encoding_label(encoding_id)
	--: is(encoding_id, String)
	--: returns(String)
	return label_by_encoding_id[encoding_id] or encoding_id
end

local BYTE_ORDER_MARKS = { ["utf-8"] = "\239\187\191", ["utf-16le"] = "\255\254", ["utf-16be"] = "\254\255" } --: is(BYTE_ORDER_MARKS, Map(String, String))

-- Returns the ID of the encoding that a byte order mark specifies, and the mark. Returns nil and "" if there is none.
function M.detect_byte_order_mark(first_bytes)
	--: is(first_bytes, String)
	--: returns(Optional(String), String)
	for encoding_id, mark in pairs(BYTE_ORDER_MARKS) do if first_bytes:sub(1, #mark) == mark then return encoding_id, mark end end
	return nil, ""
end

-- Returns the EncodingInfo for a text that wasn't decoded from this encoding.
local function create_encoding_info(encoding_id)
	--: is(encoding_id, String)
	--: returns(EncodingInfo)
	local encoding_info = { encoding_id = encoding_id, code_by_character = {}, invalid_code_unit_count = 0 } --: is(encoding_info, EncodingInfo)
	return encoding_info
end
M.create_encoding_info = create_encoding_info

-- What is added to an invalid byte, a lone surrogate, and a single byte at the end of UTF-16 to get the character that represents it.
local INVALID_BYTE_BASE, LONE_SURROGATE_BASE, SINGLE_BYTE_BASE = 0xF700, 0x100000, 0x10E000
local character_by_invalid_byte = {} --: is(character_by_invalid_byte, Map(String, String))
local invalid_byte_by_character = {} --: is(invalid_byte_by_character, Map(String, String))
for byte_value = 128, 255 do
	local character = utf8.encode_code_point(INVALID_BYTE_BASE + byte_value)
	character_by_invalid_byte[char(byte_value)], invalid_byte_by_character[character] = character, char(byte_value)
end

local function code_point_from_utf8(character)
	--: is(character, String)
	--: returns(Number)
	local a, b, c, d = byte(character, 1, 4)
	if not a then return 0 end
	if not b then return a end
	if not c then return (a - 0xC0) * 64 + b - 128 end
	if not d then return ((a - 0xE0) * 64 + b - 128) * 64 + c - 128 end
	return (((a - 0xF0) * 64 + b - 128) * 64 + c - 128) * 64 + d - 128
end

-- Creates a decoder for encodings in which a chunk can end inside a character. decode(bytes): Decodes bytes that end after a character.
local function create_chunk_decoder(encoding_info, decode)
	--: is(encoding_info, EncodingInfo); is(decode, Function({ String }, { String }))
	--: returns(EncodedTextDecoder)
	local pending_bytes = ""
	return { encoding_info = encoding_info, decode_chunk = function(bytes, is_last)
		--: is(bytes, String); is(is_last, Boolean)
		local available_bytes = pending_bytes .. bytes
		pending_bytes = ""
		if not is_last then
			-- Only a byte below 0x30 is never part of a longer character. A pattern would take quadratic time for long runs of other bytes.
			local end_position = #available_bytes
			while end_position > 0 and (byte(available_bytes, end_position) or 0) >= 0x30 do end_position = end_position - 1 end
			available_bytes, pending_bytes = available_bytes:sub(1, end_position), available_bytes:sub(end_position + 1)
		end
		return decode(available_bytes)
	end }
end

-- UTF-8 with invalid bytes --------------------------------------------------------------------------------------

local function decode_utf8(bytes, encoding_info)
	--: is(bytes, String); is(encoding_info, EncodingInfo)
	--: returns(String)
	local parts, start_position, position = {}, 1, bytes:find("[\128-\255]")
	--: is(parts, List(String))
	while position do
		local first_byte = byte(bytes, position) or 0
		local continuation_count, low, high = 0, 0x80, 0xBF
		if first_byte >= 0xC2 and first_byte <= 0xDF then continuation_count = 1
		elseif first_byte >= 0xE0 and first_byte <= 0xEF then continuation_count, low, high = 2, first_byte == 0xE0 and 0xA0 or 0x80, first_byte == 0xED and 0x9F or 0xBF
		elseif first_byte >= 0xF0 and first_byte <= 0xF4 then continuation_count, low, high = 3, first_byte == 0xF0 and 0x90 or 0x80, first_byte == 0xF4 and 0x8F or 0xBF end
		local is_valid = continuation_count > 0
		for index = 1, continuation_count do
			local continuation_byte = byte(bytes, position + index)
			if not continuation_byte or continuation_byte < low or continuation_byte > high then
				is_valid = false
				break
			end
			low, high = 0x80, 0xBF
		end
		-- One of the characters that represent invalid bytes.
		local is_reserved = is_valid and continuation_count == 2 and bytes:find("^\239[\158\159][\128-\191]", position) ~= nil
		if is_valid and not is_reserved then position = position + continuation_count + 1
		else
			local invalid_byte_count = is_reserved and 3 or 1
			parts[#parts + 1] = bytes:sub(start_position, position - 1)
			for invalid_position = position, position + invalid_byte_count - 1 do parts[#parts + 1] = character_by_invalid_byte[bytes:sub(invalid_position, invalid_position)] or "" end
			encoding_info.invalid_code_unit_count = encoding_info.invalid_code_unit_count + invalid_byte_count
			position = position + invalid_byte_count
			start_position = position
		end
		position = bytes:find("[\128-\255]", position)
	end
	if start_position == 1 then return bytes end
	parts[#parts + 1] = bytes:sub(start_position)
	return table.concat(parts)
end

-- UTF-16 ----------------------------------------------------------------------------------------------------------

-- Caches of the conversions of single code units and characters, by the ID of the encoding.
local utf8_by_code_unit_caches = {} --: is(utf8_by_code_unit_caches, Map(String, Map(String, String)))
local utf16_by_character_caches = {} --: is(utf16_by_character_caches, Map(String, Map(String, String)))
local function get_cache(caches, encoding_id)
	--: is(caches, Map(String, Map(String, String))); is(encoding_id, String)
	--: returns(Map(String, String))
	local cache = caches[encoding_id]
	if cache then return cache end
	local new_cache = {} --: is(new_cache, Map(String, String))
	caches[encoding_id] = new_cache
	return new_cache
end

-- Converts a surrogate like any other code point, although UTF-8 doesn't allow that. The caller combines the pairs.
local function utf8_from_utf16_code_unit(encoding_id, two_bytes)
	--: is(encoding_id, String); is(two_bytes, String)
	--: returns(String)
	local a, b = byte(two_bytes, 1, 2)
	if not a or not b then return two_bytes end
	local code_unit = encoding_id == "utf-16be" and a * 256 + b or b * 256 + a
	if code_unit < 0x800 then return utf8.encode_code_point(code_unit) end
	return char(0xE0 + floor(code_unit / 4096), 0x80 + floor(code_unit / 64) % 64, 0x80 + code_unit % 64)
end
local function utf16_from_code_point(encoding_id, code_point)
	--: is(encoding_id, String); is(code_point, Number)
	--: returns(String)
	local function bytes_from_code_unit(code_unit)
		--: is(code_unit, Number)
		--: returns(String)
		if encoding_id == "utf-16be" then return char(floor(code_unit / 256), code_unit % 256) end
		return char(code_unit % 256, floor(code_unit / 256))
	end
	if code_point >= LONE_SURROGATE_BASE + 0xD800 and code_point <= LONE_SURROGATE_BASE + 0xDFFF then return bytes_from_code_unit(code_point - LONE_SURROGATE_BASE) end
	if code_point < 0x10000 then return bytes_from_code_unit(code_point) end
	code_point = code_point - 0x10000
	return bytes_from_code_unit(0xD800 + floor(code_point / 1024)) .. bytes_from_code_unit(0xDC00 + code_point % 1024)
end

local function create_utf16_decoder(encoding_info)
	--: is(encoding_info, EncodingInfo)
	--: returns(EncodedTextDecoder)
	local encoding_id, pending_bytes = encoding_info.encoding_id, ""
	local utf8_by_code_unit = get_cache(utf8_by_code_unit_caches, encoding_id)
	local function add_invalid(code_unit_count)
		--: is(code_unit_count, Number)
		--: returns()
		encoding_info.invalid_code_unit_count = encoding_info.invalid_code_unit_count + code_unit_count
	end
	return { encoding_info = encoding_info, decode_chunk = function(bytes, is_last)
		--: is(bytes, String); is(is_last, Boolean)
		local available_bytes, remaining_bytes, end_text = pending_bytes .. bytes, "", ""
		pending_bytes = ""
		if #available_bytes % 2 == 1 then available_bytes, remaining_bytes = available_bytes:sub(1, -2), available_bytes:sub(-1) end
		if is_last and remaining_bytes ~= "" then
			add_invalid(1)
			end_text = utf8.encode_code_point(SINGLE_BYTE_BASE + (byte(remaining_bytes) or 0))
		elseif not is_last then
			-- The second half of a surrogate pair can be in the next chunk.
			local high_byte = byte(available_bytes, encoding_id == "utf-16be" and #available_bytes - 1 or #available_bytes) or 0
			if high_byte >= 0xD8 and high_byte <= 0xDB then available_bytes, remaining_bytes = available_bytes:sub(1, -3), available_bytes:sub(-2) .. remaining_bytes end
			pending_bytes = remaining_bytes
		end
		local text = available_bytes:gsub("..", function(two_bytes)
			--: is(two_bytes, String)
			local character = utf8_by_code_unit[two_bytes]
			if not character then
				character = utf8_from_utf16_code_unit(encoding_id, two_bytes)
				utf8_by_code_unit[two_bytes] = character
			end
			return character
		end)
		if text:find("\237[\160-\191]") then
			text = text:gsub("(\237[\160-\175][\128-\191])(\237[\176-\191][\128-\191])", function(high_surrogate, low_surrogate)
				--: is(high_surrogate, String); is(low_surrogate, String)
				local high, low = code_point_from_utf8(high_surrogate), code_point_from_utf8(low_surrogate)
				local code_point = 0x10000 + (high - 0xD800) * 1024 + low - 0xDC00
				if code_point < LONE_SURROGATE_BASE + 0xD800 or code_point > SINGLE_BYTE_BASE + 255 then return utf8.encode_code_point(code_point) end
				-- One of the characters that represent invalid code units.
				add_invalid(2)
				return utf8.encode_code_point(LONE_SURROGATE_BASE + high) .. utf8.encode_code_point(LONE_SURROGATE_BASE + low)
			end):gsub("\237[\160-\191][\128-\191]", function(lone_surrogate)
				--: is(lone_surrogate, String)
				add_invalid(1)
				return utf8.encode_code_point(LONE_SURROGATE_BASE + code_point_from_utf8(lone_surrogate))
			end)
		end
		return text .. end_text
	end }
end

local function encode_utf16(text, encoding_id)
	--: is(text, String); is(encoding_id, String)
	--: returns(String, Nil)
	--: returns(Nil, String)
	local utf16_by_character = get_cache(utf16_by_character_caches, encoding_id)
	local unencodable_character, last_byte = nil, "" --: is(unencodable_character, Optional(String))
	-- The character for a single byte can only be encoded at the end.
	local single_byte_character = text:match("\244\142[\128-\131][\128-\191]$")
	if single_byte_character then text, last_byte = text:sub(1, -5), char(code_point_from_utf8(single_byte_character) - SINGLE_BYTE_BASE) end
	local bytes = text:gsub("[%z\1-\127\192-\255][\128-\191]*", function(character)
		--: is(character, String)
		local code = utf16_by_character[character]
		if code then return code end
		local code_point = code_point_from_utf8(character)
		if code_point >= SINGLE_BYTE_BASE and code_point < SINGLE_BYTE_BASE + 256 then
			unencodable_character = unencodable_character or character
			return ""
		end
		code = utf16_from_code_point(encoding_id, code_point)
		utf16_by_character[character] = code
		return code
	end)
	if unencodable_character then return nil, unencodable_character end
	return bytes .. last_byte, nil
end

-- Single-byte encodings -------------------------------------------------------------------------------------------

local single_byte_codes = {} --: is(single_byte_codes, Map(String, CharacterCodes))
local function get_single_byte_codes(encoding_id)
	--: is(encoding_id, String)
	--: returns(CharacterCodes)
	local loaded_codes = single_byte_codes[encoding_id]
	if loaded_codes then return loaded_codes end
	local codes, byte_value = { character_by_code = {}, written_code_by_character = {}, characters_with_other_codes = {} }, 128 --: is(codes, CharacterCodes)
	for character in (charsets.single_byte_characters[encoding_id] or ""):gmatch("[%z\1-\127\192-\255][\128-\191]*") do
		local code = char(byte_value)
		if character == "\239\191\189" then codes.character_by_code[code] = character_by_invalid_byte[code] else codes.character_by_code[code], codes.written_code_by_character[character] = character, code end
		byte_value = byte_value + 1
	end
	single_byte_codes[encoding_id] = codes
	return codes
end

-- Multi-byte encodings of Chinese, Japanese and Korean ------------------------------------------------------------

-- These functions return the bytes for a pointer, which is an index into the table of characters of the standard, or "" if the encoding has
-- none for it.
local function shift_jis_code(pointer)
	--: is(pointer, Number)
	--: returns(String)
	local lead, trail = floor(pointer / 188), pointer % 188
	return char(lead + (lead < 0x1F and 0x81 or 0xC1), trail + (trail < 0x3F and 0x40 or 0x41))
end
local function euc_jp_code(pointer)
	--: is(pointer, Number)
	--: returns(String)
	return pointer < 94 * 94 and char(floor(pointer / 94) + 0xA1, pointer % 94 + 0xA1) or ""
end
local function gb18030_code(pointer)
	--: is(pointer, Number)
	--: returns(String)
	local trail = pointer % 190
	return char(floor(pointer / 190) + 0x81, trail + (trail < 0x3F and 0x40 or 0x41))
end
local function big5_code(pointer)
	--: is(pointer, Number)
	--: returns(String)
	local trail = pointer % 157
	return char(floor(pointer / 157) + 0x81, trail + (trail < 0x3F and 0x40 or 0x62))
end
local function euc_kr_code(pointer)
	--: is(pointer, Number)
	--: returns(String)
	return char(floor(pointer / 190) + 0x81, pointer % 190 + 0x41)
end

-- If a character has several pointers, the first is written, but for these the last: https://encoding.spec.whatwg.org/#index-big5-pointer
local BIG5_WRITES_LAST = { [0x2550] = true, [0x255E] = true, [0x2561] = true, [0x256A] = true, [0x5341] = true, [0x5345] = true } --: is(BIG5_WRITES_LAST, Set(Number))
-- Pointers before this one are characters of the Hong Kong extension. They are only read, because other programs that read Big5 don't know
-- them.
local BIG5_FIRST_WRITTEN = (0xA1 - 0x81) * 157
-- NEC's copies of IBM's characters, which are only read: https://encoding.spec.whatwg.org/#index-shift_jis-pointer
local SHIFT_JIS_FIRST_NEC, SHIFT_JIS_LAST_NEC = 8272, 8835
-- Characters for private use: https://encoding.spec.whatwg.org/#shift_jis-decoder
local SHIFT_JIS_FIRST_PRIVATE, SHIFT_JIS_LAST_PRIVATE = 8836, 10715

-- Returns two functions that read a list of numbers as lua/pages/from_whatwg.lua writes it: read_number() returns the next number, or nil
-- at the end. read_gap_marker() returns whether the next number is a count of pointers without a character.
local function create_number_reader(text)
	--: is(text, String)
	--: returns(Function({}, { Optional(Number) }), Function({}, { Boolean }))
	local position = 1
	local function read_digit()
		--: returns(Optional(Number))
		local digit_byte = byte(text, position)
		if not digit_byte then return nil end
		position = position + 1
		-- The digits begin at "#" and skip the backslash.
		return digit_byte > 92 and digit_byte - 36 or digit_byte - 35
	end
	local function read_number()
		--: returns(Optional(Number))
		local first_digit = read_digit()
		if not first_digit or first_digit < 30 then return first_digit end
		if first_digit < 40 then return 30 + (first_digit - 30) * 90 + (read_digit() or 0) end
		local second_digit = read_digit() or 0
		return 930 + ((first_digit - 40) * 90 + second_digit) * 90 + (read_digit() or 0)
	end
	return read_number, function()
		if byte(text, position) ~= 33 then return false end
		position = position + 1
		return true
	end
end

local multibyte_codes = {} --: is(multibyte_codes, Map(String, CharacterCodes))
local function get_multibyte_codes(encoding_id)
	--: is(encoding_id, String)
	--: returns(CharacterCodes)
	local loaded_codes = multibyte_codes[encoding_id]
	if loaded_codes then return loaded_codes end
	local data = require("unicode.encodings_data")
	local codes = { character_by_code = {}, written_code_by_character = {}, characters_with_other_codes = {} } --: is(codes, CharacterCodes)
	local character_by_code, written_code_by_character, characters_with_other_codes = codes.character_by_code, codes.written_code_by_character, codes.characters_with_other_codes
	local packed_characters, code_from_pointer = data.jis0208, shift_jis_code --: is(code_from_pointer, Function({ Number }, { String }))
	if encoding_id == "euc-jp" then code_from_pointer = euc_jp_code
	elseif encoding_id == "gb18030" then packed_characters, code_from_pointer = data.gb18030, gb18030_code
	elseif encoding_id == "big5" then packed_characters, code_from_pointer = data.big5, big5_code
	elseif encoding_id == "euc-kr" then packed_characters, code_from_pointer = data.euc_kr, euc_kr_code end
	local read_number, read_gap_marker = create_number_reader(packed_characters)
	local pointer, code_point = 0, 0
	while true do
		if read_gap_marker() then pointer = pointer + (read_number() or 0) end
		-- The distance to the previous code point. Even numbers are positive distances, odd ones negative.
		local distance = read_number()
		if not distance then break end
		code_point = code_point + (distance % 2 == 0 and distance / 2 or -(distance + 1) / 2)
		local code, character = code_from_pointer(pointer), utf8.encode_code_point(code_point)
		if code ~= "" and not invalid_byte_by_character[character] then
			character_by_code[code] = character
			local is_only_read = encoding_id == "big5" and pointer < BIG5_FIRST_WRITTEN or encoding_id == "shift_jis" and pointer >= SHIFT_JIS_FIRST_NEC and pointer <= SHIFT_JIS_LAST_NEC
			if is_only_read or written_code_by_character[character] then characters_with_other_codes[character] = true end
			if not is_only_read and (not written_code_by_character[character] or encoding_id == "big5" and BIG5_WRITES_LAST[code_point]) then written_code_by_character[character] = code end
		end
		pointer = pointer + 1
	end
	if encoding_id == "shift_jis" then
		for private_pointer = SHIFT_JIS_FIRST_PRIVATE, SHIFT_JIS_LAST_PRIVATE do
			local code, character = shift_jis_code(private_pointer), utf8.encode_code_point(0xE000 + private_pointer - SHIFT_JIS_FIRST_PRIVATE)
			character_by_code[code], written_code_by_character[character] = character, code
		end
	end
	-- Halfwidth katakana.
	if encoding_id == "shift_jis" or encoding_id == "euc-jp" then
		for byte_value = 0xA1, 0xDF do
			local code, character = (encoding_id == "euc-jp" and "\142" or "") .. char(byte_value), utf8.encode_code_point(0xFF61 + byte_value - 0xA1)
			character_by_code[code], written_code_by_character[character] = character, code
		end
	end
	multibyte_codes[encoding_id] = codes
	return codes
end

-- The four-byte codes of GB 18030: https://encoding.spec.whatwg.org/#index-gb18030-ranges-code-point
-- The pointer of U+10000. From there on, pointers and code points are consecutive.
local GB18030_SUPPLEMENTARY_POINTER = 189000
local GB18030_LAST_BMP_POINTER = 39419
-- The only pointer that isn't in a range, and its code point.
local GB18030_SINGLE_POINTER, GB18030_SINGLE_CODE_POINT = 7457, 0xE7C7

local function character_from_four_byte_code(code)
	--: is(code, String)
	--: returns(Optional(String))
	local data = require("unicode.encodings_data")
	local a, b, c, d = byte(code, 1, 4)
	if not a or not b or not c or not d then return nil end
	local pointer = (((a - 0x81) * 10 + b - 0x30) * 126 + c - 0x81) * 10 + d - 0x30
	if pointer >= GB18030_SUPPLEMENTARY_POINTER then
		local code_point = 0x10000 + pointer - GB18030_SUPPLEMENTARY_POINTER
		return code_point <= 0x10FFFF and utf8.encode_code_point(code_point) or nil
	end
	if pointer > GB18030_LAST_BMP_POINTER then return nil end
	if pointer == GB18030_SINGLE_POINTER then return utf8.encode_code_point(GB18030_SINGLE_CODE_POINT) end
	local range_index = binary_search.find_index_of_last_number_not_greater_than(data.gb18030_range_pointers, pointer)
	local character = utf8.encode_code_point((data.gb18030_range_code_points[range_index] or 0) + pointer - (data.gb18030_range_pointers[range_index] or 0))
	return not invalid_byte_by_character[character] and character or nil
end
local function four_byte_code_from_character(character)
	--: is(character, String)
	--: returns(String)
	local data, code_point = require("unicode.encodings_data"), code_point_from_utf8(character)
	local pointer = GB18030_SINGLE_POINTER --: is(pointer, Number)
	if code_point >= 0x10000 then pointer = GB18030_SUPPLEMENTARY_POINTER + code_point - 0x10000
	elseif code_point ~= GB18030_SINGLE_CODE_POINT then
		local range_index = binary_search.find_index_of_last_number_not_greater_than(data.gb18030_range_code_points, code_point)
		pointer = (data.gb18030_range_pointers[range_index] or 0) + code_point - (data.gb18030_range_code_points[range_index] or 0)
	end
	local first_three = floor(pointer / 10)
	local first_two = floor(first_three / 126)
	return char(0x81 + floor(first_two / 10), 0x30 + first_two % 10, 0x81 + first_three % 126, 0x30 + pointer % 10)
end

local function create_multibyte_decoder(encoding_info)
	--: is(encoding_info, EncodingInfo)
	--: returns(EncodedTextDecoder)
	local encoding_id, used_code_by_character = encoding_info.encoding_id, encoding_info.code_by_character
	local codes = get_multibyte_codes(encoding_id)
	local character_by_code, written_code_by_character, characters_with_other_codes = codes.character_by_code, codes.written_code_by_character, codes.characters_with_other_codes
	-- Returns nil if the text already uses another code for the character. Only one can be written, so the bytes are treated as invalid.
	local function find_character(code)
		--: is(code, String)
		--: returns(Optional(String))
		local character = character_by_code[code]
		if not character or not characters_with_other_codes[character] then return character end
		local used_code = used_code_by_character[character]
		if not used_code then
			used_code_by_character[character] = code
			return character
		end
		return used_code == code and character or nil
	end
	local function decode_run(bytes)
		--: is(bytes, String)
		--: returns(String)
		local parts, position, byte_count = {}, 1, #bytes
		--: is(parts, List(String))
		while position <= byte_count do
			local first_byte = byte(bytes, position) or 0
			if first_byte < 128 then
				local end_position = bytes:find("[\128-\255]", position) or byte_count + 1
				parts[#parts + 1] = bytes:sub(position, end_position - 1)
				position = end_position
			else
				local code_length, character = 2, nil
				--: is(character, Optional(String))
				if encoding_id == "shift_jis" and first_byte >= 0xA1 and first_byte <= 0xDF then code_length, character = 1, character_by_code[bytes:sub(position, position)]
				elseif encoding_id == "gb18030" and bytes:find("^[\129-\254][0-9][\129-\254][0-9]", position) then
					code_length = 4
					character = character_from_four_byte_code(bytes:sub(position, position + 3))
					if character and written_code_by_character[character] then character = nil end
				else character = find_character(bytes:sub(position, position + 1)) end
				if not character then
					encoding_info.invalid_code_unit_count = encoding_info.invalid_code_unit_count + 1
					code_length, character = 1, character_by_invalid_byte[bytes:sub(position, position)] or ""
				end
				parts[#parts + 1] = character
				position = position + code_length
			end
		end
		return table.concat(parts)
	end
	-- The second byte of a code is never below 0x30, so no code extends beyond a run.
	return create_chunk_decoder(encoding_info, function(bytes) return (bytes:gsub("[\128-\255][\48-\255]*", decode_run)) end)
end

-- All encodings ---------------------------------------------------------------------------------------------------

-- Creates a decoder for a text that is read in chunks.
local function create_decoder(encoding_id)
	--: is(encoding_id, String)
	--: returns(EncodedTextDecoder)
	local encoding_info = create_encoding_info(encoding_id)
	if encoding_id == "utf-8" then return create_chunk_decoder(encoding_info, function(bytes) return decode_utf8(bytes, encoding_info) end) end
	if encoding_id == "utf-16le" or encoding_id == "utf-16be" then return create_utf16_decoder(encoding_info) end
	if not charsets.single_byte_characters[encoding_id] then return create_multibyte_decoder(encoding_info) end
	local character_by_code = get_single_byte_codes(encoding_id).character_by_code
	return { encoding_info = encoding_info, decode_chunk = function(bytes)
		--: is(bytes, String)
		local text = bytes:gsub("[\128-\255]", character_by_code)
		if text:find("\239[\158\159]") then
			local _, invalid_byte_count = text:gsub("\239[\158\159][\128-\191]", "")
			encoding_info.invalid_code_unit_count = encoding_info.invalid_code_unit_count + invalid_byte_count
		end
		return text
	end }
end
M.create_decoder = create_decoder

-- Returns the text in UTF-8, and what encode_text needs to restore the same bytes. Invalid bytes are preserved, see above.
local function decode_reversibly(bytes, encoding_id)
	--: is(bytes, String); is(encoding_id, String)
	--: returns(String, EncodingInfo)
	local decoder = create_decoder(encoding_id)
	return decoder.decode_chunk(bytes, true), decoder.encoding_info
end
M.decode_reversibly = decode_reversibly

-- Returns the bytes, or nil and the first character that the encoding doesn't have. text: Must be valid UTF-8.
function M.encode_text(text, encoding_info)
	--: is(text, String); is(encoding_info, EncodingInfo)
	--: returns(String, Nil)
	--: returns(Nil, String)
	local encoding_id = encoding_info.encoding_id
	if encoding_id == "utf-16le" or encoding_id == "utf-16be" then return encode_utf16(text, encoding_id) end
	if encoding_id == "utf-8" then
		return encoding_info.invalid_code_unit_count > 0 and text:gsub("\239[\158\159][\128-\191]", invalid_byte_by_character) or text, nil
	end
	local codes = charsets.single_byte_characters[encoding_id] and get_single_byte_codes(encoding_id) or get_multibyte_codes(encoding_id)
	local unencodable_character = nil --: is(unencodable_character, Optional(String))
	local bytes = text:gsub("[\192-\255][\128-\191]*", function(character)
		--: is(character, String)
		local code = encoding_info.code_by_character[character] or codes.written_code_by_character[character] or invalid_byte_by_character[character]
		if code then return code end
		if encoding_id == "gb18030" then return four_byte_code_from_character(character) end
		unencodable_character = unencodable_character or character
		return ""
	end)
	if unencodable_character then return nil, unencodable_character end
	return bytes, nil
end

-- Returns true if decoding the encoded text is certain to return the same text. False means that it has to be tried, which is far slower.
-- It's certain in single-byte encodings, where a byte doesn't depend on those beside it, if the text has no character that begins with the
-- byte 0xEF, as those that represent invalid bytes do.
function M.is_certainly_reversible(text, encoding_id)
	--: is(text, String); is(encoding_id, String)
	--: returns(Boolean)
	return charsets.single_byte_characters[encoding_id] ~= nil and not text:find("\239", 1, true)
end

local guess_encoding = encoding_detection.create_encoding_guesser(function(bytes, encoding_id) return (decode_reversibly(bytes, encoding_id)) end,
	function(encoding_id, code) return get_multibyte_codes(encoding_id).character_by_code[code] end)

-- Returns the ID of the encoding that a text without a byte order mark probably has.
-- bytes: The text or its beginning. Only the first 16 KB of the lines that have other bytes than ASCII are used.
-- user_language: The user's language, such as "ja", "zh-TW" or "zh_TW.UTF-8", or nil if unknown. It decides if the bytes fit several
-- encodings.
function M.guess_encoding(bytes, user_language)
	--: is(bytes, String); is(user_language, Optional(String))
	--: returns(String)
	return guess_encoding(bytes, user_language)
end

return M
