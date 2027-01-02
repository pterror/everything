-- Implements computer.platform_interface on Linux. This is the only place that creates the parts that use the system, and passes them to
-- the code that needs them.
local platform_interface = require("computer.platform_interface")
local local_ip_addresses = require("linux.local_ip_addresses")
local resource_availability = require("linux.resource_availability")
local gpu_process = require("linux.gpu_process")
local gpu_image_sharing = require("linux.gpu_image_sharing")
--: local card_drawer = require("model_3d.card_drawer")
local gpu_list = require("gpu.gpu_list")
local c_harfbuzz = require("c.harfbuzz")
local c_sqlite = require("c.sqlite")
local compose_files = require("input.compose_files")
local linux_clipboards = require("linux.clipboards")
local linux_worker_process = require("linux.worker_process")
local pixel_images = require("draw.pixel_image")
local worker_process = require("worker_process")
local linux_connections = require("linux.connections")
local linux_desktops = require("linux.desktops")
local streams = require("net.streams")
local c_tls = require("c.tls")
local cursor_theme = require("wayland.cursor_theme")
local databases = require("linux.databases")
local polled_connection = require("dbus.polled_connection")
local dbus_bus_constructors = require("dbus.dbus_bus_constructor")
local disk_folder = require("folders.disk_folder")
local watcher = require("linux.watcher")
local dbus_services = require("dbus.service")
local dbus_value = require("dbus.variant_values")
local descriptors = require("linux.descriptors")
local linux_files = require("linux.files")
local ffmpeg_media = require("linux.ffmpeg_media")
local image_encoder = require("image.image_encoder")
local video_player = require("video.video_player")
local linux_fonts = require("linux.fonts")
local idle_garbage_collection = require("computer.idle_garbage_collection")
local glyphs = require("text.glyphs")
local http = require("net.http")
local ibus_address = require("input.ibus_address")
local inflate = require("inflate")
local input_method = require("input.dbus_input_method")
local keyboard = require("input.keyboard")
local languages = require("writing.languages")
local libc = require("c.libc")
local listeners = require("linux.listeners")
local sandboxed_process = require("sandboxed_process.process")
local linux_sandboxed_process = require("linux.sandboxed_process")
local memories = require("bind.memory")
local linux_network = require("linux.network")
local single_instance = require("linux.single_instance")
local glyph_rasterizer = require("text.glyph_rasterizer")
local color_glyphs = require("text.color_glyphs")
local file_system = require("files.file_system")
local app_folders = require("files.app_folders")
local linux_app_folders = require("linux.app_folders")
local save_queue = require("files.save_queue")
local path = require("path")
local png_decoder = require("draw.png_decoder")
local processes = require("linux.processes")
local web_server = require("web.server")
local socket_event_loops = require("linux.socket_event_loop")
local object_store = require("object_store.open_store")
local search_indexes = require("search.indexes")
local file_system_info = require("linux.file_system_info")
local pulse_sound_output = require("audio_io.pulse_sound_output")
local thumbnails = require("image.thumbnails")
local termination_signals = require("linux.termination_signals")
local trash = require("linux.trash")
local time_zones = require("times.time_zones")
local desktop_color_scheme = require("ui.desktop_color_scheme")
local desktop_keyboard_focus_mode = require("ui.desktop_keyboard_focus_mode")
local portal_global_shortcuts = require("keys.portal_global_shortcuts")
local result_types = require("results")
local desktop_reduced_motion = require("ui.desktop_reduced_motion")
local folder = require("folders.folder")
local window_role = require("window.window_role")
local window_hiding_by_minimizing = require("wayland.window_hiding_by_minimizing")
local toplevel_tag_pinning = require("wayland.toplevel_tag_pinning")
local tree_sitter_highlighter = require("writing.tree_sitter_highlighter")
local reconnecting_window = require("wayland.reconnecting_window")
local wayland_connection = require("wayland.connection")
local window = require("wayland.window")
local windows = require("window.window")
--: local pixel_row_blenders = require("draw.pixel_row_blender")
--: local x11_desktops = require("linux.x11_desktop")
--: local x11_pointer_cursors = require("x11.pointer_cursor")
--: local x11_server_connectors = require("linux.x11_server_connector")
--: local x11_window = require("x11.window")

-- Several screens of text at high density.
local MAX_GLYPH_CACHE_BYTES = 32 * 1024 * 1024
-- How long an input method bus may take to respond, during which the window is blocked.
local BUS_RESPONSE_TIMEOUT_MS = 250

-- sqlite_library: nil if the program opens no databases. index_keeping: maintenance_script_path of search.indexes. root: The folder that
--   contains native/ and data/. app_id: For the compositor, input methods and the sound server. mixer_name: How volume controls display the
--   program. nil: app_id. name: Of the program's own folders. nil: none, so the list of the system's fonts isn't cached.
-- DRAWS_ON in the environment is a value for select_gpu of linux.gpu_process, and has priority over gpu_selector.
--: LinuxSystemOptions = {
--:   collector = idle_garbage_collection.LuaCollector,
--:   index_keeping = Optional(String),
--:   c = libc.Library,
--:   harfbuzz_library = c_harfbuzz.Library,
--:   sqlite_library = Optional(c_sqlite.Library),
--:   tls_library = Optional(c_tls.Library),
--:   memory = memories.Memory,
--:   pixel_row_blender = pixel_row_blenders.PixelRowBlender,
--:   map_shared_memory = descriptors.MapSharedMemory,
--:   architecture = String,
--:   getenv = Function({ String }, { Optional(String) }),
--:   root = String,
--:   app_id = String,
--:   mixer_name = Optional(String),
--:   name = Optional(String),
--:   log = Function({ String }, {}),
--:   create_dbus_bus = Function({ dbus_bus_constructors.DbusConnectionDependencies }, { dbus_services.Bus }),
--:   create_polled_dbus_connector = Function({ polled_connection.PolledConnectionOptions }, { polled_connection.PolledConnector }),
--:   create_shared_gpu_image_pool = Function({ gpu_image_sharing.GpuImageExporter, gpu_image_sharing.GpuImageImporter }, { card_drawer.SharedGpuImagePool }),
--:   create_wayland_gpu_image_buffers = window.CreateWaylandGpuImageBuffers,
--:   create_x11_desktop = Function({ x11_window.X11WindowDependencies, x11_server_connectors.X11ServerConnector }, { x11_desktops.X11Desktop }),
--:   create_socket_event_loop = Function({ libc.Library, memories.Memory, Function({ String }, {}) }, { socket_event_loops.SocketEventLoop }),
--:   create_image_encoder = Function({ file_system.FileSystem, memories.Memory, String, Function({ sandboxed_process.SandboxedProcessOptions }, { Optional(sandboxed_process.SandboxedProcess), Optional(String) }), String, Optional(String) }, { image_encoder.ImageEncoder }),
--: }
--: extends(LinuxSystemOptions, polled_connection.PolledDbusConnectorConstructorDependency); extends(LinuxSystemOptions, socket_event_loops.SocketEventLoopConstructorDependency)
--: extends(LinuxSystemOptions, dbus_bus_constructors.DbusBusConstructorDependency)
--: extends(LinuxSystemOptions, pixel_row_blenders.PixelRowBlenderHolder)
--: extends(LinuxSystemOptions, image_encoder.ImageEncoderConstructorDependency)
--: extends(linux_connections.SocketConnection, web_server.Connection)
--: extends(listeners.SocketListener, web_server.Listener)
--: extends(inflate.Decoder, http.ContentDecoder)

-- Outside of create_computer, because a function of LuaJIT can use at most 60 variables of outer functions.
local function create_watched_disk_folders(watcher_dependencies, start_worker_process, now_ms, is_low_priority, on_entry_found)
	--: is(watcher_dependencies, watcher.WatcherDependencies); is(start_worker_process, worker_process.StartWorkerProcess); is(now_ms, Function({}, { Number })); is(is_low_priority, Optional(Boolean)); is(on_entry_found, Optional(Function({ String, file_system.FileStatus }, {})))
	--: returns(disk_folder.DiskFolders)
	local file_watcher = watcher.create_watcher(watcher_dependencies)
	local disk_folders = disk_folder({ start_worker_process = start_worker_process, schedule = watcher_dependencies.socket_event_loop.schedule, now_ms = now_ms, watch_folder = file_watcher.watch_file, is_low_priority = is_low_priority, on_entry_found = on_entry_found })
	return { get_folder = disk_folders.get_folder, copy_entry = disk_folders.copy_entry, move_entry_by_copying = disk_folders.move_entry_by_copying, read_compact_listing = disk_folders.read_compact_listing, move_entries = disk_folders.move_entries, read_folder_summary = disk_folders.read_folder_summary, measure_disk_usage = disk_folders.measure_disk_usage, close = function()
		disk_folders.close()
		file_watcher.close()
	end }
end

local M = {}

function M.create_computer(options)
	--: is(options, LinuxSystemOptions)
	--: returns(platform_interface.Computer)
	local log, memory = options.log, options.memory
	local process_functions, file_functions = processes.create_process_functions(options.c), linux_files(options.c, memory)
	local socket_event_loop = options.create_socket_event_loop(options.c, memory, log)
	local descriptor_functions = descriptors.create_descriptor_functions(options.c, memory, socket_event_loop.watch_descriptor, options.map_shared_memory)
	local decompressor = inflate(memory)
	local png_reader = png_decoder(memory, decompressor)
	local rasterizer = glyph_rasterizer(memory)
	local glyph_cache = glyphs(rasterizer, color_glyphs(memory, rasterizer, png_reader), MAX_GLYPH_CACHE_BYTES, memory)

	local function get_nonempty_variable(name)
		local value = options.getenv(name)
		return value ~= "" and value or nil
	end
	-- Returns a getenv that raises an error for all other variables. allowed_names: Separated by spaces.
	local function create_variable_reader(allowed_names)
		--: is(allowed_names, String)
		--: returns(Function({ String }, { Optional(String) }))
		local is_allowed = {}
		for name in allowed_names:gmatch("%S+") do is_allowed[name] = true end
		return function(name)
			if not is_allowed[name] then error(name .. " isn't one of " .. allowed_names) end
			return options.getenv(name)
		end
	end
	local home_folder_path, own_name = get_nonempty_variable("HOME") or "/", options.name
	local own_app_folders, lock_directory = linux_app_folders(options.c, memory, file_functions, options.getenv, own_name)
	local get_base_folder_path, resolve_app_folder = own_app_folders.get_base_directory, own_app_folders.resolve_app_folder
	local function find_app_folder_path(folder_name)
		--: is(folder_name, app_folders.AppFolderKind)
		--: returns(Optional(String), Optional(String))
		local app_folder, error_message = resolve_app_folder(folder_name)
		return app_folder and app_folder.path, error_message
	end

	local function create_app_folder(folder_name)
		--: is(folder_name, app_folders.AppFolderKind)
		--: returns(Optional(String), Optional(String))
		local folder_path, find_error = find_app_folder_path(folder_name)
		if not folder_path then return nil, find_error end
		local is_created, create_error = file_functions.create_private_directories(folder_path)
		return is_created and folder_path or nil, create_error
	end

	local files = file_functions.get_file_system()

	-- tzset(3)
	local function read_time_zone_file()
		--: returns(Optional(String))
		local zone_name = (get_nonempty_variable("TZ") or ""):gsub("^:", "")
		local zone_path = zone_name == "" and "/etc/localtime" or path.is_absolute(zone_name) and zone_name or "/usr/share/zoneinfo/" .. zone_name
		return (file_functions.read_file(zone_path))
	end

	-- Of characters and of the language of the displayed text.
	local locale = get_nonempty_variable("LC_ALL") or get_nonempty_variable("LC_CTYPE") or get_nonempty_variable("LANG") or "C"

	local cache_folder_path = find_app_folder_path("cache")
	-- All variables that fontconfig uses.
	local font_variables = "FONTCONFIG_FILE FONTCONFIG_PATH HOME XDG_CONFIG_HOME XDG_DATA_HOME XDG_DATA_DIRS"
	local fonts = linux_fonts.open_system_fonts({ c = options.c, harfbuzz_library = options.harfbuzz_library, memory = memory, locale = locale, cache_file_path = cache_folder_path and path.join(cache_folder_path, "fonts") or nil, log = log,
		getenv = create_variable_reader(font_variables) })

	local random_bytes = file_functions.random
	local start_worker_process = linux_worker_process.create_worker_process_starter({ c = options.c, memory = memory, architecture = options.architecture, root = options.root, socket_event_loop = socket_event_loop, now_ms = process_functions.now_ms })

	local function read_file(file_path) return (file_functions.read_file(file_path)) end

	local input_bus_client = options.create_polled_dbus_connector({ connect_socket = function(address, is_abstract) if is_abstract then return socket_event_loop.connect_to_abstract_name(address) end return socket_event_loop.connect_to_path(address) end, watch_descriptor = function(fd, handler) socket_event_loop.watch_descriptor(fd, handler) end,
		user_id = process_functions.get_user_id(), now_ms = process_functions.now_ms, memory = memory })
	local function connect_input_bus(address)
		--: is(address, Optional(String))
		--: returns(Optional(polled_connection.PolledConnection))
		return address and (input_bus_client.open_connection(address, BUS_RESPONSE_TIMEOUT_MS))
	end
	local function connect_input_session_bus() return connect_input_bus(get_nonempty_variable("DBUS_SESSION_BUS_ADDRESS")) end

	local function connect_dbus(bus_name)
		--: is(bus_name, OneOf("session", "system"))
		--: returns(dbus_services.Bus)
		-- D-Bus Specification, "Well-known Message Bus Instances". The default address of the session bus is that of systemd
		-- (sd_bus_open_user.3).
		local runtime_folder_path = get_nonempty_variable("XDG_RUNTIME_DIR")
		local address = bus_name == "system" and (get_nonempty_variable("DBUS_SYSTEM_BUS_ADDRESS") or "unix:path=/run/dbus/system_bus_socket;unix:path=/var/run/dbus/system_bus_socket")
			or get_nonempty_variable("DBUS_SESSION_BUS_ADDRESS") or runtime_folder_path and "unix:path=" .. runtime_folder_path .. "/bus" or ""
		return options.create_dbus_bus({ dbus_server_address = address, dbus_socket_event_loop = socket_event_loop, get_dbus_clock_ms = process_functions.now_ms, dbus_user_id = process_functions.get_user_id(),
			close_dbus_descriptor = function(fd) options.c.close(fd) end, dbus_message_memory = memory, log_dbus_error = log })
	end

	-- The accessibility bus has an address of its own, which the session bus knows.
	local function connect_accessibility_bus()
		local address = get_nonempty_variable("AT_SPI_BUS_ADDRESS")
		local session_bus = not address and connect_input_session_bus()
		if session_bus then
			local has_reply = false
			session_bus:call_method("org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress", "", {}, function(reply)
				--: is(reply, polled_connection.IncomingReply)
				has_reply, address = true, reply.is_success and dbus_value.as_text(reply.body[1]) or nil
			end)
			session_bus:dispatch_until(function() return has_reply end, BUS_RESPONSE_TIMEOUT_MS)
			session_bus:close_polled_dbus_connection()
		end
		return connect_input_bus(address)
	end

	local function connect_to_pulse_server()
		--: returns(Optional(socket_event_loops.Socket), Optional(String))
		-- Server addresses separated by spaces, of which the first that accepts a connection is used. Each can begin with the "{id}" of the
		-- computer it's for (PulseAudio 17, src/pulse/context.c, try_next_connection, and src/pulsecore/parseaddr.c).
		local server_addresses = get_nonempty_variable("PULSE_SERVER")
		if server_addresses then
			local error_messages = {}
			for server_address in server_addresses:gmatch("%S+") do
				local socket_path = server_address:gsub("^{.-}", ""):gsub("^unix:", "")
				local connection, error_message = nil, "only socket files are supported, not " .. socket_path
				if path.is_absolute(socket_path) then connection, error_message = socket_event_loop.connect_to_path_without_waiting(socket_path) end
				if connection then return connection end
				error_messages[#error_messages + 1] = error_message
			end
			return nil, "PULSE_SERVER: " .. table.concat(error_messages, "; ")
		end
		local pulse_folder_path = get_nonempty_variable("PULSE_RUNTIME_PATH")
		local runtime_folder_path = get_nonempty_variable("XDG_RUNTIME_DIR")
		if not pulse_folder_path and runtime_folder_path then pulse_folder_path = path.join(runtime_folder_path, "pulse") end
		if not pulse_folder_path then return nil, "no sound server: XDG_RUNTIME_DIR isn't set" end
		return socket_event_loop.connect_to_path_without_waiting(path.join(pulse_folder_path, "native"))
	end

	-- PulseAudio may not know the user of a new connection yet. Then only the cookie allows access. The paths are from PulseAudio 17,
	-- src/pulse/client-conf.c, pa_client_conf_load_cookie.
	local function read_pulse_cookie()
		--: returns(Optional(String))
		local cookie_paths, config_folder_path, user_home_path = {}, get_nonempty_variable("XDG_CONFIG_HOME"), get_nonempty_variable("HOME")
		cookie_paths[#cookie_paths + 1] = get_nonempty_variable("PULSE_COOKIE")
		if not config_folder_path and user_home_path then config_folder_path = path.join(user_home_path, ".config") end
		if config_folder_path then cookie_paths[#cookie_paths + 1] = path.join(config_folder_path, "pulse/cookie") end
		if user_home_path then cookie_paths[#cookie_paths + 1] = path.join(user_home_path, ".pulse-cookie") end
		for _, cookie_path in ipairs(cookie_paths) do
			local cookie = file_functions.read_file(cookie_path)
			if cookie then return cookie end
		end
		return nil
	end

	-- PipeWire 1.6, src/modules/module-protocol-native/local-socket.c. PIPEWIRE_REMOTE is a path, or a name in the runtime directory, which
	-- is the first of these variables that is set.
	local function connect_to_pipewire()
		--: returns(Optional(socket_event_loops.Socket), Optional(String))
		local socket_path = get_nonempty_variable("PIPEWIRE_REMOTE") or "pipewire-0"
		if not path.is_absolute(socket_path) then
			local runtime_folder_path = get_nonempty_variable("PIPEWIRE_RUNTIME_DIR") or get_nonempty_variable("XDG_RUNTIME_DIR")
			if not runtime_folder_path then return nil, "no PipeWire server found: XDG_RUNTIME_DIR isn't set" end
			socket_path = path.join(runtime_folder_path, socket_path)
		end
		local connection = socket_event_loop.connect_to_path_without_waiting(socket_path)
		if not connection then return nil, "no PipeWire server found" end
		return connection
	end

	local function connect_to_compositor()
		--: returns(Optional(socket_event_loops.Socket), Optional(String))
		local socket_path = get_nonempty_variable("WAYLAND_DISPLAY")
		if not socket_path then return nil, "no Wayland compositor and no X server: neither WAYLAND_DISPLAY nor DISPLAY is set" end
		if not path.is_absolute(socket_path) then
			local runtime_folder_path = get_nonempty_variable("XDG_RUNTIME_DIR")
			if not runtime_folder_path then return nil, "no Wayland compositor: XDG_RUNTIME_DIR isn't set" end
			socket_path = path.join(runtime_folder_path, socket_path)
		end
		return socket_event_loop.connect_to_path(socket_path)
	end

	-- Returns whether the app's GNOME extension is running, which pins windows by their tag.
	local function is_pinning_extension_running()
		--: returns(Boolean)
		local session_bus, is_running, has_reply = connect_input_session_bus(), false, false
		if not session_bus then return false end
		local arguments = { dbus_value.text(toplevel_tag_pinning.BUS_NAME) } --: is(arguments, List(dbus_value.Value))
		session_bus:call_method("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner", "s", arguments, function(reply)
			--: is(reply, polled_connection.IncomingReply)
			has_reply, is_running = true, reply.is_success and dbus_value.as_flag(reply.body[1]) == true
		end)
		session_bus:dispatch_until(function() return has_reply end, BUS_RESPONSE_TIMEOUT_MS)
		session_bus:close_polled_dbus_connection()
		return is_running
	end

	-- A connection can outlive its window while the clipboard still has content from it.
	local open_connections = {} --: is(open_connections, List(wayland_connection.Connection))
	local function connect_to_wayland()
		--: returns(Optional(wayland_connection.Connection), Optional(String))
		local compositor_socket, connect_error = connect_to_compositor()
		if not compositor_socket then return nil, connect_error end
		local connection = wayland_connection(compositor_socket, descriptor_functions.close)
		-- A window serves its connection while it waits. This serves it while other windows wait, and after its window was closed.
		if compositor_socket.fd then socket_event_loop.watch_descriptor(compositor_socket.fd, function() connection:dispatch_while_kept_open() end) end
		for index = #open_connections, 1, -1 do
			local other_connection = open_connections[index]
			if other_connection and other_connection.disconnect_reason then table.remove(open_connections, index) end
		end
		open_connections[#open_connections + 1] = connection
		return connection
	end
	local window_hiding = window_hiding_by_minimizing.create_window_hiding_by_minimizing(connect_to_wayland, options.app_id, socket_event_loop.schedule, process_functions.now_ms)
	local desktops = linux_desktops.connect_to_desktops({ c = options.c, memory = memory, socket_event_loop = socket_event_loop, getenv = get_nonempty_variable, files = files, is_process_alive = process_functions.is_process_alive,
		now_ms = process_functions.now_ms, connect_to_session_bus = function() return connect_dbus("session") end, desktop_scripts_path = options.root .. "/data", log = log,
		window_hiding_by_minimizing = window_hiding })
	-- The value of popup_mode_selector.
	local popup_mode = "by_desktop"
	local function attaches_popups_to_window()
		--: returns(Boolean)
		local other_desktop = desktops.get_other_desktop()
		return popup_mode == "part_of_window" or popup_mode == "by_desktop" and other_desktop ~= nil and other_desktop.has_popups_above_all_windows
	end

	local keyboard_focus_mode_watch = desktop_keyboard_focus_mode.create_keyboard_focus_mode_watch(function()
		return connect_dbus("session").service("org.freedesktop.portal.Desktop")
	end)

	local function find_wayland_window_role_error(window_role_to_check)
		--: is(window_role_to_check, window_role.WindowRole)
		--: returns(Optional(String))
		local connection, connect_error = connect_to_compositor()
		if not connection then return connect_error or "no Wayland compositor" end
		return window.find_role_error(connection, descriptor_functions.close, is_pinning_extension_running, window_role_to_check)
	end

	-- Started with the first window.
	local gpu_override = options.getenv("DRAWS_ON")
	local window_gpu_process, on_gpu_unusable = nil, function(_, _) end
	--: is(window_gpu_process, Optional(gpu_process.GpuProcess)); is(on_gpu_unusable, Function({ String, Boolean }, {}))
	local function get_window_gpu_process()
		--: returns(gpu_process.GpuProcess)
		local existing_gpu_process = window_gpu_process
		if existing_gpu_process then return existing_gpu_process end
		local own_gpu_process = gpu_process.create_gpu_process({ c = options.c, memory = memory, architecture = options.architecture, root = options.root, socket_event_loop = socket_event_loop, now_ms = process_functions.now_ms, log = log, files = file_functions, pixel_row_blender = options.pixel_row_blender,
			getenv = options.getenv, on_unusable = function(error_message, has_drawn) on_gpu_unusable(error_message, has_drawn or gpu_override ~= nil) end, get_shader_cache_path = function()
				local cache_path = create_app_folder("cache")
				local shader_cache_path = cache_path and path.join(cache_path, "shaders")
				return shader_cache_path and file_functions.create_private_directories(shader_cache_path) and shader_cache_path or nil
			-- The first window is displayed by then. Switching to the graphics card records everything again, so switching during the start
			-- delayed the first frame by 30 ms.
			end, first_start_delay_ms = 1000 })
		window_gpu_process = own_gpu_process
		if gpu_override then own_gpu_process:select_gpu(gpu_override) end
		return own_gpu_process
	end


	local function is_serving_clipboard()
		--: returns(Boolean)
		local has_clipboard_content = false
		for index = #open_connections, 1, -1 do
			local connection = open_connections[index]
			if connection and connection.disconnect_reason then table.remove(open_connections, index) elseif connection and connection.owns_clipboard and connection.should_stay_connected then has_clipboard_content = true end
		end
		return has_clipboard_content
	end
	local compose_options = { locale_name = locale, read_file = read_file,
		get_environment_variable = create_variable_reader("XCOMPOSEFILE XLOCALEDIR XDG_DATA_DIRS XDG_CONFIG_HOME HOME"),
		decompress = function(compressed_data, max_bytes) return (decompressor.decompress(compressed_data, max_bytes)) end, bundled_locale_folder = options.root .. "/data/x11-locale" }
	--: is(compose_options, compose_files.ComposeFileOptions)
	local function read_keymap(keymap_text)
		--: is(keymap_text, String)
		--: returns(Optional(keyboard.Keyboard), Optional(String))
		return keyboard.keyboard_from_keymap_text(keymap_text, function()
			local compose_table, compose_error = compose_files.load_compose_table(compose_options)
			if not compose_table then log("no Compose sequences: " .. tostring(compose_error)) end
			return compose_table
		end)
	end
	local cursor_variables = "XCURSOR_THEME XCURSOR_SIZE XCURSOR_PATH HOME XDG_DATA_HOME XDG_DATA_DIRS"
	-- display_variable: The one that names the display.
	local function create_input_method(callbacks, display_variable, has_screen_caret_positions)
		--: is(callbacks, input_method.InputMethodCallbacks); is(display_variable, String); is(has_screen_caret_positions, Boolean)
		--: returns(input_method.InputMethodClient)
		return input_method.create_client({
			program_name = options.app_id, has_screen_caret_positions = has_screen_caret_positions, now_ms = process_functions.now_ms,
			connect_session_bus = connect_input_session_bus,
			connect_ibus = function()
				local get_ibus_variable = create_variable_reader("IBUS_ADDRESS IBUS_ADDRESS_FILE XDG_CONFIG_HOME HOME " .. display_variable)
				return connect_input_bus(ibus_address(function(name)
					if name ~= display_variable and name:find("DISPLAY$") then return nil end
					return get_ibus_variable(name)
				end, file_functions.read_file, process_functions.is_process_alive))
			end,
		}, callbacks)
	end
	local function open_window_on_connection(connection, window_options, role, has_reconnected)
		--: is(connection, wayland_connection.Connection); is(has_reconnected, Boolean)
		--: is(window_options, windows.WindowOptions)
		--: is(role, Optional(window_role.WindowRole))
		connection:wait_until_ready()
		-- Only needed without layer-shell, but the answer has to be there when the focus leaves the window.
		if window_options.should_request_close_on_press_outside_window then keyboard_focus_mode_watch.start_watching_keyboard_focus_mode() end
		return window.open_window({
			keyboard_focus_mode_watch = keyboard_focus_mode_watch,
			app_id = options.app_id, show_single_window_if_hidden_by_minimizing = window_hiding.show_window_hidden_by_minimizing, hyprland = desktops.get_hyprland(has_reconnected), desktop_adapter = desktops.get_other_desktop(), can_attach_popups = attaches_popups_to_window, can_read_toplevel_tags = is_pinning_extension_running, connection = connection, descriptors = descriptor_functions, memory = memory, now_ms = process_functions.now_ms, log = log,
			glyph_images = glyph_cache, card = get_window_gpu_process(), create_gpu_image_buffers = options.create_wayland_gpu_image_buffers, pixel_row_blender = options.pixel_row_blender,
			read_keymap = read_keymap,
			load_cursor_image = cursor_theme.create_cursor_loader(create_variable_reader(cursor_variables), read_file),
			create_input_method = function(callbacks) return create_input_method(callbacks, "WAYLAND_DISPLAY", false) end,
		}, { title = window_options.title, width = window_options.width, height = window_options.height, min_width = window_options.min_width, min_height = window_options.min_height, compute_initial_size = window_options.compute_initial_size, constrain_size = window_options.constrain_size, session = window_options.session,
			should_report_touch_events = window_options.should_report_touch_events, is_undecorated_and_transparent = window_options.is_undecorated_and_transparent, prefers_floating = window_options.prefers_floating,
			should_request_close_on_press_outside_window = window_options.should_request_close_on_press_outside_window }, role)
	end
	--: is(open_window_on_connection, reconnecting_window.OpenWindowFunction)
	-- Returns whether DISPLAY names a display, and there is no Wayland compositor, which has priority.
	local function is_x11_session()
		--: returns(Boolean)
		if not get_nonempty_variable("DISPLAY") then return false end
		local compositor_socket = connect_to_compositor()
		if compositor_socket then compositor_socket:close() end
		return compositor_socket == nil
	end
	local function create_x11_desktop(x11_server_connector)
		--: is(x11_server_connector, x11_server_connectors.X11ServerConnector)
		--: returns(x11_desktops.X11Desktop)
		local get_cursor_variable = create_variable_reader(cursor_variables)
		-- The desktop's theme and size apply if the environment doesn't set them.
		local function create_cursor_image_loader(theme_name, cursor_size_px)
			--: is(theme_name, Optional(String)); is(cursor_size_px, Number)
			local load_cursor_image = cursor_theme.create_cursor_loader(function(name)
				local value = get_cursor_variable(name) or ""
				if value == "" and name == "XCURSOR_THEME" then return theme_name end
				if value == "" and name == "XCURSOR_SIZE" then return ("%d"):format(cursor_size_px) end
				return value
			end, read_file)
			local function load_cursor_image_by_shape(shape) return load_cursor_image(shape, 1) end
			--: is(load_cursor_image_by_shape, x11_pointer_cursors.LoadDeviceCursorImage)
			return load_cursor_image_by_shape
		end
		return options.create_x11_desktop({ x11_program_windows = require("x11.program_windows").create_program_windows(),
			x11_application_id = options.app_id, x11_process_id = options.c.getpid(),
			x11_host_name = ((read_file("/proc/sys/kernel/hostname") or ""):gsub("%s+$", "")), x11_frame_pixel_memory = memory,
			read_window_clock_ms = process_functions.now_ms, log_x11_problem = log, find_descriptor_path = function(descriptor)
				return (files.realpath(("/proc/self/fd/%d"):format(descriptor:get_number())))
			end, close_x11_descriptor = descriptor_functions.close, x11_glyph_images = glyph_cache, get_x11_window_gpu_process = get_window_gpu_process,
			create_x11_frame_memory = function(size) return descriptor_functions.create_shared_memory("frame", size) end,
			read_x11_keymap = read_keymap, create_cursor_image_loader = create_cursor_image_loader,
			create_x11_input_method = function(callbacks) return create_input_method(callbacks, "DISPLAY", true) end,
			pixel_row_blender = options.pixel_row_blender }, x11_server_connector)
	end
	local x11_server_connector = is_x11_session() and require("linux.x11_server_connector").create_x11_server_connector(get_nonempty_variable,
		files, socket_event_loop, descriptor_functions, log) or nil
	local x11_desktop = x11_server_connector and create_x11_desktop(x11_server_connector)
	local function open_window(window_options, role)
		--: is(window_options, windows.WindowOptions)
		--: is(role, Optional(window_role.WindowRole))
		if x11_desktop then return x11_desktop.open_x11_window(window_options, role) end
		return reconnecting_window({ connect = connect_to_wayland, open = open_window_on_connection, now_ms = process_functions.now_ms, wait = socket_event_loop.wait_for_events }, window_options, role)
	end

	local listen = listeners.create_listen_function(options.c, memory, socket_event_loop, log)

	local start_sandboxed_process = sandboxed_process({ start_process = linux_sandboxed_process.create_sandboxed_process_starter({ c = options.c, memory = memory, architecture = options.architecture, root = options.root, socket_event_loop = socket_event_loop, read_file = read_file, now_ms = process_functions.now_ms }), schedule = socket_event_loop.schedule,
		now_ms = process_functions.now_ms, log = log })

	local sound_output = pulse_sound_output.create_sound_output({ connect = connect_to_pulse_server, read_cookie = read_pulse_cookie, watch = socket_event_loop.watch_descriptor, schedule = socket_event_loop.schedule, now_ms = process_functions.now_ms, memory = memory,
		log = log, app_name = options.mixer_name or options.app_id, app_id = options.app_id })

	local data_folder_path = find_app_folder_path("data")
	local media = ffmpeg_media.create_media({ files = files, memory = memory, root = options.root, event_loop = { schedule = socket_event_loop.schedule, wait = socket_event_loop.wait_for_events }, start_process = start_sandboxed_process, now_ms = process_functions.now_ms },
		options.architecture, data_folder_path and data_folder_path .. "/libraries", { family_face = fonts.load_family_face, preferred_face = fonts.load_preferred_face, list = function(faces, list_options) return fonts.create_font_list(faces, list_options) end }, process_functions.now_unix_seconds, options.create_image_encoder)

	local model_support = require("linux.model_support").create_model_support({ gpu_process_options = { pixel_row_blender = options.pixel_row_blender, c = options.c, memory = memory, architecture = options.architecture, root = options.root, socket_event_loop = socket_event_loop, now_ms = process_functions.now_ms,
		log = log, files = file_functions, getenv = options.getenv, on_unusable = function(error_message) log("graphics card for models: " .. error_message) end, get_shader_cache_path = function() return nil end },
		create_shared_memory = function(size) return descriptor_functions.create_shared_memory("model", size) end, initial_gpu = gpu_override or "none", get_compositor_gpu = function() return get_window_gpu_process():get_compositor_gpu() end,
		create_image_pool_for_exporter = function(gpu_image_exporter) return options.create_shared_gpu_image_pool(gpu_image_exporter, gpu_process.create_gpu_image_importer(get_window_gpu_process)) end, model_files = files,
		reader_options = { start = start_sandboxed_process, memory = memory, root = options.root, schedule = socket_event_loop.schedule, now_ms = process_functions.now_ms } })

	local sqlite_library = options.sqlite_library
	local open_object_store = sqlite_library and object_store({ start_worker_process = start_worker_process, memory = memory, library = sqlite_library, schedule = socket_event_loop.schedule, files = files,
		random_bytes = random_bytes, now_unix_seconds = process_functions.now_unix_seconds, now_ms = process_functions.now_ms, log = log })
		or function() return nil, "this app was started without SQLite" end
	local available_resources = resource_availability.create_resource_availability({ c = options.c, memory = memory, socket_event_loop = socket_event_loop, now_ms = process_functions.now_ms })
	local index_opener = search_indexes({ maintenance_script_path = options.index_keeping, start_worker_process = start_worker_process, schedule = socket_event_loop.schedule, now_ms = process_functions.now_ms, log = log })

	local get_storage_properties = file_system_info.create_storage_properties_function(files)

	local garbage_collection = idle_garbage_collection.create_idle_garbage_collection(options.collector, process_functions.now_ms, function()
		local own_gpu_process = window_gpu_process
		if own_gpu_process then own_gpu_process:release_unreachable_memory() end
	end)

	local computer = {
		getenv = options.getenv,
		list_environment = function()
			local variables = {} --: is(variables, List(String))
			for variable in (read_file("/proc/self/environ") or ""):gmatch("%Z+") do variables[#variables + 1] = variable end
			return variables
		end,
		garbage_collection_scheduler = garbage_collection.garbage_collection_scheduler,
		collect_garbage_for_ms = garbage_collection.collect_garbage_for_ms,
		set_frequent_garbage_collection = garbage_collection.set_frequent_garbage_collection,
		now_ms = process_functions.now_ms,
		memory = memory,
		pixel_row_blender = options.pixel_row_blender,
		fonts = fonts,
		glyphs = glyph_cache,
		locale = locale,
		open_window = open_window,
		find_window_role_error = x11_desktop and x11_desktop.find_x11_window_role_error or find_wayland_window_role_error,
		get_desktop_window_service = x11_desktop and x11_desktop.get_x11_desktop_window_service or desktops.get_desktop_window_service,
		set_windows_hidden = x11_desktop and x11_desktop.set_x11_windows_hidden or desktops.set_windows_hidden,
		list_desktop_windows = x11_desktop and x11_desktop.list_x11_desktop_windows or desktops.list_desktop_windows,
		replace_file = file_functions.replace_file,
		replace_file_without_sync = file_functions.replace_file_without_sync,
		open_object_store = open_object_store,
		system_clipboards = linux_clipboards.create_system_clipboards({ app_id = options.app_id, is_x11_desktop = x11_desktop ~= nil, other_desktop = desktops.get_other_desktop(), c = options.c, memory = memory, socket_event_loop = socket_event_loop, getenv = get_nonempty_variable, files = files, log = log, connect_to_wayland = connect_to_wayland, descriptor_functions = descriptor_functions, now_ms = process_functions.now_ms }),
		open_index = index_opener.open,
		start_computer_worker_process = start_worker_process,
		open_database = databases.create_database_opener({ c = options.c, memory = memory, architecture = options.architecture, root = options.root, socket = socket_event_loop, now_ms = process_functions.now_ms, log = log }),
		libarchive = require("linux.libarchive_process").create_system_libarchive({ c = options.c, memory = memory, architecture = options.architecture, root = options.root, socket = socket_event_loop, now_ms = process_functions.now_ms, log = log }, get_nonempty_variable),
		get_storage_properties = get_storage_properties,
		popup_mode_selector = not x11_desktop and { select_popup_mode = function(selected_popup_mode)
			--: is(selected_popup_mode, String)
			popup_mode = selected_popup_mode
		end } or nil,
		gpu_selector = {
			list_gpus = function() return gpu_list.list({ list_directory = file_functions.list_directory, read_file = file_functions.read_file }) end,
			is_gpu_rendering = function() return window_gpu_process ~= nil and window_gpu_process:can_share_images(nil, nil) end,
			select_gpu = function(gpu, on_unusable)
				--: is(gpu, String); is(on_unusable, Function({ String, Boolean }, {}))
				on_gpu_unusable = on_unusable
				if not gpu_override then
					get_window_gpu_process():select_gpu(gpu)
					model_support.select_gpu(gpu)
				end
			end,
		},
		sound_output_device = sound_output,
		pdf_support = require("pdf.open_pdf")({ start = start_sandboxed_process, files = files, memory = memory, root = options.root, schedule = socket_event_loop.schedule, now_ms = process_functions.now_ms, platform = "linux-" .. options.architecture, folder = data_folder_path and data_folder_path .. "/libraries" }),
		font_reader = require("font.font_reader").create_font_reader({ start_sandboxed_process = start_sandboxed_process, files = files, memory = memory, program_folder_path = options.root, schedule = socket_event_loop.schedule, now_ms = process_functions.now_ms }),
		user_font_folder_path = path.join(get_base_folder_path("data"), "fonts"),
		open_video = media.open_video,
		open_image_source = media.image_reader.open_image,
		read_image = media.image_reader.read_image,
		image_encoder = media.image_encoder,
		read_3d_model = model_support.read_3d_model,
		set_3d_model_limits = model_support.set_3d_model_limits,
		model_gpu_process = model_support.model_gpu_process,
		syntax_languages = languages.list_built_in_languages(options.root .. "/data/languages", options.root .. "/native/linux-" .. options.architecture .. "/languages", ".so.gz"),
		create_last_commit_source = function(get_folder)
			--: is(get_folder, Function({ String }, { folder.Folder }))
			return require("repositories.git_commit")({ start = start_sandboxed_process, files = files, memory = memory, root = options.root, get_folder = get_folder, schedule = socket_event_loop.schedule, now_ms = process_functions.now_ms, log = log })
		end,
		create_syntax_highlighter = function(list_languages)
			--: is(list_languages, Function({}, { List(languages.Language) }))
			return tree_sitter_highlighter.create_tree_sitter_highlighter({ files = files, memory = memory, root = options.root, start = start_sandboxed_process, schedule = socket_event_loop.schedule, now_ms = process_functions.now_ms, list_languages = list_languages, log = log })
		end,
		play_video = video_player({ memory = memory, sound_output = sound_output, schedule = socket_event_loop.schedule, now_ms = process_functions.now_ms }),
		wait_for_events = socket_event_loop.wait_for_events,
		schedule = socket_event_loop.schedule,
		list_local_ip_addresses = function() return local_ip_addresses.list_local_ip_addresses(read_file) end,
		listen_for_incoming_connections = listen,
		web_server = web_server.new({ listen = listen, schedule = socket_event_loop.schedule, memory = memory, now_ms = process_functions.now_ms, now_unix_seconds = process_functions.now_unix_seconds, random_bytes = random_bytes, log = log }),
		connect_dbus = connect_dbus,
		network = linux_network.create_network({ c = options.c, memory = memory, socket_event_loop = socket_event_loop, now_ms = process_functions.now_ms, now_unix_seconds = process_functions.now_unix_seconds, read_file = function(path) return (file_functions.read_file(path)) end, random_bytes = random_bytes, create_content_decoder = decompressor.create_decoder, tls_library = options.tls_library }),
		files = files,
		create_app_folder = create_app_folder,
		-- While deferred, a request to terminate the program waits.
		set_termination_deferred = termination_signals.create_termination_signals(options.c).set_termination_deferred,
		lock_directory_exclusively = function(directory_path) return lock_directory(directory_path, true) end,
		find_app_folder_path = find_app_folder_path,
		app_folders = own_app_folders,
		replace_database_file = sqlite_library and function(source_path, target_path, on_before_rename) return require("object_store.replace_database_file")(sqlite_library, files, source_path, target_path, on_before_rename) end or nil,
		home_folder_path = home_folder_path,
		create_trash = function(get_folder)
			--: is(get_folder, Function({ String }, { folder.Folder }))
			local zone_data = read_time_zone_file()
			return trash({ get_folder = get_folder, files = files, home_path = home_folder_path, data_path = get_base_folder_path("data"), user_id = options.c.getuid(), time_zone = zone_data and time_zones.parse_tzif("here", zone_data) or time_zones.utc, now_unix_seconds = process_functions.now_unix_seconds, schedule = function(run) socket_event_loop.schedule(run, process_functions.now_ms()) end })
		end,
		subscribe_to_dark_mode = function(callback)
			--: is(callback, Function({ Boolean }, {}))
			return desktop_color_scheme.watch_dark_color_preference(connect_dbus("session").service("org.freedesktop.portal.Desktop"), callback)
		end,
		create_application_list = function(get_folder)
			--: is(get_folder, Function({ String }, { folder.Folder }))
			local event_loop = { now_ms = process_functions.now_ms, schedule = socket_event_loop.schedule } --: is(event_loop, result_types.EventLoop)
			return require("applications.on_linux")({ event_loop = event_loop, spawn = require("linux.detached_process").create_detached_process_starter(options.c, memory, event_loop), getenv = options.getenv, find_file_type = file_functions.find_file_type, read_file = file_functions.read_file, get_folder = get_folder })
		end,
		cpu_architecture = options.architecture, installed_programs = {
			get_program_state = function(program_path)
				--: is(program_path, String)
				if program_path:find("\0", 1, true) then return "missing" end
				local file_type = file_functions.find_file_type(program_path)
				if not file_type then return "missing" end
				return file_type == "file" and options.c.access(program_path, options.c.X_OK) and "runs" or "not_executable"
			end,
			list_search_path_folders = function()
				local folder_paths = {} --: is(folder_paths, List(String))
				for folder_path in (options.getenv("PATH") or ""):gmatch("[^:]+") do folder_paths[#folder_paths + 1] = folder_path end
				return folder_paths
			end,
		},
		create_command_runner = function(bubblewrap_path)
			--: is(bubblewrap_path, Optional(String))
			-- Where distributions have programs and their libraries (Filesystem Hierarchy Standard 3.0; /nix/store on NixOS).
			return require("linux.commands").create_command_runner({ c = options.c, memory = memory, socket_event_loop = socket_event_loop, now_ms = process_functions.now_ms, environment = {}, sandbox = bubblewrap_path and { bubblewrap_path = bubblewrap_path, always_readable_paths = { "/nix/store", "/usr", "/lib", "/lib64", "/bin", "/etc" } } or nil })
		end,
		-- Modules are required here, because this function already uses as many outer variables as LuaJIT allows.
		create_terminal_process_starter = function() return require("linux.terminal_programs").create_terminal_process_starter({ c = options.c, memory = memory, socket_event_loop = socket_event_loop, now_ms = process_functions.now_ms, watch_process = require("linux.watcher").create_watcher({ c = options.c, memory = memory, socket_event_loop = socket_event_loop }).watch_process }) end,
		connect_global_shortcuts = function() return portal_global_shortcuts({ now_ms = process_functions.now_ms, schedule = socket_event_loop.schedule }, connect_dbus("session").service("org.freedesktop.portal.Desktop"), options.app_id) end,
		capture_all_screens = function(callback)
			--: is(callback, Function({ Optional(Map(String, pixel_images.PixelImage)), Optional(String) }, {}))
			if x11_desktop then return x11_desktop.capture_all_x11_screens(callback) end
			local connection, connect_error = connect_to_wayland()
			if not connection then return callback(nil, connect_error) end
			require("wayland.screen_pictures").capture_screens({ connection = connection, create_shared_memory = function(size) return descriptor_functions.create_shared_memory("screen", size) end, memory = memory }, callback)
		end,
		is_serving_clipboard = x11_server_connector and x11_server_connector.is_serving_x11_clipboard or is_serving_clipboard,
		create_screen_capturer = function()
			if x11_desktop then return x11_desktop.create_capturer_of_x11_screens() end
			return require("wayland.screen_pictures").create_screen_capturer(connect_to_wayland, function(size) return descriptor_functions.create_shared_memory("screen", size) end, memory)
		end,
		pick_color = function(callback)
			--: is(callback, Function({ Optional(Number), Optional(String) }, {}))
			require("screens.desktop_color_picker").pick_color(connect_dbus("session").service("org.freedesktop.portal.Desktop"), callback)
		end,
		open_url_with_default_app = function(address, callback)
			--: is(address, String); is(callback, Function({ Optional(String) }, {}))
			require("screens.web_address_opener").open_web_address(connect_dbus("session").service("org.freedesktop.portal.Desktop"), address, callback)
		end,
		subscribe_to_reduced_motion = function(callback)
			--: is(callback, Function({ Boolean }, {}))
			return desktop_reduced_motion.watch_reduced_motion_preference(connect_dbus("session").service("org.freedesktop.portal.Desktop"), callback)
		end,
		read_time_zone_file = read_time_zone_file,
		open_preview_cache = function(preview_options)
			--: is(preview_options, platform_interface.PreviewStoreOptions)
			local own_cache_path, error_message = create_app_folder("cache")
			if not own_cache_path then return nil, error_message end
			return thumbnails.create_thumbnail_cache({ files = files, get_storage_properties = get_storage_properties, permanent_drives = preview_options.permanent_drives, memory = memory, event_loop = { now_ms = process_functions.now_ms, schedule = socket_event_loop.schedule }, now_unix_seconds = process_functions.now_unix_seconds, root = own_cache_path .. "/thumbnails", private_folder_path = own_cache_path .. "/small looks",
				name = options.app_id, get_max_byte_count = preview_options.get_max_size_bytes, log = log })
		end,
		find_power_supply = available_resources.find_power_supply,
		find_free_disk_bytes = available_resources.find_free_disk_bytes,
		get_max_watched_folders = available_resources.get_max_watched_folders,
		sound_graph = require("audio_io.pipewire_sound_graph")({ connect = connect_to_pipewire, watch = socket_event_loop.watch_descriptor, memory = memory, close_descriptor = function(fd) options.c.close(fd) end, event_loop = { now_ms = process_functions.now_ms, schedule = socket_event_loop.schedule },
			app_name = options.mixer_name or options.app_id, subscribe_to_peak_levels = require("audio_io.pulse_peak_meters").create_peak_meters({ connect = connect_to_pulse_server, read_cookie = read_pulse_cookie, watch = socket_event_loop.watch_descriptor, memory = memory, app_name = options.mixer_name or options.app_id, app_id = options.app_id }) }),
		open_disks = require("linux.local_disks").create_disks_opener({ c = options.c, memory = memory, socket_event_loop = socket_event_loop, now_ms = process_functions.now_ms, connect_to_system_bus = function() return connect_dbus("system") end }),
		create_process_listing = require("linux.process_listing").create_process_listing_opener({ c = options.c, memory = memory, socket_event_loop = socket_event_loop, now_ms = process_functions.now_ms, root = options.root }),
		start_image_converter = function(quality)
			--: is(quality, Optional(Number))
			--: returns(Optional(streams.Stream), Optional(String))
			return media.start_image_converter(start_worker_process, quality, { libraries_folder = data_folder_path and data_folder_path .. "/libraries", known_fonts_file = cache_folder_path and path.join(cache_folder_path, "fonts") or nil, system_locale = locale, font_variables = {} }, font_variables, options.getenv)
		end,
		get_available_capacity = available_resources.get_available_capacity,
		start_page_builder = function(output_path)
			--: is(output_path, String)
			return start_worker_process("start=annotated_lua.page_companion", { output_path })
		end,
		create_save_queue = function(on_write_failure_changed)
			--: is(on_write_failure_changed, Optional(Function({ String, Boolean }, {})))
			return save_queue({ start = start_worker_process, files = files, memory = memory, wait = socket_event_loop.wait_for_events, log = log, on_write_failure_changed = on_write_failure_changed })
		end,
		create_disk_folders = function(is_low_priority, on_entry_found)
			--: is(is_low_priority, Optional(Boolean)); is(on_entry_found, Optional(Function({ String, file_system.FileStatus }, {})))
			return create_watched_disk_folders({ c = options.c, memory = memory, socket_event_loop = socket_event_loop }, start_worker_process, process_functions.now_ms, is_low_priority, on_entry_found)
		end,
		acquire_single_instance = single_instance.create_single_instance_function(options.c, memory, socket_event_loop, log),
		serve_requests = require("linux.request_socket").create_request_server(options.c, memory, socket_event_loop, log),
		random_bytes = random_bytes,
		find_launch_token = function() return require("linux.launch_token").find_launch_token(options.getenv) end,
		now_unix_seconds = process_functions.now_unix_seconds,
		connect_accessibility_bus = connect_accessibility_bus,
		create_desktop_tray = function()
			return require("tray.status_notifier")(function() return connect_dbus("session") end, options.app_id, options.c.getpid(), function(f) socket_event_loop.schedule(f, process_functions.now_ms()) end)
		end,
		-- Desktop entries define the associations for all users, and the settings of the desktop choose between them.
		find_file_association = nil,
	} --: is_whole(computer, platform_interface.Computer)
	return computer
end

return M
