-- Everything that the program can use of the computer and its operating system. linux.system and windows.system implement it, and
-- platform.lua passes it to the program, which gives each part only what that part needs. There is no other way to get any of it.
local pixel_images = require("draw.pixel_image")
local request_socket = require("linux.request_socket")
local applications = require("applications.application")
local tray = require("tray.tray")
local libarchive = require("files.libarchive")
local screen_capture = require("screens.screen_capture")
local card_drawer = require("model_3d.card_drawer")
local gpu_list = require("gpu.gpu_list")
local syntax_highlighter = require("writing.syntax_highlighter")
local dbus = require("dbus.polled_connection")
local disk = require("disks.disk")
local previous_versions = require("files.previous_versions")
local index_process = require("search.index_process")
local video = require("video.video_reader")
local folders = require("folders.folder")
local disk_folder = require("folders.disk_folder")
local font_reader = require("font.font_reader")
local fonts = require("text.fonts")
local glyphs = require("text.glyphs")
local indexed_source = require("search.indexed_source")
local installed_programs = require("commands.installed_programs")
local global_shortcuts = require("keys.global_shortcuts")
local languages = require("writing.languages")
local previews = require("image.preview_cache")
local idle_garbage_collection = require("computer.idle_garbage_collection")
local memories = require("bind.memory")
local pixel_row_blenders = require("draw.pixel_row_blender")
local model_reader = require("model_3d.model_reader")
local file_system = require("files.file_system")
local app_folders = require("files.app_folders")
local other_windows = require("wayland.other_windows")
local open_pdf = require("pdf.open_pdf")
local image_encoder = require("image.image_encoder")
local image = require("image.image_reader")
local window_role = require("window.window_role")
local player = require("video.video_player")
local power_supply = require("power.power_supply")
local process_applications = require("processes.process_application")
local program_rows = require("processes.program_rows")
local networks = require("net.network")
local process_runner = require("commands.process_runner")
local save_queue = require("files.save_queue")
local server = require("web.server")
local services = require("dbus.service")
local sound_graph = require("audio_io.sound_graph")
local sound_output = require("audio_io.sound_output")
local video_source = require("video.media_source")
local sqlite = require("tables.sqlite")
--: local worker_processes = require("worker_process")
local desktop_window_positions = require("window.desktop_window_positions")
local permanent_drives = require("files.permanent_drives")
local stores = require("object_store.store")
local streams = require("net.streams")
local system_clipboard = require("clipboard.system_clipboard")
local terminals = require("terminals.starting")
local trash = require("files.trash")
local windows = require("window.window")

--: local AppFolder = app_folders.AppFolderKind
-- list(): Returns the graphics cards.
-- select_gpu(gpu, on_unusable): Selects the card that draws the windows, as in linux.gpu_process. Initially none does. Calls
--   on_unusable(reason, was_in_use) if it can't be used. was_in_use: It has drawn something, or an environment variable names it.
-- is_gpu_rendering(): Returns whether a card is drawing the windows now.
local GpuSelector = {} --: is_interface(GpuSelector)
function GpuSelector.list_gpus()
	--: returns(List(gpu_list.Card))
end
function GpuSelector.select_gpu(gpu_pci_id_or_mode, on_gpu_unusable)
	--: is(gpu_pci_id_or_mode, String)
	--: is(on_gpu_unusable, Function({ String, Boolean }, {}))
	--: returns()
end
function GpuSelector.is_gpu_rendering()
	--: returns(Boolean)
end
-- permanent_drives: The disks that the user has marked as permanent; nil if unknown. get_max_size_bytes(): Returns how much space the
-- program's previews may use.
--: PreviewStoreOptions = { permanent_drives = Optional(permanent_drives.PermanentDrives), get_max_size_bytes = Function({}, { Number }) }
--: is_data_type(PreviewStoreOptions)
-- usable_processor_count: The processors that this program may use, at least 1. free_memory_bytes: The memory that programs can still use
-- without displacing others.
--: AvailableCapacity = { usable_processor_count = Number, free_memory_bytes = Optional(Number) }
-- Whether the system's "Open with" offers this program for some types of files. set_registered(is_registered): Returns whether that worked,
-- and the error.
local FileAssociation = {} --: is_interface(FileAssociation)
function FileAssociation.is_registered()
	--: returns(Boolean)
end
function FileAssociation.set_registered(is_registered)
	--: is(is_registered, Boolean)
	--: returns(Boolean, Optional(String))
end

-- A field is only optional if one of the systems doesn't support it: it's nil then, never a function that does nothing. Each implementation
-- has to name the fields that it sets to nil, which is_whole checks.
--
-- Time and events:
-- now_ms(): A monotonic clock. now_unix_seconds(): Seconds since 1970-01-01.
-- read_time_zone_file(): Returns the time zone of this computer as a file of the IANA database (TZif, RFC 9636), for times.time_zones; nil
--   if unknown.
-- schedule(callback, time_ms): Calls callback once when now_ms() has reached this time, while the program waits; nil cancels it. A function
--   has only one time: a new one replaces it.
-- wait(timeout_ms): Waits for up to timeout_ms (-1: no limit) while handlers of sound, connections and so on run, and returns whether any
--   did. For programs without a window; with one, its poll does this. A handler can't call it. An error in a handler is raised here on
--   Linux. On Windows it's logged, and the handler isn't called again.
--
-- Memory (computer.idle_garbage_collection, bind.memory):
-- random(byte_count): Returns random bytes.
--
-- Environment and processes of this program:
-- list_environment(): Returns all variables as "NAME=value", to pass them on to another program.
-- locale: The user's, such as "ja_JP.UTF-8", or on Windows "ja-JP".
-- cpu_architecture: "x86_64" or "aarch64".
-- find_app_folder_path(folder): Returns the path of a folder that only this program uses, which may not exist, or nil and the error.
--   "state": must be kept. "cache": can be created again. "data": what the user keeps in the program. "settings".
--   create_app_folder(folder): Also creates it. If the system's folder isn't writable, both return its substitute (files.app_folders).
-- app_folders: nil on systems without such substitutes.
-- acquire_single_instance(name, on_other_start): As in linux.single_instance. serve_requests(path, on_request): As `serve` in
--   linux.request_socket.
-- find_launch_token(): Returns the token from the program that started this one, which allows its window to come to the front
--   (xdg_activation_v1), or nil.
-- set_termination_deferred(is_deferred): While it's deferred, a request to end the program waits.
-- lock_directory_exclusively(directory_path): Locks the directory for this process (flock(2)) until the returned function is called or the process ends, however
--   it ends. Returns nil if another process has the lock, or the directory can't be opened.
-- start_page_builder(output_path): Returns a stream to the process that writes the program of the web page to this file, or nil and the
--   error. The protocol is in lua/annotated_lua/page_companion.lua.
-- start_image_converter(jpeg_quality): Returns a stream to a new process that converts images (image.conversion_process), or nil and the
--   error. jpeg_quality: 1 to 100, for JPEGs that aren't made from another JPEG; nil: the encoder's default.
-- get_available_capacity(): Returns how much work the computer can do in addition.
--
-- Files and disks. get_folder(path) in the parameters returns the folders.folder.Folder at a path, as `at` of folders.disk_folder does.
-- replace_file(path, bytes), replace_file_without_sync(path, bytes): See files.file_system.
-- create_save_queue(on_write_failure_changed): Saves the program's own files without waiting for the disk (files.save_queue).
-- create_disk_folders(is_low_priority, on_entry_found): See folders.disk_folder. Gives access to all files, so it's only for the part of
--   the program that decides who may access what.
-- get_storage_properties(path, index_folder, permanent_drives): As search.indexed_source.GetStorageProperties.
-- find_free_disk_bytes(path): Returns how many bytes this user can still write there, or nil if unknown.
-- get_max_watched_folders(): Returns how many folders all programs of this user together can watch, or nil if unknown.
-- open_disks(get_folder): The disks of this computer, from UDisks (linux.local_disks). Connects to the system bus.
-- create_last_commit_source(get_folder): The content of files in the last commit of their Git repository.
-- open_object_store(path): Returns the manager of an object store, or nil and the error. Creates the file, but not its folder. Long
--   operations run in another process while the program waits (object_store.open_object_store).
-- open_index(path): Opens an index file for search.indexed_source. It's as private as the indexed content, so it has to be in a folder of
--   the user's cache that only the user can read. For content on an encrypted or removable disk, only create it if the user wants that
--   (search.indexes).
-- replace_database_file: object_store.replace_database_file; nil without SQLite.
-- start_computer_worker_process: see worker_process.lua.
-- open_database(path): Opens an SQLite database, which may be untrusted, in separate processes (linux.databases).
--
-- Images, video, documents and fonts:
-- open_image_source, read_image: `open` and `read` of image.image_reader, for images of every type. image_encoder: For the formats that
--   need a library.
-- open_preview_cache(options): The stored previews of files (image.preview_cache), or nil and the error.
-- open_video(source, callback): Opens a video or audio file (video.video_reader). The callback runs while the program waits.
-- play_video(film, options): Plays it (video.video_player) through sound_output_device.
-- pdf_support: Includes downloading the PDF library, which is needed once.
-- font_reader: For font files, not for the program's own fonts. fonts: Their `face` reads any file whose path it's given.
-- user_font_folder_path: Where fonts are installed for this user only; nil if that isn't possible. fontconfig reads it unless its
--   configuration was changed.
-- glyphs: For `replay` of draw.display_list.
-- read_3d_model(source, callback): Reads the model in a sandboxed process (model_3d.model_reader). The callback runs while the program
--   waits. Whoever receives the model has to close it.
-- set_3d_model_limits(max_memory_bytes, max_ms): Limits the memory and time for reading a model from now on.
-- model_gpu_process: A process with a graphics card that only draws 3D models.
-- languages: Those of the grammars that come with the program. create_syntax_highlighter(list_languages): Runs the grammars of the current
--   languages in separate processes.
--
-- Windows and the desktop:
-- open_window(options, role): Returns nil and the error if it failed. role: nil: an ordinary window. An event for one window ends the poll
--   of another.
-- find_window_role_error(role): Returns why no window can have this role, or nil.
-- get_desktop_window_service(): Returns nil if the desktop doesn't provide the positions of windows.
-- popup_mode_selector.select_popup_mode(mode): How controls beside a window are displayed. "popups". "part_of_window": As part of the
--   window, on desktops that provide the positions of windows. "by_desktop", the default: As "part_of_window" on desktops that draw popups
--   above all windows (popups_over_windows in wayland.window_positions), otherwise as popups.
-- set_windows_hidden(is_hidden, callback): Hides all windows of this program, or shows them where they were (linux.desktops).
--   Calls callback(has_succeeded, error).
-- list_desktop_windows(callback): Calls back with the windows of all programs, or with nil if the desktop doesn't provide them.
-- capture_all_screens(callback): Calls callback(images by screen name), or callback(nil, error).
-- create_screen_capturer(): Captures screens with wlr-screencopy. Its capabilities say what is possible here.
-- pick_color(callback): Lets the user pick a color anywhere on the screen. Calls callback(0xAARRGGBB), or callback(nil, error). The error
--   is nil if the user canceled.
-- system_clipboards: The clipboard for programs without the focus (linux.clipboards).
-- is_serving_clipboard(): Returns whether something that was copied in this program is still on the clipboard. Then the program has to keep
--   running without a window until another program copies something.
-- connect_global_shortcuts(): Shortcuts that work in all programs, through the desktop portal. Without a portal, subscribing to them is
--   interrupted.
-- subscribe_to_dark_mode(callback): Calls callback(is_dark) once that is known and whenever it changes. Never calls it if the desktop
--   doesn't provide it. Returns a function that unsubscribes.
-- subscribe_to_reduced_motion(callback): Calls callback(is_reduced) after each change. Until the first call, animations aren't reduced.
--   Returns a function that unsubscribes.
-- connect_accessibility_bus(): Returns a connection to the bus of screen readers, which the caller has to close, or nil if there is none.
-- open_url_with_default_app(url, callback): Calls callback(nil), or callback(error).
-- find_file_association(extensions): extensions: Such as "txt md". Returns nil if this isn't possible.
-- create_desktop_tray(): Whether the desktop displays the tray icons is unknown.
--
-- Sound:
-- sound_output_device: The user's sound server, which is only connected when something is played: PULSE_SERVER, or the default socket of
--   PulseAudio and PipeWire (audio_io.pulse_sound_output).
-- sound_graph: The user's PipeWire server (audio_io.pipewire_sound_graph), which is only connected on first use. The levels come through
--   its PulseAudio protocol (audio_io.pulse_peak_meters).
--
-- Network and D-Bus:
-- connect_dbus(bus): Returns a new connection. Whether the bus can be reached is only known later, from its state and the errors of the
--   calls.
-- network: All access to other computers. Without the library "tls", no secure connections are possible.
-- list_local_ip_addresses(): Returns the addresses at which other computers can reach this one.
-- listen_for_incoming_connections(port, on_connection, address): As linux.listeners describes `listen`. windows.network only listens on "localhost".
-- web_server: Serves pages to other devices. It only listens once something is served.
--
-- Other programs:
-- create_application_list(get_folder): The programs of the desktop's menu (applications.on_linux). It can only start what the desktop
--   entries name, not other commands.
-- installed_programs: Those in the PATH with which this program was started.
-- create_command_runner(bubblewrap_path): Starts programs in a sandbox (bubblewrap), where they can only read the system's programs and
--   libraries and what they are given. nil: without a sandbox, with all permissions of the user.
-- create_terminal_process_starter(): Starts programs in pseudoterminals, with all permissions of the user.
-- create_process_listing(get_interval_ms, find_process_application): Lists all processes that this user can see (linux.process_listing).
--   get_interval_ms(): Returns the time between two updates. find_process_application: See processes.process_application.
-- find_power_supply(): Returns nil if the system doesn't provide it.
local Computer = {} --: is_interface(Computer)
function Computer.now_ms()
	--: returns(Number)
end
function Computer.now_unix_seconds()
	--: returns(Number)
end
function Computer.read_time_zone_file()
	--: returns(Optional(String))
end
function Computer.random_bytes(byte_count)
	--: is(byte_count, Number)
	--: returns(String)
end
Computer.memory = {} --: is_interface_field(Computer.memory, memories.Memory)
Computer.pixel_row_blender = {} --: is_interface_field(Computer.pixel_row_blender, pixel_row_blenders.PixelRowBlender)
function Computer.schedule(scheduled_callback, callback_time_ms)
	--: is(scheduled_callback, Function({}, {}))
	--: is(callback_time_ms, Optional(Number))
	--: returns()
end
function Computer.wait_for_events(timeout_ms)
	--: is(timeout_ms, Number)
	--: returns(Boolean)
end
Computer.garbage_collection_scheduler = {} --: is_interface_field(Computer.garbage_collection_scheduler, idle_garbage_collection.GarbageCollectionScheduler)
function Computer.collect_garbage_for_ms(collection_duration_ms)
	--: is(collection_duration_ms, Number)
	--: returns(Boolean)
end
function Computer.set_frequent_garbage_collection(is_garbage_collection_frequent)
	--: is(is_garbage_collection_frequent, Boolean)
	--: returns()
end
function Computer.getenv(environment_variable_name)
	--: is(environment_variable_name, String)
	--: returns(Optional(String))
end
Computer.list_environment = {} --: is_interface_field(Computer.list_environment, Optional(Function({}, { List(String) })))
Computer.locale = {} --: is_interface_field(Computer.locale, String)
Computer.home_folder_path = {} --: is_interface_field(Computer.home_folder_path, String)
function Computer.find_app_folder_path(app_folder_kind)
	--: is(app_folder_kind, AppFolder)
	--: returns(Optional(String), Optional(String))
end
Computer.app_folders = {} --: is_interface_field(Computer.app_folders, Optional(app_folders.AppFolders))
function Computer.create_app_folder(app_folder_kind)
	--: is(app_folder_kind, AppFolder)
	--: returns(Optional(String), Optional(String))
end
function Computer.acquire_single_instance(instance_name, on_other_program_start)
	--: is(instance_name, String)
	--: is(on_other_program_start, Function({}, {}))
	--: returns(Optional(Function({}, {})), Optional(String))
end
Computer.serve_requests = {} --: is_interface_field(Computer.serve_requests, Optional(Function({ String, Function({ String, request_socket.RequestConnection }, {}) }, { Optional(Function({}, {})), Optional(String) })))
function Computer.find_launch_token()
	--: returns(Optional(String))
end
Computer.set_termination_deferred = {} --: is_interface_field(Computer.set_termination_deferred, Optional(Function({ Boolean }, {})))
Computer.lock_directory_exclusively = {} --: is_interface_field(Computer.lock_directory_exclusively, Optional(Function({ String }, { Optional(Function({}, {})) })))
function Computer.start_page_builder(output_path)
	--: is(output_path, String)
	--: returns(Optional(streams.Stream), Optional(String))
end
Computer.start_image_converter = {} --: is_interface_field(Computer.start_image_converter, Optional(Function({ Optional(Number) }, { Optional(streams.Stream), Optional(String) })))
Computer.get_available_capacity = {} --: is_interface_field(Computer.get_available_capacity, Optional(Function({}, { AvailableCapacity })))
Computer.files = {} --: is_interface_field(Computer.files, file_system.FileSystem)
function Computer.replace_file(file_path, file_bytes)
	--: is(file_path, String)
	--: is(file_bytes, String)
	--: returns(Optional(Boolean), Optional(String))
end
function Computer.replace_file_without_sync(file_path, file_bytes)
	--: is(file_path, String)
	--: is(file_bytes, String)
	--: returns(Optional(Boolean), Optional(String))
end
function Computer.create_save_queue(on_write_failure_changed)
	--: is(on_write_failure_changed, Optional(Function({ String, Boolean }, {})))
	--: returns(save_queue.SaveQueue)
end
function Computer.create_disk_folders(is_low_priority, on_entry_found)
	--: is(is_low_priority, Optional(Boolean))
	--: is(on_entry_found, Optional(Function({ String, file_system.FileStatus }, {})))
	--: returns(disk_folder.DiskFolders)
end
function Computer.create_trash(get_folder)
	--: is(get_folder, Function({ String }, { folders.Folder }))
	--: returns(trash.Trash)
end
Computer.get_storage_properties = {} --: is_interface_field(Computer.get_storage_properties, indexed_source.GetStorageProperties)
function Computer.find_free_disk_bytes(folder_path)
	--: is(folder_path, String)
	--: returns(Optional(Number))
end
function Computer.get_max_watched_folders()
	--: returns(Optional(Number))
end
Computer.open_disks = {} --: is_interface_field(Computer.open_disks, Optional(Function({ Function({ String }, { folders.Folder }) }, { disk.Disks })))
function Computer.create_last_commit_source(get_folder)
	--: is(get_folder, Function({ String }, { folders.Folder }))
	--: returns(previous_versions.PreviousVersionSource)
end
function Computer.open_object_store(object_store_path)
	--: is(object_store_path, String)
	--: returns(Optional(stores.StoreManager), Optional(String))
end
function Computer.open_index(index_file_path)
	--: is(index_file_path, String)
	--: returns(index_process.IndexFileClient)
end
Computer.replace_database_file = {} --: is_interface_field(Computer.replace_database_file, Optional(Function({ String, String, Function({ String }, {}) }, { Optional(Boolean), Optional(String) })))
Computer.open_database = {} --: is_interface_field(Computer.open_database, Optional(Function({ String }, { sqlite.DatabaseClient })))
Computer.start_computer_worker_process = {} --: is_interface_field(Computer.start_computer_worker_process, Optional(worker_processes.StartWorkerProcess))
Computer.libarchive = {} --: is_interface_field(Computer.libarchive, Optional(libarchive.Libarchive))
function Computer.open_image_source(image_media_source, on_image_opened, known_image_info)
	--: is(image_media_source, video_source.MediaSource)
	--: is(on_image_opened, image.ImageOpenedCallback)
	--: is(known_image_info, Optional(image.ImageInfo))
	--: returns(image.Request)
end
function Computer.read_image(image_media_source, image_read_options, on_image_read)
	--: is(image_media_source, video_source.MediaSource)
	--: is(image_read_options, image.ImageReadOptions)
	--: is(on_image_read, image.ImageReadCallback)
	--: returns(image.Request)
end
Computer.image_encoder = {} --: is_interface_field(Computer.image_encoder, Optional(image_encoder.ImageEncoder))
function Computer.open_preview_cache(preview_store_options)
	--: is(preview_store_options, PreviewStoreOptions)
	--: returns(Optional(previews.PreviewCache), Optional(String))
end
function Computer.open_video(video_media_source, on_video_opened)
	--: is(video_media_source, video_source.MediaSource)
	--: is(on_video_opened, video.VideoOpenedCallback)
	--: returns()
end
function Computer.play_video(opened_video, player_options)
	--: is(opened_video, video.OpenVideo)
	--: is(player_options, Optional(player.PlayerOptions))
	--: returns(player.Player)
end
Computer.pdf_support = {} --: is_interface_field(Computer.pdf_support, open_pdf.Opening)
Computer.font_reader = {} --: is_interface_field(Computer.font_reader, font_reader.FontReader)
Computer.read_3d_model = {} --: is_interface_field(Computer.read_3d_model, Optional(Function({ video_source.MediaSource, model_reader.ModelReadCallback }, { model_reader.Request })))
Computer.set_3d_model_limits = {} --: is_interface_field(Computer.set_3d_model_limits, Optional(Function({ Number, Number }, {})))
Computer.model_gpu_process = {} --: is_interface_field(Computer.model_gpu_process, Optional(card_drawer.Card))
Computer.syntax_languages = {} --: is_interface_field(Computer.syntax_languages, List(languages.Language))
function Computer.create_syntax_highlighter(list_languages)
	--: is(list_languages, Function({}, { List(languages.Language) }))
	--: returns(syntax_highlighter.SyntaxHighlighter)
end
Computer.fonts = {} --: is_interface_field(Computer.fonts, fonts.Fonts)
Computer.user_font_folder_path = {} --: is_interface_field(Computer.user_font_folder_path, Optional(String))
Computer.glyphs = {} --: is_interface_field(Computer.glyphs, glyphs.GlyphImages)
Computer.gpu_selector = {} --: is_interface_field(Computer.gpu_selector, Optional(GpuSelector))
function Computer.open_window(window_options, requested_window_role)
	--: is(window_options, windows.WindowOptions)
	--: is(requested_window_role, Optional(window_role.WindowRole))
	--: returns(Optional(windows.Window), Optional(String))
end
function Computer.find_window_role_error(requested_window_role)
	--: is(requested_window_role, window_role.WindowRole)
	--: returns(Optional(String))
end
function Computer.get_desktop_window_service()
	--: returns(Optional(desktop_window_positions.DesktopWindowService))
end
Computer.popup_mode_selector = {} --: is_interface_field(Computer.popup_mode_selector, Optional({ select_popup_mode = Function({ String }, {}) }))
Computer.set_windows_hidden = {} --: is_interface_field(Computer.set_windows_hidden, Optional(Function({ Boolean, Function({ Boolean, Optional(String) }, {}) }, {})))
Computer.list_desktop_windows = {} --: is_interface_field(Computer.list_desktop_windows, Optional(Function({ Function({ Optional(List(other_windows.WindowIdentity)) }, {}) }, {})))
Computer.capture_all_screens = {} --: is_interface_field(Computer.capture_all_screens, Optional(Function({ Function({ Optional(Map(String, pixel_images.PixelImage)), Optional(String) }, {}) }, {})))
Computer.create_screen_capturer = {} --: is_interface_field(Computer.create_screen_capturer, Optional(Function({}, { screen_capture.ScreenCapturer })))
Computer.pick_color = {} --: is_interface_field(Computer.pick_color, Optional(Function({ Function({ Optional(Number), Optional(String) }, {}) }, {})))
Computer.system_clipboards = {} --: is_interface_field(Computer.system_clipboards, Optional(system_clipboard.Clipboards))
Computer.is_serving_clipboard = {} --: is_interface_field(Computer.is_serving_clipboard, Optional(Function({}, { Boolean })))
Computer.connect_global_shortcuts = {} --: is_interface_field(Computer.connect_global_shortcuts, Optional(Function({}, { global_shortcuts.GlobalShortcuts })))
function Computer.subscribe_to_dark_mode(on_dark_mode_changed)
	--: is(on_dark_mode_changed, Function({ Boolean }, {}))
	--: returns(Function({}, {}))
end
function Computer.subscribe_to_reduced_motion(on_reduced_motion_changed)
	--: is(on_reduced_motion_changed, Function({ Boolean }, {}))
	--: returns(Function({}, {}))
end
function Computer.connect_accessibility_bus()
	--: returns(Optional(dbus.PolledConnection))
end
Computer.sound_output_device = {} --: is_interface_field(Computer.sound_output_device, sound_output.SoundOutput)
Computer.sound_graph = {} --: is_interface_field(Computer.sound_graph, Optional(sound_graph.SoundGraph))
Computer.connect_dbus = {} --: is_interface_field(Computer.connect_dbus, Optional(Function({ OneOf("session", "system") }, { services.Bus })))
Computer.network = {} --: is_interface_field(Computer.network, networks.Network)
function Computer.list_local_ip_addresses()
	--: returns(List(String))
end
function Computer.listen_for_incoming_connections(port, on_connection, address)
	--: is(port, Number); is(on_connection, Function({ server.Connection }, {})); is(address, Optional(String))
	--: returns(Optional(server.Listener), Optional(String))
end
Computer.web_server = {} --: is_interface_field(Computer.web_server, server.WebServer)
Computer.open_url_with_default_app = {} --: is_interface_field(Computer.open_url_with_default_app, Optional(Function({ String, Function({ Optional(String) }, {}) }, {})))
Computer.create_application_list = {} --: is_interface_field(Computer.create_application_list, Optional(Function({ Function({ String }, { folders.Folder }) }, { applications.Applications })))
Computer.find_file_association = {} --: is_interface_field(Computer.find_file_association, Optional(Function({ String }, { Optional(FileAssociation) })))
Computer.create_desktop_tray = {} --: is_interface_field(Computer.create_desktop_tray, Optional(Function({}, { tray.DesktopTray })))
Computer.installed_programs = {} --: is_interface_field(Computer.installed_programs, Optional(installed_programs.InstalledPrograms))
Computer.cpu_architecture = {} --: is_interface_field(Computer.cpu_architecture, Optional(String))
Computer.create_command_runner = {} --: is_interface_field(Computer.create_command_runner, Optional(Function({ Optional(String) }, { process_runner.ProgramOpener })))
Computer.create_terminal_process_starter = {} --: is_interface_field(Computer.create_terminal_process_starter, Optional(Function({}, { terminals.StartTerminalProcess })))
Computer.create_process_listing = {} --: is_interface_field(Computer.create_process_listing, Optional(Function({ Function({}, { Number }), process_applications.FindProcessApplication }, { program_rows.Listing })))
function Computer.find_power_supply()
	--: returns(Optional(power_supply.PowerSupply))
end
--: extends(Computer, pixel_row_blenders.PixelRowBlenderHolder); extends(Computer, idle_garbage_collection.GarbageCollectionSchedulerHolder)

return { GpuSelector = GpuSelector, FileAssociation = FileAssociation, Computer = Computer }
