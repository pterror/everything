-- Turns the server's pointer and touch events (X Input Extension 2.2) into the events of a window and its popups.
local data_exchange = require("window.data_exchange")
local pointer_devices = require("x11.pointer_devices")
local popups = require("x11.popup")
local window_surfaces = require("x11.window_surface")
local windows = require("window.window")
local wire = require("x11.wire_format")

local read_u8, read_u16, read_u32, read_fixed = wire.read_u8, wire.read_u16, wire.read_u32, wire.read_fixed_16_16
local EVENT_TYPES = pointer_devices.XI_EVENT_TYPES

--: local X11Popup = popups.X11Popup
--: local X11Surface = window_surfaces.X11Surface
--: X11PointerTarget = { target_surface = X11Surface, target_popup = Optional(X11Popup) }
-- Follows the pointer or the finger of the last press until that is released, for dragging, or for moving or resizing the window.
-- takes_over_events: Whether the window receives no events meanwhile.
-- follow_position: Receives the position in the root window in device pixels, and the server's time.
--: PressFollower = {
--:   takes_over_events = Boolean, follow_position = Function({ Number, Number, Number }, {}), finish_following = Function({}, {}),
--: }
--: is_data_type(PressFollower)
-- pressed_root_x, pressed_root_y: Where it was pressed, in device pixels of the root window.
-- pressed_button: nil if a finger was used.
--: LastPress = {
--:   pressed_root_x = Number, pressed_root_y = Number, server_press_time = Number, pressed_button = Optional(Number),
--:   pressed_touch_id = Optional(Number), press_device_id = Number, pressed_target = X11PointerTarget,
--: }
-- find_target(window_id): Returns nil if it's neither the window nor an open popup.
-- get_window_position_correction(): Returns how far the window will have moved once the server has processed what was requested.
-- find_pinned_origin(x, y): Receives the window's position in the root window at the time of the event. Returns nil for an ordinary window.
-- is_input_grabbed(): Returns whether this program holds the pointer, for menus, dragging or reporting presses outside of a window.
-- before_press_event: Called before the event of each press. on_press_outside: Called for presses outside of the program while the input is grabbed.
--: X11PointerInputOptions = {
--:   input_devices = pointer_devices.X11PointerDevices, find_target = Function({ Number }, { Optional(X11PointerTarget) }),
--:   emit_pointer_event = Function({ windows.WindowEvent }, {}), get_event_modifiers = Function({}, { data_exchange.PressedModifiers }),
--:   get_window_position_correction = Function({}, { Number, Number }),
--:   find_pinned_origin = Function({ Number, Number }, { Optional(windows.PinnedWindowOrigin) }), is_input_grabbed = Function({}, { Boolean }),
--:   before_press_event = Function({ LastPress }, {}), on_press_outside = Function({}, {}),
--: }
--: is_data_type(X11PointerInputOptions)

local M = {}

local CROSSING_MODE_GRAB, CROSSING_DETAIL_INFERIOR = 1, 2
-- The buttons of windows.PointerButtonEvent by X11 button. 4 to 7 are wheel steps.
local BUTTON_NUMBERS = { 1, 2, 3, [8] = 4, [9] = 5 } --: is(BUTTON_NUMBERS, Map(Number, Number))
local WHEEL_STEPS_BY_BUTTON = { [4] = { 0, -1 }, [5] = { 0, 1 }, [6] = { -1, 0 }, [7] = { 1, 0 } }
--: is(WHEEL_STEPS_BY_BUTTON, Map(Number, List(Number)))
-- The distance of a wheel step, as compositors report it.
local LOGICAL_PIXELS_PER_STEP = 15

-- touch_targets: What each finger has touched, by the id of the touch. All its events go there.
-- pointer_target: What the pointer is on, as reported to the window. While a button is pressed, it stays the same.
-- pressed_button_count: Without the buttons of the wheel.
-- last_press: nil if the button or finger was released, or if the window manager has taken it over.
local X11PointerInput = {}
X11PointerInput.__index = X11PointerInput

local function emit(self, event)
	--: is(self, X11PointerInput); is(event, windows.WindowEvent)
	--: returns()
	self.options.emit_pointer_event(event)
end

-- Returns nil if the pointer is on no surface of the window, or on a popup that was closed.
function X11PointerInput:get_pointer_target()
	--: returns(Optional(X11PointerTarget))
	local target = self.pointer_target
	if target and target.target_popup and target.target_popup.is_popup_closed then return nil end
	return target
end

-- Returns the position of an event in its surface.
function X11PointerInput:read_position(event, target)
	--: is(event, String); is(target, X11PointerTarget)
	--: returns(Number, Number)
	local x, y = read_fixed(event, 40), read_fixed(event, 44)
	if target.target_popup then return x, y end
	local correction_x, correction_y = self.options.get_window_position_correction()
	return x - correction_x, y - correction_y
end

local function is_inside(target, x, y)
	--: is(target, X11PointerTarget); is(x, Number); is(y, Number)
	--: returns(Boolean)
	return x >= 0 and y >= 0 and x < target.target_surface.device_width and y < target.target_surface.device_height
end

-- target: nil: The pointer isn't on the window anymore.
function X11PointerInput:set_pointer_target(target)
	--: is(target, Optional(X11PointerTarget))
	--: returns()
	local old_target = self:get_pointer_target()
	if old_target and target and old_target.target_surface == target.target_surface then return end
	self.pointer_target = target
	if old_target then emit(self, { discriminator = "pointer_leave", popup = old_target.target_popup }) end
end

-- time_ms: nil if the pointer has only entered.
function X11PointerInput:report_pointer_position(event, target, time_ms)
	--: is(event, String); is(target, X11PointerTarget); is(time_ms, Optional(Number))
	--: returns()
	local x, y = self:read_position(event, target)
	local origin = nil --: is(origin, Optional(windows.PinnedWindowOrigin))
	if not target.target_popup then
		origin = self.options.find_pinned_origin(read_fixed(event, 32) - read_fixed(event, 40), read_fixed(event, 36) - read_fixed(event, 44))
	end
	emit(self, { discriminator = "pointer_move", x = x, y = y, time_ms = time_ms, popup = target.target_popup,
		origin = origin })
end

function X11PointerInput:handle_crossing(event, is_entering)
	--: is(event, String); is(is_entering, Boolean)
	--: returns()
	local is_grab_start = read_u8(event, 18) == CROSSING_MODE_GRAB
	if read_u8(event, 19) == CROSSING_DETAIL_INFERIOR or is_grab_start and self.options.is_input_grabbed() then return end
	if is_entering then self.options.input_devices:refresh_devices() end
	-- Another program has taken the pointer, so the release isn't reported.
	if is_grab_start and not is_entering then self:forget_press() end
	if self.pressed_button_count > 0 then return end
	local target = self.options.find_target(read_u32(event, 24))
	if is_entering and target then
		self:set_pointer_target(target)
		self:report_pointer_position(event, target, nil)
	elseif not is_entering and self.pointer_target and target and target.target_surface == self.pointer_target.target_surface then
		self:set_pointer_target(nil)
	end
end

function X11PointerInput:handle_motion(event)
	--: is(event, String)
	--: returns()
	local time_ms, scrolling = read_u32(event, 12), self.options.input_devices:take_scrolling(event)
	local target = self.options.find_target(read_u32(event, 24))
	if scrolling then
		if not target then return end
		self:set_pointer_target(target)
		local x, y = self:read_position(event, target)
		local steps_x, steps_y, is_wheel = scrolling.scrolled_steps_x, scrolling.scrolled_steps_y, scrolling.device_scroll_source == "wheel"
		local pixels_per_step = LOGICAL_PIXELS_PER_STEP * target.target_surface.scale
		emit(self, { discriminator = "scroll", x = x, y = y, delta_x = (steps_x or 0) * pixels_per_step,
			delta_y = (steps_y or 0) * pixels_per_step, popup = target.target_popup, steps_x = is_wheel and steps_x or nil,
			steps_y = is_wheel and steps_y or nil, source = scrolling.device_scroll_source, has_ended_x = not is_wheel and steps_x == 0 or nil,
			has_ended_y = not is_wheel and steps_y == 0 or nil, time_ms = time_ms })
		return
	end
	local follower = self.press_follower
	if follower then
		follower.follow_position(read_fixed(event, 32), read_fixed(event, 36), time_ms)
		if follower.takes_over_events then return end
	end
	if self.pressed_button_count == 0 or not self:get_pointer_target() then self:set_pointer_target(target) end
	if target then self:report_pointer_position(event, target, time_ms) end
end

function X11PointerInput:handle_button(event, is_pressed)
	--: is(event, String); is(is_pressed, Boolean)
	--: returns()
	local x11_button, time_ms, options = read_u32(event, 16), read_u32(event, 12), self.options
	local target, button, wheel_steps = options.find_target(read_u32(event, 24)), BUTTON_NUMBERS[x11_button], WHEEL_STEPS_BY_BUTTON[x11_button]
	if wheel_steps then
		-- Devices with an axis for scrolling also send these for programs that don't know it.
		if not is_pressed or not target or options.input_devices:has_scroll_axis(event) then return end
		local x, y = self:read_position(event, target)
		local steps_x, steps_y = wheel_steps[1] or 0, wheel_steps[2] or 0
		local pixels_per_step = LOGICAL_PIXELS_PER_STEP * target.target_surface.scale
		emit(self, { discriminator = "scroll", x = x, y = y, delta_x = steps_x * pixels_per_step,
			delta_y = steps_y * pixels_per_step, popup = target.target_popup, steps_x = steps_x ~= 0 and steps_x or nil,
			steps_y = steps_y ~= 0 and steps_y or nil, source = "wheel", time_ms = time_ms })
		return
	end
	local follower = self.press_follower
	if follower and not is_pressed then
		self:forget_press()
		follower.finish_following()
		if follower.takes_over_events then return end
	elseif follower and follower.takes_over_events then
		return
	end
	if not target then
		if is_pressed then options.on_press_outside() else self.pressed_button_count = math.max(0, self.pressed_button_count - 1) end
		return
	end
	self.pressed_button_count = math.max(0, self.pressed_button_count + (is_pressed and 1 or -1))
	if is_pressed then
		if self.pressed_button_count == 1 then self:set_pointer_target(target) end
		local press = { pressed_root_x = read_fixed(event, 32), pressed_root_y = read_fixed(event, 36), server_press_time = time_ms,
			pressed_button = x11_button, pressed_touch_id = nil, press_device_id = read_u16(event, 10), pressed_target = target }
		--: is(press, LastPress)
		self.last_press = press
		options.before_press_event(press)
	elseif self.pressed_button_count == 0 then
		self.last_press = nil
	end
	local x, y = self:read_position(event, target)
	local modifiers = options.get_event_modifiers()
	if button then
		emit(self, { discriminator = "pointer_button", button = button, is_pressed = is_pressed, x = x, y = y, time_ms = time_ms,
			is_shift_pressed = modifiers.is_shift_pressed, is_ctrl_pressed = modifiers.is_ctrl_pressed, is_alt_pressed = modifiers.is_alt_pressed,
			is_super_pressed = modifiers.is_super_pressed, popup = target.target_popup })
	end
	-- The pointer can have left the surface while the button was pressed. If it's on another one, an event of that follows.
	if not is_pressed and self.pressed_button_count == 0 and not is_inside(target, x, y) then self:set_pointer_target(nil) end
end

-- The server's times wrap around after 2^32 ms. Those of touch events don't.
function X11PointerInput:unwrap_time(time_ms)
	--: is(time_ms, Number)
	--: returns(Number)
	local last_time_ms = self.last_touch_time_ms
	local unwrapped = last_time_ms and last_time_ms + (time_ms - last_time_ms + 2 ^ 31) % 2 ^ 32 - 2 ^ 31 or time_ms
	self.last_touch_time_ms = unwrapped
	return unwrapped
end

function X11PointerInput:handle_touch(event, event_type)
	--: is(event, String); is(event_type, Number)
	--: returns()
	local id, time_ms, options = read_u32(event, 16), self:unwrap_time(read_u32(event, 12)), self.options
	local touched_target, follower, press = self.touch_targets[id], self.press_follower, self.last_press
	local is_followed = follower ~= nil and press ~= nil and press.pressed_touch_id == id
	if event_type == EVENT_TYPES.touch_begin then
		local target = options.find_target(read_u32(event, 24))
		if not target then return end
		local new_press = { pressed_root_x = read_fixed(event, 32), pressed_root_y = read_fixed(event, 36),
			server_press_time = read_u32(event, 12), pressed_button = nil, pressed_touch_id = id, press_device_id = read_u16(event, 10),
			pressed_target = target }
		--: is(new_press, LastPress)
		self.last_press = new_press
		options.before_press_event(new_press)
		touched_target = target
		self.touch_targets[id] = target
	end
	if not touched_target then return end
	local x, y = self:read_position(event, touched_target)
	local popup, modifiers = touched_target.target_popup, options.get_event_modifiers()
	local is_end = event_type == EVENT_TYPES.touch_end
	if is_end then
		self.touch_targets[id] = nil
		if press and press.pressed_touch_id == id then self:forget_press() end
	end
	if is_followed and follower then
		if is_end then follower.finish_following() else
			follower.follow_position(read_fixed(event, 32), read_fixed(event, 36), read_u32(event, 12))
		end
		if follower.takes_over_events then return end
	end
	if popup and popup.is_popup_closed then return end
	if event_type == EVENT_TYPES.touch_update then
		emit(self, { discriminator = "touch_move", id = id, x = x, y = y, time_ms = time_ms, popup = popup })
	elseif is_end then
		emit(self, { discriminator = "touch_up", id = id, x = x, y = y, time_ms = time_ms,
			is_shift_pressed = modifiers.is_shift_pressed, is_ctrl_pressed = modifiers.is_ctrl_pressed, is_alt_pressed = modifiers.is_alt_pressed,
			is_super_pressed = modifiers.is_super_pressed, popup = popup })
	else
		emit(self, { discriminator = "touch_down", id = id, x = x, y = y, time_ms = time_ms,
			is_shift_pressed = modifiers.is_shift_pressed, is_ctrl_pressed = modifiers.is_ctrl_pressed, is_alt_pressed = modifiers.is_alt_pressed,
			is_super_pressed = modifiers.is_super_pressed, popup = popup })
	end
end

-- Handles a pointer or touch event of XInput 2. Returns false for others.
function X11PointerInput:handle_device_event(event, event_type)
	--: is(event, String); is(event_type, Number)
	--: returns(Boolean)
	if event_type == EVENT_TYPES.motion then
		self:handle_motion(event)
	elseif event_type == EVENT_TYPES.button_press or event_type == EVENT_TYPES.button_release then
		self:handle_button(event, event_type == EVENT_TYPES.button_press)
	elseif event_type == EVENT_TYPES.enter or event_type == EVENT_TYPES.leave then
		self:handle_crossing(event, event_type == EVENT_TYPES.enter)
	elseif event_type == EVENT_TYPES.touch_begin or event_type == EVENT_TYPES.touch_update or event_type == EVENT_TYPES.touch_end then
		self:handle_touch(event, event_type)
	elseif event_type == EVENT_TYPES.device_changed then
		self.options.input_devices:refresh_devices()
	else
		return false
	end
	return true
end

-- Returns the last press if it's still held, or nil.
function X11PointerInput:get_held_press()
	--: returns(Optional(LastPress))
	return self.last_press
end

-- Call this when the window manager or another program takes over the press.
function X11PointerInput:forget_press()
	--: returns()
	self.last_press, self.pressed_button_count, self.press_follower = nil, 0, nil
end

-- Lets the follower have the held press until it's released. If it takes over the events, the pointer leaves, or the touch is canceled.
function X11PointerInput:set_press_follower(press_follower)
	--: is(press_follower, PressFollower)
	--: returns()
	self.press_follower = press_follower
	local press = self.last_press
	if not press or not press_follower.takes_over_events then return end
	self:set_pointer_target(nil)
	local touch_id, popup = press.pressed_touch_id, press.pressed_target.target_popup
	if touch_id and not (popup and popup.is_popup_closed) then emit(self, { discriminator = "touch_cancel", id = touch_id, popup = popup }) end
end

-- Ends everything without a release: the pointer leaves, and the touches are canceled.
function X11PointerInput:cancel()
	--: returns()
	self:forget_press()
	self:set_pointer_target(nil)
	local ids, touch_targets = {}, self.touch_targets --: is(ids, List(Number))
	self.touch_targets = {}
	for id in pairs(touch_targets) do ids[#ids + 1] = id end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local touched_target = touch_targets[id]
		local popup = touched_target and touched_target.target_popup
		if not popup or not popup.is_popup_closed then
			emit(self, { discriminator = "touch_cancel", id = id, popup = popup })
		end
	end
end

function M.create_pointer_input(options)
	--: is(options, X11PointerInputOptions)
	--: returns(X11PointerInput)
	local self = setmetatable({ options = options, pointer_target = nil, pressed_button_count = 0, last_press = nil, press_follower = nil,
		touch_targets = {}, last_touch_time_ms = nil }, X11PointerInput)
	--: is(self.pointer_target, Optional(X11PointerTarget)); is(self.last_press, Optional(LastPress))
	--: is(self.press_follower, Optional(PressFollower)); is(self.touch_targets, Map(Number, X11PointerTarget))
	--: is(self.last_touch_time_ms, Optional(Number))
	return self
end

M.X11PointerInput = X11PointerInput

return M
