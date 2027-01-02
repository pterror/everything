-- A folder on a WebDAV server (net.dav). Links, the executable permission, subscribe_to_changes and add_file_in_chunks aren't supported. A
-- PUT contains the whole file, and most servers don't support partial ones.
--
-- Writes go to a temporary file ".NAME.part-…" in the same folder, which is then moved, because servers may keep incomplete uploads. It
-- remains if the connection is lost at that moment. Removing a folder removes its content, so the folder is first renamed to such a name.
-- This prevents others from adding anything after it was found to be empty.
--
-- Files are only removed and renamed if their ETag is unchanged (If-Match). What can't be detected:
--   Another folder in place of a folder, because most servers provide nothing that identifies folders.
--   On servers that ignore the condition, such as rclone, or that provide no ETag or a weak one: a file that appears between checking and
--     removing is removed, and a different file that was renamed is only renamed back if its size differs.
--   Changes by others just before a file is replaced. They are lost, because some servers refuse all conditions for the target of a MOVE
--     ("If").
--   Where a server can't rename folders: content that is added between checking and removing. It's removed too.
local dav = require("services.dav")
local folder_error_messages = require("folders.error_messages")
local files = require("files.file")
local folders = require("folders.folder")
local hash = require("web.hash")
local http = require("net.http")
local results_from_responses = require("services.results_from_responses")
local path_locations = require("folders.path_locations")
local results = require("results")
local services = require("net.service")
local percent_encoding = require("web.percent_encoding")

-- path: The path on the server, not escaped, with "/" at both ends.
--: WebdavFolderOptions = { event_loop = results.EventLoopWithRandom, connection = services.Connection, path = String }
--: local Operation = results.Operation
--: local NoValue = results.NoValue
-- content_tag: Changes with the content. strong_etag: For conditions; nil if the server doesn't provide a strong ETag.
--: WebdavItem = { path = String, is_folder = Boolean, size_bytes = Number, changed_at_unix_seconds = Optional(Number), content_tag = String, strong_etag = Optional(String) }
--: LatestWebdavItem = { webdav_item = WebdavItem }

local PROPERTIES = { prop = { "resourcetype", "getcontentlength", "getlastmodified", "getetag" } }
--: is(PROPERTIES, dav.Propfind_propfind)

local function item_from_response(response)
	--: is(response, dav.DAV_response)
	--: returns(Optional(WebdavItem))
	local href = response.href and response.href[1]
	if not href then return nil end
	local item = { path = percent_encoding.decode((href:gsub("^%a[%w+.-]*://[^/]*", ""))), is_folder = false, size_bytes = 0, changed_at_unix_seconds = nil, content_tag = "", strong_etag = nil }
	--: is(item, WebdavItem)
	local has_properties = false
	for _, property_status in ipairs(response.propstat or {}) do
		if property_status.status:find(" 2%d%d") then
			local properties = property_status.prop
			has_properties = true
			item.is_folder = properties.resourcetype ~= nil and properties.resourcetype.collection ~= nil
			item.size_bytes = tonumber(properties.getcontentlength or "") or 0
			item.changed_at_unix_seconds = http.unix_seconds_from_http_date(properties.getlastmodified or "")
			local etag = properties.getetag
			-- RFC 9110, section 13.1.1: If-Match never matches a weak ETag.
			item.strong_etag = etag and etag:sub(1, 1) == '"' and etag or nil
			item.content_tag = (properties.getetag or "") .. " " .. (properties.getcontentlength or "") .. " " .. (properties.getlastmodified or "")
		end
	end
	return has_properties and item or nil
end

return function(options)
	--: is(options, WebdavFolderOptions)
	--: returns(folders.Folder)
	local event_loop, connection = options.event_loop, options.connection
	local M = {}
	local locations = path_locations.create_path_locations()

	local function href_from_path(path)
		--: is(path, String)
		--: returns(String)
		return http.percent_encode(path, "/")
	end

	-- Calls continuation with nil if nothing exists at the path.
	local function find_item(operation_sequence, path, on_error, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(path, String)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ Optional(WebdavItem) }, {}))
		--: returns()
		operation_sequence.set_current_operation(dav.propfind(connection, { href = href_from_path(path), depth = "0", propfind = PROPERTIES }, function(multistatus, outcome)
			if outcome.discriminator == "refused" and outcome.code == "404" then return continuation(nil) end
			if not multistatus then return on_error(results_from_responses.error_result_from_outcome(outcome, false)) end
			local response = multistatus.response and multistatus.response[1]
			local current_item = response and item_from_response(response)
			-- Don't trust the path in the response.
			if current_item then current_item.path = path end
			continuation(current_item)
		end))
	end

	local function already_exists_error(name)
		--: is(name, String)
		--: returns(results.Failed)
		return results.failed(name .. " already exists")
	end

	-- expected_item: The file to replace, or nil if the name must be available.
	local function write_file(path, name, content, expected_item, create_result, callback)
		--: is(path, String)
		--: is(name, String)
		--: is(content, String)
		--: is(expected_item, Optional(WebdavItem))
		--: is(create_result, Function({ WebdavItem }, { T }))
		--: is(callback, results.ResultCallback(T))
		--: returns(Operation)
		local operation_sequence = results.create_operation_sequence()
		local temporary_path = path:sub(1, #path - #name) .. "." .. name:sub(1, 200) .. ".part-" .. hash.hex_from_bytes(event_loop.random_bytes(8))
		local function remove_temporary_file(error_result)
			--: is(error_result, results.ErrorResult)
			--: returns()
			dav.delete(connection, { href = href_from_path(temporary_path) }, function() end)
			callback(error_result)
		end
		local function check_target(on_error, continuation)
			--: is(on_error, Function({ results.ErrorResult }, {}))
			--: is(continuation, Function({}, {}))
			--: returns()
			find_item(operation_sequence, path, on_error, function(current_item)
				if expected_item and (not current_item or current_item.is_folder or current_item.content_tag ~= expected_item.content_tag) then return on_error(results.failed(name .. " has changed since it was loaded")) end
				if not expected_item and current_item then return on_error(already_exists_error(name)) end
				continuation()
			end)
		end
		local function move_to_target()
			operation_sequence.set_current_operation(dav.move(connection, { href = href_from_path(temporary_path), destination = href_from_path(path), overwrite = expected_item and "T" or "F" }, function(response, outcome)
				if not response then
					if outcome.discriminator == "refused" and outcome.code == "412" and not expected_item then return remove_temporary_file(already_exists_error(name)) end
					return remove_temporary_file(results_from_responses.error_result_from_outcome(outcome, true))
				end
				find_item(operation_sequence, path, function() callback({ discriminator = "unclear", error_message = "it was written, but can't be found" }) end, function(written_item)
					if written_item then callback(results.success(create_result(written_item))) else callback({ discriminator = "unclear", error_message = "it was written, but doesn't exist" }) end
				end)
			end))
		end
		check_target(callback, function()
			operation_sequence.set_current_operation(dav.put(connection, { href = href_from_path(temporary_path), content = content }, results_from_responses.create_response_callback(false, remove_temporary_file, function() check_target(remove_temporary_file, move_to_target) end)))
		end)
		return operation_sequence.operation
	end

	local function changed_error(name)
		--: is(name, String)
		--: returns(results.Failed)
		return results.failed(name .. " has changed since it was loaded")
	end
	-- Compares everything that the server provides for this type.
	local function is_unchanged(current_item, expected_item)
		--: is(current_item, Optional(WebdavItem)); is(expected_item, WebdavItem)
		--: returns(Boolean)
		return current_item ~= nil and current_item.is_folder == expected_item.is_folder and (expected_item.is_folder or current_item.content_tag == expected_item.content_tag)
	end
	local function folder_item_from_path(path)
		--: is(path, String)
		--: returns(WebdavItem)
		return { path = path, is_folder = true, size_bytes = 0, changed_at_unix_seconds = nil, content_tag = "", strong_etag = nil }
	end

	-- expected_item: From when the item was listed. new_path: Without "/" at the end, also for folders.
	local function rename(path, name, expected_item, new_path, new_name, on_error, continuation)
		--: is(path, String)
		--: is(name, String)
		--: is(expected_item, WebdavItem)
		--: is(new_path, String)
		--: is(new_name, String)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: is(continuation, Function({ WebdavItem }, {}))
		--: returns(Operation)
		local error_message = folders.find_name_error(new_name)
		if error_message then
			local error_result = results.failed(error_message)
			event_loop.schedule(function() on_error(error_result) end, event_loop.now_ms())
			return { cancel = function() end }
		end
		if expected_item.is_folder and new_path:sub(1, #path) == path then
			event_loop.schedule(function() on_error(results.failed(folder_error_messages.FOLDER_MOVED_INTO_ITSELF)) end, event_loop.now_ms())
			return { cancel = function() end }
		end
		local operation_sequence = results.create_operation_sequence()
		find_item(operation_sequence, path, on_error, function(current_item)
			if not is_unchanged(current_item, expected_item) then return on_error(changed_error(name)) end
			-- rclone replaces an empty folder at the target even if `overwrite` is "F".
			find_item(operation_sequence, new_path, on_error, function(existing_item)
				if existing_item then return on_error(already_exists_error(new_name)) end
				local target_path = expected_item.is_folder and new_path .. "/" or new_path
				operation_sequence.set_current_operation(dav.move(connection, { href = href_from_path(path), destination = href_from_path(target_path), overwrite = "F", ["if-match"] = expected_item.strong_etag }, function(response, outcome)
					if not response then
						if outcome.discriminator ~= "refused" or outcome.code ~= "412" then return on_error(results_from_responses.error_result_from_outcome(outcome, true)) end
						-- 412 doesn't say whether If-Match or `overwrite` failed.
						return find_item(operation_sequence, new_path, on_error, function(blocking_item) on_error(blocking_item and already_exists_error(new_name) or changed_error(name)) end)
					end
					find_item(operation_sequence, target_path, function() on_error({ discriminator = "unclear", error_message = "it was done, but the result can't be found" }) end, function(moved_item)
						if not moved_item then return on_error({ discriminator = "unclear", error_message = "it was done, but the result doesn't exist" }) end
						-- Don't compare the ETag, because it may change when an item is renamed.
						if moved_item.is_folder ~= expected_item.is_folder or moved_item.size_bytes ~= expected_item.size_bytes and not moved_item.is_folder then
							return operation_sequence.set_current_operation(dav.move(connection, { href = href_from_path(target_path), destination = href_from_path(path), overwrite = "F" }, function(_, restore_outcome)
								on_error(results.failed(name .. " has changed since it was loaded" .. (restore_outcome.discriminator == "answer" and "" or ". The changed version couldn't be renamed back, and is now called " .. new_name)))
							end))
						end
						locations.record_rename((path:gsub("/$", "")), new_path)
						continuation(moved_item)
					end)
				end))
			end)
		end)
		return operation_sequence.operation
	end
	-- If the folder isn't on this server, returns nil and calls on_error later.
	local function find_destination_path(destination, on_error)
		--: is(destination, folders.EntryDestination)
		--: is(on_error, Function({ results.ErrorResult }, {}))
		--: returns(Optional(String))
		local folder_path = locations.find_folder_path(destination.folder)
		if folder_path then return folder_path .. "/" .. destination.name end
		event_loop.schedule(function() on_error(results.failed("that folder isn't on this server")) end, event_loop.now_ms())
		return nil
	end

	-- latest_item: Shared with the FileEntry, so that it's informed of changes made through this file.
	function M.file(name, item, latest_item)
		--: is(name, String)
		--: is(item, WebdavItem)
		--: is(latest_item, LatestWebdavItem)
		--: returns(files.File)
		local path = item.path
		return locations.register_file(path, {
			is_same_as = path_locations.never_same, size_bytes = item.size_bytes, changed_at_unix_seconds = item.changed_at_unix_seconds, version = item.content_tag, data_losses_on_change = {},
			read = function(callback)
				local error_message = files.find_size_error(item.size_bytes)
				if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
				return dav.get(connection, { href = href_from_path(path) }, results_from_responses.create_response_callback(false, callback, function(response)
					--: is(response, dav.Get_result)
					callback(results.success(response.content or ""))
				end))
			end,
			read_part = function(range, callback)
				local operation_sequence = results.create_operation_sequence()
				find_item(operation_sequence, path, callback, function(current_item)
					if not current_item or current_item.is_folder or current_item.content_tag ~= item.content_tag then return callback(results.failed(name .. " has changed since it was loaded")) end
					local start_offset = range.from_byte
					local byte_count = math.min(range.byte_count, item.size_bytes - start_offset)
					if byte_count <= 0 then return callback(results.success("")) end
					operation_sequence.set_current_operation(dav.get(connection, { href = href_from_path(path), range = ("bytes=%.0f-%.0f"):format(start_offset, start_offset + byte_count - 1) }, results_from_responses.create_response_callback(false, callback, function(response)
						--: is(response, dav.Get_result)
						local content = response.content or ""
						-- RFC 9110, section 14.2: A server may ignore `range` and return the whole content.
						if #content == item.size_bytes then content = content:sub(start_offset + 1, start_offset + byte_count) end
						if #content ~= byte_count then return callback(results.failed(name .. " has changed since it was loaded")) end
						callback(results.success(content))
					end)))
				end)
				return operation_sequence.operation
			end,
			replace = function(content, callback)
				return write_file(path, name, content, item, function(new_item)
					latest_item.webdav_item = new_item
					return M.file(name, new_item, latest_item)
				end, callback)
			end,
		})
	end

	function M.create_file_entry(name, item)
		--: is(name, String)
		--: is(item, WebdavItem)
		--: returns(folders.FileEntry)
		local path, latest_item = item.path, { webdav_item = item }
		--: is(latest_item, LatestWebdavItem)
		local function rename_file(new_path, new_name, callback)
			--: is(new_path, String)
			--: is(new_name, String)
			--: is(callback, results.ResultCallback(folders.FileEntry))
			--: returns(Operation)
			return rename(path, name, latest_item.webdav_item, new_path, new_name, callback, function(new_item) callback(results.success(M.create_file_entry(new_name, new_item))) end)
		end
		return locations.register_file_entry(path, {
			discriminator = "file", entity_tag = (item.strong_etag or item.changed_at_unix_seconds) and item.content_tag or "", name = name, file = M.file(name, item, latest_item), has_same_path = path_locations.never_same,
			rename = function(new_name, callback) return rename_file(path:sub(1, #path - #name) .. new_name, new_name, callback) end,
			move_to = function(destination, callback)
				local new_path = find_destination_path(destination, callback)
				if not new_path then return { cancel = function() end } end
				return rename_file(new_path, destination.name, callback)
			end,
			remove = function(callback)
				local operation_sequence = results.create_operation_sequence()
				find_item(operation_sequence, path, callback, function(current_item)
					if not is_unchanged(current_item, latest_item.webdav_item) then return callback(changed_error(name)) end
					operation_sequence.set_current_operation(dav.delete(connection, { href = href_from_path(path), ["if-match"] = latest_item.webdav_item.strong_etag }, function(_, outcome)
						if outcome.discriminator == "refused" and outcome.code == "412" then return callback(changed_error(name)) end
						if outcome.discriminator ~= "answer" then return callback(results_from_responses.error_result_from_outcome(outcome, true)) end
						locations.record_removal(path)
						callback(results.success_without_value)
					end))
				end)
				return operation_sequence.operation
			end,
		})
	end

	-- listed_name: The name with which the folder was listed; nil if it was opened by path.
	local function list(path, listed_name, callback)
		--: is(path, String)
		--: is(listed_name, Optional(String))
		--: is(callback, results.ResultCallback(List(folders.Entry)))
		--: returns(Operation)
		return dav.propfind(connection, { href = href_from_path(path), depth = "1", propfind = PROPERTIES }, results_from_responses.create_response_callback(false, callback, function(multistatus)
			--: is(multistatus, dav.DAV_multistatus)
			local entries = {}
			--: is(entries, List(folders.Entry))
			for _, response in ipairs(multistatus.response or {}) do
				local item = item_from_response(response)
				if listed_name and item and not item.is_folder and item.path == path:sub(1, -2) then return callback(changed_error(listed_name)) end
				local name = item and item.path:sub(1, #path) == path and item.path:sub(#path + 1):match("^([^/]+)/?$")
				if item and name then entries[#entries + 1] = item.is_folder and M.create_subfolder_entry(path .. name .. "/", name) or M.create_file_entry(name, item) end
			end
			callback(results.success(entries))
		end))
	end

	function M.create_subfolder_entry(path, name)
		--: is(path, String)
		--: is(name, String)
		--: returns(folders.Subfolder)
		local function rename_folder(new_path, new_name, callback)
			--: is(new_path, String)
			--: is(new_name, String)
			--: is(callback, results.ResultCallback(folders.Subfolder))
			--: returns(Operation)
			return rename(path, name, folder_item_from_path(path), new_path, new_name, callback, function() callback(results.success(M.create_subfolder_entry(new_path .. "/", new_name))) end)
		end
		return locations.register_subfolder((path:gsub("/$", "")), folders.subfolder_from_folder(name, M.folder(path, name), { entity_tag = "", is_same_as = path_locations.never_same, has_same_path = path_locations.never_same, remove_if_empty = function(callback)
			local operation_sequence, temporary_name = results.create_operation_sequence(), "." .. name:sub(1, 200) .. ".part-" .. hash.hex_from_bytes(event_loop.random_bytes(8))
			local temporary_path = path:sub(1, -#name - 2) .. temporary_name .. "/"
			local function check_empty(folder_path, on_error, continuation)
				--: is(folder_path, String)
				--: is(on_error, Function({ results.ErrorResult }, {}))
				--: is(continuation, Function({}, {}))
				--: returns()
				operation_sequence.set_current_operation(list(folder_path, name, function(entries_result)
					if entries_result.discriminator ~= "done" then return on_error(entries_result) end
					if #entries_result.value > 0 then return on_error(results.failed(name .. " isn't empty")) end
					continuation()
				end))
			end
			local function delete_folder(folder_path, on_error)
				--: is(folder_path, String)
				--: is(on_error, Function({ results.ErrorResult }, {}))
				--: returns()
				operation_sequence.set_current_operation(dav.delete(connection, { href = href_from_path(folder_path) }, function(_, outcome)
					if outcome.discriminator ~= "answer" then return on_error(results_from_responses.error_result_from_outcome(outcome, true)) end
					locations.record_removal((path:gsub("/$", "")))
					callback(results.success_without_value)
				end))
			end
			local function restore_name(error_result)
				--: is(error_result, results.ErrorResult)
				--: returns()
				operation_sequence.set_current_operation(dav.move(connection, { href = href_from_path(temporary_path), destination = href_from_path(path), overwrite = "F" }, function(_, outcome)
					callback(outcome.discriminator == "answer" and error_result or results.failed(results.error_message_from_result(error_result) .. ". It's now called " .. temporary_name))
				end))
			end
			check_empty(path, callback, function()
				operation_sequence.set_current_operation(dav.move(connection, { href = href_from_path(path), destination = href_from_path(temporary_path), overwrite = "F" }, function(_, outcome)
					if outcome.discriminator == "refused" then return delete_folder(path, callback) end
					if outcome.discriminator ~= "answer" then return callback(results_from_responses.error_result_from_outcome(outcome, true)) end
					check_empty(temporary_path, restore_name, function() delete_folder(temporary_path, restore_name) end)
				end))
			end)
			return operation_sequence.operation
		end, rename = function(new_name, callback) return rename_folder(path:sub(1, -#name - 2) .. new_name, new_name, callback) end, move_to = function(destination, callback)
			local new_path = find_destination_path(destination, callback)
			if not new_path then return { cancel = function() end } end
			return rename_folder(new_path, destination.name, callback)
		end }))
	end

	-- listed_name: As for list.
	function M.folder(path, listed_name)
		--: is(path, String)
		--: is(listed_name, Optional(String))
		--: returns(folders.Folder)
		return locations.register_folder((path:gsub("/$", "")), {
			find_entry_by_name = function(name, callback)
				if folders.find_name_error(name) then return results.deliver_later(event_loop, callback, results.success(nil)) end
				local operation_sequence = results.create_operation_sequence()
				find_item(operation_sequence, path .. name, callback, function(current_item)
					if not current_item and not listed_name then return callback(results.success(nil)) end
					if not current_item then
						-- Distinguishes a missing entry from a missing folder.
						return find_item(operation_sequence, path, callback, function(folder_item)
							if folder_item and folder_item.is_folder then callback(results.success(nil)) else callback(changed_error(listed_name or "")) end
						end)
					end
					callback(results.success(current_item.is_folder and M.create_subfolder_entry(path .. name .. "/", name) or M.create_file_entry(name, current_item)))
				end)
				return operation_sequence.operation
			end,
			list = function(callback)
				return list(path, listed_name, function(entries_result)
					if entries_result.discriminator == "done" then callback(results.success_with_list_page(entries_result.value, nil)) else callback(entries_result) end
				end)
			end,
			add_file = function(new_file, callback)
				local error_message = folders.find_name_error(new_file.name)
				if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
				return write_file(path .. new_file.name, new_file.name, new_file.content, nil, function(new_item) return M.create_file_entry(new_file.name, new_item) end, callback)
			end,
			add_folder = function(name, callback)
				local error_message = folders.find_name_error(name)
				if error_message then return results.deliver_later(event_loop, callback, results.failed(error_message)) end
				local operation_sequence = results.create_operation_sequence()
				-- rclone reports success for MKCOL if the folder already exists.
				find_item(operation_sequence, path .. name, callback, function(existing_item)
					if existing_item then return callback(already_exists_error(name)) end
					operation_sequence.set_current_operation(dav.mkcol(connection, { href = href_from_path(path .. name .. "/") }, function(_, outcome)
						if outcome.discriminator == "answer" then callback(results.success(M.create_subfolder_entry(path .. name .. "/", name)))
						-- RFC 4918, section 9.3.1: 405 means that something already exists at the path.
						elseif outcome.discriminator == "refused" and outcome.code == "405" then callback(already_exists_error(name))
						else callback(results_from_responses.error_result_from_outcome(outcome, true)) end
					end))
				end)
				return operation_sequence.operation
			end,
		})
	end

	return M.folder(options.path, nil)
end
