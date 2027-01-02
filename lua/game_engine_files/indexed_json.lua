-- JSON (RFC 8259) from strangers with the position of each value, so that some values can be changed and everything else stays byte for byte as it was. web.json
-- only has the values, and data.json is for files that people write, which can have mistakes.
--
-- It has no limit for nesting, as nothing here is recursive.
local game_save = require("game_engine_files.game_save")
local memories = require("bind.memory")
local results = require("results")
local utf8 = require("unicode.utf8")

local M = {}

--: JsonValueCategory = OneOf("object", "array", "string", "number", "boolean", "null")
-- A replacement of the bytes from replaced_from_byte to before replaced_to_byte, both from 0.
--: JsonSourceReplacement = { replaced_from_byte = Number, replaced_to_byte = Number, replacement_source = String }

local MAX_JSON_VALUES = 2 ^ 23

-- Values are numbers, from 1, which is the root, in the order in which they begin.
-- find_first_child(value), find_next_sibling(value): Of arrays and objects, whose children are the values of the members.
-- find_parent(value): nil for the root.
-- get_source_range(value): Its first byte, and the one behind its last, from 0.
-- find_member_name(value): nil for elements of arrays and the root.
-- get_string(value): Only for strings. Unpaired surrogates in it are encoded like other code points, although that isn't valid UTF-8.
-- get_source(value)
local IndexedJson = {} --: is_interface(IndexedJson)
IndexedJson.json_source = {} --: is_interface_field(IndexedJson.json_source, String)
IndexedJson.json_value_count = {} --: is_interface_field(IndexedJson.json_value_count, Number)
function IndexedJson.get_json_category(json_value)
	--: is(json_value, Number)
	--: returns(JsonValueCategory)
end
function IndexedJson.find_first_child(json_value)
	--: is(json_value, Number)
	--: returns(Optional(Number))
end
function IndexedJson.find_next_sibling(json_value)
	--: is(json_value, Number)
	--: returns(Optional(Number))
end
function IndexedJson.find_parent(json_value)
	--: is(json_value, Number)
	--: returns(Optional(Number))
end
function IndexedJson.count_children(json_value)
	--: is(json_value, Number)
	--: returns(Number)
end
function IndexedJson.get_source_range(json_value)
	--: is(json_value, Number)
	--: returns(Number, Number)
end
function IndexedJson.find_member_name(json_value)
	--: is(json_value, Number)
	--: returns(Optional(String))
end
function IndexedJson.get_string(json_value)
	--: is(json_value, Number)
	--: returns(String)
end
function IndexedJson.get_source(json_value)
	--: is(json_value, Number)
	--: returns(String)
end
M.IndexedJson = IndexedJson

local ESCAPED_CHARACTERS = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" } --: is(ESCAPED_CHARACTERS, Map(String, String))

-- literal: With its quotes. It's known to be valid.
local function decode_json_string(literal)
	--: is(literal, String)
	--: returns(String)
	local content = literal:sub(2, -2)
	if not content:find("\\", 1, true) then return content end
	local parts, position = {}, 1 --: is(parts, List(String))
	while true do
		local escape_position = content:find("\\", position, true)
		if not escape_position then break end
		parts[#parts + 1] = content:sub(position, escape_position - 1)
		local escaped = content:sub(escape_position + 1, escape_position + 1)
		if escaped == "u" then
			local code_point = tonumber(content:sub(escape_position + 2, escape_position + 5), 16) or 0
			position = escape_position + 6
			local low_digits = code_point >= 0xD800 and code_point < 0xDC00 and content:match("^\\u([dD][c-fC-F]%x%x)", position)
			if low_digits then
				code_point = 0x10000 + (code_point - 0xD800) * 1024 + (tonumber(low_digits, 16) or 0) - 0xDC00
				position = position + 6
			end
			if code_point >= 0xD800 and code_point < 0xE000 then
				parts[#parts + 1] = string.char(0xE0 + math.floor(code_point / 4096), 0x80 + math.floor(code_point / 64) % 64, 0x80 + code_point % 64)
			else
				parts[#parts + 1] = utf8.encode_code_point(code_point)
			end
		else
			parts[#parts + 1] = ESCAPED_CHARACTERS[escaped] or ""
			position = escape_position + 2
		end
	end
	parts[#parts + 1] = content:sub(position)
	return table.concat(parts)
end

local OPENING_BRACE, OPENING_BRACKET, CLOSING_BRACE, CLOSING_BRACKET, QUOTE, COMMA = 123, 91, 125, 93, 34, 44
local CATEGORY_NAMES = { "object", "array", "string", "number", "boolean", "null" } --: is(CATEGORY_NAMES, List(JsonValueCategory))
local OBJECT, ARRAY, STRING, NUMBER, BOOLEAN, NULL = 1, 2, 3, 4, 5, 6

-- Returns nil and an error message if it isn't JSON. pause(): Called at least every few milliseconds.
--: ParseIndexedJson = Function({ String, Function({}, {}) }, { IndexedJson, Nil }, { Nil, String })
-- What each format needs whose files are JSON.
--: IndexedJsonFileFormatDependencies = { game_file_event_loop = results.EventLoop, run_computation_in_slices = results.RunInSlices, parse_indexed_json = ParseIndexedJson }
--: is_data_type(IndexedJsonFileFormatDependencies)
--: extends(IndexedJsonFileFormatDependencies, game_save.GameFileFormatDependencies)
function M.create_indexed_json_parser(memory)
	--: is(memory, memories.Memory)
	--: returns(ParseIndexedJson)
	local function find_syntax_error(source, pause)
		--: is(source, String); is(pause, Function({}, {}))
		--: returns(Optional(String), Optional(IndexedJson))
		local bytes, byte_count = memory.view(source), #source
		-- Each value but the first follows one of these, which bounds how many there are.
		local max_value_count = 1
		for index = 0, byte_count - 1 do
			local byte = bytes:get(index)
			if byte == COMMA or byte == OPENING_BRACE or byte == OPENING_BRACKET then max_value_count = max_value_count + 1 end
			if index % 262144 == 262143 then pause() end
		end
		if max_value_count > MAX_JSON_VALUES then return "it has too many values", nil end
		local categories = memory.Bytes(max_value_count + 1)
		local starts, ends, name_starts, name_ends = memory.Int32s(max_value_count + 1), memory.Int32s(max_value_count + 1), memory.Int32s(max_value_count + 1), memory.Int32s(max_value_count + 1)
		local parents, first_children, last_children, next_siblings, child_counts = memory.Int32s(max_value_count + 1), memory.Int32s(max_value_count + 1), memory.Int32s(max_value_count + 1), memory.Int32s(max_value_count + 1), memory.Int32s(max_value_count + 1)
		local value_count, container, position = 0, 0, 1

		local function skip_whitespace()
			--: returns()
			position = source:find("[^ \t\r\n]", position) or byte_count + 1
		end
		-- Returns whether a string is at the position, and moves behind it.
		local function skip_string()
			--: returns(Boolean)
			if source:byte(position) ~= QUOTE then return false end
			local search_position = position + 1
			while true do
				-- RFC 8259, section 7: Control characters have to be escaped.
				local found_position = source:find('["\\%c]', search_position)
				if not found_position then return false end
				local character = source:sub(found_position, found_position)
				if character == '"' then
					position = found_position + 1
					return true
				elseif character == "\\" then
					local escaped = source:sub(found_position + 1, found_position + 1)
					if escaped == "u" and source:find("^%x%x%x%x", found_position + 2) then search_position = found_position + 6
					elseif ESCAPED_CHARACTERS[escaped] then search_position = found_position + 2
					else return false end
				elseif character == "\127" then search_position = found_position + 1
				else return false end
			end
		end
		local function skip_number()
			--: returns(Boolean)
			local _, end_position = source:find("^%-?%d+", position)
			if not end_position or source:find("^%-?0%d", position) then return false end
			local _, fraction_end = source:find("^%.%d+", end_position + 1)
			end_position = fraction_end or end_position
			local _, exponent_end = source:find("^[eE][+-]?%d+", end_position + 1)
			position = (exponent_end or end_position) + 1
			return true
		end
		local function add_value(category, name_start, name_end)
			--: is(category, Number); is(name_start, Number); is(name_end, Number)
			--: returns(Number)
			value_count = value_count + 1
			categories:set(value_count, category)
			starts:set(value_count, position - 1)
			name_starts:set(value_count, name_start)
			name_ends:set(value_count, name_end)
			if container > 0 then
				parents:set(value_count, container)
				local last_child = last_children:get(container)
				if last_child > 0 then next_siblings:set(last_child, value_count) else first_children:set(container, value_count) end
				last_children:set(container, value_count)
				child_counts:set(container, child_counts:get(container) + 1)
			end
			return value_count
		end

		local is_value_expected, steps_until_pause = true, 2048
		skip_whitespace()
		while true do
			if is_value_expected then
				local name_start, name_end = 0, 0
				if container > 0 and categories:get(container) == OBJECT then
					name_start = position
					if not skip_string() then return "a name is expected", nil end
					name_end = position
					skip_whitespace()
					if source:sub(position, position) ~= ":" then return "“:” is expected", nil end
					position = position + 1
					skip_whitespace()
				end
				local byte = source:byte(position)
				if byte == OPENING_BRACE or byte == OPENING_BRACKET then
					container = add_value(byte == OPENING_BRACE and OBJECT or ARRAY, name_start, name_end)
					position = position + 1
					skip_whitespace()
					local next_byte = source:byte(position)
					is_value_expected = next_byte ~= (byte == OPENING_BRACE and CLOSING_BRACE or CLOSING_BRACKET)
				else
					local value, is_valid = 0, false
					if byte == QUOTE then
						value = add_value(STRING, name_start, name_end)
						is_valid = skip_string()
					elseif source:find("^true", position) or source:find("^null", position) then
						value = add_value(byte == 110 and NULL or BOOLEAN, name_start, name_end)
						position, is_valid = position + 4, true
					elseif source:find("^false", position) then
						value = add_value(BOOLEAN, name_start, name_end)
						position, is_valid = position + 5, true
					else
						value = add_value(NUMBER, name_start, name_end)
						is_valid = skip_number()
					end
					if not is_valid then return "a value is expected", nil end
					ends:set(value, position - 1)
					is_value_expected = false
				end
			else
				skip_whitespace()
				if container == 0 then
					if position <= byte_count then return "there is something behind the end", nil end
					break
				end
				local byte = source:byte(position)
				if byte == COMMA then
					position, is_value_expected = position + 1, true
					skip_whitespace()
				elseif byte == (categories:get(container) == OBJECT and CLOSING_BRACE or CLOSING_BRACKET) then
					position = position + 1
					ends:set(container, position - 1)
					container = parents:get(container)
				else
					return "“,” or a closing bracket is expected", nil
				end
			end
			steps_until_pause = steps_until_pause - 1
			if steps_until_pause == 0 then
				steps_until_pause = 2048
				pause()
			end
		end

		local function nil_if_zero(value)
			--: is(value, Number)
			--: returns(Optional(Number))
			return value ~= 0 and value or nil
		end
		local function get_source(value)
			--: is(value, Number)
			--: returns(String)
			return source:sub(starts:get(value) + 1, ends:get(value))
		end
		return nil, {
			json_source = source, json_value_count = value_count,
			get_json_category = function(value) return CATEGORY_NAMES[categories:get(value)] or "null" end,
			find_first_child = function(value) return nil_if_zero(first_children:get(value)) end,
			find_next_sibling = function(value) return nil_if_zero(next_siblings:get(value)) end,
			find_parent = function(value) return nil_if_zero(parents:get(value)) end,
			count_children = function(value) return child_counts:get(value) end,
			get_source_range = function(value) return starts:get(value), ends:get(value) end,
			find_member_name = function(value) return name_starts:get(value) > 0 and decode_json_string(source:sub(name_starts:get(value), name_ends:get(value) - 1)) or nil end,
			get_string = function(value) return decode_json_string(get_source(value)) end,
			get_source = get_source,
		}
	end
	return function(source, pause)
		local error_message, indexed_json = find_syntax_error(source, pause)
		if not indexed_json then return nil, error_message or "it isn't JSON" end
		return indexed_json, nil
	end
end

-- Returns the value of the last member with this name, which is the one that JavaScript uses, or nil.
function M.find_member(indexed_json, object, member_name)
	--: is(indexed_json, IndexedJson); is(object, Number); is(member_name, String)
	--: returns(Optional(Number))
	if indexed_json.get_json_category(object) ~= "object" then return nil end
	local found_value, child = nil, indexed_json.find_first_child(object) --: is(found_value, Optional(Number))
	while child do
		if indexed_json.find_member_name(child) == member_name then found_value = child end
		child = indexed_json.find_next_sibling(child)
	end
	return found_value
end

-- Returns the source with these replacements. They must not overlap. Those at the same position are applied in the order of the list. Raises an error for the user
-- if one is inside another.
function M.apply_source_replacements(source, replacements)
	--: is(source, String); is(replacements, List(JsonSourceReplacement))
	--: returns(String)
	--: OrderedReplacement = { ordered_replacement = JsonSourceReplacement, replacement_order = Number }
	local ordered_replacements = {} --: is(ordered_replacements, List(OrderedReplacement))
	for index, replacement in ipairs(replacements) do ordered_replacements[index] = { ordered_replacement = replacement, replacement_order = index } end
	table.sort(ordered_replacements, function(a, b)
		if a.ordered_replacement.replaced_from_byte ~= b.ordered_replacement.replaced_from_byte then return a.ordered_replacement.replaced_from_byte < b.ordered_replacement.replaced_from_byte end
		return a.replacement_order < b.replacement_order
	end)
	local parts, position = {}, 0 --: is(parts, List(String))
	for _, ordered in ipairs(ordered_replacements) do
		local replacement = ordered.ordered_replacement
		if replacement.replaced_from_byte < position then error("one change is inside something that another change replaces or removes", 0) end
		parts[#parts + 1] = source:sub(position + 1, replacement.replaced_from_byte)
		parts[#parts + 1] = replacement.replacement_source
		position = replacement.replaced_to_byte
	end
	parts[#parts + 1] = source:sub(position + 1)
	return table.concat(parts)
end

-- inserted_sources: By the number of children in front of them, the sources of new children, for an object with their names.
-- removed_children: The numbers of the children, from 1.
--: JsonContainerChange = { inserted_sources = Map(Number, List(String)), removed_children = Set(Number) }
-- Returns the replacements for adding and removing children, with the right commas.
function M.create_container_replacements(indexed_json, container, container_change)
	--: is(indexed_json, IndexedJson); is(container, Number); is(container_change, JsonContainerChange)
	--: returns(List(JsonSourceReplacement))
	local replacements, container_start = {}, indexed_json.get_source_range(container)
	--: is(replacements, List(JsonSourceReplacement))
	local child, child_number, previous_end, is_first_in_result = indexed_json.find_first_child(container), 0, container_start + 1, true
	local function replace(from_byte, to_byte, replacement_source)
		--: is(from_byte, Number); is(to_byte, Number); is(replacement_source, String)
		--: returns()
		replacements[#replacements + 1] = { replaced_from_byte = from_byte, replaced_to_byte = to_byte, replacement_source = replacement_source }
	end
	-- Where the first child begins, for an object with its name.
	local _, first_child_start = indexed_json.json_source:find("^[ \t\r\n]*", container_start + 2)
	local insertion_byte = first_child_start or container_start + 1
	while true do
		for _, inserted_source in ipairs(container_change.inserted_sources[child_number] or {}) do
			replace(insertion_byte, insertion_byte, (is_first_in_result and "" or ",") .. inserted_source)
			is_first_in_result = false
		end
		if not child then return replacements end
		child_number = child_number + 1
		local _, child_end = indexed_json.get_source_range(child)
		if container_change.removed_children[child_number] then
			replace(child_number == 1 and insertion_byte or previous_end, child_end, "")
		else
			if child_number == 1 and not is_first_in_result then replace(insertion_byte, insertion_byte, ",")
			elseif child_number > 1 and is_first_in_result then
				local comma_position = indexed_json.json_source:find(",", previous_end + 1, true) or previous_end + 1
				replace(previous_end, comma_position, "")
			end
			is_first_in_result = false
		end
		previous_end, insertion_byte = child_end, child_end
		child = indexed_json.find_next_sibling(child)
	end
end

return M
