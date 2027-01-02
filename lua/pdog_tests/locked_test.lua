-- Locked processes (sandboxed_process.process): what they can still do, that all else
-- fails, and what becomes of those that go wrong. They only read what is made
-- here, and lua/pdog_tests/locked/work.lua says what they do.
local message = require("sandboxed_process.message")
local processes = require("sandboxed_process.process")
local support = ...
local eq, memory, c = support.eq, support.memory, support.libc
local function read_file(path) return (support.files.read_file(path)) end

local log = {}
local sockets, _, pair = support.connections(function(text) log[#log + 1] = text end)
-- To wait with. Without its other end it would be closed.
local idle, other_end = pair()

-- The process that was started last, by its id.
local last_pid
local noting = setmetatable({ posix_spawn = function(...)
	local pid, why = c.posix_spawn(...)
	last_pid = pid
	return pid, why
end }, { __index = c })
local start_one = processes({ start_process = require("linux.sandboxed_process").create_sandboxed_process_starter({ c = noting, memory = memory, architecture = support.architecture, root = support.root, socket_event_loop = sockets,
	read_file = read_file, now_ms = support.now_ms }), schedule = sockets.schedule, now_ms = support.now_ms, log = function(text) log[#log + 1] = text end })

local pids = setmetatable({}, { __mode = "k" })
local function start(one)
	local process, why = start_one(one)
	if process then pids[process] = last_pid end
	return process, why
end

local function work(changes)
	local one = { module_folder_path = support.root .. "/lua/pdog_tests/", module_name = "locked/work", libraries = {}, readable_file_paths = {},
		limits = { max_memory_bytes = 2 ^ 30, max_shared_memory_bytes = 2 ^ 20 }, max_start_cpu_ms = 20000 }
	for key, value in pairs(changes or {}) do one[key] = value end
	return one
end

local function wait_for(is_done)
	local give_up = support.now_ms() + 30000
	while not is_done() do
		assert(other_end.fd and support.now_ms() < give_up, "nothing happens")
		idle:receive(16, 50)
	end
end

-- The answer to one question, or nil and why there is none.
local function ask(process, numbers, text, most_ms)
	local answer, why, is_done
	process:send_request(numbers, text, most_ms or 20000, function(...)
		answer, why = ...
		is_done = true
	end)
	wait_for(function() return is_done end)
	return answer, why
end

local function wait_until_gone(process)
	wait_for(function() return not c.kill(pids[process], 0) end)
end

local T = {}

T.messages = function()
	local numbers = { 0, 1, -1, message.MAX_INTEGER, -message.MAX_INTEGER, 255, 256, 1e12 }
	local bytes = message.serialize("a", numbers, "some text")
	eq(#bytes, message.SIZE_BYTES)
	local got = message.parse(bytes)
	eq(got.message_type_letter, "a")
	eq(got.text, "some text")
	for i, value in ipairs(numbers) do eq(got.numbers[i], value) end
	eq(message.parse(message.serialize("e", { 7 }, "a\nb\0c\200")).text, "a?b?c?")
	eq(#message.parse(message.serialize("e", {}, ("x"):rep(1000))).text, message.SIZE_BYTES - 57)
	eq(#message.serialize("e", {}, ("x"):rep(1000)), message.SIZE_BYTES)
	-- Whatever the other side sends is a message or none.
	eq(message.parse(bytes:sub(2)), nil)
	eq(message.parse(bytes:sub(1, -2) .. "x"), nil)
	eq(message.parse(("\255"):rep(message.SIZE_BYTES)), nil)
	local state = 1
	for _ = 1, 300 do
		local all = {}
		for i = 1, message.SIZE_BYTES do
			state = state * 48271 % 2147483647
			all[i] = string.char(i > 57 and i % 3 == 0 and 0 or state % 128)
		end
		local random = message.parse(table.concat(all))
		for _, value in ipairs(random and random.numbers or {}) do
			assert(value % 1 == 0 and math.abs(value) <= message.MAX_INTEGER)
		end
	end
	for _, wrong in ipairs({ 0.5, 0 / 0, math.huge, 2 ^ 53 }) do
		assert(not pcall(function() return message.serialize("a", { wrong }, "") end))
	end
end

T.all_else_fails = function()
	local ok, printed = support.run(60, support.root .. "/bin/luajit", support.root .. "/lua/pdog_tests/locked/calls.lua", "calls")
	eq(printed, "all of them")
	eq(ok, true)
end

T.nothing_of_ours_is_open_in_it = function()
	-- `idle` is open here without O_CLOEXEC, as something that this was started with would be.
	eq(support.is_close_on_exec(idle.fd), false)
	local process = assert(start(work()))
	assert(ask(process, {}, "echo"))
	local open, list = {}, assert(c.opendir("/proc/" .. pids[process] .. "/fd"))
	for one in function() return (c.readdir(list)) end do
		local number, room = one:get_d_name(0), memory.Bytes(100)
		if tonumber(number) then
			open[#open + 1] = number .. " " .. room:text(0, assert(c.readlink("/proc/" .. pids[process] .. "/fd/" .. number, room))):gsub("%d+", "N")
		end
	end
	c.closedir(list)
	table.sort(open)
	-- Nothing three times, its socket and a copy, what it shares with us, and a copy of the film, which is nothing here.
	eq(table.concat(open, ", "), "0 /dev/null, 1 /dev/null, 2 /dev/null, 3 socket:[N], 4 socket:[N], 5 /memfd:locked (deleted), 6 /dev/null")
	process:close()
end

-- A file "film" with this content in a new directory -> the directory, and the file opened for reading.
local function create_and_open_film_file(content)
	local directory = support.directory()
	directory.write("film", content)
	return directory, assert(support.files.open_file_for_reading(directory.path .. "/film"))
end

T.it_reads_what_it_was_given_and_we_read_what_it_writes = function()
	local directory, film = create_and_open_film_file(("0123456789"):rep(1000))
	local process = assert(start(work({ input_file = film })))
	eq(film:read(3), "012")
	local answer = assert(ask(process, { 20, 5, 4000 }, "copy"))
	-- Each has a place in the file of its own.
	eq(film:read(3), "345")
	eq(answer.numbers[1], 20)
	eq(answer.numbers[2], 20)
	local room = memory.Bytes(20)
	eq(process:read_from_shared_memory(4000, room), true)
	eq(room:text(0, 20), "56789012345678901234")
	-- What it hasn't written.
	eq(process:read_from_shared_memory(4001, room), false)
	eq(process:read_from_shared_memory(0, memory.Bytes(4000)), true)
	process:close()
	eq(process:read_from_shared_memory(4000, room), false)
	film:close()
	directory.remove()
end

T.answers_come_in_order = function()
	local process = assert(start(work()))
	local got = {}
	for i = 1, 200 do
		process:send_request({ i, -i }, "echo", 20000, function(answer) got[#got + 1] = answer and answer.numbers[1] + answer.numbers[2] == 0 and answer.numbers[1] end)
	end
	wait_for(function() return #got == 200 end)
	for i = 1, 200 do eq(got[i], i) end
	local answer, why = ask(process, {}, "fail")
	eq(answer, nil)
	eq(why, "this film?has no pictures")
	answer, why = ask(process, {}, "too_large")
	eq(answer, nil)
	assert(why:find("only takes whole numbers", 1, true), why)
	eq(process:find_exit_error_message(), nil)
	eq(assert(ask(process, { 5 }, "echo")).numbers[1], 5)
	process:close()
	eq(select(2, ask(process, {}, "echo")), "it was closed")
	wait_until_gone(process)
	eq(#log, 0)
end

T.whoever_takes_too_long_is_ended = function()
	local process = assert(start(work()))
	assert(ask(process, {}, "echo"))
	local later
	local before = support.now_ms()
	process:send_request({}, "forever", 50, function(_, why) eq(why, "it took too long") end)
	process:send_request({}, "echo", 20000, function(answer, why) later = answer or why end)
	wait_for(function() return later end)
	eq(later, "it took too long")
	eq(process:find_exit_error_message(), "it took too long")
	assert(support.now_ms() - before >= 50)
	wait_until_gone(process)
	eq(#log, 0)
end

-- As it is with a slow disk: only the time counts in which it calculates.
T.whoever_waits_is_not_ended = function()
	local process = assert(start(work()))
	assert(ask(process, {}, "echo"))
	c.kill(pids[process], c.SIGSTOP)
	local answer, why
	process:send_request({ 7 }, "echo", 50, function(...) answer, why = ... end)
	local go_on = support.now_ms() + 1300 -- longer than it takes until it's looked after
	while support.now_ms() < go_on do idle:receive(16, 50) end
	eq(answer, nil)
	eq(why, nil)
	c.kill(pids[process], c.SIGCONT)
	wait_for(function() return answer or why end)
	eq(why, nil)
	eq(answer.numbers[1], 7)
	assert(process:get_cpu_ms() < 1300)
	process:close()
	eq(process:get_cpu_ms(), 0)
end

T.nonsense_ends_it = function()
	for _, what in ipairs({ "nonsense", "unasked" }) do
		local process = assert(start(work()))
		ask(process, {}, what)
		wait_for(function() return process:find_exit_error_message() end)
		eq(process:find_exit_error_message(), "it sent nonsense")
		wait_until_gone(process)
	end
end

T.how_it_ends_by_itself = function()
	-- More than a file may have: SIGXFSZ.
	local directory, film = create_and_open_film_file(("x"):rep(100))
	local process = assert(start(work({ input_file = film })))
	local answer, why = ask(process, { 100, 0, 2 ^ 20 }, "copy")
	eq(answer, nil)
	eq(why, "signal 25 ended it")
	eq(process:find_exit_error_message(), why)
	film:close()
	directory.remove()
	-- More memory than it may have is an error in it, or its end.
	process = assert(start(work({ limits = { max_memory_bytes = 2 ^ 28, max_shared_memory_bytes = 0 } })))
	answer, why = ask(process, {}, "fill")
	eq(answer, nil)
	assert(why)
	process:close()
end

T.what_cannot_start = function()
	local process = assert(start(work({ module_name = "locked/nothing" })))
	eq(select(2, ask(process, {}, "echo")), "it ended with 1")
	process = assert(start(work({ max_start_cpu_ms = 0 })))
	eq(select(2, ask(process, {}, "echo")), "it took too long")
	eq(#log, 0)
end

T.it_ends_with_the_program = function()
	local _, printed = support.run(60, support.root .. "/bin/luajit", support.root .. "/lua/pdog_tests/locked/calls.lua", "orphan")
	local pid = tonumber(printed:match("^%d+"))
	assert(pid, printed)
	wait_for(function() return not support.files.read_file("/proc/" .. pid .. "/cmdline") end)
end

return T
