-- What linux/ does with real files and descriptors, and that the library
-- needs nothing it isn't handed.
local support = ...

local eq, files = support.eq, support.files

local log = {}
local sockets, descriptors, pair = support.connections(function(message) log[#log + 1] = message end)

local T = {}

function T.descriptors_received_are_close_on_exec()
	local a, b = pair()
	local memory = assert(descriptors.create_shared_memory("test", 4096))
	assert(memory:write(1, support.memory.view("-*!"), 1, 1))
	assert(a:send("x", { memory.fd }))
	local got = b:receive(16, 1000)
	eq(got.data, "x") eq(#got.received_descriptors, 1)
	eq(support.is_close_on_exec(got.received_descriptors[1]), true)
	eq(descriptors.read_file_and_close(got.received_descriptors[1], 4), "\0\42\0\0")
	-- The compositor says how long a keymap is.
	assert(a:send("y", { memory.fd }))
	eq(descriptors.read_file_and_close(b:receive(16, 1000).received_descriptors[1], 5000), nil)
	memory:free() a:close() b:close()
end

function T.a_wait_ends_when_something_else_was_served()
	local a, b = pair()
	local c, d = pair()
	local heard
	sockets.watch_descriptor(d.fd, function() heard = d:receive(16, 0).data end)
	c:send("hello")
	local got = b:receive(16, -1)
	eq(got.data, "") eq(#got.received_descriptors, 0) eq(got.has_served_others, true) eq(heard, "hello")
	sockets.watch_descriptor(d.fd, nil)
	got = b:receive(16, 0)
	eq(got.data, "") eq(got.has_served_others, false)
	a:close()
	local ended, why = b:receive(16, -1)
	eq(ended, nil) eq(why, "closed")
	for _, s in ipairs({ b, c, d }) do s:close() end
end

function T.a_wait_ends_when_a_time_has_come()
	local a, b = pair()
	local start = support.now_ms()
	local first, second, never = nil, nil, function() error("not at this time") end
	local function again() second = support.now_ms() - start end
	sockets.schedule(function() first = support.now_ms() - start end, start + 20)
	sockets.schedule(again, start + 5000)
	sockets.schedule(again, start + 40)
	sockets.schedule(never, start + 30)
	sockets.schedule(never, nil)
	eq(b:receive(16, -1).has_served_others, true)
	assert(first >= 20) eq(second, nil)
	eq(b:receive(16, -1).has_served_others, true)
	assert(second >= 40)
	eq(b:receive(16, 1).has_served_others, false)
	-- One that fails is only told of.
	sockets.schedule(function() error("this one fails") end, 0)
	eq(b:receive(16, 0).has_served_others, true)
	assert(table.remove(log):find("this one fails"))
	a:close() b:close()
end

function T.whatever_can_be_watched()
	local c = support.libc
	local a, b = pair()
	local x, y = pair()
	-- An ordinary file is always ready, and keeps nobody else from their turn.
	local file = assert(c.open(support.BUNDLED, c.O_RDONLY + c.O_CLOEXEC))
	local of_file, of_other = 0, 0
	sockets.watch_descriptor(file, function() of_file = of_file + 1 end)
	sockets.watch_descriptor(x.fd, function() of_other = of_other + #x:receive(16, 0).data end)
	y:send("12")
	eq(sockets.wait_for_events(1000), true) eq(of_file, 1) eq(of_other, 2)
	sockets.watch_descriptor(file, nil)
	c.close(file)
	eq(sockets.wait_for_events(0), false)
	-- A socket's own recv waits until there is something to read, whatever else it's watched for.
	local heard = 0
	sockets.watch_descriptor(a.fd, function() heard = heard + 1 end, "write")
	local start = support.now_ms()
	eq(a:receive(16, 20).data, "") eq(heard, 0)
	assert(support.now_ms() - start >= 20)
	eq(sockets.wait_for_events(1000), true) eq(heard, 1)
	for _, s in ipairs({ a, b, x, y }) do s:close() end
end

-- Closed before it was stopped, while the open file lives on: nothing is left of it, also for the next descriptor with its number.
function T.a_descriptor_that_was_closed_first()
	local c = support.libc
	local a, b = pair()
	local fd = a.fd
	local number, of_old, of_new = fd:get_number(), 0, 0
	local duplicate = assert((c.dup(number)))
	sockets.watch_descriptor(fd, function() of_old = of_old + 1 end)
	b:send("x")
	c.close(fd)
	sockets.watch_descriptor(fd, nil)
	local x, y = pair()
	eq(x.fd:get_number(), number)
	sockets.watch_descriptor(x.fd, function() of_new = of_new + 1 end)
	eq(sockets.wait_for_events(0), false)
	local start = support.now_ms()
	eq(sockets.wait_for_events(20), false)
	assert(support.now_ms() - start >= 20)
	y:send("x")
	eq(sockets.wait_for_events(1000), true) eq(of_old, 0) eq(of_new, 1)
	c.close(duplicate)
	for _, s in ipairs({ b, x, y }) do s:close() end
end

function T.times_in_order()
	local scheduled_calls, times, random = require("scheduled_calls")(), {}, 1
	local function any(most)
		random = random * 16807 % 2147483647
		return random % most + 1
	end
	local list = {}
	for i = 1, 50 do list[i] = function() end end
	for _ = 1, 3000 do
		local one, time = list[any(50)], any(4) > 1 and any(100) or nil
		scheduled_calls.set_time(one, time)
		times[one] = time
		local now, first, due = any(100), nil, {}
		for _, own in pairs(times) do first = math.min(first or own, own) end
		eq(scheduled_calls.find_earliest_time(), first)
		for _, handler in ipairs(scheduled_calls.list_due_handlers(now)) do due[handler] = true end
		for _, handler in ipairs(list) do
			eq(scheduled_calls.find_time(handler), times[handler])
			eq(due[handler] == true, times[handler] ~= nil and times[handler] <= now)
		end
	end
	-- One that is due can give another that is due a later time.
	local ran = {}
	local first, second
	function first() ran[#ran + 1] = "first" sockets.schedule(second, support.now_ms() + 100000) end
	function second() ran[#ran + 1] = "second" sockets.schedule(first, support.now_ms() + 100000) end
	sockets.schedule(first, 0) sockets.schedule(second, 0)
	eq(sockets.wait_for_events(0), true) eq(#ran, 1)
	sockets.schedule(first, nil) sockets.schedule(second, nil)
end

function T.as_much_as_there_is_room_for()
	local a, b = pair()
	local data = support.memory.view(("0123456789"):rep(100000))
	local sent = assert(a:send_without_waiting(data))
	assert(sent > 0 and sent < data:size())
	eq(a:send_without_waiting(data), 0)
	-- Room again, and something to read, are both heard of.
	local heard = 0
	sockets.watch_descriptor(a.fd, function() heard = heard + 1 end, "both")
	b:send("x")
	local c, d = pair()
	eq(d:receive(16, 1000).has_served_others, true)
	eq(a:receive(16, 1000).data, "x")
	eq(d:receive(16, 0).has_served_others, false)
	local got = 0
	while got < sent do got = got + #b:receive(65536, 1000).data end
	eq(d:receive(16, 1000).has_served_others, true)
	assert(heard >= 2)
	eq(a:send_without_waiting(data:view(sent, 5)), 5) eq(b:receive(16, 1000).data, data:text(sent, 5))
	sockets.watch_descriptor(a.fd, nil)
	b:close()
	local n, why = a:send_without_waiting(data)
	eq(n, nil) assert(why:find("^send: "))
	a:close()
	n, why = a:send_without_waiting(data)
	eq(n, nil) eq(why, "send: the socket is closed")
	c:close() d:close()
end

function T.text_through_a_pipe()
	local text = ("text "):rep(100000)
	local pipe = descriptors.create_pipe()
	local sent, got
	descriptors.write_all_and_close(pipe.write_end, text, function(ok) sent = ok end)
	descriptors.read_all_and_close(pipe.read_end, function(data) got = data end)
	local a, b = pair()
	while not (sent and got) do b:receive(16, 1000) end
	eq(#got, #text)
	-- A reader that goes away ends the write.
	pipe = descriptors.create_pipe()
	sent = nil
	descriptors.close(pipe.read_end)
	descriptors.write_all_and_close(pipe.write_end, text, function(ok) sent = ok end)
	while sent == nil do b:receive(16, 1000) end
	eq(sent, false)
	-- A program can ask for the clipboard with a file, which may be this process's memory.
	local memory = assert(descriptors.create_shared_memory("test", 10))
	assert(a:send("x", { memory.fd }))
	sent = nil
	descriptors.write_all_and_close(b:receive(16, 1000).received_descriptors[1], text, function(ok) sent = ok end)
	eq(sent, false)
	memory:free()
	a:close() b:close()
	eq(#log, 0)
end

-- More than a socket holds at once goes through in parts and in order, with
-- as many descriptors as Linux takes.
function T.long_messages_with_descriptors()
	local a, b = pair()
	local memory = assert(descriptors.create_shared_memory("test", 10))
	local many = {}
	for i = 1, 253 do many[i] = memory.fd end
	assert(a:send("m", many))
	local got = b:receive(1000, 1000)
	eq(got.data, "m") eq(#got.received_descriptors, 253)
	for _, fd in ipairs(got.received_descriptors) do descriptors.close(fd) end
	local text = {}
	for i = 1, 30000 do text[i] = ("%08d"):format(i) end
	text = table.concat(text)
	-- The other end reads while this one waits to go on.
	local parts, pipe = {}, descriptors.create_pipe()
	descriptors.write_all_and_close(pipe.write_end, text)
	for i = 0, 6 do assert(a:send(text:sub(i * 10000 + 1, (i + 1) * 10000), i == 3 and { pipe.read_end } or nil)) end
	local length, fds = 0, {}
	while length < 70000 do
		got = b:receive(7001, 1000)
		parts[#parts + 1] = got.data
		length = length + #got.data
		for _, fd in ipairs(got.received_descriptors) do fds[#fds + 1] = fd end
	end
	eq(table.concat(parts), text:sub(1, 70000)) eq(#fds, 1)
	local through
	descriptors.read_all_and_close(fds[1], function(data) through = data end)
	while not through do b:receive(16, 1000) end
	eq(through, text)
	descriptors.close(pipe.read_end)
	memory:free() a:close() b:close()
	eq(#log, 0)
end

function T.files()
	local dir = "/tmp/system_test." .. tostring({}):match("0x(%x+)")
	eq(files.find_file_type(dir), nil)
	local p = dir .. "/a/b"
	assert(files.replace_file(p, "first"))
	assert(files.replace_file(p, ("second"):rep(20000)))
	eq(files.read_file(p), ("second"):rep(20000))
	eq(assert(files.open_file_for_reading(p)):read_at(6, 200000):text(0, 6), "second")
	eq(files.stat(p).size, 120000)
	eq(files.find_file_type(p), "file") eq(files.find_file_type(dir), "dir") eq(files.is_link(p), false)
	local unreadable = dir .. "/unreadable"
	assert(files.create_directory(unreadable)) assert(files.set_permissions(unreadable, 0))
	eq(files.find_file_type(unreadable), "dir")
	assert(files.remove_empty_directory(unreadable))
	local f = assert(files.open_file_for_reading(p))
	assert(f:seek(119997))
	eq(f:size(), 120000)
	eq(f:read(100), "ond") eq(f:read(100), "")
	f:close()
	eq(select(2, f:read(1)), "cannot read " .. p .. ": it is closed")
	local listed = files.list_directory(dir)
	eq(#listed, 1) eq(listed[1].name, "a") eq(listed[1].file_type, "dir")
	eq(#files.list_directory(dir .. "/a"), 1, "nothing else is left")
	eq(files.realpath(dir .. "/a/../a/b"), p)
	eq(select(2, files.read_file(dir .. "/none")), "cannot open " .. dir .. "/none: No such file or directory")
	-- What a configuration can name but no file is called.
	eq(files.find_file_type(dir .. "\0"), nil) eq(files.read_file(p .. "\0x"), nil)
	assert(files.replace_file(p, ""))
	eq(files.read_file(p), "") eq(assert(files.open_file_for_reading(p)):read_at(0, 9):size(), 0)
	support.remove(p, dir .. "/a", dir)
	eq(files.find_file_type(dir), nil)
end

-- What a power cut leaves can't be tried here, only the order that rules an empty file out: the bytes are on the disk before
-- the name leads to them, and the names before it says that all went well.
function T.a_file_is_stored_before_it_has_its_name()
	local c, done, fails = support.libc, {}, nil
	local dir = "/tmp/system_test." .. tostring({}):match("0x(%x+)")
	local paths = {}
	local watched = setmetatable({
		open = function(p, flags)
			local fd, reason = c.open(p, flags)
			if fd then paths[fd] = p end
			return fd, reason
		end,
		open_O_CREAT = function(p, flags, mode)
			local fd, reason = c.open_O_CREAT(p, flags, mode)
			if fd then paths[fd] = "new" end
			return fd, reason
		end,
		write = function(fd, bytes) done[#done + 1] = "write" return c.write(fd, bytes) end,
		mkdir = function(p, mode) done[#done + 1] = "make " .. p return c.mkdir(p, mode) end,
		rename = function(from, to) done[#done + 1] = "rename" return c.rename(from, to) end,
		fsync = function(fd)
			done[#done + 1] = "sync " .. paths[fd]
			if fails == paths[fd] then return nil, c.EIO end
			return c.fsync(fd)
		end,
	}, { __index = c })
	local stored = require("linux.files")(watched, support.memory)
	assert(stored.replace_file(dir .. "/a", "first"))
	eq(table.concat(done, ", "), "make " .. dir .. ", sync /tmp, write, sync new, rename, sync " .. dir)
	done = {}
	assert(stored.replace_file_without_sync(dir .. "/a", "first"))
	eq(table.concat(done, ", "), "write, rename")
	-- A disk that couldn't store the new contents leaves the old ones.
	fails = "new"
	eq(stored.replace_file(dir .. "/a", "second"), nil)
	eq(files.read_file(dir .. "/a"), "first") eq(#files.list_directory(dir), 1, "nothing else is left")
	fails = dir
	eq((select(2, stored.replace_file(dir .. "/a", "third"))), "cannot sync directory " .. dir .. ": " .. c.strerror(c.EIO))
	support.remove(dir .. "/a", dir)
end

function T.replacing_a_file_never_widens_its_permissions()
	local c = support.libc
	local dir = "/tmp/system_test." .. tostring({}):match("0x(%x+)")
	local created_with = nil
	local watched = setmetatable({ open_O_CREAT = function(p, flags, mode)
		created_with = mode
		return c.open_O_CREAT(p, flags, mode)
	end }, { __index = c })
	local own_files = require("linux.files")(watched, support.memory)
	local p = dir .. "/a"
	assert(own_files.replace_file(p, "first"))
	eq(files.status(p).permission_bits, 420, "a new file")
	for _, permission_bits in ipairs({ 384, 256, 416, 420, 438, 493 }) do
		for _, replace in ipairs({ own_files.replace_file, own_files.replace_file_without_sync }) do
			assert(files.set_permissions(p, permission_bits))
			assert(replace(p, "next"))
			local expected = bit.band(permission_bits, 420)
			eq(files.status(p).permission_bits, expected, ("%o"):format(permission_bits))
			eq(bit.band(created_with, bit.bnot(permission_bits)), 0, ("%o while it is written"):format(permission_bits))
		end
	end
	support.remove(p, dir)
end

-- Whoever copies or compares a folder would take the names that are missing for removed ones.
function T.a_listing_that_breaks_off_is_an_error()
	local c, count = support.libc, 0
	local own = support.directory()
	own.write("a", "") own.write("b", "")
	local failing = require("linux.files")(setmetatable({ readdir = function(directory)
		count = count + 1
		if count > 3 then return nil, c.EIO end
		return c.readdir(directory)
	end }, { __index = c }), support.memory)
	local entries, why = failing.list_directory(own.path)
	eq(entries, nil) eq(why, "cannot list " .. own.path .. ": " .. c.strerror(c.EIO))
	eq(#assert(files.list_directory(own.path)), 2)
	own.remove()
end

-- As a program without a window has it: its clock, its random bytes, and a device that comes in while it waits.
function T.things_are_handed_out_without_a_window()
	local said = {}
	local sys = support.create_linux_computer_without_window(function(message) said[#said + 1] = message end)
	local handing = assert(sys.web_server:host_site({ file_byte_range_codec = require("files.file_codec").Range(require("web.codec").DATA_ONLY_ENDPOINT), file_json_codec = require("files.file_codec").File(require("web.codec").DATA_ONLY_ENDPOINT), site_name = "test", port = 0, create_shared_objects = function() return {} end, page_build_id = "1",
		get_base_urls = function(port) return { "http://localhost:" .. port } end,
		get_content = function(path) return path == "/" and { media_type = "text/plain", body = "Come in" } or nil end }))
	-- What the server answers.
	local function answer(text)
		local came, is_closed = {}, false
		local c = support.libc
		local fd = assert(c.socket(c.AF_INET, c.SOCK_STREAM + c.SOCK_CLOEXEC, 0))
		assert(c.connect(fd, support.memory.view(string.char(c.AF_INET, 0, math.floor(handing.port / 256), handing.port % 256, 127, 0, 0, 1) .. ("\0"):rep(8))))
		local socket = sockets.socket_from_descriptor(fd)
		socket:send(text)
		local stop = sys.now_ms() + 5000
		while not is_closed and sys.now_ms() < stop do
			sys.wait_for_events(5)
			local got = socket:receive(65536, 0)
			is_closed = got == nil
			came[#came + 1] = got and got.data
		end
		socket:close()
		return table.concat(came)
	end
	local first, second = handing:create_invitation_link(), handing:create_invitation_link()
	eq(#first:match("#(%x+)$"), 32) eq(first ~= second, true)
	local own = "Host: localhost:" .. handing.port .. "\r\n"
	local entered = answer("POST /enter HTTP/1.1\r\n" .. own .. "Origin: http://localhost:" .. handing.port .. "\r\nContent-Length: 32\r\n\r\n" .. second:match("#(%x+)$"))
	local key, path = entered:match("Set%-Cookie: (key%-test=%x+); Max%-Age=%d+; Path=(/%x+/)")
	assert(key, entered)
	eq(answer("GET " .. path .. " HTTP/1.1\r\n" .. own .. "Cookie: " .. key .. "\r\n\r\n"):match("\r\n\r\n(.*)$"), "Come in")
	-- Seconds since 1970, and later than when this was written.
	local since = handing.device_registry:list_devices()[1].registered_since_unix_seconds
	eq(since > 1766600000 and since < 2 ^ 33, true, since)
	handing:stop()
	eq(#said, 0, said[1])
end

return T
