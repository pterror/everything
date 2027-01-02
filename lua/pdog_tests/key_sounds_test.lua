-- key_sounds/: parsing config.json in both versions, invalid and malicious sound packs, decoding limits, and the choice of variants.
local decoded_sounds = require("key_sounds.decoded_sounds")
local key_places = require("key_sounds.key_places")
local packs = require("key_sounds.mechvibes_pack")
local results = require("results")
local support = ...
local typed_sounds = require("key_sounds.typed_sounds")
local zip_beginning = require("key_sounds.zip_beginning")
local eq = support.eq

local T = {}

local function error_text(pack) return table.concat(pack.pack_error_messages, "\n") end

function T.version_1_timing_is_start_and_length()
	local pack = assert(packs.read([=[{"name":"One","key_define_type":"single","sound":"all.wav","defines":{"30":[100,50],"3612":[200,50],"58":null}}]=]))
	eq(pack.format_version, 1)
	local key_sound = pack.key_sounds_by_code.KeyA
	eq(key_sound.audio_path, "all.wav")
	eq(key_sound.sound_variants[1].press_segment.segment_start_ms, 100) eq(key_sound.sound_variants[1].press_segment.segment_end_ms, 150)
	eq(key_sound.sound_variants[1].release_segment, nil)
	assert(pack.key_sounds_by_code.NumpadEnter)
	eq(pack.key_sounds_by_code.CapsLock, nil)
	eq(#pack.pack_error_messages, 0)
end

function T.version_1_with_one_file_per_key()
	local pack = assert(packs.read([=[{"name":"One","key_define_type":"multi","defines":{"30":"a.wav","030":"a.wav","31":"","32":"null","999999":"b.wav"}}]=]))
	eq(pack.key_sounds_by_code.KeyA.sound_variants[1].press_segment.segment_end_ms, nil)
	assert(pack.key_sounds_by_code.KeyA.sound_variants[1].release_segment)
	eq(pack.key_sounds_by_code.KeyS, nil) eq(pack.key_sounds_by_code.KeyD, nil)
	eq(error_text(pack), "999999: unknown key code.")
end

function T.version_2_timing_is_start_and_end()
	local pack = assert(packs.read([=[{"config_version":"2","name":"Two","author":"Me","definition_method":"single","audio_file":"./all.ogg","options":{"recommended_volume":9,"random_pitch":true},
		"definitions":{"KeyA":{"timing":[[10,20],[20,45.5]],"variants":[{"timing":[[50,60]]},{"timing":[[9,3]]}]},"KeyB":{"timing":[[1,2],[3,4],[5,6]]}}}]=]))
	eq(pack.format_version, 2) eq(pack.pack_author, "Me") eq(pack.recommended_volume, 2) eq(pack.has_random_pitch, true)
	local key_sound = pack.key_sounds_by_code.KeyA
	eq(#key_sound.sound_variants, 2) eq(key_sound.sound_variants[1].release_segment.segment_end_ms, 45.5)
	eq(pack.key_sounds_by_code.KeyB, nil)
	assert(error_text(pack):find("KeyA: variant with invalid timing", 1, true))
	assert(error_text(pack):find("KeyB: more than 2 timing segments", 1, true))
end

function T.version_2_with_one_file_per_key()
	local pack = assert(packs.read([=[{"config_version":2,"name":"Two","author":"Me","definition_method":"multi","audio_file":"rest.wav","definitions":{"KeyA":{"audio_file":"a.wav"},"KeyB":{"audio_file":"","timing":[]}}}]=]))
	eq(pack.key_sounds_by_code.KeyA.audio_path, "a.wav") eq(pack.key_sounds_by_code.KeyA.sound_variants[1].press_segment.segment_start_ms, 0)
	eq(pack.key_sounds_by_code.KeyB.audio_path, "rest.wav")
end

function T.finds_the_first_folder_of_a_zip()
	local function entry(path, content, flags)
		return "PK\3\4\20\0" .. string.char(flags) .. "\0\0\0" .. ("\0"):rep(8) .. string.char(#content, 0, 0, 0, #content, 0, 0, 0, #path, 0, 2, 0) .. path .. "xx" .. content
	end
	eq(zip_beginning.find_first_folder(entry("My pack/config.json", "{}", 0)), "My pack")
	eq(zip_beginning.find_first_folder(entry("My pack/", "", 8)), "My pack")
	eq(zip_beginning.find_first_folder(entry("read me.txt", "hello", 0) .. entry("__MACOSX/x", "y", 0) .. entry("a/b/c", "", 0)), "a")
	eq(zip_beginning.find_first_folder(entry("read me.txt", "hello", 0)), nil)
	eq(zip_beginning.find_first_folder(entry("read me.txt", "hello", 8) .. entry("a/b", "", 0)), nil)
	eq(zip_beginning.find_first_folder(entry("My pack/config.json", "", 0):sub(1, 40)), nil)
	eq(zip_beginning.find_first_folder(""), nil)
end

function T.ignores_other_config_files()
	for _, text in ipairs({ "", "{}", "[]", [=[{"name":"x","sound":true}]=], [=[{"definitions":{"a":1},"$schema":"x"}]=], [=[{"defines":[1],"sound":"a"}]=], [=["defines sound"]=] }) do
		local pack, error_message = packs.read(text)
		eq(pack, nil) eq(error_message, nil)
	end
end

function T.unusable_packs_return_an_error_message()
	local _, error_message = packs.read([=[{"config_version":3,"definitions":{},"definition_method":"single"}]=])
	assert(error_message and error_message:find("format 3", 1, true))
	_, error_message = packs.read([=[{"defines":{"30":[1,2]},"sound":]=])
	assert(error_message and error_message:find("can't be parsed", 1, true))
	eq(packs.may_be_pack('"defines" "sound"' .. (" "):rep(packs.MAX_CONFIG_BYTES)), false)
end

function T.rejects_paths_outside_the_pack()
	for _, path in ipairs({ "../a.wav", "a/../../b.wav", "/etc/passwd", "a\\..\\b.wav", "C:/a.wav", "a\0b.wav", "", "." }) do eq(packs.split_relative_path(path), nil, path) end
	eq(table.concat(packs.split_relative_path("./sounds//a.wav"), "|"), "sounds|a.wav")
	local pack = assert(packs.read([=[{"name":"x","key_define_type":"multi","defines":{"30":"../../secret.wav","31":"/etc/passwd"}}]=]))
	eq(next(pack.key_sounds_by_code), nil)
	assert(error_text(pack):find("outside the sound pack", 1, true))
end

function T.skips_invalid_timing()
	local pack = assert(packs.read([=[{"name":"x","sound":"a.wav","defines":{"30":[-5,10],"31":[5,0],"32":[5,-10],"33":["1",2],"34":[1],"35":{"a":1},"37":[1,2]}}]=]))
	local names = {}
	for name in pairs(pack.key_sounds_by_code) do names[#names + 1] = name end
	eq(table.concat(names, " "), "KeyK")
end

function T.key_positions_do_not_overlap()
	eq(key_places.by_linux_code[30].w3c_code, "KeyA") eq(key_places.by_iohook_code[57416].w3c_code, "ArrowUp")
	eq(key_places.find_by_key_name("page_up").w3c_code, "PageUp") eq(key_places.find_by_key_name("7").w3c_code, "Digit7") eq(key_places.find_by_key_name("ä"), nil)
	local positioned_keys = {}
	for _, key in ipairs(key_places.ALL_KEYS) do
		if key.key_x then
			assert(key.key_x + key.key_width <= key_places.KEYBOARD_WIDTH and key.key_y + key.key_height <= key_places.KEYBOARD_HEIGHT, key.w3c_code)
			for _, other_key in ipairs(positioned_keys) do
				assert(key.key_x >= other_key.key_x + other_key.key_width or other_key.key_x >= key.key_x + key.key_width or key.key_y >= other_key.key_y + other_key.key_height or other_key.key_y >= key.key_y + key.key_height, key.w3c_code .. " overlaps " .. other_key.w3c_code)
			end
			positioned_keys[#positioned_keys + 1] = key
		end
	end
end

-- A fake of memories.Floats that only knows its size.
local function floats(count)
	local fake = { size = function() return count end, get = function() return 0.5 end, set = function() end, copy = function() end }
	function fake.subarray(_, _, part_count) return floats(part_count) end
	return fake
end
-- Decodes with a fake decoder. files: by name: a table for a file that can be opened, a string for the error message of one that can't, nil for one that never calls back.
local function decode(pack, files)
	local requested, timers, closed = {}, {}, 0
	local tools = { sound_decoder = { allocate_floats = floats, open_sound_file = function(source, callback)
		local file = files[source.bytes]
		if type(file) ~= "table" then return file and callback(nil, file) end
		callback({ sound_tracks = file.tracks or { file }, read_samples = function(_, _, from_sample, count, callback_samples)
			requested[#requested + 1] = from_sample .. "+" .. count
			callback_samples(floats(count * file.channels))
		end, close = function() closed = closed + 1 end })
	end }, read_pack_file = function(names, callback) callback(results.success(names[#names])) end, start_timer = function(delay_ms, on_timeout)
		local timer = { delay_ms = delay_ms, on_timeout = on_timeout }
		timers[timer] = true
		return function() timers[timer] = nil end
	end }
	local decoded_pack = decoded_sounds.decode(tools, pack, function() end)
	return decoded_pack, { requested = requested, timers = timers, closed = function() return closed end }
end
local function pack_of(defines) return assert(packs.read([=[{"name":"x","key_define_type":"multi","defines":]=] .. defines .. "}")) end

local ONE_SECOND_OF_MEASURED_MONO_SOUND = { samples_per_second = 1000, channels = 1, duration_seconds = 1, is_duration_measured = true }

function T.decodes_each_used_segment_once()
	local pack = assert(packs.read([=[{"name":"x","sound":"a","defines":{"30":[100,50],"31":[100,50],"32":[0,10],"33":[5000,10],"34":[990,100]}}]=]))
	local decoded_pack, calls = decode(pack, { a = ONE_SECOND_OF_MEASURED_MONO_SOUND })
	eq(decoded_pack.has_decoded_all(), true)
	eq(table.concat(calls.requested, " "), "0+10 100+50 990+10")
	eq(decoded_pack.sample_memory_bytes(), 280)
	eq(table.concat(decoded_pack.decoding_error_messages()), "“a”: 1 sound starts after the end of the file.")
	eq(calls.closed(), 1) eq(next(calls.timers), nil)
end

function T.handles_extremely_large_times()
	local pack = assert(packs.read([=[{"name":"x","sound":"a","defines":{"30":[1e308,1e308],"31":[0,1e308],"32":[1e300,1e300]}}]=]))
	local decoded_pack, calls = decode(pack, { a = ONE_SECOND_OF_MEASURED_MONO_SOUND })
	eq(decoded_pack.has_decoded_all(), true)
	eq(table.concat(calls.requested, " "), "0+1000")
end

function T.handles_broken_and_huge_files()
	local decoded_pack = decode(pack_of([=[{"30":"broken","31":"film","32":"odd","33":"long","34":"good"}]=]), { broken = "it's broken", film = { tracks = {}, channels = 1 }, odd = { samples_per_second = 48000, channels = 77 },
		long = { samples_per_second = 48000, channels = 2, duration_seconds = 1e9 }, good = { samples_per_second = 48000, channels = 2, duration_seconds = 0.1, is_duration_measured = true } })
	eq(decoded_pack.has_decoded_all(), true)
	local text = table.concat(decoded_pack.decoding_error_messages(), "\n")
	for _, part in ipairs({ "“broken”: it's broken.", "“film”: no audio track.", "77 channels", "“long”: 1 sound longer than 10 seconds truncated" }) do assert(text:find(part, 1, true), part .. " in " .. text) end
	assert(decoded_pack.find_sound("good", { segment_start_ms = 0 }))
	eq(decoded_pack.find_sound("long", { segment_start_ms = 0 }).sample_count, 480000)
end

function T.limits_sample_memory()
	local defines, files = {}, {}
	local number = 0
	for iohook_code in pairs(key_places.by_iohook_code) do
		number = number + 1
		defines[number], files["f" .. number] = ('"%d":"f%d"'):format(iohook_code, number), { samples_per_second = 192000, channels = 8, duration_seconds = 100 }
	end
	local decoded_pack = decode(pack_of("{" .. table.concat(defines, ",") .. "}"), files)
	eq(decoded_pack.has_decoded_all(), true)
	assert(decoded_pack.sample_memory_bytes() <= decoded_sounds.MAX_SAMPLE_MEMORY_BYTES, decoded_pack.sample_memory_bytes())
	assert(#decoded_pack.decoding_error_messages() > 0)
end

function T.decoding_times_out()
	local decoded_pack, calls = decode(pack_of([=[{"30":"never","31":"good"}]=]), { good = "x", never = nil })
	local function run_next_timer()
		local first
		for timer in pairs(calls.timers) do if not first or timer.delay_ms < first.delay_ms then first = timer end end
		calls.timers[first] = nil
		first.on_timeout()
	end
	-- Files are decoded in alphabetical order.
	eq(decoded_pack.has_decoded_all(), false)
	run_next_timer()
	eq(decoded_pack.has_decoded_all(), true)
	assert(table.concat(decoded_pack.decoding_error_messages()):find("“never”: decoding timed out", 1, true))
end

local function new_player(pack, random_integer)
	local played, stopped = {}, {}
	local output = { play = function(_, sound)
		local playing_sound = { has_ended = false, number = #played + 1 }
		function playing_sound.stop() playing_sound.is_over = true stopped[#stopped + 1] = playing_sound.number end
		played[#played + 1] = sound.samples_per_second
		return playing_sound
	end }
	-- The sample rate identifies the sound.
	local decoded_pack = { find_sound = function(_, segment) return { sample_rate = segment.segment_start_ms, channel_count = 1, sample_count = 1, interleaved_samples = floats(1) } end }
	return typed_sounds.new(output, pack, decoded_pack, random_integer or function() return 1 end), played, stopped
end

function T.plays_once_on_press_and_once_on_release()
	local pack = assert(packs.read([=[{"config_version":2,"name":"x","author":"y","definition_method":"single","audio_file":"a","definitions":{"KeyA":{"timing":[[1,2],[2,3]]}}}]=]))
	local player, played = new_player(pack)
	eq(player.press_key("KeyA"), true) eq(player.press_key("KeyA"), false) eq(player.is_key_down("KeyA"), true)
	player.release_key("KeyA")
	player.release_key("KeyA")
	eq(table.concat(played, " "), "1 2")
	player.press_key("KeyA")
	player.release_keys_silently()
	eq(player.is_key_down("KeyA"), false) eq(#played, 3)
end

function T.does_not_repeat_recent_variants()
	local variants = {}
	for i = 2, 5 do variants[i - 1] = ('{"timing":[[%d,%d],[%d,%d]]}'):format(i, i + 1, i + 100, i + 101) end
	local pack = assert(packs.read([=[{"config_version":2,"name":"x","author":"y","definition_method":"single","audio_file":"a","definitions":{"KeyA":{"timing":[[1,2],[101,102]],"variants":[]=] .. table.concat(variants, ",") .. "]}}}"))
	eq(#pack.key_sounds_by_code.KeyA.sound_variants, 5)
	local seed = 7
	local player, played = new_player(pack, function(count)
		seed = (seed * 1103515245 + 12345) % 2 ^ 31
		return math.floor(seed / 65536) % count + 1
	end)
	for _ = 1, 300 do player.press_key("KeyA") player.release_key("KeyA") end
	local seen = {}
	for i = 1, #played, 2 do
		seen[played[i]] = true
		eq(played[i + 1], played[i] + 100, "the release sound belongs to the same variant")
		if i > 4 then assert(played[i] ~= played[i - 2] and played[i] ~= played[i - 4]) end
	end
	eq(#seen, 5)
end

function T.limits_simultaneous_sounds()
	local pack = pack_of([=[{"30":"a"}]=])
	local player, played, stopped = new_player(pack)
	for _ = 1, typed_sounds.MAX_SIMULTANEOUS_SOUNDS + 3 do player.press_key("KeyA") player.release_key("KeyA") end
	eq(#played, typed_sounds.MAX_SIMULTANEOUS_SOUNDS + 3)
	eq(table.concat(stopped, " "), "1 2 3")
end

return T
