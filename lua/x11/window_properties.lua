-- The properties and messages by which a window communicates with the window manager: the Inter-Client Communication Conventions Manual 2.0
-- (ICCCM, https://www.x.org/releases/X11R7.7/doc/xorg-docs/icccm/icccm.html) and the Extended Window Manager Hints 1.5 (EWMH,
-- https://specifications.freedesktop.org/wm-spec/latest/).
local latin1 = require("window.latin1")
local popups = require("window.popup")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local u16, u32 = wire.u16, wire.u32
local OPCODES = server_connections.OPCODES

--: local DeviceRect = popups.DeviceRect
--: local X11ServerConnection = server_connections.X11ServerConnection
-- "ordinary", "panel", "desktop background", "menu", "tooltip", "dragged image".
--: X11WindowType = OneOf("NORMAL", "DOCK", "DESKTOP", "POPUP_MENU", "TOOLTIP", "DND")

local M = {}

local CONFIGURE_X, CONFIGURE_Y, CONFIGURE_WIDTH, CONFIGURE_HEIGHT, CONFIGURE_SIBLING, CONFIGURE_STACK_MODE = 1, 2, 4, 8, 32, 64
local STACK_BELOW = 1
-- SubstructureNotify and SubstructureRedirect, which messages for the window manager are sent with.
local WINDOW_MANAGER_EVENT_MASK = 0x80000 + 0x100000
local STATIC_GRAVITY = 10
local UNMAP_NOTIFY = 18
-- The source indications of EWMH.
M.SOURCE_APPLICATION, M.SOURCE_USER = 1, 2

M.ATOM_NAMES = { "WM_PROTOCOLS", "WM_DELETE_WINDOW", "_NET_WM_PING", "_NET_WM_SYNC_REQUEST", "_NET_WM_SYNC_REQUEST_COUNTER", "_NET_WM_NAME",
	"_NET_WM_PID", "WM_CLIENT_MACHINE", "_NET_WM_WINDOW_TYPE", "_NET_WM_STATE", "_NET_WM_STATE_MAXIMIZED_VERT",
	"_NET_WM_STATE_MAXIMIZED_HORZ", "_NET_WM_STATE_FULLSCREEN", "_NET_WM_STATE_HIDDEN", "_NET_WM_STATE_STICKY", "_NET_WM_STATE_ABOVE",
	"_NET_WM_STATE_BELOW", "_NET_WM_STATE_SKIP_TASKBAR", "_NET_WM_STATE_SKIP_PAGER", "_NET_WM_DESKTOP", "_NET_WM_USER_TIME",
	"_MOTIF_WM_HINTS", "_PDOG_WINDOW_TAG", "UTF8_STRING" }
--: is(M.ATOM_NAMES, List(String))

local function encode_numbers(numbers)
	--: is(numbers, List(Number))
	--: returns(String)
	local encoded = {} --: is(encoded, List(String))
	for index, number in ipairs(numbers) do encoded[index] = u32(number) end
	return table.concat(encoded)
end

local function set_atoms(connection, window_id, property_name, atom_names)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(property_name, String); is(atom_names, List(String))
	--: returns()
	local atoms = {} --: is(atoms, List(Number))
	for index, name in ipairs(atom_names) do atoms[index] = connection:get_atom(name) end
	connection:change_property(window_id, property_name, "ATOM", 32, encode_numbers(atoms))
end

function M.set_title(connection, window_id, title)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(title, String)
	--: returns()
	connection:change_property(window_id, "_NET_WM_NAME", "UTF8_STRING", 8, title)
	connection:change_property(window_id, "WM_NAME", "STRING", 8, latin1.from_utf8(title))
end

-- Sets what identifies the program.
function M.set_program_identity(connection, window_id, application_id, process_id, host_name)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(application_id, String); is(process_id, Number); is(host_name, String)
	--: returns()
	connection:change_property(window_id, "WM_CLASS", "STRING", 8, application_id .. "\0" .. application_id .. "\0")
	connection:change_property(window_id, "WM_CLIENT_MACHINE", "STRING", 8, host_name)
	connection:change_property(window_id, "_NET_WM_PID", "CARDINAL", 32, u32(process_id))
end

function M.set_window_type(connection, window_id, window_type)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(window_type, X11WindowType)
	--: returns()
	set_atoms(connection, window_id, "_NET_WM_WINDOW_TYPE", { "_NET_WM_WINDOW_TYPE_" .. window_type })
end

-- Sets that the window manager closes the window, checks whether it responds, and waits for its frames with messages.
function M.set_protocols(connection, window_id, sync_counter_id)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(sync_counter_id, Optional(Number))
	--: returns()
	local protocols = { "WM_DELETE_WINDOW", "_NET_WM_PING" } --: is(protocols, List(String))
	if sync_counter_id then
		protocols[#protocols + 1] = "_NET_WM_SYNC_REQUEST"
		connection:change_property(window_id, "_NET_WM_SYNC_REQUEST_COUNTER", "CARDINAL", 32, u32(sync_counter_id))
	end
	set_atoms(connection, window_id, "WM_PROTOCOLS", protocols)
end

-- Sets whether the window manager gives the window the keyboard focus.
function M.set_accepts_focus(connection, window_id, accepts_focus)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(accepts_focus, Boolean)
	--: returns()
	-- WM_HINTS with the flag InputHint.
	connection:change_property(window_id, "WM_HINTS", "WM_HINTS", 32, encode_numbers({ 1, accepts_focus and 1 or 0, 0, 0, 0, 0, 0, 0, 0 }))
end

-- Sets WM_NORMAL_HINTS. Positions are those of the content, not of the window manager's frame.
-- has_position: Whether the window manager should keep the position instead of choosing one.
-- aspect_ratio: Width / height; nil: any.
-- max_width_px, max_height_px: nil: any. If they're the same as the minimum, the size can't be changed.
function M.set_size_hints(connection, window_id, has_position, min_width_px, min_height_px, aspect_ratio, max_width_px, max_height_px)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(has_position, Boolean); is(min_width_px, Number)
	--: is(min_height_px, Number); is(aspect_ratio, Optional(Number)); is(max_width_px, Optional(Number)); is(max_height_px, Optional(Number))
	--: returns()
	-- USPosition, PMinSize, PMaxSize, PAspect, PWinGravity.
	local flags = (has_position and 1 or 0) + 16 + (max_width_px and max_height_px and 32 or 0) + (aspect_ratio and 128 or 0) + 512
	local aspect_width, aspect_height = aspect_ratio and math.floor(aspect_ratio * 65536 + 0.5) or 0, aspect_ratio and 65536 or 0
	connection:change_property(window_id, "WM_NORMAL_HINTS", "WM_SIZE_HINTS", 32, encode_numbers({ flags, 0, 0, 0, 0, min_width_px,
		min_height_px, max_width_px or 0, max_height_px or 0, 0, 0, aspect_width, aspect_height, aspect_width, aspect_height, 0, 0,
		STATIC_GRAVITY }))
end

function M.set_undecorated(connection, window_id)
	--: is(connection, X11ServerConnection); is(window_id, Number)
	--: returns()
	-- MWM_HINTS_DECORATIONS, without any decoration.
	connection:change_property(window_id, "_MOTIF_WM_HINTS", "_MOTIF_WM_HINTS", 32, encode_numbers({ 2, 0, 0, 0, 0 }))
end

-- state_names: Without the prefix "_NET_WM_STATE_". Only before the window is mapped. Afterward, the window manager owns the property.
function M.set_initial_states(connection, window_id, state_names)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(state_names, List(String))
	--: returns()
	local atom_names = {} --: is(atom_names, List(String))
	for index, state_name in ipairs(state_names) do atom_names[index] = "_NET_WM_STATE_" .. state_name end
	set_atoms(connection, window_id, "_NET_WM_STATE", atom_names)
end

-- Sets the initial workspace, from 0. Only before the window is mapped.
function M.set_initial_workspace(connection, window_id, workspace)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(workspace, Number)
	--: returns()
	connection:change_property(window_id, "_NET_WM_DESKTOP", "CARDINAL", 32, u32(workspace))
end

-- reserved_space: The 12 values of _NET_WM_STRUT_PARTIAL; nil: none.
function M.set_reserved_space(connection, window_id, reserved_space)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(reserved_space, Optional(List(Number)))
	--: returns()
	if not reserved_space then
		connection:delete_property(window_id, "_NET_WM_STRUT_PARTIAL")
		return connection:delete_property(window_id, "_NET_WM_STRUT")
	end
	local encoded = encode_numbers(reserved_space)
	connection:change_property(window_id, "_NET_WM_STRUT_PARTIAL", "CARDINAL", 32, encoded)
	connection:change_property(window_id, "_NET_WM_STRUT", "CARDINAL", 32, encoded:sub(1, 16))
end

-- Sends a message about the window to the window manager.
function M.send_to_window_manager(connection, window_id, message_type, values)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(message_type, String); is(values, List(Number))
	--: returns()
	connection:send_client_message(connection.root_window, WINDOW_MANAGER_EVENT_MASK, window_id, message_type, values)
end

-- Moves and resizes the window, in device pixels of the root window. The window manager can change or ignore this.
function M.request_window_rect(connection, window_id, rect)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(rect, DeviceRect)
	--: returns()
	connection:send_request(OPCODES.configure_window, 0, u32(window_id) .. u16(CONFIGURE_X + CONFIGURE_Y + CONFIGURE_WIDTH + CONFIGURE_HEIGHT)
		.. u16(0) .. u32(rect.x) .. u32(rect.y) .. u32(rect.width) .. u32(rect.height))
end

function M.request_window_size(connection, window_id, width_px, height_px)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(width_px, Number); is(height_px, Number)
	--: returns()
	connection:send_request(OPCODES.configure_window, 0, u32(window_id) .. u16(CONFIGURE_WIDTH + CONFIGURE_HEIGHT) .. u16(0) .. u32(width_px)
		.. u32(height_px))
end

-- Places a window directly above another one with the same parent, or above all if that is nil.
function M.restack_window(connection, window_id, lower_window_id)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(lower_window_id, Optional(Number))
	--: returns()
	local value_mask = CONFIGURE_STACK_MODE + (lower_window_id and CONFIGURE_SIBLING or 0)
	-- The other window can have been destroyed by the window manager.
	connection:send_fallible_request(OPCODES.configure_window, 0, u32(window_id) .. u16(value_mask) .. u16(0)
		.. (lower_window_id and u32(lower_window_id) or "") .. u32(0))
end

-- Places a window below all others with the same parent.
function M.lower_window(connection, window_id)
	--: is(connection, X11ServerConnection); is(window_id, Number)
	--: returns()
	connection:send_fallible_request(OPCODES.configure_window, 0, u32(window_id) .. u16(CONFIGURE_STACK_MODE) .. u16(0) .. u32(STACK_BELOW))
end

-- Hides the window without closing it (ICCCM 4.1.4).
function M.withdraw_window(connection, window_id)
	--: is(connection, X11ServerConnection); is(window_id, Number)
	--: returns()
	connection:send_request(OPCODES.unmap_window, 0, u32(window_id))
	connection:send_request(OPCODES.send_event, 0, u32(connection.root_window) .. u32(WINDOW_MANAGER_EVENT_MASK)
		.. string.char(UNMAP_NOTIFY, 0) .. u16(0) .. u32(connection.root_window) .. u32(window_id) .. ("\0"):rep(20))
end

-- event_time: The server's time of the event that caused this.
function M.focus_window(connection, window_id, event_time)
	--: is(connection, X11ServerConnection); is(window_id, Number); is(event_time, Number)
	--: returns()
	-- 2: The focus returns to the parent when the window is hidden. This fails if the window isn't visible.
	connection:send_fallible_request(OPCODES.set_input_focus, 2, u32(window_id) .. u32(event_time))
end

return M
