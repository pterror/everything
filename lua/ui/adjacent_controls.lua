-- Controls next to a window, where they are easier to use and don't cover the content. If there is no space, for example at the edge of the
-- screen, they are placed over the edge of the window. They appear when the pointer is over the content or when requested, and stay while
-- the pointer moves to them or is on them (WCAG 1.4.13). Each control is a popup (ui.attached_popup).
--
-- Controls on the same side form a row. They cover neither each other nor the row between them and the window. If the compositor has moved
-- a control onto one of those because the screen ends there, it starts a new line, and the first control of a row moves to the other side
-- of the row in between. This is determined before a control is drawn for the first time, and again whenever the space changes, so that a
-- control returns when there is space for it. If only the desktop can tell where a popup will be, it's tried again when the height of the
-- row in between changes. A control that has been drawn doesn't move to another line while the pointer is in its row. Controls with an
-- anchor_box aren't part of rows.
--
-- While the pointer is in a row, and until it has been away for ROW_RELEASE_DELAY_MS, no control of this row changes its position or width,
-- so that what the user is about to press is still there. A control that isn't listed anymore keeps its space. A control whose content
-- needs another width keeps its own, unless it's the last one. A new control appears only if it comes after all existing ones. None of this
-- applies while has_open_popup() returns true, because the user is working in that popup and has to see the effects.
--
-- When the size of the window changes, controls whose popup is anchored to a point that didn't move stay open, so that the pointer stays on
-- them. The others are opened again.
--
-- When other content replaces that of the window, release_popups_for_replacement_window_content() gives the open popups to the
-- AdjacentControls of the new content, which shows its controls in them: a popup that the pointer is on isn't opened again.
--
-- A button that was clicked can be clicked again without moving the pointer: if it isn't at that place of the screen anymore, as when
-- zooming moves the window, a popup that shows only this button is opened there. It's closed when the pointer leaves it.
--
-- A control can also have a limit for the width of its line (find_adjacent_control_line_width_limit_px): if it would end
-- beyond that, it starts a new line.
local elements = require("ui.elements")
local controls = require("ui.control")
local backdrop_renderer = require("backdrop.backdrop_renderer")
local attached_popup = require("ui.attached_popup")
local popups = require("window.popup")
local windows = require("window.window")

local M = {}

local abs, floor, max, min = math.abs, math.floor, math.max, math.min

-- In milliseconds: how long the pointer has to be over the content before the controls appear, so that passing over the window doesn't show
-- them, and how long they stay, so that the pointer can reach them. DRAG_THRESHOLD_PX: how far the pointer has to move to start a drag.
local SHOW_DELAY_MS, HIDE_DELAY_MS, DRAG_THRESHOLD_PX = 180, 500, 4
-- Longer than the pointer needs to cross the gap between two controls.
local ROW_RELEASE_DELAY_MS = 400

--: local Box = controls.Box
-- placement: "top", "right", "bottom", "left", or a corner such as "top_right". Other names are possible if
-- AdjacentControlsOptions.open_popup supports them. anchor_box: the box in the window that the placement refers
-- to, in logical pixels. nil: the whole window. is_always_visible: visible wherever the pointer is.
--: AdjacentControl = {
--:   key = String, placement = String, anchor_box = Optional(Box), create_content = Function({ String }, { elements.Element }),
--:   receives_raw_pointer_input = Boolean, is_always_visible = Boolean,
--: }
--: is_data_type(AdjacentControl)
-- Receives an event type, the key of the control, and the position of the pointer.
-- "enter", "over" for a movement, "leave". For controls with receives_raw_pointer_input also "press", and then either "click", or "drag"
-- when the pointer has moved far enough, "move" for each movement after that, and "drop".
-- A press of another button than the first, on a control with receives_raw_pointer_input, is "other_press". window_event: the button's, for "other_press", "click" and "drop".
--: ControlPointerCallback = Function({ String, String, Number, Number, Optional(windows.WindowEvent) }, {})
-- What the placement of a control depends on.
-- previous_box: the box of the previous control on the same side or with the same anchor_box. inner_row_box: that of the row between the
-- control and the window, for the bottom corners that of the controls with the placement "bottom". has_no_room_beyond_inner_row: there was
-- no space beyond that row, so the compositor has moved the control onto it.
-- previous_lines_box: for a control that starts a new line, the box of all previous controls on its side, to be placed beyond them.
-- is_on_other_side: place it on the other side of that box instead, because there was no space beyond it either.
--: PopupPlacementRequest = {
--:   control = AdjacentControl, previous_box = Optional(popups.DeviceRect), inner_row_box = Optional(popups.DeviceRect), has_no_room_beyond_inner_row = Boolean,
--:   previous_lines_box = Optional(popups.DeviceRect), is_on_other_side = Boolean,
--: }
--: ComputePopupPlacement = Function({ PopupPlacementRequest }, { attached_popup.AttachedPopupPlacement })
--: OpenAttachedPopup = Function({ AdjacentControl, attached_popup.AttachedPopupPlacement, attached_popup.PointerEventCallback, Optional(String) }, { Optional(attached_popup.AttachedPopup) })
-- gap_px: the space between two controls of a row. list_controls: returns the current controls in order.
-- compute_popup_placement: also called for placements that are only tried out. on_popup_placement_chosen: called with each placement that is used, in each show_popups.
-- find_inner_row: returns the name of the row between a control and the window, or nil if there is none.
-- has_open_popup: returns whether something that was opened from a control is open, such as a menu. All controls stay visible until it's
-- closed.
-- find_adjacent_control_line_width_limit_px: in logical pixels from the left edge of the window; nil: no limit. Only for left-aligned rows.
-- find_next_adjacent_control_anchor_size_px: the width and height, in logical pixels, of the part at the bottom left of a control's popup that the next control of its row is placed beside, for a
-- popup that is wider than that part. nil: the whole popup.
-- released_adjacent_control_popups: those of the AdjacentControls that these replace. replace_popup_content: as open_popup, in a popup that is open.
-- The last argument of both: as only_shown_element_path of attached_popup.
--: AdjacentControlsOptions = {
--:   gap_px = Number, list_controls = Function({}, { List(AdjacentControl) }), compute_popup_placement = ComputePopupPlacement, on_popup_placement_chosen = Function({ PopupPlacementRequest, attached_popup.AttachedPopupPlacement }, {}),
--:   find_inner_row = Function({ AdjacentControl }, { Optional(String) }), open_popup = OpenAttachedPopup, on_pointer_event = ControlPointerCallback, now_ms = Function({}, { Number }),
--:   has_open_popup = Function({}, { Boolean }),
--:   find_adjacent_control_line_width_limit_px = Function({ AdjacentControl }, { Optional(Number) }),
--:   find_next_adjacent_control_anchor_size_px = Optional(Function({ AdjacentControl }, { Optional(Number), Optional(Number) })),
--:   released_adjacent_control_popups = Optional(ReleasedAdjacentControlPopups), replace_popup_content = Function({ AdjacentControl, attached_popup.AttachedPopup, attached_popup.PointerEventCallback, Optional(String) }, { Optional(attached_popup.AttachedPopup) }),
--: }
--: is_data_type(AdjacentControlsOptions)
-- has_no_room_below: there is no space beyond the row between the control and the window. inner_row_y, inner_row_height: the position of
-- that row when this was determined.
-- line_start: set if the control starts a line. "after": beyond the previous controls. "back": on their other side.
-- is_position_final: the control can be drawn at its position.
-- popup_anchor_x_device_px, popup_anchor_y_device_px: the point of the window that the popup is anchored to, in device pixels. parent_window_size_change_count: how often the size of the
-- window had changed when that was last compared. does_adjacent_control_exceed_line_width_limit: it starts a new line because of find_adjacent_control_line_width_limit_px.
-- shows_replaced_window_content: the popup was released by other AdjacentControls and hasn't been given the content of this one yet.
--: PlacedPopup = {
--:   inner_row_y = Optional(Number), inner_row_height = Optional(Number), has_no_room_below = Boolean, line_start = Optional(String), is_position_final = Boolean,
--:   popup_anchor_x_device_px = Number, popup_anchor_y_device_px = Number, parent_window_size_change_count = Number, does_adjacent_control_exceed_line_width_limit = Boolean, shows_replaced_window_content = Boolean,
--:   was_drawn = Boolean, popup = attached_popup.AttachedPopup, placement = String, offset_x = Number, offset_y = Number, gravity = String,
--: }
-- The button of a control's popup that was clicked last, while the pointer hasn't left the place where it was then.
-- clicked_button_left_device_px, clicked_button_top_device_px, clicked_button_width_device_px, clicked_button_height_device_px: that place, relative to the top left corner of the window as it is
-- now. repeat_click_popup: shows only this button there. pointer_left_repeat_click_popup_at_ms: nil while the pointer hasn't left it.
--: ClickedPopupButton = {
--:   clicked_control_key = String, clicked_element_path = String, clicked_button_left_device_px = Number, clicked_button_top_device_px = Number, clicked_button_width_device_px = Number, clicked_button_height_device_px = Number,
--:   device_pixels_per_logical_pixel = Number, repeat_click_popup = Optional(attached_popup.AttachedPopup), repeat_click_popup_shows_replaced_window_content = Boolean, pointer_left_repeat_click_popup_at_ms = Optional(Number),
--: }
--: ReleasedAdjacentControlPopups = { popups_by_control_key = Map(String, PlacedPopup), hovered_control_key = Optional(String), are_controls_visible = Boolean, clicked_popup_button = Optional(ClickedPopupButton) }
--: PressedControl = { key = String, x = Number, y = Number, is_dragged = Boolean }
-- The row that contains the pointer. control_keys: its controls in order, including those that aren't listed anymore. last_controls: the
-- last listed version of each. pointer_left_at_ms: nil while the pointer is in the row.
--: FrozenRow = { row_key = String, control_keys = List(String), last_controls = Map(String, AdjacentControl), pointer_left_at_ms = Optional(Number) }

-- The main loop can run thousands of times per second, and listing the controls takes up to a millisecond. They are listed once between two
-- multiples of this time, which are the same for all windows: each pass of the main loop is for all of them, so with times of their own, the
-- refresh of one window would make that of another one pending, and the other way round, without end.
local MIN_REFRESH_INTERVAL_MS = 16

-- The rows that start at the left.
local LEFT_ALIGNED_PLACEMENTS = { top_left = true, bottom_left = true } --: is(LEFT_ALIGNED_PLACEMENTS, Set(String))

-- A control whose position isn't final is checked again after this time, because a compositor might never report the position of a popup
-- that was moved.
local UNPLACED_CHECK_INTERVAL_MS = 100

local AdjacentControls = {}
AdjacentControls.__index = AdjacentControls

-- Returns whether two boxes overlap by more than a rounding error of one pixel.
local function overlaps(a, b)
	--: is(a, popups.DeviceRect); is(b, popups.DeviceRect)
	--: returns(Boolean)
	return a.x + 1 < b.x + b.width and b.x + 1 < a.x + a.width and a.y + 1 < b.y + b.height and b.y + 1 < a.y + a.height
end

-- Returns the box around both.
local function unite_rects(a, b)
	--: is(a, Optional(popups.DeviceRect)); is(b, popups.DeviceRect)
	--: returns(popups.DeviceRect)
	if not a then return b end
	local x, y = min(a.x, b.x), min(a.y, b.y)
	return { x = x, y = y, width = max(a.x + a.width, b.x + b.width) - x, height = max(a.y + a.height, b.y + b.height) - y }
end

-- line_start: as in PlacedPopup.line_start. row_box: the box around the previous controls on the same side.
local function compute_placement(self, control, previous_box, inner_row_box, row_box, line_start, has_no_room_below)
	--: is(self, AdjacentControls); is(control, AdjacentControl); is(previous_box, Optional(popups.DeviceRect)); is(inner_row_box, Optional(popups.DeviceRect))
	--: is(row_box, Optional(popups.DeviceRect)); is(line_start, Optional(String)); is(has_no_room_below, Boolean)
	--: returns(attached_popup.AttachedPopupPlacement, PopupPlacementRequest)
	if not line_start or not row_box then
		local request = { control = control, previous_box = previous_box, inner_row_box = inner_row_box, has_no_room_beyond_inner_row = has_no_room_below, previous_lines_box = nil, is_on_other_side = false }
		--: is(request, PopupPlacementRequest)
		return self.options.compute_popup_placement(request), request
	end
	-- On the other side of everything that is on this side of the window.
	local is_on_other_side = line_start == "back"
	local request = { control = control, previous_box = nil, inner_row_box = inner_row_box, has_no_room_beyond_inner_row = has_no_room_below,
		previous_lines_box = is_on_other_side and inner_row_box and unite_rects(inner_row_box, row_box) or row_box, is_on_other_side = is_on_other_side }
	--: is(request, PopupPlacementRequest)
	return self.options.compute_popup_placement(request), request
end

-- Returns the line_start and has_no_room_below that follow from where a control with these is.
-- line_box: the box around the previous controls in the last line of the row.
local function choose_line(current_box, line_start, has_no_room_below, has_previous, inner_row_box, row_box, line_box)
	--: is(current_box, popups.DeviceRect); is(line_start, Optional(String)); is(has_no_room_below, Boolean); is(has_previous, Boolean)
	--: is(inner_row_box, Optional(popups.DeviceRect)); is(row_box, Optional(popups.DeviceRect)); is(line_box, Optional(popups.DeviceRect))
	--: returns(Optional(String), Boolean)
	local occupied_box = line_start and row_box or line_box
	local overlaps_inner_row = inner_row_box ~= nil and not has_no_room_below and overlaps(current_box, inner_row_box)
	-- The first control of a row or line moves to the other side of the rows in between. The others start a new line first.
	if overlaps_inner_row and (line_start or not has_previous) then return line_start, true end
	if line_start ~= "back" and (overlaps_inner_row or occupied_box and overlaps(current_box, occupied_box)) then return line_start and "back" or "after", has_no_room_below end
	return line_start, has_no_room_below
end

-- Goes through the same choices as a control that has just been opened. Returns whether that was possible: false if only the desktop can
-- tell where the popup will be.
local function predict_line(self, placed_popup, control, previous_popup, previous_box, inner_row_box, row_box, line_box)
	--: is(self, AdjacentControls); is(placed_popup, PlacedPopup); is(control, AdjacentControl); is(previous_popup, Optional(PlacedPopup))
	--: is(previous_box, Optional(popups.DeviceRect)); is(inner_row_box, Optional(popups.DeviceRect)); is(row_box, Optional(popups.DeviceRect)); is(line_box, Optional(popups.DeviceRect))
	--: returns(Boolean, Optional(String), Boolean)
	local line_start, has_no_room_below = nil, previous_popup ~= nil and previous_popup.has_no_room_below --: is(line_start, Optional(String))
	while true do
		local placement = compute_placement(self, control, previous_box, inner_row_box, row_box, line_start, has_no_room_below)
		local predicted_box = placed_popup.popup:predict_box(placement)
		if not predicted_box then return false, nil, false end
		local next_line_start, has_still_no_room = choose_line(predicted_box, line_start, has_no_room_below, previous_box ~= nil, inner_row_box, row_box, line_box)
		if next_line_start == line_start and has_still_no_room == has_no_room_below then return true, line_start, has_no_room_below end
		line_start, has_no_room_below = next_line_start, has_still_no_room
	end
end

local function has_different_placement(placed_popup, placement)
	--: is(placed_popup, PlacedPopup); is(placement, attached_popup.AttachedPopupPlacement)
	--: returns(Boolean)
	return placed_popup.offset_x ~= (placement.offset_x or 0) or placed_popup.offset_y ~= (placement.offset_y or 0) or placed_popup.gravity ~= placement.gravity
end

-- The point of the window that a popup with this placement is anchored to, in device pixels.
local function compute_popup_anchor_point(placement)
	--: is(placement, attached_popup.AttachedPopupPlacement)
	--: returns(Number, Number)
	local rect, anchor = placement.anchor_rect, placement.anchor
	local x = anchor:find("left") and rect.x or anchor:find("right") and rect.x + rect.width or rect.x + rect.width / 2
	local y = anchor:find("top") and rect.y or anchor:find("bottom") and rect.y + rect.height or rect.y + rect.height / 2
	return x, y
end

function M.new(options)
	--: is(options, AdjacentControlsOptions)
	--: returns(AdjacentControls)
	local self = setmetatable({ options = options, popups_by_key = {}, is_pointer_over_content = false, hovered_control_key = nil, pointer_changed_at_ms = 0, is_hidden = false, pressed_control = nil, are_controls_visible = false, clicked_popup_button = nil, unapplied_parent_window_origin_offset_x_px = 0, unapplied_parent_window_origin_offset_y_px = 0, parent_window_size_change_count = 0, is_hidden_until_pointer_moves = false, had_open_popup = false, controls = {}, placed_controls = {}, row_boxes = {}, undrawn_rows = {}, frozen_row = nil, next_refresh_at_ms = 0, is_refresh_pending = false }, AdjacentControls)
	-- row_boxes, undrawn_rows: the row_boxes and undrawn_rows of the last update().
	--: is(self.row_boxes, Map(String, popups.DeviceRect)); is(self.undrawn_rows, Set(String))
	--: is(self.controls, List(AdjacentControl)); is(self.placed_controls, List(AdjacentControl)); is(self.frozen_row, Optional(FrozenRow)); is(self.next_refresh_at_ms, Number)
	--: is(self.popups_by_key, Map(String, PlacedPopup)); is(self.hovered_control_key, Optional(String)); is(self.pointer_changed_at_ms, Number)
	--: is(self.pressed_control, Optional(PressedControl)); is(self.clicked_popup_button, Optional(ClickedPopupButton))
	local released_popups = options.released_adjacent_control_popups
	if released_popups then
		self.popups_by_key, self.hovered_control_key, self.are_controls_visible = released_popups.popups_by_control_key, released_popups.hovered_control_key, released_popups.are_controls_visible
		self.pointer_changed_at_ms = options.now_ms()
		self.clicked_popup_button = released_popups.clicked_popup_button
	end
	return self
end

-- Returns the open popups for the AdjacentControls of the content that replaces this one's in the same window. These have none afterwards.
function AdjacentControls:release_popups_for_replacement_window_content()
	--: returns(ReleasedAdjacentControlPopups)
	local released_popups = { popups_by_control_key = self.popups_by_key, hovered_control_key = self.hovered_control_key, are_controls_visible = self.are_controls_visible, clicked_popup_button = self.clicked_popup_button } --: is(released_popups, ReleasedAdjacentControlPopups)
	local clicked_popup_button = self.clicked_popup_button
	if clicked_popup_button then clicked_popup_button.repeat_click_popup_shows_replaced_window_content = true end
	self.clicked_popup_button = nil
	for _, placed_popup in pairs(self.popups_by_key) do
		placed_popup.popup:hold_width(false)
		placed_popup.shows_replaced_window_content, placed_popup.is_position_final = true, false
		-- Its anchor point is compared with the new window's.
		placed_popup.parent_window_size_change_count = -1
	end
	self.popups_by_key, self.hovered_control_key, self.frozen_row = {}, nil, nil
	return released_popups
end

-- For released popups that no other AdjacentControls will get.
function M.close_released_adjacent_control_popups(released_popups)
	--: is(released_popups, ReleasedAdjacentControlPopups)
	--: returns()
	for _, placed_popup in pairs(released_popups.popups_by_control_key) do placed_popup.popup:close() end
	local clicked_popup_button = released_popups.clicked_popup_button
	local repeat_click_popup = clicked_popup_button and clicked_popup_button.repeat_click_popup
	if repeat_click_popup then repeat_click_popup:close() end
end

-- Controls with an anchor_box don't depend on the rows of the window.
local function get_row_key(control)
	--: is(control, AdjacentControl)
	--: returns(String)
	local anchor_box = control.anchor_box
	return anchor_box and ("%s %d %d"):format(control.placement, anchor_box.x, anchor_box.y) or control.placement
end

local function release_row(self)
	--: is(self, AdjacentControls)
	--: returns()
	local frozen_row = self.frozen_row
	if not frozen_row then return end
	for _, key in ipairs(frozen_row.control_keys) do
		local placed_popup = self.popups_by_key[key]
		if placed_popup then placed_popup.popup:hold_width(false) end
	end
	self.frozen_row = nil
end

-- Keeps the controls of the row in place, because the pointer is on one of them.
local function freeze_row(self, key)
	--: is(self, AdjacentControls); is(key, String)
	--: returns()
	local frozen, row = self.frozen_row, nil --: is(row, Optional(String))
	for _, control in ipairs(self.placed_controls) do if control.key == key then row = get_row_key(control) end end
	if not row then return end
	if frozen and frozen.row_key == row then
		frozen.pointer_left_at_ms = nil
		return
	end
	release_row(self)
	local frozen_row = { row_key = row, control_keys = {}, last_controls = {}, pointer_left_at_ms = nil } --: is(frozen_row, FrozenRow)
	for _, control in ipairs(self.placed_controls) do
		if get_row_key(control) == row and self.popups_by_key[control.key] then frozen_row.control_keys[#frozen_row.control_keys + 1], frozen_row.last_controls[control.key] = control.key, control end
	end
	self.frozen_row = frozen_row
end

-- Returns the controls to place. For the row that contains the pointer, these are the existing ones in their order, followed only by the
-- new ones that come after them.
local function list_controls_to_place(self)
	--: is(self, AdjacentControls)
	--: returns(List(AdjacentControl))
	local frozen_row = self.frozen_row
	if not frozen_row then return self.controls end
	local current_controls, last_existing_index = {}, 0 --: is(current_controls, Map(String, AdjacentControl))
	for i, control in ipairs(self.controls) do
		if get_row_key(control) == frozen_row.row_key then
			current_controls[control.key] = control
			if frozen_row.last_controls[control.key] then last_existing_index = i end
		end
	end
	local controls_to_place = {} --: is(controls_to_place, List(AdjacentControl))
	for _, key in ipairs(frozen_row.control_keys) do
		local control = current_controls[key] or frozen_row.last_controls[key]
		if control then frozen_row.last_controls[key], controls_to_place[#controls_to_place + 1] = control, control end
	end
	for i, control in ipairs(self.controls) do
		if get_row_key(control) ~= frozen_row.row_key then controls_to_place[#controls_to_place + 1] = control
		elseif i > last_existing_index and not frozen_row.last_controls[control.key] then
			frozen_row.control_keys[#frozen_row.control_keys + 1], frozen_row.last_controls[control.key], controls_to_place[#controls_to_place + 1] = control.key, control, control
		end
	end
	return controls_to_place
end

local function should_be_visible(self)
	--: is(self, AdjacentControls)
	--: returns(Boolean)
	local clicked_popup_button = self.clicked_popup_button
	return self.are_controls_visible and self.options.has_open_popup() or not self.is_hidden and (self.is_pointer_over_content or self.hovered_control_key ~= nil or self.pressed_control ~= nil
		or clicked_popup_button ~= nil and clicked_popup_button.repeat_click_popup ~= nil)
end

-- Must be called for each movement of the pointer.
function AdjacentControls:set_pointer_over_content(is_over)
	--: is(is_over, Boolean)
	--: returns()
	if self.is_hidden_until_pointer_moves then self.is_hidden_until_pointer_moves, self.is_hidden = false, false end
	-- It has left the window, or is on a popup, which then reports its position.
	local clicked_popup_button = self.clicked_popup_button
	if clicked_popup_button and not is_over then clicked_popup_button.pointer_left_repeat_click_popup_at_ms = self.options.now_ms() end
	if self.is_pointer_over_content == is_over then return end
	self.is_pointer_over_content, self.pointer_changed_at_ms = is_over, self.options.now_ms()
	if is_over then self.is_hidden = false end
end

-- Hides the controls until the pointer enters the content again.
function AdjacentControls:hide()
	--: returns()
	self.is_hidden, self.are_controls_visible = true, false
end

function AdjacentControls:hide_until_pointer_moves()
	--: returns()
	if self.is_hidden then return end
	self:hide()
	self.is_hidden_until_pointer_moves = true
end

function AdjacentControls:find_attached_popup(key)
	--: is(key, String)
	--: returns(Optional(attached_popup.AttachedPopup))
	local placed_popup = self.popups_by_key[key]
	return placed_popup and placed_popup.popup or nil
end

local function forget_clicked_popup_button(self)
	--: is(self, AdjacentControls)
	--: returns()
	local clicked_popup_button = self.clicked_popup_button
	local repeat_click_popup = clicked_popup_button and clicked_popup_button.repeat_click_popup
	if repeat_click_popup then repeat_click_popup:close() end
	self.clicked_popup_button = nil
end

-- Must be called for each position of the pointer in the window or its popups, in logical pixels from the top left corner of the window.
function AdjacentControls:notify_pointer_position_in_parent_window(x, y)
	--: is(x, Number); is(y, Number)
	--: returns()
	local clicked_popup_button = self.clicked_popup_button
	if not clicked_popup_button then return end
	clicked_popup_button.pointer_left_repeat_click_popup_at_ms = nil
	local x_device_px, y_device_px = x * clicked_popup_button.device_pixels_per_logical_pixel, y * clicked_popup_button.device_pixels_per_logical_pixel
	if x_device_px < clicked_popup_button.clicked_button_left_device_px or x_device_px >= clicked_popup_button.clicked_button_left_device_px + clicked_popup_button.clicked_button_width_device_px
		or y_device_px < clicked_popup_button.clicked_button_top_device_px or y_device_px >= clicked_popup_button.clicked_button_top_device_px + clicked_popup_button.clicked_button_height_device_px then
		forget_clicked_popup_button(self)
	end
end

local function create_repeat_click_popup_placement(clicked_popup_button)
	--: is(clicked_popup_button, ClickedPopupButton)
	--: returns(attached_popup.AttachedPopupPlacement)
	return { anchor_rect = { x = 0, y = 0, width = 1, height = 1 }, anchor = "top_left", gravity = "bottom_right", offset_x = floor(clicked_popup_button.clicked_button_left_device_px + 0.5), offset_y = floor(clicked_popup_button.clicked_button_top_device_px + 0.5), constraint_adjustments = { "slide_x", "slide_y" }, can_span_monitors = true }
end

local function create_repeat_click_pointer_callback(self)
	--: is(self, AdjacentControls)
	--: returns(attached_popup.PointerEventCallback)
	return function(event_type, x, y, event)
		--: is(event, windows.WindowEvent)
		local clicked_popup_button = self.clicked_popup_button
		if event_type == "leave" then
			if clicked_popup_button then clicked_popup_button.pointer_left_repeat_click_popup_at_ms = self.options.now_ms() end
		else self:notify_pointer_position_in_parent_window(x, y) end
		return false
	end
end

local function open_repeat_click_popup(self)
	--: is(self, AdjacentControls)
	--: returns()
	local clicked_popup_button = self.clicked_popup_button
	if not clicked_popup_button or clicked_popup_button.repeat_click_popup then return end
	for _, control in ipairs(self.controls) do
		if control.key == clicked_popup_button.clicked_control_key then
			local opened_repeat_click_popup = self.options.open_popup(control, create_repeat_click_popup_placement(clicked_popup_button), create_repeat_click_pointer_callback(self), clicked_popup_button.clicked_element_path)
			clicked_popup_button.repeat_click_popup = opened_repeat_click_popup
			if opened_repeat_click_popup then opened_repeat_click_popup:draw_if_changed() end
		end
	end
end

-- The key of the control of which a button is also shown by itself, under the pointer.
function AdjacentControls:find_control_key_with_repeat_click_popup()
	--: returns(Optional(String))
	local clicked_popup_button = self.clicked_popup_button
	return clicked_popup_button and clicked_popup_button.repeat_click_popup and clicked_popup_button.clicked_control_key or nil
end

-- The window has asked for its top left corner to move by this much, in logical pixels, and its popups with it. It happens together with
-- the change of the size, of which notify_parent_window_size_changed() tells: until then, pointer positions are relative to the old corner.
function AdjacentControls:notify_parent_window_origin_moved(offset_x, offset_y)
	--: is(offset_x, Number); is(offset_y, Number)
	--: returns()
	-- The popup that shows only the clicked button is opened now, over that button, so that it's under the pointer when the window has
	-- moved: sway 1.12 tells which surface the pointer is on when it moves a window, and not when a popup appears.
	open_repeat_click_popup(self)
	self.unapplied_parent_window_origin_offset_x_px = self.unapplied_parent_window_origin_offset_x_px + offset_x
	self.unapplied_parent_window_origin_offset_y_px = self.unapplied_parent_window_origin_offset_y_px + offset_y
end

local function apply_parent_window_origin_offset(self)
	--: is(self, AdjacentControls)
	--: returns()
	local window_origin_offset_x, window_origin_offset_y = self.unapplied_parent_window_origin_offset_x_px, self.unapplied_parent_window_origin_offset_y_px
	self.unapplied_parent_window_origin_offset_x_px, self.unapplied_parent_window_origin_offset_y_px = 0, 0
	local clicked_popup_button = self.clicked_popup_button
	if not clicked_popup_button or window_origin_offset_x == 0 and window_origin_offset_y == 0 then return end
	clicked_popup_button.clicked_button_left_device_px = clicked_popup_button.clicked_button_left_device_px - window_origin_offset_x * clicked_popup_button.device_pixels_per_logical_pixel
	clicked_popup_button.clicked_button_top_device_px = clicked_popup_button.clicked_button_top_device_px - window_origin_offset_y * clicked_popup_button.device_pixels_per_logical_pixel
	local repeat_click_popup = clicked_popup_button.repeat_click_popup
	if repeat_click_popup then repeat_click_popup:set_placement(create_repeat_click_popup_placement(clicked_popup_button)) end
end

local function remember_clicked_popup_button(self, key, x, y)
	--: is(self, AdjacentControls); is(key, String); is(x, Number); is(y, Number)
	--: returns()
	local placed_popup = self.popups_by_key[key]
	if not placed_popup then return end
	local popup = placed_popup.popup
	local scale = popup.window.scale
	local clicked_button_element_path = popup:find_pressable_element_path_at_window_position(x * scale, y * scale)
	local clicked_button_box = clicked_button_element_path and popup:find_element_box_in_window(clicked_button_element_path)
	if not clicked_button_element_path or not clicked_button_box then return end
	forget_clicked_popup_button(self)
	self.clicked_popup_button = { clicked_control_key = key, clicked_element_path = clicked_button_element_path, clicked_button_left_device_px = clicked_button_box.x, clicked_button_top_device_px = clicked_button_box.y, clicked_button_width_device_px = clicked_button_box.width, clicked_button_height_device_px = clicked_button_box.height,
		device_pixels_per_logical_pixel = scale, repeat_click_popup = nil, repeat_click_popup_shows_replaced_window_content = false, pointer_left_repeat_click_popup_at_ms = nil }
end

-- Opens, moves or closes the popup that shows only the clicked button.
local function update_repeat_click_popup(self)
	--: is(self, AdjacentControls)
	--: returns()
	local clicked_popup_button = self.clicked_popup_button
	if not clicked_popup_button then return end
	local pointer_left_repeat_click_popup_at_ms = clicked_popup_button.pointer_left_repeat_click_popup_at_ms
	if not self.are_controls_visible or pointer_left_repeat_click_popup_at_ms and self.options.now_ms() - pointer_left_repeat_click_popup_at_ms >= ROW_RELEASE_DELAY_MS then return forget_clicked_popup_button(self) end
	local control = nil --: is(control, Optional(AdjacentControl))
	for _, one in ipairs(self.controls) do if one.key == clicked_popup_button.clicked_control_key then control = one end end
	if not control then return forget_clicked_popup_button(self) end
	local repeat_click_popup = clicked_popup_button.repeat_click_popup
	if repeat_click_popup and clicked_popup_button.repeat_click_popup_shows_replaced_window_content then
		local popup_with_replacement_content = self.options.replace_popup_content(control, repeat_click_popup, create_repeat_click_pointer_callback(self), clicked_popup_button.clicked_element_path)
		if not popup_with_replacement_content then return forget_clicked_popup_button(self) end
		clicked_popup_button.repeat_click_popup, repeat_click_popup = popup_with_replacement_content, popup_with_replacement_content
	end
	clicked_popup_button.repeat_click_popup_shows_replaced_window_content = false
	local placed_popup = self.popups_by_key[clicked_popup_button.clicked_control_key]
	if not repeat_click_popup and placed_popup and placed_popup.is_position_final and placed_popup.popup:get_box() then
		local clicked_button_box = placed_popup.popup:find_element_box_in_window(clicked_popup_button.clicked_element_path)
		-- It isn't in the control anymore, such as "Edit" after a click on it.
		if not clicked_button_box then return forget_clicked_popup_button(self) end
		if abs(clicked_button_box.x - clicked_popup_button.clicked_button_left_device_px) > 1 or abs(clicked_button_box.y - clicked_popup_button.clicked_button_top_device_px) > 1 then
			open_repeat_click_popup(self)
		end
	end
	local shown_repeat_click_popup = clicked_popup_button.repeat_click_popup
	if shown_repeat_click_popup then shown_repeat_click_popup:draw_if_changed() end
end

local function create_pointer_callback(self, key)
	--: is(self, AdjacentControls)
	--: is(key, String)
	--: returns(attached_popup.PointerEventCallback)
	return function(event_type, x, y, event)
		--: is(event, windows.WindowEvent)
		local pressed = self.pressed_control
		if event_type == "enter" or event_type == "move" then self:notify_pointer_position_in_parent_window(x, y) end
		if event_type == "enter" or event_type == "leave" then
			if event_type == "enter" then self.hovered_control_key, self.pointer_changed_at_ms = key, self.options.now_ms()
			elseif self.hovered_control_key == key then self.hovered_control_key, self.pointer_changed_at_ms = nil, self.options.now_ms() end
			self.options.on_pointer_event(event_type, key, x, y)
		end
		local is_raw = false
		for _, control in ipairs(self.options.list_controls()) do if control.key == key then is_raw = control.receives_raw_pointer_input end end
		if not is_raw then
			if event_type == "press" and event.discriminator == "pointer_button" and event.button == 1 then remember_clicked_popup_button(self, key, x, y) else end
			if event_type == "move" then self.options.on_pointer_event("over", key, x, y) end
			return false
		end
		if event_type == "press" and event.discriminator == "pointer_button" and event.button == 1 then
			local pressed_control = { key = key, x = x, y = y, is_dragged = false } --: is(pressed_control, PressedControl)
			self.pressed_control = pressed_control
			self.options.on_pointer_event("press", key, x, y)
			return true
		elseif event_type == "press" then
			self.options.on_pointer_event("other_press", key, x, y, event)
			return true
		elseif event_type == "move" and pressed then
			if not pressed.is_dragged then
				if max(abs(x - pressed.x), abs(y - pressed.y)) < DRAG_THRESHOLD_PX then return true end
				pressed.is_dragged = true
				self.options.on_pointer_event("drag", pressed.key, pressed.x, pressed.y)
			end
			-- The callback may have called cancel_press().
			if self.pressed_control then self.options.on_pointer_event("move", pressed.key, x, y) end
			return true
		elseif event_type == "release" and pressed then
			self.pressed_control = nil
			self.options.on_pointer_event(pressed.is_dragged and "drop" or "click", pressed.key, x, y, event)
			return true
		end
		return false
	end
end

-- Must be called when the system takes over the drag.
function AdjacentControls:cancel_press()
	--: returns()
	self.pressed_control, self.hovered_control_key = nil, nil
	release_row(self)
end

function AdjacentControls:add_backdrop_areas(backdrop_areas)
	--: is(backdrop_areas, List(backdrop_renderer.BackdropArea))
	--: returns()
	local clicked_popup_button = self.clicked_popup_button
	local repeat_click_popup = clicked_popup_button and clicked_popup_button.repeat_click_popup
	if repeat_click_popup then repeat_click_popup:add_backdrop_areas(backdrop_areas) end
	local keys = {} --: is(keys, List(String))
	for key in pairs(self.popups_by_key) do keys[#keys + 1] = key end
	table.sort(keys)
	for _, key in ipairs(keys) do
		local placed_popup = self.popups_by_key[key]
		if placed_popup then placed_popup.popup:add_backdrop_areas(backdrop_areas) end
	end
end

-- Returns whether the event was for one of the controls.
function AdjacentControls:handle_event(event)
	--: is(event, windows.WindowEvent)
	--: returns(Boolean)
	local clicked_popup_button = self.clicked_popup_button
	local repeat_click_popup = clicked_popup_button and clicked_popup_button.repeat_click_popup
	if repeat_click_popup and repeat_click_popup:handle_event(event) then return true end
	for _, placed_popup in pairs(self.popups_by_key) do
		if placed_popup.popup:handle_event(event) then return true end
	end
	return false
end

-- A popup that is closed under the pointer doesn't report that the pointer left it. One that is opened there reports that it entered.
local function report_pointer_left_closed_popup(self, key)
	--: is(self, AdjacentControls)
	--: is(key, String)
	--: returns()
	if self.hovered_control_key ~= key then return end
	self.hovered_control_key, self.pointer_changed_at_ms = nil, self.options.now_ms()
	self.options.on_pointer_event("leave", key, 0, 0)
end

-- Must be called when the size of the window has changed.
function AdjacentControls:notify_parent_window_size_changed()
	--: returns()
	apply_parent_window_origin_offset(self)
	self.parent_window_size_change_count = self.parent_window_size_change_count + 1
end

function AdjacentControls:close_all_popups()
	--: returns()
	for key, placed_popup in pairs(self.popups_by_key) do
		placed_popup.popup:close()
		report_pointer_left_closed_popup(self, key)
	end
	self.popups_by_key, self.frozen_row, self.row_boxes, self.undrawn_rows = {}, nil, {}, {}
	forget_clicked_popup_button(self)
end

-- The box that the next control of the row is placed beside, and the box that it mustn't overlap. control_box: that of the control's popup.
-- The second one keeps the popup's height, so that a following line of the row goes beyond all of it.
local function find_boxes_for_placing_next_adjacent_control(self, control, placed_popup, control_box)
	--: is(self, AdjacentControls); is(control, AdjacentControl); is(placed_popup, PlacedPopup); is(control_box, popups.DeviceRect)
	--: returns(popups.DeviceRect, popups.DeviceRect)
	local find_size = self.options.find_next_adjacent_control_anchor_size_px
	if not find_size then return control_box, control_box end
	local width_px, height_px = find_size(control)
	if not width_px or not height_px then return control_box, control_box end
	local scale = placed_popup.popup.window.scale
	local width, height = min(control_box.width, width_px * scale), min(control_box.height, height_px * scale)
	return { x = control_box.x, y = control_box.y + control_box.height - height, width = width, height = height }, { x = control_box.x, y = control_box.y, width = width, height = control_box.height }
end

-- Opens, moves and closes controls as needed.
function AdjacentControls:update()
	--: returns()
	-- Something that was opened from a control was just closed. From now on, visibility depends on the pointer again.
	local is_open = self.options.has_open_popup()
	if self.had_open_popup and not is_open then self.pointer_changed_at_ms = self.options.now_ms() end
	self.had_open_popup = is_open
	local should_show, elapsed_ms = should_be_visible(self), self.options.now_ms() - self.pointer_changed_at_ms
	if should_show ~= self.are_controls_visible and elapsed_ms >= (should_show and SHOW_DELAY_MS or HIDE_DELAY_MS) then self.are_controls_visible = should_show end
	local is_control_shown, last_popups = {}, {} --: is(is_control_shown, Set(String)); is(last_popups, Map(String, PlacedPopup))
	local has_new_popup = {} --: is(has_new_popup, Set(String))
	local last_placed_control_by_row_key = {} --: is(last_placed_control_by_row_key, Map(String, AdjacentControl))
	-- For each row up to the current control. row_boxes: the box around the whole row. line_boxes: the box around its last line.
	-- is_row_moving: a control doesn't have its final position yet, so the positions of the following ones aren't known. undrawn_rows: a
	-- control hasn't been drawn yet, so rows beyond this one have to wait.
	local row_boxes, line_boxes = {}, {} --: is(row_boxes, Map(String, popups.DeviceRect)); is(line_boxes, Map(String, popups.DeviceRect))
	local is_row_moving, undrawn_rows = {}, {} --: is(is_row_moving, Set(String)); is(undrawn_rows, Set(String))
	local previous_row_boxes, previous_undrawn_rows = self.row_boxes, self.undrawn_rows --: is(previous_row_boxes, Map(String, popups.DeviceRect)); is(previous_undrawn_rows, Set(String))
	local now_ms = self.options.now_ms()
	if now_ms >= self.next_refresh_at_ms then
		self.controls, self.next_refresh_at_ms, self.is_refresh_pending = self.options.list_controls(), (floor(now_ms / MIN_REFRESH_INTERVAL_MS) + 1) * MIN_REFRESH_INTERVAL_MS, false
	else self.is_refresh_pending = true end
	local frozen, hovered_control_key = self.frozen_row, self.hovered_control_key
	if frozen and (is_open or self.is_hidden or frozen.pointer_left_at_ms and now_ms - frozen.pointer_left_at_ms >= ROW_RELEASE_DELAY_MS) then release_row(self) end
	if hovered_control_key and not is_open and not self.is_hidden then freeze_row(self, hovered_control_key) end
	frozen = self.frozen_row
	if frozen and not hovered_control_key and not frozen.pointer_left_at_ms then frozen.pointer_left_at_ms = now_ms end
	self.placed_controls = list_controls_to_place(self)
	for _, control in ipairs(self.placed_controls) do
		if self.are_controls_visible or control.is_always_visible or frozen and frozen.row_key == get_row_key(control) then
			is_control_shown[control.key] = true
			local existing_popup = self.popups_by_key[control.key]
			if existing_popup and existing_popup.shows_replaced_window_content then
				local popup_with_replacement_content = self.options.replace_popup_content(control, existing_popup.popup, create_pointer_callback(self, control.key), nil)
				if popup_with_replacement_content then existing_popup.popup = popup_with_replacement_content else existing_popup.popup:close() end
				existing_popup.shows_replaced_window_content = false
			end
			if existing_popup and (existing_popup.placement ~= control.placement or existing_popup.popup.is_closed) then
				existing_popup.popup:close()
				report_pointer_left_closed_popup(self, control.key)
				existing_popup = nil
			end
			local anchor_box, row = control.anchor_box, get_row_key(control)
			-- The popup of a control extends over the following ones in its row, and Hyprland sends pointer events to the popup that was
			-- opened last wherever its box is, regardless of its input region. So a control that follows a new one is opened again after
			-- it. Otherwise, a control that existed before, such as one that is visible while the window loads, would be below its
			-- neighbors and receive no clicks.
			if existing_popup and has_new_popup[row] and not anchor_box then
				existing_popup.popup:close()
				self.popups_by_key[control.key], existing_popup = nil, nil
				report_pointer_left_closed_popup(self, control.key)
			end
			local previous_popup, previous_box = last_popups[row], nil --: is(previous_box, Optional(popups.DeviceRect))
			if previous_popup then
				previous_box = previous_popup.popup:get_box()
				local previous_control = last_placed_control_by_row_key[row]
				if previous_box and previous_control and not anchor_box then previous_box = find_boxes_for_placing_next_adjacent_control(self, previous_control, previous_popup, previous_box) end
				-- Place it next to the actual position of the previous one, which is only known when that is drawn, because the compositor
				-- can have moved it at the edge of the screen.
				if not previous_box or not anchor_box and not previous_popup.was_drawn then
					undrawn_rows[row] = true
					continue
				end
			end
			local inner_row_box = nil --: is(inner_row_box, Optional(popups.DeviceRect))
			if control.placement ~= "bottom" and control.placement:find("^bottom") and not anchor_box then
				-- If this update hasn't reached the bottom row yet, use the result of the last one. The row that contains the pointer comes
				-- first.
				local is_reached = last_popups.bottom ~= nil or undrawn_rows.bottom
				if undrawn_rows.bottom or not is_reached and previous_undrawn_rows.bottom then
					undrawn_rows[row] = true
					continue
				end
				inner_row_box = is_reached and row_boxes.bottom or previous_row_boxes.bottom
			elseif not anchor_box then
				-- The row between the control and the window can come later in the order, so use the result of the last update.
				local inner = self.options.find_inner_row(control)
				if inner and previous_undrawn_rows[inner] then
					undrawn_rows[row] = true
					continue
				end
				inner_row_box = inner and previous_row_boxes[inner] or nil
			end
			-- A control that was drawn stays in its line while the pointer is in the row.
			local is_line_kept = existing_popup ~= nil and existing_popup.was_drawn and frozen ~= nil and frozen.row_key == row
			if existing_popup and inner_row_box and (existing_popup.inner_row_y ~= inner_row_box.y or existing_popup.inner_row_height ~= inner_row_box.height) then
				existing_popup.inner_row_y, existing_popup.inner_row_height, existing_popup.has_no_room_below = inner_row_box.y, inner_row_box.height, false
				if not is_line_kept then existing_popup.line_start = nil end
			end
			local row_box, line_box = row_boxes[row], line_boxes[row]
			local is_line_predicted = false
			if existing_popup and not anchor_box and not is_line_kept and not is_row_moving[row] then
				local is_known, predicted_line_start, has_no_room = predict_line(self, existing_popup, control, previous_popup, previous_box, inner_row_box, row_box, line_box)
				if is_known then is_line_predicted, existing_popup.line_start, existing_popup.has_no_room_below = true, predicted_line_start, has_no_room end
			end
			local line_start, has_no_room_below = nil, false --: is(line_start, Optional(String))
			if existing_popup then line_start, has_no_room_below = existing_popup.line_start, existing_popup.has_no_room_below end
			-- A control that follows another one in its line is on the same side of the rows in between.
			if previous_popup and not anchor_box and not line_start then has_no_room_below = previous_popup.has_no_room_below end
			local adjacent_control_line_width_limit_px = previous_box and not anchor_box and LEFT_ALIGNED_PLACEMENTS[control.placement] and self.options.find_adjacent_control_line_width_limit_px(control) or nil
			local does_adjacent_control_exceed_line_width_limit = false
			-- From the sizes, and not from where the popup is, which only the desktop may know.
			if existing_popup and previous_box and not is_line_kept then
				local scale = existing_popup.popup.window.scale
				does_adjacent_control_exceed_line_width_limit = adjacent_control_line_width_limit_px ~= nil and previous_box.x + previous_box.width + (self.options.gap_px + existing_popup.popup.width) * scale > adjacent_control_line_width_limit_px * scale + 1
				if does_adjacent_control_exceed_line_width_limit then line_start = line_start or "after"
				elseif existing_popup.does_adjacent_control_exceed_line_width_limit then line_start = nil end
				existing_popup.does_adjacent_control_exceed_line_width_limit, existing_popup.line_start = does_adjacent_control_exceed_line_width_limit, line_start
			elseif existing_popup then does_adjacent_control_exceed_line_width_limit = existing_popup.does_adjacent_control_exceed_line_width_limit end
			local placement, placement_request = compute_placement(self, control, previous_box, inner_row_box, row_box, line_start, has_no_room_below)
			if existing_popup and existing_popup.parent_window_size_change_count ~= self.parent_window_size_change_count then
				local popup_anchor_x_device_px, popup_anchor_y_device_px = compute_popup_anchor_point(placement)
				if popup_anchor_x_device_px == existing_popup.popup_anchor_x_device_px and popup_anchor_y_device_px == existing_popup.popup_anchor_y_device_px then existing_popup.parent_window_size_change_count = self.parent_window_size_change_count
				else
					existing_popup.popup:close()
					self.popups_by_key[control.key], existing_popup = nil, nil
					report_pointer_left_closed_popup(self, control.key)
				end
			end
			local must_move = existing_popup ~= nil and has_different_placement(existing_popup, placement)
			if existing_popup and anchor_box then existing_popup.is_position_final = true
			elseif existing_popup and not must_move and not is_row_moving[row] and existing_popup.popup:is_placement_confirmed() then
				local current_box = existing_popup.popup:get_box()
				if current_box and not is_line_kept and not is_line_predicted then
					line_start, has_no_room_below = choose_line(current_box, line_start, has_no_room_below, previous_box ~= nil, inner_row_box, row_box, line_box)
				end
				if has_no_room_below ~= existing_popup.has_no_room_below or line_start ~= existing_popup.line_start then
					existing_popup.has_no_room_below, existing_popup.line_start = has_no_room_below, line_start
					placement, placement_request = compute_placement(self, control, previous_box, inner_row_box, row_box, line_start, has_no_room_below)
					must_move = has_different_placement(existing_popup, placement)
				elseif current_box then existing_popup.is_position_final = true end
			end
			self.options.on_popup_placement_chosen(placement_request, placement)
			if existing_popup and must_move then
				is_row_moving[row] = true
				if existing_popup.was_drawn then
					existing_popup.offset_x, existing_popup.offset_y, existing_popup.gravity = placement.offset_x or 0, placement.offset_y or 0, placement.gravity
					existing_popup.popup:set_placement(placement)
				else
					-- A popup that hasn't been drawn can't be moved (xdg_popup.reposition), so open it again at the right position.
					existing_popup.popup:close()
					self.popups_by_key[control.key], existing_popup = nil, nil
					report_pointer_left_closed_popup(self, control.key)
				end
			end
			if not existing_popup then
				local open_popup = self.options.open_popup(control, placement, create_pointer_callback(self, control.key), nil)
				if open_popup then
					has_new_popup[row] = true
					local popup_anchor_x_device_px, popup_anchor_y_device_px = compute_popup_anchor_point(placement)
					local placed_popup = { shows_replaced_window_content = false, popup_anchor_x_device_px = popup_anchor_x_device_px, popup_anchor_y_device_px = popup_anchor_y_device_px, parent_window_size_change_count = self.parent_window_size_change_count, does_adjacent_control_exceed_line_width_limit = does_adjacent_control_exceed_line_width_limit, inner_row_y = inner_row_box and inner_row_box.y, inner_row_height = inner_row_box and inner_row_box.height, has_no_room_below = has_no_room_below, line_start = line_start, is_position_final = false, was_drawn = false, popup = open_popup, placement = control.placement, offset_x = placement.offset_x or 0, offset_y = placement.offset_y or 0, gravity = placement.gravity } --: is(placed_popup, PlacedPopup)
					existing_popup = placed_popup
					self.popups_by_key[control.key] = existing_popup
				end
			end
			if not (existing_popup and existing_popup.was_drawn) then undrawn_rows[row] = true end
			if existing_popup then
				last_popups[row], last_placed_control_by_row_key[row] = existing_popup, control
				local current_box = existing_popup.popup:get_box()
				if not existing_popup.is_position_final or not existing_popup.popup:is_placement_confirmed() then is_row_moving[row] = true end
				-- While the size of a control changes, its box isn't known. The rows beyond keep their position.
				if not current_box then undrawn_rows[row] = true end
				if current_box and not anchor_box then
					local _, occupied_box = find_boxes_for_placing_next_adjacent_control(self, control, existing_popup, current_box)
					row_boxes[row] = unite_rects(row_box, occupied_box)
					line_boxes[row] = line_start and occupied_box or unite_rects(line_box, occupied_box)
				end
			end
		end
	end
	if frozen then
		-- A change of the last one's width doesn't move any others.
		for i, key in ipairs(frozen.control_keys) do
			local placed_popup = self.popups_by_key[key]
			if placed_popup then placed_popup.popup:hold_width(i < #frozen.control_keys) end
		end
	end
	for key, placed_popup in pairs(self.popups_by_key) do
		if not is_control_shown[key] then
			placed_popup.popup:close()
			self.popups_by_key[key] = nil
			report_pointer_left_closed_popup(self, key)
		end
	end
	self.row_boxes, self.undrawn_rows = row_boxes, undrawn_rows
	-- At the edge of the screen, the compositor has to move the whole row and not one control onto another.
	local used_width_by_placement = {} --: is(used_width_by_placement, Map(String, Number))
	for i = #self.placed_controls, 1, -1 do
		local control = self.placed_controls[i]
		local placed_popup = control and self.popups_by_key[control.key]
		if control and placed_popup and LEFT_ALIGNED_PLACEMENTS[control.placement] and not control.anchor_box then
			local used_width = used_width_by_placement[control.placement] or 0
			if placed_popup.was_drawn then placed_popup.popup:set_trailing_space(used_width) end
			-- A new line has its own space.
			used_width_by_placement[control.placement] = placed_popup.line_start and 0 or used_width + placed_popup.popup.width + self.options.gap_px
		end
	end
end

function AdjacentControls:show_popups()
	--: returns()
	self:update()
	for _, placed_popup in pairs(self.popups_by_key) do
		if placed_popup.is_position_final then
			-- Asked before it draws: afterwards it can't until the compositor says that the frame was shown, and that may be the last event, on
			-- which update() has to see that it's drawn to place the controls that follow it.
			local could_draw_frame = placed_popup.popup:get_box() ~= nil
			placed_popup.popup:draw_if_changed()
			if could_draw_frame then placed_popup.was_drawn = true end
		end
	end
	update_repeat_click_popup(self)
end

function AdjacentControls:is_drawn()
	--: returns(Boolean)
	for _, placed_popup in pairs(self.popups_by_key) do if placed_popup.is_position_final and not placed_popup.popup:is_drawn() then return false end end
	return true
end

function AdjacentControls:get_ms_until_next_event()
	--: returns(Optional(Number))
	local min_ms = nil --: is(min_ms, Optional(Number))
	local should_show = should_be_visible(self)
	if should_show ~= self.are_controls_visible then min_ms = max(0, self.pointer_changed_at_ms + (should_show and SHOW_DELAY_MS or HIDE_DELAY_MS) - self.options.now_ms()) end
	if self.is_refresh_pending then min_ms = min(min_ms or MIN_REFRESH_INTERVAL_MS, max(0, self.next_refresh_at_ms - self.options.now_ms())) end
	local clicked_popup_button = self.clicked_popup_button
	local pointer_left_repeat_click_popup_at_ms = clicked_popup_button and clicked_popup_button.pointer_left_repeat_click_popup_at_ms
	if pointer_left_repeat_click_popup_at_ms then min_ms = min(min_ms or ROW_RELEASE_DELAY_MS, max(0, pointer_left_repeat_click_popup_at_ms + ROW_RELEASE_DELAY_MS - self.options.now_ms())) end
	local repeat_click_popup = clicked_popup_button and clicked_popup_button.repeat_click_popup
	local repeat_click_popup_ms = repeat_click_popup and repeat_click_popup:get_ms_until_next_event()
	if repeat_click_popup_ms then min_ms = min(min_ms or repeat_click_popup_ms, repeat_click_popup_ms) end
	local frozen_row = self.frozen_row
	local pointer_left_at_ms = frozen_row and frozen_row.pointer_left_at_ms
	if pointer_left_at_ms then min_ms = min(min_ms or ROW_RELEASE_DELAY_MS, max(0, pointer_left_at_ms + ROW_RELEASE_DELAY_MS - self.options.now_ms())) end
	for _, placed_popup in pairs(self.popups_by_key) do
		local popup_ms = placed_popup.popup:get_ms_until_next_event()
		if not placed_popup.is_position_final then popup_ms = min(popup_ms or UNPLACED_CHECK_INTERVAL_MS, UNPLACED_CHECK_INTERVAL_MS) end
		if popup_ms then min_ms = min(min_ms or popup_ms, popup_ms) end
	end
	return min_ms
end

function AdjacentControls:close()
	--: returns()
	self:close_all_popups()
end

M.AdjacentControls = AdjacentControls

return M
