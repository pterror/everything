-- Popups (window.popup), on the compositor of lua/pdog_tests/compositor.lua, which
-- refuses what the text of xdg-shell calls an error.
local list = require("draw.display_list")
local placed = require("window.saved_position")
local support = ...
local wire = require("wayland.wire_format")

local compositor = support.compositor
local eq, draw, pick = support.eq, compositor.draw, compositor.pick
local u32, read_u32, read_i32 = wire.u32, wire.read_u32, wire.read_i32

local fixed = compositor.encode_wayland_fixed_point_number

local T = {}

local function below(o)
	o = o or {}
	return { anchor_rect = o.anchor_rect or { x = 10, y = 5, width = 30, height = 20 }, device_width = o.width or 60, device_height = o.height or 200, anchor = "bottom_left",
		gravity = "bottom_right", constraint_adjustments = { "flip_y", "slide_x", "resize_y" }, has_grab = o.has_grab, offset_x = o.offset_x, offset_y = o.offset_y }
end

-- A window that is shown, with a pointer whose left button was pressed on it.
local function shown(globals, opts)
	globals = globals or {}
	globals.wl_seat = 8
	globals.xdg_wm_base = globals.xdg_wm_base or 7
	local comp = compositor.new({ globals = globals })
	local win = comp:open(opts)
	comp:event(comp:id("wl_seat"), 0, u32(3))
	draw(win)
	win:poll(0)
	comp:event(comp:id("wl_pointer"), 0, u32(7) .. u32(comp.surface) .. fixed(12) .. fixed(8))
	comp:event(comp:id("wl_pointer"), 3, u32(42) .. u32(0) .. u32(0x110) .. u32(1))
	win:poll(0)
	return comp, win
end

local function ints(payload)
	local out = {}
	for o = 0, #payload - 4, 4 do out[#out + 1] = read_i32(payload, o) end
	return table.concat(out, " ")
end

local function types(events)
	local out = {}
	for i, e in ipairs(events) do out[i] = e.discriminator end
	return table.concat(out, " ")
end

function T.opens_where_the_compositor_puts_it()
	local comp, win = shown()
	local popup = assert(win:open_popup(below({ has_grab = true, offset_x = 2, offset_y = -3 })))
	eq(popup:can_draw_frame(), false)
	local p = comp.popups[1]
	eq(ints(p.placed[1]), "60 200") eq(ints(p.placed[2]), "10 5 30 20")
	eq(ints(p.placed[3]), "6") eq(ints(p.placed[4]), "8") eq(ints(p.placed[5]), "41") eq(ints(p.placed[6]), "2 -3")
	assert(p.placed[7], "set_reactive")
	eq(p.serial, 42, "the press's serial")
	local e = pick(win:poll(-1), "resize")
	eq(e.popup, popup) eq(e.device_width, 60) eq(e.device_height, 200)
	eq(popup:can_draw_frame(), true)
	local l = list.new()
	l:fill(0, 0, 60, 200, 0xff123456)
	popup:present_frame(l, { { 0, 0, 60, 200 } })
	eq(p.shown:get(5) % 2 ^ 32, 0xff123456)
	assert(p.shown ~= comp:shown(), "a picture of its own")
	eq(popup:can_draw_frame(), false) eq(win:can_draw_frame(), false)
	comp:frame()
	local events = win:poll(-1)
	eq(types(events), "frame frame") eq(events[1].popup, nil) eq(events[2].popup, popup)
	eq(win.device_width, 100, "the window's own size")
end

function T.the_compositor_moves_and_shrinks_it()
	local comp, win = shown()
	local popup = win:open_popup(below())
	win:poll(-1)
	draw(popup)
	comp:frame()
	win:poll(-1)
	local p = comp.popups[1]
	local commits = p.commits
	comp:place(p, -20, 25, 60, 200)
	eq(types(win:poll(0)), "", "nothing to draw anew")
	eq(p.commits, commits + 1, "or the new place would never take effect")
	local x, y = popup:get_position()
	eq(x, -20) eq(y, 25)
	comp:place(p, -20, 25, 60, 90)
	eq(pick(win:poll(-1), "resize").device_height, 90)
	eq(popup.device_height, 90)
end

function T.a_margin_for_a_shadow()
	local comp, win = shown()
	eq(read_u32(comp:find("wl_shm_pool", 0).payload, 20), 1, "the window is opaque")
	local place = below({ has_grab = true })
	place.margin = { top = 4, right = 12, bottom = 20, left = 8 }
	local popup = win:open_popup(place)
	local p = comp.popups[1]
	eq(ints(p.placed[1]), "60 200", "placed without it") eq(ints(p.placed[2]), "10 5 30 20")
	eq(pick(win:poll(-1), "resize").device_width, 80)
	eq(popup.device_width, 80) eq(popup.device_height, 224) eq(popup.margin.left, 8) eq(popup.margin.bottom, 20)
	popup:present_frame(list.new(), { { 0, 0, 80, 224 } })
	eq(p.shown:get(0), 0, "nothing of it is there yet")
	eq(read_u32(comp:find("wl_shm_pool", 0).payload, 20), 0, "ARGB8888")
	eq(ints(comp:find("xdg_surface", 3).payload), "8 4 60 200") eq(ints(comp:find("wl_region", 1).payload), "8 4 60 200")
	assert(comp:find("wl_surface", 5))
	comp:frame()
	win:poll(-1)
	comp:place(p, 30, 40, 60, 200)
	win:poll(0)
	local x, y = popup:get_position()
	eq(x, 22) eq(y, 36)
	-- What belongs to it is counted from it without its margin.
	place = below({ has_grab = true, anchor_rect = { x = 18, y = 14, width = 30, height = 20 } })
	assert(popup:open_popup(place))
	eq(ints(comp.popups[2].placed[2]), "10 10 30 20")
end

function T.moving_it()
	local comp, win = shown()
	local popup = win:open_popup(below())
	win:poll(-1)
	eq(popup:move(below({ width = 70, height = 40 })), true, "once it is shown")
	eq(comp:find("xdg_popup", 2), nil)
	draw(popup)
	assert(comp:find("xdg_popup", 2))
	eq(pick(win:poll(-1), "resize").device_width, 70)
	eq(popup.device_height, 40)
	comp, win = shown({ xdg_wm_base = 2 })
	popup = win:open_popup(below())
	win:poll(-1)
	draw(popup)
	eq(comp.popups[1].placed[7], nil, "set_reactive")
	eq(popup:move(below()), false)
end

function T.what_it_belongs_to_is_cut_to_the_parent()
	local comp, win = shown()
	local function rect(x, y, w, h)
		local popup = win:open_popup(below({ anchor_rect = { x = x, y = y, width = w, height = h } }))
		local out = ints(comp.popups[1].placed[2])
		popup:close()
		return out
	end
	eq(rect(-10, 70, 30, 30), "0 70 20 10") eq(rect(5, 5, 0, 0), "5 5 1 1") eq(rect(200, -50, 10, 10), "99 0 1 1")
	eq(rect(1.5, 1.5, 2, 2), "1 1 3 3")
	-- The size that counts is the one that the compositor has seen.
	win:resize(300, 300)
	eq(rect(250, 250, 10, 10), "99 79 1 1")
end

function T.a_scale()
	local comp, win = shown({ wp_fractional_scale_manager_v1 = 1, wp_viewporter = 1 })
	comp:event(comp:id("wp_fractional_scale_v1"), 0, u32(150))
	win:poll(0)
	comp:frame() win:poll(0) draw(win)
	local popup = win:open_popup(below({ anchor_rect = { x = 25, y = 50, width = 10, height = 10 }, width = 101, height = 125 }))
	eq(popup.scale, 1.25, "the window's, until it has its own")
	eq(ints(comp.popups[1].placed[1]), "81 100", "as many as are needed") eq(ints(comp.popups[1].placed[2]), "20 40 8 8")
	eq(pick(win:poll(-1), "resize").device_width, 101)
	comp:place(comp.popups[1], 20, 48, 81, 100)
	win:poll(0)
	local x, y = popup:get_position()
	eq(x, 25) eq(y, 60)
	comp:event(comp:id("wp_fractional_scale_v1"), 0, u32(240))
	local events = win:poll(-1)
	eq(types(events), "scale resize") eq(events[1].popup, popup) eq(popup.device_width, 162)
	eq(win.scale, 1.25)
	-- 65 / (130 / 120) is a little above 60.
	popup:close()
	win:poll(0)
	comp:event(comp:id("wp_fractional_scale_v1"), 0, u32(130))
	win:poll(0)
	win:open_popup(below({ width = 65 }))
	eq(read_i32(comp.popups[1].placed[1], 0), 60)
end

-- Some compositors know its scale at once, others when it is shown.
function T.a_scale_before_the_size()
	local comp, win = shown({ wp_fractional_scale_manager_v1 = 1, wp_viewporter = 1 })
	local popup = win:open_popup(below())
	comp:event(comp:id("wp_fractional_scale_v1"), 0, u32(180))
	table.insert(comp.out, 1, table.remove(comp.out))
	local events = win:poll(-1)
	eq(types(events), "resize", "one event, with all that is known")
	eq(popup.scale, 1.5) eq(events[1].device_width, 90)
end

function T.a_popup_in_a_popup()
	local comp, win = shown()
	local menu = win:open_popup(below({ has_grab = true }))
	local sub, why = menu:open_popup(below({ has_grab = true }))
	eq(sub, nil) assert(why:find("isn't shown"), why)
	win:poll(-1)
	draw(menu)
	comp:place(comp.popups[1], 10, 25, 60, 200)
	win:poll(0)
	-- A place in the menu that lies outside of the window.
	sub = assert(menu:open_popup({ anchor_rect = { x = 0, y = 150, width = 60, height = 20 }, device_width = 50, device_height = 50, anchor = "top_right",
		gravity = "bottom_right", has_grab = true }))
	eq(ints(comp.popups[2].placed[2]), "0 150 60 20")
	win:poll(-1)
	comp:place(comp.popups[2], 60, 150, 50, 50)
	win:poll(0)
	draw(sub)
	local x, y = sub:get_position()
	eq(x, 70) eq(y, 175)
	assert(not pcall(win.open_popup, win, below({ has_grab = true })), "while another has the grab")
	-- Without a grab it may, and doesn't go with the menu.
	local tip = win:open_popup(below())
	menu:close()
	eq(menu.is_popup_closed, true) eq(sub.is_popup_closed, true) eq(tip.is_popup_closed, false)
	eq(#comp.popups, 1)
	eq(types(win:poll(0)), "resize", "of the last only")
	draw(tip)
	eq(select(2, pcall(tip.open_popup, tip, below({ has_grab = true }))), "a popup with a grab can't belong to one without")
	eq(sub:can_draw_frame(), false) eq(sub:move(below()), false) eq((sub:open_popup(below())), nil)
	sub:close()
	eq((win:open_popup(below({ has_grab = true }))).is_popup_closed, false, "the grab is free again")
end

function T.closed_from_outside()
	local comp, win = shown()
	local menu = win:open_popup(below({ has_grab = true }))
	win:poll(-1)
	draw(menu)
	local sub = menu:open_popup(below({ has_grab = true }))
	win:poll(-1)
	draw(sub)
	comp:event(comp.popups[1].id, 1)
	local events = win:poll(-1)
	eq(types(events), "popup_closed popup_closed") eq(events[1].popup, sub) eq(events[2].popup, menu)
	eq(#comp.popups, 0) eq(menu.is_popup_closed, true)
	comp:frame()
	eq(types(win:poll(-1)), "frame", "of the window only")
end

function T.a_grab_answers_a_press()
	local comp = compositor.new({ globals = { wl_seat = 8 } })
	local win = comp:open()
	local popup, why = win:open_popup(below())
	eq(popup, nil) assert(why:find("isn't shown"), why)
	draw(win)
	popup, why = win:open_popup(below({ has_grab = true }))
	eq(popup, nil) assert(why:find("no press"), why)
	assert(win:open_popup(below()))
	eq(select(2, pcall(win.open_popup, win, { anchor_rect = { x = 0, y = 0, width = 1, height = 1 }, device_width = 1, device_height = 1, anchor = "north",
		gravity = "top" })), "a popup has no anchor north")
end

function T.the_pointer_says_what_it_is_on()
	local comp, win = shown()
	local pointer = comp:id("wl_pointer")
	comp:event(pointer, 3, u32(43) .. u32(0) .. u32(0x110) .. u32(0))
	local popup = win:open_popup(below({ has_grab = true }))
	eq(comp.popups[1].serial, 42, "the press, not the release")
	win:poll(-1)
	draw(popup)
	local surface = comp.popups[1].surface
	comp:event(pointer, 1, u32(8) .. u32(comp.surface))
	comp:event(pointer, 0, u32(9) .. u32(surface) .. fixed(3) .. fixed(150))
	comp:event(pointer, 3, u32(44) .. u32(0) .. u32(0x110) .. u32(1))
	comp:event(pointer, 4, u32(0) .. u32(0) .. fixed(10))
	comp:event(pointer, 5)
	local events = win:poll(-1)
	eq(types(events), "pointer_leave pointer_move pointer_button scroll")
	eq(events[1].popup, nil)
	for i = 2, 4 do eq(events[i].popup, popup) end
	eq(events[3].y, 150)
	popup:close()
	-- What was on its way to it.
	comp:event(pointer, 2, u32(0) .. fixed(1) .. fixed(1))
	comp:event(pointer, 3, u32(45) .. u32(0) .. u32(0x110) .. u32(0))
	comp:event(pointer, 1, u32(10) .. u32(0))
	eq(types(win:poll(0)), "")
	comp:event(pointer, 0, u32(11) .. u32(comp.surface) .. fixed(1) .. fixed(2))
	eq(pick(win:poll(-1), "pointer_move").y, 2)
end

-- Mutter gives the keyboard to the popup, wlroots leaves it where it is.
function T.the_window_keeps_the_focus()
	local comp, win = shown()
	local kb = comp:id("wl_keyboard")
	comp:event(kb, 1, u32(3) .. u32(comp.surface) .. u32(0))
	eq(pick(win:poll(-1), "focus").is_window_focused, true)
	comp:event(kb, 3, u32(50) .. u32(0) .. u32(30) .. u32(1))
	comp:event(kb, 3, u32(51) .. u32(0) .. u32(30) .. u32(0))
	win:poll(0)
	local popup = win:open_popup(below({ has_grab = true }))
	eq(comp.popups[1].serial, 51, "the last of a key")
	win:poll(-1)
	draw(popup)
	comp:event(kb, 2, u32(4) .. u32(comp.surface))
	comp:event(kb, 1, u32(5) .. u32(comp.popups[1].surface) .. u32(0))
	eq(types(win:poll(0)), "")
	comp:event(kb, 2, u32(6) .. u32(comp.popups[1].surface))
	eq(pick(win:poll(-1), "focus").is_window_focused, false, "the window and its popups lost it")
end

local function open_popup_with_focused_text_field(comp, win)
	local popup = win:open_popup(below({ has_grab = true }))
	win:poll(-1)
	draw(popup)
	comp:place(comp.popups[1], 10, 25, 60, 200)
	win:poll(0)
	win:set_focused_text_field({ text = "a", cursor_byte = 1, anchor_byte = 1, caret_rect = { x = 3, y = 40, width = 1, height = 12 }, popup = popup })
	return popup
end

function T.a_field_in_a_popup()
	local comp, win = shown({ zwp_text_input_manager_v3 = 1 })
	local popup = open_popup_with_focused_text_field(comp, win)
	local id = comp:id("zwp_text_input_v3")
	local function rect() return ints(comp:find("zwp_text_input_v3", 6).payload) end
	comp:event(id, 0, u32(comp.surface))
	win:poll(0)
	eq(rect(), "13 65 1 12", "in the window, which has the keyboard")
	comp:event(id, 1, u32(comp.surface))
	comp:event(id, 0, u32(comp.popups[1].surface))
	win:poll(0)
	eq(rect(), "3 40 1 12", "in the popup")
end

function T.an_input_method_of_its_own()
	local states = {}
	local comp, win = shown(nil, { create_input_method = function()
		return { set_window_focused = function() end, close = function() end, get_answer_deadline_ms = function() end, expire_unanswered_keys = function() end,
			set_text_input_state = function(_, state) states[#states + 1] = state or false end }
	end })
	local popup = open_popup_with_focused_text_field(comp, win)
	eq(states[#states].caret_rect.y, 65)
	comp:event(comp:id("wl_keyboard"), 1, u32(5) .. u32(comp.popups[1].surface) .. u32(0))
	win:poll(0)
	eq(states[#states].caret_rect.x, 3) eq(states[#states].caret_rect.y, 40)
end

-- The window is 100 x 80. Returns what the compositor is asked for: the adjustments, and the offset from the window's corner.
local function place_on(work_areas, placement)
	local comp, win = shown()
	win.popups:set_surroundings({ work_areas = work_areas, is_attaching = false })
	assert(win:open_popup(placement))
	local p = comp.popups[1]
	return ints(p.placed[5]) .. ": " .. ints(p.placed[6])
end

local function above(o)
	return { anchor_rect = { x = 0, y = 0, width = 100, height = 80 }, device_width = o.width, device_height = 20, offset_x = o.offset_x, offset_y = -5, reserved_right_device_width = o.reserved, anchor = "top_left", gravity = "top_right",
		constraint_adjustments = { "slide_x", "slide_y" }, can_span_monitors = not o.is_on_one }
end

function T.across_several_monitors()
	local left, right = { x = -200, y = -100, width = 250, height = 300 }, { x = 50, y = -100, width = 250, height = 300 }
	eq(place_on({ left }, above({ width = 60 })), "0: -10 -25", "on a single monitor, it ends at its edge")
	eq(place_on({ left }, above({ width = 60, is_on_one = true })), "3: 0 -5", "the compositor fits a menu there")
	eq(place_on({ left, right }, above({ width = 60 })), "0: 0 -25", "across the border")
	eq(place_on({ left, right }, above({ width = 60, offset_x = 270 })), "0: 240 -25", "it stops at the outer edge")
	eq(place_on({ left, right }, above({ width = 200, offset_x = 150, reserved = 140 })), "0: 100 -25", "with the space that is reserved for what follows")
	eq(place_on({ left, right }, above({ width = 60, is_on_one = true })), "0: -10 -25", "a menu stays on the monitor of its anchor")
	eq(place_on({ left, right }, above({ width = 60, offset_x = 55, is_on_one = true })), "0: 55 -25")
	-- What the compositor would have done itself, on the right monitor.
	local menu = { anchor_rect = { x = 60, y = 10, width = 1, height = 1 }, device_width = 50, device_height = 30, anchor = "top_left", gravity = "bottom_left", constraint_adjustments = { "flip_x", "slide_x" }, has_grab = true }
	eq(place_on({ left, right }, menu), "0: 61 10", "it flips at the border")
end

function T.monitors_with_a_gap_or_a_step()
	local left = { x = -200, y = -100, width = 250, height = 300 }
	local beyond_gap = { x = 80, y = -100, width = 250, height = 300 }
	eq(place_on({ left, beyond_gap }, above({ width = 40, offset_x = 30 })), "0: 80 -25", "a row goes on beyond the gap")
	eq(place_on({ left, beyond_gap }, above({ width = 40, offset_x = 300 })), "0: 290 -25")
	-- The left one ends just above the window, the right one is higher.
	left.y = -10
	eq(place_on({ left, { x = 50, y = -100, width = 250, height = 300 } }, above({ width = 60 })), "0: 0 -10", "the lower edge counts for what lies on both")
	eq(place_on({ left, { x = 50, y = -100, width = 250, height = 300 } }, above({ width = 40, offset_x = 60 })), "0: 60 -25", "and not for what lies on the higher one")
	-- One above the other, and the lower one is narrower.
	local upper, lower = { x = -50, y = -200, width = 400, height = 240 }, { x = -50, y = 40, width = 100, height = 300 }
	eq(place_on({ upper, lower }, above({ width = 60, offset_x = 40 })), "0: 40 -25")
end

function T.moved_across_a_border()
	local comp, win = shown()
	local one = { work_areas = { { x = -200, y = -100, width = 250, height = 300 } }, is_attaching = false }
	win.popups:set_surroundings(one)
	local popup = assert(win:open_popup(above({ width = 60 })))
	win:poll(-1)
	draw(popup)
	eq(ints(comp.popups[1].placed[5]) .. ": " .. ints(comp.popups[1].placed[6]), "0: -10 -25", "it ends at the border")
	eq((popup:predict_position(above({ width = 40 }))), 0) eq((popup:predict_position(above({ width = 40, is_on_one = true }))), nil)
	win.popups:set_surroundings({ work_areas = { one.work_areas[1], { x = 50, y = -100, width = 250, height = 300 } }, is_attaching = false })
	eq(ints(comp.popups[1].placed[5]) .. ": " .. ints(comp.popups[1].placed[6]), "0: 0 -25")
	eq(win:get_available_popup_size(true), 500) eq((win:get_available_popup_size(false)), nil)
	win.popups:set_surroundings(one)
	eq(ints(comp.popups[1].placed[5]) .. ": " .. ints(comp.popups[1].placed[6]), "0: -10 -25", "on one again")
	win.popups:set_surroundings(nil)
	eq(ints(comp.popups[1].placed[5]) .. ": " .. ints(comp.popups[1].placed[6]), "3: 0 -5", "the compositor fits it if the position isn't known")
end

function T.the_monitors_that_a_window_lies_on()
	local function screen(name, x, y, w, h) return { name = name, monitor_description = "", x = x, y = y, width = w, height = h, work_area = { x = x, y = y + 30, width = w, height = h - 30 }, is_active = false } end
	local screens = { screen("a", 0, 0, 1000, 800), screen("b", 1000, 0, 1000, 800), screen("c", 2000, 0, 1000, 800) }
	local function list(x, w, own)
		local out = {}
		for i, area in ipairs(placed.list_covered_work_areas({ x = x, y = 100, width = w, height = 100 }, screens, own)) do out[i] = area.x .. " " .. area.y end
		return table.concat(out, ", ")
	end
	eq(list(900, 100), "-900 -70", "it only touches the border") eq(list(900, 101), "-900 -70, 100 -70") eq(list(900, 1200), "-900 -70, 100 -70, 1100 -70")
	eq(list(5000, 100), "") eq(list(5000, 100, screens[3]), "-3000 -70", "the one that it's assigned to")
end

-- Ids, buffers and callbacks of what is closed are used again.
function T.opening_and_closing_leaves_nothing_behind()
	local comp, win = shown({ wp_fractional_scale_manager_v1 = 1, wp_viewporter = 1 })
	local function round(n)
		for i = 1, n do
			local popup = win:open_popup(below({ has_grab = true, width = 20 + i % 3 }))
			win:poll(-1)
			if i % 4 > 0 then draw(popup) end
			if i % 2 == 0 then comp:frame() end
			popup:close()
			win:poll(0)
		end
		return comp.last_id
	end
	local before = round(20)
	eq(round(300), before, "the highest id")
	local menu = win:open_popup(below())
	win:close()
	eq(menu.is_popup_closed, true)
end

return T
