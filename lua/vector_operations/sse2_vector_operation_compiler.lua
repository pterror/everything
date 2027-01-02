-- The implementation of vector_operation_interface.lua with SSE2, which every x86-64 processor has. lua/linux.lua and
-- lua/windows.lua only create it in a process that may run new machine code.

local pixel_expression_analysis = require("vector_operations.pixel_expression_analysis")
local pixel_row_lua_source = require("vector_operations.pixel_row_lua_source")
local sse2_pixel_row_code = require("vector_operations.sse2_pixel_row_code")
local vector_operation_interface = require("vector_operations.vector_operation_interface")
local memories = require("bind.memory")
--: local pixel_expressions = require("vector_operations.pixel_expressions")
--: local sse2_code_types = require("vector_operations.sse2_pixel_row_code")

-- See bind/raw_executable_memory.lua. load_pixel_row_code(machine_code), load_masked_pixel_row_code(machine_code) -> the function in
-- it, or nil if the system refuses to make memory executable.
--: LoadedPixelRowCode = { loaded_pixel_row_code_is_opaque = Boolean }
--: LoadedMaskedPixelRowCode = { loaded_masked_pixel_row_code_is_opaque = Boolean }
--: ExecutableMemory = { load_pixel_row_code = Function({ String }, { Optional(LoadedPixelRowCode) }), load_masked_pixel_row_code = Function({ String }, { Optional(LoadedMaskedPixelRowCode) }) }
--: Sse2RowFunctionFactory = Function({ memories.FindUInt32MemoryAddress, LoadedPixelRowCode }, { vector_operation_interface.PixelRowOperationFunction })
--: Sse2MaskedRowFunctionFactory = Function({ memories.FindUInt32MemoryAddress, memories.FindBytesMemoryAddress, LoadedMaskedPixelRowCode }, { vector_operation_interface.MaskedPixelRowOperationFunction })
--: Sse2CompilerDependencies = { find_uint32_memory_address = memories.FindUInt32MemoryAddress, find_bytes_memory_address = memories.FindBytesMemoryAddress, load_sse2_row_function_factory = Function({ String }, { Sse2RowFunctionFactory }), load_sse2_masked_row_function_factory = Function({ String }, { Sse2MaskedRowFunctionFactory }), executable_memory = ExecutableMemory, machine_code_calling_convention = sse2_code_types.CallingConvention, fallback_vector_operation_compiler = vector_operation_interface.VectorOperationCompiler }
--: extends(Sse2CompilerDependencies, memories.MemoryAddressFinder)

local sse2_vector_operation_compiler = {}

function sse2_vector_operation_compiler.create_sse2_vector_operation_compiler(dependencies)
	--: is(dependencies, Sse2CompilerDependencies)
	--: returns(vector_operation_interface.VectorOperationCompiler)
	local function assemble_operation(result_pixel_expression, source_kind)
		--: is(result_pixel_expression, pixel_expressions.PixelExpression); is(source_kind, pixel_expression_analysis.PixelRowSourceKind)
		--: returns(String)
		return sse2_pixel_row_code.assemble_pixel_row_operation(pixel_expression_analysis.analyze_pixel_expression(result_pixel_expression, source_kind), source_kind, dependencies.machine_code_calling_convention)
	end
	-- The system can start to refuse executable memory at any time.
	return { compile_pixel_row_operation = function(result_pixel_expression)
		local pixel_row_code = dependencies.executable_memory.load_pixel_row_code(assemble_operation(result_pixel_expression, "source_pixels"))
		if not pixel_row_code then return dependencies.fallback_vector_operation_compiler.compile_pixel_row_operation(result_pixel_expression) end
		local create_pixel_row_function = dependencies.load_sse2_row_function_factory(pixel_row_lua_source.build_source_with_source_pixels({ "find_uint32_memory_address", "pixel_row_code" },
			{ "pixel_row_code(destination_start_address, source_start_address, pixel_count)" }))
		return create_pixel_row_function(dependencies.find_uint32_memory_address, pixel_row_code)
	end, compile_masked_pixel_row_operation = function(result_pixel_expression)
		local masked_pixel_row_code = dependencies.executable_memory.load_masked_pixel_row_code(assemble_operation(result_pixel_expression, "mask_bytes"))
		if not masked_pixel_row_code then return dependencies.fallback_vector_operation_compiler.compile_masked_pixel_row_operation(result_pixel_expression) end
		local create_masked_row_function = dependencies.load_sse2_masked_row_function_factory(pixel_row_lua_source.build_source_with_mask({ "find_uint32_memory_address", "find_bytes_memory_address", "masked_pixel_row_code" },
			{ "masked_pixel_row_code(destination_start_address, source_start_address, pixel_count, call_parameter_word)" }))
		return create_masked_row_function(dependencies.find_uint32_memory_address, dependencies.find_bytes_memory_address, masked_pixel_row_code)
	end }
end

return sse2_vector_operation_compiler
