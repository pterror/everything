-- lua/bind with the C library and HarfBuzz: that calls work, and that each way to misuse memory or files is refused which
-- was found while it was designed. lua/pdog_tests/all.lua has the tests that take longer or need a compiler.
local support = ...
local eq = support.eq
local bind, libraries = support.bind()
local view = bind.memory.view
local collectgarbage = support.collectgarbage

local function load(entry, names, path)
	local list = {}
	for name in names:gmatch("%S+") do
		list[#list + 1] = name
	end
	-- Tests load at any time.
	bind.core.state.is_in_use = false
	local functions, new, constants = bind.load(entry, list, path)
	if not functions then
		error(new[1].message .. " " .. (new[1].places[1] and new[1].places[1].message or ""), 2)
	end
	return functions, new, constants
end

local c, new, K = load(libraries.libc, [[open open.O_CREAT close read write pread pwrite lseek unlink mkdir getcwd stat access readlink
	pipe2 socketpair sendmsg recvmsg memfd_create fcntl.F_GETFL fcntl.F_SETFL opendir readdir closedir getpid poll
	clock_gettime sigemptyset sigaddset sigismember socket connect
	O_RDONLY O_WRONLY O_RDWR O_CREAT O_EXCL O_TRUNC O_CLOEXEC O_DIRECTORY O_NONBLOCK O_TMPFILE O_DIRECT EEXIST ENOENT EBADF ECONNREFUSED EINVAL MFD_CLOEXEC S_IFMT
	AF_UNIX SOCK_STREAM SOCK_CLOEXEC CLOCK_MONOTONIC POLLIN SIGTERM SIGINT]])

local entry = {}
for key, value in pairs(libraries.harfbuzz) do
	entry[key] = value
end
entry.claims = { entry.claims[1], entry.claims[2], support.root .. "/data/tests/bind/harfbuzz.claims" }
local HARFBUZZ = [[hb_blob_create.HB_MEMORY_MODE_READONLY hb_blob_create.HB_MEMORY_MODE_DUPLICATE hb_blob_destroy hb_blob_get_data
	hb_face_create hb_face_destroy hb_face_get_upem hb_face_get_glyph_count hb_face_reference_table hb_face_builder_create
	hb_face_builder_add_table hb_face_collect_unicodes hb_font_create hb_font_destroy hb_font_set_scale hb_font_set_variations
	hb_font_set_synthetic_bold hb_font_get_nominal_glyph hb_font_get_glyph_extents hb_font_paint_glyph_or_fail
	hb_font_draw_glyph_or_fail hb_buffer_create hb_buffer_destroy hb_buffer_add_utf8 hb_buffer_set_direction
	hb_buffer_set_script hb_buffer_set_language hb_buffer_set_cluster_level hb_buffer_guess_segment_properties hb_shape
	hb_buffer_get_glyph_infos hb_buffer_get_glyph_positions hb_glyph_info_get_glyph_flags hb_set_create hb_set_next_range
	hb_language_from_string hb_language_to_string hb_script_from_string hb_direction_from_string hb_ot_name_list_names
	hb_ot_name_get_utf8 hb_paint_funcs_create hb_paint_funcs_destroy_missing]]
HARFBUZZ = HARFBUZZ:gsub(" hb_paint_funcs_destroy_missing", "") .. [[ hb_paint_funcs_set_push_clip_glyph_func
	hb_paint_funcs_set_image_func hb_paint_funcs_set_linear_gradient_func hb_color_line_get_color_stops
	hb_draw_funcs_create hb_draw_funcs_set_move_to_func hb_draw_funcs_set_line_to_func
	HB_BUFFER_CLUSTER_LEVEL_MONOTONE_GRAPHEMES]]
local h, hnew, H = load(entry, HARFBUZZ, support.HARFBUZZ)

-- bind.library of the header "x.h" and the claims "x.claims", which are texts in test_files.
local function load_bind_library_from_test_files(test_files)
	return support.library("bind.library")({ name = "x", version = "x 1", headers = { "x.h" }, directories = { "" },
		defines = {}, claims = { "x.claims" }, root = "", kept = "", builds = {} }, function(path) return test_files[path] end, "linux-x86_64")
end

local refused = support.expect_call_to_fail_with_message_containing

-- Compiled code keeps objects that it has seen alive.
local function clean()
	support.jit_flush()
	for _ = 1, 4 do
		collectgarbage()
		bind.count()
	end
	return bind.count()
end

-- Runs f, and expects that no object is left.
local function balanced(f)
	local before = clean()
	f()
	eq(clean(), before)
end

local function tag(s)
	local one, two, three, four = s:byte(1, 4)
	return one * 2 ^ 24 + two * 2 ^ 16 + three * 2 ^ 8 + four
end

local T = {}

-- Memory ---------------------------------------------------------------------------------------------------------------

T["memory checks its range"] = function()
	local bytes = new.Bytes(4)
	eq(bytes:size(), 4)
	eq(bytes:get(3), 0)
	bytes:set(3, 200)
	eq(bytes:get(3), 200)
	for _, index in ipairs({ -1, 4, 2 ^ 31, 2 ^ 32, 2 ^ 53, 1 / 0, -1 / 0, 0 / 0 }) do
		refused("index ", bytes.get, bytes, index)
		refused("index ", bytes.set, bytes, index, 1)
	end
	refused("elements from", bytes.subarray, bytes, 2, 3)
	refused("elements from", bytes.subarray, bytes, 0 / 0, 1)
	refused("elements from", bytes.subarray, bytes, 1, 0 / 0)
	refused("elements from", bytes.write_string, bytes, 1, "four")
	refused("elements from", bytes.text, bytes, -1, 2)
	refused("can't have a size", new.Bytes, -1)
	refused("can't have a size", new.Bytes, 0 / 0)
	refused("can't have a size", new.Bytes, 2 ^ 31)
	refused("can't have a size", new.stat, 2 ^ 31 / 100)
	eq(new.Bytes(0):size(), 0)
	local large = new.Int64s(1)
	large:set(0, -2 ^ 53 + 1)
	eq(large:get(0), -2 ^ 53 + 1)
	large:set(0, 2 ^ 53)
	refused("too large for a Number", large.get, large, 0)
	-- The smallest is the only one that is given beyond that.
	large:bytes():set(0, 0)
	large:bytes():set(6, 0)
	large:bytes():set(7, 128)
	eq(large:get(0), -2 ^ 63)
	large:bytes():set(0, 1)
	refused("too large for a Number", large.get, large, 0)
	local unsigned = new.UInt64s(1)
	unsigned:bytes():set(7, 128)
	refused("too large for a Number", unsigned.get, unsigned, 0)
end

T["memory: a part keeps the whole, and is the same bytes"] = function()
	local part = new.Bytes(100000):subarray(50000, 3)
	collectgarbage()
	part:write_string(0, "abc")
	local again = part:subarray(1, 2)
	eq(again:text(0, 2), "bc")
	again:set(0, 65)
	eq(part:text(0, 3), "aAc")
	part:copy(1, part, 0, 2)
	eq(part:text(0, 3), "aaA")
	local long = new.Bytes(1000)
	for index = 0, 999 do
		long:set(index, index % 251)
	end
	local before = long:text(0, 1000)
	long:copy(1, long, 0, 999)
	eq(long:text(1, 999), before:sub(1, 999))
	before = long:text(0, 1000)
	long:copy(0, long, 1, 999)
	eq(long:text(0, 999), before:sub(2))
	-- The same with structs.
	local times = new.timespec(400)
	for index = 0, 399 do
		times:set_tv_sec(index, index)
	end
	times:copy(1, times, 0, 399)
	for index = 1, 399 do
		eq(times:get_tv_sec(index), index - 1)
	end
end

T["memory: a String can only be read"] = function()
	local text = view("text")
	eq(text:text(1, 2), "ex")
	refused("can only be read", text.set, text, 0, 1)
	refused("can only be read", text.write_string, text, 0, "x")
	refused("can only be read", text.copy, text, 0, text, 1, 1)
	local fd = c.open("/dev/zero", K.O_RDONLY)
	refused("can only be read", c.read, fd, text)
	refused("can only be read", c.read, fd, text:subarray(0, 2))
	refused("can only be read", c.read, fd, text:bytes())
end

T["structs check numbers"] = function()
	local time = new.timespec(1)
	refused("a whole number", time.set_tv_nsec, time, 0, 2 ^ 54)
	refused("a whole number", time.set_tv_nsec, time, 0, 0.5)
	refused("index ", time.set_tv_sec, time, 1, 0)
end

T["an address of a socket is bytes, and as long as they are"] = function()
	local fd = assert(c.socket(K.AF_UNIX, K.SOCK_STREAM + K.SOCK_CLOEXEC, 0))
	local ok, errno = c.connect(fd, view("\1\0/nowhere\0"))
	eq(ok, false)
	eq(errno, K.ENOENT)
	ok, errno = c.connect(fd, view("\1\0\0bind_test." .. c.getpid()))
	eq(ok, false)
	eq(errno, K.ECONNREFUSED)
	ok, errno = c.connect(fd, view(("x"):rep(1000)))
	eq(ok, false)
	eq(errno, K.EINVAL)
	refused("Descriptor expected", c.connect, 3, view("\1\0/nowhere\0"))
	assert(c.close(fd))
	-- Bluetooth, and UDP.
	refused("one of the allowed values", c.socket, 31, K.SOCK_STREAM, 0)
	refused("only allowed flags", c.socket, 2, 2, 0)
end

T["a socket that listens: no address of the other side, two options, and room for an address"] = function()
	local s, _, L = load(libraries.libc, [[bind listen accept4 getsockname
		setsockopt.SO_REUSEADDR setsockopt.TCP_NODELAY SOL_SOCKET SO_REUSEADDR IPPROTO_TCP TCP_NODELAY SOCK_CLOEXEC AF_INET ENOTSOCK]])
	local fd = assert(c.socket(L.AF_INET, K.SOCK_STREAM + K.SOCK_CLOEXEC, 0))
	for _, one in ipairs({ { s.setsockopt_SO_REUSEADDR, L.SOL_SOCKET, L.IPPROTO_TCP }, { s.setsockopt_TCP_NODELAY, L.IPPROTO_TCP, L.SOL_SOCKET } }) do
		local set, level, other = unpack(one)
		eq(set(fd, level, view("\1\0\0\0")), 0)
		eq(select(2, set(fd, level, view("\1"))), K.EINVAL)
		-- The same number means something else there.
		refused("one of the allowed values", set, fd, other, view("\1\0\0\0"))
	end
	-- Others aren't there: the value of SO_ATTACH_FILTER has an address in it.
	local ok, why = pcall(load, libraries.libc, "setsockopt")
	eq(ok, false) assert(tostring(why):find("safe for `level`", 1, true), why)
	eq(s.bind(fd, view("\2\0\0\0\127\0\0\1" .. ("\0"):rep(8))), true)
	eq(s.listen(fd, 1), true)
	local room = new.Bytes(100)
	eq(s.getsockname(fd, room), 16)
	eq(room:text(4, 4), "\127\0\0\1")
	-- C says how long the address is, also if it wrote less.
	refused("more than there was room for", s.getsockname, fd, new.Bytes(8))
	refused("only allowed flags", s.accept4, fd, 1)
	assert(c.close(fd))
	local file = c.open(support.root .. "/lua/path.lua", K.O_RDONLY)
	eq(select(2, s.accept4(file, L.SOCK_CLOEXEC)), L.ENOTSOCK)
	assert(c.close(file))
end

T["pread and pwrite leave the offset"] = function()
	local fd = assert(c.memfd_create("bind_test", K.MFD_CLOEXEC))
	eq(c.pwrite(fd, view("hello"), 3), 5)
	local room = bind.memory.Bytes(10)
	eq(c.pread(fd, room, 0), 8)
	eq(room:text(0, 8), "\0\0\0hello")
	eq(c.read(fd, room), 8)
	eq(c.pread(fd, room, 8), 0)
	local got, errno = c.pread(fd, room, -1)
	eq(got, nil)
	eq(errno, K.EINVAL)
	refused("can only be read", c.pread, fd, view("abc"), 0)
	assert(c.close(fd))
	fd = assert(c.open("/dev/zero", K.O_RDONLY))
	got, errno = c.pwrite(fd, view("x"), 0)
	eq(got, nil)
	eq(errno, K.EBADF)
	assert(c.close(fd))
end

-- Files ----------------------------------------------------------------------------------------------------------------

T["files: only new ones are written"] = function()
	local path = "/tmp/bind_test." .. c.getpid()
	local create = K.O_CREAT + K.O_EXCL + K.O_WRONLY + K.O_CLOEXEC
	refused("only allowed flags", c.open, path, K.O_CREAT + K.O_WRONLY)
	refused("only allowed flags", c.open, "/tmp", K.O_TMPFILE)
	refused("only allowed flags", c.open, "/proc/self/mem", K.O_WRONLY)
	refused("only allowed flags", c.open, "/proc/self/mem", K.O_RDWR)
	refused("only allowed flags", c.open, "/tmp", 2 ^ 26)
	refused("all required flags expected", c.open_O_CREAT, path, K.O_CREAT + K.O_WRONLY, 384)
	refused("only allowed flags", c.open_O_CREAT, path, create + K.O_TRUNC, 384)
	refused("only allowed flags", c.open_O_CREAT, path, create, 3583)
	refused("only allowed flags", c.mkdir, path, 2559)
	refused("zero", c.open, "a\0b", K.O_RDONLY)
	refused("a whole number", c.open, path, 0.5)
	local fd = assert(c.open_O_CREAT(path, create, 384))
	eq(c.write(fd, view("hello")), 5)
	-- The kernel refuses this one.
	local written, why = c.write(assert(c.open(path, K.O_RDONLY)), view("x"))
	eq(written, nil)
	eq(why, K.EBADF)
	local file, reason = c.open_O_CREAT(path, create, 384)
	eq(file, nil)
	eq(reason, K.EEXIST)
	local status = new.stat(1)
	eq(c.stat(path, status), true)
	eq(status:get_st_size(0), 5)
	eq(c.unlink(path), true)
	file, reason = c.open(path, K.O_RDONLY)
	eq(reason, K.ENOENT)
	refused("only allowed flags", c.fcntl_F_SETFL, fd, K.O_DIRECT)
end

T["files: a closed Descriptor can't be used, and its number is given away once"] = function()
	local fd = assert(c.open("/dev/null", K.O_RDONLY))
	eq(fd:is_open(), true)
	eq(c.close(fd), true)
	eq(fd:is_open(), false)
	local other = assert(c.open("/dev/zero", K.O_RDONLY))
	refused("is closed", c.close, fd)
	refused("is closed", c.read, fd, new.Bytes(1))
	eq(c.read(other, new.Bytes(3)), 3)
end

-- How many descriptors this process has open.
local function count_open()
	local directory, count = assert(c.opendir("/proc/self/fd")), 0
	while c.readdir(directory) do
		count = count + 1
	end
	c.closedir(directory)
	return count
end

T["files: those that nobody has are closed"] = function()
	clean()
	local opened = count_open()
	balanced(function()
		for _ = 1, 3000 do
			assert(c.open("/dev/null", K.O_RDONLY))
		end
		-- The next call that makes something is enough.
		collectgarbage()
		eq(count_open() <= opened + 1, true)
	end)
end

T["files: a directory"] = function()
	local directory = assert(c.opendir(support.root .. "/lua/bind"))
	local names = {}
	while true do
		local one, reason = c.readdir(directory)
		if not one then
			eq(reason, nil)
			break
		end
		names[one:get_d_name(0)] = true
	end
	eq(names["core.lua"], true)
	eq(c.closedir(directory), true)
	refused("is closed", c.readdir, directory)
	local missing, reason = c.opendir("/nowhere")
	eq(missing, nil)
	eq(reason, K.ENOENT)
end

T["descriptors go through a socket"] = function()
	clean()
	local opened = count_open()
	balanced(function()
		local left, right = c.socketpair(K.AF_UNIX, K.SOCK_STREAM + K.SOCK_CLOEXEC, 0)
		local read_end, write_end = c.pipe2(K.O_CLOEXEC)
		local memory = assert(c.memfd_create("test", 0))
		local message, pieces, control = new.msghdr(1), new.iovec(2), new.cmsghdr(3)
		refused("msg_iov has to be set", c.sendmsg, left, message, 0)
		message:set_msg_iov(0, pieces)
		refused("iov_base has to be set", c.sendmsg, left, message, 0)
		pieces:set_iov_base(0, view("he"):bytes())
		pieces:set_iov_base(1, view("llo"))
		message:set_msg_iov(0, pieces)
		control:set_handles({ write_end, memory })
		message:set_msg_control(0, control)
		eq(c.sendmsg(left, message, 0), 5)
		c.close(write_end)
		c.close(memory)

		local first, second = new.Bytes(3), new.Bytes(10)
		pieces:set_iov_base(0, first)
		pieces:set_iov_base(1, second)
		eq(c.recvmsg(right, message, 0), 5)
		eq(first:text(0, 3) .. second:text(0, 3), "hello\0")
		local handles = control:get_handles()
		eq(#handles, 2)
		eq(c.write(handles[1], view("through")), 7)
		refused("this Descriptor can only be read", c.write, handles[2], view("no"))
		local bytes = new.Bytes(20)
		eq(c.read(read_end, bytes), 7)
		eq(bytes:text(0, 7), "through")
		-- Nothing is received the second time, and the old ones aren't there again.
		assert(c.write(left, view("x")))
		eq(c.recvmsg(right, message, 0), 1)
		eq(#control:get_handles(), 0)
		pieces:set_iov_base(1, view("read only"))
		refused("can only be read", c.recvmsg, right, message, 0)
		control:set_handles({ handles[1] })
		c.close(handles[1])
		refused("is closed", c.sendmsg, left, message, 0)
	end)
	eq(count_open(), opened)
end

T["poll has handles in a struct"] = function()
	local read_end, write_end = c.pipe2(0)
	local list = new.pollfd(2)
	list:set_fd(0, read_end)
	list:set_events(0, K.POLLIN)
	eq(c.poll(list, 0), 0)
	assert(c.write(write_end, view("x")))
	eq(c.poll(list, 0), 1)
	eq(list:get_revents(0), K.POLLIN)
	eq(list:get_fd(0), read_end)
	c.close(read_end)
	refused("is closed", c.poll, list, 0)
end

T["a set of signals"] = function()
	local set = new.sigset_t(1)
	eq(c.sigemptyset(set), true)
	eq(c.sigaddset(set, K.SIGTERM), true)
	eq(c.sigismember(set, K.SIGTERM), 1)
	eq(c.sigismember(set, K.SIGINT), 0)
	refused("at least 1", c.sigemptyset, new.sigset_t(0))
end

-- HarfBuzz -------------------------------------------------------------------------------------------------------------

local be16, be32 = support.encode_uint16_big_endian, support.encode_uint32_big_endian

-- A font with one glyph that is an image, of 2 by 2 pixels.
local function image_font()
	local png = "\137PNG\r\n\26\n" .. be32(13) .. "IHDR" .. be32(2) .. be32(2) .. "\8\6\0\0\0" .. be32(0) .. ("data"):rep(50)
	local glyph = be16(0) .. be16(0) .. "png " .. png
	local strike = be16(16) .. be16(72) .. be32(12) .. be32(12 + #glyph) .. glyph
	local builder = h.hb_face_builder_create()
	local tables = {
		head = be32(65536) .. be32(65536) .. be32(0) .. be32(0x5F0F3CF5) .. be16(0) .. be16(1000) .. ("\0"):rep(16)
			.. ("\0"):rep(18),
		maxp = be32(65536) .. be16(1) .. ("\0"):rep(26),
		hhea = be32(65536) .. ("\0"):rep(30) .. be16(1),
		hmtx = be16(1000) .. be16(0),
		sbix = be16(1) .. be16(1) .. be32(1) .. be32(12) .. strike,
	}
	for name, bytes in pairs(tables) do
		h.hb_face_builder_add_table(builder, tag(name), h.hb_blob_create_HB_MEMORY_MODE_DUPLICATE(view(bytes)))
	end
	return h.hb_font_create(builder), png
end

local function open_font(path)
	local blob = h.hb_blob_create_HB_MEMORY_MODE_READONLY(view(support.read(path)))
	local face = h.hb_face_create(blob, 0)
	return h.hb_font_create(face), face, blob
end

-- And text.harfbuzz gives what HarfBuzz does.
T["harfbuzz shapes"] = function()
	local font = open_font(support.BUNDLED)
	local text = "Hello, offline Tür (12½)"
	local buffer = h.hb_buffer_create()
	h.hb_buffer_add_utf8(buffer, view(text), 0, #text)
	h.hb_buffer_set_direction(buffer, h.hb_direction_from_string(view("ltr")))
	h.hb_buffer_set_cluster_level(buffer, H.HB_BUFFER_CLUSTER_LEVEL_MONOTONE_GRAPHEMES)
	h.hb_buffer_guess_segment_properties(buffer)
	h.hb_shape(font, buffer, nil)
	local infos, positions = h.hb_buffer_get_glyph_infos(buffer), h.hb_buffer_get_glyph_positions(buffer)
	eq(infos:size(), 22, "24 characters, of which ffl is one glyph")
	eq(infos:get_codepoint(0), (h.hb_font_get_nominal_glyph(font, 0x48)))
	local face = support.hb.create_face(support.memory.view(support.read(support.BUNDLED)), 0)
	local index = 0
	support.hb.create_font(face, 1000):shape(text, 0, #text, false, nil, nil, function(gid, cluster, adv, _, _, unsafe)
		eq(gid, infos:get_codepoint(index))
		eq(cluster, infos:get_cluster(index))
		eq(adv, positions:get_x_advance(index))
		eq(unsafe, h.hb_glyph_info_get_glyph_flags(infos:subarray(index, 1)) % 2 == 1)
		index = index + 1
	end)
	eq(index, infos:size())
	-- They are copies, so changing the buffer doesn't matter.
	local first = infos:get_codepoint(0)
	h.hb_buffer_destroy(buffer)
	eq(infos:get_codepoint(0), first)
	refused("a whole number", h.hb_buffer_add_utf8, h.hb_buffer_create(), view(text), 0, 2 ^ 31)
end

T["harfbuzz: limits of numbers"] = function()
	local font = open_font(support.BUNDLED)
	refused("a whole number", h.hb_font_set_scale, font, 2 ^ 31 - 1, 1)
	refused("a whole number", h.hb_font_get_nominal_glyph, font, 2 ^ 32)
	refused("a whole number", h.hb_font_get_nominal_glyph, font, -1)
	refused("a hb_font_t expected", h.hb_font_set_scale, h.hb_buffer_create(), 1, 1)
	eq((h.hb_font_get_nominal_glyph(font, 2 ^ 32 - 1)), nil)
end

T["harfbuzz: texts of a font"] = function()
	local _, face = open_font(support.BUNDLED)
	local names = h.hb_ot_name_list_names(face)
	local text = new.Bytes(100)
	eq(h.hb_language_to_string(names:get_language(0)), "en")
	local _, count = h.hb_ot_name_get_utf8(face, 1, names:get_language(0), text)
	eq(text:text(0, count), "M PLUS 1p")
end

T["one object has one handle"] = function()
	balanced(function()
		local builder = h.hb_face_builder_create()
		local blob = h.hb_blob_create_HB_MEMORY_MODE_DUPLICATE(view("abcdefgh"))
		h.hb_face_builder_add_table(builder, tag("test"), blob)
		eq(h.hb_face_reference_table(builder, tag("test")), blob)
		h.hb_blob_destroy(blob)
		refused("is closed", h.hb_blob_get_data, blob)
		eq(h.hb_blob_get_data(h.hb_face_reference_table(builder, tag("test"))):text(0, 8), "abcdefgh")
		eq(h.hb_face_reference_table(builder, tag("none")), nil)
		eq(h.hb_blob_create_HB_MEMORY_MODE_DUPLICATE(view("")), nil)
	end)
end

T["what C keeps can't be changed, and stays"] = function()
	local bytes = new.Bytes(8)
	bytes:write_string(0, "abcdefgh")
	local blob = h.hb_blob_create_HB_MEMORY_MODE_READONLY(bytes)
	refused("C is using it", bytes.set, bytes, 0, 1)
	refused("C is using it", bytes.write_string, bytes, 0, "x")
	refused("Keep a copy", h.hb_blob_create_HB_MEMORY_MODE_READONLY, h.hb_blob_get_data(blob))
	refused("can only be read", c.read, assert(c.open("/dev/zero", 0)), bytes)
	eq(bytes:get(0), 97)
	local seen = h.hb_blob_get_data(blob)
	h.hb_blob_destroy(blob)
	refused("C is using it", bytes.set, bytes, 0, 1)
	seen = seen:text(0, 8)
	clean()
	bytes:set(0, 65)
	eq(seen, "abcdefgh")
end

local function paint(font, functions, glyph)
	return h.hb_font_paint_glyph_or_fail(font, glyph, functions, 0, 255)
end

T["callbacks: nothing that a call uses can be changed inside of it"] = function()
	balanced(function()
		local font, face = open_font(support.test_font("colrv1.ttf"))
		local expected = font
		local functions = h.hb_paint_funcs_create()
		local seen, act = 0, function() end
		h.hb_paint_funcs_set_push_clip_glyph_func(functions, function(own, glyph, one)
			seen = seen + 1
			eq(own:is_open(), true)
			eq(one, expected)
			act(one)
		end)
		eq(paint(font, functions, 3), true)
		eq(seen > 0, true)
		local variations = hnew.hb_variation_t(1)
		act = function(one) h.hb_font_set_variations(one, variations) end
		refused("is in use by a call", paint, font, functions, 3)
		act = function() h.hb_face_get_upem(face) end
		refused("is in use by a call", paint, font, functions, 3)
		act = function() paint(font, functions, 3) end
		refused("is in use by a call", paint, font, functions, 3)
		act = function() h.hb_font_destroy(font) end
		refused("is in use by a call", paint, font, functions, 3)
		act = function() error("mine") end
		refused("mine", paint, font, functions, 3)
		act = function()
			font, face, expected = nil, nil, nil
			clean()
		end
		eq(paint(font, functions, 3), true)
	end)
end

T["callbacks: a font that C made for the call"] = function()
	local font = open_font(support.test_font("colrv1.ttf"))
	h.hb_font_set_synthetic_bold(font, 0.1, 0.1, false)
	local functions = h.hb_paint_funcs_create()
	local late
	h.hb_paint_funcs_set_push_clip_glyph_func(functions, function(_, _, one)
		eq(one ~= font, true)
		late = one
	end)
	eq(paint(font, functions, 3), true)
	refused("is closed", h.hb_font_set_scale, late, 1, 1)
	h.hb_paint_funcs_set_push_clip_glyph_func(functions, function(_, _, one)
		h.hb_font_set_scale(one, 1, 1)
	end)
	refused("no claim says what this hb_font_t is", paint, font, functions, 3)
end

T["callbacks: an image that is kept outlives its font"] = function()
	balanced(function()
		local font, png = image_font()
		local functions, keeper = h.hb_paint_funcs_create(), h.hb_face_builder_create()
		local data, late
		h.hb_paint_funcs_set_image_func(functions, function(_, image, width, height)
			eq(width, 2)
			eq(height, 2)
			late, data = image, h.hb_blob_get_data(image)
			h.hb_face_builder_add_table(keeper, tag("test"), image)
			return true
		end)
		eq(paint(font, functions, 0), true)
		refused("is closed", h.hb_blob_get_data, late)
		h.hb_font_destroy(font)
		font, functions, late = nil, nil, nil
		clean()
		eq(data:text(0, data:size()), png)
		local image = h.hb_face_reference_table(keeper, tag("test"))
		eq(h.hb_blob_get_data(image):text(0, #png), png)
		-- The image needs all that the call had, so also the function above, which mentions the keeper.
		h.hb_face_destroy(keeper)
	end)
end

T["callbacks: all that is connected to one leads back to it"] = function()
	local keeper, count = h.hb_face_builder_create(), 0
	local function paint_once()
		local font = image_font()
		local functions = h.hb_paint_funcs_create()
		h.hb_paint_funcs_set_image_func(functions, function(_, image)
			count = count + 1
			h.hb_face_builder_add_table(keeper, tag("tes" .. count), image)
			return true
		end)
		eq(font.cell.leads_back or false, false)
		eq(paint(font, functions, 0), true)
		eq(keeper.cell.leads_back, true)
		-- The image, which the keeper has now, needs the font as well as the callback.
		eq(font.cell.leads_back, true)
	end
	paint_once()
	-- Now the keeper leads back before it gets the next image.
	paint_once()
	eq(count, 2)
end

T["callbacks: a color line can only be used inside"] = function()
	local font = open_font(support.test_font("colrv1.ttf"))
	local functions = h.hb_paint_funcs_create()
	local late, stops
	h.hb_paint_funcs_set_linear_gradient_func(functions, function(_, line)
		late = line
		local list = hnew.hb_color_stop_t(1)
		local total, count = h.hb_color_line_get_color_stops(line, 0, list)
		stops = total * 10 + count
	end)
	-- HarfBuzz keeps each on its stack, where the next one has the same address.
	for _ = 1, 3 do
		stops = nil
		eq(paint(font, functions, 4), true)
		eq(stops, 21)
	end
	refused("is closed", h.hb_color_line_get_color_stops, late, 0, nil)
end

T["callbacks: none runs after one that failed"] = function()
	local functions, count = h.hb_draw_funcs_create(), 0
	local function fail()
		count = count + 1
		error("number " .. count)
	end
	h.hb_draw_funcs_set_move_to_func(functions, fail)
	h.hb_draw_funcs_set_line_to_func(functions, fail)
	refused("number 1", h.hb_font_draw_glyph_or_fail, open_font(support.test_font("colrv1.ttf")), 1, functions)
	eq(count, 1)
end

T["callbacks: too deep"] = function()
	local function dive(depth)
		local font = open_font(support.test_font("colrv1.ttf"))
		local functions = h.hb_draw_funcs_create()
		h.hb_draw_funcs_set_move_to_func(functions, function() dive(depth + 1) end)
		h.hb_font_draw_glyph_or_fail(font, 1, functions)
	end
	refused("too many calls of C inside of callbacks", dive, 1)
	clean()
end

-- What is kept between starts ------------------------------------------------------------------------------------------

-- lua/bind/from_headers/write_bindings.lua compare makes them again and compares them.
T["what is kept was made from what is there now"] = function()
	local kept = support.library("bind.binding_cache")
	for name, own in pairs(libraries) do
		for _, platform in ipairs(own.platforms or { "linux-x86_64", "linux-aarch64" }) do
			local text = support.read((own.kept:gsub("PLATFORM", platform)))
			local build = next(own.builds[platform] or {})
			if not build then
				local file = bind.core.open(support.root .. "/native/" .. platform .. "/" .. (platform:find("^windows") and name .. ".dll" or "lib" .. name .. ".so"), name)
				build = file.digest
				file.close()
			end
			if kept.header(text, "file") ~= build or not kept.is_current(text, own, platform, bind.core.digest) then
				error("run bin/luajit lua/bind/from_headers/write_bindings.lua, as a header, a claim, a library or lua/bind changed: " .. name .. ", "
					.. platform)
			end
		end
	end
end

T["what is kept says the same for any choice of names"] = function()
	local kept = support.library("bind.binding_cache")
	local text = support.read((libraries.harfbuzz.kept:gsub("PLATFORM", support.platform)))
	local library = bind.library(libraries.harfbuzz)
	local names = {}
	for name in text:gmatch("\ncall ([%w_.]+)") do
		names[#names + 1] = name
	end
	eq(#names > 80, true)
	local function same(a, b, where)
		if type(a) ~= "table" or type(b) ~= "table" then
			if a ~= b then
				error(where .. ": " .. tostring(a) .. " and " .. tostring(b))
			end
			return
		end
		for key, value in pairs(a) do
			same(value, b[key], where .. "." .. tostring(key))
		end
		for key in pairs(b) do
			if a[key] == nil then
				error(where .. "." .. tostring(key) .. " is only in the second")
			end
		end
	end
	local state = 7
	for _ = 1, 12 do
		local some = {}
		for index = 1, #names do
			state = state * 48271 % (2 ^ 31 - 1)
			if state % 1000 < 80 then
				some[#some + 1] = names[index]
			end
		end
		local now = support.library("bind.wrappers").describe(library:derive(some).library)
		local before = kept.select(text, some).description
		table.sort(now.declarations)
		table.sort(before.declarations)
		same(now, before, "library")
	end
	eq(kept.select(text, { "hb_shape", "hb_nothing" }), nil)
end

T["another version of a library isn't kept under the old one's name"] = function()
	local make = support.compile(support.read(support.root .. "/lua/bind/from_headers/write_bindings.lua"), "=write_bindings.lua")()
	local other = {}
	for key, value in pairs(libraries.harfbuzz) do
		other[key] = value
	end
	other.version = "harfbuzz 15.3.0"
	refused("doesn't say that it is harfbuzz 15.3.0", make, support.root .. "/", { require = support.library }, bind.core,
		other, support.platform, support.HARFBUZZ, support.read)
end

T["what is kept isn't used after a change"] = function()
	local kept = support.library("bind.binding_cache")
	local own = libraries.libc
	local text = support.read((own.kept:gsub("PLATFORM", support.platform)))
	local is_current = kept.is_current
	eq(is_current(text, own, support.platform, bind.core.digest), true)
	local function with(changed, value)
		return function(path)
			return path:sub(-#changed) == changed and value or bind.core.digest(path)
		end
	end
	eq(is_current(text, own, support.platform, with("/fcntl.h", "0123456789abcdef")), false)
	eq(is_current(text, own, support.platform, with("/looked-up.claims", "0123456789abcdef")), false)
	eq(is_current(text, own, support.platform, with("/call_plan_builder.lua", "0123456789abcdef")), false)
	eq(is_current(text, own, support.platform, with("/fcntl.h", "")), false)
	-- One that would be found first.
	eq(text:find("\ninput - data/c/libc/" .. support.architecture .. "/fcntl.h\n", 1, true) ~= nil, true)
	eq(is_current(text, own, support.platform, with(support.architecture .. "/fcntl.h", "0123456789abcdef")), false)
	eq(is_current(text, own, "riscv64", bind.core.digest), false)
	local other = {}
	for key, value in pairs(own) do
		other[key] = value
	end
	other.claims = { own.claims[1] }
	eq(is_current(text, other, support.platform, bind.core.digest), false)
end

-- Versions, order, and the start -----------------------------------------------------------------------------------------

T["claims for another version are missing, and named"] = function()
	local library = bind.library(libraries.harfbuzz)
	local derived = library:derive({ "hb_font_set_scale", "hb_paint_funcs_create" }, "harfbuzz 15.3.0")
	-- What is documented still holds.
	eq(derived.library.calls.hb_paint_funcs_create ~= nil, true)
	eq(derived.library.calls.hb_font_set_scale, nil)
	local problems = library:problems(derived, "a.lua", {})
	eq(#problems, 1)
	local note, count = nil, 0
	for _, place in ipairs(problems[1].places) do
		note = note or place.text and place.text:match("^this is .*")
		count = count + (place.file:find("looked%-up") and 1 or 0)
	end
	eq(note, "this is harfbuzz 15.3.0, and these " .. count .. " claims were only seen in the code of harfbuzz 15.2.0")
	eq(#library:derive({ "hb_font_set_scale" }, "").missing > 0, true)
	eq(#library:derive({ "hb_font_set_scale" }, "harfbuzz 15.2.0").missing, 0)
end

T["a conclusion for every kernel doesn't cover other code that a claim was seen in"] = function()
	local function is_function_callable_with_evidence(evidence)
		--: is(evidence, String)
		--: returns(Boolean)
		local claims = [[
--: needs_no_start()
--:   documented("x 1", "x.h:1")
--: function c.f()
--:   never_fails()
]] .. evidence .. "--: end\n"
		local files = { ["x.h"] = "int f(void);", ["x.claims"] = claims }
		local library = assert(load_bind_library_from_test_files(files))
		return #library:derive({ "f" }).missing == 0
	end
	local kernel = [[
--:     seen_in_code("linux 1", "a.c:1")
--:     concluded_for_every_kernel("linux 1", "b.rst:1")
]]
	eq(is_function_callable_with_evidence(kernel), true)
	eq(is_function_callable_with_evidence(kernel .. "--:     seen_in_code(\"x 1\", \"c.c:1\")\n"), true)
	eq(is_function_callable_with_evidence(kernel .. "--:     seen_in_code(\"x 0\", \"c.c:1\")\n"), false)
end

T["the version is that of the library that is there"] = function()
	eq(libraries.libc.builds[support.platform][bind.core.libc_build()], "musl 1.2.6")
	-- An entry for another version, for which nothing is kept.
	local other = {}
	for key, value in pairs(libraries.harfbuzz) do
		other[key] = value
	end
	other.version = "harfbuzz 15.3.0"
	bind.core.state.is_in_use = false
	eq(bind.load(other, { "hb_font_set_scale" }, support.HARFBUZZ) ~= nil, true)
end

T["what doesn't return can't be called"] = function()
	bind.core.state.is_in_use = false
	local functions, problems = bind.load(libraries.libc, { "abort" })
	eq(functions, nil)
	eq(problems[1].message, "`abort` can't be used: the header says that it doesn't return exactly once")
end

T["an order that nobody has looked at is a missing fact"] = function()
	local library = bind.library(libraries.libc)
	local list = {}
	for _, claim in ipairs(library.claims) do
		if claim.name ~= "takes_any_order" and claim.name ~= "needs_no_start" then
			list[#list + 1] = claim
		end
	end
	local derived = support.library("bind.call_plan_builder")({ header = library.header, claims = list, version = "musl 1.2.6",
		names = { "readdir" } })
	eq(#derived.missing, 2)
	eq(derived.missing[1].question, "no claim says whether the library has to be started first")
	eq(derived.missing[2].question, "no claim says whether `dir` can be used in any state")
end

T["starting a program: lists of texts, objects in our own memory, and numbers that are errors"] = function()
	local p, _, P = load(libraries.libc, [[posix_spawn posix_spawn_file_actions_init posix_spawn_file_actions_destroy
		posix_spawn_file_actions_adddup2 posix_spawn_file_actions_addopen posix_spawn_file_actions_addclose waitpid pipe2 read close dup open
		O_RDONLY O_CLOEXEC ENOENT EBADF]])
	local from, to = p.pipe2(P.O_CLOEXEC)
	local _, actions = p.posix_spawn_file_actions_init()
	eq(actions:is_open(), true)
	eq(p.posix_spawn_file_actions_adddup2(actions, to, 1), true)
	eq(p.posix_spawn_file_actions_addclose(actions, 2), true)
	local texts = {}
	for index = 1, 300 do
		texts[index] = "text " .. index
	end
	local pid = p.posix_spawn("/bin/sh", actions, nil, { "sh", "-c", 'echo $# "$3" "$NAME"', "sh", unpack(texts) }, { "NAME=a value" })
	eq(select(2, p.waitpid(pid, 0)), 0)
	refused("something that still exists needs it", p.close, to)
	local bytes = new.Bytes(100)
	eq(bytes:text(0, p.read(from, bytes)), "300 text 3 a value\n")
	p.close(from)
	-- An error number is the second result, and not a pid.
	local none, reason = p.posix_spawn("/nowhere/at/all", nil, nil, { "x" }, {})
	eq(none, nil)
	eq(reason, P.ENOENT)
	refused("a List(String) expected", p.posix_spawn, "/bin/true", nil, nil, "x", {})
	refused("a String expected, not 1", p.posix_spawn, "/bin/true", nil, nil, { "x", 1 }, {})
	refused("without zero bytes", p.posix_spawn, "/bin/true", nil, nil, { "x\0y" }, {})
	refused("one of the allowed values", p.posix_spawn_file_actions_addopen, actions, 1, "/dev/null", 1, 0)
	p.posix_spawn_file_actions_destroy(actions)
	eq(actions:is_open(), false)
	p.close(to)
	refused("closed", p.posix_spawn, "/bin/true", actions, nil, { "x" }, {})
	-- A descriptor of a file that may be somebody's isn't handed on, as that can be written then. One that is only for reading is.
	local function another(path)
		for number = 3, 1000 do
			local room = new.Bytes(4096)
			local length = c.readlink("/proc/self/fd/" .. number, room)
			if length and room:text(0, length):find(path, 1, true) then
				return (assert(p.dup(number)))
			end
		end
		return nil
	end
	local file = assert(c.memfd_create("written", K.MFD_CLOEXEC))
	local same = another("/memfd:written")
	_, actions = p.posix_spawn_file_actions_init()
	refused("pipe or a socket", p.posix_spawn_file_actions_adddup2, actions, same, 1)
	p.close(file)
	file = p.open(support.root .. "/lua/path.lua", P.O_RDONLY)
	local readable = another("/lua/path.lua")
	eq(p.posix_spawn_file_actions_adddup2(actions, readable, 1), true)
	-- dup takes any number.
	none, reason = p.dup(100000)
	eq(none, nil)
	eq(reason, P.EBADF)
	p.close(file)
	p.close(same)
	p.posix_spawn_file_actions_destroy(actions)
	p.close(readable)
end

T["a filter of system calls has no answer that says that all went well"] = function()
	local _, made, P = load(libraries.libc, "prctl.PR_SET_SECCOMP SECCOMP_RET_ERRNO")
	local filter = made.sock_filter(1)
	filter:set_code(0, 6)
	filter:set_k(0, P.SECCOMP_RET_ERRNO + 1)
	refused("an allowed number expected", filter.set_k, filter, 0, P.SECCOMP_RET_ERRNO)
	refused("one of the allowed values", filter.set_code, filter, 0, 0x16)
end

T["claims: each says one thing, and is heard"] = function()
	-- What is missing for `f` if a claim is taken away, or added, or nil.
	local GOOD = { "needs_no_start()", "takes_any(row_t.a)", "is_length_of(row_t.size, row_t.p)", "may_be_null(row_t.p)", "f: keeps_nothing(a)", "f: is_length_of(n, a)", "f: takes_any(a)",
		"f: keeps_nothing(r)", "f: is_one(r)", "f: is_one_of(k, 0)", "f: is_flags(k, 1, 2)", "f: never_fails()", "f: keeps_nothing(r.p)", "f: takes_any(r.p)" }
	local function missing(without, with)
		local list = {}
		for _, claim in ipairs(GOOD) do
			list[#list + 1] = claim ~= without and claim or nil
		end
		list[#list + 1] = with
		local lines = {}
		for _, is_inside in ipairs({ false, true }) do
			if is_inside then
				lines[#lines + 1] = "--: function c.f(a, n, r, k)"
			end
			for _, claim in ipairs(list) do
				local text = claim:match("^f: (.*)")
				if is_inside == (text ~= nil) then
					lines[#lines + 1] = "--: " .. (text or claim) .. "\n--:   documented(\"x 1\", \"x\")"
				end
			end
		end
		lines[#lines + 1] = "--: end\n"
		local files = { ["x.h"] = [=[
typedef struct { int a; const unsigned char *p; unsigned long size; } row_t;
int f(const unsigned char *a, unsigned n, const row_t *r, int k);
]=], ["x.claims"] = table.concat(lines, "\n") }
		local library = assert(support.library("bind.library")({ name = "x", version = "x 1", headers = { "x.h" }, directories = { "" },
			defines = {}, claims = { "x.claims" }, root = "", kept = "", builds = {} }, function(path)
				return files[path]
			end, "linux-x86_64"))
		local questions = {}
		for _, one in ipairs(library:derive({ "f" }).missing) do
			questions[#questions + 1] = one.question
		end
		return table.concat(questions, "; ")
	end
	eq(missing(nil, nil), "")
	local function expect(text, without, with)
		local got = missing(without, with)
		if not got:find(text, 1, true) then
			error("without " .. tostring(without) .. " and with " .. tostring(with) .. ": expected " .. text .. ", got " .. got, 2)
		end
	end
	-- Not one can be left out, but the one that allows NULL.
	for _, claim in ipairs(GOOD) do
		eq(missing(claim, nil) ~= "", claim ~= "may_be_null(row_t.p)" and claim ~= "f: is_flags(k, 1, 2)")
	end
	expect("no claim says whether any content of `a` is safe", "f: takes_any(a)")
	expect("no claim says what `k` is apart from its flags", "f: is_one_of(k, 0)")
	expect("is_static(a) is about something that is passed to C", nil, "f: is_static(a)")
	expect("no claim says whether C keeps or releases `a`", "f: keeps_nothing(a)", "f: is_static(a)")
	expect("nothing keeps `a`, but a reference is taken", nil, "f: takes_reference(a)")
	expect("no rule uses the claim", nil, "f: is_same(result, a)")
	expect("the claims contradict each other about `a`", nil, "f: is_kept_by(a, r)")
	expect("the claims contradict each other about `a`", "f: keeps_nothing(r)", "f: releases(a)")
	expect("there's no claim with this name", nil, "f: keep_nothing(a)")
	expect("there's no parameter b", nil, "f: keeps_nothing(b)")
	expect("it takes 1 arguments", nil, "f: keeps_nothing(a, n)")
	expect("the claims allow different numbers for `k`", nil, "f: takes_any(k)")
end

T["claims: declared array lengths, factors, and memory that C puts into a struct"] = function()
	local header = [[
typedef struct { unsigned char *bytes; unsigned long size; } output_t;
int takes_four(const int numbers[4]);
int compares(unsigned long count, unsigned long limit);
int writes_output(output_t *output);
void release_memory(void *memory);
]]
	local function questions_about(function_name, parameter_names, claims_about_types, claims_about_function)
		local lines = { '--: needs_no_start()\n--:   documented("x 1", "x")' }
		for _, claim in ipairs(claims_about_types) do lines[#lines + 1] = "--: " .. claim .. '\n--:   documented("x 1", "x")' end
		lines[#lines + 1] = ("--: function c.%s(%s)\n--:   from(\"x 1\", \"x\")"):format(function_name, parameter_names)
		for _, claim in ipairs(claims_about_function) do lines[#lines + 1] = "--:   " .. claim end
		lines[#lines + 1] = "--: end\n"
		local files = { ["x.h"] = header, ["x.claims"] = table.concat(lines, "\n") }
		local library, trouble = load_bind_library_from_test_files(files)
		assert(library, trouble and trouble.message)
		local questions = {}
		for _, one in ipairs(library:derive({ function_name }).missing) do questions[#questions + 1] = one.question end
		return table.concat(questions, "; ")
	end
	local function expect(text, ...)
		local questions = questions_about(...)
		if text == "" and questions ~= "" or not questions:find(text, 1, true) then error("expected " .. text .. ", got " .. questions, 2) end
	end

	local function expect_for_array(text, length_claim)
		expect(text, "takes_four", "numbers", {}, { "keeps_nothing(numbers)", "takes_any(numbers)", length_claim, "never_fails()" })
	end
	expect_for_array("", "has_length(numbers, 4)")
	expect_for_array("", "has_length(numbers, 5)")
	expect_for_array("the header declares `numbers` with 4 elements", "has_length(numbers, 3)")
	expect_for_array("the header declares `numbers` with 4 elements", "is_one(numbers)")

	local function expect_for_factor(text, claim)
		expect(text, "compares", "count, limit", {}, { "takes_any(count)", "takes_any(limit)", claim, "never_fails()" })
	end
	expect_for_factor("", "is_at_most(count, limit, 3)")
	expect_for_factor("needs a whole number from 1 as the factor", "is_at_most(count, limit, 0)")

	local OUTPUT_CLAIMS = { "is_size_of(output_t.size, output_t.bytes)", "may_be_null(output_t.bytes)", "is_released_by(output_t.bytes, release_memory)" }
	local function expect_for_output(text, claims_about_types, failure_claim)
		expect(text, "writes_output", "output", claims_about_types, { "is_one(output)", "keeps_nothing(output)", "keeps_nothing(output.bytes)", "takes_any(output.bytes)", failure_claim })
	end
	expect_for_output("", OUTPUT_CLAIMS, "is_failure(0)")
	expect_for_output("no claim says which result means that `output.bytes` doesn't have the whole output", OUTPUT_CLAIMS, "takes_any(output.size)")
	expect_for_output("is only supported for a field that may be NULL", { OUTPUT_CLAIMS[1], OUTPUT_CLAIMS[3] }, "is_failure(0)")
end

T["claims: when a union holds what, and how much there is"] = function()
	local HEADER = [=[
typedef struct { int kind; union { int number; const char *text; struct { int count; int *list; } many; }; } inner_t;
typedef struct { int kind; long long wide; union { short low; int number; const char *text; inner_t inner; } u; struct { int kind; } side;
	unsigned char *bytes[2]; int line[2]; } outer_t;
void f(outer_t *o);
void g(const char *const *text);
int h(outer_t *o);
]=]
	local OWN = { "needs_no_start()", "takes_any_order(outer_t)" }
	-- Why the field can't be used, or "".
	local function why(field, ...)
		local lines = {}
		for _, list in ipairs({ OWN, { ... } }) do
			for _, claim in ipairs(list) do
				lines[#lines + 1] = "--: " .. claim .. "\n--:   documented(\"x 1\", \"x\")"
			end
		end
		lines[#lines + 1] = "--: function c.f(o)\n--:   from(\"x 1\", \"x\")\n--:   is_handle(o, outer_t)\n--: end"
		for _, set in ipairs({ "set_kind", "u.set_low", "u.set_number", "u.inner.set_kind", "side.set_kind", "line.set_0", "line.set_1" }) do
			lines[#lines + 1] = "--: function c.outer_t." .. set .. "(o, value)\n--:   from(\"x 1\", \"x\")\n--:   takes_any(value)\n--: end"
		end
		local files = { ["x.h"] = HEADER, ["x.claims"] = table.concat(lines, "\n") .. "\n" }
		local library, trouble = load_bind_library_from_test_files(files)
		if not library then
			return trouble.message
		end
		local derived = library:derive({ "outer_t." .. field })
		local questions = {}
		for _, one in ipairs(derived.missing) do questions[#questions + 1] = one.question end
		for _, claim in ipairs(derived.strange) do questions[#questions + 1] = "strange: " .. claim.name end
		return table.concat(questions, "; ")
	end
	local function expect(text, ...)
		local got = why(...)
		if text == "" and got ~= "" or not got:find(text, 1, true) then
			error((...) .. ": expected " .. text .. ", got " .. got, 2)
		end
	end
	local TEXT, WHEN = "is_string(outer_t.u.text)", "is_only_for(outer_t.u.text, outer_t.kind, 1)"
	-- A number is one, whatever it is. An address isn't.
	expect("", "u.number")
	expect("no claim says when `text`", "u.text")
	expect("no claim says when `text`", "u.text", TEXT)
	expect("", "u.text", TEXT, WHEN)
	expect("", "u.text", TEXT, "is_never_for(outer_t.u.text, outer_t.kind, 0, 2)")
	expect("", "u.text", TEXT, "is_only_for(outer_t.u.text, outer_t.side.kind, 1)")
	expect("isn't about a number", "u.text", TEXT, "is_only_for(outer_t.u.text, outer_t.wide, 1)")
	expect("isn't about a number", "u.text", TEXT, "is_only_for(outer_t.u.text, outer_t.u.inner, 1)")
	expect("strange: is_only_for", "u.text", TEXT, "is_only_for(outer_t.u.text, inner_t.kind, 1)")
	expect("strange: is_only_for", "u.text", TEXT, "is_only_for(outer_t.u.text, outer_t.nothing, 1)")
	-- What the inner struct says of itself doesn't say that it's there.
	local INNER = { "is_string(inner_t.text)", "is_only_for(inner_t.text, inner_t.kind, 1)" }
	expect("no claim says when `text`", "u.inner.text", INNER[1], INNER[2])
	expect("no claim says when `text`", "u.inner.text", INNER[1], "is_only_for(outer_t.u.inner, outer_t.kind, 3)")
	expect("", "u.inner.text", INNER[1], INNER[2], "is_only_for(outer_t.u.inner, outer_t.kind, 3)")
	expect("", "u.inner.text", INNER[1], "is_only_for(outer_t.u.inner.text, outer_t.kind, 3)")
	-- Writing: not over what may be an address, and not what decides.
	expect("no claim says when `number`", "u.set_number")
	expect("", "u.set_number", "is_only_for(outer_t.u.number, outer_t.kind, 0)")
	expect("", "set_kind")
	expect("decides what else is in the struct", "set_kind", WHEN)
	expect("", "side.set_kind", WHEN)
	expect("decides what else is in the struct", "u.inner.set_kind", "is_only_for(outer_t.u.inner, outer_t.kind, 3)", INNER[2])
	expect("decides what else is in the struct", "u.set_low", "is_only_for(outer_t.u.low, outer_t.kind, 3)",
		"is_only_for(outer_t.u.text, outer_t.u.number, 3)")
	-- One element of an array of addresses, and what is multiplied for its length.
	local BYTES = "has_length_times(outer_t.bytes.0, outer_t.line.0, outer_t.kind, 0)"
	expect("no claim says what", "bytes.0")
	expect("", "bytes.0", BYTES)
	expect("no claim says what", "bytes.1", BYTES)
	expect("no claim says what", "bytes", BYTES)
	expect("", "bytes.1", "has_length(outer_t.bytes.1, 16)")
	expect("no claim says what", "bytes.0", "has_length(outer_t.bytes.1, 16)")
	expect("strange: has_length", "bytes.1", "has_length(outer_t.bytes.2, 16)")
	expect("isn't a number that can be the length", "bytes.0", "has_length_times(outer_t.bytes.0, outer_t.wide, outer_t.kind, 0)")
	expect("", "line.set_0")
	expect("`line.0` is a length", "line.set_0", BYTES)
	expect("", "line.set_1", BYTES)
	expect("`kind` is a length", "set_kind", BYTES)
end

T["claims: a list of numbers of an object in a larger type"] = function()
	local files = { ["x.h"] = [=[
typedef struct { int n[2]; unsigned u[2]; float f[2]; } nums_t;
int same(const int *it); int wide(const long long *it); int unsigned_wide(const long long *it); int narrow(const short *it);
int lost_sign(const unsigned long long *it); int written(long long *it); int floats(const double *it);
void ends(nums_t *o);
]=] }
	local lines = { "--: needs_no_start()\n--:   documented(\"x 1\", \"x\")\n--: takes_any_order(nums_t)\n--:   documented(\"x 1\", \"x\")\n"
		.. "--: function c.ends(o)\n--:   from(\"x 1\", \"x\")\n--:   is_handle(o, nums_t)\n--: end" }
	local fields = { same = "n", wide = "n", unsigned_wide = "u", narrow = "n", lost_sign = "n", written = "n", floats = "f" }
	for name, field in pairs(fields) do
		lines[#lines + 1] = ("--: function c.%s(it)\n--:   from(\"x 1\", \"x\")\n--:   is_field_of(it, nums_t.%s)\n--:   keeps_nothing(it)\n--:   never_null(it)\n--:   never_fails()\n--: end")
			:format(name, field)
	end
	files["x.claims"] = table.concat(lines, "\n") .. "\n"
	local library, trouble = load_bind_library_from_test_files(files)
	assert(library, trouble and trouble.message)
	for name in pairs(fields) do
		local missing = library:derive({ name }).missing
		local is_right = name == "same" or name == "wide" or name == "unsigned_wide"
		local why = missing[1] and missing[1].question or ""
		if is_right ~= (#missing == 0) or not is_right and not why:find("isn't about a field with the type", 1, true) then
			error(name .. ": " .. (why ~= "" and why or "it can be called"), 0)
		end
	end
end

T["headers that no compiler would like"] = function()
	local function question(header, name)
		local library, trouble = support.library("bind.library")({ name = "x", version = "x 1", headers = { "x.h" }, directories = { "" },
			defines = {}, claims = {}, root = "", kept = "", builds = {} }, function(path)
				return path == "x.h" and header or nil
			end, "linux-x86_64")
		return library and library:derive({ name }).missing[1].question or trouble.message
	end
	eq(question("typedef struct x { int a; struct x b[2]; } x_t;\n", "x_t"), "it can't be passed to Lua: the size of b isn't known")
	local lines = { "#define A0 1 1" }
	for index = 1, 30 do
		lines[#lines + 1] = ("#define A%d A%d A%d"):format(index, index - 1, index - 1)
	end
	eq(question(table.concat(lines, "\n") .. "\nint x[A30];\n", "x"), "its macros expand to too much text")
end

-- lua/pdog_tests/bind/plant.lua takes long and seldom runs, so a changed line would be noticed late.
T["each planted mistake still has its place"] = function()
	local mistakes = assert(support.compile(support.read(support.root .. "/lua/pdog_tests/bind/mistakes.lua"), "=mistakes.lua"))
	mistakes({ arguments = { "check", support.root .. "/lua/bind" }, read = support.read })
end

T["claims: all of the shipped ones are about something that is there"] = function()
	for _, name in ipairs({ "libc", "harfbuzz" }) do
		eq(#bind.library(libraries[name]):derive({}).strange, 0)
	end
end

T["nothing is read any more once C was called"] = function()
	load(libraries.libc, "getpid").getpid()
	bind.core.state.is_in_use = true
	eq(bind.load(libraries.libc, { "getpid", "fcntl.F_GETFL", "O_CREAT" }) ~= nil, true)
	local TOO_LATE = "libraries must be loaded before the first call into C, because C code could change trusted files"
	local functions, problems = bind.load(libraries.libc, { "mprotect" })
	eq(functions, nil)
	eq(problems[1].message, TOO_LATE)
	functions, problems = bind.load(libraries.harfbuzz, { "hb_set_create" }, support.root .. "/native/other.so")
	eq(functions, nil)
	eq(problems[1].message, TOO_LATE)
end

-- Facts and files that are missing ---------------------------------------------------------------------------------------

T["a missing fact is an error with places"] = function()
	bind.core.state.is_in_use = false
	local functions, problems = bind.load(libraries.libc, { "getpid", "mprotect", "nothing", "vfork", "S_ISDIR" }, nil,
		{ file = "a.lua", places = { mprotect = { from = 7, to = 14 } } })
	eq(functions, nil)
	eq(#problems, 4)
	eq(problems[1].file, "a.lua")
	eq(problems[1].from, 7)
	eq(problems[1].message:match("^`mprotect` can't be used: `addr` can.t be passed to Lua: no claim says whether there are addresses in what it points to, and 3 more facts are missing") ~= nil, true)
	eq(problems[1].places[1].file:match("[^/]*$"), "mman.h")
	eq(problems[2].message, "`nothing` can't be used: the header doesn't have it")
	eq(problems[3].message:match("doesn't return exactly once") ~= nil, true)
	eq(problems[4].message:match("it's a macro") ~= nil, true)
end

T["another file than the library is refused"] = function()
	local function try(path)
		bind.core.state.is_in_use = false
		local functions, problems = bind.load(libraries.harfbuzz, { "hb_set_create" }, path)
		eq(functions, nil)
		return problems[1].message
	end
	local other = support.architecture == "x86_64" and "aarch64" or "x86_64"
	eq(try(support.root .. "/native/linux-" .. other .. "/libharfbuzz.so"), "it is built for " .. other .. ", and this is "
		.. support.architecture)
	eq(try(support.root .. "/native/linux-" .. support.architecture .. "/libz.so"),
		"it doesn't have hb_version_string, which the header declares")
	eq(try(support.root .. "/lua/linux.lua"), "it isn't a library for a 64-bit machine")
	eq(try(support.root .. "/nothing"), "the library wasn't found")
end

-- Inflating ------------------------------------------------------------------------------------------------------------

T["inflate reads what is stored, and checks it"] = function()
	local inflate = support.library("inflate")(bind.memory)
	local png = support.read(support.root .. "/lua/bind/core.lua")
	-- Stored, with zlib's header and checksum; and what the tests of images have.
	local low, high = 1, 0
	for index = 1, 5000 do
		low = (low + png:byte(index)) % 65521
		high = (high + low) % 65521
	end
	local stored = "\120\1\1" .. string.char(5000 % 256, 5000 / 256, 255 - 5000 % 256, 255 - math.floor(5000 / 256))
		.. png:sub(1, 5000) .. be16(high) .. be16(low)
	eq(inflate.decompress(stored, 5000), png:sub(1, 5000))
	eq(select(2, inflate.decompress(stored:sub(1, -2), 5000)), "compressed data is truncated")
	eq(select(2, inflate.decompress(stored:sub(1, -2) .. "x", 5000)), "inflate: incorrect data check")
	eq(select(2, inflate.decompress(stored, 4999)), "decompressed data is larger than 4999 bytes")
	-- The check value of the CRC-32 that zlib uses, https://reveng.sourceforge.io/crc-catalogue/17plus.htm
	eq(inflate.crc32(0, "123456789"), 0xCBF43926)
	eq(inflate.crc32(inflate.crc32(0, "1234"), "56789"), 0xCBF43926)
end

-- LuaJIT's collector takes a handle out of a weak table first, and runs its finalizer some calls later. Here the test is
-- the collector, so that it's between the two when C gives the same object again.
function T.a_handle_that_is_collected_but_not_noted_yet()
	local handles, noted, ended = {}, {}, 0
	local cells = support.library("bind.lifetimes")({
		number_of = function(pointer) return pointer end,
		guard = function(note) return { note = note } end,
		unguard = function(guard) noted[guard] = true end,
		handles = handles,
	})
	local kind = { name = "box", is_number = false, registry = {} }
	local ending = { symbol = "box_destroy", call = function() ended = ended + 1 end }
	local function give(its_ending) return cells.object(kind, 7, its_ending, false, {}, {}) end
	-- The first half of a collection, and then the second.
	local function forget(handle) handles[handle.cell] = nil end
	local function note(handle)
		if not noted[handle.guard] then handle.guard.note() end
	end

	-- Closing the new one ends it at once, and only once.
	local old = give(nil)
	forget(old)
	local handle = give(ending)
	assert(handle ~= old)
	local cell = cells.ending("box", handle, "box_destroy", true)
	assert(cell, "C isn't told that it was closed")
	cells.drop(cell)
	note(old)
	eq(cells.count(), 0)

	-- Both are collected: C is told once.
	old = give(nil)
	forget(old)
	handle = give(ending)
	note(old)
	eq(cells.count(), 1)
	eq(ended, 0)
	forget(handle)
	note(handle)
	eq(cells.count(), 0)
	eq(ended, 1)

	-- What a callback was shown is gone after it, so C can show it again.
	local shown = {}
	old = cells.show(kind, 7, true, {}, shown)
	forget(old)
	cells.hide(shown)
	eq(cells.count(), 0)
	handle = give(nil)
	note(old)
	eq(cells.count(), 1)
	assert(handle:is_open())
end

return T
