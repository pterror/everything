-- The pointers of the X server (X Input Extension 2.2, https://www.x.org/releases/X11R7.7/doc/inputproto/XI2proto.txt): which events a
-- window receives, and how far a wheel or touchpad scrolled.
--
-- A device reports scrolling as the absolute position of an axis that only grows or shrinks. So this keeps the last position of each axis.
-- It reads them again when the pointer enters a window, because other windows received the scrolling before.
local bit = require("bit")
local server_connections = require("x11.server_connection")
local windows = require("window.window")
local wire = require("x11.wire_format")

local band, rshift = bit.band, bit.rshift
local u16, u32, read_u8, read_u16, read_u32 = wire.u16, wire.u32, wire.read_u8, wire.read_u16, wire.read_u32
local read_fixed_32_32 = wire.read_fixed_32_32

--: local X11ServerConnection = server_connections.X11ServerConnection
-- last_axis_position: nil until it's known.
--: ScrollAxis = { is_horizontal_axis = Boolean, axis_units_per_step = Number, last_axis_position = Optional(Number) }
-- scrolled_steps_x, scrolled_steps_y: nil if that axis didn't take part, and 0 if scrolling in this direction has ended.
-- device_scroll_source: "wheel" or "finger".
--: DeviceScrolling = {
--:   scrolled_steps_x = Optional(Number), scrolled_steps_y = Optional(Number), device_scroll_source = windows.ScrollSource,
--: }

local M = {}

M.XI_EVENT_TYPES = { device_changed = 1, key_press = 2, key_release = 3, button_press = 4, button_release = 5, motion = 6, enter = 7, leave = 8,
	focus_in = 9, focus_out = 10, touch_begin = 18, touch_update = 19, touch_end = 20 }
local EVENT_TYPES = M.XI_EVENT_TYPES
-- A flag of key events.
M.KEY_REPEAT_FLAG = 0x10000

local LIST_INPUT_DEVICES, XI_SELECT_EVENTS, XI_QUERY_VERSION, XI_QUERY_DEVICE, XI_GRAB_DEVICE, XI_UNGRAB_DEVICE = 2, 46, 47, 48, 51, 52
local ALL_DEVICES, ALL_MASTER_DEVICES, MASTER_POINTER = 0, 1, 1
local SCROLL_CLASS, VALUATOR_CLASS, HORIZONTAL_SCROLLING = 3, 2, 2
-- In a device event: the numbers of buttons_len, valuators_len and sourceid, and where the buttons begin.
local BUTTON_MASK_WORDS_OFFSET, VALUATOR_MASK_WORDS_OFFSET, SOURCE_DEVICE_OFFSET, BUTTON_MASK_OFFSET = 48, 50, 52, 80

-- scroll_axes_by_device: By device id and axis number.
-- master_pointer_id, master_keyboard_id: The devices that combine all physical pointers and keyboards. 0 until they're known.
local X11PointerDevices = {}
X11PointerDevices.__index = X11PointerDevices

-- Selects the events of a window. is_touch_reported: Otherwise the server converts touches to pointer events.
function X11PointerDevices:select_window_events(window_id, is_touch_reported)
	--: is(window_id, Number); is(is_touch_reported, Boolean)
	--: returns()
	local mask = 0
	for _, name in ipairs({ "device_changed", "key_press", "key_release", "button_press", "button_release", "motion", "enter", "leave",
		"focus_in", "focus_out" }) do mask = mask + 2 ^ (EVENT_TYPES[name] or 0) end
	if is_touch_reported then mask = mask + 2 ^ EVENT_TYPES.touch_begin + 2 ^ EVENT_TYPES.touch_update + 2 ^ EVENT_TYPES.touch_end end
	self.connection:send_request(self.opcode, XI_SELECT_EVENTS, u32(window_id) .. u16(1) .. u16(0) .. u16(ALL_MASTER_DEVICES) .. u16(1)
		.. u32(mask))
end

function X11PointerDevices:read_devices(reply)
	--: is(reply, String)
	--: returns()
	local offset = 32
	self.scroll_axes_by_device = {}
	for _ = 1, read_u16(reply, 8) do
		local device_id, class_count, name_bytes = read_u16(reply, offset), read_u16(reply, offset + 6), read_u16(reply, offset + 8)
		if read_u16(reply, offset + 2) == MASTER_POINTER and self.master_pointer_id == 0 then
			self.master_pointer_id, self.master_keyboard_id = device_id, read_u16(reply, offset + 4)
		end
		offset = offset + 12 + name_bytes + (4 - name_bytes % 4) % 4
		local positions, axes = {}, {} --: is(positions, Map(Number, Number)); is(axes, Map(Number, ScrollAxis))
		for _ = 1, class_count do
			local class_type, axis_number = read_u16(reply, offset), read_u16(reply, offset + 6)
			if class_type == VALUATOR_CLASS then
				positions[axis_number] = read_fixed_32_32(reply, offset + 28)
			elseif class_type == SCROLL_CLASS then
				local axis = { is_horizontal_axis = read_u16(reply, offset + 8) == HORIZONTAL_SCROLLING,
					axis_units_per_step = read_fixed_32_32(reply, offset + 16), last_axis_position = nil }
				--: is(axis, ScrollAxis)
				if axis.axis_units_per_step ~= 0 then axes[axis_number] = axis end
			end
			offset = offset + math.max(1, read_u16(reply, offset + 2)) * 4
		end
		for axis_number, axis in pairs(axes) do axis.last_axis_position = positions[axis_number] end
		self.scroll_axes_by_device[device_id] = axes
	end
end

-- Reads the devices and the positions of their axes. Call this when the pointer enters and when a device has changed.
function X11PointerDevices:refresh_devices()
	--: returns()
	self.connection:request_reply(self.opcode, XI_QUERY_DEVICE, u16(ALL_DEVICES) .. u16(0), function(reply)
		if reply then self:read_devices(reply) end
	end)
end

-- XInput 2 doesn't tell which devices are touchpads, but version 1 does.
function X11PointerDevices:find_touchpads()
	--: returns()
	local touchpad_atom = self.connection:get_atom("TOUCHPAD")
	self.connection:request_reply(self.opcode, LIST_INPUT_DEVICES, "", function(reply)
		if not reply then return end
		self.touchpad_ids = {}
		for index = 0, read_u8(reply, 8) - 1 do
			local offset = 32 + index * 8
			if read_u32(reply, offset) == touchpad_atom then self.touchpad_ids[read_u8(reply, offset + 4)] = true end
		end
	end)
end

-- Returns the scrolling in a motion event, or nil if it only moves the pointer.
function X11PointerDevices:take_scrolling(motion_event)
	--: is(motion_event, String)
	--: returns(Optional(DeviceScrolling))
	local device_id = read_u16(motion_event, SOURCE_DEVICE_OFFSET)
	local axes = self.scroll_axes_by_device[device_id]
	if not axes then return nil end
	local valuator_mask_offset = BUTTON_MASK_OFFSET + read_u16(motion_event, BUTTON_MASK_WORDS_OFFSET) * 4
	local valuator_mask_bytes = read_u16(motion_event, VALUATOR_MASK_WORDS_OFFSET) * 4
	local value_offset = valuator_mask_offset + valuator_mask_bytes
	local steps_x, steps_y = nil, nil --: is(steps_x, Optional(Number)); is(steps_y, Optional(Number))
	for axis_number = 0, valuator_mask_bytes * 8 - 1 do
		if band(rshift(read_u8(motion_event, valuator_mask_offset + math.floor(axis_number / 8)), axis_number % 8), 1) == 1 then
			local axis, position = axes[axis_number], read_fixed_32_32(motion_event, value_offset)
			value_offset = value_offset + 8
			if axis then
				local steps = (position - (axis.last_axis_position or position)) / axis.axis_units_per_step
				axis.last_axis_position = position
				if axis.is_horizontal_axis then steps_x = (steps_x or 0) + steps else steps_y = (steps_y or 0) + steps end
			end
		end
	end
	if not steps_x and not steps_y then return nil end
	return { scrolled_steps_x = steps_x, scrolled_steps_y = steps_y, device_scroll_source = self.touchpad_ids[device_id] and "finger" or "wheel" }
end

-- Returns whether the device of an event reports scrolling with an axis. Then its button events for scrolling have to be ignored.
function X11PointerDevices:has_scroll_axis(device_event)
	--: is(device_event, String)
	--: returns(Boolean)
	local axes = self.scroll_axes_by_device[read_u16(device_event, SOURCE_DEVICE_OFFSET)]
	return axes ~= nil and next(axes) ~= nil
end

-- Sends all events of a device to this window, also those outside of this program. is_own_window_preferred: Other windows of this connection
-- still receive their own. on_grabbed is called with whether the server has allowed it.
function X11PointerDevices:grab_device(window_id, master_device_id, event_type_names, is_own_window_preferred, on_grabbed)
	--: is(window_id, Number); is(master_device_id, Number); is(event_type_names, List(String)); is(is_own_window_preferred, Boolean)
	--: is(on_grabbed, Function({ Boolean }, {}))
	--: returns()
	local mask = 0
	for _, name in ipairs(event_type_names) do mask = mask + 2 ^ (EVENT_TYPES[name] or 0) end
	-- Without a cursor, the pointer has that of the window.
	self.connection:request_reply(self.opcode, XI_GRAB_DEVICE, u32(window_id) .. u32(0) .. u32(0) .. u16(master_device_id)
		.. string.char(1, 1, is_own_window_preferred and 1 or 0, 0) .. u16(1) .. u32(mask), function(reply)
			on_grabbed(reply ~= nil and read_u8(reply, 8) == 0)
		end)
end

-- Ends a grab of this program, also the one that the server starts with each press.
function X11PointerDevices:ungrab_device(master_device_id)
	--: is(master_device_id, Number)
	--: returns()
	self.connection:send_request(self.opcode, XI_UNGRAB_DEVICE, u32(0) .. u16(master_device_id) .. u16(0))
end

-- Waits for the server. Returns nil and an error message if it's too old.
function M.create_pointer_devices(connection)
	--: is(connection, X11ServerConnection)
	--: returns(Optional(X11PointerDevices), Optional(String))
	local opcode = connection:get_extension_opcode("XInputExtension")
	local version = opcode ~= 0 and connection:wait_for_reply(opcode, XI_QUERY_VERSION, u16(2) .. u16(2)) or nil
	if not version then return nil, "the X server lacks the extension XInput 2" end
	local self = setmetatable({ connection = connection, opcode = opcode, scroll_axes_by_device = {}, touchpad_ids = {},
		master_pointer_id = 0, master_keyboard_id = 0 }, X11PointerDevices)
	--: is(self.scroll_axes_by_device, Map(Number, Map(Number, ScrollAxis))); is(self.touchpad_ids, Map(Number, Boolean))
	self:find_touchpads()
	self:refresh_devices()
	return self, nil
end

M.X11PointerDevices = X11PointerDevices

return M
