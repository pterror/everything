-- A client for input methods over D-Bus, for X11, and for Wayland compositors without text-input-v3. Uses fcitx5 if its service is running
-- (org.fcitx.Fcitx.InputMethod1 and InputContext1 on the session bus), or else IBus (org.freedesktop.IBus on its own bus). The interfaces
-- are used as in fcitx5's dbusfrontend, fcitx5-gtk, and bus/inputcontext.c and client/gtk3 in IBus.
--
-- Only connects when a text field has the focus.
local bit = require("bit")
local dbus = require("dbus.polled_connection")
local display = require("draw.display_list")
local input_methods = require("input.input_method")
local text_inputs = require("window.text_input")
local value = require("dbus.variant_values")

local as_number, as_text, as_flag, as_items = value.as_number, value.as_text, value.as_flag, value.as_items
local as_variant_value = value.as_variant_value
local number, text_value, items = value.number, value.text, value.items

--: local Reply = dbus.IncomingReply
--: InputMethodReplyCallback = Function({ Reply }, {})
--: local Match = dbus.SignalMatchRule
--: local Listener = dbus.SignalListener
--: local Bus = dbus.PolledConnection
-- program_name: The name that input methods know this program by.
-- connect_session_bus, connect_ibus: Return nil if there is no connection.
-- has_screen_caret_positions: Whether caret_rect is in device pixels of the screen, as on X11, instead of relative to the surface.
--: InputMethodDependencies = { program_name = String, has_screen_caret_positions = Boolean, now_ms = Function({}, { Number }), connect_session_bus = Function({}, { Optional(Bus) }), connect_ibus = Function({}, { Optional(Bus) }) }
--: is_data_type(InputMethodDependencies)

--: local PreeditSegment = input_methods.PreeditSegment
--: local InputMethodPreedit = input_methods.InputMethodPreedit
--: local InputMethodUpdate = input_methods.InputMethodUpdate
-- on_update: Updates that arrive together are reported as one. All updates are ignored while no text field has the focus.
-- on_key_forwarded(keysym, real_modifier_mask, is_release): A key that the input method sends back, which the window must process as typed.
--: InputMethodCallbacks = { on_update = Function({ InputMethodUpdate }, {}), on_key_forwarded = Function({ Number, Number, Boolean }, {}) }
--: is_data_type(InputMethodCallbacks)

-- caret_rect: In logical pixels, relative to the surface.
-- scale: Device pixels per logical pixel.
--: ScaledTextInputState = { text = String, cursor_byte = Number, anchor_byte = Number, caret_rect = display.LogicalRect, is_multiline = Optional(Boolean), purpose = Optional(OneOf("normal", "password")), scale = Number }
--: extends(ScaledTextInputState, text_inputs.TextInputState)
-- keycode: An X keycode: evdev's + 8.
--: InputMethodKeyEvent = { keysym = Number, keycode = Number, real_modifier_mask = Number, is_release = Boolean, time_ms = Number, is_repeat = Boolean }
-- A key that the window hasn't processed yet.
--: PendingKeyEvent = { deliver_key = Function({}, {}), is_answered = Boolean, is_handled = Boolean, answer_deadline_ms = Number }
-- service: "fcitx" or "ibus".
-- lacks_set_cursor_rect_v2: For older versions of fcitx5.
--: InputContext = { service = String, connection = Bus, bus_name = String, interface_name = String, object_path = String, unsubscribe_functions = List(Function({}, {})), lacks_set_cursor_rect_v2 = Boolean }
-- What was last sent to the input context, as texts to compare with.
--: SentState = { is_focus_sent = Boolean, surrounding_text_key = Optional(String), caret_rect_key = Optional(String) }

local M = {}
local InputMethodClient = {}
InputMethodClient.__index = InputMethodClient

-- Without an answer after this time, the window processes the key itself, so that typing still works if the input method hangs.
local KEY_ANSWER_TIMEOUT_MS = 1500

local DBUS_DEST, DBUS_PATH, DBUS_IFACE = "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus"

local function is_continuation_byte(text, position)
	--: is(text, String)
	--: returns(Boolean)
	return text:find("^[\128-\191]", position) ~= nil
end

local function count_code_points_before(text, byte_offset)
	--: is(text, String)
	--: returns(Number)
	local count = 0
	for position = 1, math.min(byte_offset, #text) do
		if not is_continuation_byte(text, position) then count = count + 1 end
	end
	return count
end

local function move_forward(text, byte_offset, code_point_count)
	--: is(text, String)
	--: returns(Number)
	while code_point_count > 0 and byte_offset < #text do
		byte_offset = byte_offset + 1
		while is_continuation_byte(text, byte_offset + 1) do byte_offset = byte_offset + 1 end
		code_point_count = code_point_count - 1
	end
	return byte_offset
end

local function move_backward(text, byte_offset, code_point_count)
	while code_point_count > 0 and byte_offset > 0 do
		byte_offset = byte_offset - 1
		while byte_offset > 0 and is_continuation_byte(text, byte_offset + 1) do byte_offset = byte_offset - 1 end
		code_point_count = code_point_count - 1
	end
	return byte_offset
end

local function byte_offset_from_code_point_offset(text, code_point_offset) return move_forward(text, 0, code_point_offset) end

-- From fcitx-utils/capabilityflags.h and textformatflags.h.
local FCITX_PREEDIT, FCITX_FORMATTED, FCITX_SURROUNDING = 2, 16, 64
local FCITX_RELATIVE_RECT, FCITX_REPORT_REPEAT = 2 ^ 24, 2 ^ 38
local FCITX_UNDERLINE, FCITX_HIGHLIGHT = 8, 16
local FCITX_REPEAT_STATE = 2 ^ 31
local FCITX_IM_PATH, FCITX_IM_IFACE = "/org/freedesktop/portal/inputmethod", "org.fcitx.Fcitx.InputMethod1"
local FCITX_IC_IFACE = "org.fcitx.Fcitx.InputContext1"
local FCITX_NAMES = { "org.fcitx.Fcitx5", "org.freedesktop.portal.Fcitx" }

-- From ibustypes.h and ibusattribute.h.
local IBUS_CAP_PREEDIT, IBUS_CAP_FOCUS, IBUS_CAP_SURROUNDING = 1, 8, 32
local IBUS_RELEASE = 2 ^ 30
local IBUS_ATTR_UNDERLINE, IBUS_ATTR_BACKGROUND, IBUS_ATTR_HINT = 1, 3, 4
local IBUS_HINT_SELECTION, IBUS_HINT_NONE = 2, 256
local IBUS_NAME, IBUS_PATH, IBUS_IFACE = "org.freedesktop.IBus", "/org/freedesktop/IBus", "org.freedesktop.IBus"
local IBUS_IC_IFACE = "org.freedesktop.IBus.InputContext"

-- An IBusText (ibustext.c) is ("IBusText", {}, text, <("IBusAttrList", {}, [<attribute>...])>). An attribute is
-- ("IBusAttribute", {}, type, value, start, end), with its start and end in code points.
local function ibus_text_from_string(text)
	local attributes = items({ text_value("IBusAttrList"), items({}), items({}) })
	return value.variant("(sa{sv}sv)", items({ text_value("IBusText"), items({}), text_value(text),
		value.variant("(sa{sv}av)", attributes) }))
end

-- Returns an empty string and no attributes if the value isn't an IBusText.
local function string_and_attributes_from_ibus_text(ibus_text)
	--: is(ibus_text, Optional(value.Value))
	--: returns(String, List(IBusAttribute))
	local attributes = {}
	--: IBusAttribute = { attribute_type = Number, attribute_value = Number, start_code_point_offset = Number, end_code_point_offset = Number }
	--: is(attributes, List(IBusAttribute))
	local text_fields = as_items(as_variant_value(ibus_text)) or {}
	if as_text(text_fields[1]) ~= "IBusText" then return "", attributes end
	local attribute_list_fields = as_items(as_variant_value(text_fields[4])) or {}
	for _, attribute_variant in ipairs(as_items(attribute_list_fields[3]) or {}) do
		local attribute_fields = as_items(as_variant_value(attribute_variant)) or {}
		local attribute_type, attribute_value, start_code_point_offset, end_code_point_offset = as_number(attribute_fields[3]), as_number(attribute_fields[4]), as_number(attribute_fields[5]), as_number(attribute_fields[6])
		if as_text(attribute_fields[1]) == "IBusAttribute" and attribute_type and attribute_value and start_code_point_offset and end_code_point_offset then
			attributes[#attributes + 1] = { attribute_type = attribute_type, attribute_value = attribute_value, start_code_point_offset = start_code_point_offset, end_code_point_offset = end_code_point_offset }
		end
	end
	return as_text(text_fields[3]) or "", attributes
end

local function create_empty_sent_state()
	--: returns(SentState)
	return { is_focus_sent = false, surrounding_text_key = nil, caret_rect_key = nil }
end

function M.create_client(dependencies, callbacks)
	--: is(dependencies, InputMethodDependencies)
	--: is(callbacks, InputMethodCallbacks)
	--: returns(InputMethodClient)
	local pending_keys = {}
	--: is(pending_keys, List(PendingKeyEvent))
	return setmetatable({ dependencies = dependencies, callbacks = callbacks, pending_keys = pending_keys, is_window_focused = false, text_input_state = nil,
		displayed_preedit = nil, latest_ibus_preedit = nil, pending_update = nil, sent_state = create_empty_sent_state(), session_connection = nil, ibus_connection = nil, input_context = nil,
		is_searching = false }, InputMethodClient)
end

-- Returns whether keys go to the input method, if there is one.
function InputMethodClient:accepts_keys()
	--: returns(Boolean)
	return self.is_window_focused and self.text_input_state ~= nil
end

function InputMethodClient:watch_connection(connection)
	--: is(connection, Bus)
	--: returns()
	connection:set_readable_callback(function()
		connection:read_and_dispatch(0)
		self:send_pending_update()
		if connection.dbus_disconnect_reason then self:discard_input_context(connection) end
	end)
end

-- The window processes all keys that weren't answered. The next time a text field gets the focus, the client looks for an input method
-- again.
-- connection: Is closed, too; nil: The connection still works.
function InputMethodClient:discard_input_context(connection)
	--: is(connection, Optional(Bus))
	--: returns()
	if connection then
		connection:close_polled_dbus_connection()
		if connection == self.session_connection then self.session_connection = nil end
		if connection == self.ibus_connection then self.ibus_connection = nil end
	end
	local input_context = self.input_context
	if input_context and not input_context.connection.dbus_disconnect_reason then
		for _, unsubscribe in ipairs(input_context.unsubscribe_functions) do unsubscribe() end
	end
	self.input_context, self.is_searching = nil, false
	for _, pending_key in ipairs(self.pending_keys) do pending_key.is_answered = true end
	self:deliver_answered_keys()
	self:set_preedit(nil)
	self:send_pending_update()
end

-- Until an input method is found, the window processes all keys itself.
function InputMethodClient:find_input_method()
	--: returns()
	if self.input_context or self.is_searching then return end
	self.is_searching = true
	if not self.session_connection then
		local session_connection = self.dependencies.connect_session_bus()
		self.session_connection = session_connection
		if session_connection then
			self:watch_connection(session_connection)
			-- fcitx5 has quit.
			session_connection:subscribe_to_signal({ sender_name = DBUS_DEST, interface_name = DBUS_IFACE, signal_name = "NameOwnerChanged" },
				function(body)
					local input_context = self.input_context
					if input_context and input_context.service == "fcitx" and as_text(body[2]) == input_context.bus_name then self:discard_input_context(nil) end
				end)
		end
	end
	self:try_fcitx(1)
end

function InputMethodClient:try_ibus()
	--: returns()
	if self.ibus_connection then
		self.ibus_connection:close_polled_dbus_connection()
		self.ibus_connection = nil
	end
	local connection = self.dependencies.connect_ibus()
	if not connection then
		self.is_searching = false
		return
	end
	self.ibus_connection = connection
	self:watch_connection(connection)
	connection:call_method(IBUS_NAME, IBUS_PATH, IBUS_IFACE, "CreateInputContext", "s", { text_value(self.dependencies.program_name) },
		function(reply)
			local object_path = reply.is_success and as_text(reply.body[1])
			if not object_path then return self:discard_input_context(connection) end
			connection:call_method(DBUS_DEST, DBUS_PATH, DBUS_IFACE, "GetNameOwner", "s", { text_value(IBUS_NAME) }, function(owner)
				self:use_ibus_context(connection, owner.is_success and as_text(owner.body[1]) or nil, object_path)
			end)
		end)
end

-- Tries the bus names of fcitx5, starting with the one at name_index, and then IBus.
function InputMethodClient:try_fcitx(name_index)
	--: is(name_index, Number)
	--: returns()
	local bus_name, session_connection = FCITX_NAMES[name_index], self.session_connection
	if not bus_name or not session_connection then return self:try_ibus() end
	session_connection:call_method(DBUS_DEST, DBUS_PATH, DBUS_IFACE, "GetNameOwner", "s", { text_value(bus_name) }, function(owner)
		--: is(owner, Reply)
		local unique_name = owner.is_success and as_text(owner.body[1])
		if not unique_name then return self:try_fcitx(name_index + 1) end
		local hints = items({ items({ text_value("program"), text_value(self.dependencies.program_name) }),
			items({ text_value("display"), text_value("wayland:") }) })
		session_connection:call_method(unique_name, FCITX_IM_PATH, FCITX_IM_IFACE, "CreateInputContext", "a(ss)", { hints }, function(reply)
			--: is(reply, Reply)
			local object_path = reply.is_success and as_text(reply.body[1])
			if object_path then
				self:use_fcitx_context(session_connection, unique_name, object_path)
			else
				self:try_fcitx(name_index + 1)
			end
		end)
	end)
end

-- owner_name: The unique name that sends the signals of the input context; nil: unknown.
function InputMethodClient:use_input_context(input_context, owner_name, listeners_by_signal)
	--: is(input_context, InputContext)
	--: is(owner_name, Optional(String))
	--: is(listeners_by_signal, Map(String, Listener))
	--: returns()
	self.input_context, self.is_searching, self.sent_state = input_context, false, create_empty_sent_state()
	for signal_name, listener in pairs(listeners_by_signal) do
		input_context.unsubscribe_functions[#input_context.unsubscribe_functions + 1] = input_context.connection:subscribe_to_signal({ sender_name = owner_name, object_path = input_context.object_path, interface_name = input_context.interface_name, signal_name = signal_name },
			function(body) if self.input_context == input_context then listener(body) end end)
	end
end

function InputMethodClient:use_fcitx_context(connection, owner_name, object_path)
	--: is(connection, Bus); is(owner_name, String); is(object_path, String)
	--: returns()
	local input_context = { service = "fcitx", connection = connection, bus_name = owner_name, interface_name = FCITX_IC_IFACE, object_path = object_path, unsubscribe_functions = {}, lacks_set_cursor_rect_v2 = false }
	--: is(input_context, InputContext)
	self:use_input_context(input_context, owner_name, {
		CommitString = function(arguments) self:add_committed_text(as_text(arguments[1])) end,
		UpdateFormattedPreedit = function(arguments)
			local segments, cursor = as_items(arguments[1]), as_number(arguments[2])
			if segments and cursor then self:set_fcitx_preedit(segments, cursor) end
		end,
		DeleteSurroundingText = function(arguments) self:add_surrounding_deletion(as_number(arguments[1]), as_number(arguments[2])) end,
		ForwardKey = function(arguments)
			local keysym, modifier_state, is_release = as_number(arguments[1]), as_number(arguments[2]), as_flag(arguments[3])
			if keysym and modifier_state and is_release ~= nil then self.callbacks.on_key_forwarded(keysym, modifier_state, is_release) end
		end,
	})
	self:call_input_context("SetCapability", "t", { number(FCITX_PREEDIT + FCITX_FORMATTED + FCITX_SURROUNDING
		+ FCITX_REPORT_REPEAT + (self.dependencies.has_screen_caret_positions and 0 or FCITX_RELATIVE_RECT)) })
	self:send_changed_state()
end

function InputMethodClient:use_ibus_context(connection, owner_name, object_path)
	--: is(connection, Bus); is(object_path, String)
	--: is(owner_name, Optional(String))
	--: returns()
	local input_context = { service = "ibus", connection = connection, bus_name = IBUS_NAME, interface_name = IBUS_IC_IFACE, object_path = object_path, unsubscribe_functions = {}, lacks_set_cursor_rect_v2 = false }
	--: is(input_context, InputContext)
	local function on_preedit_updated(arguments)
		--: is(arguments, List(value.Value))
		local cursor_code_point_offset, is_visible = as_number(arguments[2]), as_flag(arguments[3])
		if cursor_code_point_offset and is_visible ~= nil then self:set_ibus_preedit(arguments[1], cursor_code_point_offset, is_visible) end
	end
	--: is(on_preedit_updated, Listener)
	self:use_input_context(input_context, owner_name, {
		CommitText = function(arguments) self:add_committed_text((string_and_attributes_from_ibus_text(arguments[1]))) end,
		UpdatePreeditText = on_preedit_updated,
		UpdatePreeditTextWithMode = on_preedit_updated,
		ShowPreeditText = function() self:set_preedit(self.latest_ibus_preedit) end,
		HidePreeditText = function() self:set_preedit(nil) end,
		DeleteSurroundingText = function(arguments) self:add_surrounding_deletion(as_number(arguments[1]), as_number(arguments[2])) end,
		RequireSurroundingText = function()
			self.sent_state.surrounding_text_key = nil
			self:send_changed_state()
		end,
		ForwardKeyEvent = function(arguments)
			local keysym, modifier_state = as_number(arguments[1]), as_number(arguments[3])
			if keysym and modifier_state then
				self.callbacks.on_key_forwarded(keysym, bit.band(modifier_state, IBUS_RELEASE - 1), bit.band(modifier_state, IBUS_RELEASE) ~= 0)
			end
		end,
	})
	self:call_input_context("SetCapabilities", "u", { number(IBUS_CAP_PREEDIT + IBUS_CAP_FOCUS + IBUS_CAP_SURROUNDING) })
	-- Otherwise, the daemon would commit the preedit text itself on FocusOut and Reset.
	connection:call_method(IBUS_NAME, object_path, "org.freedesktop.DBus.Properties", "Set", "ssv", { text_value(IBUS_IC_IFACE),
		text_value("ClientCommitPreedit"), value.variant("(b)", items({ value.flag(true) })) }, function() end)
	self:send_changed_state()
end

-- Does nothing if there is no input context.
function InputMethodClient:call_input_context(method_name, signature, arguments, on_reply)
	--: is(method_name, String); is(signature, String)
	--: is(arguments, List(value.Value))
	--: is(on_reply, Optional(InputMethodReplyCallback))
	--: returns()
	local input_context = self.input_context
	if input_context then input_context.connection:call_method(input_context.bus_name, input_context.object_path, input_context.interface_name, method_name, signature, arguments, on_reply) end
end

function InputMethodClient:send_changed_state()
	--: returns()
	local input_context = self.input_context
	if not input_context then return end
	local sent_state, text_input_state = self.sent_state, self.text_input_state
	if not text_input_state or not self.is_window_focused then
		if sent_state.is_focus_sent then
			if not text_input_state then self:call_input_context("Reset", "", {}) end
			self:call_input_context("FocusOut", "", {})
		end
		self.sent_state = create_empty_sent_state()
		return
	end
	if not sent_state.is_focus_sent then
		self:call_input_context("FocusIn", "", {})
		sent_state.is_focus_sent = true
	end
	local cursor_code_point_offset, anchor_code_point_offset = count_code_points_before(text_input_state.text, text_input_state.cursor_byte), count_code_points_before(text_input_state.text, text_input_state.anchor_byte)
	local surrounding_text_key = text_input_state.text .. "\0" .. cursor_code_point_offset .. "\0" .. anchor_code_point_offset
	if sent_state.surrounding_text_key ~= surrounding_text_key then
		sent_state.surrounding_text_key = surrounding_text_key
		if input_context.service == "fcitx" then
			self:call_input_context("SetSurroundingText", "suu", { text_value(text_input_state.text), number(cursor_code_point_offset), number(anchor_code_point_offset) })
		else
			self:call_input_context("SetSurroundingText", "vuu", { ibus_text_from_string(text_input_state.text), number(cursor_code_point_offset), number(anchor_code_point_offset) })
		end
	end
	local caret_rect = text_input_state.caret_rect
	local caret_rect_key = table.concat({ caret_rect.x, caret_rect.y, caret_rect.width, caret_rect.height, text_input_state.scale }, ",")
	if sent_state.caret_rect_key ~= caret_rect_key then
		sent_state.caret_rect_key = caret_rect_key
		self:send_caret_rect(input_context, caret_rect, text_input_state.scale)
	end
end

function InputMethodClient:send_caret_rect(input_context, caret_rect, scale)
	--: is(scale, Number)
	--: is(input_context, InputContext)
	--: is(caret_rect, display.LogicalRect)
	--: returns()
	local rect_arguments = { number(math.floor(caret_rect.x)), number(math.floor(caret_rect.y)), number(math.ceil(caret_rect.width)), number(math.ceil(caret_rect.height)) }
	--: is(rect_arguments, List(value.Value))
	if input_context.service == "ibus" then
		local has_screen_position = self.dependencies.has_screen_caret_positions
		self:call_input_context(has_screen_position and "SetCursorLocation" or "SetCursorLocationRelative", "iiii", rect_arguments)
	elseif input_context.lacks_set_cursor_rect_v2 then
		self:call_input_context("SetCursorRect", "iiii", rect_arguments)
	else
		local scaled_rect_arguments = { unpack(rect_arguments) }
		scaled_rect_arguments[#scaled_rect_arguments + 1] = number(scale)
		self:call_input_context("SetCursorRectV2", "iiiid", scaled_rect_arguments, function(reply)
			if not reply.is_success and reply.error_name == "org.freedesktop.DBus.Error.UnknownMethod" and self.input_context == input_context then
				input_context.lacks_set_cursor_rect_v2 = true
				self:call_input_context("SetCursorRect", "iiii", rect_arguments)
			end
		end)
	end
end

-- text_input_state: nil: No text field has the focus.
function InputMethodClient:set_text_input_state(text_input_state)
	--: is(text_input_state, Optional(ScaledTextInputState))
	--: returns()
	local previous_state = self.text_input_state
	self.text_input_state = text_input_state
	if text_input_state and not previous_state then
		self.displayed_preedit = nil
		if self.is_window_focused then self:find_input_method() end
	end
	self:send_changed_state()
end

function InputMethodClient:set_window_focused(is_focused)
	--: is(is_focused, Boolean)
	--: returns()
	self.is_window_focused = is_focused
	if is_focused and self.text_input_state then self:find_input_method() end
	self:send_changed_state()
end

-- Returns the update that later changes are added to, or nil if no text field has the focus.
function InputMethodClient:get_pending_update()
	--: returns(Optional(InputMethodUpdate))
	if not self.text_input_state then return nil end
	local pending_update = self.pending_update
	if not pending_update then
		pending_update = { preedit = nil, committed_text = nil, surrounding_deletion = nil }
		--: is(pending_update, InputMethodUpdate)
		self.pending_update = pending_update
	end
	return pending_update
end

function InputMethodClient:add_committed_text(committed_text)
	--: is(committed_text, Optional(String))
	--: returns()
	if not committed_text then return end
	local pending_update = self:get_pending_update()
	if pending_update then pending_update.committed_text = (pending_update.committed_text or "") .. committed_text end
end

function InputMethodClient:send_pending_update()
	--: returns()
	local pending_update = self.pending_update
	self.pending_update = nil
	if pending_update and self.text_input_state then
		pending_update.preedit = self.displayed_preedit
		self.callbacks.on_update(pending_update)
	end
end

local function get_preedit_key(preedit)
	--: is(preedit, Optional(InputMethodPreedit))
	--: returns(String)
	if not preedit then return "" end
	local parts = { preedit.text, tostring(preedit.cursor_start_byte), tostring(preedit.cursor_end_byte) }
	for _, segment in ipairs(preedit.segments or {}) do parts[#parts + 1] = segment.start_byte .. ":" .. segment.end_byte .. segment.style end
	return table.concat(parts, "\0")
end

function InputMethodClient:set_preedit(preedit)
	--: is(preedit, Optional(InputMethodPreedit))
	--: returns()
	if get_preedit_key(preedit) == get_preedit_key(self.displayed_preedit) then return end
	self.displayed_preedit = preedit
	self:get_pending_update()
end

-- cursor_byte: nil: The caret is hidden. Returns nil if there is no text.
local function create_preedit(text, cursor_byte, segments)
	--: is(text, String)
	--: is(cursor_byte, Optional(Number))
	--: is(segments, List(PreeditSegment))
	--: returns(Optional(InputMethodPreedit))
	if text == "" then return nil end
	return { text = text, cursor_start_byte = cursor_byte, cursor_end_byte = cursor_byte, segments = #segments > 0 and segments or nil }
end

-- formatted_segments: Each has a text and its format flags.
-- cursor_byte: Negative: The caret is hidden.
function InputMethodClient:set_fcitx_preedit(formatted_segments, cursor_byte)
	--: is(cursor_byte, Number)
	--: is(formatted_segments, List(value.Value))
	--: returns()
	local text, preedit_segments = "", {}
	--: is(preedit_segments, List(PreeditSegment))
	for _, formatted_segment in ipairs(formatted_segments) do
		local segment_fields = as_items(formatted_segment) or {}
		local segment_text, format_flags = as_text(segment_fields[1]) or "", as_number(segment_fields[2]) or 0
		local style = bit.band(format_flags, FCITX_HIGHLIGHT) ~= 0 and "highlight"
			or bit.band(format_flags, FCITX_UNDERLINE) ~= 0 and "underline" or nil
		if style and segment_text ~= "" then preedit_segments[#preedit_segments + 1] = { start_byte = #text, end_byte = #text + #segment_text, style = style } end
		text = text .. segment_text
	end
	self:set_preedit(create_preedit(text, cursor_byte >= 0 and math.min(cursor_byte, #text) or nil, preedit_segments))
end

-- Returns segments in the order of the text. Where they overlapped, "highlight" takes precedence over "underline".
local function remove_overlaps(segments)
	--: is(segments, List(PreeditSegment))
	--: returns(List(PreeditSegment))
	local boundaries, is_known_boundary = {}, {}
	for _, segment in ipairs(segments) do
		for _, boundary in ipairs({ segment.start_byte, segment.end_byte }) do
			if not is_known_boundary[boundary] then
				is_known_boundary[boundary] = true
				boundaries[#boundaries + 1] = boundary
			end
		end
	end
	table.sort(boundaries)
	local result, start_byte = {}, nil
	--: is(result, List(PreeditSegment))
	for _, end_byte in ipairs(boundaries) do
		if start_byte then
			local style = nil
			for _, segment in ipairs(segments) do
				if segment.start_byte <= start_byte and segment.end_byte >= end_byte and style ~= "highlight" then style = segment.style end
			end
			local last_segment = result[#result]
			if style and last_segment and last_segment.style == style and last_segment.end_byte == start_byte then
				last_segment.end_byte = end_byte
			elseif style then
				result[#result + 1] = { start_byte = start_byte, end_byte = end_byte, style = style }
			end
		end
		start_byte = end_byte
	end
	return result
end

-- ibus_text: An IBusText.
function InputMethodClient:set_ibus_preedit(ibus_text, cursor_code_point_offset, is_visible)
	--: is(cursor_code_point_offset, Number); is(is_visible, Boolean)
	--: is(ibus_text, Optional(value.Value))
	--: returns()
	local text, attributes = string_and_attributes_from_ibus_text(ibus_text)
	local preedit_segments = {}
	--: is(preedit_segments, List(PreeditSegment))
	for _, attribute in ipairs(attributes) do
		local style = nil
		if attribute.attribute_type == IBUS_ATTR_BACKGROUND or (attribute.attribute_type == IBUS_ATTR_HINT and attribute.attribute_value == IBUS_HINT_SELECTION) then
			style = "highlight"
		elseif attribute.attribute_type == IBUS_ATTR_UNDERLINE and attribute.attribute_value ~= 0
			or attribute.attribute_type == IBUS_ATTR_HINT and attribute.attribute_value ~= IBUS_HINT_NONE then
			style = "underline"
		end
		if style and attribute.end_code_point_offset > attribute.start_code_point_offset then
			preedit_segments[#preedit_segments + 1] = { start_byte = byte_offset_from_code_point_offset(text, attribute.start_code_point_offset), end_byte = byte_offset_from_code_point_offset(text, attribute.end_code_point_offset), style = style }
		end
	end
	self.latest_ibus_preedit = create_preedit(text, byte_offset_from_code_point_offset(text, cursor_code_point_offset), remove_overlaps(preedit_segments))
	self:set_preedit(is_visible and self.latest_ibus_preedit or nil)
end

-- code_point_offset: From the caret to the start of the text to delete; negative: before the caret. Requests whose text doesn't touch the
-- selection are ignored, since updates can't express them.
function InputMethodClient:add_surrounding_deletion(code_point_offset, code_point_count)
	--: is(code_point_offset, Optional(Number))
	--: is(code_point_count, Optional(Number))
	--: returns()
	local text_input_state = self.text_input_state
	if not text_input_state or not code_point_offset or not code_point_count then return end
	local code_point_count_after = code_point_count + math.min(code_point_offset, 0)
	if code_point_offset > 0 or code_point_count_after < 0 then return end
	local selection_start_byte, selection_end_byte = math.min(text_input_state.cursor_byte, text_input_state.anchor_byte), math.max(text_input_state.cursor_byte, text_input_state.anchor_byte)
	local before_length_bytes, after_length_bytes = selection_start_byte - move_backward(text_input_state.text, selection_start_byte, -code_point_offset), move_forward(text_input_state.text, selection_end_byte, code_point_count_after) - selection_end_byte
	-- An update deletes before it inserts the committed text, so a deletion after a commit needs a new update.
	if self.pending_update and self.pending_update.committed_text then self:send_pending_update() end
	local pending_update = self:get_pending_update()
	if pending_update then
		local deletion = pending_update.surrounding_deletion or { before_length_bytes = 0, after_length_bytes = 0 }
		pending_update.surrounding_deletion = { before_length_bytes = deletion.before_length_bytes + before_length_bytes, after_length_bytes = deletion.after_length_bytes + after_length_bytes }
	end
end

-- Keeps the order of the keys: stops at the first one without an answer.
function InputMethodClient:deliver_answered_keys()
	--: returns()
	local first_key = self.pending_keys[1]
	while first_key and first_key.is_answered do
		table.remove(self.pending_keys, 1)
		if not first_key.is_handled then
			self:send_pending_update()
			first_key.deliver_key()
		end
		first_key = self.pending_keys[1]
	end
end

-- deliver_key: Called if the window must process the key itself: now, or when the input method has answered this key and all earlier ones.
function InputMethodClient:process_key_event(key_event, deliver_key)
	--: is(deliver_key, Function({}, {}))
	--: is(key_event, InputMethodKeyEvent)
	--: returns()
	local input_context = self.input_context
	local needs_answer = input_context ~= nil and self:accepts_keys()
	local pending_key = { deliver_key = deliver_key, is_answered = not needs_answer, is_handled = false, answer_deadline_ms = self.dependencies.now_ms() + KEY_ANSWER_TIMEOUT_MS }
	--: is(pending_key, PendingKeyEvent)
	self.pending_keys[#self.pending_keys + 1] = pending_key
	if not input_context or not needs_answer then return self:deliver_answered_keys() end
	local function on_answer(reply)
		--: is(reply, Reply)
		if pending_key.is_answered then return end
		pending_key.is_answered, pending_key.is_handled = true, reply.is_success and as_flag(reply.body[1]) == true
		self:deliver_answered_keys()
	end
	--: is(on_answer, InputMethodReplyCallback)
	if input_context.service == "fcitx" then
		local modifier_state = key_event.is_repeat and key_event.real_modifier_mask + FCITX_REPEAT_STATE or key_event.real_modifier_mask
		self:call_input_context("ProcessKeyEvent", "uuubu", { number(key_event.keysym), number(key_event.keycode), number(modifier_state), value.flag(key_event.is_release),
			number(key_event.time_ms % 4294967296) }, on_answer)
	else
		local modifier_state = key_event.is_release and key_event.real_modifier_mask + IBUS_RELEASE or key_event.real_modifier_mask
		self:call_input_context("ProcessKeyEvent", "uuu", { number(key_event.keysym), number(key_event.keycode - 8), number(modifier_state) }, on_answer)
	end
end

-- Returns when expire_unanswered_keys must be called, or nil if no key waits for an answer.
function InputMethodClient:get_answer_deadline_ms()
	--: returns(Optional(Number))
	local first_key = self.pending_keys[1]
	return first_key and not first_key.is_answered and first_key.answer_deadline_ms or nil
end

function InputMethodClient:expire_unanswered_keys(now_ms)
	--: is(now_ms, Number)
	--: returns()
	for _, pending_key in ipairs(self.pending_keys) do
		if not pending_key.is_answered and now_ms >= pending_key.answer_deadline_ms then pending_key.is_answered = true end
	end
	self:deliver_answered_keys()
end

function InputMethodClient:close()
	--: returns()
	local input_context = self.input_context
	if input_context and input_context.service == "fcitx" then
		self:call_input_context("DestroyIC", "", {})
	elseif input_context then
		input_context.connection:call_method(IBUS_NAME, input_context.object_path, "org.freedesktop.IBus.Service", "Destroy", "", {})
	end
	self.input_context = nil
	if self.session_connection then self.session_connection:close_polled_dbus_connection() end
	if self.ibus_connection then self.ibus_connection:close_polled_dbus_connection() end
	self.session_connection, self.ibus_connection = nil, nil
end

return M
