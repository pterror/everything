-- Checks a pixel expression (pixel_expressions.lua) and turns it into the list of instructions from which a compiler generates
-- code. The compilers only use what comes out of this: their source and machine code contain nothing from the expression but
-- the numbers that were checked here.

local bit = require("bit")
local pixel_expressions = require("vector_operations.pixel_expressions")

-- The operands are positions in the list, 0 where there is none. possible_bit_mask: the bits that can be set in the value, from 0
-- to 2^32 - 1. value_slot: where a compiler keeps the value, from 1 to MOST_VALUES_KEPT_AT_ONCE. Values that are needed at the
-- same time have different slots. A constant and the call's parameter keep their slots for the whole operation, as a compiler sets them once. The result of
-- an instruction can have the slot of its first operand, but not that of another second operand.
--: PixelInstruction = { value_slot = Number, instruction_pixel_operation = pixel_expressions.PixelOperation, instruction_constant_word = Number, instruction_shift_bit_count = Number, first_operand_position = Number, second_operand_position = Number, possible_bit_mask = Number }
--: AnalyzedPixelExpression = { pixel_instructions = List(PixelInstruction), result_instruction_position = Number }

-- What an operation computes the new pixels from, besides the destination's.
--: PixelRowSourceKind = OneOf("source_pixels", "mask_bytes")
local SOURCE_KIND_BY_OPERATION = { source_pixel = "source_pixels", mask_byte = "mask_bytes", call_parameter_word = "mask_bytes" } --: is(SOURCE_KIND_BY_OPERATION, Map(String, PixelRowSourceKind))

local MOST_PIXEL_INSTRUCTIONS = 64
-- SSE2 has 16 registers, and one is needed for the compiler's own use. The plain Lua version refuses the same expressions.
local MOST_VALUES_KEPT_AT_ONCE = 15
local ALL_BITS = 0xFFFFFFFF
local LOW_BYTE_OF_EACH_HALF = 0x00FF00FF
local LOW_BYTE = 0xFF

local OPERAND_COUNTS = { destination_pixel = 0, source_pixel = 0, mask_byte = 0, call_parameter_word = 0, constant = 0, bitwise_and = 2, bitwise_or = 2,
	bitwise_exclusive_or = 2, shift_bits_right = 1, add_32_bit_words = 2, multiply_16_bit_halves_by_byte = 2 }

local pixel_expression_analysis = {}

-- As a number from 0 to 2^32 - 1.
local function unsigned_word(value)
	--: is(value, Number)
	--: returns(Number)
	return value % 2 ^ 32
end

local function whole_number_between(value, least, greatest, name)
	--: is(value, Number); is(least, Number); is(greatest, Number); is(name, String)
	--: returns(Number)
	if not (value >= least and value <= greatest and value % 1 == 0) then
		error(name .. " has to be a whole number from " .. ("%d"):format(least) .. " to " .. ("%d"):format(greatest), 0)
	end
	return value
end

function pixel_expression_analysis.is_same_for_all_pixels(pixel_operation)
	--: is(pixel_operation, pixel_expressions.PixelOperation)
	--: returns(Boolean)
	return pixel_operation == "constant" or pixel_operation == "call_parameter_word"
end

local function assign_value_slots(instructions, result_position)
	--: is(instructions, List(PixelInstruction)); is(result_position, Number)
	--: returns()
	local last_use_positions = {} --: is(last_use_positions, Map(Number, Number))
	for position, instruction in ipairs(instructions) do
		last_use_positions[instruction.first_operand_position] = position
		last_use_positions[instruction.second_operand_position] = position
	end
	last_use_positions[result_position] = #instructions + 1

	local is_slot_taken = {} --: is(is_slot_taken, Map(Number, Boolean))
	local function take_slot()
		--: returns(Number)
		for slot = 1, MOST_VALUES_KEPT_AT_ONCE do
			if not is_slot_taken[slot] then
				is_slot_taken[slot] = true
				return slot
			end
		end
		error("the expression needs more than " .. MOST_VALUES_KEPT_AT_ONCE .. " values at once", 0)
		return 0
	end
	local function free_slot_after_last_use(operand_position, position, result_slot)
		--: is(operand_position, Number); is(position, Number); is(result_slot, Number)
		--: returns()
		local operand = instructions[operand_position]
		if operand and operand.value_slot ~= result_slot and not pixel_expression_analysis.is_same_for_all_pixels(operand.instruction_pixel_operation) and last_use_positions[operand_position] == position then
			is_slot_taken[operand.value_slot] = false
		end
	end
	for _, instruction in ipairs(instructions) do
		if pixel_expression_analysis.is_same_for_all_pixels(instruction.instruction_pixel_operation) then instruction.value_slot = take_slot() end
	end
	for position, instruction in ipairs(instructions) do
		if not pixel_expression_analysis.is_same_for_all_pixels(instruction.instruction_pixel_operation) then
			free_slot_after_last_use(instruction.first_operand_position, position, 0)
			instruction.value_slot = take_slot()
			free_slot_after_last_use(instruction.second_operand_position, position, instruction.value_slot)
		end
	end
end

function pixel_expression_analysis.analyze_pixel_expression(result_pixel_expression, source_kind)
	--: is(result_pixel_expression, pixel_expressions.PixelExpression); is(source_kind, PixelRowSourceKind)
	--: returns(AnalyzedPixelExpression)
	local instructions = {} --: is(instructions, List(PixelInstruction))
	local positions_by_expression = {} --: is(positions_by_expression, Map(pixel_expressions.PixelExpression, Number))
	local positions_by_constant = {} --: is(positions_by_constant, Map(Number, Number))
	local unfinished_expressions = {} --: is(unfinished_expressions, Map(pixel_expressions.PixelExpression, Boolean))

	local function add_expression(expression)
		--: is(expression, pixel_expressions.PixelExpression)
		--: returns(Number)
		local known_position = positions_by_expression[expression]
		if known_position then return known_position end
		if unfinished_expressions[expression] then error("an expression is part of itself", 0) end
		unfinished_expressions[expression] = true
		local operation = expression.pixel_operation
		local operand_count = OPERAND_COUNTS[operation]
		if not operand_count then error("an unknown operation", 0) end
		if (SOURCE_KIND_BY_OPERATION[operation] or source_kind) ~= source_kind then error("an operation with " .. source_kind .. " has no " .. operation, 0) end
		local first_position, second_position = 0, 0
		local first_bits, second_bits = 0, 0
		if operand_count >= 1 then
			local operand = expression.left_operand_expression
			if not operand then error(operation .. " lacks its operand", 0) end
			first_position = add_expression(operand)
			local first = instructions[first_position]
			first_bits = first and first.possible_bit_mask or ALL_BITS
		end
		if operand_count == 2 then
			local operand = expression.right_operand_expression
			if not operand then error(operation .. " lacks its second operand", 0) end
			second_position = add_expression(operand)
			local second = instructions[second_position]
			second_bits = second and second.possible_bit_mask or ALL_BITS
		end
		local constant_word, shift_bit_count, possible_bits = 0, 0, ALL_BITS
		if operation == "constant" then
			constant_word = whole_number_between(expression.constant_word_value, 0, ALL_BITS, "a constant")
			possible_bits = constant_word
			local same_constant_position = positions_by_constant[constant_word]
			if same_constant_position then
				positions_by_expression[expression] = same_constant_position
				return same_constant_position
			end
		elseif operation == "mask_byte" then
			possible_bits = LOW_BYTE
		elseif operation == "bitwise_and" then
			possible_bits = unsigned_word(bit.band(first_bits, second_bits))
		elseif operation == "bitwise_or" or operation == "bitwise_exclusive_or" then
			possible_bits = unsigned_word(bit.bor(first_bits, second_bits))
		elseif operation == "shift_bits_right" then
			shift_bit_count = whole_number_between(expression.shifted_bit_count, 0, 31, "the number of bits of a shift")
			possible_bits = unsigned_word(bit.rshift(first_bits, shift_bit_count))
		elseif operation == "multiply_16_bit_halves_by_byte" then
			if unsigned_word(bit.bor(first_bits, LOW_BYTE_OF_EACH_HALF)) ~= LOW_BYTE_OF_EACH_HALF or unsigned_word(bit.bor(second_bits, LOW_BYTE)) ~= LOW_BYTE then
				error("the operands of multiply_16_bit_halves_by_byte might have bits that aren't allowed", 0)
			end
		end
		if #instructions == MOST_PIXEL_INSTRUCTIONS then error("the expression is too large", 0) end
		instructions[#instructions + 1] = { value_slot = 0, instruction_pixel_operation = operation, instruction_constant_word = constant_word, instruction_shift_bit_count = shift_bit_count,
			first_operand_position = first_position, second_operand_position = second_position, possible_bit_mask = possible_bits }
		positions_by_expression[expression] = #instructions
		if operation == "constant" then positions_by_constant[constant_word] = #instructions end
		return #instructions
	end

	local result_position = add_expression(result_pixel_expression)
	assign_value_slots(instructions, result_position)
	return { pixel_instructions = instructions, result_instruction_position = result_position }
end

return pixel_expression_analysis
