-- Popups (xdg_popup) such as menus: surfaces above the window that can extend beyond it. docs/screens.md, "Fingers, and popups", has the
-- reasons.
--
-- If the window's surroundings are known, popups without a grab and without a margin can be part of the window instead (wl_subsurface), so
-- that the compositor stacks them with the window. docs/screens.md, "Part of the window", has the reasons. This module fits these to the
-- work areas itself, because no compositor does that. If the window lies on several monitors, it also fits the window's popups, because
-- compositors fit them to only one: docs/screens.md, "Across several monitors". The compositor always fits popups of popups.
local background_blurs = require("wayland.background_blur")
local popup_work_area_fitting = require("window.popup_work_area_fitting")
local bit = require("bit")
local display_lists = require("draw.display_list")
local layers = require("wayland.layer")
local popups = require("window.popup")
local region = require("draw.region")
local surfaces = require("wayland.surface")
local wire = require("wayland.wire_format")

local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max
local u32, read_i32, read_u32 = wire.u32, wire.read_i32, wire.read_u32

--: local LogicalRect = display_lists.LogicalRect
--: local Margin = popups.Margin
--: local PopupPlacement = popups.PopupPlacement
--: local Surface = surfaces.Surface
--: XdgWmBase = { id = Number, version = Number }
-- Logical pixels, relative to the parent without its margin.
--: ConfiguredRect = { x = Number, y = Number, width = Number, height = Number }
-- Where the window is.
-- work_areas: Those of the monitors that the window lies on, at least one. In logical pixels, relative to the window's top left corner.
-- is_attaching: Whether popups without a grab and a margin are part of the window.
--: PopupSurroundings = { work_areas = List(LogicalRect), is_attaching = Boolean }
--: PopupEvent = OneOf("resize", "scale", "frame", "popup_closed")

-- The events of a popup's surface that are passed on.
local FORWARDED_EVENTS = { resize = "resize", scale = "scale", frame = "frame" } --: is(FORWARDED_EVENTS, Map(String, PopupEvent))

-- The compositor moves popups along with their window, but it only fits them to the screen when they're placed. set_reactive requests that
-- it does so after moves, too, but Hyprland 0.57 ignores that, and while it animates a window, it fits them to the current position of the
-- animation. So this module places them again every REPOSITION_INTERVAL_MS until EQUAL_ANSWER_COUNT answers in a row are the same. After
-- that, it does so every RECHECK_INTERVAL_MS while one is open, because there may be no event when a key binding or a command moves the
-- window, or when the monitors or panels change.
local REPOSITION_INTERVAL_MS, EQUAL_ANSWER_COUNT, RECHECK_INTERVAL_MS = 120, 4, 1000

-- The popups of a window.
-- open_popups: In the order in which they were opened.
-- seat_id: The wl_seat.
-- input_serial: Of the last press or key release, which a grab needs.
-- subcompositor_id: The bound wl_subcompositor. nil: Popups are never part of the window.
-- may_be_moving: Whether the window may be moving continuously. Then the popups are placed again every REPOSITION_INTERVAL_MS.
-- request_surroundings: Called when the surroundings may have changed without an event. Has to result in a call of set_surroundings.
local Popups = {}
Popups.__index = Popups
local Popup = {}
Popup.__index = Popup

-- xdg_positioner.anchor and gravity.
local POSITIONER_ALIGNMENTS = { center = 0, top = 1, bottom = 2, left = 3, right = 4, top_left = 5, bottom_left = 6, top_right = 7,
	bottom_right = 8 }
--: is(POSITIONER_ALIGNMENTS, Map(String, Number))
-- xdg_positioner.constraint_adjustment.
local POSITIONER_ADJUSTMENTS = { slide_x = 1, slide_y = 2, flip_x = 4, flip_y = 8, resize_x = 16, resize_y = 32 }
--: is(POSITIONER_ADJUSTMENTS, Map(String, Number))

local function get_protocol_number(numbers, name, field_name)
	--: is(numbers, Map(String, Number)); is(name, String); is(field_name, String)
	--: returns(Number)
	return numbers[name] or error("a popup has no " .. field_name .. " " .. tostring(name), 0)
end

-- Converts a size from device to logical pixels, rounded up. The scale is a rounded fraction, so the quotient can be slightly larger than
-- the integer that it should be. Subtracting 1e-6 corrects that.
local function to_logical_size(device_size, scale)
	--: is(device_size, Number); is(scale, Number)
	--: returns(Number)
	return max(1, ceil(device_size / scale - 1e-6))
end

-- Converts the range [from, to) from device to logical pixels, and limits it to a parent of this size. The result is at least 1 long,
-- because otherwise the compositor ends the connection. Returns its start and end.
local function to_logical_range_within(from, to, scale, parent_size)
	--: is(from, Number); is(to, Number); is(scale, Number); is(parent_size, Number)
	--: returns(Number, Number)
	local first = max(0, min(floor(from / scale), parent_size - 1))
	return first, max(first + 1, min(ceil(to / scale), parent_size))
end

local NO_MARGIN = { top = 0, right = 0, bottom = 0, left = 0 }
--: is(NO_MARGIN, Margin)

-- Converts a margin from device to whole logical pixels, rounded up.
local function to_logical_margin(margin, scale)
	--: is(margin, Optional(Margin)); is(scale, Number)
	--: returns(Margin)
	if not margin then return NO_MARGIN end
	local function round_up(length)
		--: is(length, Number)
		--: returns(Number)
		return max(0, ceil(length / scale - 1e-6))
	end
	return { top = round_up(margin.top), right = round_up(margin.right), bottom = round_up(margin.bottom), left = round_up(margin.left) }
end

-- Returns whether this module fits a popup of the window to the monitors, and not the compositor. It always does that for popups that can
-- span monitors, so that predict_position returns the position that they get.
local function should_fit_client_side(placement, surroundings)
	--: is(placement, PopupPlacement); is(surroundings, PopupSurroundings)
	--: returns(Boolean)
	return placement.can_span_monitors or #surroundings.work_areas > 1
end

-- Returns the id of an xdg_positioner, which the caller has to destroy, and whether the anchor rectangle had to be cut because the parent
-- doesn't show all of it yet.
-- parent_margin: In logical pixels.
function Popups:create_positioner(parent_surface, parent_margin, placement)
	--: is(parent_surface, Surface); is(parent_margin, Margin); is(placement, PopupPlacement)
	--: returns(Number, Boolean)
	local connection, xdg_wm_base, scale = self.context.connection, self.xdg_wm_base, parent_surface.scale
	local surroundings = self.surroundings
	if parent_surface == self.surface and surroundings and should_fit_client_side(placement, surroundings) then
		-- Without constraint adjustments, so that the compositor doesn't move it.
		local x, y = popup_work_area_fitting.compute_popup_position_in_work_areas(placement, to_logical_size(placement.device_width, scale),
			to_logical_size(placement.device_height, scale), scale, surroundings.work_areas)
		placement = { anchor_rect = { x = 0, y = 0, width = 1, height = 1 }, device_width = placement.device_width,
			device_height = placement.device_height, anchor = "top_left", gravity = "bottom_right", offset_x = x * scale, offset_y = y * scale }
	end
	local rect = placement.anchor_rect
	-- The protocol's coordinates are relative to the parent's window geometry.
	local parent_width = (parent_surface.presented_logical_width or parent_surface.logical_width) - parent_margin.left - parent_margin.right
	local parent_height = (parent_surface.presented_logical_height or parent_surface.logical_height) - parent_margin.top - parent_margin.bottom
	local x, y = rect.x - parent_margin.left * scale, rect.y - parent_margin.top * scale
	local anchor = get_protocol_number(POSITIONER_ALIGNMENTS, placement.anchor, "anchor")
	local gravity = get_protocol_number(POSITIONER_ALIGNMENTS, placement.gravity, "gravity")
	local adjustments = 0
	for _, name in ipairs(placement.constraint_adjustments or {}) do
		adjustments = bit.bor(adjustments, get_protocol_number(POSITIONER_ADJUSTMENTS, name, "adjustment"))
	end
	-- The anchor rectangle has to be within what the parent shows, which can be smaller than the parent's new size.
	local is_cut = x + rect.width > ceil(parent_width * scale) or y + rect.height > ceil(parent_height * scale)
	local left, right = to_logical_range_within(x, x + rect.width, scale, parent_width)
	local top, bottom = to_logical_range_within(y, y + rect.height, scale, parent_height)
	local offset_x, offset_y = floor((placement.offset_x or 0) / scale + 0.5), floor((placement.offset_y or 0) / scale + 0.5)
	local id = connection:new_id()
	connection:send(xdg_wm_base.id, 1, u32(id)) -- create_positioner
	connection:send(id, 1, u32(to_logical_size(placement.device_width, scale)) .. u32(to_logical_size(placement.device_height, scale))) -- set_size
	connection:send(id, 2, u32(left) .. u32(top) .. u32(right - left) .. u32(bottom - top)) -- set_anchor_rect
	connection:send(id, 3, u32(anchor)) -- set_anchor
	connection:send(id, 4, u32(gravity)) -- set_gravity
	connection:send(id, 5, u32(adjustments)) -- set_constraint_adjustment
	connection:send(id, 6, u32(offset_x) .. u32(offset_y)) -- set_offset
	if xdg_wm_base.version >= 3 then connection:send(id, 7) end -- set_reactive
	return id, is_cut
end

-- is_attached: Whether it's part of the window, and id is its wl_subsurface. Otherwise, id is its xdg_popup.
-- x, y: Logical pixels, relative to the parent.
-- pending_rect: Set between xdg_popup.configure and xdg_surface.configure.
-- deferred_placement: To apply when it's shown.
-- cut_placement: Set if the parent didn't show all of the anchor rectangle.
-- logical_margin: The margin in logical pixels. `margin` is the same in device pixels.
-- sent_geometry_width, sent_geometry_height, sent_reserved_right_width: Those for which the window geometry and the input region were sent.
-- last_reposition_token: Of the last xdg_popup.reposition.
-- next_configure_token: Of the reposition that the next configure answers.
-- configured_token: Of the reposition that x and y answer.
-- sent_x, sent_y: The position that was last sent for the wl_subsurface.
local function create_popup(all, parent, placement, surface, id, xdg_surface_id, logical_margin, is_cut)
	--: is(all, Popups); is(parent, Optional(Popup)); is(placement, PopupPlacement); is(surface, Surface); is(id, Number)
	--: is(xdg_surface_id, Optional(Number)); is(logical_margin, Margin); is(is_cut, Boolean)
	--: returns(Popup)
	local is_attached = xdg_surface_id == nil
	local popup = setmetatable({ popups = all, parent = parent, surface = surface, xdg_surface_id = xdg_surface_id, id = id,
		placement = placement, has_grab = not is_attached and placement.has_grab or false, device_width = surface.device_width,
		device_height = surface.device_height, scale = surface.scale, x = 0, y = 0, is_configured = is_attached, is_popup_closed = false,
		pending_rect = nil, deferred_placement = nil, cut_placement = is_cut and placement or nil, logical_margin = logical_margin,
		margin = NO_MARGIN, sent_geometry_width = nil, sent_geometry_height = nil, sent_reserved_right_width = 0, background_blur = nil,
		last_reposition_token = 0, next_configure_token = nil, configured_token = 0, is_attached = is_attached, sent_x = nil,
		sent_y = nil }, Popup)
	--: is(popup.pending_rect, Optional(ConfiguredRect)); is(popup.deferred_placement, Optional(PopupPlacement)); is(popup.margin, Margin)
	--: is(popup.sent_geometry_width, Optional(Number)); is(popup.sent_geometry_height, Optional(Number))
	--: is(popup.background_blur, Optional(background_blurs.BackgroundBlur)); is(popup.next_configure_token, Optional(Number))
	--: is(popup.sent_x, Optional(Number)); is(popup.sent_y, Optional(Number))
	return popup
end

-- Opens a popup as part of the window. Its wl_subsurface is desynchronized, so it can present frames by itself. Its position takes effect
-- when the window commits.
function Popups:open_attached(placement, subcompositor_id)
	--: is(placement, PopupPlacement); is(subcompositor_id, Number)
	--: returns(Popup)
	local context, parent_surface = self.context, self.surface
	local connection, scale = context.connection, parent_surface.scale
	local surface = surfaces(context, to_logical_size(placement.device_width, scale), to_logical_size(placement.device_height, scale), scale,
		placement.is_translucent or false)
	local id = connection:new_id()
	connection:send(subcompositor_id, 1, u32(id) .. u32(surface.id) .. u32(parent_surface.id)) -- get_subsurface
	connection:send(id, 5) -- set_desync
	local popup = create_popup(self, nil, placement, surface, id, nil, NO_MARGIN, false)
	surface:set_event_handler(function(event)
		popup.device_width, popup.device_height, popup.scale = surface.device_width, surface.device_height, surface.scale
		if event == "before_commit" then
			popup:update_window_geometry()
		end
		local forwarded = FORWARDED_EVENTS[event]
		if forwarded then self.on_event(forwarded, popup) end
	end)
	self.open_popups[#self.open_popups + 1] = popup
	popup:update_subsurface_position()
	if not self.next_reposition_at_ms then self:schedule_repositioning() end
	-- The new subsurface only takes effect with a commit of the window, even if its position is the default one.
	parent_surface:commit()
	surface:update_device_size()
	return popup
end

-- Returns the popup, or nil and an error message. parent: nil: The window.
function Popups:open(parent, placement)
	--: is(parent, Optional(Popup)); is(placement, PopupPlacement)
	--: returns(Optional(Popup), Optional(String))
	local context = self.context
	local connection, parent_surface = context.connection, parent and parent.surface or self.surface
	if connection.disconnect_reason then return nil, connection.disconnect_reason end
	if parent and parent.is_popup_closed then return nil, "the popup that it belongs to is closed" end
	if parent and parent.is_attached then return nil, "a part of the window has no popups" end
	if not parent_surface.presented_logical_width then return nil, "what it belongs to isn't shown yet" end
	local subcompositor_id = self.subcompositor_id
	local surroundings = self.surroundings
	if surroundings and surroundings.is_attaching and subcompositor_id and not parent and not placement.has_grab and not placement.margin then
		return self:open_attached(placement, subcompositor_id)
	end
	local seat_id, input_serial = self.seat_id, self.input_serial
	if placement.has_grab then
		if not (seat_id and input_serial) then return nil, "there was no press to take the grab with" end
		local topmost = nil --: is(topmost, Optional(Popup))
		for _, popup in ipairs(self.open_popups) do
			if popup.has_grab then topmost = popup end
		end
		if parent and not parent.has_grab then error("a popup with a grab can't belong to one without", 0) end
		if topmost ~= parent then error("another popup has the grab; it has to be closed first", 0) end
	end
	local positioner_id, is_cut = self:create_positioner(parent_surface, parent and parent.logical_margin or NO_MARGIN, placement)
	local scale = parent_surface.scale
	local margin = to_logical_margin(placement.margin, scale)
	local surface = surfaces(context, to_logical_size(placement.device_width, scale) + margin.left + margin.right,
		to_logical_size(placement.device_height, scale) + margin.top + margin.bottom, scale,
		placement.is_translucent or placement.margin ~= nil)
	local xdg_surface_id = connection:new_id()
	connection:send(self.xdg_wm_base.id, 2, u32(xdg_surface_id) .. u32(surface.id)) -- get_xdg_surface
	local id = connection:new_id()
	connection:send(xdg_surface_id, 2, u32(id) .. u32(parent and parent.xdg_surface_id or self.xdg_surface_id or 0)
		.. u32(positioner_id)) -- get_popup
	local layer_surface = self.layer_surface
	if layer_surface and not parent then layer_surface:set_as_popup_parent(id) end
	connection:destroy(positioner_id, 0)
	local popup = create_popup(self, parent, placement, surface, id, xdg_surface_id, margin, is_cut)
	local function copy_surface_size()
		--: returns()
		local surface_scale = surface.scale
		popup.device_width, popup.device_height, popup.scale = surface.device_width, surface.device_height, surface_scale
		popup.margin = { top = margin.top * surface_scale, right = margin.right * surface_scale, bottom = margin.bottom * surface_scale,
			left = margin.left * surface_scale }
	end
	copy_surface_size()
	surface:set_event_handler(function(event)
		copy_surface_size()
		if event == "before_commit" then
			popup:update_window_geometry()
		elseif event == "after_commit" then
			popup:apply_deferred_placement()
		end
		-- The size is only known after the first configure.
		local forwarded = FORWARDED_EVENTS[event]
		if popup.is_configured and forwarded then self.on_event(forwarded, popup) end
	end)
	connection:set_event_handler(xdg_surface_id, function(opcode, payload)
		if opcode == 0 then popup:handle_configure(payload) end
	end)
	connection:set_event_handler(id, function(opcode, payload)
		if opcode == 0 then -- configure
			popup.pending_rect = { x = read_i32(payload, 0), y = read_i32(payload, 4), width = read_i32(payload, 8), height = read_i32(payload, 12) }
		elseif opcode == 1 then -- popup_done
			popup:close_with_children(true)
		elseif opcode == 2 then -- repositioned
			popup.next_configure_token = read_u32(payload, 0)
		end
	end)
	if placement.has_grab and seat_id and input_serial then connection:send(id, 1, u32(seat_id) .. u32(input_serial)) end -- grab
	self.open_popups[#self.open_popups + 1] = popup
	if not self.next_reposition_at_ms then self:schedule_repositioning() end
	surface:commit()
	return popup, nil
end

-- Sets the window's objects after they were created or replaced.
-- xdg_surface_id: nil if the window is pinned with a layer surface.
function Popups:set_parent_surface(surface, xdg_surface_id, layer_surface)
	--: is(surface, Surface); is(xdg_surface_id, Optional(Number)); is(layer_surface, Optional(layers.LayerSurface))
	--: returns()
	self.surface, self.xdg_surface_id, self.layer_surface = surface, xdg_surface_id, layer_surface
end

-- background_blur: The window's. nil: The compositor doesn't support blur.
function Popups:set_window_blur(background_blur)
	--: is(background_blur, Optional(background_blurs.BackgroundBlur))
	--: returns()
	self.background_blur = background_blur
end

-- Returns the popup of a wl_surface.
function Popups:find_by_surface_id(surface_id)
	--: is(surface_id, Number)
	--: returns(Optional(Popup))
	for _, popup in ipairs(self.open_popups) do
		if popup.surface.id == surface_id then return popup end
	end
	return nil
end

-- Returns the same popup with this module's type, or nil if it isn't open.
function Popups:find_open_popup(popup)
	--: is(popup, popups.Popup)
	--: returns(Optional(Popup))
	for _, open_popup in ipairs(self.open_popups) do
		if open_popup == popup then return open_popup end
	end
	return nil
end

-- Call this when the window may have moved or changed.
function Popups:schedule_repositioning()
	--: returns()
	if #self.open_popups == 0 then return end
	self.equal_answers_needed, self.is_reposition_requested = EQUAL_ANSWER_COUNT, true
end

local function are_same_rects(rects, other_rects)
	--: is(rects, List(LogicalRect)); is(other_rects, List(LogicalRect))
	--: returns(Boolean)
	if #rects ~= #other_rects then return false end
	for i, rect in ipairs(rects) do
		local other = other_rects[i]
		if not other or rect.x ~= other.x or rect.y ~= other.y or rect.width ~= other.width or rect.height ~= other.height then return false end
	end
	return true
end

-- surroundings: nil: They are unknown or not needed.
-- If is_attaching changes, this closes the popups that would be opened differently now, with "popup_closed".
function Popups:set_surroundings(surroundings)
	--: is(surroundings, Optional(PopupSurroundings))
	--: returns()
	local old = self.surroundings
	self.surroundings = surroundings
	local was_attaching, is_attaching = old ~= nil and old.is_attaching, surroundings ~= nil and surroundings.is_attaching
	if was_attaching ~= is_attaching then
		for i = #self.open_popups, 1, -1 do
			local popup = self.open_popups[i]
			if popup and not popup.parent and not popup.has_grab and (popup.is_attached or not popup.placement.margin) then
				popup:close_with_children(true)
			end
		end
	end
	local old_areas, areas = old and old.work_areas or {}, surroundings and surroundings.work_areas or {}
	if are_same_rects(old_areas, areas) then return end
	local needs_commit = false
	for _, popup in ipairs(self.open_popups) do
		if popup.is_attached then
			if popup:update_subsurface_position() then needs_commit = true end
		elseif not popup.parent and (old and should_fit_client_side(popup.placement, old)
			or surroundings and should_fit_client_side(popup.placement, surroundings)) then
			popup:move(popup.placement)
		end
	end
	if needs_commit then self.surface:commit() end
	-- The window has moved, and may still be moving.
	if old then self:schedule_repositioning() end
end

-- Returns the width of all monitors that the window lies on in logical pixels, or nil if it's only one or if that's unknown.
function Popups:get_spanned_width()
	--: returns(Optional(Number))
	local surroundings = self.surroundings
	if not surroundings or #surroundings.work_areas < 2 then return nil end
	local left, right = math.huge, -math.huge
	for _, area in ipairs(surroundings.work_areas) do left, right = min(left, area.x), max(right, area.x + area.width) end
	return right - left
end

-- Places the popups again if that's due. Call this when get_next_run_at_ms is reached.
function Popups:run_timers(now_ms)
	--: is(now_ms, Number)
	--: returns()
	if self.is_reposition_requested then
		self.is_reposition_requested = false
		self.next_reposition_at_ms = min(self.next_reposition_at_ms or math.huge, now_ms + REPOSITION_INTERVAL_MS)
	end
	local next_reposition_at_ms = self.next_reposition_at_ms
	if not next_reposition_at_ms or now_ms < next_reposition_at_ms then return end
	self.equal_answers_needed = max(0, self.equal_answers_needed - 1)
	if #self.open_popups == 0 then
		self.next_reposition_at_ms = nil
		return
	end
	for _, popup in ipairs(self.open_popups) do
		if not popup.parent and not popup.is_popup_closed and popup.surface.presented_logical_width then popup:move(popup.placement) end
	end
	if self.request_surroundings then self.request_surroundings() end
	local is_settling = self.equal_answers_needed > 0 or self.may_be_moving
	self.next_reposition_at_ms = now_ms + (is_settling and REPOSITION_INTERVAL_MS or RECHECK_INTERVAL_MS)
end

-- Returns when run_timers has to be called next. nil: There's no need.
function Popups:get_next_run_at_ms()
	--: returns(Optional(Number))
	return self.is_reposition_requested and 0 or self.next_reposition_at_ms
end

-- should_notify: Whether to send "popup_closed" for each.
function Popups:close_all(should_notify)
	--: is(should_notify, Boolean)
	--: returns()
	for i = #self.open_popups, 1, -1 do
		local popup = self.open_popups[i]
		if popup then popup:close_with_children(should_notify) end
	end
end

function Popup:handle_configure(payload)
	--: is(payload, String)
	--: returns()
	local surface, rect, is_first = self.surface, self.pending_rect, not self.is_configured
	local xdg_surface_id = self.xdg_surface_id
	if not xdg_surface_id then return end
	self.popups.context.connection:send(xdg_surface_id, 4, payload:sub(1, 4)) -- ack_configure
	self.is_configured, self.pending_rect = true, nil
	local token = self.next_configure_token
	if token then self.configured_token, self.next_configure_token = token, nil end
	local width, height = surface.logical_width, surface.logical_height
	local has_moved = rect ~= nil and (rect.x ~= self.x or rect.y ~= self.y)
	if has_moved then self.popups:schedule_repositioning() end
	if rect then
		self.x, self.y = rect.x, rect.y
		local margin = self.logical_margin
		if rect.width > 0 and rect.height > 0 then
			width, height = rect.width + margin.left + margin.right, rect.height + margin.top + margin.bottom
		end
	end
	if is_first then
		surface.logical_width, surface.logical_height = width, height
		surface:update_device_size()
	elseif width ~= surface.logical_width or height ~= surface.logical_height then
		surface:resize(width, height)
	elseif surface.presented_logical_width and has_moved then
		-- A new position only takes effect with a commit, and there's nothing new to draw.
		surface:commit()
	end
end

-- Returns the position of its surface relative to the window's top left corner, in logical pixels.
function Popup:get_logical_position()
	--: returns(Number, Number)
	local x, y = self.x, self.y
	local parent = self.parent
	while parent do
		x, y, parent = x + parent.x, y + parent.y, parent.parent
	end
	return x - self.logical_margin.left, y - self.logical_margin.top
end

-- Excludes the margin from the window geometry and the input region. Both take effect with the next commit.
function Popup:update_window_geometry()
	--: returns()
	local surface, margin, context = self.surface, self.logical_margin, self.popups.context
	local width, height, connection = surface.logical_width, surface.logical_height, context.connection
	local reserved_width = floor((self.placement.reserved_right_device_width or 0) / surface.scale)
	local is_pointer_transparent = self.placement.is_pointer_transparent
	if margin == NO_MARGIN and reserved_width == 0 and self.sent_reserved_right_width == 0 and not is_pointer_transparent
		or width == self.sent_geometry_width and height == self.sent_geometry_height and reserved_width == self.sent_reserved_right_width then
		return
	end
	self.sent_geometry_width, self.sent_geometry_height, self.sent_reserved_right_width = width, height, reserved_width
	local inner_height = u32(max(1, height - margin.top - margin.bottom))
	local input_rect = u32(margin.left) .. u32(margin.top) .. u32(max(1, width - margin.left - margin.right - reserved_width)) .. inner_height
	local geometry = u32(margin.left) .. u32(margin.top) .. u32(max(1, width - margin.left - margin.right)) .. inner_height
	local xdg_surface_id = self.xdg_surface_id
	if xdg_surface_id then connection:send(xdg_surface_id, 3, geometry) end -- set_window_geometry
	local region_id = connection:new_id()
	connection:send(context.compositor_id, 1, u32(region_id)) -- create_region
	if not is_pointer_transparent then connection:send(region_id, 1, input_rect) end -- add
	connection:send(surface.id, 5, u32(region_id)) -- set_input_region
	connection:destroy(region_id, 0)
end

function Popup:get_position()
	--: returns(Number, Number)
	local x, y = self:get_logical_position()
	local scale = self.popups.surface.scale
	return x * scale, y * scale
end

function Popup:predict_position(placement)
	--: is(placement, PopupPlacement)
	--: returns(Optional(Number), Number)
	local all = self.popups
	local surroundings, scale = all.surroundings, all.surface.scale
	if not surroundings or self.parent or not (self.is_attached or should_fit_client_side(placement, surroundings)) then return nil, 0 end
	local x, y = popup_work_area_fitting.compute_popup_position_in_work_areas(placement, to_logical_size(placement.device_width, scale), to_logical_size(placement.device_height, scale),
		scale, surroundings.work_areas)
	return (x - self.logical_margin.left) * scale, (y - self.logical_margin.top) * scale
end

function Popup:can_draw_frame()
	--: returns(Boolean)
	return self.is_configured and not self.is_popup_closed and self.surface:can_draw_frame()
end

function Popup:is_placed()
	--: returns(Boolean)
	return self.is_configured and not self.deferred_placement and self.configured_token == self.last_reposition_token
end

function Popup:present_frame(display_list, changed_rects)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(region.PixelBounds))
	--: returns()
	if self.is_configured and not self.is_popup_closed then self.surface:present_frame(display_list, changed_rects) end
end

-- Excludes the part that is over the window, where the window itself draws the effects (backdrop.backdrop_renderer).
function Popup:set_background_blur(rounded_rects)
	--: is(rounded_rects, List(popups.RoundedRect))
	--: returns(Boolean)
	local all, window_blur = self.popups, self.popups.background_blur
	if self.is_popup_closed or not window_blur or not self.background_blur and (#rounded_rects == 0 or not window_blur.is_supported) then
		return false
	end
	local background_blur = self.background_blur or window_blur:create_for_another_surface()
	self.background_blur = background_blur
	local x, y = self:get_logical_position()
	local window_surface = all.surface
	local window_rect = { x = -x, y = -y, width = window_surface.presented_logical_width or window_surface.logical_width,
		height = window_surface.presented_logical_height or window_surface.logical_height }
	--: is(window_rect, LogicalRect)
	return background_blur:set_blurred_areas(self.surface.id, rounded_rects, window_rect)
end

function Popup:apply_deferred_placement()
	--: returns()
	local placement = self.deferred_placement
	if placement and self.surface.presented_logical_width then
		self.deferred_placement = nil
		self:move(placement)
	end
end

-- Call this after the window has presented a frame. Some placements may only fit after the window was resized.
function Popups:on_window_frame_presented(is_resized)
	--: is(is_resized, Boolean)
	--: returns()
	if not is_resized then return end
	for _, popup in ipairs(self.open_popups) do
		local placement = popup.cut_placement
		if placement and not popup.parent then popup:move(popup.deferred_placement or placement) end
	end
end

function Popup:open_popup(placement)
	--: is(placement, PopupPlacement)
	--: returns(Optional(Popup), Optional(String))
	return self.popups:open(self, placement)
end

-- Applies the placement to a popup that is part of the window. Returns whether the window has to commit.
function Popup:update_subsurface_position()
	--: returns(Boolean)
	local all, surface, placement = self.popups, self.surface, self.placement
	local surroundings, scale = all.surroundings, all.surface.scale
	local width, height = to_logical_size(placement.device_width, scale), to_logical_size(placement.device_height, scale)
	local x, y = popup_work_area_fitting.compute_popup_position_in_work_areas(placement, width, height, scale, surroundings and surroundings.work_areas or {})
	self.x, self.y = x, y
	surface:resize(width, height)
	if x == self.sent_x and y == self.sent_y then return false end
	self.sent_x, self.sent_y = x, y
	all.context.connection:send(self.id, 1, u32(x) .. u32(y)) -- set_position
	return true
end

function Popup:move(placement)
	--: is(placement, PopupPlacement)
	--: returns(Boolean)
	local all, parent = self.popups, self.parent
	self.placement = placement
	if self.is_popup_closed then return false end
	if self.is_attached then
		if self:update_subsurface_position() then all.surface:commit() end
		return true
	end
	if all.xdg_wm_base.version < 3 then return false end
	-- xdg_popup.reposition requires a mapped popup.
	if not self.surface.presented_logical_width then
		self.deferred_placement = placement
		return true
	end
	local connection = all.context.connection
	local positioner_id, is_cut = all:create_positioner(parent and parent.surface or all.surface, parent and parent.logical_margin or NO_MARGIN,
		placement)
	self.cut_placement = is_cut and placement or nil
	self.last_reposition_token = self.last_reposition_token + 1
	connection:send(self.id, 2, u32(positioner_id) .. u32(self.last_reposition_token)) -- reposition
	connection:destroy(positioner_id, 0)
	return true
end

-- Closes the popups that belong to it first, as the protocol requires.
-- should_notify: Whether to send "popup_closed" for each.
function Popup:close_with_children(should_notify)
	--: is(should_notify, Boolean)
	--: returns()
	if self.is_popup_closed then return end
	local all = self.popups
	local open_popups, connection = all.open_popups, all.context.connection
	for i = #open_popups, 1, -1 do
		local popup = open_popups[i]
		if popup and popup.parent == self then popup:close_with_children(should_notify) end
	end
	self.is_popup_closed = true
	for i, popup in ipairs(open_popups) do
		if popup == self then
			table.remove(open_popups, i)
			break
		end
	end
	local background_blur = self.background_blur
	if background_blur then background_blur:release_surface() end
	connection:destroy(self.id, 0)
	local xdg_surface_id = self.xdg_surface_id
	if xdg_surface_id then connection:destroy(xdg_surface_id, 0) end
	self.surface:close()
	if should_notify then all.on_event("popup_closed", self) end
end

function Popup:close()
	--: returns()
	self:close_with_children(false)
end
--: extends(Popup, popups.Popup)

-- Returns the popups of a window. Call set_parent_surface before you open any.
return function(context, xdg_wm_base, surface, on_event)
	--: is(context, surfaces.SurfaceContext); is(xdg_wm_base, XdgWmBase); is(surface, Surface)
	--: is(on_event, Function({ PopupEvent, Popup }, {}))
	--: returns(Popups)
	-- next_reposition_at_ms: When run_timers places the popups again.
	-- is_reposition_requested: Whether run_timers has to set that time.
	-- equal_answers_needed: How many more answers in a row have to be the same.
	local self = setmetatable({ context = context, xdg_wm_base = xdg_wm_base, surface = surface, xdg_surface_id = nil, on_event = on_event,
		open_popups = {}, layer_surface = nil, seat_id = nil, input_serial = nil, background_blur = nil, equal_answers_needed = 0,
		next_reposition_at_ms = nil, is_reposition_requested = false, may_be_moving = false, surroundings = nil, subcompositor_id = nil,
		request_surroundings = nil }, Popups)
	--: is(self.open_popups, List(Popup)); is(self.xdg_surface_id, Optional(Number)); is(self.seat_id, Optional(Number))
	--: is(self.input_serial, Optional(Number)); is(self.next_reposition_at_ms, Optional(Number)); is(self.may_be_moving, Boolean)
	--: is(self.surroundings, Optional(PopupSurroundings)); is(self.subcompositor_id, Optional(Number))
	--: is(self.request_surroundings, Optional(Function({}, {})))
	return self
end
