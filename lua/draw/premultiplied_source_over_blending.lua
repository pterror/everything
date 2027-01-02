-- Draws a row of premultiplied 0xAARRGGBB pixels over another one (Porter and Duff's "source over"), as draw.raster draws
-- pictures with transparent parts. Written for lua/vector_operations, so that it runs with vector instructions where it can.

local pixel_expressions = require("vector_operations.pixel_expressions")
local vector_operation_interface = require("vector_operations.vector_operation_interface")

local premultiplied_source_over_blending = {}

local function create_source_over_expression()
	--: returns(pixel_expressions.PixelExpression)
	local constant_pixel_word, bitwise_and = pixel_expressions.constant_pixel_word, pixel_expressions.bitwise_and
	local add_32_bit_words, shift_bits_right = pixel_expressions.add_32_bit_words, pixel_expressions.shift_bits_right
	local destination_pixel, source_pixel = pixel_expressions.destination_pixel(), pixel_expressions.source_pixel()
	-- Two channels of 8 bits are calculated at once, each in a half of 16 bits.
	local LOW_BYTE_OF_EACH_HALF, HIGH_BYTE_OF_EACH_HALF = constant_pixel_word(0x00FF00FF), constant_pixel_word(0xFF00FF00)
	-- 255 - the source's alpha.
	local destination_share = pixel_expressions.bitwise_exclusive_or(shift_bits_right(source_pixel, 24), constant_pixel_word(0xFF))

	-- channel_pair * destination_share / 255, rounded to the nearest. The results are in the high byte of each half.
	local function scale_into_high_bytes(channel_pair)
		--: is(channel_pair, pixel_expressions.PixelExpression)
		--: returns(pixel_expressions.PixelExpression)
		local rounded_product = add_32_bit_words(pixel_expressions.multiply_16_bit_halves_by_byte(channel_pair, destination_share), constant_pixel_word(0x00800080))
		return add_32_bit_words(rounded_product, bitwise_and(shift_bits_right(rounded_product, 8), LOW_BYTE_OF_EACH_HALF))
	end
	local scaled_red_and_blue = bitwise_and(shift_bits_right(scale_into_high_bytes(bitwise_and(destination_pixel, LOW_BYTE_OF_EACH_HALF)), 8), LOW_BYTE_OF_EACH_HALF)
	local scaled_alpha_and_green = bitwise_and(scale_into_high_bytes(bitwise_and(shift_bits_right(destination_pixel, 8), LOW_BYTE_OF_EACH_HALF)), HIGH_BYTE_OF_EACH_HALF)
	return pixel_expressions.bitwise_or(add_32_bit_words(bitwise_and(source_pixel, LOW_BYTE_OF_EACH_HALF), scaled_red_and_blue),
		add_32_bit_words(bitwise_and(source_pixel, HIGH_BYTE_OF_EACH_HALF), scaled_alpha_and_green))
end

-- blend(destination_pixels, destination_first_index, source_pixels, source_first_index, pixel_count)
function premultiplied_source_over_blending.compile_premultiplied_source_over_blending(vector_operation_compiler)
	--: is(vector_operation_compiler, vector_operation_interface.VectorOperationCompiler)
	--: returns(vector_operation_interface.PixelRowOperationFunction)
	return vector_operation_compiler.compile_pixel_row_operation(create_source_over_expression())
end

return premultiplied_source_over_blending
