-- The interface of the data files of games made with GameMaker ("data.win", and "game.unx", "game.ios" and "game.droid" on other systems), which have everything of a
-- game except for some of its sounds and the files that it was given in addition. They can be read,
-- and written again with changes.
--
-- These files come from strangers. Reading one never runs code from it, and fails if it would take too much memory.
local files = require("files.file")
local json = require("web.json")
local results = require("results")

local M = {}

--: local Operation = results.Operation

-- data_chunk_name: Four characters, which say what is in it, such as "ROOM".
-- Byte offsets in a data file count from its start, which isn't that of the file if it is inside of a program.
--: GameMakerDataChunk = { data_chunk_name = String, data_chunk_start_byte = Number, data_chunk_byte_count = Number }

-- An instruction of the virtual machine of GameMaker, in the newest numbering, whichever version the data file has.
-- instruction_offset, jump_target_offset: In bytes, from the start of the instructions of the code entry. jump_target_offset is nil if the instruction doesn't jump.
-- instruction_operation: "push", "call" and so on, as in UndertaleModTool.
-- first_value_type, second_value_type: The types of the values that it works with, as far as it says.
-- pushed_value: The constant of a push instruction. 64-bit integers are texts with decimal digits, if first_value_type is "int64", and booleans are numbers.
-- referenced_variable_name, referenced_function_name: nil if it uses none, or if the data file doesn't say which.
-- referenced_variable_index, referenced_function_index: The same, as the index, from 1, in the list of variables of the chunk "VARI" or of functions of "FUNC".
-- variable_scope: Whose variable it is: negative numbers for "self" and so on, and otherwise an object or instance.
-- variable_reference_kind: How a variable is used, such as "array" or "normal".
-- operation_number: The comparison, the number of arguments of a call, or what an extended operation does, according to the operation.
-- extended_operand: Of an extended operation, such as which asset it pushes.
--: GameMakerInstruction = {
--:   instruction_offset = Number, instruction_operation = String, first_value_type = Optional(String), second_value_type = Optional(String), pushed_value = Optional(OneOf(String, Number)), referenced_variable_name = Optional(String),
--:   referenced_function_name = Optional(String), referenced_variable_index = Optional(Number), referenced_function_index = Optional(Number), variable_scope = Optional(Number), variable_reference_kind = Optional(String), jump_target_offset = Optional(Number), operation_number = Optional(Number), extended_operand = Optional(Number)
--: }
-- first_instruction_offset: Not 0 for a function that is a part of the instructions of another code entry, whose index is enclosing_code_entry_index.
--: GameMakerCodeEntry = { code_entry_name = String, code_start_byte = Number, code_byte_count = Number, first_instruction_offset = Number, enclosing_code_entry_index = Optional(Number) }
-- decode_code_instructions(code_entry_index, pause): All instructions of this entry, or nil and the reason. Calls pause() at least every few milliseconds, as in results.RunInSlices.
-- unread_code_losses: What is missing in the instructions, such as names.
--: GameMakerCode = { code_entries = List(GameMakerCodeEntry), decode_code_instructions = Function({ Number, Function({}, {}) }, { Optional(List(GameMakerInstruction)), String }), unread_code_losses = List(results.DataLoss) }
--: is_data_type(GameMakerCode)

-- What is different in a new data file. Everything else stays as it is. Without any changes, the new file has the bytes of the old one.
-- changed_data_chunk_values: By the name of the chunk, the whole chunk, as read_data_chunk returns it. A range of bytes in it, such as an image, can have a
-- text "replacement_bytes" instead. Counts of what is in a list or range follow from it. Addresses of texture page items are their indices, from 0, in "TPAG".
-- changed_data_strings: By index, from 1. Texts that the values use and that the file doesn't have yet are added.
-- changed_code_instructions: By the index of the code entry, from 1, all of its instructions. Their offsets follow from their order, so jump_target_offset
-- counts the new bytes, and instruction_offset is ignored.
--: GameMakerDataChanges = { changed_chunk_values = Map(String, json.Json), changed_data_strings = Map(Number, String), changed_code_instructions = Map(Number, List(GameMakerInstruction)) }
--: is_data_type(GameMakerDataChanges)

-- A snapshot of one file.
-- game_information: The names and versions, as the chunk "GEN8" has them.
-- unread_data_file_losses: Chunks that nobody knows how to read, and what else is missing in the data file as a whole.
-- get_data_string(index): The texts of the game and the names of everything in it, from 1 to data_string_count. They are usually UTF-8.
-- read_data_chunk(chunk_name, callback): The records in the chunk, whose fields are in game_engine_files.game_maker_data_layouts. Fails if the chunk has an unknown layout.
-- read_data_bytes(range, callback): Such as the instructions, images and sounds to which the records refer, and chunks that read_data_chunk can't read.
-- read_game_code(callback): Without code entries if the game was compiled to machine code, which is then in its program.
-- encode_changed_data_file(changes, callback): The bytes of the file with these changes. It takes memory for the whole file. Fails if the file has something
-- that can't be written again exactly, if a changed value doesn't fit the version of the file, if a chunk with an unknown layout would have to move, or if a
-- data file inside of a program would change its size.
local GameMakerDataFile = {} --: is_interface(GameMakerDataFile)
GameMakerDataFile.data_chunks = {} --: is_interface_field(GameMakerDataFile.data_chunks, List(GameMakerDataChunk))
GameMakerDataFile.game_information = {} --: is_interface_field(GameMakerDataFile.game_information, json.Json)
GameMakerDataFile.unread_data_file_losses = {} --: is_interface_field(GameMakerDataFile.unread_data_file_losses, List(results.DataLoss))
GameMakerDataFile.data_string_count = {} --: is_interface_field(GameMakerDataFile.data_string_count, Number)
function GameMakerDataFile.get_data_string(data_string_index)
	--: is(data_string_index, Number)
	--: returns(Optional(String))
end
function GameMakerDataFile.read_data_chunk(read_data_chunk_name, on_data_chunk_result)
	--: is(read_data_chunk_name, String); is(on_data_chunk_result, results.ResultCallback(results.WithDataLosses(json.Json)))
	--: returns(Operation)
end
function GameMakerDataFile.read_data_bytes(read_data_range, on_data_bytes_result)
	--: is(read_data_range, files.Range); is(on_data_bytes_result, results.ResultCallback(results.Content(String)))
	--: returns(Operation)
end
function GameMakerDataFile.read_game_code(on_game_code_result)
	--: is(on_game_code_result, results.ResultCallback(GameMakerCode))
	--: returns(Operation)
end
function GameMakerDataFile.encode_changed_data_file(data_file_changes, on_encoded_data_file_result)
	--: is(data_file_changes, GameMakerDataChanges); is(on_encoded_data_file_result, results.ResultCallback(results.Content(String)))
	--: returns(Operation)
end

-- is_data_file_recognized(file, callback): Whether the file looks like a data file. It can still be damaged. Only reads a little, so it doesn't recognize a data file inside of a program.
-- read_data_file(file, callback): Also finds the data file inside of a program for Windows, where some games have it.
local GameMakerDataFormat = {} --: is_interface(GameMakerDataFormat)
function GameMakerDataFormat.is_data_file_recognized(recognized_data_file, on_data_file_recognized_result)
	--: is(recognized_data_file, files.File); is(on_data_file_recognized_result, results.ResultCallback(Boolean))
	--: returns(Operation)
end
function GameMakerDataFormat.read_data_file(read_data_file, on_data_file_read_result)
	--: is(read_data_file, files.File); is(on_data_file_read_result, results.ResultCallback(GameMakerDataFile))
	--: returns(Operation)
end

M.GameMakerDataFile, M.GameMakerDataFormat = GameMakerDataFile, GameMakerDataFormat
M.game_maker_data_interface_function_effects = {
	[GameMakerDataFile.get_data_string] = { changes_nothing_observable = true },
	[GameMakerDataFile.read_data_chunk] = { changes_nothing_observable = true },
	[GameMakerDataFile.read_data_bytes] = { changes_nothing_observable = true },
	[GameMakerDataFile.read_game_code] = { changes_nothing_observable = true },
	[GameMakerDataFile.encode_changed_data_file] = { changes_nothing_observable = true },
	[GameMakerDataFormat.is_data_file_recognized] = { changes_nothing_observable = true },
	[GameMakerDataFormat.read_data_file] = { changes_nothing_observable = true },
}
--: is(M.game_maker_data_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
