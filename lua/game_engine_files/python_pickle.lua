-- Reads and changes Python pickles without executing them: https://docs.python.org/3/library/pickletools.html, and Lib/pickletools.py of
-- CPython, which describes each opcode. A class or function that a pickle names is only a name here, and an object is the class, arguments,
-- state and items that the pickle gives it.
--
-- Supports what the pickle modules of Python 2 and 3 write with the protocols 2 to 5. Of the numbers that older protocols write as lines of
-- text, only INT is supported, which cPickle of Python 2 also writes in protocol 2, for integers of more than 32 bits.
--
-- create_python_pickle_reader(memory) -> parse_pickle(pickle_bytes, pause) -> ParsedPickle, or nil and an error message
-- pause(): Called regularly, as a large pickle takes seconds.
--
-- A ParsedPickle consists of values and of uses of values, both numbered from 1. A value can have several uses: a pickle can refer to an
-- earlier value, and the objects in it can contain each other. So whoever follows uses has to expect cycles, and the same value millions of
-- times.
--
-- A change only inserts opcodes, and replaces an opcode that adds an item. What the pickle builds already is still built, and then dropped
-- with POP. So all references between values stay valid, and every other byte stays as it is.
local memories = require("bind.memory")

local M = {}

--: local Int32s = memories.Int32s

local byte, char, floor = string.byte, string.char, math.floor

-- More than a file of 256 MB needs that a program has written. They limit the memory to about 700 MB.
local MAX_VALUES, MAX_VALUE_USES, MAX_STACK_DEPTH = 2 ^ 23, 2 ^ 24, 2 ^ 23
local OPCODES_BETWEEN_PAUSES = 8192
-- CPython refuses to convert longer integers to decimal digits as well, since that takes quadratic time.
local MAX_DECIMAL_DIGITS = 4300

-- How a use belongs to the value that contains it. An item of a dictionary is a "dictionary key" followed by a "dictionary value".
--: PickleUseRole = OneOf("element", "dictionary key", "dictionary value", "class", "arguments", "keyword arguments", "state", "module name", "qualified name")
local ROLES = { "element", "dictionary key", "dictionary value", "class", "arguments", "keyword arguments", "state", "module name", "qualified name" } --: is(ROLES, List(PickleUseRole))
local ELEMENT, DICTIONARY_KEY, DICTIONARY_VALUE, CLASS, ARGUMENTS, KEYWORD_ARGUMENTS, STATE, MODULE_NAME, QUALIFIED_NAME = 1, 2, 3, 4, 5, 6, 7, 8, 9

-- "object": What a class or function returns that the pickle calls. "class or function": Only its name. "uninterpreted": A reference that only the
-- program that wrote the pickle can resolve.
--: PickleValueCategory = OneOf("text", "bytes", "integer", "float", "boolean", "none", "list", "tuple", "dictionary", "set", "frozen set", "object", "class or function", "uninterpreted")
local CATEGORIES = { "text", "bytes", "integer", "float", "boolean", "none", "list", "tuple", "dictionary", "set", "frozen set", "object", "class or function", "uninterpreted" } --: is(CATEGORIES, List(PickleValueCategory))
local TEXT, BYTES, INTEGER, FLOAT, BOOLEAN, NONE, LIST, TUPLE, DICTIONARY, SET, FROZEN_SET, OBJECT, CLASS_OR_FUNCTION, UNINTERPRETED = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14

-- pickle_value: The number of the value. use_end_byte: The offset behind the opcodes that leave the value on the stack. adding_opcode_end_byte: The offset
-- behind the opcode that adds only this item, or nil if one opcode adds several, or if it isn't an item.
--: PickleValueUse = { pickle_value = Number, pickle_use_role = PickleUseRole, use_end_byte = Number, adding_opcode_end_byte = Optional(Number) }
-- One change of the bytes: inserts text before the byte with this offset, after replacing so many bytes (0 or 1) there. Of several at the same offset,
-- those with a lower insertion_rank come first, and then those that are earlier in the list.
--: PickleByteChange = { changed_byte_offset = Number, replaced_byte_count = Number, inserted_bytes = String, insertion_rank = Number }
--: PickleFrame = { frame_start_byte = Number, frame_end_byte = Number }
-- get_category(value). find_class_name(value): "module.name" of a class or function, or that of the class or function that made an object; nil if it's
--   something else.
-- count_uses(value): How many uses the value contains. find_first_use(value), find_next_use(use_number): The number of a use, or nil after the last one.
-- get_use(use_number).
-- get_text(value), get_bytes(value), get_float(value), get_boolean(value): Only for values of this category. get_bytes also returns the bytes of a text.
-- find_decimal_digits(value): An integer in decimal, or nil if it's too long.
-- is_python_2_string(value): Whether Python 2 wrote these bytes as a `str`, which Python 3 reads as a text.
-- get_creation_end_byte(value): The offset behind the opcode that made a list, dictionary, set or object, when it was still empty.
-- protocol_version: 0 if the pickle doesn't say it. root_use: The use that is the result of the pickle.
local ParsedPickle = {} --: is_interface(ParsedPickle)
ParsedPickle.pickle_bytes = {} --: is_interface_field(ParsedPickle.pickle_bytes, String)
ParsedPickle.pickle_protocol_version = {} --: is_interface_field(ParsedPickle.pickle_protocol_version, Number)
ParsedPickle.pickle_value_count = {} --: is_interface_field(ParsedPickle.pickle_value_count, Number)
ParsedPickle.root_use = {} --: is_interface_field(ParsedPickle.root_use, PickleValueUse)
ParsedPickle.pickle_frames = {} --: is_interface_field(ParsedPickle.pickle_frames, List(PickleFrame))
function ParsedPickle.get_category(pickle_value)
	--: is(pickle_value, Number)
	--: returns(PickleValueCategory)
end
function ParsedPickle.find_class_name(pickle_value)
	--: is(pickle_value, Number)
	--: returns(Optional(String))
end
function ParsedPickle.count_uses(pickle_value)
	--: is(pickle_value, Number)
	--: returns(Number)
end
function ParsedPickle.find_first_use(pickle_value)
	--: is(pickle_value, Number)
	--: returns(Optional(Number))
end
function ParsedPickle.find_next_use(use_number)
	--: is(use_number, Number)
	--: returns(Optional(Number))
end
function ParsedPickle.get_use(use_number)
	--: is(use_number, Number)
	--: returns(PickleValueUse)
end
function ParsedPickle.get_bytes(pickle_value)
	--: is(pickle_value, Number)
	--: returns(String)
end
function ParsedPickle.get_float(pickle_value)
	--: is(pickle_value, Number)
	--: returns(Number)
end
function ParsedPickle.get_boolean(pickle_value)
	--: is(pickle_value, Number)
	--: returns(Boolean)
end
function ParsedPickle.find_decimal_digits(pickle_value)
	--: is(pickle_value, Number)
	--: returns(Optional(String))
end
function ParsedPickle.is_python_2_string(pickle_value)
	--: is(pickle_value, Number)
	--: returns(Boolean)
end
function ParsedPickle.get_creation_end_byte(pickle_value)
	--: is(pickle_value, Number)
	--: returns(Number)
end
M.ParsedPickle = ParsedPickle

-- Numbers ----------------------------------------------------------------------------------------

local function read_unsigned(bytes, offset, byte_count)
	--: is(bytes, String); is(offset, Number); is(byte_count, Number)
	--: returns(Number)
	local value = 0
	for position = offset + byte_count, offset + 1, -1 do value = value * 256 + (byte(bytes, position) or 0) end
	return value
end

local function encode_unsigned(value, byte_count)
	--: is(value, Number); is(byte_count, Number)
	--: returns(String)
	local parts = {} --: is(parts, List(String))
	for index = 1, byte_count do
		parts[index] = char(value % 256)
		value = floor(value / 256)
	end
	return table.concat(parts)
end

-- The digits of an integer in two's complement, the least significant byte first.
local function decimal_digits_from_twos_complement(bytes)
	--: is(bytes, String)
	--: returns(Optional(String))
	if #bytes == 0 then return "0" end
	if #bytes * 2.41 > MAX_DECIMAL_DIGITS + 3 then return nil end
	local is_negative = (byte(bytes, -1) or 0) >= 128
	-- Groups of seven decimal digits, the least significant one first.
	local groups, carry = { 0 }, is_negative and 1 or 0
	local magnitude_bytes = {} --: is(magnitude_bytes, List(Number))
	for index = 1, #bytes do
		local value = byte(bytes, index) or 0
		if is_negative then
			value = 255 - value + carry
			carry = value > 255 and 1 or 0
			value = value % 256
		end
		magnitude_bytes[index] = value
	end
	if carry > 0 and is_negative then magnitude_bytes[#magnitude_bytes + 1] = 1 end
	for index = #magnitude_bytes, 1, -1 do
		local remainder = magnitude_bytes[index] or 0
		for group_index = 1, #groups do
			local value = (groups[group_index] or 0) * 256 + remainder
			groups[group_index] = value % 10000000
			remainder = floor(value / 10000000)
		end
		if remainder > 0 then groups[#groups + 1] = remainder end
	end
	local parts = { is_negative and "-" or "", ("%d"):format(groups[#groups] or 0) }
	for group_index = #groups - 1, 1, -1 do parts[#parts + 1] = ("%07d"):format(groups[group_index] or 0) end
	local digits = table.concat(parts)
	return #digits <= MAX_DECIMAL_DIGITS and digits or nil
end

local function twos_complement_from_decimal_digits(digits)
	--: is(digits, String)
	--: returns(String)
	local is_negative = digits:sub(1, 1) == "-"
	local magnitude_bytes = { 0 }
	for digit in digits:gmatch("%d") do
		local carry = tonumber(digit) or 0
		for index = 1, #magnitude_bytes do
			local value = (magnitude_bytes[index] or 0) * 10 + carry
			magnitude_bytes[index] = value % 256
			carry = floor(value / 256)
		end
		if carry > 0 then magnitude_bytes[#magnitude_bytes + 1] = carry end
	end
	-- A byte for the sign.
	magnitude_bytes[#magnitude_bytes + 1] = 0
	local parts, carry = {}, 1
	--: is(parts, List(String))
	for index, value in ipairs(magnitude_bytes) do
		if is_negative then
			value = 255 - value + carry
			carry = value > 255 and 1 or 0
			value = value % 256
		end
		parts[index] = char(value)
	end
	-- The shortest form, as Python writes it.
	local last = #parts
	while last > 1 do
		local sign_byte, byte_before = byte(parts[last] or ""), byte(parts[last - 1] or "") or 0
		if sign_byte == 0 and byte_before < 128 or sign_byte == 255 and byte_before >= 128 then last = last - 1 else break end
	end
	return last == 1 and parts[1] == "\0" and "" or table.concat(parts, "", 1, last)
end

-- Changing ---------------------------------------------------------------------------------------

-- decimal_digits: With "-" in front of a negative number. is_python_2_string: Writes it as a `str` of Python 2.
--: NewPickleValue = OneOf(
--:   { discriminator = "text", new_pickle_text = String, is_new_python_2_string = Boolean },
--:   { discriminator = "integer", new_decimal_digits = String },
--:   { discriminator = "float", new_number = Number },
--:   { discriminator = "boolean", new_boolean = Boolean },
--:   { discriminator = "none" }
--: )

local POP, APPEND, SETITEM = "0", "a", "s"
M.INSERTION_RANK_OF_ADDED_ITEM, M.INSERTION_RANK_OF_REPLACEMENT, M.INSERTION_RANK_BEHIND_ITEM = 1, 2, 3

-- Returns the opcodes that leave the value on the stack. Python 2.7 and all versions of Python 3 support them.
function M.create_pickle_value_encoder(memory)
	--: is(memory, memories.Memory)
	--: returns(Function({ NewPickleValue }, { String }))
	return function(new_value)
		if new_value.discriminator == "text" then
			local text = new_value.new_pickle_text
			return (new_value.is_new_python_2_string and "T" or "X") .. encode_unsigned(#text, 4) .. text
		elseif new_value.discriminator == "integer" then
			local integer_bytes = twos_complement_from_decimal_digits(new_value.new_decimal_digits)
			if #integer_bytes <= 4 then
				local fill = (byte(integer_bytes, -1) or 0) >= 128 and "\255" or "\0"
				return "J" .. integer_bytes .. fill:rep(4 - #integer_bytes)
			end
			if #integer_bytes < 256 then return "\138" .. char(#integer_bytes) .. integer_bytes end
			return "\139" .. encode_unsigned(#integer_bytes, 4) .. integer_bytes
		elseif new_value.discriminator == "float" then
			local doubles = memory.Doubles(1)
			doubles:set(0, new_value.new_number)
			return "G" .. doubles:bytes():text(0, 8):reverse()
		elseif new_value.discriminator == "boolean" then
			return new_value.new_boolean and "\136" or "\137"
		end
		return "N"
	end
end

-- The use gets another value. Other uses of the old value keep it.
function M.create_use_replacement_changes(pickle_use, encoded_value)
	--: is(pickle_use, PickleValueUse); is(encoded_value, String)
	--: returns(List(PickleByteChange))
	return { { changed_byte_offset = pickle_use.use_end_byte, replaced_byte_count = 0, inserted_bytes = POP .. encoded_value, insertion_rank = M.INSERTION_RANK_OF_REPLACEMENT } }
end

-- item_uses: The element, or the key and the value.
function M.create_item_removal_changes(item_uses)
	--: is(item_uses, List(PickleValueUse))
	--: returns(List(PickleByteChange))
	local last_use = item_uses[#item_uses]
	if not last_use then return {} end
	local adding_opcode_end_byte = last_use.adding_opcode_end_byte
	if adding_opcode_end_byte then
		local changes = { { changed_byte_offset = adding_opcode_end_byte - 1, replaced_byte_count = 1, inserted_bytes = POP:rep(#item_uses), insertion_rank = M.INSERTION_RANK_OF_REPLACEMENT } } --: is(changes, List(PickleByteChange))
		return changes
	end
	return { { changed_byte_offset = last_use.use_end_byte, replaced_byte_count = 0, inserted_bytes = POP:rep(#item_uses), insertion_rank = M.INSERTION_RANK_OF_REPLACEMENT } }
end

-- preceding_use: The element, or the value of the item, after which the new one is inserted, or nil to insert it before all others.
-- encoded_uses: The element, or the key and the value. container: A list, set or dictionary, or an object that behaves like a list or dictionary.
function M.create_item_insertion_changes(parsed_pickle, container, preceding_use, encoded_uses)
	--: is(parsed_pickle, ParsedPickle); is(container, Number); is(preceding_use, Optional(PickleValueUse)); is(encoded_uses, List(String))
	--: returns(List(PickleByteChange))
	local adding_opcode, item = #encoded_uses == 1 and APPEND or SETITEM, table.concat(encoded_uses)
	-- Only ADDITEMS adds to a set, and it takes all above a MARK.
	if parsed_pickle.get_category(container) == "set" and not preceding_use then return { { changed_byte_offset = parsed_pickle.get_creation_end_byte(container), replaced_byte_count = 0, inserted_bytes = "(" .. item .. "\144", insertion_rank = M.INSERTION_RANK_OF_ADDED_ITEM } } end
	if not preceding_use then return { { changed_byte_offset = parsed_pickle.get_creation_end_byte(container), replaced_byte_count = 0, inserted_bytes = item .. adding_opcode, insertion_rank = M.INSERTION_RANK_OF_ADDED_ITEM } } end
	local adding_opcode_end_byte = preceding_use.adding_opcode_end_byte
	if adding_opcode_end_byte then return { { changed_byte_offset = adding_opcode_end_byte, replaced_byte_count = 0, inserted_bytes = item .. adding_opcode, insertion_rank = M.INSERTION_RANK_OF_ADDED_ITEM } } end
	return { { changed_byte_offset = preceding_use.use_end_byte, replaced_byte_count = 0, inserted_bytes = item, insertion_rank = M.INSERTION_RANK_BEHIND_ITEM } }
end

-- Returns the changed pickle.
function M.apply_byte_changes(parsed_pickle, byte_changes)
	--: is(parsed_pickle, ParsedPickle); is(byte_changes, List(PickleByteChange))
	--: returns(String)
	local sorted_changes, bytes = {}, parsed_pickle.pickle_bytes
	--: is(sorted_changes, List(PickleByteChange))
	for index, change in ipairs(byte_changes) do sorted_changes[index] = change end
	-- It's stable.
	table.sort(sorted_changes, function(first, second)
		if first.changed_byte_offset ~= second.changed_byte_offset then return first.changed_byte_offset < second.changed_byte_offset end
		return first.insertion_rank < second.insertion_rank
	end)
	-- A frame says how many bytes it has (PEP 3154), so that has to become the new number. What is inserted where a frame ends belongs to it.
	local all_changes, change_index = {}, 1
	--: is(all_changes, List(PickleByteChange))
	local function add_changes_up_to(last_offset)
		--: is(last_offset, Number)
		--: returns(Number)
		local added_byte_count = 0
		while true do
			local change = sorted_changes[change_index]
			if not change or change.changed_byte_offset > last_offset then return added_byte_count end
			all_changes[#all_changes + 1] = change
			added_byte_count = added_byte_count + #change.inserted_bytes - change.replaced_byte_count
			change_index = change_index + 1
		end
	end
	for _, frame in ipairs(parsed_pickle.pickle_frames) do
		add_changes_up_to(frame.frame_start_byte - 9)
		local length_index = #all_changes + 1
		all_changes[length_index] = { changed_byte_offset = frame.frame_start_byte - 8, replaced_byte_count = 8, inserted_bytes = "", insertion_rank = 0 }
		local added_byte_count = add_changes_up_to(frame.frame_end_byte)
		all_changes[length_index] = { changed_byte_offset = frame.frame_start_byte - 8, replaced_byte_count = 8, inserted_bytes = encode_unsigned(frame.frame_end_byte - frame.frame_start_byte + added_byte_count, 8), insertion_rank = 0 }
	end
	add_changes_up_to(#bytes)
	local parts, copied_byte_count = {}, 0
	--: is(parts, List(String))
	for _, change in ipairs(all_changes) do
		parts[#parts + 1] = bytes:sub(copied_byte_count + 1, change.changed_byte_offset)
		parts[#parts + 1] = change.inserted_bytes
		copied_byte_count = change.changed_byte_offset + change.replaced_byte_count
	end
	parts[#parts + 1] = bytes:sub(copied_byte_count + 1)
	return table.concat(parts)
end

-- Reading ----------------------------------------------------------------------------------------

--: GrowingInt32List = { growing_list_item_count = Number, int32_items = Int32s }

-- What an opcode pushes that is followed by its value: the category, and how many bytes the opcode and the length have. length_byte_count: 0 if the value
-- has a fixed size, which is value_byte_count then.
--: LiteralOpcode = { literal_category = Number, length_byte_count = Number, value_byte_count = Number }
local LITERAL_OPCODES = {
	N = { literal_category = NONE, length_byte_count = 0, value_byte_count = 0 },
	["\136"] = { literal_category = BOOLEAN, length_byte_count = 0, value_byte_count = 0 },
	["\137"] = { literal_category = BOOLEAN, length_byte_count = 0, value_byte_count = 0 },
	J = { literal_category = INTEGER, length_byte_count = 0, value_byte_count = 4 },
	K = { literal_category = INTEGER, length_byte_count = 0, value_byte_count = 1 },
	M = { literal_category = INTEGER, length_byte_count = 0, value_byte_count = 2 },
	["\138"] = { literal_category = INTEGER, length_byte_count = 1, value_byte_count = 0 },
	["\139"] = { literal_category = INTEGER, length_byte_count = 4, value_byte_count = 0 },
	G = { literal_category = FLOAT, length_byte_count = 0, value_byte_count = 8 },
	T = { literal_category = BYTES, length_byte_count = 4, value_byte_count = 0 },
	U = { literal_category = BYTES, length_byte_count = 1, value_byte_count = 0 },
	B = { literal_category = BYTES, length_byte_count = 4, value_byte_count = 0 },
	C = { literal_category = BYTES, length_byte_count = 1, value_byte_count = 0 },
	["\142"] = { literal_category = BYTES, length_byte_count = 8, value_byte_count = 0 },
	["\150"] = { literal_category = BYTES, length_byte_count = 8, value_byte_count = 0 },
	X = { literal_category = TEXT, length_byte_count = 4, value_byte_count = 0 },
	["\140"] = { literal_category = TEXT, length_byte_count = 1, value_byte_count = 0 },
	["\141"] = { literal_category = TEXT, length_byte_count = 8, value_byte_count = 0 },
	-- The extension registry (PEP 307), which nothing uses.
	["\130"] = { literal_category = UNINTERPRETED, length_byte_count = 0, value_byte_count = 1 },
	["\131"] = { literal_category = UNINTERPRETED, length_byte_count = 0, value_byte_count = 2 },
	["\132"] = { literal_category = UNINTERPRETED, length_byte_count = 0, value_byte_count = 4 },
}
--: is(LITERAL_OPCODES, Map(String, LiteralOpcode))

--: ParsePickle = Function({ String, Function({}, {}) }, { ParsedPickle, Nil }, { Nil, String })

function M.create_python_pickle_reader(memory)
	--: is(memory, memories.Memory)
	--: returns(ParsePickle)
	local literal_opcodes = {} --: is(literal_opcodes, Map(Number, LiteralOpcode))
	for opcode, literal_opcode in pairs(LITERAL_OPCODES) do literal_opcodes[byte(opcode) or 0] = literal_opcode end

	local function create_int32_list()
		--: returns(GrowingInt32List)
		return { growing_list_item_count = 0, int32_items = memory.Int32s(256) }
	end
	local function append_int32(list, item)
		--: is(list, GrowingInt32List); is(item, Number)
		--: returns()
		local count = list.growing_list_item_count
		local items = list.int32_items
		if count == items:size() then
			local larger_items = memory.Int32s(count * 2)
			larger_items:copy(0, items, 0, count)
			list.int32_items = larger_items
			items = larger_items
		end
		items:set(count, item)
		list.growing_list_item_count = count + 1
	end

	-- Raises an error message for a pickle that is damaged or not supported.
	local function parse(bytes, pause)
		--: is(bytes, String); is(pause, Function({}, {}))
		--: returns(ParsedPickle)
		-- By value.
		local value_offsets, value_categories, first_uses, last_uses, use_counts, creation_ends = create_int32_list(), create_int32_list(), create_int32_list(), create_int32_list(), create_int32_list(), create_int32_list()
		-- By use. added_ends: PickleValueUse.adding_opcode_end_byte, or 0.
		local used_values, use_ends, use_roles, next_uses, added_ends = create_int32_list(), create_int32_list(), create_int32_list(), create_int32_list(), create_int32_list()
		-- stack_ends: The offset behind the last opcode that changed the value or what it's known by.
		local stack_values, stack_ends, depth = create_int32_list(), create_int32_list(), 0
		-- marks: The stack depth at each MARK that is still there.
		local marks, memo, memo_count, frames = create_int32_list(), {}, 0, {}
		--: is(memo, Map(Number, Number)); is(frames, List(PickleFrame))
		local byte_count, offset, protocol_version = #bytes, 0, 0
		-- Offsets from the last opcode.
		local opcode_offset, opcode_end = 0, 0

		local function fail(error_message)
			--: is(error_message, String)
			--: returns()
			error(("%s (at byte %d of the pickle)"):format(error_message, opcode_offset), 0)
		end
		local function require_bytes(count)
			--: is(count, Number)
			--: returns()
			if offset + count > byte_count then fail("it ends too early") end
		end
		local function set_top(value)
			--: is(value, Number)
			--: returns()
			if depth > stack_values.growing_list_item_count then
				append_int32(stack_values, value)
				append_int32(stack_ends, 0)
			else
				stack_values.int32_items:set(depth - 1, value)
			end
		end
		local function push_value(value)
			--: is(value, Number)
			--: returns()
			if depth >= MAX_STACK_DEPTH then fail("it's nested too deeply") end
			depth = depth + 1
			set_top(value)
		end
		local function create_value(category)
			--: is(category, Number)
			--: returns(Number)
			if value_offsets.growing_list_item_count >= MAX_VALUES then fail("it has too many values") end
			append_int32(value_offsets, opcode_offset)
			append_int32(value_categories, category)
			append_int32(first_uses, 0)
			append_int32(last_uses, 0)
			append_int32(use_counts, 0)
			append_int32(creation_ends, offset)
			return value_offsets.growing_list_item_count
		end
		local function get_mark_depth()
			--: returns(Number)
			return marks.growing_list_item_count > 0 and marks.int32_items:get(marks.growing_list_item_count - 1) or 0
		end
		-- Fails if there aren't so many values above the last MARK.
		local function require_values(count)
			--: is(count, Number)
			--: returns()
			if depth - get_mark_depth() < count then fail("an opcode lacks a value") end
		end
		local function pop_mark()
			--: returns(Number)
			if marks.growing_list_item_count == 0 then fail("an opcode lacks its MARK") end
			local mark_depth = get_mark_depth()
			marks.growing_list_item_count = marks.growing_list_item_count - 1
			return mark_depth
		end
		local function get_top_value()
			--: returns(Number)
			require_values(1)
			return stack_values.int32_items:get(depth - 1)
		end
		-- stack_index: From 1.
		local function add_use(container, stack_index, role, added_end)
			--: is(container, Number); is(stack_index, Number); is(role, Number); is(added_end, Number)
			--: returns()
			if used_values.growing_list_item_count >= MAX_VALUE_USES then fail("it has too many values") end
			append_int32(used_values, stack_values.int32_items:get(stack_index - 1))
			append_int32(use_ends, stack_ends.int32_items:get(stack_index - 1))
			append_int32(use_roles, role)
			append_int32(next_uses, 0)
			append_int32(added_ends, added_end)
			local use = used_values.growing_list_item_count
			local last_use = last_uses.int32_items:get(container - 1)
			if last_use == 0 then first_uses.int32_items:set(container - 1, use) else next_uses.int32_items:set(last_use - 1, use) end
			last_uses.int32_items:set(container - 1, use)
			use_counts.int32_items:set(container - 1, use_counts.int32_items:get(container - 1) + 1)
		end
		local function add_elements(container, first_stack_index)
			--: is(container, Number); is(first_stack_index, Number)
			--: returns()
			for stack_index = first_stack_index, depth do add_use(container, stack_index, ELEMENT, 0) end
		end
		local function add_dictionary_items(container, first_stack_index)
			--: is(container, Number); is(first_stack_index, Number)
			--: returns()
			if (depth - first_stack_index + 1) % 2 ~= 0 then fail("a dictionary has a key without a value") end
			for stack_index = first_stack_index, depth, 2 do
				add_use(container, stack_index, DICTIONARY_KEY, 0)
				add_use(container, stack_index + 1, DICTIONARY_VALUE, 0)
			end
		end
		-- A container made of what is above this depth.
		local function create_container(category, remaining_depth, add_items)
			--: is(category, Number); is(remaining_depth, Number); is(add_items, Function({ Number, Number }, {}))
			--: returns()
			local container = create_value(category)
			add_items(container, remaining_depth + 1)
			depth = remaining_depth
			push_value(container)
		end
		local function add_items_above_mark(add_items)
			--: is(add_items, Function({ Number, Number }, {}))
			--: returns()
			local mark_depth = pop_mark()
			if mark_depth - get_mark_depth() < 1 then fail("an opcode lacks a value") end
			add_items(stack_values.int32_items:get(mark_depth - 1), mark_depth + 1)
			depth = mark_depth
		end
		-- An object made of the topmost values, which have these roles.
		local function create_object(roles)
			--: is(roles, List(Number))
			--: returns()
			require_values(#roles)
			local object = create_value(OBJECT)
			for index, role in ipairs(roles) do add_use(object, depth - #roles + index, role, 0) end
			depth = depth - #roles
			push_value(object)
		end
		local function put_memo(memo_index)
			--: is(memo_index, Number)
			--: returns()
			if memo[memo_index] == nil then memo_count = memo_count + 1 end
			memo[memo_index] = get_top_value()
		end
		local function push_memo(memo_index)
			--: is(memo_index, Number)
			--: returns()
			local value = memo[memo_index]
			if value then push_value(value) else fail("it refers to a value that it doesn't have") end
		end
		local function skip_line()
			--: returns()
			local line_end = bytes:find("\n", offset + 1, true)
			if line_end then offset = line_end else fail("it ends too early") end
		end

		local is_finished = false
		local handlers = {
			["("] = function()
				if marks.growing_list_item_count >= MAX_STACK_DEPTH then fail("it's nested too deeply") end
				append_int32(marks, depth)
			end,
			["."] = function()
				require_values(1)
				if depth ~= 1 or marks.growing_list_item_count > 0 then fail("it has more than one result") end
				is_finished = true
			end,
			["0"] = function()
				if marks.growing_list_item_count > 0 and get_mark_depth() == depth then pop_mark() else
					require_values(1)
					depth = depth - 1
				end
			end,
			["1"] = function() depth = pop_mark() end,
			I = function()
				skip_line()
				local digits = bytes:sub(opcode_offset + 2, offset - 1)
				if digits == "00" or digits == "01" then push_value(create_value(BOOLEAN))
				elseif digits:find("^%-?%d+$") and #digits <= MAX_DECIMAL_DIGITS then push_value(create_value(INTEGER))
				else fail("a number is damaged") end
			end,
			["]"] = function() push_value(create_value(LIST)) end,
			[")"] = function() push_value(create_value(TUPLE)) end,
			["}"] = function() push_value(create_value(DICTIONARY)) end,
			["\143"] = function() push_value(create_value(SET)) end,
			l = function() create_container(LIST, pop_mark(), add_elements) end,
			t = function() create_container(TUPLE, pop_mark(), add_elements) end,
			d = function() create_container(DICTIONARY, pop_mark(), add_dictionary_items) end,
			["\145"] = function() create_container(FROZEN_SET, pop_mark(), add_elements) end,
			["\133"] = function()
				require_values(1)
				create_container(TUPLE, depth - 1, add_elements)
			end,
			["\134"] = function()
				require_values(2)
				create_container(TUPLE, depth - 2, add_elements)
			end,
			["\135"] = function()
				require_values(3)
				create_container(TUPLE, depth - 3, add_elements)
			end,
			a = function()
				require_values(2)
				add_use(stack_values.int32_items:get(depth - 2), depth, ELEMENT, offset)
				depth = depth - 1
			end,
			e = function() add_items_above_mark(add_elements) end,
			["\144"] = function() add_items_above_mark(add_elements) end,
			s = function()
				require_values(3)
				local container = stack_values.int32_items:get(depth - 3)
				add_use(container, depth - 1, DICTIONARY_KEY, 0)
				add_use(container, depth, DICTIONARY_VALUE, offset)
				depth = depth - 2
			end,
			u = function() add_items_above_mark(add_dictionary_items) end,
			c = function()
				skip_line()
				skip_line()
				push_value(create_value(CLASS_OR_FUNCTION))
			end,
			["\147"] = function()
				require_values(2)
				local class = create_value(CLASS_OR_FUNCTION)
				add_use(class, depth - 1, MODULE_NAME, 0)
				add_use(class, depth, QUALIFIED_NAME, 0)
				depth = depth - 2
				push_value(class)
			end,
			R = function() create_object({ CLASS, ARGUMENTS }) end,
			["\129"] = function() create_object({ CLASS, ARGUMENTS }) end,
			["\146"] = function() create_object({ CLASS, ARGUMENTS, KEYWORD_ARGUMENTS }) end,
			b = function()
				require_values(2)
				add_use(stack_values.int32_items:get(depth - 2), depth, STATE, 0)
				depth = depth - 1
			end,
			-- The class is the first value above the MARK, and the others are the arguments.
			o = function()
				local mark_depth = pop_mark()
				if depth - mark_depth < 1 then fail("an opcode lacks a value") end
				local object = create_value(OBJECT)
				add_use(object, mark_depth + 1, CLASS, 0)
				add_elements(object, mark_depth + 2)
				depth = mark_depth
				push_value(object)
			end,
			Q = function()
				require_values(1)
				depth = depth - 1
				push_value(create_value(UNINTERPRETED))
			end,
			h = function()
				require_bytes(1)
				offset = offset + 1
				push_memo(byte(bytes, offset) or 0)
			end,
			j = function()
				require_bytes(4)
				offset = offset + 4
				push_memo(read_unsigned(bytes, offset - 4, 4))
			end,
			q = function()
				require_bytes(1)
				offset = offset + 1
				put_memo(byte(bytes, offset) or 0)
			end,
			r = function()
				require_bytes(4)
				offset = offset + 4
				put_memo(read_unsigned(bytes, offset - 4, 4))
			end,
			["\148"] = function() put_memo(memo_count) end,
			["\128"] = function()
				require_bytes(1)
				offset = offset + 1
				protocol_version = byte(bytes, offset) or 0
				if protocol_version > 5 then fail("it has a newer format than protocol 5") end
			end,
			["\149"] = function()
				require_bytes(8)
				offset = offset + 8
				local frame_byte_count = read_unsigned(bytes, offset - 8, 8)
				require_bytes(frame_byte_count)
				local last_frame = frames[#frames]
				if last_frame and last_frame.frame_end_byte > opcode_offset then fail("its frames overlap") end
				frames[#frames + 1] = { frame_start_byte = offset, frame_end_byte = offset + frame_byte_count }
			end,
		}
		--: is(handlers, Map(String, Function({}, {})))
		local handlers_by_byte = {} --: is(handlers_by_byte, Map(Number, Function({}, {})))
		for opcode, handler in pairs(handlers) do handlers_by_byte[byte(opcode) or 0] = handler end

		local MARK_OPCODE, PROTO_OPCODE, FRAME_OPCODE = 40, 128, 149
		local opcode_count = 0
		while not is_finished do
			opcode_offset = offset
			require_bytes(1)
			offset = offset + 1
			local opcode = byte(bytes, offset) or 0
			local literal_opcode, handler = literal_opcodes[opcode], handlers_by_byte[opcode]
			if literal_opcode then
				local length_byte_count, value_byte_count = literal_opcode.length_byte_count, literal_opcode.value_byte_count
				if length_byte_count > 0 then
					require_bytes(length_byte_count)
					value_byte_count = read_unsigned(bytes, offset, length_byte_count)
					offset = offset + length_byte_count
				end
				require_bytes(value_byte_count)
				offset = offset + value_byte_count
				push_value(create_value(literal_opcode.literal_category))
			elseif handler then
				handler()
			else
				fail(("it has an opcode that isn't supported, 0x%02x"):format(opcode))
			end
			opcode_end = offset
			if depth > 0 and opcode ~= MARK_OPCODE and opcode ~= PROTO_OPCODE and opcode ~= FRAME_OPCODE then stack_ends.int32_items:set(depth - 1, opcode_end) end
			opcode_count = opcode_count + 1
			if opcode_count % OPCODES_BETWEEN_PAUSES == 0 then pause() end
		end

		local root_use = { pickle_value = stack_values.int32_items:get(0), pickle_use_role = "element", use_end_byte = opcode_offset, adding_opcode_end_byte = nil } --: is(root_use, PickleValueUse)
		local offsets, categories, firsts, counts, creations = value_offsets.int32_items, value_categories.int32_items, first_uses.int32_items, use_counts.int32_items, creation_ends.int32_items
		local values, ends, roles, nexts, addeds = used_values.int32_items, use_ends.int32_items, use_roles.int32_items, next_uses.int32_items, added_ends.int32_items

		local function get_bytes(value)
			--: is(value, Number)
			--: returns(String)
			local value_offset = offsets:get(value - 1)
			local literal_opcode = literal_opcodes[byte(bytes, value_offset + 1) or 0]
			if not literal_opcode then return "" end
			local start_byte, value_byte_count = value_offset + 1 + literal_opcode.length_byte_count, literal_opcode.value_byte_count
			if literal_opcode.length_byte_count > 0 then value_byte_count = read_unsigned(bytes, value_offset + 1, literal_opcode.length_byte_count) end
			return bytes:sub(start_byte + 1, start_byte + value_byte_count)
		end
		local function find_used_value(value, role)
			--: is(value, Number); is(role, Number)
			--: returns(Optional(Number))
			local use = firsts:get(value - 1)
			while use ~= 0 do
				if roles:get(use - 1) == role then return values:get(use - 1) end
				-- These are always among the first ones.
				if roles:get(use - 1) < CLASS then return nil end
				use = nexts:get(use - 1)
			end
			return nil
		end
		local function find_reference_name(value)
			--: is(value, Number)
			--: returns(Optional(String))
			if categories:get(value - 1) ~= CLASS_OR_FUNCTION then return nil end
			local module_name_value, qualified_name_value = find_used_value(value, MODULE_NAME), find_used_value(value, QUALIFIED_NAME)
			if module_name_value and qualified_name_value then return get_bytes(module_name_value) .. "." .. get_bytes(qualified_name_value) end
			local module_name, qualified_name = bytes:match("^c([^\n]*)\n([^\n]*)\n", offsets:get(value - 1) + 1)
			return module_name and qualified_name and module_name .. "." .. qualified_name or nil
		end
		return {
			pickle_bytes = bytes, pickle_protocol_version = protocol_version, pickle_value_count = value_offsets.growing_list_item_count, root_use = root_use, pickle_frames = frames,
			get_category = function(value) return CATEGORIES[categories:get(value - 1)] or "uninterpreted" end,
			find_class_name = function(value)
				local class = categories:get(value - 1) == OBJECT and find_used_value(value, CLASS) or value
				return find_reference_name(class)
			end,
			count_uses = function(value) return counts:get(value - 1) end,
			find_first_use = function(value)
				local use = firsts:get(value - 1)
				return use ~= 0 and use or nil
			end,
			find_next_use = function(use)
				local next_use = nexts:get(use - 1)
				return next_use ~= 0 and next_use or nil
			end,
			get_use = function(use)
				local added_end = addeds:get(use - 1)
				return { pickle_value = values:get(use - 1), pickle_use_role = ROLES[roles:get(use - 1)] or "element", use_end_byte = ends:get(use - 1), adding_opcode_end_byte = added_end ~= 0 and added_end or nil }
			end,
			get_bytes = get_bytes,
			get_float = function(value)
				local double_bytes = memory.Bytes(8)
				double_bytes:write_string(0, get_bytes(value):reverse())
				local number, exponent = 0, (double_bytes:get(7) % 128) * 16 + floor(double_bytes:get(6) / 16)
				for index = 0, 5 do number = (number + double_bytes:get(index)) / 256 end
				number = (number + double_bytes:get(6) % 16) / 16
				local sign = double_bytes:get(7) >= 128 and -1 or 1
				if exponent == 2047 then return number == 0 and sign * math.huge or 0 / 0 end
				if exponent == 0 then return sign * number * 2 ^ -1022 end
				return sign * (1 + number) * 2 ^ (exponent - 1023)
			end,
			get_boolean = function(value)
				local value_offset = offsets:get(value - 1)
				return byte(bytes, value_offset + 1) == 136 or bytes:sub(value_offset + 1, value_offset + 3) == "I01"
			end,
			find_decimal_digits = function(value)
				local value_offset = offsets:get(value - 1)
				local opcode = bytes:sub(value_offset + 1, value_offset + 1)
				if opcode == "I" then return bytes:match("^I(%-?%d+)\n", value_offset + 1) end
				-- BININT1 and BININT2 are unsigned.
				if opcode == "K" or opcode == "M" then return ("%d"):format(read_unsigned(get_bytes(value), 0, #get_bytes(value))) end
				return decimal_digits_from_twos_complement(get_bytes(value))
			end,
			is_python_2_string = function(value) return bytes:find("^[TU]", offsets:get(value - 1) + 1) ~= nil end,
			get_creation_end_byte = function(value) return creations:get(value - 1) end,
		}
	end

	return function(pickle_bytes, pause)
		local has_succeeded, parsed_pickle_or_message = pcall(function() return parse(pickle_bytes, pause) end)
		if has_succeeded then return parsed_pickle_or_message, nil end
		return nil, parsed_pickle_or_message
	end
end

return M
