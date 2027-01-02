-- Finds the parts of objects in a pickle (game_engine_files.python_pickle), such as their attributes.
local compression_codecs = require("game_engine_files.compression_codecs")
local game_save = require("game_engine_files.game_save")
local python_pickle = require("game_engine_files.python_pickle")
local results = require("results")

local M = {}

--: local ParsedPickle = python_pickle.ParsedPickle

-- What each format needs whose files are compressed pickles. parse_pickle, encode_pickle_value: game_engine_files.python_pickle.
--: PickledFileFormatDependencies = { game_file_event_loop = results.EventLoop, run_computation_in_slices = results.RunInSlices, parse_pickle = python_pickle.ParsePickle, encode_pickle_value = Function({ python_pickle.NewPickleValue }, { String }), zlib_data_codec = compression_codecs.ZlibDataCodec }
--: is_data_type(PickledFileFormatDependencies)
--: extends(PickledFileFormatDependencies, game_save.GameFileFormatDependencies)

-- Calls handle_use(use, use_number) for the uses in a value, as long as it returns true.
function M.for_each_pickle_use(pickle, value, handle_use)
	--: is(pickle, ParsedPickle); is(value, Number); is(handle_use, Function({ python_pickle.PickleValueUse, Number }, { Boolean }))
	--: returns()
	local use_number = pickle.find_first_use(value)
	while use_number do
		if not handle_use(pickle.get_use(use_number), use_number) then return end
		use_number = pickle.find_next_use(use_number)
	end
end

-- The value of the last use with this role, as Python uses the last state.
function M.find_value_by_role(pickle, value, role)
	--: is(pickle, ParsedPickle); is(value, Number); is(role, python_pickle.PickleUseRole)
	--: returns(Optional(Number))
	local found_value = nil --: is(found_value, Optional(Number))
	M.for_each_pickle_use(pickle, value, function(use)
		if use.pickle_use_role == role then found_value = use.pickle_value end
		return true
	end)
	return found_value
end

function M.is_pickled_text(pickle, value)
	--: is(pickle, ParsedPickle); is(value, Number)
	--: returns(Boolean)
	return pickle.get_category(value) == "text" or pickle.is_python_2_string(value)
end

-- Returns the use number of the value of this key, and of the last one if there are several, as in Python.
function M.find_dictionary_value_use(pickle, dictionary, key_text)
	--: is(pickle, ParsedPickle); is(dictionary, Optional(Number)); is(key_text, String)
	--: returns(Optional(Number))
	local found_use_number, is_key_found = nil, false --: is(found_use_number, Optional(Number))
	if not dictionary then return nil end
	M.for_each_pickle_use(pickle, dictionary, function(use, use_number)
		if use.pickle_use_role == "dictionary key" then is_key_found = M.is_pickled_text(pickle, use.pickle_value) and pickle.get_bytes(use.pickle_value) == key_text
		elseif use.pickle_use_role == "dictionary value" and is_key_found then found_use_number = use_number end
		return true
	end)
	return found_use_number
end

-- The dictionary with the attributes of an object, or nil. The state of an object with slots is a tuple of a dictionary or None, and a dictionary with the slots, of
-- which this returns the first that is there.
function M.find_pickled_attributes(pickle, value)
	--: is(pickle, ParsedPickle); is(value, Number)
	--: returns(Optional(Number))
	local state = pickle.get_category(value) == "object" and M.find_value_by_role(pickle, value, "state") or nil
	if state and pickle.get_category(state) == "tuple" and pickle.count_uses(state) == 2 then
		local states = M.list_pickled_elements(pickle, state)
		state = states[1] and pickle.get_category(states[1]) == "dictionary" and states[1] or states[2]
	end
	return state and pickle.get_category(state) == "dictionary" and state or nil
end
function M.find_pickled_attribute(pickle, value, attribute_name)
	--: is(pickle, ParsedPickle); is(value, Number); is(attribute_name, String)
	--: returns(Optional(Number))
	local use_number = M.find_dictionary_value_use(pickle, M.find_pickled_attributes(pickle, value), attribute_name)
	return use_number and pickle.get_use(use_number).pickle_value or nil
end
function M.is_pickled_value_true(pickle, value)
	--: is(pickle, ParsedPickle); is(value, Optional(Number))
	--: returns(Boolean)
	if not value then return false end
	local category = pickle.get_category(value)
	if category == "boolean" then return pickle.get_boolean(value) end
	if category == "integer" then return pickle.find_decimal_digits(value) ~= "0" end
	return category == "text" and pickle.get_bytes(value) ~= ""
end
function M.list_pickled_elements(pickle, value)
	--: is(pickle, ParsedPickle); is(value, Optional(Number))
	--: returns(List(Number))
	local elements = {} --: is(elements, List(Number))
	if value then
		M.for_each_pickle_use(pickle, value, function(use)
			if use.pickle_use_role == "element" then elements[#elements + 1] = use.pickle_value end
			return true
		end)
	end
	return elements
end

function M.has_pickled_class_name(pickle, value, class_name)
	--: is(pickle, ParsedPickle); is(value, Number); is(class_name, String)
	--: returns(Boolean)
	local full_name = pickle.find_class_name(value)
	return full_name ~= nil and full_name:match("[^.]*$") == class_name
end

return M
