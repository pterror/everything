-- The texts in the data files of games made with GameMaker, for game_engine_files.game_texts. They can only be read.
--
-- A data file has one list with the texts that the game shows, the names of everything in it, and all other strings of its code. Only how the game uses a string could tell them
-- apart. So this lists the strings that the code uses, without saying what for, and the texts that rooms and sequences show.
local game_maker_data = require("game_engine_files.game_maker_data")
local game_save = require("game_engine_files.game_save")
local game_texts = require("game_engine_files.game_texts")
local json = require("web.json")
local results = require("results")

--: GameMakerTextFormatDependencies = { game_file_event_loop = results.EventLoop, run_computation_in_slices = results.RunInSlices, game_maker_data_format = game_maker_data.GameMakerDataFormat }
--: is_data_type(GameMakerTextFormatDependencies)
--: extends(GameMakerTextFormatDependencies, game_save.GameFileFormatDependencies)

-- The chunks with texts that nothing in the code has to mention.
local TEXT_CHUNK_NAMES = { "LANG", "ROOM", "SEQN", "UILR" } --: is(TEXT_CHUNK_NAMES, List(String))

local function data_loss(lost_item_description, reason)
	--: is(lost_item_description, String); is(reason, String)
	--: returns(results.DataLoss)
	return { recognized_cause = nil, lost_item_description = lost_item_description, identifying_content = nil, reason = reason, changes_missing_since_unix_seconds = nil }
end
local function get_field(value, field_name)
	--: is(value, Optional(json.Json)); is(field_name, String)
	--: returns(Optional(json.Json))
	if type(value) == "table" and value.discriminator == "object" then return value.fields[field_name] end
	return nil
end
local function list_items(value)
	--: is(value, Optional(json.Json))
	--: returns(List(json.Json))
	if type(value) == "table" and value.discriminator == "list" then return value.items end
	return {}
end
local function get_text(value)
	--: is(value, Optional(json.Json))
	--: returns(String)
	return type(value) == "string" and value or ""
end

-- Calls on_text(text, location) for each text that is an item of a room, sequence or user interface layer by itself.
local function find_shown_texts(chunk_name, chunk_value, pause, on_text)
	--: is(chunk_name, String); is(chunk_value, json.Json); is(pause, Function({}, {})); is(on_text, Function({ String, String }, {}))
	--: returns()
	if chunk_name == "LANG" then
		local entry_ids = list_items(get_field(chunk_value, "entry_ids"))
		for _, language in ipairs(list_items(get_field(chunk_value, "language_texts"))) do
			for index, entry in ipairs(list_items(get_field(language, "entries"))) do on_text(get_text(entry), ("language “%s”, entry “%s”"):format(get_text(get_field(language, "name")), get_text(entry_ids[index]))) end
			pause()
		end
		return
	end
	local visited_value_count = 0
	local function visit(value, location)
		--: is(value, json.Json); is(location, String)
		--: returns()
		visited_value_count = visited_value_count + 1
		if visited_value_count % 4096 == 0 then pause() end
		if type(value) ~= "table" then return end
		if value.discriminator == "list" then
			for _, item in ipairs(value.items) do visit(item, location) end
		elseif value.discriminator == "object" then
			if value.fields.font_id ~= nil then on_text(get_text(value.fields.text), location) end
			for _, field_name in ipairs(value.field_order or {}) do
				local field_value = value.fields[field_name]
				if field_value ~= nil then visit(field_value, location) end
			end
		else return end
	end
	local kind = chunk_name == "ROOM" and "room" or chunk_name == "SEQN" and "sequence" or "user interface"
	for _, item in ipairs(list_items(chunk_name == "SEQN" and get_field(chunk_value, "items") or chunk_value)) do
		local name = get_text(get_field(item, "name"))
		local location = name ~= "" and ("%s “%s”"):format(kind, name) or kind
		on_text(get_text(get_field(item, "caption")), location)
		visit(item, location)
	end
end

return function(dependencies)
	--: is(dependencies, GameMakerTextFormatDependencies)
	--: returns(game_texts.GameTextFormat)

	-- chunk_values: By the name of the chunk.
	local function list_texts(data_file, game_code, chunk_values, losses, pause)
		--: is(data_file, game_maker_data.GameMakerDataFile); is(game_code, Optional(game_maker_data.GameMakerCode)); is(chunk_values, Map(String, json.Json)); is(losses, List(results.DataLoss)); is(pause, Function({}, {}))
		--: returns(List(game_texts.GameText))
		local listed_texts, is_listed, invalid_text_count = {}, {}, 0 --: is(listed_texts, List(game_texts.GameText)); is(is_listed, Map(String, Boolean))
		local function add_text(text, role, location)
			--: is(text, String); is(role, game_texts.GameTextRole); is(location, String)
			--: returns()
			if text == "" or is_listed[text] then return end
			is_listed[text] = true
			if not json.is_utf8(text) then
				invalid_text_count = invalid_text_count + 1
				return
			end
			if #listed_texts >= game_texts.MAX_GAME_TEXTS_PER_FILE then error("the data file has too many texts", 0) end
			listed_texts[#listed_texts + 1] = { game_text_id = tostring(#listed_texts + 1), game_text = text, game_text_role = role, speaker_name = nil, text_before_translation = nil, text_location = location }
		end
		add_text(get_text(get_field(data_file.game_information, "display_name")), "name", "name of the game")
		for _, chunk_name in ipairs(TEXT_CHUNK_NAMES) do
			local chunk_value = chunk_values[chunk_name]
			if chunk_value ~= nil then
				find_shown_texts(chunk_name, chunk_value, pause, function(text, location) add_text(text, "interface", location) end)
			end
		end
		local code_byte_count, unread_code_count = 0, 0
		for _, chunk in ipairs(data_file.data_chunks) do
			if chunk.data_chunk_name == "CODE" then code_byte_count = chunk.data_chunk_byte_count end
		end
		for index, code_entry in ipairs(game_code and game_code.code_entries or {}) do
			if not code_entry.enclosing_code_entry_index then
				-- In a damaged file, many entries can have the same instructions.
				code_byte_count = code_byte_count - code_entry.code_byte_count
				local instructions = game_code and code_byte_count >= 0 and game_code.decode_code_instructions(index, pause) or nil
				if not instructions then unread_code_count = unread_code_count + 1 end
				for _, instruction in ipairs(instructions or {}) do
					local pushed_value = instruction.pushed_value
					if instruction.first_value_type == "string" and type(pushed_value) == "string" then add_text(pushed_value, "unclassified", ("code “%s”, byte %.0f"):format(code_entry.code_entry_name, instruction.instruction_offset)) end
				end
				pause()
			end
		end
		if unread_code_count > 0 then losses[#losses + 1] = data_loss(("the texts in %.0f scripts"):format(unread_code_count), "their instructions are damaged or unknown") end
		if game_code and #game_code.code_entries == 0 then losses[#losses + 1] = data_loss("the texts in the code", "the game was compiled to machine code, which is in its program") end
		if invalid_text_count > 0 then losses[#losses + 1] = data_loss(("%.0f texts"):format(invalid_text_count), "they aren't valid UTF-8") end
		local other_string_count = 0
		for index = 1, data_file.data_string_count do
			local other_string = data_file.get_data_string(index)
			if other_string and other_string ~= "" and not is_listed[other_string] then other_string_count = other_string_count + 1 end
			if index % 4096 == 0 then pause() end
		end
		if other_string_count > 0 then losses[#losses + 1] = data_loss(("%.0f strings"):format(other_string_count), "the code doesn't use them directly, so most of them are names of resources, variables and functions") end
		return listed_texts
	end

	return { text_format_name = "GameMaker data file", is_text_file_recognized = function(named_file, callback) return dependencies.game_maker_data_format.is_data_file_recognized(named_file.game_file, callback) end, read_text_file = function(named_file, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(dependencies.game_maker_data_format.read_data_file(named_file.game_file, function(data_file_result)
			if data_file_result.discriminator ~= "done" then return callback(data_file_result) end
			local data_file, losses, chunk_values, text_file = data_file_result.value, {}, {}, nil --: is(losses, List(results.DataLoss)); is(chunk_values, Map(String, json.Json)); is(text_file, Optional(game_texts.GameTextFile))
			for _, unread_loss in ipairs(data_file.unread_data_file_losses) do losses[#losses + 1] = unread_loss end
			local has_chunk = {} --: is(has_chunk, Map(String, Boolean))
			for _, chunk in ipairs(data_file.data_chunks) do has_chunk[chunk.data_chunk_name] = true end

			local function create_text_file(game_code)
				--: is(game_code, Optional(game_maker_data.GameMakerCode))
				--: returns()
				operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause)
					local listed_texts = list_texts(data_file, game_code, chunk_values, losses, pause)
					text_file = { unread_text_losses = losses, list_game_texts = game_texts.create_game_text_list_function(dependencies.game_file_event_loop, listed_texts), create_changed_text_content = nil }
				end, function(result)
					if result.discriminator ~= "done" then return callback(result) end
					if text_file then callback(results.success(text_file)) end
				end))
			end
			local function read_next_chunk(index)
				--: is(index, Number)
				--: returns()
				local chunk_name = TEXT_CHUNK_NAMES[index]
				if not chunk_name then
					operation_sequence.set_current_operation(data_file.read_game_code(function(code_result)
						if code_result.discriminator == "stopped" then return callback(code_result) end
						if code_result.discriminator == "done" then return create_text_file(code_result.value) end
						losses[#losses + 1] = data_loss("the texts in the code", results.error_message_from_result(code_result))
						create_text_file(nil)
					end))
					return
				end
				if not has_chunk[chunk_name] then return read_next_chunk(index + 1) end
				operation_sequence.set_current_operation(data_file.read_data_chunk(chunk_name, function(chunk_result)
					if chunk_result.discriminator == "stopped" then return callback(chunk_result) end
					if chunk_result.discriminator == "done" then chunk_values[chunk_name] = chunk_result.value.value
					else losses[#losses + 1] = data_loss(("the texts in the chunk “%s”"):format(chunk_name), results.error_message_from_result(chunk_result)) end
					read_next_chunk(index + 1)
				end))
			end
			read_next_chunk(1)
		end))
		return operation_sequence.operation
	end }
end
