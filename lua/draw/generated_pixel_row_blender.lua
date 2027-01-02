-- The implementation of draw.pixel_row_blender with functions that lua/vector_operations generates, so that they run with vector
-- instructions where that's possible.

local pixel_expressions = require("vector_operations.pixel_expressions")
local premultiplied_source_over_blending = require("draw.premultiplied_source_over_blending")
--: local pixel_row_blenders = require("draw.pixel_row_blender")
--: local vector_operation_interface = require("vector_operations.vector_operation_interface")

local generated_pixel_row_blender = {}

-- Two channels of 8 bits are calculated at once, each in a half of 16 bits, where no sum exceeds 255 * 255 + 128.
local function create_color_through_mask_expression()
	--: returns(pixel_expressions.PixelExpression)
	local constant_pixel_word, bitwise_and, bitwise_or = pixel_expressions.constant_pixel_word, pixel_expressions.bitwise_and, pixel_expressions.bitwise_or
	local add_32_bit_words, shift_bits_right, multiply = pixel_expressions.add_32_bit_words, pixel_expressions.shift_bits_right, pixel_expressions.multiply_16_bit_halves_by_byte
	local destination_pixel, color = pixel_expressions.destination_pixel(), pixel_expressions.call_parameter_word()
	local LOW_BYTE, LOW_BYTE_OF_EACH_HALF, HIGH_BYTE_OF_EACH_HALF = constant_pixel_word(0xFF), constant_pixel_word(0x00FF00FF), constant_pixel_word(0xFF00FF00)
	local opaque_color = bitwise_or(color, constant_pixel_word(0xFF000000))
	-- Is the mask's byte if the color's alpha is 255.
	local color_share = bitwise_and(shift_bits_right(add_32_bit_words(multiply(pixel_expressions.mask_byte(), shift_bits_right(color, 24)), LOW_BYTE), 8), LOW_BYTE)
	local destination_share = pixel_expressions.bitwise_exclusive_or(color_share, LOW_BYTE)

	-- The weighted mean, rounded to the nearest. The results are in the high byte of each half.
	local function mix_into_high_bytes(color_channel_pair, destination_channel_pair)
		--: is(color_channel_pair, pixel_expressions.PixelExpression); is(destination_channel_pair, pixel_expressions.PixelExpression)
		--: returns(pixel_expressions.PixelExpression)
		local rounded_sum = add_32_bit_words(add_32_bit_words(multiply(color_channel_pair, color_share), multiply(destination_channel_pair, destination_share)), constant_pixel_word(0x00800080))
		return add_32_bit_words(rounded_sum, bitwise_and(shift_bits_right(rounded_sum, 8), LOW_BYTE_OF_EACH_HALF))
	end
	local function get_high_bytes(pixel)
		--: is(pixel, pixel_expressions.PixelExpression)
		--: returns(pixel_expressions.PixelExpression)
		return bitwise_and(shift_bits_right(pixel, 8), LOW_BYTE_OF_EACH_HALF)
	end
	return bitwise_or(get_high_bytes(mix_into_high_bytes(bitwise_and(opaque_color, LOW_BYTE_OF_EACH_HALF), bitwise_and(destination_pixel, LOW_BYTE_OF_EACH_HALF))),
		bitwise_and(mix_into_high_bytes(get_high_bytes(opaque_color), get_high_bytes(destination_pixel)), HIGH_BYTE_OF_EACH_HALF))
end

function generated_pixel_row_blender.create_generated_pixel_row_blender(vector_operation_compiler)
	--: is(vector_operation_compiler, vector_operation_interface.VectorOperationCompiler)
	--: returns(pixel_row_blenders.PixelRowBlender)
	return { blend_premultiplied_pixels_source_over = premultiplied_source_over_blending.compile_premultiplied_source_over_blending(vector_operation_compiler),
		blend_color_through_mask = vector_operation_compiler.compile_masked_pixel_row_operation(create_color_through_mask_expression()) }
end

return generated_pixel_row_blender
