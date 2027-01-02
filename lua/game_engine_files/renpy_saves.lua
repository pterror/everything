-- The files in which games made with Ren'Py keep progress: saves (*.save), and the persistent data ("persistent"), which all saves of a game share. Both
-- contain a pickle of Python, of which only the structure is read (game_engine_files.python_pickle), so that no code in it runs.
local compression_codecs = require("game_engine_files.compression_codecs")
local container_formats = require("files.container_formats")
local files = require("files.file")
local game_save = require("game_engine_files.game_save")
local pickled_game_states = require("game_engine_files.pickled_game_state")
local pickled_objects = require("game_engine_files.pickled_objects")
local python_pickle = require("game_engine_files.python_pickle")
local renpy_signatures = require("game_engine_files.renpy_signatures")
local results = require("results")

local M = {}

--: local Operation = results.Operation
--: local folders = require("folders.folder")

-- parse_pickle, encode_pickle_value: game_engine_files.python_pickle.
-- zip_format: Of the files that Ren'Py calls saves.
-- create_replaceable_memory_file(content, on_content_replaced): files.memory_file.
-- security_keys_text: The content of the player's file security_keys.txt, in the folder "tokens" beside the folders with the games' saves, or nil. Its keys make
--   the game accept a changed file as its own. Whoever creates the format has to ask the user for it, as the keys are secret.
-- get_persistent_data_change_time(): The current time, in Unix seconds. For persistent data, which the game keeps in several places and combines by the time of the last change.
--: RenpySaveDependencies = { game_file_event_loop = results.EventLoop, run_computation_in_slices = results.RunInSlices, parse_pickle = python_pickle.ParsePickle, encode_pickle_value = Function({ python_pickle.NewPickleValue }, { String }), zlib_data_codec = compression_codecs.ZlibDataCodec, zip_format = container_formats.ContainerFormat, create_replaceable_memory_file = Function({ String, Function({ String }, {}) }, { files.File }), security_keys_text = Optional(String), get_persistent_data_change_time = Function({}, { Number }) }
--: is_data_type(RenpySaveDependencies)
--: extends(RenpySaveDependencies, pickled_objects.PickledFileFormatDependencies)

-- The variables of a save aren't in one value of the pickle, as loading changes some of them.
local SAVED_VARIABLES_CONTAINER_ID = "variables"

-- The fields that the game combines from all its copies of the persistent data, rather than using the one that was changed last (register_persistent in
-- renpy/persistent.py).
local COMBINED_PERSISTENT_FIELDS = { _seen_ever = true, _seen_images = true, _seen_audio = true, _chosen = true } --: is(COMBINED_PERSISTENT_FIELDS, Set(String))

local function is_same_value(a, b)
	--: is(a, game_save.GameSaveValue); is(b, game_save.GameSaveValue)
	--: returns(Boolean)
	if a.discriminator == "text" then return b.discriminator == "text" and a.save_text == b.save_text end
	if a.discriminator == "bytes" then return b.discriminator == "bytes" and a.save_bytes == b.save_bytes end
	if a.discriminator == "integer" then return b.discriminator == "integer" and a.save_integer_digits == b.save_integer_digits end
	if a.discriminator == "float" then return b.discriminator == "float" and (a.save_float == b.save_float or a.save_float ~= a.save_float and b.save_float ~= b.save_float) end
	if a.discriminator == "boolean" then return b.discriminator == "boolean" and a.save_boolean == b.save_boolean end
	if a.discriminator == "container" then return b.discriminator == "container" and a.child_container_id == b.child_container_id end
	if a.discriminator == "uninterpreted" then return b.discriminator == "uninterpreted" and a.value_description == b.value_description end
	return b.discriminator == "null"
end

-- Returns the container and the index of an entry ID, or nil.
local function parse_entry_id(entry_id)
	--: is(entry_id, String)
	--: returns(Optional(String), Number)
	local container_id, index_digits = entry_id:match("^(%w+):(%d+)$")
	return container_id, tonumber(index_digits) or 0
end

-- The changes of a GameSave as changes of its pickle, and the containers with changed entries. Raises an error for the user if one isn't possible.
local function create_pickle_byte_changes(state, get_container, changes)
	--: is(state, pickled_game_states.PickledGameState); is(get_container, Function({ String }, { Boolean, Optional(Number) })); is(changes, List(game_save.GameSaveChange))
	--: returns(List(python_pickle.PickleByteChange), Set(String))
	local byte_changes, changed_container_ids, changed_entry_ids, inserted_names = {}, {}, {}, {}
	--: is(byte_changes, List(python_pickle.PickleByteChange)); is(changed_container_ids, Set(String)); is(changed_entry_ids, Set(String)); is(inserted_names, Set(String))
	local function find_contents(container_id)
		--: is(container_id, String)
		--: returns(pickled_game_states.PickledContents)
		local is_known, container = get_container(container_id)
		if not is_known then error("the save doesn't contain “" .. container_id .. "”", 0) end
		changed_container_ids[container_id] = true
		return state.get_contents(container)
	end
	local function add_byte_changes(new_byte_changes, error_message)
		--: is(new_byte_changes, Optional(List(python_pickle.PickleByteChange))); is(error_message, Optional(String))
		--: returns()
		if not new_byte_changes then error(error_message or "the change isn't possible", 0) end
		for _, byte_change in ipairs(new_byte_changes) do byte_changes[#byte_changes + 1] = byte_change end
	end
	local function claim_entry(entry_id)
		--: is(entry_id, String)
		--: returns()
		if changed_entry_ids[entry_id] then error("there are two changes of the same entry", 0) end
		changed_entry_ids[entry_id] = true
	end
	for _, change in ipairs(changes) do
		if change.discriminator == "replace value" then
			claim_entry(change.changed_entry_id)
			local container_id, index = parse_entry_id(change.changed_entry_id)
			local error_message = game_save.find_new_save_value_error(change.replacement_value)
			if error_message then error(error_message, 0) end
			add_byte_changes(state.create_replacement_changes(find_contents(container_id or ""), index, change.replacement_value))
		elseif change.discriminator == "remove entry" then
			claim_entry(change.removed_entry_id)
			local container_id, index = parse_entry_id(change.removed_entry_id)
			add_byte_changes(state.create_removal_changes(find_contents(container_id or ""), index))
		else
			local preceding_index = 0
			if change.preceding_entry_id then
				local container_id, index = parse_entry_id(change.preceding_entry_id)
				if container_id ~= change.receiving_container_id then error("the preceding entry is in another container", 0) end
				preceding_index = index
			end
			local error_message = game_save.find_new_save_value_error(change.inserted_value)
			local name = change.inserted_entry_name
			if name then
				if inserted_names[change.receiving_container_id .. ":" .. name] then error_message = "there are two new entries with the same name" end
				inserted_names[change.receiving_container_id .. ":" .. name] = true
				error_message = error_message or game_save.find_new_save_value_error({ discriminator = "text", new_save_text = name })
			end
			if error_message then error(error_message, 0) end
			add_byte_changes(state.create_insertion_changes(find_contents(change.receiving_container_id), preceding_index, name, change.inserted_value))
		end
	end
	return byte_changes, changed_container_ids
end

-- get_container(container_id): Returns whether it exists, and its value, or nil for the variables of a save.
local function create_entry_list_function(dependencies, state, get_container)
	--: is(dependencies, RenpySaveDependencies); is(state, pickled_game_states.PickledGameState); is(get_container, Function({ String }, { Boolean, Optional(Number) }))
	--: returns(Function({ String, results.ResultCallback(results.ListPage(game_save.GameSaveEntry)) }, { Operation }))
	return function(container_id, callback)
		local function list_page(first_index, saved_values, page_callback)
			--: is(first_index, Number); is(saved_values, Map(String, game_save.GameSaveValue)); is(page_callback, results.ResultCallback(results.ListPage(game_save.GameSaveEntry)))
			--: returns(Operation)
			local entries, has_more = {}, false --: is(entries, List(game_save.GameSaveEntry))
			return dependencies.run_computation_in_slices(function(pause)
				local is_known, container = get_container(container_id)
				if not is_known then error("the save doesn't contain “" .. container_id .. "”", 0) end
				local contents = state.get_contents(container)
				pause()
				if first_index == 1 and state.is_reset_by_loading(container) then
					for index, entry in ipairs(state.get_saved_contents(container).pickled_entries) do
						if entry.pickled_entry_name then saved_values[entry.pickled_entry_name] = state.create_game_save_value_of_use(entry.value_use_number) end
						if index % 256 == 0 then pause() end
					end
				end
				for index = first_index, math.min(#contents.pickled_entries, first_index + game_save.MAX_SAVE_ENTRIES_PER_PAGE - 1) do
					local entry = contents.pickled_entries[index]
					if entry then
						local value = state.create_game_save_value_of_use(entry.value_use_number)
						local saved_value = entry.pickled_entry_name and saved_values[entry.pickled_entry_name] or nil
						entries[#entries + 1] = { save_entry_id = ("%s:%d"):format(container_id, index), save_entry_name = entry.pickled_entry_name, save_entry_value = value,
							value_at_time_of_saving = saved_value and not is_same_value(saved_value, value) and saved_value or nil, is_value_replaceable = entry.is_pickled_entry_replaceable, is_entry_removable = entry.is_pickled_entry_removable }
					end
					if index % 64 == 0 then pause() end
				end
				has_more = #contents.pickled_entries >= first_index + game_save.MAX_SAVE_ENTRIES_PER_PAGE
			end, function(result)
				if result.discriminator ~= "done" then return page_callback(result) end
				page_callback(results.success_with_list_page(entries, has_more and function(next_page_callback) return list_page(first_index + game_save.MAX_SAVE_ENTRIES_PER_PAGE, saved_values, next_page_callback) end or nil, nil))
			end)
		end
		return list_page(1, {}, callback)
	end
end

local function create_data_loss(lost_item_description, reason)
	--: is(lost_item_description, String); is(reason, String)
	--: returns(results.DataLoss)
	return { recognized_cause = nil, lost_item_description = lost_item_description, identifying_content = nil, reason = reason, changes_missing_since_unix_seconds = nil }
end

-- Runs a calculation that returns a value, or raises an error for the user.
local function calculate_in_slices(dependencies, calculate, callback)
	--: is(dependencies, RenpySaveDependencies); is(calculate, Function({ Function({}, {}) }, { T })); is(callback, results.ResultCallback(T))
	--: returns(Operation)
	local success = nil --: is(success, Optional(results.Success(T)))
	return dependencies.run_computation_in_slices(function(pause) success = results.success(calculate(pause)) end, function(result)
		if result.discriminator ~= "done" then return callback(result) end
		callback(success or results.failed("nothing was calculated"))
	end)
end

-- Saves ------------------------------------------------------------------------------------------

-- Calls back with the folder that a save is as a ZIP archive.
local function read_zip_folder(dependencies, zip_file, callback)
	--: is(dependencies, RenpySaveDependencies); is(zip_file, files.File); is(callback, results.ResultCallback(folders.Folder))
	--: returns(Operation)
	return dependencies.zip_format.read_inner_content(zip_file, function(result)
		if result.discriminator ~= "done" then return callback(result) end
		if result.value.discriminator ~= "folder" then return callback(results.failed("it isn't an archive with files")) end
		callback(results.success(result.value.folder))
	end)
end
local function read_zip_member(operation_sequence, folder, member_name, callback)
	--: is(operation_sequence, results.OperationSequence); is(folder, folders.Folder); is(member_name, String); is(callback, results.ResultCallback(Optional(String)))
	--: returns()
	operation_sequence.set_current_operation(folder.find_entry_by_name(member_name, function(entry_result)
		if entry_result.discriminator ~= "done" then return callback(entry_result) end
		local entry = entry_result.value
		if not entry or entry.discriminator ~= "file" then return callback(results.success(nil)) end
		operation_sequence.set_current_operation(files.read_whole_file(entry.file, function(content_result)
			if content_result.discriminator ~= "done" then return callback(content_result) end
			callback(results.success(content_result.value))
		end))
	end))
end
-- Replaces a member, or adds it.
local function write_zip_member(operation_sequence, folder, member_name, member_content, callback)
	--: is(operation_sequence, results.OperationSequence); is(folder, folders.Folder); is(member_name, String); is(member_content, String); is(callback, results.ResultCallback(results.NoValue))
	--: returns()
	local function finish(result)
		--: is(finish, results.ResultCallback(files.File))
		if result.discriminator ~= "done" then return callback(result) end
		callback(results.success_without_value)
	end
	operation_sequence.set_current_operation(folder.find_entry_by_name(member_name, function(entry_result)
		if entry_result.discriminator ~= "done" then return callback(entry_result) end
		local entry = entry_result.value
		local replace, add_file = entry and entry.discriminator == "file" and entry.file.replace, folder.add_file
		if replace then return operation_sequence.set_current_operation(replace(member_content, finish)) end
		if entry or not add_file then return callback(results.failed("“" .. member_name .. "” in the save can't be changed")) end
		operation_sequence.set_current_operation(add_file({ name = member_name, content = member_content }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			callback(results.success_without_value)
		end))
	end))
end

--: ParsedRenpySave = { save_pickle = python_pickle.ParsedPickle, save_state = pickled_game_states.PickledGameState }
local function create_save(dependencies, content, parsed_save, signatures)
	--: is(dependencies, RenpySaveDependencies); is(content, String); is(parsed_save, ParsedRenpySave); is(signatures, Optional(String))
	--: returns(game_save.GameSave)
	local pickle, state = parsed_save.save_pickle, parsed_save.save_state
	local function get_container(container_id)
		--: is(container_id, String)
		--: returns(Boolean, Optional(Number))
		if container_id == SAVED_VARIABLES_CONTAINER_ID then return true, nil end
		local value = container_id:find("^%d+$") and #container_id < 16 and tonumber(container_id) or 0
		return value >= 1 and value <= pickle.pickle_value_count, value
	end
	local reading_data_losses = {} --: is(reading_data_losses, List(results.DataLoss))
	if not state.is_rollback_understood then
		reading_data_losses[1] = create_data_loss("which values the game resets when it loads the save", "the save's log of earlier values has a structure that isn't known, so a changed value can be lost when the game loads the save")
	end
	return { root_container_id = SAVED_VARIABLES_CONTAINER_ID, reading_data_losses = reading_data_losses, list_save_entries = create_entry_list_function(dependencies, state, get_container), create_changed_content = function(changes, callback)
		local operation_sequence = results.create_operation_sequence()
		local security_keys_text = dependencies.security_keys_text
		if #changes == 0 then
			local no_data_losses = {} --: is(no_data_losses, List(results.DataLoss))
			return results.deliver_later(dependencies.game_file_event_loop, callback, results.success_with_data_losses(content, no_data_losses))
		end
		operation_sequence.set_current_operation(calculate_in_slices(dependencies, function(pause)
			local byte_changes = create_pickle_byte_changes(state, get_container, changes)
			pause()
			local new_pickle = python_pickle.apply_byte_changes(pickle, byte_changes)
			pause()
			return { new_pickle = new_pickle, new_signatures = security_keys_text and renpy_signatures.create_renpy_signatures(security_keys_text, new_pickle, pause) or nil }
		end, function(calculated)
			if calculated.discriminator ~= "done" then return callback(calculated) end
			local new_content = content
			local zip_file = dependencies.create_replaceable_memory_file(content, function(replaced_content) new_content = replaced_content end)
			operation_sequence.set_current_operation(read_zip_folder(dependencies, zip_file, function(folder_result)
				if folder_result.discriminator ~= "done" then return callback(folder_result) end
				write_zip_member(operation_sequence, folder_result.value, "log", calculated.value.new_pickle, function(log_result)
					if log_result.discriminator ~= "done" then return callback(log_result) end
					local data_losses, new_signatures = {}, calculated.value.new_signatures
					--: is(data_losses, List(results.DataLoss))
					-- A signature that isn't correct is worse than none: the game refuses the save even if the player wants to load it.
					if not new_signatures and signatures and signatures ~= "" then
						new_signatures = ""
						data_losses[1] = create_data_loss("the signature of the save", "without the keys in Ren'Py's file security_keys.txt, the save can't be signed, so the game asks whether to load it")
					end
					if not new_signatures then return callback(results.success_with_data_losses(new_content, data_losses)) end
					write_zip_member(operation_sequence, folder_result.value, "signatures", new_signatures, function(signatures_result)
						if signatures_result.discriminator ~= "done" then return callback(signatures_result) end
						callback(results.success_with_data_losses(new_content, data_losses))
					end)
				end)
			end))
		end))
		return operation_sequence.operation
	end }
end

local function parse_save_pickle(dependencies, pickle_bytes, pause)
	--: is(dependencies, RenpySaveDependencies); is(pickle_bytes, String); is(pause, Function({}, {}))
	--: returns(ParsedRenpySave)
	local pickle, error_message = dependencies.parse_pickle(pickle_bytes, pause)
	if not pickle then error("the save can't be read: " .. (error_message or ""), 0) end
	-- renpy/loadsave.py: dump((roots, log)).
	local roots_use_number = pickle.find_first_use(pickle.root_use.pickle_value)
	local log_use_number = roots_use_number and pickle.find_next_use(roots_use_number)
	local variables, rollback_log = roots_use_number and pickle.get_use(roots_use_number).pickle_value, log_use_number and pickle.get_use(log_use_number).pickle_value
	if pickle.get_category(pickle.root_use.pickle_value) ~= "tuple" or not variables or not rollback_log or pickle.get_category(variables) ~= "dictionary" or not (pickle.find_class_name(rollback_log) or ""):find("RollbackLog$") then error("it isn't a save of Ren'Py", 0) end
	return { save_pickle = pickle, save_state = pickled_game_states.create_pickled_game_state(pickle, variables, rollback_log, dependencies.encode_pickle_value, pause) }
end

function M.create_renpy_save_format(dependencies)
	--: is(dependencies, RenpySaveDependencies)
	--: returns(game_save.GameSaveFormat)
	return { save_format_name = "Ren'Py save", is_save_recognized = function(file, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(dependencies.zip_format.is_recognized(file, function(zip_result)
			if zip_result.discriminator ~= "done" or not zip_result.value then return callback(zip_result) end
			operation_sequence.set_current_operation(read_zip_folder(dependencies, file, function(folder_result)
				if folder_result.discriminator == "failed" then return callback(results.success(false)) end
				if folder_result.discriminator ~= "done" then return callback(folder_result) end
				operation_sequence.set_current_operation(folder_result.value.find_entry_by_name("log", function(log_result)
					if log_result.discriminator ~= "done" then return callback(log_result) end
					if not log_result.value then return callback(results.success(false)) end
					operation_sequence.set_current_operation(folder_result.value.find_entry_by_name("extra_info", function(result)
						if result.discriminator ~= "done" then return callback(result) end
						callback(results.success(result.value ~= nil))
					end))
				end))
			end))
		end))
		return operation_sequence.operation
	end, read_save = function(file, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(files.read_whole_file(file, function(content_result)
			if content_result.discriminator ~= "done" then return callback(content_result) end
			local content = content_result.value
			operation_sequence.set_current_operation(read_zip_folder(dependencies, dependencies.create_replaceable_memory_file(content, function(_) end), function(folder_result)
				if folder_result.discriminator ~= "done" then return callback(folder_result) end
				read_zip_member(operation_sequence, folder_result.value, "log", function(log_result)
					if log_result.discriminator ~= "done" then return callback(log_result) end
					local pickle_bytes = log_result.value
					if not pickle_bytes then return callback(results.failed("it isn't a save of Ren'Py")) end
					read_zip_member(operation_sequence, folder_result.value, "signatures", function(signatures_result)
						if signatures_result.discriminator ~= "done" then return callback(signatures_result) end
						operation_sequence.set_current_operation(calculate_in_slices(dependencies, function(pause) return create_save(dependencies, content, parse_save_pickle(dependencies, pickle_bytes, pause), signatures_result.value) end, callback))
					end)
				end)
			end))
		end))
		return operation_sequence.operation
	end }
end

-- Persistent data --------------------------------------------------------------------------------

-- Returns the names of the fields of the root object from which one of these containers can be reached.
local function find_fields_with_containers(pickle, state, root, changed_container_ids, pause)
	--: is(pickle, python_pickle.ParsedPickle); is(state, pickled_game_states.PickledGameState); is(root, Number); is(changed_container_ids, Set(String)); is(pause, Function({}, {}))
	--: returns(List(String))
	-- user_lists: By value, the values that use it.
	local is_reaching, user_lists, values_to_visit = {}, {}, {} --: is(is_reaching, Set(Number)); is(user_lists, Map(Number, List(Number))); is(values_to_visit, List(Number))
	local function add_user(value, user)
		--: is(value, Number); is(user, Number)
		--: returns()
		local users = user_lists[value]
		if users then users[#users + 1] = user return end
		user_lists[value] = { user }
	end
	for value = 1, pickle.pickle_value_count do
		local use_number = value ~= root and pickle.find_first_use(value) or nil
		while use_number do
			add_user(pickle.get_use(use_number).pickle_value, value)
			use_number = pickle.find_next_use(use_number)
		end
		if value % 1024 == 0 then pause() end
	end
	for container_id in pairs(changed_container_ids) do
		local container = tonumber(container_id)
		if container and container ~= root then
			values_to_visit[#values_to_visit + 1] = container
			is_reaching[container] = true
		end
	end
	while #values_to_visit > 0 do
		local value = table.remove(values_to_visit) or 0
		for _, user in ipairs(user_lists[value] or {}) do
			if not is_reaching[user] then
				is_reaching[user] = true
				values_to_visit[#values_to_visit + 1] = user
			end
		end
		if #values_to_visit % 1024 == 0 then pause() end
	end
	local names = {} --: is(names, List(String))
	for _, entry in ipairs(state.get_contents(root).pickled_entries) do
		if entry.pickled_entry_name and is_reaching[pickle.get_use(entry.value_use_number).pickle_value] then names[#names + 1] = entry.pickled_entry_name end
	end
	return names
end

-- Persistent._changed: By field, the time of its last change. Of several copies of the persistent data, the game uses each field from the one in which it was
-- changed last.
local function create_change_time_changes(pickle, state, root, changed_field_names, unix_seconds)
	--: is(pickle, python_pickle.ParsedPickle); is(state, pickled_game_states.PickledGameState); is(root, Number); is(changed_field_names, Set(String)); is(unix_seconds, Number)
	--: returns(List(python_pickle.PickleByteChange))
	local byte_changes, change_times = {}, nil --: is(byte_changes, List(python_pickle.PickleByteChange)); is(change_times, Optional(Number))
	for _, entry in ipairs(state.get_contents(root).pickled_entries) do if entry.pickled_entry_name == "_changed" then change_times = pickle.get_use(entry.value_use_number).pickle_value end end
	if not change_times or pickle.get_category(change_times) == "none" then return byte_changes end
	local contents, time_value = state.get_contents(change_times), { discriminator = "float", new_save_float = unix_seconds }
	--: is(time_value, game_save.NewGameSaveValue)
	local index_by_name, sorted_names = {}, {} --: is(index_by_name, Map(String, Number)); is(sorted_names, List(String))
	for index, entry in ipairs(contents.pickled_entries) do if entry.pickled_entry_name then index_by_name[entry.pickled_entry_name] = index end end
	for name in pairs(changed_field_names) do sorted_names[#sorted_names + 1] = name end
	table.sort(sorted_names)
	for _, name in ipairs(sorted_names) do
		local index, new_changes = index_by_name[name], nil --: is(new_changes, Optional(List(python_pickle.PickleByteChange)))
		if index then new_changes = state.create_replacement_changes(contents, index, time_value)
		else new_changes = state.create_insertion_changes(contents, #contents.pickled_entries, name, time_value) end
		for _, byte_change in ipairs(new_changes or {}) do byte_changes[#byte_changes + 1] = byte_change end
	end
	return byte_changes
end

local function create_persistent_data_save(dependencies, content, pickle, state, signatures)
	--: is(dependencies, RenpySaveDependencies); is(content, String); is(pickle, python_pickle.ParsedPickle); is(state, pickled_game_states.PickledGameState); is(signatures, String)
	--: returns(game_save.GameSave)
	local root = pickle.root_use.pickle_value
	local function get_container(container_id)
		--: is(container_id, String)
		--: returns(Boolean, Optional(Number))
		local value = container_id:find("^%d+$") and #container_id < 16 and tonumber(container_id) or 0
		return value >= 1 and value <= pickle.pickle_value_count, value
	end
	local codec, root_container_id = dependencies.zlib_data_codec, ("%d"):format(root)
	return { root_container_id = root_container_id, reading_data_losses = {}, list_save_entries = create_entry_list_function(dependencies, state, get_container), create_changed_content = function(changes, callback)
		local data_losses, security_keys_text = {}, dependencies.security_keys_text --: is(data_losses, List(results.DataLoss))
		if #changes == 0 then return results.deliver_later(dependencies.game_file_event_loop, callback, results.success_with_data_losses(content, data_losses)) end
		return calculate_in_slices(dependencies, function(pause)
			local byte_changes, changed_container_ids = create_pickle_byte_changes(state, get_container, changes)
			local changed_field_names = {} --: is(changed_field_names, Set(String))
			for _, name in ipairs(find_fields_with_containers(pickle, state, root, changed_container_ids, pause)) do changed_field_names[name] = true end
			local has_removed_entry = false
			for _, change in ipairs(changes) do
				if change.discriminator == "insert entry" then
					if change.receiving_container_id == root_container_id and change.inserted_entry_name then changed_field_names[change.inserted_entry_name] = true end
				else
					local entry_id = change.discriminator == "remove entry" and change.removed_entry_id or change.discriminator == "replace value" and change.changed_entry_id or ""
					has_removed_entry = has_removed_entry or change.discriminator == "remove entry"
					local container_id, index = parse_entry_id(entry_id)
					local entry = container_id == root_container_id and state.get_contents(root).pickled_entries[index] or nil
					if entry and entry.pickled_entry_name then changed_field_names[entry.pickled_entry_name] = true end
				end
			end
			-- The user can also change the times themselves.
			if not changed_field_names._changed then for _, byte_change in ipairs(create_change_time_changes(pickle, state, root, changed_field_names, dependencies.get_persistent_data_change_time())) do byte_changes[#byte_changes + 1] = byte_change end end
			for name in pairs(changed_field_names) do
				if COMBINED_PERSISTENT_FIELDS[name] and has_removed_entry and #data_losses == 0 then
					data_losses[1] = create_data_loss("what was removed from the list of what the player has seen or chosen", "the game adds it again from its other copies of the persistent data, if there are any")
				end
			end
			local new_pickle = python_pickle.apply_byte_changes(pickle, byte_changes)
			pause()
			local new_signatures = security_keys_text and renpy_signatures.create_renpy_signatures(security_keys_text, new_pickle, pause) or ""
			if new_signatures == "" and signatures ~= "" then error("the game only loads persistent data that is signed, and for that, the keys in Ren'Py's file security_keys.txt are needed", 0) end
			return results.success_with_data_losses(codec.compress_zlib_data(new_pickle, pause) .. new_signatures, data_losses).value
		end, callback)
	end }
end

function M.create_renpy_persistent_data_format(dependencies)
	--: is(dependencies, RenpySaveDependencies)
	--: returns(game_save.GameSaveFormat)
	return { save_format_name = "Ren'Py persistent data", is_save_recognized = function(file, callback)
		return file.read_part({ from_byte = 0, byte_count = 65536 }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			-- The name of the class is at the beginning.
			local beginning = ""
			local is_decoded = pcall(function() beginning = dependencies.zlib_data_codec.decompress_zlib_data_beginning(result.value, 256) end)
			callback(results.success(is_decoded and beginning:sub(1, 1) == "\128" and beginning:find("renpy.persistent", 1, true) ~= nil and beginning:find("Persistent", 1, true) ~= nil))
		end)
	end, read_save = function(file, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(files.read_whole_file(file, function(content_result)
			if content_result.discriminator ~= "done" then return callback(content_result) end
			local content = content_result.value
			operation_sequence.set_current_operation(calculate_in_slices(dependencies, function(pause)
				local compressed_pickle, signatures = renpy_signatures.split_off_signatures(content)
				local pickle_bytes = dependencies.zlib_data_codec.decompress_zlib_data(compressed_pickle, files.MAX_BYTES_AT_ONCE, pause)
				local pickle, error_message = dependencies.parse_pickle(pickle_bytes, pause)
				if not pickle then error("the persistent data can't be read: " .. (error_message or ""), 0) end
				local root = pickle.root_use.pickle_value
				if not (pickle.find_class_name(root) or ""):find("Persistent$") then error("it isn't persistent data of Ren'Py", 0) end
				return create_persistent_data_save(dependencies, content, pickle, pickled_game_states.create_pickled_game_state(pickle, root, nil, dependencies.encode_pickle_value, pause), signatures)
			end, callback))
		end))
		return operation_sequence.operation
	end }
end

return M
