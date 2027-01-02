-- The values in a pickle that Ren'Py wrote, as entries of containers (game_engine_files.game_save), and the changes of the pickle that change them.
-- For a save, these are the values that the game has after loading it.
--
-- A save contains the variables, and a log of what changed since the earlier statements of the script. Loading first restores the variables as they were
-- saved, then goes back to the beginning of the statement in which the game was saved, and runs the script from there again (RollbackLog.unfreeze and
-- rollback_core in renpy/rollback.py, which was renpy/python.py before 7.5). So a change of a variable as it was saved has no effect if that statement had
-- changed it. What is read and changed here is therefore what the game goes back to.
local python_pickle = require("game_engine_files.python_pickle")
local game_save = require("game_engine_files.game_save")
local pickled_objects = require("game_engine_files.pickled_objects")

local M = {}

--: local ParsedPickle = python_pickle.ParsedPickle
--: local PickleByteChange = python_pickle.PickleByteChange

-- Of all entries that are listed for one container, including those of its earlier versions.
local MAX_LISTED_ENTRIES = 2 ^ 22

-- use_numbers: The use of the element, or those of the key and the value, or that of the tuple with both (is_pair). value_use_number: The use of the value.
-- is_pickled_entry_replaceable: Whether the game gets a new value that replaces that use. is_pickled_entry_removable: Whether removing these uses removes the entry.
--: PickledEntry = { pickled_entry_name = Optional(String), key_value = Optional(Number), value_use_number = Number, use_numbers = List(Number), is_pair = Boolean, is_pickled_entry_replaceable = Boolean, is_pickled_entry_removable = Boolean }
-- entries_container: The value that entries are added to, or nil if they can't be. Its entries are `pickled_entries`, in this order, from first_own_entry_index on.
--   entry_shape: what each of them is there.
-- attribute_entry_count: How many of the first entries are attributes of an object. are_items_unknown: The object has no items, and nothing says whether it's a
--   list, a dictionary or neither.
--: PickledContents = { attribute_entry_count = Number, are_items_unknown = Boolean, pickled_entries = List(PickledEntry), entries_container = Optional(Number), first_own_entry_index = Number, entry_shape = OneOf("element", "key and value", "tuple of key and value", "key and true") }

-- earlier_contents: By the value of a container, the values that describe what it goes back to, in the order in which they are applied.
-- restored_variables: By name in the log's stores, such as "store.money", the use of the value that the variable goes back to.
-- is_rollback_log_understood: false if the log has a structure that this code doesn't know, so that some values may be reset when the save is loaded.
--: RollbackEffects = { earlier_contents = Map(Number, List(Number)), restored_variables = Map(String, Number), is_rollback_log_understood = Boolean }

-- is_reset_by_loading(container): Whether get_contents and get_saved_contents can differ.
-- get_contents(container): The entries after loading. container: nil for the variables of a save.
-- get_saved_contents(container): The entries when the game was saved.
-- create_game_save_value_of_use(value_use_number)
-- create_replacement_changes(contents, entry_index, new_value), create_removal_changes(contents, entry_index), create_insertion_changes(contents, preceding_entry_index, entry_name, new_value):
--   Return the changes of the pickle, or nil and an error message. preceding_entry_index: 0 for the beginning.
local PickledGameState = {} --: is_interface(PickledGameState)
function PickledGameState.is_reset_by_loading(pickled_container)
	--: is(pickled_container, Optional(Number))
	--: returns(Boolean)
end
function PickledGameState.get_contents(pickled_container)
	--: is(pickled_container, Optional(Number))
	--: returns(PickledContents)
end
function PickledGameState.get_saved_contents(pickled_container)
	--: is(pickled_container, Optional(Number))
	--: returns(PickledContents)
end
function PickledGameState.create_game_save_value_of_use(value_use_number)
	--: is(value_use_number, Number)
	--: returns(game_save.GameSaveValue)
end
function PickledGameState.create_replacement_changes(pickled_contents, entry_index, new_save_value)
	--: is(pickled_contents, PickledContents); is(entry_index, Number); is(new_save_value, game_save.NewGameSaveValue)
	--: returns(List(PickleByteChange), Nil)
	--: returns(Nil, String)
end
function PickledGameState.create_removal_changes(pickled_contents, entry_index)
	--: is(pickled_contents, PickledContents); is(entry_index, Number)
	--: returns(List(PickleByteChange), Nil)
	--: returns(Nil, String)
end
function PickledGameState.create_insertion_changes(pickled_contents, preceding_entry_index, entry_name, new_save_value)
	--: is(pickled_contents, PickledContents); is(preceding_entry_index, Number); is(entry_name, Optional(String)); is(new_save_value, game_save.NewGameSaveValue)
	--: returns(List(PickleByteChange), Nil)
	--: returns(Nil, String)
end
PickledGameState.is_rollback_understood = {} --: is_interface_field(PickledGameState.is_rollback_understood, Boolean)
M.PickledGameState = PickledGameState

local for_each_use, find_value_by_role, is_text, find_dictionary_value_use, find_attributes, find_attribute, is_true, list_elements, has_class_name = pickled_objects.for_each_pickle_use, pickled_objects.find_value_by_role, pickled_objects.is_pickled_text, pickled_objects.find_dictionary_value_use, pickled_objects.find_pickled_attributes, pickled_objects.find_pickled_attribute, pickled_objects.is_pickled_value_true, pickled_objects.list_pickled_elements, pickled_objects.has_pickled_class_name

-- RevertableSet.__getstate__ is a tuple of a dictionary, whose keys are the elements.
local function find_revertable_set_items(pickle, value)
	--: is(pickle, ParsedPickle); is(value, Number)
	--: returns(Optional(Number))
	if pickle.get_category(value) ~= "object" or not has_class_name(pickle, value, "RevertableSet") then return nil end
	local items = list_elements(pickle, find_value_by_role(pickle, value, "state"))[1]
	return items and pickle.get_category(items) == "dictionary" and items or nil
end

-- The effects of loading -------------------------------------------------------------------------

local function read_rollback_effects(pickle, variables, rollback_log)
	--: is(pickle, ParsedPickle); is(variables, Number); is(rollback_log, Optional(Number))
	--: returns(RollbackEffects)
	local effects = { earlier_contents = {}, restored_variables = {}, is_rollback_log_understood = false } --: is(effects, RollbackEffects)
	local log_entries = rollback_log and list_elements(pickle, find_attribute(pickle, rollback_log, "log")) or {}
	local index = #log_entries
	if index == 0 then return effects end
	-- RollbackLog.rollback_core: It goes back through the last statement, and then to the one behind the last one that the player can roll back to. It would go
	-- back further if the game's script doesn't contain the statement anymore, which only the game can know.
	local undone_entries = {} --: is(undone_entries, List(Number))
	local greedy_rollback_use_number = find_dictionary_value_use(pickle, variables, "store._greedy_rollback")
	local is_rollback_greedy = not greedy_rollback_use_number or is_true(pickle, pickle.get_use(greedy_rollback_use_number).pickle_value)
	local function is_set(log_entry, attribute_name)
		--: is(log_entry, Number); is(attribute_name, String)
		--: returns(Boolean)
		return is_true(pickle, find_attribute(pickle, log_entry, attribute_name))
	end
	while index > 0 do
		local log_entry = log_entries[index] or 0
		if #undone_entries > 0 and (not is_rollback_greedy or is_set(log_entry, "hard_checkpoint") or is_set(log_entry, "not_greedy")) then break end
		undone_entries[#undone_entries + 1] = log_entry
		index = index - 1
		if is_set(log_entry, "retain_after_load") then
			undone_entries[#undone_entries] = nil
			break
		end
	end
	effects.is_rollback_log_understood = true
	for _, log_entry in ipairs(undone_entries) do
		local stores = find_attribute(pickle, log_entry, "stores")
		if not stores or pickle.get_category(stores) ~= "dictionary" then
			effects.is_rollback_log_understood = false
			return effects
		end
		local store_name = ""
		for_each_use(pickle, stores, function(store_use)
			if store_use.pickle_use_role == "dictionary key" then store_name = pickle.get_bytes(store_use.pickle_value) return true end
			local variable_name = ""
			for_each_use(pickle, store_use.pickle_value, function(variable_use, use_number)
				if variable_use.pickle_use_role == "dictionary key" then variable_name = pickle.get_bytes(variable_use.pickle_value)
				elseif variable_use.pickle_use_role == "dictionary value" then effects.restored_variables[store_name .. "." .. variable_name] = use_number end
				return true
			end)
			return true
		end)
		-- Rollback.rollback goes through these from the last to the first.
		local changed_objects = list_elements(pickle, find_attribute(pickle, log_entry, "objects"))
		for object_index = #changed_objects, 1, -1 do
			local object_and_contents = list_elements(pickle, changed_objects[object_index])
			local object, earlier_contents = object_and_contents[1], object_and_contents[2]
			if object and earlier_contents and pickle.get_category(earlier_contents) ~= "none" then
				local all_earlier_contents = effects.earlier_contents[object] or {}
				all_earlier_contents[#all_earlier_contents + 1] = earlier_contents
				effects.earlier_contents[object] = all_earlier_contents
			end
		end
	end
	return effects
end

-- Entries ----------------------------------------------------------------------------------------

-- A key as the user reads it.
local function create_key_name(pickle, value, depth)
	--: is(pickle, ParsedPickle); is(value, Number); is(depth, Number)
	--: returns(String)
	local category = pickle.get_category(value)
	if is_text(pickle, value) or category == "bytes" then return pickle.get_bytes(value) end
	if category == "integer" then return pickle.find_decimal_digits(value) or "a long integer" end
	if category == "float" then return ("%.14g"):format(pickle.get_float(value)) end
	if category == "boolean" then return pickle.get_boolean(value) and "True" or "False" end
	if category == "none" then return "None" end
	if category == "tuple" and depth < 3 and pickle.count_uses(value) <= 16 then
		local names = {} --: is(names, List(String))
		for index, element in ipairs(list_elements(pickle, value)) do names[index] = create_key_name(pickle, element, depth + 1) end
		return "(" .. table.concat(names, ", ") .. ")"
	end
	return pickle.find_class_name(value) or category
end

-- rollback_log: The value of a save's RollbackLog, or nil for the other files that Ren'Py writes. variables: The dictionary with the variables of a save, or the
-- value that get_contents(nil) is about.
-- pause(): As in game_engine_files.python_pickle.
function M.create_pickled_game_state(pickle, variables, rollback_log, encode_value, pause)
	--: is(pickle, ParsedPickle); is(variables, Number); is(rollback_log, Optional(Number)); is(encode_value, Function({ python_pickle.NewPickleValue }, { String })); is(pause, Function({}, {}))
	--: returns(PickledGameState)
	local effects = read_rollback_effects(pickle, variables, rollback_log)
	local listed_entry_count = 0
	local function count_listed_entry()
		--: returns()
		listed_entry_count = listed_entry_count + 1
		if listed_entry_count % 4096 == 0 then pause() end
		if listed_entry_count > MAX_LISTED_ENTRIES then error("it has too many entries", 0) end
	end

	local function add_elements(entries, value, is_pickled_entry_removable)
		--: is(entries, List(PickledEntry)); is(value, Number); is(is_pickled_entry_removable, Boolean)
		--: returns()
		for_each_use(pickle, value, function(use, use_number)
			if use.pickle_use_role == "element" then
				count_listed_entry()
				entries[#entries + 1] = { pickled_entry_name = nil, key_value = nil, value_use_number = use_number, use_numbers = { use_number }, is_pair = false, is_pickled_entry_replaceable = true, is_pickled_entry_removable = is_pickled_entry_removable }
			end
			return true
		end)
	end
	local function add_dictionary_items(entries, value, is_pickled_entry_removable)
		--: is(entries, List(PickledEntry)); is(value, Number); is(is_pickled_entry_removable, Boolean)
		--: returns()
		local key_value, key_use_number = 0, 0
		for_each_use(pickle, value, function(use, use_number)
			if use.pickle_use_role == "dictionary key" then
				key_value, key_use_number = use.pickle_value, use_number
			elseif use.pickle_use_role == "dictionary value" then
				count_listed_entry()
				entries[#entries + 1] = { pickled_entry_name = create_key_name(pickle, key_value, 0), key_value = key_value, value_use_number = use_number, use_numbers = { key_use_number, use_number }, is_pair = false, is_pickled_entry_replaceable = true, is_pickled_entry_removable = is_pickled_entry_removable }
			end
			return true
		end)
	end
	-- The elements of a set are the keys of this dictionary.
	local function add_keys(entries, dictionary)
		--: is(entries, List(PickledEntry)); is(dictionary, Number)
		--: returns()
		local key_use_number = 0
		for_each_use(pickle, dictionary, function(use, use_number)
			if use.pickle_use_role == "dictionary key" then key_use_number = use_number
			elseif use.pickle_use_role == "dictionary value" then
				count_listed_entry()
				entries[#entries + 1] = { pickled_entry_name = nil, key_value = nil, value_use_number = key_use_number, use_numbers = { key_use_number, use_number }, is_pair = false, is_pickled_entry_replaceable = true, is_pickled_entry_removable = true }
			end
			return true
		end)
	end
	local function create_contents(entries, entries_container, attribute_entry_count, entry_shape)
		--: is(entries, List(PickledEntry)); is(entries_container, Optional(Number)); is(attribute_entry_count, Number); is(entry_shape, OneOf("element", "key and value", "tuple of key and value", "key and true"))
		--: returns(PickledContents)
		return { pickled_entries = entries, entries_container = entries_container, first_own_entry_index = attribute_entry_count + 1, entry_shape = entry_shape, attribute_entry_count = attribute_entry_count, are_items_unknown = false }
	end

	local function get_saved_contents(container)
		--: is(container, Number)
		--: returns(PickledContents)
		local entries, category = {}, pickle.get_category(container)
		--: is(entries, List(PickledEntry))
		if category == "dictionary" then
			add_dictionary_items(entries, container, true)
			return create_contents(entries, container, 0, "key and value")
		end
		if category ~= "object" then
			local is_changeable = category == "list" or category == "set"
			add_elements(entries, container, is_changeable)
			return create_contents(entries, is_changeable and container or nil, 0, "element")
		end
		local set_items = find_revertable_set_items(pickle, container)
		if set_items then
			add_keys(entries, set_items)
			return create_contents(entries, set_items, 0, "key and true")
		end
		local attributes = find_attributes(pickle, container)
		if attributes then add_dictionary_items(entries, attributes, true) end
		for_each_use(pickle, container, function(use, use_number)
			local has_elements = pickle.get_category(use.pickle_value) ~= "tuple" or pickle.count_uses(use.pickle_value) > 0
			if use.pickle_use_role == "arguments" and has_elements or use.pickle_use_role == "keyword arguments" or use.pickle_use_role == "state" and not attributes then
				entries[#entries + 1] = { pickled_entry_name = "(" .. use.pickle_use_role .. ")", key_value = nil, value_use_number = use_number, use_numbers = { use_number }, is_pair = false, is_pickled_entry_replaceable = false, is_pickled_entry_removable = false }
			end
			return true
		end)
		local attribute_count = #entries
		add_elements(entries, container, true)
		if #entries > attribute_count or has_class_name(pickle, container, "RevertableList") then return create_contents(entries, container, attribute_count, "element") end
		add_dictionary_items(entries, container, true)
		if #entries > attribute_count or has_class_name(pickle, container, "RevertableDict") then return create_contents(entries, container, attribute_count, "key and value") end
		-- New entries are attributes.
		local contents = create_contents(entries, attributes, 0, "key and value")
		contents.attribute_entry_count, contents.are_items_unknown = attribute_count, true
		return contents
	end

	-- What these earlier contents say of a container that had these contents afterwards, or nil if they have an unknown structure. See _clean, _compress and
	-- _rollback of the classes in renpy/revertable.py.
	local function apply_earlier_contents(container, later_contents, earlier)
		--: is(container, Number); is(later_contents, PickledContents); is(earlier, Number)
		--: returns(Optional(PickledContents))
		local entries, earlier_category = {}, pickle.get_category(earlier)
		--: is(entries, List(PickledEntry))
		if earlier_category == "dictionary" then
			add_dictionary_items(entries, earlier, true)
			return create_contents(entries, earlier, 0, "key and value")
		end
		-- The attributes of an object that is a list, dictionary or set stay as they are.
		local attribute_count, is_list = later_contents.attribute_entry_count, earlier_category == "list" or earlier_category == "object" and has_class_name(pickle, earlier, "RevertableList")
		for index = 1, attribute_count do entries[index] = later_contents.pickled_entries[index] end
		if earlier_category == "object" and has_class_name(pickle, earlier, "CompressedList") then
			local elements_before, elements_behind = find_attribute(pickle, earlier, "pre"), find_attribute(pickle, earlier, "post")
			local start_value, end_value = find_attribute(pickle, earlier, "start"), find_attribute(pickle, earlier, "end")
			local start_index, end_index = tonumber(start_value and pickle.find_decimal_digits(start_value)), tonumber(end_value and pickle.find_decimal_digits(end_value))
			if not elements_before or not elements_behind or not start_index or not end_index or start_index < 0 then return nil end
			add_elements(entries, elements_before, false)
			for index = attribute_count + start_index + 1, math.min(attribute_count + end_index, #later_contents.pickled_entries) do
				local entry = later_contents.pickled_entries[index]
				count_listed_entry()
				if entry then entries[#entries + 1] = { pickled_entry_name = nil, key_value = nil, value_use_number = entry.value_use_number, use_numbers = entry.use_numbers, is_pair = false, is_pickled_entry_replaceable = true, is_pickled_entry_removable = false } end
			end
			add_elements(entries, elements_behind, false)
			return create_contents(entries, nil, attribute_count, "element")
		end
		if later_contents.are_items_unknown then
			if not is_list then return nil end
			-- If it's a dictionary, each of these is a tuple of a key and a value, and their values can be replaced there. A new element could break it.
			add_elements(entries, earlier, true)
			return create_contents(entries, nil, attribute_count, "element")
		end
		if later_contents.entry_shape == "element" or later_contents.entry_shape == "key and true" then
			if not is_list then return nil end
			add_elements(entries, earlier, true)
			return create_contents(entries, earlier, attribute_count, "element")
		end
		-- A dictionary goes back to a list of tuples of a key and a value.
		if not is_list then return nil end
		local is_understood = true
		for_each_use(pickle, earlier, function(use, use_number)
			if use.pickle_use_role ~= "element" then return true end
			count_listed_entry()
			local key_use_number = pickle.get_category(use.pickle_value) == "tuple" and pickle.count_uses(use.pickle_value) == 2 and pickle.find_first_use(use.pickle_value) or nil
			local value_use_number = key_use_number and pickle.find_next_use(key_use_number)
			if not key_use_number or not value_use_number then
				is_understood = false
				return false
			end
			local key_value = pickle.get_use(key_use_number).pickle_value
			entries[#entries + 1] = { pickled_entry_name = create_key_name(pickle, key_value, 0), key_value = key_value, value_use_number = value_use_number, use_numbers = { use_number }, is_pair = true, is_pickled_entry_replaceable = true, is_pickled_entry_removable = true }
			return true
		end)
		return is_understood and create_contents(entries, earlier, attribute_count, "tuple of key and value") or nil
	end

	-- Without "store.", which is the store that scripts use unless they name another one.
	local function variable_name_from_key(key)
		--: is(key, String)
		--: returns(String)
		return (key:gsub("^store%.", ""))
	end
	local function get_variables(has_restored_values)
		--: is(has_restored_values, Boolean)
		--: returns(PickledContents)
		local saved_entries, entries, is_listed = {}, {}, {}
		--: is(saved_entries, List(PickledEntry)); is(entries, List(PickledEntry)); is(is_listed, Set(String))
		add_dictionary_items(saved_entries, variables, false)
		local function add_variable(key, value_use_number)
			--: is(key, String); is(value_use_number, Number)
			--: returns()
			-- StoreDeleted: The variable doesn't exist.
			if pickle.get_category(pickle.get_use(value_use_number).pickle_value) == "class or function" and has_class_name(pickle, pickle.get_use(value_use_number).pickle_value, "deleted") then return end
			entries[#entries + 1] = { pickled_entry_name = variable_name_from_key(key), key_value = nil, value_use_number = value_use_number, use_numbers = {}, is_pair = false, is_pickled_entry_replaceable = true, is_pickled_entry_removable = false }
		end
		for _, entry in ipairs(saved_entries) do
			local key = entry.pickled_entry_name or ""
			is_listed[key] = true
			add_variable(key, has_restored_values and effects.restored_variables[key] or entry.value_use_number)
		end
		local other_keys = {} --: is(other_keys, List(String))
		if has_restored_values then for key in pairs(effects.restored_variables) do if not is_listed[key] then other_keys[#other_keys + 1] = key end end end
		table.sort(other_keys)
		for _, key in ipairs(other_keys) do
			local use_number = effects.restored_variables[key]
			if use_number then add_variable(key, use_number) end
		end
		return create_contents(entries, nil, 0, "key and value")
	end

	local contents_by_container = {} --: is(contents_by_container, Map(Number, PickledContents))
	local variable_contents = nil --: is(variable_contents, Optional(PickledContents))
	local function get_contents(container)
		--: is(container, Optional(Number))
		--: returns(PickledContents)
		if not container and rollback_log then
			local known_contents = variable_contents or get_variables(true)
			variable_contents = known_contents
			return known_contents
		end
		local value = container or variables
		local cached_contents = contents_by_container[value]
		if cached_contents then return cached_contents end
		listed_entry_count = 0
		local contents = get_saved_contents(value)
		for _, earlier in ipairs(effects.earlier_contents[value] or {}) do
			local earlier_contents = apply_earlier_contents(value, contents, earlier)
			if not earlier_contents then
				-- It can only be read.
				contents = create_contents(contents.pickled_entries, nil, 0, contents.entry_shape)
				for _, entry in ipairs(contents.pickled_entries) do entry.is_pickled_entry_replaceable, entry.is_pickled_entry_removable = false, false end
				break
			end
			contents = earlier_contents
		end
		contents_by_container[value] = contents
		return contents
	end

	local function create_game_save_value(value)
		--: is(value, Number)
		--: returns(game_save.GameSaveValue)
		local category = pickle.get_category(value)
		if category == "text" then return { discriminator = "text", save_text = pickle.get_bytes(value) } end
		if category == "bytes" then
			local bytes = pickle.get_bytes(value)
			if pickle.is_python_2_string(value) and game_save.find_new_save_value_error({ discriminator = "text", new_save_text = bytes }) == nil then return { discriminator = "text", save_text = bytes } end
			return { discriminator = "bytes", save_bytes = bytes }
		end
		if category == "integer" then
			local digits = pickle.find_decimal_digits(value)
			if digits then return { discriminator = "integer", save_integer_digits = digits } end
			return { discriminator = "uninterpreted", value_description = "an integer with too many digits" }
		end
		if category == "float" then return { discriminator = "float", save_float = pickle.get_float(value) } end
		if category == "boolean" then return { discriminator = "boolean", save_boolean = pickle.get_boolean(value) } end
		if category == "none" then return { discriminator = "null" } end
		if category == "class or function" then return { discriminator = "uninterpreted", value_description = pickle.find_class_name(value) or "a class or function" } end
		if category == "uninterpreted" then return { discriminator = "uninterpreted", value_description = "a reference that only the game understands" } end
		local class_name = category == "object" and pickle.find_class_name(value) or nil
		local container_category = "object" --: is(container_category, OneOf("mapping", "sequence", "set", "object"))
		if category == "dictionary" or class_name and has_class_name(pickle, value, "RevertableDict") then container_category = "mapping"
		elseif category == "list" or category == "tuple" or class_name and has_class_name(pickle, value, "RevertableList") then container_category = "sequence"
		elseif category == "set" or category == "frozen set" or class_name and has_class_name(pickle, value, "RevertableSet") then container_category = "set" end
		return { discriminator = "container", child_container_id = ("%d"):format(value), container_category = container_category, container_class_name = class_name, child_entry_count = #get_contents(value).pickled_entries }
	end

	local function encode_new_value(new_value, replaced_value)
		--: is(new_value, game_save.NewGameSaveValue); is(replaced_value, Optional(Number))
		--: returns(String)
		if new_value.discriminator == "text" then return encode_value({ discriminator = "text", new_pickle_text = new_value.new_save_text, is_new_python_2_string = replaced_value ~= nil and pickle.is_python_2_string(replaced_value) }) end
		if new_value.discriminator == "integer" then return encode_value({ discriminator = "integer", new_decimal_digits = new_value.new_save_integer_digits }) end
		if new_value.discriminator == "float" then return encode_value({ discriminator = "float", new_number = new_value.new_save_float }) end
		if new_value.discriminator == "boolean" then return encode_value({ discriminator = "boolean", new_boolean = new_value.new_save_boolean }) end
		return encode_value({ discriminator = "none" })
	end

	return {
		is_rollback_understood = effects.is_rollback_log_understood,
		is_reset_by_loading = function(container)
			if not container then return rollback_log ~= nil end
			return effects.earlier_contents[container] ~= nil
		end,
		get_contents = get_contents,
		get_saved_contents = function(container)
			listed_entry_count = 0
			if not container and rollback_log then return get_variables(false) end
			return get_saved_contents(container or variables)
		end,
		create_game_save_value_of_use = function(use_number) return create_game_save_value(pickle.get_use(use_number).pickle_value) end,
		create_replacement_changes = function(contents, entry_index, new_value)
			local entry = contents.pickled_entries[entry_index]
			if not entry then return nil, "the entry doesn't exist" end
			if not entry.is_pickled_entry_replaceable then return nil, "the value can't be replaced" end
			local value_use = pickle.get_use(entry.value_use_number)
			return python_pickle.create_use_replacement_changes(value_use, encode_new_value(new_value, value_use.pickle_value)), nil
		end,
		create_removal_changes = function(contents, entry_index)
			local entry = contents.pickled_entries[entry_index]
			if not entry then return nil, "the entry doesn't exist" end
			if not entry.is_pickled_entry_removable then return nil, "the entry can't be removed" end
			local uses = {} --: is(uses, List(python_pickle.PickleValueUse))
			for index, use_number in ipairs(entry.use_numbers) do uses[index] = pickle.get_use(use_number) end
			return python_pickle.create_item_removal_changes(uses), nil
		end,
		create_insertion_changes = function(contents, preceding_entry_index, entry_name, new_value)
			local container = contents.entries_container
			if not container then return nil, "nothing can be added there" end
			if preceding_entry_index < contents.first_own_entry_index - 1 then preceding_entry_index = contents.first_own_entry_index - 1 end
			local has_names = contents.entry_shape == "key and value" or contents.entry_shape == "tuple of key and value"
			if has_names ~= (entry_name ~= nil) then return nil, has_names and "the new entry needs a name" or "entries have no names there" end
			local encoded_uses, encoded_value = {}, encode_new_value(new_value, nil)
			if entry_name then
				local first_entry = contents.pickled_entries[contents.first_own_entry_index]
				local has_integer_keys = first_entry ~= nil and first_entry.key_value ~= nil and pickle.get_category(first_entry.key_value) == "integer" and entry_name:find("^%-?%d+$") ~= nil and #entry_name <= game_save.MAX_INTEGER_DIGITS
				for _, entry in ipairs(contents.pickled_entries) do if entry.pickled_entry_name == entry_name then return nil, "there is already an entry with this name" end end
				local encoded_key = has_integer_keys and encode_value({ discriminator = "integer", new_decimal_digits = entry_name }) or encode_value({ discriminator = "text", new_pickle_text = entry_name, is_new_python_2_string = false })
				-- TUPLE2
				encoded_uses = contents.entry_shape == "key and value" and { encoded_key, encoded_value } or { encoded_key .. encoded_value .. "\134" }
			elseif contents.entry_shape == "key and true" then
				encoded_uses = { encoded_value, encode_value({ discriminator = "boolean", new_boolean = true }) }
			else
				encoded_uses = { encoded_value }
			end
			local preceding_entry = contents.pickled_entries[preceding_entry_index]
			local preceding_use_number = preceding_entry and preceding_entry_index >= contents.first_own_entry_index and preceding_entry.use_numbers[#preceding_entry.use_numbers] or nil
			return python_pickle.create_item_insertion_changes(pickle, container, preceding_use_number and pickle.get_use(preceding_use_number) or nil, encoded_uses), nil
		end,
	}
end

return M
