-- Implements files.app_folders on Linux with the directories of the XDG Base Directory Specification (0.8). Only uses the C library,
-- because a second start of the app, which only passes its request on, has to find the same folders.
--
-- All instances share the cache and the data, also those with different state folders. Each process holds a lock (flock(2)) on the fallback
-- folders that it uses, so that no other process removes them.
local libc = require("c.libc")
local linux_files = require("linux.files")
local memories = require("bind.memory")
local app_folders = require("files.app_folders")
local path = require("path")
local fallback_folders = require("files.fallback_folders")

--: local AppFolderKind = app_folders.AppFolderKind

-- Nothing is copied to a fallback folder of the cache, because its content can be created again.
local INITIAL_CONTENT_CHOOSERS = { cache = function() return "nothing" end, data = function() return "link" end, state = app_folders.choose_initial_state_content } --: is(INITIAL_CONTENT_CHOOSERS, Map(String, fallback_folders.ChooseInitialContent))

-- Another process can remove a fallback folder just before this one locks it.
local MAX_LOCK_ATTEMPTS = 20

-- app_name: nil for an app without folders of its own.
-- Returns the folders, and the function that locks a directory as fallback folders are locked: lock_directory(directory_path, is_exclusive) returns a function that
-- releases the lock, or nil if the directory was removed or the lock isn't available.
return function(c, memory, files, getenv, app_name)
	--: is(c, libc.Library); is(memory, memories.Memory); is(files, linux_files.M); is(getenv, Function({ String }, { Optional(String) })); is(app_name, Optional(String))
	--: returns(app_folders.AppFolders, Function({ String, Boolean }, { Optional(Function({}, {})) }))
	local function get_variable(variable)
		--: is(variable, String)
		--: returns(Optional(String))
		local value = getenv(variable)
		return value ~= "" and value or nil
	end
	local function get_base_directory(folder_kind)
		--: is(folder_kind, AppFolderKind)
		--: returns(String)
		local home = get_variable("HOME") or "/"
		if folder_kind == "state" then return get_variable("XDG_STATE_HOME") or path.join(home, ".local/state") end
		if folder_kind == "cache" then return get_variable("XDG_CACHE_HOME") or path.join(home, ".cache") end
		if folder_kind == "data" then return get_variable("XDG_DATA_HOME") or path.join(home, ".local/share") end
		return get_variable("XDG_CONFIG_HOME") or path.join(home, ".config")
	end
	-- Returns the folder in memory for the first or second attempt, "" if that one can't be used, or nil if there are no more. Everybody
	-- can write to /dev/shm, so the folder there is only used if it belongs to this user and nobody else has access.
	-- creates_folder: False to only look for existing ones.
	local function find_memory_folder(number, creates_folder)
		--: is(number, Number); is(creates_folder, Boolean)
		--: returns(Optional(String))
		if number == 1 then return get_variable("XDG_RUNTIME_DIR") or "" end
		if number > 2 then return nil end
		local shared, shared_stat = ("/dev/shm/pdog-%d"):format(c.getuid()), c.new.stat(1)
		if creates_folder then c.mkdir(shared, 448) end -- 0700
		local mode = c.lstat(shared, shared_stat) and shared_stat:get_st_mode(0) or 0
		return mode == 16384 + 448 and shared_stat:get_st_uid(0) == c.getuid() and shared or "" -- S_IFDIR + 0700
	end
	local file_system = files.get_file_system()
	local fallback_storage = fallback_folders.create_fallback_folders(file_system, memory.view)
	local choose_app_folder = app_folders.create_app_folder_chooser(file_system, files.random, memory.view, find_memory_folder)

	-- Returns a function that releases the lock, or nil if the folder was removed or the lock isn't available. The lock also ends with the
	-- process.
	-- is_exclusive: Fails if another process uses the folder. Otherwise this waits for a process with an exclusive lock, which only holds
	--   it briefly.
	local function lock_fallback_folder(fallback_path, is_exclusive)
		--: is(fallback_path, String); is(is_exclusive, Boolean)
		--: returns(Optional(Function({}, {})))
		local lock_file = files.open_file_for_reading(fallback_path)
		local fd = lock_file and lock_file.fd
		if not lock_file or not fd then return nil end
		local ok = c.flock(fd, is_exclusive and c.LOCK_EX + c.LOCK_NB or c.LOCK_SH)
		local handle, path_status = files.open_item_handle(("/proc/self/fd/%d"):format(fd:get_number()), true), files.status(fallback_path)
		local handle_status = handle and handle.status()
		if handle then handle.close() end
		if not ok or not handle_status or not path_status or handle_status.inode_number ~= path_status.inode_number or handle_status.device_id ~= path_status.device_id then
			lock_file:close()
			return nil
		end
		return function() lock_file:close() end
	end

	local app_folder_by_kind, release_by_kind = {}, {} --: is(app_folder_by_kind, Map(String, app_folders.AppFolder)); is(release_by_kind, Map(String, Function({}, {})))
	-- Opens a folder that all instances share.
	local function open_shared_app_folder(folder_kind, folder_path, choose_initial_content)
		--: is(folder_kind, AppFolderKind); is(folder_path, String); is(choose_initial_content, fallback_folders.ChooseInitialContent)
		--: returns(app_folders.AppFolder)
		local attempt_count = 0
		while true do
			attempt_count = attempt_count + 1
			local app_folder = choose_app_folder(folder_path, choose_initial_content)
			if not app_folder.is_fallback_folder then
				if folder_kind == "cache" then
					for _, unused_path in ipairs(app_folder.list_other_existing_paths()) do
						local release = lock_fallback_folder(unused_path, true)
						if release then
							fallback_storage.remove_fallback_folder(unused_path)
							release()
						end
					end
					return app_folder
				end
				local unmerged_path = app_folder.find_unmerged_fallback_folder()
				local release = unmerged_path and lock_fallback_folder(unmerged_path, true)
				-- If another instance still uses the fallback folder, a later start merges it.
				if not unmerged_path or not release then return app_folder end
				local is_merged, error_message = fallback_storage.merge_user_files(folder_path, unmerged_path)
				if is_merged then fallback_storage.remove_fallback_folder(unmerged_path) end
				release()
				if is_merged then return app_folder end
				app_folder = app_folder.use_fallback_folder(unmerged_path, error_message or "it can't be written to")
			end
			local release = lock_fallback_folder(app_folder.path, false)
			if release then
				release_by_kind[folder_kind] = release
				app_folder.initialize_fallback_folder()
				return app_folder
			end
			-- It was removed after it was chosen. Or the file system doesn't support locks, in which case no other process can get an
			-- exclusive one and remove the folder either.
			if attempt_count >= MAX_LOCK_ATTEMPTS then
				app_folder.initialize_fallback_folder()
				return app_folder
			end
		end
	end
	local function resolve_app_folder(folder_kind)
		--: is(folder_kind, AppFolderKind)
		--: returns(Optional(app_folders.AppFolder), Optional(String))
		if not app_name then return nil, "this app has no directories of its own" end
		local known_app_folder = app_folder_by_kind[folder_kind]
		if known_app_folder then return known_app_folder end
		local folder_path, choose_initial_content = path.join(get_base_directory(folder_kind), app_name), INITIAL_CONTENT_CHOOSERS[folder_kind]
		-- The settings need no fallback folder, because pdog.settings saves changes with the state if the settings file can't be written
		-- to.
		local app_folder = not choose_initial_content and app_folders.app_folder_from_path(file_system, folder_path) or choose_initial_content and (folder_kind == "state" and choose_app_folder(folder_path, choose_initial_content) or open_shared_app_folder(folder_kind, folder_path, choose_initial_content)) or app_folders.app_folder_from_path(file_system, folder_path)
		app_folder_by_kind[folder_kind] = app_folder
		return app_folder
	end
	local app_folders_of_this_process = { resolve_app_folder = resolve_app_folder, get_base_directory = get_base_directory, choose_state_folder = function(folder_path) return choose_app_folder(folder_path, app_folders.choose_initial_state_content) end, release_app_folders = function()
		for folder_kind, release in pairs(release_by_kind) do
			release()
			release_by_kind[folder_kind] = nil
		end
	end, remove_fallback_cache_folder = function()
		local cache_folder, release = app_folder_by_kind.cache, release_by_kind.cache
		if not cache_folder or not cache_folder.is_fallback_folder or not release then return end
		release()
		release_by_kind.cache = nil
		local release_exclusive_lock = lock_fallback_folder(cache_folder.path, true)
		if not release_exclusive_lock then return end
		fallback_storage.remove_fallback_folder(cache_folder.path)
		release_exclusive_lock()
	end } --: is(app_folders_of_this_process, app_folders.AppFolders)
	return app_folders_of_this_process, lock_fallback_folder
end
