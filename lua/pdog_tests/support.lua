-- What the tests are handed: the library's parts, built from the C libraries, and the fonts in the repository. It is itself
-- handed what lua/pdog_tests/run.lua has of the outside, and keeps the FFI from the tests.
--
-- Each part is made when a test first asks for it: what a test never asks for, it doesn't depend on.
local outside = ...
local root = outside.root

local M = { root = root, clock = outside.clock, collectgarbage = outside.collectgarbage, jit_flush = outside.jit_flush, sandbox = outside.sandbox,
	bytecode = outside.bytecode, library = outside.library, read = outside.read, remove = outside.remove, compile = outside.compile,
	architecture = outside.architecture, platform = "linux-" .. outside.architecture }

-- What a file of lua/pdog_tests/ returns when it's handed this table.
function M.load(path) return outside.load(path)(M) end

local native = root .. "/native/" .. M.platform .. "/"
M.HARFBUZZ, M.SQLITE = native .. "libharfbuzz.so", native .. "libsqlite.so"
M.BUNDLED = root .. "/data/fonts/MPLUS1p-Regular.ttf"
function M.test_font(name) return root .. "/data/tests/fonts/" .. name end
-- A face that has all weights and nothing but the letter I.
M.WEIGHTS = M.test_font("var.ttf")

local function make_bind()
	return require("bind.bind")({ ffi = outside.ffi, uncompiled = outside.jit_off, compile = outside.compile,
		read = outside.read, require = outside.library, platform = M.platform,
		provided = { ["libc.musl-" .. outside.architecture .. ".so.1"] = true } })
end
local function all(entry, path)
	if path then outside.note(path) end
	local library, problems = M.shared_bind.all(entry, path)
	return library or error(problems[1].file .. ": " .. problems[1].message)
end

local parts = {}
function parts.shared_bind() return make_bind() end
function parts.libraries() return require("bind.libraries")(root .. "/") end
function parts.memory() return M.shared_bind.memory end
-- lua/bind opens no library once C was called, so whoever asks for one opens all.
function parts.opened()
	return { libc = all(M.libraries.libc), harfbuzz = all(M.libraries.harfbuzz, M.HARFBUZZ), sqlite = all(M.libraries.sqlite, M.SQLITE) }
end
function parts.harfbuzz() return M.opened.harfbuzz end
function parts.sqlite() return M.opened.sqlite end
function parts.libc()
	local c = M.opened.libc
	-- Whatever is read or started past `read`, a test can depend on: see lua/pdog_tests/run.lua.
	local own = setmetatable({}, { __index = c })
	for _, name in ipairs({ "open", "open_O_CREAT", "opendir", "posix_spawn" }) do
		own[name] = function(...)
			outside.note_all()
			return c[name](...)
		end
	end
	return own
end
function parts.files() return require("linux.files")(M.libc, M.memory) end
function parts.now_ms() return require("linux.processes").create_process_functions(M.libc).now_ms end
function parts.zlib() return require("inflate")(M.memory) end
function parts.hb() return require("text.harfbuzz")(M.harfbuzz, M.memory) end
function parts.png() return require("draw.png_decoder")(M.memory, M.zlib) end
function parts.outline() return require("text.glyph_rasterizer")(M.memory) end
function parts.compositor() return M.load("compositor.lua") end
function parts.paint() return require("text.color_glyphs")(M.memory, M.outline, M.png) end
setmetatable(M, { __index = function(_, name)
	local value = parts[name] and parts[name]()
	M[name] = value
	return value
end })

-- What starts processes of our own: worker_process.lua's start.
function M.companions(sockets)
	return require("linux.worker_process").create_worker_process_starter({ c = M.libc, memory = M.memory, architecture = M.architecture, root = root, socket_event_loop = sockets, now_ms = M.now_ms })
end

-- What starts locked processes (sandboxed_process.process), as linux.system does it, and signal(process, number), for tests that do something to them. log(why): what goes wrong while they
-- tell something.
function M.locked(sockets, log)
	local c, last, pids = M.libc, nil, setmetatable({}, { __mode = "k" })
	local noting = setmetatable({ posix_spawn = function(...)
		local pid, why = c.posix_spawn(...)
		last = pid
		return pid, why
	end }, { __index = c })
	local start = require("sandboxed_process.process")({ start_process = require("linux.sandboxed_process").create_sandboxed_process_starter({ c = noting, memory = M.memory, architecture = M.architecture, root = root, socket_event_loop = sockets,
		read_file = function(path) return (M.files.read_file(path)) end, now_ms = M.now_ms }), schedule = sockets.schedule, now_ms = M.now_ms, log = log })
	return function(work)
		local process, why = start(work)
		if process then pids[process] = last end
		return process, why
	end, function(process, number) return c.kill(assert(pids[process]), number) end
end

-- lua/bind for its own tests, another than the one the library's parts were built with, and the entries of its libraries.
function M.bind()
	outside.note_all()
	M.made_bind = M.made_bind or make_bind()
	return M.made_bind, M.libraries
end

-- The compilers of vector operations that access memory as find_uint32_memory_address says: the plain Lua one, and on x86-64
-- the SSE2 one. executable_memory: what the SSE2 one makes its functions with, by default the real one.
function M.vector_operation_compilers(find_uint32_memory_address, executable_memory)
	local function load_pixel_row_function_factory(source) return assert(outside.compile(source, "=vector operation"))() end
	local plain = require("vector_operations.plain_lua_vector_operation_compiler").create_plain_lua_vector_operation_compiler({
		find_uint32_memory_address = find_uint32_memory_address, load_plain_lua_row_function_factory = load_pixel_row_function_factory })
	local sse2 = M.architecture == "x86_64" and require("vector_operations.sse2_vector_operation_compiler").create_sse2_vector_operation_compiler({
		find_uint32_memory_address = find_uint32_memory_address, load_sse2_row_function_factory = load_pixel_row_function_factory,
		executable_memory = executable_memory or outside.library("bind.raw_executable_memory")(outside.ffi), machine_code_calling_convention = "system_v",
		fallback_vector_operation_compiler = plain }) or nil
	return plain, sse2
end

-- The compiler for what is built on M.memory, and the function that raster surfaces are made with, as the app makes them.
function parts.vector_operation_compiler()
	local plain, sse2 = M.vector_operation_compilers(M.shared_bind.find_uint32_memory_address)
	return sse2 or plain
end
function M.blend_premultiplied_pixels_source_over(...)
	if not M.compiled_source_over_blending then
		M.compiled_source_over_blending = require("draw.premultiplied_source_over_blending").compile_premultiplied_source_over_blending(M.vector_operation_compiler)
	end
	return M.compiled_source_over_blending(...)
end

-- Pixels between two pages that can't be read or written, so that an access past either end kills the process:
--   place_pixels(words, is_at_end) -> what stands for a UInt32s memory with this content, at the end or the start of the page
--   find_uint32_memory_address: for those
function M.create_pixels_between_guard_pages()
	local ffi = outside.ffi
	ffi.cdef([==[
		void *guarded_pixels_mmap(void *address, size_t size, int protection, int flags, int fd, long offset) __asm__("mmap");
		int guarded_pixels_mprotect(void *address, size_t size, int protection) __asm__("mprotect");
	]==])
	local PAGE = 4096
	-- PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS
	local pages = ffi.cast("uint8_t *", ffi.C.guarded_pixels_mmap(nil, 3 * PAGE, 3, 0x22, -1, 0))
	assert(ffi.C.guarded_pixels_mprotect(pages, PAGE, 0) == 0 and ffi.C.guarded_pixels_mprotect(pages + 2 * PAGE, PAGE, 0) == 0)
	local guarded = {}
	function guarded.place_pixels(words, is_at_end)
		assert(4 * #words <= PAGE)
		local address = ffi.cast("uint32_t *", pages + PAGE + (is_at_end and PAGE - 4 * #words or 0))
		for index, word in ipairs(words) do address[index - 1] = word end
		return { address = address, pixel_count = #words }
	end
	function guarded.find_uint32_memory_address(memory) return memory.address, memory.pixel_count, true end
	return guarded
end

-- linux.sockets and linux.descriptors, which tell log what goes wrong.
function M.connections(log)
	local c = M.libc
	local sockets = require("linux.sockets").create_socket_event_loop(c, M.memory, log)
	local descriptors = require("linux.descriptors").create_descriptor_functions(c, M.memory, sockets.watch_descriptor)
	-- Two connected sockets.
	local function pair()
		local one, other = c.socketpair(c.AF_UNIX, c.SOCK_STREAM, 0)
		return sockets.socket_from_descriptor(assert(one)), sockets.socket_from_descriptor(other)
	end
	return sockets, descriptors, pair
end
function M.socket_pair()
	local _, _, pair = M.connections(error)
	return pair()
end
function M.is_close_on_exec(fd) return M.libc.fcntl_F_GETFD(fd) == M.libc.FD_CLOEXEC end

-- text.fonts for a user's locale, with system's fonts or none.
function M.fonts(locale, system)
	return require("text.fonts")({ harfbuzz = M.hb, files = M.files, locale = locale or "C", system_fonts = system })
end
function M.glyphs(budget) return require("text.glyphs")(M.outline, M.paint, budget or 2 ^ 24, M.memory) end
-- A layout style of the bundled font alone.
function M.style(size)
	local fonts = M.fonts()
	return { fonts = fonts.create_font_list({ assert(fonts.load_face(M.BUNDLED)) }), size = size or 16 }
end
-- The fonts for text of a weight.
local weighing
function M.weighing(weight)
	weighing = weighing or M.fonts()
	return weighing.create_font_list({ assert(weighing.load_face(M.WEIGHTS, 0, { wght = weight })) })
end

-- For windows whose tests don't depend on when memory is freed.
M.never_collecting_garbage_collection_scheduler = { record_user_activity = function() end, request_memory_release = function() end, collect_garbage_before_waiting = function(max_wait_ms) return max_wait_ms end }

-- What becomes of plain data that is written down and read again.
function M.through_text(value)
	local plain = require("object_store.lua_table_text")
	return assert(plain.parse_value(plain.serialize_value(value)))
end

function M.eq(got, want, what)
	if got ~= want then
		error((what and what .. ": " or "") .. "expected " .. tostring(want) .. ", got " .. tostring(got), 2)
	end
end

return M
