-- Key sounds in all apps: the message that the process with the keyboard takes from other programs, and what that process does at a press. Reading devices and the sound server are tried by hand (docs/key_sounds.md).
local message = require("key_sounds.prepared_key_sounds_message")
local playing_prepared_key_sounds = require("key_sounds.playing_prepared_key_sounds")
local support = ...
local eq, memory = support.eq, support.memory
local T = {}

local function create_test_sound(level)
	local samples = memory.Floats(2)
	samples:set(0, level)
	samples:set(1, level)
	return { sample_rate = 44100, channel_count = 1, sample_count = 2, interleaved_samples = samples }
end

local function create_test_prepared_key_sounds()
	return { is_key_sound_playing_enabled = true, prepared_sounds = { create_test_sound(0.25), create_test_sound(0.5), create_test_sound(0.75) }, sound_variants_by_linux_input_code = { [30] = { { press_sound_number = 1, release_sound_number = 2 }, { press_sound_number = 3 } } },
		other_key_sound_variants = { { press_sound_number = 2 } }, other_mouse_button_sound_variants = { { press_sound_number = 3, release_sound_number = 1 } } }
end

function T.a_message_arrives_whole_however_it_is_cut()
	local bytes = table.concat(message.encode_prepared_key_sounds_message(create_test_prepared_key_sounds()))
	local receive = message.create_prepared_key_sounds_receiver(memory)
	local received = {}
	-- two messages, in pieces of 7 bytes
	local both = bytes .. bytes
	for first = 1, #both, 7 do
		for _, one in ipairs(receive(both:sub(first, first + 6))) do received[#received + 1] = one end
	end
	eq(#received, 2)
	local one = received[2]
	eq(one.is_key_sound_playing_enabled, true)
	eq(#one.prepared_sounds, 3)
	eq(one.prepared_sounds[3].interleaved_samples:get(1), 0.75)
	eq(one.sound_variants_by_linux_input_code[30][1].release_sound_number, 2)
	eq(one.sound_variants_by_linux_input_code[30][2].release_sound_number, nil)
	eq(one.other_mouse_button_sound_variants[1].press_sound_number, 3)
end

function T.a_message_that_is_not_as_it_should_be_is_refused()
	local function with_header(header) return "pdog-key-sounds 1 " .. #header .. "\n" .. header end
	for _, bytes in ipairs({
		"GET / HTTP/1.1\r\n\r\n",
		("x"):rep(100),
		"pdog-key-sounds 1 99999999999\n",
		with_header("sound 44100 1 999999999\n"),
		with_header("sound 0 1 1\n"),
		with_header("sound 44100 3 1\n"),
		with_header(("sound 192000 8 1920000\n"):rep(3)),
		with_header("variant 30 1 0\n"),
		with_header("variant 99999 0 0\n"),
		with_header("variant /etc/passwd 0 0\n"),
		with_header("run something\n"),
		with_header("playing on"),
	}) do
		local completed, error_message = message.create_prepared_key_sounds_receiver(memory)(bytes)
		eq(completed, nil)
		eq(type(error_message), "string")
	end
end

function T.presses_and_releases_play_their_sounds()
	local follower, played = nil, {}
	local picked = 1
	local playing = playing_prepared_key_sounds.create_prepared_key_sound_playing({
		key_press_source = { follow_key_and_button_presses = function(listener)
			follower = listener
			return function() follower = nil end
		end },
		create_key_sound_output = function() return { played_through = { play = function(_, one) played[#played + 1] = one.read_samples(0, 1):get(0) end }, close_sound_output = function() end } end,
		pick_random_number = function() return picked end })
	local function key(linux_input_code, is_pressed_down)
		played = {}
		follower({ linux_input_code = linux_input_code, is_pressed_down = is_pressed_down })
		return played[1]
	end
	eq(follower, nil)
	playing.use_prepared_key_sounds(create_test_prepared_key_sounds())
	eq(key(30, true), 0.25)
	-- The release belongs to the variant of the press, whatever would be picked now.
	picked = 2
	eq(key(30, false), 0.5)
	eq(key(31, true), 0.5)
	eq(key(31, false), nil)
	eq(key(0x111, true), 0.75)
	eq(key(0x111, false), 0.25)
	playing.use_prepared_key_sounds(message.disabled_key_sounds())
	eq(follower, nil)
end

return T
