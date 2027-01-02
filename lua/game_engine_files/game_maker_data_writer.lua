-- Writes the data files of games made with GameMaker, by the layouts that they are read with (game_engine_files.game_maker_data_layouts).
--
-- The whole file is written again from the values of its chunks, so that everything can change its size. Addresses are those of the new places: of texts, of
-- items of "TPAG", of instructions, and within a chunk. A chunk with an unknown layout can contain addresses that this doesn't know, so it is copied, and
-- writing fails if it would have to move. Whether the values of a file are written as the bytes that it has is checked before anything is changed.
local game_maker_data = require("game_engine_files.game_maker_data")
local game_maker_instructions = require("game_engine_files.game_maker_instructions")
local json = require("web.json")
local layouts = require("game_engine_files.game_maker_data_layouts")
local little_endian_numbers = require("game_engine_files.little_endian_numbers")

local M = {}

local floor = math.floor
local encode_uint16, encode_uint32 = little_endian_numbers.encode_little_endian_uint16, little_endian_numbers.encode_little_endian_uint32

local function object_fields(value)
	--: is(value, Optional(json.Json))
	--: returns(Map(String, json.Json))
	if type(value) == "table" and value.discriminator == "object" then return value.fields end
	return {}
end
local function list_items(value)
	--: is(value, Optional(json.Json))
	--: returns(List(json.Json))
	if type(value) == "table" and value.discriminator == "list" then return value.items end
	return {}
end

-- Builds the bytes of the new data file.
local function create_output_byte_builder()
	local output_byte_pieces, byte_count = {}, 0 --: is(output_byte_pieces, List(String))
	local unresolved = {} --: is(unresolved, List({ piece_index = Number, find_address = Function({}, { Number }) }))
	local function write_output_bytes(bytes)
		--: is(bytes, String)
		--: returns()
		output_byte_pieces[#output_byte_pieces + 1] = bytes
		byte_count = byte_count + #bytes
	end
	return {
		write_output_bytes = write_output_bytes, get_output_position = function() return byte_count end,
		align_output_position = function(alignment_bytes)
			--: is(alignment_bytes, Number)
			--: returns()
			write_output_bytes(("\0"):rep(-byte_count % alignment_bytes))
		end,
		-- Writes an address that is only known later.
		write_address_resolved_later = function(find_address)
			--: is(find_address, Function({}, { Number }))
			--: returns()
			unresolved[#unresolved + 1] = { piece_index = #output_byte_pieces + 1, find_address = find_address }
			write_output_bytes("\0\0\0\0")
		end,
		finish_output_bytes = function()
			--: returns(String)
			for _, address in ipairs(unresolved) do output_byte_pieces[address.piece_index] = encode_uint32(address.find_address()) end
			return table.concat(output_byte_pieces)
		end,
	}
end

-- nil and the reason if it can't be written.
local function encode_data_file(original, changes, pause)
	--: is(original, layouts.OriginalDataFile); is(changes, game_maker_data.GameMakerDataChanges); is(pause, Function({}, {}))
	--: returns(Optional(String), String)
	local original_bytes = original.original_data_file_bytes
	local output_builder = create_output_byte_builder()
	local write_output_bytes = output_builder.write_output_bytes

	-- The first reason why the file can't be written. Writing goes on only as far as it is cheap and safe, and what it builds isn't used.
	local writing_failure_reason = nil --: is(writing_failure_reason, Optional(String))
	local function fail_data_file_writing(reason)
		--: is(reason, String)
		--: returns()
		writing_failure_reason = writing_failure_reason or "the data file can't be written: " .. reason
	end
	local function read_original_chunk(chunk_name)
		--: is(chunk_name, String)
		--: returns(Optional(layouts.ReadDataChunk))
		local read_chunk, read_failure_reason = original.read_original_chunk(chunk_name)
		if read_failure_reason then writing_failure_reason = writing_failure_reason or read_failure_reason end
		return read_chunk
	end

	-- Texts ----------------------------------------------------------------------------------------
	local string_index_by_text, new_strings = {}, {} --: is(string_index_by_text, Map(String, Number)); is(new_strings, List(String))
	for index, text in ipairs(original.original_data_strings) do
		if not string_index_by_text[text] then string_index_by_text[text] = index end
	end
	-- A new text can also be used in the values, as well as the one that it replaces.
	for index, text in pairs(changes.changed_data_strings) do
		if not original.original_data_strings[index] then fail_data_file_writing("it has no text with the number " .. tostring(index)) end
		if not string_index_by_text[text] then string_index_by_text[text] = index end
	end
	local string_addresses = {} --: is(string_addresses, List(Number))
	local function find_string_index(text)
		--: is(text, String)
		--: returns(Number)
		local index = string_index_by_text[text]
		if index then return index end
		new_strings[#new_strings + 1] = text
		local new_index = #original.original_data_strings + #new_strings
		string_index_by_text[text] = new_index
		return new_index
	end
	-- The code can add texts, and refers to them by number, so this has to be done before "STRG" is written.
	local function write_text_address(text)
		--: is(text, String)
		--: returns()
		local index = find_string_index(text)
		output_builder.write_address_resolved_later(function()
			local address = string_addresses[index]
			if not address then fail_data_file_writing("a text was added after the texts were written") end
			return address or 0
		end)
	end

	-- The original alignment of what can be aligned in a file of one version of GameMaker and not in another: 1 unless all of these are aligned.
	local function find_alignment(addresses, alignment_bytes)
		--: is(addresses, List(Number)); is(alignment_bytes, Number)
		--: returns(Number)
		for _, address in ipairs(addresses) do
			if address % alignment_bytes ~= 0 then return 1 end
		end
		return alignment_bytes
	end
	local function read_original_address(offset)
		--: is(offset, Number)
		--: returns(Number)
		return little_endian_numbers.decode_little_endian_uint32(original_bytes, offset + 1)
	end
	-- The addresses in the list at the start of a chunk.
	local function read_original_pointer_list(chunk_start_byte, chunk_byte_count)
		--: is(chunk_start_byte, Number); is(chunk_byte_count, Number)
		--: returns(List(Number))
		local addresses = {} --: is(addresses, List(Number))
		if chunk_byte_count < 4 then return addresses end
		for index = 1, math.min(read_original_address(chunk_start_byte), floor(chunk_byte_count / 4) - 1) do
			local address = read_original_address(chunk_start_byte + index * 4)
			if address ~= 0 then addresses[#addresses + 1] = address end
		end
		return addresses
	end

	-- Addresses of other chunks --------------------------------------------------------------------
	local texture_item_addresses = {} --: is(texture_item_addresses, List(Number))
	local moved_ranges = {} --: is(moved_ranges, List({ original_start = Number, original_byte_count = Number, new_start = Number }))
	local entry_code_starts = {} --: is(entry_code_starts, Map(Number, Number))
	local function find_moved_address(original_address)
		--: is(original_address, Number)
		--: returns(Number)
		for _, range in ipairs(moved_ranges) do
			if original_address >= range.original_start and original_address < range.original_start + range.original_byte_count then return original_address - range.original_start + range.new_start end
		end
		fail_data_file_writing(("an instruction at a stated address is missing: %.0f"):format(original_address))
		return 0
	end
	local function sort_moved_ranges()
		table.sort(moved_ranges, function(first_range, second_range) return first_range.original_start < second_range.original_start end)
	end
	local is_sorted = false
	local function find_sorted_moved_address(original_address)
		--: is(original_address, Number)
		--: returns(Number)
		if not is_sorted then
			sort_moved_ranges()
			is_sorted = true
		end
		local low, high = 1, #moved_ranges
		while low <= high do
			local middle = floor((low + high) / 2)
			local range = moved_ranges[middle]
			if not range then break end
			if original_address < range.original_start then high = middle - 1
			elseif original_address >= range.original_start + range.original_byte_count then low = middle + 1
			else return original_address - range.original_start + range.new_start end
		end
		return find_moved_address(original_address)
	end

	-- Code -----------------------------------------------------------------------------------------
	-- The references to variables and functions are chains: the operand of each instruction has the distance to the next one of the same. If the code or the
	-- names change, the chains are formed again.
	local is_rebuilding_references = next(changes.changed_code_instructions) ~= nil or changes.changed_chunk_values.CODE ~= nil or changes.changed_chunk_values.VARI ~= nil or changes.changed_chunk_values.FUNC ~= nil
	-- By "VARI" and "FUNC" and the index of the variable or function: where it is used, as code addresses.
	local rebuilt_references = {} --: is(rebuilt_references, Map(String, Map(Number, { reference_count = Number, first_reference_entry_index = Number, first_reference_offset = Number })))

	local function find_name_string_index(chunk_name, owner_index, chunk_value)
		--: is(chunk_name, String); is(owner_index, Number); is(chunk_value, Optional(json.Json))
		--: returns(Optional(Number))
		local name = object_fields(list_items(object_fields(chunk_value)[chunk_name == "VARI" and "variables" or "functions"])[owner_index]).name
		if type(name) == "string" then return find_string_index(name) end
		return nil
	end
	local function get_chunk_value(chunk_name)
		--: is(chunk_name, String)
		--: returns(Optional(json.Json))
		local replacement = changes.changed_chunk_values[chunk_name]
		if replacement then return replacement end
		local read_original = read_original_chunk(chunk_name)
		return read_original and read_original.chunk_value
	end
	local function find_chunk(chunk_name)
		--: is(chunk_name, String)
		--: returns(Optional(game_maker_data.GameMakerDataChunk))
		for _, chunk in ipairs(original.original_data_chunks) do
			if chunk.data_chunk_name == chunk_name then return chunk end
		end
		return nil
	end

	--: InstructionBlockReferenceSite = { site_block_index = Number, site_offset = Number }
	--: CodeEntryInstructionBlock = { code_block_bytes = String, original_code_start = Optional(Number), new_code_start = Number, root_code_entry_index = Number, code_block_reference_sites = Optional(List(game_maker_instructions.InstructionReferenceSite)) }

	-- Changes the operands of the instructions that use variables and functions.
	local function rebuild_reference_chains(blocks)
		--: is(blocks, List(CodeEntryInstructionBlock))
		--: returns()
		local code_chunk = find_chunk("CODE")
		if not code_chunk then return end
		local code_start, code_byte_count = code_chunk.data_chunk_start_byte, code_chunk.data_chunk_byte_count
		-- What the last operand of each chain has: usually the index of the name.
		local original_last_operands = {} --: is(original_last_operands, Map(Number, Number))
		for word = 0, floor(code_byte_count / 4) - 2 do
			local reference, reference_failure_reason = original.find_original_reference(word)
			if not reference then
				writing_failure_reason = writing_failure_reason or reference_failure_reason
				return
			end
			if reference ~= 0 then original_last_operands[reference] = little_endian_numbers.decode_little_endian_uint32(original_bytes, code_start + word * 4 + 5) end
			if word % 65536 == 0 then pause() end
		end

		local sites_by_reference = {} --: is(sites_by_reference, Map(Number, List(InstructionBlockReferenceSite)))
		local references = {} --: is(references, List(Number))
		local function add_site(reference, block_index, offset)
			--: is(reference, Number); is(block_index, Number); is(offset, Number)
			--: returns()
			local site = { site_block_index = block_index, site_offset = offset } --: is(site, InstructionBlockReferenceSite)
			local reference_sites = sites_by_reference[reference]
			if reference_sites then reference_sites[#reference_sites + 1] = site
			else
				references[#references + 1] = reference
				sites_by_reference[reference] = { site }
			end
		end
		for block_index, block in ipairs(blocks) do
			local new_sites = block.code_block_reference_sites
			if new_sites then
				for _, site in ipairs(new_sites) do add_site(site.is_function_reference and -site.reference_owner_index or site.reference_owner_index, block_index, site.referencing_instruction_offset) end
			else
				local original_start = block.original_code_start
				if original_start then
					for offset = 0, #block.code_block_bytes - 8, 4 do
						local reference = original.find_original_reference((original_start - code_start + offset) / 4) or 0
						if reference ~= 0 then add_site(reference, block_index, offset) end
					end
				end
			end
			pause()
		end

		local operand_patches = {} --: is(operand_patches, List(Map(Number, Number)))
		for index = 1, #blocks do operand_patches[index] = {} end
		local version = read_original_chunk("VARI")
		-- A "break" that uses a function pushes a script, and has the type of asset above the index of the name.
		local script_asset_type = version and version.read_layout_version_number >= layouts.create_version_number(2024, 4) and 5 or 6
		for _, reference in ipairs(references) do
			local chunk_name, owner_index = reference > 0 and "VARI" or "FUNC", math.abs(reference)
			local reference_sites = sites_by_reference[reference] or {}
			for index, site in ipairs(reference_sites) do
				local block = blocks[site.site_block_index]
				local next_site = reference_sites[index + 1]
				if block then
					local word = little_endian_numbers.decode_little_endian_uint32(block.code_block_bytes, site.site_offset + 5)
					local low_bits = 0
					if next_site then
						local next_block = blocks[next_site.site_block_index]
						low_bits = (next_block and next_block.new_code_start or 0) + next_site.site_offset - block.new_code_start - site.site_offset
						if low_bits >= 2 ^ 27 then fail_data_file_writing("two uses of a variable or function are too far apart") end
					else
						local name_index = find_name_string_index(chunk_name, owner_index, get_chunk_value(chunk_name))
						local original_value = read_original_chunk(chunk_name)
						local original_name_index = find_name_string_index(chunk_name, owner_index, original_value and original_value.chunk_value)
						local last_operand = original_last_operands[reference]
						low_bits = name_index and name_index - 1 or 0
						if last_operand and original_name_index and last_operand % 2 ^ 24 ~= original_name_index - 1 then low_bits = last_operand % 2 ^ 24 end
						if little_endian_numbers.decode_little_endian_uint32(block.code_block_bytes, site.site_offset + 1) >= 0xFF000000 then low_bits = low_bits + script_asset_type * 2 ^ 24 end
					end
					local site_patches = operand_patches[site.site_block_index]
					if site_patches then site_patches[site.site_offset + 4] = floor(word / 2 ^ 27) * 2 ^ 27 + low_bits end
				end
			end
			local first_site = reference_sites[1]
			local first_block = first_site and blocks[first_site.site_block_index]
			if first_site and first_block then
				local by_owner = rebuilt_references[chunk_name] or {}
				by_owner[owner_index] = { reference_count = #reference_sites, first_reference_entry_index = first_block.root_code_entry_index, first_reference_offset = first_site.site_offset }
				rebuilt_references[chunk_name] = by_owner
			end
			pause()
		end
		for index, block in ipairs(blocks) do
			local offsets = {} --: is(offsets, List(Number))
			for offset in pairs(operand_patches[index] or {}) do offsets[#offsets + 1] = offset end
			table.sort(offsets)
			local parts, copied = {}, 0 --: is(parts, List(String))
			for _, offset in ipairs(offsets) do
				parts[#parts + 1] = block.code_block_bytes:sub(copied + 1, offset)
				parts[#parts + 1] = encode_uint32((operand_patches[index] or {})[offset] or 0)
				copied = offset + 4
			end
			parts[#parts + 1] = block.code_block_bytes:sub(copied + 1)
			block.code_block_bytes = table.concat(parts)
		end
	end

	-- Sets where each variable or function is used first, and how often.
	local function set_rebuilt_references(chunk_name, chunk_value, layout_version_number)
		--: is(chunk_name, String); is(chunk_value, json.Json); is(layout_version_number, Number)
		--: returns(json.Json)
		local list_field = chunk_name == "VARI" and "variables" or "functions"
		local chunk_fields = {} --: is(chunk_fields, Map(String, json.Json))
		for field_name, field_value in pairs(object_fields(chunk_value)) do chunk_fields[field_name] = field_value end
		local owners = {} --: is(owners, List(json.Json))
		for owner_index, owner_value in ipairs(list_items(chunk_fields[list_field])) do
			local owner_fields = {} --: is(owner_fields, Map(String, json.Json))
			for field_name, field_value in pairs(object_fields(owner_value)) do owner_fields[field_name] = field_value end
			local rebuilt = (rebuilt_references[chunk_name] or {})[owner_index]
			if rebuilt then
				-- Since 2.3, the address of a function is that of the operand.
				local operand_offset = chunk_name == "FUNC" and layout_version_number >= layouts.create_version_number(2, 3) and 4 or 0
				owner_fields.occurrence_count = rebuilt.reference_count
				owner_fields.first_occurrence_address = { discriminator = "object", fields = { referencing_entry_index = rebuilt.first_reference_entry_index, referencing_instruction_offset = rebuilt.first_reference_offset + operand_offset } }
			elseif owner_fields.occurrence_count ~= 0 then owner_fields.occurrence_count, owner_fields.first_occurrence_address = 0, -1 end
			owners[owner_index] = { discriminator = "object", fields = owner_fields }
		end
		chunk_fields[list_field] = { discriminator = "list", items = owners }
		return { discriminator = "object", fields = chunk_fields }
	end

	-- Values ---------------------------------------------------------------------------------------
	local function get_value_bytes(value)
		--: is(value, Optional(json.Json))
		--: returns(String)
		local fields = object_fields(value)
		local replacement = fields.replacement_bytes
		if type(replacement) == "string" then return replacement end
		local start_byte, byte_count = fields.range_start_byte, fields.range_byte_count
		if type(start_byte) ~= "number" or type(byte_count) ~= "number" or start_byte < 0 or byte_count < 0 or start_byte + byte_count > #original_bytes then
			fail_data_file_writing("a range of bytes is neither in the original file nor has replacement_bytes")
		else return original_bytes:sub(start_byte + 1, start_byte + byte_count) end
		return ""
	end
	local function write_range(value)
		--: is(value, Optional(json.Json))
		--: returns()
		local fields, bytes = object_fields(value), get_value_bytes(value)
		local start_byte = fields.range_start_byte
		if type(start_byte) == "number" and fields.replacement_bytes == nil and #bytes > 0 then moved_ranges[#moved_ranges + 1] = { original_start = start_byte, original_byte_count = #bytes, new_start = output_builder.get_output_position() } end
		write_output_bytes(bytes)
	end

	local function write_number(number_encoding, value)
		--: is(number_encoding, layouts.DataNumberEncoding); is(value, Optional(json.Json))
		--: returns()
		if number_encoding == "boolean" then
			if type(value) ~= "boolean" then fail_data_file_writing("a boolean is missing") end
			write_output_bytes(encode_uint32(value == true and 1 or 0))
		elseif number_encoding == "u64" or number_encoding == "i64" then
			local encoded = type(value) == "string" and little_endian_numbers.encode_little_endian_int64_digits(value) or nil
			if not encoded then fail_data_file_writing("a 64-bit integer isn't a text with its digits") end
			write_output_bytes(encoded or "")
		elseif number_encoding == "f32" then
			local number = value == "NaN" and 0 / 0 or value == "Infinity" and math.huge or value == "-Infinity" and -math.huge or value
			if type(number) ~= "number" then fail_data_file_writing("a number is missing") else write_output_bytes(little_endian_numbers.encode_little_endian_float32(number)) end
		else
			if type(value) ~= "number" or value % 1 ~= 0 then fail_data_file_writing("an integer is missing") return end
			local minimum, maximum = 0, 255
			if number_encoding == "u16" then maximum = 65535
			elseif number_encoding == "i16" then minimum, maximum = -32768, 32767
			elseif number_encoding == "u32" then maximum = 2 ^ 32 - 1
			elseif number_encoding == "i32" then minimum, maximum = -2 ^ 31, 2 ^ 31 - 1 end
			if value < minimum or value > maximum then fail_data_file_writing(("the number %.0f doesn't fit into its field"):format(value)) end
			if number_encoding == "u8" then write_output_bytes(string.char(value % 256))
			elseif number_encoding == "u16" or number_encoding == "i16" then write_output_bytes(encode_uint16(value))
			else write_output_bytes(encode_uint32(value)) end
		end
	end

	local unused_chunk_cursor = {
		read_data_number = function() return 0 end, peek_data_number = function() return 0 end, get_read_position = function() return 0 end, align_read_position = function() end,
		claim_shared_bytes = function() end, get_item_end = function() return 0 end, fail_as_other_layout = function() end, has_data_layout_failed = function() return false end, count_expanded_values = function() end,
	} --: is(unused_chunk_cursor, layouts.DataChunkCursor)

	local function write_chunk_value(chunk_name, chunk_layout, chunk_value, context)
		--: is(chunk_name, String); is(chunk_layout, layouts.ChunkLayout); is(chunk_value, json.Json); is(context, layouts.DataLayoutContext)
		--: returns()
		-- What is pointed to comes after the item of a list that points to it, or after the chunk's first record.
		local deferred_pointer_targets, following_data = {}, {} --: is(deferred_pointer_targets, List(Function({}, {}))); is(following_data, List(Function({}, {})))
		local data_addresses = {} --: is(data_addresses, Map(String, Number))
		local written_value_count, value_nesting_depth = 0, 0

		local write_value = nil --: is(write_value, Optional(Function({ layouts.DataLayout, Optional(json.Json) }, {})))
		local function write_nested_value(layout, value)
			--: is(layout, layouts.DataLayout); is(value, Optional(json.Json))
			--: returns()
			if value_nesting_depth >= 200 then fail_data_file_writing("its values are nested too deeply") end
			if writing_failure_reason then return end
			value_nesting_depth = value_nesting_depth + 1
			if write_value then write_value(layout, value) end
			value_nesting_depth = value_nesting_depth - 1
		end
		local function write_with_deferred(layout, value)
			--: is(layout, layouts.DataLayout); is(value, Optional(json.Json))
			--: returns()
			local outer_deferred = deferred_pointer_targets
			deferred_pointer_targets = {}
			write_nested_value(layout, value)
			for _, write_deferred in ipairs(deferred_pointer_targets) do write_deferred() end
			deferred_pointer_targets = outer_deferred
		end
		local chunk_builder = {
			write_data_number = write_number, write_data_bytes = write_output_bytes, align_write_position = output_builder.align_output_position, get_write_position = output_builder.get_output_position, get_value_bytes = get_value_bytes,
			resolve_data_address = function(data_address_name, data_address) data_addresses[data_address_name] = data_address end, fail_writing = fail_data_file_writing,
		} --: is(chunk_builder, layouts.DataChunkBuilder)

		local function write_record(layout_fields, value)
			--: is(layout_fields, List(layouts.DataLayoutField)); is(value, Optional(json.Json))
			--: returns()
			local is_record = type(value) == "table" and value.discriminator == "object"
			if not is_record then
				fail_data_file_writing("a record is missing in the chunk " .. chunk_name)
				return
			end
			local given_fields = object_fields(value)
			local outer_fields, outer_data_addresses = context.read_fields, data_addresses
			context.read_fields, data_addresses = given_fields, {}
			local fields = {} --: is(fields, Map(String, json.Json))
			for name, field_value in pairs(given_fields) do fields[name] = field_value end
			-- The counts follow from what is counted.
			local is_present, is_known = {}, {} --: is(is_present, List(Boolean)); is(is_known, Map(String, Boolean))
			for index, field in ipairs(layout_fields) do
				local find_is_present, field_layout = field.find_is_present, field.field_layout
				is_present[index] = not find_is_present or find_is_present(context)
				local counted_value = fields[field.layout_field_name]
				if not is_present[index] or counted_value == nil then
					-- Nothing to count.
				elseif field_layout.discriminator == "repeated" then
					if field_layout.repetition_count_field_name then fields[field_layout.repetition_count_field_name] = #list_items(counted_value) end
				elseif field_layout.discriminator == "byte range" then
						if field_layout.range_byte_count_field_name then fields[field_layout.range_byte_count_field_name] = #get_value_bytes(counted_value) + field_layout.count_field_offset end
					elseif field_layout.discriminator == "obfuscated text" then
						fields[field_layout.text_byte_count_field_name] = type(counted_value) == "string" and #counted_value or 0
					elseif field_layout.discriminator == "address of following data" then
					if object_fields(counted_value).replacement_bytes ~= nil and fields[field_layout.following_data_byte_count_field_name] ~= nil then fields[field_layout.following_data_byte_count_field_name] = #get_value_bytes(counted_value) end
				else
					-- Nothing to count.
				end
			end
			context.read_fields = fields
			for index, field in ipairs(layout_fields) do
				if is_present[index] then
					local field_layout, name = field.field_layout, field.layout_field_name
					if field_layout.discriminator == "padding to alignment" then output_builder.align_output_position(field_layout.alignment_bytes)
					else
						is_known[name] = true
						if fields[name] == nil then fail_data_file_writing(("the field %s is missing in the chunk %s"):format(name, chunk_name)) end
						write_nested_value(field_layout, fields[name])
					end
				end
			end
			for name in pairs(fields) do
				if not is_known[name] then fail_data_file_writing(("this version of GameMaker has no field %s in the chunk %s"):format(name, chunk_name)) end
			end
			context.read_fields, data_addresses = outer_fields, outer_data_addresses
		end

		write_value = function(layout, value)
			written_value_count = written_value_count + 1
			if written_value_count % 4096 == 0 then pause() end
			local is_null_value = type(value) == "table" and value.discriminator == "null"
			-- false is a value, so this can't be `value or null`.
			local json_value_or_null = { discriminator = "null" } --: is(json_value_or_null, json.Json)
			if value ~= nil then json_value_or_null = value end
			if layout.discriminator == "number" then write_number(layout.number_encoding, value)
			elseif layout.discriminator == "text" then
				if is_null_value then write_output_bytes(encode_uint32(0))
				elseif type(value) == "string" then write_text_address(value)
				else fail_data_file_writing("a text is missing in the chunk " .. chunk_name) end
			elseif layout.discriminator == "record" then write_record(layout.record_layout_fields, value)
			elseif layout.discriminator == "list" then
				local items = list_items(value)
				if layout.has_16_bit_count then write_number("u16", #items) else write_number("u32", #items) end
				for _, item in ipairs(items) do write_nested_value(layout.list_item_layout, item) end
			elseif layout.discriminator == "pointer list" then
				local items = list_items(value)
				write_output_bytes(encode_uint32(#items))
				local item_starts = {} --: is(item_starts, Map(Number, Number))
				for index, item in ipairs(items) do
					if type(item) == "table" and item.discriminator == "null" then write_output_bytes(encode_uint32(0))
					else output_builder.write_address_resolved_later(function() return item_starts[index] or 0 end) end
				end
				local is_texture_item_list = chunk_name == "TPAG" and value_nesting_depth == 1
				local item_alignment_bytes, chunk = layout.item_alignment_bytes, find_chunk(chunk_name)
				-- Only lists at the start of a chunk have aligned items.
				if item_alignment_bytes > 1 and chunk then item_alignment_bytes = find_alignment(read_original_pointer_list(chunk.data_chunk_start_byte, chunk.data_chunk_byte_count), item_alignment_bytes) end
				for index, item in ipairs(items) do
					local is_missing_item = type(item) == "table" and item.discriminator == "null"
					if not is_missing_item then
						output_builder.align_output_position(item_alignment_bytes)
						item_starts[index] = output_builder.get_output_position()
						if is_texture_item_list then texture_item_addresses[index] = output_builder.get_output_position() end
						write_with_deferred(layout.pointed_item_layout, item)
					end
				end
			elseif layout.discriminator == "pointer" then
				if is_null_value then write_output_bytes(encode_uint32(0))
				else
					local target_start, fields = 0, context.read_fields
					output_builder.write_address_resolved_later(function() return target_start end)
					deferred_pointer_targets[#deferred_pointer_targets + 1] = function()
						local outer_fields = context.read_fields
						context.read_fields = fields
						target_start = output_builder.get_output_position()
						write_nested_value(layout.pointer_target_layout, value)
						context.read_fields = outer_fields
					end
				end
			elseif layout.discriminator == "repeated" then
				local items = list_items(value)
				if not layout.is_repeated_until_item_end then
					local count = layout.find_repetition_count(context, unused_chunk_cursor)
					if count ~= #items then fail_data_file_writing(("a list in the chunk %s has %d items and not %.0f"):format(chunk_name, #items, count)) end
				end
				for _, item in ipairs(items) do write_nested_value(layout.repeated_layout, item) end
			elseif layout.discriminator == "byte range" then
				local byte_count = #get_value_bytes(value)
				local expected_byte_count = layout.find_range_byte_count(context)
				if byte_count ~= expected_byte_count then fail_data_file_writing(("a range in the chunk %s has %d bytes and not %.0f"):format(chunk_name, byte_count, expected_byte_count)) end
				write_range(value)
			elseif layout.discriminator == "choice" then
				local chosen_layout = nil --: is(chosen_layout, Optional(layouts.DataLayout))
				if layout.choose_layout_for_value then chosen_layout = layout.choose_layout_for_value(json_value_or_null)
				else
					chosen_layout = layout.choose_layout(context, unused_chunk_cursor)
				end
				if not chosen_layout then fail_data_file_writing("a value in the chunk " .. chunk_name .. " has an unknown kind") else write_nested_value(chosen_layout, value) end
			elseif layout.discriminator == "unread" then write_range(value)
			elseif layout.discriminator == "texture item address" then
				if is_null_value then write_output_bytes(encode_uint32(0))
				elseif type(value) == "number" then
					output_builder.write_address_resolved_later(function()
						local address = texture_item_addresses[value + 1]
						if not address then fail_data_file_writing(("there is no texture page item %.0f"):format(value)) end
						return address or 0
					end)
				else fail_data_file_writing("the index of a texture page item is missing") end
			elseif layout.discriminator == "code address" then
				if type(value) == "number" then
					if value == -1 then write_output_bytes(encode_uint32(-1)) else output_builder.write_address_resolved_later(function() return find_sorted_moved_address(value) end) end
				else
					-- An address that was computed for changed instructions.
					local entry_index, offset = object_fields(value).referencing_entry_index, object_fields(value).referencing_instruction_offset
					if type(entry_index) ~= "number" or type(offset) ~= "number" then fail_data_file_writing("an address of an instruction is missing")
					else
						output_builder.write_address_resolved_later(function() return (entry_code_starts[entry_index] or 0) + offset end)
					end
				end
			elseif layout.discriminator == "data address" then
				local name, addresses = layout.data_address_name, data_addresses
				output_builder.write_address_resolved_later(function() return addresses[name] or 0 end)
			elseif layout.discriminator == "padding to alignment" then output_builder.align_output_position(layout.alignment_bytes)
			elseif layout.discriminator == "obfuscated text" then
				if type(value) ~= "string" then fail_data_file_writing("a text is missing in the chunk " .. chunk_name) else write_output_bytes(layouts.encode_obfuscated_text(value)) end
			elseif layout.discriminator == "address of following data" then
				if is_null_value then write_output_bytes(encode_uint32(0))
				else
					local data_start = 0
					output_builder.write_address_resolved_later(function() return data_start end)
					following_data[#following_data + 1] = function()
						output_builder.align_output_position(128)
						data_start = output_builder.get_output_position()
						write_range(value)
					end
				end
			else layout.write_special_value(context, chunk_builder, json_value_or_null) end
		end

		write_with_deferred(chunk_layout.chunk_root_layout, chunk_value)
		for _, write_data in ipairs(following_data) do write_data() end
	end

	-- All instructions are in front of all entries since version 15 of the code format, and inside of them before. Functions in a script share its instructions.
	local function write_code_chunk(chunk_layout, chunk_value, context)
		--: is(chunk_layout, layouts.ChunkLayout); is(chunk_value, json.Json); is(context, layouts.DataLayoutContext)
		--: returns()
		local entries = list_items(chunk_value)
		local is_code_apart = context.code_format_version >= 15
		local code_blocks, block_by_original_start, entry_blocks = {}, {}, {} --: is(code_blocks, List(CodeEntryInstructionBlock)); is(block_by_original_start, Map(Number, CodeEntryInstructionBlock)); is(entry_blocks, List(CodeEntryInstructionBlock))
		local changed_entry_by_start = {} --: is(changed_entry_by_start, Map(Number, Number))
		for entry_index in pairs(changes.changed_code_instructions) do
			local instructions = object_fields(object_fields(entries[entry_index]).instructions)
			local range_start = instructions.range_start_byte
			if type(range_start) == "number" and instructions.range_byte_count ~= 0 then changed_entry_by_start[range_start] = entry_index end
		end
		for entry_index, entry in ipairs(entries) do
			local fields = object_fields(entry)
			local instructions = object_fields(fields.instructions)
			local range_start, range_byte_count = instructions.range_start_byte, instructions.range_byte_count
			local original_start = nil --: is(original_start, Optional(Number))
			if type(range_start) == "number" and instructions.replacement_bytes == nil then original_start = range_start end
			local is_root = fields.first_instruction_offset == nil or fields.first_instruction_offset == 0
			if changes.changed_code_instructions[entry_index] and not is_root then fail_data_file_writing("the instructions of a function in a script are changed with those of the script") end
			-- An empty entry has the address of the instructions that follow, which aren't its own.
			local is_shareable = original_start ~= nil and range_byte_count ~= 0
			local block = nil --: is(block, Optional(CodeEntryInstructionBlock))
			if is_shareable and original_start then block = block_by_original_start[original_start] end
			if not block then
				local bytes, reference_sites, root_entry_index = "", nil, entry_index
				--: is(reference_sites, Optional(List(game_maker_instructions.InstructionReferenceSite)))
				-- The script whose instructions these are can come after its functions.
				local changed_entry_index = changed_entry_by_start[original_start or -1] or changes.changed_code_instructions[entry_index] and entry_index
				local changed = changed_entry_index and changes.changed_code_instructions[changed_entry_index]
				if changed and changed_entry_index then
					local encoded, encoded_sites, reason = game_maker_instructions.encode_instructions({
						encoded_instructions = changed, has_old_operation_numbers = context.code_format_version < 15, find_index_of_string = function(text) return find_string_index(text) - 1 end,
					}, pause)
					if not encoded then fail_data_file_writing(reason) end
					bytes, reference_sites, root_entry_index = encoded or "", encoded_sites, changed_entry_index
				else bytes = get_value_bytes(fields.instructions) end
				local new_block = { code_block_bytes = bytes, original_code_start = original_start, new_code_start = 0, root_code_entry_index = root_entry_index, code_block_reference_sites = reference_sites } --: is(new_block, CodeEntryInstructionBlock)
				code_blocks[#code_blocks + 1] = new_block
				if is_shareable and original_start then block_by_original_start[original_start] = new_block end
				block = new_block
			end
			entry_blocks[entry_index] = block
		end
		for entry_index in pairs(changes.changed_code_instructions) do
			if not entries[entry_index] then fail_data_file_writing("it has no code entry with the number " .. tostring(entry_index)) end
		end

		-- Where everything will be.
		local chunk_start = output_builder.get_output_position()
		local position = chunk_start + 4 + 4 * #entries
		if is_code_apart then
			for _, block in ipairs(code_blocks) do
				block.new_code_start = position
				position = position + #block.code_block_bytes
			end
		else
			for _, block in ipairs(entry_blocks) do
				-- The name and the byte count of the entry are in front of its instructions.
				block.new_code_start = position + 8
				position = position + 8 + #block.code_block_bytes
			end
		end
		for entry_index, block in ipairs(entry_blocks) do entry_code_starts[entry_index] = block.new_code_start end
		if is_rebuilding_references then rebuild_reference_chains(code_blocks) end
		for _, block in ipairs(code_blocks) do
			local original_start = block.original_code_start
			if original_start and not block.code_block_reference_sites and #block.code_block_bytes > 0 then moved_ranges[#moved_ranges + 1] = { original_start = original_start, original_byte_count = #block.code_block_bytes, new_start = block.new_code_start } end
		end

		local written_entries = {} --: is(written_entries, List(json.Json))
		for entry_index, entry in ipairs(entries) do
			local fields, block = {}, entry_blocks[entry_index] --: is(fields, Map(String, json.Json))
			for name, field_value in pairs(object_fields(entry)) do fields[name] = field_value end
			if block then
				fields.code_byte_count = #block.code_block_bytes
				if is_code_apart then fields.instructions = { discriminator = "object", fields = { new_start_byte = block.new_code_start } }
				else fields.instructions = { discriminator = "object", fields = { replacement_bytes = block.code_block_bytes } } end
			end
			written_entries[entry_index] = { discriminator = "object", fields = fields }
		end
		if is_code_apart then
			local root_layout = chunk_layout.chunk_root_layout --: is(root_layout, layouts.DataLayout)
			write_output_bytes(encode_uint32(#entries))
			local entry_starts = {} --: is(entry_starts, Map(Number, Number))
			for index in ipairs(entries) do output_builder.write_address_resolved_later(function() return entry_starts[index] or 0 end) end
			for _, block in ipairs(code_blocks) do write_output_bytes(block.code_block_bytes) end
			if root_layout.discriminator == "pointer list" then
				for index, entry in ipairs(written_entries) do
					entry_starts[index] = output_builder.get_output_position()
					local entry_layout = { chunk_root_layout = root_layout.pointed_item_layout, layout_version_candidates = {} } --: is(entry_layout, layouts.ChunkLayout)
					write_chunk_value("CODE", entry_layout, entry, context)
				end
			else fail_data_file_writing("the entries of the code aren't a list of addresses")
			end
		else
			write_chunk_value("CODE", chunk_layout, { discriminator = "list", items = written_entries }, context)
		end
	end

	-- Chunks ---------------------------------------------------------------------------------------
	local original_chunks = original.original_data_chunks
	-- Chunks are padded, if the original ones are.
	local chunk_alignment = 1
	for _, alignment_bytes in ipairs({ 16, 4 }) do
		local are_chunks_padded = true
		for index = 1, #original_chunks - 1 do
			local chunk = original_chunks[index]
			if chunk and (chunk.data_chunk_start_byte + chunk.data_chunk_byte_count) % alignment_bytes ~= 0 then are_chunks_padded = false end
		end
		if are_chunks_padded then
			chunk_alignment = alignment_bytes
			break
		end
	end

	local chunk_values = changes.changed_chunk_values
	local form_byte_count = 0
	write_output_bytes("FORM")
	output_builder.write_address_resolved_later(function() return form_byte_count end)
	local written_chunk_names = {} --: is(written_chunk_names, Map(String, Boolean))
	for chunk_index, chunk in ipairs(original_chunks) do
		if writing_failure_reason then break end
		local name, original_start, original_byte_count = chunk.data_chunk_name, chunk.data_chunk_start_byte, chunk.data_chunk_byte_count
		written_chunk_names[name] = true
		write_output_bytes(name)
		local byte_count = 0
		output_builder.write_address_resolved_later(function() return byte_count end)
		local start_byte = output_builder.get_output_position()
		local information_layout = { chunk_root_layout = layouts.game_information_layout, layout_version_candidates = {} } --: is(information_layout, layouts.ChunkLayout)
		local chunk_layout = name == "GEN8" and information_layout or layouts.layout_by_chunk_name[name]
		-- The last chunk is only padded, if the original one is.
		local is_chunk_end_padded = chunk_index < #original_chunks or (original_start + original_byte_count) % chunk_alignment == 0
		if name == "STRG" then
			local count = #original.original_data_strings + #new_strings
			write_output_bytes(encode_uint32(count))
			for index = 1, count do output_builder.write_address_resolved_later(function() return (string_addresses[index] or 4) - 4 end) end
			local original_addresses = read_original_pointer_list(original_start, original_byte_count)
			local string_alignment_bytes, end_alignment_bytes = find_alignment(original_addresses, 4), find_alignment({ original_start + original_byte_count }, 128)
			for index = 1, count do
				local text = changes.changed_data_strings[index] or original.original_data_strings[index] or new_strings[index - #original.original_data_strings] or ""
				output_builder.align_output_position(string_alignment_bytes)
				write_output_bytes(encode_uint32(#text))
				string_addresses[index] = output_builder.get_output_position()
				write_output_bytes(text)
				write_output_bytes("\0")
				if index % 4096 == 0 then pause() end
			end
			output_builder.align_output_position(end_alignment_bytes)
			if is_chunk_end_padded then output_builder.align_output_position(chunk_alignment) end
		elseif chunk_layout and original_byte_count > 0 then
			local read_original = read_original_chunk(name)
			if read_original then
				local chunk_value = chunk_values[name] or read_original.chunk_value
				if is_rebuilding_references and (name == "VARI" or name == "FUNC") then
					if not written_chunk_names.CODE and find_chunk("CODE") then fail_data_file_writing("the chunk with the code comes after those with its names") end
					chunk_value = set_rebuilt_references(name, chunk_value, read_original.read_layout_version_number)
				end
				local is_empty_chunk = type(chunk_value) == "table" and chunk_value.discriminator == "null"
				if not is_empty_chunk then
					local context = {
						layout_version_number = read_original.read_layout_version_number, is_long_term_support = read_original.is_read_as_long_term_support, code_format_version = original.original_code_format_version,
						engine_build_number = original.original_engine_build_number, read_fields = {},
					} --: is(context, layouts.DataLayoutContext)
					if name == "CODE" then write_code_chunk(chunk_layout, chunk_value, context) else write_chunk_value(name, chunk_layout, chunk_value, context) end
				end
			end
			if is_chunk_end_padded then output_builder.align_output_position(chunk_alignment) end
		else
			if chunk_values[name] then fail_data_file_writing(("the layout of the chunk %s is unknown, or it is empty"):format(name)) end
			if not chunk_layout and original_byte_count > 0 and start_byte ~= original_start then fail_data_file_writing(("the chunk %s, whose layout is unknown, would have to move"):format(name)) end
			write_output_bytes(original_bytes:sub(original_start + 1, original_start + original_byte_count))
		end
		byte_count = output_builder.get_output_position() - start_byte
		pause()
	end
	for name in pairs(changes.changed_chunk_values) do
		if not written_chunk_names[name] then fail_data_file_writing("it has no chunk " .. name) end
	end
	form_byte_count = output_builder.get_output_position() - 8
	if writing_failure_reason then return nil, writing_failure_reason end
	-- Addresses that are only known now can be missing, too.
	local encoded_bytes = output_builder.finish_output_bytes()
	if writing_failure_reason then return nil, writing_failure_reason end
	return encoded_bytes, ""
end

-- The function that it returns gives the new bytes of a data file, or nil and why the file can't be written.
function M.create_changed_data_file_encoder()
	--: returns(layouts.EncodeChangedDataFile)
	return function(original, changes, pause)
		local unchanged, unchanged_writing_failure_reason = encode_data_file(original, { changed_chunk_values = {}, changed_data_strings = {}, changed_code_instructions = {} }, pause)
		if not unchanged then return nil, unchanged_writing_failure_reason end
		if unchanged ~= original.original_data_file_bytes then
			local difference = 8
			while difference < #unchanged and unchanged:byte(difference + 1) == original.original_data_file_bytes:byte(difference + 1) do difference = difference + 1 end
			local chunk_name = "FORM"
			for _, chunk in ipairs(original.original_data_chunks) do
				if difference >= chunk.data_chunk_start_byte then chunk_name = chunk.data_chunk_name end
			end
			-- Addresses of what is further back differ, if something before it has another size.
			local chunk_header_start = 8
			for _, chunk in ipairs(original.original_data_chunks) do
				local byte_count = little_endian_numbers.decode_little_endian_uint32(unchanged, chunk_header_start + 5)
				if byte_count ~= chunk.data_chunk_byte_count then
					chunk_name = ("%s, which has %.0f bytes instead of %.0f"):format(chunk.data_chunk_name, byte_count, chunk.data_chunk_byte_count)
					break
				end
				chunk_header_start = chunk_header_start + 8 + byte_count
			end
			return nil, ("the data file can't be written: its values don't give the bytes that it has, first at byte %d, in the chunk %s (%d and %d bytes)"):format(difference, chunk_name, #unchanged, #original.original_data_file_bytes)
		end
		if not next(changes.changed_chunk_values) and not next(changes.changed_data_strings) and not next(changes.changed_code_instructions) then return unchanged, "" end
		return encode_data_file(original, changes, pause)
	end
end

return M
