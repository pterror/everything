-- Chooses the folders in which the app stores its own data: the folder that the system provides, or, where that can't be written to, a
-- fallback folder on a file system in memory. This is decided once at the start of the app. Whatever stores something only gets the path,
-- and works the same in both.
--
-- What is only in a fallback folder is merged into the usual folder at the next start that can write there (files.fallback_folders,
-- pdog.startup.fallback_folder_merge), and the fallback folder is only removed after that.
local file_system = require("files.file_system")
local memories = require("bind.memory")
local paths = require("path")
local fallback_folders = require("files.fallback_folders")
local hash = require("web.hash")

--: local ChooseInitialContent = fallback_folders.ChooseInitialContent
-- path: The folder to use. It doesn't need to exist, because only fallback folders are created here. If there is no place for a fallback
--   folder either, it's the preferred path, and writing there fails.
-- preferred_path: The folder that was requested. Every start of the app finds the running instance by it.
-- is_persistent: Whether the content is still there after the computer has restarted.
-- fallback_reason: Why the preferred folder can't be used, or nil.
-- initialize_fallback_folder(): Copies the initial content to a new fallback folder. Does nothing if that was done before. For the instance
--   that keeps running, not for one that only passes something to it.
-- list_other_existing_paths(): Returns where else there is a folder for the same preferred path. Another start of the app can have had
--   other permissions.
-- list_possible_paths(): Returns all paths that the folder can ever have, including this one.
-- find_unmerged_fallback_folder(): Returns the fallback folder that hasn't been merged yet, or nil.
-- use_fallback_folder(path, reason): Returns the app folder for an existing fallback folder that can't be merged now.
--: AppFolder = { path = String, preferred_path = String, is_persistent = Boolean, is_fallback_folder = Boolean, fallback_reason = Optional(String), initialize_fallback_folder = Function({}, {}), list_other_existing_paths = Function({}, { List(String) }),
--:     list_possible_paths = Function({}, { List(String) }), find_unmerged_fallback_folder = Function({}, { Optional(String) }), use_fallback_folder = Function({ String, String }, { AppFolder }) }
-- Always chooses the same fallback folder for a path, so that another start of the app finds the running instance.
--: ChooseAppFolder = Function({ String, ChooseInitialContent }, { AppFolder })
--: AppFolderKind = OneOf("state", "cache", "data", "settings")
-- Implemented by linux.app_folders.
-- resolve_app_folder(kind): Returns nil and an error message if the app has no name for its folders.
-- choose_state_folder(path): For a state folder that the user has named.
-- get_base_directory(kind): Returns the directory that all apps share, such as XDG_STATE_HOME.
-- remove_fallback_cache_folder(): For the end of the app. Does nothing if another instance uses the folder.
-- release_app_folders(): This instance doesn't use any of the folders any more.
local AppFolders = {} --: is_interface(AppFolders)
function AppFolders.resolve_app_folder(folder_kind)
	--: is(folder_kind, AppFolderKind)
	--: returns(Optional(AppFolder), Optional(String))
end
function AppFolders.choose_state_folder(folder_path)
	--: is(folder_path, String)
	--: returns(AppFolder)
end
function AppFolders.get_base_directory(folder_kind)
	--: is(folder_kind, AppFolderKind)
	--: returns(String)
end
function AppFolders.remove_fallback_cache_folder()
	--: returns()
end
function AppFolders.release_app_folders()
	--: returns()
end

-- On a full disk, creating a file often still works, and only writing to it fails.
local TRIAL_CONTENT = ("\0"):rep(4096)

local function hex_from_bytes(bytes)
	--: is(bytes, String)
	--: returns(String)
	return (hash.hex_from_bytes(bytes))
end

-- Returns the path itself or its closest parent that exists. Whatever is created in it has the same properties.
local function find_nearest_existing_folder(files, path)
	--: is(files, file_system.FileSystem); is(path, String)
	--: returns(String)
	while files.find_file_type(path) ~= "dir" do
		local parent_folder = paths.dirname(path)
		if parent_folder == path then break end
		path = parent_folder
	end
	return path
end

local M = {}

-- The initial content of a fallback folder for the state folder. Only the databases are written in place, but not their large contents, and
-- not what was set aside by pdog.startup.fallback_folder_merge. Requests to the running instance (pdog.open_requests) are passed on once,
-- and temporary files and the shared memory of database connections are only useful where they are.
function M.choose_initial_state_content(relative_path)
	--: is(relative_path, String)
	if relative_path:find("^asked/") or relative_path:find("%.tmp%d*$") or relative_path:find("%-shm$") or relative_path:find("^%.tried%-") then return "nothing" end
	return (relative_path:find("%-contents/") or relative_path:find("%.apart$")) and "link" or "copy"
end
--: is(M.choose_initial_state_content, ChooseInitialContent)

-- Returns the app folder for a path without checking whether it can be written to.
function M.app_folder_from_path(files, path)
	--: is(files, file_system.FileSystem); is(path, String)
	--: returns(AppFolder)
	local app_folder = { path = path, preferred_path = path, is_persistent = not (files.is_on_memory_file_system and files.is_on_memory_file_system(find_nearest_existing_folder(files, path))), is_fallback_folder = false, fallback_reason = nil, initialize_fallback_folder = function() end,
		list_other_existing_paths = function() return {} end, list_possible_paths = function() return { path } end, find_unmerged_fallback_folder = function() return nil end, use_fallback_folder = function() return M.app_folder_from_path(files, path) end } --: is(app_folder, AppFolder)
	return app_folder
end

-- random(byte_count): Returns bytes that can't be predicted.
-- find_memory_folder(number, creates_folder): Returns a folder in which a fallback folder can be created, or "" if the one with this number
--   isn't available. 1 is the best one. Returns nil if there are no more. Only this user may be able to write to it, because the name of
--   the fallback folder can be guessed.
function M.create_app_folder_chooser(files, random, view, find_memory_folder)
	--: is(files, file_system.FileSystem); is(random, Function({ Number }, { String })); is(view, Function({ String }, { memories.View })); is(find_memory_folder, Function({ Number, Boolean }, { Optional(String) }))
	--: returns(ChooseAppFolder)
	local fallback_operations = fallback_folders.create_fallback_folders(files, view)
	-- Returns why the folder can't be created or written to, or nil if it can.
	local function find_write_error(path)
		--: is(path, String)
		--: returns(Optional(String))
		local trial_path = find_nearest_existing_folder(files, path) .. "/.tried-" .. hex_from_bytes(random(8))
		local trial_file, create_error = files.create_private_file(trial_path)
		if not trial_file then return create_error or "nothing can be created in it" end
		local is_written, write_error = trial_file:write(view(TRIAL_CONTENT))
		trial_file:close()
		files.remove_file_or_link(trial_path)
		return not is_written and (write_error or "it can't be written to") or nil
	end
	local function choose_app_folder(path, choose_initial_content)
		--: is(path, String); is(choose_initial_content, ChooseInitialContent)
		local cached_suffix = nil --: is(cached_suffix, Optional(String))
		local function get_folder_name_suffix()
			--: returns(String)
			local hash = require("web.hash")
			cached_suffix = cached_suffix or "-" .. hash.hex_from_bytes(hash.sha256(path)):sub(1, 16)
			return cached_suffix
		end
		local function list_possible_paths()
			--: returns(List(String))
			local possible_paths, number = { path }, 0 --: is(possible_paths, List(String))
			while true do
				number = number + 1
				local memory_folder = find_memory_folder(number, false)
				if not memory_folder then return possible_paths end
				if memory_folder ~= "" then possible_paths[#possible_paths + 1] = memory_folder .. "/pdog" .. get_folder_name_suffix() end
			end
		end
		local function list_other_existing_paths(excluded_path)
			--: is(excluded_path, String)
			--: returns(List(String))
			local existing_paths = {} --: is(existing_paths, List(String))
			for _, possible_path in ipairs(list_possible_paths()) do if possible_path ~= excluded_path and files.find_file_type(possible_path) == "dir" then existing_paths[#existing_paths + 1] = possible_path end end
			return existing_paths
		end
		local function create_fallback_app_folder(fallback_path, reason)
			--: is(fallback_path, String); is(reason, String)
			--: returns(AppFolder)
			local app_folder = { path = fallback_path, preferred_path = path, is_persistent = false, is_fallback_folder = true, fallback_reason = reason, initialize_fallback_folder = function() if not fallback_operations.is_initialized(fallback_path) then fallback_operations.initialize_fallback_folder(path, fallback_path, choose_initial_content) end end,
				list_other_existing_paths = function() return list_other_existing_paths(fallback_path) end, list_possible_paths = list_possible_paths, find_unmerged_fallback_folder = function() return nil end, use_fallback_folder = function(other, error_message) return M.app_folder_from_path(files, other) end } --: is(app_folder, AppFolder)
			return app_folder
		end
		local app_folder = M.app_folder_from_path(files, path)
		app_folder.list_other_existing_paths, app_folder.list_possible_paths = function() return list_other_existing_paths(path) end, list_possible_paths
		app_folder.use_fallback_folder = function(fallback_path, error_message) return create_fallback_app_folder(fallback_path, error_message) end
		app_folder.find_unmerged_fallback_folder = function()
			for _, existing_path in ipairs(list_other_existing_paths(path)) do if fallback_operations.is_initialized(existing_path) then return existing_path end end
			return nil
		end
		local write_error = find_write_error(path)
		if not write_error then return app_folder end
		-- Prefer one that has content, even if it's in a folder that only an earlier start had to use.
		for _, existing_path in ipairs(list_other_existing_paths(path)) do if fallback_operations.is_initialized(existing_path) and not find_write_error(existing_path) then return create_fallback_app_folder(existing_path, write_error) end end
		local number = 0
		while true do
			number = number + 1
			local memory_folder = find_memory_folder(number, true)
			if not memory_folder then break end
			local fallback_path = memory_folder .. "/pdog" .. get_folder_name_suffix()
			if files.find_file_type(memory_folder) == "dir" and files.create_private_directories(fallback_path) and not find_write_error(fallback_path) then return create_fallback_app_folder(fallback_path, write_error) end
		end
		app_folder.is_persistent, app_folder.fallback_reason = false, write_error
		return app_folder
	end
	--: is(choose_app_folder, ChooseAppFolder)
	return choose_app_folder
end

M.AppFolders = AppFolders
return M
