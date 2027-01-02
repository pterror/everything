-- The format of tar archives: POSIX ustar and pax (IEEE Std 1003.1-2024, "pax"), and the long names and large numbers of GNU tar. An empty
-- file is an empty archive.
--
-- A tar archive has no directory, so listing it reads all of it. Sparse files of GNU tar are listed, but cannot be read. Changing an
-- archive drops what follows its end.
local archives = require("files.archive")
local container_formats = require("files.container_formats")
local files = require("files.file")
local tar_headers = require("files.formats.tar_headers")
local results = require("results")
local unix_permissions = require("files.unix_permissions")

--: local Operation = results.Operation
local EventLoopWithUnixTime = {} --: is_interface(EventLoopWithUnixTime)
function EventLoopWithUnixTime.now_ms()
	--: returns(Number)
end
function EventLoopWithUnixTime.schedule(handler, time_ms)
	--: is(handler, Function({}, {})); is(time_ms, Optional(Number))
	--: returns()
end
function EventLoopWithUnixTime.now_unix_seconds()
	--: returns(Number)
end
--: extends(EventLoopWithUnixTime, results.EventLoop)
-- entry_offset: Where the headers that only apply to this entry begin.
-- pax_records: Only those of this entry, without the global ones.
-- content_item: For a hard link, the item that has the content.
-- link_target: Only set for a hard link to a symbolic link.
--: TarEntry = { header = String, pax_records = Map(String, String), entry_offset = Number, content_offset = Number, content_byte_count = Number, next_entry_offset = Number, stored_path = String, content_item = Optional(archives.ArchiveItem), read_error = Optional(String), link_target = Optional(String) }
-- Either an entry, or a global pax header, which is always kept. Only the latter has a global_header_byte_count above 0.
--: TarBlock = { item = Optional(archives.ArchiveItem), block_offset = Number, global_header_byte_count = Number }

local BLOCK_BYTES = tar_headers.BLOCK_BYTES
local READ_AHEAD_BYTES = 131072
-- A larger extended header counts as damage.
local MAX_EXTENDED_HEADER_BYTES = 2 ^ 22
local MAX_USTAR_SIZE = tar_headers.MAX_USTAR_SIZE
local NAME_FIELD, PREFIX_FIELD, LINK_NAME_FIELD = { 0, 100 }, { 345, 155 }, { 157, 100 }
--: is(NAME_FIELD, List(Number)); is(PREFIX_FIELD, List(Number)); is(LINK_NAME_FIELD, List(Number))
local FILE_TYPE, HARD_LINK_TYPE, LINK_TYPE, FOLDER_TYPE = tar_headers.FILE_TYPE, tar_headers.HARD_LINK_TYPE, tar_headers.LINK_TYPE, tar_headers.FOLDER_TYPE
local replace_field, calculate_checksum, create_padding, create_header, encode_header = tar_headers.replace_field, tar_headers.calculate_checksum, tar_headers.create_padding, tar_headers.create_header, tar_headers.encode_header

local function read_text_field(header, field_range)
	--: is(header, String)
	--: is(field_range, List(Number))
	--: returns(String)
	local field_offset, field_byte_count = field_range[1] or 0, field_range[2] or 0
	return header:sub(field_offset + 1, field_offset + field_byte_count):match("^[^%z]*") or ""
end
local function read_number_field(header, field_offset, field_byte_count)
	--: is(header, String); is(field_offset, Number); is(field_byte_count, Number)
	--: returns(Number)
	if (header:byte(field_offset + 1) or 0) < 128 then return tonumber(header:sub(field_offset + 1, field_offset + field_byte_count):match("^[%s%z]*([0-7]+)") or "0", 8) or 0 end
	-- GNU: A binary number after the first bit, which marks it.
	local value = (header:byte(field_offset + 1) or 0) % 64
	for i = 2, field_byte_count do value = value * 256 + (header:byte(field_offset + i) or 0) end
	return value
end
local function is_header(header)
	--: is(header, String)
	--: returns(Boolean)
	return #header == BLOCK_BYTES and header:find("[^%z]") ~= nil and read_number_field(header, 148, 8) == calculate_checksum(header)
end

local function parse_pax_records(encoded_records)
	--: is(encoded_records, String)
	--: returns(Optional(Map(String, String)))
	local pax_records, record_start = {}, 1
	--: is(pax_records, Map(String, String))
	while record_start <= #encoded_records do
		local length, name_start = encoded_records:match("^(%d+) ()", record_start)
		local record_byte_count = tonumber(length or "") or 0
		if not name_start or record_byte_count == 0 or encoded_records:sub(record_start + record_byte_count - 1, record_start + record_byte_count - 1) ~= "\n" then return nil end
		local name, value = encoded_records:sub(name_start, record_start + record_byte_count - 2):match("^([^=]*)=(.*)$")
		if name and value then pax_records[name] = value end
		record_start = record_start + record_byte_count
	end
	return pax_records
end

local function header_with_program_mode(header, is_program)
	--: is(header, String); is(is_program, Boolean)
	--: returns(String)
	local mode = read_number_field(header, 100, 8)
	local new_mode = unix_permissions.get_unix_mode_with_execute_permissions(mode, is_program)
	return replace_field(header, 100, ("%07o\0"):format(new_mode % 8 ^ 7))
end


return function(event_loop)
	--: is(event_loop, EventLoopWithUnixTime)
	--: returns(container_formats.ContainerFormat)
	local blocks_by_listing = weak_map() --: is(blocks_by_listing, Map(archives.ArchiveListing, List(TarBlock)))
	local entry_by_item = weak_map() --: is(entry_by_item, Map(archives.ArchiveItem, TarEntry))

	local function list_items(operation_sequence, file, on_failed, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(file, files.File)
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ archives.ArchiveListing }, {}))
		--: returns()
		local items, blocks, problems, items_by_path = {}, {}, {}, {}
		--: is(items, List(archives.ArchiveItem)); is(blocks, List(TarBlock)); is(problems, List(String)); is(items_by_path, Map(String, archives.ArchiveItem))
		-- global_records: Apply to all entries that follow. own_records: Apply to the next entry.
		local position, read_ahead, read_ahead_offset, global_records, own_records, entry_offset, header_count, sparse_map_byte_count = 0, "", 0, {}, {}, 0, 0, 0
		--: is(global_records, Map(String, String)); is(own_records, Map(String, String))
		local read_next_header, process_header
		-- process_bytes gets fewer bytes at the end of the file.
		local function read_bytes(requested_byte_count, process_bytes)
			--: is(requested_byte_count, Number)
			--: is(process_bytes, Function({ String }, {}))
			--: returns()
			if position >= read_ahead_offset and position + requested_byte_count <= read_ahead_offset + #read_ahead then return process_bytes(read_ahead:sub(position - read_ahead_offset + 1, position - read_ahead_offset + requested_byte_count)) end
			operation_sequence.set_current_operation(file.read_part({ from_byte = position, byte_count = math.max(requested_byte_count, READ_AHEAD_BYTES) }, function(read_result)
				if read_result.discriminator ~= "done" then return on_failed(read_result) end
				read_ahead, read_ahead_offset = read_result.value, position
				process_bytes(read_ahead:sub(1, requested_byte_count))
			end))
		end
		local function finish_listing()
			local listing = { items = items, problems = problems, data_losses_on_archive_change = {} } --: is(listing, archives.ArchiveListing)
			blocks_by_listing[listing] = blocks
			continuation(listing)
		end
		local function fail_as_damaged() on_failed(results.failed("this tar archive is damaged or incomplete")) end
		local function add_item(header)
			--: is(header, String)
			--: returns()
			local pax_records, given_records = {}, own_records
			--: is(pax_records, Map(String, String))
			for name, value in pairs(global_records) do pax_records[name] = value end
			for name, value in pairs(own_records) do pax_records[name] = value end
			own_records = {}
			local is_ustar = header:sub(258, 262) == "ustar" and header:sub(263, 263) ~= " "
			local type_flag, prefix, name, size = header:sub(157, 157), is_ustar and read_text_field(header, PREFIX_FIELD) or "", read_text_field(header, NAME_FIELD), tonumber(pax_records.size or "") or read_number_field(header, 124, 12)
			local path, link_target = pax_records.path or (prefix ~= "" and prefix .. "/" or "") .. name, pax_records.linkpath or read_text_field(header, LINK_NAME_FIELD)
			if size < 0 or size ~= math.floor(size) then return fail_as_damaged() end
			-- Links and folders have no content, whatever their size field says. GNU tar and libarchive read them like this, too.
			if type_flag == HARD_LINK_TYPE or type_flag == LINK_TYPE or type_flag == FOLDER_TYPE or type_flag == "3" or type_flag == "4" or type_flag == "6" then size = 0 end
			local mode = read_number_field(header, 100, 8)
			local item = { path = path, discriminator = "other", size_bytes = nil, changed_at_unix_seconds = tonumber(pax_records.mtime or "") or read_number_field(header, 136, 12), is_program = nil, link_target = nil, file_id = nil } --: is(item, archives.ArchiveItem)
			local entry = { header = header, pax_records = given_records, entry_offset = entry_offset, content_offset = position + BLOCK_BYTES + sparse_map_byte_count, content_byte_count = size, next_entry_offset = position + BLOCK_BYTES + sparse_map_byte_count + math.ceil(size / BLOCK_BYTES) * BLOCK_BYTES, stored_path = path, content_item = nil, read_error = nil, link_target = nil } --: is(entry, TarEntry)
			local normalized_path = archives.normalize_path(path) or path
			if type_flag == FOLDER_TYPE or path:sub(-1) == "/" and type_flag ~= LINK_TYPE and type_flag ~= HARD_LINK_TYPE then item.discriminator = "folder"
			elseif type_flag == LINK_TYPE then item.discriminator, item.link_target = "link", link_target
			elseif type_flag == HARD_LINK_TYPE then
				local other_item = items_by_path[archives.normalize_path(link_target) or link_target]
				local other_entry = other_item and entry_by_item[other_item]
				if other_item and other_entry and other_item.discriminator == "file" then
					entry.content_item = other_entry.content_item or other_item
					item.discriminator, item.size_bytes, item.is_program, item.file_id = "file", other_item.size_bytes, other_item.is_program, other_item.file_id
				elseif other_item and other_item.discriminator == "link" then
					-- GNU tar writes this when it finds the same symbolic link again.
					item.discriminator, item.link_target, entry.link_target = "link", other_item.link_target, other_item.link_target
				else problems[#problems + 1] = path .. " is a hard link to " .. link_target .. ", which isn't a file earlier in the archive" end
			elseif type_flag == FILE_TYPE or type_flag == "\0" or type_flag == "7" or type_flag == "S" then
				item.discriminator, item.size_bytes, item.is_program, item.file_id = "file", size, math.floor(mode / 64) % 2 == 1, tostring(#items + 1)
				if type_flag == "S" or pax_records["GNU.sparse.major"] or pax_records["GNU.sparse.map"] then entry.read_error, item.size_bytes = "it's a sparse file, which isn't supported", nil end
			end
			items[#items + 1], entry_by_item[item], items_by_path[normalized_path] = item, entry, item
			blocks[#blocks + 1] = { item = item, block_offset = entry_offset, global_header_byte_count = 0 }
			position = entry.next_entry_offset
			entry_offset, sparse_map_byte_count = position, 0
			read_next_header()
		end
		function process_header(header)
			--: is(header, String)
			--: returns()
			if #header == 0 then return finish_listing() end
			if #header < BLOCK_BYTES then return fail_as_damaged() end
			if not header:find("[^%z]") then
				position = position + BLOCK_BYTES
				-- Two empty blocks end the archive. GNU tar ignores a single one, too.
				return read_bytes(BLOCK_BYTES, function(following_header) if following_header:find("[^%z]") then process_header(following_header) else finish_listing() end end)
			end
			if not is_header(header) then return fail_as_damaged() end
			local type_flag, content_byte_count = header:sub(157, 157), read_number_field(header, 124, 12)
			if type_flag == "S" and header:byte(483) ~= 0 then
				-- The map of a sparse file continues in more blocks. Byte 504 of each says whether another one follows.
				local header_offset = position
				local function skip_sparse_map()
					--: returns()
					position = position + BLOCK_BYTES
					read_bytes(BLOCK_BYTES, function(block)
						if #block < BLOCK_BYTES then return fail_as_damaged() end
						sparse_map_byte_count = sparse_map_byte_count + BLOCK_BYTES
						if sparse_map_byte_count > MAX_EXTENDED_HEADER_BYTES then return fail_as_damaged() end
						if block:byte(505) ~= 0 then return skip_sparse_map() end
						position = header_offset
						add_item(header)
					end)
				end
				return skip_sparse_map()
			end
			if type_flag ~= "x" and type_flag ~= "g" and type_flag ~= "L" and type_flag ~= "K" and type_flag ~= "X" then return add_item(header) end
			if content_byte_count > MAX_EXTENDED_HEADER_BYTES then return fail_as_damaged() end
			position = position + BLOCK_BYTES
			read_bytes(content_byte_count, function(extended_content)
				if #extended_content < content_byte_count then return fail_as_damaged() end
				position = position + content_byte_count + -content_byte_count % BLOCK_BYTES
				if type_flag == "L" then own_records.path = extended_content:match("^[^%z]*") or ""
				elseif type_flag == "K" then own_records.linkpath = extended_content:match("^[^%z]*") or ""
				else
					local pax_records = parse_pax_records(extended_content)
					if not pax_records then return fail_as_damaged() end
					local target_records = type_flag == "g" and global_records or own_records
					for name, value in pairs(pax_records) do target_records[name] = value end
					if type_flag == "g" then
						blocks[#blocks + 1] = { item = nil, block_offset = entry_offset, global_header_byte_count = position - entry_offset }
						entry_offset = position
					end
				end
				read_next_header()
			end)
		end
		function read_next_header()
			header_count = header_count + 1
			if operation_sequence.is_canceled() then return on_failed({ discriminator = "stopped" }) end
			if #items > archives.MAX_ITEMS then return on_failed(results.failed("it contains too many files to list")) end
			-- Let other tasks run.
			if header_count % 100 == 0 then return event_loop.schedule(function() read_bytes(BLOCK_BYTES, process_header) end, event_loop.now_ms()) end
			read_bytes(BLOCK_BYTES, process_header)
		end
		read_next_header()
	end

	local function open_item_content(file, item)
		--: is(file, files.File)
		--: is(item, archives.ArchiveItem)
		--: returns(archives.ArchiveItemContent)
		local item_entry = assert(entry_by_item[item])
		local content_entry = item_entry.content_item and entry_by_item[item_entry.content_item] or item_entry
		local bytes_before_archive = file.unpacked_bytes_before_start
		return { unpacked_bytes_before_item = bytes_before_archive and bytes_before_archive + content_entry.content_offset, read_part = function(range, callback)
			if content_entry.read_error then return results.deliver_later(event_loop, callback, results.failed(content_entry.read_error)) end
			local byte_count = math.max(0, math.min(range.byte_count, content_entry.content_byte_count - range.from_byte))
			-- Read even if the range is empty, because this fails if the archive has changed.
			return file.read_part({ from_byte = byte_count > 0 and content_entry.content_offset + range.from_byte or 0, byte_count = byte_count }, function(read_result)
				if read_result.discriminator == "done" and #read_result.value ~= byte_count then callback(results.failed("the archive is incomplete")) else callback(read_result) end
			end)
		end }
	end

	local function encode_change(_, change, on_failed, continuation)
		--: is(change, archives.ArchiveChange)
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ archives.ArchiveChangeWriter }, {}))
		--: returns()
		local added_item, segments_before_content, kept_by_item, new_path_by_content_item = change.added_item, {}, {}, {}
		--: is(segments_before_content, List(archives.ArchiveSegment)); is(kept_by_item, Map(archives.ArchiveItem, archives.KeptItem)); is(new_path_by_content_item, Map(archives.ArchiveItem, String))
		for _, kept_item in ipairs(change.kept_items) do kept_by_item[kept_item.item] = kept_item end
		for _, block in ipairs(assert(blocks_by_listing[change.listing])) do
			local item = block.item
			local kept_item = item and kept_by_item[item]
			if not item then segments_before_content[#segments_before_content + 1] = archives.create_range_segment(block.block_offset, block.global_header_byte_count)
			elseif kept_item then
				local entry = assert(entry_by_item[item])
				local content_item = entry.content_item
				local path, content_path = kept_item.new_path or entry.stored_path, content_item and new_path_by_content_item[content_item]
				if entry.link_target then
					-- Write it as a symbolic link, because the one it refers to can be removed.
					segments_before_content[#segments_before_content + 1] = archives.segment_from_bytes(encode_header(replace_field(entry.header, 156, LINK_TYPE), entry.pax_records, path, entry.link_target))
				elseif content_item and not content_path then
					-- The first hard link that remains gets the content.
					new_path_by_content_item[content_item] = path
					local content_entry = assert(entry_by_item[content_item])
					local pax_records = {}
					--: is(pax_records, Map(String, String))
					for name, value in pairs(content_entry.pax_records) do pax_records[name] = value end
					local header = content_entry.header
					if kept_item.new_is_program ~= nil then header = header_with_program_mode(header, kept_item.new_is_program) end
					segments_before_content[#segments_before_content + 1] = archives.segment_from_bytes(encode_header(header, pax_records, path, nil))
					segments_before_content[#segments_before_content + 1] = archives.create_range_segment(content_entry.content_offset, content_entry.next_entry_offset - content_entry.content_offset)
				else
					if not content_item then new_path_by_content_item[item] = path end
					local stored_link_target = read_text_field(entry.header, LINK_NAME_FIELD)
					local link_target = content_path or entry.pax_records.linkpath or stored_link_target ~= "" and stored_link_target or nil
					local is_unchanged = kept_item.new_path == nil and kept_item.new_is_program == nil and (not content_item or archives.normalize_path(entry.pax_records.linkpath or stored_link_target) == archives.normalize_path(content_path or ""))
					if is_unchanged then segments_before_content[#segments_before_content + 1] = archives.create_range_segment(entry.entry_offset, entry.next_entry_offset - entry.entry_offset)
					else
						local header = entry.header
						if kept_item.new_is_program ~= nil then header = header_with_program_mode(header, kept_item.new_is_program) end
						segments_before_content[#segments_before_content + 1] = archives.segment_from_bytes(encode_header(header, entry.pax_records, item.discriminator == "folder" and path:gsub("/*$", "/") or path, link_target))
						segments_before_content[#segments_before_content + 1] = archives.create_range_segment(entry.content_offset, entry.next_entry_offset - entry.content_offset)
					end
				end
			end
		end
		local archive_size_bytes = 0
		local function get_segments_after_content()
			--: returns(List(archives.ArchiveSegment))
			local padding_bytes = added_item and added_item.discriminator == "file" and not added_item.hard_link_target and create_padding(added_item.content and #added_item.content or added_item.size_bytes or 0) or ""
			return { archives.segment_from_bytes(padding_bytes .. ("\0"):rep(2 * BLOCK_BYTES)) }
		end
		if added_item then
			local content_byte_count = added_item.content and #added_item.content or added_item.size_bytes or 0
			local hard_link_target, now_unix_seconds, pax_records, type_flag = added_item.hard_link_target, event_loop.now_unix_seconds(), {}, FILE_TYPE
			--: is(pax_records, Map(String, String))
			local link_target, path = added_item.link_target, added_item.path
			if hard_link_target then
				local entry = assert(entry_by_item[hard_link_target])
				link_target, type_flag, content_byte_count = new_path_by_content_item[entry.content_item or hard_link_target], HARD_LINK_TYPE, 0
				if not link_target then return on_failed(results.failed("that file is no longer in this archive")) end
			elseif added_item.discriminator == "folder" then path, type_flag, content_byte_count = path .. "/", FOLDER_TYPE, 0
			elseif added_item.discriminator == "link" then type_flag, content_byte_count = LINK_TYPE, 0 end
			if content_byte_count > MAX_USTAR_SIZE then pax_records.size = ("%.0f"):format(content_byte_count) end
			segments_before_content[#segments_before_content + 1] = archives.segment_from_bytes(encode_header(create_header(type_flag, (added_item.discriminator == "folder" or added_item.is_program) and 493 or added_item.discriminator == "link" and 511 or 420, content_byte_count, math.floor(now_unix_seconds)), pax_records, path, link_target))
			if added_item.content then segments_before_content[#segments_before_content + 1] = archives.segment_from_bytes(added_item.content) end
			if not added_item.content then archive_size_bytes = content_byte_count end
		end
		for _, segment in ipairs(segments_before_content) do archive_size_bytes = archive_size_bytes + segment.byte_count end
		for _, segment in ipairs(get_segments_after_content()) do archive_size_bytes = archive_size_bytes + segment.byte_count end
		continuation({ segments_before_content = segments_before_content, encode_content_chunk = function(chunk) return chunk end, get_segments_after_content = get_segments_after_content, archive_size_bytes = archive_size_bytes })
	end

	return archives.create_archive_format({ event_loop = event_loop, codec = { name = "tar", needs_size_in_advance = true, can_write_in_chunks = true, can_store_links = true, can_store_is_program = true, can_store_hard_links = true, list_items = list_items, open_item_content = open_item_content, encode_change = encode_change, is_recognized = function(file, callback)
		return file.read_part({ from_byte = 0, byte_count = BLOCK_BYTES }, function(read_result) if read_result.discriminator == "done" then callback(results.success(is_header(read_result.value))) else callback(read_result) end end)
	end } })
end
