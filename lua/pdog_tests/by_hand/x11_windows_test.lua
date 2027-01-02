-- The X11 implementation with a real X server, whose display number is in X11_TEST_DISPLAY_NUMBER. Use a server of its own for it, such as
-- `Xvfb -noreset`: the test opens windows. Without -noreset, the server restarts between two tests,
-- because no client is connected then.
local support = ...

local display_lists = require("draw.display_list")
local desktop_states = require("x11.desktop_state")
local frame_pixmaps = require("x11.frame_pixmaps")
local server_connections = require("x11.server_connection")
local window_surfaces = require("x11.window_surface")
local wire = require("x11.wire_format")

local T = {}

local LONGEST_WAIT_MS = 5000
local OPCODES = server_connections.OPCODES

local function connect()
	local log = {}
	local sockets = support.connections(function(message) log[#log + 1] = message end)
	local descriptors = require("linux.descriptors").create_descriptor_functions(support.libc, support.memory, sockets.watch_descriptor,
		support.shared_bind.core.share)
	local display_number = assert(support.setting("X11_TEST_DISPLAY_NUMBER", nil), "X11_TEST_DISPLAY_NUMBER isn't set")
	local socket = assert(sockets.connect_to_path("/tmp/.X11-unix/X" .. display_number))
	local connection = assert(server_connections.create_server_connection(socket, descriptors.close, "", function(message) log[#log + 1] = message end))
	return connection, descriptors, log
end

-- Returns the color of a pixel on the screen.
local function read_screen_pixel(connection, x, y)
	local reply = assert(connection:wait_for_reply(OPCODES.get_image, 2, wire.u32(connection.root_window) .. wire.u16(x) .. wire.u16(y)
		.. wire.u16(1) .. wire.u16(1) .. wire.u32(0xffffffff)))
	return wire.read_u32(reply, 32) % 0x1000000
end

local function wait_until(connection, is_reached, what)
	local deadline_ms = support.now_ms() + LONGEST_WAIT_MS
	while not is_reached() do
		if support.now_ms() > deadline_ms then error("took too long: " .. what, 2) end
		connection:dispatch_events(20)
	end
end

function T.the_keymap_types_text()
	local connection, _, log = connect()
	local server_keymap = require("x11.server_keymap")
	support.eq(server_keymap.subscribe_to_keyboard_changes(connection), true)
	local keymap_text = assert(server_keymap.read_keymap_text(connection))
	local keyboard = assert(require("input.keyboard").keyboard_from_keymap_text(keymap_text, function() return nil end))
	local state = server_keymap.read_modifier_state(connection)
	support.eq(state.depressed_modifier_mask, 0)
	local function press(keycode, modifier_mask, locked_mask)
		keyboard:set_modifiers_and_layout(modifier_mask, 0, locked_mask, 0)
		local key_press = assert(keyboard:process_key_press(keycode))
		return key_press.text or key_press.key_name
	end
	support.eq(press(38, 0, 0), "a")
	support.eq(press(38, 1, 0), "A")
	support.eq(press(38, 0, 2), "A")
	support.eq(press(10, 1, 0), "!")
	support.eq(press(111, 0, 0), "up")
	support.eq(press(87, 0, 0x10), "1")
	support.eq(keyboard:can_key_repeat(38), true)
	support.eq(keyboard:can_key_repeat(50), false)
	keyboard:set_modifiers_and_layout(8, 0, 0, 0)
	support.eq(keyboard:get_active_modifiers().is_alt_pressed, true)
	local devices, device_error = require("x11.pointer_devices").create_pointer_devices(connection)
	support.eq(device_error, nil)
	connection:roundtrip()
	support.eq(next(assert(devices).scroll_axes_by_device) ~= nil, true, "the server has pointers")
	support.eq(table.concat(log, "\n"), "")
	connection:close()
end

function T.a_surface_shows_its_frames()
	local connection, descriptors, log = connect()
	local pixmaps = assert(frame_pixmaps.create_frame_pixmaps(connection))
	local state = desktop_states.create_desktop_state(connection, function() end)
	support.eq(#state.connected_monitors >= 1, true, "a monitor")
	local surface = window_surfaces.create_window_surface({ server_connection = connection, window_frame_pixmaps = pixmaps,
		create_frame_renderer = require("linux.frame_buffer_pool").create_frame_renderer, frame_pixel_memory = support.memory,
		create_frame_memory = function(size) return descriptors.create_shared_memory("test", size) end, glyph_image_cache = support.glyphs(),
		is_transparency_available = function() return state.has_compositing_manager end,
		pixel_row_blender = support.pixel_row_blender },
		{ x = 20, y = 30, width = 100, height = 80 }, 1, false, true)
	local shown_count = 0
	surface:set_event_handler(function(event) if event == "frame" then shown_count = shown_count + 1 end end)
	connection:set_event_handler(function(event)
		if pixmaps:handle_present_event(event) or state:handle_desktop_event(event) then return end
		if wire.read_u8(event, 0) % 128 == 19 then surface:handle_mapped() end
	end)
	local first_content = display_lists.new()
	first_content:fill(0, 0, 100, 80, 0xff336699)
	surface:present_frame(first_content, {})
	wait_until(connection, function() return shown_count == 1 end, "the first frame")
	support.eq(("%06x"):format(read_screen_pixel(connection, 60, 60)), "336699")
	local second_content = display_lists.new()
	second_content:fill(0, 0, 100, 80, 0xff336699)
	second_content:fill(10, 10, 20, 20, 0xffcc0000)
	surface:present_frame(second_content, { { 10, 10, 30, 30 } })
	wait_until(connection, function() return shown_count == 2 end, "the second frame")
	support.eq(("%06x"):format(read_screen_pixel(connection, 35, 45)), "cc0000")
	support.eq(("%06x"):format(read_screen_pixel(connection, 60, 60)), "336699")
	surface:close()
	connection:roundtrip()
	support.eq(table.concat(log, "\n"), "")
	connection:close()
end

return T
