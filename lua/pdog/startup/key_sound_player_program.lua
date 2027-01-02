-- The one process that reads the keyboard for key sounds, and plays them itself (docs/key_sounds.md). A service of the system starts it as root; it becomes the person's user with the input group before it reads anything.
--
--   bin/pdog start=pdog.startup.key_sound_player_program --key-sounds-user=NAME --input-device=NAME... --prepared-sounds-socket=PATH [--prepared-sounds-sender-user=NAME] [--sound-server-socket=PATH]
--
--   --key-sounds-user: whose sound server plays. --input-device: the devices that it may read, by name; once for each. --prepared-sounds-socket: where it takes PreparedKeySounds (key_sounds.prepared_key_sounds_message), which is all
--   that it reads from any other program. Its folder becomes root's. --prepared-sounds-sender-user: the only user who may connect there; by default the key sounds user. Another one locks which sound a key plays.
--   --sound-server-socket: by default /run/user/UID/pulse/native.
--
-- It starts no other program: a child would have the input group and not be protected.
local dropping_root_privileges = require("linux.dropping_root_privileges")
local evdev_presses = require("linux.evdev_key_and_button_presses")
local files_only_root_can_change = require("linux.files_only_root_can_change")
local key_sound_playing = require("key_sounds.playing_prepared_key_sounds")
local listeners = require("linux.listeners")
local message = require("key_sounds.prepared_key_sounds_message")
local mixed_sound_output = require("audio_io.mixed_sound_output")
local processes = require("linux.processes")
local pulse_playback_device = require("audio_io.pulse_playback_device")
local socket_event_loop_implementation = require("pdog.startup.socket_event_loop_implementation")
local watcher = require("linux.watcher")
local linux_files = require("linux.files")
--: local single_instance = require("pdog.startup.single_instance")
--: local socket_event_loops = require("linux.socket_event_loop")

--: local Outside = single_instance.Outside

--: local PreparedKeySounds = message.PreparedKeySounds
--: KeySoundPlayerArguments = { key_sounds_user_name = String, prepared_sounds_sender_user_name = String, readable_input_device_names = List(String), listening_socket_path = String, sound_server_socket_path = Optional(String) }

--: local connections = require("linux.connections")
local USAGE = "start=pdog.startup.key_sound_player_program --key-sounds-user=NAME --input-device=NAME... --prepared-sounds-socket=PATH [--prepared-sounds-sender-user=NAME] [--sound-server-socket=PATH]\n"
-- How long a sound that starts while another plays can be queued, as in the script that this replaces.
local MAX_SOUND_DELAY_MS = 15
local MAX_SENDER_CONNECTIONS, RECEIVE_BYTES = 4, 65536
local ROOT_ONLY_DIRECTORY_MODE, TRAVERSABLE_DIRECTORY_MODE, OWNER_ONLY_SOCKET_MODE = 448, 493, 384 -- 0700, 0755, 0600

local function parse_arguments(command_line_arguments)
	--: is(command_line_arguments, List(String))
	--: returns(Optional(KeySoundPlayerArguments), Optional(String))
	local values, device_names = {}, {} --: is(values, Map(String, String)); is(device_names, List(String))
	local KNOWN_OPTIONS = { ["key-sounds-user"] = true, ["input-device"] = true, ["prepared-sounds-socket"] = true, ["prepared-sounds-sender-user"] = true, ["sound-server-socket"] = true } --: is(KNOWN_OPTIONS, Map(String, Boolean))
	for _, argument in ipairs(command_line_arguments) do
		local option_name, value = argument:match("^%-%-([%a-]+)=(.+)$")
		if not option_name or not value or not KNOWN_OPTIONS[option_name] then return nil, "unknown argument: " .. argument end
		if option_name == "input-device" then device_names[#device_names + 1] = value else values[option_name] = value end
	end
	local user_name, socket_path = values["key-sounds-user"], values["prepared-sounds-socket"]
	if not user_name or not socket_path or #device_names == 0 then return nil, "--key-sounds-user, --input-device and --prepared-sounds-socket are needed" end
	if not socket_path:find("^/.+/[^/]+$") then return nil, "--prepared-sounds-socket needs an absolute path in a folder of its own" end
	local arguments = { key_sounds_user_name = user_name, prepared_sounds_sender_user_name = values["prepared-sounds-sender-user"] or user_name, readable_input_device_names = device_names, listening_socket_path = socket_path, sound_server_socket_path = values["sound-server-socket"] } --: is(arguments, KeySoundPlayerArguments)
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
	local computer = outside.few(require("pdog.startup.process_names").name("pdog/startup/key_sound_player_program"))
	local c, memory = computer.c, computer.memory
	if not c.prctl_PR_SET_DUMPABLE(0) then
		log("can't protect this process from other programs")
		return false
	end
	if c.getuid() ~= 0 then
		log("start it as root, as the system service does: a process that was started as the user can be attached to while it starts")
		return false
	end
	local passwd_text, group_text = outside.read_file("/etc/passwd") or "", outside.read_file("/etc/group") or ""
	local key_sounds_user = dropping_root_privileges.find_user_account(passwd_text, arguments.key_sounds_user_name)
	local sender_user = dropping_root_privileges.find_user_account(passwd_text, arguments.prepared_sounds_sender_user_name)
	local input_group_id = dropping_root_privileges.find_group_id(group_text, "input")
	if not key_sounds_user or not sender_user or not input_group_id then
		log("/etc/passwd or /etc/group lacks " .. (not key_sounds_user and "the user " .. arguments.key_sounds_user_name or not sender_user and "the user " .. arguments.prepared_sounds_sender_user_name or "the group input"))
		return false
	end

	local socket_path = arguments.listening_socket_path
	local socket_folder_path = socket_path:match("^(.+)/[^/]+$") or "/"
	-- Code that others can change would hand them the keyboard. This only catches a mistake in the service: code that was changed on purpose wouldn't check.
	local why_code_is_unsafe = files_only_root_can_change.find_why_others_can_change(c, memory, outside.root:sub(1, 1) == "/" and outside.root .. "/lua" or outside.root)
	local why_folder_is_unsafe = files_only_root_can_change.find_why_others_can_change(c, memory, socket_folder_path)
	if why_code_is_unsafe or why_folder_is_unsafe then
		log("not starting: " .. (why_code_is_unsafe or why_folder_is_unsafe or ""))
		return false
	end

	local socket_event_loop = socket_event_loop_implementation.create_socket_event_loop(c, memory, log)
	local now_ms = processes.create_process_functions(c).now_ms

	-- Messages ------------------------------------------------------------

	local prepared_key_sound_playing = nil --: is(prepared_key_sound_playing, Optional(key_sound_playing.KeySoundPlaying))
	local sender_connections = {} --: is(sender_connections, List(connections.SocketConnection))
	-- The sender of the sounds that are in use. Without it, nobody could switch them off, so its end does.
	local connection_of_sounds_in_use = nil --: is(connection_of_sounds_in_use, Optional(connections.SocketConnection))
	local function close_sender_connection(closed_connection)
		--: is(closed_connection, connections.SocketConnection)
		--: returns()
		for index, connection in ipairs(sender_connections) do
			if connection == closed_connection then
				table.remove(sender_connections, index)
				break
			end
		end
		closed_connection:watch(nil)
		closed_connection:close()
		local current_playing = prepared_key_sound_playing
		if closed_connection == connection_of_sounds_in_use and current_playing then
			connection_of_sounds_in_use = nil
			current_playing.use_prepared_key_sounds(message.disabled_key_sounds())
		end
	end
	local function accept_sender_connection(connection)
		--: is(connection, connections.SocketConnection)
		--: returns()
		local oldest_connection = sender_connections[1]
		if #sender_connections >= MAX_SENDER_CONNECTIONS and oldest_connection then close_sender_connection(oldest_connection) end
		sender_connections[#sender_connections + 1] = connection
		local receive_message_bytes = message.create_prepared_key_sounds_receiver(memory)
		connection:watch(function()
			local received_bytes = connection:read(RECEIVE_BYTES)
			if not received_bytes then return close_sender_connection(connection) end
			local completed, message_error = receive_message_bytes(received_bytes)
			if not completed then
				log("ignoring a sender of key sounds: " .. (message_error or ""))
				return close_sender_connection(connection)
			end
			local newest, current_playing = completed[#completed], prepared_key_sound_playing
			if newest and current_playing then
				connection_of_sounds_in_use = connection
				current_playing.use_prepared_key_sounds(newest)
			end
		end)
	end

	-- Nobody can connect before the socket has its owner: the folder is closed until then.
	local is_folder_closed = c.chmod(socket_folder_path, ROOT_ONLY_DIRECTORY_MODE)
	local listener, listen_error = listeners.create_listen_function(c, memory, socket_event_loop, log)(0, accept_sender_connection, socket_path)
	if not is_folder_closed or not listener or not c.chmod(socket_path, OWNER_ONLY_SOCKET_MODE) or not c.lchown(socket_path, sender_user.account_user_id, sender_user.primary_group_id) or not c.chmod(socket_folder_path, TRAVERSABLE_DIRECTORY_MODE) then
		log("can't listen on " .. socket_path .. ": " .. (listen_error or "its permissions can't be set"))
		return false
	end

	local is_dropped, drop_error = dropping_root_privileges.drop_root_privileges(c, memory, key_sounds_user, { input_group_id })
	if not is_dropped or not c.prctl_PR_SET_DUMPABLE(0) then
		log("not starting, as the process can't become " .. arguments.key_sounds_user_name .. ": " .. (drop_error or "prctl failed"))
		return false
	end

	-- From here on it can read the chosen devices.

	local file_watcher = watcher.create_watcher({ c = c, memory = memory, socket_event_loop = socket_event_loop })
	local press_source = evdev_presses.create_evdev_key_and_button_press_source({ c = c, memory = memory, socket_event_loop = socket_event_loop,
		read_input_device_list = function() return (outside.read_file("/proc/bus/input/devices")) end, input_device_folder_path = "/dev/input",
		watch_input_device_folder = function(on_change)
			return file_watcher.watch_file("/dev/input", function(event_name)
				if event_name == "made" or event_name == "named" or event_name == "came" or event_name == "lost" then on_change() end
			end)
		end, chosen_input_device_names = arguments.readable_input_device_names, log_input_device_problem = log })

	local sound_server_socket_path = arguments.sound_server_socket_path or ("/run/user/%d/pulse/native"):format(key_sounds_user.account_user_id)
	local file_functions = linux_files(c, memory)
	prepared_key_sound_playing = key_sound_playing.create_prepared_key_sound_playing({ key_press_source = press_source,
		pick_random_number = function(count)
			local first_byte, second_byte, third_byte = file_functions.random(3):byte(1, 3)
			return 1 + ((first_byte or 0) + 256 * (second_byte or 0) + 65536 * (third_byte or 0)) % count
		end,
		create_key_sound_output = function(sample_rate, channel_count)
			local function connect_to_sound_server()
				--: returns(Optional(socket_event_loops.Socket), Optional(String))
				local socket, connect_error = socket_event_loop.connect_to_path_without_waiting(sound_server_socket_path)
				local descriptor = socket and socket.fd
				-- audio_io.pulse_playback_device says why.
				if descriptor then c.setsockopt_SO_PASSCRED(descriptor, c.SOL_SOCKET, memory.view("\1\0\0\0")) end
				return socket, connect_error
			end
			local playback_device = pulse_playback_device.create_pulse_playback_device({ stream_samples_per_second = sample_rate, sound_server_access = { connect = connect_to_sound_server, read_cookie = function() return nil end,
				watch = socket_event_loop.watch_descriptor, schedule = socket_event_loop.schedule, now_ms = now_ms, memory = memory, log = log, app_name = "Key sounds", app_id = "pdog" } })
			local output = mixed_sound_output({ playback_device = playback_device, event_loop = { now_ms = now_ms, schedule = socket_event_loop.schedule }, memory = memory, log = log, channels = channel_count, max_delay_ms = MAX_SOUND_DELAY_MS, keeps_idle_stream = true })
			return { played_through = output, close_sound_output = function() output:close() end }
		end })

	while true do socket_event_loop.wait_for_events(-1) end
	return true
end
