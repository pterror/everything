-- Reads the data files of games made with GameMaker (game_engine_files.game_maker_data).
--
-- The file is a list of chunks inside of one that is named "FORM". Each has a name of four characters and its size. All addresses count from the start of "FORM".
local files = require("files.file")
local game_maker_data = require("game_engine_files.game_maker_data")
local game_maker_instructions = require("game_engine_files.game_maker_instructions")
local game_save = require("game_engine_files.game_save")
local json = require("web.json")
local layouts = require("game_engine_files.game_maker_data_layouts")
local little_endian_numbers = require("game_engine_files.little_endian_numbers")
local memories = require("bind.memory")
local results = require("results")

--: local Operation = results.Operation

--: GameMakerDataFormatDependencies = { game_file_event_loop = results.EventLoop, run_computation_in_slices = results.RunInSlices, data_file_memory = memories.Memory, read_data_chunk_with_layout = layouts.ReadDataChunkWithLayout, encode_data_file_from_original = layouts.EncodeChangedDataFile }
--: is_data_type(GameMakerDataFormatDependencies)
--: extends(GameMakerDataFormatDependencies, game_save.GameFileFormatDependencies)

-- data_string_addresses: Of their first characters. data_string_index_by_address: Of the same.
--: GameMakerStrings = { strings_chunk_bytes = String, strings_chunk_start_byte = Number, data_string_addresses = List(Number), data_string_index_by_address = Map(Number, Number) }
--: DataFileVersion = { data_code_format_version = Number, data_engine_build_number = Number, minimum_data_version_number = Number, is_long_term_support_possible = Boolean }

local decode_uint32 = little_endian_numbers.decode_little_endian_uint32

local CHUNK_HEADER_BYTES = 8
local PROGRAM_SEARCH_BLOCK_BYTES = 2 ^ 23
-- There are about 35.
local MAX_DATA_CHUNKS = 256
-- Large games have a few hundred thousand.
local MAX_DATA_STRINGS = 2 ^ 22
-- The tables of these chunks are at their beginning, and the rest is the contents of files, which can be larger than what fits into memory.
local IS_CHUNK_WITH_FILES = { TXTR = true, AUDO = true } --: is(IS_CHUNK_WITH_FILES, Map(String, Boolean))
local MAX_TABLE_BYTES_BEFORE_FILES = 2 ^ 22
local FIRST_DATA_CHUNK_NAME = "GEN8"
-- The largest data files of games have some hundred megabytes. Writing takes a few times the size in memory.
local MAX_WRITTEN_FILE_BYTES = 2 ^ 30
-- The first version that has each of these chunks, as the version in the file is often "2.0.0.0".
local MINIMUM_VERSION_BY_CHUNK_NAME = {
	TGIN = layouts.create_version_number(2, 2, 1), SEQN = layouts.create_version_number(2, 3), FEDS = layouts.create_version_number(2, 3, 6), FEAT = layouts.create_version_number(2022, 8), PSEM = layouts.create_version_number(2023, 2), UILR = layouts.create_version_number(2024, 13),
} --: is(MINIMUM_VERSION_BY_CHUNK_NAME, Map(String, Number))

local function data_loss(lost_item_description, reason)
	--: is(lost_item_description, String); is(reason, String)
	--: returns(results.DataLoss)
	return { recognized_cause = nil, lost_item_description = lost_item_description, identifying_content = nil, reason = reason, changes_missing_since_unix_seconds = nil }
end

local function is_data_file_start(header)
	--: is(header, String)
	--: returns(Boolean)
	return header:sub(1, 4) == "FORM" and header:sub(9, 12) == FIRST_DATA_CHUNK_NAME
end

-- Returns exactly this part of the file, or fails.
local function read_exact_part(file, from_byte, byte_count, callback)
	--: is(file, files.File); is(from_byte, Number); is(byte_count, Number); is(callback, results.ResultCallback(results.Content(String)))
	--: returns(Operation)
	return file.read_part({ from_byte = from_byte, byte_count = byte_count }, function(result)
		if result.discriminator == "done" and #result.value < byte_count then return callback(results.failed("the file is incomplete")) end
		callback(result)
	end)
end

-- Returns the offset of the data file inside of a program.
local function find_data_file_in_program(file, operation_sequence, callback)
	--: is(file, files.File); is(operation_sequence, results.OperationSequence); is(callback, results.ResultCallback(Number))
	--: returns()
	local function search_block(from_byte)
		--: is(from_byte, Number)
		--: returns()
		operation_sequence.set_current_operation(file.read_part({ from_byte = from_byte, byte_count = PROGRAM_SEARCH_BLOCK_BYTES }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			local block = result.value
			local position = block:find("FORM", 1, true)
			while position do
				if is_data_file_start(block:sub(position, position + 11)) then return callback(results.success(from_byte + position - 1)) end
				position = block:find("FORM", position + 1, true)
			end
			if #block < PROGRAM_SEARCH_BLOCK_BYTES then return callback(results.failed("the program doesn't contain a data file of GameMaker")) end
			-- The blocks overlap, as the start can be on a boundary.
			search_block(from_byte + PROGRAM_SEARCH_BLOCK_BYTES - 12)
		end))
	end
	search_block(0)
end

-- nil and the reason if the chunk is damaged.
local function parse_data_strings(strings_chunk_bytes, strings_chunk_start_byte, pause)
	--: is(strings_chunk_bytes, String); is(strings_chunk_start_byte, Number); is(pause, Function({}, {}))
	--: returns(Optional(GameMakerStrings), String)
	local count = decode_uint32(strings_chunk_bytes, 1)
	if count > MAX_DATA_STRINGS then return nil, "the data file has too many texts" end
	if 4 + count * 4 > #strings_chunk_bytes then return nil, "the data file is damaged: its list of texts is incomplete" end
	local addresses, index_by_address = {}, {} --: is(addresses, List(Number)); is(index_by_address, Map(Number, Number))
	for index = 1, count do
		if index % 4096 == 0 then pause() end
		local offset = decode_uint32(strings_chunk_bytes, index * 4 + 1) - strings_chunk_start_byte
		local byte_count = offset >= 0 and decode_uint32(strings_chunk_bytes, offset + 1) or 0
		if offset < 0 or offset + 4 + byte_count + 1 > #strings_chunk_bytes or strings_chunk_bytes:byte(offset + 4 + byte_count + 1) ~= 0 then return nil, ("the data file is damaged: text %d isn't where the list of texts says"):format(index) end
		local address = strings_chunk_start_byte + offset + 4
		addresses[index] = address
		if not index_by_address[address] then index_by_address[address] = index end
	end
	return { strings_chunk_bytes = strings_chunk_bytes, strings_chunk_start_byte = strings_chunk_start_byte, data_string_addresses = addresses, data_string_index_by_address = index_by_address }, ""
end
local function get_string_at(strings, address)
	--: is(strings, GameMakerStrings); is(address, Number)
	--: returns(String)
	local offset = address - strings.strings_chunk_start_byte
	return strings.strings_chunk_bytes:sub(offset + 1, offset + decode_uint32(strings.strings_chunk_bytes, offset - 3))
end

local function list_objects(value)
	--: is(value, Optional(json.Json))
	--: returns(List(Map(String, json.Json)))
	local objects = {} --: is(objects, List(Map(String, json.Json)))
	if type(value) ~= "table" or value.discriminator ~= "list" then return objects end
	for _, item in ipairs(value.items) do objects[#objects + 1] = type(item) == "table" and item.discriminator == "object" and item.fields or {} end
	return objects
end
local function get_object_field(value, field_name)
	--: is(value, Optional(json.Json)); is(field_name, String)
	--: returns(Optional(json.Json))
	if type(value) == "table" and value.discriminator == "object" then return value.fields[field_name] end
	return nil
end
local function number_or_zero(value)
	--: is(value, Optional(json.Json))
	--: returns(Number)
	return type(value) == "number" and value or 0
end
local function text_or_empty(value)
	--: is(value, Optional(json.Json))
	--: returns(String)
	return type(value) == "string" and value or ""
end

return function(dependencies)
	--: is(dependencies, GameMakerDataFormatDependencies)
	--: returns(game_maker_data.GameMakerDataFormat)
	local event_loop = dependencies.game_file_event_loop

	-- The sounds are in a list of addresses, and each has its size in front of it.
	local function read_sounds(read_data_part, chunk, callback)
		--: is(read_data_part, Function({ Number, Number, results.ResultCallback(results.Content(String)) }, { Operation })); is(chunk, game_maker_data.GameMakerDataChunk); is(callback, results.ResultCallback(results.WithDataLosses(json.Json)))
		--: returns(Operation)
		local operation_sequence = results.create_operation_sequence()
		local chunk_start, chunk_end = chunk.data_chunk_start_byte, chunk.data_chunk_start_byte + chunk.data_chunk_byte_count
		operation_sequence.set_current_operation(read_data_part(chunk_start, MAX_TABLE_BYTES_BEFORE_FILES, function(table_result)
			if table_result.discriminator ~= "done" then return callback(table_result) end
			local sound_table, sounds, position = table_result.value, {}, 0 --: is(sounds, List(json.Json))
			local count = decode_uint32(sound_table, 1)
			if 4 + count * 4 > #sound_table then return callback(results.failed("the data file is damaged, or it has too many sounds")) end
			position = chunk_start + 4 + count * 4
			local function read_sound(index)
				--: is(index, Number)
				--: returns()
				if index > count then
					local sound_list = { discriminator = "list", items = sounds } --: is(sound_list, json.Json)
					return callback(results.success_with_data_losses(sound_list, {}))
				end
				local address = decode_uint32(sound_table, index * 4 + 1)
				if address == 0 then
					sounds[index] = { discriminator = "null" }
					return read_sound(index + 1)
				end
				if address < position or address + 4 > chunk_end then return callback(results.failed("the chunk “AUDO” has an unknown layout")) end
				operation_sequence.set_current_operation(read_data_part(address, 4, function(size_result)
					if size_result.discriminator ~= "done" then return callback(size_result) end
					local byte_count = decode_uint32(size_result.value, 1)
					position = address + 4 + byte_count
					if position > chunk_end then return callback(results.failed("the data file is damaged: a sound is incomplete")) end
					sounds[index] = { discriminator = "object", fields = { audio_byte_count = byte_count, audio = { discriminator = "object", fields = { range_start_byte = address + 4, range_byte_count = byte_count } } } }
					read_sound(index + 1)
				end))
			end
			read_sound(1)
		end))
		return operation_sequence.operation
	end

	-- Every variable and function has the address of the first instruction that uses it. The operand of each of these has the distance to the next one.
	-- Returns the index of the variable, or the negative index of the function, by a quarter of the offset in the chunk "CODE".
	local function index_references(code_chunk_bytes, code_chunk_start_byte, variables, functions, function_operand_offset, pause)
		--: is(code_chunk_bytes, String); is(code_chunk_start_byte, Number); is(variables, List(Map(String, json.Json))); is(functions, List(Map(String, json.Json))); is(function_operand_offset, Number); is(pause, Function({}, {}))
		--: returns(memories.Int32s, Number)
		local reference_by_word = dependencies.data_file_memory.Int32s(math.floor(#code_chunk_bytes / 4) + 1)
		reference_by_word:fill(0, reference_by_word:size(), 0)
		local damaged_name_count, step_count = 0, 0
		local function follow_references(referenced_items, sign, operand_offset)
			--: is(referenced_items, List(Map(String, json.Json))); is(sign, Number); is(operand_offset, Number)
			--: returns()
			for index, item in ipairs(referenced_items) do
				local offset = number_or_zero(item.first_occurrence_address) - operand_offset - code_chunk_start_byte
				for _ = 1, number_or_zero(item.occurrence_count) do
					-- Each instruction uses one of them, so this also ends the loop in a damaged file.
					if offset < 0 or offset % 4 ~= 0 or offset + 8 > #code_chunk_bytes or reference_by_word:get(offset / 4) ~= 0 then
						damaged_name_count = damaged_name_count + 1
						break
					end
					reference_by_word:set(offset / 4, sign * index)
					offset = offset + decode_uint32(code_chunk_bytes, offset + 5) % 2 ^ 27
					step_count = step_count + 1
					if step_count % 4096 == 0 then pause() end
				end
				if index % 4096 == 0 then pause() end
			end
		end
		follow_references(variables, 1, 0)
		follow_references(functions, -1, function_operand_offset)
		return reference_by_word, damaged_name_count
	end

	-- The chunk "GEN8". nil and the reason if it can't be read.
	local function parse_game_information(information_bytes, information_chunk, strings, pause)
		--: is(information_bytes, String); is(information_chunk, game_maker_data.GameMakerDataChunk); is(strings, GameMakerStrings); is(pause, Function({}, {}))
		--: returns(Optional(layouts.ReadDataChunk), String)
		local engine_build_number = decode_uint32(information_bytes, 57)
		local read_information, reason = dependencies.read_data_chunk_with_layout({
			loaded_chunk_bytes = information_bytes, first_chunk_byte_offset = information_chunk.data_chunk_start_byte, full_chunk_byte_count = information_chunk.data_chunk_byte_count, find_string_at_address = function(address)
				return strings.data_string_index_by_address[address] and get_string_at(strings, address) or nil
			end, find_texture_item_index = function() return nil end, source_code_format_version = information_bytes:byte(2) or 0, source_engine_build_number = engine_build_number,
			minimum_version_number = layouts.create_version_number(decode_uint32(information_bytes, 45), decode_uint32(information_bytes, 49), decode_uint32(information_bytes, 53), engine_build_number), can_be_long_term_support = false,
		}, { chunk_root_layout = layouts.game_information_layout, layout_version_candidates = {} }, pause)
		if not read_information then return nil, "the game information in the data file can't be read: " .. reason end
		return read_information, ""
	end

	-- chunks: Without "FORM". form_start: The offset of "FORM" in the file.
	local function create_data_file(file, form_start, chunks, data_file_losses, strings, version, game_information, texture_item_index_by_address)
		--: is(texture_item_index_by_address, Map(Number, Number))
		--: is(file, files.File); is(form_start, Number); is(chunks, List(game_maker_data.GameMakerDataChunk)); is(data_file_losses, List(results.DataLoss)); is(strings, GameMakerStrings); is(version, DataFileVersion); is(game_information, json.Json)
		--: returns(game_maker_data.GameMakerDataFile)
		local function read_data_part(from_byte, byte_count, callback)
			--: is(from_byte, Number); is(byte_count, Number); is(callback, results.ResultCallback(results.Content(String)))
			--: returns(Operation)
			return file.read_part({ from_byte = form_start + from_byte, byte_count = byte_count }, callback)
		end
		local function find_chunk(chunk_name)
			--: is(chunk_name, String)
			--: returns(Optional(game_maker_data.GameMakerDataChunk))
			for _, chunk in ipairs(chunks) do
				if chunk.data_chunk_name == chunk_name then return chunk end
			end
			return nil
		end
		-- An absent chunk is empty.
		local function read_chunk_bytes(chunk_name, max_byte_count, callback)
			--: is(chunk_name, String); is(max_byte_count, Number); is(callback, results.ResultCallback(results.Content(String)))
			--: returns(Operation)
			local chunk = find_chunk(chunk_name)
			if not chunk then return results.deliver_later(event_loop, callback, results.success("")) end
			local size_error = files.find_size_error(math.min(chunk.data_chunk_byte_count, max_byte_count))
			if size_error then return results.deliver_later(event_loop, callback, results.failed(("the chunk “%s” can't be read: %s"):format(chunk_name, size_error))) end
			return read_exact_part(file, form_start + chunk.data_chunk_start_byte, math.min(chunk.data_chunk_byte_count, max_byte_count), callback)
		end
		-- nil and the reason if it can't be read.
		local function parse_chunk(chunk_name, chunk_bytes, pause)
			--: is(chunk_name, String); is(chunk_bytes, String); is(pause, Function({}, {}))
			--: returns(Optional(layouts.ReadDataChunk), String)
			local chunk, chunk_layout = find_chunk(chunk_name), layouts.layout_by_chunk_name[chunk_name]
			if not chunk or not chunk_layout then return { chunk_value = { discriminator = "null" }, chunk_data_losses = {}, read_layout_version_number = version.minimum_data_version_number, is_read_as_long_term_support = false }, "" end
			local read_chunk, reason = dependencies.read_data_chunk_with_layout({
				loaded_chunk_bytes = chunk_bytes, first_chunk_byte_offset = chunk.data_chunk_start_byte, full_chunk_byte_count = chunk.data_chunk_byte_count, find_string_at_address = function(address)
					return strings.data_string_index_by_address[address] and get_string_at(strings, address) or nil
				end, find_texture_item_index = function(address) return texture_item_index_by_address[address] end, source_code_format_version = version.data_code_format_version, source_engine_build_number = version.data_engine_build_number, minimum_version_number = version.minimum_data_version_number, can_be_long_term_support = version.is_long_term_support_possible,
			}, chunk_layout, pause)
			if not read_chunk then return nil, ("the chunk “%s” can't be read: %s"):format(chunk_name, reason) end
			return read_chunk, ""
		end
		local function get_data_string(index)
			--: is(index, Number)
			--: returns(Optional(String))
			local address = strings.data_string_addresses[index]
			return address and get_string_at(strings, address) or nil
		end

		local function get_code_chunk_start_byte()
			--: returns(Number)
			local code_chunk = find_chunk("CODE")
			return code_chunk and code_chunk.data_chunk_start_byte or 0
		end
		local function is_function_address_of_operand()
			--: returns(Boolean)
			return version.minimum_data_version_number >= layouts.create_version_number(2, 3)
		end

		-- whole_file: All of it, and not only the data file inside of it. nil and the reason if it can't be written.
		local function encode_data_file(whole_file, changes, pause)
			--: is(whole_file, String); is(changes, game_maker_data.GameMakerDataChanges); is(pause, Function({}, {}))
			--: returns(Optional(String), String)
			local form_byte_count = 8 + decode_uint32(whole_file, form_start + 5)
			local data_bytes = whole_file:sub(form_start + 1, form_start + form_byte_count)
			local function get_chunk_bytes(chunk_name)
				--: is(chunk_name, String)
				--: returns(String)
				local chunk = find_chunk(chunk_name)
				return chunk and data_bytes:sub(chunk.data_chunk_start_byte + 1, chunk.data_chunk_start_byte + chunk.data_chunk_byte_count) or ""
			end
			local data_strings = {} --: is(data_strings, List(String))
			for index = 1, #strings.data_string_addresses do data_strings[index] = get_data_string(index) or "" end
			local read_chunks_by_name = {} --: is(read_chunks_by_name, Map(String, layouts.ReadDataChunk))
			local function read_original_chunk(chunk_name)
				--: is(chunk_name, String)
				--: returns(Optional(layouts.ReadDataChunk), Optional(String))
				local known = read_chunks_by_name[chunk_name]
				if known then return known end
				local read_chunk, read_failure_reason = nil, nil --: is(read_chunk, Optional(layouts.ReadDataChunk)); is(read_failure_reason, Optional(String))
				if chunk_name == "GEN8" then
					local information_chunk = find_chunk(chunk_name)
					if information_chunk then read_chunk, read_failure_reason = parse_game_information(get_chunk_bytes(chunk_name), information_chunk, strings, pause) end
				elseif layouts.layout_by_chunk_name[chunk_name] and find_chunk(chunk_name) then
					read_chunk, read_failure_reason = parse_chunk(chunk_name, get_chunk_bytes(chunk_name), pause)
				end
				if not read_chunk then return nil, read_failure_reason end
				read_chunks_by_name[chunk_name] = read_chunk
				return read_chunk
			end
			local reference_by_word = nil --: is(reference_by_word, Optional(memories.Int32s))
			local function find_original_reference(word)
				--: is(word, Number)
				--: returns(Optional(Number), Optional(String))
				local references = reference_by_word
				if not references then
					local variables_value, variables_read_failure_reason = read_original_chunk("VARI")
					if variables_read_failure_reason then return nil, variables_read_failure_reason end
					local functions_value, functions_read_failure_reason = read_original_chunk("FUNC")
					if functions_read_failure_reason then return nil, functions_read_failure_reason end
					local damaged_name_count = 0
					references, damaged_name_count = index_references(get_chunk_bytes("CODE"), get_code_chunk_start_byte(), list_objects(get_object_field(variables_value and variables_value.chunk_value, "variables")),
						list_objects(get_object_field(functions_value and functions_value.chunk_value, "functions")), is_function_address_of_operand() and 4 or 0, pause)
					if damaged_name_count > 0 then return nil, "the data file can't be written: where the code uses some variables and functions is unknown" end
					reference_by_word = references
				end
				return references:get(word)
			end
			local encoded, encoding_failure_reason = dependencies.encode_data_file_from_original({
				original_data_file_bytes = data_bytes, original_data_chunks = chunks, original_data_strings = data_strings, original_code_format_version = version.data_code_format_version,
				original_engine_build_number = version.data_engine_build_number, read_original_chunk = read_original_chunk, find_original_reference = find_original_reference,
			}, changes, pause)
			if not encoded then return nil, encoding_failure_reason end
			if form_start == 0 and #whole_file == form_byte_count then return encoded, "" end
			if form_start > 0 and #encoded ~= form_byte_count then return nil, "the data file can't be written: it is inside of a program, and its size would change" end
			return whole_file:sub(1, form_start) .. encoded .. whole_file:sub(form_start + form_byte_count + 1), ""
		end

		local function create_game_code(code_chunk_bytes, variables_chunk_bytes, functions_chunk_bytes, pause)
			--: is(code_chunk_bytes, String); is(variables_chunk_bytes, String); is(functions_chunk_bytes, String); is(pause, Function({}, {}))
			--: returns(Optional(game_maker_data.GameMakerCode), String)
			local code_chunk_start_byte = get_code_chunk_start_byte()
			local losses, code_entries, first_entry_by_start_byte = {}, {}, {} --: is(losses, List(results.DataLoss)); is(code_entries, List(game_maker_data.GameMakerCodeEntry)); is(first_entry_by_start_byte, Map(Number, Number))
			local code_chunk, code_failure_reason = parse_chunk("CODE", code_chunk_bytes, pause)
			if not code_chunk then return nil, code_failure_reason end
			for index, code_record in ipairs(list_objects(code_chunk.chunk_value)) do
				local start_byte, byte_count = number_or_zero(get_object_field(code_record.instructions, "range_start_byte")), number_or_zero(get_object_field(code_record.instructions, "range_byte_count"))
				local first_offset = number_or_zero(code_record.first_instruction_offset)
				code_entries[index] = { code_entry_name = text_or_empty(code_record.name), code_start_byte = start_byte, code_byte_count = byte_count, first_instruction_offset = first_offset, enclosing_code_entry_index = first_offset > 0 and first_entry_by_start_byte[start_byte] or nil }
				if first_offset == 0 and not first_entry_by_start_byte[start_byte] then first_entry_by_start_byte[start_byte] = index end
			end
			local variables, functions = {}, {} --: is(variables, List(Map(String, json.Json))); is(functions, List(Map(String, json.Json)))
			for _, name_list in ipairs({ { chunk_name = "VARI", name_chunk_bytes = variables_chunk_bytes, name_list_field = "variables" }, { chunk_name = "FUNC", name_chunk_bytes = functions_chunk_bytes, name_list_field = "functions" } }) do
				-- The instructions are still useful without the names.
				local parsed, names_failure_reason = parse_chunk(name_list.chunk_name, name_list.name_chunk_bytes, pause)
				if parsed then
					local named_items = list_objects(get_object_field(parsed.chunk_value, name_list.name_list_field))
					if name_list.chunk_name == "VARI" then variables = named_items else functions = named_items end
				else losses[#losses + 1] = data_loss(("the names of %s in the code"):format(name_list.name_list_field), names_failure_reason) end
			end
			-- Since 2.3, the address is that of the operand, for functions.
			local function_operand_offset = is_function_address_of_operand() and 4 or 0
			local reference_by_word, damaged_name_count = index_references(code_chunk_bytes, code_chunk_start_byte, variables, functions, function_operand_offset, pause)
			if damaged_name_count > 0 then losses[#losses + 1] = data_loss(("the places where the code uses %.0f variables and functions"):format(damaged_name_count), "the data file is damaged, or its format is unknown") end
			return {
				code_entries = code_entries, unread_code_losses = losses, decode_code_instructions = function(code_entry_index, pause_decoding)
					local code_entry = code_entries[code_entry_index]
					if not code_entry then return nil, "this code doesn't exist" end
					if version.data_code_format_version > 17 then return nil, ("version %d of the code format isn't supported"):format(version.data_code_format_version) end
					local start_offset = code_entry.code_start_byte - code_chunk_start_byte
					return game_maker_instructions.decode_instructions({
						instruction_bytes = code_chunk_bytes:sub(start_offset + 1, start_offset + code_entry.code_byte_count), has_old_operation_numbers = version.data_code_format_version < 15, find_string_by_index = function(index) return get_data_string(index + 1) end,
						find_instruction_references = function(instruction_offset)
							local reference_word = (start_offset + instruction_offset) / 4
							local reference = reference_word % 1 == 0 and reference_by_word:get(reference_word) or 0
							local variable, called_function = variables[reference], functions[-reference]
							return variable and text_or_empty(variable.name) or nil, called_function and text_or_empty(called_function.name) or nil, variable and reference or nil, called_function and -reference or nil
						end,
					}, pause_decoding)
				end,
			}, ""
		end

		return {
			encode_changed_data_file = function(changes, callback)
				local file_byte_count = file.size_bytes
				if not file_byte_count or file_byte_count > MAX_WRITTEN_FILE_BYTES then return results.deliver_later(event_loop, callback, results.failed("the data file is too large to write, or its size is unknown")) end
				local operation_sequence = results.create_operation_sequence()
				local parts = {} --: is(parts, List(String))
				local function read_next_part(from_byte)
					--: is(from_byte, Number)
					--: returns()
					if from_byte < file_byte_count then
						operation_sequence.set_current_operation(read_exact_part(file, from_byte, math.min(files.COPY_CHUNK_BYTES, file_byte_count - from_byte), function(part_result)
							if part_result.discriminator ~= "done" then return callback(part_result) end
							parts[#parts + 1] = part_result.value
							read_next_part(from_byte + #part_result.value)
						end))
						return
					end
					local encoded, encoding_failure_reason = nil, "" --: is(encoded, Optional(String))
					operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause)
						local whole_file = table.concat(parts)
						parts = {}
						encoded, encoding_failure_reason = encode_data_file(whole_file, changes, pause)
					end, function(result)
						if result.discriminator ~= "done" then return callback(result) end
						if encoded then callback(results.success(encoded)) else callback(results.failed(encoding_failure_reason)) end
					end))
				end
				read_next_part(0)
				return operation_sequence.operation
			end,
			data_chunks = chunks, game_information = game_information, unread_data_file_losses = data_file_losses, data_string_count = #strings.data_string_addresses, get_data_string = get_data_string, read_data_chunk = function(chunk_name, callback)
				local chunk = find_chunk(chunk_name)
				if not chunk then return results.deliver_later(event_loop, callback, results.failed(("the data file has no chunk “%s”"):format(chunk_name))) end
				if not layouts.layout_by_chunk_name[chunk_name] then return results.deliver_later(event_loop, callback, results.failed(("the chunk “%s” has an unknown layout"):format(chunk_name))) end
				if chunk_name == "AUDO" and chunk.data_chunk_byte_count > MAX_TABLE_BYTES_BEFORE_FILES then return read_sounds(read_data_part, chunk, callback) end
				local operation_sequence = results.create_operation_sequence()
				operation_sequence.set_current_operation(read_chunk_bytes(chunk_name, IS_CHUNK_WITH_FILES[chunk_name] and MAX_TABLE_BYTES_BEFORE_FILES or math.huge, function(bytes_result)
					if bytes_result.discriminator ~= "done" then return callback(bytes_result) end
					local read_chunk, read_failure_reason = nil, "" --: is(read_chunk, Optional(layouts.ReadDataChunk))
					operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause) read_chunk, read_failure_reason = parse_chunk(chunk_name, bytes_result.value, pause) end, function(result)
						if result.discriminator ~= "done" then return callback(result) end
						if read_chunk then callback(results.success_with_data_losses(read_chunk.chunk_value, read_chunk.chunk_data_losses)) else callback(results.failed(read_failure_reason)) end
					end))
				end))
				return operation_sequence.operation
			end, read_data_bytes = function(range, callback) return read_data_part(range.from_byte, range.byte_count, callback) end, read_game_code = function(callback)
				local operation_sequence = results.create_operation_sequence()
				operation_sequence.set_current_operation(read_chunk_bytes("CODE", math.huge, function(code_result)
					if code_result.discriminator ~= "done" then return callback(code_result) end
					operation_sequence.set_current_operation(read_chunk_bytes("VARI", math.huge, function(variables_result)
						if variables_result.discriminator ~= "done" then return callback(variables_result) end
						operation_sequence.set_current_operation(read_chunk_bytes("FUNC", math.huge, function(functions_result)
							if functions_result.discriminator ~= "done" then return callback(functions_result) end
							local game_code, code_failure_reason = nil, "" --: is(game_code, Optional(game_maker_data.GameMakerCode))
							operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause) game_code, code_failure_reason = create_game_code(code_result.value, variables_result.value, functions_result.value, pause) end, function(result)
								if result.discriminator ~= "done" then return callback(result) end
								if game_code then callback(results.success(game_code)) else callback(results.failed(code_failure_reason)) end
							end))
						end))
					end))
				end))
				return operation_sequence.operation
			end,
		}
	end

	-- The index, from 0, of each item of the chunk "TPAG" by its address. Other chunks refer to the items by address.
	local function index_texture_items(texture_item_chunk_bytes)
		--: is(texture_item_chunk_bytes, String)
		--: returns(Map(Number, Number))
		local index_by_address = {} --: is(index_by_address, Map(Number, Number))
		if #texture_item_chunk_bytes < 4 then return index_by_address end
		for index = 1, math.min(decode_uint32(texture_item_chunk_bytes, 1), math.floor(#texture_item_chunk_bytes / 4) - 1) do
			local address = decode_uint32(texture_item_chunk_bytes, index * 4 + 1)
			if address ~= 0 then index_by_address[address] = index - 1 end
		end
		return index_by_address
	end

	-- Reads the texts, the game information and the addresses of the texture page items, which everything else needs.
	local function read_chunks(file, form_start, chunks, operation_sequence, callback)
		--: is(file, files.File); is(form_start, Number); is(chunks, List(game_maker_data.GameMakerDataChunk)); is(operation_sequence, results.OperationSequence); is(callback, results.ResultCallback(game_maker_data.GameMakerDataFile))
		--: returns()
		local strings_chunk, information_chunk, texture_item_chunk, minimum_version_number = nil, chunks[1], nil, 0 --: is(strings_chunk, Optional(game_maker_data.GameMakerDataChunk)); is(texture_item_chunk, Optional(game_maker_data.GameMakerDataChunk))
		local losses, is_long_term_support_possible = {}, true --: is(losses, List(results.DataLoss))
		for _, chunk in ipairs(chunks) do
			local name = chunk.data_chunk_name
			if name == "STRG" then strings_chunk = chunk
			elseif name ~= FIRST_DATA_CHUNK_NAME and not layouts.layout_by_chunk_name[name] then losses[#losses + 1] = data_loss(("the chunk “%s” with %.0f bytes"):format(name, chunk.data_chunk_byte_count), "its layout is unknown") end
			if name == "TPAG" then texture_item_chunk = chunk end
			minimum_version_number = math.max(minimum_version_number, MINIMUM_VERSION_BY_CHUNK_NAME[name] or 0)
			if name == "PSEM" or name == "UILR" then is_long_term_support_possible = false end
		end
		if not strings_chunk or not information_chunk then return callback(results.failed("the data file is damaged: it has no texts")) end
		local texture_item_byte_count = texture_item_chunk and texture_item_chunk.data_chunk_byte_count or 0
		local size_error = files.find_size_error(strings_chunk.data_chunk_byte_count) or files.find_size_error(information_chunk.data_chunk_byte_count) or files.find_size_error(texture_item_byte_count)
		if size_error then return callback(results.failed(size_error)) end
		local strings_start_byte = strings_chunk.data_chunk_start_byte
		operation_sequence.set_current_operation(read_exact_part(file, form_start + strings_start_byte, strings_chunk.data_chunk_byte_count, function(strings_result)
			if strings_result.discriminator ~= "done" then return callback(strings_result) end
			operation_sequence.set_current_operation(read_exact_part(file, form_start + information_chunk.data_chunk_start_byte, information_chunk.data_chunk_byte_count, function(information_result)
				if information_result.discriminator ~= "done" then return callback(information_result) end
				operation_sequence.set_current_operation(read_exact_part(file, form_start + (texture_item_chunk and texture_item_chunk.data_chunk_start_byte or 0), texture_item_byte_count, function(texture_item_result)
					if texture_item_result.discriminator ~= "done" then return callback(texture_item_result) end
					local data_file, opening_failure_reason = nil, "" --: is(data_file, Optional(game_maker_data.GameMakerDataFile))
					operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause)
						local strings, strings_failure_reason = parse_data_strings(strings_result.value, strings_start_byte, pause)
						if not strings then
							opening_failure_reason = strings_failure_reason
							return
						end
						local information_bytes = information_result.value
						local texture_item_index_by_address = index_texture_items(texture_item_result.value)
						local information, information_failure_reason = parse_game_information(information_bytes, information_chunk, strings, pause)
						if not information then
							opening_failure_reason = information_failure_reason
							return
						end
						data_file = create_data_file(file, form_start, chunks, losses, strings, {
							data_code_format_version = information_bytes:byte(2) or 0, data_engine_build_number = decode_uint32(information_bytes, 57), minimum_data_version_number = math.max(information.read_layout_version_number, minimum_version_number), is_long_term_support_possible = is_long_term_support_possible,
						}, information.chunk_value, texture_item_index_by_address)
					end, function(result)
						if result.discriminator ~= "done" then return callback(result) end
						if data_file then callback(results.success(data_file)) else callback(results.failed(opening_failure_reason)) end
					end))
				end))
			end))
		end))
	end

	local function read_data_file_at(file, form_start, operation_sequence, callback)
		--: is(file, files.File); is(form_start, Number); is(operation_sequence, results.OperationSequence); is(callback, results.ResultCallback(game_maker_data.GameMakerDataFile))
		--: returns()
		local chunks, form_end = {}, 0 --: is(chunks, List(game_maker_data.GameMakerDataChunk))
		local function read_chunk_header(header_start)
			--: is(header_start, Number)
			--: returns()
			if header_start == form_end then return read_chunks(file, form_start, chunks, operation_sequence, callback) end
			if #chunks >= MAX_DATA_CHUNKS or header_start + CHUNK_HEADER_BYTES > form_end then return callback(results.failed("the data file is damaged: its list of chunks can't be read")) end
			operation_sequence.set_current_operation(read_exact_part(file, form_start + header_start, CHUNK_HEADER_BYTES, function(result)
				if result.discriminator ~= "done" then return callback(result) end
				local name, byte_count = result.value:sub(1, 4), decode_uint32(result.value, 5)
				if not name:find("^[%w_ ]+$") or header_start + CHUNK_HEADER_BYTES + byte_count > form_end then return callback(results.failed("the data file is damaged: its list of chunks can't be read")) end
				chunks[#chunks + 1] = { data_chunk_name = name, data_chunk_start_byte = header_start + CHUNK_HEADER_BYTES, data_chunk_byte_count = byte_count }
				read_chunk_header(header_start + CHUNK_HEADER_BYTES + byte_count)
			end))
		end
		operation_sequence.set_current_operation(read_exact_part(file, form_start, CHUNK_HEADER_BYTES, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			form_end = CHUNK_HEADER_BYTES + decode_uint32(result.value, 5)
			read_chunk_header(CHUNK_HEADER_BYTES)
		end))
	end

	return { is_data_file_recognized = function(file, callback)
		return file.read_part({ from_byte = 0, byte_count = 12 }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			callback(results.success(is_data_file_start(result.value)))
		end)
	end, read_data_file = function(file, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(file.read_part({ from_byte = 0, byte_count = 12 }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			if is_data_file_start(result.value) then return read_data_file_at(file, 0, operation_sequence, callback) end
			if result.value:sub(1, 2) ~= "MZ" then return callback(results.failed("this isn't a data file of GameMaker")) end
			find_data_file_in_program(file, operation_sequence, function(offset_result)
				if offset_result.discriminator ~= "done" then return callback(offset_result) end
				read_data_file_at(file, offset_result.value, operation_sequence, callback)
			end)
		end))
		return operation_sequence.operation
	end }
end
