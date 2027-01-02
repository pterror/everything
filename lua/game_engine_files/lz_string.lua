-- The compression of lz-string (https://github.com/pieroxy/lz-string, version 1.4.4) in its Base64 form, which RPG Maker MV uses for saves. It compresses the
-- UTF-16 code units of a JavaScript string. Here these strings are UTF-8, in which a surrogate without its other half is encoded like other code points.
local bit = require("bit")
local compression_codecs = require("game_engine_files.compression_codecs")
local memories = require("bind.memory")

local band, floor = bit.band, math.floor

local BASE64_CHARACTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local BITS_PER_CHARACTER = 6
-- The codes that aren't entries of the dictionary.
local NEW_8_BIT_UNIT_CODE, NEW_16_BIT_UNIT_CODE, END_CODE, FIRST_ENTRY_CODE = 0, 1, 2, 3
local STEPS_PER_PAUSE = 4096

return function(memory)
	--: is(memory, memories.Memory)
	--: returns(compression_codecs.LzStringBase64Codec)
	local value_by_character = memory.Int32s(256)
	for byte = 0, 255 do value_by_character:set(byte, -1) end
	for value = 0, 63 do value_by_character:set(BASE64_CHARACTERS:byte(value + 1) or 0, value) end

	-- units: The first unit_count UTF-16 code units.
	local function utf8_from_units(units, unit_count, pause)
		--: is(units, memories.UInt16s); is(unit_count, Number); is(pause, Function({}, {}))
		--: returns(String)
		local bytes, byte_count, index = memory.Bytes(3 * unit_count), 0, 0
		while index < unit_count do
			local unit = units:get(index)
			index = index + 1
			if unit < 0x80 then
				bytes:set(byte_count, unit)
				byte_count = byte_count + 1
			elseif unit < 0x800 then
				bytes:set(byte_count, 0xC0 + floor(unit / 64))
				bytes:set(byte_count + 1, 0x80 + unit % 64)
				byte_count = byte_count + 2
			else
				local next_unit = index < unit_count and units:get(index) or 0
				if unit >= 0xD800 and unit < 0xDC00 and next_unit >= 0xDC00 and next_unit < 0xE000 then
					index = index + 1
					local code_point = 0x10000 + (unit - 0xD800) * 1024 + next_unit - 0xDC00
					bytes:set(byte_count, 0xF0 + floor(code_point / 262144))
					bytes:set(byte_count + 1, 0x80 + floor(code_point / 4096) % 64)
					bytes:set(byte_count + 2, 0x80 + floor(code_point / 64) % 64)
					bytes:set(byte_count + 3, 0x80 + code_point % 64)
					byte_count = byte_count + 4
				else
					bytes:set(byte_count, 0xE0 + floor(unit / 4096))
					bytes:set(byte_count + 1, 0x80 + floor(unit / 64) % 64)
					bytes:set(byte_count + 2, 0x80 + unit % 64)
					byte_count = byte_count + 3
				end
			end
			if index % STEPS_PER_PAUSE < 2 then pause() end
		end
		return bytes:text(0, byte_count)
	end

	-- is_beginning: Return what there is at the end of the data, or when there are max_unit_count units.
	local function decompress(data, max_unit_count, is_beginning, pause)
		--: is(data, String); is(max_unit_count, Number); is(is_beginning, Boolean); is(pause, Function({}, {}))
		--: returns(String)
		local data_bytes, data_length = memory.view(data), #data
		while data_length > 0 and data_bytes:get(data_length - 1) == 61 do data_length = data_length - 1 end
		local character_index, remaining_bits, remaining_bit_count, is_at_end = 0, 0, 0, false
		-- The first bit is the lowest one of the result.
		local function read_bits(bit_count)
			--: is(bit_count, Number)
			--: returns(Number)
			local result, bit_value = 0, 1
			for _ = 1, bit_count do
				if remaining_bit_count == 0 then
					if character_index >= data_length then
						is_at_end = true
						return END_CODE
					end
					remaining_bits = value_by_character:get(data_bytes:get(character_index))
					if remaining_bits < 0 then error("it isn't Base64", 0) end
					character_index, remaining_bit_count = character_index + 1, BITS_PER_CHARACTER
				end
				remaining_bit_count = remaining_bit_count - 1
				if band(remaining_bits, 2 ^ remaining_bit_count) ~= 0 then result = result + bit_value end
				bit_value = bit_value * 2
			end
			return result
		end
		local units, unit_capacity, unit_count = memory.UInt16s(65536), 65536, 0
		-- Each entry of the dictionary is a part of the output: the one before, and the unit after it.
		local entry_starts, entry_lengths, entry_capacity, entry_count = memory.Int32s(65536), memory.Int32s(65536), 65536, FIRST_ENTRY_CODE
		local function add_entry(start, length)
			--: is(start, Number); is(length, Number)
			--: returns()
			if entry_count == entry_capacity then
				local new_starts, new_lengths = memory.Int32s(2 * entry_capacity), memory.Int32s(2 * entry_capacity)
				new_starts:copy(0, entry_starts, 0, entry_capacity)
				new_lengths:copy(0, entry_lengths, 0, entry_capacity)
				entry_starts, entry_lengths, entry_capacity = new_starts, new_lengths, 2 * entry_capacity
			end
			entry_starts:set(entry_count, start)
			entry_lengths:set(entry_count, length)
			entry_count = entry_count + 1
		end
		local function reserve_units(added_count)
			--: is(added_count, Number)
			--: returns()
			if unit_count + added_count <= unit_capacity then return end
			local new_capacity = math.max(2 * unit_capacity, unit_count + added_count)
			local new_units = memory.UInt16s(new_capacity)
			new_units:copy(0, units, 0, unit_count)
			units, unit_capacity = new_units, new_capacity
		end

		local previous_start, previous_length, code_bit_count, codes_until_wider = 0, 0, 2, 1
		local step_count, steps_until_pause = 0, STEPS_PER_PAUSE
		while true do
			local code = read_bits(code_bit_count)
			if code == END_CODE or is_at_end then
				if is_at_end and not is_beginning then error("the compressed data ends too early", 0) end
				break
			end
			local start, length = unit_count, 1
			local entries_before = entry_count
			if code == NEW_8_BIT_UNIT_CODE or code == NEW_16_BIT_UNIT_CODE then
				local unit = read_bits(code == NEW_8_BIT_UNIT_CODE and 8 or 16)
				if is_at_end then
					if not is_beginning then error("the compressed data ends too early", 0) end
					break
				end
				reserve_units(1)
				units:set(unit_count, unit)
				add_entry(unit_count, 1)
				if step_count > 0 then codes_until_wider = codes_until_wider - 1 end
				if step_count > 0 and codes_until_wider == 0 then
					codes_until_wider = 2 ^ code_bit_count
					code_bit_count = code_bit_count + 1
				end
				entries_before = entry_count
			elseif step_count == 0 then
				error("it isn't compressed with lz-string", 0)
			elseif code < entry_count then
				start, length = entry_starts:get(code), entry_lengths:get(code)
			elseif code == entry_count then
				-- The entry that this step adds: the previous one and its first unit.
				start, length = previous_start, previous_length + 1
			else
				error("the compressed data is damaged", 0)
			end
			if unit_count + length > max_unit_count then
				if is_beginning then break end
				error(("it decompresses to more than %.0f characters"):format(max_unit_count), 0)
			end
			if start < unit_count then
				reserve_units(length)
				-- From the first to the last, as the source can end where the copy begins.
				for offset = 0, length - 1 do units:set(unit_count + offset, units:get(start + offset)) end
			end
			if step_count > 0 then
				add_entry(previous_start, previous_length + 1)
				codes_until_wider = codes_until_wider - 1
			end
			previous_start, previous_length = unit_count, length
			unit_count = unit_count + length
			if step_count == 0 then
				code_bit_count, codes_until_wider = 3, 4
			elseif codes_until_wider == 0 then
				codes_until_wider = 2 ^ code_bit_count
				code_bit_count = code_bit_count + 1
			end
			if entries_before > 2 ^ 26 then error("the compressed data has too many parts", 0) end
			step_count, steps_until_pause = step_count + 1, steps_until_pause - 1 - length / 64
			if steps_until_pause <= 0 then
				steps_until_pause = STEPS_PER_PAUSE
				pause()
			end
		end
		return utf8_from_units(units, unit_count, pause)
	end

	-- Calls handle_unit with each UTF-16 code unit.
	local function for_each_unit(text, handle_unit)
		--: is(text, String); is(handle_unit, Function({ Number }, {}))
		--: returns()
		local bytes, byte_count, index = memory.view(text), #text, 0
		local function read_continuation(offset)
			--: is(offset, Number)
			--: returns(Number)
			return index + offset < byte_count and bytes:get(index + offset) % 64 or 0
		end
		while index < byte_count do
			local lead = bytes:get(index)
			if lead < 0x80 then
				handle_unit(lead)
				index = index + 1
			elseif lead < 0xE0 then
				handle_unit(lead % 32 * 64 + read_continuation(1))
				index = index + 2
			elseif lead < 0xF0 then
				handle_unit(lead % 16 * 4096 + read_continuation(1) * 64 + read_continuation(2))
				index = index + 3
			else
				local offset = lead % 8 * 262144 + read_continuation(1) * 4096 + read_continuation(2) * 64 + read_continuation(3) - 0x10000
				handle_unit(0xD800 + floor(offset / 1024))
				handle_unit(0xDC00 + offset % 1024)
				index = index + 4
			end
		end
	end

	return { decompress_lz_string_base64 = function(data, max_unit_count, pause) return decompress(data, max_unit_count, false, pause) end,
		decompress_lz_string_base64_beginning = function(data, unit_count) return decompress(data, unit_count, true, function() end) end,
		compress_lz_string_base64 = function(text, pause)
			local characters, character_count = memory.Bytes(4 * #text + 64), 0
			local pending_bits, pending_bit_count = 0, 0
			local function write_bits(value, bit_count)
				--: is(value, Number); is(bit_count, Number)
				--: returns()
				for _ = 1, bit_count do
					pending_bits, pending_bit_count = pending_bits * 2 + value % 2, pending_bit_count + 1
					value = floor(value / 2)
					if pending_bit_count == BITS_PER_CHARACTER then
						characters:set(character_count, BASE64_CHARACTERS:byte(pending_bits + 1) or 0)
						character_count, pending_bits, pending_bit_count = character_count + 1, 0, 0
					end
				end
			end
			-- code_by_unit: The entries with one unit. code_by_extension: Those with more, by the code of the entry without its last unit, times 65536, plus the last unit.
			-- is_unwritten: The units that haven't been written yet.
			local code_by_unit, code_by_extension, is_unwritten = {}, {}, {}
			--: is(code_by_unit, Map(Number, Number)); is(code_by_extension, Map(Number, Number)); is(is_unwritten, Map(Number, Boolean))
			local next_code, code_bit_count, codes_until_wider = FIRST_ENTRY_CODE, 2, 2
			-- The longest entry that the last units are. phrase_unit: Its unit, if it's only one.
			local phrase_code, phrase_unit = nil, nil --: is(phrase_code, Optional(Number)); is(phrase_unit, Optional(Number))
			local function count_code()
				--: returns()
				codes_until_wider = codes_until_wider - 1
				if codes_until_wider == 0 then
					codes_until_wider = 2 ^ code_bit_count
					code_bit_count = code_bit_count + 1
				end
			end
			local function write_phrase(written_code)
				--: is(written_code, Number)
				--: returns()
				local written_unit = phrase_unit
				if written_unit and is_unwritten[written_unit] then
					is_unwritten[written_unit] = nil
					write_bits(written_unit < 256 and NEW_8_BIT_UNIT_CODE or NEW_16_BIT_UNIT_CODE, code_bit_count)
					write_bits(written_unit, written_unit < 256 and 8 or 16)
					count_code()
				else
					write_bits(written_code, code_bit_count)
				end
				count_code()
			end
			local steps_until_pause = STEPS_PER_PAUSE
			for_each_unit(text, function(unit)
				local unit_code = code_by_unit[unit]
				if not unit_code then
					unit_code, next_code = next_code, next_code + 1
					code_by_unit[unit], is_unwritten[unit] = unit_code, true
				end
				local extension = phrase_code and phrase_code * 65536 + unit
				local extended_code = extension and code_by_extension[extension]
				if extended_code then
					phrase_code, phrase_unit = extended_code, nil
				else
					if phrase_code and extension then
						write_phrase(phrase_code)
						code_by_extension[extension], next_code = next_code, next_code + 1
					end
					phrase_code, phrase_unit = unit_code, unit
				end
				steps_until_pause = steps_until_pause - 1
				if steps_until_pause == 0 then
					steps_until_pause = STEPS_PER_PAUSE
					pause()
				end
			end)
			if phrase_code then write_phrase(phrase_code) end
			write_bits(END_CODE, code_bit_count)
			-- The last character always has at least one bit of padding.
			write_bits(0, BITS_PER_CHARACTER - pending_bit_count)
			return characters:text(0, character_count) .. ("="):rep(-character_count % 4)
		end }
end
