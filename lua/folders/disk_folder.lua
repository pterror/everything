-- Folders on the disks of this computer.
--
-- get_folder gives access to every file, so only pass DiskFolders to the part of a program that grants access. Pass Folders to all others.
--
-- Other processes access the disk (files.disks), one at a time for each folder from get_folder. Only the start of subscribe_to_changes
-- blocks this process. A change that was already sent can't be canceled, so on an unreachable disk its result comes when the disk is
-- available again.
--
-- Operations apply to exactly the listed item; files.disk_worker_tasks lists the remaining race conditions. Writes go to a temporary file
-- ".NAME.part-…" in the same folder, which remains if the program is killed. Replaced files keep their permissions, and new ones get 0644.
-- Links are never followed.
--
-- Properties are extended attributes, which other programs see as "user.NAME" (files.text_properties). Their texts can contain any bytes.
-- Programs that change the file in place keep them, but some others lose them.
local file_system = require("files.file_system")
local process_protocol = require("library_process.protocol")
local worker_process = require("worker_process")
local disk_worker_tasks = require("files.disk_worker_tasks")
local disks = require("files.disks")
local files = require("files.file")
local folders = require("folders.folder")
local path_identities = require("files.path_identities")
local text_properties = require("files.text_properties")
local property = require("search.property")
local results = require("results")
local disk_usage = require("disks.disk_usage")

-- on_entry_found(path, status): Called for every entry that is listed or found.
-- is_low_priority: For work in the background.
-- watch(path, callback): Returns a function that stops watching, or nil and an error message. If it's nil, subscribe_to_changes isn't
--   supported.
--: DiskFoldersOptions = { on_entry_found = Optional(Function({ String, file_system.FileStatus }, {})), is_low_priority = Optional(Boolean), start_worker_process = worker_process.StartWorkerProcess, schedule = Function({ Function({}, {}), Optional(Number) }, {}), now_ms = Function({}, { Number }), watch_folder = Optional(Function({ String, file_system.FileSystemEventCallback }, { Optional(Function({}, {})), Optional(String) })) }
--: is_data_type(DiskFoldersOptions)
--: local Operation = results.Operation
-- The entries of a folder with little data for each, for long lists. The maps have no value where something doesn't apply.
-- changed_at_unix_seconds_by_index: Only for files and folders.
-- version_tags: Texts that change when anything about the entry changes.
-- find_entry_at_index(index): Returns the entry as `list` does.
--: CompactListing = { names = List(String), is_folder_by_index = Map(Number, Boolean), size_bytes_by_index = Map(Number, Number), changed_at_unix_seconds_by_index = Map(Number, Number), is_hidden_by_index = Map(Number, Boolean), version_tags = List(String), find_entry_at_index = Function({ Number }, { Optional(folders.Entry) }) }
-- count: The number of entries that aren't hidden. names: The first of them by name.
--: FolderSummary = { count = Number, names = List(String) }
--: CompactReaders = { list_compactly = Function({ Function({ Optional(CompactListing), String }, {}) }, {}), summarize = Function({ Number, Function({ Optional(FolderSummary), String }, {}) }, {}) }
--: local NoValue = results.NoValue
--: local Value = process_protocol.Value
--: local Status = file_system.FileStatus
--: KnownFile = { path = String, identity = String, status = Status }
--: LatestStatus = { status = Status }
-- "outermost": A folder that was opened by path; operations apply to any folder there. "listed": Only to the folder with this status.
--: FolderReference = OneOf({ discriminator = "outermost", path = String }, { discriminator = "listed", path = String, status = Status })
--: KnownFolder = { identity = String, status = Status }

local MAX_MESSAGE_BYTES = 4 * 2 ^ 20
local RETRY_MS = 1000
-- How long unpacking a list can take before other work gets a turn.
local MAX_TURN_MS = 8
-- How often measure_disk_usage reports its progress.
local PROGRESS_INTERVAL_MS = 400
local NONE = process_protocol.NONE

-- The part of DiskFolders that copies and moves entries.
local EntryTransfers = {} --: is_interface(EntryTransfers)
function EntryTransfers.copy_entry(entry, destination, on_copied)
	--: is(entry, OneOf(folders.FileEntry, folders.Subfolder)); is(destination, folders.EntryDestination); is(on_copied, results.ResultCallback(results.WithDataLosses(results.NoValue)))
	--: returns(Optional(results.Operation))
end
function EntryTransfers.move_entry_by_copying(entry, destination, on_moved)
	--: is(entry, OneOf(folders.FileEntry, folders.Subfolder)); is(destination, folders.EntryDestination); is(on_moved, results.ResultCallback(results.WithDataLosses(results.NoValue)))
	--: returns(Optional(results.Operation))
end

-- copy_entry(entry, destination, callback): Copies a file or folder with all metadata and links, in a separate process. Returns nil if
--   the entry or the destination isn't from these DiskFolders. The copy is called "NAME.part" until it's complete. If copying a folder
--   fails or is canceled, this remains. Reports the number of copied files, or the bytes for a single file.
-- move_entry_by_copying(entry, destination, callback): Like copy_entry, but moves between file systems, which move_to can't do. Removes the
--   originals once everything was copied, and otherwise the copy (files.disk_worker_tasks).
-- move_entries(source_folder_path, destination_folder_path, requests, callback): Moves the entries in this order and stops at the first
--   failure. Calls back with the new names and version tags of the moved ones, and with an error message or "".
-- read_compact_listing, read_folder_summary: Call back with nil and an error message if they fail.
-- measure_disk_usage(path, min_share, max_depth, callback): Measures as disks.disk_usage does, but in the process for disk access. Calls
--   back repeatedly until State.is_finished. Returns a function that stops it.
--: extends(DiskFolders, EntryTransfers)
local DiskFolders = {} --: is_interface(DiskFolders)
function DiskFolders.get_folder(folder_path)
	--: is(folder_path, String)
	--: returns(folders.Folder)
end
DiskFolders.copy_entry = EntryTransfers.copy_entry
DiskFolders.move_entry_by_copying = EntryTransfers.move_entry_by_copying
function DiskFolders.move_entries(source_folder_path, destination_folder_path, move_requests, on_moved)
	--: is(source_folder_path, String); is(destination_folder_path, String); is(move_requests, List(folders.EntryMoveRequest)); is(on_moved, Function({ List(folders.MovedEntry), String }, {}))
	--: returns()
end
function DiskFolders.read_compact_listing(folder_path, on_listing_read)
	--: is(folder_path, String); is(on_listing_read, Function({ Optional(CompactListing), String }, {}))
	--: returns()
end
function DiskFolders.read_folder_summary(folder_path, max_name_count, on_summary_read)
	--: is(folder_path, String); is(max_name_count, Number); is(on_summary_read, Function({ Optional(FolderSummary), String }, {}))
	--: returns()
end
function DiskFolders.measure_disk_usage(folder_path, min_share, max_depth, on_measurement)
	--: is(folder_path, String); is(min_share, Number); is(max_depth, Number); is(on_measurement, Function({ disk_usage.DiskUsageMeasurement }, {}))
	--: returns(Function({}, {}))
end
function DiskFolders.close()
	--: returns()
end

return function(options)
	--: is(options, DiskFoldersOptions)
	--: returns(DiskFolders)
	local create_disk_client, close_disks = disks.create_disk_client_factory({ start_worker_process = options.start_worker_process, schedule = options.schedule, now_ms = options.now_ms, has_low_priority = options.is_low_priority })
	local event_loop = { now_ms = options.now_ms, schedule = options.schedule } --: is(event_loop, results.EventLoop)
	-- Contains all returned folders, so that entries can be moved into them.
	local references_by_folder = weak_map() --: is(references_by_folder, Map(folders.Folder, FolderReference))
	local known_files_by_file = weak_map() --: is(known_files_by_file, Map(files.File, KnownFile))
	local paths_by_file_entry = weak_map() --: is(paths_by_file_entry, Map(folders.FileEntry, String))
	local known_folders_by_subfolder = weak_map() --: is(known_folders_by_subfolder, Map(folders.Subfolder, KnownFolder))
	local compact_readers_by_folder = weak_map() --: is(compact_readers_by_folder, Map(folders.Folder, CompactReaders))
	local identities = path_identities.new()
	local function is_same_file(known_file, other_known_file)
		--: is(known_file, Optional(KnownFile))
		--: is(other_known_file, Optional(KnownFile))
		--: returns(Boolean)
		if not known_file or not other_known_file then return false end
		if known_file.identity == other_known_file.identity then return true end
		-- Inode numbers are reused after deletion, so they only prove identity if there are several hard links.
		return (known_file.status.hard_link_count > 1 or other_known_file.status.hard_link_count > 1) and known_file.status.inode_number == other_known_file.status.inode_number and known_file.status.device_id == other_known_file.status.device_id
	end

	-- Must use the same fields as the comparison in files.disk_worker_tasks. folders.entity_tags parses this format.
	local function entity_tag_from_status(status)
		--: is(status, Status)
		--: returns(String)
		local item_tag = ("%s %.0f %.0f %s"):format(status.file_type, status.device_id, status.inode_number, status.birth_time)
		return status.file_type == "file" and ("%s %.0f %.0f.%09.0f"):format(item_tag, status.size, status.mtime, status.mtime_nsec) or item_tag
	end

	local function create_root_folder(disk, root_path)
		--: is(disk, disks.DiskClient)
		--: is(root_path, String)
		--: returns(folders.Folder)
		local M = {}

		local function run_task(task_name, arguments, is_change, on_error, continuation)
			--: is(task_name, String)
			--: is(arguments, List(Value))
			--: is(is_change, Boolean)
			--: is(on_error, Function({ results.ErrorResult }, {}))
			--: is(continuation, Function({ List(Value) }, {}))
			--: returns()
			disk.run_task(task_name, arguments, function(values, error_message)
				if values then return continuation(values) end
				if error_message then return on_error(results.failed(error_message or "")) end
				local process_ended_message = "the process for disk access ended unexpectedly"
				if is_change then on_error({ discriminator = "unclear", error_message = process_ended_message }) else on_error({ discriminator = "not now", error_message = process_ended_message, retry_after_ms = nil }) end
			end)
		end

		-- Read-only tasks can be canceled at any time, because their result can be ignored.
		local function run_read_only(start_task, callback)
			--: is(start_task, Function({ results.ResultCallback(T) }, {}))
			--: is(callback, results.ResultCallback(T))
			--: returns(Operation)
			local is_finished = false
			local function finish(result)
				if is_finished then return end
				is_finished = true
				callback(result)
			end
			--: is(finish, results.ResultCallback(T))
			start_task(finish)
			return { cancel = function() results.deliver_later(event_loop, finish, { discriminator = "stopped" }) end }
		end

		-- Returns the two arguments that identify a folder in files.disk_worker_tasks.
		local function arguments_from_reference(folder_reference)
			--: is(folder_reference, FolderReference)
			--: returns(String, Value)
			if folder_reference.discriminator == "outermost" then return folder_reference.path, disk_worker_tasks.OUTERMOST end
			return folder_reference.path, disk_worker_tasks.value_from_status(folder_reference.status)
		end
		local function path_in_folder(folder_reference, name)
			--: is(folder_reference, FolderReference); is(name, String)
			--: returns(String)
			return folder_reference.path .. (folder_reference.path:sub(-1) == "/" and "" or "/") .. name
		end

		-- expected_status: nil accepts any file at this path, which is only allowed for File.read.
		local function read(path, expected_status, start_offset, requested_byte_count, callback)
			--: is(path, String)
			--: is(expected_status, Optional(Status))
			--: is(start_offset, Number)
			--: is(requested_byte_count, Optional(Number))
			--: is(callback, results.ResultCallback(String))
			--: returns(Operation)
			local operation_sequence, content_parts, read_byte_count, last_status = results.create_operation_sequence_with_progress(), {}, 0, expected_status
			--: is(content_parts, List(String)); is(last_status, Optional(Status))
			if requested_byte_count and requested_byte_count <= 0 then return results.deliver_later(event_loop, callback, results.success("")) end
			local read_operation = run_read_only(function(finish)
				local function read_next_chunk()
					--: returns()
					local chunk_size = math.min(MAX_MESSAGE_BYTES, requested_byte_count and requested_byte_count - read_byte_count or MAX_MESSAGE_BYTES)
					if chunk_size <= 0 or operation_sequence.is_canceled() then return finish(results.success(table.concat(content_parts))) end
					local task_name, arguments = "read_current_file", { path, start_offset + read_byte_count, chunk_size } --: is(arguments, List(Value))
					if last_status then task_name, arguments = "read_file", { path, disk_worker_tasks.value_from_status(last_status), start_offset + read_byte_count, chunk_size } end
					run_task(task_name, arguments, false, finish, function(values)
						local chunk_value, current_status = values[1], disk_worker_tasks.status_from_value(values[2])
						local chunk = type(chunk_value) == "string" and chunk_value or ""
						content_parts[#content_parts + 1], read_byte_count, last_status = chunk, read_byte_count + #chunk, current_status
						local error_message = files.find_size_error(read_byte_count)
						if error_message then return finish(results.failed(error_message)) end
						operation_sequence.report_progress({ completed_count = read_byte_count, total_count = requested_byte_count or current_status and current_status.size - start_offset or nil, unit = "bytes" })
						if #chunk < chunk_size then return finish(results.success(table.concat(content_parts))) end
						read_next_chunk()
					end)
				end
				read_next_chunk()
			end, callback)
			return { cancel = function()
				operation_sequence.operation.cancel()
				read_operation.cancel()
			end, subscribe_to_progress = operation_sequence.operation.subscribe_to_progress }
		end

		local function run_change(task_name, arguments, callback)
			--: is(task_name, String)
			--: is(arguments, List(Value))
			--: is(callback, results.ResultCallback(NoValue))
			--: returns(Operation)
			run_task(task_name, arguments, true, callback, function() callback(results.success_without_value) end)
			return { cancel = function() end }
		end

		-- task_name, arguments: The task of files.disk_worker_tasks that creates the temporary file: "start_new_file", or
		--   "start_replacement" to replace one.
		local function open_writer(task_name, arguments, create_result, on_error, continuation)
			--: is(task_name, OneOf("start_new_file", "start_replacement"))
			--: is(arguments, List(Value))
			--: is(on_error, Function({ results.ErrorResult }, {}))
			--: is(create_result, Function({ Status }, { T }))
			--: is(continuation, Function({ results.ContentWriter(T) }, {}))
			--: returns()
			run_task(task_name, arguments, false, on_error, function(values)
				local temporary_file_id, is_open = values[1], true
				if type(temporary_file_id) ~= "string" then return on_error(results.failed("it can't be written")) end
				disk.acquire()
				local function release_disk()
					if is_open then disk.release() end
					is_open = false
				end
				local function cancel_writing(continue_after_cancel)
					--: is(continue_after_cancel, Function({}, {}))
					--: returns(Operation)
					local function finish_cancel()
						release_disk()
						continue_after_cancel()
					end
					run_task("cancel_file", { temporary_file_id }, false, finish_cancel, finish_cancel)
					return { cancel = function() end }
				end
				-- Of the first write that didn't write everything, for example because the disk is full.
				local write_error_result = nil --: is(write_error_result, Optional(results.ErrorResult))
				continuation({ write = function(content, callback)
					local written_byte_count = 0
					local operation_sequence = results.create_operation_sequence()
					local function fail(error_result)
						--: is(error_result, results.ErrorResult)
						--: returns()
						write_error_result = write_error_result or error_result
						callback(error_result)
					end
					local function write_next_chunk()
						--: returns()
						if operation_sequence.is_canceled() then return fail({ discriminator = "stopped" }) end
						if written_byte_count >= #content and written_byte_count > 0 then return callback(results.success_without_value) end
						local chunk = content:sub(written_byte_count + 1, written_byte_count + MAX_MESSAGE_BYTES)
						written_byte_count = written_byte_count + math.max(1, #chunk)
						run_task("write_chunk", { temporary_file_id, chunk }, false, fail, write_next_chunk)
					end
					write_next_chunk()
					return operation_sequence.operation
				end, finish = function(callback)
					local error_result = write_error_result
					-- Otherwise an incomplete file would get the name.
					if error_result then return cancel_writing(function() callback(error_result) end) end
					run_task("finish_file", { temporary_file_id }, true, function(error_result)
						release_disk()
						callback(error_result)
					end, function(result_values)
						release_disk()
						local status = disk_worker_tasks.status_from_value(result_values[1])
						if status then callback(results.success(create_result(status))) end
					end)
					return { cancel = function() end }
				end, cancel = function(callback)
					return cancel_writing(function() callback(results.success_without_value) end)
				end })
			end)
		end

		local function create_writer_opener(task_name, arguments, create_result)
			--: is(task_name, OneOf("start_new_file", "start_replacement"))
			--: is(arguments, List(Value))
			--: is(create_result, Function({ Status }, { T }))
			--: returns(Function({ results.ResultCallback(results.ContentWriter(T)) }, { Operation }))
			return function(callback)
				open_writer(task_name, arguments, create_result, callback, function(writer) callback(results.success(writer)) end)
				return { cancel = function() end }
			end
		end

		-- expected_status: From when the item was listed.
		local function rename(path, expected_status, destination_folder, destination_name, callback, continuation)
			--: is(path, String)
			--: is(expected_status, Status)
			--: is(destination_folder, FolderReference); is(destination_name, String)
			--: is(callback, Function({ results.ErrorResult }, {}))
			--: is(continuation, Function({ String, Status }, {}))
			--: returns(Operation)
			local destination_path, folder_path, folder_status = path_in_folder(destination_folder, destination_name), arguments_from_reference(destination_folder)
			run_task("rename_item", { path, disk_worker_tasks.value_from_status(expected_status), folder_path, folder_status, destination_name }, true, callback, function(values)
				local status = disk_worker_tasks.status_from_value(values[1])
				if path ~= destination_path then identities.record_rename(path, destination_path) end
				if status then continuation(destination_path, status) end
			end)
			return { cancel = function() end }
		end
		-- Accepts any folder that is at the parent path now.
		local function rename_in_folder(path, name, expected_status, new_name, callback, continuation)
			--: is(path, String); is(name, String); is(expected_status, Status); is(new_name, String)
			--: is(callback, Function({ results.ErrorResult }, {}))
			--: is(continuation, Function({ String, Status }, {}))
			--: returns(Operation)
			local folder_path = path:sub(1, #path - #name - 1)
			return folders.run_continuation_if_file_name_is_valid(event_loop, new_name, callback, function() return rename(path, expected_status, { discriminator = "outermost", path = folder_path == "" and "/" or folder_path }, new_name, callback, continuation) end)
		end
		local function move(path, expected_status, destination, callback, continuation)
			--: is(path, String)
			--: is(expected_status, Status)
			--: is(destination, folders.EntryDestination)
			--: is(callback, Function({ results.ErrorResult }, {}))
			--: is(continuation, Function({ String, Status }, {}))
			--: returns(Operation)
			return folders.run_continuation_if_file_name_is_valid(event_loop, destination.name, callback, function()
				local folder_reference = references_by_folder[destination.folder]
				if not folder_reference then
					event_loop.schedule(function() callback(results.failed("that folder isn't on a local disk")) end, event_loop.now_ms())
					return { cancel = function() end }
				end
				return rename(path, expected_status, folder_reference, destination.name, callback, continuation)
			end)
		end

		-- latest_status: Shared with the FileEntry, so that it's informed of changes made through this file.
		function M.file(path, name, status, latest_status)
			--: is(path, String)
			--: is(name, String)
			--: is(status, Status)
			--: is(latest_status, LatestStatus)
			--: returns(files.File)
			local function file_after_change(new_status)
				--: is(new_status, Status)
				--: returns(files.File)
				latest_status.status = new_status
				return M.file(path, name, new_status, latest_status)
			end
			local known_file = { path = path, identity = identities.get_identity(path), status = status } --: is(known_file, KnownFile)
			local file = { is_same_as = function(other_file) return is_same_file(known_file, known_files_by_file[other_file]) end, size_bytes = status.size, changed_at_unix_seconds = status.mtime + status.mtime_nsec / 1e9, version = disk_worker_tasks.version_from_status(status), is_program = status.permission_bits % 128 >= 64,
				unpacked_bytes_before_start = nil, data_losses_on_change = {},
				read = function(callback) return read(path, nil, 0, nil, callback) end,
				read_part = function(range, callback) return read(path, status, range.from_byte, range.byte_count, callback) end,
				set_is_program = function(is_program, callback)
					run_task("set_is_program", { path, disk_worker_tasks.value_from_status(status), is_program }, true, callback, function(values)
						local new_status = disk_worker_tasks.status_from_value(values[1])
						if new_status then callback(results.success(file_after_change(new_status))) end
					end)
					return { cancel = function() end }
				end,
				set_changed_at = function(seconds, callback)
					local whole_seconds = math.floor(seconds)
					run_task("set_modification_time", { path, disk_worker_tasks.value_from_status(status), whole_seconds, math.floor((seconds - whole_seconds) * 1e9) }, true, callback, function(values)
						local new_status = disk_worker_tasks.status_from_value(values[1])
						if new_status then callback(results.success(file_after_change(new_status))) end
					end)
					return { cancel = function() end }
				end } --: is(file, files.File)
			file.list_properties = function(callback)
				return run_read_only(function(finish)
					run_task("list_properties", { path, disk_worker_tasks.value_from_status(status) }, false, finish, function(values)
						local property_list, properties = values[1], {}
						--: is(properties, List(property.Property))
						for _, property_value in ipairs(type(property_list) == "table" and property_list.discriminator == "items" and property_list.items or {}) do
							local property_name, property_text = nil, nil
							--: is(property_name, Optional(Value)); is(property_text, Optional(Value))
							if type(property_value) ~= "table" then property_name = nil
							elseif property_value.discriminator == "fields" then property_name, property_text = property_value.fields.name, property_value.fields.text
							else property_name = nil end
							if type(property_name) == "string" and type(property_text) == "string" then properties[#properties + 1] = text_properties.property_from_stored_property({ name = property_name, text = property_text }) end
						end
						finish(results.success(properties))
					end)
				end, callback)
			end
			local function create_property_changer(change_type)
				--: is(change_type, String)
				--: returns(Function({ property.Property, results.ResultCallback(NoValue) }, { Operation }))
				return function(changed_property, callback)
				local _, error_message = text_properties.stored_property_from_property(changed_property)
				-- A property that can't be stored can't exist either, so removing it succeeds.
				if error_message or changed_property.discriminator ~= "text" then return results.deliver_later(event_loop, callback, change_type == "remove" and results.success_without_value or results.failed(error_message or "")) end
				return run_change("change_property", { path, disk_worker_tasks.value_from_status(status), change_type, changed_property.name, changed_property.text }, callback)
			end end
			file.set_property, file.add_another_property, file.remove_property = create_property_changer("set"), create_property_changer("add another"), create_property_changer("remove")
			if status.hard_link_count <= 1 then
				file.delete_everywhere = function(callback)
					run_task("delete_file_without_other_links", { path, disk_worker_tasks.value_from_status(status) }, true, callback, function()
						identities.record_removal(path)
						callback(results.success_without_value)
					end)
					return { cancel = function() end }
				end
				local open_replacement_writer = create_writer_opener("start_replacement", { path, disk_worker_tasks.value_from_status(status) }, file_after_change)
				file.replace, file.replace_in_chunks = function(content, callback) return files.write_in_chunks(open_replacement_writer, content, MAX_MESSAGE_BYTES, callback) end, function(_, callback) return open_replacement_writer(callback) end
			end
			known_files_by_file[file] = known_file
			return file
		end

		function M.create_file_entry(path, name, status)
			--: is(path, String)
			--: is(name, String)
			--: is(status, Status)
			--: returns(folders.FileEntry)
			local latest_status = { status = status } --: is(latest_status, LatestStatus)
			local file = M.file(path, name, status, latest_status)
			local break_hard_link = nil
			--: is(break_hard_link, Optional(Function({ results.ResultCallback(folders.FileEntry) }, { Operation })))
			if status.hard_link_count > 1 then
				break_hard_link = function(callback) return files.copy_content(file, create_writer_opener("start_replacement", { path, disk_worker_tasks.value_from_status(status) }, function(new_status)
					--: is(new_status, Status)
					return M.create_file_entry(path, name, new_status)
				end), callback) end
			end
			local file_entry = { discriminator = "file", is_hidden = status.is_hidden, entity_tag = entity_tag_from_status(status), name = name, file = file, known_hard_link_count = status.hard_link_count, break_hard_link = break_hard_link,
				has_same_path = function(other_file_entry) return paths_by_file_entry[other_file_entry] == path end,
				remove = function(callback)
					run_task("remove_item", { path, disk_worker_tasks.value_from_status(latest_status.status) }, true, callback, function()
						identities.record_removal(path)
						callback(results.success_without_value)
					end)
					return { cancel = function() end }
				end,
				rename = function(new_name, callback) return rename_in_folder(path, name, latest_status.status, new_name, callback, function(new_path, new_status) callback(results.success(M.create_file_entry(new_path, new_name, new_status))) end) end,
				move_to = function(destination, callback) return move(path, latest_status.status, destination, callback, function(new_path, new_status) callback(results.success(M.create_file_entry(new_path, destination.name, new_status))) end) end } --: is(file_entry, folders.FileEntry)
			paths_by_file_entry[file_entry] = path
			return file_entry
		end

		function M.create_subfolder_entry(path, name, status)
			--: is(path, String)
			--: is(name, String)
			--: is(status, Status)
			--: returns(folders.Subfolder)
			local known_folder = { identity = identities.get_identity(path), status = status } --: is(known_folder, KnownFolder)
			local subfolder = folders.subfolder_from_folder(name, M.folder({ discriminator = "listed", path = path, status = status }), { is_hidden = status.is_hidden, changed_at_unix_seconds = status.mtime + status.mtime_nsec / 1e9, entity_tag = entity_tag_from_status(status), is_same_as = function(other_subfolder)
				local other_known_folder = known_folders_by_subfolder[other_subfolder]
				return other_known_folder ~= nil and other_known_folder.identity == known_folder.identity and disk_worker_tasks.is_same_item(other_known_folder.status, status)
			end, has_same_path = function(other_subfolder)
				local other_reference = references_by_folder[other_subfolder]
				return other_reference ~= nil and other_reference.path == path
			end,
				remove_if_empty = function(callback)
					run_task("remove_folder", { path, disk_worker_tasks.value_from_status(status) }, true, callback, function()
						identities.record_removal(path)
						callback(results.success_without_value)
					end)
					return { cancel = function() end }
				end,
				rename = function(new_name, callback) return rename_in_folder(path, name, status, new_name, callback, function(new_path, new_status) callback(results.success(M.create_subfolder_entry(new_path, new_name, new_status))) end) end,
				move_to = function(destination, callback) return move(path, status, destination, callback, function(new_path, new_status) callback(results.success(M.create_subfolder_entry(new_path, destination.name, new_status))) end) end })
			known_folders_by_subfolder[subfolder] = known_folder
			references_by_folder[subfolder] = { discriminator = "listed", path = path, status = status }
			return subfolder
		end

		-- For links and other entries.
		local function create_remover(path, status)
			--: is(path, String)
			--: is(status, Status)
			--: returns(Function({ results.ResultCallback(NoValue) }, { Operation }))
			return function(callback) return run_change("remove_item", { path, disk_worker_tasks.value_from_status(status) }, callback) end
		end

		local function create_change_subscriber(folder_reference)
			--: is(folder_reference, FolderReference)
			--: returns(Optional(Function({ results.EventListener(String) }, { Operation })))
			local path, watch = folder_reference.path, options.watch_folder
			if not watch then return nil end
			return function(listener)
				local steady_listener, stop_watching, is_canceled, is_first_start = results.create_order_enforcing_listener(listener), nil, false, true
				--: is(stop_watching, Optional(Function({}, {})))
				local function start_watching()
					--: returns()
					if is_canceled then return end
					local stop_new_watch, error_message = watch(path, function(event_type, entry_name)
						if is_canceled then return end
						if event_type == "gone" or event_type == "went" and entry_name == "" then
							if stop_watching then stop_watching() end
							steady_listener.on_interrupted("the folder no longer exists")
							return event_loop.schedule(start_watching, event_loop.now_ms() + RETRY_MS)
						elseif event_type == "lost" then
							steady_listener.on_interrupted("there were too many changes at once")
							return steady_listener.on_started({ can_have_missed_events = true })
						end
						-- Skips temporary files, whose final name is reported once they are complete, and events of the folder itself.
						if entry_name ~= "" and not entry_name:find("^%..*%.part%-%x+$") then steady_listener.on_event(entry_name) end
					end)
					if not stop_new_watch then
						steady_listener.on_interrupted(error_message or "changes can't be watched")
						return event_loop.schedule(start_watching, event_loop.now_ms() + RETRY_MS)
					end
					stop_watching = stop_new_watch
					local function report_started()
						if is_canceled or stop_watching ~= stop_new_watch then return end
						steady_listener.on_started({ can_have_missed_events = not is_first_start })
						is_first_start = false
					end
					if folder_reference.discriminator == "outermost" then return report_started() end
					-- The watch was started by path, so check that it's still the listed folder.
					run_task("check_item", { path, disk_worker_tasks.value_from_status(folder_reference.status) }, false, function(error_result)
						if is_canceled or stop_watching ~= stop_new_watch then return end
						stop_new_watch()
						stop_watching = nil
						steady_listener.on_interrupted(results.error_message_from_result(error_result))
						event_loop.schedule(start_watching, event_loop.now_ms() + RETRY_MS)
					end, report_started)
				end
				event_loop.schedule(start_watching, event_loop.now_ms())
				return { cancel = function()
					is_canceled = true
					event_loop.schedule(start_watching, nil)
					local stop_current_watch = stop_watching
					if stop_current_watch then stop_current_watch() end
				end }
			end
		end

		function M.folder(folder_reference)
			--: is(folder_reference, FolderReference)
			--: returns(folders.Folder)
			local folder_path, folder_status = arguments_from_reference(folder_reference)
			local function create_new_file_opener(name)
				--: is(name, String)
				--: returns(Function({ results.ResultCallback(folders.NewFileWriter) }, { Operation }))
				return create_writer_opener("start_new_file", { folder_path, folder_status, name }, function(new_status)
					--: is(new_status, Status)
					return M.create_file_entry(path_in_folder(folder_reference, name), name, new_status)
				end)
			end
			local function create_entry(name, status, link_target)
				--: is(name, String); is(status, Status); is(link_target, String)
				--: returns(folders.Entry)
				local entry_path, on_entry_found = path_in_folder(folder_reference, name), options.on_entry_found
				if on_entry_found then on_entry_found(entry_path, status) end
				if status.file_type == "file" then return M.create_file_entry(entry_path, name, status) end
				if status.file_type == "dir" then return M.create_subfolder_entry(entry_path, name, status) end
				if status.file_type == "link" then return { discriminator = "link", is_hidden = status.is_hidden, entity_tag = entity_tag_from_status(status), name = name, link_target = link_target, remove = create_remover(entry_path, status) } end
				return { discriminator = "other", is_hidden = status.is_hidden, entity_tag = entity_tag_from_status(status), name = name, remove = create_remover(entry_path, status) }
			end
			local function entry_from_value(value)
				--: is(value, Value)
				--: returns(Optional(folders.Entry))
				local status = disk_worker_tasks.status_from_value(value)
				local name, link_target = nil, nil
				--: is(name, Optional(Value)); is(link_target, Optional(Value))
				if type(value) ~= "table" then name = nil
				elseif value.discriminator == "fields" then name, link_target = value.fields.name, value.fields.link_target
				else name = nil end
				if not status or type(name) ~= "string" then return nil end
				return create_entry(name, status, type(link_target) == "string" and link_target or "")
			end
			local function list_compactly(callback)
				--: is(callback, Function({ Optional(CompactListing), String }, {}))
				--: returns()
				run_task("list_items", { folder_path, folder_status }, false, function(error_result) callback(nil, results.error_message_from_result(error_result)) end, function(values)
					local item_list = values[1]
					local packed_texts = type(item_list) == "table" and item_list.discriminator == "items" and item_list.items or {} --: is(packed_texts, List(Value))
					local names, version_tags, is_folder_by_index, size_bytes_by_index, changed_at_by_index, is_hidden_by_index = {}, {}, {}, {}, {}, {}
					--: is(names, List(String)); is(version_tags, List(String)); is(is_folder_by_index, Map(Number, Boolean)); is(size_bytes_by_index, Map(Number, Number)); is(changed_at_by_index, Map(Number, Number)); is(is_hidden_by_index, Map(Number, Boolean))
					local compact_listing = { names = names, version_tags = version_tags, is_folder_by_index = is_folder_by_index, size_bytes_by_index = size_bytes_by_index, changed_at_unix_seconds_by_index = changed_at_by_index, is_hidden_by_index = is_hidden_by_index, find_entry_at_index = function(index)
						local name, version_tag = names[index], version_tags[index]
						if not name or not version_tag then return nil end
						return create_entry(name, disk_worker_tasks.status_from_text(version_tag))
					end } --: is(compact_listing, CompactListing)
					local packed_text_index = 0
					local function unpack_next_texts()
						--: returns()
						local turn_end_ms = event_loop.now_ms() + MAX_TURN_MS
						while packed_text_index < #packed_texts do
							packed_text_index = packed_text_index + 1
							local packed_text, name = packed_texts[packed_text_index], nil --: is(name, Optional(String))
							for _, unpacked_value in ipairs(type(packed_text) == "string" and process_protocol.unpacked(packed_text) or {}) do
								if type(unpacked_value) ~= "string" then continue end
								if not name then name = unpacked_value continue end
								local entry_index = #names + 1
								local file_type, size_bytes, changed_at_unix_seconds, is_hidden = disk_worker_tasks.parse_status_summary(unpacked_value)
								names[entry_index], version_tags[entry_index], name = name, unpacked_value, nil
								if file_type == "dir" then is_folder_by_index[entry_index], changed_at_by_index[entry_index] = true, changed_at_unix_seconds elseif file_type == "file" then size_bytes_by_index[entry_index], changed_at_by_index[entry_index] = size_bytes, changed_at_unix_seconds end
								if is_hidden then is_hidden_by_index[entry_index] = true end
							end
							if event_loop.now_ms() >= turn_end_ms and packed_text_index < #packed_texts then return event_loop.schedule(function() unpack_next_texts() end, event_loop.now_ms()) end
						end
						callback(compact_listing, "")
					end
					unpack_next_texts()
				end)
			end
			local function summarize(max_names, callback)
				--: is(max_names, Number); is(callback, Function({ Optional(FolderSummary), String }, {}))
				--: returns()
				run_task("summarize_folder", { folder_path, folder_status, max_names }, false, function(error_result) callback(nil, results.error_message_from_result(error_result)) end, function(values)
					local count, names = values[1], {} --: is(names, List(String))
					for value_index, value in ipairs(values) do if value_index > 1 and type(value) == "string" then names[#names + 1] = value end end
					local folder_summary = { count = type(count) == "number" and count or 0, names = names } --: is(folder_summary, FolderSummary)
					callback(folder_summary, "")
				end)
			end
			local folder = {
				find_entry_by_name = function(name, callback)
					if folders.find_name_error(name) then return results.deliver_later(event_loop, callback, results.success(nil)) end
					return run_read_only(function(finish)
						run_task("find_item", { folder_path, folder_status, name }, false, finish, function(values) finish(results.success(entry_from_value(values[1] or NONE))) end)
					end, callback)
				end,
				list = function(callback)
					return run_read_only(function(finish)
						run_task("list_items", { folder_path, folder_status }, false, finish, function(values)
							local item_list = values[1]
							local packed_texts = type(item_list) == "table" and item_list.discriminator == "items" and item_list.items or {} --: is(packed_texts, List(Value))
							-- Creates entries in pages of at most MAX_TURN_MS, because each takes about 25 µs and 5 KB. A folder with many
							-- names would block everything else otherwise.
							-- start_index: The position in the unpacked text where this page begins.
							-- unpacked_values: The text at packed_text_index, if it's already unpacked.
							local function create_page(packed_text_index, start_index, unpacked_values)
								--: is(packed_text_index, Number); is(start_index, Number); is(unpacked_values, Optional(List(Value)))
								--: returns(results.Success(results.ListPage(folders.Entry)))
								local packed_text, entries, turn_end_ms = packed_texts[packed_text_index], {}, event_loop.now_ms() + MAX_TURN_MS
								--: is(entries, List(folders.Entry))
								local page_values = unpacked_values or type(packed_text) == "string" and process_protocol.unpacked(packed_text) or {}
								local name = nil --: is(name, Optional(String))
								for index = start_index, #page_values do
									local page_value = page_values[index]
									if type(page_value) ~= "string" then continue end
									if not name then name = page_value continue end
									entries[#entries + 1], name = create_entry(name, disk_worker_tasks.status_from_text(page_value)), nil
									if index < #page_values and #entries % 32 == 0 and event_loop.now_ms() >= turn_end_ms then
										return results.success_with_list_page(entries, function(page_callback) return results.deliver_later(event_loop, page_callback, create_page(packed_text_index, index + 1, page_values)) end)
									end
								end
								if packed_text_index >= #packed_texts then return results.success_with_list_page(entries, nil) end
								return results.success_with_list_page(entries, function(page_callback) return results.deliver_later(event_loop, page_callback, create_page(packed_text_index + 1, 1, nil)) end)
							end
							finish(create_page(1, 1, nil))
						end)
					end, callback)
				end,
				add_file = function(new_file, callback) return folders.run_continuation_if_file_name_is_valid(event_loop, new_file.name, callback, function() return files.write_in_chunks(create_new_file_opener(new_file.name), new_file.content, MAX_MESSAGE_BYTES, callback) end) end,
				add_file_in_chunks = function(new_file, callback) return folders.run_continuation_if_file_name_is_valid(event_loop, new_file.name, callback, function() return create_new_file_opener(new_file.name)(callback) end) end,
				add_hard_link = function(new_hard_link, callback)
					return folders.run_continuation_if_file_name_is_valid(event_loop, new_hard_link.name, callback, function()
						local known_file, new_path = known_files_by_file[new_hard_link.file], path_in_folder(folder_reference, new_hard_link.name)
						if not known_file then return results.deliver_later(event_loop, callback, results.failed("that file isn't on a local disk")) end
						run_task("add_hard_link", { known_file.path, disk_worker_tasks.value_from_status(known_file.status), folder_path, folder_status, new_hard_link.name }, true, callback, function(values)
							local new_status = disk_worker_tasks.status_from_value(values[1])
							if new_status then callback(results.success(M.create_file_entry(new_path, new_hard_link.name, new_status))) end
						end)
						return { cancel = function() end }
					end)
				end,
				add_folder = function(name, callback)
					return folders.run_continuation_if_file_name_is_valid(event_loop, name, callback, function()
						run_task("add_folder", { folder_path, folder_status, name }, true, callback, function(values)
							local new_status = disk_worker_tasks.status_from_value(values[1])
							if new_status then callback(results.success(M.create_subfolder_entry(path_in_folder(folder_reference, name), name, new_status))) end
						end)
						return { cancel = function() end }
					end)
				end,
				add_link = function(new_link, callback)
					return folders.run_continuation_if_file_name_is_valid(event_loop, new_link.name, callback, function()
						run_task("add_link", { folder_path, folder_status, new_link.name, new_link.link_target }, true, callback, function(values)
							local new_status = disk_worker_tasks.status_from_value(values[1])
							if not new_status then return end
							local created_link = { discriminator = "link", entity_tag = entity_tag_from_status(new_status), name = new_link.name, link_target = new_link.link_target, remove = create_remover(path_in_folder(folder_reference, new_link.name), new_status) } --: is(created_link, folders.Link)
							callback(results.success(created_link))
						end)
						return { cancel = function() end }
					end)
				end,
				subscribe_to_changes = create_change_subscriber(folder_reference),
			} --: is(folder, folders.Folder)
			references_by_folder[folder], compact_readers_by_folder[folder] = folder_reference, { list_compactly = list_compactly, summarize = summarize }
			return folder
		end

		return M.folder({ discriminator = "outermost", path = root_path })
	end

	local function copy_or_move(entry, destination, callback, is_move)
		--: is(is_move, Boolean)
		--: is(entry, OneOf(folders.FileEntry, folders.Subfolder)); is(destination, folders.EntryDestination)
		--: is(callback, results.ResultCallback(results.WithDataLosses(results.NoValue)))
		--: returns(Optional(Operation))
		local destination_reference, source_path, source_status = references_by_folder[destination.folder], nil, nil --: is(source_path, Optional(String)); is(source_status, Optional(Status))
		if entry.discriminator == "file" then
			local known_file = known_files_by_file[entry.file]
			if known_file then source_path, source_status = known_file.path, known_file.status end
		else
			local source_reference, known_folder = references_by_folder[entry], known_folders_by_subfolder[entry]
			if source_reference and known_folder then source_path, source_status = source_reference.path, known_folder.status end
		end
		if not source_path or not source_status or not destination_reference then return nil end
		local copied_path, copied_status = source_path, source_status
		local disk, operation_sequence, is_cancel_requested = create_disk_client(), results.create_operation_sequence_with_progress(), false
		disk.acquire()
		local function finish(result)
			--: is(result, results.Result(results.WithDataLosses(results.NoValue)))
			--: returns()
			disk.release()
			callback(result)
		end
		local function finish_with_error(error_message)
			--: is(error_message, Optional(String))
			--: returns()
			finish(error_message and results.failed(error_message) or { discriminator = "unclear", error_message = "the process for disk access ended unexpectedly" })
		end
		local destination_status = destination_reference.discriminator == "listed" and disk_worker_tasks.value_from_status(destination_reference.status) or disk_worker_tasks.OUTERMOST --: is(destination_status, Value)
		disk.run_task("start_copy", { copied_path, disk_worker_tasks.value_from_status(copied_status), destination_reference.path, destination_status, destination.name, is_move }, function(start_values, error_message)
			local copy_id = start_values and start_values[1]
			if not copy_id then return finish_with_error(error_message) end
			local is_past_cancellation = false
			local function copy_next_step()
				--: returns()
				if is_cancel_requested and not is_past_cancellation then
					return disk.run_task("stop_copy", { copy_id }, function() finish({ discriminator = "stopped" }) end)
				end
				disk.run_task("continue_copy", { copy_id }, function(values, copy_error_message)
					if not values then return finish_with_error(copy_error_message) end
					local copied_file_count, copied_bytes, lost_items, data_losses = values[2], values[3], values[5], {} --: is(data_losses, List(results.DataLoss))
					if type(copied_file_count) == "number" and type(copied_bytes) == "number" then
						operation_sequence.report_progress(entry.discriminator == "file" and { completed_count = copied_bytes, total_count = copied_status.size, unit = "bytes" } or { completed_count = copied_file_count, total_count = nil, unit = "files" })
					end
					if values[1] ~= true then
						is_past_cancellation = values[4] == true
						return copy_next_step()
					end
					if type(lost_items) == "table" then
						for _, lost_item in ipairs(lost_items.discriminator == "items" and lost_items.items or {}) do
							local lost_item_fields = type(lost_item) == "table" and lost_item.discriminator == "fields" and lost_item.fields or {} --: is(lost_item_fields, Map(String, Value))
							local lost_item_description, reason = lost_item_fields.item_path, lost_item_fields.error_message
							if type(lost_item_description) == "string" and type(reason) == "string" then data_losses[#data_losses + 1] = { lost_item_description = lost_item_description, reason = reason } end
						end
					end
					finish(results.success_with_data_losses(results.success_without_value.value, data_losses))
				end)
			end
			copy_next_step()
		end)
		return { cancel = function() is_cancel_requested = true end, subscribe_to_progress = operation_sequence.operation.subscribe_to_progress }
	end

	local function measure_disk_usage(path, min_share, max_depth, callback)
		--: is(path, String); is(min_share, Number); is(max_depth, Number); is(callback, Function({ disk_usage.DiskUsageMeasurement }, {}))
		--: returns(Function({}, {}))
		local disk, is_finished, reported_at_ms = create_disk_client(), false, options.now_ms()
		local measurement_id = nil --: is(measurement_id, Optional(Value))
		disk.acquire()
		local function finish(state)
			--: is(state, disk_usage.DiskUsageMeasurement)
			--: returns()
			if is_finished then return end
			is_finished = true
			disk.release()
			callback(state)
		end
		local function finish_with_error(error_message)
			--: is(error_message, Optional(String))
			--: returns()
			finish({ entries = {}, measured_file_count = 0, measured_bytes = 0, is_finished = true, error_message = error_message or "the process for disk access ended unexpectedly" })
		end
		disk.run_task("start_measurement", { path, disk_worker_tasks.OUTERMOST, min_share, max_depth }, function(start_values, error_message)
			local new_measurement_id = start_values and start_values[1]
			if not new_measurement_id then return finish_with_error(error_message) end
			if is_finished then return disk.run_task("stop_measurement", { new_measurement_id }, function() end) end
			measurement_id = new_measurement_id
			local function measure_next_step()
				--: returns()
				local includes_entries = options.now_ms() - reported_at_ms >= PROGRESS_INTERVAL_MS
				disk.run_task("continue_measurement", { new_measurement_id, includes_entries }, function(values, measure_error_message)
					if is_finished then return end
					if not values then return finish_with_error(measure_error_message) end
					local file_count, bytes, packed_entries = values[2], values[3], values[4]
					if type(packed_entries) ~= "string" or type(file_count) ~= "number" or type(bytes) ~= "number" then return measure_next_step() end
					local usage_entries, entry_values = {}, process_protocol.unpacked(packed_entries) --: is(usage_entries, List(disk_usage.DiskUsageEntry))
					for value_index = 1, #entry_values - 6, 7 do
						local key, is_folder, entry_bytes, entry_file_count, unknown_count, smaller_count, smaller_bytes = entry_values[value_index], entry_values[value_index + 1], entry_values[value_index + 2], entry_values[value_index + 3], entry_values[value_index + 4], entry_values[value_index + 5], entry_values[value_index + 6]
						if type(key) == "string" and type(entry_bytes) == "number" and type(entry_file_count) == "number" and type(unknown_count) == "number" and type(smaller_count) == "number" and type(smaller_bytes) == "number" then
							usage_entries[#usage_entries + 1] = { key = key, is_folder = is_folder == true, contained_bytes = entry_bytes, contained_file_count = entry_file_count, unreadable_folder_count = unknown_count, omitted_item_count = smaller_count, omitted_bytes = smaller_bytes }
						end
					end
					local state = { entries = usage_entries, measured_file_count = file_count, measured_bytes = bytes, is_finished = values[1] == true, error_message = nil } --: is(state, disk_usage.DiskUsageMeasurement)
					if state.is_finished then return finish(state) end
					-- Sent before the callback, and without requesting entries, so that the process can continue measuring during the
					-- callback.
					reported_at_ms = options.now_ms()
					measure_next_step()
					callback(state)
					-- The interval starts after the callback, so that a slow callback still leaves time for measuring.
					reported_at_ms = options.now_ms()
				end)
			end
			measure_next_step()
		end)
		return function()
			if is_finished then return end
			is_finished = true
			-- Has to be sent before the disk is released, so that it reaches the process that is measuring.
			if measurement_id then disk.run_task("stop_measurement", { measurement_id }, function() end) end
			disk.release()
		end
	end

	local disk_folders = { copy_entry = function(entry, destination, callback)
		--: is(entry, OneOf(folders.FileEntry, folders.Subfolder)); is(destination, folders.EntryDestination)
		--: is(callback, results.ResultCallback(results.WithDataLosses(results.NoValue)))
		return copy_or_move(entry, destination, callback, false)
	end, move_entry_by_copying = function(entry, destination, callback)
		--: is(entry, OneOf(folders.FileEntry, folders.Subfolder)); is(destination, folders.EntryDestination)
		--: is(callback, results.ResultCallback(results.WithDataLosses(results.NoValue)))
		return copy_or_move(entry, destination, callback, true)
	end, measure_disk_usage = measure_disk_usage, get_folder = function(path)
		--: is(path, String)
		return create_root_folder(create_disk_client(), path)
	end, read_compact_listing = function(path, callback)
		--: is(path, String); is(callback, Function({ Optional(CompactListing), String }, {}))
		local compact_readers = compact_readers_by_folder[create_root_folder(create_disk_client(), path)]
		if compact_readers then compact_readers.list_compactly(callback) end
	end, read_folder_summary = function(path, max_names, callback)
		--: is(path, String); is(max_names, Number); is(callback, Function({ Optional(FolderSummary), String }, {}))
		local compact_readers = compact_readers_by_folder[create_root_folder(create_disk_client(), path)]
		if compact_readers then compact_readers.summarize(max_names, callback) end
	end, move_entries = function(source_folder_path, destination_folder_path, move_requests, callback)
		--: is(source_folder_path, String); is(destination_folder_path, String); is(move_requests, List(folders.EntryMoveRequest)); is(callback, Function({ List(folders.MovedEntry), String }, {}))
		local request_values = {} --: is(request_values, List(Value))
		for _, move_request in ipairs(move_requests) do request_values[#request_values + 1], request_values[#request_values + 2], request_values[#request_values + 3] = move_request.name, move_request.version_tag, move_request.destination_name end
		create_disk_client().run_task("move_items", { source_folder_path, disk_worker_tasks.OUTERMOST, destination_folder_path, disk_worker_tasks.OUTERMOST, process_protocol.packed(request_values) }, function(values, error_message)
			local packed_entries, move_error_message = values and values[1], values and values[2]
			local moved_entries = {} --: is(moved_entries, List(folders.MovedEntry))
			if type(packed_entries) ~= "string" then return callback(moved_entries, error_message or "the process for disk access ended unexpectedly") end
			local entry_texts = process_protocol.unpacked(packed_entries)
			for text_index = 1, #entry_texts, 2 do
				local name, version_tag = entry_texts[text_index], entry_texts[text_index + 1]
				if type(name) == "string" and type(version_tag) == "string" then moved_entries[#moved_entries + 1] = { name = name, version_tag = version_tag } end
			end
			callback(moved_entries, type(move_error_message) == "string" and move_error_message or "")
		end)
	end, close = close_disks } --: is(disk_folders, DiskFolders)
	return disk_folders
end
