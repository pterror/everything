-- Windows (window.window), on the compositor of lua/pdog_tests/compositor.lua.
local keyboard = require("input.keyboard")
local latin1 = require("window.latin1")
local lists = require("draw.display_list")
local raster = require("draw.raster")
local support = ...
local xkb = require("input.xkb_keymap")
local wire = require("wayland.wire_format")

local compositor = support.compositor
local eq, draw, pick = support.eq, compositor.draw, compositor.pick
local u32, read_u32, read_i32 = wire.u32, wire.read_u32, wire.read_i32

local fixed = compositor.encode_wayland_fixed_point_number

local T = {}

function T.opens_at_the_size_asked_for_or_given()
	local comp = compositor.new()
	local win = comp:open({ width = 300, height = 200 })
	eq(win.device_width, 300) eq(win.device_height, 200) eq(win.scale, 1)
	eq(win.uses_client_side_decorations, true, "without a decoration protocol the program draws its own")
	local e = pick(win:poll(0), "resize")
	eq(e.device_width, 300) eq(e.device_height, 200)
	win = compositor.new({ width = 640, height = 480, states = { 1 } }):open()
	eq(win.device_width, 640) eq(win.device_height, 480)
	eq(win:resize(100, 100), false, "a maximized window keeps its size")
end

function T.frames_are_paced()
	local comp = compositor.new()
	local win = comp:open()
	win:poll(0)
	draw(win)
	eq(win:can_draw_frame(), false, "a frame is on its way")
	eq(#win:poll(0), 0)
	comp:frame()
	assert(pick(win:poll(-1), "frame"), "the compositor wants the next")
	eq(win:can_draw_frame(), true)
end

-- All that is presented reaches the compositor, whichever buffer it is shown
-- in, and nothing changes in the one that it shows.
function T.a_buffer_shows_the_picture()
	local comp = compositor.new()
	local win = comp:open({ width = 9, height = 7 })
	local random, list, s = 1, nil, nil
	local function pick_one(n)
		random = random * 48271 % 2147483647
		return random % n
	end
	for i = 1, 60 do
		if i == 40 then comp:configure(5, 11) win:poll(0) end
		if not win:can_draw_frame() then
			comp:release()
			win:poll(0)
		end
		if i == 1 or i == 40 then list, s = lists.new(), raster.create_surface(support.memory, win.device_width, win.device_height, support.pixel_row_blender) end
		local before, rects = comp:shown(), {}
		local was = before and before:bytes():text(0, before:size() * 4)
		for r = 1, i % 40 == 1 and 1 or pick_one(3) + 1 do
			local x0, y0 = pick_one(s.width), pick_one(s.height)
			local x1, y1 = x0 + 1 + pick_one(s.width - x0), y0 + 1 + pick_one(s.height - y0)
			if i == 1 or i == 40 then x0, y0, x1, y1 = 0, 0, s.width, s.height end
			rects[r] = { x0, y0, x1, y1 }
			local more = lists.new()
			more:group(list, {})
			more:fill(x0, y0, x1 - x0, y1 - y0, 0xff000000 + i * 1000 + pick_one(1000))
			list = more
		end
		eq(before and before:bytes():text(0, before:size() * 4), was, "what is shown while frame " .. i .. " is drawn")
		list:draw_on_surface(s, 0, 0, 1, support.glyphs())
		win:present_frame(list, rects)
		local shown = comp:shown()
		assert(shown ~= before, "another buffer")
		eq(shown:bytes():text(0, s.width * s.height * 4), s.pixels:bytes():text(0, s.width * s.height * 4), "frame " .. i)
		comp:frame()
		if pick_one(3) > 0 then comp:release() end
		win:poll(0)
	end
end

function T.a_buffer_holds_the_last_frame()
	local comp = compositor.new()
	local win, list = comp:open({ width = 10, height = 10 }), lists.new()
	for i = 1, 6 do
		local more = lists.new()
		more:group(list, {})
		more:fill(i - 1, 0, 1, 1, 0xff000000 + i)
		list = more
		win:present_frame(list, { { i - 1, 0, i, 1 } })
		for x = 0, i - 1 do eq(comp:shown():get(x) % 2 ^ 24, x + 1, "pixel " .. x .. " of frame " .. i) end
		comp:frame()
		comp:release()
		win:poll(0)
	end
end

-- Something another connection of the program brought may need drawing.
function T.poll_returns_when_other_connections_were_served()
	local comp = compositor.new()
	local win = comp:open()
	win:poll(0)
	local waits = 0
	function comp.waiting()
		waits = waits + 1
		return waits == 1
	end
	eq(#win:poll(-1), 0)
	eq(waits, 1)
end

function T.object_ids_are_used_again()
	local comp = compositor.new()
	local win = comp:open()
	win:poll(0)
	local function frames(n)
		for _ = 1, n do
			draw(win)
			comp:frame()
			comp:release()
			win:poll(-1)
		end
		return comp.last_id
	end
	local before = frames(5)
	eq(frames(1000), before, "the highest id")
end

-- A buffer is destroyed while the compositor holds it when the window is
-- resized, and its id used again.
function T.only_buffers_are_released()
	local comp = compositor.new()
	local win = comp:open()
	win:poll(0)
	local released = {}
	local event = comp.event
	function comp:event(id, opcode, payload, fds)
		if released.now then released[#released + 1] = self.objects[id] or "nothing" end
		event(self, id, opcode, payload, fds)
	end
	for i = 1, 6 do
		draw(win)
		win:resize(100 + i, 80)
		comp:frame()
		win:poll(0)
		draw(win)
		comp:frame()
		win:poll(0)
		draw(win)
		released.now = true
		comp:release()
		released.now = nil
		comp:frame()
		win:poll(0)
	end
	assert(#released > 0, "buffers were released")
	for _, interface in ipairs(released) do eq(interface, "wl_buffer") end
end

function T.latin1_takes_only_utf8()
	eq(latin1.from_utf8("aé€ÿ"), "a\233?\255")
	eq(latin1.from_utf8("\193\129"), "?", "an overlong A")
	eq(latin1.from_utf8("\192\128b\195"), "?b?")
	eq(latin1.to_utf8("a\233\255"), "aéÿ")
end

function T.a_fractional_scale()
	local comp = compositor.new({ globals = { wp_fractional_scale_manager_v1 = 1, wp_viewporter = 1 } })
	local win = comp:open({ width = 101, height = 60 })
	win:poll(0)
	comp:event(comp:id("wp_fractional_scale_v1"), 0, u32(180))
	comp:event(comp:id("wl_surface"), 2, u32(2)) -- preferred_buffer_scale, which doesn't apply then
	local events = win:poll(-1)
	eq(pick(events, "scale").scale, 1.5)
	eq(win.device_width, 152, "101 x 1.5 = 151.5, rounded up") eq(win.device_height, 90)
	draw(win)
	local buffer = comp:find("wl_shm_pool", 0).payload
	eq(read_u32(buffer, 8), 152, "the buffer's width")
	local destination = comp:find("wp_viewport", 2).payload
	eq(read_u32(destination, 0), 101, "shown at the logical width") eq(read_u32(destination, 4), 60)
	eq(comp:find("wl_surface", 8), nil, "set_buffer_scale")
end

function T.the_pointer_is_in_device_pixels()
	local comp = compositor.new({ globals = { wp_fractional_scale_manager_v1 = 1, wp_viewporter = 1, wl_seat = 8 } })
	local win = comp:open()
	comp:event(comp:id("wl_seat"), 0, u32(1))
	comp:event(comp:id("wp_fractional_scale_v1"), 0, u32(150))
	win:poll(0)
	comp:event(comp:id("wl_pointer"), 0, u32(7) .. u32(comp:id("wl_surface")) .. fixed(20) .. fixed(10.5))
	local e = pick(win:poll(-1), "pointer_move")
	eq(e.x, 25) eq(e.y, 13.125)
end

local function with_pointer(version, opts)
	opts = opts or {}
	opts.globals = { wl_seat = version }
	local comp = compositor.new(opts)
	local win = comp:open()
	comp:event(comp:id("wl_seat"), 0, u32(1))
	win:poll(0)
	comp:event(comp:id("wl_pointer"), 0, u32(7) .. u32(comp:id("wl_surface")) .. fixed(5) .. fixed(6))
	win:poll(0)
	return comp, win, comp:id("wl_pointer")
end

function T.a_wheel_scrolls_both_ways_in_steps()
	local comp, win, pointer = with_pointer(8)
	comp:event(pointer, 6, u32(0)) -- axis_source wheel
	comp:event(pointer, 9, u32(0) .. u32(-60)) -- axis_value120, half a step up
	comp:event(pointer, 4, u32(0) .. u32(0) .. fixed(-7.5))
	comp:event(pointer, 9, u32(1) .. u32(240))
	comp:event(pointer, 4, u32(0) .. u32(1) .. fixed(30))
	comp:event(pointer, 5)
	local events = {}
	while #events == 0 do events = win:poll(-1) end
	eq(#events, 1, "one event per frame")
	local e = events[1]
	eq(e.discriminator, "scroll") eq(e.source, "wheel")
	eq(e.delta_x, 30) eq(e.delta_y, -7.5) eq(e.steps_x, 2) eq(e.steps_y, -0.5)
	eq(e.x, 5) eq(e.y, 6)
	-- Before version 8 whole steps come as axis_discrete.
	comp, win, pointer = with_pointer(5)
	comp:event(pointer, 8, u32(0) .. u32(3))
	comp:event(pointer, 4, u32(0) .. u32(0) .. fixed(45))
	comp:event(pointer, 5)
	eq(pick(win:poll(-1), "scroll").steps_y, 3)
	-- And before version 5 neither steps nor frames.
	comp, win, pointer = with_pointer(4)
	comp:event(pointer, 4, u32(0) .. u32(0) .. fixed(10))
	e = pick(win:poll(-1), "scroll")
	eq(e.delta_y, 10) eq(e.steps_y, nil)
end

function T.a_touchpad_scrolls_by_distance_and_tells_the_end()
	local comp, win, pointer = with_pointer(8)
	comp:event(pointer, 6, u32(1))
	comp:event(pointer, 4, u32(0) .. u32(0) .. fixed(2.25))
	comp:event(pointer, 5)
	local e = pick(win:poll(-1), "scroll")
	eq(e.time_ms, 0)
	eq(e.source, "finger") eq(e.delta_y, 2.25) eq(e.steps_y, nil) eq(e.has_ended_y, nil)
	comp:event(pointer, 6, u32(1))
	comp:event(pointer, 7, u32(0) .. u32(0))
	comp:event(pointer, 5)
	e = pick(win:poll(-1), "scroll")
	eq(e.has_ended_y, true) eq(e.has_ended_x, nil) eq(e.delta_y, 0)
end

function T.resizing_and_moving_by_mouse()
	local comp, win, pointer = with_pointer(8, { decoration = 1 })
	win:begin_resize("se")
	eq(comp:find("xdg_toplevel", 6), nil, "without a press there is nothing to follow")
	comp:event(pointer, 2, u32(1234) .. fixed(3) .. fixed(4))
	comp:event(pointer, 3, u32(42) .. u32(1240) .. u32(0x110) .. u32(1))
	local events = win:poll(-1)
	eq(pick(events, "pointer_move").time_ms, 1234)
	local press = pick(events, "pointer_button")
	eq(press.button, 1) eq(press.time_ms, 1240)
	for edge, value in pairs({ n = 1, s = 2, w = 4, nw = 5, sw = 6, e = 8, ne = 9, se = 10 }) do
		win:begin_resize(edge)
		local r = comp:find("xdg_toplevel", 6).payload
		eq(read_u32(r, 0), comp:id("wl_seat")) eq(read_u32(r, 4), 42, "the press's serial") eq(read_u32(r, 8), value, edge)
	end
	win:begin_move()
	eq(read_u32(comp:find("xdg_toplevel", 5).payload, 4), 42)
end

function T.the_pointers_shape()
	local comp = compositor.new({ globals = { wl_seat = 8, wl_compositor = 6 } })
	local asked = {}
	local win = comp:open({ load_cursor_image = function(shape, scale)
		asked[#asked + 1] = shape .. "@" .. scale
		local size = 24 * scale
		return { width = size, height = size, hotspot_x = 6, hotspot_y = 4, pixels = ("\0"):rep(size * size * 4) }
	end })
	comp:event(comp:id("wl_seat"), 0, u32(1))
	comp:event(comp.surface, 2, u32(2)) -- preferred_buffer_scale
	win:poll(0)
	comp:event(comp:id("wl_pointer"), 0, u32(7) .. u32(comp.surface) .. fixed(5) .. fixed(6))
	win:poll(0)
	win:set_cursor_shape("text")
	eq(asked[#asked], "text@2")
	local r = comp:find("wl_pointer", 0).payload
	eq(read_u32(r, 0), 7, "the serial of entering") eq(read_u32(r, 8), 3, "the hot spot is logical") eq(read_u32(r, 12), 2)
	local before = #comp.requests
	win:set_cursor_shape("text")
	eq(#comp.requests, before, "requests for the shape it has")
	win:hide_cursor()
	eq(read_u32(comp:find("wl_pointer", 0).payload, 4), 0, "no surface")
	win:set_cursor_shape("text")
	assert(read_u32(comp:find("wl_pointer", 0).payload, 4) ~= 0, "shown again")
end

function T.outputs_that_come_and_go()
	local comp = compositor.new({ globals = { wl_compositor = 5 } })
	local win = comp:open()
	win:poll(0)
	local name = comp:add_global("wl_output", 4)
	win:poll(0)
	local output = comp:id("wl_output")
	comp:event(output, 3, u32(2)) -- scale
	comp:event(output, 2) -- done
	comp:event(comp:id("wl_surface"), 0, u32(output)) -- enter
	eq(pick(win:poll(-1), "scale").scale, 2)
	eq(win.device_width, 200)
	draw(win)
	eq(read_i32(comp:find("wl_surface", 8).payload, 0), 2, "the buffer's scale")
	comp:remove_global(name)
	eq(pick(win:poll(-1), "scale").scale, 1)
	assert(comp:find("wl_output", 0), "released")
end

function T.waits_while_the_compositor_has_every_buffer()
	local comp = compositor.new()
	local win = comp:open()
	win:poll(0)
	for _ = 1, 3 do
		draw(win)
		comp:frame()
		assert(pick(win:poll(-1), "frame"))
	end
	eq(win:can_draw_frame(), false, "with every buffer in use")
	eq(#win:poll(50), 0)
	eq(comp.now, 50, "the time waited")
	comp:release()
	assert(pick(win:poll(-1), "frame"), "a buffer is free again")
	eq(win:can_draw_frame(), true)
end

-- A keymap of four keys: A, a dead acute accent, Shift and Escape.
local KEYMAP = [[
xkb_keymap {
	xkb_keycodes { <A> = 38; <ACUTE> = 48; <SHIFT> = 50; <ESC> = 9; };
	xkb_types {
		type "ONE_LEVEL" { modifiers = none; level_name[1] = "Any"; };
		type "TWO_LEVEL" { modifiers = Shift; map[Shift] = 2; level_name[1] = "Base"; level_name[2] = "Shift"; };
	};
	xkb_compat { };
	xkb_symbols {
		key <A> { type = "TWO_LEVEL", [ a, A ] };
		key <ACUTE> { type = "ONE_LEVEL", [ dead_acute ] };
		key <SHIFT> { type = "ONE_LEVEL", [ Shift_L ] };
		key <ESC> { type = "ONE_LEVEL", [ Escape ] };
		modifier_map Shift { <SHIFT> };
	};
};
]]

function T.a_type_may_have_any_number_of_levels()
	local many = KEYMAP:gsub("map%[Shift%] = 2", "map[Shift] = Level2000000000")
	local km = assert(xkb.parse_keymap(many))
	local a = km:find_keysyms(38, 0, 0)
	eq(a[1], 0x61)
	local syms, level = km:find_keysyms(38, 1, 0)
	eq(syms, nil) eq(level, 1999999999)
end

local function with_keyboard(opts)
	local comp = compositor.new({ globals = { wl_seat = 8 } })
	opts = opts or {}
	opts.read_keymap = function(text) return keyboard.keyboard_from_keymap_text(text, function() end) end
	local win = comp:open(opts)
	comp:event(comp:id("wl_seat"), 0, u32(2))
	win:poll(0)
	local kb = comp:id("wl_keyboard")
	comp:event(kb, 0, u32(1) .. u32(#KEYMAP + 1), { KEYMAP .. "\0" })
	comp:event(kb, 5, u32(25) .. u32(600))
	comp:event(kb, 1, u32(3) .. u32(comp:id("wl_surface")) .. u32(0))
	eq(pick(win:poll(-1), "focus").is_window_focused, true)
	return comp, win, function(code, down)
		comp:event(kb, 3, u32(4) .. u32(comp.now) .. u32(code - 8) .. u32(down and 1 or 0))
	end, kb
end

function T.a_press_beside_a_window_arrives_on_surfaces_that_cover_the_screens()
	local comp = compositor.new({ globals = { zwlr_layer_shell_v1 = 4, wl_output = 4, wl_seat = 8 } })
	local win = comp:open({ should_request_close_on_press_outside_window = true })
	comp:event(comp:id("wl_seat"), 0, u32(1))
	win:poll(0)
	local covering_surface_id, window_surface_id
	for _, request in ipairs(comp.requests) do
		if request.interface == "zwlr_layer_shell_v1" and request.opcode == 0 then
			local surface_id, output_id = read_u32(request.payload, 4), read_u32(request.payload, 8)
			if output_id == 0 then window_surface_id = surface_id else covering_surface_id = surface_id end
		end
	end
	assert(covering_surface_id and window_surface_id, "a layer surface for the window and one for the screen")
	local pointer_id = comp:id("wl_pointer")
	local function click_on(surface_id)
		comp:event(pointer_id, 0, u32(1) .. u32(surface_id) .. fixed(5) .. fixed(5)) -- enter
		comp:click_left_pointer_button()
		local events = win:poll(-1)
		comp:event(pointer_id, 1, u32(4) .. u32(surface_id)) -- leave
		comp:event(pointer_id, 5)
		win:poll(0)
		return events
	end
	local events_beside_window = click_on(covering_surface_id)
	assert(pick(events_beside_window, "close"), "asked to close")
	eq(pick(events_beside_window, "pointer_button"), nil)
	local events_on_window = click_on(window_surface_id)
	assert(pick(events_on_window, "pointer_button"), "a press on the window")
	eq(pick(events_on_window, "close"), nil)
	win:close()
	eq(comp.objects[covering_surface_id], nil, "nothing covers the screen afterwards")
end

function T.on_hyprland_a_focus_grab_closes_the_ordinary_window_on_a_press_beside_it()
	local comp = compositor.new({ globals = { hyprland_focus_grab_manager_v1 = 1, zwlr_layer_shell_v1 = 4, wl_seat = 8 } })
	local win = comp:open({ should_request_close_on_press_outside_window = true })
	comp:event(comp:id("wl_seat"), 0, u32(1))
	win:poll(0)
	draw(win)
	win:poll(0)
	eq(comp:find("zwlr_layer_shell_v1", 0), nil, "an ordinary window, which Hyprland decorates")
	local focus_grab_object_id, window_surface_id = comp:id("hyprland_focus_grab_v1"), comp:id("wl_surface")
	eq(read_u32(comp:find("hyprland_focus_grab_v1", 0).payload, 0), window_surface_id)
	assert(comp:find("hyprland_focus_grab_v1", 2), "the grab is committed")
	local pointer_id = comp:id("wl_pointer")
	local function click_at(x, y)
		comp:event(pointer_id, 2, u32(1) .. fixed(x) .. fixed(y)) -- motion
		comp:click_left_pointer_button()
		return win:poll(-1)
	end
	comp:event(pointer_id, 0, u32(1) .. u32(window_surface_id) .. fixed(5) .. fixed(5)) -- enter
	assert(pick(click_at(5, 5), "pointer_button"), "a press on the window")
	local events_of_press_beside_window = click_at(-20, 5)
	for _, event in ipairs(events_of_press_beside_window) do assert(not (event.discriminator == "pointer_button" and event.is_pressed)) end
	eq(pick(events_of_press_beside_window, "close"), nil, "Hyprland says so by clearing the grab")

	-- A popup with a grab takes over from the focus grab.
	click_at(5, 5)
	local popup = assert(win:open_popup({ anchor_rect = { x = 1, y = 1, width = 5, height = 5 }, device_width = 20, device_height = 20,
		anchor = "bottom", gravity = "bottom", has_grab = true }))
	comp:event(focus_grab_object_id, 0) -- cleared
	eq(pick(win:poll(-1), "close"), nil)
	popup:close()
	local request_count = #comp.requests
	win:poll(0)
	local was_surface_added_again = false
	for i = request_count + 1, #comp.requests do
		local request = comp.requests[i]
		was_surface_added_again = was_surface_added_again or request.interface == "hyprland_focus_grab_v1" and request.opcode == 0
	end
	assert(was_surface_added_again, "the grab starts again")

	comp:event(focus_grab_object_id, 0) -- cleared
	assert(pick(win:poll(-1), "close"), "asked to close")
	win:close()
	eq(comp.objects[focus_grab_object_id], nil)
end

-- As on GNOME, which has no layer shell: the loss of the keyboard stands for the press, if only a press can move the focus.
function T.without_layer_shell_losing_the_keyboard_counts_as_a_press_beside_the_window()
	for _, does_focus_move_only_on_press in ipairs({ true, false }) do
		local comp, win, _, keyboard_id = with_keyboard({ should_request_close_on_press_outside_window = true,
			keyboard_focus_mode_watch = { does_keyboard_focus_move_only_on_press = function() return does_focus_move_only_on_press end } })
		comp:event(keyboard_id, 2, u32(5) .. u32(comp:id("wl_surface"))) -- leave
		local events = win:poll(-1)
		eq(pick(events, "focus").is_window_focused, false)
		eq(pick(events, "close") ~= nil, does_focus_move_only_on_press)
		win:close()
	end
end

function T.keys_and_modifiers()
	local comp, win, key, kb = with_keyboard()
	key(38, true)
	local e = pick(win:poll(-1), "key")
	eq(e.key_name, "a") eq(e.text, "a") eq(e.is_shift_pressed, false) eq(e.is_repeat, nil)
	key(38, false)
	comp:event(kb, 4, u32(5) .. u32(1) .. u32(0) .. u32(0) .. u32(0))
	key(38, true)
	e = pick(win:poll(-1), "key")
	eq(e.key_name, "a") eq(e.text, "A") eq(e.is_shift_pressed, true)
	key(9, true)
	e = pick(win:poll(-1), "key")
	eq(e.key_name, "escape") eq(e.text, nil)
end

-- As a tool that types makes a keyboard for each key, and as a program sees it that was busy meanwhile.
function T.a_keyboard_that_comes_and_goes_in_one_go()
	local comp, win, _, kb = with_keyboard()
	local seat, surface = comp:id("wl_seat"), comp:id("wl_surface")
	local function press(code, down) comp:event(kb, 3, u32(4) .. u32(comp.now) .. u32(code - 8) .. u32(down and 1 or 0)) end
	local function leave() comp:event(kb, 2, u32(5) .. u32(surface)) comp:event(seat, 0, u32(0)) end
	local function keys()
		local all = {}
		for _, e in ipairs(win:poll(0)) do if e.discriminator == "key" then all[#all + 1] = e.key_name end end
		return table.concat(all, " ")
	end
	press(38, true) press(38, false) press(9, true) press(9, false) leave()
	eq(keys(), "a escape")
	for _ = 1, 2 do
		comp:event(seat, 0, u32(2))
		win:poll(0)
		kb = comp:id("wl_keyboard")
		comp:event(kb, 0, u32(1) .. u32(#KEYMAP + 1), { KEYMAP .. "\0" })
		-- Escape was held before the window had this keyboard. wl_keyboard.enter: "Clients should not use the list of pressed keys to
		-- emulate key-press events." So a key that was pressed before the compositor knew that we want this keyboard is lost.
		comp:event(kb, 1, u32(3) .. u32(surface) .. u32(4) .. u32(1))
		comp:event(kb, 4, u32(5) .. u32(0) .. u32(0) .. u32(0) .. u32(0))
		press(9, false) press(38, true) press(38, false) leave()
		eq(keys(), "a")
	end
end

function T.dead_keys_compose_without_a_compose_table()
	local _, win, key = with_keyboard()
	key(48, true) key(48, false) key(38, true)
	local e = pick(win:poll(-1), "key")
	eq(e.text, "á") eq(e.key_name, "a")
end

function T.a_key_has_its_place()
	local _, win, key = with_keyboard()
	-- Caps Lock types nothing and has no name here.
	for _, code in ipairs({ 38, 66 }) do
		key(code, true)
		local down = win:poll(-1)
		key(code, false)
		local up = win:poll(-1)
		eq(#down, 1) eq(down[1].kernel_number, code - 8)
		eq(#up, 1) eq(up[1].discriminator, "key_up") eq(up[1].kernel_number, code - 8)
	end
end

function T.a_key_that_waited_has_the_time_of_its_press()
	local comp, win, _, kb = with_keyboard()
	comp:event(kb, 3, u32(4) .. u32(70) .. u32(30) .. u32(1))
	comp.now = 500
	eq(pick(win:poll(-1), "key").time_ms, 70)
	eq(pick(win:poll(-1), "key").time_ms, 670, "a repeat is due after the delay")
	-- The second was due at 1140, and the program is late.
	comp.now = 2000
	local times = {}
	for _, e in ipairs(win:poll(-1)) do
		if e.discriminator == "key" then times[#times + 1] = e.time_ms end
	end
	eq(table.concat(times, " "), "710 1530 1570", "when each was due, without those that nobody read in time")
end

function T.a_held_key_repeats()
	local comp, win, key = with_keyboard()
	key(38, true)
	win:poll(-1)
	local e = pick(win:poll(-1), "key")
	eq(e.is_repeat, true) eq(e.text, "a") eq(e.time_ms, 600)
	assert(comp.now >= 600 and comp.now < 602, "after the delay: " .. comp.now)
	win:poll(-1)
	assert(comp.now >= 640 and comp.now < 642, "then at the rate: " .. comp.now)
	key(38, false)
	local after = win:poll(5000)
	eq(#after, 1, "events after the release")
	eq(after[1].discriminator, "key_up")
end

-- As on GNOME. Returns the compositor, the window and the id of the wl_output.
local function open_pinned_by_tag()
	local comp = compositor.new({ globals = { xdg_toplevel_tag_manager_v1 = 1, wl_output = 4, wl_seat = 8 } })
	local win = comp:open({ can_read_toplevel_tags = function() return true end, window_role = { discriminator = "pinned", level = "above windows",
		edges = { top = true, right = false, bottom = false, left = false }, width = 70, height = 30,
		reserved_space_mode = { discriminator = "ignores" }, screen = "DP-1", keyboard_focus_mode = "never" } })
	eq(win.is_waiting_for_screen, true)
	eq(comp:find("xdg_wm_base", 2), nil, "no toplevel without the screen")
	local output = comp:id("wl_output")
	comp:event(output, 4, wire.string("DP-1")) comp:event(output, 2)
	win:poll(0)
	eq(win.is_waiting_for_screen, false)
	return comp, win, output
end

function T.a_tag_pins_a_window_before_it_is_shown()
	local comp = open_pinned_by_tag()
	local tag = assert(comp:find("xdg_toplevel_tag_manager_v1", 1), "set_toplevel_tag")
	eq(wire.read_u32(tag.payload, 0), comp:id("xdg_toplevel"))
	assert(wire.read_string(tag.payload, 4):find('"width":70,"height":30', 1, true), "its size")
	local tagged_at, committed_at
	for i, r in ipairs(comp.requests) do
		if r == tag then tagged_at = i elseif r.interface == "wl_surface" and r.opcode == 6 then committed_at = committed_at or i end
	end
	assert(tagged_at < committed_at, "the tag is there at the first commit")
end

function T.a_window_without_its_screen_opens_no_popup()
	local comp, win = open_pinned_by_tag()
	draw(win)
	for _, global in ipairs(comp.globals) do if global.interface == "wl_output" then comp:remove_global(global.name) end end
	win:poll(0)
	eq(win.is_waiting_for_screen, true)
	local popup, why = win:open_popup({ anchor_rect = { x = 1, y = 1, width = 5, height = 5 }, device_width = 20, device_height = 20, anchor = "bottom",
		gravity = "bottom" })
	eq(popup, nil) assert(why)
	eq(comp:find("xdg_surface", 2), nil, "no get_popup for a parent that is gone")
end

function T.the_connection_ending_closes_the_window()
	local comp = compositor.new()
	local win = comp:open()
	win:poll(0)
	comp:event(1, 0, u32(1) .. u32(3) .. wire.string("bad"))
	assert(pick(win:poll(-1), "close"))
	eq(win.disconnect_reason, "Wayland error 3: bad")
	eq(win:can_draw_frame(), false)
end

return T
