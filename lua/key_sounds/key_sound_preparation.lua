-- Turns a Mechvibes sound pack into PreparedKeySounds (key_sounds.prepared_key_sounds_message): which sounds each Linux key and button code plays.
--
--   key_sound_preparation.prepare_key_sounds(dependencies, key_sound_choices, on_prepared)
--     on_prepared(prepared_key_sounds, problems): once. problems: sentences about what couldn't be used
--
-- Besides what the pack's config.json says, mouse buttons that it doesn't mention play mouse0.wav when pressed and mouse1.wav when released, if the pack's folder has them.
--
-- With random sounds, the sounds of all keys are pooled, and every key gets that pool and nothing of its own, so the process that plays them never learns which key a sound was for. Mouse buttons aren't keys and keep their sounds.
local decoded_sounds = require("key_sounds.decoded_sounds")
local key_places = require("key_sounds.key_places")
local mechvibes_pack = require("key_sounds.mechvibes_pack")
local message = require("key_sounds.prepared_key_sounds_message")
local results = require("results")

--: local DecodedSound = decoded_sounds.DecodedSound
--: local PreparedKeySounds = message.PreparedKeySounds
--: local PreparedKeySoundVariant = message.PreparedKeySoundVariant
--: local KeySound = mechvibes_pack.KeySound

-- decoding_tools.read_pack_file reads relative to the pack's folder.
--: KeySoundPreparationDependencies = { decoding_tools = decoded_sounds.DecodingTools }
--: is_data_type(KeySoundPreparationDependencies)
--: KeySoundChoices = { key_sound_volume_percent = Number, is_every_key_sound_random = Boolean }

-- The mouse buttons by the names that sound packs use, as BTN_LEFT and so on of input-event-codes.h.
local MOUSE_BUTTON_CODES_BY_PACK_NAME = { MouseLeft = 0x110, MouseRight = 0x111, MouseMiddle = 0x112, Mouse4 = 0x113, Mouse5 = 0x114, Mouse6 = 0x115, Mouse7 = 0x116, Mouse8 = 0x117 }
--: is(MOUSE_BUTTON_CODES_BY_PACK_NAME, Map(String, Number))
local MOUSE_PRESS_FILE_NAME, MOUSE_RELEASE_FILE_NAME = "mouse0.wav", "mouse1.wav"
-- Names of sounds that no key of a pack can have, under which they are decoded with the rest.
local UNLISTED_KEY_NAME, MOUSE_PRESS_NAME, MOUSE_RELEASE_NAME = " unlisted key", " mouse press", " mouse release"
local WHOLE_FILE = { segment_start_ms = 0, segment_end_ms = nil } --: is(WHOLE_FILE, mechvibes_pack.AudioSegment)

local function create_whole_file_key_sound(audio_path)
	--: is(audio_path, String)
	--: returns(KeySound)
	return { audio_path = audio_path, sound_variants = { { press_segment = WHOLE_FILE, release_segment = nil } } }
end

local M = {}

local function build_prepared_key_sounds(pack, decoded_pack, key_sound_choices)
	--: is(pack, mechvibes_pack.KeySoundPack); is(decoded_pack, decoded_sounds.DecodedSounds); is(key_sound_choices, KeySoundChoices)
	--: returns(PreparedKeySounds)
	local prepared_sounds, sound_numbers = {}, {} --: is(prepared_sounds, List(DecodedSound)); is(sound_numbers, Map(DecodedSound, Number))
	local volume = key_sound_choices.key_sound_volume_percent / 100

	local function find_or_add_sound_number(audio_path, segment)
		--: is(audio_path, String); is(segment, Optional(mechvibes_pack.AudioSegment))
		--: returns(Optional(Number))
		local sound = segment and decoded_pack.find_sound(audio_path, segment)
		if not sound then return nil end
		local number = sound_numbers[sound]
		if number then return number end
		number = #prepared_sounds + 1
		local samples = sound.interleaved_samples
		if volume ~= 1 then
			for sample_index = 0, sound.sample_count * sound.channel_count - 1 do samples:set(sample_index, samples:get(sample_index) * volume) end
		end
		prepared_sounds[number], sound_numbers[sound] = sound, number
		return number
	end

	local function prepare_variants_of_pack_key(pack_name)
		--: is(pack_name, String)
		--: returns(List(PreparedKeySoundVariant))
		local variants, key_sound = {}, pack.key_sounds_by_code[pack_name] --: is(variants, List(PreparedKeySoundVariant))
		if not key_sound then return variants end
		for _, variant in ipairs(key_sound.sound_variants) do
			local press_sound_number, release_sound_number = find_or_add_sound_number(key_sound.audio_path, variant.press_segment), find_or_add_sound_number(key_sound.audio_path, variant.release_segment)
			if press_sound_number or release_sound_number then variants[#variants + 1] = { press_sound_number = press_sound_number, release_sound_number = release_sound_number } end
		end
		return variants
	end

	local variants_by_linux_input_code = {} --: is(variants_by_linux_input_code, Map(Number, List(PreparedKeySoundVariant)))
	local linux_input_codes = {} --: is(linux_input_codes, List(Number))
	for linux_input_code in pairs(key_places.by_linux_code) do linux_input_codes[#linux_input_codes + 1] = linux_input_code end
	-- The order decides the numbers of the sounds, which then don't differ from run to run.
	table.sort(linux_input_codes)
	local other_key_variants = prepare_variants_of_pack_key(UNLISTED_KEY_NAME)
	for _, linux_input_code in ipairs(linux_input_codes) do
		local physical_key = key_places.by_linux_code[linux_input_code]
		local variants = physical_key and prepare_variants_of_pack_key(physical_key.w3c_code) or {}
		if #variants > 0 then variants_by_linux_input_code[linux_input_code] = variants end
	end

	if key_sound_choices.is_every_key_sound_random then
		local pooled_variants, is_pooled = {}, {} --: is(pooled_variants, List(PreparedKeySoundVariant)); is(is_pooled, Set(String))
		local function pool(variants)
			--: is(variants, List(PreparedKeySoundVariant))
			--: returns()
			for _, variant in ipairs(variants) do
				local identity = (variant.press_sound_number or 0) .. " " .. (variant.release_sound_number or 0)
				if not is_pooled[identity] then is_pooled[identity], pooled_variants[#pooled_variants + 1] = true, variant end
			end
		end
		pool(other_key_variants)
		for _, linux_input_code in ipairs(linux_input_codes) do pool(variants_by_linux_input_code[linux_input_code] or {}) end
		-- A variant that only has a release sound would make some presses silent.
		local variants_with_press_sound = {} --: is(variants_with_press_sound, List(PreparedKeySoundVariant))
		for _, variant in ipairs(pooled_variants) do
			if variant.press_sound_number then variants_with_press_sound[#variants_with_press_sound + 1] = variant end
		end
		variants_by_linux_input_code, other_key_variants = {}, #variants_with_press_sound > 0 and variants_with_press_sound or pooled_variants
	end

	local other_button_variants = {} --: is(other_button_variants, List(PreparedKeySoundVariant))
	local press_sound_number, release_sound_number = find_or_add_sound_number(MOUSE_PRESS_FILE_NAME, pack.key_sounds_by_code[MOUSE_PRESS_NAME] and WHOLE_FILE), find_or_add_sound_number(MOUSE_RELEASE_FILE_NAME, pack.key_sounds_by_code[MOUSE_RELEASE_NAME] and WHOLE_FILE)
	if press_sound_number or release_sound_number then other_button_variants[1] = { press_sound_number = press_sound_number, release_sound_number = release_sound_number } end
	for pack_name, linux_input_code in pairs(MOUSE_BUTTON_CODES_BY_PACK_NAME) do
		local variants = prepare_variants_of_pack_key(pack_name)
		if #variants > 0 then variants_by_linux_input_code[linux_input_code] = variants end
	end

	return { is_key_sound_playing_enabled = true, prepared_sounds = prepared_sounds, sound_variants_by_linux_input_code = variants_by_linux_input_code, other_key_sound_variants = other_key_variants, other_mouse_button_sound_variants = other_button_variants }
end

function M.prepare_key_sounds(dependencies, key_sound_choices, on_prepared)
	--: is(dependencies, KeySoundPreparationDependencies); is(key_sound_choices, KeySoundChoices); is(on_prepared, Function({ PreparedKeySounds, List(String) }, {}))
	--: returns()
	local tools = dependencies.decoding_tools

	local function decode(pack, problems)
		--: is(pack, mechvibes_pack.KeySoundPack); is(problems, List(String))
		--: returns()
		local decoded_pack, is_finished = nil, false --: is(decoded_pack, Optional(decoded_sounds.DecodedSounds)); is(is_finished, Boolean)
		local function finish_if_decoded()
			--: returns()
			local decoded = decoded_pack
			if is_finished or not decoded or not decoded.has_decoded_all() then return end
			is_finished = true
			for _, problem in ipairs(decoded.decoding_error_messages()) do problems[#problems + 1] = problem end
			on_prepared(build_prepared_key_sounds(pack, decoded, key_sound_choices), problems)
		end
		decoded_pack = decoded_sounds.decode(tools, pack, finish_if_decoded)
		finish_if_decoded()
	end

	tools.read_pack_file({ "config.json" }, function(config_result)
		if config_result.discriminator ~= "done" then return on_prepared(message.disabled_key_sounds(), { "Can't read the sound pack: " .. results.error_message_from_result(config_result) }) end
		local pack, error_message = mechvibes_pack.read(config_result.value)
		if not pack then return on_prepared(message.disabled_key_sounds(), { "Can't use the sound pack: " .. (error_message or "its config.json isn't that of a sound pack") }) end
		local problems = {} --: is(problems, List(String))
		for _, problem in ipairs(pack.pack_error_messages) do problems[#problems + 1] = problem end
		local unlisted_key_audio_path = pack.audio_path_for_unlisted_keys
		if unlisted_key_audio_path then pack.key_sounds_by_code[UNLISTED_KEY_NAME] = create_whole_file_key_sound(unlisted_key_audio_path) end
		tools.read_pack_file({ MOUSE_PRESS_FILE_NAME }, function(press_result)
			if press_result.discriminator == "done" then pack.key_sounds_by_code[MOUSE_PRESS_NAME] = create_whole_file_key_sound(MOUSE_PRESS_FILE_NAME) else end
			tools.read_pack_file({ MOUSE_RELEASE_FILE_NAME }, function(release_result)
				if release_result.discriminator == "done" then pack.key_sounds_by_code[MOUSE_RELEASE_NAME] = create_whole_file_key_sound(MOUSE_RELEASE_FILE_NAME) else end
				decode(pack, problems)
			end)
		end)
	end)
end

return M
