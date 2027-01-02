-- Decodes and encodes the instructions of the virtual machine of GameMaker. There is no specification: this follows UndertaleModTool (UndertaleModLib/Models/UndertaleCode.cs).
--
-- An instruction is a 32-bit word with the operation in its highest byte, and sometimes an operand.
local game_maker_data = require("game_engine_files.game_maker_data")
local little_endian_numbers = require("game_engine_files.little_endian_numbers")

local M = {}

-- find_instruction_references(offset): The names of the variable and the function that the instruction at this offset uses, and their indices, from 1.
-- find_string_by_index(index): From 0.
--: OperationNumbering = { has_old_operation_numbers = Boolean }
--: InstructionsSource = { instruction_bytes = String, has_old_operation_numbers = Boolean, find_string_by_index = Function({ Number }, { Optional(String) }), find_instruction_references = Function({ Number }, { Optional(String), Optional(String), Optional(Number), Optional(Number) }) }
--: is_data_type(InstructionsSource)
--: extends(InstructionsSource, OperationNumbering)
-- find_index_of_string(text): From 0.
--: InstructionsToEncode = { encoded_instructions = List(game_maker_data.GameMakerInstruction), has_old_operation_numbers = Boolean, find_index_of_string = Function({ String }, { Number }) }
--: is_data_type(InstructionsToEncode)
--: extends(InstructionsToEncode, OperationNumbering)
-- A place where the instructions use a variable or function. Its operand is filled in by the writer of the data file. reference_owner_index: From 1.
--: InstructionReferenceSite = { referencing_instruction_offset = Number, is_function_reference = Boolean, reference_owner_index = Number }
--: is_data_type(InstructionReferenceSite)

-- The largest scripts of large games have about 100,000.
M.MAX_INSTRUCTIONS_PER_CODE_ENTRY = 2 ^ 19

--: InstructionOperandKind = OneOf("types", "jump", "pop", "push", "call", "extended")
--: InstructionOperation = { instruction_operation_name = String, operand_kind = InstructionOperandKind }
local OPERATIONS = {
	[0x07] = { instruction_operation_name = "conv", operand_kind = "types" }, [0x08] = { instruction_operation_name = "mul", operand_kind = "types" }, [0x09] = { instruction_operation_name = "div", operand_kind = "types" }, [0x0A] = { instruction_operation_name = "rem", operand_kind = "types" },
	[0x0B] = { instruction_operation_name = "mod", operand_kind = "types" }, [0x0C] = { instruction_operation_name = "add", operand_kind = "types" }, [0x0D] = { instruction_operation_name = "sub", operand_kind = "types" }, [0x0E] = { instruction_operation_name = "and", operand_kind = "types" },
	[0x0F] = { instruction_operation_name = "or", operand_kind = "types" }, [0x10] = { instruction_operation_name = "xor", operand_kind = "types" }, [0x11] = { instruction_operation_name = "neg", operand_kind = "types" }, [0x12] = { instruction_operation_name = "not", operand_kind = "types" },
	[0x13] = { instruction_operation_name = "shl", operand_kind = "types" }, [0x14] = { instruction_operation_name = "shr", operand_kind = "types" }, [0x15] = { instruction_operation_name = "cmp", operand_kind = "types" }, [0x45] = { instruction_operation_name = "pop", operand_kind = "pop" },
	[0x84] = { instruction_operation_name = "pushi", operand_kind = "push" }, [0x86] = { instruction_operation_name = "dup", operand_kind = "types" }, [0x99] = { instruction_operation_name = "callv", operand_kind = "types" }, [0x9C] = { instruction_operation_name = "ret", operand_kind = "types" },
	[0x9D] = { instruction_operation_name = "exit", operand_kind = "types" }, [0x9E] = { instruction_operation_name = "popz", operand_kind = "types" }, [0xB6] = { instruction_operation_name = "b", operand_kind = "jump" }, [0xB7] = { instruction_operation_name = "bt", operand_kind = "jump" },
	[0xB8] = { instruction_operation_name = "bf", operand_kind = "jump" }, [0xBA] = { instruction_operation_name = "pushenv", operand_kind = "jump" }, [0xBB] = { instruction_operation_name = "popenv", operand_kind = "jump" }, [0xC0] = { instruction_operation_name = "push", operand_kind = "push" },
	[0xC1] = { instruction_operation_name = "pushloc", operand_kind = "push" }, [0xC2] = { instruction_operation_name = "pushglb", operand_kind = "push" }, [0xC3] = { instruction_operation_name = "pushbltn", operand_kind = "push" }, [0xD9] = { instruction_operation_name = "call", operand_kind = "call" },
	[0xFF] = { instruction_operation_name = "break", operand_kind = "extended" },
} --: is(OPERATIONS, Map(Number, InstructionOperation))
-- Up to version 14 of the code format. The comparisons, 0x11 to 0x16, were separate operations.
local NEW_BY_OLD_NUMBER = {
	[0x03] = 0x07, [0x04] = 0x08, [0x05] = 0x09, [0x06] = 0x0A, [0x07] = 0x0B, [0x08] = 0x0C, [0x09] = 0x0D, [0x0A] = 0x0E, [0x0B] = 0x0F, [0x0C] = 0x10, [0x0D] = 0x11, [0x0E] = 0x12, [0x0F] = 0x13, [0x10] = 0x14,
	[0x11] = 0x15, [0x12] = 0x15, [0x13] = 0x15, [0x14] = 0x15, [0x15] = 0x15, [0x16] = 0x15, [0x41] = 0x45, [0x82] = 0x86, [0x9D] = 0x9C, [0x9E] = 0x9D, [0x9F] = 0x9E, [0xB7] = 0xB6, [0xB8] = 0xB7, [0xB9] = 0xB8, [0xBB] = 0xBA, [0xBC] = 0xBB, [0xC0] = 0xC0, [0xDA] = 0xD9, [0xFF] = 0xFF,
} --: is(NEW_BY_OLD_NUMBER, Map(Number, Number))
local VALUE_TYPES = { [0] = "double", [1] = "float", [2] = "int32", [3] = "int64", [4] = "boolean", [5] = "variable", [6] = "string", [7] = "instance", [8] = "delete", [9] = "undefined", [10] = "uint32", [15] = "int16" } --: is(VALUE_TYPES, Map(Number, String))
-- By the highest five bits of the operand.
local VARIABLE_REFERENCE_KINDS = { [0x00] = "array", [0x10] = "array for push", [0x80] = "stack top", [0x90] = "array for pop", [0xA0] = "normal", [0xE0] = "instance" } --: is(VARIABLE_REFERENCE_KINDS, Map(Number, String))
-- Without a target: it ends the loop of a "with" statement that is left early.
local POPENV_WITHOUT_TARGET = 0xF00000

-- The types whose constants push can have. A float or a boolean takes one word, as measured on runners (reincarnate, docs/gamemaker-runner-probes.md).
local PUSHED_VALUE_TYPES = { double = true, float = true, int32 = true, int64 = true, boolean = true, variable = true, string = true, int16 = true } --: is(PUSHED_VALUE_TYPES, Map(String, Boolean))

-- Returns nil and the reason if something isn't a known instruction.
function M.decode_instructions(source, pause)
	--: is(source, InstructionsSource); is(pause, Function({}, {}))
	--: returns(Optional(List(game_maker_data.GameMakerInstruction)), String)
	local instruction_bytes, offset = source.instruction_bytes, 0
	local instructions = {} --: is(instructions, List(game_maker_data.GameMakerInstruction))
	while offset < #instruction_bytes do
		if #instructions >= M.MAX_INSTRUCTIONS_PER_CODE_ENTRY then return nil, "the code has too many instructions" end
		if #instructions % 1024 == 1023 then pause() end
		local word = little_endian_numbers.decode_little_endian_uint32(instruction_bytes, offset + 1)
		local operation_byte, type_byte, low_half = math.floor(word / 2 ^ 24), math.floor(word / 65536) % 256, word % 65536
		local operation = OPERATIONS[source.has_old_operation_numbers and NEW_BY_OLD_NUMBER[operation_byte] or not source.has_old_operation_numbers and operation_byte or -1]
		if not operation then return nil, ("the code has an unknown instruction at byte %.0f"):format(offset) end
		local signed_low_half = low_half < 32768 and low_half or low_half - 65536
		local operand_kind = operation.operand_kind
		local first_type, second_type = VALUE_TYPES[type_byte % 16], VALUE_TYPES[math.floor(type_byte / 16)]
		local operand_bytes = 0
		if operand_kind == "call" then operand_bytes = 4
		elseif operand_kind == "pop" then operand_bytes = first_type == "int16" and 0 or 4
		elseif operand_kind == "push" then operand_bytes = (first_type == "double" or first_type == "int64") and 8 or first_type == "int16" and 0 or 4
		elseif operand_kind == "extended" then operand_bytes = first_type == "int32" and 4 or 0 end
		if operand_kind == "push" and not PUSHED_VALUE_TYPES[first_type or ""] then
			return nil, ("the code has an unknown instruction at byte %.0f"):format(offset)
		end
		if offset + 4 + operand_bytes > #instruction_bytes then return nil, "the code ends in an instruction" end
		local operand = operand_bytes > 0 and little_endian_numbers.decode_little_endian_uint32(instruction_bytes, offset + 5) or 0
		local signed_operand = operand < 2 ^ 31 and operand or operand - 2 ^ 32

		local pushed_value, variable_name, function_name, variable_scope, reference_kind, jump_target, operation_number, extended_operand = nil, nil, nil, nil, nil, nil, nil, nil
		local variable_index, function_index = nil, nil --: is(variable_index, Optional(Number)); is(function_index, Optional(Number))
		--: is(pushed_value, Optional(OneOf(String, Number))); is(variable_name, Optional(String)); is(function_name, Optional(String)); is(variable_scope, Optional(Number))
		--: is(reference_kind, Optional(String)); is(jump_target, Optional(Number)); is(operation_number, Optional(Number)); is(extended_operand, Optional(Number))
		if operand_bytes == 4 and first_type ~= "string" then variable_name, function_name, variable_index, function_index = source.find_instruction_references(offset) end
		if operand_kind == "jump" then
			local distance = word % 2 ^ 24
			if distance ~= POPENV_WITHOUT_TARGET or operation.instruction_operation_name ~= "popenv" then
				-- 23 bits with a sign, and 24 in the old format.
				if source.has_old_operation_numbers then distance = distance < 2 ^ 23 and distance or distance - 2 ^ 24
				else distance = (distance + 2 ^ 22) % 2 ^ 23 - 2 ^ 22 end
				jump_target = offset + distance * 4
			end
			first_type, second_type = nil, nil
		elseif operand_kind == "types" then
			if operation.instruction_operation_name == "cmp" then operation_number = source.has_old_operation_numbers and operation_byte - 0x10 or math.floor(low_half / 256)
			elseif operation.instruction_operation_name == "dup" or operation.instruction_operation_name == "callv" then operation_number = low_half end
		elseif operand_kind == "pop" then
			variable_scope = signed_low_half
			if operand_bytes > 0 then reference_kind = VARIABLE_REFERENCE_KINDS[math.floor(operand / 2 ^ 27) * 8] end
		elseif operand_kind == "call" then operation_number = low_half
		elseif operand_kind == "extended" then
			operation_number = signed_low_half
			if operand_bytes > 0 then extended_operand = signed_operand end
		elseif first_type == "double" then pushed_value = little_endian_numbers.decode_little_endian_float64(instruction_bytes, offset + 5)
		elseif first_type == "int64" then pushed_value = little_endian_numbers.decode_little_endian_int64_digits(instruction_bytes, offset + 5, true)
		elseif first_type == "int32" then
			if not variable_name and not function_name then pushed_value = signed_operand end
		elseif first_type == "int16" then pushed_value = signed_low_half
		elseif first_type == "float" then pushed_value = little_endian_numbers.decode_little_endian_float32(instruction_bytes, offset + 5)
		elseif first_type == "boolean" then pushed_value = operand
		elseif first_type == "string" then
			local text = source.find_string_by_index(operand)
			if not text then return nil, ("the code uses a text that the file doesn't have, at byte %.0f"):format(offset) end
			pushed_value = text
		else variable_scope, reference_kind = signed_low_half, VARIABLE_REFERENCE_KINDS[math.floor(operand / 2 ^ 27) * 8] end
		instructions[#instructions + 1] = {
			instruction_offset = offset, instruction_operation = operation.instruction_operation_name, first_value_type = first_type, second_value_type = operand_kind ~= "push" and operand_kind ~= "extended" and second_type or nil, pushed_value = pushed_value, referenced_variable_name = variable_name,
			referenced_function_name = function_name, referenced_variable_index = variable_index, referenced_function_index = function_index, variable_scope = variable_scope, variable_reference_kind = reference_kind, jump_target_offset = jump_target, operation_number = operation_number, extended_operand = extended_operand,
		}
		offset = offset + 4 + operand_bytes
	end
	return instructions, ""
end

local OPERATION_NUMBERS = {} --: is(OPERATION_NUMBERS, Map(String, Number))
for operation_byte, operation in pairs(OPERATIONS) do OPERATION_NUMBERS[operation.instruction_operation_name] = operation_byte end
local OLD_BY_NEW_NUMBER = {} --: is(OLD_BY_NEW_NUMBER, Map(Number, Number))
for old_number, new_number in pairs(NEW_BY_OLD_NUMBER) do OLD_BY_NEW_NUMBER[new_number] = old_number end
local VALUE_TYPE_NUMBERS = {} --: is(VALUE_TYPE_NUMBERS, Map(String, Number))
for type_number, type_name in pairs(VALUE_TYPES) do VALUE_TYPE_NUMBERS[type_name] = type_number end
local REFERENCE_KIND_BITS = {} --: is(REFERENCE_KIND_BITS, Map(String, Number))
for kind_byte, kind_name in pairs(VARIABLE_REFERENCE_KINDS) do REFERENCE_KIND_BITS[kind_name] = kind_byte * 2 ^ 24 end

-- The bytes of the instructions of one code entry. The offsets of the instructions follow from their order, so jump_target_offset has to be given in the new
-- bytes, and instruction_offset is ignored. Returns nil and the reason if an instruction can't be encoded.
function M.encode_instructions(source, pause)
	--: is(source, InstructionsToEncode); is(pause, Function({}, {}))
	--: returns(Optional(String), List(InstructionReferenceSite), String)
	local parts, sites, offset = {}, {}, 0 --: is(parts, List(String)); is(sites, List(InstructionReferenceSite))
	local encode_uint32 = little_endian_numbers.encode_little_endian_uint32
	for index, instruction in ipairs(source.encoded_instructions) do
		if index % 1024 == 0 then pause() end
		local name = instruction.instruction_operation
		local function refuse(reason)
			--: is(reason, String)
			--: returns(String)
			return ("instruction %d (%s) %s"):format(index, name, reason)
		end
		local operation_byte = OPERATION_NUMBERS[name]
		local operation = operation_byte and OPERATIONS[operation_byte]
		if not operation_byte or not operation then return nil, {}, refuse("is unknown") end
		local operand_kind, operation_number = operation.operand_kind, instruction.operation_number or 0
		local first_type = instruction.first_value_type
		local type_byte = (VALUE_TYPE_NUMBERS[first_type or "double"] or 0) + (VALUE_TYPE_NUMBERS[instruction.second_value_type or "double"] or 0) * 16
		local low_half, operand = 0, nil --: is(operand, Optional(String))
		local referenced_index = instruction.referenced_variable_index or instruction.referenced_function_index
		-- The writer fills in the rest of the operand of a reference.
		local reference_word = encode_uint32(REFERENCE_KIND_BITS[instruction.variable_reference_kind or ""] or 0)
		if operand_kind == "jump" then
			local distance = POPENV_WITHOUT_TARGET
			local target = instruction.jump_target_offset
			if target then
				local limit = source.has_old_operation_numbers and 2 ^ 23 or 2 ^ 22
				distance = (target - offset) / 4
				if distance % 1 ~= 0 or distance < -limit or distance >= limit then return nil, {}, refuse("can't jump there") end
				distance = distance % (limit * 2)
			elseif name ~= "popenv" then return nil, {}, refuse("needs a target") end
			type_byte, low_half = math.floor(distance / 65536), distance % 65536
		elseif operand_kind == "types" then
			if name == "cmp" then
				if not source.has_old_operation_numbers then low_half = operation_number * 256 end
			elseif name == "dup" or name == "callv" then low_half = operation_number end
		elseif operand_kind == "pop" then
			low_half = (instruction.variable_scope or 0) % 65536
			if first_type ~= "int16" then operand = reference_word end
		elseif operand_kind == "call" then
			low_half, operand = operation_number, reference_word
		elseif operand_kind == "extended" then
			low_half = operation_number % 65536
			local extended_operand = instruction.extended_operand
			if first_type == "int32" then operand = referenced_index and reference_word or encode_uint32(extended_operand or 0) end
		else
			local value = instruction.pushed_value
			if first_type == "variable" then
				low_half, operand = (instruction.variable_scope or 0) % 65536, reference_word
			elseif referenced_index and first_type == "int32" then operand = reference_word
			elseif first_type == "string" and type(value) == "string" then operand = encode_uint32(source.find_index_of_string(value))
			elseif first_type == "int64" and type(value) == "string" then operand = little_endian_numbers.encode_little_endian_int64_digits(value)
			elseif type(value) ~= "number" then return nil, {}, refuse("needs a constant of its type")
			elseif first_type == "double" then operand = little_endian_numbers.encode_little_endian_float64(value)
			elseif first_type == "float" then operand = little_endian_numbers.encode_little_endian_float32(value)
			elseif first_type == "int16" then low_half = value % 65536
			elseif first_type == "int32" or first_type == "boolean" then operand = encode_uint32(value) end
			if first_type ~= "int16" and not operand then return nil, {}, refuse("needs a constant of its type") end
		end
		if referenced_index then
			if not operand then return nil, {}, refuse("can't use a variable or function") end
			sites[#sites + 1] = { referencing_instruction_offset = offset, is_function_reference = instruction.referenced_function_index ~= nil, reference_owner_index = referenced_index }
		end
		local new_byte = source.has_old_operation_numbers and OLD_BY_NEW_NUMBER[operation_byte] or operation_byte
		if source.has_old_operation_numbers then
			if name == "cmp" then new_byte = 0x10 + operation_number end
			if not OLD_BY_NEW_NUMBER[operation_byte] then return nil, {}, refuse("doesn't exist in this version of the code format") end
		end
		parts[#parts + 1] = encode_uint32(new_byte * 2 ^ 24 + type_byte * 65536 + low_half % 65536)
		parts[#parts + 1] = operand
		offset = offset + 4 + (operand and #operand or 0)
	end
	return table.concat(parts), sites, ""
end

return M
