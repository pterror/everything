-- Reads the keymap of the X server and writes it in the text format of Wayland compositors, which input.keyboard reads, and follows the
-- state of its modifiers (X Keyboard Extension 1.0, https://www.x.org/releases/X11R7.7/doc/kbproto/xkbproto.html).
local bit = require("bit")
local server_connections = require("x11.server_connection")
--: local window_keyboards = require("input.window_keyboard")
local wire = require("x11.wire_format")

local band, rshift = bit.band, bit.rshift
local u16, u32, read_u8, read_u16, read_u32 = wire.u16, wire.u32, wire.read_u8, wire.read_u16, wire.read_u32

--: local X11ServerConnection = server_connections.X11ServerConnection
-- key_types_text, keys_text: The parts of a keymap that the map describes. virtual_modifier_mappings: The real modifiers by index.
--: EncodedKeyboardMap = { key_types_text = String, keys_text = String, keycodes_text = String, virtual_modifier_mappings = Map(Number, Number) }

local M = {}

local XKB_USE_EXTENSION, XKB_SELECT_EVENTS, XKB_GET_STATE, XKB_GET_CONTROLS, XKB_GET_MAP, XKB_GET_NAMES = 0, 1, 4, 6, 8, 17
local XKB_NEW_KEYBOARD_NOTIFY, XKB_MAP_NOTIFY, XKB_STATE_NOTIFY = 0, 1, 2
local CORE_KEYBOARD = 0x100
-- KeyTypes, KeySyms and VirtualMods.
local MAP_PARTS = 0x01 + 0x02 + 0x40
local VIRTUAL_MODIFIER_NAMES = 0x800
local VIRTUAL_MODIFIER_COUNT = 16
local REPEATING_KEYS_OFFSET = 60

local function is_bit_set(mask, index)
	--: is(mask, Number); is(index, Number)
	--: returns(Boolean)
	return band(rshift(mask, index), 1) == 1
end

-- Returns the text of the key types, and the offset after them.
local function encode_key_types(map_reply)
	--: is(map_reply, String)
	--: returns(String, Number)
	local lines, offset = {}, 40 --: is(lines, List(String))
	for type_index = 0, read_u8(map_reply, 15) - 1 do
		local entry_count, has_preserved_modifiers = read_u8(map_reply, offset + 5), read_u8(map_reply, offset + 6) == 1
		lines[#lines + 1] = ('type "T%d" { modifiers = 0x%x;'):format(type_index, read_u8(map_reply, offset))
		local entries_offset = offset + 8
		local preserved_offset = entries_offset + entry_count * 8
		for entry = 0, entry_count - 1 do
			local entry_offset = entries_offset + entry * 8
			-- An inactive entry needs a virtual modifier that no key has.
			if read_u8(map_reply, entry_offset) == 1 then
				local modifier_mask = read_u8(map_reply, entry_offset + 1)
				lines[#lines + 1] = ("map[0x%x] = %d;"):format(modifier_mask, read_u8(map_reply, entry_offset + 2) + 1)
				local preserved_mask = has_preserved_modifiers and read_u8(map_reply, preserved_offset + entry * 4) or 0
				if preserved_mask ~= 0 then lines[#lines + 1] = ("preserve[0x%x] = 0x%x;"):format(modifier_mask, preserved_mask) end
			end
		end
		lines[#lines + 1] = "};"
		offset = preserved_offset + (has_preserved_modifiers and entry_count * 4 or 0)
	end
	return table.concat(lines, "\n"), offset
end

-- is_repeating_key(keycode): Returns whether the key repeats while it's held.
local function encode_map(map_reply, is_repeating_key)
	--: is(map_reply, String); is(is_repeating_key, Function({ Number }, { Boolean }))
	--: returns(EncodedKeyboardMap)
	local key_types_text, offset = encode_key_types(map_reply)
	local key_lines, keycode_lines = {}, {} --: is(key_lines, List(String)); is(keycode_lines, List(String))
	local first_keycode = read_u8(map_reply, 17)
	for key_index = 0, read_u8(map_reply, 20) - 1 do
		local keycode, group_info = first_keycode + key_index, read_u8(map_reply, offset + 4)
		local level_count, keysym_count = read_u8(map_reply, offset + 5), read_u16(map_reply, offset + 6)
		local group_count, out_of_range_policy = band(group_info, 0x0f), band(group_info, 0xc0)
		if group_count > 0 then
			local fields = { is_repeating_key(keycode) and "repeat=Yes" or "repeat=No" } --: is(fields, List(String))
			if out_of_range_policy == 0x40 then fields[#fields + 1] = "groupsClamp" end
			if out_of_range_policy == 0x80 then fields[#fields + 1] = ("groupsRedirect=%d"):format(band(rshift(group_info, 4), 3) + 1) end
			for group = 0, group_count - 1 do
				local keysyms = {} --: is(keysyms, List(String))
				for level = 0, level_count - 1 do
					local keysym = read_u32(map_reply, offset + 8 + (group * level_count + level) * 4)
					keysyms[#keysyms + 1] = keysym == 0 and "NoSymbol" or ("0x%x"):format(keysym)
				end
				fields[#fields + 1] = ('type[%d]="T%d", symbols[%d]=[%s]'):format(group + 1, read_u8(map_reply, offset + group), group + 1,
					table.concat(keysyms, ","))
			end
			key_lines[#key_lines + 1] = ("key <K%d> { %s };"):format(keycode, table.concat(fields, ", "))
			keycode_lines[#keycode_lines + 1] = ("<K%d> = %d;"):format(keycode, keycode)
		end
		offset = offset + 8 + keysym_count * 4
	end
	local virtual_modifier_mappings, declared_mask = {}, read_u16(map_reply, 38) --: is(virtual_modifier_mappings, Map(Number, Number))
	for index = 0, VIRTUAL_MODIFIER_COUNT - 1 do
		if is_bit_set(declared_mask, index) then
			virtual_modifier_mappings[index] = read_u8(map_reply, offset)
			offset = offset + 1
		end
	end
	return { key_types_text = key_types_text, keys_text = table.concat(key_lines, "\n"), keycodes_text = table.concat(keycode_lines, "\n"),
		virtual_modifier_mappings = virtual_modifier_mappings }
end

-- Asks for the events that handle_keyboard_event needs. Call this once. Waits for the server. Returns whether the server supports XKB.
function M.subscribe_to_keyboard_changes(connection)
	--: is(connection, X11ServerConnection)
	--: returns(Boolean)
	local opcode = connection:get_extension_opcode("XKEYBOARD")
	if opcode == 0 or not connection:wait_for_reply(opcode, XKB_USE_EXTENSION, u16(1) .. u16(0)) then return false end
	local event_mask, map_mask = 2 ^ XKB_NEW_KEYBOARD_NOTIFY + 2 ^ XKB_MAP_NOTIFY + 2 ^ XKB_STATE_NOTIFY, 0xff
	connection:send_request(opcode, XKB_SELECT_EVENTS, u16(CORE_KEYBOARD) .. u16(event_mask) .. u16(0) .. u16(event_mask) .. u16(map_mask)
		.. u16(map_mask))
	return true
end

-- Waits for the server. Returns the keymap as text, or nil if the server doesn't provide it.
function M.read_keymap_text(connection)
	--: is(connection, X11ServerConnection)
	--: returns(Optional(String))
	local opcode = connection:get_extension_opcode("XKEYBOARD")
	local map_reply = connection:wait_for_reply(opcode, XKB_GET_MAP, u16(CORE_KEYBOARD) .. u16(MAP_PARTS) .. ("\0"):rep(20))
	local names_reply = connection:wait_for_reply(opcode, XKB_GET_NAMES, u16(CORE_KEYBOARD) .. u16(0) .. u32(VIRTUAL_MODIFIER_NAMES))
	local controls_reply = connection:wait_for_reply(opcode, XKB_GET_CONTROLS, u16(CORE_KEYBOARD) .. u16(0))
	if not map_reply or not names_reply or not controls_reply then return nil end
	local encoded_map = encode_map(map_reply, function(keycode)
		return is_bit_set(read_u8(controls_reply, REPEATING_KEYS_OFFSET + math.floor(keycode / 8)), keycode % 8)
	end)
	local named_mask, indices, atoms = read_u16(names_reply, 16), {}, {} --: is(indices, List(Number)); is(atoms, List(Number))
	for index = 0, VIRTUAL_MODIFIER_COUNT - 1 do
		if is_bit_set(named_mask, index) then
			atoms[#atoms + 1] = read_u32(names_reply, 32 + #atoms * 4)
			indices[#indices + 1] = index
		end
	end
	local declarations = {} --: is(declarations, List(String))
	for position, name in ipairs(connection:wait_for_atom_names(atoms)) do
		if name:find("^%a[%w_]*$") then
			declarations[#declarations + 1] = ("virtual_modifiers %s = 0x%x;"):format(name,
				encoded_map.virtual_modifier_mappings[indices[position] or 0] or 0)
		end
	end
	return table.concat({ "xkb_keymap {\nxkb_keycodes \"x11\" {", encoded_map.keycodes_text, "};\nxkb_types \"x11\" {",
		table.concat(declarations, "\n"), encoded_map.key_types_text, "};\nxkb_compatibility \"x11\" {\n};\nxkb_symbols \"x11\" {",
		encoded_map.keys_text, "};\n};\n" }, "\n")
end

-- Waits for the server.
function M.read_modifier_state(connection)
	--: is(connection, X11ServerConnection)
	--: returns(window_keyboards.KeyboardModifierState)
	local reply = connection:wait_for_reply(connection:get_extension_opcode("XKEYBOARD"), XKB_GET_STATE, u16(CORE_KEYBOARD) .. u16(0)) or ""
	return { depressed_modifier_mask = read_u8(reply, 9), latched_modifiers_mask = read_u8(reply, 10), locked_modifiers_mask = read_u8(reply, 11),
		keyboard_layout_index = read_u8(reply, 12) }
end

-- Returns "state" and the new state, or "keymap" if the keymap has to be read again. Returns nil for other events.
function M.read_keyboard_event(connection, event)
	--: is(connection, X11ServerConnection); is(event, String)
	--: returns(Optional(OneOf("state", "keymap")), Optional(window_keyboards.KeyboardModifierState))
	local extension = connection:find_extension("XKEYBOARD")
	if not extension or read_u8(event, 0) % 128 ~= extension.first_event_code then return nil, nil end
	if read_u8(event, 1) ~= XKB_STATE_NOTIFY then return "keymap", nil end
	return "state", { depressed_modifier_mask = read_u8(event, 10), latched_modifiers_mask = read_u8(event, 11),
		locked_modifiers_mask = read_u8(event, 12), keyboard_layout_index = read_u8(event, 13) }
end

return M
