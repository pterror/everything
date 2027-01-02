-- The clipboard as an X11 program sees it, without any window that is visible: for GNOME, whose Wayland clipboard needs the focus, but which keeps that of XWayland the same. Everything follows
-- the X11 protocol (version 11, release 7.7), its conventions for clients (ICCCM, 2) and XFixes.
--
--   clipboards.new(options) -> clipboard.system_clipboard's SystemClipboard; options:
--     stream: a socket connected to the X server that never waits, as linux.connections has them. cookie: the MIT-MAGIC-COOKIE-1 for it, "" for none
--     wake(fn, time), now_ms: as in linux.system. log(message)
--   Nothing waits here. If the server refuses or the connection ends, it's logged, and no change is reported any more
local bit = require("bit")
local selections = require("window.data_exchange")
local system_clipboard = require("clipboard.system_clipboard")
local wire = require("wayland.wire_format")

local M = {}

local floor, max, min = math.floor, math.max, math.min
local u32, read_u32 = wire.u32, wire.read_u32

--: Stream = { read = Method({ Number }, { Optional(String), Optional(String) }), write = Method({ String }, { Optional(Number), Optional(String) }), watch = Method({ Optional(Function({}, {})), Optional(String) }, {}), close = Method({}, {}) }
--: Options = { stream = Stream, cookie = String, schedule = Function({ Function({}, {}), Optional(Number) }, {}), now_ms = Function({}, { Number }), log = Function({ String }, {}) }
--: is_data_type(Options)
--: Got = Function({ Optional(String) }, {})
-- Something that is being read from the owner of the clipboard. property: where the owner puts it. pieces: of what comes in several (INCR). till: when we give up
--: Reading = { target = Number, property = Number, told = Got, pieces = List(String), size = Number, is_incremental = Boolean, till = Number, is_over = Boolean }
-- Something that is being sent to another program in pieces. at: how much of it was sent
--: Sending = { requestor = Number, property = Number, kind = Number, bytes = String, at = Number, till = Number }
-- output: what still has to be written, but for its first `written` bytes. count: of the requests, by which replies and errors are matched. need: how many bytes complete the next message
--: Client = { o = Options, input = List(String), had = Number, need = Number, output = String, written = Number, state = OneOf("connecting", "ready", "over"), count = Number, waiting = Map(Number, Got), most = Number, window = Number, atoms = Map(String, Number), names = Map(Number, String),
--:   events = Number, changed = Number, hear = Optional(system_clipboard.ClipboardChangeCallback), ours = Optional(selections.DataSource), next_offer = Optional(selections.DataSource), queue = List(Reading), sending = List(Sending), read_count = Number }

-- Opcodes and predefined atoms (X11 protocol, appendix B and A).
local CREATE_WINDOW, CHANGE_ATTRIBUTES, INTERN_ATOM, GET_ATOM_NAME, CHANGE_PROPERTY, GET_PROPERTY = 1, 2, 16, 17, 18, 20
local SET_OWNER, GET_OWNER, CONVERT, SEND_EVENT, QUERY_EXTENSION = 22, 23, 24, 25, 98
local ERROR, REPLY, PROPERTY_NOTIFY, SELECTION_CLEAR, SELECTION_REQUEST, SELECTION_NOTIFY, GENERIC = 0, 1, 28, 29, 30, 31, 35
local ATOM, INTEGER, STRING, WM_CLASS = 4, 19, 31, 67
local INPUT_ONLY, EVENT_MASK, PROPERTY_CHANGE = 2, 0x800, 0x400000
local NAMES = { "CLIPBOARD", "TARGETS", "TIMESTAMP", "INCR", "UTF8_STRING", "PDOG_TIME", "PDOG_0", "PDOG_1", "PDOG_2", "PDOG_3" }
local PLACES = 4
local BIG_REQUESTS = "BIG-REQUESTS"
-- Targets that say something about the selection instead of being a format of it.
local NO_FORMATS = { TARGETS = true, TIMESTAMP = true, MULTIPLE = true, SAVE_TARGETS = true, DELETE = true, INSERT_SELECTION = true, INSERT_PROPERTY = true } --: is(NO_FORMATS, Set(String))
-- How long the other program may take for each step (ms).
local PATIENCE_MS = 10000
-- The largest message that is accepted, and the most bytes of one format. The server can be asked for anything by any program.
local MOST_MESSAGE, MOST_FORMAT, MOST_TARGETS = 2 ^ 27, 2 ^ 28, 256
local AT_ONCE = 65536

local function u16(v)
	--: is(v, Number)
	--: returns(String)
	return string.char(v % 256, floor(v / 256) % 256)
end
local function read_u16(s, at)
	--: is(s, String); is(at, Number)
	--: returns(Number)
	local a, b = s:byte(at + 1, at + 2)
	return (a or 0) + (b or 0) * 256
end
local function padded(s)
	--: is(s, String)
	--: returns(String)
	return s .. ("\0"):rep((4 - #s % 4) % 4)
end
local function number_of(value)
	--: is(value, Optional(String))
	--: returns(Number)
	return value and #value >= 4 and read_u32(value, 0) or 0
end

-- Messages --------------------------------------------------------------------

local function finish(self, why)
	--: is(self, Client); is(why, Optional(String))
	--: returns()
	if self.state == "over" then return end
	self.state = "over"
	self.o.stream:watch(nil)
	self.o.stream:close()
	if why then self.o.log("The clipboard of X11 can't be used any more: " .. why) end
	for _, one in ipairs(self.queue) do one.told(nil) end
	self.queue, self.waiting = {}, {}
end

local come
local function send(self)
	--: is(self, Client)
	--: returns()
	while self.state ~= "over" and #self.output > self.written do
		local count, why = self.o.stream:write(self.output:sub(self.written + 1, self.written + AT_ONCE))
		if not count then return finish(self, why or "it can't be written to") end
		if count == 0 then break end
		self.written = self.written + count
	end
	if self.written >= #self.output then self.output, self.written = "", 0 end
	if self.state ~= "over" then self.o.stream:watch(function() come(self) end, #self.output > 0 and "both" or nil) end
end

-- told: gets the reply, nil after an error.
local function ask(self, opcode, data, body, told)
	--: is(self, Client); is(opcode, Number); is(data, Number); is(body, String); is(told, Optional(Got))
	--: returns()
	if self.state == "over" then return told and told(nil) end
	local all = padded(body)
	self.count = (self.count + 1) % 65536
	self.waiting[self.count] = told
	local words = 1 + #all / 4
	-- A length of 0 says that the real one follows (BIG-REQUESTS).
	self.output = self.output:sub(self.written + 1) .. string.char(opcode, data) .. (words < 65536 and u16(words) or u16(0) .. u32(words + 1)) .. all
	self.written = 0
	send(self)
end

local function atom_of(self, name, told)
	--: is(self, Client); is(name, String); is(told, Function({ Number }, {}))
	--: returns()
	local known = self.atoms[name]
	if known then return told(known) end
	ask(self, INTERN_ATOM, 0, u16(#name) .. u16(0) .. name, function(reply)
		local atom = reply and read_u32(reply, 8) or 0
		if atom ~= 0 then self.atoms[name], self.names[atom] = atom, name end
		told(atom)
	end)
end

local function name_of(self, atom, told)
	--: is(self, Client); is(atom, Number); is(told, Function({ Optional(String) }, {}))
	--: returns()
	local known = self.names[atom]
	if known then return told(known) end
	ask(self, GET_ATOM_NAME, 0, u32(atom), function(reply)
		local name = reply and reply:sub(33, 32 + read_u16(reply, 8)) or nil
		if name then self.atoms[name], self.names[atom] = atom, name end
		told(name)
	end)
end

local function put(self, window, property, kind, format, bytes)
	--: is(self, Client); is(window, Number); is(property, Number); is(kind, Number); is(format, Number); is(bytes, String)
	--: returns()
	ask(self, CHANGE_PROPERTY, 0, u32(window) .. u32(property) .. u32(kind) .. string.char(format, 0, 0, 0) .. u32(#bytes / (format / 8)) .. bytes, nil)
end

-- told(value, its type). It's removed from the window if is_taken.
local function get(self, window, property, is_taken, told)
	--: is(self, Client); is(window, Number); is(property, Number); is(is_taken, Boolean); is(told, Function({ Optional(String), Number }, {}))
	--: returns()
	ask(self, GET_PROPERTY, is_taken and 1 or 0, u32(window) .. u32(property) .. u32(0) .. u32(0) .. u32(MOST_MESSAGE / 8), function(reply)
		if not reply then return told(nil, 0) end
		local format = reply:byte(2) or 0
		told(reply:sub(33, 32 + read_u32(reply, 16) * format / 8), read_u32(reply, 8))
	end)
end

-- Reading from the owner --------------------------------------------------------

local read_next
local function read_over(self, one, value)
	--: is(self, Client); is(one, Reading); is(value, Optional(String))
	--: returns()
	if one.is_over then return end
	one.is_over = true
	if self.queue[1] == one then table.remove(self.queue, 1) end
	one.told(value)
	read_next(self)
end

-- One at a time, as some programs mix up several requests.
function read_next(self)
	--: is(self, Client)
	--: returns()
	local one = self.queue[1]
	if not one or one.till > 0 then return end
	one.till = self.o.now_ms() + PATIENCE_MS
	local function look()
		if one.is_over then return end
		if self.o.now_ms() >= one.till then return read_over(self, one, nil) end
		self.o.schedule(look, one.till)
	end
	look()
	ask(self, CONVERT, 0, u32(self.window) .. u32(self.atoms.CLIPBOARD or 0) .. u32(one.target) .. u32(one.property) .. u32(0), nil)
end

local function read(self, target, told)
	--: is(self, Client); is(target, Number); is(told, Got)
	--: returns()
	if self.state == "over" or target == 0 then return told(nil) end
	self.read_count = (self.read_count + 1) % PLACES
	local pieces = {} --: is(pieces, List(String))
	local one = { target = target, property = self.atoms["PDOG_" .. self.read_count] or 0, told = told, pieces = pieces, size = 0, is_incremental = false, till = 0, is_over = false } --: is(one, Reading)
	self.queue[#self.queue + 1] = one
	read_next(self)
end

-- The owner has written something to our window.
local function take(self, one)
	--: is(self, Client); is(one, Reading)
	--: returns()
	get(self, self.window, one.property, true, function(value, kind)
		if one.is_over then return end
		if not value then return read_over(self, one, nil) end
		if not one.is_incremental and kind == self.atoms.INCR then
			one.is_incremental, one.till = true, self.o.now_ms() + PATIENCE_MS
			return
		end
		one.size = one.size + #value
		if one.size > MOST_FORMAT then return read_over(self, one, nil) end
		one.pieces[#one.pieces + 1] = value
		if one.is_incremental and #value > 0 then
			one.till = self.o.now_ms() + PATIENCE_MS
			return
		end
		read_over(self, one, table.concat(one.pieces))
	end)
end

-- Somebody else has copied something, or the clipboard is empty.
local function changed(self, owner)
	--: is(self, Client); is(owner, Number)
	--: returns()
	self.changed = self.changed + 1
	local mine, ours = self.changed, self.ours
	local function tell(given, program)
		--: is(given, Optional(selections.DataOffer)); is(program, Optional(String))
		--: returns()
		local hear = self.hear
		if hear and mine == self.changed then hear({ clipboard_content = given, find_program = function(told) told(program, false) end }) end
	end
	if owner == 0 then return tell(nil, nil) end
	if owner == self.window then
		return tell(ours and selections.create_local_offer(ours, function(fn) self.o.schedule(fn, self.o.now_ms()) end) or nil, nil)
	end
	get(self, owner, WM_CLASS, false, function(class)
		-- The name of the instance and that of the program, each with a zero after it.
		local program = class and class:match("^[^%z]*%z([^%z]+)") or nil
		local asked = self.o.now_ms()
		read(self, self.atoms.TARGETS or 0, function(targets)
			-- It doesn't answer: that isn't the same as empty.
			if not targets and self.o.now_ms() - asked >= PATIENCE_MS then return end
			local types, left = {}, min(MOST_TARGETS, floor(#(targets or "") / 4)) --: is(types, Map(String, Boolean))
			local function given()
				tell({ media_types = types, read = function(type_, fn)
					if mine ~= self.changed or not types[type_] then return fn(nil) end
					atom_of(self, type_, function(atom) read(self, atom, function(value) fn(value) end) end)
				end, set_accepted_type = function() end, finish_reading = function() end }, program)
			end
			if left == 0 then
				-- Mutter keeps owning the selection when the Wayland clipboard is empty, and refuses everything. Some old programs only refuse TARGETS.
				return read(self, STRING, function(text)
					if not text then return tell(nil, nil) end
					types.STRING = true
					given()
				end)
			end
			for i = 0, left - 1 do
				name_of(self, read_u32(targets or "", i * 4), function(name)
					if name and not NO_FORMATS[name] then types[name] = true end
					left = left - 1
					if left == 0 then given() end
				end)
			end
		end)
	end)
end

-- Giving ours -------------------------------------------------------------------

local function set_ours(self, offered)
	--: is(self, Client); is(offered, Optional(selections.DataSource))
	--: returns()
	local tell = self.ours and self.ours.on_offer_ended
	self.ours = offered
	if tell then tell("replaced") end
end

local function own(self, offered)
	--: is(self, Client); is(offered, selections.DataSource)
	--: returns()
	set_ours(self, offered)
	-- Changing a property is how a client learns the server's time, which owning the clipboard needs (ICCCM 2.1).
	ask(self, CHANGE_PROPERTY, 2, u32(self.window) .. u32(self.atoms.PDOG_TIME or 0) .. u32(INTEGER) .. string.char(32, 0, 0, 0) .. u32(0), nil)
end

local function answer(self, time, requestor, target, property)
	--: is(self, Client); is(time, Number); is(requestor, Number); is(target, Number); is(property, Number)
	--: returns()
	ask(self, SEND_EVENT, 0, u32(requestor) .. u32(0) .. string.char(SELECTION_NOTIFY, 0) .. u16(0) .. u32(time) .. u32(requestor) .. u32(self.atoms.CLIPBOARD or 0) .. u32(target) .. u32(property) .. ("\0"):rep(8), nil)
end

local function send_piece(self, one)
	--: is(self, Client); is(one, Sending)
	--: returns()
	local piece = one.bytes:sub(one.at + 1, one.at + self.most)
	put(self, one.requestor, one.property, one.kind, 8, piece)
	one.at, one.till = one.at + #piece, self.o.now_ms() + PATIENCE_MS
	if #piece > 0 then return end
	for i = #self.sending, 1, -1 do if self.sending[i] == one then table.remove(self.sending, i) end end
	ask(self, CHANGE_ATTRIBUTES, 0, u32(one.requestor) .. u32(EVENT_MASK) .. u32(0), nil)
end

local function give(self, event)
	--: is(self, Client); is(event, String)
	--: returns()
	local time, requestor, target, property, offered = read_u32(event, 4), read_u32(event, 12), read_u32(event, 20), read_u32(event, 24), self.ours
	-- Clients from before 1988 leave it out.
	if property == 0 then property = target end
	local function refuse() answer(self, time, requestor, target, 0) end
	if not offered or read_u32(event, 16) ~= self.atoms.CLIPBOARD or requestor == self.window then return refuse() end
	if target == self.atoms.TARGETS then
		local list, left = { u32(target) }, #offered.media_types --: is(list, List(String))
		for _, name in ipairs(offered.media_types) do
			atom_of(self, name, function(atom)
				if atom ~= 0 then list[#list + 1] = u32(atom) end
				left = left - 1
				if left > 0 then return end
				put(self, requestor, property, ATOM, 32, table.concat(list))
				answer(self, time, requestor, target, property)
			end)
		end
		return
	end
	name_of(self, target, function(name)
		local has = false
		for _, one in ipairs(offered.media_types) do has = has or one == name end
		if not has or not name then return refuse() end
		local is_given = false
		offered.provide_data(name, function(bytes)
			if is_given then return end
			is_given = true
			if not bytes then return refuse() end
			local kind = name == "TEXT" and self.atoms.UTF8_STRING or target
			if #bytes <= self.most then
				put(self, requestor, property, kind, 8, bytes)
			else
				ask(self, CHANGE_ATTRIBUTES, 0, u32(requestor) .. u32(EVENT_MASK) .. u32(PROPERTY_CHANGE), nil)
				local one = { requestor = requestor, property = property, kind = kind, bytes = bytes, at = 0, till = self.o.now_ms() + PATIENCE_MS } --: is(one, Sending)
				-- Those that nobody took to the end.
				for i = #self.sending, 1, -1 do
					local old = self.sending[i]
					if old and old.till < self.o.now_ms() then table.remove(self.sending, i) end
				end
				self.sending[#self.sending + 1] = one
				put(self, requestor, property, self.atoms.INCR or 0, 32, u32(#bytes))
			end
			answer(self, time, requestor, target, property)
		end)
	end)
end

-- Events ------------------------------------------------------------------------

local function heard(self, kind, event)
	--: is(self, Client); is(kind, Number); is(event, String)
	--: returns()
	if kind == PROPERTY_NOTIFY then
		local window, atom, is_deleted = read_u32(event, 4), read_u32(event, 8), event:byte(17) == 1
		local reading = self.queue[1]
		if window == self.window then
			if atom == self.atoms.PDOG_TIME and self.ours then
				ask(self, SET_OWNER, 0, u32(self.window) .. u32(self.atoms.CLIPBOARD or 0) .. u32(read_u32(event, 12)), nil)
			elseif reading and atom == reading.property and reading.is_incremental and not is_deleted then
				take(self, reading)
			end
		elseif is_deleted then
			for _, one in ipairs({ unpack(self.sending) }) do if one.requestor == window and one.property == atom then return send_piece(self, one) end end
		end
	elseif kind == SELECTION_CLEAR then
		set_ours(self, nil)
	elseif kind == SELECTION_REQUEST then
		give(self, event)
	elseif kind == SELECTION_NOTIFY then
		local reading, property = self.queue[1], read_u32(event, 20)
		if not reading or read_u32(event, 16) ~= reading.target then return end
		if property == 0 then return read_over(self, reading, nil) end
		if property == reading.property then take(self, reading) end
	elseif kind == self.events and self.events > 0 then
		changed(self, read_u32(event, 8))
	else
		-- Others weren't asked for.
	end
end

local function prepare(self, setup)
	--: is(self, Client); is(setup, String)
	--: returns()
	if setup:byte(1) ~= 1 then return finish(self, "the server refused the connection: " .. (setup:sub(9, 8 + (setup:byte(2) or 0)))) end
	self.state = "ready"
	self.window = read_u32(setup, 12) + 1
	-- With some room for the head of the request.
	self.most = max(1024, min(read_u16(setup, 26) * 4, 2 ^ 18) - 64)
	local root = read_u32(setup, 40 + #padded(("x"):rep(read_u16(setup, 24))) + 8 * (setup:byte(30) or 0))
	ask(self, CREATE_WINDOW, 0, u32(self.window) .. u32(root) .. u16(0) .. u16(0) .. u16(1) .. u16(1) .. u16(0) .. u16(INPUT_ONLY) .. u32(0) .. u32(EVENT_MASK) .. u32(PROPERTY_CHANGE), nil)
	-- Mutter 51.1 passes on only the first piece of what comes in several (INCR), to Wayland programs: so as much as possible in one.
	ask(self, QUERY_EXTENSION, 0, u16(#BIG_REQUESTS) .. u16(0) .. BIG_REQUESTS, function(reply)
		if not reply or reply:byte(9) ~= 1 then return end
		ask(self, reply:byte(10) or 0, 0, "", function(enabled)
			if enabled then self.most = max(self.most, min(read_u32(enabled, 8) * 4, 2 ^ 24) - 64) end
		end)
	end)
	for _, name in ipairs(NAMES) do atom_of(self, name, function() end) end
	ask(self, QUERY_EXTENSION, 0, u16(6) .. u16(0) .. "XFIXES", function(reply)
		if not reply or reply:byte(9) ~= 1 then return finish(self, "the server doesn't have XFixes") end
		local opcode = reply:byte(10) or 0
		self.events = reply:byte(11) or 0
		-- XFixesQueryVersion with 5.0, and XFixesSelectSelectionInput for a new owner, and for one whose window or connection is gone.
		ask(self, opcode, 0, u32(5) .. u32(0), function() end)
		ask(self, opcode, 2, u32(self.window) .. u32(self.atoms.CLIPBOARD or 0) .. u32(7), nil)
		ask(self, GET_OWNER, 0, u32(self.atoms.CLIPBOARD or 0), function(owner)
			local offered = self.next_offer
			if offered then return own(self, offered) end
			changed(self, owner and number_of(owner:sub(9, 12)) or 0)
		end)
	end)
end

local function message(self, text)
	--: is(self, Client); is(text, String)
	--: returns()
	if self.state == "connecting" then return prepare(self, text) end
	local kind = bit.band(text:byte(1) or 0, 127)
	if kind == ERROR or kind == REPLY then
		local which = read_u16(text, 2)
		local told = self.waiting[which]
		self.waiting[which] = nil
		if told then told(kind == REPLY and text or nil) end
	else heard(self, kind, text) end
end

-- How many bytes the message that begins with `head` has.
local function size_of(self, head)
	--: is(self, Client); is(head, String)
	--: returns(Number)
	if self.state == "connecting" then return 8 + read_u16(head, 6) * 4 end
	local kind = bit.band(head:byte(1) or 0, 127)
	return 32 + ((kind == REPLY or kind == GENERIC) and read_u32(head, 4) * 4 or 0)
end

function come(self)
	--: is(self, Client)
	--: returns()
	local got, why = self.o.stream:read(AT_ONCE * 4)
	if not got then return finish(self, why or "it ended") end
	if #self.output > 0 then send(self) end
	if got == "" then return end
	self.input[#self.input + 1], self.had = got, self.had + #got
	-- What comes in several parts is only put together once all are there.
	if self.had < self.need then return end
	local all, at = table.concat(self.input), 0
	while self.state ~= "over" do
		local least = self.state == "connecting" and 8 or 32
		self.need = least
		if #all - at < least then break end
		local size = size_of(self, all:sub(at + 1, at + least))
		if size > MOST_MESSAGE then return finish(self, "a message is too large") end
		self.need = size
		if #all - at < size then break end
		message(self, all:sub(at + 1, at + size))
		at = at + size
	end
	local rest = all:sub(at + 1)
	self.input, self.had = { rest }, #rest
end

function M.new(o)
	--: is(o, Options)
	--: returns(system_clipboard.SystemClipboard)
	local self = { o = o, input = {}, had = 0, need = 8, output = "", written = 0, state = "connecting", count = 0, waiting = {}, most = 0, window = 0, atoms = {}, names = {}, events = 0, changed = 0, hear = nil, ours = nil, next_offer = nil,
		queue = {}, sending = {}, read_count = 0 } --: is(self, Client)
	local name = o.cookie ~= "" and "MIT-MAGIC-COOKIE-1" or ""
	self.output = "l\0" .. u16(11) .. u16(0) .. u16(#name) .. u16(#o.cookie) .. u16(0) .. padded(name) .. padded(o.cookie)
	send(self)
	return { follow = function(hear) self.hear = hear end, offer = function(offered)
		if self.state == "connecting" then self.next_offer = offered else own(self, offered) end
	end, close = function() finish(self, nil) end }
end

return M
