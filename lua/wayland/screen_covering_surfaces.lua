-- Transparent layer-shell surfaces that cover every screen below one window, so that a press outside of it arrives at this program. Wayland
-- reports presses only to the program whose surface they are on, so the press doesn't also reach what is behind.
--: local descriptors = require("linux.descriptors")
local layers = require("wayland.layer")
--: local surfaces = require("wayland.surface")
local window_roles = require("window.window_role")
local wire = require("wayland.wire_format")

local u32 = wire.u32

-- surface_context: With a viewporter_id, a buffer of one pixel is enough. Its create_shared_memory() returns zeroed memory, which is
-- transparent as pixels.
--: extends(ScreenCoveringSurfacesOptions, layers.LayerShellBinding)
--: ScreenCoveringSurfacesOptions = {
--:   surface_context = surfaces.SurfaceContext, layer_shell_id = Number, layer_shell_version = Number, layer_surface_namespace = String,
--: }
--: is_data_type(ScreenCoveringSurfacesOptions)

--: ScreenCoveringSurface = {
--:   covering_wl_surface_id = Number, layer_surface = layers.LayerSurface, viewport_id = Optional(Number), transparent_buffer_id = Optional(Number),
--:   transparent_buffer_memory = Optional(descriptors.SharedMemory),
--: }

local SCREEN_COVERING_ROLE = { discriminator = "pinned", level = "above all", edges = { top = true, right = true, bottom = true, left = true },
	reserved_space_mode = { discriminator = "ignores" }, keyboard_focus_mode = "never" }
--: is(SCREEN_COVERING_ROLE, window_roles.PinnedWindow)

local ScreenCoveringSurfaces = {}
ScreenCoveringSurfaces.__index = ScreenCoveringSurfaces

local M = {}

local function release_surface_buffer(self, covering_surface)
	--: is(self, ScreenCoveringSurfaces); is(covering_surface, ScreenCoveringSurface)
	--: returns()
	local buffer_id, shared_memory = covering_surface.transparent_buffer_id, covering_surface.transparent_buffer_memory
	if buffer_id then self.options.surface_context.connection:destroy(buffer_id, 0) end
	if shared_memory then shared_memory:free() end
	covering_surface.transparent_buffer_id, covering_surface.transparent_buffer_memory = nil, nil
end

-- Attaches a transparent buffer, which shows the surface with this size.
local function show_covering_surface(self, covering_surface, width, height)
	--: is(self, ScreenCoveringSurfaces); is(covering_surface, ScreenCoveringSurface); is(width, Number); is(height, Number)
	--: returns()
	local options = self.options
	local surface_context, viewport_id = options.surface_context, covering_surface.viewport_id
	local connection = surface_context.connection
	local buffer_width, buffer_height = viewport_id and 1 or width, viewport_id and 1 or height
	local shared_memory = surface_context.create_shared_memory(buffer_width * buffer_height * 4)
	if not shared_memory then return end
	release_surface_buffer(self, covering_surface)
	local pool_id, buffer_id = connection:new_id(), connection:new_id()
	connection:send(surface_context.shm_id, 0, u32(pool_id) .. u32(shared_memory.size), { shared_memory.fd }) -- create_pool
	connection:send(pool_id, 0, u32(buffer_id) .. u32(0) .. u32(buffer_width) .. u32(buffer_height) .. u32(buffer_width * 4) .. u32(0)) -- create_buffer ARGB8888
	connection:destroy(pool_id, 1)
	covering_surface.transparent_buffer_id, covering_surface.transparent_buffer_memory = buffer_id, shared_memory
	connection:send(covering_surface.covering_wl_surface_id, 1, u32(buffer_id) .. u32(0) .. u32(0)) -- attach
	if viewport_id then connection:send(viewport_id, 2, u32(width) .. u32(height)) end -- set_destination
	connection:send(covering_surface.covering_wl_surface_id, 2, u32(0) .. u32(0) .. u32(width) .. u32(height)) -- damage
	connection:send(covering_surface.covering_wl_surface_id, 6) -- commit
end

-- Covers the screen of this output.
function ScreenCoveringSurfaces:cover_output(output_id)
	--: is(output_id, Number)
	--: returns()
	local options = self.options
	local surface_context = options.surface_context
	local connection, viewporter_id = surface_context.connection, surface_context.viewporter_id
	if self.screen_covering_surfaces_by_output_id[output_id] then return end
	local surface_id = connection:new_id()
	connection:send(surface_context.compositor_id, 0, u32(surface_id)) -- create_surface
	local viewport_id = nil --: is(viewport_id, Optional(Number))
	if viewporter_id then
		viewport_id = connection:new_id()
		connection:send(viewporter_id, 1, u32(viewport_id) .. u32(surface_id)) -- get_viewport
	end
	local layer_surface = layers.create_layer_surface({ connection = connection, layer_shell_id = options.layer_shell_id,
		layer_shell_version = options.layer_shell_version, surface_id = surface_id, namespace = options.layer_surface_namespace, output_id = output_id,
		on_configured = function(width, height)
			local covering_surface = self.screen_covering_surfaces_by_output_id[output_id]
			if covering_surface then show_covering_surface(self, covering_surface, width, height) end
		end,
		on_closed = function() self:uncover_output(output_id) end }, SCREEN_COVERING_ROLE, 0, 0)
	local covering_surface = { covering_wl_surface_id = surface_id, layer_surface = layer_surface, viewport_id = viewport_id, transparent_buffer_id = nil, transparent_buffer_memory = nil }
	--: is(covering_surface, ScreenCoveringSurface)
	self.screen_covering_surfaces_by_output_id[output_id] = covering_surface
	connection:send(surface_id, 6) -- commit
end

function ScreenCoveringSurfaces:uncover_output(output_id)
	--: is(output_id, Number)
	--: returns()
	local connection, covering_surface = self.options.surface_context.connection, self.screen_covering_surfaces_by_output_id[output_id]
	if not covering_surface then return end
	self.screen_covering_surfaces_by_output_id[output_id] = nil
	covering_surface.layer_surface:close()
	if covering_surface.viewport_id then connection:destroy(covering_surface.viewport_id, 0) end
	connection:destroy(covering_surface.covering_wl_surface_id, 0)
	release_surface_buffer(self, covering_surface)
end

-- Returns whether the surface is one of these.
function ScreenCoveringSurfaces:is_screen_covering_surface(surface_id)
	--: is(surface_id, Number)
	--: returns(Boolean)
	for _, covering_surface in pairs(self.screen_covering_surfaces_by_output_id) do
		if covering_surface.covering_wl_surface_id == surface_id then return true end
	end
	return false
end

function ScreenCoveringSurfaces:close()
	--: returns()
	local output_ids = {} --: is(output_ids, List(Number))
	for output_id in pairs(self.screen_covering_surfaces_by_output_id) do output_ids[#output_ids + 1] = output_id end
	for _, output_id in ipairs(output_ids) do self:uncover_output(output_id) end
end

-- Covers no screen until cover_output() is called.
function M.create_screen_covering_surfaces(options)
	--: is(options, ScreenCoveringSurfacesOptions)
	--: returns(ScreenCoveringSurfaces)
	local self = setmetatable({ options = options, screen_covering_surfaces_by_output_id = {} }, ScreenCoveringSurfaces)
	--: is(self.screen_covering_surfaces_by_output_id, Map(Number, ScreenCoveringSurface))
	return self
end

M.ScreenCoveringSurfaces = ScreenCoveringSurfaces

return M
