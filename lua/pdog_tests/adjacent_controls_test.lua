-- The controls beside a window (ui.adjacent_controls) while the window moves, on a compositor that places popups as Hyprland 0.57.2 does
-- (CPopup::reposition and CXDGPositionerRules::getPosition): it fits them to the monitor with the window's top left corner, less 4 pixels at
-- each side, where the window is at that moment of its animation, only when it's asked to, and never tells of a move.
local adjacent_controls = require("ui.adjacent_controls")
local attached_popup = require("ui.attached_popup")
local change_tracking = require("object_store.change_tracking")
local persistent_state = require("ui.persistent_state")
local placed = require("window.saved_position")
local user_preferences = require("ui.user_preferences")
local wire = require("wayland.wire_format")
local support = ...

local compositor = support.compositor
local eq, read_i32, u32 = support.eq, wire.read_i32, wire.u32

local T = {}

local PADDING_PX, GAP_PX = 4, 5
local WIDTH, HEIGHT = 400, 300

local function monitor(name, x, y, w, h)
	return { name = name, monitor_description = "", x = x, y = y, width = w, height = h, work_area = { x = x, y = y, width = w, height = h }, is_active = false }
end
local MONITORS = { monitor("a", 0, 0, 1200, 900), monitor("b", 1200, 0, 1200, 900), monitor("c", 2400, 0, 1200, 900) }

local ANCHORS = { top_left = { "top_left", "top_right" }, bottom = { "bottom", "bottom" }, bottom_left = { "bottom_left", "bottom_right" }, top_right = { "top_right", "bottom_right" } }

-- The placements of pdog/desktop_presentation.lua, without those of its other rows.
local function compute_popup_placement(request, parent_window_anchor_rect_height)
	local control, before, inner, no_room, past = request.control, request.previous_box, request.inner_row_box, request.has_no_room_beyond_inner_row, request.previous_lines_box
	local anchor, gravity, dx, dy = ANCHORS[control.placement][1], ANCHORS[control.placement][2], 0, 0
	local anchor_rect_height = parent_window_anchor_rect_height or HEIGHT
	if past then
		if ((gravity:find("top") ~= nil) ~= (inner ~= nil and no_room)) ~= request.is_on_other_side then gravity, dy = gravity:gsub("bottom", "top"), past.y - GAP_PX
		else gravity, dy = gravity:gsub("top", "bottom"), past.y + past.height + GAP_PX end
		if anchor:find("bottom") then dy = dy - HEIGHT end
	elseif before then
		if inner and no_room then gravity = gravity:gsub("bottom", "top") end
		dx = before.x + before.width + GAP_PX
		dy = (gravity:find("top") and before.y + before.height or before.y) - (anchor:find("top") and 0 or HEIGHT)
	elseif inner then
		if no_room or inner.y + inner.height <= HEIGHT + 1 then gravity, dy = gravity:gsub("bottom", "top"), inner.y - HEIGHT - GAP_PX
		else dy = inner.y + inner.height - HEIGHT + GAP_PX end
	elseif control.placement == "top_right" then dx = GAP_PX
	else dy = gravity:find("top") and -GAP_PX or GAP_PX end
	return { anchor_rect = { x = 0, y = 0, width = WIDTH, height = anchor_rect_height }, anchor = anchor, gravity = gravity, offset_x = dx, offset_y = dy, constraint_adjustments = { "slide_x", "slide_y" }, can_span_monitors = true }
end

local function draw_box(list, w, h) list:fill(0, 0, w, h, 0xff336699) end

-- options: does_tell_positions: whether the desktop says where the window is. answer_ms: how long that takes.
local function create_desktop(x, y, options)
	local desk = { x = x, y = y, goal_x = x, goal_y = y, monitors = MONITORS, questions = 0, answers = {}, repeat_click_popup_request_count = 0 }
	local comp = compositor.new({ globals = { wl_seat = 8, xdg_wm_base = 7 }, fit_popup = function(popup)
		local p = popup.placed
		local w, h, rx, ry, rw, rh = read_i32(p[1], 0), read_i32(p[1], 4), read_i32(p[2], 0), read_i32(p[2], 4), read_i32(p[2], 8), read_i32(p[2], 12)
		local anchor, gravity, adjustments = read_i32(p[3], 0), read_i32(p[4], 0), read_i32(p[5], 0)
		local LEFT, RIGHT, TOP, BOTTOM = { [3] = true, [5] = true, [6] = true }, { [4] = true, [7] = true, [8] = true }, { [1] = true, [5] = true, [7] = true }, { [2] = true, [6] = true, [8] = true }
		local left = desk.x + (LEFT[anchor] and rx or RIGHT[anchor] and rx + rw or rx + rw / 2) - (LEFT[gravity] and w or RIGHT[gravity] and 0 or w / 2) + read_i32(p[6], 0)
		local top = desk.y + (TOP[anchor] and ry or BOTTOM[anchor] and ry + rh or ry + rh / 2) - (TOP[gravity] and h or BOTTOM[gravity] and 0 or h / 2) + read_i32(p[6], 4)
		local best, least = nil, math.huge
		for _, m in ipairs(desk.monitors) do
			local away = math.max(m.x - desk.x, desk.x - m.x - m.width + 1, 0) + math.max(m.y - desk.y, desk.y - m.y - m.height + 1, 0)
			if away < least then best, least = m.work_area, away end
		end
		if adjustments % 2 == 1 then left = math.max(best.x + PADDING_PX, math.min(left, best.x + best.width - PADDING_PX - w)) end
		if math.floor(adjustments / 2) % 2 == 1 then top = math.max(best.y + PADDING_PX, math.min(top, best.y + best.height - PADDING_PX - h)) end
		return math.floor(left - desk.x), math.floor(top - desk.y)
	end })
	local win = comp:open({ width = WIDTH, height = HEIGHT })
	comp:event(comp:id("wl_seat"), 0, u32(3))
	compositor.draw(win)
	win:poll(0)
	-- Hyprland tells where the window will be, not where it is.
	local positioner = { read_covered_work_areas = function(told)
		desk.questions = desk.questions + 1
		local areas = placed.list_covered_work_areas({ x = desk.goal_x, y = desk.goal_y, width = WIDTH, height = HEIGHT }, desk.monitors, nil)
		desk.answers[#desk.answers + 1] = { at = comp.now + (options.answer_ms or 3), told = function() told(#areas > 0 and areas or nil) end }
	end, pass_pointer_through = function() return { step = function() end, stop = function() end } end }
	win.system.can_attach_popups = function() return false end
	if options.does_tell_positions then win.hyprland_window, win.window_positioner = positioner, positioner end

	local size = { copy = { 24, 24 }, save = { 60, 24 }, name = { 110, 40 }, items = { 0, 24 }, edit = { 60, 24 }, sort = { 90, 24 }, handle = { 20, 30 } }
	local control_change_log = change_tracking.create_change_log()
	local function press_edit_button()
		desk.is_edit_button_replaced = desk.does_press_replace_edit_button
		control_change_log:record_change("edit")
	end
	local function control(key, placement)
		return { key = key, placement = placement, receives_raw_pointer_input = false, is_always_visible = true, create_content = function()
			local drawing = { discriminator = "drawing", width = key == "items" and WIDTH or size[key][1], height = size[key][2], draw = draw_box, draw_arguments = {} }
			control_change_log:record_read(key)
			if key == "edit" and desk.is_edit_button_replaced then drawing.key, drawing.control = "done_button", { role = "button", name = "Done editing", press = function() end }
			elseif key == "edit" then drawing.key, drawing.control = "edit_button", { role = "button", name = "Edit", press = press_edit_button } end
			return drawing
		end }
	end
	local controls = { control("items", "bottom"), control("edit", "top_left"), control("sort", "top_left"), control("handle", "top_right"),
		control("save", "bottom_left"), control("copy", "bottom_left"), control("name", "bottom_left") }
	local preferences = user_preferences.new(support.style().fonts, 1, false)
	local state, now_ms = persistent_state.new(nil), function() return comp.now end
	local function popup_options(one, placement, on_pointer_event, only_shown_element_path)
		return { window = win, copy_text = function() end, user_preferences = preferences, now_ms = now_ms, ui_state = state:get_scoped_state(one.key), create_content = one.create_content,
			placement = placement, set_cursor_shape = function() end, on_pointer_event = on_pointer_event, get_backdrop_effects = function() return {} end, only_shown_element_path = only_shown_element_path }
	end
	local function create_bars(released_adjacent_control_popups)
		return adjacent_controls.new({ gap_px = GAP_PX, list_controls = function() return controls end, now_ms = now_ms,
			compute_popup_placement = function(request)
				local placement = compute_popup_placement(request, desk.parent_window_anchor_rect_height)
				if desk.on_popup_placement_computed then desk.on_popup_placement_computed(request.control.key, placement) end
				return placement
			end,
			on_popup_placement_chosen = function(request, placement)
				if desk.on_popup_placement_chosen then desk.on_popup_placement_chosen(request.control.key, placement) end
			end,
			find_inner_row = function() return nil end, has_open_popup = function() return false end, on_pointer_event = function() end,
			find_adjacent_control_line_width_limit_px = function() return desk.adjacent_control_line_width_limit_px end,
			open_popup = function(one, placement, on_pointer_event, only_shown_element_path)
				if only_shown_element_path then desk.repeat_click_popup_request_count = desk.repeat_click_popup_request_count + 1 end
				return attached_popup.open(popup_options(one, placement, on_pointer_event, only_shown_element_path))
			end,
			released_adjacent_control_popups = released_adjacent_control_popups,
			replace_popup_content = function(one, popup, on_pointer_event, only_shown_element_path) return attached_popup.replace_popup_content(popup, popup_options(one, popup.placement, on_pointer_event, only_shown_element_path)) end })
	end
	desk.bars = create_bars(nil)
	-- As when other content takes the place of the window's.
	function desk.replace_parent_window_content() desk.bars = create_bars(desk.bars:release_popups_for_replacement_window_content()) end
	-- on_step(): called every 10 ms.
	function desk.run(ms, on_step)
		for _ = 1, ms / 10 do
			comp.now = comp.now + 10
			if on_step then on_step() end
			for i = #desk.answers, 1, -1 do
				if comp.now >= desk.answers[i].at then table.remove(desk.answers, i).told() end
			end
			for _ = 1, 3 do
				for _, event in ipairs(win:poll(0)) do desk.bars:handle_event(event) end
				desk.bars:show_popups()
			end
			comp:frame()
		end
	end
	function desk.move(to_x, to_y, duration_ms)
		local from_x, from_y, start_ms = desk.x, desk.y, comp.now
		desk.goal_x, desk.goal_y = to_x, to_y
		desk.run(math.max(10, duration_ms), function()
			local part = duration_ms == 0 and 1 or math.min(1, (comp.now - start_ms) / duration_ms)
			desk.x, desk.y = from_x + (to_x - from_x) * part, from_y + (to_y - from_y) * part
		end)
		desk.x, desk.y = to_x, to_y
	end
	function desk.describe()
		local out = {}
		for i, one in ipairs(controls) do
			local popup = desk.bars:find_attached_popup(one.key)
			local box = popup and popup:get_box()
			out[i] = one.key .. (box and (" %d %d"):format(box.x, box.y) or " -")
		end
		return table.concat(out, ", ")
	end
	desk.comp, desk.win = comp, win
	-- The popups that the compositor has, by control key.
	function desk.map_control_keys_to_compositor_popups()
		local popups_by_control_key = {}
		for _, one in ipairs(controls) do
			local popup = desk.bars:find_attached_popup(one.key)
			popups_by_control_key[one.key] = popup and popup.popup
		end
		return popups_by_control_key
	end
	return desk
end

local HOME_X, HOME_Y = 400, 300
local BY_EDGES = { { 400, 598 }, { 400, 580 }, { 400, 650 }, { 795, 300 }, { 795, 598 }, { 3, 598 }, { 1000, 598 }, { 1000, 300 }, { 400, 2 }, { 1990, 2 }, { 2300, 590 }, { 3195, 598 }, { 3300, 700 } }

local function check_return(options, durations)
	local desk = create_desktop(HOME_X, HOME_Y, options)
	desk.run(2000)
	local at_home = desk.describe()
	assert(not at_home:find("-", 1, true) or not at_home:find(" %-,"), at_home)
	for _, to in ipairs(BY_EDGES) do
		for _, duration_ms in ipairs(durations) do
			desk.move(to[1], to[2], duration_ms)
			desk.run(1500)
			desk.move(HOME_X, HOME_Y, duration_ms)
			desk.run(1500)
			eq(desk.describe(), at_home, ("back from %d, %d in %d ms"):format(to[1], to[2], duration_ms))
		end
	end
end

-- They're opened at an edge, and then the window moves to where there is space.
local function check_first_move(options, edges, durations)
	local fresh = create_desktop(HOME_X, HOME_Y, options)
	fresh.run(2000)
	for _, from in ipairs(edges) do
		for _, duration_ms in ipairs(durations) do
			local desk = create_desktop(from[1], from[2], options)
			desk.run(2000)
			desk.move(HOME_X, HOME_Y, duration_ms)
			desk.run(1500)
			eq(desk.describe(), fresh.describe(), ("from %d, %d in %d ms"):format(from[1], from[2], duration_ms))
		end
	end
end

function T.controls_opened_at_an_edge_leave_it()
	check_first_move({ does_tell_positions = true }, BY_EDGES, { 0, 400, 1100 })
end

function T.controls_opened_at_the_bottom_leave_it_where_only_the_desktop_knows_positions()
	check_first_move({}, { { 400, 598 }, { 400, 580 }, { 400, 650 } }, { 0, 400 })
end

function T.any_moves()
	local seed = 1
	local function random(n)
		seed = (seed * 1103515245 + 12345) % 2 ^ 31
		return math.floor(seed / 2 ^ 31 * n)
	end
	local fresh = create_desktop(HOME_X, HOME_Y, { does_tell_positions = true })
	fresh.run(2000)
	local desk = create_desktop(HOME_X, HOME_Y, { does_tell_positions = true, answer_ms = 30 })
	for i = 1, 60 do
		local trail = {}
		for step = 1, 1 + random(4) do
			local x, y, duration_ms = random(3600) - 100, random(800) - 50, random(3) * 350
			trail[step] = ("%d %d %d"):format(x, y, duration_ms)
			desk.move(x, y, duration_ms)
			desk.run(random(3) * 600)
		end
		desk.move(HOME_X, HOME_Y, random(2) * 700)
		desk.run(1500)
		eq(desk.describe(), fresh.describe(), i .. ": " .. table.concat(trail, ", "))
	end
end

function T.controls_return_when_there_is_space()
	check_return({ does_tell_positions = true }, { 0, 400, 1100 })
end

function T.controls_return_when_the_answers_are_late()
	check_return({ does_tell_positions = true, answer_ms = 700 }, { 0, 400 })
end

function T.controls_return_from_the_bottom_where_only_the_desktop_knows_positions()
	local saved = BY_EDGES
	BY_EDGES = { { 400, 598 }, { 400, 580 }, { 400, 650 } }
	check_return({}, { 0, 400 })
	BY_EDGES = saved
end

function T.a_lost_answer_is_not_waited_for()
	local desk = create_desktop(HOME_X, 598, { does_tell_positions = true })
	desk.run(2000)
	desk.move(HOME_X, HOME_Y, 0)
	desk.answers = {}
	desk.run(3000)
	local fresh = create_desktop(HOME_X, HOME_Y, { does_tell_positions = true })
	fresh.run(2000)
	eq(desk.describe(), fresh.describe())
end

function T.a_panel_or_monitor_appears()
	local desk = create_desktop(HOME_X, 560, { does_tell_positions = true })
	desk.monitors = { monitor("a", 0, 0, 1200, 1400) }
	desk.run(2000)
	local with_space = desk.describe()
	desk.monitors = { monitor("a", 0, 0, 1200, 1400) }
	desk.monitors[1].work_area = { x = 0, y = 0, width = 1200, height = 870 }
	desk.run(1500)
	assert(desk.describe() ~= with_space, "they avoid it")
	desk.monitors = { monitor("a", 0, 0, 1200, 1400) }
	desk.run(1500)
	eq(desk.describe(), with_space)
end

function T.controls_whose_anchor_point_stays_are_kept_when_the_window_changes_size()
	local desk = create_desktop(HOME_X, HOME_Y, { does_tell_positions = true })
	desk.run(2000)
	local before = desk.map_control_keys_to_compositor_popups()
	desk.parent_window_anchor_rect_height = HEIGHT + 50
	desk.bars:notify_parent_window_size_changed()
	desk.run(2000)
	local after = desk.map_control_keys_to_compositor_popups()
	assert(before.edit and before.copy, desk.describe())
	eq(after.edit, before.edit, "anchored to the top left corner")
	assert(after.copy and after.copy ~= before.copy, "anchored to the bottom, which moved")
end

function T.replacement_window_content_is_shown_in_the_popups_that_are_open()
	local desk = create_desktop(HOME_X, HOME_Y, { does_tell_positions = true })
	desk.run(2000)
	local before, described = desk.map_control_keys_to_compositor_popups(), desk.describe()
	desk.replace_parent_window_content()
	desk.run(2000)
	eq(desk.describe(), described)
	for key, popup in pairs(before) do eq(desk.map_control_keys_to_compositor_popups()[key], popup, key) end
end

function T.a_control_beyond_the_line_width_limit_starts_a_line()
	local desk = create_desktop(HOME_X, HOME_Y, { does_tell_positions = true })
	desk.run(2000)
	local function box_of(key) return desk.bars:find_attached_popup(key):get_box() end
	eq(box_of("sort").y, box_of("edit").y, "in one line")
	-- Room for "edit", which is 60 wide, and not for "sort" beside it.
	desk.adjacent_control_line_width_limit_px = 100
	desk.run(2000)
	assert(box_of("sort").y < box_of("edit").y, desk.describe())
	eq(box_of("sort").x, box_of("edit").x)
	desk.adjacent_control_line_width_limit_px = nil
	desk.run(2000)
	eq(box_of("sort").y, box_of("edit").y, "in one line again")
end

local function click_edit_button(desk)
	local pointer = desk.comp:id("wl_pointer")
	-- The pointer is put on one popup after the other, until it's on the one of "edit".
	for _, compositor_popup in ipairs(desk.comp.popups) do
		desk.comp:event(pointer, 0, u32(9) .. u32(compositor_popup.surface) .. u32(10 * 256) .. u32(10 * 256))
		desk.comp:event(pointer, 5)
		desk.run(10)
		if desk.bars.hovered_control_key == "edit" then break end
		desk.comp:event(pointer, 1, u32(9) .. u32(compositor_popup.surface))
		desk.comp:event(pointer, 5)
		desk.run(10)
	end
	eq(desk.bars.hovered_control_key, "edit")
	desk.comp:event(pointer, 3, u32(10) .. u32(0) .. u32(0x110) .. u32(1))
	desk.comp:event(pointer, 3, u32(11) .. u32(0) .. u32(0x110) .. u32(0))
	desk.comp:event(pointer, 5)
	desk.run(100)
end

function T.a_clicked_button_that_was_replaced_is_not_shown_by_itself()
	local desk = create_desktop(HOME_X, HOME_Y, { does_tell_positions = true })
	desk.does_press_replace_edit_button = true
	desk.bars:set_pointer_over_content(true)
	desk.run(2000)
	click_edit_button(desk)
	eq(desk.is_edit_button_replaced, true)
	desk.run(500, function() desk.comp:release() end)
	eq(desk.bars:find_attached_popup("edit"):find_element_box_in_window("/near/edit_button"), nil)
	eq(desk.repeat_click_popup_request_count, 0)
	eq(desk.bars:find_control_key_with_repeat_click_popup(), nil)
end

function T.the_clicked_button_stays_under_the_pointer_when_the_parent_window_moves()
	local desk = create_desktop(HOME_X, HOME_Y, { does_tell_positions = true })
	desk.bars:set_pointer_over_content(true)
	desk.run(2000)
	local button_box = desk.bars:find_attached_popup("edit"):get_box()
	click_edit_button(desk)
	eq(desk.bars:find_control_key_with_repeat_click_popup(), nil, "the window hasn't moved")
	local popup_count_before_move = #desk.comp.popups
	desk.bars:notify_parent_window_origin_moved(-32, -16)
	eq(desk.bars:find_control_key_with_repeat_click_popup(), "edit")
	desk.bars:notify_parent_window_size_changed()
	desk.run(100)
	eq(#desk.comp.popups, popup_count_before_move + 1)
	eq(desk.bars:find_control_key_with_repeat_click_popup(), "edit")
	desk.bars:notify_pointer_position_in_parent_window(button_box.x + 32 + 10, button_box.y + 16 + 10)
	eq(desk.bars:find_control_key_with_repeat_click_popup(), "edit", "still over where the button was")
	desk.bars:notify_pointer_position_in_parent_window(button_box.x + 32 + button_box.width + 1, button_box.y + 16 + 10)
	eq(desk.bars:find_control_key_with_repeat_click_popup(), nil)
	desk.run(100)
	eq(#desk.comp.popups, popup_count_before_move)
end

function T.the_chosen_placements_stay_the_same_while_nothing_moves()
	local desk = create_desktop(1200 - WIDTH / 2, 900 - HEIGHT - 10, { does_tell_positions = true })
	desk.run(1000)
	local computed, chosen, distinct_chosen_count, distinct_computed_count = {}, {}, 0, 0
	local function describe(key, placement) return ("%s %s %g %g"):format(key, placement.gravity, placement.offset_x, placement.offset_y) end
	function desk.on_popup_placement_computed(key, placement)
		local description = describe(key, placement)
		if not computed[description] then computed[description], distinct_computed_count = true, distinct_computed_count + 1 end
	end
	function desk.on_popup_placement_chosen(key, placement)
		local description = describe(key, placement)
		if not chosen[description] then chosen[description], distinct_chosen_count = true, distinct_chosen_count + 1 end
	end
	desk.run(500)
	local control_count = 0
	for _ in pairs(desk.bars.popups_by_key) do control_count = control_count + 1 end
	eq(distinct_chosen_count, control_count)
	-- Otherwise no other placement was tried out here, and this tests nothing.
	eq(distinct_computed_count > control_count, true)
end

function T.the_controls_of_two_windows_do_not_wake_each_other_forever()
	local clock_ms, listing_count = 1000, 0
	local function create_bars_without_controls()
		return adjacent_controls.new({ gap_px = GAP_PX, list_controls = function()
			listing_count = listing_count + 1
			return {}
		end, now_ms = function() return clock_ms end, compute_popup_placement = function() error("there is no control") end, on_popup_placement_chosen = function() end,
			find_inner_row = function() return nil end, has_open_popup = function() return false end, on_pointer_event = function() end,
			find_adjacent_control_line_width_limit_px = function() return nil end, open_popup = function() return nil end, released_adjacent_control_popups = nil,
			replace_popup_content = function() return nil end })
	end
	local first_bars, second_bars = create_bars_without_controls(), create_bars_without_controls()
	first_bars:show_popups()
	-- So that they are refreshed at different times.
	clock_ms = clock_ms + 2
	second_bars:show_popups()
	-- As the main loop does it: each pass is for all windows, and it waits for the earliest of them.
	local pass_count = 0
	while pass_count < 100 do
		first_bars:show_popups()
		second_bars:show_popups()
		pass_count = pass_count + 1
		local first_ms, second_ms = first_bars:get_ms_until_next_event(), second_bars:get_ms_until_next_event()
		if not first_ms and not second_ms then break end
		clock_ms = clock_ms + math.ceil(math.min(first_ms or math.huge, second_ms or math.huge))
	end
	assert(pass_count <= 3, pass_count .. " passes")
	-- Each was listed again after the last time that something could have changed.
	eq(listing_count, 4)
end

function T.little_is_asked_while_nothing_moves()
	local desk = create_desktop(HOME_X, HOME_Y, { does_tell_positions = true })
	desk.run(3000)
	local questions, requests = desk.questions, #desk.comp.requests
	desk.run(10000)
	assert(desk.questions - questions <= 10, desk.questions - questions .. " questions in 10 s")
	assert(#desk.comp.requests - requests <= 10 * 7 * 12, #desk.comp.requests - requests .. " requests in 10 s")
end

return T
