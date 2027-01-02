-- Saves, texts and archives of games made with RPG Maker and Ren'Py (lua/game_engine_files), which these tests write themselves.
local bit = require("bit")
local create_zip_format = require("files.formats.zip")
local create_lz_string_base64_codec = require("game_engine_files.lz_string")
local create_memory_file = require("files.memory_file")
local create_zlib_data_codec = require("game_engine_files.zlib_data")
local game_archive_formats = require("pdog.startup.game_archive_formats")
local game_save_formats = require("pdog.startup.game_save_formats")
local game_text_formats = require("pdog.startup.game_text_formats")
local sliced_computations = require("pdog.startup.sliced_computations")
local support = ...
local eq = support.eq
local T = {}

local manually_run_event_loop = require("pdog_tests.manually_run_event_loop")(support)
local event_loop, wait_for_result, wait_for_value = manually_run_event_loop.event_loop, manually_run_event_loop.wait_for_result, manually_run_event_loop.wait_for_value
local function do_nothing() end
local run_computation_in_slices = sliced_computations.create_run_in_slices(event_loop)
local zlib_data_codec, lz_string_codec = create_zlib_data_codec(support.memory), create_lz_string_base64_codec(support.memory)
local save_formats = game_save_formats.create_game_save_formats({
	save_format_event_loop = event_loop, run_computation_in_slices = run_computation_in_slices, save_format_memory = support.memory, get_current_unix_seconds = function() return 1700000000 end, renpy_security_keys_text = nil,
	save_archive_zip_format = create_zip_format({ now_ms = event_loop.now_ms, schedule = event_loop.schedule, memory = support.memory, now_unix_seconds = function() return 1700000000 end }),
})
local text_formats = game_text_formats.create_game_text_formats({ text_format_event_loop = event_loop, run_computation_in_slices = run_computation_in_slices, text_format_memory = support.memory })
local archive_formats = game_archive_formats.create_game_archive_formats({ archive_format_event_loop = event_loop, run_computation_in_slices = run_computation_in_slices, archive_format_memory = support.memory })

local function find_format(formats, recognize)
	local found_format = nil
	for _, one_format in ipairs(formats) do
		if wait_for_value(function(callback) return recognize(one_format, callback) end) then
			eq(found_format, nil, "two formats")
			found_format = one_format
		end
	end
	return assert(found_format, "no format")
end
local function read_save(content)
	local file = create_memory_file(event_loop, content)
	local save_format = find_format(save_formats, function(one_format, callback) one_format.is_save_recognized(file, callback) end)
	return wait_for_value(function(callback) save_format.read_save(file, callback) end)
end
local function find_entry(save, container_id, entry_name)
	for _, entry in ipairs(wait_for_value(function(callback) save.list_save_entries(container_id, callback) end).items) do
		if entry.save_entry_name == entry_name then return entry end
	end
	error("no entry " .. entry_name, 2)
end
local function replace_integer(save, entry, digits)
	return wait_for_value(function(callback)
		save.create_changed_content({ { discriminator = "replace value", changed_entry_id = entry.save_entry_id, replacement_value = { discriminator = "integer", new_save_integer_digits = digits } } }, callback)
	end).value
end
local function read_texts(file_name, content)
	local named_file = { game_file_name = file_name, game_file = create_memory_file(event_loop, content) }
	local text_format = find_format(text_formats, function(one_format, callback) one_format.is_text_file_recognized(named_file, callback) end)
	local text_file = wait_for_value(function(callback) text_format.read_text_file(named_file, callback) end)
	return text_file, wait_for_value(text_file.list_game_texts).items
end
local function change_text(text_file, game_texts, old_text, new_text)
	for _, game_text in ipairs(game_texts) do
		if game_text.game_text == old_text then
			return wait_for_value(function(callback) text_file.create_changed_text_content({ { changed_game_text_id = game_text.game_text_id, new_game_text = new_text } }, callback) end).value
		end
	end
	error("no text " .. old_text, 2)
end

-- Numbers such as 1.0 and 1e3, and the order of the fields, would change if the whole save were written again.
local RPG_MAKER_SAVE = '{"party":{"_gold":120,"_steps":1.0,"_items":{"3":1e3},"@":"Game_Party"},"z":1,"a":"é😀"}'

T["a changed save of RPG Maker MV keeps everything else"] = function()
	local content = lz_string_codec.compress_lz_string_base64(RPG_MAKER_SAVE, do_nothing)
	local save = read_save(content)
	eq(wait_for_value(function(callback) save.create_changed_content({}, callback) end).value, content)
	local party = find_entry(save, save.root_container_id, "party").save_entry_value
	local gold = find_entry(save, party.child_container_id, "_gold")
	eq(gold.save_entry_value.save_integer_digits, "120")
	eq(lz_string_codec.decompress_lz_string_base64(replace_integer(save, gold, "999"), 10000, do_nothing), (RPG_MAKER_SAVE:gsub("120", "999")))
end

T["a changed save of RPG Maker MZ keeps everything else"] = function()
	-- The game writes each byte of the compressed data as a character.
	local function encode(text) return (zlib_data_codec.compress_zlib_data(text, do_nothing):gsub("[\128-\255]", function(character) return string.char(0xC0 + math.floor(character:byte() / 64), 0x80 + character:byte() % 64) end)) end
	local function decode(text) return zlib_data_codec.decompress_zlib_data((text:gsub("([\194\195])([\128-\191])", function(first, second) return string.char(first:byte() % 4 * 64 + second:byte() % 64) end)), 10000, do_nothing) end
	local save = read_save(encode(RPG_MAKER_SAVE))
	local party = find_entry(save, save.root_container_id, "party").save_entry_value
	eq(decode(replace_integer(save, find_entry(save, party.child_container_id, "_gold"), "-1")), (RPG_MAKER_SAVE:gsub("120", "-1")))
end

-- Persistent data with the fields "gold" and "helper", the latter of a class of the game.
local PERSISTENT_PICKLE = "\128\2crenpy.persistent\nPersistent\n)\129}(X\4\0\0\0goldK\5X\6\0\0\0helpercgame\nHelper\n)\129}X\1\0\0\0aK\1sbub."
T["changes persistent data of Ren'Py without running its code"] = function()
	local save = read_save(zlib_data_codec.compress_zlib_data(PERSISTENT_PICKLE, do_nothing))
	local helper = find_entry(save, save.root_container_id, "helper").save_entry_value
	eq(helper.container_class_name, "game.Helper")
	eq(find_entry(save, helper.child_container_id, "a").save_entry_value.save_integer_digits, "1")
	local changed_content = replace_integer(save, find_entry(save, save.root_container_id, "gold"), "70000")
	local changed_save = read_save(changed_content)
	eq(find_entry(changed_save, changed_save.root_container_id, "gold").save_entry_value.save_integer_digits, "70000")
	assert(zlib_data_codec.decompress_zlib_data(changed_content, 10000, do_nothing):find("cgame\nHelper\n)\129}X\1\0\0\0aK\1sb", 1, true), "the other object changed")
end

T["refuses pickles that would take too much memory or depth"] = function()
	for _, pickle in ipairs({ "\128\2" .. ("]"):rep(2 ^ 20) .. ("a"):rep(2 ^ 20 - 1) .. ".", "\128\2X\255\255\255\127.", "\128\2(" .. ("h\0"):rep(100) .. "t.", "cos\nsystem\n(S'true'\ntR.", "" }) do
		local file = create_memory_file(event_loop, zlib_data_codec.compress_zlib_data(pickle, do_nothing))
		for _, save_format in ipairs(save_formats) do eq(wait_for_result(function(callback) save_format.read_save(file, callback) end).discriminator, "failed") end
	end
end

T["changes a text of an RPG Maker map"] = function()
	local map = '{ "displayName":"Town","events":[null,{"id":1,"name":"EV1","note":"","pages":[{"list":[{"code":101,"indent":0,"parameters":["",0,0,2]},{"code":401,"indent":0,"parameters":["Hello"]},{"code":0,"indent":0,"parameters":[]}]}]}],"data":[1.0,2]}'
	local text_file, game_texts = read_texts("Map001.json", map)
	eq(change_text(text_file, game_texts, "Hello", 'Say "hi"'), (map:gsub("Hello", 'Say \\"hi\\"')))
end

T["changes a text of a Ren'Py script"] = function()
	local script = '# "no text"\r\nlabel start:\r\n    e happy "Hi {b}you{/b}." with fade  # kept\r\n    menu:\r\n        "Go" if x == "y":\r\n            pass\r\n'
	local text_file, game_texts = read_texts("script.rpy", script)
	eq(#game_texts, 2)
	eq(game_texts[1].speaker_name, "e")
	eq(change_text(text_file, game_texts, "Hi {b}you{/b}.", 'A "b"'), (script:gsub('"Hi .-"', function() return '"A \\"b\\""' end)))
end

T["reads an archive of Ren'Py"] = function()
	local first_content, mask = "image", 0x42
	local offset = 34 + 17
	local function word(value) return string.char(value, 0, 0, 0) end
	local index = "\128\2}X\5\0\0\0a/b.c]J" .. word(bit.bxor(offset, mask)) .. "J" .. word(bit.bxor(#first_content, mask)) .. "\134as."
	local header = ("RPA-3.0 %016x %08x\n"):format(offset + #first_content, mask)
	local content = header .. ("-"):rep(offset - #header) .. first_content .. zlib_data_codec.compress_zlib_data(index, do_nothing)
	local file = create_memory_file(event_loop, content)
	local archive_format = find_format(archive_formats, function(one_format, callback) one_format.is_recognized(file, callback) end)
	local folder = wait_for_value(function(callback) archive_format.read_inner_content(file, callback) end).folder
	local subfolder = wait_for_value(folder.list).items[1]
	eq(subfolder.name, "a")
	local inner_file = wait_for_value(subfolder.list).items[1]
	eq(inner_file.name, "b.c")
	eq(wait_for_value(inner_file.file.read), first_content)
end

return T
