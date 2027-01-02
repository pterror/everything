-- Key and pointer bindings, as data: which input runs which command. This way, neither the code that defines a command nor the code that
-- displays it depends on specific keys. Sequences of keys and gamepads aren't supported.
--
-- Inputs are texts. A key is written as "ctrl+shift+z", with the modifiers in the order ctrl, alt, shift, super, and the key names of
-- window.window. "character" stands for every key that types a character, except Space and keys with Ctrl, Alt or Super. The caller defines
-- the names of pointer inputs, such as "right:down" or "handle:drag". They contain a colon, which keys never do.
--
-- The name of a pointer input can contain a key that has to be held, between the colon and the action: "content:space+drag". In its scope,
-- this binding is then active while the key is pressed (CommandEvent.input contains the pointer input), and the caller has to include the
-- key in the names of pointer inputs while a command holds it. If the key itself is bound to something else, that waits: it runs when the
-- key is released, unless a command reports then that it has used the hold, or the focus was lost. If no command holds the key, the key
-- works as usual. Ctrl, Alt, Shift and Super aren't held keys, because pointer events contain their state. Other parts that aren't key
-- names, such as buttons, have no effect.
local text_operations = require("unicode.text_operations")
local controls = require("ui.control")
local json = require("web.json")

local M = {}

-- id: that of the command. scope: where the binding applies, defined by the caller.
-- command_id, arguments: run the command with this id and these arguments. nil: run the command `id` without arguments.
-- is_fallback: only applies if neither the focused element nor another binding uses the key. applies_in_text: also applies while the user
-- types in a text field, and takes precedence over it.
-- is_active_while_pressed: the command is called when the key is pressed and when it's released (CommandEvent.is_down), but not for
-- repeats. It also applies while Shift is pressed, so that Shift itself can be bound in this way ("shift", "ctrl", "alt", "super").
--: Binding = {
--:   id = String, scope = String, key_inputs = Optional(List(String)), pointer_inputs = Optional(List(String)), applies_in_text = Optional(Boolean),
--:   is_fallback = Optional(Boolean), is_active_while_pressed = Optional(Boolean), command_id = Optional(String),
--:   arguments = Optional(Map(String, json.Json)),
--: }
-- pointer_x, pointer_y: the position in the window in logical pixels, nil for keys. text: what the key types. input: for a key that is held
-- for a pointer input, the latter.
-- is_fallback_pass: nothing else has used the key, so only bindings with is_fallback apply.
--: CommandEvent = { pointer_x = Optional(Number), pointer_y = Optional(Number), is_button_pressed = Boolean, control_id = Optional(String), text = Optional(String), input = Optional(String), is_fallback_pass = Optional(Boolean),
--:     held_keys = Optional(HeldKeys), key_name = Optional(String), is_repeat = Optional(Boolean), is_down = Optional(Boolean), pointer_input = Optional(String) }
-- run: returns whether it handled the input. If not, others receive it. is_available: returns whether the command can be used at the
-- moment. nil: always.
-- For a binding with is_active_while_pressed, the result for the press means whether the command uses the key, and only then is it called
-- for the release. The result for the release means whether it has used the hold. This only matters if another command waits for the key.
--: Command = { run = Function({ CommandEvent }, { Boolean }), is_available = Optional(Function({}, { Boolean })) }
--: is_data_type(Command)
-- The pressed keys in one window that commands hold. The caller creates it with create_held_keys(), passes it in every event, and calls
-- release_keys().
-- deferred_presses: by key, what runs the press that waits for the release. replayed_key: the key whose press is being run after its
-- release.
--: HeldKeys = { commands_by_key = Map(String, List(Command)), deferred_presses = Map(String, Function({}, {})), replayed_key = Optional(String) }
--: PointerInputBinding = { command_id = String, pointer_input = String }
--: Commands = Map(String, Command)
-- bindings_by_input: by scope and input, in the order of the list. active_while_pressed_command_ids: includes those that hold a key for a
-- pointer input. pointer_inputs_by_key: by scope and key, the pointer inputs for which the key is held.
--: BindingIndex = {
--:   bindings_by_input = Map(String, List(Binding)), first_key_by_command_id = Map(String, String), applies_in_text_by_command_id = Map(String, Boolean),
--:   active_while_pressed_command_ids = Set(String), pointer_inputs_by_key = Map(String, List(PointerInputBinding)),
--: }

-- Returns a command that always handles its input.
function M.command_from_function(run)
	--: is(run, Function({}, {}))
	--: returns(Command)
	return { run = function()
		run()
		return true
	end }
end

-- Returns nil if the key has no name.
function M.input_from_key_event(key_event)
	--: is(key_event, controls.Key)
	--: returns(Optional(String))
	local key = key_event.key_name
	if not key then return nil end
	return (key_event.is_ctrl_pressed and "ctrl+" or "") .. (key_event.is_alt_pressed and "alt+" or "") .. (key_event.is_shift_pressed and "shift+" or "") .. (key_event.is_super_pressed and "super+" or "") .. key
end

-- Returns the input for a press on something, such as "mouse:double" or "mouse:ctrl+double".
function M.input_from_press_event(press_event)
	--: is(press_event, controls.PressEvent)
	--: returns(String)
	return press_event.device .. ":" .. (press_event.is_ctrl_pressed and "ctrl+" or "") .. (press_event.is_shift_pressed and "shift+" or "") .. (press_event.press_count == 2 and "double" or "click")
end

-- Returns the input for the character that a key types, without Shift, such as "ctrl++" for Ctrl+Shift+1 on a layout where that types a +.
-- Use it if the result of input_from_key_event() isn't bound. Returns nil if that is the same, and for letters, because bindings for
-- letters include Shift.
local function input_from_typed_character(key_event)
	--: is(key_event, controls.Key)
	--: returns(Optional(String))
	local text = key_event.text
	if not text or text == "" or text == key_event.key_name or text_operations.first_code_points(text, 1) ~= text or text:find("^[%a%c ]$") then return nil end
	return (key_event.is_ctrl_pressed and "ctrl+" or "") .. (key_event.is_alt_pressed and "alt+" or "") .. (key_event.is_super_pressed and "super+" or "") .. text
end

-- In the name of a pointer input, these aren't held keys.
local POINTER_MODIFIERS = { ctrl = true, alt = true, shift = true, super = true } --: is(POINTER_MODIFIERS, Set(String))
local MODIFIER_KEYS = { shift = true, ctrl = true, control = true, alt = true, altgraph = true, super = true, meta = true, os = true, capslock = true, caps_lock = true } --: is(MODIFIER_KEYS, Set(String))
-- Returns whether the key is a modifier.
function M.is_modifier(key_event)
	--: is(key_event, controls.Key)
	--: returns(Boolean)
	local key = key_event.key_name
	return not key_event.text and (not key or MODIFIER_KEYS[key] == true)
end

-- Returns all inputs that a key can be bound as, in the order in which they have to be tried.
function M.list_inputs_from_key_event(key_event)
	--: is(key_event, controls.Key)
	--: returns(List(String))
	local inputs, text = {}, key_event.text --: is(inputs, List(String))
	local by_key, by_text = M.input_from_key_event(key_event), input_from_typed_character(key_event)
	if by_key then inputs[1] = by_key end
	if by_text then inputs[#inputs + 1] = by_text end
	if text and text:find("^[^%c ]") and not key_event.is_ctrl_pressed and not key_event.is_alt_pressed and not key_event.is_super_pressed then inputs[#inputs + 1] = "character" end
	return inputs
end

local EDITING_KEYS = { enter = true, backspace = true, delete = true, tab = true, left = true, right = true, up = true, down = true, home = true, ["end"] = true, pageup = true, pagedown = true, space = true } --: is(EDITING_KEYS, Set(String))
local function get_text_key_use(key)
	--: is(key, String)
	--: returns(Boolean, Boolean)
	if key:find("ctrl+", 1, true) or key:find("alt+", 1, true) or key:find("super+", 1, true) then return false, false end
	local unshifted_key = key:match("^shift%+(.+)$") or key
	local is_typing_key = unshifted_key == "space" or text_operations.first_code_points(unshifted_key, 1) == unshifted_key
	return is_typing_key, is_typing_key or EDITING_KEYS[unshifted_key] == true
end

-- user_keys, user_pointer_inputs: those of the user by command id, which replace the defaults. An empty list means that the command has
-- none. In a text field, a key of the user that types or edits text doesn't run its command, even if the default keys of the command do.
function M.create_binding_index(all_bindings, user_keys, user_pointer_inputs)
	--: is(all_bindings, List(Binding))
	--: is(user_keys, Map(String, List(String)))
	--: is(user_pointer_inputs, Optional(Map(String, List(String))))
	--: returns(BindingIndex)
	local by_press, by_id, in_text, active_while_pressed_command_ids, with_key = {}, {}, {}, {}, {}
	--: is(by_press, Map(String, List(Binding))); is(by_id, Map(String, String)); is(in_text, Map(String, Boolean)); is(active_while_pressed_command_ids, Set(String))
	--: is(with_key, Map(String, List(PointerInputBinding)))
	for _, binding in ipairs(all_bindings) do
		local keys = user_keys[binding.id] or binding.key_inputs or {}
		local pointer_inputs = user_pointer_inputs and user_pointer_inputs[binding.id] or binding.pointer_inputs or {}
		local normal_binding = { id = binding.id, scope = binding.scope, key_inputs = keys, pointer_inputs = pointer_inputs, applies_in_text = binding.applies_in_text, is_fallback = binding.is_fallback, is_active_while_pressed = binding.is_active_while_pressed, command_id = binding.command_id, arguments = binding.arguments } --: is(normal_binding, Binding)
		local binding_outside_text = { id = binding.id, scope = binding.scope, key_inputs = keys, pointer_inputs = pointer_inputs, applies_in_text = false, is_fallback = binding.is_fallback, is_active_while_pressed = binding.is_active_while_pressed, command_id = binding.command_id, arguments = binding.arguments } --: is(binding_outside_text, Binding)
		if normal_binding.is_active_while_pressed then active_while_pressed_command_ids[normal_binding.id] = true end
		if not by_id[normal_binding.id] and keys[1] then by_id[normal_binding.id], in_text[normal_binding.id] = keys[1], normal_binding.applies_in_text == true end
		for _, presses in ipairs({ keys, pointer_inputs }) do
			for _, press in ipairs(presses) do
				local input_key = normal_binding.scope .. " " .. press
				local bindings = by_press[input_key] or {} --: is(bindings, List(Binding))
				local is_typing_key, is_editing_key = get_text_key_use(press)
				-- The commands of the search field itself can use Tab and similar keys.
				local is_outside = presses == keys and user_keys[normal_binding.id] ~= nil and normal_binding.scope ~= "text" and (is_typing_key or is_editing_key and normal_binding.scope ~= "palette")
				bindings[#bindings + 1], by_press[input_key] = is_outside and binding_outside_text or normal_binding, bindings
				if normal_binding.is_active_while_pressed and presses == keys and not press:find("shift+", 1, true) and press ~= "shift" then
					local shifted_bindings = by_press[normal_binding.scope .. " shift+" .. press] or {} --: is(shifted_bindings, List(Binding))
					shifted_bindings[#shifted_bindings + 1], by_press[normal_binding.scope .. " shift+" .. press] = normal_binding, shifted_bindings
				end
				local modifier_names = presses == pointer_inputs and press:match("^[^:]*:(.*)%+[^+]+$") or nil
				for key in (modifier_names or ""):gmatch("[^+]+") do
					if not POINTER_MODIFIERS[key] then
						local inputs = with_key[normal_binding.scope .. " " .. key] or {} --: is(inputs, List(PointerInputBinding))
						inputs[#inputs + 1], with_key[normal_binding.scope .. " " .. key], active_while_pressed_command_ids[normal_binding.id] = { command_id = normal_binding.id, pointer_input = press }, inputs, true
					end
				end
			end
		end
	end
		return { bindings_by_input = by_press, first_key_by_command_id = by_id, applies_in_text_by_command_id = in_text, active_while_pressed_command_ids = active_while_pressed_command_ids, pointer_inputs_by_key = with_key }
end

-- Returns whether an input is bound to a command.
function M.is_bound(binding_index, command_id, scope, input)
	--: is(binding_index, BindingIndex); is(command_id, String); is(scope, String); is(input, String)
	--: returns(Boolean)
	for _, binding in ipairs(binding_index.bindings_by_input[scope .. " " .. input] or {}) do if binding.id == command_id then return true end end
	return false
end

-- Returns whether a command handled the input.
function M.run_bound_command(bound, commands, scope, press, is_in_text, event)
	--: is(bound, BindingIndex)
	--: is(commands, Commands)
	--: is(scope, String)
	--: is(press, String)
	--: is(is_in_text, Boolean)
	--: is(event, CommandEvent)
	--: returns(Boolean)
	event.input = press
	local held_keys, pressed_key = event.held_keys, event.key_name
	-- The key is held for a pointer input. A command that uses it holds it, and the press waits.
	local inputs = pressed_key == press and not is_in_text and event.is_fallback_pass ~= true and bound.pointer_inputs_by_key[scope .. " " .. press] or nil
	if held_keys and pressed_key and inputs and held_keys.replayed_key ~= pressed_key then
		if held_keys.deferred_presses[pressed_key] then return true end
		local held_commands, is_handled = held_keys.commands_by_key[pressed_key] or {}, false --: is(held_commands, List(Command))
		for _, pointer_input_binding in ipairs(event.is_repeat and {} or inputs) do
			local command = commands[pointer_input_binding.command_id]
			local is_available = command and command.is_available
			if command and (not is_available or is_available()) and command.run({ pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = nil, input = press, held_keys = held_keys, key_name = pressed_key, is_down = true, pointer_input = pointer_input_binding.pointer_input }) then
				held_commands[#held_commands + 1], is_handled = command, true
			end
		end
		if is_handled then
			held_keys.commands_by_key[pressed_key], held_keys.deferred_presses[pressed_key] = held_commands, function() M.run_bound_command(bound, commands, scope, press, is_in_text, event) end
			return true
		end
	end
	for _, binding in ipairs(bound.bindings_by_input[scope .. " " .. press] or {}) do
		if (not is_in_text or binding.applies_in_text) and (binding.is_fallback == true) == (event.is_fallback_pass == true) then
			local command = commands[binding.id]
			local is_available = command and command.is_available
			if not binding.is_active_while_pressed then
				if command and (not is_available or is_available()) and command.run(event) then return true end
			-- A press that runs after its release doesn't hold anything.
			elseif not held_keys or held_keys.replayed_key ~= pressed_key then
				local current_held_keys, key = event.held_keys, event.key_name
				if current_held_keys and key then
					local running_commands = current_held_keys.commands_by_key[key] or {} --: is(running_commands, List(Command))
					local is_held = false
					for _, running_command in ipairs(running_commands) do is_held = is_held or running_command == command end
					-- A repeat of a held key is used up, even if `commands` were made anew since the press and hold other tables.
					if is_held or event.is_repeat and #running_commands > 0 then return true end
					if command and not event.is_repeat and (not is_available or is_available()) then
						event.is_down = true
						local took = command.run(event)
						event.is_down = nil
						if took then
							running_commands[#running_commands + 1], current_held_keys.commands_by_key[key] = command, running_commands
							return true
						end
					end
				end
			end
		end
	end
	return false
end

function M.create_held_keys()
	--: returns(HeldKeys)
	return { commands_by_key = {}, deferred_presses = {}, replayed_key = nil }
end

-- Must be called when a key was released. Calls the commands that hold it, and then runs the press that was waiting, unless one of the
-- commands has used the hold. key_name: nil releases all keys without running any press, for when the window loses the focus or closes.
function M.release_keys(held_keys, key_name)
	--: is(held_keys, HeldKeys); is(key_name, Optional(String))
	--: returns()
	local keys = {} --: is(keys, List(String))
	if key_name then keys[1] = key_name else for held_key in pairs(held_keys.commands_by_key) do keys[#keys + 1] = held_key end end
	for _, key in ipairs(keys) do
		local commands, late = held_keys.commands_by_key[key], held_keys.deferred_presses[key]
		held_keys.commands_by_key[key], held_keys.deferred_presses[key] = nil, nil
		local is_used = false
		for _, command in ipairs(commands or {}) do is_used = command.run({ pointer_x = nil, pointer_y = nil, is_button_pressed = false, control_id = nil, key_name = key, is_down = false }) or is_used end
		if late and key_name and not is_used then
			held_keys.replayed_key = key
			late()
			held_keys.replayed_key = nil
		end
	end
end

-- As printed on keyboards. The label of any other key is its name in capitals, which is only correct for letters and F keys.
local KEY_LABELS = { ctrl = "Ctrl", alt = "Alt", shift = "Shift", super = "Super", escape = "Esc", enter = "Enter", delete = "Delete", space = "Space", menu = "Menu", up = "↑", down = "↓", left = "←", right = "→",
	page_up = "Page Up", page_down = "Page Down", home = "Home", ["end"] = "End", tab = "Tab", backspace = "Backspace" }
--: is(KEY_LABELS, Map(String, String))

-- Returns an input as shown to users, such as "Ctrl+Shift+Z".
function M.get_key_label(key)
	--: is(key, String)
	--: returns(String)
	local parts = {} --: is(parts, List(String))
	-- The key itself can be "+".
	local modifiers, main_key = key:match("^(.*%+)(.+)$")
	for modifier in (modifiers or ""):gmatch("[^+]+") do parts[#parts + 1] = KEY_LABELS[modifier] or text_operations.uppercase_ascii(modifier) end
	main_key = main_key or key
	parts[#parts + 1] = KEY_LABELS[main_key] or text_operations.uppercase_ascii(main_key)
	return table.concat(parts, "+")
end

-- Returns the key of a command as shown to users, or nil. is_in_text: while the user types in a text field. Leaves out keys that the text
-- field uses then, such as Delete.
function M.find_command_key_label(binding_index, command_id, is_in_text)
	--: is(binding_index, BindingIndex)
	--: is(command_id, String)
	--: is(is_in_text, Optional(Boolean))
	--: returns(Optional(String))
	local key = binding_index.first_key_by_command_id[command_id]
	if not key then return nil end
	-- Other keys that a text field uses, such as Ctrl+Z, do the same as the command.
	if is_in_text and not binding_index.applies_in_text_by_command_id[command_id] and not key:match("ctrl%+") and not key:match("alt%+") and not key:match("super%+") then return nil end
	return M.get_key_label(key)
end

return M
