-- Data files of GameMaker (game_engine_files.game_maker_data_files), which these tests write themselves.
local create_memory_file = require("files.memory_file")
local game_maker_data_format = require("pdog.startup.game_maker_data_format")
local game_text_formats = require("pdog.startup.game_text_formats")
local little_endian_numbers = require("game_engine_files.little_endian_numbers")
local sliced_computations = require("pdog.startup.sliced_computations")
local support = ...
local eq = support.eq
local T = {}

local scheduled_functions = {}
local event_loop = { now_ms = function() return support.clock() * 1000 end, schedule = function(run_later) scheduled_functions[#scheduled_functions + 1] = run_later end }
local function wait_for_result(start)
	local result, index = nil, 1
	start(function(started_result) result = started_result end)
	while not result do
		assert(scheduled_functions[index], "the operation has no result")()
		index = index + 1
	end
	scheduled_functions = {}
	return result
end
local function wait_for_value(start)
	local result = wait_for_result(start)
	return result.discriminator == "done" and result.value or error(result.error_message, 2)
end
local run_computation_in_slices = sliced_computations.create_run_in_slices(event_loop)
local data_format = game_maker_data_format.create_game_maker_data_format({ data_format_event_loop = event_loop, run_computation_in_slices = run_computation_in_slices, data_format_memory = support.memory })

local function encode_uint32(value)
	value = value % 2 ^ 32
	return string.char(value % 256, math.floor(value / 256) % 256, math.floor(value / 65536) % 256, math.floor(value / 16777216))
end
local FLOAT_1 = 0x3F800000
-- chunks: { name, words }. A word is a Number, { text = "..." } for the address of a string, { at = N } for the address of word N of the chunk, counting from 0, { bytes = "..." }, or
-- { code_word = N } for the address of word N of the chunk "CODE". options.are_texts_last: The chunk "STRG" comes after the others, as in the files of games.
local function create_data_file(strings, chunks, options)
	local address_by_string, addresses, list, contents = {}, {}, "", {}
	local function add_chunk(chunk_start, name, content)
		content = content .. ("\0"):rep(-(chunk_start + #content) % 16)
		contents[#contents + 1] = name .. encode_uint32(#content) .. content
		return chunk_start + #content + 8
	end
	local information_word_count = (options.major or 2) >= 2 and 33 + 16 or 33
	local chunk_start = 16
	local strings_start = chunk_start + information_word_count * 4
	strings_start = strings_start + -strings_start % 16 + 8
	if options.are_texts_last then
		for _, chunk in ipairs(chunks) do
			local byte_count = 0
			for _, word in ipairs(chunk[2]) do byte_count = byte_count + (type(word) == "table" and word.bytes and #word.bytes or 4) end
			strings_start = strings_start + byte_count + -(strings_start + byte_count) % 16 + 8
		end
	end
	local text_start = strings_start + 4 + #strings * 4
	for index, text in ipairs(strings) do
		addresses[index] = encode_uint32(text_start + #list)
		address_by_string[text] = text_start + #list + 4
		list = list .. encode_uint32(#text) .. text .. "\0"
		list = list .. ("\0"):rep(-(text_start + #list) % 4)
	end
	local name = address_by_string[strings[1]]
	local information = { 1 + 256 * (options.code_format_version or 17), name, name, 100000, 10000000, 7, 0, 0, 0, 0, name, options.major or 2, 0, 0, 0, 640, 480, 0, 0, 0, 0, 0, 0, 1700000000, 0, name, 0, 0, 0, 0, 0, 6502, 0 }
	for index = 34, information_word_count do information[index] = index == 44 and FLOAT_1 or 0 end
	for index, word in ipairs(information) do information[index] = encode_uint32(word) end
	chunk_start = add_chunk(chunk_start, "GEN8", table.concat(information))
	local strings_content = encode_uint32(#strings) .. table.concat(addresses) .. list
	if not options.are_texts_last then chunk_start = add_chunk(chunk_start, "STRG", strings_content) end
	local code_chunk_start = nil
	for _, chunk in ipairs(chunks) do
		if chunk[1] == "CODE" then code_chunk_start = chunk_start end
		local parts = {}
		for index, word in ipairs(chunk[2]) do
			if type(word) == "number" then parts[index] = encode_uint32(word)
			elseif word.text then parts[index] = encode_uint32(assert(address_by_string[word.text], word.text))
			elseif word.at then parts[index] = encode_uint32(chunk_start + word.at * 4)
			elseif word.code_word then parts[index] = encode_uint32(code_chunk_start + word.code_word * 4)
			else parts[index] = word.bytes end
		end
		chunk_start = add_chunk(chunk_start, chunk[1], table.concat(parts))
	end
	if options.are_texts_last then add_chunk(chunk_start, "STRG", strings_content) end
	local content = table.concat(contents)
	return "FORM" .. encode_uint32(#content) .. content
end

local function instruction(operation, type_byte, low_half) return operation * 2 ^ 24 + type_byte * 65536 + low_half % 65536 end
-- A game of version 2.3 with an object whose code says show_message("Hello"), and a room with that object.
local STRINGS = { "game", "obj_sign", "gml_Object_obj_sign_Create_0", "Hello", "show_message", "x", "rm_start", "Instances", "arguments", "Grüße" }
local function create_game(changes, options)
	local chunks = {
		{ "SEQN", { 1, 0 } },
		{ "ROOM", {
			1, { at = 2 }, { text = "rm_start" }, 0, 640, 480, 30, 0, 0xFF000000, 1, -1, 0, { at = 26 }, { at = 27 }, { at = 28 }, { at = 42 }, 0, 0, 0, 640, 480, 0, 0x41200000, 0x3DCCCCCD, { at = 43 }, { at = 56 },
			0, 0, 1, { at = 30 }, 32, 64, 0, 100000, -1, FLOAT_1, FLOAT_1, FLOAT_1, 0, 0xFFFFFFFF, 0, -1, 0, 1, { at = 45 }, { text = "Instances" }, 0, 2, 0, 0, 0, 0, 0, 1, 1, 100000, 0,
		} },
		{ "CODE", {
			1, { at = 8 }, instruction(0xC0, 6, 0), 3, instruction(0xD9, 2, 1), 0, instruction(0x45, 0x55, -1), 0xA0000005, { text = "gml_Object_obj_sign_Create_0" }, 24, 0x00010000, -4 * 9, 0,
		} },
		{ "VARI", { 1, 1, 0, { text = "x" }, -1, 0, 1, { code_word = 6 } } },
		{ "FUNC", { 1, { text = "show_message" }, 1, { code_word = 5 }, 1, 1, { text = "gml_Object_obj_sign_Create_0" }, 0, { text = "arguments" } } },
	}
	for _, chunk in ipairs(changes or {}) do chunks[#chunks + 1] = chunk end
	return create_data_file(STRINGS, chunks, options or {})
end
local function read_data_file(content)
	return wait_for_value(function(callback) data_format.read_data_file(create_memory_file(event_loop, content), callback) end)
end
local function read_chunk(data_file, chunk_name)
	local value = wait_for_value(function(callback) data_file.read_data_chunk(chunk_name, callback) end)
	return value.value, value.data_losses
end

T["reads records, with the version that fits to them"] = function()
	local data_file = read_data_file(create_game())
	eq(data_file.game_information.fields.display_name, "game")
	eq(data_file.get_data_string(4), "Hello")
	local rooms, losses = read_chunk(data_file, "ROOM")
	eq(#losses, 0)
	local room = rooms.items[1].fields
	eq(room.name, "rm_start")
	eq(room.caption.discriminator, "null")
	-- This field only exists since 2.2.2, and the file doesn't say that it's from a later version.
	eq(room.instances.items[1].fields.image_speed, 1)
	eq(room.instances.items[1].fields.y, 64)
	eq(room.layers.items[1].fields.content.fields.instance_ids.items[1], 100000)
	eq(#room.sequences.items, 0)
end

T["decodes instructions with the names that they use"] = function()
	local data_file = read_data_file(create_game())
	local code = wait_for_value(function(callback) data_file.read_game_code(callback) end)
	eq(#code.unread_code_losses, 0)
	eq(code.code_entries[1].code_entry_name, "gml_Object_obj_sign_Create_0")
	local instructions = assert(code.decode_code_instructions(1, function() end))
	eq(#instructions, 3)
	eq(instructions[1].pushed_value, "Hello")
	eq(instructions[2].referenced_function_name, "show_message")
	eq(instructions[2].operation_number, 1)
	eq(instructions[3].referenced_variable_name, "x")
	eq(instructions[3].variable_reference_kind, "normal")
end

T["reports what it can't read"] = function()
	local data_file = read_data_file(create_game({ { "WHAT", { 1, 2, 3 } }, { "SCPT", { 1, { at = 2 }, { text = "obj_sign" }, 5, 99 } } }))
	eq(#data_file.unread_data_file_losses, 1)
	eq(data_file.unread_data_file_losses[1].lost_item_description:match("WHAT"), "WHAT")
	local result = wait_for_result(function(callback) data_file.read_data_chunk("SCPT", callback) end)
	eq(result.discriminator, "failed")
	eq(wait_for_value(function(callback) data_file.read_data_bytes({ from_byte = data_file.data_chunks[#data_file.data_chunks - 1].data_chunk_start_byte + 4, byte_count = 4 }, callback) end), encode_uint32(2))
end

T["reads large sounds where they are"] = function()
	local sound_bytes = ("s"):rep(2 ^ 22)
	local data_file = read_data_file(create_game({ { "AUDO", { 2, { at = 3 }, { at = 4 + 2 ^ 20 }, 2 ^ 22, { bytes = sound_bytes }, 4, { bytes = "last" } } } }))
	local sounds = read_chunk(data_file, "AUDO")
	local range = sounds.items[2].fields.audio.fields
	eq(wait_for_value(function(callback) data_file.read_data_bytes({ from_byte = range.range_start_byte, byte_count = range.range_byte_count }, callback) end), "last")
end

T["finds a data file in a program"] = function()
	local data_file = read_data_file("MZ" .. ("FORM"):rep(100) .. create_game() .. "after it")
	eq(read_chunk(data_file, "ROOM").items[1].fields.name, "rm_start")
end

T["lists the texts that the code uses"] = function()
	local formats = game_text_formats.create_game_text_formats({ text_format_event_loop = event_loop, run_computation_in_slices = run_computation_in_slices, text_format_memory = support.memory })
	local named_file, recognized_format = { game_file_name = "data.win", game_file = create_memory_file(event_loop, create_game()) }, nil
	for _, text_format in ipairs(formats) do
		if wait_for_value(function(callback) text_format.is_text_file_recognized(named_file, function(result) callback({ discriminator = result.discriminator, value = { result.value } }) end) end)[1] then recognized_format = text_format end
	end
	local text_file = wait_for_value(function(callback) recognized_format.read_text_file(named_file, callback) end)
	eq(text_file.create_changed_text_content, nil)
	local texts = {}
	for index, game_text in ipairs(wait_for_value(text_file.list_game_texts).items) do texts[index] = game_text.game_text_role .. ":" .. game_text.game_text end
	eq(table.concat(texts, " "), "name:game unclassified:Hello")
	eq(text_file.unread_text_losses[1].lost_item_description, "8 strings")
end

T["damaged files fail without an error in the program"] = function()
	local content = create_game()
	local random_state = 1
	local function random(limit)
		random_state = random_state * 48271 % 2147483647
		return random_state % limit
	end
	for _ = 1, 300 do
		local damaged = content
		for _ = 1, 1 + random(3) do
			local position = 12 + random(#content - 16)
			local new_word = ({ encode_uint32(random(#content)), encode_uint32(2 ^ 32 - 1), encode_uint32(0), string.char(random(256)) })[1 + random(4)]
			damaged = damaged:sub(1, position) .. new_word .. damaged:sub(position + #new_word + 1)
		end
		local result = wait_for_result(function(callback) data_format.read_data_file(create_memory_file(event_loop, damaged), callback) end)
		local function check_error(failed_result) assert(not tostring(failed_result.error_message):find("%.lua:%d"), failed_result.error_message) end
		check_error(result)
		if result.discriminator == "done" then
			for _, chunk in ipairs(result.value.data_chunks) do check_error(wait_for_result(function(callback) result.value.read_data_chunk(chunk.data_chunk_name, callback) end)) end
			local code_result = wait_for_result(function(callback) result.value.read_game_code(callback) end)
			check_error(code_result)
			for index = 1, code_result.discriminator == "done" and #code_result.value.code_entries or 0 do code_result.value.decode_code_instructions(index, function() end) end
		end
	end
end

local function encode_changed_data_file(data_file, changed_data_chunk_values, changed_data_strings, changed_code_instructions)
	return wait_for_result(function(callback)
		data_file.encode_changed_data_file({ changed_chunk_values = changed_data_chunk_values or {}, changed_data_strings = changed_data_strings or {}, changed_code_instructions = changed_code_instructions or {} }, callback)
	end)
end

T["reads the size of a font, which can be stored negated, and writes it as it was stored"] = function()
	local function font(size_word) return { { text = "x" }, { text = "Hello" }, size_word, 0, 0, 32, 127, 0, FLOAT_1, FLOAT_1, 0, 0 } end
	-- -6 as a floating-point number, and 12 as an integer.
	local words = { 2, { at = 3 }, { at = 15 } }
	for _, font_words in ipairs({ font(0xC0C00000), font(12) }) do
		for _, word in ipairs(font_words) do words[#words + 1] = word end
	end
	words[#words + 1] = { bytes = ("\0"):rep(512) }
	local content = create_game({ { "FONT", words } })
	local data_file = read_data_file(content)
	local fonts = read_chunk(data_file, "FONT")
	eq(fonts.fields.items.items[1].fields.size, 6)
	eq(fonts.fields.items.items[1].fields.is_font_size_stored_as_float, true)
	eq(fonts.fields.items.items[2].fields.size, 12)
	eq(fonts.fields.items.items[2].fields.is_font_size_stored_as_float, false)
	local unchanged = encode_changed_data_file(data_file)
	eq(unchanged.error_message, nil)
	eq(unchanged.value, content)
	fonts.fields.items.items[1].fields.size = 7.5
	local changed = encode_changed_data_file(data_file, { FONT = fonts })
	eq(changed.error_message, nil)
	eq(read_chunk(read_data_file(changed.value), "FONT").fields.items.items[1].fields.size, 7.5)
	fonts.fields.items.items[1].fields.size = -6
	eq(encode_changed_data_file(data_file, { FONT = fonts }).error_message, "the data file can't be written: the size of a font isn't a positive number")
end

T["writes an unchanged file with the same bytes"] = function()
	for _, content in ipairs({ create_game(), create_game(nil, { are_texts_last = true }), "MZ" .. ("\0"):rep(100) .. create_game() .. "after it" }) do
		local result = encode_changed_data_file(read_data_file(content))
		eq(result.error_message, nil)
		eq(result.value, content)
	end
end

T["writes changed texts, records and instructions"] = function()
	local data_file = read_data_file(create_game(nil, { are_texts_last = true }))
	local rooms = read_chunk(data_file, "ROOM")
	rooms.items[1].fields.caption = "a caption that the file didn't have"
	local code = wait_for_value(function(callback) data_file.read_game_code(callback) end)
	local instructions = assert(code.decode_code_instructions(1, function() end))
	local variable_instruction = instructions[3]
	for _, instruction in ipairs({
		{ instruction_offset = 0, instruction_operation = "push", first_value_type = "float", pushed_value = 2.5 },
		{ instruction_offset = 0, instruction_operation = "push", first_value_type = "boolean", pushed_value = 1 },
		{ instruction_offset = 0, instruction_operation = "push", first_value_type = "string", pushed_value = "a new text in the code" },
		variable_instruction,
	}) do instructions[#instructions + 1] = instruction end
	local result = encode_changed_data_file(data_file, { ROOM = rooms }, { [4] = "Hello, and much longer than before" }, { instructions })
	eq(result.error_message, nil)
	local changed_data_file = read_data_file(result.value)
	eq(read_chunk(changed_data_file, "ROOM").items[1].fields.caption, "a caption that the file didn't have")
	local changed_code = wait_for_value(function(callback) changed_data_file.read_game_code(callback) end)
	eq(#changed_code.unread_code_losses, 0)
	local changed_instructions = assert(changed_code.decode_code_instructions(1, function() end))
	eq(#changed_instructions, 7)
	eq(changed_instructions[1].pushed_value, "Hello, and much longer than before")
	eq(changed_instructions[2].referenced_function_name, "show_message")
	eq(changed_instructions[3].referenced_variable_name, "x")
	eq(changed_instructions[4].pushed_value, 2.5)
	eq(changed_instructions[5].pushed_value, 1)
	eq(changed_instructions[6].pushed_value, "a new text in the code")
	eq(changed_instructions[7].referenced_variable_name, "x")
	eq(read_chunk(changed_data_file, "VARI").fields.variables.items[1].fields.occurrence_count, 2)
	eq(encode_changed_data_file(changed_data_file).value, result.value)
end

T["writes vector drawings and Flash animations"] = function()
	-- One sprite of the format of version 2 without images.
	local content = create_game({ { "SPRT", { 1, { at = 2 }, { text = "obj_sign" }, 8, 8, 0, 7, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0xFFFFFFFF, 1, 0, FLOAT_1, 0, 0, 0 } } }, { are_texts_last = true })
	local data_file = read_data_file(content)
	local function record(fields) return { discriminator = "object", fields = fields } end
	local function list(...) return { discriminator = "list", items = { ... } } end
	local function replaced(bytes) return record({ replacement_bytes = bytes }) end
	local bounds = { minimum_x = -1.5, maximum_x = 2, minimum_y = -3, maximum_y = 4 }
	local function with_bounds(fields)
		for name, value in pairs(bounds) do fields[name] = value end
		return record(fields)
	end
	local matrix = list(1, 2, 3, 4, 5, 6, 7, 8, 9)
	local style_groups = list(record({
		fill_styles = list(record({ fill_type = 1, fill = record({ color = record({ red = 1, green = 2, blue = 3, alpha = 4 }) }) })), line_styles = list(),
		subshapes = list(record({
			first_fill_style = 1, second_fill_style = 0, line_style = 0, unused_first_count = 0, unused_second_count = 0, unused_third_count = 0, unused_fourth_count = 0, unused_fifth_count = 0,
			points = list(record({ x = 1.5, y = 2 })), point_colors = list(7), triangles = list(list(0, 0, 0)), antialiasing_lines = list(), antialiasing_vectors = list(),
		})),
	}))
	local drawing = record({
		vector_format_version = 4, texture_item_indices = list(), frame_to_shape_indices = list(0), shapes = list(with_bounds({ shape_format_version = 4, style_groups = style_groups })),
		vector_mask_width = 5, vector_mask_height = 1, run_length_encoded_masks = list(record({ bytes = replaced("mask!") })),
	})
	local animation = with_bounds({
		flash_format_version = 7, jpeg_table_byte_count_with_flag = 0, timeline_format_version = 8, jpeg_table = replaced("jpeg tables"), used_items = list(), frames_per_second = 30,
		timeline_mask_width = 0, timeline_mask_height = 0, frames = list(with_bounds({ objects = list() })), timeline_masks = list(),
	})
	for sprite_type, special in pairs({ [1] = { field_name = "flash_animation", value = animation }, [3] = { field_name = "vector_drawing", value = drawing } }) do
		local sprites = read_chunk(data_file, "SPRT")
		local fields = sprites.items[1].fields
		fields.sprite_type, fields[special.field_name] = sprite_type, special.value
		fields.image_count, fields.texture_item_indices, fields.collision_mask_count, fields.collision_masks = nil, nil, nil, nil
		local result = encode_changed_data_file(data_file, { SPRT = sprites })
		eq(result.error_message, nil)
		local changed_data_file = read_data_file(result.value)
		local read_special = read_chunk(changed_data_file, "SPRT").items[1].fields[special.field_name].fields
		if sprite_type == 1 then
			eq(read_special.jpeg_table.fields.range_byte_count, 11)
			eq(read_special.frames.items[1].fields.minimum_y, -3)
		else eq(read_special.shapes.items[1].fields.style_groups.items[1].fields.subshapes.items[1].fields.point_colors.items[1], 7) end
		eq(encode_changed_data_file(changed_data_file).value, result.value)
	end
end

T["writes Spine animations' texts"] = function()
	local layouts = require("game_engine_files.game_maker_data_layouts")
	local text = ("{\"skeleton\":1}"):rep(1000)
	eq(layouts.decode_obfuscated_text(layouts.encode_obfuscated_text(text)), text)
	eq(layouts.encode_obfuscated_text("aa"), string.char((97 + 42) % 256, (97 + 42 * 43) % 256))
end

T["refuses to move a chunk whose layout is unknown"] = function()
	local data_file = read_data_file(create_game({ { "WHAT", { 1 } } }, { are_texts_last = true }))
	local rooms = read_chunk(data_file, "ROOM")
	rooms.items[1].fields.instances.items = {}
	rooms.items[1].fields.layers.items[1].fields.content.fields.instance_ids.items = {}
	local result = encode_changed_data_file(data_file, { ROOM = rooms })
	eq(result.discriminator, "failed")
	assert(result.error_message:find("WHAT", 1, true), result.error_message)
end

T["decodes numbers"] = function()
	local digits = little_endian_numbers.decode_little_endian_int64_digits
	eq(digits(("\255"):rep(8), 1, false), "18446744073709551615")
	eq(digits(("\255"):rep(8), 1, true), "-1")
	eq(digits(("\0"):rep(7) .. "\128", 1, true), "-9223372036854775808")
	eq(digits("\0\0\0\0\1\0\0\0", 1, true), "4294967296")
	eq(digits(("\0"):rep(8), 1, true), "0")
	eq(little_endian_numbers.decode_little_endian_float32("\205\204\204\61", 1), 13421773 / 2 ^ 27)
	eq(little_endian_numbers.decode_little_endian_float64("\154\153\153\153\153\153\185\63", 1), 0.1)
	eq(little_endian_numbers.decode_little_endian_float64("\0\0\0\0\0\0\240\255", 1), -math.huge)
	for _, number in ipairs({ 0, 1, -1, 0.1, 13421773 / 2 ^ 27, 2 ^ -149, 2 ^ -126, -math.huge, 16777217 }) do
		local single = little_endian_numbers.decode_little_endian_float32(little_endian_numbers.encode_little_endian_float32(number), 1)
		eq(single, number == 0.1 and 13421773 / 2 ^ 27 or number == 16777217 and 16777216 or number)
		eq(little_endian_numbers.decode_little_endian_float64(little_endian_numbers.encode_little_endian_float64(number), 1), number)
	end
	for _, number_digits in ipairs({ "0", "-1", "4294967296", "-9223372036854775808" }) do eq(digits(little_endian_numbers.encode_little_endian_int64_digits(number_digits), 1, true), number_digits) end
end

return T
