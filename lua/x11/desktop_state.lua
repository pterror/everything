-- What an X11 desktop tells all programs, and its changes: the scale, the monitors and their work areas, the current workspace, and which
-- window manager and compositing manager run (Extended Window Manager Hints 1.5,
-- https://specifications.freedesktop.org/wm-spec/latest/).
--
-- X11 has one scale for the whole display. Logical pixels are device pixels of the root window, divided by it.
local display_settings = require("x11.display_settings")
local monitor_information = require("x11.monitor_information")
local popups = require("window.popup")
local saved_positions = require("window.saved_position")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local u32, read_u8, read_u32, read_i16 = wire.u32, wire.read_u8, wire.read_u32, wire.read_i16
local OPCODES = server_connections.OPCODES

--: local DeviceRect = popups.DeviceRect
--: local X11Monitor = monitor_information.X11Monitor
--: DesktopStateChange = OneOf("scale", "monitors", "workspace", "window_manager", "compositing_manager")

local M = {}

-- No workspace, and every workspace (_NET_WM_DESKTOP).
M.ALL_WORKSPACES = 0xffffffff

local CW_EVENT_MASK, PROPERTY_CHANGE_MASK, STRUCTURE_NOTIFY_MASK = 2048, 0x400000, 0x20000
local DESTROY_NOTIFY, CONFIGURE_NOTIFY, PROPERTY_NOTIFY, CLIENT_MESSAGE = 17, 22, 28, 33
local XFIXES_SELECT_SELECTION_INPUT, XFIXES_ALL_SELECTION_EVENTS = 2, 7
local SETTINGS_SELECTION, COMPOSITING_SELECTION = "_XSETTINGS_S0", "_NET_WM_CM_S0"

-- display_scale: Device pixels per logical pixel, a multiple of 1/120.
-- connected_monitors: At least one.
-- current_workspace: From 0. nil if the window manager has none.
-- cursor_theme_name: nil if the desktop doesn't choose one.
-- has_window_manager: Whether a window manager follows the Extended Window Manager Hints.
-- has_compositing_manager: Whether windows can be transparent.
local X11DesktopState = {}
X11DesktopState.__index = X11DesktopState

function X11DesktopState:read_root_numbers(property_name)
	--: is(property_name, String)
	--: returns(List(Number))
	return server_connections.list_property_numbers(self.connection:wait_for_property(self.connection.root_window, property_name))
end

function X11DesktopState:get_selection_owner(selection_name)
	--: is(selection_name, String)
	--: returns(Number)
	local reply = self.connection:wait_for_reply(OPCODES.get_selection_owner, 0, u32(self.connection:get_atom(selection_name)))
	return reply and read_u32(reply, 8) or 0
end

-- Scale

-- Returns the scale, and updates the cursor's theme and size.
function X11DesktopState:read_display_scale()
	--: returns(Number)
	local connection, settings = self.connection, nil --: is(settings, Optional(Map(String, OneOf(Number, String))))
	if self.settings_window ~= 0 then
		local property = connection:wait_for_property(self.settings_window, "_XSETTINGS_SETTINGS")
		settings = property and display_settings.parse_xsettings(property.property_bytes)
	end
	local resources = connection:wait_for_property(connection.root_window, "RESOURCE_MANAGER")
	local resource_text = resources and resources.property_bytes or ""
	local display_scale = display_settings.compute_display_scale(settings, resource_text)
	self.cursor_theme_name, self.cursor_size_px = display_settings.find_cursor_settings(settings, resource_text, display_scale)
	return display_scale
end

function X11DesktopState:find_settings_window()
	--: returns()
	local connection = self.connection
	self.settings_window = self:get_selection_owner(SETTINGS_SELECTION)
	if self.settings_window == 0 then return end
	connection:send_fallible_request(OPCODES.change_window_attributes, 0, u32(self.settings_window) .. u32(CW_EVENT_MASK)
		.. u32(PROPERTY_CHANGE_MASK + STRUCTURE_NOTIFY_MASK))
end

-- Window manager and monitors

-- A window manager that has ended leaves its properties behind, but not the window that they name.
function X11DesktopState:read_window_manager()
	--: returns()
	local connection, hints = self.connection, {} --: is(hints, Set(String))
	local check_window = self:read_root_numbers("_NET_SUPPORTING_WM_CHECK")[1] or 0
	local confirmation = check_window ~= 0 and connection:wait_for_property(check_window, "_NET_SUPPORTING_WM_CHECK") or nil
	self.has_window_manager = server_connections.list_property_numbers(confirmation)[1] == check_window and check_window ~= 0
	if self.has_window_manager then
		for _, name in ipairs(connection:wait_for_atom_names(self:read_root_numbers("_NET_SUPPORTED"))) do hints[name] = true end
	end
	self.supported_hints = hints
end

-- Returns whether the window manager supports a hint, such as "_NET_WM_MOVERESIZE".
function X11DesktopState:supports_hint(hint_name)
	--: is(hint_name, String)
	--: returns(Boolean)
	return self.supported_hints[hint_name] == true
end

local function read_workspace_rects(numbers)
	--: is(numbers, List(Number))
	--: returns(List(DeviceRect))
	local rects = {} --: is(rects, List(DeviceRect))
	for index = 1, #numbers - 3, 4 do
		local rect = { x = numbers[index] or 0, y = numbers[index + 1] or 0, width = numbers[index + 2] or 0, height = numbers[index + 3] or 0 }
		--: is(rect, DeviceRect)
		rects[#rects + 1] = rect
	end
	return rects
end

-- _NET_WORKAREA is one rectangle for all monitors together, so some window managers also provide one for each (_GTK_WORKAREAS_D0 and so on).
function X11DesktopState:read_work_areas()
	--: returns()
	local workspace = self.current_workspace or 0
	self.work_areas = self:supports_hint("_GTK_WORKAREAS") and read_workspace_rects(self:read_root_numbers("_GTK_WORKAREAS_D" .. workspace)) or {}
	if #self.work_areas > 0 then return end
	local rects = read_workspace_rects(self:read_root_numbers("_NET_WORKAREA"))
	self.work_areas = { rects[workspace + 1] or rects[1] }
end

function X11DesktopState:read_workspace()
	--: returns()
	self.current_workspace = self.has_window_manager and self:read_root_numbers("_NET_CURRENT_DESKTOP")[1] or nil
	self:read_work_areas()
end

-- Returns the part of a monitor without panels, in device pixels.
function X11DesktopState:compute_monitor_work_area(monitor)
	--: is(monitor, X11Monitor)
	--: returns(DeviceRect)
	local largest, largest_area = nil, 0 --: is(largest, Optional(DeviceRect))
	for _, work_area in ipairs(self.has_window_manager and self.work_areas or {}) do
		local part = monitor_information.intersect_rects(monitor.monitor_rect, work_area)
		if part and part.width * part.height > largest_area then largest, largest_area = part, part.width * part.height end
	end
	return largest or monitor.monitor_rect
end

local function contains_point(rect, x, y)
	--: is(rect, DeviceRect); is(x, Number); is(y, Number)
	--: returns(Boolean)
	return x >= rect.x and y >= rect.y and x < rect.x + rect.width and y < rect.y + rect.height
end

-- Returns the monitor that a rectangle mostly lies on, otherwise the closest one. In device pixels.
function X11DesktopState:find_monitor_of_rect(rect)
	--: is(rect, DeviceRect)
	--: returns(X11Monitor)
	local best, best_score = nil, -math.huge --: is(best, Optional(X11Monitor))
	for _, monitor in ipairs(self.connected_monitors) do
		local monitor_rect = monitor.monitor_rect
		local common = monitor_information.intersect_rects(monitor_rect, rect)
		local score = common and common.width * common.height or 0
		if not common then
			local x, y = rect.x + rect.width / 2, rect.y + rect.height / 2
			local distance_x = math.max(monitor_rect.x - x, 0, x - monitor_rect.x - monitor_rect.width)
			local distance_y = math.max(monitor_rect.y - y, 0, y - monitor_rect.y - monitor_rect.height)
			score = -distance_x - distance_y
		end
		if score > best_score then best, best_score = monitor, score end
	end
	return best or error("the X server has no monitor", 0)
end

-- Returns nil if it isn't connected.
function X11DesktopState:find_monitor_by_name(connector_name)
	--: is(connector_name, String)
	--: returns(Optional(X11Monitor))
	for _, monitor in ipairs(self.connected_monitors) do
		if monitor.connector_name == connector_name then return monitor end
	end
	return nil
end

-- Waits for the server. Returns the position of the pointer in device pixels of the root window.
function X11DesktopState:read_pointer_position()
	--: returns(Number, Number)
	local reply = self.connection:wait_for_reply(OPCODES.query_pointer, 0, u32(self.connection.root_window))
	return reply and read_i16(reply, 16) or 0, reply and read_i16(reply, 18) or 0
end

-- Returns the monitor with the pointer, which is the one in use.
function X11DesktopState:find_active_monitor()
	--: returns(X11Monitor)
	local x, y = self:read_pointer_position()
	return self:find_monitor_of_rect({ x = x, y = y, width = 1, height = 1 })
end

-- In logical pixels.
function X11DesktopState:list_monitor_geometries()
	--: returns(List(saved_positions.MonitorGeometry))
	local geometries, scale = {}, self.display_scale --: is(geometries, List(saved_positions.MonitorGeometry))
	local pointer_x, pointer_y = self:read_pointer_position()
	for index, monitor in ipairs(self.connected_monitors) do
		local rect, work_area = monitor.monitor_rect, self:compute_monitor_work_area(monitor)
		geometries[index] = { name = monitor.connector_name, monitor_description = monitor.identity_text, x = rect.x / scale, y = rect.y / scale,
			width = rect.width / scale, height = rect.height / scale, work_area = { x = work_area.x / scale, y = work_area.y / scale,
				width = work_area.width / scale, height = work_area.height / scale }, is_active = contains_point(rect, pointer_x, pointer_y) }
	end
	return geometries
end

-- Changes

function X11DesktopState:handle_property_change(atom)
	--: is(atom, Number)
	--: returns()
	local connection = self.connection
	local function is_property(name)
		--: is(name, String)
		--: returns(Boolean)
		return atom == connection:get_atom(name)
	end
	if is_property("RESOURCE_MANAGER") then
		self:update_display_scale()
	elseif is_property("_NET_SUPPORTING_WM_CHECK") or is_property("_NET_SUPPORTED") then
		self:read_window_manager()
		self:read_workspace()
		self.on_desktop_changed("window_manager")
	elseif is_property("_NET_CURRENT_DESKTOP") then
		self:read_workspace()
		self.on_desktop_changed("workspace")
	elseif is_property("_NET_WORKAREA") or is_property("_GTK_WORKAREAS_D" .. (self.current_workspace or 0)) then
		self:read_work_areas()
		self.on_desktop_changed("monitors")
	end
end

function X11DesktopState:update_display_scale()
	--: returns()
	local display_scale = self:read_display_scale()
	if display_scale == self.display_scale then return end
	self.display_scale = display_scale
	self.on_desktop_changed("scale")
end

-- Handles an event of the root window or about the desktop. Returns false for others.
function X11DesktopState:handle_desktop_event(event)
	--: is(event, String)
	--: returns(Boolean)
	local connection = self.connection
	local event_type, window = read_u8(event, 0) % 128, read_u32(event, 4)
	local randr, xfixes = connection:find_extension("RANDR"), connection:find_extension("XFIXES")
	if randr and (event_type == randr.first_event_code or event_type == randr.first_event_code + 1)
		or event_type == CONFIGURE_NOTIFY and window == connection.root_window then
		-- A change of the resolution causes several events.
		if self.is_reading_monitors then return true end
		self.is_reading_monitors = true
		connection:call_after_sync(function() self.has_outdated_monitors = true end)
		return true
	elseif xfixes and event_type == xfixes.first_event_code then -- SelectionNotify
		local is_running = read_u32(event, 8) ~= 0
		if read_u32(event, 12) ~= connection:get_atom(COMPOSITING_SELECTION) then return false end
		if is_running ~= self.has_compositing_manager then
			self.has_compositing_manager = is_running
			self.on_desktop_changed("compositing_manager")
		end
		return true
	elseif event_type == PROPERTY_NOTIFY and window == connection.root_window then
		self:handle_property_change(read_u32(event, 8))
		return true
	elseif window == self.settings_window and self.settings_window ~= 0 then
		if event_type == DESTROY_NOTIFY then self.settings_window = 0 end
		if event_type == DESTROY_NOTIFY or event_type == PROPERTY_NOTIFY then self:update_display_scale() end
		return true
	elseif event_type == CLIENT_MESSAGE and window == connection.root_window then
		if read_u32(event, 8) == connection:get_atom("MANAGER") and read_u32(event, 16) == connection:get_atom(SETTINGS_SELECTION) then
			self:find_settings_window()
			self:update_display_scale()
		end
		return true
	end
	return false
end

-- Reads the monitors again if they have changed. Call this after the events were handled.
function X11DesktopState:update_monitors()
	--: returns()
	if not self.has_outdated_monitors then return end
	self.has_outdated_monitors, self.is_reading_monitors = false, false
	self.connected_monitors = monitor_information.list_monitors(self.connection)
	self:read_work_areas()
	self.on_desktop_changed("monitors")
end

-- Waits for the server. Selects events of the root window, so nothing else may do that on this connection.
function M.create_desktop_state(connection, on_desktop_changed)
	--: is(connection, server_connections.X11ServerConnection); is(on_desktop_changed, Function({ DesktopStateChange }, {}))
	--: returns(X11DesktopState)
	connection:load_atoms({ SETTINGS_SELECTION, COMPOSITING_SELECTION, "_XSETTINGS_SETTINGS", "RESOURCE_MANAGER", "MANAGER", "EDID",
		"_NET_SUPPORTING_WM_CHECK", "_NET_SUPPORTED", "_NET_CURRENT_DESKTOP", "_NET_WORKAREA", "_GTK_WORKAREAS" })
	-- has_outdated_monitors: Whether update_monitors has to read them. is_reading_monitors: Whether that was already requested.
	local self = setmetatable({ connection = connection, on_desktop_changed = on_desktop_changed, settings_window = 0, display_scale = 1,
		connected_monitors = {}, work_areas = {}, current_workspace = nil, supported_hints = {}, has_window_manager = false,
		cursor_theme_name = nil, cursor_size_px = 24, has_compositing_manager = false, is_reading_monitors = false, has_outdated_monitors = false }, X11DesktopState)
	--: is(self.connected_monitors, List(X11Monitor)); is(self.work_areas, List(DeviceRect)); is(self.supported_hints, Set(String))
	--: is(self.current_workspace, Optional(Number)); is(self.cursor_theme_name, Optional(String))
	connection:send_request(OPCODES.change_window_attributes, 0, u32(connection.root_window) .. u32(CW_EVENT_MASK)
		.. u32(PROPERTY_CHANGE_MASK + STRUCTURE_NOTIFY_MASK))
	monitor_information.subscribe_to_monitor_changes(connection)
	if connection:find_extension("XFIXES") then
		connection:send_request(connection:get_extension_opcode("XFIXES"), XFIXES_SELECT_SELECTION_INPUT, u32(connection.root_window)
			.. u32(connection:get_atom(COMPOSITING_SELECTION)) .. u32(XFIXES_ALL_SELECTION_EVENTS))
	end
	self.has_compositing_manager = self:get_selection_owner(COMPOSITING_SELECTION) ~= 0
	self:find_settings_window()
	self.display_scale = self:read_display_scale()
	self.connected_monitors = monitor_information.list_monitors(connection)
	self:read_window_manager()
	self:read_workspace()
	return self
end

M.X11DesktopState = X11DesktopState

return M
