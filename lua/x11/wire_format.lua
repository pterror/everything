-- Encodes and decodes the values of X11 messages, in little-endian byte order. Offsets are in bytes, from 0. The read functions return 0
-- for what is beyond the end.
local M = {}

local floor = math.floor

-- Encodes a signed or unsigned integer.
function M.u16(value)
	--: is(value, Number)
	--: returns(String)
	value = value % 65536
	return string.char(value % 256, floor(value / 256))
end

-- Encodes a signed or unsigned integer.
function M.u32(value)
	--: is(value, Number)
	--: returns(String)
	value = value % 4294967296
	return string.char(value % 256, floor(value / 256) % 256, floor(value / 65536) % 256, floor(value / 16777216) % 256)
end

-- Adds zeros up to a multiple of 4 bytes.
function M.pad(bytes)
	--: is(bytes, String)
	--: returns(String)
	return bytes .. ("\0"):rep((4 - #bytes % 4) % 4)
end

function M.read_u8(message, offset)
	--: is(message, String); is(offset, Number)
	--: returns(Number)
	return message:byte(offset + 1) or 0
end

function M.read_u16(message, offset)
	--: is(message, String); is(offset, Number)
	--: returns(Number)
	local a, b = message:byte(offset + 1, offset + 2)
	return (a or 0) + (b or 0) * 256
end

function M.read_i16(message, offset)
	--: is(message, String); is(offset, Number)
	--: returns(Number)
	local value = M.read_u16(message, offset)
	return value >= 32768 and value - 65536 or value
end

function M.read_u32(message, offset)
	--: is(message, String); is(offset, Number)
	--: returns(Number)
	local a, b, c, d = message:byte(offset + 1, offset + 4)
	return (a or 0) + (b or 0) * 256 + (c or 0) * 65536 + (d or 0) * 16777216
end

function M.read_i32(message, offset)
	--: is(message, String); is(offset, Number)
	--: returns(Number)
	local value = M.read_u32(message, offset)
	return value >= 2147483648 and value - 4294967296 or value
end

-- Decodes a signed 16.16 fixed-point number (XInput's FP1616).
function M.read_fixed_16_16(message, offset)
	--: is(message, String); is(offset, Number)
	--: returns(Number)
	return M.read_i32(message, offset) / 65536
end

-- Decodes a signed 32.32 fixed-point number (XInput's FP3232), whose integer part comes first.
function M.read_fixed_32_32(message, offset)
	--: is(message, String); is(offset, Number)
	--: returns(Number)
	return M.read_i32(message, offset) + M.read_u32(message, offset + 4) / 4294967296
end

return M
