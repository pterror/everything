-- Keyboard input's files and input methods over D-Bus.
local compose = require("input.compose")
local compose_files = require("input.compose_files")
local dbus = require("dbus.polled_connection")
local unix_socket_polled_dbus_connection = require("dbus.unix_socket_polled_dbus_connection")
local value = require("dbus.variant_values")
local ibus_address = require("input.ibus_address")
local input_bindings = require("ui.input_bindings")
local input_method = require("input.dbus_input_method")
local keysyms = require("input.keysyms")
local support = ...

local eq = support.eq
local number, text, flag, items, variant = value.number, value.text, value.flag, value.items, value.variant

local T = {}

local function feed(table_, ...)
	local s = compose.create_state(table_)
	local status, text
	for _, name in ipairs({ ... }) do status, text = s:feed(assert(keysyms.keysym_from_name(name), name)) end
	return status, text
end

-- files: Texts by path. The bundled locale data is there, too.
local function load(files, vars, locale)
	local copy = support.root .. "/data/x11-locale"
	return compose_files.load_compose_table({
		get_environment_variable = function(name) return vars[name] end, locale_name = locale, bundled_locale_folder = copy, decompress = support.zlib.decompress,
		read_file = function(p)
			if p:sub(1, #copy) == copy then return (support.files.read_file(p)) end
			return files[p]
		end,
	})
end

function T.the_locales_compose_file_from_the_copy()
	local t = assert(load({}, {}, "en_US.UTF-8"))
	local status, text = feed(t, "Multi_key", "o", "c")
	eq(status, "composed") eq(text, "©")
	eq(select(2, feed(t, "dead_acute", "e")), "é")
	eq(feed(t, "Multi_key", "c"), "composing") eq(feed(t, "Multi_key", "c", "F1"), "canceled") eq(feed(t, "a"), "nothing")
	-- Another locale has its own, and one compose.dir lacks has the default.
	eq(select(2, feed(assert(load({}, {}, "pt_BR.UTF-8")), "dead_acute", "c")), "ç")
	eq(select(2, feed(assert(load({}, {}, "xx_YY.UTF-8")), "dead_acute", "c")), "ć")
end

function T.the_persons_compose_file_comes_first()
	local files = {
		["/c/XCompose"] = 'include "%L"\n<Multi_key> <a> <a> : "mine"\ninclude "%H/more"\n',
		["/h/more"] = '<Multi_key> <b> <b> : "more"\n', ["/h/.XCompose"] = '<Multi_key> <a> <a> : "other"\n',
	}
	local t = assert(load(files, { HOME = "/h", XDG_CONFIG_HOME = "/c" }, "en_US.UTF-8"))
	eq(select(2, feed(t, "Multi_key", "a", "a")), "mine") eq(select(2, feed(t, "Multi_key", "b", "b")), "more")
	eq(select(2, feed(t, "Multi_key", "o", "c")), "©")
	t = assert(load(files, { HOME = "/h" }, "en_US.UTF-8"))
	eq(select(2, feed(t, "Multi_key", "a", "a")), "other")
	-- The system's directory before the copy.
	files["/usr/share/X11/locale/compose.dir"] = "en_US.UTF-8/Compose: en_US.UTF-8\n"
	files["/usr/share/X11/locale/en_US.UTF-8/Compose"] = '<Multi_key> <o> <c> : "system"\n'
	eq(select(2, feed(assert(load(files, {}, "en_US.UTF-8")), "Multi_key", "o", "c")), "system")
end

function T.dead_keys_without_a_table()
	eq(select(2, feed(nil, "dead_acute", "e")), "é")
	eq(select(2, feed(nil, "dead_acute", "dead_circumflex", "a")), "ấ")
	eq(select(2, feed(nil, "dead_acute", "space")), "´")
end

function T.where_ibus_is()
	local file = "IBUS_ADDRESS=unix:path=/run/ibus,guid=1\nIBUS_DAEMON_PID=77\n"
	local files = { ["/etc/machine-id"] = "abc\n", ["/h/.config/ibus/bus/abc-unix-wayland-1"] = file }
	local vars = { HOME = "/h", WAYLAND_DISPLAY = "wayland-1" }
	local function find(running)
		return ibus_address(function(name) return vars[name] end, function(p) return files[p] end,
			function(pid) return running and pid == 77 end)
	end
	eq(find(true), "unix:path=/run/ibus,guid=1") eq(find(false), nil)
	vars.WAYLAND_DISPLAY = nil
	eq(find(true), nil)
	files["/h/.config/ibus/bus/abc-unix-2"] = file
	vars.DISPLAY = ":2.0"
	eq(find(true), "unix:path=/run/ibus,guid=1", "of an X11 display")
	vars.IBUS_ADDRESS = "unix:path=/other"
	eq(find(false), "unix:path=/other")
end

function T.a_bus_that_refuses_or_is_silent()
	local now, answer = 0, nil
	local closed = 0
	local bus = unix_socket_polled_dbus_connection.create_unix_socket_polled_dbus_connector({ user_id = 1000, memory = support.memory, watch_descriptor = function() end, now_ms = function() return now end,
		connect_socket = function(path, abstract)
			if path == "/none" then return nil, "no such socket" end
			eq(abstract, path == "name")
			return { fd = -1, send = function() return true end, close = function() closed = closed + 1 end,
				receive = function(_, _, timeout)
					now = now + timeout
					return { data = answer, received_descriptors = {}, has_served_others = false }
				end }
		end })
	answer = "REJECTED EXTERNAL\r\n"
	local conn, why = bus.open_connection("unix:path=/none;unix:abstract=name", 100)
	eq(conn, nil) assert(why:find("no such socket", 1, true) and why:find("REJECTED", 1, true), why)
	answer = ""
	conn, why = bus.open_connection("unix:path=/a%2fb", 100)
	eq(conn, nil) eq(why, "no answer to authentication") eq(closed, 2)
	eq(bus.open_connection("tcp:host=x", 100), nil)
end

function T.other_sockets_are_served_while_a_bus_authenticates()
	local now, receive_count, answer_at_ms = 0, 0, 30
	local bus = unix_socket_polled_dbus_connection.create_unix_socket_polled_dbus_connector({ user_id = 1000, memory = support.memory, watch_descriptor = function() end, now_ms = function() return now end,
		connect_socket = function()
			return { fd = -1, send = function() return true end, close = function() end, receive = function()
				now, receive_count = now + 10, receive_count + 1
				return { data = now >= answer_at_ms and "REJECTED\r\n" or "", received_descriptors = {}, has_served_others = now < answer_at_ms }
			end }
		end })
	local connection, why = bus.open_connection("unix:path=/bus", 100)
	eq(connection, nil) assert(why:find("authentication refused", 1, true), why) eq(receive_count, 3)
	now, receive_count, answer_at_ms = 0, 0, 1000
	connection, why = bus.open_connection("unix:path=/bus", 100)
	eq(connection, nil) eq(why, "no answer to authentication") eq(now <= 110, true, "not longer than allowed")
end

-- fake_dbus_connection: A PolledConnection. The other fields are what it was told. answer(member, args) returns the reply, or nil for none.
local function fake_bus(answer)
	local bus = { calls = {}, signals = {} }
	local fake_dbus_connection = { unique_dbus_connection_name = ":1.1", dbus_disconnect_reason = nil, emit_signal = function() end, set_method_call_handler = function() end, dispatch_until = function() end }
	function fake_dbus_connection:call_method(_, _, _, member, _, args, on_reply)
		bus.calls[#bus.calls + 1] = { member = member, args = args, reply = on_reply }
		local body = answer(member, args)
		if on_reply and body then on_reply(body) end
	end
	function bus:last(member)
		for i = #self.calls, 1, -1 do
			if self.calls[i].member == member then return self.calls[i] end
		end
	end
	function fake_dbus_connection:subscribe_to_signal(match, fn)
		bus.signals[match.signal_name] = fn
		return function() bus.signals[match.signal_name] = nil end
	end
	function fake_dbus_connection:set_readable_callback(handler) bus.handler = handler end
	function fake_dbus_connection:read_and_dispatch() return false end
	function fake_dbus_connection:close_polled_dbus_connection() self.dbus_disconnect_reason = "closed" end
	--: is(fake_dbus_connection, dbus.PolledConnection)
	bus.fake_dbus_connection = fake_dbus_connection
	return bus
end

local STATE = { text = "né", cursor_byte = 3, anchor_byte = 3, scale = 1.5, caret_rect = { x = 1.5, y = 2, width = 1, height = 20 } }

local function open(session, ibus, has_screen_caret_positions)
	local got = { events = {}, forwarded = {}, now = 0 }
	local im = input_method.create_client({ program_name = "org.example.Test", has_screen_caret_positions = has_screen_caret_positions or false, now_ms = function() return got.now end,
		connect_session_bus = function() return session end, connect_ibus = function() return ibus end },
		{ on_update = function(e) table.insert(got.events, e) end, on_key_forwarded = function(...) table.insert(got.forwarded, { ... }) end })
	im:set_window_focused(true)
	im:set_text_input_state(STATE)
	return im, got
end

function T.fcitx()
	local bus = fake_bus(function(member)
		if member == "GetNameOwner" then return { is_success = true, body = { text(":1.5") } } end
		if member == "CreateInputContext" then return { is_success = true, body = { text("/ic") } } end
	end)
	local im, got = open(bus.fake_dbus_connection)
	eq(bus:last("CreateInputContext").args[1].items[1].items[2].text, "org.example.Test")
	local surrounding = bus:last("SetSurroundingText").args
	eq(surrounding[1].text, "né") eq(surrounding[2].number, 2, "in code points")
	local rect = bus:last("SetCursorRectV2").args
	eq(rect[1].number, 1) eq(rect[5].number, 1.5)
	-- What comes together makes one event.
	bus.signals.CommitString({ text("日") })
	bus.signals.UpdateFormattedPreedit({ items({ items({ text("本"), number(16) }), items({ text("x"), number(8) }) }), number(3) })
	eq(#got.events, 0) bus.handler()
	eq(#got.events, 1)
	local e = got.events[1]
	eq(e.committed_text, "日") eq(e.preedit.text, "本x") eq(e.preedit.cursor_start_byte, 3)
	eq(e.preedit.segments[1].style, "highlight") eq(e.preedit.segments[1].end_byte, 3)
	bus.signals.DeleteSurroundingText({ number(-1), number(1) }) bus.handler()
	eq(got.events[2].surrounding_deletion.before_length_bytes, 2, "in bytes") eq(got.events[2].surrounding_deletion.after_length_bytes, 0)
	-- Keys wait for the answer, in order.
	local typed = {}
	im:process_key_event({ keysym = 0x61, keycode = 38, real_modifier_mask = 0, is_release = false, time_ms = 0, is_repeat = false }, function() typed[#typed + 1] = "a" end)
	im:process_key_event({ keysym = 0x62, keycode = 56, real_modifier_mask = 0, is_release = false, time_ms = 0, is_repeat = false }, function() typed[#typed + 1] = "b" end)
	bus.calls[#bus.calls].reply({ is_success = true, body = { flag(false) } })
	eq(#typed, 0) bus.calls[#bus.calls - 1].reply({ is_success = true, body = { flag(true) } })
	eq(table.concat(typed), "b", "a was handled")
	-- An input method that hangs doesn't take the typing with it.
	im:process_key_event({ keysym = 0x63, keycode = 54, real_modifier_mask = 0, is_release = false, time_ms = 0, is_repeat = false }, function() typed[#typed + 1] = "c" end)
	got.now = im:get_answer_deadline_ms()
	im:expire_unanswered_keys(got.now)
	eq(table.concat(typed), "bc")
end

function T.ibus()
	local bus = fake_bus(function(member)
		if member == "CreateInputContext" then return { is_success = true, body = { text("/ic") } } end
		if member == "GetNameOwner" then return { is_success = true, body = { text(":1.1") } } end
	end)
	local im, got = open(nil, bus.fake_dbus_connection)
	eq(bus:last("CreateInputContext").args[1].text, "org.example.Test")
	bus.signals.CommitText({ variant("(sa{sv}sv)", items({ text("IBusText"), items({}), text("é"), variant("s", text("")) })) })
	bus.handler()
	eq(got.events[1].committed_text, "é")
	assert(bus:last("SetCursorLocationRelative"))
	bus.signals.ForwardKeyEvent({ number(0x61), number(30), number(2 ^ 30 + 4) })
	eq(got.forwarded[1][1], 0x61) eq(got.forwarded[1][2], 4) eq(got.forwarded[1][3], true)
	-- Anything may come from the bus.
	bus.signals.ForwardKeyEvent({ text("a") }) bus.signals.CommitText({}) bus.signals.UpdatePreeditText({ number(1) })
	eq(#got.forwarded, 1)
	-- Without a session bus too, IBus' connection is closed.
	im:close()
	eq(bus.fake_dbus_connection.dbus_disconnect_reason, "closed")
end

function T.caret_positions_on_the_screen()
	local function answer(member)
		if member == "GetNameOwner" then return { is_success = true, body = { text(":1.5") } } end
		if member == "CreateInputContext" then return { is_success = true, body = { text("/ic") } } end
	end
	local function open_ibus(has_screen_caret_positions)
		local bus = fake_bus(answer)
		open(nil, bus.fake_dbus_connection, has_screen_caret_positions)
		return bus
	end
	local function read_fcitx_capabilities(has_screen_caret_positions)
		local bus = fake_bus(answer)
		open(bus.fake_dbus_connection, nil, has_screen_caret_positions)
		return bus:last("SetCapability").args[1].number
	end
	local screen_bus, surface_bus = open_ibus(true), open_ibus(false)
	assert(screen_bus:last("SetCursorLocation")) eq(screen_bus:last("SetCursorLocationRelative"), nil)
	assert(surface_bus:last("SetCursorLocationRelative")) eq(surface_bus:last("SetCursorLocation"), nil)
	eq(read_fcitx_capabilities(false) - read_fcitx_capabilities(true), 2 ^ 24, "FCITX_RELATIVE_RECT")
end

-- A bus that answers Hello, then whatever is put in received.
local function served(received)
	local closed = { false }
	local sent = {}
	local greeting = { "OK 1\r\n", "l\2\1\1\8\0\0\0\1\0\0\0\15\0\0\0\5\1u\0\1\0\0\0\8\1g\0\1s\0\0\3\0\0\0:.1\0" }
	local bus = unix_socket_polled_dbus_connection.create_unix_socket_polled_dbus_connector({ user_id = 1000, memory = support.memory, watch_descriptor = function() end, now_ms = function() return 0 end,
		connect_socket = function()
			return { fd = -1, close = function() closed[1] = true end,
				send = function(_, bytes) sent[#sent + 1] = bytes return true end,
				receive = function()
					return { data = table.remove(greeting, 1) or table.remove(received, 1) or "", received_descriptors = {}, has_served_others = false }
				end }
		end })
	return assert(bus.open_connection("unix:path=/bus", 100)), sent
end

-- A signal "S" of "a.b" with a body of this signature and these bytes.
local function signal(signature, body)
	local function field(code, t, v)
		return string.char(code, 1) .. t .. "\0" .. (t == "g" and string.char(#v) or string.char(#v, 0, 0, 0)) .. v .. "\0"
	end
	local function padded(s) return s .. ("\0"):rep(-#s % 8) end
	local fields = padded(field(2, "s", "a.b")) .. padded(field(3, "s", "S")) .. field(8, "g", signature)
	return "l\4\1\1" .. string.char(#body, 0, 0, 0) .. "\9\0\0\0" .. string.char(#fields, 0, 0, 0) .. padded(fields) .. body
end

function T.values_from_the_bus()
	local received = { signal("xnas", ("\255"):rep(8) .. "\254\255\0\0" .. "\6\0\0\0\1\0\0\0a\0") }
	local conn = served(received)
	local got = {}
	local stop = conn:subscribe_to_signal({ interface_name = "a.b", signal_name = "S" }, function(body) got[#got + 1] = body end)
	conn:read_and_dispatch(0)
	eq(got[1][1].number, -1) eq(got[1][2].number, -2) eq(got[1][3].items[1].text, "a")
	-- One that ends too early and an array of nothing are passed over.
	received[1] = signal("s", "\9\0\0\0a\0") .. signal("a()", "\8\0\0\0\0\0\0\0" .. ("\0"):rep(8)) .. signal("y", "\7")
	conn:read_and_dispatch(0)
	eq(#got, 2) eq(got[2][1].number, 7) eq(conn.dbus_disconnect_reason, nil)
	stop()
	received[1] = signal("y", "\8")
	conn:read_and_dispatch(0)
	eq(#got, 2)
end

-- A key that has both a held binding and a fallback binding: its repeats go to neither.
function T.repeats_of_a_held_key_are_used_up()
	local bound = input_bindings.create_binding_index({
		{ id = "turn", scope = "thing", key_inputs = { "right" }, is_active_while_pressed = true },
		{ id = "next", scope = "thing", key_inputs = { "right" }, is_fallback = true },
	}, {})
	local held_keys, turned = input_bindings.create_held_keys(), 0
	local function press(is_repeat)
		-- A window makes the commands anew for each press.
		local commands = { turn = { run = function() turned = turned + 1 return true end } }
		return input_bindings.run_bound_command(bound, commands, "thing", "right", false, { held_keys = held_keys, key_name = "right", is_repeat = is_repeat })
	end
	eq(press(false), true)
	eq(press(true), true)
	eq(turned, 1)
end

return T
