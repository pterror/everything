-- Connects to the running desktop, for what Wayland doesn't offer to programs, such as the positions of windows: Hyprland, sway, KWin, and
-- GNOME with the app's extension.
local connections = require("linux.connections")
local desktop_script_positions = require("wayland.desktop_script_positions")
local desktop_window_positions = require("window.desktop_window_positions")
local file_system = require("files.file_system")
local gnome_desktop = require("linux.gnome_desktop")
local hyprland_ipc = require("wayland.hyprland_ipc")
local kwin_desktop = require("linux.kwin_desktop")
local libc = require("c.libc")
local memories = require("bind.memory")
local other_windows = require("wayland.other_windows")
local services = require("dbus.service")
local socket_event_loops = require("linux.socket_event_loop")
local streams = require("net.streams")
local sway = require("wayland.sway")
local window_positions = require("wayland.window_positions")
--: local window_hiding_by_minimizing = require("wayland.window_hiding_by_minimizing")
local wire_format = require("wayland.wire_format")

-- connect_to_session_bus: Returns a new connection each time. desktop_scripts_path: data, with the scripts that run in desktops.
--: DesktopDependencies = {
--:   c = libc.Library,
--:   memory = memories.Memory,
--:   socket_event_loop = socket_event_loops.SocketEventLoop,
--:   getenv = Function({ String }, { Optional(String) }),
--:   files = file_system.FileSystem,
--:   is_process_alive = Function({ Number }, { Boolean }),
--:   now_ms = Function({}, { Number }),
--:   connect_to_session_bus = Function({}, { services.Bus }),
--:   desktop_scripts_path = String,
--:   log = Function({ String }, {}),
--:   window_hiding_by_minimizing = window_hiding_by_minimizing.WindowHidingByMinimizing,
--: }
--: is_data_type(DesktopDependencies)
-- get_hyprland(has_restarted): Returns nil if another desktop is running. has_restarted: Whether the compositor has restarted, so the
--   environment variable names the previous instance.
-- get_other_desktop(): Returns the desktop if it's another supported one, or nil.
-- get_desktop_window_service, set_windows_hidden, list_desktop_windows: As in computer.platform_interface.
--: Desktops = {
--:   get_hyprland = Function({ Boolean }, { Optional(hyprland_ipc.HyprlandClient) }),
--:   get_other_desktop = Function({}, { Optional(window_positions.DesktopAdapter) }),
--:   get_desktop_window_service = Function({}, { Optional(desktop_window_positions.DesktopWindowService) }),
--:   set_windows_hidden = Function({ Boolean, Function({ Boolean, Optional(String) }, {}) }, {}),
--:   list_desktop_windows = Function({ Function({ Optional(List(other_windows.WindowIdentity)) }, {}) }, {}),
--: }

local MAX_RESPONSE_BYTES = 4 * 1024 * 1024
-- sway-ipc(7).
local SWAY_MAGIC, SWAY_HEADER_BYTES, SWAY_GET_TREE = "i3-ipc", 14, 4

-- Events of Hyprland that don't change the positions of windows.
local HYPRLAND_EVENTS_WITHOUT_WINDOW_CHANGES = { windowtitle = true, windowtitlev2 = true, activelayout = true, submap = true, urgent = true, bell = true, screencast = true, openlayer = true, closelayer = true, configreloaded = true } --: is(HYPRLAND_EVENTS_WITHOUT_WINDOW_CHANGES, Set(String))

local M = {}

function M.connect_to_desktops(dependencies)
	--: is(dependencies, DesktopDependencies)
	--: returns(Desktops)
	local c, socket_event_loop, getenv, files = dependencies.c, dependencies.socket_event_loop, dependencies.getenv, dependencies.files
	local create_connection = connections.create_connection_factory(c, dependencies.memory, socket_event_loop)

	local function connect(socket_path)
		--: is(socket_path, String)
		--: returns(Optional(streams.Stream))
		local socket = socket_event_loop.connect_to_path(socket_path)
		local fd = socket and socket.fd
		if not fd then return nil end
		c.fcntl_F_SETFL(fd, c.O_NONBLOCK)
		return create_connection(fd)
	end

	local runtime_folder_path = getenv("XDG_RUNTIME_DIR")
	-- Returns the signature of the running Hyprland with the socket in WAYLAND_DISPLAY, or nil. Its hyprland.lock contains its process ID
	-- and the name of its Wayland socket (Compositor.cpp, createLockFile).
	local function find_hyprland_signature()
		--: returns(Optional(String))
		local wayland_display = getenv("WAYLAND_DISPLAY")
		if not runtime_folder_path or not wayland_display then return nil end
		local newest_start_time, newest_signature = -1, nil --: is(newest_signature, Optional(String))
		for _, entry in ipairs(files.list_directory(runtime_folder_path .. "/hypr") or {}) do
			local process_id_digits, socket_name = (files.read_file(runtime_folder_path .. "/hypr/" .. entry.name .. "/hyprland.lock") or ""):match("^(%d+)\n([^\n]+)")
			-- The signature is {commit}_{start time in s}_{random number}. After a crash, the file remains and another process can get the
			-- ID.
			local process_id, start_time = tonumber(process_id_digits), tonumber((entry.name:match("_(%d+)_%d+$"))) or 0
			if process_id and socket_name == wayland_display:match("[^/]*$") and dependencies.is_process_alive(process_id) and start_time > newest_start_time then newest_start_time, newest_signature = start_time, entry.name end
		end
		return newest_signature
	end

	local hyprland_signature = getenv("HYPRLAND_INSTANCE_SIGNATURE") --: is(hyprland_signature, Optional(String))
	-- The event socket of Hyprland sends a line "name>>data" for each event while it's connected (wiki.hypr.land, IPC). Moving and resizing
	-- windows aren't events (0.57).
	local hyprland_event_link, window_change_callbacks = nil, {} --: is(hyprland_event_link, Optional(streams.Link)); is(window_change_callbacks, List(Function({}, {})))
	local function connect_to_hyprland_events()
		--: returns()
		if hyprland_event_link or #window_change_callbacks == 0 or not hyprland_signature or not runtime_folder_path then return end
		local stream = connect(runtime_folder_path .. "/hypr/" .. hyprland_signature .. "/.socket2.sock")
		if not stream then return end
		hyprland_event_link = streams.create_link(stream, { on_data = function(data)
			--: is(data, String)
			local has_window_event = false
			for event_name in data:gmatch("(%w+)>>[^\n]*") do has_window_event = has_window_event or not HYPRLAND_EVENTS_WITHOUT_WINDOW_CHANGES[event_name] end
			if has_window_event then for _, callback in ipairs(window_change_callbacks) do callback() end end
		end, on_ended = function() hyprland_event_link = nil end })
	end
	local function send_hyprland_request(request, callback)
		--: is(request, String); is(callback, Function({ Optional(String) }, {}))
		local stream = hyprland_signature and runtime_folder_path and connect(runtime_folder_path .. "/hypr/" .. hyprland_signature .. "/.socket.sock")
		if not stream then return callback(nil) end
		local chunks, received_byte_count = {}, 0 --: is(chunks, List(String))
		-- Written immediately, because Hyprland is blocked from accepting the connection until it gets the request, for up to 5 s (0.49).
		if stream:write(request) ~= #request then
			stream:close()
			return callback(nil)
		end
		streams.create_link(stream, { on_data = function(data)
			received_byte_count = received_byte_count + #data
			if received_byte_count < MAX_RESPONSE_BYTES then chunks[#chunks + 1] = data end
		end, on_ended = function() callback(received_byte_count < MAX_RESPONSE_BYTES and received_byte_count > 0 and table.concat(chunks) or nil) end })
	end
	--: is(send_hyprland_request, hyprland_ipc.HyprlandRequestFunction)
	local hyprland = runtime_folder_path and hyprland_ipc.create_hyprland_client({ process_id = c.getpid(), log = dependencies.log, send_request = send_hyprland_request, subscribe_to_window_changes = function(callback)
		--: is(callback, Function({}, {}))
		window_change_callbacks[#window_change_callbacks + 1] = callback
		connect_to_hyprland_events()
	end }) or nil

	-- Each message has a connection of its own. Its header is SWAY_MAGIC, the length and the message type, as 32-bit numbers.
	local sway_socket_path = getenv("SWAYSOCK") --: is(sway_socket_path, Optional(String))
	local function send_sway_request(message_type, payload, callback)
		--: is(message_type, Number); is(payload, String); is(callback, Function({ Optional(String) }, {}))
		local stream = sway_socket_path and connect(sway_socket_path)
		if not stream then return callback(nil) end
		local message = SWAY_MAGIC .. wire_format.u32(#payload) .. wire_format.u32(message_type) .. payload
		if stream:write(message) ~= #message then
			stream:close()
			return callback(nil)
		end
		local chunks, received_byte_count, payload_byte_count, link = {}, 0, nil, nil --: is(chunks, List(String)); is(payload_byte_count, Optional(Number)); is(link, Optional(streams.Link))
		local function finish(response)
			--: is(response, Optional(String))
			--: returns()
			local own_link = link
			if own_link then own_link:close() end
			callback(response)
		end
		link = streams.create_link(stream, { on_data = function(data)
			chunks[#chunks + 1] = data
			received_byte_count = received_byte_count + #data
			if not payload_byte_count and received_byte_count >= SWAY_HEADER_BYTES then
				local received_bytes = table.concat(chunks)
				chunks, payload_byte_count = { received_bytes }, wire_format.read_u32(received_bytes, #SWAY_MAGIC)
			end
			local known_byte_count = payload_byte_count
			if not known_byte_count then return end
			if known_byte_count > MAX_RESPONSE_BYTES then return finish(nil) end
			if received_byte_count >= SWAY_HEADER_BYTES + known_byte_count then finish(table.concat(chunks):sub(SWAY_HEADER_BYTES + 1, SWAY_HEADER_BYTES + known_byte_count)) end
		end, on_ended = function() callback(nil) end })
	end
	--: is(send_sway_request, sway.SwayRequestFunction)
	local other_desktop = sway_socket_path and sway.create_desktop_adapter({ process_id = c.getpid(), log = dependencies.log, send_request = send_sway_request }) or nil

	-- Only for sway, because users of this service send up to 60 requests per second. That's too much for KWin, where each request is a
	-- script, and untested on GNOME.
	local sway_window_service = other_desktop and window_positions.create_desktop_window_service(other_desktop) or nil

	-- Names separated by colons (Desktop Entry Specification, OnlyShowIn).
	local desktop_names = ":" .. (getenv("XDG_CURRENT_DESKTOP") or "") .. ":"
	if not other_desktop and desktop_names:find(":KDE:", 1, true) and runtime_folder_path then
		local script, read_error = files.read_file(dependencies.desktop_scripts_path .. "/kwin/placing.js")
		if script then
			other_desktop = desktop_script_positions.create_desktop_adapter({ name = "KWin", can_report_focused_app = true, has_press_relative_pointer_positions = false, has_popups_above_pinned_windows = false, has_popups_above_all_windows = false, log = dependencies.log, send_request = kwin_desktop.create_kwin_script_request_function({ kwin_bus = dependencies.connect_to_session_bus(), script = script,
				files = files, script_folder_path = runtime_folder_path, process_id = c.getpid(), schedule = socket_event_loop.schedule, now_ms = dependencies.now_ms }) })
		else dependencies.log(read_error or "") end
	elseif not other_desktop and desktop_names:find(":GNOME:", 1, true) then
		other_desktop = desktop_script_positions.create_desktop_adapter({ name = "GNOME", can_report_focused_app = false, has_press_relative_pointer_positions = false, has_popups_above_pinned_windows = false, has_popups_above_all_windows = false, log = dependencies.log, send_request = gnome_desktop.create_gnome_script_request_function(dependencies.connect_to_session_bus()) })
	end

	return { get_hyprland = function(has_restarted)
		-- A new instance creates its lock file before it accepts Wayland connections.
		if has_restarted or not hyprland_signature then hyprland_signature = find_hyprland_signature() end
		connect_to_hyprland_events()
		return hyprland_signature and hyprland or nil
	end, get_other_desktop = function() return other_desktop end, list_desktop_windows = function(callback)
		if hyprland_signature and runtime_folder_path then return send_hyprland_request("j/clients", function(response) callback(response and other_windows.parse_hyprland_clients(response) or nil) end) end
		if sway_socket_path then return send_sway_request(SWAY_GET_TREE, "", function(response) callback(response and other_windows.parse_sway_tree(response) or nil) end) end
		callback(nil)
	end, get_desktop_window_service = function()
		if hyprland_signature and hyprland then return hyprland.desktop_window_service end
		return sway_window_service
	end, set_windows_hidden = function(is_hidden, callback)
		local set_hidden = hyprland_signature and hyprland and hyprland.desktop_window_service.set_windows_hidden or other_desktop and other_desktop.set_windows_hidden
		-- Compositors without a way of their own, such as labwc and COSMIC.
		if not set_hidden then return dependencies.window_hiding_by_minimizing.set_windows_hidden_by_minimizing(is_hidden, callback) end
		-- Without the extension, GNOME can't show a hidden window again.
		local unsupported_reason = other_desktop and other_desktop.name == "GNOME" and "needs the app's GNOME Shell extension" or nil
		set_hidden(is_hidden, function(has_succeeded) callback(has_succeeded, not has_succeeded and unsupported_reason or nil) end)
	end }
end

return M
