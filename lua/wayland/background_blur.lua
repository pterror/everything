-- Lets the compositor blur what is behind a translucent window, through ext-background-effect-v1 (wayland-protocols, staging) or KWin's
-- older org_kde_kwin_blur (plasma-wayland-protocols).
local blur_rectangles = require("window.blur_rectangles")
local connections = require("wayland.connection")
local display_lists = require("draw.display_list")
local popups = require("window.popup")
local wire = require("wayland.wire_format")

local u32, read_u32 = wire.u32, wire.read_u32
local ceil, floor = math.ceil, math.floor

local M = {}

local EXT_INTERFACE, KDE_INTERFACE = "ext_background_effect_manager_v1", "org_kde_kwin_blur_manager"

-- on_support_changed: Receives whether the compositor can blur. Even then it may not blur anything, such as Hyprland if blur is disabled in
-- its settings.
--: BackgroundBlurOptions = {
--:   connection = connections.Connection, compositor_id = Number, on_support_changed = Function({ Boolean }, {}),
--: }
--: is_data_type(BackgroundBlurOptions)

-- The blur of one surface.
local BackgroundBlur = {}
BackgroundBlur.__index = BackgroundBlur

-- Returns nil if the compositor doesn't support blur.
function M.create_background_blur(options)
	--: is(options, BackgroundBlurOptions)
	--: returns(Optional(BackgroundBlur))
	local connection = options.connection
	local ext_global, kde_global = connection:find_global(EXT_INTERFACE), connection:find_global(KDE_INTERFACE)
	local global = ext_global or kde_global
	if not global then return nil end
	local self = setmetatable({ connection = connection, compositor_id = options.compositor_id, manager_id = (connection:bind(global, 1)),
		is_kde = ext_global == nil, effect_id = nil, sent_areas = nil, is_supported = ext_global == nil }, BackgroundBlur)
	--: is(self.effect_id, Optional(Number)); is(self.sent_areas, Optional(String))
	if ext_global then
		connection:set_event_handler(self.manager_id, function(opcode, payload)
			if opcode ~= 0 then return end -- capabilities
			local is_supported = read_u32(payload, 0) % 2 == 1
			if is_supported == self.is_supported then return end
			self.is_supported = is_supported
			options.on_support_changed(is_supported)
		end)
	end
	return self
end

function BackgroundBlur:create_for_another_surface()
	--: returns(BackgroundBlur)
	return setmetatable({ connection = self.connection, compositor_id = self.compositor_id, manager_id = self.manager_id, is_kde = self.is_kde,
		effect_id = nil, sent_areas = nil, is_supported = self.is_supported }, BackgroundBlur)
end

-- Returns the id of a wl_region.
local function create_region(self, rounded_rects, excluded_rect)
	--: is(self, BackgroundBlur); is(rounded_rects, List(popups.RoundedRect)); is(excluded_rect, Optional(display_lists.LogicalRect))
	--: returns(Number)
	local connection = self.connection
	local region_id = connection:new_id()
	connection:send(self.compositor_id, 1, u32(region_id)) -- create_region
	blur_rectangles.visit_covering_rects(rounded_rects, function(x, y, width, height)
		connection:send(region_id, 1, u32(x) .. u32(y) .. u32(width) .. u32(height)) -- add
	end)
	if excluded_rect then
		connection:send(region_id, 2, u32(floor(excluded_rect.x)) .. u32(floor(excluded_rect.y)) .. u32(ceil(excluded_rect.width))
			.. u32(ceil(excluded_rect.height))) -- subtract
	end
	return region_id
end

-- Blurs what is behind these areas of the surface, in logical pixels, from its next commit on. An empty list turns the blur off.
-- Returns whether this is a change.
function BackgroundBlur:set_blurred_areas(surface_id, rounded_rects, excluded_rect)
	--: is(surface_id, Number); is(rounded_rects, List(popups.RoundedRect)); is(excluded_rect, Optional(display_lists.LogicalRect))
	--: returns(Boolean)
	local connection, areas = self.connection, ""
	for _, rect in ipairs(rounded_rects) do
		areas = areas .. ("%g %g %g %g %g "):format(rect.x, rect.y, rect.width, rect.height, rect.corner_radius_px)
	end
	if #rounded_rects > 0 and excluded_rect then
		areas = areas .. ("except %g %g %g %g"):format(excluded_rect.x, excluded_rect.y, excluded_rect.width, excluded_rect.height)
	end
	if areas == self.sent_areas then return false end
	self.sent_areas = areas
	if #rounded_rects == 0 and self.is_kde then
		local old_effect_id = self.effect_id
		if not old_effect_id then return false end
		connection:send(self.manager_id, 1, u32(surface_id)) -- unset
		connection:destroy(old_effect_id, 2)
		self.effect_id = nil
		return true
	end
	-- An empty region is different from none: without one, Hyprland blurs the window according to its settings.
	local effect_id = self.effect_id
	if not effect_id then
		effect_id = connection:new_id()
		connection:send(self.manager_id, self.is_kde and 0 or 1, u32(effect_id) .. u32(surface_id)) -- create, get_background_effect
		connection:set_event_handler(effect_id, function() end)
		self.effect_id = effect_id
	end
	local region_id = create_region(self, rounded_rects, excluded_rect)
	connection:send(effect_id, 1, u32(region_id)) -- set_region, set_blur_region
	if self.is_kde then connection:send(effect_id, 0) end -- commit
	connection:destroy(region_id, 0)
	return true
end

-- Call this before the surface is destroyed. It can be used for another surface afterward.
function BackgroundBlur:release_surface()
	--: returns()
	local effect_id = self.effect_id
	if effect_id then self.connection:destroy(effect_id, self.is_kde and 2 or 0) end
	self.effect_id, self.sent_areas = nil, nil
end

M.BackgroundBlur = BackgroundBlur

return M
