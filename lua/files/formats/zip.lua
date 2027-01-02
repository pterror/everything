-- The format of ZIP archives, which jar, docx and epub files are, too. Section numbers refer to APPNOTE.TXT 6.3.10 of PKWARE. An empty file
-- is an empty archive.
--
-- Content that is encrypted, or compressed with another method than "deflate", cannot be read, but such entries can be renamed and are
-- kept.
local archives = require("files.archive")
local create_deflate = require("deflate")
local container_formats = require("files.container_formats")
local files = require("files.file")
local create_inflate = require("inflate")
local memories = require("bind.memory")
local zip_parts = require("files.formats.zip_parts")
local results = require("results")
local decompressed_random_access = require("files.decompressed_random_access")
local unix_permissions = require("files.unix_permissions")

--: ZipFormatDependencies = { now_ms = Function({}, { Number }), schedule = Function({ Function({}, {}), Optional(Number) }, {}), now_unix_seconds = Function({}, { Number }), memory = memories.Memory }
--: is_data_type(ZipFormatDependencies)
--: extends(ZipFormatDependencies, decompressed_random_access.InflateDependencies)
--: extends(ZipFormatDependencies, results.EventLoop)
--: local Operation = results.Operation
--: local ZipEntry = zip_parts.ZipEntry
-- first_entry_offset: Can be above 0, because a program that unpacks the archive can come before it.
-- encoded_comment: The comment of the archive, after its length in two bytes.
--: CentralDirectory = { zip_entries = List(ZipEntry), first_entry_offset = Number, encoded_comment = String }

local LOCAL_FILE_HEADER_SIGNATURE, CENTRAL_DIRECTORY_HEADER_SIGNATURE, END_OF_CENTRAL_DIRECTORY_SIGNATURE, DATA_DESCRIPTOR_SIGNATURE = zip_parts.LOCAL_FILE_HEADER_SIGNATURE, zip_parts.CENTRAL_DIRECTORY_HEADER_SIGNATURE, zip_parts.END_OF_CENTRAL_DIRECTORY_SIGNATURE, zip_parts.DATA_DESCRIPTOR_SIGNATURE
local ZIP64_END_SIGNATURE, ZIP64_END_LOCATOR_SIGNATURE = zip_parts.ZIP64_END_SIGNATURE, zip_parts.ZIP64_END_LOCATOR_SIGNATURE
local END_OF_CENTRAL_DIRECTORY_BYTES, CENTRAL_DIRECTORY_HEADER_BYTES, LOCAL_FILE_HEADER_BYTES, ZIP64_END_BYTES, ZIP64_END_LOCATOR_BYTES = 22, 46, 30, zip_parts.ZIP64_END_BYTES, 20
local MAX_COMMENT_BYTES, MAX_UINT16, MAX_UINT32 = 65535, zip_parts.MAX_UINT16, zip_parts.MAX_UINT32
local STORED, DEFLATED = zip_parts.STORED, zip_parts.DEFLATED
local IS_ENCRYPTED, HAS_DATA_DESCRIPTOR, IS_UTF8 = 1, zip_parts.HAS_DATA_DESCRIPTOR, zip_parts.IS_UTF8
local VERSION_MADE_BY_UNIX = zip_parts.VERSION_MADE_BY_UNIX
local VERSION_NEEDED, VERSION_NEEDED_FOR_ZIP64 = zip_parts.VERSION_NEEDED, zip_parts.VERSION_NEEDED_FOR_ZIP64
local S_IFDIR, S_IFREG, S_IFLNK = zip_parts.S_IFDIR, zip_parts.S_IFREG, zip_parts.S_IFLNK
-- A link with more content is shown as a special file.
local MAX_LINK_TARGET_BYTES = 65536
local ZIP64_SIZE_THRESHOLD = zip_parts.ZIP64_SIZE_THRESHOLD
local uint16_bytes_from_number, uint32_bytes_from_number, uint64_bytes_from_number, dos_time_from_unix_seconds, utf8_flag_from_path = zip_parts.uint16_bytes_from_number, zip_parts.uint32_bytes_from_number, zip_parts.uint64_bytes_from_number, zip_parts.dos_time_from_unix_seconds, zip_parts.utf8_flag_from_path

local function read_number(bytes, position, byte_count)
	--: is(bytes, String)
	--: is(position, Number)
	--: is(byte_count, Number)
	--: returns(Number)
	local value = 0
	for i = position + byte_count - 1, position, -1 do value = value * 256 + (bytes:byte(i) or 0) end
	return value
end
local function get_unix_mode(entry)
	--: is(entry, ZipEntry)
	--: returns(Number)
	return math.floor(entry.version_made_by / 256) == 3 and math.floor(entry.external_file_attributes / 65536) or 0
end
local function get_file_type(entry)
	--: is(entry, ZipEntry)
	--: returns(Number)
	local unix_mode = get_unix_mode(entry)
	return unix_mode - unix_mode % 0x1000
end
-- Returns nil if the archive does not contain the time in UTC. The MS-DOS time (4.4.6) is not used, because its time zone is unknown.
--
-- "UT" (extrafld.txt of Info-ZIP): The first bit says that there is a modification time. NTFS (4.5.5, 0x000a): After 4 reserved bytes,
-- attribute 1 begins with the modification time in steps of 100 ns since 1601.
local function find_changed_at_unix_seconds(extra_field)
	--: is(extra_field, String)
	--: returns(Optional(Number))
	local position = 1
	while position + 4 <= #extra_field do
		local size = read_number(extra_field, position + 2, 2)
		if extra_field:sub(position, position + 1) == "UT" and size >= 5 and read_number(extra_field, position + 4, 1) % 2 == 1 then return read_number(extra_field, position + 5, 4) end
		if read_number(extra_field, position, 2) == 10 and size >= 16 and read_number(extra_field, position + 8, 2) == 1 and read_number(extra_field, position + 10, 2) >= 8 then return read_number(extra_field, position + 12, 8) / 1e7 - 11644473600 end
		position = position + 4 + size
	end
	return nil
end
-- Returns the extra field without the ZIP64 field (4.5.3), and the content of that field or nil.
local function split_off_zip64_field(extra_field)
	--: is(extra_field, String)
	--: returns(String, Optional(String))
	local position, other_fields, zip64_field = 1, {}, nil
	--: is(other_fields, List(String)); is(zip64_field, Optional(String))
	while position + 4 <= #extra_field + 1 do
		local size = read_number(extra_field, position + 2, 2)
		if extra_field:sub(position, position + 1) == "\1\0" then zip64_field = extra_field:sub(position + 4, position + 3 + size) else other_fields[#other_fields + 1] = extra_field:sub(position, position + 3 + size) end
		position = position + 4 + size
	end
	other_fields[#other_fields + 1] = extra_field:sub(position)
	return table.concat(other_fields), zip64_field
end

local function parse_central_directory(central_directory_bytes, entry_count, prepended_byte_count, central_directory_offset)
	--: is(central_directory_bytes, String)
	--: is(entry_count, Number)
	--: is(prepended_byte_count, Number)
	--: is(central_directory_offset, Number)
	--: returns(Optional(CentralDirectory), Optional(String))
	local zip_entries, header_start = {}, 1
	--: is(zip_entries, List(ZipEntry))
	for i = 1, entry_count do
		local name_byte_count, extra_field_byte_count, comment_byte_count = read_number(central_directory_bytes, header_start + 28, 2), read_number(central_directory_bytes, header_start + 30, 2), read_number(central_directory_bytes, header_start + 32, 2)
		local extra_field_start = header_start + CENTRAL_DIRECTORY_HEADER_BYTES + name_byte_count
		local next_header_start = extra_field_start + extra_field_byte_count + comment_byte_count
		if central_directory_bytes:sub(header_start, header_start + 3) ~= CENTRAL_DIRECTORY_HEADER_SIGNATURE or next_header_start > #central_directory_bytes + 1 then return nil, "its central directory is truncated" end
		local extra_field, zip64_field = split_off_zip64_field(central_directory_bytes:sub(extra_field_start, extra_field_start + extra_field_byte_count - 1))
		local compressed_size, uncompressed_size, local_header_offset = read_number(central_directory_bytes, header_start + 20, 4), read_number(central_directory_bytes, header_start + 24, 4), read_number(central_directory_bytes, header_start + 42, 4)
		if zip64_field then
			local field_start = 1
			local function read_zip64_value(value)
				--: is(value, Number)
				--: returns(Number)
				if value ~= MAX_UINT32 then return value end
				field_start = field_start + 8
				return read_number(zip64_field, field_start - 8, 8)
			end
			uncompressed_size = read_zip64_value(uncompressed_size)
			compressed_size = read_zip64_value(compressed_size)
			local_header_offset = read_zip64_value(local_header_offset)
		end
		zip_entries[i] = { path = central_directory_bytes:sub(header_start + CENTRAL_DIRECTORY_HEADER_BYTES, extra_field_start - 1), version_made_by = read_number(central_directory_bytes, header_start + 4, 2), version_needed_to_extract = read_number(central_directory_bytes, header_start + 6, 2), general_purpose_flags = read_number(central_directory_bytes, header_start + 8, 2), compression_method = read_number(central_directory_bytes, header_start + 10, 2),
			last_mod_time_and_date = central_directory_bytes:sub(header_start + 12, header_start + 15), crc = read_number(central_directory_bytes, header_start + 16, 4), compressed_size = compressed_size, uncompressed_size = uncompressed_size, extra_field = extra_field, comment = central_directory_bytes:sub(extra_field_start + extra_field_byte_count, next_header_start - 1), internal_file_attributes = read_number(central_directory_bytes, header_start + 36, 2),
			external_file_attributes = read_number(central_directory_bytes, header_start + 38, 4), local_header_offset = prepended_byte_count + local_header_offset, next_entry_offset = central_directory_offset }
		header_start = next_header_start
	end
	local entries_by_offset = {}
	--: is(entries_by_offset, List(ZipEntry))
	for i, entry in ipairs(zip_entries) do entries_by_offset[i] = entry end
	table.sort(entries_by_offset, function(a, b) return a.local_header_offset < b.local_header_offset end)
	for i, entry in ipairs(entries_by_offset) do
		local following_entry = entries_by_offset[i + 1]
		if following_entry then entry.next_entry_offset = following_entry.local_header_offset end
		if entry.local_header_offset < 0 or entry.local_header_offset + LOCAL_FILE_HEADER_BYTES + #entry.path + entry.compressed_size > entry.next_entry_offset then return nil, "entries overlap or are missing" end
	end
	local first_entry = entries_by_offset[1]
	return { zip_entries = zip_entries, first_entry_offset = first_entry and first_entry.local_header_offset or central_directory_offset, encoded_comment = "" }, nil
end

return function(event_loop)
	--: is(event_loop, ZipFormatDependencies)
	--: returns(container_formats.ContainerFormat)
	local deflate, inflate = create_deflate(event_loop.memory), create_inflate(event_loop.memory)
	local directory_by_listing = weak_map() --: is(directory_by_listing, Map(archives.ArchiveListing, CentralDirectory))
	local entry_by_item = weak_map() --: is(entry_by_item, Map(archives.ArchiveItem, ZipEntry))

	-- continuation(entry_count, central_directory_byte_count, central_directory_offset, prepended_byte_count, encoded_comment):
	--   prepended_byte_count is how much was put before the archive without correcting its offsets.
	local function read_end_of_central_directory(operation_sequence, file, on_failed, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(file, files.File)
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ Number, Number, Number, Number, String }, {}))
		--: returns()
		operation_sequence.set_current_operation(files.find_file_size(file, function(size_result)
			if size_result.discriminator ~= "done" then return on_failed(size_result) end
			local file_size = size_result.value
			if file_size == 0 then return continuation(0, 0, 0, 0, "\0\0") end
			local tail_byte_count = math.min(file_size, END_OF_CENTRAL_DIRECTORY_BYTES + MAX_COMMENT_BYTES + ZIP64_END_LOCATOR_BYTES)
			operation_sequence.set_current_operation(file.read_part({ from_byte = file_size - tail_byte_count, byte_count = tail_byte_count }, function(read_result)
				if read_result.discriminator ~= "done" then return on_failed(read_result) end
				local tail_bytes, end_record_start = read_result.value, nil
				--: is(end_record_start, Optional(Number))
				for i = #tail_bytes - END_OF_CENTRAL_DIRECTORY_BYTES + 1, 1, -1 do
					if tail_bytes:sub(i, i + 3) == END_OF_CENTRAL_DIRECTORY_SIGNATURE and i + END_OF_CENTRAL_DIRECTORY_BYTES - 1 + read_number(tail_bytes, i + 20, 2) == #tail_bytes then
						end_record_start = i
						break
					end
				end
				if not end_record_start then return on_failed(results.failed("it isn't a ZIP archive, or it's incomplete")) end
				local position = end_record_start
				local entry_count, central_directory_byte_count, stored_directory_offset, encoded_comment = read_number(tail_bytes, position + 10, 2), read_number(tail_bytes, position + 12, 4), read_number(tail_bytes, position + 16, 4), tail_bytes:sub(position + 20)
				local end_record_offset = file_size - tail_byte_count + position - 1
				if tail_bytes:sub(position - ZIP64_END_LOCATOR_BYTES, position - ZIP64_END_LOCATOR_BYTES + 3) ~= ZIP64_END_LOCATOR_SIGNATURE then
					local central_directory_offset = end_record_offset - central_directory_byte_count
					if central_directory_offset < stored_directory_offset then return on_failed(results.failed("this ZIP archive is incomplete")) end
					return continuation(entry_count, central_directory_byte_count, central_directory_offset, central_directory_offset - stored_directory_offset, encoded_comment)
				end
				-- The ZIP64 end record comes directly before its locator, unless it has an extensible data sector (4.3.14, 4.3.15).
				local stored_zip64_end_offset = read_number(tail_bytes, position - ZIP64_END_LOCATOR_BYTES + 8, 8)
				local function read_zip64_end(zip64_end_offset, on_not_found)
					--: is(zip64_end_offset, Number)
					--: is(on_not_found, Function({}, {}))
					--: returns()
					if zip64_end_offset < 0 or zip64_end_offset + ZIP64_END_BYTES > end_record_offset then return on_not_found() end
					operation_sequence.set_current_operation(file.read_part({ from_byte = zip64_end_offset, byte_count = ZIP64_END_BYTES }, function(zip64_result)
						if zip64_result.discriminator ~= "done" then return on_failed(zip64_result) end
						local zip64_end = zip64_result.value
						if zip64_end:sub(1, 4) ~= ZIP64_END_SIGNATURE then return on_not_found() end
						local zip64_directory_byte_count, zip64_directory_offset = read_number(zip64_end, 41, 8), read_number(zip64_end, 49, 8)
						local central_directory_offset = zip64_end_offset - zip64_directory_byte_count
						if central_directory_offset < zip64_directory_offset then return on_failed(results.failed("this ZIP archive is incomplete")) end
						continuation(read_number(zip64_end, 33, 8), zip64_directory_byte_count, central_directory_offset, central_directory_offset - zip64_directory_offset, encoded_comment)
					end))
				end
				read_zip64_end(end_record_offset - ZIP64_END_LOCATOR_BYTES - ZIP64_END_BYTES, function()
					read_zip64_end(stored_zip64_end_offset, function() on_failed(results.failed("this ZIP archive is incomplete")) end)
				end)
			end))
		end))
	end

	-- The name and the extra field in the local file header can have other lengths than in the central directory.
	local function find_content_offset(operation_sequence, file, entry, on_failed, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(file, files.File)
		--: is(entry, ZipEntry)
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ Number }, {}))
		--: returns()
		operation_sequence.set_current_operation(file.read_part({ from_byte = entry.local_header_offset, byte_count = LOCAL_FILE_HEADER_BYTES }, function(header_result)
			if header_result.discriminator ~= "done" then return on_failed(header_result) end
			local content_offset = entry.local_header_offset + LOCAL_FILE_HEADER_BYTES + read_number(header_result.value, 27, 2) + read_number(header_result.value, 29, 2)
			if header_result.value:sub(1, 4) ~= LOCAL_FILE_HEADER_SIGNATURE or content_offset + entry.compressed_size > entry.next_entry_offset then return on_failed(results.failed("it's damaged: its local file header doesn't match the central directory")) end
			continuation(content_offset)
		end))
	end

	local function open_item_content(file, item)
		--: is(file, files.File)
		--: is(item, archives.ArchiveItem)
		--: returns(archives.ArchiveItemContent)
		local entry = assert(entry_by_item[item])
		local read_error = entry.general_purpose_flags % 2 == IS_ENCRYPTED and "it's encrypted" or entry.compression_method ~= STORED and entry.compression_method ~= DEFLATED and "its compression method isn't supported" or nil
		if read_error then return { unpacked_bytes_before_item = nil, read_part = function(_, callback) return results.deliver_later(event_loop, callback, results.failed(read_error)) end } end
		if entry.compression_method == STORED then
			local content_offset, crc, checked_byte_count = nil, 0, 0
			--: is(content_offset, Optional(Number))
			local function read_part(range, callback)
				--: is(range, files.Range)
				--: is(callback, results.ResultCallback(String))
				--: returns(Operation)
				local operation_sequence, byte_count = results.create_operation_sequence(), math.max(0, math.min(range.byte_count, entry.uncompressed_size - range.from_byte))
				local function read_content(found_offset)
					--: is(found_offset, Number)
					--: returns()
					content_offset = found_offset
					operation_sequence.set_current_operation(file.read_part({ from_byte = found_offset + range.from_byte, byte_count = byte_count }, function(read_result)
						if read_result.discriminator ~= "done" then return callback(read_result) end
						if #read_result.value ~= byte_count then return callback(results.failed("the archive is incomplete")) end
						if checked_byte_count ~= range.from_byte or entry.compressed_size ~= entry.uncompressed_size then return callback(read_result) end
						-- The checksum can only be checked if the content is read in order from the beginning.
						decompressed_random_access.process_in_steps(event_loop, operation_sequence, read_result.value, function(slice)
							crc, checked_byte_count = inflate.crc32(crc, slice) % 2 ^ 32, checked_byte_count + #slice
							return nil
						end, function()
							if operation_sequence.is_canceled() then
								checked_byte_count = -1
								return callback({ discriminator = "stopped" })
							end
							if checked_byte_count == entry.uncompressed_size and crc ~= entry.crc then callback(results.failed("it's damaged: the checksum doesn't match")) else callback(read_result) end
						end)
					end))
				end
				if content_offset then read_content(content_offset) else find_content_offset(operation_sequence, file, entry, callback, read_content) end
				return operation_sequence.operation
			end
			return { read_part = read_part, unpacked_bytes_before_item = file.unpacked_bytes_before_start and file.unpacked_bytes_before_start + entry.local_header_offset }
		end
		local function open_stream()
			--: returns(decompressed_random_access.ChunkStream)
			local inflate_stream = nil
			--: is(inflate_stream, Optional(decompressed_random_access.ChunkStream))
			return { read_next_chunk = function(callback)
				local operation_sequence = results.create_operation_sequence()
				local function read_next_chunk(opened_stream)
					--: is(opened_stream, decompressed_random_access.ChunkStream)
					--: returns()
					operation_sequence.set_current_operation(opened_stream.read_next_chunk(callback))
				end
				if inflate_stream then read_next_chunk(inflate_stream) else
					find_content_offset(operation_sequence, file, entry, callback, function(content_offset)
						-- The decompressor takes gzip data, so put a gzip header and trailer around the content (RFC 1952).
						local new_stream = decompressed_random_access.create_inflate_stream(event_loop, file, content_offset, entry.compressed_size, "\31\139\8\0\0\0\0\0\0\255", uint32_bytes_from_number(entry.crc) .. uint32_bytes_from_number(entry.uncompressed_size % 2 ^ 32))
						inflate_stream = new_stream
						read_next_chunk(new_stream)
					end)
				end
				return operation_sequence.operation
			end, close_chunk_stream = function() if inflate_stream then inflate_stream.close_chunk_stream() end end }
		end
		return { read_part = decompressed_random_access.create_range_reader(event_loop, open_stream, entry.uncompressed_size), unpacked_bytes_before_item = (file.unpacked_bytes_before_start or 0) + (file.unpacked_bytes_before_start and entry.local_header_offset or 0) }
	end

	local function list_items(operation_sequence, file, on_failed, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(file, files.File)
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ archives.ArchiveListing }, {}))
		--: returns()
		read_end_of_central_directory(operation_sequence, file, on_failed, function(entry_count, central_directory_byte_count, central_directory_offset, prepended_byte_count, encoded_comment)
			if entry_count > archives.MAX_ITEMS or files.find_size_error(central_directory_byte_count) then return on_failed(results.failed("it contains too many files to list")) end
			operation_sequence.set_current_operation(file.read_part({ from_byte = central_directory_offset, byte_count = math.max(1, central_directory_byte_count) }, function(directory_result)
				if directory_result.discriminator ~= "done" then return on_failed(directory_result) end
				local directory, error_message = parse_central_directory(directory_result.value, entry_count, prepended_byte_count, central_directory_offset)
				if not directory then return on_failed(results.failed("this ZIP archive is damaged: " .. (error_message or ""))) end
				directory.encoded_comment = encoded_comment
				local items, links, data_losses, is_signed = {}, {}, {}, false
				--: is(items, List(archives.ArchiveItem)); is(links, List(archives.ArchiveItem)); is(data_losses, List(results.DataLoss))
				for i, entry in ipairs(directory.zip_entries) do
					local file_type = get_file_type(entry)
					local item = { path = entry.path, discriminator = "file", size_bytes = entry.uncompressed_size, changed_at_unix_seconds = find_changed_at_unix_seconds(entry.extra_field), is_program = math.floor(get_unix_mode(entry) / 64) % 2 == 1, link_target = nil, file_id = nil } --: is(item, archives.ArchiveItem)
					if entry.path:sub(-1) == "/" or file_type == S_IFDIR then item.discriminator = "folder" elseif file_type == S_IFLNK then item.discriminator = "link" end
					entry_by_item[item], items[i] = entry, item
					if item.discriminator == "link" then links[#links + 1] = item end
					local uppercase_path = entry.path:upper()
					for _, signature_extension in ipairs({ "RSA", "DSA", "EC", "SF" }) do is_signed = is_signed or uppercase_path:find("^META%-INF/[^/]*%." .. signature_extension .. "$") ~= nil end
					is_signed = is_signed or entry.path:find("^_xmlsignatures/") ~= nil
				end
				local listing = { items = items, problems = {}, data_losses_on_archive_change = data_losses } --: is(listing, archives.ArchiveListing)
				directory_by_listing[listing] = directory
				local function finish_listing()
					if is_signed then data_losses[1] = { lost_item_description = "its signature", reason = "it only applies to the current content" } end
					continuation(listing)
				end
				-- The signature of an APK comes directly before the central directory.
				local link_index = 0
				local function read_next_link_target()
					--: returns()
					link_index = link_index + 1
					local link = links[link_index]
					if link then
						if (link.size_bytes or 0) > MAX_LINK_TARGET_BYTES then
							link.discriminator = "other"
							return read_next_link_target()
						end
						return operation_sequence.set_current_operation(open_item_content(file, link).read_part({ from_byte = 0, byte_count = MAX_LINK_TARGET_BYTES }, function(read_result)
							if read_result.discriminator == "done" then link.link_target = read_result.value else link.discriminator = "other" end
							read_next_link_target()
						end))
					end
					if is_signed or central_directory_offset < 16 or #directory.zip_entries == 0 then return finish_listing() end
					operation_sequence.set_current_operation(file.read_part({ from_byte = central_directory_offset - 16, byte_count = 16 }, function(read_result)
						if read_result.discriminator ~= "done" then return on_failed(read_result) end
						is_signed = read_result.value == "APK Sig Block 42"
						finish_listing()
					end))
				end
				read_next_link_target()
			end))
		end)
	end

	-- continuation(entry, compressed_chunks): The caller sets the path, time, flags and attributes of the entry.
	local function compress_item(operation_sequence, added_item, on_failed, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(added_item, archives.AddedItem)
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ ZipEntry, List(String) }, {}))
		--: returns()
		local uncompressed_bytes = added_item.discriminator == "link" and added_item.link_target or added_item.content or ""
		local compressed_chunks, compressed_size, crc, processed_byte_count = {}, 0, 0, 0
		--: is(compressed_chunks, List(String))
		decompressed_random_access.process_in_steps(event_loop, operation_sequence, uncompressed_bytes, function(slice)
			processed_byte_count = processed_byte_count + #slice
			-- crc32 can return a negative number.
			crc = inflate.crc32(crc, slice) % 2 ^ 32
			-- Stop compressing if it hardly helps, as with videos and pictures.
			if processed_byte_count == #slice or compressed_size < (processed_byte_count - #slice) * 0.95 then
				local compressed_chunk = deflate.deflate_chunk(slice, processed_byte_count >= #uncompressed_bytes)
				compressed_chunks[#compressed_chunks + 1], compressed_size = compressed_chunk, compressed_size + #compressed_chunk
			else compressed_size = math.huge end
			return nil
		end, function()
			if operation_sequence.is_canceled() then return on_failed({ discriminator = "stopped" }) end
			local compression_method = DEFLATED
			if compressed_size >= #uncompressed_bytes then compressed_chunks, compressed_size, compression_method = { uncompressed_bytes }, #uncompressed_bytes, STORED end
			continuation({ path = added_item.path, version_made_by = VERSION_MADE_BY_UNIX, version_needed_to_extract = VERSION_NEEDED, general_purpose_flags = 0, compression_method = compression_method, last_mod_time_and_date = "", crc = crc, compressed_size = compressed_size, uncompressed_size = #uncompressed_bytes, extra_field = "", comment = "", internal_file_attributes = 0, external_file_attributes = 0, local_header_offset = 0, next_entry_offset = 0 }, compressed_chunks)
		end)
	end

	local function encode_change(operation_sequence, change, on_failed, continuation)
		--: is(operation_sequence, results.OperationSequenceWithProgress)
		--: is(change, archives.ArchiveChange)
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ archives.ArchiveChangeWriter }, {}))
		--: returns()
		local directory = assert(directory_by_listing[change.listing])
		local segments_before_content, central_directory_headers, archive_offset, added_item = { archives.create_range_segment(0, directory.first_entry_offset) }, {}, directory.first_entry_offset, change.added_item
		--: is(segments_before_content, List(archives.ArchiveSegment)); is(central_directory_headers, List(String))
		local entry_count = 0
		local function add_segment(segment)
			--: is(segment, archives.ArchiveSegment)
			--: returns()
			segments_before_content[#segments_before_content + 1] = segment
			archive_offset = archive_offset + segment.byte_count
		end
		local function add_central_directory_header(entry, path, local_header_offset)
			--: is(entry, ZipEntry)
			--: is(path, String)
			--: is(local_header_offset, Number)
			--: returns()
			entry_count = entry_count + 1
			central_directory_headers[#central_directory_headers + 1] = zip_parts.encode_central_directory_header(entry, path, local_header_offset)
		end
		local function encode_archive_end(central_directory_offset)
			--: is(central_directory_offset, Number)
			--: returns(List(archives.ArchiveSegment))
			return { archives.segment_from_bytes(zip_parts.encode_central_directory_end(entry_count, table.concat(central_directory_headers), central_directory_offset, directory.encoded_comment)) }
		end

		local function encode_added_item()
			if not added_item then return continuation({ segments_before_content = segments_before_content, encode_content_chunk = function() return "" end, get_segments_after_content = function() return encode_archive_end(archive_offset) end, archive_size_bytes = nil }) end
			local is_folder, item = added_item.discriminator == "folder", added_item
			local path = is_folder and item.path .. "/" or item.path
			if #path > MAX_UINT16 then return on_failed(results.failed("the name is too long for a ZIP archive")) end
			local now_unix_seconds = math.floor(event_loop.now_unix_seconds())
			local dos_time, extra_field = dos_time_from_unix_seconds(now_unix_seconds), "UT" .. uint16_bytes_from_number(5) .. "\1" .. uint32_bytes_from_number(now_unix_seconds)
			local unix_mode = is_folder and S_IFDIR + 493 or item.discriminator == "link" and S_IFLNK + 511 or S_IFREG + (item.is_program and 493 or 420)
			-- 4.4.15: The lower 16 bits are MS-DOS attributes, where 16 is a folder.
			local external_file_attributes = unix_mode * 65536 + (is_folder and 16 or 0)
			if item.discriminator ~= "file" or item.content then
				return compress_item(operation_sequence, item, on_failed, function(entry, compressed_chunks)
					entry.last_mod_time_and_date, entry.extra_field, entry.external_file_attributes, entry.general_purpose_flags = dos_time, extra_field, external_file_attributes, utf8_flag_from_path(path)
					local local_header_offset = archive_offset
					add_segment(archives.segment_from_bytes(LOCAL_FILE_HEADER_SIGNATURE .. uint16_bytes_from_number(VERSION_NEEDED) .. uint16_bytes_from_number(entry.general_purpose_flags) .. uint16_bytes_from_number(entry.compression_method) .. dos_time .. uint32_bytes_from_number(entry.crc) .. uint32_bytes_from_number(entry.compressed_size) .. uint32_bytes_from_number(entry.uncompressed_size) .. uint16_bytes_from_number(#path) .. uint16_bytes_from_number(#extra_field) .. path .. extra_field))
					for _, compressed_chunk in ipairs(compressed_chunks) do add_segment(archives.segment_from_bytes(compressed_chunk)) end
					add_central_directory_header(entry, path, local_header_offset)
					continuation({ segments_before_content = segments_before_content, encode_content_chunk = function() return "" end, get_segments_after_content = function() return encode_archive_end(archive_offset) end, archive_size_bytes = nil })
				end)
			end
			-- The sizes follow the content in a data descriptor (4.3.9). They have 8 bytes if the header has a ZIP64 field.
			local is_zip64 = (item.size_bytes or MAX_UINT32) > ZIP64_SIZE_THRESHOLD
			local zip64_field = is_zip64 and "\1\0" .. uint16_bytes_from_number(16) .. ("\0"):rep(16) or ""
			local entry = { path = path, version_made_by = VERSION_MADE_BY_UNIX, version_needed_to_extract = is_zip64 and VERSION_NEEDED_FOR_ZIP64 or VERSION_NEEDED, general_purpose_flags = HAS_DATA_DESCRIPTOR + utf8_flag_from_path(path), compression_method = DEFLATED, last_mod_time_and_date = dos_time, crc = 0, compressed_size = 0, uncompressed_size = 0, extra_field = extra_field, comment = "", internal_file_attributes = 0, external_file_attributes = external_file_attributes, local_header_offset = 0, next_entry_offset = 0 } --: is(entry, ZipEntry)
			local local_header_offset, size_placeholder = archive_offset, is_zip64 and uint32_bytes_from_number(MAX_UINT32) or uint32_bytes_from_number(0)
			add_segment(archives.segment_from_bytes(LOCAL_FILE_HEADER_SIGNATURE .. uint16_bytes_from_number(entry.version_needed_to_extract) .. uint16_bytes_from_number(entry.general_purpose_flags) .. uint16_bytes_from_number(DEFLATED) .. dos_time .. uint32_bytes_from_number(0) .. size_placeholder .. size_placeholder .. uint16_bytes_from_number(#path) .. uint16_bytes_from_number(#zip64_field + #extra_field) .. path .. zip64_field .. extra_field))
			continuation({ segments_before_content = segments_before_content, archive_size_bytes = nil, encode_content_chunk = function(chunk)
				local compressed_chunk = deflate.deflate_chunk(chunk, false)
				entry.crc, entry.uncompressed_size, entry.compressed_size = inflate.crc32(entry.crc, chunk) % 2 ^ 32, entry.uncompressed_size + #chunk, entry.compressed_size + #compressed_chunk
				return compressed_chunk
			end, get_segments_after_content = function()
				local last_chunk = deflate.deflate_chunk("", true)
				entry.compressed_size = entry.compressed_size + #last_chunk
				local encoded_sizes = is_zip64 and uint64_bytes_from_number(entry.compressed_size) .. uint64_bytes_from_number(entry.uncompressed_size) or uint32_bytes_from_number(entry.compressed_size) .. uint32_bytes_from_number(entry.uncompressed_size)
				local bytes_after_content = last_chunk .. DATA_DESCRIPTOR_SIGNATURE .. uint32_bytes_from_number(entry.crc) .. encoded_sizes
				add_central_directory_header(entry, path, local_header_offset)
				local segments = encode_archive_end(archive_offset + entry.compressed_size - #last_chunk + #bytes_after_content)
				table.insert(segments, 1, archives.segment_from_bytes(bytes_after_content))
				return segments
			end })
		end

		local function encode_kept_items(first_index)
			--: is(first_index, Number)
			--: returns()
			if operation_sequence.is_canceled() then return on_failed({ discriminator = "stopped" }) end
			for i = first_index, #change.kept_items do
				local kept_item = change.kept_items[i]
				if not kept_item then break end
				local entry, path, is_program = assert(entry_by_item[kept_item.item]), kept_item.new_path, kept_item.new_is_program
				if is_program ~= nil then
					local unix_mode = get_unix_mode(entry)
					if unix_mode == 0 then unix_mode = S_IFREG + 420 end
					local new_mode = unix_permissions.get_unix_mode_with_execute_permissions(unix_mode, is_program)
					local external_file_attributes = new_mode * 65536 + entry.external_file_attributes % 65536
					entry = { path = entry.path, version_made_by = VERSION_MADE_BY_UNIX, version_needed_to_extract = entry.version_needed_to_extract, general_purpose_flags = entry.general_purpose_flags, compression_method = entry.compression_method, last_mod_time_and_date = entry.last_mod_time_and_date, crc = entry.crc, compressed_size = entry.compressed_size, uncompressed_size = entry.uncompressed_size, extra_field = entry.extra_field,
						comment = entry.comment, internal_file_attributes = entry.internal_file_attributes, external_file_attributes = external_file_attributes, local_header_offset = entry.local_header_offset, next_entry_offset = entry.next_entry_offset }
				end
				if not path then
					add_central_directory_header(entry, entry.path, archive_offset)
					add_segment(archives.create_range_segment(entry.local_header_offset, entry.next_entry_offset - entry.local_header_offset))
				else
					local new_path = entry.path:sub(-1) == "/" and path .. "/" or path
					-- The local file header contains the name, too (4.3.7).
					return operation_sequence.set_current_operation(change.file.read_part({ from_byte = entry.local_header_offset, byte_count = LOCAL_FILE_HEADER_BYTES }, function(read_result)
						if read_result.discriminator ~= "done" then return on_failed(read_result) end
						local local_header = read_result.value
						local extra_field_offset = entry.local_header_offset + LOCAL_FILE_HEADER_BYTES + read_number(local_header, 27, 2)
						if local_header:sub(1, 4) ~= LOCAL_FILE_HEADER_SIGNATURE or extra_field_offset > entry.next_entry_offset then return on_failed(results.failed("the archive is damaged")) end
						-- 4.4.4: The flag says that the name is UTF-8. It also applies to the comment, which stays as it is.
						local general_purpose_flags = entry.general_purpose_flags
						if utf8_flag_from_path(new_path) > 0 and math.floor(general_purpose_flags / IS_UTF8) % 2 == 0 then general_purpose_flags = general_purpose_flags + IS_UTF8 end
						add_central_directory_header({ path = new_path, version_made_by = entry.version_made_by, version_needed_to_extract = entry.version_needed_to_extract, general_purpose_flags = general_purpose_flags, compression_method = entry.compression_method, last_mod_time_and_date = entry.last_mod_time_and_date, crc = entry.crc, compressed_size = entry.compressed_size, uncompressed_size = entry.uncompressed_size, extra_field = entry.extra_field,
							comment = entry.comment, internal_file_attributes = entry.internal_file_attributes, external_file_attributes = entry.external_file_attributes, local_header_offset = 0, next_entry_offset = 0 }, new_path, archive_offset)
						add_segment(archives.segment_from_bytes(local_header:sub(1, 6) .. uint16_bytes_from_number(general_purpose_flags) .. local_header:sub(9, 26) .. uint16_bytes_from_number(#new_path) .. local_header:sub(29, 30) .. new_path))
						add_segment(archives.create_range_segment(extra_field_offset, entry.next_entry_offset - extra_field_offset))
						encode_kept_items(i + 1)
					end))
				end
			end
			encode_added_item()
		end
		encode_kept_items(1)
	end

	local function is_recognized(file, callback)
		--: is(file, files.File)
		--: is(callback, results.ResultCallback(Boolean))
		--: returns(Operation)
		if file.size_bytes == 0 then return results.deliver_later(event_loop, callback, results.success(false)) end
		if not file.size_bytes then
			-- The end of a file with an unknown size can only be found by reading all of it.
			return file.read_part({ from_byte = 0, byte_count = 4 }, function(read_result)
				if read_result.discriminator == "done" then callback(results.success(read_result.value == LOCAL_FILE_HEADER_SIGNATURE or read_result.value == END_OF_CENTRAL_DIRECTORY_SIGNATURE)) else callback(read_result) end
			end)
		end
		local operation_sequence = results.create_operation_sequence()
		read_end_of_central_directory(operation_sequence, file, function(error_result) if error_result.discriminator == "failed" then callback(results.success(false)) else callback(error_result) end end, function() callback(results.success(true)) end)
		return operation_sequence.operation
	end

	return archives.create_archive_format({ event_loop = event_loop, codec = { name = "ZIP", needs_size_in_advance = false, can_write_in_chunks = true, can_store_links = true, can_store_is_program = true, can_store_hard_links = false, is_recognized = is_recognized, list_items = list_items, open_item_content = open_item_content, encode_change = encode_change } })
end
