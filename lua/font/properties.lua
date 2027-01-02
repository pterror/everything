-- Reads the family and style of a font file as properties (search.property), for the index, the search and the columns of folders. Because
-- these read many files, this only reads the name table, without a process. Like the font viewer, it prefers the typographic family to the
-- family, and English names (text.font_names).
-- https://learn.microsoft.com/typography/opentype/spec/name, https://www.w3.org/TR/WOFF/
local file_finding = require("files.file_search")
local files = require("files.file")
local font_names = require("text.font_names")
local inflate = require("inflate")
local kinds = require("files.file_categories")
local memories = require("bind.memory")
local property = require("search.property")
local results = require("results")
local utf8 = require("unicode.utf8")

local M = {}

--: Tools = {
--:   memory = memories.Memory,
--: }
-- The position of a table in the file, in bytes. packed: Its compressed size, or nil if it isn't compressed.
--: TablePosition = {
--:   at = Number,
--:   size = Number,
--:   packed = Optional(Number),
--: }

-- Offers the names of a font as text.font_names expects them from a face.
local Named = {}
Named.__index = Named
function Named:list_name_records()
	--: returns(List(font_names.NameRecord))
	return self.all
end
function Named:read_meta_entry(_)
	--: is(_, String)
	--: returns(Optional(String))
	return nil
end
--: extends(Named, font_names.NamedFace)

-- DIRECTORY_BYTES: Bytes to read for the table directory, enough for 250 tables. MAX_NAME_TABLE_BYTES: The largest name table to read, in
-- bytes.
local DIRECTORY_BYTES, MAX_NAME_TABLE_BYTES = 4096, 2 ^ 20
-- The name IDs of families and styles.
local IS_FAMILY_OR_STYLE_ID = { [1] = true, [2] = true, [16] = true, [17] = true, [21] = true }
--: is(IS_FAMILY_OR_STYLE_ID, Map(Number, Boolean))

local function u16(bytes, offset)
	--: is(bytes, String); is(offset, Number)
	--: returns(Optional(Number))
	local high, low = bytes:byte(offset + 1), bytes:byte(offset + 2)
	return high and low and high * 256 + low or nil
end
local function u32(bytes, offset)
	--: is(bytes, String); is(offset, Number)
	--: returns(Optional(Number))
	local high, low = u16(bytes, offset), u16(bytes, offset + 2)
	return high and low and high * 65536 + low or nil
end

-- Converts from big-endian UTF-16. Returns nil if it's invalid.
local function from_utf16(bytes)
	--: is(bytes, String)
	--: returns(Optional(String))
	local out, i = {}, 0 --: is(out, List(String))
	while i + 2 <= #bytes do
		local unit = u16(bytes, i) or 0
		i = i + 2
		if unit >= 0xD800 and unit < 0xDC00 then
			local low = u16(bytes, i)
			if not low or low < 0xDC00 or low > 0xDFFF then return nil end
			i = i + 2
			unit = 0x10000 + (unit - 0xD800) * 1024 + (low - 0xDC00)
		elseif unit >= 0xDC00 and unit < 0xE000 then return nil end
		out[#out + 1] = utf8.encode_code_point(unit)
	end
	return table.concat(out)
end

-- Returns the families and styles in a name table. Their language is "en", "" if unknown, or "x" for any other.
local function parse_name_table(bytes)
	--: is(bytes, String)
	--: returns(List(font_names.NameRecord))
	local out, count, texts_at = {}, u16(bytes, 2), u16(bytes, 4) --: is(out, List(font_names.NameRecord))
	if not count or not texts_at then return out end
	for i = 0, count - 1 do
		local at = 6 + i * 12
		local platform, encoding, language, id, size, from = u16(bytes, at), u16(bytes, at + 2), u16(bytes, at + 4), u16(bytes, at + 6), u16(bytes, at + 8), u16(bytes, at + 10)
		if not platform or not encoding or not language or not id or not size or not from then break end
		if not IS_FAMILY_OR_STYLE_ID[id] or texts_at + from + size > #bytes then continue end
		local raw, text, language_tag = bytes:sub(texts_at + from + 1, texts_at + from + size), nil, "x" --: is(text, Optional(String))
		if platform == 0 or platform == 3 then
			text = from_utf16(raw)
			-- Windows: the primary language of the id is its low 10 bits, and 9 is English. Unicode: no language is said.
			language_tag = platform == 0 and "" or language % 1024 == 9 and "en" or "x"
		elseif platform == 1 and encoding == 0 and not raw:find("[\128-\255]") then
			-- Macintosh Roman, as far as it's ASCII; language 0 is English.
			text, language_tag = raw, language == 0 and "en" or "x"
		end
		if text and text ~= "" then out[#out + 1] = { name_id = id, language = language_tag, text = text } end
	end
	return out
end

-- The last three parameters are the offsets of the fields within an entry.
local function find_name_table(directory, first_entry_offset, table_count, entry_size, offset_field_offset, compressed_size_field_offset, size_field_offset)
	--: is(directory, String); is(first_entry_offset, Number); is(table_count, Number); is(entry_size, Number); is(offset_field_offset, Number); is(compressed_size_field_offset, Optional(Number)); is(size_field_offset, Number)
	--: returns(Optional(TablePosition))
	for i = 0, table_count - 1 do
		local entry_offset = first_entry_offset + i * entry_size
		if directory:sub(entry_offset + 1, entry_offset + 4) == "name" then
			local table_offset, size, compressed_size = u32(directory, entry_offset + offset_field_offset), u32(directory, entry_offset + size_field_offset), compressed_size_field_offset and u32(directory, entry_offset + compressed_size_field_offset) or nil
			if not table_offset or not size then return nil end
			local place = { at = table_offset, size = size, packed = compressed_size and compressed_size < size and compressed_size or nil } --: is(place, TablePosition)
			return place
		end
	end
	return nil
end

-- Returns a reader of font_family and font_style for TrueType, OpenType and WOFF files, and for the first font of a collection. Files that
-- aren't named like fonts are passed to `others`. WOFF2 isn't supported, because all of the file would have to be decompressed.
function M.create_property_reader(options, others)
	--: is(options, Tools); is(others, file_finding.PropertyReader)
	--: returns(file_finding.PropertyReader)
	local inflater = inflate(options.memory)
	local function read(file, name, callback)
		--: is(file, files.File); is(name, Optional(String)); is(callback, results.ResultCallback(Optional(List(property.Property))))
		if not name or kinds.category_id_from_file_name(name) ~= "font" then return others.read_properties(file, name, callback) end
		local operations = results.create_operation_sequence()
		local nothing = results.success(nil) --: is(nothing, results.Result(Optional(List(property.Property))))
		-- Without them, the file can still be found by its name.
		local function read_part(start_offset, count, on_bytes)
			--: is(start_offset, Number); is(count, Number); is(on_bytes, Function({ String }, {}))
			--: returns()
			operations.set_current_operation(file.read_part({ from_byte = start_offset, byte_count = count }, function(result)
				if result.discriminator == "failed" then return callback(nothing) end
				if result.discriminator ~= "done" then return callback(result) end
				on_bytes(result.value)
			end))
		end
		local function read_names(table_position)
			--: is(table_position, Optional(TablePosition))
			--: returns()
			if not table_position or (table_position.packed or table_position.size) > MAX_NAME_TABLE_BYTES then return callback(nothing) end
			read_part(table_position.at, table_position.packed or table_position.size, function(bytes)
				local name_table = table_position.packed and inflater.decompress(bytes, table_position.size) or bytes
				if not name_table or #name_table ~= table_position.size then return callback(nothing) end
				local name_records = parse_name_table(name_table)
				local families, style = font_names.read_names(setmetatable({ all = name_records }, Named), nil)
				local found_properties, family = {}, families[1] --: is(found_properties, List(property.Property))
				if family then found_properties[#found_properties + 1] = { discriminator = "text", name = "font_family", text = family } end
				if style ~= "" then found_properties[#found_properties + 1] = { discriminator = "text", name = "font_style", text = style } end
				callback(results.success(#found_properties > 0 and found_properties or nil))
			end)
		end
		local function read_font(directory, font_offset)
			--: is(directory, String); is(font_offset, Number)
			--: returns()
			read_names(find_name_table(directory, font_offset + 12, u16(directory, font_offset + 4) or 0, 16, 8, nil, 12))
		end
		read_part(0, DIRECTORY_BYTES, function(file_start)
			local tag = file_start:sub(1, 4)
			if tag == "\0\1\0\0" or tag == "OTTO" or tag == "true" then return read_font(file_start, 0) end
			if tag == "wOFF" then return read_names(find_name_table(file_start, 44, u16(file_start, 12) or 0, 20, 4, 8, 12)) end
			local first_font_offset = tag == "ttcf" and u32(file_start, 12) or nil
			if not first_font_offset then return callback(nothing) end
			read_part(first_font_offset, DIRECTORY_BYTES, function(directory) read_font(directory, 0) end)
		end)
		return operations.operation
	end
	--: is(read, file_finding.ReadPropertiesFunction)
	-- Has to change when `read` returns something else for the same file.
	local own = { reader_version = others.reader_version .. ", fonts 1", read_properties = read } --: is(own, file_finding.PropertyReader)
	return own
end

return M
