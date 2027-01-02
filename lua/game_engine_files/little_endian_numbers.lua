-- Decodes numbers in binary files that have their least significant byte first.
local M = {}

local byte, floor = string.byte, math.floor

-- byte_index: Of the first byte of the number, from 1. Bytes after the end of the text count as 0.
function M.decode_little_endian_uint32(bytes, byte_index)
	--: is(bytes, String); is(byte_index, Number)
	--: returns(Number)
	local b0, b1, b2, b3 = byte(bytes, byte_index, byte_index + 3)
	return (b0 or 0) + (b1 or 0) * 256 + (b2 or 0) * 65536 + (b3 or 0) * 16777216
end
local decode_uint32 = M.decode_little_endian_uint32

-- Can be infinite or not a number.
function M.decode_little_endian_float32(bytes, byte_index)
	--: is(bytes, String); is(byte_index, Number)
	--: returns(Number)
	local word = decode_uint32(bytes, byte_index)
	local sign, exponent, mantissa = word >= 2 ^ 31 and -1 or 1, floor(word / 2 ^ 23) % 256, word % 2 ^ 23
	if exponent == 255 then return mantissa == 0 and sign * math.huge or 0 / 0 end
	if exponent == 0 then return sign * math.ldexp(mantissa, -149) end
	return sign * math.ldexp(mantissa + 2 ^ 23, exponent - 150)
end
function M.decode_little_endian_float64(bytes, byte_index)
	--: is(bytes, String); is(byte_index, Number)
	--: returns(Number)
	local low_word, high_word = decode_uint32(bytes, byte_index), decode_uint32(bytes, byte_index + 4)
	local sign, exponent, mantissa = high_word >= 2 ^ 31 and -1 or 1, floor(high_word / 2 ^ 20) % 2048, high_word % 2 ^ 20 * 2 ^ 32 + low_word
	if exponent == 2047 then return mantissa == 0 and sign * math.huge or 0 / 0 end
	if exponent == 0 then return sign * math.ldexp(mantissa, -1074) end
	return sign * math.ldexp(mantissa + 2 ^ 52, exponent - 1075)
end

function M.encode_little_endian_uint16(number)
	--: is(number, Number)
	--: returns(String)
	local word = number % 65536
	return string.char(word % 256, floor(word / 256))
end
-- A negative number is encoded in two's complement.
function M.encode_little_endian_uint32(number)
	--: is(number, Number)
	--: returns(String)
	local word = number % 2 ^ 32
	return string.char(word % 256, floor(word / 256) % 256, floor(word / 65536) % 256, floor(word / 16777216))
end
local encode_uint32 = M.encode_little_endian_uint32
local function round_half_to_even(number)
	--: is(number, Number)
	--: returns(Number)
	local whole, fraction = floor(number), number % 1
	return (fraction > 0.5 or fraction == 0.5 and whole % 2 == 1) and whole + 1 or whole
end
-- Every number that isn't a number gets the same bytes, so the bytes of one that was decoded can be others.
function M.encode_little_endian_float32(number)
	--: is(number, Number)
	--: returns(String)
	if number ~= number then return encode_uint32(0x7FC00000) end
	local sign = (number < 0 or 1 / number < 0) and 2 ^ 31 or 0
	local magnitude = math.abs(number)
	if magnitude == math.huge then return encode_uint32(sign + 0x7F800000) end
	if magnitude == 0 then return encode_uint32(sign) end
	local fraction, exponent = math.frexp(magnitude)
	if exponent < -125 then return encode_uint32(sign + round_half_to_even(math.ldexp(magnitude, 149))) end
	-- A mantissa that is rounded up to 2^24 carries into the exponent.
	-- A number that is too large becomes infinity.
	return encode_uint32(sign + math.min(0x7F800000, (exponent + 126) * 2 ^ 23 + round_half_to_even(math.ldexp(fraction, 24)) - 2 ^ 23))
end
function M.encode_little_endian_float64(number)
	--: is(number, Number)
	--: returns(String)
	if number ~= number then return encode_uint32(0) .. encode_uint32(0x7FF80000) end
	local sign = (number < 0 or 1 / number < 0) and 2 ^ 31 or 0
	local magnitude = math.abs(number)
	if magnitude == math.huge then return encode_uint32(0) .. encode_uint32(sign + 0x7FF00000) end
	if magnitude == 0 then return encode_uint32(0) .. encode_uint32(sign) end
	local fraction, exponent = math.frexp(magnitude)
	local mantissa, biased_exponent = math.ldexp(fraction, 53) - 2 ^ 52, exponent + 1022
	if biased_exponent <= 0 then mantissa, biased_exponent = math.ldexp(magnitude, 1074), 0 end
	return encode_uint32(mantissa % 2 ^ 32) .. encode_uint32(sign + biased_exponent * 2 ^ 20 + floor(mantissa / 2 ^ 32))
end
-- digits: Decimal, with "-" in front of a negative integer, which is encoded in two's complement. nil if it isn't such a text or doesn't fit into 64 bits.
function M.encode_little_endian_int64_digits(digits)
	--: is(digits, String)
	--: returns(Optional(String))
	local sign, magnitude = digits:match("^(-?)(%d+)$")
	if not magnitude then return nil end
	local low_word, high_word = 0, 0
	for digit in magnitude:gmatch("%d") do
		local low_product = low_word * 10 + (tonumber(digit) or 0)
		high_word = high_word * 10 + floor(low_product / 2 ^ 32)
		low_word = low_product % 2 ^ 32
		if high_word >= 2 ^ 32 then return nil end
	end
	if sign == "-" then
		low_word, high_word = (2 ^ 32 - low_word) % 2 ^ 32, (2 ^ 32 - high_word - (low_word > 0 and 1 or 0)) % 2 ^ 32
	end
	return encode_uint32(low_word) .. encode_uint32(high_word)
end

-- Returns the decimal digits of a 64-bit integer, with "-" in front of a negative one, as a Number can't hold all of them exactly.
function M.decode_little_endian_int64_digits(bytes, byte_index, is_signed)
	--: is(bytes, String); is(byte_index, Number); is(is_signed, Boolean)
	--: returns(String)
	local low_word, high_word, sign = decode_uint32(bytes, byte_index), decode_uint32(bytes, byte_index + 4), ""
	if is_signed and high_word >= 2 ^ 31 then
		sign, low_word, high_word = "-", 2 ^ 32 - low_word, 2 ^ 32 - 1 - high_word
		if low_word == 2 ^ 32 then low_word, high_word = 0, high_word + 1 end
	end
	-- Long division by 10^6, with which the product in remaining_value is below 2^53 and so exact.
	local high_quotient = floor(high_word / 10 ^ 6)
	local remaining_value = (high_word - high_quotient * 10 ^ 6) * 2 ^ 32 + low_word
	local low_quotient = floor(remaining_value / 10 ^ 6)
	local quotient, last_digits = high_quotient * 2 ^ 32 + low_quotient, remaining_value - low_quotient * 10 ^ 6
	return sign .. (quotient > 0 and ("%.0f%06.0f"):format(quotient, last_digits) or ("%.0f"):format(last_digits))
end

return M
