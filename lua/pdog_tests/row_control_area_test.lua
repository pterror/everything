-- Rows of buttons that are arranged with the mouse (controls.row_control_area).
local action_button_controls = require("controls.action_button_control")
local arranged_control_sources = require("controls.arranged_control_source")
local buttons = require("ui.buttons")
local change_tracking = require("object_store.change_tracking")
local arranges = require("ui.layout_functions")
local control_arrangement_editors = require("controls.stored_control_arrangement_editor")
local persistent_state = require("ui.persistent_state")
local row_control_areas = require("controls.row_control_area")
local test_windows = require("ui.test_window")
local support = ...
local eq = support.eq
local T = {}

local LABELS = { previous_item = "Previous item", edit = "Edit", share = "Share with a device", close = "Close", find = "Find", remove = "Move to trash" }

-- offered_control_ids: those of a row above, from which buttons can be dragged into the arranged one. It has those of them that the arranged row lacks.
local EMPTY_ROW_PLACEHOLDER_LAYOUT = arranges.create_row_layout(0)
local function open_row(disabled_action_id, row_width_px, offered_control_ids, default_control_ids, max_shown_offered_control_count)
	local arranged_control_ids, pressed_action_ids, row_changes = nil, {}, change_tracking.create_change_log()
	local arrangement = { control_arrangement_store = {
		read_control_arrangement = function() return { control_arrangement_state_id = table.concat(arranged_control_ids or { "default" }, " "), arranged_control_ids = arranged_control_ids }, nil end,
		replace_control_arrangement = function(new_control_ids)
			arranged_control_ids = new_control_ids
			row_changes:record_change("row")
			return { control_arrangement_state_id = "", arranged_control_ids = new_control_ids }, nil
		end,
	}, default_arranged_control_ids = default_control_ids or { "previous_item", "edit", "share", "close" } }
	local styles = {}
	local user_preferences = { is_right_to_left = false, get_text_style = function(size)
		styles[size] = styles[size] or support.style(size)
		return styles[size]
	end }
	local button_options = { user_preferences = user_preferences, colors = { background_color = 0xff202020, border_color = 0xff404040, text_color = 0xffffffff, destructive_text_color = 0xffff0000, secondary_text_color = 0xffaaaaaa,
		active_background_color = 0xff303030, selected_text_background_color = 0xff0000ff, corner_radius_px = 4 }, on_button_pressed = function(action_id) pressed_action_ids[#pressed_action_ids + 1] = action_id end, on_hint_changed = function() end }
	local context_menu_count, is_drag_in_progress = 0, false
	local function find_test_button_control(control_id)
		return LABELS[control_id] and action_button_controls.create_action_button_control({ create_button = buttons.create_button, get_action_button_options = function() return button_options end,
			describe_action_button = function() return { id = control_id, label = LABELS[control_id], is_button_disabled = control_id == disabled_action_id } end }) or nil
	end
	local row, drop_target = row_control_areas.create_row_control_area({
		report_control_drag_in_progress = function(is_in_progress) is_drag_in_progress = is_in_progress end,
		open_row_context_menu = function() context_menu_count = context_menu_count + 1 end,
		create_empty_row_placeholder_element = function() return { discriminator = "group", control = { role = "status", name = "Drag buttons here" }, layout_manager = EMPTY_ROW_PLACEHOLDER_LAYOUT, children = { { discriminator = "text", text = "Drag buttons here", style = user_preferences.get_text_style(14), color = 0xffffffff } } } end,
		row_control_source = arranged_control_sources.create_arranged_control_source(arrangement), row_arrangement_editor = control_arrangement_editors.create_stored_control_arrangement_editor(arrangement),
		row_accessibility_label = "Actions", does_row_wrap_controls_onto_more_lines = true, redraw_row_control_area = function() row_changes:record_change("row") end, show_row_arrangement_error = error, is_row_kept_unchanged = function() return false end,
		find_user_interface_control = find_test_button_control })
	local offered_row = offered_control_ids and row_control_areas.create_row_control_area({
		row_control_source = { read_control_source_snapshot = function()
			local is_arranged, offered = {}, {}
			for _, control_id in ipairs(arranged_control_ids or arrangement.default_arranged_control_ids) do is_arranged[control_id] = true end
			for _, control_id in ipairs(offered_control_ids) do if not is_arranged[control_id] then offered[#offered + 1] = control_id end end
			return { control_source_state_id = table.concat(offered, " "), supplied_control_ids = offered }, nil
		end, await_control_source_change = function() error("not awaited") end },
		row_accessibility_label = "Suggested actions", does_row_wrap_controls_onto_more_lines = false, max_shown_control_count = max_shown_offered_control_count, redraw_row_control_area = function() row_changes:record_change("row") end, show_row_arrangement_error = error,
		is_row_kept_unchanged = function() return true end, drop_target_of_row_below = drop_target, report_control_drag_in_progress = function(is_in_progress) is_drag_in_progress = is_in_progress end,
		find_user_interface_control = function(control_id)
			for _, arranged_control_id in ipairs(arranged_control_ids or arrangement.default_arranged_control_ids) do
				if arranged_control_id == control_id then return nil end
			end
			return find_test_button_control(control_id)
		end })
	local column_layout = arranges.create_column_layout(3)
	local window = test_windows.new({ user_preferences = user_preferences, glyphs = support.glyphs(), memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = persistent_state.new(nil), width = 600, height = 300, clock = { now_ms = 0 }, create_root_element = function()
		row_changes:record_read("row")
		local arranged_row_element = row.create_control_area_element(row_width_px or 600)
		if not offered_row then return arranged_row_element end
		return { discriminator = "group", layout_manager = column_layout, children = { (offered_row.create_control_area_element(row_width_px or 600)), arranged_row_element } }
	end })
	local function get_center(action_id)
		local node = window:get_node("button", LABELS[action_id])
		return node.drawn_x + node.width / 2, node.drawn_y + node.height / 2
	end
	-- The buttons line by line, as "a b | c".
	local function list_shown_buttons_by_line()
		local found, is_found = {}, {}
		for y = 0, 299, 5 do
			for x = 0, 599, 5 do
				for _, node in ipairs(window.input:list_nodes_at(x, y)) do
					local control = node.element.control
					if control and control.role == "button" and not is_found[control.name] and node.drawn_x <= (row_width_px or 600) then
						is_found[control.name] = true
						for action_id, label in pairs(LABELS) do if label == control.name then found[#found + 1] = { action_id = action_id, left = node.drawn_x, top = node.drawn_y } end end
					end
				end
			end
		end
		table.sort(found, function(a, b) return a.top < b.top or a.top == b.top and a.left < b.left end)
		local parts = {}
		for i, button in ipairs(found) do
			if i > 1 and button.top ~= found[i - 1].top then parts[#parts + 1] = "|" end
			parts[#parts + 1] = button.action_id
		end
		return table.concat(parts, " ")
	end
	return { window = window, redraw = function()
		row_changes:record_change("row")
		window:process_pending_changes()
	end, get_center = get_center, list_shown_buttons_by_line = list_shown_buttons_by_line, count_context_menus = function() return context_menu_count end, is_drag_in_progress = function() return is_drag_in_progress end, list_shown = function(row_index)
		-- Goes by what is at each place, as a button that is dragged to the other row is in both.
		local shown, is_listed = {}, {}
		local y = offered_row and row_index ~= 1 and 48 or 15
		for x = 0, (row_width_px or 600) - 1 do
			for _, node in ipairs(window.input:list_nodes_at(x, y)) do
				local control = node.element.control
				if control and control.role == "button" and not is_listed[control.name] and node.drawn_x + node.width <= (row_width_px or 600) then
					is_listed[control.name] = true
					for action_id, label in pairs(LABELS) do if label == control.name then shown[#shown + 1] = action_id end end
				end
			end
		end
		return table.concat(shown, " ")
	end, list_stored = function() return arranged_control_ids and table.concat(arranged_control_ids, " ") end, list_pressed = function() return table.concat(pressed_action_ids, " ") end }
end

function T.a_dragged_button_moves_and_is_not_pressed()
	local row = open_row()
	eq(row.list_shown(), "previous_item edit share close")
	local x, y = row.get_center("close")
	local to_x = row.get_center("previous_item")
	row.window:drag(x, y, to_x - 10, y)
	eq(row.list_stored(), "close previous_item edit share")
	eq(row.list_shown(), "close previous_item edit share")
	x, y = row.get_center("close")
	row.window:drag(x, y, 590, y)
	eq(row.list_shown(), "previous_item edit share close")
	eq(row.list_pressed(), "")
end

function T.the_row_shows_the_result_while_a_button_is_dragged()
	local row = open_row()
	local x, y = row.get_center("close")
	local modifiers = { device = "mouse", is_shift_pressed = false, is_ctrl_pressed = false, time_ms = 0 }
	row.window.input:press_button(x, y, "left", modifiers)
	-- Small steps, as with a hand: the buttons are of different widths.
	local previous_order, order_change_count = row.list_shown(), 0
	for step_x = x, 5, -3 do
		row.window:move_pointer(step_x, y)
		if row.list_shown() ~= previous_order then previous_order, order_change_count = row.list_shown(), order_change_count + 1 end
	end
	eq(row.list_shown(), "close previous_item edit share")
	eq(order_change_count, 3)
	eq(row.list_stored(), nil)
	-- Back to where it was: nothing has changed, and it isn't a click.
	row.window:move_pointer(x, y)
	row.window.input:release_button(x, y)
	row.window:process_pending_changes()
	eq(row.list_shown(), "previous_item edit share close")
	eq(row.list_stored(), nil)
	eq(row.list_pressed(), "")
end

function T.a_click_that_slips_still_presses()
	local row = open_row()
	local x, y = row.get_center("edit")
	row.window:drag(x, y, x + 8, y + 2)
	eq(row.list_pressed(), "edit")
	eq(row.list_stored(), nil)
	row.window:press_element("button", "Close")
	eq(row.list_pressed(), "edit close")
end

function T.a_button_that_is_dragged_out_is_removed()
	local row = open_row()
	local x, y = row.get_center("share")
	row.window:drag(x, y, x, y + 150)
	eq(row.list_shown(), "previous_item edit close")
	eq(row.list_stored(), "previous_item edit close")
	-- Out and back in again.
	x, y = row.get_center("close")
	row.window.input:press_button(x, y, "left", { device = "mouse", is_shift_pressed = false, is_ctrl_pressed = false, time_ms = 5000 })
	row.window:move_pointer(x, y + 150)
	eq(row.list_shown(), "previous_item edit")
	row.window:move_pointer(x, y)
	eq(row.list_shown(), "previous_item edit close")
	row.window.input:release_button(x, y)
	row.window:process_pending_changes()
	eq(row.list_stored(), "previous_item edit close")
	eq(row.list_pressed(), "")
end

function T.a_disabled_button_moves_but_does_nothing()
	local row = open_row("share")
	row.window:press_element("button", LABELS.share)
	local x, y = row.get_center("share")
	row.window:drag(x, y, x + 8, y)
	eq(row.list_pressed(), "")
	row.window:drag(x, y, 5, y)
	eq(row.list_shown(), "share previous_item edit close")
end

local LEFT_BUTTON_PRESS_MODIFIERS = { device = "mouse", is_shift_pressed = false, is_ctrl_pressed = false, time_ms = 0 }

function T.a_narrow_row_shows_all_buttons_on_more_lines()
	for _, width in ipairs({ 200, 1 }) do
		local row = open_row(nil, width)
		local shown = row.list_shown_buttons_by_line()
		eq(shown:gsub(" |", ""), "previous_item edit share close")
		eq(shown:find("|") ~= nil, true)
		row.window:press_element("button", "Close")
		eq(row.list_pressed(), "close")
	end
end

function T.a_button_moves_between_lines()
	local row = open_row(nil, 200)
	eq(row.list_shown_buttons_by_line(), "previous_item edit | share | close")
	local x, y = row.get_center("close")
	local to_x, to_y = row.get_center("previous_item")
	row.window:drag(x, y, to_x - 20, to_y)
	eq(row.list_stored(), "close previous_item edit share")
	eq(row.list_shown_buttons_by_line(), "close previous_item | edit | share")
	x, y = row.get_center("close")
	row.window:drag(x, y, 190, row.window:get_node("button", LABELS.share).drawn_y + 5)
	eq(row.list_stored(), "previous_item edit share close")
	eq(row.list_pressed(), "")
end

function T.a_wrapped_row_keeps_its_height_while_a_button_is_dragged()
	local row = open_row(nil, 200)
	local x, y = row.get_center("share")
	local _, close_y = row.get_center("close")
	row.window.input:press_button(x, y, "left", LEFT_BUTTON_PRESS_MODIFIERS)
	-- Out of the row: one line less would be enough.
	row.window:move_pointer(x, y + 200)
	eq(row.list_shown_buttons_by_line(), "previous_item edit | close")
	local toolbar = row.window:get_node("toolbar", "Actions")
	eq(toolbar.height > close_y, true)
	row.window.input:release_button(x, y + 200)
	row.window:process_pending_changes()
	eq(row.list_stored(), "previous_item edit close")
	eq(row.window:get_node("toolbar", "Actions").height < close_y, true)
end

function T.a_button_of_the_row_above_can_be_dragged_into_a_lower_line()
	local row = open_row(nil, 200, { "find" })
	local x, y = row.get_center("find")
	local to_x, to_y = row.get_center("close")
	row.window.input:press_button(x, y, "left", LEFT_BUTTON_PRESS_MODIFIERS)
	row.window:move_pointer(x + 10, y)
	row.window:move_pointer(to_x - 10, to_y)
	row.window.input:release_button(to_x - 10, to_y)
	row.window:process_pending_changes()
	eq(row.list_stored(), "previous_item edit share find close")
end

function T.the_row_above_leaves_out_what_does_not_fit()
	local row = open_row(nil, 100, { "find", "remove" }, {})
	eq(row.list_shown_buttons_by_line(), "find")
end

function T.the_row_above_skips_what_does_not_fit_and_shows_what_follows()
	local row = open_row(nil, 100, { "share", "find", "remove" }, {})
	eq(row.list_shown_buttons_by_line(), "find")
end

function T.the_row_above_shows_no_more_than_its_limit_of_those_that_fit()
	local row = open_row(nil, 300, { "find", "remove", "edit" }, {}, 2)
	eq(row.list_shown_buttons_by_line(), "find remove")
end

function T.a_canceled_drag_changes_nothing_and_ends()
	local row = open_row(nil, nil, { "find" })
	local x, y = row.get_center("find")
	local to_x, to_y = row.get_center("edit")
	row.window.input:press_button(x, y, "left", LEFT_BUTTON_PRESS_MODIFIERS)
	row.window:move_pointer(x + 10, y)
	row.window:move_pointer(to_x, to_y)
	eq(row.is_drag_in_progress(), true)
	row.window.input:cancel_gesture()
	row.window:process_pending_changes()
	eq(row.is_drag_in_progress(), false)
	eq(row.list_shown(1), "find")
	eq(row.list_shown(2), "previous_item edit share close")
	eq(row.list_stored(), nil)
	eq(row.list_pressed(), "")
end

function T.letting_go_beside_a_button_does_not_press_it()
	local row = open_row()
	local x, y = row.get_center("edit")
	row.window:drag(x, y, x, y + 30)
	eq(row.list_pressed(), "")
	eq(row.list_stored(), nil)
end

function T.a_button_of_the_row_above_can_be_dragged_into_the_row()
	local row = open_row(nil, nil, { "find", "remove" })
	eq(row.list_shown(1), "find remove")
	local x, y = row.get_center("remove")
	local to_x = row.get_center("edit")
	local _, to_y = row.get_center("edit")
	row.window.input:press_button(x, y, "left", { device = "mouse", is_shift_pressed = false, is_ctrl_pressed = false, time_ms = 0 })
	row.window:move_pointer(x + 10, y)
	row.window:move_pointer(to_x - 5, to_y)
	eq(row.list_shown(2), "previous_item remove edit share close")
	eq(row.list_shown(1), "find")
	eq(row.list_stored(), nil)
	eq(row.is_drag_in_progress(), true)
	-- Back up: nothing has changed.
	row.window:move_pointer(x, y)
	eq(row.list_shown(2), "previous_item edit share close")
	eq(row.list_shown(1), "find remove")
	row.window:move_pointer(to_x - 5, to_y)
	row.window.input:release_button(to_x - 5, to_y)
	row.window:process_pending_changes()
	eq(row.list_stored(), "previous_item remove edit share close")
	-- The row above keeps its buttons, but not one that is in the row now.
	eq(row.list_shown(1), "find")
	eq(row.list_pressed(), "")
	eq(row.is_drag_in_progress(), false)
end

function T.a_button_of_the_row_above_that_is_let_go_there_stays_there()
	local row = open_row(nil, nil, { "find", "remove" })
	local x, y = row.get_center("find")
	row.window:drag(x, y, x + 60, y)
	eq(row.list_stored(), nil)
	eq(row.list_pressed(), "")
	eq(row.list_shown(1), "find remove")
	row.window:drag(x, y, x + 8, y + 2)
	eq(row.list_pressed(), "find")
end

function T.a_kept_row_keeps_its_buttons_when_its_source_supplies_others()
	local offered_control_ids = { "find", "remove" }
	local row = open_row(nil, nil, offered_control_ids)
	eq(row.list_shown(1), "find remove")
	offered_control_ids[1], offered_control_ids[2] = "previous_item", nil
	row.redraw()
	eq(row.list_shown(1), "find remove")
end

function T.an_empty_row_takes_a_button()
	local row = open_row(nil, nil, { "find" }, {})
	row.window:get_node("status", "Drag buttons here")
	local x, y = row.get_center("find")
	row.window:drag(x, y, x, y + 30)
	eq(row.list_stored(), "find")
	eq(row.window:find_node("status", "Drag buttons here"), nil)
end

function T.the_right_button_on_the_row_opens_its_menu()
	local row = open_row()
	local x, y = row.get_center("edit")
	row.window.input:press_button(x, y, "right", { device = "mouse", is_shift_pressed = false, is_ctrl_pressed = false, time_ms = 0 })
	row.window.input:release_button(x, y, "right")
	eq(row.count_context_menus(), 1)
	eq(row.list_pressed(), "")
end

return T
