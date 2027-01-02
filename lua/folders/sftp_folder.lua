-- A folder on another machine, over SFTP (net.sftp). subscribe_to_changes isn't supported.
--
-- Writes go to a temporary file ".NAME.part-…" in the same folder, which remains if the connection is lost.
--
-- SFTP has no conditional operations. So before an item is removed, it's renamed to such a temporary name and then checked. If it's a
-- different item, it's renamed back; if the connection is lost at that moment, it keeps the temporary name. Renamed items are also checked
-- afterwards. What can't be detected:
--   A change within the same second that keeps the size, because times are in whole seconds.
--   Another folder in place of a folder, because the protocol has nothing that identifies folders. A link to a folder is detected.
--   Changes by others just before a file is replaced. They are lost. Avoiding that would require a moment without any file of that name.
--   Where the server doesn't allow renaming: a file that appears between checking and removing. It's removed.
--   A new file that appears between reading and setting the executable permission. Its permission is set.
-- To rename without overwriting, OpenSSH creates a hard link with the new name before it removes the old one. For folders it only checks
-- beforehand.
local folder_error_messages = require("folders.error_messages")
local files = require("files.file")
local folders = require("folders.folder")
local hash = require("web.hash")
local results_from_responses = require("services.results_from_responses")
local path_locations = require("folders.path_locations")
local results = require("results")
local services = require("net.service")
local sftp = require("services.sftp")

-- path: The path on the server; "." is the login folder.
--: SftpFolderOptions = { event_loop = results.EventLoopWithRandom, connection = services.Connection, path = String }
--: local Operation = results.Operation
--: local NoValue = results.NoValue
--: local Attributes = sftp.ATTRS
--: LatestAttributes = { attributes = Attributes }
--: RenamePaths = { oldpath = String, newpath = String }
--: extends(RenamePaths, sftp.Rename_arguments)
--: extends(RenamePaths, sftp.Rename_over_arguments)

local MAX_BYTES_IN_FLIGHT = 8 * 2 ^ 20
local MAX_ENTRIES_PER_PAGE = 1000
-- POSIX file modes: S_IFMT, S_IFDIR, S_IFREG and S_IFLNK. The draft only says that they are in `permissions`. The lower bits are the access
-- permissions.
local FILE_TYPE_LIMIT, PERMISSION_LIMIT, DIRECTORY_TYPE, REGULAR_FILE_TYPE, SYMBOLIC_LINK_TYPE = 0x10000, 0x1000, 0x4000, 0x8000, 0xA000

local function file_type_from_attributes(attributes)
	--: is(attributes, Attributes)
	--: returns(Number)
	local permissions = attributes.permissions or REGULAR_FILE_TYPE
	return permissions % FILE_TYPE_LIMIT - permissions % PERMISSION_LIMIT
end

-- Changes the execute bit for user, group and others, but only sets it where the read bit is set.
local function permissions_with_executable(permissions, is_executable)
	--: is(permissions, Number)
	--: is(is_executable, Boolean)
	--: returns(Number)
	local new_permissions = 0
	for _, class_factor in ipairs({ 512, 64, 8, 1 }) do
		local class_permissions = math.floor(permissions / class_factor) % 8
		if class_factor < 512 then class_permissions = class_permissions - class_permissions % 2 + (is_executable and class_permissions >= 4 and 1 or 0) end
		new_permissions = new_permissions + class_factor * class_permissions
	end
	return new_permissions
end

-- Returns the folder, and a function that returns the folder at another path of the same server. Entries can only be moved between folders
-- from the same call.
return function(options)
	--: is(options, SftpFolderOptions)
	--: returns(folders.Folder, Function({ String }, { folders.Folder }))
	local event_loop, connection = options.event_loop, options.connection
	local M = {}
	local locations = path_locations.create_path_locations()
	-- The name that a folder had when it was listed. Folders that were opened by path have none.
	local listed_names_by_folder = weak_map() --: is(listed_names_by_folder, Map(folders.Folder, String))

	local function read_attributes(operation_sequence, path, on_error, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(path, String)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ Attributes }, {}))
		--: returns()
		operation_sequence.set_current_operation(sftp.lstat(connection, { path = path }, results_from_responses.create_response_callback(false, on_error, continuation)))
	end

	-- Compares everything that the protocol provides for this type.
	local function is_unchanged(current_attributes, expected_attributes)
		--: is(current_attributes, Attributes); is(expected_attributes, Attributes)
		--: returns(Boolean)
		local file_type = file_type_from_attributes(expected_attributes)
		return file_type_from_attributes(current_attributes) == file_type and (file_type == DIRECTORY_TYPE or current_attributes.size == expected_attributes.size and current_attributes.mtime == expected_attributes.mtime)
	end
	local function entity_tag_from_attributes(attributes)
		--: is(attributes, Attributes)
		--: returns(String)
		local mtime, size = attributes.mtime, attributes.size or 0
		return mtime and ("%.0f %.0f %.0f"):format(file_type_from_attributes(attributes), size, mtime) or ""
	end
	local function check_unchanged(operation_sequence, path, name, expected_attributes, on_error, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(path, String)
		--: is(name, String)
		--: is(expected_attributes, Attributes)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({}, {}))
		--: returns()
		read_attributes(operation_sequence, path, function(error_result) on_error(error_result.discriminator == "failed" and results.failed(name .. " has changed since it was loaded") or error_result) end, function(current_attributes)
			if is_unchanged(current_attributes, expected_attributes) then continuation() else on_error(results.failed(name .. " has changed since it was loaded")) end
		end)
	end
	local function check_name_available(operation_sequence, path, name, on_error, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(path, String)
		--: is(name, String)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({}, {}))
		--: returns()
		read_attributes(operation_sequence, path, function(error_result)
			-- "failed" can also have another cause, which the next operation reports.
			if error_result.discriminator == "failed" then continuation() else on_error(error_result) end
		end, function() on_error(results.failed(name .. " already exists")) end)
	end

	-- Returns an unguessable path in the same folder.
	local function create_temporary_path(path, name)
		--: is(path, String); is(name, String)
		--: returns(String)
		return path:sub(1, #path - #name) .. "." .. name:sub(1, 200) .. ".part-" .. hash.hex_from_bytes(event_loop.random_bytes(8))
	end
	-- Renames an item back that turned out to be a different one.
	local function restore_name(operation_sequence, temporary_path, path, name, on_error)
		--: is(operation_sequence, results.OperationSequence); is(temporary_path, String); is(path, String); is(name, String)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: returns()
		operation_sequence.set_current_operation(sftp.rename(connection, { oldpath = temporary_path, newpath = path }, function(_, outcome)
			on_error(results.failed(name .. " has changed since it was loaded" .. (outcome.discriminator == "answer" and "" or ". The changed version couldn't be renamed back, and is now called " .. (temporary_path:match("[^/]*$") or temporary_path))))
		end))
	end

	local function read_renamed_attributes(operation_sequence, path, on_error, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(path, String)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ Attributes }, {}))
		--: returns()
		read_attributes(operation_sequence, path, function() on_error({ discriminator = "unclear", error_message = "it was done, but the result can't be found" }) end, continuation)
	end

	-- attributes: The expected attributes of the file to replace, or nil if the name must be available.
	local function create_writer_opener(path, name, attributes, create_result)
		--: is(path, String)
		--: is(name, String)
		--: is(attributes, Optional(Attributes))
		--: is(create_result, Function({ Attributes }, { T }))
		--: returns(Function({ results.ResultCallback(results.ContentWriter(T)) }, { Operation }))
		return function(callback)
			local temporary_path = create_temporary_path(path, name)
			local function check_target(operation_sequence, on_error, continuation)
				--: is(operation_sequence, results.OperationSequence)
				--: is(on_error, Function({ results.ErrorResult }, {}))
				--: is(continuation, Function({}, {}))
				--: returns()
				if attributes then check_unchanged(operation_sequence, path, name, attributes, on_error, continuation) else check_name_available(operation_sequence, path, name, on_error, continuation) end
			end
			local permission_attributes = attributes and attributes.permissions and { permissions = attributes.permissions % PERMISSION_LIMIT } or nil
			--: is(permission_attributes, Optional(Attributes))
			local write_offset = nil
			--: is(write_offset, Optional(Number))
			local function write(chunk, write_callback)
				--: is(chunk, String)
				--: is(write_callback, results.ResultCallback(NoValue))
				--: returns(Operation)
				return sftp.put(connection, { path = temporary_path, content = chunk, offset = write_offset }, results_from_responses.create_response_callback(false, write_callback, function()
					write_offset = (write_offset or 0) + #chunk
					write_callback(results.success_without_value)
				end))
			end
			local writer = { write = write, finish = function(finish_callback)
				local operation_sequence = results.create_operation_sequence()
				local function report_result() read_renamed_attributes(operation_sequence, path, finish_callback, function(new_attributes) finish_callback(results.success(create_result(new_attributes))) end) end
				local function rename_to_target()
					-- If the name exists, the server only reports "Failure", so check it first.
					check_target(operation_sequence, finish_callback, function()
						local rename_paths = { oldpath = temporary_path, newpath = path } --: is(rename_paths, RenamePaths)
						if attributes then operation_sequence.set_current_operation(sftp.rename_over(connection, rename_paths, results_from_responses.create_response_callback(true, finish_callback, report_result)))
						else operation_sequence.set_current_operation(sftp.rename(connection, rename_paths, results_from_responses.create_response_callback(true, finish_callback, report_result))) end
					end)
				end
				local function set_permissions()
					if not permission_attributes then return rename_to_target() end
					operation_sequence.set_current_operation(sftp.setstat(connection, { path = temporary_path, attrs = permission_attributes }, results_from_responses.create_response_callback(false, finish_callback, rename_to_target)))
				end
				if write_offset then set_permissions() else
					operation_sequence.set_current_operation(write("", function(result) if result.discriminator == "done" then set_permissions() else finish_callback(result) end end))
				end
				return operation_sequence.operation
			end, cancel = function(cancel_callback)
				return sftp.remove(connection, { filename = temporary_path }, function() cancel_callback(results.success_without_value) end)
			end } --: is(writer, results.ContentWriter(T))
			local operation_sequence = results.create_operation_sequence()
			check_target(operation_sequence, callback, function() callback(results.success(writer)) end)
			return operation_sequence.operation
		end
	end

	-- expected_attributes: From when the item was listed.
	local function rename(path, name, expected_attributes, new_path, new_name, on_error, continuation)
		--: is(path, String)
		--: is(name, String)
		--: is(expected_attributes, Attributes)
		--: is(new_path, String)
		--: is(new_name, String)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ Attributes }, {}))
		--: returns(Operation)
		local error_message = folders.find_name_error(new_name)
		if error_message then
			local error_result = results.failed(error_message)
			event_loop.schedule(function() on_error(error_result) end, event_loop.now_ms())
			return { cancel = function() end }
		end
		if file_type_from_attributes(expected_attributes) == DIRECTORY_TYPE and new_path:sub(1, #path + 1) == path .. "/" then
			event_loop.schedule(function() on_error(results.failed(folder_error_messages.FOLDER_MOVED_INTO_ITSELF)) end, event_loop.now_ms())
			return { cancel = function() end }
		end
		local operation_sequence = results.create_operation_sequence()
		check_unchanged(operation_sequence, path, name, expected_attributes, on_error, function()
			check_name_available(operation_sequence, new_path, new_name, on_error, function()
				operation_sequence.set_current_operation(sftp.rename(connection, { oldpath = path, newpath = new_path }, results_from_responses.create_response_callback(true, on_error, function()
					read_renamed_attributes(operation_sequence, new_path, on_error, function(new_attributes)
						if not is_unchanged(new_attributes, expected_attributes) then return restore_name(operation_sequence, new_path, path, name, on_error) end
						if path ~= new_path then locations.record_rename(path, new_path) end
						continuation(new_attributes)
					end)
				end)))
			end)
		end)
		return operation_sequence.operation
	end
	local DIRECTORY_ATTRIBUTES = { permissions = DIRECTORY_TYPE } --: is(DIRECTORY_ATTRIBUTES, Attributes)
	-- Calls start_operation(path) once it's certain that the destination is a folder on this server, and not a link.
	local function run_with_destination_path(destination, on_error, start_operation)
		--: is(destination, folders.EntryDestination)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: is(start_operation, Function({ String }, { Operation }))
		--: returns(Operation)
		local folder_path, listed_name = locations.find_folder_path(destination.folder), listed_names_by_folder[destination.folder]
		if folder_path and not listed_name then return start_operation(folder_path .. "/" .. destination.name) end
		if folder_path and listed_name then
			local operation_sequence = results.create_operation_sequence()
			check_unchanged(operation_sequence, folder_path, listed_name, DIRECTORY_ATTRIBUTES, on_error, function() operation_sequence.set_current_operation(start_operation(folder_path .. "/" .. destination.name)) end)
			return operation_sequence.operation
		end
		event_loop.schedule(function() on_error(results.failed("that folder isn't on this server")) end, event_loop.now_ms())
		return { cancel = function() end }
	end

	-- Removes anything except folders. expected_attributes: From when the item was listed.
	local function remove(path, name, expected_attributes, callback)
		--: is(path, String); is(name, String)
		--: is(expected_attributes, Attributes)
		--: is(callback, results.ResultCallback(NoValue))
		--: returns(Operation)
		local operation_sequence, temporary_path = results.create_operation_sequence(), create_temporary_path(path, name)
		local function remove_path(current_path)
			--: is(current_path, String)
			--: returns()
			operation_sequence.set_current_operation(sftp.remove(connection, { filename = current_path }, results_from_responses.create_response_callback(true, function(error_result)
				if current_path == path or error_result.discriminator == "unclear" then return callback(error_result) end
				operation_sequence.set_current_operation(sftp.rename(connection, { oldpath = current_path, newpath = path }, function() callback(error_result) end))
			end, function()
				locations.record_removal(path)
				callback(results.success_without_value)
			end)))
		end
		check_unchanged(operation_sequence, path, name, expected_attributes, callback, function()
			operation_sequence.set_current_operation(sftp.rename(connection, { oldpath = path, newpath = temporary_path }, function(_, outcome)
				if outcome.discriminator == "refused" then return remove_path(path) end
				if outcome.discriminator ~= "answer" then return callback(results_from_responses.error_result_from_outcome(outcome, true)) end
				read_attributes(operation_sequence, temporary_path, function() callback({ discriminator = "unclear", error_message = name .. " wasn't removed, but is now called " .. (temporary_path:match("[^/]*$") or temporary_path) }) end, function(current_attributes)
					if is_unchanged(current_attributes, expected_attributes) then remove_path(temporary_path) else restore_name(operation_sequence, temporary_path, path, name, callback) end
				end)
			end))
		end)
		return operation_sequence.operation
	end

	-- latest_attributes: Shared with the FileEntry, so that it's informed of changes made through this file.
	function M.file(path, name, attributes, latest_attributes)
		--: is(path, String)
		--: is(name, String)
		--: is(attributes, Attributes)
		--: is(latest_attributes, LatestAttributes)
		--: returns(files.File)
		local permissions = attributes.permissions
		local function file_after_change(new_attributes)
			--: is(new_attributes, Attributes)
			--: returns(files.File)
			latest_attributes.attributes = new_attributes
			return M.file(path, name, new_attributes, latest_attributes)
		end
		local open_replacement_writer = create_writer_opener(path, name, attributes, file_after_change)
		return locations.register_file(path, {
			is_same_as = path_locations.never_same, size_bytes = attributes.size or 0, changed_at_unix_seconds = attributes.mtime, is_program = permissions and permissions % 128 >= 64,
			data_losses_on_change = {},
			read = function(callback)
				local operation_sequence = results.create_operation_sequence_with_progress()
				local error_message = files.find_size_error(attributes.size or 0)
				if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
				operation_sequence.set_current_operation(sftp.get(connection, { path = path }, results_from_responses.create_response_callback(false, callback, function(content) callback(results.success(content)) end),
					{ on_progress = function(received_bytes, total_bytes) operation_sequence.report_progress({ completed_count = received_bytes, total_count = total_bytes, unit = "bytes" }) end }))
				return operation_sequence.operation
			end,
			read_part = function(range, callback)
				local operation_sequence = results.create_operation_sequence()
				check_unchanged(operation_sequence, path, name, attributes, callback, function()
					operation_sequence.set_current_operation(sftp.get(connection, { path = path, offset = range.from_byte, count = range.byte_count }, results_from_responses.create_response_callback(false, callback, function(content) callback(results.success(content)) end)))
				end)
				return operation_sequence.operation
			end,
			replace = function(content, callback) return files.write_in_chunks(open_replacement_writer, content, MAX_BYTES_IN_FLIGHT, callback) end,
			replace_in_chunks = function(_, callback) return open_replacement_writer(callback) end,
			set_is_program = permissions and function(is_executable, callback)
				local operation_sequence = results.create_operation_sequence()
				local new_attributes = { permissions = permissions_with_executable(permissions % PERMISSION_LIMIT, is_executable) } --: is(new_attributes, Attributes)
				check_unchanged(operation_sequence, path, name, attributes, callback, function()
					operation_sequence.set_current_operation(sftp.setstat(connection, { path = path, attrs = new_attributes }, results_from_responses.create_response_callback(true, callback, function()
						read_renamed_attributes(operation_sequence, path, callback, function(updated_attributes) callback(results.success(file_after_change(updated_attributes))) end)
					end)))
				end)
				return operation_sequence.operation
			end,
		})
	end

	function M.create_file_entry(path, name, attributes)
		--: is(path, String)
		--: is(name, String)
		--: is(attributes, Attributes)
		--: returns(folders.FileEntry)
		local parent_prefix, latest_attributes = path:sub(1, #path - #name), { attributes = attributes }
		--: is(latest_attributes, LatestAttributes)
		local function rename_file(new_path, new_name, callback)
			--: is(new_path, String)
			--: is(new_name, String)
			--: is(callback, results.ResultCallback(folders.FileEntry))
			--: returns(Operation)
			return rename(path, name, latest_attributes.attributes, new_path, new_name, callback, function(new_attributes) callback(results.success(M.create_file_entry(new_path, new_name, new_attributes))) end)
		end
		return locations.register_file_entry(path, {
			discriminator = "file", entity_tag = entity_tag_from_attributes(attributes), name = name, file = M.file(path, name, attributes, latest_attributes), has_same_path = path_locations.never_same,
			remove = function(callback) return remove(path, name, latest_attributes.attributes, callback) end,
			rename = function(new_name, callback) return rename_file(parent_prefix .. new_name, new_name, callback) end,
			move_to = function(destination, callback)
				return run_with_destination_path(destination, callback, function(new_path) return rename_file(new_path, destination.name, callback) end)
			end,
		})
	end

	local function create_link_entry(path, name, attributes, link_target)
		--: is(path, String)
		--: is(name, String)
		--: is(attributes, Attributes)
		--: is(link_target, String)
		--: returns(folders.Link)
		return { discriminator = "link", entity_tag = entity_tag_from_attributes(attributes), name = name, link_target = link_target, remove = function(callback) return remove(path, name, attributes, callback) end }
	end
	local function create_other_entry(path, name, attributes)
		--: is(path, String)
		--: is(name, String)
		--: is(attributes, Attributes)
		--: returns(folders.OtherEntry)
		return { discriminator = "other", entity_tag = entity_tag_from_attributes(attributes), name = name, remove = function(callback) return remove(path, name, attributes, callback) end }
	end

	function M.create_subfolder_entry(path, name)
		--: is(path, String)
		--: is(name, String)
		--: returns(folders.Subfolder)
		local parent_prefix = path:sub(1, #path - #name)
		local function rename_folder(new_path, new_name, callback)
			--: is(new_path, String)
			--: is(new_name, String)
			--: is(callback, results.ResultCallback(folders.Subfolder))
			--: returns(Operation)
			return rename(path, name, DIRECTORY_ATTRIBUTES, new_path, new_name, callback, function() callback(results.success(M.create_subfolder_entry(new_path, new_name))) end)
		end
		local subfolder = folders.subfolder_from_folder(name, M.folder(path, name), { entity_tag = "", is_same_as = path_locations.never_same, has_same_path = path_locations.never_same, remove_if_empty = function(callback)
			-- The server refuses this for anything except empty folders.
			return sftp.rmdir(connection, { path = path }, results_from_responses.create_response_callback(true, callback, function()
				locations.record_removal(path)
				callback(results.success_without_value)
			end))
		end, rename = function(new_name, callback) return rename_folder(parent_prefix .. new_name, new_name, callback) end, move_to = function(destination, callback)
			return run_with_destination_path(destination, callback, function(new_path) return rename_folder(new_path, destination.name, callback) end)
		end })
		listed_names_by_folder[subfolder] = name
		return locations.register_subfolder(path, subfolder)
	end

	-- listed_name: The name with which the folder was listed; nil if it was opened by path.
	function M.folder(path, listed_name)
		--: is(path, String)
		--: is(listed_name, Optional(String))
		--: returns(folders.Folder)
		-- Calls continuation once it's certain that a listed folder is still a folder, and not a link.
		local function run_if_folder_exists(on_error, continuation)
			--: is(on_error, Function({ results.ErrorResult }, {}))
			--: is(continuation, Function({ results.OperationSequence }, {}))
			--: returns(Operation)
			local operation_sequence = results.create_operation_sequence()
			if listed_name then check_unchanged(operation_sequence, path, listed_name, DIRECTORY_ATTRIBUTES, on_error, function() continuation(operation_sequence) end) else continuation(operation_sequence) end
			return operation_sequence.operation
		end
		local function create_new_file_opener(name)
			--: is(name, String)
			--: returns(Function({ results.ResultCallback(folders.NewFileWriter) }, { Operation }))
			local path_in_folder = path .. "/" .. name
			return create_writer_opener(path_in_folder, name, nil, function(new_attributes)
				--: is(new_attributes, Attributes)
				return M.create_file_entry(path_in_folder, name, new_attributes)
			end)
		end
		return locations.register_folder(path, {
			find_entry_by_name = function(name, callback)
				if folders.find_name_error(name) then return results.deliver_later(event_loop, callback, results.success(nil)) end
				local entry_path = path .. "/" .. name
				return run_if_folder_exists(callback, function(operation_sequence) operation_sequence.set_current_operation(sftp.lstat(connection, { path = entry_path }, function(attributes, outcome)
					if not attributes then return callback(outcome.discriminator == "refused" and outcome.code == "NO_SUCH_FILE" and results.success(nil) or results_from_responses.error_result_from_outcome(outcome, false)) end
					local file_type = file_type_from_attributes(attributes)
					if file_type == REGULAR_FILE_TYPE then return callback(results.success(M.create_file_entry(entry_path, name, attributes))) end
					if file_type == DIRECTORY_TYPE then return callback(results.success(M.create_subfolder_entry(entry_path, name))) end
					if file_type ~= SYMBOLIC_LINK_TYPE then return callback(results.success(create_other_entry(entry_path, name, attributes))) end
					operation_sequence.set_current_operation(sftp.readlink(connection, { path = entry_path }, results_from_responses.create_response_callback(false, callback, function(link_targets)
						callback(results.success(create_link_entry(entry_path, name, attributes, link_targets[1] and link_targets[1].filename or "")))
					end)))
				end)) end)
			end,
			list = function(callback)
				return run_if_folder_exists(callback, function(operation_sequence) operation_sequence.set_current_operation(sftp.list(connection, { path = path }, results_from_responses.create_response_callback(false, callback, function(listed_items)
					--: is(listed_items, List(sftp.List_result_item))
					-- Creates the entries in pages, because all entries of a large folder would take seconds at once, and much more memory than listed_items.
					local function create_page(first_item_index, page_callback)
						--: is(first_item_index, Number); is(page_callback, results.ResultCallback(results.ListPage(folders.Entry)))
						--: returns(Operation)
						local entries, link_operations, remaining_count, is_finished = {}, {}, 1, false
						--: is(entries, List(folders.Entry)); is(link_operations, List(Operation))
						local function finish(result)
							--: is(result, results.Result(results.ListPage(folders.Entry)))
							--: returns()
							if is_finished then return end
							is_finished = true
							page_callback(result)
						end
						local next_item_index = first_item_index + MAX_ENTRIES_PER_PAGE
						local function finish_one()
							remaining_count = remaining_count - 1
							if remaining_count > 0 then return end
							finish(results.success_with_list_page(entries, listed_items[next_item_index] and function(next_page_callback) return create_page(next_item_index, next_page_callback) end or nil))
						end
						for item_index = first_item_index, math.min(#listed_items, next_item_index - 1) do
							local listed_item = listed_items[item_index]
							if not listed_item then break end
							local name, attributes = listed_item.filename, listed_item.attrs or {}
							--: is(attributes, Attributes)
							local entry_path, file_type = path .. "/" .. name, file_type_from_attributes(attributes)
							if file_type == REGULAR_FILE_TYPE then entries[#entries + 1] = M.create_file_entry(entry_path, name, attributes)
							elseif file_type == DIRECTORY_TYPE then entries[#entries + 1] = M.create_subfolder_entry(entry_path, name)
							elseif file_type == SYMBOLIC_LINK_TYPE then
								remaining_count = remaining_count + 1
								link_operations[#link_operations + 1] = sftp.readlink(connection, { path = entry_path }, function(link_targets, outcome)
									local first_target = link_targets and link_targets[1]
									if first_target then entries[#entries + 1] = create_link_entry(entry_path, name, attributes, first_target.filename) end
									-- "refused" means that the link was removed in the meantime.
									if not first_target and outcome.discriminator ~= "refused" and outcome.discriminator ~= "answer" then return finish(results_from_responses.error_result_from_outcome(outcome, false)) end
									finish_one()
								end)
							else entries[#entries + 1] = create_other_entry(entry_path, name, attributes) end
						end
						event_loop.schedule(finish_one, event_loop.now_ms())
						return { cancel = function()
							for _, link_operation in ipairs(link_operations) do link_operation.cancel() end
							finish({ discriminator = "stopped" })
						end }
					end
					operation_sequence.set_current_operation(create_page(1, callback))
				end))) end)
			end,
			add_file = function(new_file, callback)
				local error_message = folders.find_name_error(new_file.name)
				if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
				return run_if_folder_exists(callback, function(operation_sequence) operation_sequence.set_current_operation(files.write_in_chunks(create_new_file_opener(new_file.name), new_file.content, MAX_BYTES_IN_FLIGHT, callback)) end)
			end,
			add_file_in_chunks = function(new_file, callback)
				local name = new_file.name
				local error_message = folders.find_name_error(name)
				if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
				return run_if_folder_exists(callback, function(operation_sequence) operation_sequence.set_current_operation(create_new_file_opener(name)(callback)) end)
			end,
			add_folder = function(name, callback)
				local error_message = folders.find_name_error(name)
				if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
				local subfolder_path = path .. "/" .. name
				return run_if_folder_exists(callback, function(operation_sequence) operation_sequence.set_current_operation(sftp.mkdir(connection, { path = subfolder_path }, results_from_responses.create_response_callback(true, callback, function() callback(results.success(M.create_subfolder_entry(subfolder_path, name))) end))) end)
			end,
			add_link = function(new_link, callback)
				local error_message = folders.find_name_error(new_link.name) or (new_link.link_target == "" or new_link.link_target:find("%z")) and "the target of the link is invalid"
				if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
				local link_path = path .. "/" .. new_link.name
				return run_if_folder_exists(callback, function(operation_sequence)
					operation_sequence.set_current_operation(sftp.symlink(connection, { linkpath = link_path, targetpath = new_link.link_target }, results_from_responses.create_response_callback(true, callback, function()
						read_renamed_attributes(operation_sequence, link_path, callback, function(new_attributes) callback(results.success(create_link_entry(link_path, new_link.name, new_attributes, new_link.link_target))) end)
					end)))
				end)
			end,
		})
	end

	return M.folder(options.path, nil), function(path)
		--: is(path, String)
		return M.folder(path, nil)
	end
end
