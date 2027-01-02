-- What the process that has the graphics card runs: LuaJIT for the machine's
-- own C library, started by linux.gpu_process with the socket to the program as
-- descriptor 3:
--
--   gpu_process_start.lua ROOT PARENT
--
-- The first message (library_process.protocol) says which driver it loads and what it may
-- do. Then each "order" comes with one or two descriptors: a file in memory
-- with an order (gpu.command_protocol), whose size is its second value, and one that the pixels it asks for are written
-- to. "done" with its number is the answer, once the card has finished it. "export" with a number, a size and
-- a list of modifiers makes a picture of that number, which is answered with
-- "exported" and its descriptor, a dma-buf, or with "not exported"; "gone" ends it. "import" with a number, a size and the descriptor
-- of a picture that another process exported on the same card makes a picture of that number that orders can draw from, which is answered with "imported" or
-- "not imported". Whatever goes wrong ends the
-- process: the program draws by itself then, and may start another.
local root, parent = ...
local ffi = require("ffi")

dofile(root .. "/lua/sandbox.lua").modules(root .. "/lua/").install()
ffi.cdef([[
int card_prctl(int, unsigned long, ...) __asm__("prctl"); int card_parent(void) __asm__("getppid");
int card_setenv(const char *, const char *, int) __asm__("setenv"); int card_close(int) __asm__("close");
ssize_t card_send(int, const void *, size_t, int) __asm__("send");
ssize_t card_pread(int, void *, size_t, int64_t) __asm__("pread64");
ssize_t card_pwrite(int, const void *, size_t, int64_t) __asm__("pwrite64");
typedef struct { void *base; size_t size; } CardPart;
typedef struct { void *name; uint32_t name_size; CardPart *parts; size_t part_count; void *control; size_t control_size; int flags; } CardMessage;
typedef struct { size_t size; int level, type; int fds[]; } CardControl;
ssize_t card_receive(int, CardMessage *, int) __asm__("recvmsg");
ssize_t card_send_with(int, const CardMessage *, int) __asm__("sendmsg");
int card_clock(int, int64_t *) __asm__("clock_gettime");
typedef struct { int fd; short events, revents; } CardPoll;
int card_poll(CardPoll *, unsigned long, int) __asm__("poll");
]])
local C = ffi.C
-- PR_SET_PDEATHSIG, SIGKILL: it ends with the program, whatever it does then.
C.card_prctl(1, 9)
if C.card_parent() ~= tonumber(parent) then return end
-- PR_SET_NAME. The name is a local so that it's kept until the call has read it.
local own_name = require("pdog.startup.process_names").name("gpu/gpu_process_start")
C.card_prctl(15, ffi.cast("uintptr_t", ffi.cast("const char *", own_name)))

local SOCKET, EINTR, NO_SIGNAL, CLOSE_ON_EXEC = 3, 4, 0x4000, 0x40000000
-- An order that takes longer has hung the card.
local LONGEST_MS = 4000
-- The collector runs as soon as so much freed memory waits for it. A collection takes a few milliseconds.
local MAX_UNCOLLECTED_BYTES = 2 ^ 26
-- Memory that nothing used for one to two times as long is freed.
local RELEASE_INTERVAL_MS = 2000

local values = require("library_process.protocol")

-- fields: a map of values, or nil. fd: goes with it, or nil
local function say(word, id, text, fields, fd)
	local bytes = values.write({ word = word, id = id, name = text or "", values = { fields and { discriminator = "fields", fields = fields } } })
	local sent = 0
	if fd then
		local part = ffi.new("CardPart[1]", { { ffi.cast("void *", ffi.cast("const char *", bytes)), #bytes } })
		-- CMSG_LEN(4), and CMSG_SPACE(4) of 8 more. SOL_SOCKET, SCM_RIGHTS
		local held = ffi.new("uint64_t[3]")
		local head = ffi.cast("CardControl *", held)
		head.size, head.level, head.type, head.fds[0] = 20, 1, 1, fd
		local message = ffi.new("CardMessage[1]")
		message[0].parts, message[0].part_count, message[0].control, message[0].control_size = part, 1, held, 24
		repeat sent = tonumber(C.card_send_with(SOCKET, message, NO_SIGNAL)) until sent >= 0 or ffi.errno() ~= EINTR
		if sent < 0 then os.exit(0, true) end
	end
	while sent < #bytes do
		local n = tonumber(C.card_send(SOCKET, ffi.cast("const char *", bytes) + sent, #bytes - sent, NO_SIGNAL))
		if n < 0 and ffi.errno() ~= EINTR then os.exit(0, true) end
		sent = sent + math.max(n, 0)
	end
end

local ROOM, CONTROL = 65536, 1024
local room, control = ffi.new("char[?]", ROOM), ffi.new("uint64_t[?]", CONTROL / 8)
local read, heard, fds = values.reader(), {}, {}

-- The next message; ends the process when the program is gone.
local function hear()
	while #heard == 0 do
		local part = ffi.new("CardPart[1]", { { room, ROOM } })
		local message = ffi.new("CardMessage[1]")
		message[0].parts, message[0].part_count, message[0].control, message[0].control_size = part, 1, control, CONTROL
		local n = tonumber(C.card_receive(SOCKET, message, CLOSE_ON_EXEC))
		if n == 0 or n < 0 and ffi.errno() ~= EINTR then os.exit(0, true) end
		if n > 0 then
			if message[0].control_size >= 16 then
				-- All that the program sends with a message is one SCM_RIGHTS.
				local first = ffi.cast("CardControl *", control)
				for index = 0, (tonumber(first.size) - 16) / 4 - 1 do fds[#fds + 1] = first.fds[index] end
			end
			for _, one in ipairs(assert(read(ffi.string(room, n)))) do heard[#heard + 1] = one end
		end
	end
	return table.remove(heard, 1)
end

local function texts(value)
	local list = {}
	for index, one in ipairs(value.items) do list[index] = one end
	return list
end

local function contents(path)
	local file = assert(io.open(path, "rb"))
	local text = file:read("*a")
	file:close()
	return text
end

-- CLOCK_MONOTONIC
local function now_ms()
	local time = ffi.new("int64_t[2]")
	C.card_clock(1, time)
	return tonumber(time[0]) * 1000 + tonumber(time[1]) / 1e6
end

-- Says why it can't.
local function open(settings)
	for name, value in pairs(settings.environment.fields) do C.card_setenv(name, value, 1) end
	local limits = settings.limits.fields
	local shaders = { vertex = contents(root .. "/data/shaders/quad.vert.spv"), fragment = contents(root .. "/data/shaders/item.frag.spv"),
		plain_fragment = contents(root .. "/data/shaders/plain.frag.spv"), planes_fragment = contents(root .. "/data/shaders/planes.frag.spv"),
		solid_vertex = contents(root .. "/data/shaders/solid.vert.spv"), solid_fragment = contents(root .. "/data/shaders/solid.frag.spv"),
		solid_shrink = contents(root .. "/data/shaders/solid_shrink.frag.spv") }
	dofile(root .. "/lua/library_process/sandbox.lua")(ffi, { read = texts(limits.read), write = texts(limits.write), sockets = {}, libraries = texts(limits.libraries), calls = texts(limits.calls),
		domains = {}, landlock = limits.landlock.fields, architecture = limits.architecture, socket = limits.socket, has_network = false, may_be_open = true })
	local vk, memory = dofile(root .. "/lua/vulkan_loader.lua")(root, settings.driver)
	local gpu = require("gpu.vulkan_device")(vk, memory, shaders, C.card_close)
	local pick, place
	for index, one in ipairs(assert(gpu.list())) do
		local is_wanted = false
		for _, node in ipairs(one.nodes) do
			for _, wanted in ipairs(settings.nodes.items) do is_wanted = is_wanted or node[1] == wanted.items[1] and node[2] == wanted.items[2] end
		end
		-- VK_PHYSICAL_DEVICE_TYPE_CPU: a driver that calculates on the processor.
		if settings.is_software and one.kind == 4 or is_wanted then pick, place = one, index end
	end
	if not pick then error("this driver has no such card", 0) end
	local card, costs = assert(gpu.open(place)), nil
	if settings.draws_solid then
		assert(not card.no_solid, card.no_solid)
		costs = assert(require("gpu.triangle_cost_benchmark")(card, memory, now_ms, pick.kind == 4))
	end
	return card, memory, pick, costs
end

local ok, card, memory, about, costs = pcall(open, hear().values[1].fields)
if not ok then return say("cannot", 0, tostring(card)) end
local orders, there = require("gpu.command_protocol"), { pictures = {}, records = {}, before = {} }
local nodes = {}
for _, node in ipairs(about.nodes) do nodes[#nodes + 1] = { discriminator = "items", items = { node[1], node[2] } } end
-- As in "export": the two halves of each, one after the other.
local importable_format_modifiers = {}
for _, modifier in ipairs(card:list_importable_format_modifiers()) do
	importable_format_modifiers[#importable_format_modifiers + 1], importable_format_modifiers[#importable_format_modifiers + 2] = modifier.high, modifier.low
end
say("ready", 0, about.name, { shares = card.shares, importable_format_modifiers = { discriminator = "items", items = importable_format_modifiers }, nodes = { discriminator = "items", items = nodes },
	costs = costs and { discriminator = "items", items = { costs.fragment, costs.vertex, costs.draw, costs.longest } } })

-- Descriptors of the pictures that the compositor shows.
local exported = {}
local POLLIN, POLLOUT, LONGEST_READ_MS = 1, 4, 1000

local function export(message)
	local id, asked, wanted = message.id, message.values[1].fields, {}
	for index = 1, #asked.modifiers.items, 2 do
		wanted[#wanted + 1] = { high = asked.modifiers.items[index], low = asked.modifiers.items[index + 1] }
	end
	assert(not there.pictures[id], "there is such a picture already")
	local picture, one, why = card:exported(asked.w, asked.h, wanted)
	if not picture then return say("not exported", id, why) end
	there.pictures[id], exported[id] = picture, one.fd
	-- A compositor lets go of a picture when it has told its card to read it, and may not have waited until that is done. The
	-- kernel knows: https://docs.kernel.org/driver-api/dma-buf.html, "Implicit Fence Poll Support".
	there.before[id] = function()
		C.card_poll(ffi.new("CardPoll[1]", { { one.fd, POLLOUT, 0 } }), 1, LONGEST_READ_MS)
	end
	say("exported", id, "", { offset = one.offset, pitch = one.pitch, high = one.modifier.high, low = one.modifier.low, most_w = one.most_w, most_h = one.most_h }, one.fd)
end

local function import(message)
	local picture_id, import_fields, descriptor = message.id, message.values[1].fields, table.remove(fds, 1)
	assert(not there.pictures[picture_id], "there is such a picture already")
	local picture, import_error = card:import_picture(import_fields.w, import_fields.h,
		{ dma_buf_descriptor = descriptor, plane_offset_bytes = import_fields.offset, row_pitch_bytes = import_fields.pitch, format_modifier = { high = import_fields.high, low = import_fields.low } })
	there.pictures[picture_id] = picture
	say(picture and "imported" or "not imported", picture_id, import_error)
end

local function each(f, fd, bytes, size, at)
	local count = 0
	while count < size do
		local n = tonumber(f(fd, bytes + count, size - count, at + count))
		if n == 0 or n < 0 and ffi.errno() ~= EINTR then error("cannot reach the program's memory") end
		count = count + math.max(n, 0)
	end
end

-- Returns whether it can go on.
local function draw(message)
	local from, into = table.remove(fds, 1), message.values[1] and table.remove(fds, 1)
	local source = { size = message.values[2], read = function(into, at, count)
		assert(count <= into:size())
		each(C.card_pread, from, ffi.cast("char *", into.p), count, at)
	end }
	local done, ticket, answers = pcall(orders.run, card, memory, source, there)
	C.card_close(from)
	if not done or not ticket then say("cannot", 0, tostring(done and answers or ticket)) return false end
	-- The program hands the pictures to the compositor after "done", and not every compositor waits for the card by itself (docs/screens.md).
	if ticket:wait(LONGEST_MS) ~= "done" then say("cannot", 0, "the card is gone, or hangs") return false end
	for _, answer in ipairs(answers) do
		each(C.card_pwrite, into, ffi.cast("const char *", answer.room:bytes().p), answer.size, answer.at)
		card:give_back(answer.room)
	end
	if into then C.card_close(into) end
	say("done", message.id)
	return true
end

if costs then
	-- The measurement leaves about 140 MB of records, to which its compiled code refers, too.
	jit.flush()
	collectgarbage()
	card:end_collected_objects()
end

local release_at_ms = nil
-- Returns when there is a message, or when there is nothing to free and only the next message can change that.
local function free_unused_memory_until_message()
	while true do
		local is_due = release_at_ms and now_ms() >= release_at_ms
		if is_due then
			card:release_unused_spare_memory()
			release_at_ms = nil
		end
		if is_due and card.uncollected_bytes > 0 or card.uncollected_bytes > MAX_UNCOLLECTED_BYTES then
			collectgarbage()
			card:end_collected_objects()
		end
		if card.uncollected_bytes == 0 and not card:has_unused_spare_memory() then return end
		release_at_ms = release_at_ms or now_ms() + RELEASE_INTERVAL_MS
		if #heard > 0 or C.card_poll(ffi.new("CardPoll[1]", { { SOCKET, POLLIN, 0 } }), 1, math.max(0, math.ceil(release_at_ms - now_ms()))) > 0 then return end
	end
end

while true do
	free_unused_memory_until_message()
	local message = hear()
	if message.word == "export" then
		local done, why = pcall(export, message)
		if not done then return say("cannot", 0, tostring(why)) end
	elseif message.word == "import" then
		local done, why = pcall(import, message)
		if not done then return say("cannot", 0, tostring(why)) end
	elseif message.word == "gone" then
		local id = message.id
		card:let_go(there.pictures[id])
		if exported[id] then C.card_close(exported[id]) end
		there.pictures[id], there.before[id], exported[id] = nil, nil, nil
	elseif not draw(message) then
		return
	end
end
