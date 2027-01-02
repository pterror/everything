-- Surfaces that are pinned to the screen with zwlr_layer_shell_v1 (https://wayland.app/protocols/wlr-layer-shell-unstable-v1).
-- wlroots-based compositors, KWin, Hyprland, niri and COSMIC support it, but Mutter doesn't.
local connections = require("wayland.connection")
local window_roles = require("window.window_role")
local wire = require("wayland.wire_format")

local ceil, max = math.ceil, math.max
local u32, read_u32 = wire.u32, wire.read_u32

local M = {}

M.INTERFACE = "zwlr_layer_shell_v1"

-- layer_shell_id, layer_shell_version: The bound global.
--: LayerShellBinding = { layer_shell_id = Number, layer_shell_version = Number }
--: is_data_type(LayerShellBinding)

-- namespace: Users can refer to it in rules of their compositor.
-- output_id: nil: The compositor chooses.
-- on_configured: Receives the size in logical pixels. Nothing can be shown before the first call.
-- on_closed: Called when the compositor closes the surface.
--: extends(LayerSurfaceOptions, LayerShellBinding)
--: LayerSurfaceOptions = {
--:   connection = connections.Connection, layer_shell_id = Number, layer_shell_version = Number, surface_id = Number, namespace = String,
--:   output_id = Optional(Number), on_configured = Function({ Number, Number }, {}), on_closed = Function({}, {}),
--: }
--: is_data_type(LayerSurfaceOptions)

local LAYER_NUMBERS = { ["behind all"] = 0, ["behind windows"] = 1, ["above windows"] = 2, ["above all"] = 3 }
--: is(LAYER_NUMBERS, Map(String, Number))
local KEYBOARD_INTERACTIVITY_NUMBERS = { never = 0, all = 1, ["when clicked"] = 2 } --: is(KEYBOARD_INTERACTIVITY_NUMBERS, Map(String, Number))
-- The versions that introduced on-demand keyboard interactivity and set_layer.
local ON_DEMAND_KEYBOARD_VERSION, SET_LAYER_VERSION = 4, 2

-- A zwlr_layer_surface_v1.
local LayerSurface = {}
LayerSurface.__index = LayerSurface

-- Returns why a window can't have this role, or nil. global: The one of INTERFACE, or nil if the compositor has none.
function M.find_role_error(global, window_role)
	--: is(global, Optional(wire.Global)); is(window_role, window_roles.WindowRole)
	--: returns(Optional(String))
	if window_role.discriminator == "ordinary" then return nil end
	if not global then return "this desktop doesn't support the layer-shell protocol" end
	if window_role.keyboard_focus_mode == "when clicked" and global.version < ON_DEMAND_KEYBOARD_VERSION then
		return "this desktop's layer-shell is too old for keyboard focus on click"
	end
	return window_roles.find_validation_error(window_role)
end

-- Sends everything except the layer, which is set differently at creation.
local function send_layer_state(self, window_role, width, height)
	--: is(self, LayerSurface); is(window_role, window_roles.PinnedWindow); is(width, Number); is(height, Number)
	--: returns()
	local connection, id = self.options.connection, self.id
	local edges, gaps, reserved_space = window_role.edges, window_role.gaps, window_role.reserved_space_mode
	-- 0 means to fill the available space, which is only allowed between two opposite edges.
	local sent_width = edges.left and edges.right and 0 or max(1, ceil(width))
	local sent_height = edges.top and edges.bottom and 0 or max(1, ceil(height))
	local exclusive_zone = 0
	if reserved_space.discriminator == "ignores" then
		exclusive_zone = -1
	elseif reserved_space.discriminator == "keeps free" then
		local edge = window_roles.find_reservable_edge(window_role)
		exclusive_zone = ceil(reserved_space.reserved_size or (edge == "top" or edge == "bottom") and sent_height or sent_width)
	else
		exclusive_zone = 0 -- "stays out"
	end
	self.sent_width, self.sent_height = sent_width, sent_height
	local anchor = (edges.top and 1 or 0) + (edges.bottom and 2 or 0) + (edges.left and 4 or 0) + (edges.right and 8 or 0)
	local margin = gaps and u32(ceil(gaps.top)) .. u32(ceil(gaps.right)) .. u32(ceil(gaps.bottom)) .. u32(ceil(gaps.left)) or u32(0):rep(4)
	connection:send(id, 0, u32(sent_width) .. u32(sent_height)) -- set_size
	connection:send(id, 1, u32(anchor)) -- set_anchor
	connection:send(id, 2, u32(exclusive_zone)) -- set_exclusive_zone
	connection:send(id, 3, margin) -- set_margin
	connection:send(id, 4, u32(KEYBOARD_INTERACTIVITY_NUMBERS[window_role.keyboard_focus_mode] ?? 0)) -- set_keyboard_interactivity
end

-- width, height: The preferred size in logical pixels. It applies on the axes where the edges don't determine the size.
function M.create_layer_surface(options, window_role, width, height)
	--: is(options, LayerSurfaceOptions); is(window_role, window_roles.PinnedWindow); is(width, Number); is(height, Number)
	--: returns(LayerSurface)
	local connection = options.connection
	local id = connection:new_id()
	connection:send(options.layer_shell_id, 0, u32(id) .. u32(options.surface_id) .. u32(options.output_id or 0)
		.. u32(LAYER_NUMBERS[window_role.level] ?? 2) .. wire.string(options.namespace)) -- get_layer_surface
	local self = setmetatable({ options = options, id = id, level = window_role.level, sent_width = width, sent_height = height }, LayerSurface)
	--: is(self.level, String)
	connection:set_event_handler(id, function(opcode, payload)
		if opcode == 0 then -- configure
			connection:send(id, 6, payload:sub(1, 4)) -- ack_configure
			local new_width, new_height = read_u32(payload, 4), read_u32(payload, 8)
			options.on_configured(new_width > 0 and new_width or max(1, self.sent_width), new_height > 0 and new_height or max(1, self.sent_height))
		elseif opcode == 1 then -- closed
			options.on_closed()
		end
	end)
	send_layer_state(self, window_role, width, height)
	return self
end

-- Changes everything except the screen. This applies with the next commit of the surface, which the caller has to make.
-- Returns false if it needs a new surface.
function LayerSurface:update(window_role, width, height)
	--: is(window_role, window_roles.PinnedWindow); is(width, Number); is(height, Number)
	--: returns(Boolean)
	if window_role.level ~= self.level then
		if self.options.layer_shell_version < SET_LAYER_VERSION then return false end
		self.level = window_role.level
		self.options.connection:send(self.id, 8, u32(LAYER_NUMBERS[window_role.level] ?? 2)) -- set_layer
	end
	send_layer_state(self, window_role, width, height)
	return true
end

-- Makes this the parent of an xdg_popup that was created without one.
function LayerSurface:set_as_popup_parent(popup_id)
	--: is(popup_id, Number)
	--: returns()
	self.options.connection:send(self.id, 5, u32(popup_id)) -- get_popup
end

-- Call this before the surface is destroyed.
function LayerSurface:close()
	--: returns()
	self.options.connection:destroy(self.id, 7)
end

M.LayerSurface = LayerSurface

return M
