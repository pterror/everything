-- Opens a folder to serve it to others (web.folder_website): one on a disk, in an archive, or on an SFTP server. What is opened can only be
-- read, and nothing in it leads out of the folder.
--: local folders = require("folders.folder")
local path_lookup = require("folders.path_lookup")
local remote_address = require("folders.remote_address")
--: local remote_folders = require("folders.remote_folders")
local resource_opener = require("pdog.resource_opener")
local results = require("results")
--: local file_systems = require("files.file_system")

local M = {}

-- How much time passes at least between two logins to a server, as visitors can cause the next one after the connection was lost.
local MIN_LOGIN_INTERVAL_MS = 30000

-- get_disk_folder(path): For files that are on a disk, and only for folders that find_served_folder was asked for.
-- create_public_view(folder, folder_path): Returns a folders.public_folder_view. folder_path: viewed_folder_path of its options.
-- remote: nil if folders on servers can't be opened.
--: ServedFolderDependencies = { disk_file_system = file_systems.FileSystem, get_disk_folder = Function({ String }, { folders.Folder }),
--:   create_public_view = Function({ folders.Folder, Optional(String) }, { folders.Folder }), resource_opener = resource_opener.Opener, ssh_folder_opener = Optional(remote_folders.RemoteFolders) }
--: is_data_type(ServedFolderDependencies)
-- Opens the folder as it is now: after a file with an archive was replaced, its new content.
--: OpenServedFolder = Function({ results.ResultCallback(folders.Folder) }, { results.Operation })

-- Lets all callers that come while the folder is being opened wait for the same result, so that many visitors don't cause an archive to be
-- read many times.
local function open_once_at_a_time(open_folder)
	--: is(open_folder, OpenServedFolder)
	--: returns(OpenServedFolder)
	local waiting_callbacks, is_opening = {}, false --: is(waiting_callbacks, List(results.ResultCallback(folders.Folder)))
	return function(callback)
		waiting_callbacks[#waiting_callbacks + 1] = callback
		if not is_opening then
			is_opening = true
			open_folder(function(open_result)
				local finished_callbacks = waiting_callbacks
				waiting_callbacks, is_opening = {}, false
				for _, finished_callback in ipairs(finished_callbacks) do finished_callback(open_result) end
			end)
		end
		return { cancel = function()
			for index, waiting_callback in ipairs(waiting_callbacks) do
				if waiting_callback == callback then
					table.remove(waiting_callbacks, index)
					local stopped = { discriminator = "stopped" } --: is(stopped, results.Result(folders.Folder))
					return callback(stopped)
				end
			end
		end }
	end
end

local function find_folder_on_server(event_loop, dependencies, address_text, callback)
	--: is(event_loop, results.EventLoop); is(dependencies, ServedFolderDependencies); is(address_text, String); is(callback, results.ResultCallback(OpenServedFolder))
	--: returns()
	local remote = dependencies.ssh_folder_opener
	local address, address_error = remote_address.parse_address(address_text, true)
	if not address or not remote then
		results.deliver_later(event_loop, callback, results.failed(address_error or "Folders on servers need the program “ssh”, which isn't installed."))
		return
	end
	local server_key = remote_address.server_key_from_address(address)
	local next_login_at_ms = event_loop.now_ms() + MIN_LOGIN_INTERVAL_MS
	remote.allow_login_to_address(address_text)
	remote.open_remote_folder(address_text, function(open_result)
		if open_result.discriminator ~= "done" then return callback(open_result) end
		local view = dependencies.create_public_view(open_result.value, address.path:sub(1, 1) == "/" and address.path or nil)
		callback({ discriminator = "done", value = function(on_folder_opened)
			if remote.get_server_state(server_key).discriminator == "away" and event_loop.now_ms() >= next_login_at_ms then
				next_login_at_ms = event_loop.now_ms() + MIN_LOGIN_INTERVAL_MS
				remote.allow_login_to_server(server_key)
			end
			return results.deliver_later(event_loop, on_folder_opened, results.success(view))
		end })
	end)
end

-- archive_path: Of a file on a disk. names_in_archive: The folder in it, which can be in further archives in between.
local function find_folder_in_archive(event_loop, dependencies, archive_path, names_in_archive, callback)
	--: is(event_loop, results.EventLoop); is(dependencies, ServedFolderDependencies); is(archive_path, String); is(names_in_archive, List(String)); is(callback, results.ResultCallback(OpenServedFolder))
	--: returns()
	local opener = dependencies.resource_opener
	-- Archives in archives: the path of each in the one before it.
	local inner_archive_paths = {} --: is(inner_archive_paths, List(String))
	local function open_innermost_archive(start_index)
		--: is(start_index, Number)
		--: returns()
		opener.open_inside({ path = archive_path, within = inner_archive_paths }, function(open_result)
			if open_result.discriminator ~= "done" then return callback(open_result) end
			local names_in_innermost_archive = {} --: is(names_in_innermost_archive, List(String))
			local function enter_next_folder(folder, index)
				--: is(folder, folders.Folder); is(index, Number)
				--: returns()
				local name = names_in_archive[index]
				if not name then
					return callback({ discriminator = "done", value = open_once_at_a_time(function(on_folder_opened)
						return opener.open_inside({ path = archive_path, within = inner_archive_paths }, function(archive_result)
							if archive_result.discriminator ~= "done" then return on_folder_opened(archive_result) end
							path_lookup.find_entry_at_path({ archive_result.value }, names_in_innermost_archive, function(find_result)
								if find_result.discriminator ~= "done" then return on_folder_opened(find_result) end
								local folder_chain = find_result.value and find_result.value.folder_chain_at_path
								local served_folder = folder_chain and folder_chain[#folder_chain]
								if not served_folder then return on_folder_opened(results.failed("the folder isn't in the archive any more")) end
								on_folder_opened({ discriminator = "done", value = dependencies.create_public_view(served_folder, nil) })
							end)
						end)
					end) })
				end
				folder.find_entry_by_name(name, function(find_result)
					if find_result.discriminator ~= "done" then return callback(find_result) end
					local entry = find_result.value
					if not entry then return callback(results.failed("“" .. name .. "” doesn't exist in “" .. archive_path .. "”.")) end
					names_in_innermost_archive[#names_in_innermost_archive + 1] = name
					if entry.discriminator == "folder" then return enter_next_folder(entry, index + 1) end
					if entry.discriminator ~= "file" then return callback(results.failed("“" .. name .. "” isn't a folder.")) end
					inner_archive_paths[#inner_archive_paths + 1] = table.concat(names_in_innermost_archive, "/")
					open_innermost_archive(index + 1)
				end)
			end
			enter_next_folder(open_result.value, start_index)
		end)
	end
	open_innermost_archive(1)
end

-- Calls back with the function that opens the folder, or fails if there is no such folder.
-- location_text: A path in the notation of this system, which can lead through archives, or an address that folders.remote_address reads.
function M.find_served_folder(event_loop, dependencies, location_text, callback)
	--: is(event_loop, results.EventLoop); is(dependencies, ServedFolderDependencies); is(location_text, String); is(callback, results.ResultCallback(OpenServedFolder))
	--: returns()
	local file_system = dependencies.disk_file_system
	if location_text:find("^%a+://") then return find_folder_on_server(event_loop, dependencies, location_text, callback) end
	local path = file_system.path_from_native_path(location_text)
	-- The longest part of the path that exists on the disk, and the names after it.
	local existing_path, names_in_archive = path or "", {} --: is(names_in_archive, List(String))
	local file_type = path and file_system.find_file_type(existing_path)
	while not file_type and existing_path ~= "" do
		local parent_path, name = existing_path:match("^(.*)/([^/]+)/*$")
		if not parent_path or not name then break end
		table.insert(names_in_archive, 1, name)
		existing_path = parent_path
		file_type = existing_path ~= "" and file_system.find_file_type(existing_path) or nil
	end
	local real_path = file_type and file_system.realpath(existing_path)
	if not real_path or file_type == "dir" and #names_in_archive > 0 then
		results.deliver_later(event_loop, callback, results.failed("“" .. location_text .. "” doesn't exist."))
		return
	end
	if file_type == "file" then return find_folder_in_archive(event_loop, dependencies, real_path, names_in_archive, callback) end
	local served_path = real_path
	results.deliver_later(event_loop, callback, { discriminator = "done", value = function(on_folder_opened)
		return results.deliver_later(event_loop, on_folder_opened, results.success(dependencies.create_public_view(dependencies.get_disk_folder(served_path), served_path)))
	end })
end

return M
