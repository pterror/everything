-- Reads the settings and the sound pack, decodes the sounds, and sends them to the process that reads the keyboard (pdog.startup.key_sound_player_program), again whenever one of them changes. It has no access to the keyboard, and a
-- service of the system keeps it running.
--
--   bin/pdog start=pdog.startup.key_sound_preparation_program --prepared-sounds-socket=PATH [--locked-settings-file=PATH]
--
--   --locked-settings-file: takes the settings from this file instead of the user's settings.toml, and refuses it and every file of the pack unless only root can change them (linux.files_only_root_can_change). For that, it runs as
--   another user, the only one whose connections the player accepts.
local app_folders = require("linux.app_folders")
local decoded_sounds = require("key_sounds.decoded_sounds")
local ffmpeg_libraries = require("video.ffmpeg_libraries")
local files_only_root_can_change = require("linux.files_only_root_can_change")
local key_sound_preparation = require("key_sounds.key_sound_preparation")
local linux_files = require("linux.files")
local linux_sandboxed_process = require("linux.sandboxed_process")
local message = require("key_sounds.prepared_key_sounds_message")
local own_settings = require("pdog.settings")
local processes = require("linux.processes")
local results = require("results")
local sandboxed_process = require("sandboxed_process.process")
local socket_event_loop_implementation = require("pdog.startup.socket_event_loop_implementation")
local video_reader = require("video.video_reader")
local watcher = require("linux.watcher")
--: local single_instance = require("pdog.startup.single_instance")
--: local socket_event_loops = require("linux.socket_event_loop")

--: local Outside = single_instance.Outside

--: local PreparedKeySounds = message.PreparedKeySounds
--: KeySoundPreparationArguments = { prepared_sounds_socket_path = String, locked_settings_file_path = Optional(String) }

local USAGE = "start=pdog.startup.key_sound_preparation_program --prepared-sounds-socket=PATH [--locked-settings-file=PATH]\n"
-- Editors and copies change several files one after another.
local CHANGE_SETTLE_MS, RECONNECT_MS = 200, 1000

local function parse_arguments(command_line_arguments)
	--: is(command_line_arguments, List(String))
	--: returns(Optional(KeySoundPreparationArguments), Optional(String))
	local socket_path, locked_settings_file_path = nil, nil --: is(socket_path, Optional(String)); is(locked_settings_file_path, Optional(String))
	for _, argument in ipairs(command_line_arguments) do
		local socket_value, settings_value = argument:match("^%-%-prepared%-sounds%-socket=(/.+)$"), argument:match("^%-%-locked%-settings%-file=(/.+)$")
		if socket_value then socket_path = socket_value elseif settings_value then locked_settings_file_path = settings_value else return nil, "unknown argument: " .. argument end
	end
	if not socket_path then return nil, "--prepared-sounds-socket is needed" end
	local arguments = { prepared_sounds_socket_path = socket_path, locked_settings_file_path = locked_settings_file_path } --: is(arguments, KeySoundPreparationArguments)
	return arguments, nil
end

return function(outside)
	--: is(outside, Outside)
	--: returns(Boolean)
	local function log(text)
		--: is(text, String)
		--: returns()
		outside.write_error(text .. "\n")
	end
	local arguments, argument_error = parse_arguments(outside.arguments)
	if not arguments then
		log((argument_error or "") .. "\n" .. USAGE)
		return false
	end
	local computer = outside.few(require("pdog.startup.process_names").name("pdog/startup/key_sound_preparation_program"))
	local c, memory, root = computer.c, computer.memory, outside.root
	local architecture = outside.processor_architecture_name
	local file_functions = linux_files(c, memory)
	local files = file_functions.get_file_system()
	local socket_event_loop = socket_event_loop_implementation.create_socket_event_loop(c, memory, log)
	local now_ms = processes.create_process_functions(c).now_ms
	local schedule = socket_event_loop.schedule

	local start_sandboxed_process = sandboxed_process({ start_process = linux_sandboxed_process.create_sandboxed_process_starter({ c = c, memory = memory, architecture = architecture, root = root, socket_event_loop = socket_event_loop, read_file = function(file_path) return (file_functions.read_file(file_path)) end, now_ms = now_ms }),
		schedule = schedule, now_ms = now_ms, log = log })
	local open_sound_file = video_reader({ files = files, memory = memory, root = root, event_loop = { schedule = schedule, wait = socket_event_loop.wait_for_events }, start_process = start_sandboxed_process, now_ms = now_ms,
		libraries = ffmpeg_libraries.find_libraries({ files = files, root = root, architecture = architecture, folder = nil }) })

	local locked_settings_file_path = arguments.locked_settings_file_path
	local chosen_settings_path = locked_settings_file_path
	if not chosen_settings_path then
		local settings_folder, folder_error = app_folders(c, memory, file_functions, outside.getenv, "pdog").resolve_app_folder("settings")
		if not settings_folder then
			log("can't find the settings folder: " .. (folder_error or ""))
			return false
		end
		file_functions.create_private_directories(settings_folder.path)
		chosen_settings_path = settings_folder.path .. "/" .. own_settings.NAME
	end
	local settings_path = chosen_settings_path or ""
	local home_folder_path = outside.getenv("HOME") or "/"

	-- Returns the content, or nil and why not.
	local function read_allowed_file(file_path, max_bytes)
		--: is(file_path, String); is(max_bytes, Number)
		--: returns(Optional(String), Optional(String))
		if locked_settings_file_path then
			local why_not = files_only_root_can_change.find_why_others_can_change(c, memory, file_path)
			if why_not then return nil, "not using it, as the settings are locked and " .. why_not end
		end
		local file, open_error = files.open_file_for_reading(file_path)
		if not file then return nil, open_error end
		local byte_count = file:size()
		if not byte_count or byte_count > max_bytes then
			file:close()
			return nil, file_path .. " is too large, or not a file"
		end
		file:close()
		return file_functions.read_file(file_path)
	end

	local file_watcher = watcher.create_watcher({ c = c, memory = memory, socket_event_loop = socket_event_loop })
	local stop_watching_pack = nil --: is(stop_watching_pack, Optional(Function({}, {})))
	local watched_pack_folder_path = "" --: is(watched_pack_folder_path, String)

	-- The connection to the player -----------------------------------------

	local player_socket = nil --: is(player_socket, Optional(socket_event_loops.Socket))
	local is_preparing, has_changed, last_settings_error = false, false, ""

	local prepare_and_send_key_sounds, connect_to_player
	local function prepare_key_sounds_soon()
		--: returns()
		local prepare_now_function = prepare_and_send_key_sounds
		if prepare_now_function then schedule(prepare_now_function, now_ms() + CHANGE_SETTLE_MS) end
	end

	local function disconnect_from_player()
		--: returns()
		local socket, connect_to_player_again = player_socket, connect_to_player
		player_socket = nil
		local descriptor = socket and socket.fd
		if descriptor then socket_event_loop.watch_descriptor(descriptor, nil) end
		if socket then socket:close() end
		if connect_to_player_again then schedule(connect_to_player_again, now_ms() + RECONNECT_MS) end
	end

	local function send_prepared_key_sounds(prepared_key_sounds)
		--: is(prepared_key_sounds, PreparedKeySounds)
		--: returns()
		local socket = player_socket
		if not socket then return end
		for _, part in ipairs(message.encode_prepared_key_sounds_message(prepared_key_sounds)) do
			if not socket:send(part) then return disconnect_from_player() end
		end
	end

	local function watch_pack_folder(pack_folder_path)
		--: is(pack_folder_path, String)
		--: returns()
		if pack_folder_path == watched_pack_folder_path and stop_watching_pack then return end
		if stop_watching_pack then stop_watching_pack() end
		watched_pack_folder_path = pack_folder_path
		stop_watching_pack = pack_folder_path ~= "" and file_watcher.watch_file(pack_folder_path, function() prepare_key_sounds_soon() end) or nil
	end

	local function finish_preparation(prepared_key_sounds)
		--: is(prepared_key_sounds, PreparedKeySounds)
		--: returns()
		is_preparing = false
		if has_changed then
			has_changed = false
			return prepare_key_sounds_soon()
		end
		send_prepared_key_sounds(prepared_key_sounds)
	end

	prepare_and_send_key_sounds = function()
		--: returns()
		if not player_socket then return end
		if is_preparing then
			has_changed = true
			return
		end
		local settings_text, read_error = read_allowed_file(settings_path, 2 ^ 20)
		-- Without a settings file, everything has its default, which is off. With one that can't be read, what was sent before stays.
		if not settings_text then
			if read_error ~= last_settings_error then log(read_error or "can't read the settings") end
			last_settings_error = read_error or ""
			watch_pack_folder("")
			return send_prepared_key_sounds(message.disabled_key_sounds())
		end
		local settings, faults = own_settings.read_settings_from_text(settings_text)
		for _, fault in ipairs(faults) do log(fault) end
		if not settings then return end
		last_settings_error = ""
		local key_sounds = settings.key_sounds
		local pack_folder_path = key_sounds.key_sound_pack_folder.value:gsub("^~/", function() return home_folder_path .. "/" end)
		if not key_sounds.play_key_sounds_in_all_apps.value or pack_folder_path == "" then
			watch_pack_folder("")
			return send_prepared_key_sounds(message.disabled_key_sounds())
		end
		watch_pack_folder(pack_folder_path)
		is_preparing = true
		key_sound_preparation.prepare_key_sounds({ decoding_tools = { sound_decoder = { open_sound_file = open_sound_file, allocate_floats = memory.Floats },
			read_pack_file = function(path_names, on_read)
				local content, content_error = read_allowed_file(pack_folder_path .. "/" .. table.concat(path_names, "/"), decoded_sounds.MAX_FILE_BYTES)
				local result = content and results.success(content) or results.failed(content_error or "can't be read")
				schedule(function() on_read(result) end, now_ms())
			end,
			start_timer = function(delay_ms, on_timeout)
				local function run() on_timeout() end
				schedule(run, now_ms() + delay_ms)
				return function() schedule(run, nil) end
			end } }, { key_sound_volume_percent = key_sounds.key_sound_volume_percent.value, is_every_key_sound_random = key_sounds.play_random_key_sounds.value }, function(prepared_key_sounds, problems)
			for _, problem in ipairs(problems) do log(problem) end
			finish_preparation(prepared_key_sounds)
		end)
	end

	connect_to_player = function()
		--: returns()
		local socket = socket_event_loop.connect_to_path(arguments.prepared_sounds_socket_path)
		local descriptor = socket and socket.fd
		if not socket or not descriptor then return disconnect_from_player() end
		player_socket = socket
		-- The player sends nothing, so this is the connection's end.
		socket_event_loop.watch_descriptor(descriptor, function()
			local received = socket:receive(1, 0)
			if not received then disconnect_from_player() end
		end)
		prepare_key_sounds_soon()
	end

	local settings_folder_path = settings_path:match("^(.+)/[^/]+$") or "/"
	local is_watching_settings, watch_error = file_watcher.watch_file(settings_folder_path, function(_, name)
		if settings_path == settings_folder_path .. "/" .. name then prepare_key_sounds_soon() end
	end)
	if not is_watching_settings then log("changes of the settings won't be noticed until a restart: " .. (watch_error or "")) end
	local first_connect_to_player = connect_to_player
	if first_connect_to_player then schedule(first_connect_to_player, now_ms()) end
	while true do socket_event_loop.wait_for_events(-1) end
	return true
end
