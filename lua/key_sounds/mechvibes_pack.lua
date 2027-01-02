-- Parses the config.json of a Mechvibes sound pack, in both versions of the format. Sound packs are untrusted: invalid entries are skipped and listed in `pack_error_messages`.
--
--   mechvibes_pack.may_be_pack(config_text) -> whether this can be the config.json of a sound pack. Fast, as it's called for every folder with a config.json
--   mechvibes_pack.read(config_text) -> KeySoundPack; nil and an error message if it's an unusable sound pack; only nil if it isn't a sound pack
--   mechvibes_pack.split_relative_path(path) -> list of names, or nil if the path leads outside the sound pack
--   mechvibes_pack.MAX_CONFIG_BYTES: a larger config.json isn't read
--
--   KeySoundPack:
--     format_version: 1 or 2
--     pack_title, pack_author, pack_description, pack_version, icon_path: nil if missing
--     recommended_volume: from 0 to 2
--     has_random_pitch: whether the pitch should vary slightly with each press
--     key_sounds_by_code: by the w3c_code of a key_places.PhysicalKey
--     pack_error_messages: list of sentences
--     audio_path_for_unlisted_keys: format 1 with a file for each key: its "sound", which is what keys without a file of their own play. nil otherwise
--   KeySound: sound_variants: one of them is played for each press
--   SoundVariant: press_segment, release_segment: what is played when the key is pressed and released; nil: no sound
--   AudioSegment: a part of the audio file. segment_end_ms is nil if it lasts until the end of the file
--
-- Sources, all in https://github.com/hainguyents13/mechvibes at a39e0b8a (MIT); summarized in docs/key_sounds.md:
--   version 2: docs/soundpack-config-v2.md, src/state/soundpack.rs, src/utils/soundpack_validator.rs; playback: src/libs/audio/key_playback.rs, soundpack_loader.rs
--   version 1: convert_v1_to_v2 in src/utils/config_converter.rs, as it isn't documented there
local json = require("web.json")
local key_places = require("key_sounds.key_places")

local M = {}

--: local Json = json.Json
--: AudioSegment = {
--:   segment_start_ms = Number,
--:   segment_end_ms = Optional(Number),
--: }
--: SoundVariant = {
--:   press_segment = Optional(AudioSegment),
--:   release_segment = Optional(AudioSegment),
--: }
--: KeySound = {
--:   audio_path = String,
--:   sound_variants = List(SoundVariant),
--: }
--: KeySoundPack = {
--:   format_version = Number,
--:   pack_title = Optional(String),
--:   pack_author = Optional(String),
--:   pack_description = Optional(String),
--:   pack_version = Optional(String),
--:   icon_path = Optional(String),
--:   recommended_volume = Number,
--:   has_random_pitch = Boolean,
--:   key_sounds_by_code = Map(String, KeySound),
--:   pack_error_messages = List(String),
--:   audio_path_for_unlisted_keys = Optional(String),
--: }
-- All keys with the same error, by their names in config.json.
--: KeysWithError = {
--:   key_error_message = String,
--:   affected_key_names = List(String),
--: }

-- The value of MAX_CONFIG_BYTES in soundpack_validator.rs.
M.MAX_CONFIG_BYTES = 2 ^ 20
local MAX_DESCRIPTION_BYTES, MAX_LINE_BYTES, MAX_VARIANTS, MAX_LISTED_KEYS = 300, 50, 32, 4
local WHOLE_FILE = { segment_start_ms = 0, segment_end_ms = nil } --: is(WHOLE_FILE, AudioSegment)
local WHOLE_FILE_VARIANT = { press_segment = WHOLE_FILE, release_segment = nil } --: is(WHOLE_FILE_VARIANT, SoundVariant)

local function fields_from_json(json_value)
	--: is(json_value, Optional(Json))
	--: returns(Optional(Map(String, Json)))
	return type(json_value) == "table" and json_value.discriminator == "object" and json_value.fields or nil
end
local function items_from_json(json_value)
	--: is(json_value, Optional(Json))
	--: returns(Optional(List(Json)))
	return type(json_value) == "table" and json_value.discriminator == "list" and json_value.items or nil
end
local function line_from_json(json_value, max_bytes)
	--: is(json_value, Optional(Json)); is(max_bytes, Number)
	--: returns(Optional(String))
	if type(json_value) ~= "string" then return nil end
	local line = json_value:gsub("%c+", " "):match("^%s*(.-)%s*$") or ""
	if line == "" then return nil end
	if #line <= max_bytes then return line end
	-- Don't split a UTF-8 character: its continuation bytes are 0x80 to 0xBF.
	local end_position = max_bytes
	while end_position > 0 and line:find("^[\128-\191]", end_position + 1) do end_position = end_position - 1 end
	return line:sub(1, end_position) .. "…"
end
local function path_from_json(json_value)
	--: is(json_value, Optional(Json))
	--: returns(Optional(String))
	return type(json_value) == "string" and json_value:find("%S") and json_value or nil
end

function M.split_relative_path(path)
	--: is(path, String)
	--: returns(Optional(List(String)))
	local names = {} --: is(names, List(String))
	if path:find("^/") or path:find("[%z\\]") or path:find("^%a:") then return nil end
	for name in path:gmatch("[^/]+") do
		if name == ".." then return nil end
		if name ~= "." then names[#names + 1] = name end
	end
	return names[1] and names or nil
end

-- The combination of these field names identifies both formats: no other kind of config.json is known to contain it.
function M.may_be_pack(config_text)
	--: is(config_text, String)
	--: returns(Boolean)
	if #config_text > M.MAX_CONFIG_BYTES then return false end
	local function has_field(field_name)
		--: is(field_name, String)
		--: returns(Boolean)
		return config_text:find('"' .. field_name .. '"', 1, true) ~= nil
	end
	return has_field("defines") and (has_field("sound") or has_field("key_define_type")) or (has_field("definitions") or has_field("defs")) and (has_field("timing") or has_field("definition_method"))
end

function M.read(config_text)
	--: is(config_text, String)
	--: returns(Optional(KeySoundPack), Optional(String))
	if not M.may_be_pack(config_text) then return nil end
	if not json.is_utf8(config_text) then return nil, "config.json isn't UTF-8" end
	local config, error_message = json.parse(config_text)
	if config == nil then return nil, "config.json can't be parsed: " .. (error_message or "invalid JSON") end
	local fields = fields_from_json(config)
	if not fields then return nil end
	local defines, definitions = fields_from_json(fields.defines), fields_from_json(fields.definitions or fields.defs)
	local config_version = tonumber(type(fields.config_version) == "string" and fields.config_version:match("^%s*%+?(%d+)%s*$") or type(fields.config_version) == "number" and fields.config_version or nil)
	if config_version and config_version > 2 then return nil, "unsupported format " .. config_version .. " (supported: 1 and 2)" end
	local is_version_1 = defines ~= nil and config_version ~= 2 and definitions == nil
	if not is_version_1 and not definitions then return nil end

	local error_messages, keys_by_error, errors_in_order = {}, {}, {} --: is(error_messages, List(String)); is(keys_by_error, Map(String, KeysWithError)); is(errors_in_order, List(KeysWithError))
	-- Keys with the same error are combined into one message.
	local function add_key_error(key_name, key_error_message)
		--: is(key_name, String); is(key_error_message, String)
		--: returns()
		local keys_with_error = keys_by_error[key_error_message]
		local key_names = keys_with_error and keys_with_error.affected_key_names or {} --: is(key_names, List(String))
		key_names[#key_names + 1] = line_from_json(key_name, MAX_LINE_BYTES) or "?"
		if keys_with_error then return end
		local new_keys_with_error = { key_error_message = key_error_message, affected_key_names = key_names } --: is(new_keys_with_error, KeysWithError)
		keys_by_error[key_error_message], errors_in_order[#errors_in_order + 1] = new_keys_with_error, new_keys_with_error
	end
	local key_sounds = {} --: is(key_sounds, Map(String, KeySound))
	local default_audio_path = path_from_json(is_version_1 and fields.sound or fields.audio_file)
	local key_names = {} --: is(key_names, List(String))
	for key_name in pairs(is_version_1 and defines or definitions or {}) do key_names[#key_names + 1] = key_name end
	table.sort(key_names)

	local function segment_from_json(json_value, is_start_and_length)
		--: is(json_value, Json); is(is_start_and_length, Boolean)
		--: returns(Optional(AudioSegment))
		local pair = items_from_json(json_value)
		local start_ms, second_number = pair and pair[1], pair and pair[2]
		if not pair or #pair < 2 or not is_start_and_length and #pair > 2 or type(start_ms) ~= "number" or type(second_number) ~= "number" then return nil end
		local end_ms = is_start_and_length and start_ms + second_number or second_number
		if start_ms < 0 or end_ms <= start_ms then return nil end
		return { segment_start_ms = start_ms, segment_end_ms = end_ms }
	end
	local function is_usable(key_name, path)
		--: is(key_name, String); is(path, Optional(String))
		--: returns(Boolean)
		if not path then add_key_error(key_name, "no audio file") elseif not M.split_relative_path(path) then add_key_error(key_name, "audio path outside the sound pack") else return true end
		return false
	end

	if is_version_1 then
		local is_multi = fields.key_define_type == "multi"
		-- Lower codes first: the number pad has additional, higher codes for the same keys when Num Lock is off, and the first definition of a key is used.
		table.sort(key_names, function(first_name, second_name)
			local first_code, second_code = tonumber(first_name) or 0, tonumber(second_name) or 0
			if first_code ~= second_code then return first_code < second_code end
			return #first_name < #second_name
		end)
		for _, key_name in ipairs(key_names) do
			local definition = defines and defines[key_name]
			local iohook_code = key_name:find("^%d+$") and tonumber(key_name) or nil
			local key = iohook_code and key_places.by_iohook_code[iohook_code]
			-- A leading zero marks the sound for releasing the key.
			local is_release = #key_name > 1 and key_name:sub(1, 1) == "0"
			local is_silent = definition == nil or definition == "" or definition == "null" or type(definition) == "table" and definition.discriminator == "null"
			if is_silent then continue end
			if not key then
				add_key_error(key_name, "unknown key code")
				continue
			end
			local w3c_code = key.w3c_code
			local existing_sound = key_sounds[w3c_code]
			local audio_path = is_multi and path_from_json(definition) or not is_multi and default_audio_path or nil
			local segment = is_multi and WHOLE_FILE or not is_multi and definition ~= nil and segment_from_json(definition, true) or nil
			if not segment then add_key_error(key_name, "invalid timing: expected start and length")
			elseif is_usable(key_name, audio_path) and audio_path then
				if is_release and is_multi then
					local variant = existing_sound and existing_sound.sound_variants[1]
					if variant and existing_sound and existing_sound.audio_path == audio_path then variant.release_segment = segment elseif not existing_sound then key_sounds[w3c_code] = { audio_path = audio_path, sound_variants = { { press_segment = nil, release_segment = segment } } } else add_key_error(key_name, "release sound is in a different file, which isn't supported") end
				elseif not existing_sound then key_sounds[w3c_code] = { audio_path = audio_path, sound_variants = { { press_segment = segment, release_segment = nil } } } end
			end
		end
	else
		local is_multi = fields.definition_method == "multi"
		local method = line_from_json(fields.definition_method, MAX_LINE_BYTES)
		if not is_multi and fields.definition_method ~= "single" then error_messages[#error_messages + 1] = method and "Unknown definition_method “" .. method .. "”: read as “single”." or "No definition_method: read as “single”." end
		local function variant_from_json(json_value)
			--: is(json_value, Optional(Json))
			--: returns(Optional(SoundVariant))
			local segments = items_from_json(json_value)
			if not segments or #segments < 1 or #segments > 2 then return nil end
			local first_segment, second_segment = segments[1], segments[2]
			local press_segment, release_segment = first_segment and segment_from_json(first_segment, false), second_segment and segment_from_json(second_segment, false) or nil
			if not press_segment or second_segment and not release_segment then return nil end
			return { press_segment = press_segment, release_segment = release_segment }
		end
		for _, w3c_code in ipairs(key_names) do
			local definition = definitions and definitions[w3c_code]
			local definition_fields = fields_from_json(definition)
			local key = key_places.by_w3c_code[w3c_code]
			if not key then
				add_key_error(w3c_code, "unknown key name")
				continue
			end
			-- The validator in Mechvibes also accepts the timing directly, without an object.
			local timing = definition_fields and definition_fields.timing or not definition_fields and definition or nil
			local audio_path = is_multi and definition_fields and path_from_json(definition_fields.audio_file) or default_audio_path
			local segments, base_variant = items_from_json(timing), variant_from_json(timing)
			local is_whole_file = is_multi and definition_fields ~= nil and (definition_fields.timing == nil or segments ~= nil and #segments == 0)
			if is_whole_file then base_variant = WHOLE_FILE_VARIANT end
			if not base_variant then
				add_key_error(w3c_code, segments and #segments > 2 and "more than 2 timing segments, which Mechvibes doesn't play" or "invalid timing: expected [start, end] pairs")
			elseif is_usable(w3c_code, audio_path) and audio_path then
				local sound_variants = { base_variant } --: is(sound_variants, List(SoundVariant))
				local variants = not is_multi and w3c_code:sub(1, 5) ~= "Mouse" and definition_fields and items_from_json(definition_fields.variants) or {}
				for i, variant_json in ipairs(variants) do
					local variant_fields = fields_from_json(variant_json)
					local additional_variant = variant_fields and variant_from_json(variant_fields.timing)
					if #sound_variants >= MAX_VARIANTS then
						add_key_error(w3c_code, "only the first " .. MAX_VARIANTS .. " variants are used")
						break
					end
					if additional_variant then sound_variants[#sound_variants + 1] = additional_variant else add_key_error(w3c_code, "variant with invalid timing") end
					if i > 10 * MAX_VARIANTS then break end
				end
				key_sounds[w3c_code] = { audio_path = audio_path, sound_variants = sound_variants }
			end
		end
	end

	for _, keys_with_error in ipairs(errors_in_order) do
		-- A key can have the same error several times.
		local listed_names, seen, count = {}, {}, 0 --: is(listed_names, List(String)); is(seen, Set(String))
		for _, key_name in ipairs(keys_with_error.affected_key_names) do
			if not seen[key_name] then
				seen[key_name], count = true, count + 1
				if count <= MAX_LISTED_KEYS then listed_names[#listed_names + 1] = key_name end
			end
		end
		error_messages[#error_messages + 1] = table.concat(listed_names, ", ") .. (count > MAX_LISTED_KEYS and " and " .. count - MAX_LISTED_KEYS .. " more" or "") .. ": " .. keys_with_error.key_error_message .. "."
	end
	if #key_names == 0 then error_messages[#error_messages + 1] = "No key sounds." end
	local title = line_from_json(fields.name, MAX_LINE_BYTES)
	if not title then error_messages[#error_messages + 1] = "The pack has no name, which Mechvibes requires." end
	local options = fields_from_json(fields.options) or {} --: is(options, Map(String, Json))
	local volume_json = options.recommended_volume
	local pack = { format_version = is_version_1 and 1 or 2, pack_title = title, pack_author = line_from_json(fields.author, MAX_LINE_BYTES) or line_from_json(fields.m_author, MAX_LINE_BYTES), pack_description = line_from_json(fields.description, MAX_DESCRIPTION_BYTES), pack_version = line_from_json(fields.version, MAX_LINE_BYTES), icon_path = path_from_json(fields.icon),
		recommended_volume = type(volume_json) == "number" and math.max(0, math.min(2, volume_json)) or 1, has_random_pitch = options.random_pitch == true, key_sounds_by_code = key_sounds, pack_error_messages = error_messages,
		audio_path_for_unlisted_keys = is_version_1 and fields.key_define_type == "multi" and default_audio_path and M.split_relative_path(default_audio_path) and default_audio_path or nil } --: is(pack, KeySoundPack)
	return pack
end

return M
