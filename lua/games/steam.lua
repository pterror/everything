-- A library (games.game) of the Steam installation on this computer. Reads Steam's files, and controls Steam through steam:// URLs.
-- install and uninstall call back with "unclear", because Steam asks the user for confirmation first.
-- Steam's tools, such as Proton, are in the same files as games and aren't marked there. They are recognized by their titles and get the
-- tag "tool".
local folders = require("folders.folder")
local people = require("people.people")
local games = require("games.game")
local results = require("results")
local vdf = require("games.vdf")

--: local Operation = results.Operation
--: RunningSteamGame = { app_id = String, process_id = Number }
-- Implemented by linux.running_steam_games. request_quit(process_id): Returns whether the game was asked to quit.
local RunningSteamGames = {} --: is_interface(RunningSteamGames)
function RunningSteamGames.list_running_games()
	--: returns(List(RunningSteamGame))
end
function RunningSteamGames.request_quit(process_id)
	--: is(process_id, Number)
	--: returns(Boolean)
end
--: OwnedGame = { app_id = String, metadata = games.GameMetadata }
-- steam_folder: The folder that contains "steamapps".
-- find_folder(path): Returns the folder of another Steam library, by its path in libraryfolders.vdf, or nil if it isn't accessible.
-- open_url(steam_url, callback): Passes a steam:// URL to Steam and calls back when that is done, not when Steam has handled it.
-- running_steam_games: If nil, launch calls back with "unclear", and list_running_sessions is nil.
-- list_owned_games: Lists all games of the account (games.steam_owned_games). If nil, games without an app manifest are missing, because
--   Steam's files don't list them.
-- launch_timeout_ms: How long launch waits for the game to run. Steam can update the game or ask the user something first.
--: SteamOptions = { event_loop = results.EventLoop, steam_folder = folders.Folder, find_folder = Function({ String }, { Optional(folders.Folder) }), open_url = Function({ String, results.ResultCallback(results.NoValue) }, { Operation }), running_steam_games = Optional(RunningSteamGames), list_owned_games = Optional(Function({ results.ResultCallback(List(OwnedGame)) }, { Operation })), launch_timeout_ms = Number }
--: ErrorCallback = Function({ results.ErrorResult }, {})
--: extends(results.ResultCallback(T), ErrorCallback)

local POLL_INTERVAL_MS = 250
-- The bit of StateFlags in an app manifest that is set if the game is completely installed. Others can be set as well, for example if an
-- update is available.
local FULLY_INSTALLED_FLAG = 4

local function is_tool(title)
	--: is(title, String)
	--: returns(Boolean)
	return title:find("^Proton ") ~= nil or title:find("^Steam Linux Runtime") ~= nil or title:find("^Steamworks Common") ~= nil
end

local function create_steam_library(options)
	--: is(options, SteamOptions)
	--: returns(games.Library)
	local event_loop, running_steam_games = options.event_loop, options.running_steam_games

	-- Calls continuation(nil) if there is no file with this name.
	local function read_file(operation_sequence, folder, file_name, on_error, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(folder, folders.Folder)
		--: is(file_name, String)
		--: is(on_error, ErrorCallback)
		--: is(continuation, Function({ Optional(String) }, {}))
		--: returns()
		operation_sequence.set_current_operation(folder.find_entry_by_name(file_name, function(find_result)
			if find_result.discriminator ~= "done" then return on_error(find_result) end
			local folder_entry = find_result.value
			if not folder_entry or folder_entry.discriminator ~= "file" then return continuation(nil) end
			operation_sequence.set_current_operation(folder_entry.file.read(function(read_result) if read_result.discriminator == "done" then continuation(read_result.value) else on_error(read_result) end end))
		end))
	end
	-- Follows the path folder_names down from `folder`. Calls continuation(nil) if one of them doesn't exist or isn't a folder. Links
	-- aren't followed.
	local function find_subfolder(operation_sequence, folder, folder_names, on_error, continuation)
		--: is(operation_sequence, results.OperationSequence)
		--: is(folder, folders.Folder)
		--: is(folder_names, List(String))
		--: is(on_error, ErrorCallback)
		--: is(continuation, Function({ Optional(folders.Folder) }, {}))
		--: returns()
		local folder_name = folder_names[1]
		if not folder_name then return continuation(folder) end
		local remaining_names = {}
		--: is(remaining_names, List(String))
		for i = 2, #folder_names do remaining_names[i - 1] = folder_names[i] or "" end
		operation_sequence.set_current_operation(folder.find_entry_by_name(folder_name, function(find_result)
			if find_result.discriminator ~= "done" then return on_error(find_result) end
			local folder_entry = find_result.value
			if folder_entry and folder_entry.discriminator == "folder" then return find_subfolder(operation_sequence, folder_entry, remaining_names, on_error, continuation) end
			continuation(nil)
		end))
	end

	local function create_session(running_game)
		--: is(running_game, RunningSteamGame)
		--: returns(games.GameSession)
		local function is_running()
			--: returns(Boolean)
			for _, current_game in ipairs(running_steam_games and running_steam_games.list_running_games() or {}) do if current_game.process_id == running_game.process_id and current_game.app_id == running_game.app_id then return true end end
			return false
		end
		local function wait_for_end(callback)
			--: is(callback, results.ResultCallback(results.NoValue))
			--: returns(Operation)
			local is_canceled = false
			local function check_for_end()
				if is_canceled then return end
				if is_running() then return event_loop.schedule(check_for_end, event_loop.now_ms() + POLL_INTERVAL_MS) end
				callback(results.success_without_value)
			end
			event_loop.schedule(check_for_end, event_loop.now_ms())
			return { cancel = function() is_canceled = true end }
		end
		return { wait_for_end = wait_for_end, quit = function(callback)
			--: is(callback, results.ResultCallback(results.NoValue))
			local is_canceled = false
			-- Steam starts its launcher first. Until that has started the game, there is no process to ask.
			local function request_quit()
				if is_canceled or not running_steam_games or not is_running() then return end
				if not running_steam_games.request_quit(running_game.process_id) then event_loop.schedule(request_quit, event_loop.now_ms() + POLL_INTERVAL_MS) end
			end
			request_quit()
			local wait_operation = wait_for_end(callback)
			return { cancel = function()
				is_canceled = true
				wait_operation.cancel()
			end }
		end }
	end
	local function list_sessions(app_id)
		--: is(app_id, String)
		--: returns(List(games.GameSession))
		local sessions = {}
		--: is(sessions, List(games.GameSession))
		for _, running_game in ipairs(running_steam_games and running_steam_games.list_running_games() or {}) do if running_game.app_id == app_id then sessions[#sessions + 1] = create_session(running_game) end end
		return sessions
	end
	local function create_game(app_id)
		--: is(app_id, String)
		--: returns(games.Game)
		return { launch = function(callback)
			--: is(callback, results.ResultCallback(games.GameSession))
			local operation_sequence, previous_process_ids = results.create_operation_sequence(), {}
			--: is(previous_process_ids, Set(Number))
			for _, running_game in ipairs(running_steam_games and running_steam_games.list_running_games() or {}) do previous_process_ids[running_game.process_id] = true end
			operation_sequence.set_current_operation(options.open_url("steam://rungameid/" .. app_id, function(result)
				if result.discriminator ~= "done" then return callback(result) end
				local deadline_ms = event_loop.now_ms() + options.launch_timeout_ms
				local function check_for_start()
					if operation_sequence.is_canceled() then return end
					for _, running_game in ipairs(running_steam_games and running_steam_games.list_running_games() or {}) do if running_game.app_id == app_id and not previous_process_ids[running_game.process_id] then return callback(results.success(create_session(running_game))) end end
					if not running_steam_games or event_loop.now_ms() >= deadline_ms then return callback({ discriminator = "unclear", error_message = "sent to Steam, but no running game was detected" }) end
					event_loop.schedule(check_for_start, event_loop.now_ms() + POLL_INTERVAL_MS)
				end
				check_for_start()
			end))
			return operation_sequence.operation
		end, list_running_sessions = running_steam_games and function(callback)
			--: is(callback, results.ResultCallback(List(games.GameSession)))
			return results.deliver_later(event_loop, callback, results.success(list_sessions(app_id)))
		end or nil }
	end

	-- Returns a function for a request that Steam asks the user to confirm.
	local function create_steam_request(steam_url)
		--: is(steam_url, String)
		--: returns(Function({ results.ResultCallback(results.NoValue) }, { Operation }))
		return function(callback)
			--: is(callback, results.ResultCallback(results.NoValue))
			return options.open_url(steam_url, function(result) if result.discriminator == "done" then callback({ discriminator = "unclear", error_message = "sent to Steam, which asks for confirmation" }) else callback(result) end end)
		end
	end
	local function create_entry(app_id, metadata, is_installed, language_tag)
		--: is(app_id, String)
		--: is(metadata, games.GameMetadata)
		--: is(is_installed, Boolean)
		--: is(language_tag, Optional(String))
		--: returns(games.LibraryEntry)
		return { key = app_id, metadata = metadata, installed_game = is_installed and create_game(app_id) or nil, install = not is_installed and create_steam_request("steam://install/" .. app_id) or nil, uninstall = is_installed and create_steam_request("steam://uninstall/" .. app_id) or nil,
			saves_folder = nil, list_mods = nil, language = language_tag and { language_tag = language_tag, choose = nil } or nil, launch_options = {} }
	end
	local function create_cover_reader(app_id)
		--: is(app_id, String)
		--: returns(Function({ results.ResultCallback(people.Picture) }, { Operation }))
		return function(callback)
			--: is(callback, results.ResultCallback(people.Picture))
			local operation_sequence = results.create_operation_sequence()
			find_subfolder(operation_sequence, options.steam_folder, { "appcache", "librarycache", app_id }, callback, function(folder)
				if not folder then return callback(results.failed("no cover image in Steam's cache")) end
				read_file(operation_sequence, folder, "library_600x900.jpg", callback, function(content)
					if not content then return callback(results.failed("no cover image in Steam's cache")) end
					local cover = { content_type = "image/jpeg", content = content } --: is(cover, people.Picture)
					callback(results.success(cover))
				end)
			end)
			return operation_sequence.operation
		end
	end

	-- requested_app_id: Only reads this game. nil: all games.
	local function read_library(requested_app_id, callback)
		--: is(requested_app_id, Optional(String)); is(callback, results.ResultCallback(results.WithDataLosses(List(games.LibraryEntry))))
		--: returns(Operation)
		local operation_sequence, entries, data_losses, metadata_by_app_id = results.create_operation_sequence(), {}, {}, {}
		--: is(entries, List(games.LibraryEntry)); is(data_losses, List(results.DataLoss)); is(metadata_by_app_id, Map(String, games.GameMetadata))
		local function add_owned_games()
			local list_owned_games = options.list_owned_games
			if not list_owned_games then return callback(results.success_with_data_losses(entries, data_losses)) end
			operation_sequence.set_current_operation(list_owned_games(function(owned_games_result)
				if owned_games_result.discriminator ~= "done" then
					data_losses[#data_losses + 1] = { lost_item_description = "games that aren't installed", reason = results.error_message_from_result(owned_games_result) }
					return callback(results.success_with_data_losses(entries, data_losses))
				end
				for _, owned_game in ipairs(owned_games_result.value) do
					local installed_metadata = metadata_by_app_id[owned_game.app_id]
					if installed_metadata then
						installed_metadata.played_seconds = owned_game.metadata.played_seconds
						installed_metadata.last_played_unix_seconds = owned_game.metadata.last_played_unix_seconds or installed_metadata.last_played_unix_seconds
					elseif not requested_app_id or requested_app_id == owned_game.app_id then entries[#entries + 1] = create_entry(owned_game.app_id, owned_game.metadata, false, nil)
					else continue end
				end
				callback(results.success_with_data_losses(entries, data_losses))
			end))
		end
		local function add_app_manifest(manifest_text, manifest_name)
			--: is(manifest_text, String)
			--: is(manifest_name, String)
			--: returns()
			local root_block = vdf.parse(manifest_text)
			local app_state = root_block and root_block.blocks_by_key.appstate
			local app_id, title = app_state and app_state.strings_by_key.appid, app_state and app_state.strings_by_key.name
			if not app_state or not app_id or not app_id:find("^%d+$") or not title then
				data_losses[#data_losses + 1] = { lost_item_description = manifest_name, reason = "not a valid app manifest" }
				return
			end
			if metadata_by_app_id[app_id] then return end
			local metadata, last_played_unix_seconds = games.create_metadata(title), tonumber(app_state.strings_by_key.lastplayed or "") or 0
			metadata.last_played_unix_seconds = last_played_unix_seconds > 0 and last_played_unix_seconds or nil
			metadata.size_bytes = tonumber(app_state.strings_by_key.sizeondisk or "")
			metadata.read_cover = create_cover_reader(app_id)
			if is_tool(title) then metadata.tags = { "tool" } end
			metadata_by_app_id[app_id] = metadata
			local user_config = app_state.blocks_by_key.userconfig
			local state_flags = tonumber(app_state.strings_by_key.stateflags or "") or 0
			local language_name = user_config and user_config.strings_by_key.language
			local entry = create_entry(app_id, metadata, math.floor(state_flags / FULLY_INSTALLED_FLAG) % 2 == 1, language_name)
			entries[#entries + 1] = entry
		end
		local function read_steamapps_folders(steamapps_folders, folder_index)
			--: is(steamapps_folders, List(folders.Folder))
			--: is(folder_index, Number)
			--: returns()
			local steamapps_folder = steamapps_folders[folder_index]
			if not steamapps_folder then return add_owned_games() end
			if requested_app_id then
				local manifest_name = "appmanifest_" .. requested_app_id .. ".acf"
				return read_file(operation_sequence, steamapps_folder, manifest_name, function(error_result)
					data_losses[#data_losses + 1] = { lost_item_description = manifest_name, reason = results.error_message_from_result(error_result) }
					read_steamapps_folders(steamapps_folders, folder_index + 1)
				end, function(manifest_text)
					if manifest_text then add_app_manifest(manifest_text, manifest_name) end
					read_steamapps_folders(steamapps_folders, folder_index + 1)
				end)
			end
			operation_sequence.set_current_operation(results.list_all_ignoring_data_losses(steamapps_folder.list, function(list_result)
				--: is(list_result, results.Result(List(folders.Entry)))
				if list_result.discriminator ~= "done" then
					data_losses[#data_losses + 1] = { lost_item_description = "a Steam library folder", reason = results.error_message_from_result(list_result) }
					return read_steamapps_folders(steamapps_folders, folder_index + 1)
				end
				local manifest_files = {}
				--: is(manifest_files, List(folders.FileEntry))
				for _, folder_entry in ipairs(list_result.value) do if folder_entry.discriminator == "file" then if folder_entry.name:find("^appmanifest_%d+%.acf$") then manifest_files[#manifest_files + 1] = folder_entry end else continue end end
				local function read_next_file()
					--: returns()
					local manifest_file = table.remove(manifest_files)
					if not manifest_file then return read_steamapps_folders(steamapps_folders, folder_index + 1) end
					operation_sequence.set_current_operation(manifest_file.file.read(function(read_result)
						if read_result.discriminator == "done" then add_app_manifest(read_result.value, manifest_file.name) else data_losses[#data_losses + 1] = { lost_item_description = manifest_file.name, reason = results.error_message_from_result(read_result) } end
						read_next_file()
					end))
				end
				read_next_file()
			end))
		end
		find_subfolder(operation_sequence, options.steam_folder, { "steamapps" }, callback, function(main_steamapps_folder)
			if not main_steamapps_folder then return callback(results.failed("Steam's folder “steamapps” not found")) end
			read_file(operation_sequence, main_steamapps_folder, "libraryfolders.vdf", callback, function(library_folders_text)
				local steamapps_folders, root_block = { main_steamapps_folder }, library_folders_text and vdf.parse(library_folders_text)
				--: is(steamapps_folders, List(folders.Folder))
				local library_blocks = root_block and root_block.blocks_by_key.libraryfolders
				local library_folders = {}
				--: is(library_folders, List(folders.Folder))
				for _, key in ipairs(library_blocks and library_blocks.keys_in_order or {}) do
					local library_block = library_blocks and library_blocks.blocks_by_key[key]
					local library_path = library_block and library_block.strings_by_key.path
					local library_folder = library_path and options.find_folder(library_path)
					if library_folder then library_folders[#library_folders + 1] = library_folder elseif library_path then data_losses[#data_losses + 1] = { lost_item_description = library_path, reason = "folder not accessible" } end
				end
				local function find_next_steamapps_folder()
					--: returns()
					local library_folder = table.remove(library_folders)
					if not library_folder then return read_steamapps_folders(steamapps_folders, 1) end
					find_subfolder(operation_sequence, library_folder, { "steamapps" }, function(error_result)
						data_losses[#data_losses + 1] = { lost_item_description = "a Steam library folder", reason = results.error_message_from_result(error_result) }
						find_next_steamapps_folder()
					end, function(steamapps_folder)
						if steamapps_folder then steamapps_folders[#steamapps_folders + 1] = steamapps_folder end
						find_next_steamapps_folder()
					end)
				end
				find_next_steamapps_folder()
			end)
		end)
		return operation_sequence.operation
	end
	return { name = "Steam", list_games = function(callback) return read_library(nil, callback) end, find_game = function(key, callback)
		if not key:find("^%d+$") then return results.deliver_later(event_loop, callback, results.success(nil)) end
		return read_library(key, function(library_result)
			if library_result.discriminator ~= "done" then return callback(library_result) end
			local entry, data_loss = library_result.value.value[1], library_result.value.data_losses[1]
			if not entry and data_loss then return callback(results.failed("game not found, and some of Steam's files can't be read: " .. data_loss.reason)) end
			callback(results.success(entry))
		end)
	end }
end

return create_steam_library
