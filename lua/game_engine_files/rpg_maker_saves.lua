-- The saves of games made with RPG Maker MV (*.rpgsave) and MZ (*.rmmzsave), including the files with the settings and with the list of saves. They are JSON in
-- which the class JsonEx of the engine stores more than JSON has, compressed in a way of each version.
--
-- JsonEx (MV: rpg_core.js, https://github.com/rpgtkoolmv/corescript) adds these members to objects. All are only for loading:
--   "@": The name of the object's class.
--   "@c": A number of the object, in later versions of MV. Another place that has the same object is {"@r": that number}.
--   "@a": In later versions of MV, an array in an object is {"@c": its number, "@a": the array}.
local compression_codecs = require("game_engine_files.compression_codecs")
local files = require("files.file")
local game_save = require("game_engine_files.game_save")
local indexed_jsons = require("game_engine_files.indexed_json")
local json = require("web.json")
local results = require("results")

local M = {}

--: local Operation = results.Operation

-- JavaScript has no other numbers, and rounds larger integers.
local MAX_EXACT_INTEGER = 2 ^ 53 - 1
local RECOGNIZED_BEGINNING_BYTES = 65536

-- decode_save_json(content, pause), encode_save_json(json_source, pause): Raise an error for the user if it doesn't work.
-- decode_save_json_beginning(content_beginning): Returns at least the first byte of the JSON, or raises an error.
--: RpgMakerSaveEncoding = { decode_save_json = Function({ String, Function({}, {}) }, { String }), encode_save_json = Function({ String, Function({}, {}) }, { String }), decode_save_json_beginning = Function({ String }, { String }) }

-- entry_children: The values of the entries, by their number. entry_child_numbers: Which child of the array or object each is.
--: SavedContainerEntries = { entry_children = List(Number), entry_child_numbers = List(Number) }

local function create_save(dependencies, encoding, content, indexed_json, pause)
	--: is(dependencies, indexed_jsons.IndexedJsonFileFormatDependencies); is(encoding, RpgMakerSaveEncoding); is(content, String); is(indexed_json, indexed_jsons.IndexedJson); is(pause, Function({}, {}))
	--: returns(game_save.GameSave)
	local find_member = indexed_jsons.find_member
	-- object_by_number: By "@c", the object, or the array in it. reference_numbers: By the value that refers to an object, the "@c" of that.
	local object_by_number, reference_numbers = {}, {} --: is(object_by_number, Map(String, Number)); is(reference_numbers, Map(Number, String))
	for value = 1, indexed_json.json_value_count do
		local name = indexed_json.get_json_category(value) == "number" and indexed_json.find_member_name(value) or nil
		local object = name and indexed_json.find_parent(value)
		if object and name == "@c" then object_by_number[indexed_json.get_source(value)] = find_member(indexed_json, object, "@a") or object
		elseif object and name == "@r" then reference_numbers[object] = indexed_json.get_source(value) end
		if value % 1024 == 0 then pause() end
	end

	-- Returns what the game has in place of this value, which is another one for references and arrays in objects.
	local function resolve_value(value)
		--: is(value, Number)
		--: returns(Number)
		if indexed_json.get_json_category(value) ~= "object" then return value end
		local reference_number = reference_numbers[value]
		if reference_number then return object_by_number[reference_number] or value end
		if not find_member(indexed_json, value, "@c") then return value end
		local array = find_member(indexed_json, value, "@a")
		return array and indexed_json.get_json_category(array) == "array" and array or value
	end

	local entries_by_container = {} --: is(entries_by_container, Map(Number, SavedContainerEntries))
	local function get_entries(container)
		--: is(container, Number)
		--: returns(SavedContainerEntries)
		local known_entries = entries_by_container[container]
		if known_entries then return known_entries end
		local entry_children, entry_child_numbers, child_number, child = {}, {}, 0, indexed_json.find_first_child(container)
		--: is(entry_children, List(Number)); is(entry_child_numbers, List(Number))
		local is_object = indexed_json.get_json_category(container) == "object"
		while child do
			child_number = child_number + 1
			local name = is_object and indexed_json.find_member_name(child)
			if name ~= "@" and name ~= "@c" then entry_children[#entry_children + 1], entry_child_numbers[#entry_child_numbers + 1] = child, child_number end
			child = indexed_json.find_next_sibling(child)
		end
		local entries = { entry_children = entry_children, entry_child_numbers = entry_child_numbers } --: is(entries, SavedContainerEntries)
		entries_by_container[container] = entries
		return entries
	end
	local function find_container(container_id)
		--: is(container_id, String)
		--: returns(Number)
		local container = container_id:find("^%d+$") and #container_id < 16 and tonumber(container_id) or 0
		local category = container >= 1 and container <= indexed_json.json_value_count and indexed_json.get_json_category(container) or "null"
		if category ~= "object" and category ~= "array" then error("the save doesn't contain “" .. container_id .. "”", 0) end
		return container
	end

	local function create_value(value)
		--: is(value, Number)
		--: returns(game_save.GameSaveValue)
		local resolved_value = resolve_value(value)
		local category = indexed_json.get_json_category(resolved_value)
		if category == "string" then return { discriminator = "text", save_text = indexed_json.get_string(resolved_value) } end
		if category == "number" then
			local source = indexed_json.get_source(resolved_value)
			if source:find("^%-?%d+$") and #source <= game_save.MAX_INTEGER_DIGITS then return { discriminator = "integer", save_integer_digits = source } end
			return { discriminator = "float", save_float = tonumber(source) or 0 }
		end
		if category == "boolean" then return { discriminator = "boolean", save_boolean = indexed_json.get_source(resolved_value) == "true" } end
		if category == "null" then return { discriminator = "null" } end
		local class_value = find_member(indexed_json, resolved_value, "@")
		local class_name = class_value and indexed_json.get_json_category(class_value) == "string" and indexed_json.get_string(class_value) or nil
		return { discriminator = "container", child_container_id = ("%d"):format(resolved_value), container_category = category == "array" and "sequence" or class_name and "object" or "mapping", container_class_name = class_name,
			child_entry_count = #get_entries(resolved_value).entry_children }
	end

	local function encode_new_value(new_value)
		--: is(new_value, game_save.NewGameSaveValue)
		--: returns(String)
		local error_message = game_save.find_new_save_value_error(new_value)
		if error_message then error(error_message, 0) end
		if new_value.discriminator == "text" then return json.serialize_text(new_value.new_save_text) end
		if new_value.discriminator == "integer" then
			local integer = tonumber(new_value.new_save_integer_digits) or 0
			if math.abs(integer) > MAX_EXACT_INTEGER then error(("the game can only store integers up to %.0f exactly"):format(MAX_EXACT_INTEGER), 0) end
			return ("%.0f"):format(integer)
		end
		if new_value.discriminator == "float" then return json.serialize_number(new_value.new_save_float) end
		if new_value.discriminator == "boolean" then return new_value.new_save_boolean and "true" or "false" end
		return "null"
	end

	-- Raises an error if another place refers to this value or something in it, as that place would be empty without it.
	local function check_references(value)
		--: is(value, Number)
		--: returns()
		local _, value_end = indexed_json.get_source_range(value)
		local own_numbers, has_numbers, last_value = {}, false, value --: is(own_numbers, Set(String))
		while last_value <= indexed_json.json_value_count and indexed_json.get_source_range(last_value) < value_end do
			if indexed_json.find_member_name(last_value) == "@c" then own_numbers[indexed_json.get_source(last_value)], has_numbers = true, true end
			last_value = last_value + 1
		end
		if not has_numbers then return end
		for referring_value, number in pairs(reference_numbers) do
			if own_numbers[number] and (referring_value < value or referring_value >= last_value) then error("the value can't be removed, as another place in the save refers to it or to something in it", 0) end
		end
	end

	local function create_replacements(changes, pause_changes)
		--: is(changes, List(game_save.GameSaveChange)); is(pause_changes, Function({}, {}))
		--: returns(List(indexed_jsons.JsonSourceReplacement))
		local replacements, changed_entry_ids, container_changes, inserted_names = {}, {}, {}, {}
		--: is(replacements, List(indexed_jsons.JsonSourceReplacement)); is(changed_entry_ids, Set(String)); is(container_changes, Map(Number, indexed_jsons.JsonContainerChange)); is(inserted_names, Set(String))
		-- Returns the container and the number of the entry.
		local function find_entry(entry_id)
			--: is(entry_id, String)
			--: returns(Number, Number)
			local container_id, entry_digits = entry_id:match("^(%d+):(%d+)$")
			local container, entry_number = find_container(container_id or ""), tonumber(entry_digits) or 0
			if not get_entries(container).entry_children[entry_number] then error("the save doesn't contain “" .. entry_id .. "”", 0) end
			return container, entry_number
		end
		local function claim_entry(entry_id)
			--: is(entry_id, String)
			--: returns()
			if changed_entry_ids[entry_id] then error("there are two changes of the same entry", 0) end
			changed_entry_ids[entry_id] = true
		end
		local function get_container_change(container)
			--: is(container, Number)
			--: returns(indexed_jsons.JsonContainerChange)
			local container_change = container_changes[container]
			if not container_change then
				container_change = { inserted_sources = {}, removed_children = {} } --: is(container_change, indexed_jsons.JsonContainerChange)
				container_changes[container] = container_change
			end
			return container_change
		end
		for _, change in ipairs(changes) do
			if change.discriminator == "replace value" then
				claim_entry(change.changed_entry_id)
				local container, entry_number = find_entry(change.changed_entry_id)
				local value = get_entries(container).entry_children[entry_number] or 0
				check_references(value)
				local value_start, value_end = indexed_json.get_source_range(value)
				replacements[#replacements + 1] = { replaced_from_byte = value_start, replaced_to_byte = value_end, replacement_source = encode_new_value(change.replacement_value) }
			elseif change.discriminator == "remove entry" then
				claim_entry(change.removed_entry_id)
				local container, entry_number = find_entry(change.removed_entry_id)
				local entries = get_entries(container)
				check_references(entries.entry_children[entry_number] or 0)
				get_container_change(container).removed_children[entries.entry_child_numbers[entry_number] or 0] = true
			else
				local container, name = find_container(change.receiving_container_id), change.inserted_entry_name
				local entries, entry_number = get_entries(container), 0
				if change.preceding_entry_id then
					local preceding_container, preceding_entry_number = find_entry(change.preceding_entry_id)
					if preceding_container ~= container then error("the preceding entry is in another container", 0) end
					entry_number = preceding_entry_number
				end
				local is_object, source = indexed_json.get_json_category(container) == "object", encode_new_value(change.inserted_value)
				if is_object ~= (name ~= nil) then error(is_object and "the new entry needs a name" or "entries have no names there", 0) end
				if name then
					local name_key = ("%d:"):format(container) .. name
					if name:sub(1, 1) == "@" or not json.is_utf8(name) then error("the name isn't possible in a save", 0) end
					if find_member(indexed_json, container, name) or inserted_names[name_key] then error("there is already an entry with this name", 0) end
					inserted_names[name_key] = true
					source = json.serialize_text(name) .. ":" .. source
				end
				-- Of an object, the members of JsonEx can be in front of the first entry.
				local preceding_child_number = entries.entry_child_numbers[entry_number] or (entries.entry_child_numbers[1] or indexed_json.count_children(container) + 1) - 1
				local inserted_sources = get_container_change(container).inserted_sources
				local sources = inserted_sources[preceding_child_number] or {}
				sources[#sources + 1] = source
				inserted_sources[preceding_child_number] = sources
			end
			pause_changes()
		end
		for container, container_change in pairs(container_changes) do
			for _, replacement in ipairs(indexed_jsons.create_container_replacements(indexed_json, container, container_change)) do replacements[#replacements + 1] = replacement end
			pause_changes()
		end
		return replacements
	end

	return { root_container_id = "1", reading_data_losses = {}, list_save_entries = function(container_id, callback)
		local function list_page(first_index, page_callback)
			--: is(first_index, Number); is(page_callback, results.ResultCallback(results.ListPage(game_save.GameSaveEntry)))
			--: returns(Operation)
			local entries, has_more = {}, false --: is(entries, List(game_save.GameSaveEntry))
			return dependencies.run_computation_in_slices(function(pause_listing)
				local container = find_container(container_id)
				local entry_children = get_entries(container).entry_children
				for index = first_index, math.min(#entry_children, first_index + game_save.MAX_SAVE_ENTRIES_PER_PAGE - 1) do
					local value = entry_children[index] or 0
					entries[#entries + 1] = { save_entry_id = ("%d:%d"):format(container, index), save_entry_name = indexed_json.find_member_name(value), save_entry_value = create_value(value), value_at_time_of_saving = nil, is_value_replaceable = true, is_entry_removable = true }
					if index % 32 == 0 then pause_listing() end
				end
				has_more = #entry_children >= first_index + game_save.MAX_SAVE_ENTRIES_PER_PAGE
			end, function(result)
				if result.discriminator ~= "done" then return page_callback(result) end
				page_callback(results.success_with_list_page(entries, has_more and function(next_page_callback) return list_page(first_index + game_save.MAX_SAVE_ENTRIES_PER_PAGE, next_page_callback) end or nil, nil))
			end)
		end
		return list_page(1, callback)
	end, create_changed_content = function(changes, callback)
		local new_content = content
		return dependencies.run_computation_in_slices(function(pause_changes)
			if #changes == 0 then return end
			new_content = encoding.encode_save_json(indexed_jsons.apply_source_replacements(indexed_json.json_source, create_replacements(changes, pause_changes)), pause_changes)
		end, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			callback(results.success_with_data_losses(new_content, {}))
		end)
	end }
end

local function create_save_format(dependencies, save_format_name, encoding)
	--: is(dependencies, indexed_jsons.IndexedJsonFileFormatDependencies); is(save_format_name, String); is(encoding, RpgMakerSaveEncoding)
	--: returns(game_save.GameSaveFormat)
	return { save_format_name = save_format_name, is_save_recognized = function(file, callback)
		return file.read_part({ from_byte = 0, byte_count = RECOGNIZED_BEGINNING_BYTES }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			local beginning = ""
			pcall(function() beginning = encoding.decode_save_json_beginning(result.value) end)
			callback(results.success(beginning:find("^[%[{]") ~= nil))
		end)
	end, read_save = function(file, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(files.read_whole_file(file, function(content_result)
			if content_result.discriminator ~= "done" then return callback(content_result) end
			local save = nil --: is(save, Optional(game_save.GameSave))
			operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause)
				local json_source = encoding.decode_save_json(content_result.value, pause)
				local indexed_json, error_message = dependencies.parse_indexed_json(json_source, pause)
				if not indexed_json then error("the save can't be read: " .. (error_message or ""), 0) end
				local root_category = indexed_json.get_json_category(1)
				if root_category ~= "object" and root_category ~= "array" then error("the save has no entries", 0) end
				save = create_save(dependencies, encoding, content_result.value, indexed_json, pause)
			end, function(result)
				if result.discriminator ~= "done" then return callback(result) end
				callback(save and results.success(save) or results.failed("the save can't be read"))
			end))
		end))
		return operation_sequence.operation
	end }
end

-- lz_string_codec: game_engine_files.lz_string.
function M.create_rpg_maker_mv_save_format(dependencies, lz_string_codec)
	--: is(dependencies, indexed_jsons.IndexedJsonFileFormatDependencies); is(lz_string_codec, compression_codecs.LzStringBase64Codec)
	--: returns(game_save.GameSaveFormat)
	return create_save_format(dependencies, "RPG Maker MV save", {
		decode_save_json = function(content, pause) return lz_string_codec.decompress_lz_string_base64(content, files.MAX_BYTES_AT_ONCE / 4, pause) end,
		encode_save_json = lz_string_codec.compress_lz_string_base64,
		decode_save_json_beginning = function(content_beginning) return lz_string_codec.decompress_lz_string_base64_beginning(content_beginning, 16) end,
	})
end

-- MZ writes the compressed bytes as a JavaScript string with one character for each, which is then encoded as UTF-8 (StorageManager.jsonToZip and
-- saveToLocalFile in rmmz_managers.js).
local function bytes_from_utf8_characters(text)
	--: is(text, String)
	--: returns(String)
	if text:gsub("[\194\195][\128-\191]", ""):find("[\128-\255]") then error("it isn't a save of RPG Maker MZ", 0) end
	return (text:gsub("([\194\195])([\128-\191])", function(lead, continuation)
		--: is(lead, String); is(continuation, String)
		return lead == "\194" and continuation or string.char((continuation:byte() or 0) + 64)
	end))
end
local function utf8_characters_from_bytes(bytes)
	--: is(bytes, String)
	--: returns(String)
	return (bytes:gsub("[\128-\255]", function(character)
		--: is(character, String)
		local byte = character:byte() or 0
		return byte < 192 and "\194" .. character or "\195" .. string.char(byte - 64)
	end))
end

-- zlib_data_codec: game_engine_files.zlib_data.
function M.create_rpg_maker_mz_save_format(dependencies, zlib_data_codec)
	--: is(dependencies, indexed_jsons.IndexedJsonFileFormatDependencies); is(zlib_data_codec, compression_codecs.ZlibDataCodec)
	--: returns(game_save.GameSaveFormat)
	return create_save_format(dependencies, "RPG Maker MZ save", {
		decode_save_json = function(content, pause) return zlib_data_codec.decompress_zlib_data(bytes_from_utf8_characters(content), files.MAX_BYTES_AT_ONCE, pause) end,
		encode_save_json = function(json_source, pause) return utf8_characters_from_bytes(zlib_data_codec.compress_zlib_data(json_source, pause)) end,
		-- The last character can be incomplete.
		decode_save_json_beginning = function(content_beginning) return zlib_data_codec.decompress_zlib_data_beginning(bytes_from_utf8_characters((content_beginning:gsub("[\194\195]$", ""))), 16) end,
	})
end

return M
