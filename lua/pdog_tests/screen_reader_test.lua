-- What a screen reader is told (ui.accessibility_tree, ui.atspi), over a connection (dbus.polled_connection) whose sender is its own receiver.
local handed = require("pdog_tests.handed")
local arrange = require("ui.layout_functions")
local atspi = require("ui.atspi")
local choices = require("ui.choice")
local dbus = require("dbus.polled_connection")
local unix_socket_polled_dbus_connection = require("dbus.unix_socket_polled_dbus_connection")
local controls = require("ui.control")
local elements = require("ui.elements")
local fields = require("ui.text_field")
local grids = require("ui.grid")
local shown_grids = require("ui.grid_view")
local results = require("results")
local tables = require("tables.table")
local images = require("text.glyphs")
local keeping = require("ui.persistent_state")
local layouts = require("text.layout")
local lists = require("ui.list")
local meanings = require("ui.accessibility_tree")
local memory = require("bind.memory")
local socket_event_loops = require("linux.socket_event_loop")
local things_changes = require("object_store.change_tracking")
local trials = require("ui.test_window")
local typing = require("ui.text_field_renderer")
local v = require("dbus.variant_values")

local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)

local SPI, BASE = "org.a11y.atspi.", "/org/a11y/atspi/accessible/"
local style = support.style(16)
local ROW, COLUMN = arrange.create_row_layout(0), arrange.create_column_layout(0, { [4] = 1 })

local function eq(got, want, what)
	--: is(what, Optional(String))
	--: returns()
	if got ~= want then error((what or "") .. ": expected " .. tostring(want) .. ", got " .. tostring(got), 2) end
end

-- "OK", then the answer to Hello, by the bytes: a METHOD_RETURN for serial 1 that names the connection ":1.7".
local WELCOME = "OK 1\r\n"
local NAMED = "l\2\0\1\9\0\0\0\1\0\0\0\15\0\0\0\5\1u\0\1\0\0\0\8\1g\0\1s\0\0\4\0\0\0:1.7\0"

-- Forwards everything to recorded_dbus_connection, and keeps the handler that it is given.
local MethodCallHandlerRecordingDbusConnection = {}
MethodCallHandlerRecordingDbusConnection.__index = MethodCallHandlerRecordingDbusConnection
local function create_method_call_handler_recording_dbus_connection(recorded_dbus_connection)
	--: is(recorded_dbus_connection, dbus.PolledConnection)
	--: returns(MethodCallHandlerRecordingDbusConnection)
	local recorded_method_call_handler = nil --: is(recorded_method_call_handler, Optional(dbus.MethodCallHandler))
	return setmetatable({ recorded_dbus_connection = recorded_dbus_connection, recorded_method_call_handler = recorded_method_call_handler, unique_dbus_connection_name = recorded_dbus_connection.unique_dbus_connection_name,
		dbus_disconnect_reason = recorded_dbus_connection.dbus_disconnect_reason }, MethodCallHandlerRecordingDbusConnection)
end
function MethodCallHandlerRecordingDbusConnection:set_method_call_handler(handle_method_call)
	--: is(handle_method_call, dbus.MethodCallHandler)
	--: returns()
	self.recorded_method_call_handler = handle_method_call
	self.recorded_dbus_connection:set_method_call_handler(handle_method_call)
end
function MethodCallHandlerRecordingDbusConnection:call_method(destination, object_path, interface_name, method_name, signature, arguments, on_reply)
	--: is(destination, String); is(object_path, String); is(interface_name, String); is(method_name, String); is(signature, String)
	--: is(arguments, List(v.Value)); is(on_reply, Optional(Function({ dbus.IncomingReply }, {})))
	--: returns()
	self.recorded_dbus_connection:call_method(destination, object_path, interface_name, method_name, signature, arguments, on_reply)
end
function MethodCallHandlerRecordingDbusConnection:emit_signal(object_path, interface_name, signal_name, signature, arguments)
	--: is(object_path, String); is(interface_name, String); is(signal_name, String); is(signature, String); is(arguments, List(v.Value))
	--: returns()
	self.recorded_dbus_connection:emit_signal(object_path, interface_name, signal_name, signature, arguments)
end
function MethodCallHandlerRecordingDbusConnection:subscribe_to_signal(match_rule, on_signal)
	--: is(match_rule, dbus.SignalMatchRule); is(on_signal, dbus.SignalListener)
	--: returns(Function({}, {}))
	return self.recorded_dbus_connection:subscribe_to_signal(match_rule, on_signal)
end
function MethodCallHandlerRecordingDbusConnection:read_and_dispatch(timeout_ms)
	--: is(timeout_ms, Number)
	--: returns(Boolean)
	local has_read_data = self.recorded_dbus_connection:read_and_dispatch(timeout_ms)
	self.dbus_disconnect_reason = self.recorded_dbus_connection.dbus_disconnect_reason
	return has_read_data
end
function MethodCallHandlerRecordingDbusConnection:dispatch_until(is_done, timeout_ms)
	--: is(is_done, Function({}, { Boolean })); is(timeout_ms, Number)
	--: returns()
	self.recorded_dbus_connection:dispatch_until(is_done, timeout_ms)
	self.dbus_disconnect_reason = self.recorded_dbus_connection.dbus_disconnect_reason
end
function MethodCallHandlerRecordingDbusConnection:set_readable_callback(on_readable)
	--: is(on_readable, Optional(Function({}, {})))
	--: returns()
	self.recorded_dbus_connection:set_readable_callback(on_readable)
end
function MethodCallHandlerRecordingDbusConnection:close_polled_dbus_connection()
	--: returns()
	self.recorded_dbus_connection:close_polled_dbus_connection()
	self.dbus_disconnect_reason = self.recorded_dbus_connection.dbus_disconnect_reason
end
--: extends(MethodCallHandlerRecordingDbusConnection, dbus.PolledConnection)

-- get_dbus_method_call_handler(): What was set as the handler of conn.
--: Loop = { conn = dbus.PolledConnection, far = socket_event_loops.Socket, get_dbus_method_call_handler = Function({}, { dbus.MethodCallHandler }) }
local function loop()
	--: returns(Loop)
	local near, far = support.socket_pair()
	far:send(WELCOME)
	local is_hello_answered = false
	local bus = unix_socket_polled_dbus_connection.create_unix_socket_polled_dbus_connector({ user_id = 1000, memory = support.memory, watch_descriptor = function() end, connect_socket = function() return near, nil end,
		now_ms = function()
			-- The connection asks for the time while it waits. Like a bus, this only answers Hello once it has arrived.
			local received = not is_hello_answered and far:receive(65536, 0)
			if received and received.data:find("Hello", 1, true) then
				far:send(NAMED)
				is_hello_answered = true
			end
			return 0
		end })
	local conn, why = bus.open_connection("unix:path=/loop", 1000)
	if not conn then error(why or "") end
	far:receive(65536, 0)
	local method_call_handler_recording_dbus_connection = create_method_call_handler_recording_dbus_connection(conn)
	return { conn = method_call_handler_recording_dbus_connection, far = far, get_dbus_method_call_handler = function() return method_call_handler_recording_dbus_connection.recorded_method_call_handler or error("nothing answers") end }
end

-- What was sent arrives.
local function turn(l)
	--: is(l, Loop)
	--: returns()
	local got = l.far:receive(65536, 0)
	if got and got.data ~= "" then l.far:send(got.data) end
	while l.conn:read_and_dispatch(0) do end
end

local NAMES = { "Ada", "Bert", "Cleo", "Dora", "Emil", "Fay", "Gus", "Hal", "Ida", "Jon", "Kim", "Lea" }

--: Texts = { status = String, alert = String, done = String }
-- A field, a button, a disabled button and a list of people of which three fit in, or a table of them. says: with a status and an alert
-- before it.
--: Shown = { trial = trials.TestWindow, loop = Loop, reader = atspi.AtspiServer, choice = choices.ListSelection, heard = List(String), pressed = List(String), field = fields.Field, said = things_changes.ChangeLog, texts = Texts }
local function start(listening, password, as_table, says)
	--: is(says, Optional(Boolean))
	--: is(listening, Boolean)
	--: is(password, Optional(Boolean))
	--: is(as_table, Optional(Boolean))
	--: returns(Shown)
	local kept, choice, pressed = keeping.new(nil), choices.new(nil), {}
	--: is(pressed, List(String))
	local source = {
		count_items = function() return #NAMES end, find_key_at = function(i) return NAMES[i] end,
		find_index_of = function(key)
			for i, name in ipairs(NAMES) do
				if name == key then return i, true end
			end
			return 1, false
		end,
		get_name = function(key) return key .. " Lind" end,
	}
	--: is(source, controls.ItemSource)
	local clock = { now_ms = 0 }
	--: is(clock, trials.TestClock)
	local list = lists.new({ name = "People", item_source = source, source_queries = kept:get_item_query_queue():create_queries_for_source(source), list_selection = choice,
		open_items = function() end })
	local said, texts = things_changes.create_change_log(), { status = "", alert = "", done = "" }
	--: is(texts, Texts)
	local field = kept:get_text_field("find", { is_password = password, now_ms = function() return clock.now_ms end })
	local function button(name, disabled)
		--: is(name, String)
		--: is(disabled, Boolean)
		--: returns(elements.Element)
		return { discriminator = "group", key = name, layout_manager = ROW,
			control = { role = "button", name = name, is_disabled = disabled, is_focusable = true, press = function() pressed[#pressed + 1] = name end },
			children = { { discriminator = "text", text = name, style = style, color = 0xff000000 } } }
	end
	local function item(key)
		--: is(key, String)
		--: returns(elements.Element)
		return { discriminator = "group", layout_manager = ROW, control = as_table and list:get_row_control(key) or list:get_option_control(key),
			children = { { discriminator = "text", key = "first", text = key, style = style, color = 0xff000000, control = as_table and { role = "gridcell", name = key } or nil } } }
	end
	local function root()
		--: returns(elements.Element)
		local is = as_table and list:get_grid_control() or list:get_list_control()
		if as_table then is.column_names = { "First name" } end
		local children = {
			{ discriminator = "text", key = "field", text = field.edited_text:text(), style = style, color = 0xff000000, editor = typing.prepare_editor(field, style),
				editor_revision = field:get_edit_revision(), selection_color = 0xff8888ff, caret_color = 0xffff0000,
				control = typing.create_text_field_control({ accessible_name = "Find", text_field = field, on_editing_ended = nil }) },
			button("Go", false), button("Stop", true),
			{ discriminator = "view", key = "people", scrolling_layout = arrange.scrolling_list_layout, item_source = source, create_item_element = item, control = is },
		}
		--: is(children, List(elements.Element))
		if says then
			said:record_read("texts")
			for i, role in ipairs({ "status", "alert" }) do
				local text = role == "status" and texts.status or texts.alert
				table.insert(children, i, { discriminator = "text", key = role, text = text, style = style, color = 0xff000000, control = { role = role, name = text } })
			end
			if texts.done ~= "" then
				children[#children + 1] = { discriminator = "text", key = "done", text = texts.done, style = style, color = 0xff000000,
					control = { role = "progressbar", name = "Being stored", value_text = texts.done } }
			end
		end
		return { discriminator = "group", layout_manager = COLUMN, children = children }
	end
	local person = { is_right_to_left = false, get_text_style = function() return style end }
	--: is(person, elements.UserPreferences)
	local trial = trials.new({ user_preferences = person, glyphs = support.glyphs(), memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = kept, create_root_element = root,
		width = 200, height = 160, clock = clock })
	local l, heard = loop(), {}
	local conn = l.conn
	--: is(heard, List(String))
	for _, member in ipairs({ "StateChanged", "ChildrenChanged", "PropertyChange", "TextChanged", "TextCaretMoved", "TextSelectionChanged",
		"SelectionChanged", "Activate", "Announcement" }) do
		conn:subscribe_to_signal({ sender_name = nil, interface_name = nil, signal_name = member }, function(body)
			--: is(body, List(v.Value))
			heard[#heard + 1] = member .. " " .. (v.as_text(body[1]) or "") .. " " .. (v.as_number(body[2]) or "") .. " "
				.. (v.as_text(v.as_variant_value(body[4])) or "")
		end)
	end
	local reader = atspi.new(conn, "Test")
	reader:add_window(trial.ui, "People of mine")
	if listening then
		conn:emit_signal("/org/a11y/atspi/registry", SPI .. "Registry", "EventListenerRegistered", "", {})
		turn(l)
	end
	return { trial = trial, loop = l, reader = reader, choice = choice, heard = heard, pressed = pressed, field = field, said = said, texts = texts }
end

local function told(shown)
	--: is(shown, Shown)
	--: returns(String)
	shown.trial:process_pending_changes()
	shown.reader:report_changes()
	turn(shown.loop)
	table.sort(shown.heard)
	local all = table.concat(shown.heard, ", ")
	for i = #shown.heard, 1, -1 do shown.heard[i] = nil end
	return all
end

-- What a client gets when it asks; values as text, lists in brackets.
local function plain(value)
	--: is(value, Optional(v.Value))
	--: returns(String)
	if not value then return "nothing" end
	if value.discriminator == "items" then
		local parts = {}
		--: is(parts, List(String))
		for _, one in ipairs(value.items) do parts[#parts + 1] = plain(one) end
		return "[" .. table.concat(parts, " ") .. "]"
	elseif value.discriminator == "variant" then return plain(value.value)
	elseif value.discriminator == "text" then return value.text
	elseif value.discriminator == "number" then return tostring(value.number)
	elseif value.discriminator == "flag" then return tostring(value.flag)
	else return error("unexpected " .. value.discriminator) end
end

local function ask(shown, path, interface, member, args)
	--: is(shown, Shown)
	--: is(path, String)
	--: is(interface, String)
	--: is(member, String)
	--: is(args, List(v.Value))
	--: returns(String)
	local answer = shown.loop.get_dbus_method_call_handler()({ object_path = BASE .. path, interface_name = interface, method_name = member, arguments = args, sender_name = nil })
	if answer.error_name then return "error " .. (answer.error_name:match("[^.]*$") or "") end
	local parts = {}
	--: is(parts, List(String))
	for _, one in ipairs(answer.body) do parts[#parts + 1] = plain(one) end
	return table.concat(parts, " ")
end

local function get(shown, path, interface, name)
	--: is(shown, Shown)
	--: is(path, String)
	--: is(interface, String)
	--: is(name, String)
	--: returns(String)
	return ask(shown, path, "org.freedesktop.DBus.Properties", "Get", { v.text(SPI .. interface), v.text(name) })
end

local function call(shown, path, member, numbers)
	--: is(shown, Shown)
	--: is(path, String)
	--: is(member, String)
	--: is(numbers, List(Number))
	--: returns(String)
	local interface, name = member:match("^(%a+)%.(%a+)$")
	if not interface or not name then error(member) end
	local args = {}
	--: is(args, List(v.Value))
	for i, n in ipairs(numbers) do args[i] = v.number(n) end
	return ask(shown, path, SPI .. interface, name, args)
end

local FIELD, LIST = "1/_2ffield", "1/_2fpeople"
local FAR = LIST .. "_2fKim"

local function has_state(shown, path, bit)
	--: is(shown, Shown)
	--: is(path, String)
	--: is(bit, Number)
	--: returns(Boolean)
	local low, high = call(shown, path, "Accessible.GetState", {}):match("^%[(%d+) (%d+)%]$")
	local word = tonumber(bit < 32 and low or high) or 0
	return math.floor(word / 2 ^ (bit % 32)) % 2 == 1
end

local T = {}

function T.what_there_is_and_what_it_is_called()
	--: returns()
	local shown = start(false)
	eq(get(shown, "root", "Accessible", "Name"), "Test")
	eq(call(shown, "root", "Accessible.GetChildAtIndex", { 0 }), "[:1.7 " .. BASE .. "1]")
	eq(get(shown, "1", "Accessible", "Name"), "People of mine")
	eq(get(shown, "1", "Accessible", "ChildCount"), "4")
	eq(call(shown, "1", "Accessible.GetChildAtIndex", { 3 }), "[:1.7 " .. BASE .. LIST .. "]")
	eq(call(shown, FIELD, "Accessible.GetRoleName", {}), "entry")
	eq(call(shown, LIST, "Accessible.GetRole", {}), "98")
	eq(get(shown, LIST, "Accessible", "ChildCount"), "12")
	eq(call(shown, LIST, "Accessible.GetIndexInParent", {}), "3")
	eq(call(shown, "1/_2fStop", "Accessible.GetIndexInParent", {}), "2")
	-- A button is called what is written on it; that isn't said twice.
	eq(get(shown, "1/_2fGo", "Accessible", "ChildCount"), "0")
	eq(has_state(shown, "1/_2fGo", 24), true, "sensitive") eq(has_state(shown, "1/_2fStop", 24), false, "sensitive")
	eq(get(shown, "1/_2fnowhere", "Accessible", "Name"), "error UnknownObject")
	eq(call(shown, FIELD, "Accessible.DoSomething", {}), "error UnknownMethod")
end

function T.an_item_that_is_not_made()
	--: returns()
	local shown = start(false)
	eq(call(shown, LIST, "Accessible.GetChildAtIndex", { 10 }), "[:1.7 " .. BASE .. FAR .. "]")
	eq(get(shown, FAR, "Accessible", "Name"), "Kim Lind")
	eq(call(shown, FAR, "Accessible.GetIndexInParent", {}), "10")
	eq(get(shown, FAR, "Accessible", "Parent"), "[:1.7 " .. BASE .. LIST .. "]")
	eq(has_state(shown, FAR, 25), false, "showing")
	eq(call(shown, FAR, "Component.ScrollTo", { 6 }), "true")
	shown.trial:process_pending_changes()
	eq(has_state(shown, FAR, 25), true, "showing after it was scrolled to")
	eq(call(shown, FAR, "Action.DoAction", { 0 }), "true")
	eq(shown.choice:is_key_selected("Kim"), true)
	eq(has_state(shown, FAR, 23), true, "selected")
end

function T.a_table_has_rows_of_cells()
	--: returns()
	local shown = start(false, false, true)
	local first = LIST .. "_2fAda"
	eq(call(shown, LIST, "Accessible.GetRoleName", {}), "table") eq(call(shown, first, "Accessible.GetRoleName", {}), "table row")
	eq(get(shown, first, "Accessible", "Name"), "Ada Lind") eq(get(shown, first, "Accessible", "ChildCount"), "1")
	local cell = call(shown, first, "Accessible.GetChildAtIndex", { 0 }):match("([^/]*/[^/]*)%]$") or ""
	eq(call(shown, cell, "Accessible.GetRoleName", {}), "table cell") eq(get(shown, cell, "Accessible", "Name"), "Ada")
	eq(get(shown, cell, "Accessible", "Parent"), "[:1.7 " .. BASE .. first .. "]")
	eq(has_state(shown, first, 22), true, "selectable") eq(has_state(shown, cell, 22), false, "selectable")
	eq(get(shown, LIST, "Table", "NRows"), "12") eq(get(shown, LIST, "Table", "NColumns"), "1")
	eq(call(shown, LIST, "Table.GetAccessibleAt", { 0, 0 }), "[:1.7 " .. BASE .. cell .. "]")
	eq(get(shown, cell, "TableCell", "Position"), "[0 0]") eq(get(shown, cell, "TableCell", "Table"), "[:1.7 " .. BASE .. LIST .. "]")
	local column = LIST .. "_231"
	eq(call(shown, LIST, "Table.GetColumnDescription", { 0 }), "First name") eq(call(shown, LIST, "Table.GetColumnDescription", { 1 }), "")
	eq(call(shown, LIST, "Table.GetColumnHeader", { 0 }), "[:1.7 " .. BASE .. column .. "]")
	eq(call(shown, LIST, "Table.GetColumnHeader", { 7 }), "[ /org/a11y/atspi/null]")
	eq(call(shown, cell, "TableCell.GetColumnHeaderCells", {}), "[[:1.7 " .. BASE .. column .. "]]")
	eq(call(shown, column, "Accessible.GetRoleName", {}), "table column header") eq(get(shown, column, "Accessible", "Name"), "First name")
	eq(get(shown, column, "Accessible", "Parent"), "[:1.7 " .. BASE .. LIST .. "]")
	eq(call(shown, LIST, "Table.AddRowSelection", { 10 }), "true") eq(call(shown, LIST, "Table.GetSelectedRows", {}), "[10]")
	eq(call(shown, LIST, "Table.IsRowSelected", { 10 }), "true") eq(call(shown, LIST, "Table.IsRowSelected", { 9 }), "false")
	-- One that isn't made is a row as well.
	eq(call(shown, FAR, "Accessible.GetRoleName", {}), "table row") eq(get(shown, FAR, "Accessible", "ChildCount"), "0")
	eq(call(shown, FAR, "Accessible.GetAttributes", {}):find("[posinset 11]", 1, true) ~= nil, true)
	-- Under the pointer is the cell, where a list has only the item.
	local ui = shown.trial.ui
	local node = ui.tree_state.nodes_by_path["/people/Ada/first"] or error("no cell", 0)
	eq(meanings.new(ui):find_id_at(node.drawn_x + 2, node.drawn_y + 2), "/people/Ada/first")
	local plain_list = start(false).trial.ui
	eq(meanings.new(plain_list):find_id_at(node.drawn_x + 2, node.drawn_y + 2), "/people/Ada")
end

function T.pressing()
	--: returns()
	local shown = start(false)
	eq(call(shown, "1/_2fGo", "Action.DoAction", { 0 }), "true")
	eq(call(shown, "1/_2fStop", "Action.DoAction", { 0 }), "false")
	eq(table.concat(shown.pressed, " "), "Go")
	eq(call(shown, "1/_2fGo", "Component.GrabFocus", {}), "true")
	eq(shown.trial.ui.tree_state.focused_path, "/Go")
	eq(call(shown, "1/_2fStop", "Component.GrabFocus", {}), "false")
end

function T.what_is_chosen()
	--: returns()
	local shown = start(false)
	eq(call(shown, LIST, "Selection.SelectChild", { 10 }), "true")
	eq(call(shown, LIST, "Selection.SelectChild", { 1 }), "true")
	eq(get(shown, LIST, "Selection", "NSelectedChildren"), "2")
	eq(call(shown, LIST, "Selection.GetSelectedChild", { 1 }), "[:1.7 " .. BASE .. FAR .. "]")
	eq(call(shown, LIST, "Selection.DeselectChild", { 10 }), "true")
	eq(get(shown, LIST, "Selection", "NSelectedChildren"), "1")
	eq(call(shown, LIST, "Selection.SelectAll", {}), "true")
	eq(shown.choice.selected_count, 12)
end

function T.text_by_characters_words_and_lines()
	--: returns()
	local shown = start(false)
	shown.trial:press_element("textbox", "Find")
	shown.trial:type_text("Zoë läuft weg")
	eq(call(shown, FIELD, "Text.GetText", { 0, -1 }), "Zoë läuft weg")
	eq(get(shown, FIELD, "Text", "CharacterCount"), "13") eq(get(shown, FIELD, "Text", "CaretOffset"), "13")
	eq(call(shown, FIELD, "Text.GetStringAtOffset", { 2, 0 }), "ë 2 3")
	eq(call(shown, FIELD, "Text.GetStringAtOffset", { 5, 1 }), "läuft  4 10")
	eq(call(shown, FIELD, "Text.GetStringAtOffset", { 3, 1 }), "Zoë  0 4")
	eq(call(shown, FIELD, "Text.GetStringAtOffset", { 5, 3 }), "Zoë läuft weg 0 13")
	eq(call(shown, FIELD, "Text.SetSelection", { 0, 0, 4 }), "true")
	eq(call(shown, FIELD, "Text.GetSelection", { 0 }), "0 4")
	eq(call(shown, FIELD, "EditableText.DeleteText", { 0, 4 }), "true")
	eq(shown.field.edited_text:text(), "läuft weg")
end

function T.a_password_is_not_told()
	--: returns()
	local shown = start(true, true)
	shown.trial:press_element("textbox", "Find")
	told(shown)
	shown.trial:type_text("ab")
	local all = told(shown)
	eq(all:find("TextChanged insert 0 ••", 1, true) ~= nil, true, all)
	eq(call(shown, FIELD, "Text.GetText", { 0, -1 }), "••")
	eq(call(shown, FIELD, "Text.GetCharacterAtOffset", { 0 }), "8226")
	eq(call(shown, FIELD, "Accessible.GetRoleName", {}), "password text")
end

function T.what_happens_is_told_to_who_listens()
	--: returns()
	local shown = start(true)
	shown.trial:press_element("textbox", "Find")
	eq(told(shown):find("StateChanged focused 1 ", 1, true) ~= nil, true)
	shown.trial:type_text("ab")
	eq(told(shown), "TextCaretMoved  2 , TextChanged insert 0 ab")
	-- The focus is said to be on the active item. Only what somebody asked about is told of beyond that.
	shown.trial:press_key("tab") shown.trial:press_key("tab")
	eq(told(shown), "StateChanged focused 0 , StateChanged focused 1 ")
	eq(has_state(shown, LIST .. "_2fBert", 23), false)
	eq(get(shown, LIST, "Selection", "NSelectedChildren"), "0")
	shown.trial:press_key("down")
	eq(told(shown), "SelectionChanged  0 , StateChanged focused 0 , StateChanged focused 1 , StateChanged selected 1 ")
end

function T.how_something_went_is_read_out_wherever_the_focus_is()
	--: returns()
	local shown = start(true, false, false, true)
	told(shown)
	-- 1: when there is a moment, 2: at once.
	shown.texts.status = "Taken back"
	shown.said:record_change("texts")
	eq(told(shown):match("Announcement[^,]*"), "Announcement  1 Taken back")
	eq(told(shown):match("Announcement[^,]*"), nil, "only once")
	shown.texts.alert = "Refused"
	shown.said:record_change("texts")
	eq(told(shown):match("Announcement[^,]*"), "Announcement  2 Refused")
	shown.texts.alert = ""
	shown.said:record_change("texts")
	eq(told(shown):match("Announcement[^,]*"), nil, "nothing is said when it goes")
end

function T.how_far_something_is()
	--: returns()
	local shown = start(true, false, false, true)
	local DONE = "1/_2fdone"
	shown.texts.done = "0.25"
	shown.said:record_change("texts")
	told(shown)
	eq(call(shown, DONE, "Accessible.GetRoleName", {}), "progress bar") eq(get(shown, DONE, "Accessible", "Name"), "Being stored")
	eq(get(shown, DONE, "Value", "CurrentValue"), "0.25") eq(get(shown, DONE, "Value", "MaximumValue"), "1")
	shown.texts.done = "0.5"
	shown.said:record_change("texts")
	eq(told(shown):match("PropertyChange accessible%-value[^,]*"), "PropertyChange accessible-value 0 ")
	eq(get(shown, DONE, "Value", "CurrentValue"), "0.5")
	shown.said:record_change("texts")
	eq(told(shown):match("accessible%-value"), nil, "only when it's something else")
end

function T.nothing_is_told_while_nobody_listens()
	--: returns()
	local shown = start(false)
	shown.trial:press_element("textbox", "Find")
	shown.trial:type_text("ab")
	eq(told(shown), "")
end

-- A table that draws its cells itself (ui.grid_view).
function T.cells_that_are_only_drawn()
	--: returns()
	local values = {}
	--: is(values, List(List(tables.Value)))
	for i = 1, 300 do values[i] = { "name " .. i, i } end
	local columns = tables.columns({ "Name", "Count" }, false)
	local ready = {}
	--: is(ready, List(Function({}, {})))
	local tools = { now_ms = function() return 0 end, schedule = function(go) ready[#ready + 1] = go end }
	--: is(tools, results.EventLoop)
	local read_rows = function(asked, told)
		--: is(asked, tables.RowsRequest)
		--: is(told, results.ResultCallback(tables.RowPage))
		--: returns(results.Operation)
		local place, rows = asked.row_position, {}
		--: is(rows, List(tables.Row))
		local key = tonumber(place.key or "") or 1
		local first = place.discriminator == "last" and 300 - asked.count + 1 or place.discriminator == "after" and key + 1 or place.discriminator == "before" and key - asked.count or key
		local last = math.min(300, place.discriminator == "before" and key - 1 or first + asked.count - 1)
		first = math.max(1, first)
		for i = first, last do rows[#rows + 1] = { key = ("%d"):format(i), sort_position = i, number = nil, values = values[i] or {} } end
		local found = { rows = rows, start_fraction = (first - 1) / 300, end_fraction = last / 300, is_first = first == 1, is_last = last == 300 } --: is(found, tables.RowPage)
		told(results.success(found))
		return results.create_operation_sequence().operation
	end
	local count_rows = function(_, told)
		--: is(told, results.ResultCallback(Number))
		--: returns(results.Operation)
		told(results.success(300))
		return results.create_operation_sequence().operation
	end
	local own = { name = "Fruit", columns = columns, kinds = {}, removes = false, read_rows = read_rows, count_rows = count_rows }
	--: is(own, tables.Table)
	local grid, kept = grids.new({ event_loop = tools, table = own }), keeping.new(nil)
	local person = { is_right_to_left = false, get_text_style = function() return style end } --: is(person, elements.UserPreferences)
	local part = shown_grids.new(grid, { user_preferences = person, ui_state = kept, accessible_name = "Fruit", get_colors = function() return { text_color = 0xff000000, background_color = 0xffffffff, opaque_background_color = 0xffffffff, accent_color = 0xff0000ff } end })
	local trial = trials.new({ user_preferences = person, glyphs = support.glyphs(), memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = kept, create_root_element = function() return part:create_element("table") end, width = 400, height = 200, clock = { now_ms = 0 } })
	for _ = 1, 5 do trial:advance_time(20) end
	trial:press_key("tab") trial:press_key("down") trial:press_key("end", "ctrl")
	for _ = 1, 3 do trial:advance_time(20) end
	local meaning = meanings.new(trial.ui)
	local id = meaning:get_focused_id() or ""
	local about = meaning:describe_object(id)
	local above, index = meaning:get_parent_id(id)
	eq(about and about.control.name, "300", "the active cell")
	eq(about and about.control.is_selected, true, "it's chosen")
	eq(index, 600, "the last of all")
	eq(meaning:get_child_id(above or "", 599), (id:gsub("##2#", "##1#")), "the one before it")
	eq(meaning:get_child_id(above or "", 1), nil, "the first isn't here")
	local box = about and about.box
	eq(box and meaning:find_id_at(box.x + 2, box.y + 2), id, "what is there")
	local l = loop()
	local reader = atspi.new(l.conn, "Test")
	reader:add_window(trial.ui, "Fruit")
	local path = BASE .. "1/" .. id:gsub("[^A-Za-z0-9]", function(c) return ("_%02x"):format(c:byte() or 0) end)
	local function get(interface, name)
		--: is(interface, String)
		--: is(name, String)
		--: returns(String)
		local answer = l.get_dbus_method_call_handler()({ object_path = path, interface_name = "org.freedesktop.DBus.Properties", method_name = "Get", arguments = { v.text(SPI .. interface), v.text(name) }, sender_name = nil })
		return plain(answer.body[1])
	end
	eq(get("TableCell", "Position") .. get("Accessible", "Name"), "[299 1]300", "what a client hears")
	path = path:match("^(.*)_23_23") or ""
	eq(get("Table", "NRows") .. " " .. get("Table", "NColumns"), "300 2", "how large it is")
end

return T
