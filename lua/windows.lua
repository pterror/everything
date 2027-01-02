-- Opens the platform implementation for Windows, as lua/linux.lua does for Linux, which describes the options and results. This is the only
-- file for Windows that takes the FFI, files and the environment from LuaJIT. Loaded by lua/platform.lua, outside the sandbox and
-- unchecked.
local ffi = require("ffi")
local child = require("sandboxed_process.child")

return function(options)
	assert(jit.arch == "x64", "no native libraries for " .. jit.arch)
	local platform = "windows-x86_64"
	-- The system libraries that every Windows has, named as in import tables, in lowercase.
	local provided = {}
	for name in ("advapi32 bcrypt crypt32 dwmapi gdi32 imm32 kernel32 msvcrt mswsock ntdll ole32 shell32 shlwapi user32 userenv ws2_32"):gmatch("%S+") do provided[name .. ".dll"] = true end
	local binder = require("bind.bind")({
		ffi = ffi, uncompiled = jit.off, compile = loadstring, require = _G.require, platform = platform, provided = provided,
		read = function(path)
			local file = io.open(path, "rb")
			local bytes = file and file:read("*a")
			if file then file:close() end
			return bytes
		end,
	})
	local libraries = require("bind.libraries")(options.root .. "/")
	-- All libraries have to be opened before any function is called, see bind.bind.
	local function open_library(name, path)
		local library, problems = binder.all(libraries[name], path or options.root .. "/native/" .. platform .. "/" .. name .. ".dll")
		if not library then error(problems[1].file .. ": " .. problems[1].message, 0) end
		return library
	end
	-- A sandboxed process (windows.sandboxed_process_child) can't load libraries that need windows.
	if options.only_c then
		local requested_libraries = {}
		for _, library_argument in ipairs(options.libraries or {}) do
			local name, path = library_argument:match("^([^=]*)=(.*)$")
			requested_libraries[name or library_argument] = open_library(name or library_argument, path)
		end
		local opened = { c = open_library("shut"), memory = binder.memory, architecture = nil, libraries = requested_libraries } --: is(opened, child.OpenedLibraries)
		return opened
	end
	local system_options = { c = open_library("win"), memory = binder.memory, getenv = os.getenv }
	if not options.companion_of then system_options.hb = open_library("harfbuzz") end
	local requested_libraries = {}
	for _, name in ipairs(options.libraries or {}) do requested_libraries[name] = open_library(name) end
	if options.companion_of then
		local worker_context = require("windows.worker_process").create_worker_context(system_options.c, system_options.memory, assert(require("windows.buffer_strings")(system_options.c, system_options.memory).path_from_native_path(options.root)))
		return worker_context, requested_libraries
	end
	local buffer_strings = require("windows.buffer_strings")(system_options.c, system_options.memory)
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
				executable_memory = require("bind.raw_executable_memory")(ffi), machine_code_calling_convention = "windows_x64",
				fallback_vector_operation_compiler = vector_operation_compiler })
	end
	system_options.pixel_row_blender = require("draw.generated_pixel_row_blender").create_generated_pixel_row_blender(vector_operation_compiler)
	for key, value in pairs(options) do system_options[key] = value end
	system_options.sqlite, system_options.tls = requested_libraries.sqlite, requested_libraries.tls
	system_options.root = assert(buffer_strings.path_from_native_path(options.root))
	return require("windows.system")(system_options)
end
