-- Implements computer.platform_interface on Windows with win.dll. docs/windows.md describes what is missing and what would provide it.
local abilities = require("computer.platform_interface")
local c_harfbuzz = require("c.harfbuzz")
local c_sqlite = require("c.sqlite")
local c_tls = require("c.tls")
local worker_processes = require("windows.worker_process")
local window_events = require("windows.window_events")
local monitor_lists = require("windows.monitors")
local dbus = require("dbus.polled_connection")
local file_modules = require("windows.files")
local video_readers = require("video.video_reader")
local folder = require("folders.folder")
local disk_folders = require("folders.disk_folder")
local font_file = require("text.font_file")
local fontconfig = require("text.fontconfig")
local fonts = require("text.fonts")
local garbage_collection = require("computer.idle_garbage_collection")
local glyph_modules = require("text.glyphs")
local harfbuzz = require("text.harfbuzz")
local indexes = require("search.indexes")
local inflate = require("inflate")
local open_object_stores = require("object_store.open_store")
local sandboxed_processes = require("sandboxed_process.process")
local windows_sandboxed_processes = require("windows.sandboxed_process")
local languages = require("writing.languages")
local memories = require("bind.memory")
local mixed_sound_output = require("audio_io.mixed_sound_output")
local net_http = require("net.http")
local networks = require("windows.network")
local app_folders = require("files.app_folders")
local file_system = require("files.file_system")
local glyph_rasterizers = require("text.glyph_rasterizer")
local native_windows = require("windows.native_window")
local color_glyphs = require("text.color_glyphs")
local passing = require("files.temporary_files")
local save_queues = require("files.save_queue")
local data_exchanges = require("windows.data_exchange")
local path = require("path")
local image_readers = require("image.image_reader")
local video_players = require("video.video_player")
local png = require("draw.png_decoder")
local servers = require("web.server")
local playback_devices = require("windows.sound_lines")
local open_desktop_window_positions = require("windows.standing")
local desktop_window_positions = require("window.desktop_window_positions")
local system_fonts = require("text.system_fonts")
local svg_image_renderer = require("svg.svg_image_renderer")
local flattened_reading = require("image.flattened_reading")
local buffer_strings = require("windows.buffer_strings")
local indexed_sources = require("search.indexed_source")
local permanent_drives = require("files.permanent_drives")
local thumbnails = require("image.thumbnails")
local create_trash = require("windows.trash")
local tree_sitter_highlighter = require("writing.tree_sitter_highlighter")
local windows_event_loops = require("windows.event_loop")
local grammar_unpacker = require("writing.grammar_unpacker")
local event_loops = require("event_loop")
local file_watchers = require("windows.file_watcher")
local window_roles = require("window.window_role")
local win = require("c.win")
local windows_window = require("windows.window")
local windows_os_window_hiding = require("windows.window_hiding")
local windows = require("window.window")
--: local pixel_row_blenders = require("draw.pixel_row_blender")

-- The same as on Linux.
local GLYPH_CACHE_BYTES = 32 * 1024 * 1024
-- ERROR_SHARING_VIOLATION
local ERROR_SHARING_VIOLATION = 32

-- root: The folder of this program, as a path of lua/path.lua.
-- name: The name of the folder that the app stores its files in; nil if it stores none.
-- index_keeping: The script of the worker process that maintains search indexes.
--: SystemOptions = { collector = garbage_collection.LuaCollector, getenv = Function({ String }, { Optional(String) }), index_keeping = Optional(String), c = win.Library, hb = c_harfbuzz.Library, sqlite = Optional(c_sqlite.Library), tls = Optional(c_tls.Library), memory = memories.Memory, pixel_row_blender = pixel_row_blenders.PixelRowBlender, root = String, app_id = String, name = Optional(String), log = Function({ String }, {}) }
--: extends(SystemOptions, pixel_row_blenders.PixelRowBlenderHolder)
--: extends(file_system.OpenFile, font_file.FontFile)
--: extends(inflate.Decoder, net_http.ContentDecoder)

-- Returns a TZif file that only contains a rule (RFC 9636, section 3), which is the format that lua/time_zones.lua reads. posix_rule: In
-- the format of the TZ environment variable.
local function encode_time_zone_file(posix_rule)
	--: is(posix_rule, String)
	--: returns(String)
	local standard_offset = posix_rule:match("^<[^>]*>([-%d:]+)") or "0"
	local sign, hours, minutes = standard_offset:match("^(-?)(%d+):?(%d*)$")
	local west_seconds = ((tonumber(hours or "") or 0) * 60 + (tonumber(minutes or "") or 0)) * 60
	local east_seconds = (sign == "-" and west_seconds or -west_seconds) % 2 ^ 32
	-- One local time type, no transitions, and the 4 bytes "STD\0" of time zone designations.
	local file_header = "TZif2" .. ("\0"):rep(15) .. ("\0"):rep(16) .. "\0\0\0\1" .. "\0\0\0\4"
	local time_type = string.char(math.floor(east_seconds / 2 ^ 24), math.floor(east_seconds / 2 ^ 16) % 256, math.floor(east_seconds / 2 ^ 8) % 256, east_seconds % 256) .. "\0\0" .. "STD\0"
	return file_header .. time_type .. file_header .. time_type .. "\n" .. posix_rule .. "\n"
end

return function(options)
	--: is(options, SystemOptions)
	--: returns(abilities.Computer)
	local c, memory, log = options.c, options.memory, options.log
	local now_ms, now_unix_seconds = c.win_now_ms, c.win_unix_time
	local event_loop, file_access = windows_event_loops(c, log), file_modules(c, memory)
	local disk_files, random_bytes = file_access.files, file_access.random_bytes
	local start_worker_process = worker_processes.create_worker_process_starter({ c = c, memory = memory, event_loop = event_loop, root = options.root, now_ms = now_ms, log = log })
	local harfbuzz_library, inflater = harfbuzz(options.hb, memory), inflate(memory)
	local image_decoder, glyph_outlines = png(memory, inflater), glyph_rasterizers(memory)
	local glyph_images = glyph_modules(glyph_outlines, color_glyphs(memory, glyph_outlines, image_decoder), GLYPH_CACHE_BYTES, memory)

	-- https://learn.microsoft.com/en-us/windows/win32/shell/knownfolderid. Only settings are in the folder that Windows can synchronize to
	-- the user's other computers.
	local function find_app_folder_path(app_folder_name)
		--: is(app_folder_name, app_folders.AppFolderKind)
		--: returns(Optional(String), Optional(String))
		local base_path = file_access.read_system_value(app_folder_name == "settings" and c.WIN_SHARED_DATA or c.WIN_LOCAL_DATA)
		if not options.name or not base_path then return nil, "this app has no directories of its own" end
		local app_path = path.join(base_path, options.name)
		return app_folder_name == "settings" and app_path or path.join(app_path, app_folder_name)
	end
	local function create_app_folder(app_folder_name)
		--: is(app_folder_name, app_folders.AppFolderKind)
		--: returns(Optional(String), Optional(String))
		local folder_path, path_error = find_app_folder_path(app_folder_name)
		if not folder_path then return nil, path_error end
		local has_succeeded, error_message = disk_files.create_private_directories(folder_path)
		return has_succeeded and folder_path or nil, error_message
	end
	local function read_time_zone_file()
		--: returns(Optional(String))
		local posix_rule = file_access.read_system_value(c.WIN_ZONE)
		return posix_rule and encode_time_zone_file(posix_rule) or nil
	end

	local function open_font(font_path)
		--: is(font_path, String)
		--: returns(Optional(font_file.FontFile), Optional(String))
		local font, error_message = disk_files.open_file_for_reading(font_path)
		if not font then return nil, error_message end
		return font
	end
	local font_configuration_path = path.join(options.root, "data/windows/fonts.conf")
	local function read_font_configuration_file(file_path)
		--: is(file_path, String)
		--: returns(Optional(String), Optional(String))
		local content, error_message = disk_files.read_file(file_path)
		if not content or file_path ~= font_configuration_path then return content, error_message end
		local configuration_start = "<fontconfig>"
		-- The fonts of all users, and those that this user has installed.
		local local_data_path = file_access.read_system_value(c.WIN_LOCAL_DATA)
		for _, font_folder_path in ipairs({ file_access.read_system_value(c.WIN_FONTS) or "", local_data_path and local_data_path .. "/Microsoft/Windows/Fonts" or "" }) do
			if disk_files.find_file_type(font_folder_path) == "dir" then configuration_start = configuration_start .. "<dir>" .. font_folder_path:gsub("&", "&amp;"):gsub("<", "&lt;") .. "</dir>" end
		end
		return (content:gsub("<fontconfig>", (configuration_start:gsub("%%", "%%%%")), 1)), nil
	end
	local font_configuration, config_error = fontconfig.load_configuration({ cwd = nil, default_directory = path.dirname(font_configuration_path), getenv = function() return nil end,
		files = { read_file = read_font_configuration_file, find_file_type = disk_files.find_file_type, is_link = disk_files.is_link, list_directory = disk_files.list_directory, realpath = disk_files.realpath } })
	local installed_fonts = nil
	if font_configuration then
		local cache_folder_path = options.name and create_app_folder("cache")
		local font_cache_path = cache_folder_path and path.join(cache_folder_path, "fonts")
		installed_fonts = system_fonts({ harfbuzz = harfbuzz_library, memory = memory, config = font_configuration,
			files = { list_directory = disk_files.list_directory, find_file_type = disk_files.find_file_type, stat = disk_files.stat, realpath = disk_files.realpath, open_file_for_reading = function(font_path) return (open_font(font_path)) end },
			cache = font_cache_path and { read_cache = function() return (disk_files.read_file(font_cache_path)) end, write_cache = function(serialized_cache)
				local has_succeeded, error_message = disk_files.replace_file(font_cache_path, serialized_cache)
				if not has_succeeded then log("cannot keep the font cache: " .. tostring(error_message)) end
			end } })
	else log("no system fonts: " .. tostring(config_error)) end
	local locale = file_access.read_system_value(c.WIN_LANGUAGE) or "C"
	local all_fonts = fonts({ harfbuzz = harfbuzz_library, files = { open_file_for_reading = open_font }, locale = locale, system_fonts = installed_fonts })

	local network, listen = networks({ c = c, memory = memory, event_loop = event_loop, now_ms = now_ms, now_unix_seconds = now_unix_seconds, certificates = function() return file_access.read_system_value(c.WIN_CERTIFICATES) end, random_bytes = random_bytes, decoder = inflater.create_decoder, tls = options.tls, log = log })
	local waitable_event_loop = { schedule = event_loop.schedule, wait = event_loop.wait } --: is(waitable_event_loop, event_loops.WaitableEventLoop)
	local sound_output = mixed_sound_output({ playback_device = playback_devices({ c = c, memory = memory, event_loop = event_loop, now_ms = now_ms }), event_loop = { now_ms = now_ms, schedule = event_loop.schedule }, memory = memory, log = log, channels = 2, max_delay_ms = 50 })
	local error_message_from_code = buffer_strings(c, memory).error_message_from_code
	-- Remove the containers of sandboxed processes that earlier runs left behind, such as after a crash. Records that another running
	-- instance has open cause a sharing violation.
	local state_folder_path, container_records_path = options.name and create_app_folder("state"), ""
	if state_folder_path then
		local has_succeeded, error_message = disk_files.create_private_directories(path.join(state_folder_path, "containers"))
		if has_succeeded then container_records_path = path.join(state_folder_path, "containers") else log("what shuts programs in can't be written down: " .. tostring(error_message)) end
		for _, directory_entry in ipairs(has_succeeded and disk_files.list_directory(container_records_path) or {}) do
			local is_cleared, error_code = c.win_clear_shut(path.join(container_records_path, directory_entry.name))
			if not is_cleared and math.abs(error_code or 0) ~= ERROR_SHARING_VIOLATION then log("the container " .. directory_entry.name .. " is still there: " .. error_message_from_code(error_code)) end
		end
	end
	local start_sandboxed_process = sandboxed_processes({ start_process = windows_sandboxed_processes({ c = c, memory = memory, event_loop = event_loop, root = options.root, random_bytes = random_bytes, container_records_path = container_records_path, now_ms = now_ms, log = log }), schedule = event_loop.schedule, now_ms = now_ms, log = log })
	local image_reader = image_readers.create_image_reader({ files = disk_files, memory = memory, root = options.root, event_loop = waitable_event_loop, start_process = start_sandboxed_process, now_ms = now_ms, vector_image_renderer = svg_image_renderer.create_svg_image_renderer({ fonts = { family_face = all_fonts.load_family_face, preferred_face = all_fonts.load_preferred_face, list = function(faces, font_list_options) return all_fonts.create_font_list(faces, font_list_options) end }, schedule = event_loop.schedule, now_ms = now_ms }), embedded_image_extractor = flattened_reading.create_flattened_image_reader({ now_ms = now_ms, schedule = event_loop.schedule, now_unix_seconds = now_unix_seconds, memory = memory }) })
	local sqlite = options.sqlite
	local open_store = sqlite and open_object_stores({ start_worker_process = start_worker_process, memory = memory, library = sqlite, schedule = event_loop.schedule, files = disk_files, random_bytes = random_bytes, now_unix_seconds = now_unix_seconds, now_ms = now_ms, log = log })
		or function() return nil, "this app was started without SQLite" end
	local index = indexes({ maintenance_script_path = options.index_keeping, start_worker_process = start_worker_process, schedule = event_loop.schedule, now_ms = now_ms, log = log })

	local data_exchange, monitor_list, window_event_dispatcher = data_exchanges(c, memory, log), monitor_lists(c, memory), window_events(c, memory, event_loop, log)
	local monitor_change_handlers = {}
	--: is(monitor_change_handlers, Map(windows.Window, Function({}, {})))
	local window_system = { c = c, memory = memory, event_loop = event_loop, window_events = window_event_dispatcher, monitors = monitor_list, data_exchange = data_exchange, glyph_images = glyph_images, monitor_change_handlers = monitor_change_handlers, window_hiding = windows_os_window_hiding.create_windows_os_window_hiding(), now_ms = now_ms, log = log, pixel_row_blender = options.pixel_row_blender }
	--: is(window_system, native_windows.NativeWindowSystem)
	local function open_window(window_options, window_role)
		--: is(window_options, windows.WindowOptions)
		--: is(window_role, Optional(window_roles.WindowRole))
		--: returns(Optional(windows.Window), Optional(String))
		-- 0 is the window number of events that belong to no window.
		window_event_dispatcher.set_event_handler(0, function(event)
			data_exchange.handle_native_event(event)
			if event.event_type == c.WIN_PLACES then
				for _, on_monitors_changed in pairs(monitor_change_handlers) do on_monitors_changed() end
			end
		end)
		return windows_window.open(window_system, window_options, window_role)
	end
	local unpack_languages = grammar_unpacker.create_grammar_unpacker({ start = start_worker_process, files = disk_files, log = log, get_destination_folder = function()
		local cache_folder_path, error_message = create_app_folder("cache")
		local languages_folder_path = cache_folder_path and path.join(cache_folder_path, "languages")
		if not languages_folder_path then return nil, error_message end
		local has_succeeded, create_error = disk_files.create_private_directories(languages_folder_path)
		if not has_succeeded then return nil, create_error end
		-- Sandboxed processes load the languages.
		local is_access_granted, error_code = c.win_let_ours_read(languages_folder_path)
		return is_access_granted and languages_folder_path or nil, error_message_from_code(error_code)
	end })
	local function get_desktop_window_service()
		--: returns(Optional(desktop_window_positions.DesktopWindowService))
		return open_desktop_window_positions(window_system)
	end
	local function find_window_role_error(window_role)
		--: is(window_role, window_roles.WindowRole)
		--: returns(Optional(String))
		return windows_window.find_role_error(window_system, window_role)
	end

	-- On the same disk, the storage folder is protected as well as the source, and is removed together with it. TODO: Find out whether
	-- other disks use BitLocker, or are removable or network drives.
	local function get_storage_properties(source_path, storage_folder_path, _)
		--: is(source_path, String); is(storage_folder_path, String); is(_, Optional(permanent_drives.PermanentDrives))
		local real_source_path, real_storage_path = disk_files.realpath(source_path), disk_files.realpath(storage_folder_path)
		local source_status, storage_status = real_source_path and disk_files.status(real_source_path), real_storage_path and disk_files.status(real_storage_path)
		local storage_properties = { is_encrypted = nil, is_removable = nil, needs_password = nil, disk_id = nil } --: is(storage_properties, indexed_sources.StorageProperties)
		if not source_status or not storage_status or source_status.device_id ~= storage_status.device_id then return storage_properties end
		storage_properties.is_removable, storage_properties.needs_password = false, false
		local is_encrypted = disk_files.is_encrypted_individually(source_path)
		if is_encrypted ~= nil then storage_properties.is_encrypted = is_encrypted and not disk_files.is_encrypted_individually(storage_folder_path) end
		return storage_properties
	end
	--: is(get_storage_properties, indexed_sources.GetStorageProperties)

	local garbage = garbage_collection.create_idle_garbage_collection(options.collector, now_ms, function() end)

	local computer = {
		getenv = options.getenv,
		garbage_collection_scheduler = garbage.garbage_collection_scheduler,
		collect_garbage_for_ms = garbage.collect_garbage_for_ms,
		set_frequent_garbage_collection = garbage.set_frequent_garbage_collection,
		now_ms = now_ms,
		now_unix_seconds = now_unix_seconds,
		memory = memory,
		pixel_row_blender = options.pixel_row_blender,
		fonts = all_fonts,
		glyphs = glyph_images,
		locale = locale,
		open_window = open_window,
		find_window_role_error = find_window_role_error,
		get_desktop_window_service = get_desktop_window_service,
		replace_file = disk_files.replace_file,
		replace_file_without_sync = disk_files.replace_file_without_sync,
		open_object_store = open_store,
		open_index = index.open,
		get_storage_properties = get_storage_properties,
		sound_output_device = sound_output,
		open_video = video_readers({ files = disk_files, memory = memory, root = options.root, event_loop = waitable_event_loop, start_process = start_sandboxed_process, now_ms = now_ms }),
		syntax_languages = languages.list_built_in_languages(options.root .. "/data/languages", options.root .. "/native/windows-x86_64/languages", ".dll.gz"),
		create_last_commit_source = function(get_folder)
			--: is(get_folder, Function({ String }, { folder.Folder }))
			return require("repositories.git_commit")({ start = start_sandboxed_process, files = disk_files, memory = memory, root = options.root, get_folder = get_folder, schedule = event_loop.schedule, now_ms = now_ms, log = log })
		end,
		create_syntax_highlighter = function(list)
			--: is(list, Function({}, { List(languages.Language) }))
			return tree_sitter_highlighter.create_tree_sitter_highlighter({ files = disk_files, memory = memory, root = options.root, start = start_sandboxed_process, schedule = event_loop.schedule, now_ms = now_ms, list_languages = list, log = log, unpack_grammars = unpack_languages })
		end,
		pdf_support = require("pdf.open_pdf")({ start = start_sandboxed_process, files = disk_files, memory = memory, root = options.root, schedule = event_loop.schedule, now_ms = now_ms, platform = "windows-x86_64", folder = (find_app_folder_path("data")) and (find_app_folder_path("data") or "") .. "/libraries" }),
		font_reader = require("font.font_reader").create_font_reader({ start_sandboxed_process = start_sandboxed_process, files = disk_files, memory = memory, program_folder_path = options.root, schedule = event_loop.schedule, now_ms = now_ms }),
		open_image_source = image_reader.open_image,
		read_image = image_reader.read_image,
		play_video = video_players({ memory = memory, sound_output = sound_output, schedule = event_loop.schedule, now_ms = now_ms }),
		wait_for_events = event_loop.wait,
		start_image_converter = nil,
		get_available_capacity = nil,
		-- The only thing that asks for it, the list of installed software, reads the package managers of Linux.
		start_computer_worker_process = nil,
		start_page_builder = function(argument)
			--: is(argument, String)
			return start_worker_process("start=annotated_lua.page_companion", { argument })
		end,
		create_save_queue = function(on_write_failure_changed)
			--: is(on_write_failure_changed, Optional(Function({ String, Boolean }, {})))
			return save_queues({ start = start_worker_process, files = disk_files, memory = memory, wait = event_loop.wait, log = log, on_write_failure_changed = on_write_failure_changed })
		end,
		schedule = event_loop.schedule,
		-- TODO: Listening on other addresses than localhost isn't supported yet.
		list_local_ip_addresses = function() return {} end,
		listen_for_incoming_connections = listen,
		web_server = servers.new({ listen = listen, schedule = event_loop.schedule, memory = memory, now_ms = now_ms, now_unix_seconds = now_unix_seconds, random_bytes = random_bytes, log = log }),
		network = network,
		files = disk_files,
		create_app_folder = create_app_folder,
		find_app_folder_path = find_app_folder_path,
		-- TODO: Windows has no standard file system in memory, so there is no substitute for folders that can't be written.
		app_folders = nil,
		replace_database_file = nil,
		home_folder_path = file_access.read_system_value(c.WIN_HOME) or "/C:/",
		create_trash = function(get_folder)
			--: is(get_folder, Function({ String }, { folder.Folder }))
			return create_trash({ get_folder = get_folder, c = c, memory = memory, event_loop = event_loop, files = disk_files })
		end,
		-- TODO: SPI_GETCLIENTAREAANIMATION
		subscribe_to_reduced_motion = function() return function() end end,
		subscribe_to_dark_mode = function(callback)
			--: is(callback, Function({ Boolean }, {}))
			local current_value = nil --: is(current_value, Optional(Number))
			return event_loop.watch(function() return c.win_is_dark() ~= current_value end, function()
				current_value = c.win_is_dark()
				callback(current_value == 1)
			end)
		end,
		read_time_zone_file = read_time_zone_file,
		open_preview_cache = function(preview_options)
			--: is(preview_options, abilities.PreviewStoreOptions)
			local cache_folder_path, error_message = create_app_folder("cache")
			if not cache_folder_path then return nil, error_message end
			return thumbnails.create_thumbnail_cache({ files = disk_files, get_storage_properties = get_storage_properties, permanent_drives = preview_options.permanent_drives, memory = memory, event_loop = { now_ms = now_ms, schedule = event_loop.schedule }, now_unix_seconds = now_unix_seconds, root = cache_folder_path .. "/thumbnails", private_folder_path = cache_folder_path .. "/small looks",
				name = options.app_id, get_max_byte_count = preview_options.get_max_size_bytes, log = log })
		end,
		-- TODO: GetSystemPowerStatus, GetDiskFreeSpaceExW
		find_power_supply = function() return nil end,
		find_free_disk_bytes = function() return nil end,
		get_max_watched_folders = function() return nil end,
		create_disk_folders = function(is_low_priority)
			--: is(is_low_priority, Optional(Boolean))
			return disk_folders({ is_low_priority = is_low_priority, start_worker_process = start_worker_process, schedule = event_loop.schedule, now_ms = now_ms, watch_folder = file_watchers({ c = c, memory = memory, event_loop = event_loop }) })
		end,
		random_bytes = random_bytes,
		find_file_association = function(file_extensions)
			--: is(file_extensions, String)
			local program_path = options.root .. "/bin/pdog.exe"
			if not options.name or disk_files.find_file_type(program_path) ~= "file" then return nil end
			return { is_registered = function() return c.win_is_open_with(program_path) ~= 0 end, set_registered = function(is_registered)
				--: is(is_registered, Boolean)
				local has_succeeded, error_code = c.win_open_with(program_path, "Pandora's Glass", file_extensions, is_registered and 1 or 0)
				return has_succeeded ~= nil, not has_succeeded and error_message_from_code(error_code) or nil
			end }
		end,
		-- TODO: Set this to function() return require("windows.notification_icon")(c, memory, event_loop, now_ms) end after
		-- native/windows-x86_64/win.dll was built from the source with tray.c. Without win_tray_next, the program would end at its first
		-- wait.
		create_desktop_tray = nil,
		-- TODO: set_windows_hidden, below, to window_system.window_hiding.set_all_windows_hidden after native/windows-x86_64/win.dll was built
		-- from the source with win_window_set_hidden_by_program.
		-- The ACTIVATION_TOKEN of windows.window. win_only_one lets the instance that already runs activate its window.
		find_launch_token = function() return "windows" end,
		acquire_single_instance = function(instance_name, on_activated)
			--: is(instance_name, String); is(on_activated, Function({}, {}))
			local is_first, error_code = c.win_only_one(instance_name)
			if not is_first then return nil, "cannot see whether it runs already: " .. error_message_from_code(error_code) end
			if is_first == 0 then return nil, "it runs already" end
			local is_activation_pending = false
			return event_loop.watch(function()
				is_activation_pending = c.win_was_called() ~= 0 or is_activation_pending
				return is_activation_pending
			end, function()
				is_activation_pending = false
				on_activated()
			end)
		end,
		connect_accessibility_bus = function() return nil end,
		-- Not implemented for Windows. docs/windows.md describes what would provide them.
		serve_requests = nil, create_application_list = nil, create_screen_capturer = nil, create_command_runner = nil, open_disks = nil, user_font_folder_path = nil, gpu_selector = nil, set_termination_deferred = nil, lock_directory_exclusively = nil, installed_programs = nil, cpu_architecture = nil, connect_global_shortcuts = nil, libarchive = nil, set_3d_model_limits = nil, list_environment = nil,
		model_gpu_process = nil, open_url_with_default_app = nil, open_database = nil, pick_color = nil, create_process_listing = nil, read_3d_model = nil, set_windows_hidden = nil, sound_graph = nil, capture_all_screens = nil, create_terminal_process_starter = nil, list_desktop_windows = nil, image_encoder = nil,
		-- Windows has one clipboard, which windows.data_exchange handles, and keeps its content when a program ends.
		system_clipboards = nil, is_serving_clipboard = nil,
		-- These only exist on Linux.
		connect_dbus = nil, popup_mode_selector = nil,
	} --: is_whole(computer, abilities.Computer)
	return computer
end
