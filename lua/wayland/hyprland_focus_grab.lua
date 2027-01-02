-- A focus grab of hyprland-focus-grab-v1 (https://github.com/hyprwm/hyprland-protocols): while it lasts, input stays with the surfaces in it,
-- and a press outside of them ends it. Unlike a layer surface, it works with an ordinary window, which keeps Hyprland's border, shadow,
-- blur, rounded corners and placement. Only Hyprland offers it.
--: local connections = require("wayland.connection")
local wire = require("wayland.wire_format")

local u32 = wire.u32

local M = {}

M.FOCUS_GRAB_MANAGER_INTERFACE = "hyprland_focus_grab_manager_v1"

local HyprlandFocusGrab = {}
HyprlandFocusGrab.__index = HyprlandFocusGrab

-- Puts the surfaces that aren't in the grab into it, and starts the grab again if it was cleared. The surfaces have to be mapped.
-- A surface leaves the grab when it's destroyed.
function HyprlandFocusGrab:include_surfaces_in_focus_grab(wl_surface_ids)
	--: is(wl_surface_ids, List(Number))
	--: returns()
	local connection = self.connection
	local is_now_in_focus_grab_by_wl_surface_id, was_surface_added = {}, false --: is(is_now_in_focus_grab_by_wl_surface_id, Map(Number, Boolean))
	for _, wl_surface_id in ipairs(wl_surface_ids) do
		if not self.is_in_focus_grab_by_wl_surface_id[wl_surface_id] then
			connection:send(self.focus_grab_object_id, 0, u32(wl_surface_id)) -- add_surface
			was_surface_added = true
		end
		is_now_in_focus_grab_by_wl_surface_id[wl_surface_id] = true
	end
	self.is_in_focus_grab_by_wl_surface_id = is_now_in_focus_grab_by_wl_surface_id
	if was_surface_added then connection:send(self.focus_grab_object_id, 2) end -- commit
end

-- Ends the grab. Call this before the surfaces are destroyed, or on_focus_grab_cleared is called.
function HyprlandFocusGrab:close()
	--: returns()
	self.connection:destroy(self.focus_grab_object_id, 3)
end

-- Grabs nothing until include_surfaces_in_focus_grab() is called.
-- focus_grab_manager_id: The bound global.
-- on_focus_grab_cleared: Called when Hyprland ends the grab: after a press outside of the surfaces, or when something else, such as a popup
--   with a grab, takes the input.
function M.create_hyprland_focus_grab(connection, focus_grab_manager_id, on_focus_grab_cleared)
	--: is(connection, connections.Connection); is(focus_grab_manager_id, Number); is(on_focus_grab_cleared, Function({}, {}))
	--: returns(HyprlandFocusGrab)
	local self = setmetatable({ connection = connection, focus_grab_object_id = 0, is_in_focus_grab_by_wl_surface_id = {} }, HyprlandFocusGrab)
	--: is(self.is_in_focus_grab_by_wl_surface_id, Map(Number, Boolean))
	self.focus_grab_object_id = connection:new_id(function(opcode)
		if opcode ~= 0 then return end -- cleared
		self.is_in_focus_grab_by_wl_surface_id = {}
		on_focus_grab_cleared()
	end)
	connection:send(focus_grab_manager_id, 0, u32(self.focus_grab_object_id)) -- create_grab
	return self
end

M.HyprlandFocusGrab = HyprlandFocusGrab

return M
