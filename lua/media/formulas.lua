-- Calculations for each pixel as values, so that they can be saved, and that each renderer can translate them to its own language.
--
-- Intermediate results can be any number. Only the final result is clamped to 0 to 1.
local animated_values = require("media.animated_values")

local M = {}

--: ColorChannel = OneOf("red", "green", "blue", "opacity")
-- input_number: which of the input images, from 1. The value is from 0 to 1, not premultiplied. Whether it is linear or encoded as sRGB
-- depends on the operation that uses the formula.
--: ChannelValue = { discriminator = "channel", input_number = Number, channel = ColorChannel }
-- The center of the pixel, in pixels of the calculated image.
--: PixelX = { discriminator = "x px" }
--: PixelY = { discriminator = "y px" }
-- The time in the image, in seconds.
--: CurrentTime = { discriminator = "seconds" }
-- operands: with none, the result is 0.
--: Sum = { discriminator = "sum", operands = List(Formula) }
-- operands: with none, the result is 1.
--: Product = { discriminator = "product", operands = List(Formula) }
-- operands: at least one, also in Maximum.
--: Minimum = { discriminator = "minimum", operands = List(Formula) }
--: Maximum = { discriminator = "maximum", operands = List(Formula) }
--: Subtraction = { discriminator = "difference", minuend = Formula, subtrahend = Formula }
-- 0 if the divisor is 0.
--: Quotient = { discriminator = "quotient", dividend = Formula, divisor = Formula }
-- 0 if the base is negative.
--: Power = { discriminator = "power", base = Formula, exponent = Formula }
--: Sine = { discriminator = "sine", angle_radians = Formula }
-- value_if_less if left < right, otherwise value_otherwise.
--: IfLess = { discriminator = "if less", left = Formula, right = Formula, value_if_less = Formula, value_otherwise = Formula }
--: Formula = OneOf(Number, animated_values.KeyframeAnimation, ChannelValue, PixelX, PixelY, CurrentTime, Sum, Product, Minimum, Maximum, Subtraction, Quotient, Power, Sine, IfLess)
--: local ChannelValues = List(Number)

local CHANNELS = { red = 1, green = 2, blue = 3, opacity = 4 } --: is(CHANNELS, Map(String, Number))
-- FFmpeg's parser refuses more than 100 nested parentheses.
local MAX_DEPTH = 100

-- Returns the formula without anything that depends on time: with the values that it has at this time.
function M.substitute_time(formula, at_seconds)
	--: is(formula, Formula)
	--: is(at_seconds, Number)
	--: returns(Formula)
	if type(formula) == "number" then return formula end
	local function substitute_all(list)
		--: is(list, List(Formula))
		--: returns(List(Formula))
		local substituted = {} --: is(substituted, List(Formula))
		for i, operand in ipairs(list) do substituted[i] = M.substitute_time(operand, at_seconds) end
		return substituted
	end
	if formula.discriminator == "keyframes" then return animated_values.evaluate_at(formula, at_seconds)
	elseif formula.discriminator == "seconds" then return at_seconds
	elseif formula.discriminator == "channel" or formula.discriminator == "x px" or formula.discriminator == "y px" then return formula
	elseif formula.discriminator == "sum" then return { discriminator = "sum", operands = substitute_all(formula.operands) }
	elseif formula.discriminator == "product" then return { discriminator = "product", operands = substitute_all(formula.operands) }
	elseif formula.discriminator == "minimum" then return { discriminator = "minimum", operands = substitute_all(formula.operands) }
	elseif formula.discriminator == "maximum" then return { discriminator = "maximum", operands = substitute_all(formula.operands) }
	elseif formula.discriminator == "difference" then return { discriminator = "difference", minuend = M.substitute_time(formula.minuend, at_seconds), subtrahend = M.substitute_time(formula.subtrahend, at_seconds) }
	elseif formula.discriminator == "quotient" then return { discriminator = "quotient", dividend = M.substitute_time(formula.dividend, at_seconds), divisor = M.substitute_time(formula.divisor, at_seconds) }
	elseif formula.discriminator == "power" then return { discriminator = "power", base = M.substitute_time(formula.base, at_seconds), exponent = M.substitute_time(formula.exponent, at_seconds) }
	elseif formula.discriminator == "sine" then return { discriminator = "sine", angle_radians = M.substitute_time(formula.angle_radians, at_seconds) }
	else return { discriminator = "if less", left = M.substitute_time(formula.left, at_seconds), right = M.substitute_time(formula.right, at_seconds), value_if_less = M.substitute_time(formula.value_if_less, at_seconds), value_otherwise = M.substitute_time(formula.value_otherwise, at_seconds) } end
end

function M.create_channel_value_formula(input_number, channel)
	--: is(input_number, Number); is(channel, ColorChannel)
	--: returns(Formula)
	return { discriminator = "channel", input_number = input_number, channel = channel }
end

function M.create_sum_formula(operands)
	--: is(operands, List(Formula))
	--: returns(Formula)
	return { discriminator = "sum", operands = operands }
end

function M.create_product_formula(operands)
	--: is(operands, List(Formula))
	--: returns(Formula)
	return { discriminator = "product", operands = operands }
end

-- Returns the formulas that are directly in this one.
function M.list_operands(formula)
	--: is(formula, Formula)
	--: returns(List(Formula))
	local none = {} --: is(none, List(Formula))
	if type(formula) == "number" then return none end
	if formula.discriminator == "sum" or formula.discriminator == "product" or formula.discriminator == "minimum" or formula.discriminator == "maximum" then return formula.operands
	elseif formula.discriminator == "difference" then return { formula.minuend, formula.subtrahend }
	elseif formula.discriminator == "quotient" then return { formula.dividend, formula.divisor }
	elseif formula.discriminator == "power" then return { formula.base, formula.exponent }
	elseif formula.discriminator == "sine" then return { formula.angle_radians }
	elseif formula.discriminator == "if less" then return { formula.left, formula.right, formula.value_if_less, formula.value_otherwise }
	else return none end
end

-- parent_depth: how many operations contain this formula.
local function find_nested_formula_error(formula, input_count, parent_depth)
	--: is(formula, Formula)
	--: is(input_count, Number)
	--: is(parent_depth, Number)
	--: returns(Optional(String))
	local own_depth = parent_depth + 1
	if own_depth > MAX_DEPTH then return "the formula is too deep" end
	if type(formula) == "number" then return animated_values.find_animation_error(formula) end
	if formula.discriminator == "keyframes" then return animated_values.find_animation_error(formula) end
	if formula.discriminator == "channel" and (formula.input_number < 1 or formula.input_number > input_count or formula.input_number % 1 ~= 0) then return ("the formula wants picture %s of %d"):format(formula.input_number, input_count) end
	if (formula.discriminator == "minimum" or formula.discriminator == "maximum") and #formula.operands == 0 then return "nothing is the " .. formula.discriminator .. " of nothing" end
	for _, operand in ipairs(M.list_operands(formula)) do
		local error_message = find_nested_formula_error(operand, input_count, own_depth)
		if error_message then return error_message end
	end
	return nil
end

-- Returns the error message if the formula can't be calculated with this number of input images, otherwise nil.
function M.find_formula_error(formula, input_count)
	--: is(formula, Formula)
	--: is(input_count, Number)
	--: returns(Optional(String))
	return find_nested_formula_error(formula, input_count, 0)
end

-- Returns a function (x_px, y_px, channel_values) that calculates the formula, which can't depend on time: see substitute_time().
-- channel_values: red, green, blue and opacity of the first input image, then those of the second, and so on.
function M.compile(formula)
	--: is(formula, Formula)
	--: returns(Function({ Number, Number, ChannelValues }, { Number }))
	if type(formula) == "number" then
		local constant = formula
		return function() return constant end
	end
	local operand_functions = {} --: is(operand_functions, List(Function({ Number, Number, ChannelValues }, { Number })))
	for i, operand in ipairs(M.list_operands(formula)) do operand_functions[i] = M.compile(operand) end
	local function return_zero() return 0 end
	local first, second, third, fourth = operand_functions[1] or return_zero, operand_functions[2] or return_zero, operand_functions[3] or return_zero, operand_functions[4] or return_zero
	if formula.discriminator == "keyframes" or formula.discriminator == "seconds" then return return_zero
	elseif formula.discriminator == "channel" then
		local offset = (formula.input_number - 1) * 4 + (CHANNELS[formula.channel] or 1)
		return function(_, _, channel_values) return channel_values[offset] or 0 end
	elseif formula.discriminator == "x px" then return function(x) return x end
	elseif formula.discriminator == "y px" then return function(_, y) return y end
	elseif formula.discriminator == "sum" then return function(x, y, channel_values)
		local sum = 0
		for _, calculate_operand in ipairs(operand_functions) do sum = sum + calculate_operand(x, y, channel_values) end
		return sum
	end elseif formula.discriminator == "product" then return function(x, y, channel_values)
		local product = 1
		for _, calculate_operand in ipairs(operand_functions) do product = product * calculate_operand(x, y, channel_values) end
		return product
	end elseif formula.discriminator == "minimum" then return function(x, y, channel_values)
		local minimum = math.huge
		for _, calculate_operand in ipairs(operand_functions) do minimum = math.min(minimum, calculate_operand(x, y, channel_values)) end
		return minimum
	end elseif formula.discriminator == "maximum" then return function(x, y, channel_values)
		local maximum = -math.huge
		for _, calculate_operand in ipairs(operand_functions) do maximum = math.max(maximum, calculate_operand(x, y, channel_values)) end
		return maximum
	end elseif formula.discriminator == "difference" then return function(x, y, channel_values) return first(x, y, channel_values) - second(x, y, channel_values) end
	elseif formula.discriminator == "quotient" then return function(x, y, channel_values)
		local divisor = second(x, y, channel_values)
		return divisor == 0 and 0 or first(x, y, channel_values) / divisor
	end elseif formula.discriminator == "power" then return function(x, y, channel_values)
		local base = first(x, y, channel_values)
		return base < 0 and 0 or base ^ second(x, y, channel_values)
	end elseif formula.discriminator == "sine" then return function(x, y, channel_values) return math.sin(first(x, y, channel_values)) end
	else return function(x, y, channel_values) return first(x, y, channel_values) < second(x, y, channel_values) and third(x, y, channel_values) or fourth(x, y, channel_values) end end
end


return M
