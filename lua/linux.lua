-- Opens the platform implementation for Linux. The only file there that takes the FFI, files and the environment from LuaJIT: it gives the
-- FFI and compiling to bind.bind, and the C libraries that it opens to linux.system, which makes everything else from them. Loaded by
-- lua/platform.lua, outside the sandbox and unchecked.
--
--   open(options) -> a computer.platform_interface Computer, as linux.system creates it
--
-- options: LinuxSystemOptions of linux.system without those that are set here, and:
--   libraries: names of further libraries of native/ (bind.libraries) to open, or nil. "sqlite" is needed for open_store. NAME=PATH opens
--     that file instead of the one in native/. With only_c, the result has them in `libraries`, by name.
--   only_c: returns only c, memory, architecture and libraries, for a process that needs no more (sandboxed_process/child_start.lua)
--   companion_of: returns a WorkerContext (worker_process.lua) or nil, then the libraries by name, and with the library "harfbuzz" also
--     open_pictures, that of linux.worker_images.
--   create_socket_event_loop: as in linux.socket_event_loop. Needed except with only_c
--   create_image_encoder: as in image.image_encoder. Needed except with only_c, and with companion_of only with "harfbuzz"
--   create_database_opener: that of linux.databases. With companion_of, the WorkerContext has open_worker_database only if it's given
--   process_name: the name that the kernel shows for this process, cut to 15 bytes (pdog.startup.process_names)
local ffi = require("ffi")
local child = require("sandboxed_process.child")
local process_startup = require("linux.process_startup")

return function(options)
	local architecture = assert(({ x64 = "x86_64", arm64 = "aarch64" })[jit.arch], "no native libraries for " .. jit.arch)
	local binder = require("bind.bind")({
		ffi = ffi, uncompiled = jit.off, compile = loadstring, require = _G.require, platform = "linux-" .. architecture,
		provided = { ["libc.musl-" .. architecture .. ".so.1"] = true },
		read = function(path)
			local file = io.open(path, "rb")
			local bytes = file and file:read("*a")
			if file then file:close() end
			return bytes
		end,
	})
	local libraries = require("bind.libraries")(options.root .. "/")
	-- All libraries have to be opened before any function is called, see bind.bind.
	local function open_library(library_entry, path)
		local library, problems = binder.all(library_entry, path)
		if not library then error(problems[1].file .. ": " .. problems[1].message, 0) end
		return library
	end
	local system_options = { c = open_library(libraries.libc), memory = binder.memory, map_shared_memory = binder.core.share, getenv = os.getenv, architecture = architecture }
	if not options.only_c and not options.companion_of then
		system_options.harfbuzz_library = open_library(libraries.harfbuzz, options.root .. "/native/linux-" .. architecture .. "/libharfbuzz.so")
	end
	local requested_libraries = {}
	for _, library_argument in ipairs(options.libraries or {}) do
		local name, path = library_argument:match("^([^=]*)=(.*)$")
		name = name or library_argument
		requested_libraries[name] = open_library(libraries[name], path or options.root .. "/native/linux-" .. architecture .. "/lib" .. name .. ".so")
	end
	-- The first call into C. No library may be opened after it.
	if options.process_name then process_startup.set_process_name(system_options.c, options.process_name) end
	if options.only_c then
		local opened = { c = system_options.c, memory = system_options.memory, architecture = architecture, libraries = requested_libraries } --: is(opened, child.OpenedLibraries)
		return opened
	end
	if options.companion_of then
		local worker_context, socket = require("linux.worker_process").create_worker_context(system_options.c, system_options.memory, tonumber(options.companion_of), architecture, options.root, options.create_socket_event_loop, options.create_database_opener)
		local open_pictures = nil
		if worker_context and requested_libraries.harfbuzz then
			open_pictures = function(image_options)
				return require("linux.worker_images").create_worker_images({ c = system_options.c, harfbuzz_library = requested_libraries.harfbuzz, memory = system_options.memory, architecture = architecture, root = options.root, socket_event_loop = socket, now_ms = worker_context.now_ms, now_unix_seconds = worker_context.now_unix_seconds, create_image_encoder = options.create_image_encoder }, image_options)
			end
		end
		return worker_context, requested_libraries, open_pictures
	end
	-- The functions that reach memory by address and that make machine code go to the compilers of lua/vector_operations only,
	-- so nobody else can choose the compiler: docs/c.md, "Security".
	local function load_vector_operation_source(source)
		return assert(loadstring(source, "=vector operation"))()
	end
	local vector_operation_compiler = require("vector_operations.plain_lua_vector_operation_compiler").create_plain_lua_vector_operation_compiler(
		{ find_uint32_memory_address = binder.find_uint32_memory_address, find_bytes_memory_address = binder.find_bytes_memory_address,
			load_plain_lua_row_function_factory = load_vector_operation_source, load_plain_lua_masked_row_function_factory = load_vector_operation_source })
	-- A process may run new machine code if LuaJIT may compile and the system lets memory become executable, which the
	-- compiler finds out each time.
	if jit.arch == "x64" and jit.status() then
		vector_operation_compiler = require("vector_operations.sse2_vector_operation_compiler").create_sse2_vector_operation_compiler(
			{ find_uint32_memory_address = binder.find_uint32_memory_address, find_bytes_memory_address = binder.find_bytes_memory_address,
				load_sse2_row_function_factory = load_vector_operation_source, load_sse2_masked_row_function_factory = load_vector_operation_source,
				executable_memory = require("bind.raw_executable_memory")(ffi), machine_code_calling_convention = "system_v",
				fallback_vector_operation_compiler = vector_operation_compiler })
	end
	system_options.pixel_row_blender = require("draw.generated_pixel_row_blender").create_generated_pixel_row_blender(vector_operation_compiler)
	for key, value in pairs(options) do system_options[key] = value end
	system_options.sqlite_library, system_options.tls_library = requested_libraries.sqlite, requested_libraries.tls
	system_options.create_shared_gpu_image_pool = require("linux.shared_gpu_image_pool").create_shared_gpu_image_pool
	system_options.create_wayland_gpu_image_buffers = require("wayland.dmabuf")
	local x11_desktops = require("linux.x11_desktop")
	local x11_window = require("x11.window")
	local x11_windows = require("x11.desktop_windows")
	local x11_screen_pictures = require("x11.screen_pictures")
	local x11_window_constructors = { create_x11_selections = require("x11.selections").create_selections,
		create_x11_drop_target = require("x11.drop_target").create_drop_target, create_x11_gpu_image_buffers = require("x11.dri3_image_buffers") }
	--: is(x11_window_constructors, x11_window.X11WindowConstructors)
	local x11_desktop_constructors = { open_window_on_x11_connection = function(connection, window_dependencies, window_options, window_role)
		return x11_window.open_window(x11_window_constructors, connection, window_dependencies, window_options, window_role)
	end, find_role_error_on_x11_desktop = x11_window.find_role_error, create_x11_window_service = x11_windows.create_desktop_window_service,
		list_windows_on_x11_connection = x11_windows.list_desktop_windows,
		capture_screens_on_x11_connection = x11_screen_pictures.capture_screens,
		create_x11_screen_capturer = x11_screen_pictures.create_screen_capturer }
	--: is(x11_desktop_constructors, x11_desktops.X11DesktopConstructors)
	system_options.create_x11_desktop = function(window_dependencies, x11_server_connector)
		return x11_desktops.create_x11_desktop(x11_desktop_constructors, window_dependencies, x11_server_connector)
	end
	return require("linux.system").create_computer(system_options)
end
