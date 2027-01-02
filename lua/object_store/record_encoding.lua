-- Encodes values, records and changes for the tables of a store (object_store.store_database). This is the file format of the user's data:
-- what is written has to stay readable.
--
--   An integer is unsigned LEB128: groups of 7 bits, the lowest first, with 128 added to each byte except the last.
--   A value is a letter and its data: "s" text, "n" number in decimal digits, "t" true, "f" false, "l" number of the linked object, "c"
--     size and SHA-256 of a content, "-" null, "o" stored in the table `long`, "v" structured data, "d" a text or structured data as a
--     difference from the version that replaced it.
--   Structured data is "v" and one item. An item is "s" text 255, "n" number in decimal digits 255, "t", "f", "[" items "]" for a list, or
--     "{", then "k" key 255 item for each field, ordered by key, and "}" for a record. A reference is 254 "o" number of the object 255, or
--     254 "c" size ":" SHA-256 as 64 hexadecimal digits 255 for a content. UTF-8 never has the bytes 254 and 255, so 255 ends a text and
--     254 only begins a reference. Nothing states the length or the position of anything else, so an edit at one place changes bytes only
--     there, and the difference from the previous version stays small.
--   A record has all statements about the single-valued fields of an object. Each consists of the numbers of the field, the source and the
--     change that wrote it, the number of differences between it and a complete value, the length of the value in bytes, and the value.
--   The addresses that a change wrote are grouped by object: 0 and the object's number, then field + 1, source and item of each statement.
local M = {}

local byte, char, floor, sub = string.byte, string.char, math.floor, string.sub

--: PlainPropertyValue = OneOf(String, Number, Boolean)
-- difference_count: the number of differences to apply to get from a complete value to this one
--: EncodedStatement = { field = Number, source = Number, written_by_change = Number, difference_count = Number, encoded_value = String }
-- item: the number of the object that is in a set, or 0 for a single value
--: StatementAddress = { object_number = Number, field = Number, source = Number, item = Number }

-- Shorter values are never stored as a difference.
local MIN_DIFFERENCE_SOURCE_BYTES = 64
local COMPARED_BLOCK_BYTES = 4096

M.ENCODED_NULL = "-"

-- n: an integer from 0 to 2^53
function M.encode_leb128(n)
	--: is(n, Number)
	--: returns(String)
	if n < 128 then return char(n) end
	-- Fast path: most numbers are small, and each stored value has several.
	if n < 16384 then return char(n % 128 + 128, floor(n / 128)) end
	local bytes = {}
	--: is(bytes, List(String))
	while n >= 128 do
		bytes[#bytes + 1] = char(n % 128 + 128)
		n = floor(n / 128)
	end
	bytes[#bytes + 1] = char(n)
	return table.concat(bytes)
end

-- Returns the number that begins at byte `start`, and the position after it. Throws if the data ends too early.
function M.decode_leb128(bytes, start)
	--: is(bytes, String)
	--: is(start, Number)
	--: returns(Number, Number)
	local n, scale = 0, 1
	while true do
		local b = byte(bytes, start)
		if not b then error("the stored data is incomplete", 0) end
		start = start + 1
		if b < 128 then return n + b * scale, start end
		n, scale = n + (b - 128) * scale, scale * 128
	end
end

local encode_leb128, decode_leb128 = M.encode_leb128, M.decode_leb128

-- Returns whether a text is valid UTF-8 (RFC 3629). Only valid text can be displayed, searched and exported.
local function is_utf8(text)
	--: is(text, String)
	--: returns(Boolean)
	local byte_index = string.find(text, "[\128-\255]")
	while byte_index do
		local byte_1, byte_2, byte_3, byte_4 = byte(text, byte_index, byte_index + 3)
		local function is_continuation_byte(value)
			--: is(value, Optional(Number))
			--: returns(Boolean)
			return value ~= nil and value >= 128 and value < 192
		end
		if not byte_1 or not byte_2 or not is_continuation_byte(byte_2) then return false end
		if byte_1 >= 194 and byte_1 < 224 then
			byte_index = byte_index + 2
		elseif byte_1 >= 224 and byte_1 < 240 and is_continuation_byte(byte_3) and not (byte_1 == 224 and byte_2 < 160) and not (byte_1 == 237 and byte_2 >= 160) then
			byte_index = byte_index + 3
		elseif byte_1 >= 240 and byte_1 < 245 and is_continuation_byte(byte_3) and is_continuation_byte(byte_4) and not (byte_1 == 240 and byte_2 < 144) and not (byte_1 == 244 and byte_2 >= 144) then
			byte_index = byte_index + 4
		else
			return false
		end
		byte_index = string.find(text, "[\128-\255]", byte_index)
	end
	return true
end

M.is_utf8 = is_utf8

-- Throws for text that isn't UTF-8, and for NaN and infinity.
function M.encode_value(value)
	--: is(value, PlainPropertyValue)
	--: returns(String)
	if type(value) == "string" then
		if not is_utf8(value) then error("not a text: it isn't UTF-8", 0) end
		return "s" .. value
	end
	if type(value) == "boolean" then return value and "t" or "f" end
	-- An export or another program couldn't represent them.
	if value ~= value or value == math.huge or value == -math.huge then error("not a number that can be kept", 0) end
	return "n" .. ("%.17g"):format(value)
end

function M.encode_link(object_number)
	--: is(object_number, Number)
	--: returns(String)
	return "l" .. encode_leb128(object_number)
end

-- hash: the 32 bytes of the SHA-256
function M.encode_content_reference(hash, size)
	--: is(hash, String)
	--: is(size, Number)
	--: returns(String)
	return "c" .. encode_leb128(size) .. hash
end

-- Returns the hash and the size in bytes, or nil and 0 if the value isn't a content.
function M.decode_content_reference(bytes)
	--: is(bytes, String)
	--: returns(Optional(String), Number)
	if sub(bytes, 1, 1) ~= "c" then return nil, 0 end
	local size, hash_start = decode_leb128(bytes, 2)
	return sub(bytes, hash_start), size
end

-- Returns nil for a link, a content and null.
function M.decode_plain_value(bytes)
	--: is(bytes, String)
	--: returns(Optional(PlainPropertyValue))
	local kind = sub(bytes, 1, 1)
	if kind == "s" then return sub(bytes, 2) end
	if kind == "n" then return tonumber(sub(bytes, 2)) end
	if kind == "t" then return true end
	if kind == "f" then return false end
	return nil
end

-- Returns the number of the linked object, or nil if the value isn't a link.
function M.decode_link(bytes)
	--: is(bytes, String)
	--: returns(Optional(Number))
	if sub(bytes, 1, 1) ~= "l" then return nil end
	return (decode_leb128(bytes, 2))
end

function M.decode_record(record)
	--: is(record, String)
	--: returns(List(EncodedStatement))
	local statements, start = {}, 1
	--: is(statements, List(EncodedStatement))
	while start <= #record do
		local field, source, made, steps, size
		field, start = decode_leb128(record, start)
		source, start = decode_leb128(record, start)
		made, start = decode_leb128(record, start)
		steps, start = decode_leb128(record, start)
		size, start = decode_leb128(record, start)
		statements[#statements + 1] = { field = field, source = source, written_by_change = made, difference_count = steps, encoded_value = sub(record, start, start + size - 1) }
		start = start + size
	end
	return statements
end

function M.encode_record(statements)
	--: is(statements, List(EncodedStatement))
	--: returns(String)
	local parts = {}
	--: is(parts, List(String))
	for _, statement in ipairs(statements) do
		parts[#parts + 1] = encode_leb128(statement.field) .. encode_leb128(statement.source) .. encode_leb128(statement.written_by_change) .. encode_leb128(statement.difference_count) .. encode_leb128(#statement.encoded_value)
		parts[#parts + 1] = statement.encoded_value
	end
	return table.concat(parts)
end

-- Returns the bytes to append to the addresses that a change wrote. previous_object_number: that of the preceding address, 0 for the first
-- one
function M.encode_address(address, previous_object_number)
	--: is(address, StatementAddress)
	--: is(previous_object_number, Number)
	--: returns(String)
	local start = address.object_number ~= previous_object_number and "\0" .. encode_leb128(address.object_number) or ""
	return start .. encode_leb128(address.field + 1) .. encode_leb128(address.source) .. encode_leb128(address.item)
end

-- Calls callback(object_number, field, source, item) for each address, in the order of writing. The same address can occur more than once.
-- Doesn't return a list, because a change can have millions of addresses.
function M.for_each_address(encoded_addresses, callback)
	--: is(encoded_addresses, String)
	--: is(callback, Function({ Number, Number, Number, Number }, {}))
	--: returns()
	local start, object_number = 1, 0
	while start <= #encoded_addresses do
		local field, source, item
		field, start = decode_leb128(encoded_addresses, start)
		if field == 0 then
			object_number, start = decode_leb128(encoded_addresses, start)
		else
			source, start = decode_leb128(encoded_addresses, start)
			item, start = decode_leb128(encoded_addresses, start)
			callback(object_number, field - 1, source, item)
		end
	end
end

-- No number in an address is longer.
local MAX_ENTRY_BYTES = 32

-- Like for_each_address, but only the objects, and for a part of what a change wrote, so that it can be read in several calls. Stops before the
-- first entry that begins after max_read_bytes, so the part has to be MAX_ENTRY_BYTES longer than that unless it's the end.
-- previous_object_number: What the call for the preceding part returned, 0 for the first. Returns the number of bytes read, and the object
-- of the last address.
M.MAX_ADDRESS_ENTRY_BYTES = MAX_ENTRY_BYTES
function M.for_each_object_in_address_part(encoded_addresses_part, max_read_bytes, previous_object_number, callback)
	--: is(encoded_addresses_part, String)
	--: is(max_read_bytes, Number); is(previous_object_number, Number)
	--: is(callback, Function({ Number }, {}))
	--: returns(Number, Number)
	local start, object_number, last_reported = 1, previous_object_number, nil
	--: is(last_reported, Optional(Number))
	while start <= #encoded_addresses_part and start <= max_read_bytes do
		local first
		first, start = decode_leb128(encoded_addresses_part, start)
		if first == 0 then
			object_number, start = decode_leb128(encoded_addresses_part, start)
		else
			local _
			_, start = decode_leb128(encoded_addresses_part, start)
			_, start = decode_leb128(encoded_addresses_part, start)
			if object_number ~= last_reported then
				last_reported = object_number
				callback(object_number)
			end
		end
	end
	return start - 1, object_number
end

-- Returns the length of the common prefix of two texts, or of their common suffix if from_end, but at most max_count.
local function count_common_bytes(a, b, max_count, from_end)
	--: is(a, String); is(b, String)
	--: is(max_count, Number)
	--: is(from_end, Boolean)
	--: returns(Number)
	local common_count = 0
	while common_count + COMPARED_BLOCK_BYTES <= max_count do
		local block_a = from_end and sub(a, #a - common_count - COMPARED_BLOCK_BYTES + 1, #a - common_count) or sub(a, common_count + 1, common_count + COMPARED_BLOCK_BYTES)
		local block_b = from_end and sub(b, #b - common_count - COMPARED_BLOCK_BYTES + 1, #b - common_count) or sub(b, common_count + 1, common_count + COMPARED_BLOCK_BYTES)
		if block_a ~= block_b then break end
		common_count = common_count + COMPARED_BLOCK_BYTES
	end
	if from_end then
		while common_count < max_count and byte(a, #a - common_count) == byte(b, #b - common_count) do common_count = common_count + 1 end
	else
		while common_count < max_count and byte(a, common_count + 1) == byte(b, common_count + 1) do common_count = common_count + 1 end
	end
	return common_count
end

-- Structured data ---------------------------------------------------------------------------------------------------------

-- Lists and records are plain tables. A reference is a function, which no list, record, text, number or boolean can be taken for. R: what
-- calling it returns.
--: function StructuredDataTree(R) return OneOf(String, Number, Boolean, Map(OneOf(String, Number), StructuredDataTree(R)), Function({}, { R })) end

-- Also stops at a table that contains itself.
local MAX_STRUCTURED_DATA_DEPTH = 100

function M.is_structured_data(bytes)
	--: is(bytes, String)
	--: returns(Boolean)
	return sub(bytes, 1, 1) == "v"
end

function M.encode_object_reference_item(object_number)
	--: is(object_number, Number)
	--: returns(String)
	return "\254o" .. ("%d"):format(object_number) .. "\255"
end

-- digest: the 32 bytes of the SHA-256
function M.encode_content_reference_item(digest, size)
	--: is(digest, String)
	--: is(size, Number)
	--: returns(String)
	local digits = digest:gsub(".", function(character) return ("%02x"):format(byte(character) or 0) end)
	return "\254c" .. ("%d"):format(size) .. ":" .. digits .. "\255"
end

-- encode_reference(reference): Returns the item of the reference, and throws if it isn't one. Also throws for what isn't data: a table with
-- both text keys and number keys or with gaps in its numbers, text that isn't UTF-8, NaN, infinity, and too deep nesting.
function M.encode_structured_data(structured_data, encode_reference)
	--: is(structured_data, StructuredDataTree(R))
	--: is(encode_reference, Function({ Function({}, { R }) }, { String }))
	--: returns(String)
	local parts, part_count = { "v" }, 1
	--: is(parts, List(String))
	local function append(part)
		--: is(part, String)
		--: returns()
		part_count = part_count + 1
		parts[part_count] = part
	end
	local function append_text(text)
		--: is(text, String)
		--: returns()
		if not is_utf8(text) then error("not a text: it isn't UTF-8", 0) end
		append(text)
		append("\255")
	end
	local function append_item(item, depth)
		--: is(item, StructuredDataTree(R)); is(depth, Number)
		--: returns()
		if type(item) == "string" then
			append("s")
			append_text(item)
		elseif type(item) == "number" then
			if item ~= item or item == math.huge or item == -math.huge then error("not a number that can be kept", 0) end
			append("n")
			append(("%.17g"):format(item))
			append("\255")
		elseif type(item) == "boolean" then
			append(item and "t" or "f")
		elseif type(item) == "function" then
			append(encode_reference(item))
		elseif type(item) == "table" then
			if depth > MAX_STRUCTURED_DATA_DEPTH then error("this is nested too deeply, or contains itself", 0) end
			local keys, key_count, entry_count = {}, 0, 0
			--: is(keys, List(String))
			for key in pairs(item) do
				entry_count = entry_count + 1
				if type(key) == "string" then
					key_count = key_count + 1
					keys[key_count] = key
				end
			end
			if key_count == 0 and entry_count > 0 then
				append("[")
				for index = 1, entry_count do
					local element = item[index]
					if element == nil then error("a list with gaps, or with keys that aren't whole numbers from 1", 0) end
					append_item(element, depth + 1)
				end
				append("]")
			else
				if key_count ~= entry_count then error("a table with both text keys and number keys", 0) end
				-- In one order, so that the same data always has the same bytes.
				table.sort(keys)
				append("{")
				for _, key in ipairs(keys) do
					local field_value = item[key]
					if field_value ~= nil then
						append("k")
						append_text(key)
						append_item(field_value, depth + 1)
					end
				end
				append("}")
			end
		else
			error("not data: a " .. type(item), 0)
		end
	end
	append_item(structured_data, 1)
	return table.concat(parts)
end

-- Returns the position of the next byte 255, which ends what begins at `start`.
local function find_terminator_byte(bytes, start)
	--: is(bytes, String)
	--: is(start, Number)
	--: returns(Number)
	local position = string.find(bytes, "\255", start, true)
	if not position then error("the stored data is incomplete", 0) end
	return position
end

-- Returns the object number, or nil and the digest and size of the content.
local function parse_reference_text(reference)
	--: is(reference, String)
	--: returns(Optional(Number), String, Number)
	if sub(reference, 1, 1) == "o" then return tonumber(sub(reference, 2)) or 0, "", 0 end
	local size, digits = reference:match("^c(%d+):(%x+)$")
	local digest = (digits or ""):gsub("..", function(pair) return char(tonumber(pair, 16) or 0) end)
	return nil, digest, tonumber(size) or 0
end

--: ReferencedContentDigestAndSize = { referenced_content_digest = String, referenced_content_size_bytes = Number }
--: ReferencesInStructuredData = { referenced_object_numbers = List(Number), referenced_contents = List(ReferencedContentDigestAndSize) }

-- Returns the referenced objects and contents, each once. Searches only for references, so long data without them costs little.
function M.list_structured_data_references(bytes)
	--: is(bytes, String)
	--: returns(ReferencesInStructuredData)
	local referenced_object_numbers, referenced_contents, is_reference_listed = {}, {}, {}
	--: is(referenced_object_numbers, List(Number))
	--: is(referenced_contents, List(ReferencedContentDigestAndSize))
	--: is(is_reference_listed, Map(String, Boolean))
	local position = string.find(bytes, "\254", 1, true)
	while position do
		local end_position = find_terminator_byte(bytes, position + 2)
		local reference = sub(bytes, position + 1, end_position - 1)
		if not is_reference_listed[reference] then
			is_reference_listed[reference] = true
			local object_number, digest, size = parse_reference_text(reference)
			if object_number then referenced_object_numbers[#referenced_object_numbers + 1] = object_number else referenced_contents[#referenced_contents + 1] = { referenced_content_digest = digest, referenced_content_size_bytes = size } end
		end
		position = string.find(bytes, "\254", end_position, true)
	end
	return { referenced_object_numbers = referenced_object_numbers, referenced_contents = referenced_contents }
end

-- read_object(object_number), read_content(digest, size): Return the reference.
-- visit_text(text, field_name): Called for each text, with the name of the closest record field that it is in, or "".
local function decode_structured_data_item(bytes, position, field_name, read_object, read_content, visit_text)
	--: is(bytes, String)
	--: is(position, Number)
	--: is(field_name, String)
	--: is(read_object, Function({ Number }, { Function({}, { R }) }))
	--: is(read_content, Function({ String, Number }, { Function({}, { R }) }))
	--: is(visit_text, Function({ String, String }, {}))
	--: returns(StructuredDataTree(R), Number)
	local tag = sub(bytes, position, position)
	if tag == "s" or tag == "n" then
		local end_position = find_terminator_byte(bytes, position + 1)
		local text = sub(bytes, position + 1, end_position - 1)
		if tag == "n" then return tonumber(text) or 0, end_position + 1 end
		visit_text(text, field_name)
		return text, end_position + 1
	end
	if tag == "t" then return true, position + 1 end
	if tag == "f" then return false, position + 1 end
	if tag == "[" then
		local list, count = {}, 0
		--: is(list, Map(OneOf(String, Number), StructuredDataTree(R)))
		position = position + 1
		while sub(bytes, position, position) ~= "]" do
			count = count + 1
			list[count], position = decode_structured_data_item(bytes, position, field_name, read_object, read_content, visit_text)
		end
		return list, position + 1
	end
	if tag == "{" then
		local record = {}
		--: is(record, Map(OneOf(String, Number), StructuredDataTree(R)))
		position = position + 1
		while sub(bytes, position, position) == "k" do
			local end_position = find_terminator_byte(bytes, position + 1)
			local key = sub(bytes, position + 1, end_position - 1)
			record[key], position = decode_structured_data_item(bytes, end_position + 1, key, read_object, read_content, visit_text)
		end
		if sub(bytes, position, position) ~= "}" then error("the stored data is incomplete", 0) end
		return record, position + 1
	end
	if tag == "\254" then
		local end_position = find_terminator_byte(bytes, position + 2)
		local object_number, digest, size = parse_reference_text(sub(bytes, position + 1, end_position - 1))
		if object_number then return read_object(object_number), end_position + 1 end
		return read_content(digest, size), end_position + 1
	end
	error("this is data of a kind that this version doesn't know", 0)
end

-- bytes: as encode_structured_data returns them
function M.decode_structured_data(bytes, read_object, read_content)
	--: is(bytes, String)
	--: is(read_object, Function({ Number }, { Function({}, { R }) }))
	--: is(read_content, Function({ String, Number }, { Function({}, { R }) }))
	--: returns(StructuredDataTree(R))
	return (decode_structured_data_item(bytes, 2, "", read_object, read_content, function() end))
end

-- The texts that search finds, in the order of the encoding. Leaves out field names, and the values of fields named "discriminator",
-- which say what kind of record it is and weren't written by anybody.
function M.list_structured_data_texts(bytes)
	--: is(bytes, String)
	--: returns(List(String))
	local texts = {}
	--: is(texts, List(String))
	local function skip_reference() return function() return false end end
	decode_structured_data_item(bytes, 2, "", skip_reference, skip_reference, function(text, field_name)
		--: is(text, String); is(field_name, String)
		if field_name ~= "discriminator" and text ~= "" then texts[#texts + 1] = text end
	end)
	return texts
end

-- Differences ---------------------------------------------------------------------------------------------------------------

-- Encodes the complete value `old` as its difference from the complete value `new`: what is between their common beginning and their common
-- end. Returns nil if that wouldn't save at least half of it, or if they aren't both texts or both structured data.
function M.encode_difference(old, new)
	--: is(old, String); is(new, String)
	--: returns(Optional(String))
	local kind = sub(old, 1, 1)
	if #old < MIN_DIFFERENCE_SOURCE_BYTES or kind ~= "s" and kind ~= "v" or sub(new, 1, 1) ~= kind then return nil end
	local max_common_bytes = math.min(#old, #new)
	local prefix_length = count_common_bytes(old, new, max_common_bytes, false)
	local suffix_length = count_common_bytes(old, new, max_common_bytes - prefix_length, true)
	if #old - prefix_length - suffix_length > #old / 2 then return nil end
	return "d" .. encode_leb128(prefix_length) .. encode_leb128(suffix_length) .. sub(old, prefix_length + 1, #old - suffix_length)
end

function M.is_difference(bytes)
	--: is(bytes, String)
	--: returns(Boolean)
	return sub(bytes, 1, 1) == "d"
end

-- Returns the oldest of a chain of values, each stored as the difference from the next one. differences: Oldest first. newest_value: The complete
-- value that the last one is a difference from.
--
-- The differences are combined into one before it is applied, so that edits at one place of a long value don't copy all of it once for each
-- difference.
function M.apply_differences(differences, newest_value)
	--: is(differences, List(String)); is(newest_value, String)
	--: returns(String)
	-- The value so far is the first prefix_length bytes of newest_value, then middle_bytes, then its last suffix_length bytes.
	if #differences == 0 then return newest_value end
	-- The split of newest_value into the two is free until the first difference, and is made where that one needs it.
	local _, suffix_length_start = decode_leb128(differences[#differences] or "", 2)
	local suffix_length = decode_leb128(differences[#differences] or "", suffix_length_start)
	local prefix_length, middle_bytes = #newest_value - suffix_length, ""
	for difference_number = #differences, 1, -1 do
		local difference = differences[difference_number] or ""
		local kept_prefix_length, kept_suffix_length, middle_bytes_start
		kept_prefix_length, middle_bytes_start = decode_leb128(difference, 2)
		kept_suffix_length, middle_bytes_start = decode_leb128(difference, middle_bytes_start)
		local value_length = prefix_length + #middle_bytes + suffix_length
		-- The bytes of the value so far from the position `first` to `last`.
		local function read_bytes_of_value_so_far(first, last)
			--: is(first, Number); is(last, Number)
			--: returns(String)
			local middle_end = prefix_length + #middle_bytes
			local bytes_before_middle = first <= prefix_length and sub(newest_value, first, math.min(last, prefix_length)) or ""
			local bytes_in_middle = last > prefix_length and first <= middle_end and sub(middle_bytes, math.max(first - prefix_length, 1), math.min(last, middle_end) - prefix_length) or ""
			local bytes_after_middle = last > middle_end and sub(newest_value, #newest_value - suffix_length + math.max(first - middle_end, 1), #newest_value - suffix_length + last - middle_end) or ""
			return bytes_before_middle .. bytes_in_middle .. bytes_after_middle
		end
		local new_prefix_length, new_suffix_length = math.min(prefix_length, kept_prefix_length), math.min(suffix_length, kept_suffix_length)
		middle_bytes = read_bytes_of_value_so_far(new_prefix_length + 1, kept_prefix_length) .. sub(difference, middle_bytes_start) .. read_bytes_of_value_so_far(value_length - kept_suffix_length + 1, value_length - new_suffix_length)
		prefix_length, suffix_length = new_prefix_length, new_suffix_length
	end
	return sub(newest_value, 1, prefix_length) .. middle_bytes .. sub(newest_value, #newest_value - suffix_length + 1)
end

return M
