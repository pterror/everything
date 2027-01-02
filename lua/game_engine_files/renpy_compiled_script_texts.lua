-- The texts in the compiled scripts of games made with Ren'Py (*.rpyc): a pickle of the statements that renpy/parser.py made from a script, in the format of
-- load_file and read_rpyc_data in renpy/script.py.
--
-- A file usually has the statements twice. The game runs those in slot 2, in which each translatable statement already has its identifier. Slot 1 is only for
-- games without slot 2, and for keeping names when a script is compiled again. So only the slot that the game runs is changed.
local bit = require("bit")
local files = require("files.file")
local game_texts = require("game_engine_files.game_texts")
local hash = require("web.hash")
local json = require("web.json")
local pickled_objects = require("game_engine_files.pickled_objects")
local python_pickle = require("game_engine_files.python_pickle")
local renpy_string_literals = require("game_engine_files.renpy_string_literals")
local renpy_text_losses = require("game_engine_files.renpy_text_losses")
local results = require("results")

local M = {}

--: local ParsedPickle = python_pickle.ParsedPickle

-- More than the scripts of a large game have together.
local MAX_PICKLE_BYTES = 2 ^ 26
-- No statement has more attributes, and no expression more arguments. Values can be shared, so that looking through a larger one for each object that uses it
-- could take forever.
local MAX_STATEMENT_ATTRIBUTES = 256

-- The file ----------------------------------------------------------------------------------------

local RPYC2_HEADER = "RENPY RPC2"
-- Ren'Py only reads the slots in the first part of the file.
local HEADER_BYTES = 1024
-- At the end: An MD5 checksum of the script, by which the game knows whether it has to compile the script again.
local SCRIPT_DIGEST_BYTES = 16

-- slot_header_byte: The offset of the entry, or nil for a file without slots.
--: RpycSlot = { slot_number = Number, slot_header_byte = Optional(Number), slot_start_byte = Number, slot_byte_count = Number }

local function decode_u32(bytes, offset)
	--: is(bytes, String); is(offset, Number)
	--: returns(Number)
	local a, b, c, d = bytes:byte(offset + 1, offset + 4)
	return (a or 0) + (b or 0) * 256 + (c or 0) * 65536 + (d or 0) * 16777216
end
local function encode_u32(number)
	--: is(number, Number)
	--: returns(String)
	return string.char(number % 256, math.floor(number / 256) % 256, math.floor(number / 65536) % 256, math.floor(number / 16777216) % 256)
end

local function list_rpyc_slots(content)
	--: is(content, String)
	--: returns(List(RpycSlot))
	local slots, header_offset = {}, #RPYC2_HEADER --: is(slots, List(RpycSlot))
	while header_offset + 12 <= math.min(#content, HEADER_BYTES) do
		local slot_number = decode_u32(content, header_offset)
		if slot_number == 0 then break end
		slots[#slots + 1] = { slot_number = slot_number, slot_header_byte = header_offset, slot_start_byte = decode_u32(content, header_offset + 4), slot_byte_count = decode_u32(content, header_offset + 8) }
		header_offset = header_offset + 12
	end
	return slots
end

-- Returns the slot that the game runs, and its pickle. Raises an error for the user.
local function read_rpyc_pickle(dependencies, content, pause)
	--: is(dependencies, pickled_objects.PickledFileFormatDependencies); is(content, String); is(pause, Function({}, {}))
	--: returns(RpycSlot, String)
	local codec = dependencies.zlib_data_codec
	if content:sub(1, #RPYC2_HEADER) ~= RPYC2_HEADER then
		-- Before Ren'Py 6.18, a file had only the statements, and maybe a checksum behind them.
		local pickle_bytes, byte_count = nil, #content - SCRIPT_DIGEST_BYTES --: is(pickle_bytes, Optional(String))
		pcall(function() pickle_bytes = codec.decompress_zlib_data(content:sub(1, byte_count), MAX_PICKLE_BYTES, pause) end)
		if not pickle_bytes then
			byte_count = #content
			pickle_bytes = codec.decompress_zlib_data(content, MAX_PICKLE_BYTES, pause)
		end
		return { slot_number = 1, slot_header_byte = nil, slot_start_byte = 0, slot_byte_count = byte_count }, pickle_bytes
	end
	local slot_by_number = {} --: is(slot_by_number, Map(Number, RpycSlot))
	-- The first one with a number counts.
	for _, slot in ipairs(list_rpyc_slots(content)) do slot_by_number[slot.slot_number] = slot_by_number[slot.slot_number] or slot end
	local slot = slot_by_number[2] or slot_by_number[1]
	if not slot then error("the compiled script has no statements", 0) end
	if slot.slot_start_byte + slot.slot_byte_count > #content then error("the compiled script is incomplete", 0) end
	return slot, codec.decompress_zlib_data(content:sub(slot.slot_start_byte + 1, slot.slot_start_byte + slot.slot_byte_count), MAX_PICKLE_BYTES, pause)
end

local function replace_rpyc_slot(content, replaced_slot, new_slot_data)
	--: is(content, String); is(replaced_slot, RpycSlot); is(new_slot_data, String)
	--: returns(String)
	local slot_end_byte = replaced_slot.slot_start_byte + replaced_slot.slot_byte_count
	local header_offset = replaced_slot.slot_header_byte
	if not header_offset then return new_slot_data .. content:sub(slot_end_byte + 1) end
	local header_parts, header_end_byte = { RPYC2_HEADER }, #RPYC2_HEADER --: is(header_parts, List(String))
	for _, slot in ipairs(list_rpyc_slots(content)) do
		local start_byte, byte_count = slot.slot_start_byte, slot.slot_byte_count
		if slot.slot_header_byte == header_offset then byte_count = #new_slot_data
		elseif start_byte >= slot_end_byte then start_byte = start_byte + #new_slot_data - replaced_slot.slot_byte_count
		elseif byte_count > 0 and start_byte + byte_count > replaced_slot.slot_start_byte then error("the parts of the compiled script overlap, so it can't be changed", 0) end
		header_parts[#header_parts + 1] = encode_u32(slot.slot_number) .. encode_u32(start_byte) .. encode_u32(byte_count)
		header_end_byte = header_end_byte + 12
	end
	if replaced_slot.slot_start_byte < header_end_byte then error("the parts of the compiled script overlap, so it can't be changed", 0) end
	return table.concat(header_parts) .. content:sub(header_end_byte + 1, replaced_slot.slot_start_byte) .. new_slot_data .. content:sub(slot_end_byte + 1)
end

-- The statements ----------------------------------------------------------------------------------

-- Python code in the pickle, with its texts. hash_use_numbers: The uses of the checksum by which the game finds the bytecode that it has cached for the code.
--: PickledPythonCode = { code_source = String, code_use_number = Number, hash_use_numbers = List(Number), is_screen_code = Boolean }
-- replaced_use_number: The use of the text, or of the code that contains it from code_literal_start_byte to code_literal_end_byte.
--: CompiledScriptTextPlace = { replaced_use_number = Number, containing_code = Optional(PickledPythonCode), code_literal_start_byte = Number, code_literal_end_byte = Number }
--: FoundCompiledScriptText = { found_text = String, found_text_role = game_texts.GameTextRole, found_speaker_name = Optional(String), found_original_text = Optional(String), found_line_number = Number, found_text_place = CompiledScriptTextPlace }
--: FoundCompiledScriptTexts = { compiled_script_texts = List(game_texts.GameText), compiled_script_text_places = List(CompiledScriptTextPlace), compiled_script_unmarked_string_count = Number, compiled_script_unknown_statement_count = Number }
--: PythonCodeStrings = { code_texts = List(renpy_string_literals.PythonCodeText), line_offsets = List(Number), code_unmarked_string_count = Number }

-- The displayables of screens whose first argument is a text (renpy/sl2/sldisplayables.py), by the name of the statement and of the function.
local TEXT_DISPLAYABLES = { text = true, textbutton = true, label = true, ["renpy.text.text.Text"] = true, ["renpy.ui._textbutton"] = true, ["renpy.ui._label"] = true } --: is(TEXT_DISPLAYABLES, Set(String))
-- The statements that Ren'Py defines itself, in renpy/common/000statements.rpy and 00layeredimage.rpy. None has texts.
local KNOWN_USER_STATEMENTS = { play = true, queue = true, stop = true, voice = true, pause = true, nvl = true, window = true, layeredimage = true } --: is(KNOWN_USER_STATEMENTS, Set(String))

-- The checksum hash32 in renpy/astsupport.pyx: FNV-1a over code points instead of bytes.
local function calculate_code_hash(source)
	--: is(source, String)
	--: returns(Number)
	local code_hash = 0x811C9DC5
	for character in source:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
		local first, second, third, fourth = character:byte(1, 4)
		local code_point = first or 0
		if fourth and third and second then code_point = (code_point % 8) * 262144 + (second % 64) * 4096 + (third % 64) * 64 + fourth % 64
		elseif third and second then code_point = (code_point % 16) * 4096 + (second % 64) * 64 + third % 64
		elseif second then code_point = (code_point % 32) * 64 + second % 64 end
		code_hash = bit.bxor(code_hash, code_point) % 2 ^ 32
		-- The prime is 2^24 + 403. The product of 32 bits and the whole prime would have too many digits for a double.
		code_hash = ((code_hash % 256) * 2 ^ 24 + code_hash * 403) % 2 ^ 32
	end
	return code_hash
end

-- The texts of the code, and the line on which each begins, counted from 0.
local function find_code_strings(source)
	--: is(source, String)
	--: returns(PythonCodeStrings)
	if not source:find("[\"']") then return { code_texts = {}, line_offsets = {}, code_unmarked_string_count = 0 } end
	local literals, line_offsets = {}, {} --: is(literals, List(renpy_string_literals.RenpyStringLiteral)); is(line_offsets, List(Number))
	-- Code that doesn't look like Python has no texts that could be changed.
	local is_code_read = pcall(function()
		for _, line in ipairs(renpy_string_literals.split_renpy_source(source, function() end)) do
			for _, literal in ipairs(line.line_string_literals) do literals[#literals + 1] = literal end
		end
	end)
	if not is_code_read then return { code_texts = {}, line_offsets = {}, code_unmarked_string_count = 1 } end
	local code_texts = renpy_string_literals.find_python_code_texts(source, 0, #source, literals)
	local position, line_offset = 1, 0
	for index, code_text in ipairs(code_texts.python_code_texts) do
		while true do
			local line_break = source:find("\n", position, true)
			if not line_break or line_break > code_text.text_start_byte then break end
			position, line_offset = line_break + 1, line_offset + 1
		end
		line_offsets[index] = line_offset
	end
	return { code_texts = code_texts.python_code_texts, line_offsets = line_offsets, code_unmarked_string_count = code_texts.unmarked_string_count }
end

local function find_compiled_script_texts(pickle, pause)
	--: is(pickle, ParsedPickle); is(pause, Function({}, {}))
	--: returns(FoundCompiledScriptTexts)
	local found_texts, other_string_count, unknown_statement_count = {}, 0, 0 --: is(found_texts, List(FoundCompiledScriptText))
	local function add_text(found_text)
		--: is(found_text, FoundCompiledScriptText)
		--: returns()
		if found_text.found_text == "" and found_text.found_text_role ~= "translation" then return end
		if #found_texts >= game_texts.MAX_GAME_TEXTS_PER_FILE then error("the file has too many texts", 0) end
		found_texts[#found_texts + 1] = found_text
	end
	-- Creating a string takes as long as it is, and many objects can share a long one.
	local text_by_value = {} --: is(text_by_value, Map(Number, String))
	local function find_text(value)
		--: is(value, Optional(Number))
		--: returns(Optional(String))
		if not value or not pickled_objects.is_pickled_text(pickle, value) then return nil end
		local text = text_by_value[value] or pickle.get_bytes(value)
		text_by_value[value] = text
		return text
	end
	local class_name_by_value = {} --: is(class_name_by_value, Map(Number, String))
	local function get_class_name(object)
		--: is(object, Number)
		--: returns(String)
		local class = pickled_objects.find_value_by_role(pickle, object, "class")
		if not class then return "" end
		local class_name = class_name_by_value[class] or pickle.find_class_name(class) or ""
		class_name_by_value[class] = class_name
		return class_name
	end
	-- Returns the numbers of the uses.
	local function list_element_uses(container, max_count)
		--: is(container, Optional(Number)); is(max_count, Number)
		--: returns(List(Number))
		local use_numbers = {} --: is(use_numbers, List(Number))
		if container and pickle.count_uses(container) <= max_count then
			pickled_objects.for_each_pickle_use(pickle, container, function(use, use_number)
				if use.pickle_use_role == "element" then use_numbers[#use_numbers + 1] = use_number end
				return true
			end)
		end
		return use_numbers
	end
	-- The state of an object with slots is a tuple of a dictionary or None, and a dictionary with the slots. Either can have an attribute.
	local function find_attribute_use(object, attribute_name)
		--: is(object, Number); is(attribute_name, String)
		--: returns(Optional(Number))
		local state = pickled_objects.find_value_by_role(pickle, object, "state")
		if not state then return nil end
		local dictionaries = { state }
		if pickle.get_category(state) == "tuple" then
			dictionaries = {} --: is(dictionaries, List(Number))
			for _, use_number in ipairs(list_element_uses(state, 2)) do dictionaries[#dictionaries + 1] = pickle.get_use(use_number).pickle_value end
		end
		for _, dictionary in ipairs(dictionaries) do
			local use_number = pickle.get_category(dictionary) == "dictionary" and pickle.count_uses(dictionary) <= 2 * MAX_STATEMENT_ATTRIBUTES and pickled_objects.find_dictionary_value_use(pickle, dictionary, attribute_name) or nil
			if use_number then return use_number end
		end
		return nil
	end
	local function find_attribute(object, attribute_name)
		--: is(object, Number); is(attribute_name, String)
		--: returns(Optional(Number))
		local use_number = find_attribute_use(object, attribute_name)
		return use_number and pickle.get_use(use_number).pickle_value or nil
	end
	local function get_line_number(value)
		--: is(value, Optional(Number))
		--: returns(Number)
		local digits = value and pickle.get_category(value) == "integer" and pickle.find_decimal_digits(value)
		return digits and #digits < 9 and math.max(0, tonumber(digits) or 0) or 0
	end
	-- The source of an expression (renpy.astsupport.PyExpr, before renpy.ast.PyExpr), which is a text in Python with more arguments, or of a text.
	local function find_expression_argument_uses(value)
		--: is(value, Number)
		--: returns(List(Number))
		if pickle.get_category(value) ~= "object" or not get_class_name(value):find("^renpy%.%w+%.PyExpr$") then return {} end
		return list_element_uses(pickled_objects.find_value_by_role(pickle, value, "arguments"), 16)
	end
	local function find_source_text(value)
		--: is(value, Optional(Number))
		--: returns(Optional(String))
		if not value then return nil end
		local source_use = find_expression_argument_uses(value)[1]
		return find_text(source_use and pickle.get_use(source_use).pickle_value or value)
	end
	local function add_statement_text(role, text_use_number, speaker_name, original_text, line_number)
		--: is(role, game_texts.GameTextRole); is(text_use_number, Optional(Number)); is(speaker_name, Optional(String)); is(original_text, Optional(String)); is(line_number, Number)
		--: returns()
		local text = text_use_number and find_text(pickle.get_use(text_use_number).pickle_value)
		if not text or not text_use_number then return end
		add_text({ found_text = text, found_text_role = role, found_speaker_name = speaker_name, found_original_text = original_text, found_line_number = line_number, found_text_place = { replaced_use_number = text_use_number, containing_code = nil, code_literal_start_byte = 0, code_literal_end_byte = 0 } })
	end

	-- What only other objects say about an object: the language of the dialogue in a translation, which expressions are names and texts in screens, which belong to
	-- a screen, and the checksums that code has besides its source.
	local language_by_statement, role_by_expression, screen_values, hash_uses_by_expression, read_lists = {}, {}, {}, {}, {}
	--: is(language_by_statement, Map(Number, String)); is(role_by_expression, Map(Number, game_texts.GameTextRole)); is(screen_values, Set(Number)); is(hash_uses_by_expression, Map(Number, List(Number))); is(read_lists, Set(Number))
	local dialogue_statements, pending_screen_values, code_objects = {}, {}, {} --: is(dialogue_statements, List(Number)); is(pending_screen_values, List(Number)); is(code_objects, List(Number))
	local function claim_list(list)
		--: is(list, Optional(Number))
		--: returns(List(Number))
		if not list or read_lists[list] then return {} end
		read_lists[list] = true
		return list_element_uses(list, math.huge)
	end
	for object = 1, pickle.pickle_value_count do
		if object % 1024 == 0 then pause() end
		if pickle.get_category(object) == "object" then
			local class_name = get_class_name(object)
			if class_name == "renpy.ast.Say" or class_name == "renpy.ast.TranslateSay" then
				dialogue_statements[#dialogue_statements + 1] = object
				local who = find_attribute(object, "who")
				if who then role_by_expression[who] = "name" end
			elseif class_name == "renpy.ast.Menu" then
				local line_number = get_line_number(find_attribute(object, "linenumber"))
				for _, item_use in ipairs(claim_list(find_attribute(object, "items"))) do
					-- The text, its condition, and the statements that follow, which are missing if it isn't a choice but the text above them.
					local part_uses = list_element_uses(pickle.get_use(item_use).pickle_value, 16)
					local block_use = part_uses[3]
					add_statement_text(block_use and pickle.get_category(pickle.get_use(block_use).pickle_value) == "none" and "dialogue" or "choice", part_uses[1], nil, nil, line_number)
				end
			elseif class_name == "renpy.ast.Translate" then
				local language = find_text(find_attribute(object, "language"))
				if language then
					for _, statement_use in ipairs(claim_list(find_attribute(object, "block"))) do language_by_statement[pickle.get_use(statement_use).pickle_value] = language end
				end
			elseif class_name == "renpy.ast.TranslateString" then
				add_statement_text("translation", find_attribute_use(object, "new"), nil, find_text(find_attribute(object, "old")), get_line_number(find_attribute(object, "linenumber")))
			elseif class_name == "renpy.ast.UserStatement" then
				local statement_source = find_text(find_attribute(object, "line"))
				if not statement_source or not KNOWN_USER_STATEMENTS[statement_source:match("^%s*([%w_]+)") or ""] and statement_source:find("[\"']") then unknown_statement_count = unknown_statement_count + 1 end
			elseif class_name == "renpy.ast.PyCode" then
				code_objects[#code_objects + 1] = object
				local state_uses = list_element_uses(pickled_objects.find_value_by_role(pickle, object, "state"), 16)
				local source_use, hash_use = state_uses[2], state_uses[6]
				if source_use and hash_use then
					local source = pickle.get_use(source_use).pickle_value
					local hash_uses = hash_uses_by_expression[source] or {}
					hash_uses[#hash_uses + 1] = hash_use
					hash_uses_by_expression[source] = hash_uses
				end
			elseif class_name:find("^renpy%.%w+%.PyExpr$") then
				code_objects[#code_objects + 1] = object
			elseif class_name == "renpy.sl2.slast.SLScreen" then
				screen_values[object] = true
				pending_screen_values[#pending_screen_values + 1] = object
			elseif class_name == "renpy.sl2.slast.SLDisplayable" then
				local displayable = find_attribute(object, "displayable")
				if TEXT_DISPLAYABLES[find_text(find_attribute(object, "name")) or ""] or displayable and TEXT_DISPLAYABLES[pickle.find_class_name(displayable) or ""] then
					local positional_arguments = find_attribute(object, "positional")
					local first_argument = positional_arguments and pickle.find_first_use(positional_arguments)
					if first_argument then role_by_expression[pickle.get_use(first_argument).pickle_value] = "interface" end
				end
			end
		end
	end
	local visited_count = 0
	while #pending_screen_values > 0 do
		local value = table.remove(pending_screen_values)
		if not value then break end
		pickled_objects.for_each_pickle_use(pickle, value, function(use)
			visited_count = visited_count + 1
			if visited_count % 4096 == 0 then pause() end
			if not screen_values[use.pickle_value] then
				screen_values[use.pickle_value] = true
				if pickle.count_uses(use.pickle_value) > 0 then pending_screen_values[#pending_screen_values + 1] = use.pickle_value end
			end
			return true
		end)
	end

	for index, statement in ipairs(dialogue_statements) do
		if index % 256 == 0 then pause() end
		local speaker_name = find_source_text(find_attribute(statement, "who"))
		if speaker_name and speaker_name:find("^[\"']") then speaker_name = (find_code_strings(speaker_name).code_texts[1] or { python_text = speaker_name }).python_text end
		local is_translation = language_by_statement[statement] or find_text(find_attribute(statement, "language"))
		add_statement_text(is_translation and "translation" or "dialogue", find_attribute_use(statement, "what"), speaker_name, nil, get_line_number(find_attribute(statement, "linenumber")))
	end

	local code_strings_by_source = {} --: is(code_strings_by_source, Map(Number, PythonCodeStrings))
	for index, object in ipairs(code_objects) do
		if index % 256 == 0 then pause() end
		local argument_uses, line_number, hash_uses, class_name = {}, 0, {}, get_class_name(object) --: is(argument_uses, List(Number)); is(hash_uses, List(Number))
		if class_name == "renpy.ast.PyCode" then
			argument_uses = list_element_uses(pickled_objects.find_value_by_role(pickle, object, "state"), 16)
			local location_use = list_element_uses(argument_uses[3] and pickle.get_use(argument_uses[3]).pickle_value, 16)[2]
			line_number = get_line_number(location_use and pickle.get_use(location_use).pickle_value)
			table.remove(argument_uses, 1)
		else
			argument_uses = find_expression_argument_uses(object)
			line_number = get_line_number(argument_uses[3] and pickle.get_use(argument_uses[3]).pickle_value)
			for _, hash_use in ipairs(hash_uses_by_expression[object] or {}) do hash_uses[#hash_uses + 1] = hash_use end
		end
		if argument_uses[5] then hash_uses[#hash_uses + 1] = argument_uses[5] end
		local source_use = argument_uses[1]
		local source_value = source_use and pickle.get_use(source_use).pickle_value
		-- The source of a PyCode is usually an expression, which is in code_objects itself.
		local source = find_text(source_value)
		if source and source_use and source_value then
			local code_strings = code_strings_by_source[source_value] or find_code_strings(source)
			code_strings_by_source[source_value] = code_strings
			local code, role = { code_source = source, code_use_number = source_use, hash_use_numbers = hash_uses, is_screen_code = screen_values[object] == true }, role_by_expression[object] --: is(code, PickledPythonCode)
			other_string_count = other_string_count + code_strings.code_unmarked_string_count
			for text_index, code_text in ipairs(code_strings.code_texts) do
				local text_role = code_text.python_text_role == "marked for translation" and "interface" or code_text.python_text_role == "character name" and "name" or role
				if text_role then
					add_text({ found_text = code_text.python_text, found_text_role = text_role, found_speaker_name = nil, found_original_text = nil, found_line_number = line_number + (code_strings.line_offsets[text_index] or 0), found_text_place = { replaced_use_number = source_use, containing_code = code, code_literal_start_byte = code_text.text_start_byte, code_literal_end_byte = code_text.text_end_byte } })
				else
					other_string_count = other_string_count + 1
				end
			end
		end
	end

	-- In the order of the script, as the pickle has the code first. Numbers are sorted many times faster than tables.
	local sort_keys = {} --: is(sort_keys, List(Number))
	for index, found_text in ipairs(found_texts) do sort_keys[index] = found_text.found_line_number * 2 ^ 21 + index end
	table.sort(sort_keys)
	local found = { compiled_script_texts = {}, compiled_script_text_places = {}, compiled_script_unmarked_string_count = other_string_count, compiled_script_unknown_statement_count = unknown_statement_count } --: is(found, FoundCompiledScriptTexts)
	for index, sort_key in ipairs(sort_keys) do
		local found_text = found_texts[sort_key % 2 ^ 21]
		if found_text then
			found.compiled_script_texts[index] = { game_text_id = ("%d"):format(index), game_text = found_text.found_text, game_text_role = found_text.found_text_role, speaker_name = found_text.found_speaker_name, text_before_translation = found_text.found_original_text, text_location = ("line %d"):format(found_text.found_line_number) }
			found.compiled_script_text_places[index] = found_text.found_text_place
		end
	end
	return found
end

-- Changes -----------------------------------------------------------------------------------------

-- Returns the changes, and whether code of a screen is among them. Raises an error for the user.
local function create_compiled_script_changes(dependencies, pickle, places, new_text_by_index)
	--: is(dependencies, pickled_objects.PickledFileFormatDependencies); is(pickle, ParsedPickle); is(places, List(CompiledScriptTextPlace)); is(new_text_by_index, Map(Number, String))
	--: returns(List(python_pickle.PickleByteChange), Boolean)
	local byte_changes, changed_codes, text_indexes_by_code_use, is_screen_changed = {}, {}, {}, false
	--: is(byte_changes, List(python_pickle.PickleByteChange)); is(changed_codes, List(PickledPythonCode)); is(text_indexes_by_code_use, Map(Number, List(Number)))
	local function replace_use(use_number, new_value)
		--: is(use_number, Number); is(new_value, python_pickle.NewPickleValue)
		--: returns()
		for _, byte_change in ipairs(python_pickle.create_use_replacement_changes(pickle.get_use(use_number), dependencies.encode_pickle_value(new_value))) do byte_changes[#byte_changes + 1] = byte_change end
	end
	for index, place in ipairs(places) do
		local new_text, code = new_text_by_index[index], place.containing_code
		if new_text then
			if not json.is_utf8(new_text) then error("the text isn't valid UTF-8", 0) end
			if code then
				local text_indexes = text_indexes_by_code_use[code.code_use_number] or {}
				if #text_indexes == 0 then changed_codes[#changed_codes + 1] = code end
				text_indexes[#text_indexes + 1] = index
				text_indexes_by_code_use[code.code_use_number] = text_indexes
			else
				replace_use(place.replaced_use_number, { discriminator = "text", new_pickle_text = new_text, is_new_python_2_string = false })
			end
		end
	end
	for _, code in ipairs(changed_codes) do
		local parts, position = {}, 0 --: is(parts, List(String))
		-- A text that is later in the code has the same line number or a higher one, so the places are in the order of the code.
		for _, text_index in ipairs(text_indexes_by_code_use[code.code_use_number] or {}) do
			local place = places[text_index]
			if place then
				parts[#parts + 1] = code.code_source:sub(position + 1, place.code_literal_start_byte)
				parts[#parts + 1] = renpy_string_literals.encode_python_literal(new_text_by_index[text_index] or "")
				position = place.code_literal_end_byte
			end
		end
		parts[#parts + 1] = code.code_source:sub(position + 1)
		local new_source = table.concat(parts)
		replace_use(code.code_use_number, { discriminator = "text", new_pickle_text = new_source, is_new_python_2_string = false })
		for _, hash_use_number in ipairs(code.hash_use_numbers) do
			if pickle.get_category(pickle.get_use(hash_use_number).pickle_value) == "integer" then replace_use(hash_use_number, { discriminator = "integer", new_decimal_digits = ("%.0f"):format(calculate_code_hash(new_source)) }) end
		end
		is_screen_changed = is_screen_changed or code.is_screen_code
	end
	return byte_changes, is_screen_changed
end

function M.create_renpy_compiled_script_text_format(dependencies)
	--: is(dependencies, pickled_objects.PickledFileFormatDependencies)
	--: returns(game_texts.GameTextFormat)
	return { text_format_name = "Ren'Py compiled script", is_text_file_recognized = function(named_file, callback)
		return named_file.game_file.read_part({ from_byte = 0, byte_count = HEADER_BYTES }, function(result)
			if result.discriminator ~= "done" then return callback(result) end
			local is_recognized = result.value:sub(1, #RPYC2_HEADER) == RPYC2_HEADER
			if not is_recognized and named_file.game_file_name:find("%.rpym?c$") then
				pcall(function() is_recognized = dependencies.zlib_data_codec.decompress_zlib_data_beginning(result.value, 1):sub(1, 1) == "\128" end)
			end
			callback(results.success(is_recognized))
		end)
	end, read_text_file = function(named_file, callback)
		local operation_sequence = results.create_operation_sequence()
		operation_sequence.set_current_operation(files.read_whole_file(named_file.game_file, function(content_result)
			if content_result.discriminator ~= "done" then return callback(content_result) end
			local content, text_file = content_result.value, nil --: is(text_file, Optional(game_texts.GameTextFile))
			operation_sequence.set_current_operation(dependencies.run_computation_in_slices(function(pause)
				local slot, pickle_bytes = read_rpyc_pickle(dependencies, content, pause)
				local pickle, error_message = dependencies.parse_pickle(pickle_bytes, pause)
				if not pickle then error(error_message or "the compiled script is damaged", 0) end
				local found = find_compiled_script_texts(pickle, pause)
				text_file = { unread_text_losses = renpy_text_losses.create_unread_text_losses(found.compiled_script_unknown_statement_count, found.compiled_script_unmarked_string_count), list_game_texts = game_texts.create_game_text_list_function(dependencies.game_file_event_loop, found.compiled_script_texts), create_changed_text_content = function(changes, change_callback)
					local new_content, data_losses = content, {} --: is(data_losses, List(results.DataLoss))
					return dependencies.run_computation_in_slices(function(pause_changes)
						local new_text_by_index = game_texts.index_game_text_changes(#found.compiled_script_texts, changes)
						if next(new_text_by_index) == nil then return end
						local byte_changes, is_screen_changed = create_compiled_script_changes(dependencies, pickle, found.compiled_script_text_places, new_text_by_index)
						local new_pickle = python_pickle.apply_byte_changes(pickle, byte_changes)
						pause_changes()
						new_content = replace_rpyc_slot(content, slot, dependencies.zlib_data_codec.compress_zlib_data(new_pickle, pause_changes))
						data_losses = renpy_text_losses.create_translation_data_losses(found.compiled_script_texts, new_text_by_index, slot.slot_number == 1)
						-- The game keeps prepared screens in game/cache/screens.rpyb, for as long as the checksums of all scripts stay the same.
						if is_screen_changed and slot.slot_header_byte then
							new_content = new_content:sub(1, -SCRIPT_DIGEST_BYTES - 1) .. hash.md5(new_content)
							data_losses[#data_losses + 1] = { recognized_cause = nil, lost_item_description = "the changes, if the game also has the script that this file was compiled from", identifying_content = nil, reason = "the game then compiles that script again. Change the script (*.rpy) instead", changes_missing_since_unix_seconds = nil }
						end
					end, function(result)
						if result.discriminator ~= "done" then return change_callback(result) end
						change_callback(results.success_with_data_losses(new_content, data_losses))
					end)
				end }
			end, function(result)
				if result.discriminator ~= "done" then return callback(result) end
				callback(text_file and results.success(text_file) or results.failed("the compiled script can't be read"))
			end))
		end))
		return operation_sequence.operation
	end }
end

return M
