-- Encodes the x86-64 instructions that sse2_pixel_row_code.lua uses (Intel 64 and IA-32 Architectures Software Developer's Manual,
-- volume 2). Registers are their numbers, 0 to 15, both general purpose and XMM. Destinations come first, as in Intel's
-- notation.
--
--   assembler.instruction(...) appends one. assembler.finish() -> the machine code, with all jumps resolved.
--
-- Memory operands always have a 32-bit displacement, so that there is one way to encode them.

local bit = require("bit")
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift

--: MemoryOperand = { base_register = Number, displacement = Number }
--: RegisterOrMemory = OneOf(Number, MemoryOperand)
-- The condition codes of Jcc.
--: JumpCondition = OneOf("less")

local CONDITION_OPCODES = { less = 0x8C }

-- 66 0F xx: operations on two XMM operands.
local PACKED_OPCODES = { paddd = 0xFE, pand = 0xDB, por = 0xEB, pxor = 0xEF, pmullw = 0xD5, movdqa = 0x6F, punpcklbw = 0x60, punpcklwd = 0x61 }
--: PackedOperation = OneOf("paddd", "pand", "por", "pxor", "pmullw", "movdqa", "punpcklbw", "punpcklwd")

--: X86_64Assembler = {
--:     append_packed_instruction = Function({ PackedOperation, Number, RegisterOrMemory }, {}),
--:     append_shift_right_instruction = Function({ Number, Number }, {}),
--:     append_pshufd = Function({ Number, RegisterOrMemory, Number }, {}),
--:     append_pshuflw = Function({ Number, RegisterOrMemory, Number }, {}),
--:     append_pshufhw = Function({ Number, RegisterOrMemory, Number }, {}),
--:     append_movdqa_store = Function({ MemoryOperand, Number }, {}),
--:     append_movdqu_load = Function({ Number, MemoryOperand }, {}),
--:     append_movdqu_store = Function({ MemoryOperand, Number }, {}),
--:     append_movd_load = Function({ Number, RegisterOrMemory }, {}),
--:     append_movd_store = Function({ MemoryOperand, Number }, {}),
--:     append_move_immediate = Function({ RegisterOrMemory, Number }, {}),
--:     append_movzx_byte_load = Function({ Number, MemoryOperand }, {}),
--:     append_compare_int32_immediate = Function({ Number, Number }, {}),
--:     append_add_pointer_immediate = Function({ Number, Number }, {}),
--:     append_subtract_pointer_immediate = Function({ Number, Number }, {}),
--:     append_subtract_int32_immediate = Function({ Number, Number }, {}),
--:     define_label = Function({ String }, {}),
--:     append_jump = Function({ String, Optional(JumpCondition) }, {}),
--:     append_return = Function({}, {}),
--:     resolve_jumps_and_get_machine_code = Function({}, { String }),
--: }

local x86_64_assemblers = {}

function x86_64_assemblers.create_x86_64_assembler()
	--: returns(X86_64Assembler)
	local bytes = {} --: is(bytes, List(String))
	local byte_count = 0
	local label_positions = {} --: is(label_positions, Map(String, Number))
	--: JumpToResolve = { byte_position = Number, label_name = String }
	local jumps = {} --: is(jumps, List(JumpToResolve))

	local function append_byte(value)
		--: is(value, Number)
		--: returns()
		byte_count = byte_count + 1
		bytes[byte_count] = string.char(band(value, 0xFF))
	end
	-- Little-endian, and two's complement for negative values.
	local function append_int32(value)
		--: is(value, Number)
		--: returns()
		for shift = 0, 24, 8 do append_byte(rshift(bit.tobit(value), shift)) end
	end

	-- prefix, REX, opcode bytes, ModRM, SIB and displacement. register_field: a register or an opcode digit. wide: REX.W.
	local function append_encoded_instruction(prefix, escape, opcode, register_field, register_or_slot_of_value, wide)
		--: is(prefix, Optional(Number)); is(escape, Boolean); is(opcode, Number); is(register_field, Number); is(register_or_slot_of_value, RegisterOrMemory); is(wide, Boolean)
		--: returns()
		if prefix then append_byte(prefix) end
		local base
		if type(register_or_slot_of_value) == "number" then base = register_or_slot_of_value
		else base = register_or_slot_of_value.base_register end
		local rex = bor(wide and 8 or 0, register_field >= 8 and 4 or 0, base >= 8 and 1 or 0)
		if rex ~= 0 then append_byte(0x40 + rex) end
		if escape then append_byte(0x0F) end
		append_byte(opcode)
		local register_bits = lshift(band(register_field, 7), 3)
		if type(register_or_slot_of_value) == "number" then
			append_byte(bor(0xC0, register_bits, band(register_or_slot_of_value, 7)))
		else
			-- rm = 100 means that a SIB byte follows, which rsp and r12 as a base need.
			append_byte(bor(0x80, register_bits, band(base, 7)))
			if band(base, 7) == 4 then append_byte(0x24) end
			append_int32(register_or_slot_of_value.displacement)
		end
	end

	local function append_packed_instruction(operation, destination, source)
		--: is(operation, PackedOperation); is(destination, Number); is(source, RegisterOrMemory)
		--: returns()
		append_encoded_instruction(0x66, true, PACKED_OPCODES[operation] or 0, destination, source, false)
	end
	local function append_shift_right_instruction(register, bit_count)
		--: is(register, Number); is(bit_count, Number)
		--: returns()
		-- psrld: 66 0F 72 /2 ib.
		append_encoded_instruction(0x66, true, 0x72, 2, register, false)
		append_byte(bit_count)
	end
	local function append_pshufd(destination, source, lane_order)
		--: is(destination, Number); is(source, RegisterOrMemory); is(lane_order, Number)
		--: returns()
		append_encoded_instruction(0x66, true, 0x70, destination, source, false)
		append_byte(lane_order)
	end
	-- Reorders the four 16-bit words of the low or of the high half.
	local function append_pshuflw(destination, source, word_order)
		--: is(destination, Number); is(source, RegisterOrMemory); is(word_order, Number)
		--: returns()
		append_encoded_instruction(0xF2, true, 0x70, destination, source, false)
		append_byte(word_order)
	end
	local function append_pshufhw(destination, source, word_order)
		--: is(destination, Number); is(source, RegisterOrMemory); is(word_order, Number)
		--: returns()
		append_encoded_instruction(0xF3, true, 0x70, destination, source, false)
		append_byte(word_order)
	end
	local function append_movdqa_store(destination, source_register)
		--: is(destination, MemoryOperand); is(source_register, Number)
		--: returns()
		append_encoded_instruction(0x66, true, 0x7F, source_register, destination, false)
	end
	-- movdqu moves 16 bytes and movd 4, neither needs alignment. A movd load makes the rest of the register 0.
	local function append_movdqu_load(destination, source)
		--: is(destination, Number); is(source, MemoryOperand)
		--: returns()
		append_encoded_instruction(0xF3, true, 0x6F, destination, source, false)
	end
	local function append_movdqu_store(destination, source_register)
		--: is(destination, MemoryOperand); is(source_register, Number)
		--: returns()
		append_encoded_instruction(0xF3, true, 0x7F, source_register, destination, false)
	end
	local function append_movd_load(destination, source)
		--: is(destination, Number); is(source, RegisterOrMemory)
		--: returns()
		append_encoded_instruction(0x66, true, 0x6E, destination, source, false)
	end
	local function append_movd_store(destination, source_register)
		--: is(destination, MemoryOperand); is(source_register, Number)
		--: returns()
		append_encoded_instruction(0x66, true, 0x7E, source_register, destination, false)
	end
	local function append_move_immediate(destination, value)
		--: is(destination, RegisterOrMemory); is(value, Number)
		--: returns()
		append_encoded_instruction(nil, false, 0xC7, 0, destination, false)
		append_int32(value)
	end
	-- Moves one byte and makes the rest of the register 0.
	local function append_movzx_byte_load(destination, source)
		--: is(destination, Number); is(source, MemoryOperand)
		--: returns()
		append_encoded_instruction(nil, true, 0xB6, destination, source, false)
	end
	local function append_compare_int32_immediate(register, value)
		--: is(register, Number); is(value, Number)
		--: returns()
		append_encoded_instruction(nil, false, 0x81, 7, register, false)
		append_int32(value)
	end
	local function append_add_pointer_immediate(register, value)
		--: is(register, Number); is(value, Number)
		--: returns()
		append_encoded_instruction(nil, false, 0x81, 0, register, true)
		append_int32(value)
	end
	local function append_subtract_pointer_immediate(register, value)
		--: is(register, Number); is(value, Number)
		--: returns()
		append_encoded_instruction(nil, false, 0x81, 5, register, true)
		append_int32(value)
	end
	local function append_subtract_int32_immediate(register, value)
		--: is(register, Number); is(value, Number)
		--: returns()
		append_encoded_instruction(nil, false, 0x81, 5, register, false)
		append_int32(value)
	end
	local function define_label(label_name)
		--: is(label_name, String)
		--: returns()
		label_positions[label_name] = byte_count
	end
	-- Without a condition, jumps always.
	local function append_jump(label_name, condition)
		--: is(label_name, String); is(condition, Optional(JumpCondition))
		--: returns()
		if condition then
			append_byte(0x0F)
			append_byte(CONDITION_OPCODES[condition] or 0)
		else
			append_byte(0xE9)
		end
		jumps[#jumps + 1] = { byte_position = byte_count, label_name = label_name }
		append_int32(0)
	end
	local function append_return()
		--: returns()
		append_byte(0xC3)
	end

	local function resolve_jumps_and_get_machine_code()
		--: returns(String)
		for _, jump in ipairs(jumps) do
			local target = assert(label_positions[jump.label_name], "a jump to a label that isn't defined")
			-- Relative to the end of the jump instruction.
			local distance = bit.tobit(target - (jump.byte_position + 4))
			for i = 0, 3 do bytes[jump.byte_position + 1 + i] = string.char(band(rshift(distance, 8 * i), 0xFF)) end
		end
		return table.concat(bytes)
	end

	local assembler = {
		append_packed_instruction = append_packed_instruction,
		append_shift_right_instruction = append_shift_right_instruction,
		append_pshufd = append_pshufd,
		append_pshuflw = append_pshuflw,
		append_pshufhw = append_pshufhw,
		append_movdqa_store = append_movdqa_store,
		append_movdqu_load = append_movdqu_load,
		append_movdqu_store = append_movdqu_store,
		append_movd_load = append_movd_load,
		append_movd_store = append_movd_store,
		append_move_immediate = append_move_immediate,
		append_movzx_byte_load = append_movzx_byte_load,
		append_compare_int32_immediate = append_compare_int32_immediate,
		append_add_pointer_immediate = append_add_pointer_immediate,
		append_subtract_pointer_immediate = append_subtract_pointer_immediate,
		append_subtract_int32_immediate = append_subtract_int32_immediate,
		define_label = define_label,
		append_jump = append_jump,
		append_return = append_return,
		resolve_jumps_and_get_machine_code = resolve_jumps_and_get_machine_code,
	} --: is(assembler, X86_64Assembler)
	return assembler
end

return x86_64_assemblers
