-- Programs and libraries of Windows (PE, "PE Format" on learn.microsoft.com) as a container format. What follows the end of the program is
-- a part too. Archives in installers are also such parts, and have formats of their own.
local container_formats = require("files.container_formats")
local files = require("files.file")
local embedded_parts = require("files.embedded_parts")
local property = require("search.property")
local results = require("results")
local utf8 = require("unicode.utf8")
local embedded_part_list = require("files.embedded_part_list")

-- "Resource Types" of learn.microsoft.com
local RESOURCE_TYPE_NAMES = { [1] = "cursor", [2] = "bitmap", [3] = "icon", [4] = "menu", [5] = "dialog", [6] = "strings", [7] = "font directory", [8] = "font", [9] = "accelerators", [10] = "data", [11] = "messages", [12] = "cursor group",
	[14] = "icon group", [16] = "version", [17] = "dialog included", [19] = "plug and play", [20] = "VxD", [21] = "animated cursor", [22] = "animated icon", [23] = "HTML", [24] = "manifest" }
--: is(RESOURCE_TYPE_NAMES, Map(Number, String))
local SECTION_HEADER_BYTES, MAX_SECTIONS, MAX_RESOURCES = 40, 96, 100000
-- All resource tables are at the beginning of the resources. Real programs have less than this.
local MAX_RESOURCE_TABLE_BYTES = 2 ^ 25

local function read_number(text, position, byte_count)
	--: is(text, String); is(position, Number); is(byte_count, Number)
	--: returns(Number)
	local value = 0
	for i = byte_count, 1, -1 do value = value * 256 + (text:byte(position + i) or 0) end
	return value
end
local function create_text_property(name, text)
	--: is(name, String); is(text, String)
	--: returns(property.TextProperty)
	return { discriminator = "text", name = name, text = text }
end

--: PeSection = { virtual_address = Number, from_byte = Number, section_byte_count = Number }

-- The parts have these properties:
-- kind: "section", "resource", "signature" or "appended".
-- name: Of a section, or of a resource, where a number is written as "#1".
-- type: Of a resource: a name such as "icon", "version" or "manifest", or a number.
-- language: Of a resource, with the numbers that Windows uses.
return function(event_loop)
	--: is(event_loop, results.EventLoop)
	--: returns(container_formats.ContainerFormat)
	local MAX_HEADER_BYTES = 65536
	-- Returns the PE header and what follows it, or "".
	local function get_pe_header(text)
		--: is(text, String)
		--: returns(String)
		-- Linkers put it directly after the first header. It isn't searched beyond MAX_HEADER_BYTES.
		local position = read_number(text, 60, 4)
		if text:sub(1, 2) ~= "MZ" or text:sub(position + 1, position + 4) ~= "PE\0\0" then return "" end
		return text:sub(position + 1)
	end

	-- Calls add_part for each resource. They are a tree of types, names and languages.
	-- continuation(error_result, error_message): error_message: If some resources can't be found.
	local function find_resources(operation_sequence, file, table_offset, table_byte_count, sections, add_part, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(file, files.File)
		--: is(table_offset, Number); is(table_byte_count, Number)
		--: is(sections, List(PeSection))
		--: is(add_part, Function({ Number, Number, List(property.Property) }, {}))
		--: is(continuation, Function({ Optional(results.ErrorResult), Optional(String) }, {}))
		--: returns()
		operation_sequence.set_current_operation(file.read_part({ from_byte = table_offset, byte_count = table_byte_count }, function(part_result)
			if part_result.discriminator ~= "done" then return continuation(part_result, nil) end
			local text, resource_count, error_message = part_result.value, 0, nil
			--: is(error_message, Optional(String))
			local function get_name(id)
				--: is(id, Number)
				--: returns(String)
				if id < 2 ^ 31 then return "#" .. ("%d"):format(id) end
				local name_offset = id - 2 ^ 31
				-- UTF-16. Unpaired surrogates are replaced.
				local characters, high_surrogate = {}, nil
				--: is(characters, List(String)); is(high_surrogate, Optional(Number))
				for i = 1, read_number(text, name_offset, 2) do
					local unit = read_number(text, name_offset + 2 * i, 2)
					if unit >= 0xD800 and unit < 0xDC00 then high_surrogate = unit
					elseif unit >= 0xDC00 and unit < 0xE000 then
						characters[#characters + 1] = utf8.encode_code_point(high_surrogate and 0x10000 + (high_surrogate - 0xD800) * 1024 + unit - 0xDC00 or 0xFFFD)
						high_surrogate = nil
					else characters[#characters + 1] = utf8.encode_code_point(unit) end
				end
				return table.concat(characters)
			end
			local function read_table(directory_table_offset, depth, properties)
				--: is(directory_table_offset, Number); is(depth, Number)
				--: is(properties, List(property.Property))
				--: returns()
				-- In a damaged or malicious file, a table can contain itself, so the depth and the number are limited.
				for i = 0, read_number(text, directory_table_offset + 12, 2) + read_number(text, directory_table_offset + 14, 2) - 1 do
					local id, target_offset = read_number(text, directory_table_offset + 16 + 8 * i, 4), read_number(text, directory_table_offset + 20 + 8 * i, 4)
					local entry_properties = {}
					--: is(entry_properties, List(property.Property))
					for k, parent_property in ipairs(properties) do entry_properties[k] = parent_property end
					if depth == 1 then entry_properties[#entry_properties + 1] = create_text_property("type", RESOURCE_TYPE_NAMES[id] or get_name(id))
					elseif depth == 2 then entry_properties[#entry_properties + 1] = create_text_property("name", get_name(id))
					else entry_properties[#entry_properties + 1] = { discriminator = "number", name = "language", number = id } end
					resource_count = resource_count + 1
					if resource_count > MAX_RESOURCES or directory_table_offset + 24 + 8 * i > #text then
						error_message = "some of its resources can't be found"
						return
					end
					if target_offset >= 2 ^ 31 then
						if depth < 3 then read_table(target_offset - 2 ^ 31, depth + 1, entry_properties) else error_message = "some of its resources can't be found" end
					else
						local virtual_address, byte_count, is_found = read_number(text, target_offset, 4), read_number(text, target_offset + 4, 4), false
						for _, section in ipairs(sections) do
							if not is_found and virtual_address >= section.virtual_address and virtual_address + byte_count <= section.virtual_address + section.section_byte_count then
								is_found = true
								add_part(section.from_byte + virtual_address - section.virtual_address, byte_count, entry_properties)
							end
						end
						if not is_found then error_message = "some of its resources can't be found" end
					end
				end
			end
			read_table(0, 1, { create_text_property("kind", "resource") })
			continuation(nil, error_message)
		end))
	end

	return embedded_parts({ event_loop = event_loop, name = "Windows program", is_recognized = function(file, callback)
		return file.read_part({ from_byte = 0, byte_count = MAX_HEADER_BYTES }, function(part_result) if part_result.discriminator == "done" then callback(results.success(get_pe_header(part_result.value) ~= "")) else callback(part_result) end end)
	end, list_embedded_parts = function(operation_sequence, file, size, fail, continuation)
		operation_sequence.set_current_operation(file.read_part({ from_byte = 0, byte_count = MAX_HEADER_BYTES }, function(part_result)
			if part_result.discriminator ~= "done" then return fail(part_result) end
			local header = get_pe_header(part_result.value)
			if header == "" then return fail(results.failed("it isn't a Windows program")) end
			local listing = { parts = {}, problems = {}, data_losses_on_part_change = {} } --: is(listing, embedded_part_list.EmbeddedPartList)
			-- The COFF header has 20 bytes after the signature, which has four. 0x20b: 64-bit, where the optional header is longer.
			local section_count, optional_header_byte_count = read_number(header, 6, 2), read_number(header, 20, 2)
			local data_directories_offset = 24 + (read_number(header, 24, 2) == 0x20b and 112 or 96)
			local data_directory_count = read_number(header, data_directories_offset - 4, 4)
			local sections, end_offset = {}, read_number(header, 24 + 60, 4)
			--: is(sections, List(PeSection))
			for i = 0, math.min(section_count, MAX_SECTIONS) - 1 do
				local position = 24 + optional_header_byte_count + SECTION_HEADER_BYTES * i
				local virtual_address, byte_count, from_byte = read_number(header, position + 12, 4), read_number(header, position + 16, 4), read_number(header, position + 20, 4)
				if byte_count > 0 and from_byte > 0 then
					sections[#sections + 1] = { virtual_address = virtual_address, from_byte = from_byte, section_byte_count = byte_count }
					embedded_part_list.add_embedded_part_unless_truncated(listing, size, from_byte, byte_count, { create_text_property("kind", "section"), create_text_property("name", header:sub(position + 1, position + 8):match("^[^%z]*") or "") })
					end_offset = math.max(end_offset, from_byte + byte_count)
				end
			end
			-- Only the signatures have a file offset instead of a virtual address.
			local signature_offset, signature_byte_count = data_directory_count > 4 and read_number(header, data_directories_offset + 32, 4) or 0, data_directory_count > 4 and read_number(header, data_directories_offset + 36, 4) or 0
			if signature_offset > 0 and signature_byte_count > 0 then
				embedded_part_list.add_embedded_part_unless_truncated(listing, size, signature_offset, signature_byte_count, { create_text_property("kind", "signature") })
				listing.data_losses_on_part_change[1] = { lost_item_description = "its signature", reason = "it only applies to the current content" }
			end
			local appended_end_offset = signature_byte_count > 0 and signature_offset >= end_offset and signature_offset or size
			if appended_end_offset > end_offset then embedded_part_list.add_embedded_part_unless_truncated(listing, size, end_offset, appended_end_offset - end_offset, { create_text_property("kind", "appended") }) end
			if signature_byte_count > 0 and signature_offset + signature_byte_count < size and signature_offset >= end_offset then embedded_part_list.add_embedded_part_unless_truncated(listing, size, signature_offset + signature_byte_count, size - signature_offset - signature_byte_count, { create_text_property("kind", "appended") }) end
			local resources_address, resources_byte_count = data_directory_count > 2 and read_number(header, data_directories_offset + 16, 4) or 0, data_directory_count > 2 and read_number(header, data_directories_offset + 20, 4) or 0
			for _, section in ipairs(sections) do
				if resources_byte_count > 0 and resources_address >= section.virtual_address and resources_address < section.virtual_address + section.section_byte_count then
					local offset_in_section = resources_address - section.virtual_address
					return find_resources(operation_sequence, file, section.from_byte + offset_in_section, math.min(section.section_byte_count - offset_in_section, MAX_RESOURCE_TABLE_BYTES), sections, function(from_byte, byte_count, properties) embedded_part_list.add_embedded_part_unless_truncated(listing, size, from_byte, byte_count, properties) end, function(error_result, error_message)
						if error_result then return fail(error_result) end
						listing.problems[#listing.problems + 1] = error_message
						continuation(listing)
					end)
				end
			end
			continuation(listing)
		end))
	end })
end
