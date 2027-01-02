-- Turns the key presses that a window receives into its events, through the input method if there is one.
--: local data_exchange = require("window.data_exchange")
--: local display_lists = require("draw.display_list")
--: local input_method_clients = require("input.dbus_input_method")
--: local input_methods = require("input.input_method")
--: local keyboards = require("input.keyboard")
--: local windows = require("window.window")

local M = {}

--: local Keyboard = keyboards.Keyboard
--: local ScaledTextInputState = input_method_clients.ScaledTextInputState
-- The arguments of Keyboard:set_modifiers_and_layout.
--: KeyboardModifierState = {
--:   depressed_modifier_mask = Number, latched_modifiers_mask = Number, locked_modifiers_mask = Number, keyboard_layout_index = Number,
--: }
-- emit_window_event: Receives "key", "modifier_or_dead_key", "key_up" and "ime" events.
-- create_input_method_client: Called once a text field has the focus.
--: WindowKeyboardOptions = {
--:   emit_window_event = Function({ windows.WindowEvent }, {}),
--:   create_input_method_client = Function({ input_method_clients.InputMethodCallbacks }, { input_method_clients.InputMethodClient }),
--: }
--: is_data_type(WindowKeyboardOptions)

-- The names in a "modifier_or_dead_key" event, by keysym (left and right).
local MODIFIER_NAMES = { [0xffe1] = "shift", [0xffe2] = "shift", [0xffe3] = "ctrl", [0xffe4] = "ctrl", [0xffe9] = "alt", [0xffea] = "alt",
	[0xffeb] = "super", [0xffec] = "super" }
--: is(MODIFIER_NAMES, Map(Number, String))

-- keyboard: nil until the keymap is known.
local WindowKeyboard = {}
WindowKeyboard.__index = WindowKeyboard

local function apply_modifier_state(keyboard, modifier_state)
	--: is(keyboard, Keyboard); is(modifier_state, KeyboardModifierState)
	--: returns()
	keyboard:set_modifiers_and_layout(modifier_state.depressed_modifier_mask, modifier_state.latched_modifiers_mask,
		modifier_state.locked_modifiers_mask, modifier_state.keyboard_layout_index)
end

function WindowKeyboard:set_keyboard(keyboard)
	--: is(keyboard, Keyboard)
	--: returns()
	self.keyboard = keyboard
	if self.modifier_state then apply_modifier_state(keyboard, self.modifier_state) end
end

function WindowKeyboard:set_modifier_state(modifier_state)
	--: is(modifier_state, KeyboardModifierState)
	--: returns()
	self.modifier_state = modifier_state
	if self.keyboard then apply_modifier_state(self.keyboard, modifier_state) end
end

function WindowKeyboard:get_pressed_modifiers()
	--: returns(data_exchange.PressedModifiers)
	if not self.keyboard then
		return { is_shift_pressed = false, is_ctrl_pressed = false, is_alt_pressed = false, is_super_pressed = false }
	end
	return self.keyboard:get_active_modifiers()
end

-- The window loses the pressed keys along with the focus, without events.
function WindowKeyboard:set_window_focused(is_window_focused)
	--: is(is_window_focused, Boolean)
	--: returns()
	self.is_window_focused = is_window_focused
	if not is_window_focused then self.pressed_key_names = {} end
	if self.input_method then self.input_method:set_window_focused(is_window_focused) end
end

-- Passes a key press or release through the input method, if there is one, and then emits its event. The key is interpreted with the
-- modifiers at the time of the press, even if they have changed when the input method answers.
-- keycode: As in the keymap.
function WindowKeyboard:process_key(keycode, kernel_number, time_ms, is_pressed, is_repeat)
	--: is(keycode, Number); is(kernel_number, Optional(Number)); is(time_ms, Number); is(is_pressed, Boolean); is(is_repeat, Boolean)
	--: returns()
	local keyboard, modifier_state, input_method, emit = self.keyboard, self.modifier_state, self.input_method, self.options.emit_window_event
	self.last_key_time_ms = time_ms
	if not keyboard then return end
	local function deliver_key()
		--: returns()
		if not is_pressed then
			local key_name = self.pressed_key_names[keycode]
			self.pressed_key_names[keycode] = nil
			if key_name then
				local key_release = { discriminator = "key_up", key_name = key_name, time_ms = time_ms, kernel_number = kernel_number }
				--: is(key_release, windows.WindowEvent)
				emit(key_release)
			end
			return
		end
		local current_state = self.modifier_state
		if modifier_state ~= current_state and modifier_state then apply_modifier_state(keyboard, modifier_state) end
		local key_press = keyboard:process_key_press(keycode)
		if modifier_state ~= current_state and current_state then apply_modifier_state(keyboard, current_state) end
		if key_press then
			if not is_repeat then self.pressed_key_names[keycode] = key_press.key_name or "" end
			self:emit_key_event(key_press, time_ms, is_repeat, kernel_number)
		elseif not is_repeat then
			local key_name = MODIFIER_NAMES[keyboard:get_keysym(keycode)] or ""
			self.pressed_key_names[keycode] = key_name
			local textless_press = { discriminator = "modifier_or_dead_key", key_name = key_name, time_ms = time_ms, kernel_number = kernel_number }
			--: is(textless_press, windows.WindowEvent)
			emit(textless_press)
		end
	end
	if not input_method then return deliver_key() end
	local key_event = { keysym = keyboard:get_keysym(keycode), keycode = keycode, real_modifier_mask = keyboard:get_real_modifier_mask(),
		is_release = not is_pressed, time_ms = time_ms, is_repeat = is_repeat }
	--: is(key_event, input_method_clients.InputMethodKeyEvent)
	input_method:process_key_event(key_event, deliver_key)
end

-- Reports releases for all pressed keys. Call this when another program receives the real ones.
function WindowKeyboard:release_pressed_keys(time_ms)
	--: is(time_ms, Number)
	--: returns()
	local pressed_key_names = self.pressed_key_names
	self.pressed_key_names = {}
	for _, key_name in pairs(pressed_key_names) do
		local key_release = { discriminator = "key_up", key_name = key_name, time_ms = time_ms, kernel_number = nil }
		--: is(key_release, windows.WindowEvent)
		self.options.emit_window_event(key_release)
	end
end

function WindowKeyboard:emit_key_event(key_press, time_ms, is_repeat, kernel_number)
	--: is(key_press, keyboards.InterpretedKeyPress); is(time_ms, Number); is(is_repeat, Boolean); is(kernel_number, Optional(Number))
	--: returns()
	local key_event = { discriminator = "key", key_name = key_press.key_name, text = key_press.text, time_ms = time_ms,
		is_shift_pressed = key_press.is_shift_pressed, is_ctrl_pressed = key_press.is_ctrl_pressed, is_alt_pressed = key_press.is_alt_pressed,
		is_super_pressed = key_press.is_super_pressed, is_repeat = is_repeat or nil, kernel_number = kernel_number }
	--: is(key_event, windows.WindowEvent)
	self.options.emit_window_event(key_event)
end

-- text_field: nil: No text field has the focus. Its position is relative to the window, in logical pixels.
-- keyboard_focus_x, keyboard_focus_y: As in set_keyboard_focus_position.
function WindowKeyboard:set_focused_text_field(text_field, keyboard_focus_x, keyboard_focus_y)
	--: is(text_field, Optional(ScaledTextInputState)); is(keyboard_focus_x, Number); is(keyboard_focus_y, Number)
	--: returns()
	self.focused_text_field, self.keyboard_focus_x, self.keyboard_focus_y = text_field, keyboard_focus_x, keyboard_focus_y
	if text_field and not self.input_method then
		local callbacks = { on_update = function(update)
			--: is(update, input_methods.InputMethodUpdate)
			local input_method_event = { discriminator = "ime", preedit = update.preedit, committed_text = update.committed_text,
				surrounding_deletion = update.surrounding_deletion }
			--: is(input_method_event, windows.WindowEvent)
			self.options.emit_window_event(input_method_event)
		end, on_key_forwarded = function(keysym, modifier_mask, is_release)
			--: is(keysym, Number); is(modifier_mask, Number); is(is_release, Boolean)
			local key_press = not is_release and self.keyboard and self.keyboard:interpret_keysym(keysym, modifier_mask)
			if key_press then self:emit_key_event(key_press, self.last_key_time_ms, false, nil) end
		end }
		--: is(callbacks, input_method_clients.InputMethodCallbacks)
		local input_method = self.options.create_input_method_client(callbacks)
		self.input_method = input_method
		input_method:set_window_focused(self.is_window_focused)
	end
	self:send_text_field_to_input_method()
end

-- Sets the position of what has the keyboard focus, such as a popup, relative to the window. The input method expects positions relative to
-- that.
function WindowKeyboard:set_keyboard_focus_position(x, y)
	--: is(x, Number); is(y, Number)
	--: returns()
	self.keyboard_focus_x, self.keyboard_focus_y = x, y
	self:send_text_field_to_input_method()
end

function WindowKeyboard:send_text_field_to_input_method()
	--: returns()
	local input_method, text_field, x, y = self.input_method, self.focused_text_field, self.keyboard_focus_x, self.keyboard_focus_y
	if not input_method then return end
	if not text_field or x == 0 and y == 0 then return input_method:set_text_input_state(text_field) end
	local caret_rect = text_field.caret_rect
	local state = { text = text_field.text, cursor_byte = text_field.cursor_byte, anchor_byte = text_field.anchor_byte,
		is_multiline = text_field.is_multiline, purpose = text_field.purpose, scale = text_field.scale,
		caret_rect = { x = caret_rect.x - x, y = caret_rect.y - y, width = caret_rect.width, height = caret_rect.height } }
	--: is(state, ScaledTextInputState)
	input_method:set_text_input_state(state)
end

-- Returns until when the input method may answer a key, or nil. Call deliver_overdue_keys then.
function WindowKeyboard:get_next_deadline_ms()
	--: returns(Optional(Number))
	return self.input_method and self.input_method:get_answer_deadline_ms()
end

function WindowKeyboard:deliver_overdue_keys(now_ms)
	--: is(now_ms, Number)
	--: returns()
	if self.input_method then self.input_method:expire_unanswered_keys(now_ms) end
end

function WindowKeyboard:close()
	--: returns()
	if self.input_method then self.input_method:close() end
	self.input_method = nil
end

function M.create_window_keyboard(options)
	--: is(options, WindowKeyboardOptions)
	--: returns(WindowKeyboard)
	-- pressed_key_names: By keycode, as in the events of their presses.
	local self = setmetatable({ options = options, keyboard = nil, modifier_state = nil, pressed_key_names = {}, last_key_time_ms = 0,
		is_window_focused = false, input_method = nil, focused_text_field = nil, keyboard_focus_x = 0, keyboard_focus_y = 0 }, WindowKeyboard)
	--: is(self.keyboard, Optional(Keyboard)); is(self.modifier_state, Optional(KeyboardModifierState))
	--: is(self.pressed_key_names, Map(Number, String)); is(self.focused_text_field, Optional(ScaledTextInputState))
	return self
end

M.WindowKeyboard = WindowKeyboard

return M
