-- The part that all archive formats share: presents an archive file as a folder. Each change writes the whole archive anew.
local folder_error_messages = require("folders.error_messages")
local files = require("files.file")
local folders = require("folders.folder")
local container_formats = require("files.container_formats")
local path_locations = require("folders.path_locations")
local results = require("results")
local decompressed_random_access = require("files.decompressed_random_access")

local M = {}

--: local Operation = results.Operation
--: local NoValue = results.NoValue
-- path: As stored. Items outside of the archive's folder aren't shown.
-- file_id: Equal for items that are hard links to the same file.
--: ArchiveItem = { path = String, discriminator = OneOf("file", "folder", "link", "other"), size_bytes = Optional(Number), changed_at_unix_seconds = Optional(Number), is_program = Optional(Boolean), link_target = Optional(String), file_id = Optional(String) }
-- items: In the order in which they are unpacked.
--: ArchiveListing = { items = List(ArchiveItem), problems = List(String), data_losses_on_archive_change = List(results.DataLoss) }
-- unpacked_bytes_before_item: As File.unpacked_bytes_before_start.
local ArchiveItemContent = {} --: is_interface(ArchiveItemContent)
function ArchiveItemContent.read_part(byte_range, on_part_read)
	--: is(byte_range, files.Range); is(on_part_read, results.ResultCallback(String))
	--: returns(Operation)
end
ArchiveItemContent.unpacked_bytes_before_item = {} --: is_interface_field(ArchiveItemContent.unpacked_bytes_before_item, Optional(Number))
-- new_path, new_is_program: nil if they stay as they are.
--: KeptItem = { item = ArchiveItem, new_path = Optional(String), new_is_program = Optional(Boolean) }
-- hard_link_target: The item that the added one is a hard link to, or nil.
-- content: nil if it follows in chunks, through ArchiveChangeWriter.encode_content_chunk.
--: AddedItem = { path = String, discriminator = OneOf("file", "folder", "link"), link_target = Optional(String), hard_link_target = Optional(ArchiveItem), is_program = Boolean, size_bytes = Optional(Number), content = Optional(String) }
--: ArchiveChange = { file = files.File, listing = ArchiveListing, kept_items = List(KeptItem), added_item = Optional(AddedItem) }
-- Either the bytes, or a range of the old archive file if bytes is nil.
--: ArchiveSegment = { from_byte = Number, byte_count = Number, bytes = Optional(String) }
-- encode_content_chunk(chunk): Returns what to write for this chunk of the added content.
-- get_segments_after_content(): Must only be called after all chunks were encoded.
-- archive_size_bytes: nil if unknown.
local ArchiveChangeWriter = {} --: is_interface(ArchiveChangeWriter)
ArchiveChangeWriter.segments_before_content = {} --: is_interface_field(ArchiveChangeWriter.segments_before_content, List(ArchiveSegment))
function ArchiveChangeWriter.encode_content_chunk(content_chunk)
	--: is(content_chunk, String)
	--: returns(String)
end
function ArchiveChangeWriter.get_segments_after_content()
	--: returns(List(ArchiveSegment))
end
ArchiveChangeWriter.archive_size_bytes = {} --: is_interface_field(ArchiveChangeWriter.archive_size_bytes, Optional(Number))
-- Implements one format.
-- needs_size_in_advance: Whether the size of added content must be known before it's written.
-- can_write_in_chunks: Whether added content can be written in chunks. If not, all of it must be known first.
-- list_items(operation_sequence, file, on_failed, continuation)
-- encode_change(operation_sequence, change, on_failed, continuation): nil if the format can't be written.
local ArchiveCodec = {} --: is_interface(ArchiveCodec)
ArchiveCodec.name = {} --: is_interface_field(ArchiveCodec.name, String)
ArchiveCodec.needs_size_in_advance = {} --: is_interface_field(ArchiveCodec.needs_size_in_advance, Boolean)
ArchiveCodec.can_write_in_chunks = {} --: is_interface_field(ArchiveCodec.can_write_in_chunks, Boolean)
ArchiveCodec.can_store_links = {} --: is_interface_field(ArchiveCodec.can_store_links, Boolean)
ArchiveCodec.can_store_is_program = {} --: is_interface_field(ArchiveCodec.can_store_is_program, Boolean)
ArchiveCodec.can_store_hard_links = {} --: is_interface_field(ArchiveCodec.can_store_hard_links, Boolean)
function ArchiveCodec.is_recognized(archive_file, on_recognized)
	--: is(archive_file, files.File); is(on_recognized, results.ResultCallback(Boolean))
	--: returns(Operation)
end
function ArchiveCodec.list_items(operation_sequence, archive_file, on_failed, continuation)
	--: is(operation_sequence, results.OperationSequence); is(archive_file, files.File); is(on_failed, Function({ results.ErrorResult }, {})); is(continuation, Function({ ArchiveListing }, {}))
	--: returns()
end
function ArchiveCodec.open_item_content(archive_file, archive_item)
	--: is(archive_file, files.File); is(archive_item, ArchiveItem)
	--: returns(ArchiveItemContent)
end
ArchiveCodec.encode_change = {} --: is_interface_field(ArchiveCodec.encode_change, Optional(Function({ results.OperationSequenceWithProgress, ArchiveChange, Function({ results.ErrorResult }, {}), Function({ ArchiveChangeWriter }, {}) }, {})))
--: ArchiveFormatOptions = { event_loop = results.EventLoop, codec = ArchiveCodec }
-- A ContentWriter whose result isn't known yet.
-- finish_content(on_failed, on_finished)
--: UntypedContentWriter = { write_content = Function({ String, results.ResultCallback(NoValue) }, { Operation }), finish_content = Function({ Function({ results.ErrorResult }, {}), Function({}, {}) }, { Operation }), cancel_content = Function({ results.ResultCallback(NoValue) }, { Operation }) }
-- Shared by a FileEntry and its File, so that the entry stays valid after changes made through the file.
--: SharedItemVersion = { item_version = Number }
-- The paths are those of normalize_path().
--: ArchiveState = { file = files.File, listing = ArchiveListing, items_by_path = Map(String, ArchiveItem), folder_paths = Set(String), child_names_by_folder_path = Map(String, List(String)), paths_by_file_id = Map(String, List(String)), problems = List(String) }

-- How much is read or written at once.
local CHUNK_BYTES = 4 * 2 ^ 20
M.MAX_ITEMS = 2 ^ 20

function M.segment_from_bytes(bytes)
	--: is(bytes, String)
	--: returns(ArchiveSegment)
	return { from_byte = 0, byte_count = #bytes, bytes = bytes }
end
function M.create_range_segment(from_byte, byte_count)
	--: is(from_byte, Number); is(byte_count, Number)
	--: returns(ArchiveSegment)
	return { from_byte = from_byte, byte_count = byte_count, bytes = nil }
end

-- Returns "" for the archive itself, or nil and the reason why the path can't be shown.
function M.normalize_path(path)
	--: is(path, String)
	--: returns(Optional(String), Optional(String))
	if path:sub(1, 1) == "/" then return nil, "is outside of the archive" end
	if path:find("%z") then return nil, "has an invalid name" end
	local parts = {}
	--: is(parts, List(String))
	for part in path:gmatch("[^/]+") do
		if part == ".." then return nil, "is outside of the archive" end
		if part ~= "." then parts[#parts + 1] = part end
	end
	return table.concat(parts, "/"), nil
end

local function get_parent_path(path)
	--: is(path, String)
	--: returns(String)
	return path:match("^(.*)/") or ""
end
local function get_base_name(path)
	--: is(path, String)
	--: returns(String)
	return path:match("[^/]*$") or path
end

local function archive_state_from_listing(file, listing)
	--: is(file, files.File)
	--: is(listing, ArchiveListing)
	--: returns(ArchiveState)
	local items_by_path, folder_paths, child_names_by_folder_path, paths_by_file_id, problems = {}, {}, {}, {}, {}
	--: is(items_by_path, Map(String, ArchiveItem)); is(folder_paths, Set(String)); is(child_names_by_folder_path, Map(String, List(String))); is(paths_by_file_id, Map(String, List(String))); is(problems, List(String))
	for _, error_message in ipairs(listing.problems) do problems[#problems + 1] = error_message end
	local paths, added_paths = {}, {}
	--: is(paths, List(String)); is(added_paths, Set(String))
	local function add_child_name(path)
		--: is(path, String)
		--: returns()
		if added_paths[path] then return end
		added_paths[path] = true
		local child_names = child_names_by_folder_path[get_parent_path(path)] or {}
		child_names[#child_names + 1] = get_base_name(path)
		child_names_by_folder_path[get_parent_path(path)] = child_names
	end
	local function add_folder(path)
		--: is(path, String)
		--: returns()
		while path ~= "" and not folder_paths[path] do
			folder_paths[path] = true
			add_child_name(path)
			path = get_parent_path(path)
		end
	end
	for _, item in ipairs(listing.items) do
		local path, error_message = M.normalize_path(item.path)
		if not path then problems[#problems + 1] = ("%q "):format(item.path) .. (error_message or "can't be shown")
		elseif item.discriminator == "folder" then add_folder(path)
		elseif path == "" then problems[#problems + 1] = "an entry has no name"
		else
			-- The last one counts, as when unpacking in order.
			if items_by_path[path] then problems[#problems + 1] = path .. " occurs more than once; only the last one is shown" end
			items_by_path[path] = item
			add_folder(get_parent_path(path))
			add_child_name(path)
			paths[#paths + 1] = path
		end
	end
	for _, path in ipairs(paths) do
		if folder_paths[path] and items_by_path[path] then
			problems[#problems + 1] = path .. " exists both as a folder and as something else; only the folder is shown"
			items_by_path[path] = nil
		end
	end
	for path, item in pairs(items_by_path) do
		local file_id = item.file_id
		if file_id then
			local same_file_paths = paths_by_file_id[file_id] or {}
			same_file_paths[#same_file_paths + 1] = path
			paths_by_file_id[file_id] = same_file_paths
		end
	end
	for _, same_file_paths in pairs(paths_by_file_id) do table.sort(same_file_paths) end
	return { file = file, listing = listing, items_by_path = items_by_path, folder_paths = folder_paths, child_names_by_folder_path = child_names_by_folder_path, paths_by_file_id = paths_by_file_id, problems = problems }
end

-- Passes the bytes of all segments to write_chunk in order.
local function write_segments(operation_sequence, file, segments, total_byte_count, write_chunk, on_failed, continuation)
	--: is(operation_sequence, results.OperationSequenceWithProgress)
	--: is(file, files.File)
	--: is(segments, List(ArchiveSegment))
	--: is(total_byte_count, Optional(Number))
	--: is(write_chunk, Function({ String, results.ResultCallback(NoValue) }, { Operation }))
	--: is(on_failed, Function({ results.ErrorResult }, {}))
	--: is(continuation, Function({}, {}))
	--: returns()
	-- Adjacent ranges are read together, and short segments are written together.
	local merged = {}
	--: is(merged, List(ArchiveSegment))
	for _, segment in ipairs(segments) do
		local last_segment, segment_bytes = merged[#merged], segment.bytes
		if last_segment and not last_segment.bytes and not segment_bytes and last_segment.from_byte + last_segment.byte_count == segment.from_byte then last_segment.byte_count = last_segment.byte_count + segment.byte_count
		elseif segment.byte_count > 0 then merged[#merged + 1] = { from_byte = segment.from_byte, byte_count = segment.byte_count, bytes = segment_bytes } end
	end
	local segment_index, written_byte_count, waiting_chunks, waiting_byte_count = 1, 0, {}, 0
	--: is(waiting_chunks, List(String))
	local write_next_segment
	local function write_waiting_chunks(on_written)
		--: is(on_written, Function({}, {}))
		--: returns()
		local chunk = table.concat(waiting_chunks)
		waiting_chunks, waiting_byte_count = {}, 0
		operation_sequence.set_current_operation(write_chunk(chunk, function(write_result)
			if write_result.discriminator ~= "done" then return on_failed(write_result) end
			written_byte_count = written_byte_count + #chunk
			operation_sequence.report_progress({ completed_count = written_byte_count, total_count = total_byte_count, unit = "bytes" })
			on_written()
		end))
	end
	function write_next_segment()
		if operation_sequence.is_canceled() then return on_failed({ discriminator = "stopped" }) end
		while true do
			if waiting_byte_count >= CHUNK_BYTES then return write_waiting_chunks(write_next_segment) end
			local segment = merged[segment_index]
			if not segment then
				if waiting_byte_count > 0 then return write_waiting_chunks(continuation) end
				return continuation()
			end
			local segment_bytes = segment.bytes
			if segment_bytes then
				waiting_chunks[#waiting_chunks + 1], waiting_byte_count, segment_index = segment_bytes, waiting_byte_count + #segment_bytes, segment_index + 1
			else
				local requested_byte_count = math.min(CHUNK_BYTES, segment.byte_count)
				return operation_sequence.set_current_operation(file.read_part({ from_byte = segment.from_byte, byte_count = requested_byte_count }, function(part)
					if part.discriminator ~= "done" then return on_failed(part) end
					if #part.value ~= requested_byte_count then return on_failed(results.failed("the archive is incomplete")) end
					waiting_chunks[#waiting_chunks + 1], waiting_byte_count = part.value, waiting_byte_count + requested_byte_count
					segment.from_byte, segment.byte_count = segment.from_byte + requested_byte_count, segment.byte_count - requested_byte_count
					if segment.byte_count == 0 then segment_index = segment_index + 1 end
					write_next_segment()
				end))
			end
		end
	end
	write_next_segment()
end

local function create_content_writer(untyped_writer, create_result)
	--: is(untyped_writer, UntypedContentWriter)
	--: is(create_result, Function({}, { T }))
	--: returns(results.ContentWriter(T))
	return { write = untyped_writer.write_content, finish = function(callback)
		return untyped_writer.finish_content(callback, function() callback(results.success(create_result())) end)
	end, cancel = untyped_writer.cancel_content }
end

local function create_folder_content(options, archive_file, listing)
	--: is(options, ArchiveFormatOptions)
	--: is(archive_file, files.File)
	--: is(listing, ArchiveListing)
	--: returns(container_formats.FolderContent)
	local event_loop, codec, object_locations = options.event_loop, options.codec, path_locations.create_path_locations()
	local factory = {}
	local current_state = archive_state_from_listing(archive_file, listing)
	for _, paths in pairs(current_state.paths_by_file_id) do for _, path in ipairs(paths) do if paths[1] and path ~= paths[1] then object_locations.record_hard_link(path, paths[1]) end end end
	local encode_change = codec.encode_change
	local can_change = encode_change ~= nil and (archive_file.replace ~= nil or archive_file.replace_in_chunks ~= nil)
	local can_write_in_chunks = encode_change ~= nil and codec.can_write_in_chunks and archive_file.replace_in_chunks ~= nil and (codec.needs_size_in_advance or not archive_file.is_size_needed_first)

	local data_losses = {}
	--: is(data_losses, List(results.DataLoss))
	for _, data_loss in ipairs(archive_file.data_losses_on_change) do data_losses[#data_losses + 1] = data_loss end
	for _, data_loss in ipairs(listing.data_losses_on_archive_change) do data_losses[#data_losses + 1] = data_loss end

	-- Changes run one at a time, because they all replace the same file.
	local waiting_changes, is_busy = {}, false
	--: is(waiting_changes, List(Function({ Function({}, {}) }, {})))
	local function start_next_change()
		local start_change = waiting_changes[1]
		if is_busy or not start_change then return end
		is_busy = true
		table.remove(waiting_changes, 1)
		start_change(function()
			is_busy = false
			event_loop.schedule(start_next_change, event_loop.now_ms())
		end)
	end

	-- The number of the change that last put something at a path. The archive itself doesn't distinguish two files of the same size.
	local change_number_by_path, change_count = {}, 0
	--: is(change_number_by_path, Map(String, Number))
	local function record_item_change(path)
		--: is(path, String)
		--: returns()
		change_count = change_count + 1
		change_number_by_path[path] = change_count
	end
	-- Contains the original version of the archive, because the change numbers start again whenever the archive is opened.
	local original_version = archive_file.version or ("%.0f %.9f"):format(archive_file.size_bytes or 0, archive_file.changed_at_unix_seconds or 0)
	local function entity_tag_from_version(item_version)
		--: is(item_version, Number)
		--: returns(String)
		return ("%s %.0f"):format(original_version, item_version)
	end
	-- Returns the item if nothing has changed it since this version, or nil and an error message.
	local function find_unchanged_item(path, item_version)
		--: is(path, String)
		--: is(item_version, Number)
		--: returns(Optional(ArchiveItem), Optional(String))
		local item = current_state.items_by_path[path]
		if item and (change_number_by_path[path] or 0) == item_version then return item, nil end
		return nil, get_base_name(path) .. " has changed since it was loaded"
	end
	-- Returns why this is no longer the folder with this version, or nil. item_version: nil for the archive's own folder, which always
	-- exists.
	local function find_folder_error(path, item_version)
		--: is(path, String)
		--: is(item_version, Optional(Number))
		--: returns(Optional(String))
		if not item_version then return nil end
		if not current_state.folder_paths[path] then return get_base_name(path) .. " no longer exists" end
		if (change_number_by_path[path] or 0) ~= item_version then return get_base_name(path) .. " has changed since it was loaded" end
		return nil
	end
	-- To recognize the objects that were returned. The archive's own folder has no version.
	local folder_versions = weak_map() --: is(folder_versions, Map(folders.Folder, Number))
	local file_versions = weak_map() --: is(file_versions, Map(files.File, Number))

	local function reload_archive(operation_sequence, new_file, on_failed, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(new_file, files.File)
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({}, {}))
		--: returns()
		codec.list_items(operation_sequence, new_file, function(error_result) on_failed({ discriminator = "unclear", error_message = "it was written, but can't be read back: " .. results.error_message_from_result(error_result) }) end, function(listing_after_change)
			current_state = archive_state_from_listing(new_file, listing_after_change)
			continuation()
		end)
	end
	local function replace_archive(operation_sequence, segments, on_failed, continuation)
		--: is(operation_sequence, results.OperationSequenceWithProgress)
		--: is(segments, List(ArchiveSegment))
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({}, {}))
		--: returns()
		local file, total_byte_count = current_state.file, 0
		for _, segment in ipairs(segments) do total_byte_count = total_byte_count + segment.byte_count end
		local replace_in_chunks, replace_whole_file = file.replace_in_chunks, file.replace
		if replace_whole_file and (total_byte_count <= CHUNK_BYTES or not replace_in_chunks) then
			local error_message = files.find_size_error(total_byte_count)
			if error_message then return on_failed(results.failed("the archive can't be written in parts here: " .. error_message)) end
			local parts = {}
			--: is(parts, List(String))
			return write_segments(operation_sequence, file, segments, total_byte_count, function(chunk, callback)
				parts[#parts + 1] = chunk
				return results.deliver_later(event_loop, callback, results.success_without_value)
			end, on_failed, function()
				operation_sequence.set_current_operation(replace_whole_file(table.concat(parts), function(result) if result.discriminator == "done" then reload_archive(operation_sequence, result.value, on_failed, continuation) else on_failed(result) end end))
			end)
		end
		if not replace_in_chunks then return on_failed(results.failed("the archive is read-only")) end
		operation_sequence.set_current_operation(replace_in_chunks({ size_bytes = total_byte_count }, function(writer_result)
			if writer_result.discriminator ~= "done" then return on_failed(writer_result) end
			local outer_writer = writer_result.value
			local function cancel_writing(error_result)
				--: is(error_result, results.ErrorResult)
				--: returns()
				outer_writer.cancel(function() on_failed(error_result) end)
			end
			write_segments(operation_sequence, file, segments, total_byte_count, outer_writer.write, cancel_writing, function()
				operation_sequence.set_current_operation(outer_writer.finish(function(result) if result.discriminator == "done" then reload_archive(operation_sequence, result.value, on_failed, continuation) else cancel_writing(result) end end))
			end)
		end))
	end

	local function append_segments(segments, added_segments)
		--: is(segments, List(ArchiveSegment)); is(added_segments, List(ArchiveSegment))
		--: returns(List(ArchiveSegment))
		for _, segment in ipairs(added_segments) do segments[#segments + 1] = segment end
		return segments
	end
	-- edit_items(): Returns what the archive shall contain, or nil and an error message as the third result.
	local function change_archive(edit_items, callback, continuation)
		--: is(edit_items, Function({}, { Optional(List(KeptItem)), Optional(AddedItem), Optional(String) }))
		--: is(callback, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({}, {}))
		--: returns(Operation)
		local operation_sequence = results.create_operation_sequence_with_progress()
		waiting_changes[#waiting_changes + 1] = function(on_finished_change)
			local function finish_with_error(error_result)
				--: is(error_result, results.ErrorResult)
				--: returns()
				on_finished_change()
				callback(error_result)
			end
			if operation_sequence.is_canceled() then return finish_with_error({ discriminator = "stopped" }) end
			local kept_items, added_item, error_message = edit_items()
			if not kept_items or not encode_change then return finish_with_error(results.failed(error_message or "this archive can't be changed")) end
			encode_change(operation_sequence, { file = current_state.file, listing = current_state.listing, kept_items = kept_items, added_item = added_item }, finish_with_error, function(change_writer)
				replace_archive(operation_sequence, append_segments(change_writer.segments_before_content, change_writer.get_segments_after_content()), finish_with_error, function()
					if added_item then record_item_change(added_item.path) end
					on_finished_change()
					continuation()
				end)
			end)
		end
		event_loop.schedule(start_next_change, event_loop.now_ms())
		return operation_sequence.operation
	end

	local function list_kept_items(excluded_path)
		--: is(excluded_path, Optional(String))
		--: returns(List(KeptItem))
		local kept_items = {}
		--: is(kept_items, List(KeptItem))
		for _, item in ipairs(current_state.listing.items) do if not excluded_path or M.normalize_path(item.path) ~= excluded_path then kept_items[#kept_items + 1] = { item = item, new_path = nil, new_is_program = nil } end end
		return kept_items
	end
	local function is_path_taken(path)
		--: is(path, String)
		--: returns(Boolean)
		return current_state.items_by_path[path] ~= nil or current_state.folder_paths[path] ~= nil
	end
	-- Returns why nothing can be added to the folder under this name, or nil.
	local function find_adding_error(path, item_version, base_name)
		--: is(path, String); is(item_version, Optional(Number)); is(base_name, String)
		--: returns(Optional(String))
		local full_path = path == "" and base_name or path .. "/" .. base_name
		local error_message = find_folder_error(path, item_version)
		if error_message then return error_message end
		if is_path_taken(full_path) then return base_name .. " already exists" end
		return nil
	end

	-- Creates a writer for the content of the added item. Other changes can be made before it's finished. Finishing fails then, because it
	-- would undo them.
	local function create_untyped_writer(get_kept_items, added_item, on_failed, continuation)
		--: is(get_kept_items, Function({}, { Optional(List(KeptItem)), Optional(String) }))
		--: is(added_item, AddedItem)
		--: is(on_failed, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ UntypedContentWriter }, {}))
		--: returns(Operation)
		local operation_sequence, state_before, replace_in_chunks = results.create_operation_sequence_with_progress(), current_state, current_state.file.replace_in_chunks
		local kept_items, error_message = get_kept_items()
		if codec.needs_size_in_advance and not added_item.size_bytes then error_message = "this archive format needs the file's size in advance" end
		-- Results must come after this function has returned, but a codec may call back immediately.
		event_loop.schedule(function()
			if error_message or not kept_items or not encode_change or not replace_in_chunks then return on_failed(results.failed(error_message or "this archive can't be written in parts")) end
			encode_change(operation_sequence, { file = state_before.file, listing = state_before.listing, kept_items = kept_items, added_item = added_item }, on_failed, function(change_writer)
				operation_sequence.set_current_operation(replace_in_chunks({ size_bytes = change_writer.archive_size_bytes }, function(writer_result)
					if writer_result.discriminator ~= "done" then return on_failed(writer_result) end
					local outer_writer, waiting_chunks, waiting_byte_count, received_byte_count = writer_result.value, {}, 0, 0
					--: is(waiting_chunks, List(String))
					local function flush_waiting_chunks(own_operation_sequence, on_flush_failed, on_written)
						--: is(own_operation_sequence, results.OperationSequence)
						--: is(on_flush_failed, Function({ results.ErrorResult }, {}))
						--: is(on_written, Function({}, {}))
						--: returns()
						if waiting_byte_count == 0 then return on_written() end
						local chunk = table.concat(waiting_chunks)
						waiting_chunks, waiting_byte_count = {}, 0
						own_operation_sequence.set_current_operation(outer_writer.write(chunk, function(write_result) if write_result.discriminator == "done" then on_written() else on_flush_failed(write_result) end end))
					end
					local untyped_writer = { write_content = function(chunk, write_callback)
						local own_operation_sequence = results.create_operation_sequence()
						received_byte_count = received_byte_count + #chunk
						event_loop.schedule(function()
							decompressed_random_access.process_in_steps(event_loop, own_operation_sequence, chunk, function(slice)
								local encoded_chunk = change_writer.encode_content_chunk(slice)
								waiting_chunks[#waiting_chunks + 1], waiting_byte_count = encoded_chunk, waiting_byte_count + #encoded_chunk
								return nil
							end, function()
								if own_operation_sequence.is_canceled() then return write_callback({ discriminator = "stopped" }) end
								if waiting_byte_count < CHUNK_BYTES then return write_callback(results.success_without_value) end
								flush_waiting_chunks(own_operation_sequence, write_callback, function() write_callback(results.success_without_value) end)
							end)
						end, event_loop.now_ms())
						return own_operation_sequence.operation
					end, finish_content = function(on_finish_failed, on_finished)
						local own_operation_sequence = results.create_operation_sequence_with_progress()
						waiting_changes[#waiting_changes + 1] = function(on_finished_change)
							local function finish_with_error(error_result)
								--: is(error_result, results.ErrorResult)
								--: returns()
								on_finished_change()
								on_finish_failed(error_result)
							end
							if current_state ~= state_before then return finish_with_error(results.failed("the archive changed while the file was being written")) end
							if added_item.size_bytes and received_byte_count ~= added_item.size_bytes then return finish_with_error(results.failed(("received %.0f bytes instead of %.0f"):format(received_byte_count, added_item.size_bytes))) end
							flush_waiting_chunks(own_operation_sequence, finish_with_error, function()
								write_segments(own_operation_sequence, state_before.file, change_writer.get_segments_after_content(), nil, outer_writer.write, finish_with_error, function()
									own_operation_sequence.set_current_operation(outer_writer.finish(function(result)
										if result.discriminator ~= "done" then return finish_with_error(result) end
										reload_archive(own_operation_sequence, result.value, finish_with_error, function()
											record_item_change(added_item.path)
											on_finished_change()
											on_finished()
										end)
									end))
								end)
							end)
						end
						event_loop.schedule(start_next_change, event_loop.now_ms())
						return own_operation_sequence.operation
					end, cancel_content = function(cancel_callback) return outer_writer.cancel(cancel_callback) end } --: is(untyped_writer, UntypedContentWriter)
					write_segments(operation_sequence, state_before.file, change_writer.segments_before_content, nil, outer_writer.write, function(error_result) outer_writer.cancel(function() on_failed(error_result) end) end, function() continuation(untyped_writer) end)
				end))
			end)
		end, event_loop.now_ms())
		return operation_sequence.operation
	end

	-- Only for paths of files that exist.
	local function get_file_entry(path)
		--: is(path, String)
		--: returns(folders.FileEntry)
		return factory.create_file_entry(path, assert((current_state.items_by_path[path])))
	end
	local function count_hard_links(item)
		--: is(item, ArchiveItem)
		--: returns(Number)
		local paths = item.file_id and current_state.paths_by_file_id[item.file_id]
		return paths and #paths or 1
	end
	local function create_added_file(path, item, content, size_bytes)
		--: is(path, String)
		--: is(item, Optional(ArchiveItem))
		--: is(content, Optional(String))
		--: is(size_bytes, Optional(Number))
		--: returns(AddedItem)
		return { path = path, discriminator = "file", link_target = nil, hard_link_target = nil, is_program = item ~= nil and item.is_program == true, size_bytes = content and #content or size_bytes, content = content }
	end
	local function create_kept_items_getter(path, shared_version)
		--: is(path, String)
		--: is(shared_version, SharedItemVersion)
		--: returns(Function({}, { Optional(List(KeptItem)), Optional(String) }))
		return function()
			local item, error_message = find_unchanged_item(path, shared_version.item_version)
			if not item then return nil, error_message end
			return list_kept_items(path), nil
		end
	end

	function factory.create_file(path, item, shared_version)
		--: is(path, String)
		--: is(item, ArchiveItem)
		--: is(shared_version, SharedItemVersion)
		--: returns(files.File)
		-- Refers to the archive as it was when this file was created.
		local content_state, content, item_version = current_state, codec.open_item_content(current_state.file, item), shared_version.item_version
		local get_kept_items = create_kept_items_getter(path, { item_version = item_version })
		local function read_part(range, callback)
			--: is(range, files.Range)
			--: is(callback, results.ResultCallback(String))
			--: returns(Operation)
			if content_state ~= current_state then
				local unchanged_item, error_message = find_unchanged_item(path, item_version)
				if not unchanged_item then return results.deliver_later(event_loop, callback, results.failed(error_message or "it no longer exists")) end
				content_state, content = current_state, codec.open_item_content(current_state.file, unchanged_item)
			end
			return content.read_part(range, callback)
		end
		local hard_link_count = count_hard_links(item)
		local function get_changed_file()
			shared_version.item_version = change_number_by_path[path] or 0
			return factory.create_file(path, assert((current_state.items_by_path[path])), shared_version)
		end
		local file = { is_same_as = path_locations.never_same, size_bytes = item.size_bytes, changed_at_unix_seconds = item.changed_at_unix_seconds, is_program = item.is_program, unpacked_bytes_before_start = content.unpacked_bytes_before_item,
			data_losses_on_change = data_losses, read_part = read_part, read = function() error("it's set below") end } --: is(file, files.File)
		file.read = function(callback)
			local error_message = item.size_bytes and files.find_size_error(item.size_bytes)
			if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
			return files.read_whole_file(file, callback)
		end
		if can_change and hard_link_count == 1 then
			file.replace = function(new_content, callback)
				return change_archive(function()
					local kept_items, error_message = get_kept_items()
					return kept_items, create_added_file(path, item, new_content, nil), error_message
				end, callback, function() callback(results.success(get_changed_file())) end)
			end
			if can_write_in_chunks then
				file.is_size_needed_first = codec.needs_size_in_advance
				file.replace_in_chunks = function(expected_size, callback) return create_untyped_writer(get_kept_items, create_added_file(path, item, nil, expected_size.size_bytes), callback, function(untyped_writer) callback(results.success(create_content_writer(untyped_writer, get_changed_file))) end) end
			end
		end
		if can_change and codec.can_store_is_program and item.is_program ~= nil then
			file.set_is_program = function(new_is_program, callback)
				return change_archive(function()
					local unchanged_item, error_message = find_unchanged_item(path, item_version)
					if not unchanged_item then return nil, nil, error_message end
					local kept_items = list_kept_items(nil)
					for _, kept_item in ipairs(kept_items) do if kept_item.item == unchanged_item or kept_item.item.file_id and kept_item.item.file_id == unchanged_item.file_id then kept_item.new_is_program = new_is_program end end
					return kept_items, nil, nil
				end, callback, function() callback(results.success(get_changed_file())) end)
			end
		end
		file_versions[file] = item_version
		return object_locations.register_file(path, file)
	end

	local function create_remove_method(path, shared_version)
		--: is(path, String)
		--: is(shared_version, SharedItemVersion)
		--: returns(Optional(Function({ results.ResultCallback(NoValue) }, { Operation })))
		if not can_change then return nil end
		local get_kept_items = create_kept_items_getter(path, shared_version)
		return function(callback)
			return change_archive(function()
				local kept_items, error_message = get_kept_items()
				return kept_items, nil, error_message
			end, callback, function()
				object_locations.record_removal(path)
				callback(results.success_without_value)
			end)
		end
	end

	-- is_folder: Whether to rename everything in the folder, too. target_folder_path: nil if the target folder isn't in this archive.
	--   target_folder_version: nil for the archive's own folder, and for renaming in place.
	local function rename_item(path, is_folder, item_version, target_folder_path, target_folder_version, target_name, callback, continuation)
		--: is(path, String)
		--: is(is_folder, Boolean)
		--: is(item_version, Number)
		--: is(target_folder_path, Optional(String))
		--: is(target_folder_version, Optional(Number))
		--: is(target_name, String)
		--: is(callback, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ String }, {}))
		--: returns(Operation)
		local target_path = target_folder_path == "" and target_name or (target_folder_path or "") .. "/" .. target_name
		return change_archive(function()
			local error_message = folders.find_name_error(target_name) or not target_folder_path and "the target folder isn't in this archive" or find_adding_error(target_folder_path or "", target_folder_version, target_name)
			if error_message then return nil, nil, error_message end
			local item, change_error = nil, find_folder_error(path, item_version)
			--: is(item, Optional(ArchiveItem)); is(change_error, Optional(String))
			if not is_folder then item, change_error = find_unchanged_item(path, item_version) end
			if change_error then return nil, nil, change_error end
			if is_folder and target_path:sub(1, #path + 1) == path .. "/" then return nil, nil, folder_error_messages.FOLDER_MOVED_INTO_ITSELF end
			local kept_items = list_kept_items(nil)
			for _, kept_item in ipairs(kept_items) do
				local item_path = M.normalize_path(kept_item.item.path)
				if item_path == path then kept_item.new_path = target_path elseif item_path and is_folder and item_path:sub(1, #path + 1) == path .. "/" then kept_item.new_path = target_path .. item_path:sub(#path + 1) end
			end
			return kept_items, nil, nil
		end, callback, function()
			object_locations.record_rename(path, target_path)
			for _, paths_as_keys in ipairs({ current_state.items_by_path, current_state.folder_paths }) do for moved_path in pairs(paths_as_keys) do if moved_path == target_path or moved_path:sub(1, #target_path + 1) == target_path .. "/" then record_item_change(moved_path) end end end
			continuation(target_path)
		end)
	end

	function factory.create_file_entry(path, item)
		--: is(path, String)
		--: is(item, ArchiveItem)
		--: returns(folders.FileEntry)
		local shared_version = { item_version = change_number_by_path[path] or 0 } --: is(shared_version, SharedItemVersion)
		local file, hard_link_count, kept_without = factory.create_file(path, item, shared_version), count_hard_links(item), create_kept_items_getter(path, shared_version)
		local file_entry = { discriminator = "file", entity_tag = entity_tag_from_version(shared_version.item_version), name = get_base_name(path), file = file, has_same_path = path_locations.never_same, known_hard_link_count = hard_link_count, remove = create_remove_method(path, shared_version) } --: is(file_entry, folders.FileEntry)
		if can_change then
			file_entry.rename = function(new_name, callback) return rename_item(path, false, shared_version.item_version, get_parent_path(path), nil, new_name, callback, function(new_path) callback(results.success(get_file_entry(new_path))) end) end
			file_entry.move_to = function(destination, callback) return rename_item(path, false, shared_version.item_version, object_locations.find_folder_path(destination.folder), folder_versions[destination.folder], destination.name, callback, function(new_path) callback(results.success(get_file_entry(new_path))) end) end
			if hard_link_count > 1 then
				file_entry.break_hard_link = function(callback)
					local operation_sequence = results.create_operation_sequence_with_progress()
					operation_sequence.set_current_operation(file.read(function(content)
						if content.discriminator ~= "done" then return callback(content) end
						operation_sequence.set_current_operation(change_archive(function()
							local kept_items, error_message = kept_without()
							return kept_items, create_added_file(path, item, content.value, nil), error_message
						end, callback, function()
							object_locations.record_removal(path)
							callback(results.success(get_file_entry(path)))
						end))
					end))
					return operation_sequence.operation
				end
			end
		end
		return object_locations.register_file_entry(path, file_entry)
	end

	function factory.create_subfolder(path)
		--: is(path, String)
		--: returns(folders.Subfolder)
		local base_name, item_version = get_base_name(path), change_number_by_path[path] or 0
		local subfolder_fields = { entity_tag = entity_tag_from_version(item_version), is_same_as = path_locations.never_same, has_same_path = path_locations.never_same } --: is(subfolder_fields, folders.SubfolderOnlyFields)
		if can_change then
			subfolder_fields.remove_if_empty = function(callback)
				return change_archive(function()
					local error_message = find_folder_error(path, item_version)
					if error_message then return nil, nil, error_message end
					if current_state.child_names_by_folder_path[path] then return nil, nil, base_name .. " isn't empty" end
					return list_kept_items(path), nil, nil
				end, callback, function()
					object_locations.record_removal(path)
					callback(results.success_without_value)
				end)
			end
			subfolder_fields.rename = function(new_name, callback) return rename_item(path, true, item_version, get_parent_path(path), nil, new_name, callback, function(new_path) callback(results.success(factory.create_subfolder(new_path))) end) end
			subfolder_fields.move_to = function(destination, callback) return rename_item(path, true, item_version, object_locations.find_folder_path(destination.folder), folder_versions[destination.folder], destination.name, callback, function(new_path) callback(results.success(factory.create_subfolder(new_path))) end) end
		end
		local subfolder = folders.subfolder_from_folder(base_name, factory.create_folder(path, item_version), subfolder_fields)
		folder_versions[subfolder] = item_version
		return object_locations.register_subfolder(path, subfolder)
	end

	local function create_link_entry(path, item)
		--: is(path, String)
		--: is(item, ArchiveItem)
		--: returns(folders.Link)
		return { discriminator = "link", entity_tag = entity_tag_from_version(change_number_by_path[path] or 0), name = get_base_name(path), link_target = item.link_target or "", remove = create_remove_method(path, { item_version = change_number_by_path[path] or 0 }) }
	end

	-- item_version: nil for the archive's own folder.
	function factory.create_folder(path, item_version)
		--: is(path, String)
		--: is(item_version, Optional(Number))
		--: returns(folders.Folder)
		local function get_entry_path(base_name)
			--: is(base_name, String)
			--: returns(String)
			return path == "" and base_name or path .. "/" .. base_name
		end
		local function create_entry(base_name)
			--: is(base_name, String)
			--: returns(folders.Entry)
			local entry_path = get_entry_path(base_name)
			local item = current_state.items_by_path[entry_path]
			if not item then return factory.create_subfolder(entry_path) end
			if item.discriminator == "file" then return factory.create_file_entry(entry_path, item) end
			if item.discriminator == "link" then return create_link_entry(entry_path, item) end
			return { discriminator = "other", entity_tag = entity_tag_from_version(change_number_by_path[entry_path] or 0), name = base_name, remove = create_remove_method(entry_path, { item_version = change_number_by_path[entry_path] or 0 }) }
		end
		-- Calls continuation if neither the folder nor the archive file has changed.
		local function run_if_unchanged(callback, continuation)
			--: is(callback, Function({ results.ErrorResult }, {}))
			--: is(continuation, Function({}, {}))
			--: returns(Operation)
			local operation_sequence = results.create_operation_sequence()
			event_loop.schedule(function()
				if operation_sequence.is_canceled() then return callback({ discriminator = "stopped" }) end
				local error_message = find_folder_error(path, item_version)
				if error_message then return callback(results.failed(error_message)) end
				-- Reading fails if other programs have changed the file.
				operation_sequence.set_current_operation(current_state.file.read_part({ from_byte = 0, byte_count = 1 }, function(read_result)
					if read_result.discriminator ~= "done" then return callback(read_result) end
					continuation()
				end))
			end, event_loop.now_ms())
			return operation_sequence.operation
		end
		local folder = { list = function(callback)
			return run_if_unchanged(callback, function()
				local entries = {}
				--: is(entries, List(folders.Entry))
				for i, base_name in ipairs(current_state.child_names_by_folder_path[path] or {}) do entries[i] = create_entry(base_name) end
				callback(results.success_with_list_page(entries, nil))
			end)
		end, find_entry_by_name = function(base_name, callback)
			return run_if_unchanged(callback, function()
				local is_found = not folders.find_name_error(base_name) and (current_state.items_by_path[get_entry_path(base_name)] ~= nil or current_state.folder_paths[get_entry_path(base_name)] ~= nil)
				callback(results.success(is_found and create_entry(base_name) or nil))
			end)
		end } --: is(folder, folders.Folder)
		local function list_items_if_name_is_free(base_name)
			--: is(base_name, String)
			--: returns(Optional(List(KeptItem)), Optional(String))
			local error_message = folders.find_name_error(base_name) or find_adding_error(path, item_version, base_name)
			if error_message then return nil, error_message end
			return list_kept_items(nil), nil
		end
		local function add_item(added_item, callback, continuation)
			--: is(added_item, AddedItem)
			--: is(callback, Function({ results.ErrorResult }, {}))
			--: is(continuation, Function({}, {}))
			--: returns(Operation)
			return change_archive(function()
				local kept_items, error_message = list_items_if_name_is_free(get_base_name(added_item.path))
				return kept_items, added_item, error_message
			end, callback, continuation)
		end
		-- A name that contains "/" would be a different path.
		if can_change then
			folder.add_file = function(file, callback)
				return folders.run_continuation_if_file_name_is_valid(event_loop, file.name, callback, function() return add_item(create_added_file(get_entry_path(file.name), nil, file.content, nil), callback, function() callback(results.success(get_file_entry(get_entry_path(file.name)))) end) end)
			end
			folder.add_folder = function(base_name, callback)
				return folders.run_continuation_if_file_name_is_valid(event_loop, base_name, callback, function()
					return add_item({ path = get_entry_path(base_name), discriminator = "folder", link_target = nil, hard_link_target = nil, is_program = false, size_bytes = 0, content = "" }, callback, function() callback(results.success(factory.create_subfolder(get_entry_path(base_name)))) end)
				end)
			end
			if codec.can_store_links then
				folder.add_link = function(new_link, callback)
					if new_link.link_target == "" or new_link.link_target:find("%z") then return results.deliver_later(event_loop, callback, results.failed("the target of the link is invalid")) end
					return folders.run_continuation_if_file_name_is_valid(event_loop, new_link.name, callback, function()
						return add_item({ path = get_entry_path(new_link.name), discriminator = "link", link_target = new_link.link_target, hard_link_target = nil, is_program = false, size_bytes = nil, content = nil }, callback, function()
							callback(results.success(create_link_entry(get_entry_path(new_link.name), assert((current_state.items_by_path[get_entry_path(new_link.name)])))))
						end)
					end)
				end
			end
			if codec.can_store_hard_links then
				folder.add_hard_link = function(new_hard_link, callback)
					return folders.run_continuation_if_file_name_is_valid(event_loop, new_hard_link.name, callback, function()
						local target_file_path = object_locations.find_file_path(new_hard_link.file) or ""
						return change_archive(function()
							local kept_items, error_message = list_items_if_name_is_free(new_hard_link.name)
							local item = current_state.items_by_path[target_file_path]
							if not item then return nil, nil, "that file isn't in this archive" end
							if (change_number_by_path[target_file_path] or 0) ~= file_versions[new_hard_link.file] then return nil, nil, get_base_name(target_file_path) .. " has changed since it was loaded" end
							return kept_items, { path = get_entry_path(new_hard_link.name), discriminator = "file", link_target = nil, hard_link_target = item, is_program = item.is_program == true, size_bytes = nil, content = nil }, error_message
						end, callback, function()
							object_locations.record_hard_link(get_entry_path(new_hard_link.name), target_file_path)
							callback(results.success(get_file_entry(get_entry_path(new_hard_link.name)))) end)
					end)
				end
			end
		end
		if can_write_in_chunks then
			folder.add_file_in_chunks = function(file, callback)
				return folders.run_continuation_if_file_name_is_valid(event_loop, file.name, callback, function()
					return create_untyped_writer(function() return list_items_if_name_is_free(file.name) end, create_added_file(get_entry_path(file.name), nil, nil, file.size_bytes), callback, function(untyped_writer)
						callback(results.success(create_content_writer(untyped_writer, function() return get_file_entry(get_entry_path(file.name)) end)))
					end)
				end)
			end
		end
		return object_locations.register_folder(path, folder)
	end

	return { discriminator = "folder", folder = factory.create_folder("", nil), problems = current_state.problems, data_losses_on_inner_change = data_losses }
end

function M.create_archive_format(options)
	--: is(options, ArchiveFormatOptions)
	--: returns(container_formats.ContainerFormat)
	local codec = options.codec
	return { name = codec.name, is_recognized = codec.is_recognized, read_inner_content = function(file, callback)
		local operation_sequence = results.create_operation_sequence()
		codec.list_items(operation_sequence, file, callback, function(listing)
			if #listing.items > M.MAX_ITEMS then return callback(results.failed(("it contains more than %.0f files"):format(M.MAX_ITEMS))) end
			callback(results.success(create_folder_content(options, file, listing)))
		end)
		return operation_sequence.operation
	end }
end

M.ArchiveItemContent = ArchiveItemContent
M.ArchiveChangeWriter = ArchiveChangeWriter
M.ArchiveCodec = ArchiveCodec
return M
