-- Programs and libraries of Linux and other Unix systems (ELF; System V ABI, gABI 4.1, chapters 4 and 5) as a container format. What
-- follows the end of the program is a part too: in an AppImage, that is a file system.
local container_formats = require("files.container_formats")
local files = require("files.file")
local embedded_parts = require("files.embedded_parts")
local property = require("search.property")
local results = require("results")
local embedded_part_list = require("files.embedded_part_list")

local ELF_MAGIC, SHT_NOBITS, MAX_NAME_TABLE_BYTES = "\127ELF", 8, 2 ^ 24

local function create_text_property(name, text)
	--: is(name, String); is(text, String)
	--: returns(property.TextProperty)
	return { discriminator = "text", name = name, text = text }
end

-- The parts have the property "kind" ("section" or "appended"), and sections also "name".
return function(event_loop)
	--: is(event_loop, results.EventLoop)
	--: returns(container_formats.ContainerFormat)
	return embedded_parts({ event_loop = event_loop, name = "Linux program", is_recognized = function(file, callback)
		return file.read_part({ from_byte = 0, byte_count = 4 }, function(part_result) if part_result.discriminator == "done" then callback(results.success(part_result.value == ELF_MAGIC)) else callback(part_result) end end)
	end, list_embedded_parts = function(operation_sequence, file, size, fail, continuation)
		operation_sequence.set_current_operation(file.read_part({ from_byte = 0, byte_count = 64 }, function(part_result)
			if part_result.discriminator ~= "done" then return fail(part_result) end
			local header = part_result.value
			local is_64, is_big_endian = header:byte(5) == 2, header:byte(6) == 2
			if header:sub(1, 4) ~= ELF_MAGIC or #header < 52 then return fail(results.failed("it isn't a Linux program")) end
			local function read_number(bytes, position, byte_count)
				--: is(bytes, String); is(position, Number); is(byte_count, Number)
				--: returns(Number)
				local value = 0
				for i = 1, byte_count do value = value * 256 + (bytes:byte(position + (is_big_endian and i or byte_count + 1 - i)) or 0) end
				return value
			end
			local word_size = is_64 and 8 or 4
			-- e_phoff, e_shoff; then e_flags, e_ehsize, e_phentsize, e_phnum, e_shentsize, e_shnum, e_shstrndx
			local segment_table_offset, section_table_offset, counts_offset = read_number(header, 24 + word_size, word_size), read_number(header, 24 + 2 * word_size, word_size), 24 + 3 * word_size + 6
			local segment_entry_size, segment_count, section_entry_size, section_count, name_section_index = read_number(header, counts_offset, 2), read_number(header, counts_offset + 2, 2), read_number(header, counts_offset + 4, 2), read_number(header, counts_offset + 6, 2), read_number(header, counts_offset + 8, 2)
			local listing, end_offset = { parts = {}, problems = {}, data_losses_on_part_change = {} }, math.max(section_table_offset + section_entry_size * section_count, segment_table_offset + segment_entry_size * segment_count, #header) --: is(listing, embedded_part_list.EmbeddedPartList)
			local function finish()
				if end_offset < size then embedded_part_list.add_embedded_part_unless_truncated(listing, size, end_offset, size - end_offset, { create_text_property("kind", "appended") }) end
				continuation(listing)
			end
			local function find_sections()
				-- Sections are optional in programs.
				if section_count == 0 or section_entry_size < 24 + 2 * word_size then return finish() end
				operation_sequence.set_current_operation(file.read_part({ from_byte = section_table_offset, byte_count = section_entry_size * section_count }, function(table_result)
					if table_result.discriminator ~= "done" then return fail(table_result) end
					local section_table = table_result.value
					-- Returns sh_offset, sh_size, sh_type and sh_name. sh_offset and sh_size follow sh_name, sh_type, sh_flags and sh_addr.
					local function read_section_location(index)
						--: is(index, Number)
						--: returns(Number, Number, Number, Number)
						local entry_offset = section_entry_size * index
						return read_number(section_table, entry_offset + 8 + 2 * word_size, word_size), read_number(section_table, entry_offset + 8 + 3 * word_size, word_size), read_number(section_table, entry_offset + 4, 4), read_number(section_table, entry_offset, 4)
					end
					local names_offset, names_byte_count = read_section_location(name_section_index)
					operation_sequence.set_current_operation(file.read_part({ from_byte = names_offset, byte_count = math.min(names_byte_count, MAX_NAME_TABLE_BYTES) }, function(names_result)
						if names_result.discriminator ~= "done" then return fail(names_result) end
						for i = 1, section_count - 1 do
							local from_byte, byte_count, section_type, name_offset = read_section_location(i)
							if section_type ~= SHT_NOBITS and section_type ~= 0 then
								embedded_part_list.add_embedded_part_unless_truncated(listing, size, from_byte, byte_count, { create_text_property("kind", "section"), create_text_property("name", names_result.value:match("^[^%z]*", name_offset + 1) or "") })
								end_offset = math.max(end_offset, from_byte + byte_count)
							end
						end
						finish()
					end))
				end))
			end
			if segment_count == 0 then return find_sections() end
			operation_sequence.set_current_operation(file.read_part({ from_byte = segment_table_offset, byte_count = segment_entry_size * segment_count }, function(table_result)
				if table_result.discriminator ~= "done" then return fail(table_result) end
				for i = 0, segment_count - 1 do
					-- p_offset and p_filesz
					local entry_offset = segment_entry_size * i
					local from_byte, byte_count = read_number(table_result.value, entry_offset + (is_64 and 8 or 4), word_size), read_number(table_result.value, entry_offset + (is_64 and 32 or 16), word_size)
					end_offset = math.max(end_offset, from_byte + byte_count)
				end
				find_sections()
			end))
		end))
	end })
end
