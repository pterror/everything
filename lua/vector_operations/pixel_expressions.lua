-- The language in which an operation on rows of pixels is written: an expression that computes the new value of a destination
-- pixel from that pixel and the source pixel, or the byte of a mask, at the same place. An expression is plain data. A compiler
-- (vector_operation_interface.lua) generates a function from it, as plain Lua or as vector instructions.
--
-- Nothing here says how many pixels a processor handles at once, so that a wider instruction set needs no other operations.
--
-- Every value is a word of 32 bits:
--   destination_pixel(), constant_pixel_word(value), with value from 0 to 2^32 - 1
--   source_pixel(): only in an operation with source pixels
--   mask_byte(), from 0 to 255, and call_parameter_word(), which is the same for all pixels of a call: only in an operation with a mask
--   bitwise_and(left, right), bitwise_or(left, right), bitwise_exclusive_or(left, right)
--   shift_bits_right(value, bit_count): by 0 to 31 bits, with zeros from the left
--   add_32_bit_words(left, right): the carry out of the highest bit is lost
--   multiply_16_bit_halves_by_byte(halves, byte_factor): multiplies each 16-bit half by the factor. Only bits 0 to 7 and 16 to
--     23 of `halves` and bits 0 to 7 of `byte_factor` can be set, so that no product is larger than its half.
--     pixel_expression_analysis.lua refuses an expression where that isn't certain.
--
-- An expression that is used in several places is computed once.

-- constant_word_value: of a constant. shifted_bit_count: of a shift. Both are 0 for the others.
--: PixelOperation = OneOf("destination_pixel", "source_pixel", "mask_byte", "call_parameter_word", "constant", "bitwise_and", "bitwise_or", "bitwise_exclusive_or", "shift_bits_right", "add_32_bit_words", "multiply_16_bit_halves_by_byte")
--: PixelExpression = { pixel_operation = PixelOperation, constant_word_value = Number, shifted_bit_count = Number, left_operand_expression = Optional(PixelExpression), right_operand_expression = Optional(PixelExpression) }

local pixel_expressions = {}

local function create_pixel_expression(pixel_operation, constant_word_value, shifted_bit_count, left_operand_expression, right_operand_expression)
	--: is(pixel_operation, PixelOperation); is(constant_word_value, Number); is(shifted_bit_count, Number); is(left_operand_expression, Optional(PixelExpression)); is(right_operand_expression, Optional(PixelExpression))
	--: returns(PixelExpression)
	return { pixel_operation = pixel_operation, constant_word_value = constant_word_value, shifted_bit_count = shifted_bit_count, left_operand_expression = left_operand_expression, right_operand_expression = right_operand_expression }
end

function pixel_expressions.destination_pixel()
	--: returns(PixelExpression)
	return create_pixel_expression("destination_pixel", 0, 0, nil, nil)
end

function pixel_expressions.source_pixel()
	--: returns(PixelExpression)
	return create_pixel_expression("source_pixel", 0, 0, nil, nil)
end

function pixel_expressions.mask_byte()
	--: returns(PixelExpression)
	return create_pixel_expression("mask_byte", 0, 0, nil, nil)
end

function pixel_expressions.call_parameter_word()
	--: returns(PixelExpression)
	return create_pixel_expression("call_parameter_word", 0, 0, nil, nil)
end

function pixel_expressions.constant_pixel_word(constant_word_value)
	--: is(constant_word_value, Number)
	--: returns(PixelExpression)
	return create_pixel_expression("constant", constant_word_value, 0, nil, nil)
end

function pixel_expressions.bitwise_and(left, right)
	--: is(left, PixelExpression); is(right, PixelExpression)
	--: returns(PixelExpression)
	return create_pixel_expression("bitwise_and", 0, 0, left, right)
end

function pixel_expressions.bitwise_or(left, right)
	--: is(left, PixelExpression); is(right, PixelExpression)
	--: returns(PixelExpression)
	return create_pixel_expression("bitwise_or", 0, 0, left, right)
end

function pixel_expressions.bitwise_exclusive_or(left, right)
	--: is(left, PixelExpression); is(right, PixelExpression)
	--: returns(PixelExpression)
	return create_pixel_expression("bitwise_exclusive_or", 0, 0, left, right)
end

function pixel_expressions.shift_bits_right(value, bit_count)
	--: is(value, PixelExpression); is(bit_count, Number)
	--: returns(PixelExpression)
	return create_pixel_expression("shift_bits_right", 0, bit_count, value, nil)
end

function pixel_expressions.add_32_bit_words(left, right)
	--: is(left, PixelExpression); is(right, PixelExpression)
	--: returns(PixelExpression)
	return create_pixel_expression("add_32_bit_words", 0, 0, left, right)
end

function pixel_expressions.multiply_16_bit_halves_by_byte(halves, byte_factor)
	--: is(halves, PixelExpression); is(byte_factor, PixelExpression)
	--: returns(PixelExpression)
	return create_pixel_expression("multiply_16_bit_halves_by_byte", 0, 0, halves, byte_factor)
end

return pixel_expressions
