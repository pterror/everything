-- Generates functions from operations on rows of pixels (pixel_expressions.lua). There are two implementations,
-- plain_lua_vector_operation_compiler.lua and sse2_vector_operation_compiler.lua. Their functions write the same pixels and raise
-- the same errors. The composition root chooses one at startup.
--
-- The functions read and write only the pixels that they are told to, whatever they are called with: each memory has to be
-- UInt32s, or Bytes for a mask (bind/memory.lua), the destination writable, and a call whose indexes or count don't fit into them
-- raises an error, as does one where the pixels that are written and read overlap, or where the mask is in the memory that the
-- destination is in.

--: local pixel_expressions = require("vector_operations.pixel_expressions")
--: local memories = require("bind.memory")

-- operation(destination_pixels, destination_first_index, source_pixels, source_first_index, pixel_count): replaces each of the
-- pixel_count destination pixels from destination_first_index on by the value of the expression for it and the source pixel at
-- the same distance from source_first_index.
--: PixelRowOperationFunction = Function({ memories.UInt32s, Number, memories.UInt32s, Number, Number }, {})

-- operation(destination_pixels, destination_first_index, mask_bytes, mask_first_index, pixel_count, call_parameter_word): the same
-- with the byte of the mask at the same distance from mask_first_index. call_parameter_word: a whole number from 0 to 2^32 - 1.
--: MaskedPixelRowOperationFunction = Function({ memories.UInt32s, Number, memories.Bytes, Number, Number, Number }, {})

local VectorOperationCompiler = {} --: is_interface(VectorOperationCompiler)
function VectorOperationCompiler.compile_pixel_row_operation(result_pixel_expression)
	--: is(result_pixel_expression, pixel_expressions.PixelExpression)
	--: returns(PixelRowOperationFunction)
end
function VectorOperationCompiler.compile_masked_pixel_row_operation(result_pixel_expression)
	--: is(result_pixel_expression, pixel_expressions.PixelExpression)
	--: returns(MaskedPixelRowOperationFunction)
end

return { VectorOperationCompiler = VectorOperationCompiler }
