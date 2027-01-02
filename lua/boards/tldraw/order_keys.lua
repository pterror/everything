-- The keys by which tldraw orders the shapes and pages that have the same parent ("fractional indexing",
-- https://observablehq.com/@dgreensp/implementing-fractional-indexing): strings that are compared byte by byte, and between any two of which
-- there is room for another one.
--
-- A key is an integer, followed by digits after the point, in base 62. The first character of the integer says how many digits it has:
-- "a": one, "b": two, …, "z": 26; "Z": one, "Y": two, …, "A": 26, for the integers below zero. The last digit after the point is never 0.
local M = {}

local DIGITS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
local DIGIT_VALUES = {} --: is(DIGIT_VALUES, Map(String, Number))
for i = 1, #DIGITS do DIGIT_VALUES[DIGITS:sub(i, i)] = i - 1 end

local function digit_from_value(value)
	--: is(value, Number)
	--: returns(String)
	return DIGITS:sub(value + 1, value + 1)
end

-- Returns the integer and the digits after the point, or nil if it isn't a valid key.
local function split_order_key(order_key)
	--: is(order_key, String)
	--: returns(Optional(String), String)
	local head = order_key:byte(1)
	if not head or order_key:find("[^0-9A-Za-z]") then return nil, "" end
	local digit_count = head >= 97 and head - 96 or head >= 65 and 91 - head or 0
	if digit_count == 0 or #order_key < digit_count + 1 then return nil, "" end
	local integer, fraction = order_key:sub(1, digit_count + 1), order_key:sub(digit_count + 2)
	if fraction:sub(-1) == "0" or fraction == "" and integer:find("^A0+$") then return nil, "" end
	return integer, fraction
end

function M.is_order_key(order_key)
	--: is(order_key, String)
	--: returns(Boolean)
	return split_order_key(order_key) ~= nil
end

-- Returns the next higher integer (step 1) or the next lower one (step -1). nil: there is none.
local function step_integer(integer, step)
	--: is(integer, String); is(step, Number)
	--: returns(Optional(String))
	local head, digits = integer:byte(1) or 0, integer:sub(2)
	local overflowing, restarting = step > 0 and "z" or "0", step > 0 and "0" or "z"
	local position = #digits
	while position > 0 and digits:sub(position, position) == overflowing do position = position - 1 end
	if position > 0 then
		local digit = DIGIT_VALUES[digits:sub(position, position)] or 0
		return string.char(head) .. digits:sub(1, position - 1) .. digit_from_value(digit + step) .. restarting:rep(#digits - position)
	end
	-- All digits start again, with one digit more or less.
	local new_head = head + step
	if new_head == 91 then new_head = 97 elseif new_head == 96 then new_head = 90 end
	if new_head < 65 or new_head > 122 then return nil end
	local digit_count = new_head >= 97 and new_head - 96 or 91 - new_head
	return string.char(new_head) .. restarting:rep(digit_count)
end

-- Returns digits after the point between these. high: nil: below the next integer.
local function find_middle_fraction(low, high)
	--: is(low, String); is(high, Optional(String))
	--: returns(String)
	local digits, position = {}, 1 --: is(digits, List(String))
	local is_bounded = high ~= nil
	while true do
		local low_value = DIGIT_VALUES[low:sub(position, position)] or 0
		local high_value = is_bounded and high and DIGIT_VALUES[high:sub(position, position)] or not is_bounded and 62 or 0
		if high_value - low_value > 1 then
			digits[position] = digit_from_value(math.floor((low_value + high_value) / 2))
			return table.concat(digits)
		end
		digits[position] = digit_from_value(low_value)
		-- From here on everything is below `high`.
		if high_value > low_value then is_bounded = false end
		position = position + 1
	end
end

-- Returns a valid key between two valid keys. nil as an argument: there is no limit on that side. nil as the result: there is none.
local function find_key_between(low, high)
	--: is(low, Optional(String)); is(high, Optional(String))
	--: returns(Optional(String))
	local low_integer, low_fraction = split_order_key(low or "")
	local high_integer, high_fraction = split_order_key(high or "")
	if not low_integer then
		if not high_integer then return "a1" end
		if high_fraction ~= "" and not high_integer:find("^A0+$") then return high_integer end
		return step_integer(high_integer, -1) or high_integer .. find_middle_fraction("", high_fraction)
	end
	if low_integer == high_integer then return low_integer .. find_middle_fraction(low_fraction, high_fraction) end
	local next_integer = step_integer(low_integer, 1)
	if next_integer and (not high or next_integer < high) then return next_integer end
	return low_integer .. find_middle_fraction(low_fraction, nil)
end

-- Returns this many keys in ascending order between two valid keys; nil as an argument: there is no limit on that side. nil as the result:
-- low isn't below high, or one of them isn't a valid key.
function M.create_order_keys_between(low, high, count)
	--: is(low, Optional(String)); is(high, Optional(String)); is(count, Number)
	--: returns(Optional(List(String)))
	if low and not M.is_order_key(low) or high and not M.is_order_key(high) or low and high and low >= high then return nil end
	local keys = {} --: is(keys, Map(Number, String))
	local function fill(first, last, below, above)
		--: is(first, Number); is(last, Number); is(below, String); is(above, String)
		--: returns(Boolean)
		if first > last then return true end
		local index = math.floor((first + last) / 2)
		local key = find_key_between(below, above)
		if not key then return false end
		keys[index] = key
		return fill(first, index - 1, below, key) and fill(index + 1, last, key, above)
	end
	if low and high then
		if not fill(1, count, low, high) then return nil end
	else
		-- Without a limit, each is the next integer, so that they stay short.
		local is_ascending = high == nil
		local previous = is_ascending and low or high
		for step = 1, count do
			local key = nil --: is(key, Optional(String))
			if is_ascending then key = find_key_between(previous, nil) else key = find_key_between(nil, previous) end
			if not key then return nil end
			keys[is_ascending and step or count + 1 - step], previous = key, key
		end
	end
	local list = {} --: is(list, List(String))
	for i = 1, count do list[i] = keys[i] or "" end
	return list
end

return M
