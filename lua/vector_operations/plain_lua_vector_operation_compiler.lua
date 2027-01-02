-- The implementation of vector_operation_interface.lua without vector instructions, for every processor, and for processes
-- that may not run new machine code. It generates Lua source, which LuaJIT compiles like any other.

local pixel_expression_analysis = require("vector_operations.pixel_expression_analysis")
local pixel_row_lua_source = require("vector_operations.pixel_row_lua_source")
local vector_operation_interface = require("vector_operations.vector_operation_interface")
--: local pixel_expressions = require("vector_operations.pixel_expressions")
local memories = require("bind.memory")

-- load_plain_lua_row_function_factory(source) -> what the chunk `source` returns.
--: PlainRowFunctionFactory = Function({ memories.FindUInt32MemoryAddress }, { vector_operation_interface.PixelRowOperationFunction })
--: PlainMaskedRowFunctionFactory = Function({ memories.FindUInt32MemoryAddress, memories.FindBytesMemoryAddress }, { vector_operation_interface.MaskedPixelRowOperationFunction })
--: PlainLuaCompilerDependencies = { find_uint32_memory_address = memories.FindUInt32MemoryAddress, find_bytes_memory_address = memories.FindBytesMemoryAddress, load_plain_lua_row_function_factory = Function({ String }, { PlainRowFunctionFactory }), load_plain_lua_masked_row_function_factory = Function({ String }, { PlainMaskedRowFunctionFactory }) }
--: extends(PlainLuaCompilerDependencies, memories.MemoryAddressFinder)

local FUNCTION_NAMES = { bitwise_and = "bitwise_and", bitwise_or = "bitwise_or", bitwise_exclusive_or = "bitwise_exclusive_or" }

local function lua_expression(instruction)
	--: is(instruction, pixel_expression_analysis.PixelInstruction)
	--: returns(String)
	local operation = instruction.instruction_pixel_operation
	local first_operand_name = "value_" .. instruction.first_operand_position
	local second_operand_name = "value_" .. instruction.second_operand_position
	if operation == "destination_pixel" then
		return "destination_start_address[pixel_index]"
	elseif operation == "source_pixel" or operation == "mask_byte" then
		return "source_start_address[pixel_index]"
	elseif operation == "call_parameter_word" then
		return "call_parameter_word"
	elseif operation == "constant" then
		return ("%.0f"):format(instruction.instruction_constant_word)
	elseif operation == "shift_bits_right" then
		return "shift_bits_right(" .. first_operand_name .. ", " .. ("%d"):format(instruction.instruction_shift_bit_count) .. ")"
	elseif operation == "add_32_bit_words" then
		-- The sum of two doubles, without the bits above the 32nd.
		return "to_32_bits(" .. first_operand_name .. " + " .. second_operand_name .. ")"
	elseif operation == "multiply_16_bit_halves_by_byte" then
		-- No product is larger than its half, so that one multiplication gives both.
		return first_operand_name .. " * " .. second_operand_name
	end
	return (FUNCTION_NAMES[operation] or "") .. "(" .. first_operand_name .. ", " .. second_operand_name .. ")"
end

local BIT_OPERATIONS_SOURCE = table.concat({
	"local bit = require('bit')",
	"local bitwise_and, bitwise_or, bitwise_exclusive_or = bit.band, bit.bor, bit.bxor",
	"local shift_bits_right, to_32_bits = bit.rshift, bit.tobit",
	"",
}, "\n")

local function create_loop_lines(analyzed_expression)
	--: is(analyzed_expression, pixel_expression_analysis.AnalyzedPixelExpression)
	--: returns(List(String))
	local source_lines = { "for pixel_index = 0, pixel_count - 1 do" }
	for position, instruction in ipairs(analyzed_expression.pixel_instructions) do
		source_lines[#source_lines + 1] = "local value_" .. position .. " = " .. lua_expression(instruction)
	end
	source_lines[#source_lines + 1] = "destination_start_address[pixel_index] = value_" .. analyzed_expression.result_instruction_position
	source_lines[#source_lines + 1] = "end"
	return source_lines
end

local plain_lua_vector_operation_compiler = {}

function plain_lua_vector_operation_compiler.create_plain_lua_vector_operation_compiler(dependencies)
	--: is(dependencies, PlainLuaCompilerDependencies)
	--: returns(vector_operation_interface.VectorOperationCompiler)
	return { compile_pixel_row_operation = function(result_pixel_expression)
		local loop_lines = create_loop_lines(pixel_expression_analysis.analyze_pixel_expression(result_pixel_expression, "source_pixels"))
		local create_pixel_row_function = dependencies.load_plain_lua_row_function_factory(BIT_OPERATIONS_SOURCE .. pixel_row_lua_source.build_source_with_source_pixels({ "find_uint32_memory_address" }, loop_lines))
		return create_pixel_row_function(dependencies.find_uint32_memory_address)
	end, compile_masked_pixel_row_operation = function(result_pixel_expression)
		local loop_lines = create_loop_lines(pixel_expression_analysis.analyze_pixel_expression(result_pixel_expression, "mask_bytes"))
		local create_masked_row_function = dependencies.load_plain_lua_masked_row_function_factory(BIT_OPERATIONS_SOURCE
			.. pixel_row_lua_source.build_source_with_mask({ "find_uint32_memory_address", "find_bytes_memory_address" }, loop_lines))
		return create_masked_row_function(dependencies.find_uint32_memory_address, dependencies.find_bytes_memory_address)
	end }
end

return plain_lua_vector_operation_compiler
