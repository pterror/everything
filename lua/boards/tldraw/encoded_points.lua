-- The points of strokes as tldraw has them in the text of a file: Base64 of little-endian floating-point numbers. The first point is in
-- single precision. Each further point is its distance from the one before in half precision.
--
-- Three numbers for each point: x, y and the pressure of the pen. Two: only x and y.
local boards = require("boards.board")
local hash = require("web.hash")

local M = {}

--: local Point = boards.Point

local byte, char, floor, ldexp = string.byte, string.char, math.floor, math.ldexp

-- Each returns nil for infinity, for what isn't a number, and if a byte is missing.
local function half_from_bytes(low, high)
	--: is(low, Optional(Number)); is(high, Optional(Number))
	--: returns(Optional(Number))
	if not low or not high then return nil end
	local sign, exponent, mantissa = high >= 128 and -1 or 1, floor(high / 4) % 32, high % 4 * 256 + low
	if exponent == 31 then return nil end
	if exponent == 0 then return sign * ldexp(mantissa, -24) end
	return sign * ldexp(mantissa + 1024, exponent - 25)
end
local function single_from_bytes(a, b, c, d)
	--: is(a, Optional(Number)); is(b, Optional(Number)); is(c, Optional(Number)); is(d, Optional(Number))
	--: returns(Optional(Number))
	if not a or not b or not c or not d then return nil end
	local sign, exponent, mantissa = d >= 128 and -1 or 1, d % 128 * 2 + floor(c / 128), c % 128 * 65536 + b * 256 + a
	if exponent == 255 then return nil end
	if exponent == 0 then return sign * ldexp(mantissa, -149) end
	return sign * ldexp(mantissa + 8388608, exponent - 150)
end

-- Returns the points without the pressure. What comes after a number that isn't finite is left out, as every point depends on those before.
-- numbers_per_point: 2 or 3. on_point: nil, or called for each point.
function M.decode_points(encoded_points, numbers_per_point, on_point)
	--: is(encoded_points, String); is(numbers_per_point, Number); is(on_point, Optional(Function({}, {})))
	--: returns(List(Point))
	local bytes, points = hash.bytes_from_base64(encoded_points), {} --: is(points, List(Point))
	if #bytes < 4 * numbers_per_point then return points end
	local a, b, c, d, e, f, g, h = byte(bytes, 1, 8)
	local x, y = single_from_bytes(a, b, c, d), single_from_bytes(e, f, g, h)
	if not x or not y then return points end
	points[1] = { x = x, y = y }
	local step = 2 * numbers_per_point
	for position = 4 * numbers_per_point + 1, #bytes - step + 1, step do
		a, b, c, d = byte(bytes, position, position + 3)
		local dx, dy = half_from_bytes(a, b), half_from_bytes(c, d)
		if not dx or not dy then break end
		x, y = x + dx, y + dy
		points[#points + 1] = { x = x, y = y }
		if on_point then on_point() end
	end
	return points
end

-- The form of older files: every point as three numbers in half precision, none of them a distance.
function M.decode_half_precision_points(encoded_points, on_point)
	--: is(encoded_points, String); is(on_point, Optional(Function({}, {})))
	--: returns(List(Point))
	local bytes, points = hash.bytes_from_base64(encoded_points), {} --: is(points, List(Point))
	for position = 1, #bytes - 5, 6 do
		local a, b, c, d = byte(bytes, position, position + 3)
		local x, y = half_from_bytes(a, b), half_from_bytes(c, d)
		if x and y then points[#points + 1] = { x = x, y = y } end
		if on_point then on_point() end
	end
	return points
end

-- Returns the sign as 0 or 1, the biased exponent, and the mantissa as an integer.
local function split_number(value, mantissa_bit_count, max_exponent)
	--: is(value, Number); is(mantissa_bit_count, Number); is(max_exponent, Number)
	--: returns(Number, Number, Number)
	local sign, magnitude, bias = value < 0 and 1 or 0, math.abs(value), floor(max_exponent / 2)
	local one = 2 ^ mantissa_bit_count
	local _, exponent = math.frexp(magnitude)
	local biased = math.max(1, exponent - 1 + bias)
	local mantissa = floor(ldexp(magnitude, mantissa_bit_count - (biased - bias)) + 0.5)
	if mantissa >= 2 * one then mantissa, biased = one, biased + 1 end
	if mantissa < one then return sign, 0, mantissa end
	-- The largest finite number, if it's too large.
	if biased >= max_exponent then return sign, max_exponent - 1, one - 1 end
	return sign, biased, mantissa - one
end
local function bytes_from_half(value)
	--: is(value, Number)
	--: returns(String)
	local sign, exponent, mantissa = split_number(value, 10, 31)
	return char(mantissa % 256, sign * 128 + exponent * 4 + floor(mantissa / 256))
end
local function bytes_from_single(value)
	--: is(value, Number)
	--: returns(String)
	local sign, exponent, mantissa = split_number(value, 23, 255)
	return char(mantissa % 256, floor(mantissa / 256) % 256, exponent % 2 * 128 + floor(mantissa / 65536), sign * 128 + floor(exponent / 2))
end

-- Returns the points in the form with three numbers for each, with the same pressure everywhere, which every version of tldraw can read
-- that has encoded points.
function M.encode_points(points)
	--: is(points, List(Point))
	--: returns(String)
	local first, parts = points[1], {} --: is(parts, List(String))
	if not first then return "" end
	local x_bytes, y_bytes = bytes_from_single(first.x), bytes_from_single(first.y)
	parts[1] = x_bytes .. y_bytes .. bytes_from_single(0.5)
	-- What a reader will have by then, so that the errors of rounding don't add up.
	local x, y = single_from_bytes(byte(x_bytes, 1, 4)) or 0, single_from_bytes(byte(y_bytes, 1, 4)) or 0
	for i = 2, #points do
		local point = points[i]
		if not point then break end
		x_bytes, y_bytes = bytes_from_half(point.x - x), bytes_from_half(point.y - y)
		parts[#parts + 1] = x_bytes .. y_bytes .. "\0\0"
		x, y = x + (half_from_bytes(byte(x_bytes, 1, 2)) or 0), y + (half_from_bytes(byte(y_bytes, 1, 2)) or 0)
	end
	return hash.base64_from_bytes(table.concat(parts))
end

return M
