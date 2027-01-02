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

-- The compilers of vector operations that access memory as memory_address_finder says, a bind.memory.MemoryAddressFinder: the plain
-- Lua one, and on x86-64 the SSE2 one. executable_memory: what the SSE2 one makes its functions with, by default the real one.
function M.vector_operation_compilers(memory_address_finder, executable_memory)
	local find_uint32_memory_address, find_bytes_memory_address = memory_address_finder.find_uint32_memory_address, memory_address_finder.find_bytes_memory_address
	local function load_pixel_row_function_factory(source) return assert(outside.compile(source, "=vector operation"))() end
	local plain = require("vector_operations.plain_lua_vector_operation_compiler").create_plain_lua_vector_operation_compiler({
		find_uint32_memory_address = find_uint32_memory_address, find_bytes_memory_address = find_bytes_memory_address,
		load_plain_lua_row_function_factory = load_pixel_row_function_factory, load_plain_lua_masked_row_function_factory = load_pixel_row_function_factory })
	local sse2 = M.architecture == "x86_64" and require("vector_operations.sse2_vector_operation_compiler").create_sse2_vector_operation_compiler({
		find_uint32_memory_address = find_uint32_memory_address, find_bytes_memory_address = find_bytes_memory_address,
		load_sse2_row_function_factory = load_pixel_row_function_factory, load_sse2_masked_row_function_factory = load_pixel_row_function_factory,
		executable_memory = executable_memory or outside.library("bind.raw_executable_memory")(outside.ffi), machine_code_calling_convention = "system_v",
		fallback_vector_operation_compiler = plain }) or nil
	return plain, sse2
end

-- The blender that raster surfaces on M.memory are made with, as the app makes it.
function parts.pixel_row_blender()
	local plain, sse2 = M.vector_operation_compilers(M.shared_bind)
	return require("draw.generated_pixel_row_blender").create_generated_pixel_row_blender(sse2 or plain)
end

-- Pixels between two pages that can't be read or written, so that an access past either end kills the process:
--   place_pixels(words, is_at_end) -> what stands for a UInt32s memory with this content, at the end or the start of the page
--   place_mask_bytes(mask_bytes, is_at_end) -> the same for a Bytes memory
--   find_uint32_memory_address, find_bytes_memory_address: for those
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
	function guarded.place_mask_bytes(mask_bytes, is_at_end)
		assert(#mask_bytes <= PAGE)
		local address = pages + PAGE + (is_at_end and PAGE - #mask_bytes or 0)
		for index, mask_byte in ipairs(mask_bytes) do address[index - 1] = mask_byte end
		return { address = address, mask_byte_count = #mask_bytes }
	end
	function guarded.find_uint32_memory_address(memory) return memory.address, memory.pixel_count, true end
	function guarded.find_bytes_memory_address(memory) return memory.address, memory.mask_byte_count, false end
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

-- Calls the function, which has to raise an error whose message contains expected_text.
function M.expect_call_to_fail_with_message_containing(expected_text, called_function, ...)
	local succeeded, error_value = pcall(called_function, ...)
	if succeeded then
		error("was let through, instead of: " .. expected_text, 2)
	elseif not tostring(error_value):find(expected_text, 1, true) then
		error("expected: " .. expected_text .. ", got: " .. tostring(error_value), 2)
	end
end

function M.encode_uint16_big_endian(number) return string.char(math.floor(number / 256) % 256, number % 256) end
function M.encode_uint32_big_endian(number)
	return M.encode_uint16_big_endian(math.floor(number / 65536)) .. M.encode_uint16_big_endian(number % 65536)
end

-- A controls.ItemSource of these texts, each its own key. get_name(text): by default the text.
function M.create_text_list_item_source(texts, get_name)
	return { count_items = function() return #texts end, find_key_at = function(index) return texts[index] end,
		find_index_of = function(key)
			for index, text in ipairs(texts) do
				if text == key then return index, true end
			end
			return 1, false
		end,
		get_name = get_name or function(key) return key end }
end

-- The paths of the programs with which a test drives a page: Bun, and the browser of browser_kind, "firefox" or "chromium".
function M.find_bun_and_browser_programs(browser_kind)
	local bun = M.program("BUN", "bun")
	return bun, browser_kind == "firefox" and M.program("FIREFOX", "firefox") or M.program("CHROMIUM", "chromium")
end

-- An idle_garbage_collection.LuaCollector that reports no memory in use, so that nothing is collected during a test.
local collector_without_memory_in_use = { get_memory_kb = function() return 0 end, run_step = function() return true end, get_completed_collection_count = function() return 0 end, collect_fully = function() end, set_pause = function() end,
	set_automatic_collection_threshold = function() end, discard_compiled_code = function() end }

-- A computer as linux.system makes it for an application without a window. log(message): what goes wrong.
function M.create_linux_computer_without_window(log)
	return require("linux.system").create_computer({ collector = collector_without_memory_in_use, create_dbus_bus = require("pdog.startup.dbus").create_dbus_bus, create_polled_dbus_connector = require("pdog.startup.dbus").create_polled_dbus_connector,
		create_shared_gpu_image_pool = require("linux.shared_gpu_image_pool").create_shared_gpu_image_pool,
		create_socket_event_loop = require("pdog.startup.socket_event_loop_implementation").create_socket_event_loop, create_image_encoder = require("pdog.startup.image_encoders").create_image_encoder,
		c = M.libc, harfbuzz_library = M.harfbuzz, memory = M.memory, pixel_row_blender = M.pixel_row_blender, architecture = M.architecture, getenv = function() end,
		root = M.root, app_id = "org.example.Test", log = log })
end

-- object_store.open_store's open(path), with its processes and clock in the world of neighbors.lua.
function M.create_object_store_opener_for_world(world)
	return require("object_store.open_store")({ start_worker_process = M.companions(world.sockets), memory = M.memory, library = M.sqlite, schedule = world.sockets.schedule, files = M.files,
		random_bytes = world.tools.random_bytes, now_unix_seconds = world.tools.now_unix_seconds, now_ms = world.tools.now_ms, log = function() end })
end

-- Opens the store at path with create_object_store_opener_for_world's open, as a program does that shares its store: it looks for others' changes before whatever it does.
-- -> the keeper, and the world's clock and scheduler for what uses the store.
function M.open_store_shared_with_other_programs(world, open, path)
	local keeper = assert(open(path))
	world.finally(keeper.close)
	return keeper, { now_ms = world.tools.now_ms, schedule = function(step, at) world.tools.schedule(function()
		keeper.detect_external_changes()
		step()
	end, at) end }
end

-- What becomes of plain data that is written down and read again.
function M.through_text(value)
	local plain = require("object_store.lua_table_text")
	return assert(plain.parse_value(plain.serialize_value(value)))
end

M.eq = require("pdog_tests.assert_values_are_identical")

return M
