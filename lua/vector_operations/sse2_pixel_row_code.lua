-- Generates x86-64 machine code with SSE2 for an operation on a row of pixels:
--
--   source_pixels: void operation(uint32_t *destination_pixels, const uint32_t *source_pixels, int32_t pixel_count)
--   mask_bytes: void operation(uint32_t *destination_pixels, const uint8_t *mask_bytes, int32_t pixel_count, uint32_t call_parameter_word)
--
-- It reads elements 0 to pixel_count - 1 of destination_pixels and of source_pixels or mask_bytes, and writes only
-- destination_pixels[0 .. pixel_count - 1] and, on Windows, its own stack frame. Four pixels are computed at once, and the last
-- 1 to 3 one by one.

local x86_64_assemblers = require("vector_operations.x86_64_assembler")
local pixel_expression_analysis = require("vector_operations.pixel_expression_analysis")

--: CallingConvention = OneOf("system_v", "windows_x64")

local RAX, RCX, RDX, RSP, RSI, RDI, R8, R9 = 0, 1, 2, 4, 6, 7, 8, 9
-- For one instruction's own use. The others hold values: a value's slot is its register.
local SCRATCH_REGISTER = 0
-- The registers from here on have to be kept on Windows.
local FIRST_KEPT_REGISTER_ON_WINDOWS = 6

local PACKED_OPERATIONS = { bitwise_and = "pand", bitwise_or = "por", bitwise_exclusive_or = "pxor", add_32_bit_words = "paddd" }

local sse2_pixel_row_code = {}

function sse2_pixel_row_code.assemble_pixel_row_operation(analyzed_expression, source_kind, calling_convention)
	--: is(analyzed_expression, pixel_expression_analysis.AnalyzedPixelExpression); is(source_kind, pixel_expression_analysis.PixelRowSourceKind)
	--: is(calling_convention, CallingConvention)
	--: returns(String)
	local assembler = x86_64_assemblers.create_x86_64_assembler()
	local instructions = analyzed_expression.pixel_instructions
	local highest_register = SCRATCH_REGISTER
	for _, instruction in ipairs(instructions) do
		if instruction.value_slot > highest_register then highest_register = instruction.value_slot end
	end
	local function register_of(position)
		--: is(position, Number)
		--: returns(Number)
		local instruction = instructions[position]
		return instruction and instruction.value_slot or SCRATCH_REGISTER
	end
	local function create_memory_operand(base_register, displacement)
		--: is(base_register, Number); is(displacement, Number)
		--: returns(x86_64_assemblers.MemoryOperand)
		return { base_register = base_register, displacement = displacement }
	end

	local destination_address, source_address, pixel_count, call_parameter = RDI, RSI, RDX, RCX
	local kept_register_count = 0
	if calling_convention == "windows_x64" then
		destination_address, source_address, pixel_count, call_parameter = RCX, RDX, R8, R9
		if highest_register >= FIRST_KEPT_REGISTER_ON_WINDOWS then kept_register_count = highest_register - FIRST_KEPT_REGISTER_ON_WINDOWS + 1 end
	end
	-- After the entry, rsp is 8 more than a multiple of 16. The saved registers have to be aligned to 16 bytes. The frame is less
	-- than a page, so that Windows needs no stack probe.
	local frame_byte_count = kept_register_count > 0 and 16 * kept_register_count + 8 or 0
	if frame_byte_count > 0 then
		assembler.append_subtract_pointer_immediate(RSP, frame_byte_count)
		for index = 0, kept_register_count - 1 do assembler.append_movdqa_store(create_memory_operand(RSP, 16 * index), FIRST_KEPT_REGISTER_ON_WINDOWS + index) end
	end

	for position, instruction in ipairs(instructions) do
		if instruction.instruction_pixel_operation == "constant" then
			assembler.append_move_immediate(RAX, instruction.instruction_constant_word)
			assembler.append_movd_load(register_of(position), RAX)
		elseif instruction.instruction_pixel_operation == "call_parameter_word" then
			assembler.append_movd_load(register_of(position), call_parameter)
		end
		if pixel_expression_analysis.is_same_for_all_pixels(instruction.instruction_pixel_operation) then assembler.append_pshufd(register_of(position), register_of(position), 0) end
	end

	-- is_single_pixel: only 4 bytes are loaded and stored, and the other three lanes are computed from zeros and dropped.
	local function append_body(is_single_pixel)
		--: is(is_single_pixel, Boolean)
		--: returns()
		for position, instruction in ipairs(instructions) do
			local operation = instruction.instruction_pixel_operation
			local result_register = register_of(position)
			local first_operand_register, second_operand_register = register_of(instruction.first_operand_position), register_of(instruction.second_operand_position)
			if operation == "destination_pixel" or operation == "source_pixel" then
				local pixel_memory_operand = create_memory_operand(operation == "destination_pixel" and destination_address or source_address, 0)
				if is_single_pixel then assembler.append_movd_load(result_register, pixel_memory_operand) else assembler.append_movdqu_load(result_register, pixel_memory_operand) end
			elseif operation == "mask_byte" then
				if is_single_pixel then
					assembler.append_movzx_byte_load(RAX, create_memory_operand(source_address, 0))
					assembler.append_movd_load(result_register, RAX)
				else
					-- Four bytes, each widened to 32 bits by zeros.
					assembler.append_movd_load(result_register, create_memory_operand(source_address, 0))
					assembler.append_packed_instruction("pxor", SCRATCH_REGISTER, SCRATCH_REGISTER)
					assembler.append_packed_instruction("punpcklbw", result_register, SCRATCH_REGISTER)
					assembler.append_packed_instruction("punpcklwd", result_register, SCRATCH_REGISTER)
				end
			elseif operation == "shift_bits_right" then
				if result_register ~= first_operand_register then assembler.append_packed_instruction("movdqa", result_register, first_operand_register) end
				assembler.append_shift_right_instruction(result_register, instruction.instruction_shift_bit_count)
			elseif operation == "multiply_16_bit_halves_by_byte" then
				-- The factor in both halves of each lane: words 0, 0, 2 and 2 of each half of the register.
				assembler.append_packed_instruction("movdqa", SCRATCH_REGISTER, second_operand_register)
				assembler.append_pshuflw(SCRATCH_REGISTER, SCRATCH_REGISTER, 0xA0)
				assembler.append_pshufhw(SCRATCH_REGISTER, SCRATCH_REGISTER, 0xA0)
				if result_register ~= first_operand_register then assembler.append_packed_instruction("movdqa", result_register, first_operand_register) end
				assembler.append_packed_instruction("pmullw", result_register, SCRATCH_REGISTER)
			elseif not pixel_expression_analysis.is_same_for_all_pixels(operation) then
				if result_register ~= first_operand_register then assembler.append_packed_instruction("movdqa", result_register, first_operand_register) end
				assembler.append_packed_instruction(PACKED_OPERATIONS[operation] or "por", result_register, second_operand_register)
			end
		end
		local result_memory_operand = create_memory_operand(destination_address, 0)
		local result_register = register_of(analyzed_expression.result_instruction_position)
		if is_single_pixel then assembler.append_movd_store(result_memory_operand, result_register) else assembler.append_movdqu_store(result_memory_operand, result_register) end
	end

	local function append_loop(loop_label, next_label, pixels_at_once)
		--: is(loop_label, String); is(next_label, String); is(pixels_at_once, Number)
		--: returns()
		assembler.define_label(loop_label)
		assembler.append_compare_int32_immediate(pixel_count, pixels_at_once)
		assembler.append_jump(next_label, "less")
		append_body(pixels_at_once == 1)
		assembler.append_add_pointer_immediate(destination_address, 4 * pixels_at_once)
		assembler.append_add_pointer_immediate(source_address, (source_kind == "mask_bytes" and 1 or 4) * pixels_at_once)
		assembler.append_subtract_int32_immediate(pixel_count, pixels_at_once)
		assembler.append_jump(loop_label)
	end
	append_loop("four_pixels", "one_pixel", 4)
	append_loop("one_pixel", "finish", 1)

	assembler.define_label("finish")
	if frame_byte_count > 0 then
		for index = 0, kept_register_count - 1 do assembler.append_packed_instruction("movdqa", FIRST_KEPT_REGISTER_ON_WINDOWS + index, create_memory_operand(RSP, 16 * index)) end
		assembler.append_add_pointer_immediate(RSP, frame_byte_count)
	end
	assembler.append_return()
	return assembler.resolve_jumps_and_get_machine_code()
end

return sse2_pixel_row_code
