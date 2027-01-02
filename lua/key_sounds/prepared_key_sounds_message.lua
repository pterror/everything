-- What the process that reads the keyboard is sent: decoded samples, and which of them each key and mouse button plays. That process parses nothing else that a program of the person can write (docs/key_sounds.md,
-- "What a recording of the sound reveals"), so this format is all its untrusted input: a line, a header of short lines and raw samples, with limits on all sizes.
--
--   prepared_key_sounds_message.encode_prepared_key_sounds_message(prepared_key_sounds) -> the message, as a list of strings to send one after another
--   prepared_key_sounds_message.create_prepared_key_sounds_receiver(memory) -> a function that takes the next received bytes and returns the PreparedKeySounds that are complete now (a list), or nil and an error message. After an error it
--     can't go on: close the connection.
--
--   pdog-key-sounds 1 <bytes of the header>\n
--   playing on|off\n
--   sound <sample rate> <channel count> <samples per channel>\n                           one for each sound; their numbers count from 1
--   variant <linux input code>|other-key|other-button <press sound> <release sound>\n   sound numbers, 0: none
--   then the samples of the sounds in their order: interleaved 32-bit floats, little-endian
local decoded_sounds = require("key_sounds.decoded_sounds")
local memories = require("bind.memory")

--: local DecodedSound = decoded_sounds.DecodedSound
-- One of the things that a press can play. release_sound_number is played when the same press ends. nil: silent.
--: PreparedKeySoundVariant = { press_sound_number = Optional(Number), release_sound_number = Optional(Number) }
-- One of the variants is chosen for each press. other_key_sound_variants and other_mouse_button_sound_variants: for keys and buttons (BTN_LEFT to BTN_TASK) that aren't in sound_variants_by_linux_input_code. is_key_sound_playing_enabled:
-- false means that no device is read.
--: PreparedKeySounds = { is_key_sound_playing_enabled = Boolean, prepared_sounds = List(DecodedSound), sound_variants_by_linux_input_code = Map(Number, List(PreparedKeySoundVariant)), other_key_sound_variants = List(PreparedKeySoundVariant), other_mouse_button_sound_variants = List(PreparedKeySoundVariant) }

local M = {}

local FIRST_LINE_PATTERN = "^pdog%-key%-sounds 1 (%d+)\n"
local MAX_FIRST_LINE_BYTES, MAX_HEADER_BYTES, MAX_SOUND_COUNT, MAX_VARIANT_COUNT = 64, 2 ^ 18, 4096, 8192
-- The same as decoded_sounds allows for a pack, and room for the sounds of the mouse buttons.
local MAX_SAMPLE_BYTES = 80 * 2 ^ 20
local MAX_SAMPLE_RATE, MAX_SOUND_SECONDS = 192000, 10
local SUPPORTED_CHANNEL_COUNTS = { ["1"] = 1, ["2"] = 2, ["6"] = 6, ["8"] = 8 } --: is(SUPPORTED_CHANNEL_COUNTS, Map(String, Number))
local MAX_LINUX_INPUT_CODE = 767 -- KEY_MAX

function M.encode_prepared_key_sounds_message(prepared_key_sounds)
	--: is(prepared_key_sounds, PreparedKeySounds)
	--: returns(List(String))
	local header_lines = { prepared_key_sounds.is_key_sound_playing_enabled and "playing on" or "playing off" }
	local sample_blocks = {} --: is(sample_blocks, List(String))
	for _, sound in ipairs(prepared_key_sounds.prepared_sounds) do
		header_lines[#header_lines + 1] = ("sound %d %d %d"):format(sound.sample_rate, sound.channel_count, sound.sample_count)
		sample_blocks[#sample_blocks + 1] = sound.interleaved_samples:bytes():text(0, sound.sample_count * sound.channel_count * 4)
	end
	local function add_variants(code_text, variants)
		--: is(code_text, String); is(variants, List(PreparedKeySoundVariant))
		--: returns()
		for _, variant in ipairs(variants) do
			header_lines[#header_lines + 1] = ("variant %s %d %d"):format(code_text, variant.press_sound_number or 0, variant.release_sound_number or 0)
		end
	end
	local linux_input_codes = {} --: is(linux_input_codes, List(Number))
	for linux_input_code in pairs(prepared_key_sounds.sound_variants_by_linux_input_code) do linux_input_codes[#linux_input_codes + 1] = linux_input_code end
	table.sort(linux_input_codes)
	for _, linux_input_code in ipairs(linux_input_codes) do add_variants(("%d"):format(linux_input_code), prepared_key_sounds.sound_variants_by_linux_input_code[linux_input_code] or {}) end
	add_variants("other-key", prepared_key_sounds.other_key_sound_variants)
	add_variants("other-button", prepared_key_sounds.other_mouse_button_sound_variants)
	local header = table.concat(header_lines, "\n") .. "\n"
	local parts = { ("pdog-key-sounds 1 %d\n"):format(#header) .. header }
	for _, sample_block in ipairs(sample_blocks) do parts[#parts + 1] = sample_block end
	return parts
end

-- What makes the process that reads the keyboard stop reading.
function M.disabled_key_sounds()
	--: returns(PreparedKeySounds)
	return { is_key_sound_playing_enabled = false, prepared_sounds = {}, sound_variants_by_linux_input_code = {}, other_key_sound_variants = {}, other_mouse_button_sound_variants = {} }
end

--: SoundDescription = { announced_sample_rate = Number, announced_channel_count = Number, announced_sample_count = Number }
--: ParsedHeader = { parsed_key_sounds = PreparedKeySounds, sound_descriptions = List(SoundDescription), sample_byte_count = Number }

local function parse_message_header(header)
	--: is(header, String)
	--: returns(Optional(ParsedHeader), Optional(String))
	local sound_descriptions = {} --: is(sound_descriptions, List(SoundDescription))
	local prepared_key_sounds = { is_key_sound_playing_enabled = false, prepared_sounds = {}, sound_variants_by_linux_input_code = {}, other_key_sound_variants = {}, other_mouse_button_sound_variants = {} } --: is(prepared_key_sounds, PreparedKeySounds)
	local sample_byte_count, variant_count = 0, 0
	local function sound_number(digits)
		--: is(digits, String)
		--: returns(Optional(Number), Boolean)
		local number = tonumber(digits) or -1
		if number == 0 then return nil, true end
		return number, number >= 1 and number <= #sound_descriptions
	end
	if header:sub(-1) ~= "\n" then return nil, "the header doesn't end with a line break" end
	for line in header:gmatch("([^\n]*)\n") do
		local rate_text, channels_text, count_text = line:match("^sound (%d+) (%d+) (%d+)$")
		local code_text, press_text, release_text = line:match("^variant ([%w-]+) (%d+) (%d+)$")
		if line == "playing on" or line == "playing off" then
			prepared_key_sounds.is_key_sound_playing_enabled = line == "playing on"
		elseif rate_text and channels_text and count_text then
			local sample_rate, channel_count, sample_count = tonumber(rate_text) or 0, SUPPORTED_CHANNEL_COUNTS[channels_text], tonumber(count_text) or 0
			if #sound_descriptions >= MAX_SOUND_COUNT or not channel_count or not (sample_rate >= 1 and sample_rate <= MAX_SAMPLE_RATE) or not (sample_count >= 1 and sample_count <= MAX_SOUND_SECONDS * sample_rate) then return nil, "unusable sound: " .. line:sub(1, 80) end
			sample_byte_count = sample_byte_count + sample_count * channel_count * 4
			if sample_byte_count > MAX_SAMPLE_BYTES then return nil, "too many samples" end
			sound_descriptions[#sound_descriptions + 1] = { announced_sample_rate = sample_rate, announced_channel_count = channel_count, announced_sample_count = sample_count }
		elseif code_text and press_text and release_text then
			local press_sound_number, is_press_known = sound_number(press_text)
			local release_sound_number, is_release_known = sound_number(release_text)
			variant_count = variant_count + 1
			if variant_count > MAX_VARIANT_COUNT or not is_press_known or not is_release_known then return nil, "unusable variant: " .. line:sub(1, 80) end
			local variant = { press_sound_number = press_sound_number, release_sound_number = release_sound_number } --: is(variant, PreparedKeySoundVariant)
			if code_text == "other-key" then
				prepared_key_sounds.other_key_sound_variants[#prepared_key_sounds.other_key_sound_variants + 1] = variant
			elseif code_text == "other-button" then
				prepared_key_sounds.other_mouse_button_sound_variants[#prepared_key_sounds.other_mouse_button_sound_variants + 1] = variant
			else
				local linux_input_code = code_text:find("^%d+$") and tonumber(code_text) or nil
				if not linux_input_code or linux_input_code > MAX_LINUX_INPUT_CODE then return nil, "unusable key code: " .. code_text:sub(1, 20) end
				local variants = prepared_key_sounds.sound_variants_by_linux_input_code[linux_input_code] or {} --: is(variants, List(PreparedKeySoundVariant))
				variants[#variants + 1] = variant
				prepared_key_sounds.sound_variants_by_linux_input_code[linux_input_code] = variants
			end
		else
			return nil, "unknown line: " .. line:sub(1, 80):gsub("%c", " ")
		end
	end
	local parsed_header = { parsed_key_sounds = prepared_key_sounds, sound_descriptions = sound_descriptions, sample_byte_count = sample_byte_count } --: is(parsed_header, ParsedHeader)
	return parsed_header, nil
end

function M.create_prepared_key_sounds_receiver(memory)
	--: is(memory, memories.Memory)
	--: returns(Function({ String }, { Optional(List(PreparedKeySounds)), Optional(String) }))
	-- unparsed: received bytes before the header is complete. parsed_header and sample_chunks: while its samples arrive.
	local unparsed, parsed_header, sample_chunks, sample_chunk_bytes = "", nil, {}, 0
	--: is(unparsed, String); is(parsed_header, Optional(ParsedHeader)); is(sample_chunks, List(String)); is(sample_chunk_bytes, Number)

	local function build_received_key_sounds(header, samples)
		--: is(header, ParsedHeader); is(samples, String)
		--: returns(PreparedKeySounds)
		local offset = 0
		for sound_index, description in ipairs(header.sound_descriptions) do
			local byte_count = description.announced_sample_count * description.announced_channel_count * 4
			header.parsed_key_sounds.prepared_sounds[sound_index] = { sample_rate = description.announced_sample_rate, channel_count = description.announced_channel_count, sample_count = description.announced_sample_count, interleaved_samples = memory.uint32s_from_string(samples:sub(offset + 1, offset + byte_count)):floats() }
			offset = offset + byte_count
		end
		return header.parsed_key_sounds
	end

	return function(received_bytes)
		local completed = {} --: is(completed, List(PreparedKeySounds))
		local remaining = received_bytes
		while true do
			local header = parsed_header
			if not header then
				unparsed = unparsed .. remaining
				remaining = ""
				local header_byte_text = unparsed:sub(1, MAX_FIRST_LINE_BYTES):match(FIRST_LINE_PATTERN)
				if not header_byte_text then
					if #unparsed >= MAX_FIRST_LINE_BYTES or unparsed:find("\n", 1, true) then return nil, "it doesn't begin like a message with key sounds" end
					return completed, nil
				end
				local header_start, header_byte_count = (unparsed:find("\n", 1, true) or 0) + 1, tonumber(header_byte_text) or 0
				if header_byte_count > MAX_HEADER_BYTES then return nil, "the header is too long" end
				if #unparsed < header_start + header_byte_count - 1 then return completed, nil end
				local parsed, error_message = parse_message_header(unparsed:sub(header_start, header_start + header_byte_count - 1))
				if not parsed then return nil, error_message end
				header, parsed_header = parsed, parsed
				remaining = unparsed:sub(header_start + header_byte_count)
				unparsed, sample_chunks, sample_chunk_bytes = "", {}, 0
			end
			local taken = remaining:sub(1, header.sample_byte_count - sample_chunk_bytes)
			sample_chunks[#sample_chunks + 1] = taken
			sample_chunk_bytes = sample_chunk_bytes + #taken
			remaining = remaining:sub(#taken + 1)
			if sample_chunk_bytes < header.sample_byte_count then return completed, nil end
			completed[#completed + 1] = build_received_key_sounds(header, table.concat(sample_chunks))
			parsed_header, sample_chunks, sample_chunk_bytes = nil, {}, 0
			if remaining == "" then return completed, nil end
		end
	end
end

return M
