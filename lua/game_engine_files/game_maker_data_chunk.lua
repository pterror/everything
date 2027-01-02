-- Reads a chunk of a data file of GameMaker (data.win) by its layout (game_engine_files.game_maker_data_layouts).
--
-- The data file doesn't say reliably which version made it, so this tries the layouts of the versions that are possible, and takes one only if it explains all
-- of the chunk: each byte is read once, or is zero and only fills up to an aligned address; all addresses are in the chunk or are those of strings; and booleans are 0 or 1.
-- So a chunk in an unknown layout is an error, instead of wrong values.
local layouts = require("game_engine_files.game_maker_data_layouts")
local json = require("web.json")
local little_endian_numbers = require("game_engine_files.little_endian_numbers")
local memories = require("bind.memory")
local results = require("results")

local byte, min, max = string.byte, math.min, math.max

-- Large games have a few million values in their largest chunk.
local MAX_VALUES_PER_CHUNK = 2 ^ 22
-- With all layouts that are tried, for malicious files.
local MAX_TRIED_VALUES_PER_CHUNK = 2 ^ 24
-- Tracks in sequences and nodes in user interfaces contain others.
local MAX_LAYOUT_DEPTH = 200
local COVERAGE_BLOCK_BYTES = 2 ^ 16
local OTHER_LAYOUT = "the chunk has an unknown layout"

local BYTE_COUNT_BY_ENCODING = { u8 = 1, u16 = 2, i16 = 2, u32 = 4, i32 = 4, u64 = 8, i64 = 8, f32 = 4, boolean = 4 } --: is(BYTE_COUNT_BY_ENCODING, Map(String, Number))

local function decode_finite_float32(bytes, byte_index)
	--: is(bytes, String); is(byte_index, Number)
	--: returns(json.Json)
	local value = little_endian_numbers.decode_little_endian_float32(bytes, byte_index)
	if value ~= value then return "NaN" end
	if value == math.huge then return "Infinity" end
	return value == -math.huge and "-Infinity" or value
end

local function range_value(start_byte, byte_count)
	--: is(start_byte, Number); is(byte_count, Number)
	--: returns(json.JsonObject)
	return { discriminator = "object", fields = { range_start_byte = start_byte, range_byte_count = byte_count } }
end

local function is_empty_value(value)
	--: is(value, Optional(json.Json))
	--: returns(Boolean)
	if value == nil then return true end
	if type(value) ~= "table" then return false end
	if value.discriminator == "object" then return value.fields.range_byte_count == 0 or next(value.fields) == nil end
	return value.discriminator == "null" or value.discriminator == "list" and #value.items == 0
end
-- An absent field is the same as an empty one, as both say that the game has nothing there.
local function is_same_value(first, second)
	--: is(first, Optional(json.Json)); is(second, Optional(json.Json))
	--: returns(Boolean)
	if is_empty_value(first) or is_empty_value(second) then return is_empty_value(first) and is_empty_value(second) end
	if type(first) ~= "table" or type(second) ~= "table" then return first == second end
	if first.discriminator == "list" and second.discriminator == "list" then
		if #first.items ~= #second.items then return false end
		for index, item in ipairs(first.items) do
			if not is_same_value(item, second.items[index]) then return false end
		end
		return true
	elseif first.discriminator == "object" and second.discriminator == "object" then
		for name, field_value in pairs(first.fields) do
			if not is_same_value(field_value, second.fields[name]) then return false end
		end
		for name, field_value in pairs(second.fields) do
			if first.fields[name] == nil and not is_empty_value(field_value) then return false end
		end
		return true
	else return false end
end

-- Returns whether zeros up to this address can be there to align what follows.
local LARGEST_ALIGNMENT_BYTES = 128
local function is_alignment_padding(start_byte, end_byte)
	--: is(start_byte, Number); is(end_byte, Number)
	--: returns(Boolean)
	local alignment = 4
	while alignment <= LARGEST_ALIGNMENT_BYTES do
		if end_byte % alignment == 0 and end_byte - start_byte < alignment then return true end
		alignment = alignment * 2
	end
	return false
end

return function(memory)
	--: is(memory, memories.Memory)
	--: returns(layouts.ReadDataChunkWithLayout)

	return function(source, chunk_layout, pause)
		--: is(source, layouts.DataChunkSource); is(chunk_layout, layouts.ChunkLayout); is(pause, Function({}, {}))
		--: returns(Optional(layouts.ReadDataChunk), String)
		local chunk, chunk_start = source.loaded_chunk_bytes, source.first_chunk_byte_offset
		local loaded_end, chunk_end = chunk_start + #chunk, chunk_start + source.full_chunk_byte_count
		if #chunk == 0 then return { chunk_value = { discriminator = "null" }, chunk_data_losses = {}, read_layout_version_number = source.minimum_version_number, is_read_as_long_term_support = false }, "" end
		-- 1 for each byte that was read.
		local coverage = memory.Bytes(#chunk)
		local tried_value_count, reason = 0, OTHER_LAYOUT

		-- nil if the chunk doesn't have the layout of this context.
		local function try_layout(context)
			--: is(context, layouts.DataLayoutContext)
			--: returns(Optional(layouts.ReadDataChunk))
			coverage:fill(0, #chunk, 0)
			-- Once the layout has failed, nothing more is read: numbers are 0, and nothing is moved or marked.
			local has_data_layout_failed = false
			local position, run_start, value_count, item_end, highest_read_end, depth = chunk_start, chunk_start, 0, chunk_end, chunk_start, 0
			local stated_byte_count_by_range = {} --: is(stated_byte_count_by_range, Map(json.JsonObject, Number))
			local first_following_byte, following_data_ranges = nil, {} --: is(first_following_byte, Optional(Number)); is(following_data_ranges, List(json.JsonObject))
			local shared_ranges, unread_ranges, data_losses = {}, {}, {} --: is(shared_ranges, List({ Number, Number })); is(unread_ranges, List({ Number, Number })); is(data_losses, List(results.DataLoss))
			local unread_item_count_by_description = {} --: is(unread_item_count_by_description, Map(String, Number))

			local function fail_as_other_layout()
				--: returns()
				has_data_layout_failed = true
			end
			local function check_loaded(end_byte)
				--: is(end_byte, Number)
				--: returns()
				-- Only the first failure of a layout gives the reason.
				if end_byte > chunk_end then fail_as_other_layout() end
				if not has_data_layout_failed and end_byte > loaded_end then
					reason = "its tables are too large"
					fail_as_other_layout()
				end
			end
			local function mark_as_read(start_byte, end_byte)
				--: is(start_byte, Number); is(end_byte, Number)
				--: returns()
				if has_data_layout_failed or end_byte <= start_byte then return end
				if coverage:text(start_byte - chunk_start, end_byte - start_byte):find("\1", 1, true) then
					fail_as_other_layout()
					return
				end
				coverage:fill(start_byte - chunk_start, end_byte - start_byte, 1)
				highest_read_end = max(highest_read_end, end_byte)
			end
			local function move_to(new_position)
				--: is(new_position, Number)
				--: returns()
				mark_as_read(run_start, position)
				if new_position < chunk_start or new_position > chunk_end then fail_as_other_layout() end
				if has_data_layout_failed then return end
				position, run_start = new_position, new_position
			end
			local function decode_number(number_encoding)
				--: is(number_encoding, layouts.DataNumberEncoding)
				--: returns(json.Json)
				check_loaded(position + (BYTE_COUNT_BY_ENCODING[number_encoding] or 0))
				if has_data_layout_failed then return 0 end
				local b0, b1, b2, b3 = byte(chunk, position - chunk_start + 1, position - chunk_start + 4)
				if number_encoding == "u8" then return b0 or 0 end
				local low_half = (b0 or 0) + (b1 or 0) * 256
				if number_encoding == "u16" then return low_half end
				if number_encoding == "i16" then return low_half < 32768 and low_half or low_half - 65536 end
				if number_encoding == "f32" then return decode_finite_float32(chunk, position - chunk_start + 1) end
				local word = low_half + (b2 or 0) * 65536 + (b3 or 0) * 16777216
				if number_encoding == "u32" then return word end
				if number_encoding == "i32" then return word < 2 ^ 31 and word or word - 2 ^ 32 end
				if number_encoding == "boolean" then
					if word > 1 then fail_as_other_layout() end
					return word == 1
				end
				return little_endian_numbers.decode_little_endian_int64_digits(chunk, position - chunk_start + 1, number_encoding == "i64")
			end
			local function read_number_value(number_encoding)
				--: is(number_encoding, layouts.DataNumberEncoding)
				--: returns(json.Json)
				if has_data_layout_failed then return 0 end
				value_count, tried_value_count = value_count + 1, tried_value_count + 1
				if value_count > MAX_VALUES_PER_CHUNK or tried_value_count > MAX_TRIED_VALUES_PER_CHUNK then
					reason = "it has too many values"
					fail_as_other_layout()
					return 0
				end
				if value_count % 4096 == 0 then pause() end
				local value = decode_number(number_encoding)
				position = position + (BYTE_COUNT_BY_ENCODING[number_encoding] or 0)
				return value
			end
			local function read_data_number(number_encoding)
				--: is(number_encoding, layouts.DataNumberEncoding)
				--: returns(Number)
				local value = read_number_value(number_encoding)
				return type(value) == "number" and value or 0
			end
			local function check_count(count, minimum_item_bytes)
				--: is(count, Number); is(minimum_item_bytes, Number)
				--: returns(Boolean)
				if count < 0 or count * minimum_item_bytes > chunk_end - position then fail_as_other_layout() end
				return not has_data_layout_failed
			end
			local function count_expanded_values(expanded_value_count)
				--: is(expanded_value_count, Number)
				--: returns()
				if has_data_layout_failed then return end
				value_count, tried_value_count = value_count + expanded_value_count, tried_value_count + expanded_value_count
				if value_count > MAX_VALUES_PER_CHUNK or tried_value_count > MAX_TRIED_VALUES_PER_CHUNK then
					reason = "it has too many values"
					fail_as_other_layout()
				end
			end
			local cursor = {
				count_expanded_values = count_expanded_values, read_data_number = read_data_number, peek_data_number = function(number_encoding)
					local value = decode_number(number_encoding)
					return type(value) == "number" and value or 0
				end, get_read_position = function() return position end, align_read_position = function() move_to(position + -position % 4) end, claim_shared_bytes = function(start_byte, byte_count)
					if start_byte < chunk_start or start_byte + byte_count > chunk_end then fail_as_other_layout() end
					if has_data_layout_failed then return end
					shared_ranges[#shared_ranges + 1] = { start_byte, start_byte + byte_count }
				end, get_item_end = function() return item_end end, fail_as_other_layout = fail_as_other_layout, has_data_layout_failed = function() return has_data_layout_failed end,
			} --: is(cursor, layouts.DataChunkCursor)

			local read_value = nil --: is(read_value, Optional(Function({ layouts.DataLayout }, { json.Json })))
			local function read_nested_value(layout)
				--: is(layout, layouts.DataLayout)
				--: returns(json.Json)
				-- false is a value, so this can't be `read_value(layout) or null`.
				local value = { discriminator = "null" } --: is(value, json.Json)
				if depth >= MAX_LAYOUT_DEPTH then fail_as_other_layout() end
				if has_data_layout_failed then return value end
				depth = depth + 1
				if read_value then value = read_value(layout) end
				depth = depth - 1
				return value
			end
			read_value = function(layout)
				if layout.discriminator == "number" then return read_number_value(layout.number_encoding)
				elseif layout.discriminator == "text" then
					local address = read_data_number("u32")
					if address == 0 then return { discriminator = "null" } end
					local text = source.find_string_at_address(address)
					if not text then fail_as_other_layout() end
					return text or ""
				elseif layout.discriminator == "record" then
					local outer_fields = context.read_fields
					local field_order = {} --: is(field_order, List(String))
					context.read_fields = {}
					for _, field in ipairs(layout.record_layout_fields) do
						local find_is_present = field.find_is_present
						if not find_is_present or find_is_present(context) then
							local field_layout = field.field_layout
							if field_layout.discriminator == "padding to alignment" then move_to(position + -position % field_layout.alignment_bytes)
							else
								context.read_fields[field.layout_field_name] = read_nested_value(field_layout)
								field_order[#field_order + 1] = field.layout_field_name
							end
						end
					end
					local fields = context.read_fields
					context.read_fields = outer_fields
					return { discriminator = "object", fields = fields, field_order = field_order }
				elseif layout.discriminator == "list" then
					local count, items = read_data_number(layout.has_16_bit_count and "u16" or "u32"), {} --: is(items, List(json.Json))
					if check_count(count, 4) then
						for index = 1, count do items[index] = read_nested_value(layout.list_item_layout) end
					end
					return { discriminator = "list", items = items }
				elseif layout.discriminator == "pointer list" then
					local count, addresses, items = read_data_number("u32"), {}, {} --: is(addresses, List(Number)); is(items, List(json.Json))
					if not check_count(count, 4) then return { discriminator = "list", items = items } end
					for index = 1, count do addresses[index] = read_data_number("u32") end
					local outer_item_end, next_address = item_end, item_end
					local item_ends = {} --: is(item_ends, Map(Number, Number))
					for index = count, 1, -1 do
						item_ends[index] = next_address
						local address = addresses[index] or 0
						if address ~= 0 then next_address = address end
					end
					for index, address in ipairs(addresses) do
						if address == 0 then items[index] = { discriminator = "null" }
						else
							move_to(address)
							item_end = item_ends[index] or outer_item_end
							items[index] = read_nested_value(layout.pointed_item_layout)
						end
					end
					item_end = outer_item_end
					-- What follows the list in the chunk also follows what its items point to.
					if next_address ~= outer_item_end then
						move_to(position)
						move_to(highest_read_end)
					end
					return { discriminator = "list", items = items }
				elseif layout.discriminator == "pointer" then
					local address, return_position = read_data_number("u32"), position
					if address == 0 then return { discriminator = "null" } end
					move_to(address)
					local value = read_nested_value(layout.pointer_target_layout)
					move_to(return_position)
					return value
				elseif layout.discriminator == "repeated" then
					local count, items = layout.find_repetition_count(context, cursor), {} --: is(items, List(json.Json))
					if check_count(count, 4) then
						for index = 1, count do items[index] = read_nested_value(layout.repeated_layout) end
					end
					return { discriminator = "list", items = items }
				elseif layout.discriminator == "byte range" then
					local byte_count, start_byte = layout.find_range_byte_count(context), position
					if not check_count(byte_count, 1) then return range_value(start_byte, 0) end
					check_loaded(position + byte_count)
					position = position + byte_count
					return range_value(start_byte, byte_count)
				elseif layout.discriminator == "choice" then
					local chosen_layout = layout.choose_layout(context, cursor)
					if not chosen_layout then
						fail_as_other_layout()
						return 0
					end
					return read_nested_value(chosen_layout)
				elseif layout.discriminator == "unread" then
					if item_end < position then fail_as_other_layout() end
					unread_ranges[#unread_ranges + 1] = { position, item_end }
					unread_item_count_by_description[layout.unread_data_description] = (unread_item_count_by_description[layout.unread_data_description] or 0) + 1
					return range_value(position, item_end - position)
				elseif layout.discriminator == "texture item address" then
					local address = read_data_number("u32")
					if address == 0 then return { discriminator = "null" } end
					local item_index = source.find_texture_item_index(address)
					if not item_index then fail_as_other_layout() end
					return item_index or 0
				elseif layout.discriminator == "code address" then return read_number_value("i32")
				elseif layout.discriminator == "data address" then return read_number_value("u32")
				elseif layout.discriminator == "padding to alignment" then
					move_to(position + -position % layout.alignment_bytes)
					return { discriminator = "null" }
				elseif layout.discriminator == "obfuscated text" then
					local byte_count, start_byte = context.read_fields[layout.text_byte_count_field_name], position
					if type(byte_count) ~= "number" then fail_as_other_layout() end
					local count = type(byte_count) == "number" and byte_count or 0
					if not check_count(count, 1) then return "" end
					check_loaded(position + count)
					position = position + count
					return layouts.decode_obfuscated_text(chunk:sub(start_byte - chunk_start + 1, position - chunk_start))
				elseif layout.discriminator == "address of following data" then
					local address = read_data_number("u32")
					if address == 0 then return { discriminator = "null" } end
					if address < chunk_start or address >= chunk_end then fail_as_other_layout() end
					first_following_byte = min(first_following_byte or address, address)
					local following_range, stated_byte_count = range_value(address, 0), context.read_fields[layout.following_data_byte_count_field_name]
					following_data_ranges[#following_data_ranges + 1] = following_range
					if type(stated_byte_count) == "number" then stated_byte_count_by_range[following_range] = stated_byte_count end
					return following_range
				else return layout.read_special_value(context, cursor) end
			end

			local chunk_value = read_nested_value(chunk_layout.chunk_root_layout)
			move_to(position)
			if has_data_layout_failed then return nil end
			-- The contents of files follow each other without their sizes.
			local starts = {} --: is(starts, List(Number))
			for index, following_range in ipairs(following_data_ranges) do
				local start_byte = following_range.fields.range_start_byte
				starts[index] = type(start_byte) == "number" and start_byte or 0
			end
			table.sort(starts)
			local end_by_start, following_end = {}, chunk_end --: is(end_by_start, Map(Number, Number))
			for index = #starts, 1, -1 do
				local start_byte = starts[index] or 0
				if start_byte ~= starts[index + 1] then
					end_by_start[start_byte] = following_end
					following_end = start_byte
				end
			end
			for _, following_range in ipairs(following_data_ranges) do
				local start_byte = following_range.fields.range_start_byte
				if type(start_byte) == "number" then
					-- Without a stated size, the range includes the zeros up to the next one.
					local available_byte_count = (end_by_start[start_byte] or start_byte) - start_byte
					following_range.fields.range_byte_count = min(stated_byte_count_by_range[following_range] or available_byte_count, available_byte_count)
				end
			end

			-- Several functions can be parts of the same instructions. Merged, each byte is only visited once.
			table.sort(shared_ranges, function(first_range, second_range) return first_range[1] < second_range[1] end)
			local merged_end = 0
			for index, shared_range in ipairs(shared_ranges) do
				if index % 1024 == 0 then pause() end
				-- A function begins inside of the script, so the script's range has all of it.
				if shared_range[1] >= merged_end then mark_as_read(shared_range[1], shared_range[2])
				elseif shared_range[2] > merged_end then mark_as_read(merged_end, shared_range[2]) end
				merged_end = max(merged_end, shared_range[2])
			end
			if has_data_layout_failed then return nil end
			for _, unread_range in ipairs(unread_ranges) do
				local start_byte, end_byte = unread_range[1], min(unread_range[2], loaded_end)
				if end_byte > start_byte then coverage:fill(start_byte - chunk_start, end_byte - start_byte, 1) end
			end
			-- What nothing has read has to be zeros for alignment.
			local covered_end = first_following_byte or chunk_end
			if covered_end > loaded_end then
				reason = "its tables are too large"
				return nil
			end
			if first_following_byte and highest_read_end > first_following_byte then return nil end
			local gap_start = nil --: is(gap_start, Optional(Number))
			local block_start = chunk_start
			while block_start < covered_end do
				pause()
				local block_end = min(block_start + COVERAGE_BLOCK_BYTES, covered_end)
				local block_coverage, block_position = coverage:text(block_start - chunk_start, block_end - block_start), 1
				while block_position <= #block_coverage do
					if gap_start then
						local read_position = block_coverage:find("\1", block_position, true)
						if not read_position then break end
						local gap_end = block_start + read_position - 1
						if not is_alignment_padding(gap_start, gap_end) then return nil end
						gap_start, block_position = nil, read_position
					else
						local unread_position = block_coverage:find("\0", block_position, true)
						if not unread_position then break end
						gap_start, block_position = block_start + unread_position - 1, unread_position
					end
				end
				if gap_start and block_end - gap_start >= LARGEST_ALIGNMENT_BYTES then return nil end
				-- The unread bytes of this block have to be zero.
				local unread_from = block_coverage:find("\0", 1, true)
				while unread_from do
					local unread_to = (block_coverage:find("\1", unread_from, true) or #block_coverage + 1) - 1
					local block_offset = block_start - chunk_start
					if chunk:sub(block_offset + unread_from, block_offset + unread_to):find("[^%z]") then return nil end
					unread_from = block_coverage:find("\0", unread_to + 1, true)
				end
				block_start = block_end
			end
			if gap_start and not is_alignment_padding(gap_start, covered_end) then return nil end

			local descriptions = {} --: is(descriptions, List(String))
			for description in pairs(unread_item_count_by_description) do descriptions[#descriptions + 1] = description end
			table.sort(descriptions)
			for _, description in ipairs(descriptions) do
				data_losses[#data_losses + 1] = { lost_item_description = ("contents of %.0f items in the chunk"):format(unread_item_count_by_description[description] or 0), reason = "reading " .. description .. " isn't supported" }
			end
			return { chunk_value = chunk_value, chunk_data_losses = data_losses, read_layout_version_number = context.layout_version_number, is_read_as_long_term_support = context.is_long_term_support }
		end

		local first_version_2_number, last_shared_version_number = layouts.create_version_number(2), layouts.create_version_number(2023, 1)
		local version_numbers = { source.minimum_version_number } --: is(version_numbers, List(Number))
		for _, version_number in ipairs(chunk_layout.layout_version_candidates) do
			-- Versions before 2 write their number correctly.
			if version_number > source.minimum_version_number and source.minimum_version_number >= first_version_2_number then version_numbers[#version_numbers + 1] = version_number end
		end
		local first_older_version_index = #version_numbers + 1
		local oldest_version_number = min(source.minimum_version_number, first_version_2_number)
		for index = #chunk_layout.layout_version_candidates, 1, -1 do
			local version_number = chunk_layout.layout_version_candidates[index] or 0
			if version_number < source.minimum_version_number and version_number > oldest_version_number then version_numbers[#version_numbers + 1] = version_number end
		end
		if oldest_version_number < source.minimum_version_number then version_numbers[#version_numbers + 1] = oldest_version_number end
		local read_chunk, is_ambiguous = nil, false --: is(read_chunk, Optional(layouts.ReadDataChunk))
		for version_index, version_number in ipairs(version_numbers) do
			if read_chunk and version_index >= first_older_version_index then break end
			for _, is_long_term_support in ipairs({ false, true }) do
				-- Of the versions since 2023.2, only the one with long-term support lacks the chunk for particles.
				if is_long_term_support and source.can_be_long_term_support and version_number >= last_shared_version_number or not is_long_term_support and (not source.can_be_long_term_support or version_number <= last_shared_version_number) then
					local result = try_layout({ layout_version_number = version_number, is_long_term_support = is_long_term_support, code_format_version = source.source_code_format_version, engine_build_number = source.source_engine_build_number, read_fields = {} })
					if result then
						if not read_chunk then read_chunk = result elseif not is_ambiguous then is_ambiguous = not is_same_value(read_chunk.chunk_value, result.chunk_value) end
					elseif reason ~= OTHER_LAYOUT and not read_chunk then return nil, reason end
				end
			end
		end
		if read_chunk and is_ambiguous then
			read_chunk.chunk_data_losses[#read_chunk.chunk_data_losses + 1] = { lost_item_description = "certainty of the values in the chunk", reason = "they fit to several versions of GameMaker, which have different values in the same places" }
		end
		return read_chunk, read_chunk and "" or reason
	end
end
