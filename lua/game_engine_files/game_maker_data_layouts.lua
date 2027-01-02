-- How the parts of a data file of GameMaker (data.win) are laid out. There is no specification: this follows how UndertaleModTool reads them
-- (github.com/UnderminersTeam/UndertaleModTool, UndertaleModLib/UndertaleChunks.cs and Models).
--
-- A data file often has an older version in it than the one that made it. So for each chunk, layout_version_candidates are the versions in which its layout
-- changed, and game_engine_files.game_maker_data_chunk finds out which of them the bytes of the chunk have.
local game_maker_data = require("game_engine_files.game_maker_data")
local json = require("web.json")
local results = require("results")

local M = {}

-- "u" is unsigned, "i" signed, "f" floating-point, with the number of bits. "boolean": 32 bits. 64-bit integers are texts with decimal digits.
--: DataNumberEncoding = OneOf("u8", "u16", "i16", "u32", "i32", "u64", "i64", "f32", "boolean")
-- layout_version_number: M.create_version_number(). is_long_term_support: The version of 2022 that was maintained for years lacks some of what newer ones have.
-- read_fields: Those that were already read, of the record in which the layout is.
--: DataLayoutContext = { layout_version_number = Number, is_long_term_support = Boolean, code_format_version = Number, engine_build_number = Number, read_fields = Map(String, json.Json) }

-- What reads the bytes of a chunk from its current position on. All positions are offsets in the data file.
-- peek_data_number(number_encoding): Without moving the position.
-- align_read_position(): Moves it to the next multiple of 4, if it isn't at one.
-- claim_shared_bytes(start, byte_count): These are content too, and several items can have them.
-- get_item_end(): Where the next item of the list begins, or the chunk ends.
-- fail_as_other_layout(): The chunk doesn't have the layout that is being tried. Reading then gives zeros, so a loop that depends on what it reads has to check
-- has_data_layout_failed().
-- count_expanded_values(count): Of values that take less space in the file than one byte each, so that the limit on the number of values holds for them.
local DataChunkCursor = {} --: is_interface(DataChunkCursor)
function DataChunkCursor.read_data_number(number_encoding)
	--: is(number_encoding, DataNumberEncoding)
	--: returns(Number)
end
function DataChunkCursor.peek_data_number(peeked_number_encoding)
	--: is(peeked_number_encoding, DataNumberEncoding)
	--: returns(Number)
end
function DataChunkCursor.get_read_position()
	--: returns(Number)
end
function DataChunkCursor.align_read_position()
	--: returns()
end
function DataChunkCursor.claim_shared_bytes(shared_start_byte, shared_byte_count)
	--: is(shared_start_byte, Number); is(shared_byte_count, Number)
	--: returns()
end
function DataChunkCursor.get_item_end()
	--: returns(Number)
end
function DataChunkCursor.has_data_layout_failed()
	--: returns(Boolean)
end
function DataChunkCursor.fail_as_other_layout()
	--: returns()
end
function DataChunkCursor.count_expanded_values(expanded_value_count)
	--: is(expanded_value_count, Number)
	--: returns()
end
M.DataChunkCursor = DataChunkCursor

-- What writes the bytes of a chunk, for the special values. All positions are offsets in the new data file.
-- get_value_bytes(value): The bytes of a range of bytes: of the original file, or its "replacement_bytes".
-- resolve_data_address(data_name, address): Writes the address into the field of the same record that has a data address of this name.
-- fail_writing(reason): The value can't be written.
local DataChunkBuilder = {} --: is_interface(DataChunkBuilder)
function DataChunkBuilder.write_data_number(written_number_encoding, written_number)
	--: is(written_number_encoding, DataNumberEncoding); is(written_number, json.Json)
	--: returns()
end
function DataChunkBuilder.write_data_bytes(written_bytes)
	--: is(written_bytes, String)
	--: returns()
end
function DataChunkBuilder.align_write_position(alignment_bytes)
	--: is(alignment_bytes, Number)
	--: returns()
end
function DataChunkBuilder.get_write_position()
	--: returns(Number)
end
function DataChunkBuilder.get_value_bytes(byte_range_value)
	--: is(byte_range_value, Optional(json.Json))
	--: returns(String)
end
function DataChunkBuilder.resolve_data_address(data_address_name, data_address)
	--: is(data_address_name, String); is(data_address, Number)
	--: returns()
end
function DataChunkBuilder.fail_writing(failure_reason)
	--: is(failure_reason, String)
	--: returns()
end
M.DataChunkBuilder = DataChunkBuilder

-- What is in the data file and read from it.
-- original_data_file_bytes: From "FORM" to its end. original_data_strings: In the order of the chunk "STRG".
-- read_original_chunk(chunk_name): nil if the layout is unknown, and nil and the reason if it can't be read.
-- find_original_reference(word): The index, from 1, of the variable, or the negative index of the function, that the instruction in this 32-bit word of
-- the chunk "CODE" uses, or 0; nil and the reason if that is unknown.
--: OriginalDataFile = {
--:   original_data_file_bytes = String, original_data_chunks = List(game_maker_data.GameMakerDataChunk), original_data_strings = List(String),
--:   original_code_format_version = Number, original_engine_build_number = Number, read_original_chunk = Function({ String }, { Optional(ReadDataChunk), Optional(String) }), find_original_reference = Function({ Number }, { Optional(Number), Optional(String) })
--: }
--: is_data_type(OriginalDataFile)
-- The new bytes of the data file, or nil and why it can't be written.
--: EncodeChangedDataFile = Function({ OriginalDataFile, game_maker_data.GameMakerDataChanges, Function({}, {}) }, { Optional(String), String })

-- "text": The address of a string, or 0. "pointer": The address of something in the same chunk, or 0. "pointer list": A count, the addresses of the items, and the
-- items. "list": A count and the items. "byte range": Its value is where the bytes are. "unread": All until the next item, which this doesn't read.
-- "address of following data": Where the contents of files begin, behind everything else in the chunk, or 0.
-- "texture item address": The address of an item of the chunk "TPAG", or 0. Its value is the index of that item.
-- "code address": The address of an instruction or of its operand, or -1.
-- "data address": The address of data that a special value of the same record has, or 0.
-- "padding to alignment": Zeros up to the next multiple. It has no value.
-- "obfuscated text": A text whose bytes are stored changed, as Spine animations have them.
-- repetition_count_field_name, range_byte_count_field_name, text_byte_count_field_name, following_data_byte_count_field_name: The field of the record that
-- has the number of items or bytes. Writing sets it.
--: DataLayout = OneOf(
--:   { discriminator = "number", number_encoding = DataNumberEncoding },
--:   { discriminator = "text" },
--:   { discriminator = "record", record_layout_fields = List(DataLayoutField) },
--:   { discriminator = "list", has_16_bit_count = Boolean, list_item_layout = DataLayout },
--:   { discriminator = "pointer list", pointed_item_layout = DataLayout, item_alignment_bytes = Number },
--:   { discriminator = "pointer", pointer_target_layout = DataLayout },
--:   { discriminator = "repeated", repeated_layout = DataLayout, find_repetition_count = Function({ DataLayoutContext, DataChunkCursor }, { Number }), repetition_count_field_name = Optional(String), is_repeated_until_item_end = Boolean },
--:   { discriminator = "byte range", find_range_byte_count = Function({ DataLayoutContext }, { Number }), range_byte_count_field_name = Optional(String), count_field_offset = Number },
--:   { discriminator = "choice", choose_layout = Function({ DataLayoutContext, DataChunkCursor }, { Optional(DataLayout) }), choose_layout_for_value = Optional(Function({ json.Json }, { DataLayout })) },
--:   { discriminator = "texture item address" },
--:   { discriminator = "code address" },
--:   { discriminator = "data address", data_address_name = String },
--:   { discriminator = "padding to alignment", alignment_bytes = Number },
--:   { discriminator = "obfuscated text", text_byte_count_field_name = String },
--:   { discriminator = "unread", unread_data_description = String },
--:   { discriminator = "address of following data", following_data_byte_count_field_name = String },
--:   { discriminator = "special", read_special_value = Function({ DataLayoutContext, DataChunkCursor }, { json.Json }), write_special_value = Function({ DataLayoutContext, DataChunkBuilder, json.Json }, {}) }
--: )
--: is_data_type(DataLayout)
-- find_is_present: nil if the field is always there.
--: DataLayoutField = { layout_field_name = String, field_layout = DataLayout, find_is_present = Optional(Function({ DataLayoutContext }, { Boolean })) }
--: is_data_type(DataLayoutField)
--: ChunkLayout = { chunk_root_layout = DataLayout, layout_version_candidates = List(Number) }
-- find_texture_item_index(address): The index, from 0, of the item of the chunk "TPAG" at this address, or nil.

-- loaded_chunk_bytes: The chunk, or its beginning if the rest only has the contents of files. first_chunk_byte_offset: Its offset in the data file.
-- find_string_at_address(address): nil if there is no string.
-- minimum_version_number: The data file was probably made by this version or a newer one.
-- can_be_long_term_support: Whether the data file lacks the chunks that the version with long-term support doesn't have.
--: DataChunkSource = {
--:   loaded_chunk_bytes = String, first_chunk_byte_offset = Number, full_chunk_byte_count = Number, find_string_at_address = Function({ Number }, { Optional(String) }), find_texture_item_index = Function({ Number }, { Optional(Number) }), source_code_format_version = Number, source_engine_build_number = Number,
--:   minimum_version_number = Number, can_be_long_term_support = Boolean
--: }
--: is_data_type(DataChunkSource)
-- chunk_value: Records are objects, and lists are lists. Addresses of records are replaced by the records, so that null is one that the data file doesn't have. 64-bit integers are
--   texts with their decimal digits, as are numbers that aren't finite ("NaN", "Infinity" and "-Infinity"). Texts are usually UTF-8. Ranges of bytes, such as images, are objects with
--   "range_start_byte" and "range_byte_count".
-- chunk_data_losses: What chunk_value lacks.
--: ReadDataChunk = { chunk_value = json.Json, chunk_data_losses = List(results.DataLoss), read_layout_version_number = Number, is_read_as_long_term_support = Boolean }
-- Returns nil and the reason if the chunk can't be read. Calls the last argument at least every few milliseconds, as in results.RunInSlices.
--: ReadDataChunkWithLayout = Function({ DataChunkSource, ChunkLayout, Function({}, {}) }, { Optional(ReadDataChunk), String })

-- Spine animations store their texts with a number added to each byte.
local function add_to_obfuscated_bytes(bytes, sign)
	--: is(bytes, String); is(sign, Number)
	--: returns(String)
	local key, changed_parts = 42, {} --: is(changed_parts, List(String))
	for block_start = 1, #bytes, 4096 do
		local block = { string.byte(bytes, block_start, math.min(block_start + 4095, #bytes)) }
		for index, byte_value in ipairs(block) do
			block[index] = (byte_value + sign * key) % 256
			-- Only the lowest 8 bits of the key matter.
			key = key * (key + 1) % 256
		end
		for _, byte_value in ipairs(block) do changed_parts[#changed_parts + 1] = string.char(byte_value) end
	end
	return table.concat(changed_parts)
end
function M.decode_obfuscated_text(bytes)
	--: is(bytes, String)
	--: returns(String)
	return add_to_obfuscated_bytes(bytes, -1)
end
function M.encode_obfuscated_text(text)
	--: is(text, String)
	--: returns(String)
	return add_to_obfuscated_bytes(text, 1)
end

-- Versions can be compared as numbers.
function M.create_version_number(major, minor, release, build)
	--: is(major, Number); is(minor, Optional(Number)); is(release, Optional(Number)); is(build, Optional(Number))
	--: returns(Number)
	return ((major * 1000 + (minor or 0)) * 1000 + (release or 0)) * 100000 + (build or 0)
end
local version_number = M.create_version_number

-- Building layouts --------------------------------------------------------------------------------

local function number_layout(number_encoding)
	--: is(number_encoding, DataNumberEncoding)
	--: returns(DataLayout)
	return { discriminator = "number", number_encoding = number_encoding }
end
local uint8_layout, uint16_layout, int16_layout, uint32_layout, int32_layout, uint64_layout, int64_layout, float32_layout, boolean_layout = number_layout("u8"), number_layout("u16"), number_layout("i16"), number_layout("u32"), number_layout("i32"), number_layout("u64"), number_layout("i64"), number_layout("f32"), number_layout("boolean")
local text_address_layout, following_data_address_layout = { discriminator = "text" }, { discriminator = "address of following data", following_data_byte_count_field_name = "image_byte_count" } --: is(text_address_layout, DataLayout); is(following_data_address_layout, DataLayout)

local function layout_field(layout_field_name, field_layout, find_is_present)
	--: is(layout_field_name, String); is(field_layout, DataLayout); is(find_is_present, Optional(Function({ DataLayoutContext }, { Boolean })))
	--: returns(DataLayoutField)
	return { layout_field_name = layout_field_name, field_layout = field_layout, find_is_present = find_is_present }
end
local function record_layout(record_layout_fields)
	--: is(record_layout_fields, List(DataLayoutField))
	--: returns(DataLayout)
	return { discriminator = "record", record_layout_fields = record_layout_fields }
end
local function list_layout(list_item_layout)
	--: is(list_item_layout, DataLayout)
	--: returns(DataLayout)
	return { discriminator = "list", has_16_bit_count = false, list_item_layout = list_item_layout }
end
local function pointer_list_layout(pointed_item_layout, item_alignment_bytes)
	--: is(pointed_item_layout, DataLayout); is(item_alignment_bytes, Optional(Number))
	--: returns(DataLayout)
	return { discriminator = "pointer list", pointed_item_layout = pointed_item_layout, item_alignment_bytes = item_alignment_bytes or 1 }
end
local function pointer_layout(pointer_target_layout)
	--: is(pointer_target_layout, DataLayout)
	--: returns(DataLayout)
	return { discriminator = "pointer", pointer_target_layout = pointer_target_layout }
end
local function repeated_layout_of(repeated_layout, find_repetition_count)
	--: is(repeated_layout, DataLayout); is(find_repetition_count, Function({ DataLayoutContext, DataChunkCursor }, { Number }))
	--: returns(DataLayout)
	return { discriminator = "repeated", repeated_layout = repeated_layout, find_repetition_count = find_repetition_count, is_repeated_until_item_end = false }
end
local function byte_range_layout(find_range_byte_count)
	--: is(find_range_byte_count, Function({ DataLayoutContext }, { Number }))
	--: returns(DataLayout)
	return { discriminator = "byte range", find_range_byte_count = find_range_byte_count, count_field_offset = 0 }
end
local function choice_layout(choose_layout)
	--: is(choose_layout, Function({ DataLayoutContext, DataChunkCursor }, { Optional(DataLayout) }))
	--: returns(DataLayout)
	return { discriminator = "choice", choose_layout = choose_layout }
end
local function unread_layout(unread_data_description)
	--: is(unread_data_description, String)
	--: returns(DataLayout)
	return { discriminator = "unread", unread_data_description = unread_data_description }
end
local function special_layout(read_special_value, write_special_value)
	--: is(read_special_value, Function({ DataLayoutContext, DataChunkCursor }, { json.Json })); is(write_special_value, Function({ DataLayoutContext, DataChunkBuilder, json.Json }, {}))
	--: returns(DataLayout)
	return { discriminator = "special", read_special_value = read_special_value, write_special_value = write_special_value }
end
local texture_item_address_layout, code_address_layout = { discriminator = "texture item address" }, { discriminator = "code address" } --: is(texture_item_address_layout, DataLayout); is(code_address_layout, DataLayout)
local function data_address_layout(data_address_name)
	--: is(data_address_name, String)
	--: returns(DataLayout)
	return { discriminator = "data address", data_address_name = data_address_name }
end
local align_to_4_layout = { discriminator = "padding to alignment", alignment_bytes = 4 } --: is(align_to_4_layout, DataLayout)
local function obfuscated_text_layout(count_field_name)
	--: is(count_field_name, String)
	--: returns(DataLayout)
	return { discriminator = "obfuscated text", text_byte_count_field_name = count_field_name }
end

local function is_since_version(first_version_number)
	--: is(first_version_number, Number)
	--: returns(Function({ DataLayoutContext }, { Boolean }))
	return function(context) return context.layout_version_number >= first_version_number end
end
local function is_before_version(version_number)
	--: is(version_number, Number)
	--: returns(Function({ DataLayoutContext }, { Boolean }))
	return function(context) return context.layout_version_number < version_number end
end
local function is_since_version_without_long_term_support(first_version_number)
	--: is(first_version_number, Number)
	--: returns(Function({ DataLayoutContext }, { Boolean }))
	return function(context) return context.layout_version_number >= first_version_number and not context.is_long_term_support end
end
local function is_since_code_format(first_code_format_version)
	--: is(first_code_format_version, Number)
	--: returns(Function({ DataLayoutContext }, { Boolean }))
	return function(context) return context.code_format_version >= first_code_format_version end
end
local is_game_maker_2 = is_since_version(version_number(2))

local function get_number_field(context, field_name)
	--: is(context, DataLayoutContext); is(field_name, String)
	--: returns(Number)
	local value = context.read_fields[field_name]
	return type(value) == "number" and value or 0
end
local function get_count_from_field(field_name)
	--: is(field_name, String)
	--: returns(Function({ DataLayoutContext }, { Number }))
	return function(context) return get_number_field(context, field_name) end
end
local function counted_layout(repeated_layout, count_field_name)
	--: is(repeated_layout, DataLayout); is(count_field_name, String)
	--: returns(DataLayout)
	return { discriminator = "repeated", repeated_layout = repeated_layout, find_repetition_count = get_count_from_field(count_field_name), repetition_count_field_name = count_field_name, is_repeated_until_item_end = false }
end
-- count_field_offset: The field has this much more than the number of bytes.
local function counted_byte_range_layout(count_field_name, count_field_offset)
	--: is(count_field_name, String); is(count_field_offset, Optional(Number))
	--: returns(DataLayout)
	local offset = count_field_offset or 0
	return { discriminator = "byte range", find_range_byte_count = function(context) return get_number_field(context, count_field_name) - offset end, range_byte_count_field_name = count_field_name, count_field_offset = offset }
end
local function get_fixed_count(repetition_count)
	--: is(repetition_count, Number)
	--: returns(Function({ DataLayoutContext }, { Number }))
	return function() return repetition_count end
end
local function fields_with_same_layout(prefixes, field_layout)
	--: is(prefixes, List(String)); is(field_layout, DataLayout)
	--: returns(List(DataLayoutField))
	local fields = {} --: is(fields, List(DataLayoutField))
	for index, name in ipairs(prefixes) do fields[index] = layout_field(name, field_layout) end
	return fields
end
local function join_fields(field_lists)
	--: is(field_lists, List(List(DataLayoutField)))
	--: returns(List(DataLayoutField))
	local joined_fields = {} --: is(joined_fields, List(DataLayoutField))
	for _, fields in ipairs(field_lists) do
		for _, one_field in ipairs(fields) do joined_fields[#joined_fields + 1] = one_field end
	end
	return joined_fields
end
-- Some chunks begin with the version of their own format.
local function with_format_version(layout)
	--: is(layout, DataLayout)
	--: returns(DataLayout)
	return record_layout({
		layout_field("chunk_format_version", special_layout(function(_, cursor)
			cursor.align_read_position()
			if cursor.read_data_number("u32") ~= 1 then cursor.fail_as_other_layout() end
			return 1
		end, function(_, builder)
			builder.align_write_position(4)
			builder.write_data_number("u32", 1)
		end)),
		layout_field("items", layout),
	})
end

-- General information -----------------------------------------------------------------------------

M.game_information_layout = record_layout({
	layout_field("is_debugger_disabled", uint8_layout), layout_field("code_format_version", uint8_layout), layout_field("padding", uint16_layout), layout_field("file_name", text_address_layout), layout_field("configuration", text_address_layout), layout_field("last_object_id", uint32_layout), layout_field("last_tile_id", uint32_layout), layout_field("game_id", uint32_layout),
	layout_field("direct_play_guid", byte_range_layout(get_fixed_count(16))), layout_field("name", text_address_layout), layout_field("version_major", uint32_layout), layout_field("version_minor", uint32_layout), layout_field("version_release", uint32_layout), layout_field("version_build", uint32_layout),
	layout_field("window_width", uint32_layout), layout_field("window_height", uint32_layout), layout_field("flags", uint32_layout), layout_field("license_crc32", uint32_layout), layout_field("license_md5", byte_range_layout(get_fixed_count(16))), layout_field("created_at_unix_seconds", uint64_layout), layout_field("display_name", text_address_layout),
	layout_field("active_targets", uint64_layout), layout_field("function_classifications", uint64_layout), layout_field("steam_app_id", int32_layout), layout_field("debugger_port", uint32_layout, is_since_code_format(14)), layout_field("room_order", list_layout(int32_layout)),
	layout_field("checked_random_numbers", byte_range_layout(get_fixed_count(40)), is_game_maker_2), layout_field("frames_per_second", float32_layout, is_game_maker_2), layout_field("allows_statistics", boolean_layout, is_game_maker_2), layout_field("game_guid", byte_range_layout(get_fixed_count(16)), is_game_maker_2),
}) --: is(M.game_information_layout, DataLayout)

local constants_layout = list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("value", text_address_layout) }))
local flags_options = record_layout({
	layout_field("format_marker", int32_layout), layout_field("shader_extension_version", int32_layout), layout_field("flags", uint64_layout), layout_field("scale", int32_layout), layout_field("window_color", uint32_layout), layout_field("color_depth", uint32_layout), layout_field("resolution", uint32_layout), layout_field("frequency", uint32_layout), layout_field("vertex_sync", uint32_layout), layout_field("priority", uint32_layout),
	layout_field("background_image_index", texture_item_address_layout), layout_field("foreground_image_index", texture_item_address_layout), layout_field("loading_image_index", texture_item_address_layout), layout_field("loading_image_alpha", uint32_layout), layout_field("constants", constants_layout),
})
local boolean_options = record_layout(join_fields({
	fields_with_same_layout({ "full_screen", "interpolate_pixels", "use_new_audio", "no_border", "show_cursor" }, boolean_layout), { layout_field("scale", int32_layout) }, fields_with_same_layout({ "sizeable", "stay_on_top" }, boolean_layout), { layout_field("window_color", uint32_layout), layout_field("change_resolution", boolean_layout) },
	fields_with_same_layout({ "color_depth", "resolution", "frequency" }, uint32_layout), { layout_field("no_buttons", boolean_layout), layout_field("vertex_sync", uint32_layout) }, fields_with_same_layout({ "screen_key", "help_key", "quit_key", "save_key", "screenshot_key", "close_button" }, boolean_layout),
	{ layout_field("priority", uint32_layout) }, fields_with_same_layout({ "freeze", "show_progress" }, boolean_layout), fields_with_same_layout({ "background_image_index", "foreground_image_index", "loading_image_index" }, texture_item_address_layout),
	{ layout_field("loading_image_is_transparent", boolean_layout), layout_field("loading_image_alpha", uint32_layout) }, fields_with_same_layout({ "scale_progress", "display_errors", "write_errors", "abort_on_errors", "treat_uninitialized_as_zero", "creation_event_order" }, boolean_layout), { layout_field("constants", constants_layout) },
}))
local options_layout = { discriminator = "choice", choose_layout = function(_, cursor) return cursor.peek_data_number("i32") == -2 ^ 31 and flags_options or boolean_options end,
	choose_layout_for_value = function(value) return type(value) == "table" and value.discriminator == "object" and value.fields.format_marker ~= nil and flags_options or boolean_options end } --: is(options_layout, DataLayout)

-- Curves and sequences --------------------------------------------------------------

local curve_points = list_layout(record_layout({
	layout_field("x", float32_layout), layout_field("value", float32_layout), layout_field("bezier_x0", float32_layout, is_since_version(version_number(2, 3, 1))), layout_field("bezier_y0", float32_layout, is_since_version(version_number(2, 3, 1))), layout_field("bezier_x1", float32_layout, is_since_version(version_number(2, 3, 1))), layout_field("bezier_y1", float32_layout, is_since_version(version_number(2, 3, 1))),
	layout_field("padding", uint32_layout, is_before_version(version_number(2, 3, 1))),
}))
local curve_fields = { layout_field("graph_type", uint32_layout), layout_field("channels", list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("curve_type", uint32_layout), layout_field("iterations", uint32_layout), layout_field("points", curve_points) }))) } --: is(curve_fields, List(DataLayoutField))
local named_curve = record_layout(join_fields({ { layout_field("name", text_address_layout) }, curve_fields }))

local function keyframes(value_layout)
	--: is(value_layout, DataLayout)
	--: returns(DataLayout)
	return list_layout(record_layout({ layout_field("key", float32_layout), layout_field("length", float32_layout), layout_field("is_stretched", boolean_layout), layout_field("is_disabled", boolean_layout), layout_field("channels", list_layout(record_layout({ layout_field("channel", int32_layout), layout_field("value", value_layout) }))) }))
end
local function interpolated_keyframes(value_layout)
	--: is(value_layout, DataLayout)
	--: returns(DataLayout)
	return record_layout({ layout_field("interpolation", int32_layout), layout_field("keyframes", keyframes(record_layout({
		layout_field("value", value_layout), layout_field("has_own_curve", boolean_layout), layout_field("curve_id", int32_layout),
		layout_field("own_curve", record_layout(curve_fields), function(context) return context.read_fields.has_own_curve == true end),
	}))) })
end
local keyframes_by_track_type = {
	GMAudioTrack = keyframes(record_layout({ layout_field("sound_id", int32_layout), layout_field("always_zero", uint32_layout), layout_field("playback_mode", int32_layout) })),
	GMInstanceTrack = keyframes(int32_layout), GMGraphicTrack = keyframes(int32_layout), GMSequenceTrack = keyframes(int32_layout), GMSpriteFramesTrack = keyframes(int32_layout), GMBoolTrack = keyframes(int32_layout), GMParticleTrack = keyframes(int32_layout), GMStringTrack = keyframes(text_address_layout),
	GMColourTrack = interpolated_keyframes(int32_layout), GMRealTrack = interpolated_keyframes(float32_layout), GMAudioEffectTrack = interpolated_keyframes(float32_layout),
	GMTextTrack = keyframes(record_layout({ layout_field("text", text_address_layout), layout_field("is_wrapped", boolean_layout), layout_field("alignment", int32_layout), layout_field("font_id", int32_layout), layout_field("wrap_mode", int32_layout, is_since_version(version_number(2024, 14))), layout_field("origin", int32_layout, is_since_version(version_number(2024, 14))) })),
} --: is(keyframes_by_track_type, Map(String, DataLayout))
local track_layout = choice_layout(function() return nil end)
-- A track can contain tracks.
track_layout = record_layout({
	layout_field("track_type", text_address_layout), layout_field("name", text_address_layout), layout_field("builtin_name", int32_layout), layout_field("traits", int32_layout), layout_field("is_creation_track", boolean_layout), layout_field("tag_count", int32_layout), layout_field("owned_curve_count", int32_layout), layout_field("track_count", int32_layout),
	layout_field("tags", repeated_layout_of(int32_layout, get_count_from_field("tag_count"))), layout_field("owned_curves", repeated_layout_of(record_layout({ layout_field("resource_type", text_address_layout), layout_field("curve", named_curve) }), get_count_from_field("owned_curve_count"))),
	layout_field("tracks", repeated_layout_of(choice_layout(function() return track_layout end), get_count_from_field("track_count"))),
	layout_field("keyframes", choice_layout(function(context)
		local track_type = context.read_fields.track_type
		-- Groups and masks have none.
		return type(track_type) == "string" and keyframes_by_track_type[track_type] or record_layout({})
	end)),
})
local sequence_layout = record_layout({
	layout_field("name", text_address_layout), layout_field("playback", uint32_layout), layout_field("playback_speed", float32_layout), layout_field("playback_speed_type", uint32_layout), layout_field("length", float32_layout), layout_field("origin_x", int32_layout), layout_field("origin_y", int32_layout), layout_field("volume", float32_layout), layout_field("width", float32_layout, is_since_version(version_number(2024, 13))), layout_field("height", float32_layout, is_since_version(version_number(2024, 13))),
	layout_field("broadcast_messages", keyframes(list_layout(text_address_layout))), layout_field("tracks", list_layout(track_layout)), layout_field("functions", list_layout(record_layout({ layout_field("id", int32_layout), layout_field("name", text_address_layout) }))), layout_field("moments", keyframes(list_layout(text_address_layout))),
})

-- Sprites ------------------------------------------------------------------------------------------

local function calculate_mask_byte_count(context)
	--: is(context, DataLayoutContext)
	--: returns(Number)
	local width, height = get_number_field(context, "width"), get_number_field(context, "height")
	if context.layout_version_number >= version_number(2024, 6) then
		width, height = get_number_field(context, "margin_right") - get_number_field(context, "margin_left") + 1, get_number_field(context, "margin_bottom") - get_number_field(context, "margin_top") + 1
	end
	return math.floor((width + 7) / 8) * height * get_number_field(context, "collision_mask_count")
end
local function is_special_sprite(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return get_number_field(context, "special_sprite_marker") == -1
end
local function is_sprite_with_images(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return not is_special_sprite(context) or get_number_field(context, "sprite_type") == 0
end

-- Flash animations and vector drawings --

local is_since_2022_1 = is_since_version(version_number(2022, 1))
local function is_before_2022_1(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return context.layout_version_number < version_number(2022, 1)
end
local function is_since_2023_1_without_long_term_support(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return context.layout_version_number >= version_number(2023, 1) and not context.is_long_term_support
end
local function is_not_since_2023_1_without_long_term_support(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return not is_since_2023_1_without_long_term_support(context)
end
local function number_field_is(field_name, expected_number)
	--: is(field_name, String); is(expected_number, Number)
	--: returns(Function({ DataLayoutContext }, { Boolean }))
	return function(context) return get_number_field(context, field_name) == expected_number end
end
local function number_field_is_at_least(field_name, minimum_number)
	--: is(field_name, String); is(minimum_number, Number)
	--: returns(Function({ DataLayoutContext }, { Boolean }))
	return function(context) return get_number_field(context, field_name) >= minimum_number end
end
-- A number that has to be one of these, so that other data isn't taken for this.
local function checked_number_layout(allowed_numbers)
	--: is(allowed_numbers, List(Number))
	--: returns(DataLayout)
	return special_layout(function(_, cursor)
		local number = cursor.read_data_number("i32")
		for _, allowed_number in ipairs(allowed_numbers) do
			if number == allowed_number then return number end
		end
		cursor.fail_as_other_layout()
		return number
	end, function(_, builder, value) builder.write_data_number("i32", value) end)
end

local texture_item_list = list_layout(texture_item_address_layout)
local function point_layout(number_layout_of_coordinates)
	--: is(number_layout_of_coordinates, DataLayout)
	--: returns(DataLayout)
	return record_layout(fields_with_same_layout({ "x", "y" }, number_layout_of_coordinates))
end
local float_point_layout, integer_point_layout = point_layout(float32_layout), point_layout(int32_layout)
local matrix_layout = repeated_layout_of(float32_layout, get_fixed_count(9))
local color_layout = record_layout(fields_with_same_layout({ "red", "green", "blue", "alpha" }, uint8_layout))
local bounds_fields = fields_with_same_layout({ "minimum_x", "maximum_x", "minimum_y", "maximum_y" }, float32_layout)
local triangle_layout = repeated_layout_of(int32_layout, get_fixed_count(3))
local fill_style_by_type = {
	[1] = record_layout({ layout_field("color", color_layout) }),
	[2] = record_layout({
		layout_field("gradient_type", checked_number_layout({ 0, 1 })), layout_field("texture_item_number", int32_layout, is_since_2022_1), layout_field("transformation_matrix", matrix_layout), layout_field("record_count", int32_layout),
		layout_field("records", counted_layout(record_layout({ layout_field("ratio", int32_layout), layout_field("color", color_layout) }), "record_count")),
	}),
	[3] = record_layout({ layout_field("bitmap_fill_type", checked_number_layout({ 0, 1, 2, 3 })), layout_field("character_id", int32_layout), layout_field("transformation_matrix", matrix_layout) }),
} --: is(fill_style_by_type, Map(Number, DataLayout))
local fill_style_layout = record_layout({
	layout_field("fill_type", int32_layout), layout_field("fill", choice_layout(function(context) return fill_style_by_type[get_number_field(context, "fill_type")] end)),
})
local function shape_fields(subshape_layout)
	--: is(subshape_layout, DataLayout)
	--: returns(List(DataLayoutField))
	return join_fields({ bounds_fields, {
		layout_field("style_group_count", int32_layout),
		layout_field("style_groups", counted_layout(record_layout({
			layout_field("fill_style_count", int32_layout), layout_field("line_style_count", int32_layout), layout_field("subshape_count", int32_layout), layout_field("fill_styles", counted_layout(fill_style_layout, "fill_style_count")),
			layout_field("line_styles", counted_layout(color_layout, "line_style_count")), layout_field("subshapes", counted_layout(subshape_layout, "subshape_count")),
		}), "style_group_count")),
	} })
end
local subshape_style_fields = fields_with_same_layout({ "first_fill_style", "second_fill_style", "line_style" }, int32_layout)
local flash_subshape_layout = record_layout(join_fields({
	subshape_style_fields,
	fields_with_same_layout({ "point_count", "line_count", "triangle_count", "line_point_count", "line_triangle_count", "antialiasing_line_count", "antialiasing_vector_count", "line_antialiasing_line_count", "line_antialiasing_vector_count" }, int32_layout),
	{
		layout_field("points", counted_layout(float_point_layout, "point_count")), layout_field("lines", counted_layout(integer_point_layout, "line_count")), layout_field("triangles", counted_layout(triangle_layout, "triangle_count")), layout_field("line_points", counted_layout(float_point_layout, "line_point_count")),
		layout_field("line_triangles", counted_layout(triangle_layout, "line_triangle_count")), layout_field("antialiasing_lines", counted_layout(integer_point_layout, "antialiasing_line_count")), layout_field("antialiasing_vectors", counted_layout(float_point_layout, "antialiasing_vector_count")),
		layout_field("line_antialiasing_lines", counted_layout(integer_point_layout, "line_antialiasing_line_count")), layout_field("line_antialiasing_vectors", counted_layout(float_point_layout, "line_antialiasing_vector_count")),
	},
}))
-- UndertaleModTool reads some counts and drops them, and writes zeros.
local zero_layout = checked_number_layout({ 0 })
local vector_subshape_layout = record_layout(join_fields({
	subshape_style_fields,
	{
		layout_field("point_count", int32_layout), layout_field("point_color_count", int32_layout), layout_field("unused_first_count", zero_layout), layout_field("triangle_count", int32_layout), layout_field("unused_second_count", zero_layout), layout_field("unused_third_count", zero_layout),
		layout_field("antialiasing_line_count", int32_layout), layout_field("antialiasing_vector_count", int32_layout), layout_field("unused_fourth_count", zero_layout), layout_field("unused_fifth_count", zero_layout),
		layout_field("points", counted_layout(float_point_layout, "point_count")), layout_field("point_colors", counted_layout(uint32_layout, "point_color_count")), layout_field("triangles", counted_layout(triangle_layout, "triangle_count")),
		layout_field("antialiasing_lines", counted_layout(integer_point_layout, "antialiasing_line_count")), layout_field("antialiasing_vectors", counted_layout(float_point_layout, "antialiasing_vector_count")),
	},
}))
local flash_bitmap_layout = record_layout({
	layout_field("bitmap_type", checked_number_layout({ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 })), layout_field("width", int32_layout), layout_field("height", int32_layout), layout_field("texture_item_number", int32_layout, is_since_2022_1),
	layout_field("image_byte_count", int32_layout, is_before_2022_1), layout_field("alpha_byte_count", int32_layout, is_before_2022_1), layout_field("color_palette_byte_count", int32_layout, is_before_2022_1),
	layout_field("image", counted_byte_range_layout("image_byte_count"), is_before_2022_1), layout_field("alpha", counted_byte_range_layout("alpha_byte_count"), is_before_2022_1), layout_field("color_palette", counted_byte_range_layout("color_palette_byte_count"), is_before_2022_1),
	layout_field("end_padding", align_to_4_layout, is_before_2022_1),
})
local flash_used_item_layout = record_layout({
	layout_field("item_type", checked_number_layout({ 1, 2 })), layout_field("character_id", int32_layout),
	layout_field("shape", record_layout(shape_fields(flash_subshape_layout)), number_field_is("item_type", 1)), layout_field("bitmap", flash_bitmap_layout, number_field_is("item_type", 2)),
})
local flash_frame_layout = record_layout(join_fields({
	{ layout_field("object_count", int32_layout) }, bounds_fields,
	{ layout_field("objects", counted_layout(record_layout(join_fields({
		fields_with_same_layout({ "character_id", "character_index", "depth", "clipping_depth" }, int32_layout),
		{ layout_field("additive_color", repeated_layout_of(int32_layout, get_fixed_count(4))), layout_field("multiplied_color", repeated_layout_of(int32_layout, get_fixed_count(4))) },
		bounds_fields, { layout_field("transformation_matrix", matrix_layout) },
	})), "object_count")) },
}))
local byte_block_layout = record_layout({ layout_field("byte_count", int32_layout), layout_field("bytes", counted_byte_range_layout("byte_count")), layout_field("end_padding", align_to_4_layout) })
local flash_sprite_fields = join_fields({
	{
		layout_field("flash_format_version", checked_number_layout({ 7, 8 })), layout_field("texture_item_indices", texture_item_list, number_field_is("flash_format_version", 8)), layout_field("start_padding", align_to_4_layout),
		-- The highest bit is always set.
		layout_field("jpeg_table_byte_count_with_flag", int32_layout), layout_field("timeline_format_version", checked_number_layout({ 7, 8 })), layout_field("jpeg_table", counted_byte_range_layout("jpeg_table_byte_count_with_flag", -2 ^ 31)), layout_field("jpeg_table_padding", align_to_4_layout),
		layout_field("used_item_count", int32_layout), layout_field("used_items", counted_layout(flash_used_item_layout, "used_item_count")), layout_field("frames_per_second", int32_layout), layout_field("frame_count", int32_layout),
	}, bounds_fields, {
		layout_field("timeline_mask_count", int32_layout), layout_field("timeline_mask_width", int32_layout), layout_field("timeline_mask_height", int32_layout), layout_field("frames", counted_layout(flash_frame_layout, "frame_count")), layout_field("timeline_masks", counted_layout(byte_block_layout, "timeline_mask_count")),
	},
})

local vector_shape_layout = record_layout(join_fields({ { layout_field("start_padding", align_to_4_layout), layout_field("shape_format_version", checked_number_layout({ 3, 4 })) }, shape_fields(vector_subshape_layout) }))
local function is_vector_version_4(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return get_number_field(context, "vector_format_version") >= 4
end
local function is_vector_version_3(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return get_number_field(context, "vector_format_version") < 4
end
local vector_sprite_fields = {
	layout_field("vector_format_version", checked_number_layout({ 3, 4 })), layout_field("texture_item_indices", texture_item_list), layout_field("frame_to_shape_count", int32_layout, is_vector_version_4),
	layout_field("frame_to_shape_indices", counted_layout(int32_layout, "frame_to_shape_count"), is_vector_version_4), layout_field("shape_count", int32_layout, is_vector_version_4), layout_field("shapes", counted_layout(vector_shape_layout, "shape_count"), is_vector_version_4),
	layout_field("shapes", repeated_layout_of(vector_shape_layout, get_fixed_count(1)), is_vector_version_3), layout_field("vector_mask_count", int32_layout), layout_field("vector_mask_width", int32_layout), layout_field("vector_mask_height", int32_layout),
	-- Before version 4, the count is a boolean.
	layout_field("run_length_encoded_masks", counted_layout(byte_block_layout, "vector_mask_count")),
} --: is(vector_sprite_fields, List(DataLayoutField))

-- Spine animations --

local function spine_page_layout(page_data_fields)
	--: is(page_data_fields, List(DataLayoutField))
	--: returns(DataLayout)
	return record_layout(join_fields({ fields_with_same_layout({ "page_width", "page_height" }, int32_layout), page_data_fields }))
end
local spine_pages_layout = choice_layout(function(context)
	local page_layout = is_since_2023_1_without_long_term_support(context) and spine_page_layout({ layout_field("texture_entry_byte_count", int32_layout) })
		or spine_page_layout({ layout_field("image_byte_count", int32_layout), layout_field("image", counted_byte_range_layout("image_byte_count")) })
	return { discriminator = "repeated", repeated_layout = page_layout, find_repetition_count = get_count_from_field("page_count"), is_repeated_until_item_end = false }
end)
local function is_first_spine_version(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return get_number_field(context, "spine_format_version") == 1
end
local function is_later_spine_version(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return get_number_field(context, "spine_format_version") > 1
end
local spine_sprite_fields = {
	layout_field("start_padding", align_to_4_layout), layout_field("texture_item_indices", texture_item_list, is_since_2023_1_without_long_term_support), layout_field("spine_format_version", checked_number_layout({ 1, 2, 3 })),
	layout_field("spine_cache_format_version", checked_number_layout({ 1 }), number_field_is_at_least("spine_format_version", 3)), layout_field("skeleton_json_byte_count", int32_layout), layout_field("atlas_byte_count", int32_layout),
	layout_field("image_byte_count", int32_layout, is_first_spine_version), layout_field("page_count", int32_layout, is_later_spine_version), layout_field("page_width", int32_layout, is_first_spine_version), layout_field("page_height", int32_layout, is_first_spine_version),
	layout_field("skeleton_json", obfuscated_text_layout("skeleton_json_byte_count")), layout_field("atlas", obfuscated_text_layout("atlas_byte_count")), layout_field("image", counted_byte_range_layout("image_byte_count"), is_first_spine_version),
	layout_field("pages", spine_pages_layout, is_later_spine_version),
} --: is(spine_sprite_fields, List(DataLayoutField))
local special_sprite_content_by_type = { [1] = record_layout(flash_sprite_fields), [2] = record_layout(spine_sprite_fields), [3] = record_layout(vector_sprite_fields) } --: is(special_sprite_content_by_type, Map(Number, DataLayout))
local sprite_layout = record_layout({
	layout_field("name", text_address_layout), layout_field("width", uint32_layout), layout_field("height", uint32_layout), layout_field("margin_left", int32_layout), layout_field("margin_right", int32_layout), layout_field("margin_bottom", int32_layout), layout_field("margin_top", int32_layout), layout_field("is_transparent", boolean_layout), layout_field("is_smooth", boolean_layout), layout_field("is_preloaded", boolean_layout),
	layout_field("bounding_box_mode", uint32_layout), layout_field("collision_mask_type", uint32_layout), layout_field("origin_x", int32_layout), layout_field("origin_y", int32_layout),
	-- -1, or the number of images in a sprite without what follows here.
	layout_field("special_sprite_marker", int32_layout), layout_field("sprite_format_version", uint32_layout, is_special_sprite), layout_field("sprite_type", uint32_layout, is_special_sprite),
	layout_field("playback_speed", float32_layout, function(context) return is_special_sprite(context) and is_game_maker_2(context) end), layout_field("playback_speed_type", uint32_layout, function(context) return is_special_sprite(context) and is_game_maker_2(context) end),
	layout_field("sequence", pointer_layout(record_layout({ layout_field("sequence_format_version", uint32_layout), layout_field("sequence", sequence_layout) })), function(context) return get_number_field(context, "sprite_format_version") >= 2 and is_game_maker_2(context) end),
	layout_field("nine_slice", pointer_layout(record_layout({ layout_field("left", int32_layout), layout_field("top", int32_layout), layout_field("right", int32_layout), layout_field("bottom", int32_layout), layout_field("is_enabled", boolean_layout), layout_field("tile_modes", repeated_layout_of(int32_layout, get_fixed_count(5))) })), function(context) return get_number_field(context, "sprite_format_version") >= 3 and is_game_maker_2(context) end),
	layout_field("flash_animation", special_sprite_content_by_type[1] or record_layout({}), function(context) return not is_sprite_with_images(context) and get_number_field(context, "sprite_type") == 1 end),
	layout_field("spine_animation", special_sprite_content_by_type[2] or record_layout({}), function(context) return not is_sprite_with_images(context) and get_number_field(context, "sprite_type") == 2 end),
	layout_field("vector_drawing", special_sprite_content_by_type[3] or record_layout({}), function(context) return not is_sprite_with_images(context) and get_number_field(context, "sprite_type") == 3 end),
	layout_field("unknown_sprite_content", choice_layout(function() return nil end), function(context) return not is_sprite_with_images(context) and not special_sprite_content_by_type[get_number_field(context, "sprite_type")] end),
	layout_field("image_count", uint32_layout, function(context) return is_special_sprite(context) and is_sprite_with_images(context) end), layout_field("texture_item_indices", repeated_layout_of(texture_item_address_layout, function(context) return get_number_field(context, is_special_sprite(context) and "image_count" or "special_sprite_marker") end), is_sprite_with_images),
	layout_field("collision_mask_count", uint32_layout, is_sprite_with_images), layout_field("collision_masks", byte_range_layout(calculate_mask_byte_count), is_sprite_with_images), layout_field("collision_mask_padding", align_to_4_layout, is_sprite_with_images),
})

-- Objects and rooms -------------------------------------------------------------------------------

local action_layout = record_layout({
	layout_field("library_id", uint32_layout), layout_field("id", uint32_layout), layout_field("kind", uint32_layout), layout_field("uses_relative", boolean_layout), layout_field("is_question", boolean_layout), layout_field("uses_apply_to", boolean_layout), layout_field("execution_type", uint32_layout), layout_field("name", text_address_layout), layout_field("code_id", int32_layout),
	layout_field("argument_count", uint32_layout), layout_field("who", int32_layout), layout_field("is_relative", boolean_layout), layout_field("is_not", boolean_layout), layout_field("always_zero", uint32_layout),
})
local object_layout = record_layout({
	layout_field("name", text_address_layout), layout_field("sprite_id", int32_layout), layout_field("is_visible", boolean_layout), layout_field("is_managed", boolean_layout, function(context) return context.layout_version_number >= version_number(2022, 5) and context.layout_version_number < version_number(2026, 1) end), layout_field("is_solid", boolean_layout),
	layout_field("depth", int32_layout), layout_field("is_persistent", boolean_layout), layout_field("parent_object_id", int32_layout), layout_field("mask_sprite_id", int32_layout), layout_field("uses_physics", boolean_layout), layout_field("is_sensor", boolean_layout), layout_field("collision_shape", uint32_layout), layout_field("density", float32_layout), layout_field("restitution", float32_layout),
	layout_field("collision_group", uint32_layout), layout_field("linear_damping", float32_layout), layout_field("angular_damping", float32_layout), layout_field("physics_vertex_count", int32_layout), layout_field("friction", float32_layout), layout_field("is_awake", boolean_layout), layout_field("is_kinematic", boolean_layout),
	layout_field("physics_vertices", repeated_layout_of(record_layout({ layout_field("x", float32_layout), layout_field("y", float32_layout) }), get_count_from_field("physics_vertex_count"))),
	-- By type of event.
	layout_field("events", pointer_list_layout(pointer_list_layout(record_layout({ layout_field("event_subtype", uint32_layout), layout_field("actions", pointer_list_layout(action_layout)) })))),
})

local effect_property = record_layout({ layout_field("kind", int32_layout), layout_field("name", text_address_layout), layout_field("value", text_address_layout) })
local effect_properties = list_layout(effect_property)
local instance_fields = {
	layout_field("x", int32_layout), layout_field("y", int32_layout), layout_field("object_id", int32_layout), layout_field("instance_id", uint32_layout), layout_field("creation_code_id", int32_layout), layout_field("scale_x", float32_layout), layout_field("scale_y", float32_layout), layout_field("image_speed", float32_layout, is_since_version(version_number(2, 2, 2, 302))), layout_field("image_index", int32_layout, is_since_version(version_number(2, 2, 2, 302))),
	layout_field("color", uint32_layout), layout_field("rotation", float32_layout), layout_field("precreation_code_id", int32_layout, is_since_code_format(16)),
} --: is(instance_fields, List(DataLayoutField))
local tile_layout = record_layout({
	layout_field("x", int32_layout), layout_field("y", int32_layout), layout_field("background_or_sprite_id", int32_layout), layout_field("source_x", int32_layout), layout_field("source_y", int32_layout), layout_field("width", uint32_layout), layout_field("height", uint32_layout), layout_field("depth", int32_layout), layout_field("instance_id", uint32_layout), layout_field("scale_x", float32_layout), layout_field("scale_y", float32_layout), layout_field("color", uint32_layout),
})
local function animated_instance_fields(resource_field_name)
	--: is(resource_field_name, String)
	--: returns(List(DataLayoutField))
	return {
		layout_field("name", text_address_layout), layout_field(resource_field_name, int32_layout), layout_field("x", int32_layout), layout_field("y", int32_layout), layout_field("scale_x", float32_layout), layout_field("scale_y", float32_layout), layout_field("color", uint32_layout), layout_field("animation_speed", float32_layout), layout_field("animation_speed_type", uint32_layout), layout_field("frame_index", float32_layout), layout_field("rotation", float32_layout),
	}
end
local sprite_instance_fields, sequence_instance_fields = animated_instance_fields("sprite_id"), animated_instance_fields("sequence_id")
local text_instance_fields = {
	layout_field("name", text_address_layout), layout_field("x", int32_layout), layout_field("y", int32_layout), layout_field("font_id", int32_layout), layout_field("scale_x", float32_layout), layout_field("scale_y", float32_layout), layout_field("rotation", float32_layout), layout_field("color", uint32_layout), layout_field("origin_x", float32_layout), layout_field("origin_y", float32_layout), layout_field("text", text_address_layout), layout_field("alignment", int32_layout),
	layout_field("character_spacing", float32_layout), layout_field("line_spacing", float32_layout), layout_field("paragraph_spacing", float32_layout, is_since_version(version_number(2024, 14))), layout_field("frame_width", float32_layout), layout_field("frame_height", float32_layout), layout_field("is_wrapped", boolean_layout), layout_field("wrap_mode", int32_layout, is_since_version(version_number(2024, 14))), layout_field("origin", int32_layout, is_since_version(version_number(2024, 14))),
} --: is(text_instance_fields, List(DataLayoutField))
local particle_system_instance = record_layout({
	layout_field("name", text_address_layout), layout_field("instance_id", int32_layout, is_since_version(version_number(2024, 14))), layout_field("particle_system_id", int32_layout), layout_field("x", int32_layout), layout_field("y", int32_layout), layout_field("scale_x", float32_layout), layout_field("scale_y", float32_layout), layout_field("color", uint32_layout), layout_field("rotation", float32_layout),
})

-- Since 2024.2, the tiles of a layer are runs: below 128, so many different tiles follow, and otherwise one that is repeated so many times, and once more.
local function read_compressed_tiles(context, cursor)
	--: is(context, DataLayoutContext); is(cursor, DataChunkCursor)
	--: returns(json.Json)
	local width, height = get_number_field(context, "width_in_tiles"), get_number_field(context, "height_in_tiles")
	local tile_count, tiles = width * height, {} --: is(tiles, List(json.Json))
	-- A run of a few bytes can be of many tiles, so this can't rely on the size of the chunk.
	if tile_count > 2 ^ 22 then cursor.fail_as_other_layout() end
	while #tiles < tile_count and not cursor.has_data_layout_failed() do
		local run_byte = cursor.read_data_number("u8")
		if #tiles + (run_byte >= 128 and run_byte - 127 or run_byte) > tile_count then cursor.fail_as_other_layout() end
		if run_byte >= 128 then
			local tile = cursor.read_data_number("u32")
			cursor.count_expanded_values(run_byte - 127)
			for _ = 1, run_byte - 127 do tiles[#tiles + 1] = tile end
		else
			for _ = 1, run_byte do tiles[#tiles + 1] = cursor.read_data_number("u32") end
		end
	end
	-- If the last two tiles differ, or there is only one, another run follows that no tile belongs to.
	if tile_count > 0 and (tile_count == 1 or tiles[tile_count] ~= tiles[tile_count - 1]) and (cursor.read_data_number("u8") ~= 0x81 or cursor.read_data_number("u32") ~= 0xFFFFFFFF) then cursor.fail_as_other_layout() end
	return { discriminator = "list", items = tiles }
end
-- Encodes the runs as GameMaker does (UndertaleModTool, UndertaleRoom.cs): a run of equal tiles ends the run of different ones before it, and the
-- tile after a run of equal tiles always begins a run of different ones.
local function write_compressed_tiles(context, builder, value)
	--: is(context, DataLayoutContext); is(builder, DataChunkBuilder); is(value, json.Json)
	--: returns()
	local tiles = type(value) == "table" and value.discriminator == "list" and value.items or {}
	local tile_count = #tiles
	if tile_count ~= get_number_field(context, "width_in_tiles") * get_number_field(context, "height_in_tiles") then builder.fail_writing("a layer of tiles doesn't have width times height tiles") end
	if tile_count == 0 then return end
	local function get_tile(tile_index)
		--: is(tile_index, Number)
		--: returns(Number)
		local tile = tiles[tile_index + 1]
		return type(tile) == "number" and tile or 0
	end
	local last_tile, different_count, different_start, index = get_tile(0), 0, 0, 1
	while index <= tile_count + 1 do
		-- One past the end, a value that no tile before it can be followed by ends the last run.
		local tile = index >= tile_count and 0xFFFFFFFF or get_tile(index)
		index = index + 1
		if tile == last_tile then
			local equal_count = 2
			while index < tile_count and get_tile(index) == tile do equal_count, index = equal_count + 1, index + 1 end
			while different_count > 0 do
				local run = math.min(different_count, 127)
				builder.write_data_number("u8", run)
				for run_index = 0, run - 1 do builder.write_data_number("u32", get_tile(different_start + run_index)) end
				different_count, different_start = different_count - run, different_start + run
			end
			while equal_count > 0 do
				local run = math.min(equal_count, 128)
				builder.write_data_number("u8", 127 + run)
				builder.write_data_number("u32", last_tile)
				equal_count = equal_count - run
			end
			tile = index >= tile_count and 0 or get_tile(index)
			different_start, different_count, index = index, 0, index + 1
		else different_count = different_count + 1 end
		last_tile = tile
	end
	if context.layout_version_number >= version_number(2024, 4) then builder.align_write_position(4) end
end

local layer_content_by_type = {
	[1] = record_layout({
		layout_field("is_visible", boolean_layout), layout_field("is_foreground", boolean_layout), layout_field("sprite_id", int32_layout), layout_field("is_tiled_horizontally", boolean_layout), layout_field("is_tiled_vertically", boolean_layout), layout_field("is_stretched", boolean_layout), layout_field("color", uint32_layout), layout_field("first_frame", float32_layout), layout_field("animation_speed", float32_layout), layout_field("animation_speed_type", uint32_layout),
	}),
	[2] = record_layout({ layout_field("instance_ids", list_layout(uint32_layout)) }),
	[3] = record_layout({
		layout_field("legacy_tiles", pointer_layout(pointer_list_layout(tile_layout))), layout_field("sprites", pointer_layout(pointer_list_layout(record_layout(sprite_instance_fields)))), layout_field("sequences", pointer_layout(pointer_list_layout(record_layout(sequence_instance_fields))), is_since_version(version_number(2, 3))),
		layout_field("nine_slices", pointer_layout(pointer_list_layout(record_layout(sprite_instance_fields))), function(context) return context.layout_version_number >= version_number(2, 3) and context.layout_version_number < version_number(2, 3, 2) end),
		layout_field("particle_systems", pointer_layout(pointer_list_layout(particle_system_instance)), is_since_version_without_long_term_support(version_number(2023, 2))), layout_field("texts", pointer_layout(pointer_list_layout(record_layout(text_instance_fields))), is_since_version(version_number(2024, 6))),
	}),
	[4] = record_layout({
		layout_field("tileset_id", int32_layout), layout_field("width_in_tiles", uint32_layout), layout_field("height_in_tiles", uint32_layout), layout_field("tiles", repeated_layout_of(uint32_layout, function(context) return get_number_field(context, "width_in_tiles") * get_number_field(context, "height_in_tiles") end), is_before_version(version_number(2024, 2))),
		layout_field("tiles", special_layout(read_compressed_tiles, write_compressed_tiles), is_since_version(version_number(2024, 2))),
	}),
	[6] = choice_layout(function(context) return context.layout_version_number < version_number(2022, 1) and record_layout({ layout_field("effect_type", text_address_layout), layout_field("effect_properties", effect_properties) }) or record_layout({}) end),
} --: is(layer_content_by_type, Map(Number, DataLayout))
-- Path layers have nothing else.
layer_content_by_type[0], layer_content_by_type[7] = record_layout({}), record_layout({})
local layer_layout = record_layout({
	layout_field("name", text_address_layout), layout_field("id", uint32_layout), layout_field("layer_type", uint32_layout), layout_field("depth", int32_layout), layout_field("offset_x", float32_layout), layout_field("offset_y", float32_layout), layout_field("speed_x", float32_layout), layout_field("speed_y", float32_layout), layout_field("is_visible", boolean_layout),
	layout_field("is_effect_enabled", boolean_layout, is_since_version(version_number(2022, 1))), layout_field("effect_type", text_address_layout, is_since_version(version_number(2022, 1))), layout_field("effect_properties", effect_properties, is_since_version(version_number(2022, 1))),
	layout_field("content", choice_layout(function(context) return layer_content_by_type[get_number_field(context, "layer_type")] end)),
})
local room_layout = record_layout({
	layout_field("name", text_address_layout), layout_field("caption", text_address_layout), layout_field("width", uint32_layout), layout_field("height", uint32_layout), layout_field("speed", uint32_layout), layout_field("is_persistent", boolean_layout), layout_field("background_color", uint32_layout), layout_field("draws_background_color", boolean_layout), layout_field("creation_code_id", int32_layout), layout_field("flags", uint32_layout),
	layout_field("backgrounds", pointer_layout(pointer_list_layout(record_layout({
		layout_field("is_enabled", boolean_layout), layout_field("is_foreground", boolean_layout), layout_field("background_id", int32_layout), layout_field("x", int32_layout), layout_field("y", int32_layout), layout_field("is_tiled_horizontally", int32_layout), layout_field("is_tiled_vertically", int32_layout), layout_field("speed_x", int32_layout), layout_field("speed_y", int32_layout), layout_field("is_stretched", boolean_layout),
	})))),
	layout_field("views", pointer_layout(pointer_list_layout(record_layout({
		layout_field("is_enabled", boolean_layout), layout_field("view_x", int32_layout), layout_field("view_y", int32_layout), layout_field("view_width", int32_layout), layout_field("view_height", int32_layout), layout_field("port_x", int32_layout), layout_field("port_y", int32_layout), layout_field("port_width", int32_layout), layout_field("port_height", int32_layout), layout_field("border_x", uint32_layout), layout_field("border_y", uint32_layout),
		layout_field("speed_x", int32_layout), layout_field("speed_y", int32_layout), layout_field("object_id", int32_layout),
	})))),
	layout_field("instances", pointer_layout(pointer_list_layout(record_layout(instance_fields)))), layout_field("tiles", pointer_layout(pointer_list_layout(tile_layout))), layout_field("instance_creation_order", pointer_layout(list_layout(uint32_layout)), is_since_version(version_number(2024, 13))), layout_field("has_physics_world", boolean_layout), layout_field("physics_top", uint32_layout), layout_field("physics_left", uint32_layout), layout_field("physics_right", uint32_layout),
	layout_field("physics_bottom", uint32_layout), layout_field("gravity_x", float32_layout), layout_field("gravity_y", float32_layout), layout_field("meters_per_pixel", float32_layout), layout_field("layers", pointer_layout(pointer_list_layout(layer_layout)), is_game_maker_2), layout_field("sequences", pointer_layout(list_layout(int32_layout)), is_since_version(version_number(2, 3))),
})

-- User interface layers (2024.13) -----------------------------------------------------------------

local flexible_length = record_layout({ layout_field("value", float32_layout), layout_field("unit", int32_layout) })
local container_fields = join_fields({
	fields_with_same_layout({ "align_items", "direction", "wrap", "align_content" }, int32_layout), fields_with_same_layout({ "row_gap", "column_gap" }, float32_layout), fields_with_same_layout({ "padding_left", "padding_right", "padding_top", "padding_bottom" }, flexible_length), fields_with_same_layout({ "justify_content", "layout_direction" }, int32_layout),
})
local placement_fields = { layout_field("is_visible", boolean_layout), layout_field("anchor", int32_layout), layout_field("stretches_width", boolean_layout), layout_field("stretches_height", boolean_layout), layout_field("is_tiled_horizontally", boolean_layout), layout_field("is_tiled_vertically", boolean_layout), layout_field("keeps_aspect_ratio", boolean_layout) } --: is(placement_fields, List(DataLayoutField))
local node_content_by_type = {
	[0] = record_layout(join_fields({ { layout_field("name", text_address_layout), layout_field("draw_space", int32_layout), layout_field("is_visible", boolean_layout) }, container_fields })),
	[1] = record_layout(join_fields({
		{ layout_field("name", text_address_layout) }, fields_with_same_layout({ "width", "height", "minimum_width", "minimum_height", "maximum_width", "maximum_height", "offset_left", "offset_right", "offset_top", "offset_bottom" }, flexible_length),
		{ layout_field("clips_contents", boolean_layout), layout_field("position_type", int32_layout), layout_field("align_self", int32_layout) }, fields_with_same_layout({ "margin_left", "margin_right", "margin_top", "margin_bottom" }, flexible_length), { layout_field("grow", float32_layout), layout_field("shrink", float32_layout) }, container_fields,
	})),
	[3] = record_layout(join_fields({ instance_fields, placement_fields })), [4] = record_layout(join_fields({ sequence_instance_fields, placement_fields })), [5] = record_layout(join_fields({ sprite_instance_fields, placement_fields })), [6] = record_layout(join_fields({ text_instance_fields, placement_fields })),
	[7] = record_layout({ layout_field("is_enabled", boolean_layout), layout_field("effect_type", text_address_layout), layout_field("effect_properties", pointer_list_layout(effect_property)) }),
} --: is(node_content_by_type, Map(Number, DataLayout))
local interface_node_layout = choice_layout(function() return nil end)
interface_node_layout = record_layout({
	layout_field("node_type", int32_layout),
	layout_field("content", choice_layout(function(context)
		local content_layout = node_content_by_type[get_number_field(context, "node_type")]
		return content_layout and pointer_layout(content_layout) or nil
	end)),
	layout_field("children", pointer_list_layout(choice_layout(function() return interface_node_layout end))),
})

-- Shaders and textures ----------------------------------------------------------------------------

local SHADER_PROGRAM_NAMES = { "hlsl11_vertex", "hlsl11_pixel", "pssl_vertex", "pssl_pixel", "cg_vita_vertex", "cg_vita_pixel", "cg_ps3_vertex", "cg_ps3_pixel" } --: is(SHADER_PROGRAM_NAMES, List(String))
-- The addresses of the compiled programs are in the record, and they end where the next one begins.
local function read_shader_programs(context, cursor)
	--: is(context, DataLayoutContext); is(cursor, DataChunkCursor)
	--: returns(json.Json)
	local program_fields, starts = {}, {} --: is(program_fields, Map(String, json.Json)); is(starts, List(Number))
	for _, program_name in ipairs(SHADER_PROGRAM_NAMES) do
		local start_byte = get_number_field(context, program_name .. "_address")
		if start_byte ~= 0 then starts[#starts + 1] = start_byte end
	end
	starts[#starts + 1] = cursor.get_item_end()
	local index = 1
	for _, program_name in ipairs(SHADER_PROGRAM_NAMES) do
		local start_byte = get_number_field(context, program_name .. "_address")
		if start_byte ~= 0 then
			index = index + 1
			local byte_count = (starts[index] or start_byte) - start_byte
			-- What is between the program and the next one only fills up to an aligned address.
			local stated_byte_count = context.read_fields[program_name .. "_byte_count"]
			if type(stated_byte_count) == "number" and stated_byte_count <= byte_count and byte_count - stated_byte_count < 16 then byte_count = stated_byte_count end
			if byte_count < 0 then cursor.fail_as_other_layout() end
			cursor.claim_shared_bytes(start_byte, math.max(0, byte_count))
			program_fields[program_name] = { discriminator = "object", fields = { range_start_byte = start_byte, range_byte_count = byte_count } }
		end
	end
	return { discriminator = "object", fields = program_fields }
end
local function write_shader_programs(context, builder, value)
	--: is(context, DataLayoutContext); is(builder, DataChunkBuilder); is(value, json.Json)
	--: returns()
	local program_fields = type(value) == "table" and value.discriminator == "object" and value.fields or {}
	for _, program_name in ipairs(SHADER_PROGRAM_NAMES) do
		local program = program_fields[program_name]
		if program then
			builder.align_write_position(program_name:find("_ps3_", 1, true) and 16 or 8)
			builder.resolve_data_address(program_name .. "_address", builder.get_write_position())
			builder.write_data_bytes(builder.get_value_bytes(program))
		end
	end
end
local function is_shader_for_ps3(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return context.code_format_version > 13 and get_number_field(context, "shader_format_version") >= 2
end
local shader_layout = record_layout({
	layout_field("name", text_address_layout), layout_field("shader_type", uint32_layout), layout_field("glsl_es_vertex", text_address_layout), layout_field("glsl_es_fragment", text_address_layout), layout_field("glsl_vertex", text_address_layout), layout_field("glsl_fragment", text_address_layout), layout_field("hlsl9_vertex", text_address_layout), layout_field("hlsl9_fragment", text_address_layout),
	layout_field("hlsl11_vertex_address", data_address_layout("hlsl11_vertex_address")), layout_field("hlsl11_pixel_address", data_address_layout("hlsl11_pixel_address")),
	layout_field("vertex_attributes", list_layout(text_address_layout)), layout_field("shader_format_version", int32_layout, is_since_code_format(14)),
	layout_field("pssl_vertex_address", data_address_layout("pssl_vertex_address"), is_since_code_format(14)), layout_field("pssl_vertex_byte_count", uint32_layout, is_since_code_format(14)), layout_field("pssl_pixel_address", data_address_layout("pssl_pixel_address"), is_since_code_format(14)), layout_field("pssl_pixel_byte_count", uint32_layout, is_since_code_format(14)),
	layout_field("cg_vita_vertex_address", data_address_layout("cg_vita_vertex_address"), is_since_code_format(14)), layout_field("cg_vita_vertex_byte_count", uint32_layout, is_since_code_format(14)), layout_field("cg_vita_pixel_address", data_address_layout("cg_vita_pixel_address"), is_since_code_format(14)), layout_field("cg_vita_pixel_byte_count", uint32_layout, is_since_code_format(14)),
	layout_field("cg_ps3_vertex_address", data_address_layout("cg_ps3_vertex_address"), is_shader_for_ps3), layout_field("cg_ps3_vertex_byte_count", uint32_layout, is_shader_for_ps3), layout_field("cg_ps3_pixel_address", data_address_layout("cg_ps3_pixel_address"), is_shader_for_ps3), layout_field("cg_ps3_pixel_byte_count", uint32_layout, is_shader_for_ps3),
	layout_field("compiled_programs", special_layout(read_shader_programs, write_shader_programs)),
})

-- Since 2.3, the size of a font can be a floating-point number, which is stored negated, so that its highest bit is set.
local font_size_storage_flag_layout = special_layout(function(_, cursor) return cursor.peek_data_number("i32") < 0 end, function(_, builder, value)
	if type(value) ~= "boolean" then builder.fail_writing("whether the size of a font is stored as a floating-point number is missing") end
end)
local negated_float32_layout = special_layout(function(_, cursor)
	local negated_number = cursor.read_data_number("f32")
	if negated_number >= 0 then cursor.fail_as_other_layout() end
	return -negated_number
end, function(_, builder, value)
	if type(value) ~= "number" or not (value > 0) then builder.fail_writing("the size of a font isn't a positive number") else builder.write_data_number("f32", -value) end
end)

local font_layout = record_layout({
	layout_field("name", text_address_layout), layout_field("display_name", text_address_layout), layout_field("is_font_size_stored_as_float", font_size_storage_flag_layout),
	layout_field("size", choice_layout(function(context) return context.read_fields.is_font_size_stored_as_float == true and negated_float32_layout or uint32_layout end)), layout_field("is_bold", boolean_layout), layout_field("is_italic", boolean_layout), layout_field("first_character", uint16_layout), layout_field("character_set", uint8_layout), layout_field("antialiasing", uint8_layout), layout_field("last_character", uint32_layout), layout_field("texture_item_index", texture_item_address_layout),
	layout_field("scale_x", float32_layout), layout_field("scale_y", float32_layout), layout_field("ascender_offset", int32_layout, is_since_code_format(17)), layout_field("ascender", uint32_layout, is_since_version(version_number(2022, 2))), layout_field("signed_distance_field_spread", uint32_layout, is_since_version_without_long_term_support(version_number(2023, 2))), layout_field("line_height", uint32_layout, is_since_version(version_number(2023, 6))),
	layout_field("glyphs", pointer_list_layout(record_layout({
		layout_field("character", uint16_layout), layout_field("source_x", uint16_layout), layout_field("source_y", uint16_layout), layout_field("source_width", uint16_layout), layout_field("source_height", uint16_layout), layout_field("shift", int16_layout), layout_field("offset", int16_layout), layout_field("always_zero", int16_layout, is_since_version(version_number(2024, 11))),
		layout_field("kernings", { discriminator = "list", has_16_bit_count = true, list_item_layout = record_layout({ layout_field("character", int16_layout), layout_field("shift_change", int16_layout) }) }),
	}))),
})
local tileset_layout = record_layout({
	layout_field("name", text_address_layout), layout_field("is_transparent", boolean_layout), layout_field("is_smooth", boolean_layout), layout_field("is_preloaded", boolean_layout), layout_field("texture_item_index", texture_item_address_layout), layout_field("tileset_format_version", uint32_layout, is_game_maker_2), layout_field("tile_width", uint32_layout, is_game_maker_2), layout_field("tile_height", uint32_layout, is_game_maker_2),
	layout_field("tile_separation_x", uint32_layout, is_since_version(version_number(2024, 14, 1))), layout_field("tile_separation_y", uint32_layout, is_since_version(version_number(2024, 14, 1))), layout_field("output_border_x", uint32_layout, is_game_maker_2), layout_field("output_border_y", uint32_layout, is_game_maker_2), layout_field("column_count", uint32_layout, is_game_maker_2), layout_field("frame_count", uint32_layout, is_game_maker_2),
	layout_field("tile_count", uint32_layout, is_game_maker_2), layout_field("exported_sprite_id", int32_layout, is_game_maker_2), layout_field("frame_duration_microseconds", int64_layout, is_game_maker_2),
	layout_field("tile_ids", repeated_layout_of(uint32_layout, function(context) return get_number_field(context, "tile_count") * get_number_field(context, "frame_count") end), is_game_maker_2),
})

-- Code ----------------------------------------------------------------------------------------------

local function is_code_apart(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return context.code_format_version >= 15
end
local function is_code_inside(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return context.code_format_version < 15
end
local code_entry_layout = record_layout({
	layout_field("name", text_address_layout), layout_field("code_byte_count", uint32_layout), layout_field("instructions", counted_byte_range_layout("code_byte_count"), is_code_inside), layout_field("local_variable_count", uint16_layout, is_code_apart), layout_field("argument_count_and_flag", uint16_layout, is_code_apart),
	-- Functions in a script have the same instructions as the script, and begin somewhere in them.
	layout_field("instructions", special_layout(function(context, cursor)
		local position, byte_count = cursor.get_read_position(), get_number_field(context, "code_byte_count")
		local start_byte = position + cursor.read_data_number("i32")
		if byte_count > 0 then cursor.claim_shared_bytes(start_byte, byte_count) end
		return { discriminator = "object", fields = { range_start_byte = start_byte, range_byte_count = byte_count } }
	end, function(_, builder, value)
		-- The writer of the chunk has put the instructions in front of all entries, and says where.
		local new_start = type(value) == "table" and value.discriminator == "object" and value.fields.new_start_byte
		if type(new_start) ~= "number" then builder.fail_writing("the instructions of a code entry are missing") else builder.write_data_number("i32", new_start - builder.get_write_position()) end
	end), is_code_apart),
	layout_field("first_instruction_offset", uint32_layout, is_code_apart),
})
-- Returns how many items of this size still fit into the chunk.
local function repeated_until_end_layout(repeated_layout, item_byte_count)
	--: is(repeated_layout, DataLayout); is(item_byte_count, Number)
	--: returns(DataLayout)
	return { discriminator = "repeated", repeated_layout = repeated_layout, find_repetition_count = function(_, cursor) return math.floor((cursor.get_item_end() - cursor.get_read_position()) / item_byte_count) end, is_repeated_until_item_end = true }
end
-- first_occurrence_address: Of an instruction. Each says where the next one is that uses the same variable or function. -1 if there is none.
local variables_layout = choice_layout(function(context)
	if not is_code_apart(context) then return record_layout({ layout_field("variables", repeated_until_end_layout(record_layout({ layout_field("name", text_address_layout), layout_field("occurrence_count", uint32_layout), layout_field("first_occurrence_address", code_address_layout) }), 12)) }) end
	return record_layout({
		layout_field("instance_variable_count", uint32_layout), layout_field("largest_instance_variable_count", uint32_layout), layout_field("largest_local_variable_count", uint32_layout),
		layout_field("variables", repeated_until_end_layout(record_layout({ layout_field("name", text_address_layout), layout_field("scope", int32_layout), layout_field("id", int32_layout), layout_field("occurrence_count", uint32_layout), layout_field("first_occurrence_address", code_address_layout) }), 20)),
	})
end)
local function_record = record_layout({ layout_field("name", text_address_layout), layout_field("occurrence_count", uint32_layout), layout_field("first_occurrence_address", code_address_layout) })
local functions_layout = choice_layout(function(context)
	if not is_code_apart(context) then return record_layout({ layout_field("functions", repeated_until_end_layout(function_record, 12)) }) end
	return record_layout({
		layout_field("functions", list_layout(function_record)),
		layout_field("local_variables_of_code", list_layout(record_layout({ layout_field("local_variable_count", uint32_layout), layout_field("code_name", text_address_layout), layout_field("local_variables", repeated_layout_of(record_layout({ layout_field("index", uint32_layout), layout_field("name", text_address_layout) }), get_count_from_field("local_variable_count"))) })), is_before_version(version_number(2024, 8))),
	})
end)

-- Extensions and particles ------------------------------------------------------------------------

local extension_files = pointer_list_layout(record_layout({
	layout_field("file_name", text_address_layout), layout_field("cleanup_script", text_address_layout), layout_field("initialization_script", text_address_layout), layout_field("kind", uint32_layout),
	layout_field("functions", pointer_list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("id", uint32_layout), layout_field("kind", uint32_layout), layout_field("result_type", uint32_layout), layout_field("external_name", text_address_layout), layout_field("argument_types", list_layout(uint32_layout)) }))),
}))
local extension_layout = record_layout({
	layout_field("folder_name", text_address_layout), layout_field("name", text_address_layout), layout_field("version", text_address_layout, is_since_version(version_number(2023, 4))), layout_field("class_name", text_address_layout), layout_field("files", extension_files, is_before_version(version_number(2022, 6))), layout_field("files", pointer_layout(extension_files), is_since_version(version_number(2022, 6))),
	layout_field("options", pointer_layout(pointer_list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("value", text_address_layout), layout_field("kind", uint32_layout) }))), is_since_version(version_number(2022, 6))),
})
local function has_product_ids(context)
	--: is(context, DataLayoutContext)
	--: returns(Boolean)
	return is_game_maker_2(context) or context.engine_build_number >= 1773 or context.engine_build_number == 1559
end
local function calculate_product_ids_byte_count(context)
	--: is(context, DataLayoutContext)
	--: returns(Number)
	local items = context.read_fields.items
	return 16 * (type(items) == "table" and items.discriminator == "list" and #items.items or 0)
end
-- UndertaleModTool's rule misses files of some builds of GameMaker Studio 1, which have the IDs. Their chunks aren't padded, so what is left says whether
-- they are there.
local product_ids_layout, no_product_ids_layout = byte_range_layout(calculate_product_ids_byte_count), record_layout({})
local extensions_layout = record_layout({ layout_field("items", pointer_list_layout(extension_layout)), layout_field("product_ids", product_ids_layout, has_product_ids), layout_field("product_ids", { discriminator = "choice", choose_layout = function(context, cursor)
	local byte_count = calculate_product_ids_byte_count(context)
	return byte_count > 0 and cursor.get_item_end() - cursor.get_read_position() == byte_count and product_ids_layout or no_product_ids_layout
end, choose_layout_for_value = function(value) return type(value) == "table" and value.discriminator == "object" and value.fields.range_byte_count ~= nil and product_ids_layout or no_product_ids_layout end }, function(context) return not has_product_ids(context) end) })

local since_2023_4, since_2023_6, since_2023_8, before_2023_8 = is_since_version(version_number(2023, 4)), is_since_version(version_number(2023, 6)), is_since_version(version_number(2023, 8)), is_before_version(version_number(2023, 8))
local function with_presence(fields, find_is_present)
	--: is(fields, List(DataLayoutField)); is(find_is_present, Function({ DataLayoutContext }, { Boolean }))
	--: returns(List(DataLayoutField))
	local present_fields = {} --: is(present_fields, List(DataLayoutField))
	for index, one_field in ipairs(fields) do present_fields[index] = layout_field(one_field.layout_field_name, one_field.field_layout, find_is_present) end
	return present_fields
end
local particle_emitter = record_layout(join_fields({
	{ layout_field("name", text_address_layout), layout_field("is_enabled", boolean_layout, since_2023_6), layout_field("emit_mode", int32_layout), layout_field("particle_count", int32_layout, before_2023_8) },
	with_presence({ layout_field("particle_count", float32_layout), layout_field("is_particle_count_relative", boolean_layout), layout_field("delay_minimum", float32_layout), layout_field("delay_maximum", float32_layout), layout_field("delay_unit", int32_layout), layout_field("interval_minimum", float32_layout), layout_field("interval_maximum", float32_layout), layout_field("interval_unit", int32_layout) }, since_2023_8),
	{ layout_field("distribution", int32_layout), layout_field("shape", int32_layout) }, fields_with_same_layout({ "region_x", "region_y", "region_width", "region_height", "rotation" }, float32_layout), { layout_field("sprite_id", int32_layout), layout_field("texture", int32_layout), layout_field("frame_index", float32_layout) },
	with_presence(fields_with_same_layout({ "is_animated", "is_stretched", "has_random_frame" }, boolean_layout), since_2023_4), fields_with_same_layout({ "start_color", "middle_color", "end_color" }, uint32_layout), { layout_field("has_additive_blending", boolean_layout) }, fields_with_same_layout({ "lifetime_minimum", "lifetime_maximum", "scale_x", "scale_y" }, float32_layout),
	with_presence(fields_with_same_layout({ "size_minimum_x", "size_maximum_x", "size_minimum_y", "size_maximum_y", "size_increase_x", "size_increase_y", "size_wiggle_x", "size_wiggle_y" }, float32_layout), since_2023_8),
	with_presence(fields_with_same_layout({ "size_minimum", "size_maximum", "size_increase", "size_wiggle" }, float32_layout), before_2023_8),
	fields_with_same_layout({ "speed_minimum", "speed_maximum", "speed_increase", "speed_wiggle", "gravity_force", "gravity_direction", "direction_minimum", "direction_maximum", "direction_increase", "direction_wiggle", "orientation_minimum", "orientation_maximum", "orientation_increase", "orientation_wiggle" }, float32_layout),
	{ layout_field("is_orientation_relative", boolean_layout), layout_field("emitter_id_on_death", int32_layout), layout_field("particle_count_on_death", int32_layout), layout_field("emitter_id_on_update", int32_layout), layout_field("particle_count_on_update", int32_layout) },
}))

-- All chunks --------------------------------------------------------------------------------------

local function create_chunk_layout(chunk_root_layout, layout_version_candidates)
	--: is(chunk_root_layout, DataLayout); is(layout_version_candidates, Optional(List(Number)))
	--: returns(ChunkLayout)
	return { chunk_root_layout = chunk_root_layout, layout_version_candidates = layout_version_candidates or {} }
end
local texture_group_resources = pointer_layout(list_layout(int32_layout))
-- STRG, with all strings, isn't here, nor is GEN8, which has the game information.
M.layout_by_chunk_name = {
	OPTN = create_chunk_layout(options_layout),
	DAFL = create_chunk_layout(record_layout({})),
	LANG = create_chunk_layout(record_layout({
		layout_field("unknown_number", uint32_layout), layout_field("language_count", uint32_layout), layout_field("entry_count", uint32_layout), layout_field("entry_ids", repeated_layout_of(text_address_layout, get_count_from_field("entry_count"))), layout_field("language_texts", choice_layout(function(context)
			local entry_count = get_number_field(context, "entry_count")
			return repeated_layout_of(record_layout({ layout_field("name", text_address_layout), layout_field("region", text_address_layout), layout_field("entries", repeated_layout_of(text_address_layout, get_fixed_count(entry_count))) }), get_fixed_count(get_number_field(context, "language_count")))
		end)),
	})),
	EXTN = create_chunk_layout(extensions_layout, { version_number(2022, 6), version_number(2023, 4) }),
	SOND = create_chunk_layout(pointer_list_layout(record_layout({
		layout_field("name", text_address_layout), layout_field("flags", uint32_layout), layout_field("file_type", text_address_layout), layout_field("file_name", text_address_layout), layout_field("effects", uint32_layout), layout_field("volume", float32_layout), layout_field("pitch", float32_layout), layout_field("audio_group_id_or_preload_flag", int32_layout), layout_field("audio_id", int32_layout), layout_field("length_in_seconds", float32_layout, is_since_version(version_number(2024, 6))),
	})), { version_number(2024, 6) }),
	AGRP = create_chunk_layout(pointer_list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("path", text_address_layout, is_since_version(version_number(2024, 14))) })), { version_number(2024, 14) }),
	SPRT = create_chunk_layout(pointer_list_layout(sprite_layout, 4), { version_number(2, 3, 1), version_number(2022, 1), version_number(2023, 1), version_number(2024, 6), version_number(2024, 13), version_number(2024, 14) }),
	BGND = create_chunk_layout(pointer_list_layout(tileset_layout, 8), { version_number(2024, 14, 1) }),
	PATH = create_chunk_layout(pointer_list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("is_smooth", boolean_layout), layout_field("is_closed", boolean_layout), layout_field("precision", uint32_layout), layout_field("points", list_layout(record_layout({ layout_field("x", float32_layout), layout_field("y", float32_layout), layout_field("speed", float32_layout) }))) }))),
	SCPT = create_chunk_layout(pointer_list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("code_id_and_constructor_flag", uint32_layout) }))),
	GLOB = create_chunk_layout(list_layout(int32_layout)), GMEN = create_chunk_layout(list_layout(int32_layout)),
	SHDR = create_chunk_layout(pointer_list_layout(shader_layout)),
	FONT = create_chunk_layout(record_layout({ layout_field("items", pointer_list_layout(font_layout, 4)), layout_field("items_padding", align_to_4_layout), layout_field("padding", byte_range_layout(get_fixed_count(512)), is_before_version(version_number(2024, 14))) }), { version_number(2022, 2), version_number(2023, 2), version_number(2023, 6), version_number(2024, 11), version_number(2024, 14) }),
	TMLN = create_chunk_layout(pointer_list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("moment_count", uint32_layout), layout_field("moments", repeated_layout_of(record_layout({ layout_field("step", uint32_layout), layout_field("actions", pointer_layout(pointer_list_layout(action_layout))) }), get_count_from_field("moment_count"))) }))),
	OBJT = create_chunk_layout(pointer_list_layout(object_layout), { version_number(2022, 5), version_number(2026, 1) }),
	ROOM = create_chunk_layout(pointer_list_layout(room_layout), { version_number(2, 2, 2, 302), version_number(2, 3), version_number(2, 3, 2), version_number(2022, 1), version_number(2023, 2), version_number(2024, 2), version_number(2024, 6), version_number(2024, 13), version_number(2024, 14) }),
	UILR = create_chunk_layout(pointer_list_layout(interface_node_layout), { version_number(2024, 14) }),
	TPAG = create_chunk_layout(pointer_list_layout(record_layout(join_fields({ fields_with_same_layout({ "source_x", "source_y", "source_width", "source_height", "target_x", "target_y", "target_width", "target_height", "bounding_width", "bounding_height" }, uint16_layout), { layout_field("texture_page_id", int16_layout) } })))),
	EMBI = create_chunk_layout(with_format_version(list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("texture_item_index", texture_item_address_layout) })))),
	TGIN = create_chunk_layout(with_format_version(pointer_list_layout(record_layout({
		layout_field("name", text_address_layout), layout_field("folder", text_address_layout, is_since_version(version_number(2022, 9))), layout_field("file_extension", text_address_layout, is_since_version(version_number(2022, 9))), layout_field("load_type", int32_layout, is_since_version(version_number(2022, 9))), layout_field("texture_page_ids", texture_group_resources), layout_field("sprite_ids", texture_group_resources),
		layout_field("spine_sprite_ids", texture_group_resources, function(context) return context.layout_version_number < version_number(2023, 1) or context.is_long_term_support end), layout_field("font_ids", texture_group_resources), layout_field("tileset_ids", texture_group_resources),
	}))), { version_number(2022, 9), version_number(2023, 1) }),
	CODE = create_chunk_layout(pointer_list_layout(code_entry_layout)), VARI = create_chunk_layout(variables_layout), FUNC = create_chunk_layout(functions_layout, { version_number(2024, 8) }),
	TXTR = create_chunk_layout(pointer_list_layout(record_layout({
		layout_field("scaled", uint32_layout), layout_field("generated_mipmap_count", uint32_layout, is_since_version(version_number(2, 0, 6))), layout_field("image_byte_count", uint32_layout, is_since_version(version_number(2022, 3))), layout_field("width", int32_layout, is_since_version(version_number(2022, 9))), layout_field("height", int32_layout, is_since_version(version_number(2022, 9))), layout_field("index_in_texture_group", int32_layout, is_since_version(version_number(2022, 9))),
		layout_field("image_start_byte", following_data_address_layout),
	})), { version_number(2, 0, 6), version_number(2022, 3), version_number(2022, 9) }),
	AUDO = create_chunk_layout(pointer_list_layout(record_layout({ layout_field("audio_byte_count", uint32_layout), layout_field("audio", counted_byte_range_layout("audio_byte_count")) }), 4)),
	ACRV = create_chunk_layout(with_format_version(pointer_list_layout(named_curve)), { version_number(2, 3, 1) }),
	SEQN = create_chunk_layout(with_format_version(pointer_list_layout(sequence_layout)), { version_number(2, 3, 1), version_number(2024, 13), version_number(2024, 14) }),
	TAGS = create_chunk_layout(with_format_version(record_layout({ layout_field("tags", list_layout(text_address_layout)), layout_field("tags_by_resource", pointer_list_layout(record_layout({ layout_field("resource_id", int32_layout), layout_field("tags", list_layout(text_address_layout)) }))) }))),
	FEAT = create_chunk_layout(list_layout(text_address_layout)),
	FEDS = create_chunk_layout(with_format_version(pointer_list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("value", text_address_layout) })))),
	PSEM = create_chunk_layout(with_format_version(pointer_list_layout(particle_emitter)), { version_number(2023, 4), version_number(2023, 6), version_number(2023, 8) }),
	PSYS = create_chunk_layout(with_format_version(pointer_list_layout(record_layout({ layout_field("name", text_address_layout), layout_field("origin_x", int32_layout), layout_field("origin_y", int32_layout), layout_field("draw_order", int32_layout), layout_field("uses_global_space", boolean_layout, since_2023_8), layout_field("emitter_ids", list_layout(int32_layout)) }))), { version_number(2023, 8) }),
} --: is(M.layout_by_chunk_name, Map(String, ChunkLayout))

return M
