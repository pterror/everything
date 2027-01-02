-- Popups of a window, such as menus: X11 windows that the window manager ignores (override-redirect). So this module places them, moves and
-- hides them together with their window, and keeps them directly above it. All positions are in device pixels.
local display_lists = require("draw.display_list")
local popup_interface = require("window.popup")
local popup_work_area_fitting = require("window.popup_work_area_fitting")
local region = require("draw.region")
local window_properties = require("x11.window_properties")
local window_surfaces = require("x11.window_surface")

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min

--: local DeviceRect = popup_interface.DeviceRect
--: local Margin = popup_interface.Margin
--: local PixelBounds = region.PixelBounds
--: local PopupPlacement = popup_interface.PopupPlacement
--: local X11Surface = window_surfaces.X11Surface
--: X11PopupEvent = OneOf("resize", "scale", "frame", "popup_closed")
-- What popups need from their window.
-- get_window_rect(): Returns the position and size of its content in the root window.
-- list_work_areas(): Returns the work areas of the monitors that the window lies on, at least one, relative to the window.
-- get_frame_window(): Returns the window manager's frame, or the window itself if it has none.
-- call_during_poll(callback): Calls it at the end of the current or next poll.
-- on_popup_surface_created, before_popup_surface_closes: Receive the surface, for its input and cursor.
-- grab_input(on_grabbed): Takes the pointer and the keyboard for menus. Calls on_grabbed with whether that worked.
-- set_blurred_areas: Receives the X11 window, the areas in logical pixels, and its position relative to the window in device pixels, where
--   the program itself draws the effect. Returns whether that changed anything.
--: PopupParentWindow = {
--:   surface_resources = window_surfaces.SurfaceResources, get_window_rect = Function({}, { DeviceRect }),
--:   get_window_scale = Function({}, { Number }), list_work_areas = Function({}, { List(DeviceRect) }),
--:   get_frame_window = Function({}, { Number }), call_during_poll = Function({ Function({}, {}) }, {}),
--:   on_popup_surface_created = Function({ X11Surface }, {}), before_popup_surface_closes = Function({ X11Surface }, {}),
--:   grab_input = Function({ Function({ Boolean }, {}) }, {}), release_input = Function({}, {}),
--:   set_blurred_areas = Function({ X11Surface, List(popup_interface.RoundedRect), Number, Number }, { Boolean }),
--: }
--: is_data_type(PopupParentWindow)

local M = {}

local NO_MARGIN = { top = 0, right = 0, bottom = 0, left = 0 } --: is(NO_MARGIN, Margin)
local FORWARDED_EVENTS = { resize = "resize", scale = "scale", frame = "frame" } --: is(FORWARDED_EVENTS, Map(String, X11PopupEvent))

-- open_popups: In the order in which they were opened.
-- is_window_visible: Whether the window is on the screen. Otherwise, its popups are hidden.
local X11Popups = {}
X11Popups.__index = X11Popups

-- surface: Includes the margin.
-- x, y: The position without the margin, relative to the window.
-- is_size_reported: Whether the first "resize" event was sent.
local X11Popup = {}
X11Popup.__index = X11Popup

local function round_up_margin(margin)
	--: is(margin, Optional(Margin))
	--: returns(Margin)
	if not margin then return NO_MARGIN end
	return { top = max(0, ceil(margin.top)), right = max(0, ceil(margin.right)), bottom = max(0, ceil(margin.bottom)),
		left = max(0, ceil(margin.left)) }
end

-- Returns the placement relative to the window instead of the parent popup.
local function place_relative_to_window(placement, parent)
	--: is(placement, PopupPlacement); is(parent, Optional(X11Popup))
	--: returns(PopupPlacement)
	if not parent then return placement end
	local anchor_rect, parent_margin = placement.anchor_rect, parent.margin
	return { anchor_rect = { x = anchor_rect.x + parent.x - parent_margin.left, y = anchor_rect.y + parent.y - parent_margin.top,
		width = anchor_rect.width, height = anchor_rect.height }, device_width = placement.device_width,
		device_height = placement.device_height, anchor = placement.anchor, gravity = placement.gravity, offset_x = placement.offset_x,
		offset_y = placement.offset_y, constraint_adjustments = placement.constraint_adjustments, has_grab = placement.has_grab,
		is_translucent = placement.is_translucent, margin = placement.margin,
		reserved_right_device_width = placement.reserved_right_device_width, is_pointer_transparent = placement.is_pointer_transparent,
		can_span_monitors = placement.can_span_monitors }
end

-- Returns the start and size on one axis, cut to the work area.
local function cut_to_area(start, size, area_start, area_size)
	--: is(start, Number); is(size, Number); is(area_start, Number); is(area_size, Number)
	--: returns(Number, Number)
	local cut_start, cut_end = max(start, area_start), min(start + size, area_start + area_size)
	if cut_end <= cut_start then return start, size end
	return cut_start, cut_end - cut_start
end

-- Returns the position and size without the margin, relative to the window.
function X11Popups:compute_popup_rect(placement, parent)
	--: is(placement, PopupPlacement); is(parent, Optional(X11Popup))
	--: returns(DeviceRect)
	local absolute = place_relative_to_window(placement, parent)
	local width, height = max(1, ceil(absolute.device_width - 1e-6)), max(1, ceil(absolute.device_height - 1e-6))
	-- With a scale of 1, logical pixels are device pixels, so the position isn't rounded to logical ones.
	local work_areas = {} --: is(work_areas, List(display_lists.LogicalRect))
	for index, area in ipairs(self.parent_window.list_work_areas()) do
		work_areas[index] = { x = area.x, y = area.y, width = area.width, height = area.height }
	end
	local x, y = popup_work_area_fitting.compute_popup_position_in_work_areas(absolute, width, height, 1, work_areas)
	if not absolute.can_span_monitors then
		local area = popup_work_area_fitting.find_nearest_work_area(work_areas, popup_work_area_fitting.get_popup_anchor_point(absolute, 1))
		for _, adjustment in ipairs(area and absolute.constraint_adjustments or {}) do
			if area and adjustment == "resize_x" then x, width = cut_to_area(x, width, area.x, area.width) end
			if area and adjustment == "resize_y" then y, height = cut_to_area(y, height, area.y, area.height) end
		end
	end
	return { x = x, y = y, width = width, height = height }
end

-- Returns the newest open popup with a grab, or nil.
function X11Popups:find_grabbing_popup()
	--: returns(Optional(X11Popup))
	for index = #self.open_popups, 1, -1 do
		local popup = self.open_popups[index]
		if popup and popup.has_grab then return popup end
	end
	return nil
end

-- Returns the popup, or nil and an error message. parent: nil: The window.
function X11Popups:open(parent, placement)
	--: is(parent, Optional(X11Popup)); is(placement, PopupPlacement)
	--: returns(Optional(X11Popup), Optional(String))
	local parent_window = self.parent_window
	local resources = parent_window.surface_resources
	local disconnect_reason = resources.server_connection.disconnect_reason
	if disconnect_reason then return nil, disconnect_reason end
	if parent and parent.is_popup_closed then return nil, "the popup that it belongs to is closed" end
	if not self.is_window_visible then return nil, "what it belongs to isn't shown yet" end
	local has_grab, old_grabbing_popup = placement.has_grab or false, self:find_grabbing_popup()
	if has_grab and parent and not parent.has_grab then error("a popup with a grab can't belong to one without", 0) end
	if has_grab and old_grabbing_popup ~= parent then error("another popup has the grab; it has to be closed first", 0) end
	local rect, margin, window_rect = self:compute_popup_rect(placement, parent), round_up_margin(placement.margin), parent_window.get_window_rect()
	local surface = window_surfaces.create_window_surface(resources, { x = window_rect.x + rect.x - margin.left,
		y = window_rect.y + rect.y - margin.top, width = rect.width + margin.left + margin.right,
		height = rect.height + margin.top + margin.bottom }, parent_window.get_window_scale(),
		placement.is_translucent or placement.margin ~= nil, true)
	window_properties.set_window_type(resources.server_connection, surface.window_id, has_grab and "POPUP_MENU" or "TOOLTIP")
	local popup = setmetatable({ popups = self, parent = parent, surface = surface, placement = placement, has_grab = has_grab, x = rect.x,
		y = rect.y, margin = margin, device_width = surface.device_width, device_height = surface.device_height, scale = surface.scale,
		is_popup_closed = false, is_size_reported = false }, X11Popup)
	popup:update_input_shape()
	surface:set_event_handler(function(event)
		popup.device_width, popup.device_height, popup.scale = surface.device_width, surface.device_height, surface.scale
		local forwarded = FORWARDED_EVENTS[event]
		if forwarded and popup.is_size_reported then self.on_popup_event(forwarded, popup) end
	end)
	self.open_popups[#self.open_popups + 1] = popup
	-- A new window is above all others.
	self:restack()
	parent_window.on_popup_surface_created(surface)
	if has_grab and not old_grabbing_popup then
		parent_window.grab_input(function(is_grabbed)
			if not is_grabbed then popup:close_with_children(true) end
		end)
	end
	parent_window.call_during_poll(function()
		if popup.is_popup_closed then return end
		popup.is_size_reported = true
		self.on_popup_event("resize", popup)
	end)
	return popup, nil
end

function X11Popups:find_by_window_id(window_id)
	--: is(window_id, Number)
	--: returns(Optional(X11Popup))
	for _, popup in ipairs(self.open_popups) do
		if popup.surface.window_id == window_id then return popup end
	end
	return nil
end

-- Returns the same popup with this module's type, or nil if it isn't open.
function X11Popups:find_open_popup(popup)
	--: is(popup, popup_interface.Popup)
	--: returns(Optional(X11Popup))
	for _, open_popup in ipairs(self.open_popups) do
		if open_popup == popup then return open_popup end
	end
	return nil
end

-- Places all popups again. Call this when the window has moved, or when the work areas have changed.
function X11Popups:update_positions()
	--: returns()
	for _, popup in ipairs(self.open_popups) do popup:update_rect() end
end

-- Call this when something may have come between the window and its popups.
function X11Popups:restack()
	--: returns()
	local lower_window_id, connection = self.parent_window.get_frame_window(), self.parent_window.surface_resources.server_connection
	for _, popup in ipairs(self.open_popups) do
		window_properties.restack_window(connection, popup.surface.window_id, lower_window_id)
		lower_window_id = popup.surface.window_id
	end
end

function X11Popups:set_window_visible(is_window_visible)
	--: is(is_window_visible, Boolean)
	--: returns()
	if is_window_visible == self.is_window_visible then return end
	self.is_window_visible = is_window_visible
	for _, popup in ipairs(self.open_popups) do popup.surface:set_shown(is_window_visible) end
end

function X11Popups:set_scale(scale)
	--: is(scale, Number)
	--: returns()
	for _, popup in ipairs(self.open_popups) do popup.surface:set_scale(scale) end
end

-- should_notify: Whether to send "popup_closed" for each.
function X11Popups:close_all(should_notify)
	--: is(should_notify, Boolean)
	--: returns()
	for index = #self.open_popups, 1, -1 do
		local popup = self.open_popups[index]
		if popup then popup:close_with_children(should_notify) end
	end
end

-- Closes the menus, because the user has pressed somewhere else.
function X11Popups:close_grabbing_popups()
	--: returns()
	for index = #self.open_popups, 1, -1 do
		local popup = self.open_popups[index]
		if popup and popup.has_grab then popup:close_with_children(true) end
	end
end

-- Excludes the margin and the reserved part, so that the pointer reaches what is below them.
function X11Popup:update_input_shape()
	--: returns()
	local placement, margin, surface = self.placement, self.margin, self.surface
	local reserved_width = floor(placement.reserved_right_device_width or 0)
	if placement.is_pointer_transparent then return surface:set_input_shape({}) end
	if margin == NO_MARGIN and reserved_width == 0 then return surface:set_input_shape(nil) end
	local input_rect = { margin.left, margin.top, max(margin.left, surface.device_width - margin.right - reserved_width),
		surface.device_height - margin.bottom }
	--: is(input_rect, PixelBounds)
	surface:set_input_shape({ input_rect })
end

function X11Popup:update_rect()
	--: returns()
	local all, margin, surface = self.popups, self.margin, self.surface
	local rect, window_rect = all:compute_popup_rect(self.placement, self.parent), all.parent_window.get_window_rect()
	self.x, self.y = rect.x, rect.y
	local surface_rect = { x = window_rect.x + rect.x - margin.left, y = window_rect.y + rect.y - margin.top,
		width = rect.width + margin.left + margin.right, height = rect.height + margin.top + margin.bottom }
	--: is(surface_rect, DeviceRect)
	surface:move_and_resize(surface_rect)
	self:update_input_shape()
end

function X11Popup:get_position()
	--: returns(Number, Number)
	return self.x - self.margin.left, self.y - self.margin.top
end

function X11Popup:predict_position(placement)
	--: is(placement, PopupPlacement)
	--: returns(Optional(Number), Number)
	local rect = self.popups:compute_popup_rect(placement, self.parent)
	return rect.x - self.margin.left, rect.y - self.margin.top
end

function X11Popup:is_placed()
	--: returns(Boolean)
	return true
end

function X11Popup:can_draw_frame()
	--: returns(Boolean)
	return self.is_size_reported and not self.is_popup_closed and self.surface:can_draw_frame()
end

function X11Popup:present_frame(display_list, changed_rects)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(PixelBounds))
	--: returns()
	if not self.is_popup_closed then self.surface:present_frame(display_list, changed_rects) end
end

function X11Popup:set_background_blur(rounded_rects)
	--: is(rounded_rects, List(popup_interface.RoundedRect))
	--: returns(Boolean)
	if self.is_popup_closed then return false end
	return self.popups.parent_window.set_blurred_areas(self.surface, rounded_rects, self:get_position())
end

function X11Popup:open_popup(placement)
	--: is(placement, PopupPlacement)
	--: returns(Optional(X11Popup), Optional(String))
	return self.popups:open(self, placement)
end

function X11Popup:move(placement)
	--: is(placement, PopupPlacement)
	--: returns(Boolean)
	self.placement = placement
	if self.is_popup_closed then return false end
	self:update_rect()
	for _, popup in ipairs(self.popups.open_popups) do
		if popup.parent == self then popup:move(popup.placement) end
	end
	return true
end

-- Closes the popups that belong to it first.
-- should_notify: Whether to send "popup_closed" for each.
function X11Popup:close_with_children(should_notify)
	--: is(should_notify, Boolean)
	--: returns()
	if self.is_popup_closed then return end
	local all = self.popups
	for index = #all.open_popups, 1, -1 do
		local popup = all.open_popups[index]
		if popup and popup.parent == self then popup:close_with_children(should_notify) end
	end
	self.is_popup_closed = true
	for index, popup in ipairs(all.open_popups) do
		if popup == self then
			table.remove(all.open_popups, index)
			break
		end
	end
	all.parent_window.before_popup_surface_closes(self.surface)
	self.surface:close()
	if self.has_grab and not all:find_grabbing_popup() then all.parent_window.release_input() end
	if should_notify then all.on_popup_event("popup_closed", self) end
end

function X11Popup:close()
	--: returns()
	self:close_with_children(false)
end
--: extends(X11Popup, popup_interface.Popup)

-- on_popup_event: Receives the event and the popup.
function M.create_popups(parent_window, on_popup_event)
	--: is(parent_window, PopupParentWindow); is(on_popup_event, Function({ X11PopupEvent, X11Popup }, {}))
	--: returns(X11Popups)
	local self = setmetatable({ parent_window = parent_window, on_popup_event = on_popup_event, open_popups = {}, is_window_visible = false },
		X11Popups)
	--: is(self.open_popups, List(X11Popup))
	return self
end

M.X11Popups = X11Popups
M.X11Popup = X11Popup

return M
