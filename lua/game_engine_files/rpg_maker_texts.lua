-- The texts of games made with RPG Maker MV and MZ: the files in the game's folder "data", and the parameters of plugins in js/plugins.js.
--
-- The names of the fields and the numbers of the event commands are those of the engine (MV: rpg_managers.js, rpg_objects.js and rpg_windows.js,
-- https://github.com/rpgtkoolmv/corescript). MZ has the same, and adds a speaker's name to messages, and the command 357.
local files = require("files.file")
local game_save = require("game_engine_files.game_save")
local game_texts = require("game_engine_files.game_texts")
local indexed_jsons = require("game_engine_files.indexed_json")
local json = require("web.json")
local results = require("results")

local M = {}

--: RoleByField = Map(String, game_texts.GameTextRole)
local NAME_FIELDS = { name = "name" } --: is(NAME_FIELDS, RoleByField)
local ITEM_FIELDS = { name = "name", description = "description" } --: is(ITEM_FIELDS, RoleByField)
-- By file, the fields of each object in its list that the player can see. Those in other files, such as the names of maps in MapInfos.json, are only for the
-- game's author.
local DATABASE_FIELDS = {
	["Actors.json"] = { name = "name", nickname = "name", profile = "description" }, ["Classes.json"] = NAME_FIELDS, ["Enemies.json"] = NAME_FIELDS,
	["Items.json"] = ITEM_FIELDS, ["Weapons.json"] = ITEM_FIELDS, ["Armors.json"] = ITEM_FIELDS,
	["Skills.json"] = { name = "name", description = "description", message1 = "interface", message2 = "interface" },
	["States.json"] = { name = "name", message1 = "interface", message2 = "interface", message3 = "interface", message4 = "interface" },
} --: is(DATABASE_FIELDS, Map(String, RoleByField))
-- Of System.json. The values can be lists and objects, in which all strings are texts.
local SYSTEM_FIELDS = { gameTitle = "name", currencyUnit = "interface", elements = "name", skillTypes = "name", weaponTypes = "name", armorTypes = "name", equipTypes = "name", terms = "interface" } --: is(SYSTEM_FIELDS, RoleByField)

-- The commands whose text is in several commands, one for each line. text_line_code: Of the lines after the first one. is_first_line_in_command: Whether the first
-- line is in the command itself, rather than in the first of the others.
--: MultilineCommand = { text_line_code = Number, is_first_line_in_command = Boolean, multiline_text_role = game_texts.GameTextRole }
local MULTILINE_COMMANDS = {
	[101] = { text_line_code = 401, is_first_line_in_command = false, multiline_text_role = "dialogue" },
	[105] = { text_line_code = 405, is_first_line_in_command = false, multiline_text_role = "dialogue" },
	-- A comment, which plugins can read.
	[108] = { text_line_code = 408, is_first_line_in_command = true, multiline_text_role = "plugin data" },
	[355] = { text_line_code = 655, is_first_line_in_command = true, multiline_text_role = "code" },
} --: is(MULTILINE_COMMANDS, Map(Number, MultilineCommand))
-- The commands that change the name, nickname and profile of an actor: the text is their second parameter.
local ACTOR_TEXT_COMMANDS = { [320] = "name", [324] = "name", [325] = "description" } --: is(ACTOR_TEXT_COMMANDS, Map(Number, game_texts.GameTextRole))
local CHOICES_COMMAND, MV_PLUGIN_COMMAND, MZ_PLUGIN_COMMAND, MESSAGE_COMMAND = 102, 356, 357, 101

-- Plugins have JSON in strings, in which strings can have JSON again.
local MAX_NESTED_JSON_DEPTH = 8

-- Where a text is.
-- line_values: The string for each line of a text of several commands, or the only string.
-- nested_value_path: If the text is in JSON in the only string: the string in that, and if it's JSON again, the string in that, and so on.
-- line_command_numbers: For a text of several commands, which children of command_list they are. text_line_code, line_indent: Of new ones.
--: RpgMakerTextPlace = { line_values = List(Number), nested_value_path = List(Number), command_list = Optional(Number), line_command_numbers = List(Number), new_line_code = Number, new_line_indent = Number }
--: FoundRpgMakerTexts = { found_texts = List(game_texts.GameText), found_text_places = List(RpgMakerTextPlace) }

-- Whether a parameter of a plugin can be a text, rather than a number, a switch or nothing.
local function is_possible_text(text)
	--: is(text, String)
	--: returns(Boolean)
	return text:find("%S") ~= nil and not tonumber(text) and text ~= "true" and text ~= "false"
end

local function find_texts(dependencies, file_name, indexed_json, pause)
	--: is(dependencies, indexed_jsons.IndexedJsonFileFormatDependencies); is(file_name, String); is(indexed_json, indexed_jsons.IndexedJson); is(pause, Function({}, {}))
	--: returns(FoundRpgMakerTexts)
	local found_texts, found_places = {}, {} --: is(found_texts, List(game_texts.GameText)); is(found_places, List(RpgMakerTextPlace))
	local find_member, get_category = indexed_jsons.find_member, indexed_json.get_json_category
	local function add_text(role, text, speaker_name, location, place)
		--: is(role, game_texts.GameTextRole); is(text, String); is(speaker_name, Optional(String)); is(location, String); is(place, RpgMakerTextPlace)
		--: returns()
		if text == "" then return end
		local index = #found_texts + 1
		if index > game_texts.MAX_GAME_TEXTS_PER_FILE then error("the file has too many texts", 0) end
		found_texts[index] = { game_text_id = ("%d"):format(index), game_text = text, game_text_role = role, speaker_name = speaker_name, text_before_translation = nil, text_location = location }
		found_places[index] = place
		if index % 64 == 0 then pause() end
	end
	local function create_string_place(value, nested_value_path)
		--: is(value, Number); is(nested_value_path, List(Number))
		--: returns(RpgMakerTextPlace)
		return { line_values = { value }, nested_value_path = nested_value_path, command_list = nil, line_command_numbers = {}, new_line_code = 0, new_line_indent = 0 }
	end
	local function add_string(role, value, location)
		--: is(role, game_texts.GameTextRole); is(value, Optional(Number)); is(location, String)
		--: returns()
		if value and get_category(value) == "string" then add_text(role, indexed_json.get_string(value), nil, location, create_string_place(value, {})) end
	end
	local function for_each_child(container, handle_child)
		--: is(container, Optional(Number)); is(handle_child, Function({ Number, Number }, {}))
		--: returns()
		local child, child_number = container and indexed_json.find_first_child(container), 0
		while child do
			child_number = child_number + 1
			handle_child(child, child_number)
			child = indexed_json.find_next_sibling(child)
		end
	end
	local function find_parameter(command, parameter_number)
		--: is(command, Number); is(parameter_number, Number)
		--: returns(Optional(Number))
		local parameters, found_parameter = find_member(indexed_json, command, "parameters"), nil --: is(found_parameter, Optional(Number))
		for_each_child(parameters, function(parameter, number) if number == parameter_number then found_parameter = parameter end end)
		return found_parameter
	end
	local function find_number(object, member_name)
		--: is(object, Number); is(member_name, String)
		--: returns(Number)
		local value = find_member(indexed_json, object, member_name)
		return value and get_category(value) == "number" and tonumber(indexed_json.get_source(value)) or 0
	end

	-- All strings in a value, such as the parameters of a plugin, also those in JSON in these strings.
	local function add_all_strings(role, root_value, location)
		--: is(role, game_texts.GameTextRole); is(root_value, Number); is(location, String)
		--: returns()
		local function add_nested_string(text, value, nested_value_path, nested_location)
			--: is(text, String); is(value, Number); is(nested_value_path, List(Number)); is(nested_location, String)
			--: returns()
			if role == "plugin data" and text:find("^%s*[%[{]") and #nested_value_path < MAX_NESTED_JSON_DEPTH then
				local nested_json = dependencies.parse_indexed_json(text, pause)
				if nested_json then
					for nested_value = 1, nested_json.json_value_count do
						if nested_json.get_json_category(nested_value) == "string" then
							local path, name = {}, nested_json.find_member_name(nested_value) --: is(path, List(Number))
							for index, path_value in ipairs(nested_value_path) do path[index] = path_value end
							path[#path + 1] = nested_value
							add_nested_string(nested_json.get_string(nested_value), value, path, name and nested_location .. ", " .. name or nested_location)
						end
					end
					return
				end
			end
			if role ~= "plugin data" or is_possible_text(text) then add_text(role, text, nil, nested_location, create_string_place(value, nested_value_path)) end
		end
		local _, root_end = indexed_json.get_source_range(root_value)
		local value = root_value
		while value <= indexed_json.json_value_count and indexed_json.get_source_range(value) < root_end do
			if get_category(value) == "string" then
				local name = indexed_json.find_member_name(value)
				add_nested_string(indexed_json.get_string(value), value, {}, name and value ~= root_value and location .. ", " .. name or location)
			end
			value = value + 1
		end
	end

	local function add_event_commands(command_list, location)
		--: is(command_list, Optional(Number)); is(location, String)
		--: returns()
		if not command_list or get_category(command_list) ~= "array" then return end
		-- The text that the following commands continue.
		local open_text, open_place, open_speaker, continuing_code = {}, nil, nil, nil
		--: is(open_text, List(String)); is(open_place, Optional(RpgMakerTextPlace)); is(open_speaker, Optional(String)); is(continuing_code, Optional(Number))
		local open_role = "dialogue" --: is(open_role, game_texts.GameTextRole)
		local open_location = location
		local function finish_open_text()
			--: returns()
			local finished_place = open_place
			if finished_place and #open_text > 0 then add_text(open_role, table.concat(open_text, "\n"), open_speaker, open_location, finished_place) end
			open_text, open_place, open_speaker, continuing_code = {}, nil, nil, nil
		end
		for_each_child(command_list, function(command, command_number)
			if get_category(command) ~= "object" then return end
			local code = find_number(command, "code")
			local command_location = ("%s, command %d"):format(location, command_number)
			local function add_line()
				--: returns()
				local line_value, place = find_parameter(command, 1), open_place
				if not place or not line_value or get_category(line_value) ~= "string" then return end
				open_text[#open_text + 1] = indexed_json.get_string(line_value)
				place.line_values[#place.line_values + 1] = line_value
				place.line_command_numbers[#place.line_command_numbers + 1] = command_number
			end
			if code == continuing_code then return add_line() end
			finish_open_text()
			local multiline_command = MULTILINE_COMMANDS[code]
			if multiline_command then
				open_place = { line_values = {}, nested_value_path = {}, command_list = command_list, line_command_numbers = {}, new_line_code = multiline_command.text_line_code, new_line_indent = find_number(command, "indent") }
				open_role, open_location, continuing_code = multiline_command.multiline_text_role, command_location, multiline_command.text_line_code
				if multiline_command.is_first_line_in_command then add_line() end
				-- Only MZ has this parameter.
				local speaker_value = code == MESSAGE_COMMAND and find_parameter(command, 5)
				if speaker_value and get_category(speaker_value) == "string" then
					add_string("name", speaker_value, command_location)
					local speaker_name = indexed_json.get_string(speaker_value)
					open_speaker = speaker_name ~= "" and speaker_name or nil
				end
			elseif code == CHOICES_COMMAND then
				for_each_child(find_parameter(command, 1), function(choice) add_string("choice", choice, command_location) end)
			elseif ACTOR_TEXT_COMMANDS[code] then
				add_string(ACTOR_TEXT_COMMANDS[code] or "name", find_parameter(command, 2), command_location)
			elseif code == MV_PLUGIN_COMMAND then
				add_string("plugin data", find_parameter(command, 1), command_location)
			elseif code == MZ_PLUGIN_COMMAND then
				local arguments = find_parameter(command, 4)
				if arguments then add_all_strings("plugin data", arguments, command_location) end
			end
		end)
		finish_open_text()
	end
	local function add_pages(object, location)
		--: is(object, Number); is(location, String)
		--: returns()
		for_each_child(find_member(indexed_json, object, "pages"), function(page, page_number)
			add_event_commands(find_member(indexed_json, page, "list"), ("%s, page %d"):format(location, page_number))
		end)
	end
	local function add_fields(object, role_by_field, location)
		--: is(object, Number); is(role_by_field, RoleByField); is(location, String)
		--: returns()
		for_each_child(object, function(field)
			local name = indexed_json.find_member_name(field) or ""
			local role = role_by_field[name]
			if role then add_all_strings(role, field, location .. name)
			elseif name == "note" then add_string("plugin data", field, location .. name) end
		end)
	end

	if file_name == "plugins.js" then
		for_each_child(1, function(plugin)
			local name_value, parameters = find_member(indexed_json, plugin, "name"), find_member(indexed_json, plugin, "parameters")
			if parameters then add_all_strings("plugin data", parameters, name_value and get_category(name_value) == "string" and indexed_json.get_string(name_value) or "plugin") end
		end)
	elseif file_name == "System.json" then
		add_fields(1, SYSTEM_FIELDS, "")
	elseif get_category(1) == "array" then
		local role_by_field = DATABASE_FIELDS[file_name] or {}
		for_each_child(1, function(entry, entry_number)
			if get_category(entry) ~= "object" then return end
			-- The engine finds entries by their place in the list, which begins with null.
			local location = ("entry %d"):format(entry_number - 1)
			add_fields(entry, role_by_field, location .. ", ")
			add_event_commands(find_member(indexed_json, entry, "list"), location)
			add_pages(entry, location)
		end)
	else
		-- A map.
		add_string("name", find_member(indexed_json, 1, "displayName"), "displayName")
		add_string("plugin data", find_member(indexed_json, 1, "note"), "note")
		for_each_child(find_member(indexed_json, 1, "events"), function(event, event_number)
			if get_category(event) ~= "object" then return end
			local location = ("event %d"):format(event_number - 1)
			add_string("plugin data", find_member(indexed_json, event, "note"), location .. ", note")
			add_pages(event, location)
		end)
	end
	return { found_texts = found_texts, found_text_places = found_places }
end

-- A change of a string in nested JSON. nested_path: From path_index on, as in RpgMakerTextPlace.
--: NestedStringChange = { changed_nested_path = List(Number), new_nested_text = String }

-- Returns the string with the changes in the JSON that it is.
local function change_nested_json(dependencies, text, path_index, changes, pause)
	--: is(dependencies, indexed_jsons.IndexedJsonFileFormatDependencies); is(text, String); is(path_index, Number); is(changes, List(NestedStringChange)); is(pause, Function({}, {}))
	--: returns(String)
	local first_change = changes[1]
	if first_change and #first_change.changed_nested_path < path_index then return first_change.new_nested_text end
	local indexed_json, error_message = dependencies.parse_indexed_json(text, pause)
	if not indexed_json then error(error_message or "the JSON in a parameter is damaged", 0) end
	local changes_by_value = {} --: is(changes_by_value, Map(Number, List(NestedStringChange)))
	for _, change in ipairs(changes) do
		local value = change.changed_nested_path[path_index] or 0
		local value_changes = changes_by_value[value] or {}
		value_changes[#value_changes + 1] = change
		changes_by_value[value] = value_changes
	end
	local replacements = {} --: is(replacements, List(indexed_jsons.JsonSourceReplacement))
	for value, value_changes in pairs(changes_by_value) do
		local value_start, value_end = indexed_json.get_source_range(value)
		replacements[#replacements + 1] = { replaced_from_byte = value_start, replaced_to_byte = value_end, replacement_source = json.serialize_text(change_nested_json(dependencies, indexed_json.get_string(value), path_index + 1, value_changes, pause)) }
	end
	return indexed_jsons.apply_source_replacements(text, replacements)
end

local function create_replacements(dependencies, indexed_json, places, new_text_by_index, pause)
	--: is(dependencies, indexed_jsons.IndexedJsonFileFormatDependencies); is(indexed_json, indexed_jsons.IndexedJson); is(places, List(RpgMakerTextPlace)); is(new_text_by_index, Map(Number, String)); is(pause, Function({}, {}))
	--: returns(List(indexed_jsons.JsonSourceReplacement))
	local replacements, command_list_changes, nested_changes = {}, {}, {}
	--: is(replacements, List(indexed_jsons.JsonSourceReplacement)); is(command_list_changes, Map(Number, indexed_jsons.JsonContainerChange)); is(nested_changes, Map(Number, List(NestedStringChange)))
	local function replace_string(value, new_text)
		--: is(value, Number); is(new_text, String)
		--: returns()
		local value_start, value_end = indexed_json.get_source_range(value)
		replacements[#replacements + 1] = { replaced_from_byte = value_start, replaced_to_byte = value_end, replacement_source = json.serialize_text(new_text) }
	end
	for index, new_text in pairs(new_text_by_index) do
		local place = places[index]
		if not json.is_utf8(new_text) then error("the text isn't valid UTF-8", 0) end
		local only_value, command_list = place and place.line_values[1], place and place.command_list
		if place and command_list then
			local lines = {} --: is(lines, List(String))
			for line in (new_text .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
			local command_list_change = command_list_changes[command_list] or { inserted_sources = {}, removed_children = {} } --: is(command_list_change, indexed_jsons.JsonContainerChange)
			for line_number, line_value in ipairs(place.line_values) do
				local line = lines[line_number]
				if not line then command_list_change.removed_children[place.line_command_numbers[line_number] or 0] = true
				elseif line ~= indexed_json.get_string(line_value) then replace_string(line_value, line) end
			end
			local added_commands = {} --: is(added_commands, List(String))
			for line_number = #place.line_values + 1, #lines do
				added_commands[#added_commands + 1] = ('{"code":%d,"indent":%d,"parameters":[%s]}'):format(place.new_line_code, place.new_line_indent, json.serialize_text(lines[line_number] or ""))
			end
			if #added_commands > 0 then command_list_change.inserted_sources[place.line_command_numbers[#place.line_command_numbers] or 0] = added_commands end
			command_list_changes[command_list] = command_list_change
		elseif place and only_value and #place.nested_value_path > 0 then
			local value_changes = nested_changes[only_value] or {}
			value_changes[#value_changes + 1] = { changed_nested_path = place.nested_value_path, new_nested_text = new_text }
			nested_changes[only_value] = value_changes
		elseif only_value then
			replace_string(only_value, new_text)
		end
		pause()
	end
	for value, value_changes in pairs(nested_changes) do replace_string(value, change_nested_json(dependencies, indexed_json.get_string(value), 1, value_changes, pause)) end
	for command_list, command_list_change in pairs(command_list_changes) do
		for _, replacement in ipairs(indexed_jsons.create_container_replacements(indexed_json, command_list, command_list_change)) do replacements[#replacements + 1] = replacement end
		pause()
	end
	return replacements
end

-- Returns whether texts are read from a file with this name.
local function is_known_file_name(file_name)
	--: is(file_name, String)
	--: returns(Boolean)
	return DATABASE_FIELDS[file_name] ~= nil or file_name == "System.json" or file_name == "CommonEvents.json" or file_name == "Troops.json" or file_name == "plugins.js" or file_name:find("^Map%d+%.json$") ~= nil
end

function M.create_rpg_maker_text_format(dependencies)
	--: is(dependencies, indexed_jsons.IndexedJsonFileFormatDependencies)
	--: returns(game_texts.GameTextFormat)
	return { text_format_name = "RPG Maker MV and MZ", is_text_file_recognized = function(named_file, callback)
		return named_file.game_file.read_part({ from_byte = 0, byte_count = 4096 }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			local beginning = named_file.game_file_name == "plugins.js" and "%$plugins%s*=" or "^\239?\187?\191?%s*[%[{]"
			callback(results.success(is_known_file_name(named_file.game_file_name) and result.value:find(beginning) ~= nil))
		end)
	end, read_text_file = function(named_file, callback)
		local operation_sequence, file_name = results.create_operation_sequence(), named_file.game_file_name
		if not is_known_file_name(file_name) then return results.deliver_later(dependencies.game_file_event_loop, callback, results.failed("it isn't a file with texts of RPG Maker MV or MZ")) end
		operation_sequence.set_current_operation(files.read_whole_file(named_file.game_file, function(content_result)
			if content_result.discriminator ~= "done" then return callback(content_result) end
			local content, text_file = content_result.value, nil --: is(text_file, Optional(game_texts.GameTextFile))
			operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause)
				-- What is in front of the JSON and behind it: a byte order mark, or the rest of the statement in plugins.js.
				local json_start, json_end = 1, #content
				if file_name == "plugins.js" then
					local _, assignment_end = content:find("%$plugins%s*=%s*")
					local closing_position = content:find("%][^%]]*$")
					if not assignment_end or not closing_position then error("the list of plugins isn't where it's expected", 0) end
					json_start, json_end = assignment_end + 1, closing_position
				elseif content:sub(1, 3) == "\239\187\191" then
					json_start = 4
				end
				local indexed_json, error_message = dependencies.parse_indexed_json(content:sub(json_start, json_end), pause)
				if not indexed_json then error("the file can't be read: " .. (error_message or ""), 0) end
				local root_category = indexed_json.get_json_category(1)
				if root_category ~= "object" and root_category ~= "array" then error("the file has no texts", 0) end
				local found = find_texts(dependencies, file_name, indexed_json, pause)
				text_file = { unread_text_losses = {}, list_game_texts = game_texts.create_game_text_list_function(dependencies.game_file_event_loop, found.found_texts), create_changed_text_content = function(changes, change_callback)
					local new_content = content
					return dependencies.run_computation_in_slices(function(pause_changes)
						if #changes == 0 then return end
						local replacements = create_replacements(dependencies, indexed_json, found.found_text_places, game_texts.index_game_text_changes(#found.found_texts, changes), pause_changes)
						new_content = content:sub(1, json_start - 1) .. indexed_jsons.apply_source_replacements(indexed_json.json_source, replacements) .. content:sub(json_end + 1)
					end, function(result)
						if result.discriminator ~= "done" then return change_callback(result) end
						change_callback(results.success_with_data_losses(new_content, {}))
					end)
				end }
			end, function(result)
				if result.discriminator ~= "done" then return callback(result) end
				callback(text_file and results.success(text_file) or results.failed("the file can't be read"))
			end))
		end))
		return operation_sequence.operation
	end }
end

return M
