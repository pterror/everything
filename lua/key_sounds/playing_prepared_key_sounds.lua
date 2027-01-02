-- Plays PreparedKeySounds (key_sounds.prepared_key_sounds_message) at the presses and releases of a KeyAndButtonPressSource.
--
--   playing_prepared_key_sounds.create_prepared_key_sound_playing(dependencies) -> KeySoundPlaying:
--     use_prepared_key_sounds(prepared_key_sounds): plays these from now on. The press source is only followed while playing is enabled, so otherwise no device is read.
--
-- It doesn't know whether the sounds of the keys are their own or random (key_sounds.key_sound_preparation): it chooses among the variants that it was given.
local decoded_sounds = require("key_sounds.decoded_sounds")
local memories = require("bind.memory")
local message = require("key_sounds.prepared_key_sounds_message")
local press_source = require("input.key_and_button_press_source")
local sound_outputs = require("audio_io.sound_output")

--: local DecodedSound = decoded_sounds.DecodedSound
--: local PreparedKeySounds = message.PreparedKeySounds
--: local PreparedKeySoundVariant = message.PreparedKeySoundVariant
--: local KeyOrButtonPress = press_source.KeyOrButtonPress
--: ClosableSoundOutput = { played_through = sound_outputs.SoundOutput, close_sound_output = Function({}, {}) }
--: is_data_type(ClosableSoundOutput)

-- create_sound_output(sample_rate, channel_count): the output whose stream has this format. pick_random_number(count): from 1 to count.
--: KeySoundPlayingDependencies = { key_press_source = press_source.KeyAndButtonPressSource, create_key_sound_output = Function({ Number, Number }, { ClosableSoundOutput }), pick_random_number = Function({ Number }, { Number }) }
--: is_data_type(KeySoundPlayingDependencies)
--: KeySoundPlaying = { use_prepared_key_sounds = Function({ PreparedKeySounds }, {}) }

local FIRST_MOUSE_BUTTON_CODE, LAST_MOUSE_BUTTON_CODE = 0x110, 0x117 -- BTN_LEFT to BTN_TASK

local M = {}

function M.create_prepared_key_sound_playing(dependencies)
	--: is(dependencies, KeySoundPlayingDependencies)
	--: returns(KeySoundPlaying)
	local prepared_key_sounds, stop_following, sound_output = nil, nil, nil
	--: is(prepared_key_sounds, Optional(PreparedKeySounds)); is(stop_following, Optional(Function({}, {}))); is(sound_output, Optional(ClosableSoundOutput))
	local output_sample_rate, output_channel_count = 0, 0
	-- The variant of each key and button that is held down, so that its release plays the sound that belongs to its press.
	local held_variants = {} --: is(held_variants, Map(Number, PreparedKeySoundVariant))

	local function play_sound(sound_number)
		--: is(sound_number, Optional(Number))
		--: returns()
		local current_key_sounds, output = prepared_key_sounds, sound_output
		local sound = sound_number and current_key_sounds and current_key_sounds.prepared_sounds[sound_number]
		if not sound or not output then return end
		local channel_count, samples = sound.channel_count, sound.interleaved_samples
		output.played_through:play({ samples_per_second = sound.sample_rate, channels = channel_count, sample_count = sound.sample_count, read_samples = function(first_sample, sample_count)
			return samples:subarray(first_sample * channel_count, sample_count * channel_count)
		end })
	end

	local function choose_variant(linux_input_code)
		--: is(linux_input_code, Number)
		--: returns(Optional(PreparedKeySoundVariant))
		local current_key_sounds = prepared_key_sounds
		if not current_key_sounds then return nil end
		local is_mouse_button = linux_input_code >= FIRST_MOUSE_BUTTON_CODE and linux_input_code <= LAST_MOUSE_BUTTON_CODE
		local variants = current_key_sounds.sound_variants_by_linux_input_code[linux_input_code] or is_mouse_button and current_key_sounds.other_mouse_button_sound_variants or current_key_sounds.other_key_sound_variants
		if #variants == 0 then return nil end
		return variants[#variants == 1 and 1 or dependencies.pick_random_number(#variants)]
	end

	local function on_key_or_button(press)
		--: is(press, KeyOrButtonPress)
		--: returns()
		local linux_input_code = press.linux_input_code
		if press.is_pressed_down then
			local variant = choose_variant(linux_input_code)
			held_variants[linux_input_code] = variant
			if variant then play_sound(variant.press_sound_number) end
		else
			-- A key that was already down when its device was opened has no variant yet.
			local variant = held_variants[linux_input_code] or choose_variant(linux_input_code)
			held_variants[linux_input_code] = nil
			if variant then play_sound(variant.release_sound_number) end
		end
	end

	-- The stream gets the sample rate of the first sound, so that the sounds of a pack, which usually all have one, aren't resampled here.
	local function prepare_output(current_key_sounds)
		--: is(current_key_sounds, PreparedKeySounds)
		--: returns()
		local first_sound = current_key_sounds.prepared_sounds[1]
		local sample_rate, channel_count = first_sound and first_sound.sample_rate or 48000, 1
		for _, sound in ipairs(current_key_sounds.prepared_sounds) do
			if sound.channel_count > 1 then channel_count = 2 end
		end
		if sound_output and sample_rate == output_sample_rate and channel_count == output_channel_count then return end
		if sound_output then sound_output.close_sound_output() end
		sound_output, output_sample_rate, output_channel_count = dependencies.create_key_sound_output(sample_rate, channel_count), sample_rate, channel_count
	end

	return { use_prepared_key_sounds = function(new_prepared_key_sounds)
		prepared_key_sounds, held_variants = new_prepared_key_sounds, {}
		if new_prepared_key_sounds.is_key_sound_playing_enabled then
			prepare_output(new_prepared_key_sounds)
			stop_following = stop_following or dependencies.key_press_source.follow_key_and_button_presses(on_key_or_button)
		else
			if stop_following then stop_following() end
			if sound_output then sound_output.close_sound_output() end
			stop_following, sound_output = nil, nil
		end
	end }
end

return M
