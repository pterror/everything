-- Opens windows on a Wayland compositor, using the wire protocol directly: xdg-shell for ordinary windows, and for pinned ones
-- wlr-layer-shell, or xdg-toplevel-tag where the desktop pins windows by their tag.
local background_blurs = require("wayland.background_blur")
--: local pixel_row_blenders = require("draw.pixel_row_blender")
local bit = require("bit")
local cards = require("linux.gpu_process")
local connections = require("wayland.connection")
local create_cursor = require("wayland.cursor")
--: local shared_gpu_image_buffers = require("linux.shared_gpu_image_buffers")
local create_popups = require("wayland.popup")
local create_surface = require("wayland.surface")
local create_text_input = require("wayland.text_input")
local create_touch_handler = require("wayland.touch")
local cursor_theme = require("wayland.cursor_theme")
local data_exchange = require("window.data_exchange")
local descriptors = require("linux.descriptors")
local display_lists = require("draw.display_list")
local glyph_images = require("text.glyphs")
local hyprland_ipc = require("wayland.hyprland_ipc")
local input_method_clients = require("input.dbus_input_method")
local keyboards = require("input.keyboard")
local layers = require("wayland.layer")
local hyprland_focus_grabs = require("wayland.hyprland_focus_grab")
local screen_covering_surfaces = require("wayland.screen_covering_surfaces")
--: local desktop_keyboard_focus_mode = require("ui.desktop_keyboard_focus_mode")
local libc = require("c.libc")
local memory = require("bind.memory")
local popups = require("window.popup")
local region = require("draw.region")
local saved_positions = require("window.saved_position")
local socket_event_loops = require("linux.socket_event_loop")
local toplevel_tag_pinning = require("wayland.toplevel_tag_pinning")
local wayland_data_exchange = require("wayland.data_exchange")
local window_keyboards = require("input.window_keyboard")
local window_positions = require("wayland.window_positions")
local window_roles = require("window.window_role")
local windows = require("window.window")
local wire = require("wayland.wire_format")

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min
local u32, read_u32, read_i32, read_fixed = wire.u32, wire.read_u32, wire.read_i32, wire.read_fixed

--: local Connection = connections.Connection
--: local DataSource = data_exchange.DataSource
--: local Keyboard = keyboards.Keyboard
--: local LogicalRect = display_lists.LogicalRect
--: local PinnedWindow = window_roles.PinnedWindow
--: local ScaledTextInputState = input_method_clients.ScaledTextInputState
--: local SelectionName = data_exchange.SelectionName
--: local Surface = create_surface.Surface
--: local WaylandPopup = create_popups.Popup
--: local WindowEvent = windows.WindowEvent
--: local WindowOptions = windows.WindowOptions
--: local WindowRole = window_roles.WindowRole

-- Receives the connection, and read_file_and_close and close of linux.descriptors. Returns nil if the compositor can't use images on the
-- card.
--: CreateWaylandGpuImageBuffers = Function({ Connection, Function({ libc.Descriptor, Number }, { Optional(String) }),
--:   Function({ libc.Descriptor }, {}) }, { Optional(shared_gpu_image_buffers.SharedGpuImageBuffers) })
-- app_id: The program's id. Also names its shared memory in /proc/<pid>/fd.
-- connection: Only for this window, which closes it.
-- hyprland: nil on other compositors.
-- keyboard_focus_mode_watch: Says whether the focus leaving a window means that something else was pressed. nil or false: it
--   may also follow the pointer, or nothing says which.
-- desktop_adapter: For other desktops that report and change window positions.
-- can_attach_popups(): Returns whether controls beside a window should be a part of it instead of popups (see set_surroundings in
--   wayland.popup).
-- can_read_toplevel_tags(): Returns whether the desktop pins windows by their tag. nil: It doesn't.
-- read_keymap(text): Returns nil and an error message if the keymap is invalid.
-- load_cursor_image(name, scale): As in wayland.cursor_theme.
-- create_input_method: For compositors without text-input-v3.
-- create_gpu_image_buffers: Only called with a card.
--: WaylandWindowSystem = {
--:   app_id = String, connection = Connection, hyprland = Optional(hyprland_ipc.HyprlandClient),
--:   desktop_adapter = Optional(window_positions.DesktopAdapter), can_attach_popups = Function({}, { Boolean }),
--:   keyboard_focus_mode_watch = Optional(desktop_keyboard_focus_mode.KeyboardFocusModeWatch),
--:   show_single_window_if_hidden_by_minimizing = Optional(Function({ String, Function({ Optional(String) }, {}) }, {})),
--:   can_read_toplevel_tags = Optional(Function({}, { Boolean })), descriptors = descriptors.DescriptorFunctions, memory = memory.Memory,
--:   now_ms = Function({}, { Number }), log = Function({ String }, {}), glyph_images = glyph_images.GlyphImages,
--:   card = Optional(cards.GpuProcess), read_keymap = Function({ String }, { Optional(Keyboard), Optional(String) }),
--:   load_cursor_image = Function({ String, Number }, { Optional(cursor_theme.CursorImage) }),
--:   create_input_method = Function({ input_method_clients.InputMethodCallbacks }, { input_method_clients.InputMethodClient }),
--:   pixel_row_blender = pixel_row_blenders.PixelRowBlender,
--:   create_gpu_image_buffers = CreateWaylandGpuImageBuffers,
--: }
--: extends(WaylandWindowSystem, pixel_row_blenders.PixelRowBlenderHolder)
--: is_data_type(WaylandWindowSystem)
-- What the next poll() returns and calls.
--: EventQueue = { events = List(WindowEvent), callbacks = List(Function({}, {})) }
--: Seat = {
--:   id = Number, version = Number, selections = wayland_data_exchange.Selections, text_input = Optional(create_text_input.TextInput),
--: }
-- compositor_time_offset_ms: The compositor's time minus the time of now_ms().
--: HeldKey = { keycode = Number, next_repeat_at_ms = Number, compositor_time_offset_ms = Number }
-- For compositors that restore positions (xdg-session-management-v1, wayland-protocols 1.50). A session belongs to one connection, so each
-- window has its own.
-- manager_id, session_id, toplevel_session_id: The xdg_session_manager_v1, xdg_session_v1 and xdg_toplevel_session_v1.
--: ToplevelSession = {
--:   manager_id = Number, session_id = Optional(Number), toplevel_session_id = Optional(Number), desktop_session_id = Optional(String),
--:   is_restored = Boolean,
--: }
-- width, height: 0 if the window may choose.
--: PendingConfigure = { width = Number, height = Number, is_size_determined_by_desktop = Boolean, is_maximized = Boolean }
-- Scrolling since the last wl_pointer.frame, in logical pixels.
--: PendingScroll = {
--:   has_events = Boolean, delta_x = Number, delta_y = Number, steps_x = Optional(Number), steps_y = Optional(Number),
--:   source = Optional(windows.ScrollSource), has_ended_x = Optional(Boolean), has_ended_y = Optional(Boolean), time_ms = Optional(Number),
--: }
--: LogicalSize = { width = Number, height = Number }
-- popup: nil if the pointer is on the window.
-- is_outside: Whether the pointer hasn't been within the surface since it entered.
--: PointerTarget = { surface = Surface, popup = Optional(WaylandPopup), is_outside = Boolean }

-- How long after an event that can mean that the window was moved its position is read, and how long report_placement_change() waits.
local POSITION_CHECK_DELAY_MS, POSITION_ANSWER_TIMEOUT_MS = 400, 250
-- How long after such an event the monitors around the window are read. This is short because controls that appear beside the window on
-- hover wait for the answer.
local SURROUNDINGS_REQUEST_DELAY_MS, SURROUNDINGS_INTERVAL_WHILE_MOVED_MS, SURROUNDINGS_ANSWER_TIMEOUT_MS = 20, 120, 1000
-- Mutter ignores a move that began with a press on a popup without reporting that. It's detected by the pointer still moving in the window
-- this long after the request.
local IGNORED_MOVE_DETECTION_MS = 300
local PASS_THROUGH_CHECK_INTERVAL_MS = 32
-- The part of a screen that is assumed to be usable if the compositor doesn't report the size without panels.
local MAX_SCREEN_FRACTION = 0.9

-- The buttons of windows.PointerButtonEvent by Linux button code.
local BUTTON_NUMBERS = { [0x110] = 1, [0x112] = 2, [0x111] = 3, [0x113] = 4, [0x114] = 5, [0x116] = 4, [0x115] = 5 }
-- By wl_pointer.axis_source.
local SCROLL_SOURCES = { [0] = "wheel", "finger", "continuous", "wheel_tilt" } --: is(SCROLL_SOURCES, Map(Number, windows.ScrollSource))
-- The values of xdg_toplevel.resize_edge.
local RESIZE_EDGE_NUMBERS = { n = 1, s = 2, w = 4, nw = 5, sw = 6, e = 8, ne = 9, se = 10 }

-- Makes the tags and title markers of this program's windows unique.
local last_window_number = 0

local M = {}
local Window = {}
Window.__index = Window

local function do_nothing()
	--: returns()
end

local function push_event(event_queue, event)
	--: is(event_queue, EventQueue); is(event, WindowEvent)
	--: returns()
	event_queue.events[#event_queue.events + 1] = event
end

-- Calls the callback at the end of the current or next poll().
local function call_during_poll(event_queue, callback)
	--: is(event_queue, EventQueue); is(callback, Function({}, {}))
	--: returns()
	event_queue.callbacks[#event_queue.callbacks + 1] = callback
end

local function create_logical_size(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(LogicalSize)
	return { width = width, height = height }
end

local function create_pending_scroll()
	--: returns(PendingScroll)
	return { has_events = false, delta_x = 0, delta_y = 0, steps_x = nil, steps_y = nil, source = nil, has_ended_x = nil, has_ended_y = nil }
end

-- Opening

-- Raises an error if the compositor lacks a required interface.
-- Connection:new_id requires that an object is created by a request before the next id is assigned, so most event handlers are only set
-- once all objects exist.
local function create_window(system, options, window_role)
	--: is(system, WaylandWindowSystem); is(options, WindowOptions); is(window_role, WindowRole)
	--: returns(Window)
	local connection = system.connection
	local function find_required_global(interface)
		--: is(interface, String)
		--: returns(wire.Global)
		return connection:find_global(interface) or error("the Wayland compositor offers no " .. interface, 0)
	end
	local compositor_id, compositor_version = connection:bind(find_required_global("wl_compositor"), 6)
	local shm_id = connection:bind(find_required_global("wl_shm"), 1)
	-- Version 2 reports tiling, 3 can move popups, and 4 reports the available space.
	local xdg_wm_base_id, xdg_wm_base_version = connection:bind(find_required_global("xdg_wm_base"), 4)

	local event_queue = { events = {}, callbacks = {} } --: is(event_queue, EventQueue)
	local function create_shared_memory(size)
		--: is(size, Number)
		--: returns(Optional(descriptors.SharedMemory), Optional(String))
		return system.descriptors.create_shared_memory(system.app_id, size)
	end
	local fractional_scale_global, viewporter_global = connection:find_global("wp_fractional_scale_manager_v1"),
		connection:find_global("wp_viewporter")
	local fractional_scale_manager_id, viewporter_id = nil, nil
	if fractional_scale_global and viewporter_global then
		fractional_scale_manager_id = connection:bind(fractional_scale_global, 1)
		viewporter_id = (connection:bind(viewporter_global, 1))
	end
	local outputs = {} --: is(outputs, Map(Number, create_surface.Output))
	local surface_context = { connection = connection, compositor_id = compositor_id, compositor_version = compositor_version, shm_id = shm_id,
		fractional_scale_manager_id = fractional_scale_manager_id, viewporter_id = viewporter_id, outputs = outputs, memory = system.memory,
		create_shared_memory = create_shared_memory, glyph_images = system.glyph_images, card = system.card,
		dmabuf = system.card
			and system.create_gpu_image_buffers(connection, system.descriptors.read_file_and_close, system.descriptors.close),
		pixel_row_blender = system.pixel_row_blender }
	--: is(surface_context, create_surface.SurfaceContext)
	local surface = create_surface(surface_context, options.width, options.height, 1, options.is_undecorated_and_transparent or false)
	surface.frame_renderer:enable_deferred_rendering()
	local session = options.session
	local last_placement = session and (session.saved_placement
		or session.initial_position and saved_positions.placement_from_center_position(session.initial_position)) or nil
	local window_popups = create_popups(surface_context, { id = xdg_wm_base_id, version = xdg_wm_base_version }, surface,
		function(popup_event, popup)
			if popup_event == "resize" then
				push_event(event_queue, { discriminator = "resize", device_width = popup.device_width, device_height = popup.device_height,
					popup = popup })
			elseif popup_event == "scale" then
				push_event(event_queue, { discriminator = "scale", scale = popup.scale, popup = popup })
			elseif popup_event == "popup_closed" then
				push_event(event_queue, { discriminator = "popup_closed", popup = popup })
			else
				push_event(event_queue, { discriminator = "frame", popup = popup })
			end
		end)
	local cursor = create_cursor(connection, { compositor_id = compositor_id, compositor_version = compositor_version, shm_id = shm_id,
		load_cursor_image = system.load_cursor_image, memory = system.memory, create_shared_memory = create_shared_memory })
	local seat_global = connection:find_global("wl_seat")
	local seat_id, seat_version = nil, 0
	if seat_global then seat_id, seat_version = connection:bind(seat_global, 8) end -- 8: axis_value120

	-- layer_shell_global, layer_shell_id: layer_shell_id is nil until it's needed, and so are tag_manager_id and activation_manager_id.
	-- xdg_surface_id, toplevel_id, layer: The role of the surface. All are nil while the window waits for its screen.
	-- is_pinned_by_tag: Whether the toplevel is pinned by its tag.
	-- max_logical_size: From configure_bounds; nil if the compositor doesn't report it.
	-- floating_size: The size when the compositor last let the window choose it.
	-- initial_min_size: The minimum size to set after the first frame, because until then the window has a fixed size to make it float.
	-- size_before_pinning: nil if the window isn't pinned.
	-- is_configured: Whether the compositor has sent the size of the current surface.
	-- is_opened: Whether the window was returned to the caller, who only expects events from then on.
	-- hyprland_window, window_positioner: Both are the same object on Hyprland.
	-- title_marker: Appended to the title until window_positioner has found the window by it.
	-- is_restoring_position: Whether the window isn't yet at its saved position, so that its current one has to be ignored.
	-- resizing_ends_at_ms: When a zoom by move_and_resize() ends unless another step follows.
	-- pending_surroundings_request: Identifies the last request until it's answered.
	-- sent_window_geometry: nil if none was sent, in which case the compositor includes attached popups in the window.
	-- next_pinned_gaps: For the next frame.
	-- pointer_origin: The gaps that pointer positions are relative to.
	-- pointer_follower: Exists while Hyprland moves or resizes the window with the pointer.
	-- is_popup_pressed: Whether the last button was pressed on a popup.
	-- input_region: Only set on Hyprland, which ignores input regions. nil: The whole window.
	-- keyboard_surface_id: The surface with the keyboard focus. After a leave event, has_keyboard_focus stays true until
	--   process_pending_events() has checked that no other surface of the window gets the focus.
	local self = setmetatable({ connection = connection, system = system, options = options, event_queue = event_queue,
		surface_context = surface_context, surface = surface, outputs = outputs, popups = window_popups, cursor = cursor, seat = nil,
		drag_icon_surface = nil, background_blur = nil, xdg_wm_base_id = xdg_wm_base_id, decoration_manager_id = nil,
		layer_shell_global = connection:find_global(layers.INTERFACE), layer_shell_id = nil, tag_manager_id = nil, xdg_output_manager_id = nil,
		activation_manager_id = nil,
		screen_covering_surfaces = nil, is_pointer_on_screen_covering_surface = false, hyprland_focus_grab = nil,
		window_role = window_role, title = options.title, xdg_surface_id = nil, toplevel_id = nil, decoration_id = nil, layer = nil,
		is_pinned_by_tag = false, is_waiting_for_screen = false, toplevel_session = nil,
		device_width = options.width, device_height = options.height, scale = 1, uses_client_side_decorations = true, can_blur = false,
		is_size_determined_by_desktop = false, is_maximized = false, is_configured = false, is_opened = false, has_presented_frame = false,
		last_presented_size = nil, pending_configure = nil, max_logical_size = nil,
		floating_size = create_logical_size(options.width, options.height), initial_min_size = nil, size_before_pinning = nil,
		disconnect_reason = nil,
		hyprland_window = nil, window_positioner = nil, tag = nil, title_marker = nil, needs_client_side_resize_edges = false,
		is_borderless = false, has_aspect_ratio_lock = false, last_placement = last_placement, next_position_check_at_ms = nil,
		is_restoring_position = false, resizing_ends_at_ms = nil,
		next_surroundings_request_at_ms = nil, pending_surroundings_request = nil, surroundings_requested_at_ms = 0, sent_window_geometry = nil,
		next_pinned_gaps = nil, committed_pinned_gaps = nil, pointer_origin = nil,
		pointer_id = nil, pointer_target = nil, pointer_x = 0, pointer_y = 0, pending_scroll = create_pending_scroll(),
		pressed_button_count = 0, is_popup_pressed = false, pointer_follower = nil, move_requested_at_ms = nil,
		input_region = nil, pointer_pass_through = nil, next_pass_through_check_at_ms = 0,
		should_report_touch_events = options.should_report_touch_events or false, touch_id = nil, touch_handler = nil,
		input_serial = 0, button_serial = nil,
		keyboard_id = nil, window_keyboard = window_keyboards.create_window_keyboard({
			emit_window_event = function(event) push_event(event_queue, event) end, create_input_method_client = system.create_input_method }),
		keyboard_surface_id = nil, has_keyboard_focus = false, held_key = nil, repeat_rate_hz = 0, repeat_delay_ms = 0 }, Window)
	--: is(self.seat, Optional(Seat)); is(self.toplevel_session, Optional(ToplevelSession))
	--: is(self.pending_configure, Optional(PendingConfigure)); is(self.max_logical_size, Optional(LogicalSize))
	--: is(self.initial_min_size, Optional(LogicalSize)); is(self.size_before_pinning, Optional(LogicalSize))
	--: is(self.pointer_target, Optional(PointerTarget)); is(self.input_region, Optional(List(LogicalRect)))
	--: is(self.held_key, Optional(HeldKey))
	--: is(self.pointer_origin, Optional(windows.PinnedWindowOrigin)); is(self.committed_pinned_gaps, Optional(windows.PinnedWindowOrigin))
	--: is(self.next_pinned_gaps, Optional(windows.PinnedWindowOrigin)); is(self.drag_icon_surface, Optional(Surface))
	--: is(self.screen_covering_surfaces, Optional(screen_covering_surfaces.ScreenCoveringSurfaces))
	--: is(self.hyprland_focus_grab, Optional(hyprland_focus_grabs.HyprlandFocusGrab))

	if seat_id then self:set_up_seat(seat_id, seat_version) end
	local decoration_global = connection:find_global("zxdg_decoration_manager_v1")
	if decoration_global then self.decoration_manager_id = (connection:bind(decoration_global, 1)) end
	local subcompositor_global = connection:find_global("wl_subcompositor")
	if subcompositor_global then window_popups.subcompositor_id = (connection:bind(subcompositor_global, 1)) end
	window_popups.request_surroundings = function() self:request_popup_surroundings() end
	local focus_grab_manager_global = options.should_request_close_on_press_outside_window and window_role.discriminator == "ordinary"
		and connection:find_global(hyprland_focus_grabs.FOCUS_GRAB_MANAGER_INTERFACE)
	if focus_grab_manager_global then
		self.hyprland_focus_grab = hyprland_focus_grabs.create_hyprland_focus_grab(connection, connection:bind(focus_grab_manager_global, 1), function()
			-- A popup with a grab replaces this one. It is started again when the popup is closed.
			if not self:has_open_popup_with_grab() then self:request_close_for_press_outside_window() end
		end)
	end
	local session_manager_global = session and connection:find_global("xdg_session_manager_v1")
	if session and session_manager_global then
		local toplevel_session = { manager_id = connection:bind(session_manager_global, 1), session_id = nil, toplevel_session_id = nil,
			desktop_session_id = session.desktop_session_id, is_restored = false }
		--: is(toplevel_session, ToplevelSession)
		self.toplevel_session = toplevel_session
	end
	connection:set_event_handler(xdg_wm_base_id, function(opcode, payload)
		if opcode == 0 then connection:send(xdg_wm_base_id, 3, payload:sub(1, 4)) end -- ping, pong
	end)
	self.background_blur = options.is_undecorated_and_transparent and background_blurs.create_background_blur({ connection = connection,
		compositor_id = compositor_id, on_support_changed = function(is_supported)
			self.can_blur = is_supported
			if self.is_opened then self:push_decoration_event() end
		end }) or nil
	self.can_blur = self.background_blur ~= nil and self.background_blur.is_supported
	window_popups:set_window_blur(self.background_blur)
	local xdg_output_global = connection:find_global("zxdg_output_manager_v1")
	self.xdg_output_manager_id = xdg_output_global and connection:bind(xdg_output_global, 2) or nil
	connection:watch_globals("wl_output", function(global) self:add_output(global) end, function(global) self:remove_output(global) end)
	local compute_initial_size = options.compute_initial_size
	-- This receives the names and sizes of the screens.
	if window_roles.find_screen_name(window_role) or compute_initial_size then connection:roundtrip() end
	if compute_initial_size then surface:resize(compute_initial_size(self:get_available_size())) end
	self.floating_size = create_logical_size(surface.logical_width, surface.logical_height)
	self:watch_surface()
	self:create_role_objects()
	while not self.is_configured and not self.is_waiting_for_screen and not connection.disconnect_reason do
		connection:dispatch_events(-1)
	end
	self.is_opened = true
	self.surface:update_device_size()
	return self
end

-- Returns why a window on this connection can't have the role, or nil.
local function find_role_error_on_connection(connection, can_read_toplevel_tags, window_role)
	--: is(connection, Connection); is(can_read_toplevel_tags, Optional(Function({}, { Boolean }))); is(window_role, WindowRole)
	--: returns(Optional(String))
	local layer_shell_global = connection:find_global(layers.INTERFACE)
	local role_error = nil --: is(role_error, Optional(String))
	if layer_shell_global or not connection:find_global(toplevel_tag_pinning.INTERFACE) then
		role_error = layers.find_role_error(layer_shell_global, window_role)
	else
		role_error = window_roles.find_validation_error(window_role)
			or window_role.discriminator == "pinned" and not (can_read_toplevel_tags and can_read_toplevel_tags())
			and "on GNOME, this needs the extension \"Pinning for Pandora's Glass\", which isn't running" or nil
	end
	if role_error or window_role.discriminator == "ordinary" or not window_role.screen then return role_error end
	local output_global = connection:find_global("wl_output")
	if output_global and output_global.version < 4 then return "this desktop doesn't name its screens" end
	return nil
end

-- Returns why there can't be a window with this role on the compositor, or nil.
-- socket: A new connection to the compositor. This function closes it.
-- can_read_toplevel_tags: As in WaylandWindowSystem.
function M.find_role_error(socket, close_descriptor, can_read_toplevel_tags, window_role)
	--: is(socket, socket_event_loops.Socket); is(close_descriptor, Function({ libc.Descriptor }, {}))
	--: is(can_read_toplevel_tags, Function({}, { Boolean })); is(window_role, WindowRole)
	--: returns(Optional(String))
	local connection = connections(socket, close_descriptor)
	connection:wait_until_ready()
	local role_error = connection.disconnect_reason or find_role_error_on_connection(connection, can_read_toplevel_tags, window_role)
	connection:close()
	return role_error
end

-- The role of a window that reports presses outside of it, where there is a layer-shell.
local PRESS_REPORTING_WINDOW_ROLE = { discriminator = "pinned", level = "above all", edges = { top = false, right = false, bottom = false, left = false },
	reserved_space_mode = { discriminator = "stays out" }, keyboard_focus_mode = "all" }
--: is(PRESS_REPORTING_WINDOW_ROLE, window_roles.PinnedWindow)

-- Returns the window, or nil and an error message. Then, system.connection is closed.
-- window_role: nil: An ordinary window.
function M.open_window(system, options, window_role)
	--: is(system, WaylandWindowSystem); is(options, WindowOptions); is(window_role, Optional(WindowRole))
	--: returns(Optional(Window), Optional(String))
	local role = window_role or window_roles.ORDINARY --: is(role, WindowRole)
	local connection = system.connection
	connection:wait_until_ready()
	-- With a focus grab, the window stays an ordinary one. Without one, only a surface of the layer shell can have others below it.
	if options.should_request_close_on_press_outside_window and role.discriminator == "ordinary" and connection:find_global(layers.INTERFACE)
		and not connection:find_global(hyprland_focus_grabs.FOCUS_GRAB_MANAGER_INTERFACE) then
		role = PRESS_REPORTING_WINDOW_ROLE
	end
	local open_error = connection.disconnect_reason or find_role_error_on_connection(connection, system.can_read_toplevel_tags, role)
	if open_error then
		connection:close()
		return nil, open_error
	end
	local has_succeeded, window_or_error = pcall(function() return create_window(system, options, role) end)
	if has_succeeded and not connection.disconnect_reason then return window_or_error, nil end
	connection:close()
	return nil, connection.disconnect_reason or not has_succeeded and window_or_error or nil
end

-- Creates the objects that receive input and exchange data. The devices follow when the compositor reports them.
function Window:set_up_seat(seat_id, seat_version)
	--: is(seat_id, Number); is(seat_version, Number)
	--: returns()
	local connection, event_queue, system, window_popups = self.connection, self.event_queue, self.system, self.popups
	local selections = wayland_data_exchange.create_selections(connection, seat_id, system.descriptors, function(callback)
		call_during_poll(event_queue, callback)
	end)
	local text_input = create_text_input({ connection = connection, seat_id = seat_id, get_surface_position = function(surface_id)
		if surface_id == self.surface.id then return 0, 0 end
		local popup = window_popups:find_by_surface_id(surface_id)
		if popup then return popup:get_logical_position() end
		return nil, nil
	end, emit = function(event) push_event(event_queue, event) end })
	local seat = { id = seat_id, version = seat_version, selections = selections, text_input = text_input } --: is(seat, Seat)
	self.seat, window_popups.seat_id = seat, seat_id
	selections:set_drag_handler(function(drag_phase, data_offer, surface_id, x, y)
		local surface, popup = self:find_surface(surface_id)
		if surface and not popup and drag_phase == "move" then self:pass_pointer_through(x, y) end
		if surface then
			push_event(event_queue, { discriminator = "drag", drag_phase = drag_phase, data_offer = data_offer, x = x * surface.scale,
				y = y * surface.scale, popup = popup })
		end
	end, function()
		if not self.keyboard_surface_id then return nil end
		return self:get_pressed_modifiers()
	end)
	-- Hyprland 0.57.2 sends no leave event when something is dragged to where there is no surface, and reports a drop there to the last
	-- surface.
	if system.hyprland then
		selections:set_drop_target_check(function(surface_id, callback)
			local surface, popup = self:find_surface(surface_id)
			local hyprland_window = self.hyprland_window
			if not surface or not hyprland_window then return callback(true) end
			local left, top = 0, 0
			if popup then left, top = popup:get_logical_position() end
			hyprland_window.read_pointer_position(function(x, y)
				callback(not x or x >= left and y >= top and x < left + surface.logical_width and y < top + surface.logical_height)
			end)
		end)
	end
	connection:set_event_handler(seat_id, function(opcode, payload)
		if opcode == 0 then self:update_seat_devices(seat, read_u32(payload, 0)) end -- capabilities
	end)
end

-- Surface and role

function Window:push_decoration_event()
	--: returns()
	push_event(self.event_queue, { discriminator = "decoration", uses_client_side_decorations = self.uses_client_side_decorations })
end

function Window:watch_surface()
	--: returns()
	local surface = self.surface
	surface:set_event_handler(function(surface_event, frame_logical_width, frame_logical_height)
		self.device_width, self.device_height, self.scale = surface.device_width, surface.device_height, surface.scale
		if surface_event == "scale" then
			push_event(self.event_queue, { discriminator = "scale", scale = surface.scale })
			self.cursor:set_scale(surface.scale)
		elseif surface_event == "frame" then
			push_event(self.event_queue, { discriminator = "frame" })
		elseif surface_event == "outputs_changed" then
			self:schedule_position_check()
		elseif surface_event == "before_commit" then
			self:apply_pinned_gaps()
			if self.sent_window_geometry and frame_logical_width and frame_logical_height then self:send_window_geometry(frame_logical_width, frame_logical_height) end
		elseif surface_event == "after_commit" then
			self:on_frame_presented()
		elseif self.is_opened then
			local is_ordinary = self.window_role.discriminator == "ordinary"
			if is_ordinary and not self.is_size_determined_by_desktop then
				self.floating_size = create_logical_size(surface.logical_width, surface.logical_height)
			end
			push_event(self.event_queue, { discriminator = "resize", device_width = surface.device_width, device_height = surface.device_height })
		end
	end)
end

function Window:on_frame_presented()
	--: returns()
	local surface = self.surface
	if not self.has_presented_frame and self:needs_popup_surroundings() then
		self.next_surroundings_request_at_ms = self.system.now_ms()
	end
	self.has_presented_frame = true
	local presented_size = ("%d %d"):format(surface.presented_logical_width or 0, surface.presented_logical_height or 0)
	self.popups:on_window_frame_presented(presented_size ~= self.last_presented_size)
	self.last_presented_size = presented_size
	self:update_pointer_origin()
	self:remove_floating_size_limits()
	self:restore_position()
end

function Window:set_client_side_decorations(uses_client_side_decorations)
	--: is(uses_client_side_decorations, Boolean)
	--: returns()
	if uses_client_side_decorations == self.uses_client_side_decorations then return end
	self.uses_client_side_decorations = uses_client_side_decorations
	if self.is_opened then self:push_decoration_event() end
end

-- Call this when the compositor has sent a size, which is required before anything can be shown.
-- width, height: nil: The window chooses.
function Window:apply_configured_size(width, height)
	--: is(width, Optional(Number)); is(height, Optional(Number))
	--: returns()
	local is_first = not self.is_configured
	self.is_configured = true
	if width and height then self.surface:resize(width, height) end
	if is_first and self.is_opened then self.surface:update_device_size() end
end

-- Gives an ordinary window the means to read and set its position: a tag for Hyprland, or a marker in its title for other desktops. Starts
-- to move it to its saved position, unless the compositor does that itself.
function Window:set_up_window_positioner(toplevel_id)
	--: is(toplevel_id, Number)
	--: returns()
	local connection, hyprland, desktop_adapter = self.connection, self.system.hyprland, self.system.desktop_adapter
	local tag_manager_global = connection:find_global("xdg_toplevel_tag_manager_v1")
	-- Otherwise, the compositor restores the position.
	local placement = not self.toplevel_session and self.last_placement or nil
	if tag_manager_global then
		last_window_number = last_window_number + 1
		local tag = ("%s window %d"):format(self.system.app_id, last_window_number)
		local tag_manager_id = connection:bind(tag_manager_global, 1)
		connection:send(tag_manager_id, 1, u32(toplevel_id) .. wire.string(tag)) -- set_toplevel_tag
		connection:destroy(tag_manager_id, 0)
		self.tag = tag
		if hyprland then
			local hyprland_window = hyprland.create_window_controller(tag)
			self.hyprland_window, self.window_positioner = hyprland_window, hyprland_window
			self.needs_client_side_resize_edges = true
			if placement then
				self.is_restoring_position = true
				hyprland_window.set_target_placement(saved_positions.adapt_to_desktop(placement, hyprland_ipc.DESKTOP_NAME))
			end
			return
		end
	end
	if not desktop_adapter or not self.options.session and not self.system.can_attach_popups() then return end
	local title_marker = self.title_marker
	if not title_marker then
		last_window_number = last_window_number + 1
		title_marker = window_positions.create_title_marker(last_window_number)
	end
	self.title_marker = title_marker
	connection:send(toplevel_id, 2, wire.string(self.title .. title_marker)) -- set_title
	local window_positioner = window_positions.create_window_positioner(desktop_adapter, title_marker, function()
		if not self.title_marker then return end
		self.title_marker = nil
		self:set_title(self.title)
	end)
	self.window_positioner = window_positioner
	if placement then
		self.is_restoring_position = true
		window_positioner.set_target_placement(placement)
	end
end

-- pinned_window: nil: An ordinary window. Otherwise, the window is pinned by its tag.
function Window:create_toplevel(pinned_window)
	--: is(pinned_window, Optional(PinnedWindow))
	--: returns()
	local connection, options, surface = self.connection, self.options, self.surface
	local xdg_surface_id = connection:new_id()
	connection:send(self.xdg_wm_base_id, 2, u32(xdg_surface_id) .. u32(surface.id)) -- get_xdg_surface
	local toplevel_id = connection:new_id()
	connection:send(xdg_surface_id, 1, u32(toplevel_id)) -- get_toplevel
	connection:send(toplevel_id, 2, wire.string(self.title)) -- set_title
	connection:send(toplevel_id, 3, wire.string(self.system.app_id)) -- set_app_id
	if not pinned_window then
		self:set_up_window_positioner(toplevel_id)
		self:join_session(toplevel_id)
	end
	-- If the compositor restores the position, it also restores whether the window floats.
	local is_restored = self.toplevel_session ~= nil and self.toplevel_session.is_restored
	if pinned_window then
		local tag_manager_global, tag_manager_id = connection:find_global(toplevel_tag_pinning.INTERFACE), self.tag_manager_id
		if tag_manager_global and not tag_manager_id then tag_manager_id = (connection:bind(tag_manager_global, 1)) end
		self.tag_manager_id, self.is_pinned_by_tag = tag_manager_id, tag_manager_id ~= nil
		self:send_pinned_tag(toplevel_id, pinned_window, pinned_window.width or surface.logical_width,
			pinned_window.height or surface.logical_height)
	elseif options.prefers_floating and not is_restored then
		local size = u32(max(1, ceil(surface.logical_width))) .. u32(max(1, ceil(surface.logical_height)))
		connection:send(toplevel_id, 7, size) -- set_max_size
		connection:send(toplevel_id, 8, size) -- set_min_size
		self.initial_min_size = create_logical_size(options.min_width or 0, options.min_height or 0)
	elseif options.min_width or options.min_height then
		connection:send(toplevel_id, 8, u32(options.min_width or 0) .. u32(options.min_height or 0)) -- set_min_size
	end
	self.xdg_surface_id, self.toplevel_id = xdg_surface_id, toplevel_id
	connection:set_event_handler(xdg_surface_id, function(opcode, payload)
		if opcode == 0 then self:handle_configure(payload) end -- configure
	end)
	connection:set_event_handler(toplevel_id, function(opcode, payload) self:handle_toplevel_event(opcode, payload) end)
	self:set_client_side_decorations(pinned_window == nil)
	local decoration_manager_id = self.decoration_manager_id
	if decoration_manager_id and not pinned_window then
		local decoration_id = connection:new_id()
		connection:send(decoration_manager_id, 1, u32(decoration_id) .. u32(toplevel_id)) -- get_toplevel_decoration
		connection:send(decoration_id, 1, u32(options.is_undecorated_and_transparent and 1 or 2)) -- set_mode: client_side or server_side
		connection:set_event_handler(decoration_id, function(opcode, payload)
			if opcode == 0 then self:set_client_side_decorations(read_u32(payload, 0) == 1) end -- configure
		end)
		self.decoration_id = decoration_id
	end
	self.popups:set_parent_surface(surface, xdg_surface_id, nil)
	surface:commit()
end

-- Removes the size limits that made the window float. Call this after the first frame.
function Window:remove_floating_size_limits()
	--: returns()
	local initial_min_size, toplevel_id = self.initial_min_size, self.toplevel_id
	if not initial_min_size or not toplevel_id then return end
	self.initial_min_size = nil
	self.connection:send(toplevel_id, 7, u32(0) .. u32(0)) -- set_max_size
	self.connection:send(toplevel_id, 8, u32(initial_min_size.width) .. u32(initial_min_size.height)) -- set_min_size
	self.surface:commit()
end

-- Returns whether the screen exists, and the id of its output. That is nil if name is nil, because then the compositor chooses the screen.
function Window:find_output(screen_name)
	--: is(screen_name, Optional(String))
	--: returns(Boolean, Optional(Number))
	for output_id, output in pairs(self.outputs) do
		if not screen_name then return true, nil end
		if output.name == screen_name then return true, output_id end
	end
	return false, nil
end

function Window:send_pinned_tag(toplevel_id, pinned_window, width, height)
	--: is(toplevel_id, Optional(Number)); is(pinned_window, PinnedWindow); is(width, Number); is(height, Number)
	--: returns()
	local tag_manager_id = self.tag_manager_id
	if self.is_pinned_by_tag and tag_manager_id and toplevel_id then
		toplevel_tag_pinning.set_pinned_tag(self.connection, tag_manager_id, toplevel_id, pinned_window, width, height)
	end
end

function Window:create_pinned_surface(pinned_window)
	--: is(pinned_window, PinnedWindow)
	--: returns()
	local connection, surface, layer_shell_global = self.connection, self.surface, self.layer_shell_global
	self.popups:set_parent_surface(surface, nil, nil)
	local is_connected, output_id = self:find_output(pinned_window.screen)
	self.is_waiting_for_screen = not is_connected
	if not is_connected then return self:set_client_side_decorations(false) end
	if not layer_shell_global then return self:create_toplevel(pinned_window) end
	self:set_client_side_decorations(false)
	local layer_shell_id = self.layer_shell_id or (connection:bind(layer_shell_global, 4))
	self.layer_shell_id = layer_shell_id
	-- Before the window's own surface, so that it's above them.
	if self.options.should_request_close_on_press_outside_window then self:create_screen_covering_surfaces(layer_shell_id, min(layer_shell_global.version, 4)) end
	local layer = layers.create_layer_surface({ connection = connection, layer_shell_id = layer_shell_id,
		layer_shell_version = min(layer_shell_global.version, 4), surface_id = surface.id, namespace = self.system.app_id, output_id = output_id,
		on_configured = function(width, height) self:apply_configured_size(width, height) end,
		on_closed = function() self:on_layer_closed() end }, pinned_window,
		pinned_window.width or surface.logical_width, pinned_window.height or surface.logical_height)
	self.layer = layer
	self.popups:set_parent_surface(surface, nil, layer)
	surface:commit()
end

-- Covers every screen with a transparent surface, which receives the presses outside of the window.
function Window:create_screen_covering_surfaces(layer_shell_id, layer_shell_version)
	--: is(layer_shell_id, Number); is(layer_shell_version, Number)
	--: returns()
	if self.screen_covering_surfaces then return end
	local covering_surfaces = screen_covering_surfaces.create_screen_covering_surfaces({ surface_context = self.surface_context,
		layer_shell_id = layer_shell_id, layer_shell_version = layer_shell_version, layer_surface_namespace = self.system.app_id })
	self.screen_covering_surfaces = covering_surfaces
	for output_id in pairs(self.outputs) do covering_surfaces:cover_output(output_id) end
end

function Window:request_close_for_press_outside_window()
	--: returns()
	push_event(self.event_queue, { discriminator = "close" })
end

function Window:has_open_popup_with_grab()
	--: returns(Boolean)
	for _, popup in ipairs(self.popups.open_popups) do
		if popup.has_grab then return true end
	end
	return false
end

-- Puts the window and its popups into the focus grab, once the window is shown.
function Window:update_hyprland_focus_grab()
	--: returns()
	local focus_grab = self.hyprland_focus_grab
	if not focus_grab or not self.surface.presented_logical_width or self:has_open_popup_with_grab() then return end
	local wl_surface_ids = { self.surface.id }
	for _, popup in ipairs(self.popups.open_popups) do wl_surface_ids[#wl_surface_ids + 1] = popup.surface.id end
	focus_grab:include_surfaces_in_focus_grab(wl_surface_ids)
end

function Window:is_screen_covering_surface(surface_id)
	--: is(surface_id, Number)
	--: returns(Boolean)
	local covering_surfaces = self.screen_covering_surfaces
	return covering_surfaces ~= nil and covering_surfaces:is_screen_covering_surface(surface_id)
end

function Window:create_role_objects()
	--: returns()
	local window_role = self.window_role
	if window_role.discriminator == "ordinary" then self:create_toplevel(nil) else self:create_pinned_surface(window_role) end
end

-- Reports that the focus, the pointer and the touches are gone.
function Window:end_input()
	--: returns()
	if self:get_pointer_target() then push_event(self.event_queue, { discriminator = "pointer_leave" }) end
	self.pointer_target = nil
	if self.touch_handler then self.touch_handler:cancel() end
	self.keyboard_surface_id = nil
	if self.has_keyboard_focus then self:set_keyboard_focus(false) end
end

-- Creates a new surface for another role, because the role of a surface can't change. There are no further events for the old one.
function Window:replace_surface(width, height)
	--: is(width, Number); is(height, Number)
	--: returns()
	self.popups:close_all(true)
	self.popups:set_surroundings(nil)
	self.sent_window_geometry = nil
	if self.background_blur then self.background_blur:release_surface() end
	self:end_input()
	self:leave_session()
	self:destroy_surface()
	self.is_configured, self.is_size_determined_by_desktop, self.is_maximized, self.is_waiting_for_screen = false, false, false, false
	if self.seat and self.seat.text_input then self.seat.text_input:handle_leave() end
	local surface = create_surface(self.surface_context, width, height, self.scale, self.options.is_undecorated_and_transparent or false)
	surface.frame_renderer:enable_deferred_rendering()
	self.surface = surface
	-- The old parent is gone, and there is no new one while the window waits for its screen.
	self.popups:set_parent_surface(surface, nil, nil)
	self:watch_surface()
	self.device_width, self.device_height = surface.device_width, surface.device_height
end

-- Destroys the surface and its role.
function Window:destroy_surface()
	--: returns()
	local connection, layer = self.connection, self.layer
	if self.decoration_id then connection:destroy(self.decoration_id, 0) end
	if self.toplevel_id then connection:destroy(self.toplevel_id, 0) end
	if self.xdg_surface_id then connection:destroy(self.xdg_surface_id, 0) end
	if layer then layer:close() end
	self.surface:close()
	self.decoration_id, self.toplevel_id, self.xdg_surface_id, self.layer = nil, nil, nil, nil
	self.is_pinned_by_tag, self.initial_min_size, self.pending_configure = false, nil, nil
end

-- Call this when the compositor has closed a pinned surface, because its screen was removed or because the user closed it. If the screen
-- was removed, the compositor also reports that, so it's known after a round trip.
function Window:on_layer_closed()
	--: returns()
	local last_output = self.surface.last_output
	self:replace_surface(self.surface.logical_width, self.surface.logical_height)
	self.is_waiting_for_screen = true
	self.connection:call_after_sync(function()
		local is_connected, has_outputs = false, false
		for _, output in pairs(self.outputs) do is_connected, has_outputs = is_connected or output == last_output, true end
		-- If it was never shown although there are screens, the compositor would only close it again.
		if is_connected or has_outputs and not last_output then
			push_event(self.event_queue, { discriminator = "close" })
		else
			self:retry_waiting_for_screen()
		end
	end)
end

function Window:retry_waiting_for_screen()
	--: returns()
	if self.is_waiting_for_screen then self:create_role_objects() end
end

function Window:find_role_error(window_role)
	--: is(window_role, WindowRole)
	--: returns(Optional(String))
	return find_role_error_on_connection(self.connection, self.system.can_read_toplevel_tags, window_role)
end

function Window:set_window_role(window_role)
	--: is(window_role, WindowRole)
	--: returns(Boolean, Optional(String))
	local role_error = self.connection.disconnect_reason or self:find_role_error(window_role)
	if role_error then return false, role_error end
	local old_role, surface, layer = self.window_role, self.surface, self.layer
	if old_role.discriminator == "ordinary" and window_role.discriminator == "ordinary" then return true, nil end
	self.window_role = window_role
	local size = self.size_before_pinning or create_logical_size(surface.logical_width, surface.logical_height)
	if window_role.discriminator == "ordinary" then
		self.size_before_pinning = nil
	else
		self.size_before_pinning = size
		local width, height = window_role.width or size.width, window_role.height or size.height
		if window_role.screen == window_roles.find_screen_name(old_role) then
			if layer and layer:update(window_role, width, height) then
				surface:commit()
				return true, nil
			elseif self.is_pinned_by_tag then
				self:send_pinned_tag(self.toplevel_id, window_role, width, height)
				return true, nil
			end
		end
	end
	self:replace_surface(size.width, size.height)
	self:create_role_objects()
	return true, nil
end

function Window:set_pinned_gaps(left, top)
	--: is(left, Number); is(top, Number)
	--: returns()
	local gaps = { left = left, top = top } --: is(gaps, windows.PinnedWindowOrigin)
	self.next_pinned_gaps = gaps
end

-- Call this before the commit of a frame, so that the gaps change together with it.
function Window:apply_pinned_gaps()
	--: returns()
	local next_gaps, old_role, layer, surface = self.next_pinned_gaps, self.window_role, self.layer, self.surface
	self.next_pinned_gaps = nil
	if not next_gaps or not layer or old_role.discriminator == "ordinary" then return end
	local old_gaps = old_role.gaps
	if old_gaps and old_gaps.left == next_gaps.left and old_gaps.top == next_gaps.top then return end
	local new_role = { discriminator = "pinned", level = old_role.level, edges = old_role.edges, gaps = { top = next_gaps.top,
		right = old_gaps and old_gaps.right or 0, bottom = old_gaps and old_gaps.bottom or 0, left = next_gaps.left }, width = old_role.width,
		height = old_role.height, reserved_space_mode = old_role.reserved_space_mode, screen = old_role.screen,
		keyboard_focus_mode = old_role.keyboard_focus_mode }
	--: is(new_role, PinnedWindow)
	layer:update(new_role, old_role.width or surface.logical_width, old_role.height or surface.logical_height)
	self.window_role = new_role
end

-- Call this after the commit of a frame. Until the compositor has processed it, its events are relative to the previous gaps.
function Window:update_pointer_origin()
	--: returns()
	local window_role, committed_gaps = self.window_role, self.committed_pinned_gaps
	local gaps = window_role.discriminator == "pinned" and window_role.gaps or nil
	if not gaps or committed_gaps and committed_gaps.left == gaps.left and committed_gaps.top == gaps.top then return end
	local origin = { left = gaps.left, top = gaps.top } --: is(origin, windows.PinnedWindowOrigin)
	self.committed_pinned_gaps = origin
	self.connection:call_after_sync(function() self.pointer_origin = origin end)
end

-- Saved position

-- Makes the compositor restore the position of the window and remember later ones. Call this before the first commit of a toplevel. Does
-- nothing without toplevel_session.
function Window:join_session(toplevel_id)
	--: is(toplevel_id, Number)
	--: returns()
	local toplevel_session, connection, session = self.toplevel_session, self.connection, self.options.session
	if not toplevel_session or not session then return end
	local session_id, desktop_session_id = connection:new_id(), toplevel_session.desktop_session_id
	toplevel_session.session_id, toplevel_session.is_restored = session_id, false
	-- get_session; reason: session_restore or launch.
	connection:send(toplevel_session.manager_id, 1, u32(session_id) .. u32(desktop_session_id and 3 or 1)
		.. (desktop_session_id and wire.string(desktop_session_id) or u32(0)))
	connection:set_event_handler(session_id, function(opcode, payload)
		if opcode == 0 then -- created
			local new_id = wire.read_string(payload, 0)
			toplevel_session.desktop_session_id = new_id
			if new_id then session.on_session_id_received(new_id) end
		elseif opcode == 1 then -- restored
			toplevel_session.is_restored = true
		elseif opcode == 2 then -- replaced
			self:leave_session()
		end
	end)
	local toplevel_session_id = connection:new_id()
	connection:send(session_id, 3, u32(toplevel_session_id) .. u32(toplevel_id) .. wire.string("window")) -- restore_toplevel
	connection:set_event_handler(toplevel_session_id, function() end)
	toplevel_session.toplevel_session_id = toplevel_session_id
	connection:roundtrip()
end

-- The compositor keeps the saved position for the next run.
function Window:leave_session()
	--: returns()
	local toplevel_session = self.toplevel_session
	if not toplevel_session then return end
	if toplevel_session.toplevel_session_id then self.connection:destroy(toplevel_session.toplevel_session_id, 0) end
	if toplevel_session.session_id then self.connection:destroy(toplevel_session.session_id, 0) end
	toplevel_session.toplevel_session_id, toplevel_session.session_id = nil, nil
end

function Window:discard_saved_position()
	--: returns()
	local toplevel_session = self.toplevel_session
	local session_id = toplevel_session and toplevel_session.session_id
	if not toplevel_session or not session_id then return end
	if toplevel_session.toplevel_session_id then self.connection:destroy(toplevel_session.toplevel_session_id, 0) end
	self.connection:destroy(session_id, 1) -- remove
	toplevel_session.toplevel_session_id, toplevel_session.session_id = nil, nil
end

-- Call this after events that a move of the window causes, because no compositor reports every move: when the pointer or the keyboard focus
-- enters or leaves, and when the size changes.
function Window:schedule_position_check()
	--: returns()
	self.popups:schedule_repositioning()
	-- The surroundings are also read once after the popups stop needing them, to remove them.
	if self:needs_popup_surroundings() or self.popups.surroundings then
		self.next_surroundings_request_at_ms = self.next_surroundings_request_at_ms
			or self.system.now_ms() + SURROUNDINGS_REQUEST_DELAY_MS
	end
	if self.window_positioner and self.options.session and not self.toplevel_session and not self.is_restoring_position then
		self.next_position_check_at_ms = self.system.now_ms() + POSITION_CHECK_DELAY_MS
	end
end

-- Reads the position and reports it to the session if it has changed.
function Window:check_position(on_checked)
	--: is(on_checked, Function({}, {}))
	--: returns()
	local window_positioner, session = self.window_positioner, self.options.session
	self.next_position_check_at_ms = nil
	if not window_positioner or not session or self.toplevel_session or self.is_restoring_position or not self.has_presented_frame then
		return on_checked()
	end
	window_positioner.read_placement(function(placement)
		-- Hyprland reports every window as maximized in Wayland, so only this answer contains the size of a floating one.
		if placement and placement.is_floating then self.floating_size = create_logical_size(placement.width, placement.height) end
		if placement and window_positioner == self.window_positioner and not self.is_restoring_position
			and not saved_positions.is_same_placement(placement, self.last_placement) then
			self.last_placement = placement
			session.on_placement_changed(placement)
			-- The window may still be moving, and KWin doesn't report the end of a move.
			self:schedule_position_check()
		end
		on_checked()
	end)
end

-- Dispatches events until is_answered() returns true, for up to POSITION_ANSWER_TIMEOUT_MS.
function Window:wait_for_position_answer(is_answered)
	--: is(is_answered, Function({}, { Boolean }))
	--: returns()
	local deadline_ms = self.system.now_ms() + POSITION_ANSWER_TIMEOUT_MS
	while not is_answered() and not self.connection.disconnect_reason do
		local remaining_ms = deadline_ms - self.system.now_ms()
		if remaining_ms <= 0 then break end
		self.connection:dispatch_events(ceil(remaining_ms))
	end
end

function Window:report_placement_change()
	--: returns()
	local is_checked = false
	self:check_position(function() is_checked = true end)
	self:wait_for_position_answer(function() return is_checked end)
end

-- Call this after the first frame, because the desktop can't find the window before.
function Window:restore_position()
	--: returns()
	local window_positioner = self.window_positioner
	if not window_positioner or not self.is_restoring_position then return end
	self.connection:roundtrip()
	window_positioner.apply_target_placement(function()
		self.is_restoring_position = false
		self:schedule_position_check()
	end, function(workspace)
		local session = self.options.session
		if session then session.on_placement_restored(workspace) end
	end)
	-- Without waiting, the window would be visible elsewhere while the program opens its other windows.
	self:wait_for_position_answer(function() return not self.is_restoring_position end)
end

function Window:switch_to_window()
	--: returns()
	if self.window_positioner then self.window_positioner.switch_to_window() end
	-- Compositors where "Hide all windows" minimizes have no positioner.
	local show_hidden_window = self.system.show_single_window_if_hidden_by_minimizing
	if show_hidden_window and self.window_role.discriminator == "ordinary" then
		last_window_number = last_window_number + 1
		show_hidden_window(window_positions.create_title_marker(last_window_number), function(title_marker)
			--: is(title_marker, Optional(String))
			self.title_marker = title_marker
			self:set_title(self.title)
		end)
	end
end

-- Popups and controls beside the window

-- Returns whether controls beside the window can be a part of it. The window has to draw its own decorations, because sway cuts off what
-- is beside a window that it decorates or tiles (1.12, view_center_and_clip_surface in sway/tree/view.c). It never works on Hyprland,
-- which draws the popups of a floating window together with it (0.57.2, renderWorkspaceWindows), and outside of a window only gives the
-- pointer to its popups.
function Window:can_attach_popups()
	--: returns(Boolean)
	return self.system.can_attach_popups() and not self.hyprland_window and self.uses_client_side_decorations
end

-- Returns whether popups depend on the monitors that the window lies on, and the desktop can report those.
function Window:needs_popup_surroundings()
	--: returns(Boolean)
	if not self.window_positioner or self.window_role.discriminator ~= "ordinary" then return false end
	-- Hyprland 0.57.2 doesn't reposition popups when the window moves or when its animation ends, and only reports the monitor that the
	-- window belongs to (CPopup::reposition, CWindow::updateSurfaceScaleTransformDetails).
	if self.hyprland_window or self:can_attach_popups() then return true end
	local entered_output_count = 0
	for _ in pairs(self.surface.entered_output_ids) do entered_output_count = entered_output_count + 1 end
	return entered_output_count > 1
end

-- Tells the compositor that the window only consists of its own surface. Otherwise, a compositor would include the attached popups, and
-- sway would resize a floating window to that size. window_logical_width, window_logical_height: Those of the buffer that the next commit of the window leaves attached.
-- A compositor clips a larger geometry to the window and its attached popups, and sway would resize the window to that.
function Window:send_window_geometry(window_logical_width, window_logical_height)
	--: is(window_logical_width, Number); is(window_logical_height, Number)
	--: returns()
	local xdg_surface_id = self.xdg_surface_id
	local window_geometry = ("%d %d"):format(window_logical_width, window_logical_height)
	if not xdg_surface_id or window_geometry == self.sent_window_geometry then return end
	self.sent_window_geometry = window_geometry
	-- set_window_geometry
	self.connection:send(xdg_surface_id, 3, u32(0) .. u32(0) .. u32(window_logical_width) .. u32(window_logical_height))
end

-- Asks the desktop for the work areas that the window lies on, and passes them to the popups.
function Window:request_popup_surroundings()
	--: returns()
	local window_positioner = self.window_positioner
	self.next_surroundings_request_at_ms = nil
	if not window_positioner or not self.has_presented_frame then return end
	if not self:needs_popup_surroundings() then return self.popups:set_surroundings(nil) end
	local now_ms = self.system.now_ms()
	local answer_deadline_ms = self.surroundings_requested_at_ms + SURROUNDINGS_ANSWER_TIMEOUT_MS
	if self.pending_surroundings_request and now_ms < answer_deadline_ms then
		self.next_surroundings_request_at_ms = answer_deadline_ms
		return
	end
	local request = {}
	self.pending_surroundings_request, self.surroundings_requested_at_ms = request, now_ms
	window_positioner.read_covered_work_areas(function(work_areas)
		--: is(work_areas, Optional(List(LogicalRect)))
		if request ~= self.pending_surroundings_request then return end
		self.pending_surroundings_request = nil
		if self.next_surroundings_request_at_ms then
			self.next_surroundings_request_at_ms = min(self.next_surroundings_request_at_ms,
				self.system.now_ms() + SURROUNDINGS_REQUEST_DELAY_MS)
		end
		if window_positioner ~= self.window_positioner or not self.xdg_surface_id then return end
		if not work_areas or not self:needs_popup_surroundings() then return self.popups:set_surroundings(nil) end
		local is_attaching = self:can_attach_popups()
		local presented_width, presented_height = self.surface.presented_logical_width, self.surface.presented_logical_height
		if is_attaching and presented_width and presented_height then self:send_window_geometry(presented_width, presented_height) end
		local surroundings = { work_areas = work_areas, is_attaching = is_attaching } --: is(surroundings, create_popups.PopupSurroundings)
		self.popups:set_surroundings(surroundings)
	end)
end

function Window:open_popup(placement)
	--: is(placement, popups.PopupPlacement)
	--: returns(Optional(popups.Popup), Optional(String))
	return self.popups:open(nil, placement)
end

function Window:list_visible_popups()
	--: returns(List(windows.VisiblePopup))
	local visible_popups = {} --: is(visible_popups, List(windows.VisiblePopup))
	for _, popup in ipairs(self.popups.open_popups) do
		local surface, margin = popup.surface, popup.logical_margin
		local width, height, display_list = surface.presented_logical_width, surface.presented_logical_height, surface.last_display_list
		if width and height and display_list then
			local x, y = popup:get_logical_position()
			visible_popups[#visible_popups + 1] = { has_grab = popup.has_grab, display_list = display_list, x = x, y = y,
				box = { x = x + margin.left, y = y + margin.top, width = width - margin.left - margin.right,
					height = height - margin.top - margin.bottom } }
		end
	end
	return visible_popups
end

-- Size and outputs

function Window:handle_toplevel_event(opcode, payload)
	--: is(opcode, Number); is(payload, String)
	--: returns()
	if opcode == 0 then -- configure
		-- The size is mandatory in these states: maximized (1), fullscreen (2), and tiled left, right, top or bottom (5 to 8).
		local is_size_mandatory, is_maximized = false, false
		for state_index = 0, read_u32(payload, 8) / 4 - 1 do
			local state = read_u32(payload, 12 + 4 * state_index)
			-- Hyprland sets this state for every window, so that windows don't draw decorations.
			if state == 1 and not self.hyprland_window then is_maximized = true end
			if state == 1 or state == 2 or state >= 5 and state <= 8 then is_size_mandatory = true end
		end
		local configure = { width = read_i32(payload, 0), height = read_i32(payload, 4), is_size_determined_by_desktop = is_size_mandatory,
			is_maximized = is_maximized }
		--: is(configure, PendingConfigure)
		self.pending_configure = configure
	elseif opcode == 1 then -- close
		push_event(self.event_queue, { discriminator = "close" })
	elseif opcode == 2 then -- configure_bounds
		local width, height = read_i32(payload, 0), read_i32(payload, 4)
		self.max_logical_size = width > 0 and height > 0 and create_logical_size(width, height) or nil
	end
end

function Window:handle_configure(payload)
	--: is(payload, String)
	--: returns()
	if self.xdg_surface_id then self.connection:send(self.xdg_surface_id, 4, payload:sub(1, 4)) end -- ack_configure
	local configure, constrain_size = self.pending_configure, self.options.constrain_size
	self.pending_configure = nil
	if configure then
		if self.is_opened and configure.is_size_determined_by_desktop ~= self.is_size_determined_by_desktop then self:push_decoration_event() end
		self.is_size_determined_by_desktop = configure.is_size_determined_by_desktop
		self.is_maximized = configure.is_maximized
	end
	if not configure or configure.width <= 0 or configure.height <= 0 then
		self:apply_configured_size(nil, nil)
	elseif constrain_size and not configure.is_size_determined_by_desktop then
		self:apply_configured_size(constrain_size(configure.width, configure.height))
	else
		self:apply_configured_size(configure.width, configure.height)
	end
	self:schedule_position_check()
end

function Window:add_output(global)
	--: is(global, wire.Global)
	--: returns()
	local connection = self.connection
	local output_id, version = connection:bind(global, 4)
	local output = { global = global, id = output_id, version = version, scale = 1, name = nil, logical_size = nil }
	--: is(output, create_surface.Output)
	connection:set_event_handler(output_id, function(opcode, payload)
		if opcode == 2 then -- done
			self:retry_waiting_for_screen()
		elseif opcode == 3 then -- scale
			output.scale = read_i32(payload, 0)
			self:update_scales()
		elseif opcode == 4 then -- name
			output.name = (wire.read_string(payload, 0))
		end
	end)
	self.outputs[output_id] = output
	if self.screen_covering_surfaces then self.screen_covering_surfaces:cover_output(output_id) end
	local xdg_output_manager_id = self.xdg_output_manager_id
	if not xdg_output_manager_id then return end
	local xdg_output_id = connection:new_id()
	connection:send(xdg_output_manager_id, 1, u32(xdg_output_id) .. u32(output_id)) -- get_xdg_output
	connection:set_event_handler(xdg_output_id, function(opcode, payload)
		if opcode == 1 then output.logical_size = { width = read_i32(payload, 0), height = read_i32(payload, 4) } end -- logical_size
	end)
end

function Window:remove_output(global)
	--: is(global, wire.Global)
	--: returns()
	for output_id, output in pairs(self.outputs) do
		if output.global == global then
			self.outputs[output_id], self.surface.entered_output_ids[output_id] = nil, nil
			if self.screen_covering_surfaces then self.screen_covering_surfaces:uncover_output(output_id) end
			for _, popup in ipairs(self.popups.open_popups) do popup.surface.entered_output_ids[output_id] = nil end
			if output.version >= 3 then
				self.connection:destroy(output_id, 0)
			else
				self.connection:remove_event_handler(output_id)
			end
			-- With layer-shell, the compositor closes the surface itself.
			local screen_name = window_roles.find_screen_name(self.window_role)
			if self.is_pinned_by_tag and screen_name and not self:find_output(screen_name) then
				self:replace_surface(self.surface.logical_width, self.surface.logical_height)
				self.is_waiting_for_screen = true
			end
			return self:update_scales()
		end
	end
end

function Window:update_scales()
	--: returns()
	self.surface:update_scale()
	for _, popup in ipairs(self.popups.open_popups) do popup.surface:update_scale() end
end

function Window:get_available_size()
	--: returns(Optional(Number), Optional(Number))
	local max_size = self.max_logical_size
	if max_size then return max_size.width, max_size.height end
	local last_output = self.surface.last_output
	local screen_size = last_output and last_output.logical_size
	-- The window isn't on a screen yet, so use the smallest one.
	if not screen_size then
		for _, output in pairs(self.outputs) do
			local output_size = output.logical_size
			if output_size
				and (not screen_size or output_size.width * output_size.height < screen_size.width * screen_size.height) then
				screen_size = output_size
			end
		end
	end
	if not screen_size then return nil, nil end
	return floor(screen_size.width * MAX_SCREEN_FRACTION), floor(screen_size.height * MAX_SCREEN_FRACTION)
end

function Window:get_available_popup_size(can_span_monitors)
	--: is(can_span_monitors, Boolean)
	--: returns(Optional(Number), Optional(Number))
	local width, height = self:get_available_size()
	return can_span_monitors and self.popups:get_spanned_width() or width, height
end

function Window:get_unconstrained_size()
	--: returns(Number, Number)
	return self.floating_size.width, self.floating_size.height
end

function Window:resize(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(Boolean)
	local window_role, layer = self.window_role, self.layer
	if window_role.discriminator == "pinned" then
		-- The window also gets this size when it becomes an ordinary one again.
		self.size_before_pinning = create_logical_size(width, height)
		local pinned_width, pinned_height = window_role.width or width, window_role.height or height
		if layer then
			layer:update(window_role, pinned_width, pinned_height)
			self.surface:commit()
		elseif self.is_pinned_by_tag then
			self:send_pinned_tag(self.toplevel_id, window_role, pinned_width, pinned_height)
		else
			self.surface:resize(pinned_width, pinned_height)
		end
		return false
	end
	if self.is_opened and self.window_positioner then
		-- Hyprland doesn't change the size of a window to that of its surface, and also reports floating windows as tiled. A "resize" event
		-- follows if the window isn't really tiled.
		self:move_and_resize(function(work_area)
			return { x = min(0, max(work_area.x, work_area.x + work_area.width - width)),
				y = min(0, max(work_area.y, work_area.y + work_area.height - height)), width = width, height = height }
		end, do_nothing)
		return false
	end
	if self.is_size_determined_by_desktop then return false end
	self.surface:resize(width, height)
	return true
end

function Window:move_and_resize(compute_rect, on_unsupported)
	--: is(compute_rect, windows.WindowRectCallback); is(on_unsupported, Function({}, {}))
	--: returns()
	local window_positioner = self.window_positioner
	if self.window_role.discriminator ~= "ordinary" or self.is_maximized then return on_unsupported() end
	if window_positioner then
		self.resizing_ends_at_ms = self.system.now_ms() + POSITION_CHECK_DELAY_MS
		return window_positioner.move_and_resize(function(work_area)
			local rect = compute_rect(work_area)
			if rect then self.floating_size = create_logical_size(rect.width, rect.height) end
			if rect and (rect.x ~= 0 or rect.y ~= 0) then push_event(self.event_queue, { discriminator = "window_origin_moved", window_origin_offset_x_px = rect.x, window_origin_offset_y_px = rect.y }) end
			-- The compositor only reports the pointer's new position in the window when the pointer moves. The next wheel step zooms around the
			-- pointer, so the position has to be right before that.
			local pointer_target = self:get_pointer_target()
			if rect and pointer_target and not pointer_target.popup then
				self.pointer_x, self.pointer_y = self.pointer_x - rect.x, self.pointer_y - rect.y
			end
			return rect
		end, on_unsupported)
	end
	if self.is_size_determined_by_desktop then return on_unsupported() end
	local width, height = self:get_available_size()
	local rect = compute_rect({ x = 0, y = 0, width = width or self.surface.logical_width, height = height or self.surface.logical_height })
	if rect then self:apply_configured_size(rect.width, rect.height) end
end

-- Requests to the desktop

-- Returns whether the pointer or a finger is on the window. Otherwise, the last press was somewhere else, and its serial is outdated.
function Window:is_button_serial_valid()
	--: returns(Boolean)
	local touch_handler = self.touch_handler
	return self:get_pointer_target() ~= nil or touch_handler ~= nil and touch_handler:has_touching_finger()
end

-- Sends a request of xdg_toplevel that starts with the seat and the serial of the last press. Does nothing if that is outdated.
function Window:send_request_for_press(opcode, remaining_payload)
	--: is(opcode, Number); is(remaining_payload, String)
	--: returns()
	local seat, serial, toplevel_id = self.seat, self:is_button_serial_valid() and self.button_serial or nil, self.toplevel_id
	if seat and serial and toplevel_id then
		self.connection:send(toplevel_id, opcode, u32(seat.id) .. u32(serial) .. remaining_payload)
	end
end

function Window:set_title(title)
	--: is(title, String)
	--: returns()
	self.title = title
	if self.toplevel_id then self.connection:send(self.toplevel_id, 2, wire.string(title .. (self.title_marker or ""))) end -- set_title
end

-- Returns the id of the xdg_activation_v1, or nil if the compositor has none.
function Window:get_activation_manager_id()
	--: returns(Optional(Number))
	if not self.activation_manager_id then
		local activation_global = self.connection:find_global("xdg_activation_v1")
		if activation_global then self.activation_manager_id = (self.connection:bind(activation_global, 1)) end
	end
	return self.activation_manager_id
end

function Window:create_activation_token()
	--: returns(Optional(String))
	local manager_id, seat, connection = self:get_activation_manager_id(), self.seat, self.connection
	if not manager_id then return nil end
	local token = nil --: is(token, Optional(String))
	local token_id = connection:new_id(function(opcode, payload)
		--: is(payload, String)
		if opcode == 0 then token = wire.read_string(payload, 0) end -- done
	end)
	connection:send(manager_id, 1, u32(token_id)) -- get_activation_token
	if seat then connection:send(token_id, 0, u32(self.input_serial) .. u32(seat.id)) end -- set_serial
	connection:send(token_id, 2, u32(self.surface.id)) -- set_surface
	connection:send(token_id, 3) -- commit
	connection:roundtrip()
	connection:destroy(token_id, 4)
	return token
end

function Window:request_activation(token)
	--: is(token, String)
	--: returns()
	local manager_id = self:get_activation_manager_id()
	if manager_id then self.connection:send(manager_id, 2, wire.string(token) .. u32(self.surface.id)) end -- activate
end

function Window:set_background_blur(rounded_rects)
	--: is(rounded_rects, List(popups.RoundedRect))
	--: returns(Boolean)
	local background_blur = self.background_blur
	return background_blur ~= nil and background_blur:set_blurred_areas(self.surface.id, rounded_rects, nil)
end

function Window:set_borderless(is_borderless)
	--: is(is_borderless, Boolean)
	--: returns()
	local hyprland_window = self.hyprland_window
	-- Hyprland doesn't know the window before its first frame.
	if not hyprland_window or self.is_borderless == is_borderless or not self.has_presented_frame or not self.surface:can_draw_frame() then
		return
	end
	self.is_borderless = is_borderless
	hyprland_window.set_borderless(is_borderless)
end

function Window:set_aspect_ratio_lock(is_locked)
	--: is(is_locked, Boolean)
	--: returns()
	local hyprland_window = self.hyprland_window
	if not hyprland_window or self.has_aspect_ratio_lock == is_locked or not self.has_presented_frame
		or not self.surface:can_draw_frame() then
		return
	end
	self.has_aspect_ratio_lock = is_locked
	hyprland_window.set_aspect_ratio_lock(is_locked)
end

function Window:show_window_menu(x, y)
	--: is(x, Number); is(y, Number)
	--: returns()
	self:send_request_for_press(4, u32(floor(x / self.scale)) .. u32(floor(y / self.scale))) -- show_window_menu
end

function Window:set_maximized(is_maximized)
	--: is(is_maximized, Boolean)
	--: returns()
	if self.toplevel_id then self.connection:send(self.toplevel_id, is_maximized and 9 or 10) end -- set_maximized, unset_maximized
end

function Window:toggle_maximized()
	--: returns()
	-- Hyprland reports every window as maximized in Wayland, but its IPC returns no placement for one that really is.
	if self.hyprland_window then
		return self.hyprland_window.read_placement(function(placement) self:set_maximized(placement ~= nil) end)
	end
	self:set_maximized(not self.is_maximized)
end

function Window:begin_move()
	--: returns(Boolean)
	if not self:is_button_serial_valid() then return false end
	if self.hyprland_window and self.is_popup_pressed then
		self.pointer_follower = self.hyprland_window.follow_pointer()
		return false
	end
	self:send_request_for_press(5, "") -- move
	if not self.is_popup_pressed then return true end
	-- The caller has to keep the popup until the answer, because closing it would end the press, and then the compositor couldn't move the
	-- window with the pointer.
	self.move_requested_at_ms = self.system.now_ms()
	return false
end

function Window:begin_resize(edge, aspect_ratio)
	--: is(edge, windows.ResizeEdge); is(aspect_ratio, Optional(Number))
	--: returns()
	local hyprland_window, options = self.hyprland_window, self.options
	local function request_resize()
		--: returns()
		-- resize
		self:send_request_for_press(6, u32(RESIZE_EDGE_NUMBERS[edge] or error("a window has no edge " .. tostring(edge))))
	end
	local is_corner = #edge == 2
	if not hyprland_window or not aspect_ratio or is_corner or not self:get_pointer_target() then return request_resize() end
	local limits = { aspect_ratio = aspect_ratio, min_width = options.min_width or 1, min_height = options.min_height or 1 }
	--: is(limits, hyprland_ipc.AspectRatioLimits)
	self.pointer_follower = hyprland_window.resize_with_pointer(edge, limits, function()
		self.pointer_follower = nil
		request_resize()
	end)
end

-- Input region

-- input_region: nil: The whole window receives the pointer.
function Window:apply_input_region(input_region)
	--: is(input_region, Optional(List(LogicalRect)))
	--: returns()
	-- With an input region on Hyprland, no window would receive the pointer elsewhere (see pass_pointer_through in wayland.hyprland_ipc).
	if self.hyprland_window then
		self.input_region = input_region
		return
	end
	local connection, region_id = self.connection, nil --: is(region_id, Optional(Number))
	if input_region then
		local new_region_id = connection:new_id()
		connection:send(self.surface_context.compositor_id, 1, u32(new_region_id)) -- create_region
		for _, rect in ipairs(input_region) do
			connection:send(new_region_id, 1, u32(rect.x) .. u32(rect.y) .. u32(rect.width) .. u32(rect.height)) -- add
		end
		region_id = new_region_id
	end
	connection:send(self.surface.id, 5, u32(region_id or 0)) -- set_input_region
	if region_id then connection:destroy(region_id, 0) end
	if self.has_presented_frame then self.surface:commit() end
end

function Window:set_input_region(rects)
	--: is(rects, List(LogicalRect))
	--: returns()
	self:apply_input_region(rects)
end

function Window:reset_input_region()
	--: returns()
	self:apply_input_region(nil)
end

-- Returns whether the window or a popup should receive the pointer at this position, in logical pixels. Also returns true outside of the
-- window.
function Window:accepts_pointer_at(x, y)
	--: is(x, Number); is(y, Number)
	--: returns(Boolean)
	local input_region, surface = self.input_region, self.surface
	if not input_region or x < 0 or y < 0 or x >= surface.logical_width or y >= surface.logical_height then return true end
	for _, rect in ipairs(input_region) do
		if x >= rect.x and x < rect.x + rect.width and y >= rect.y and y < rect.y + rect.height then return true end
	end
	for _, popup in ipairs(self.popups.open_popups) do
		local device_x, device_y = popup:get_position()
		local left, top = device_x / surface.scale, device_y / surface.scale
		if x >= left and x < left + popup.surface.logical_width and y >= top and y < top + popup.surface.logical_height then return true end
	end
	return false
end

-- Passes the pointer to the window behind if it's outside of the input region. Only needed on Hyprland.
function Window:pass_pointer_through(x, y)
	--: is(x, Number); is(y, Number)
	--: returns()
	local hyprland_window, now_ms = self.hyprland_window, self.system.now_ms()
	-- The time keeps this from starting again immediately after it has ended.
	if not hyprland_window or self.pointer_pass_through or now_ms < self.next_pass_through_check_at_ms or self:accepts_pointer_at(x, y) then
		return
	end
	self.next_pass_through_check_at_ms = now_ms + PASS_THROUGH_CHECK_INTERVAL_MS
	self.pointer_pass_through = hyprland_window.pass_pointer_through(x, y, function(pointer_x, pointer_y)
		return self:accepts_pointer_at(pointer_x, pointer_y)
	end, function() self.pointer_pass_through = nil end)
end

-- Pointer and touch

function Window:get_pressed_modifiers()
	--: returns(data_exchange.PressedModifiers)
	return self.window_keyboard:get_pressed_modifiers()
end

-- Creates and releases the seat's devices according to its current capabilities, which change when devices are connected and disconnected.
function Window:update_seat_devices(seat, capabilities)
	--: is(seat, Seat); is(capabilities, Number)
	--: returns()
	local connection = self.connection
	local function release_device(device_id, release_opcode)
		--: is(device_id, Number); is(release_opcode, Number)
		--: returns()
		if seat.version >= 3 then connection:destroy(device_id, release_opcode) else connection:remove_event_handler(device_id) end
	end
	local has_pointer, has_keyboard = bit.band(capabilities, 1) ~= 0, bit.band(capabilities, 2) ~= 0
	local has_touch = bit.band(capabilities, 4) ~= 0 and self.should_report_touch_events
	local pointer_id, keyboard_id, touch_id, touch_handler = self.pointer_id, self.keyboard_id, self.touch_id, self.touch_handler
	if has_pointer and not pointer_id then
		local new_id = connection:new_id(function(opcode, payload) self:handle_pointer_event(seat, opcode, payload) end)
		connection:send(seat.id, 0, u32(new_id)) -- get_pointer
		self.pointer_id = new_id
		self.cursor:set_pointer(new_id)
	elseif not has_pointer and pointer_id then
		self.cursor:set_pointer(nil)
		release_device(pointer_id, 1)
		self.pointer_id, self.pointer_target, self.pending_scroll = nil, nil, create_pending_scroll()
	end
	if has_keyboard and not keyboard_id then
		local new_id = connection:new_id(function(opcode, payload, descriptor)
			self:handle_keyboard_event(opcode, payload, descriptor)
		end, { [0] = true })
		connection:send(seat.id, 1, u32(new_id)) -- get_keyboard
		self.keyboard_id = new_id
	elseif not has_keyboard and keyboard_id then
		release_device(keyboard_id, 0)
		self.keyboard_id, self.keyboard_surface_id = nil, nil
		self:set_keyboard_focus(false)
	end
	if has_touch and not touch_id then
		local new_handler = create_touch_handler({ find_surface = function(surface_id) return self:find_surface(surface_id) end,
			get_pressed_modifiers = function() return self:get_pressed_modifiers() end,
			emit = function(event) push_event(self.event_queue, event) end })
		local new_id = connection:new_id(function(opcode, payload)
			if opcode == 0 then -- down
				if self:is_screen_covering_surface(read_u32(payload, 8)) then return self:request_close_for_press_outside_window() end
				self.input_serial = read_u32(payload, 0)
				self.button_serial, self.popups.input_serial = self.input_serial, self.input_serial
			elseif opcode == 1 then -- up
				self.input_serial = read_u32(payload, 0)
			end
			new_handler:handle_touch_event(opcode, payload)
		end)
		connection:send(seat.id, 2, u32(new_id)) -- get_touch
		self.touch_id, self.touch_handler = new_id, new_handler
	elseif not has_touch and touch_id and touch_handler then
		release_device(touch_id, 0)
		self.touch_id, self.touch_handler = nil, nil
		touch_handler:cancel()
	end
end

-- Returns the surface of the window or of one of its popups, and the popup. Returns nil if it's neither, for example if the popup was
-- closed.
function Window:find_surface(surface_id)
	--: is(surface_id, Number)
	--: returns(Optional(Surface), Optional(WaylandPopup))
	if surface_id == self.surface.id then return self.surface, nil end
	local popup = self.popups:find_by_surface_id(surface_id)
	return popup and popup.surface, popup
end

-- Returns nil if the pointer is on no surface of the window, or on a popup that was closed.
function Window:get_pointer_target()
	--: returns(Optional(PointerTarget))
	local pointer_target = self.pointer_target
	if pointer_target and pointer_target.popup and pointer_target.popup.is_popup_closed then return nil end
	return pointer_target
end

-- Returns the position in the target's device pixels.
function Window:get_device_pointer_position(pointer_target)
	--: is(pointer_target, PointerTarget)
	--: returns(Number, Number)
	return self.pointer_x * pointer_target.surface.scale, self.pointer_y * pointer_target.surface.scale
end

-- Returns whether the pointer is within the bounds of the surface that has the pointer focus.
function Window:is_pointer_within_surface(surface)
	--: is(surface, Surface)
	--: returns(Boolean)
	return self.pointer_x >= 0 and self.pointer_y >= 0 and self.pointer_x < surface.logical_width and self.pointer_y < surface.logical_height
end

-- offset: Where the position is in the payload.
-- time_ms: nil if the event contains none.
function Window:handle_pointer_motion(payload, offset, time_ms)
	--: is(payload, String); is(offset, Number); is(time_ms, Optional(Number))
	--: returns()
	self.pointer_x, self.pointer_y = read_fixed(payload, offset), read_fixed(payload, offset + 4)
	local pointer_target, pointer_follower, move_requested_at_ms = self:get_pointer_target(), self.pointer_follower, self.move_requested_at_ms
	if not pointer_target then return end
	local surface = pointer_target.surface
	local is_within = self:is_pointer_within_surface(surface)
	if pointer_target.is_outside and not is_within then return end
	pointer_target.is_outside = false
	if move_requested_at_ms and time_ms and self.system.now_ms() - move_requested_at_ms >= IGNORED_MOVE_DETECTION_MS then
		self.move_requested_at_ms = nil
		push_event(self.event_queue, { discriminator = "window_move_response", is_moved_by_system = false, popup = nil })
	end
	local x, y = self:get_device_pointer_position(pointer_target)
	push_event(self.event_queue, { discriminator = "pointer_move", x = x, y = y, time_ms = time_ms, popup = pointer_target.popup,
		origin = self.pointer_origin })
	if not pointer_target.popup and self.pressed_button_count == 0 then self:pass_pointer_through(self.pointer_x, self.pointer_y) end
	if pointer_follower then
		pointer_follower.update()
		if self:needs_popup_surroundings() then
			self.next_surroundings_request_at_ms = self.next_surroundings_request_at_ms
				or self.system.now_ms() + SURROUNDINGS_INTERVAL_WHILE_MOVED_MS
		end
	end
end

function Window:handle_pointer_enter(payload)
	--: is(payload, String)
	--: returns()
	local surface_id = read_u32(payload, 4)
	local surface, popup = self:find_surface(surface_id)
	self.pointer_target = nil
	self.is_pointer_on_screen_covering_surface = self:is_screen_covering_surface(surface_id)
	if self.is_pointer_on_screen_covering_surface then return self.cursor:on_pointer_entered_other_surface(read_u32(payload, 0)) end
	if surface then
		-- Hyprland 0.57 sends an enter event to each new window, wherever the pointer is.
		local x, y = read_fixed(payload, 8), read_fixed(payload, 12)
		self.pointer_target = { surface = surface, popup = popup,
			is_outside = x < 0 or y < 0 or x >= surface.logical_width or y >= surface.logical_height }
	end
	-- While a button is pressed, the pointer stays on the same surface, so none is pressed now. The release that ends drag and drop isn't
	-- reported.
	self.pressed_button_count = 0
	self:schedule_position_check()
	self.cursor:on_pointer_entered(read_u32(payload, 0))
	self:handle_pointer_motion(payload, 8, nil)
end

function Window:handle_pointer_button(payload)
	--: is(payload, String)
	--: returns()
	local is_pressed, pointer_follower = read_u32(payload, 12) == 1, self.pointer_follower
	self.input_serial = read_u32(payload, 0)
	if self.is_pointer_on_screen_covering_surface then
		if is_pressed then self:request_close_for_press_outside_window() end
		return
	end
	if is_pressed then
		self.button_serial, self.popups.input_serial = self.input_serial, self.input_serial
		self.is_popup_pressed = self.pointer_target ~= nil and self.pointer_target.popup ~= nil
	end
	self.pressed_button_count = max(0, self.pressed_button_count + (is_pressed and 1 or -1))
	if pointer_follower and not is_pressed then
		self.pointer_follower = nil
		pointer_follower.stop()
		self:schedule_position_check()
	end
	local button, pointer_target = BUTTON_NUMBERS[read_u32(payload, 8)], self:get_pointer_target()
	if not button or not pointer_target then return end
	-- A focus grab also delivers the presses beside the window to it. They only end the grab.
	if is_pressed and self.hyprland_focus_grab and not self:is_pointer_within_surface(pointer_target.surface) then return end
	local x, y = self:get_device_pointer_position(pointer_target)
	local modifiers = self:get_pressed_modifiers()
	push_event(self.event_queue, { discriminator = "pointer_button", button = button, is_pressed = is_pressed, x = x, y = y,
		time_ms = read_u32(payload, 4), is_shift_pressed = modifiers.is_shift_pressed, is_ctrl_pressed = modifiers.is_ctrl_pressed,
		is_alt_pressed = modifiers.is_alt_pressed, is_super_pressed = modifiers.is_super_pressed, popup = pointer_target.popup })
end

function Window:handle_pointer_event(seat, opcode, payload)
	--: is(seat, Seat); is(opcode, Number); is(payload, String)
	--: returns()
	local pending_scroll = self.pending_scroll
	-- A desktop that moves the window takes the pointer away (enter, leave). A button event ends the press without a move.
	if self.move_requested_at_ms and (opcode == 0 or opcode == 1 or opcode == 3) then
		self.move_requested_at_ms = nil
		if opcode ~= 3 then
			push_event(self.event_queue, { discriminator = "window_move_response", is_moved_by_system = true, popup = nil })
		end
	end
	if opcode == 0 then -- enter
		self:handle_pointer_enter(payload)
	elseif opcode == 1 then -- leave
		local pointer_target = self:get_pointer_target()
		self.pointer_target, self.is_pointer_on_screen_covering_surface = nil, false
		-- The window may have moved away from the pointer.
		self.popups:schedule_repositioning()
		if pointer_target then push_event(self.event_queue, { discriminator = "pointer_leave", popup = pointer_target.popup }) end
	elseif opcode == 2 then -- motion
		self:handle_pointer_motion(payload, 4, read_u32(payload, 0))
	elseif opcode == 3 then -- button
		self:handle_pointer_button(payload)
	elseif opcode == 4 then -- axis
		pending_scroll.has_events, pending_scroll.time_ms = true, read_u32(payload, 0)
		if read_u32(payload, 4) == 0 then
			pending_scroll.delta_y = pending_scroll.delta_y + read_fixed(payload, 8)
		else
			pending_scroll.delta_x = pending_scroll.delta_x + read_fixed(payload, 8)
		end
		-- Before version 5, there are no frame events.
		if seat.version < 5 then self:push_scroll_event() end
	elseif opcode == 5 then -- frame
		self:push_scroll_event()
	elseif opcode == 6 then -- axis_source
		pending_scroll.source = SCROLL_SOURCES[read_u32(payload, 0)]
	elseif opcode == 7 then -- axis_stop
		pending_scroll.has_events, pending_scroll.time_ms = true, read_u32(payload, 0)
		if read_u32(payload, 4) == 0 then pending_scroll.has_ended_y = true else pending_scroll.has_ended_x = true end
	elseif opcode == 8 or opcode == 9 then -- axis_discrete (in steps), axis_value120 (in 120ths of a step)
		local steps = read_i32(payload, 4) / (opcode == 9 and 120 or 1)
		pending_scroll.has_events = true
		if read_u32(payload, 0) == 0 then
			pending_scroll.steps_y = (pending_scroll.steps_y or 0) + steps
		else
			pending_scroll.steps_x = (pending_scroll.steps_x or 0) + steps
		end
	end
end

-- Pushes one event for all scrolling since the last call.
function Window:push_scroll_event()
	--: returns()
	local pending_scroll, pointer_target = self.pending_scroll, self:get_pointer_target()
	self.pending_scroll = create_pending_scroll()
	if not pending_scroll.has_events or not pointer_target then return end
	-- Likewise for scrolling beside the window. While a button is pressed, it belongs to the drag.
	if self.hyprland_focus_grab and self.pressed_button_count == 0 and not self:is_pointer_within_surface(pointer_target.surface) then return end
	local x, y = self:get_device_pointer_position(pointer_target)
	local scale = pointer_target.surface.scale
	push_event(self.event_queue, { discriminator = "scroll", x = x, y = y, delta_x = pending_scroll.delta_x * scale,
		delta_y = pending_scroll.delta_y * scale, popup = pointer_target.popup, steps_x = pending_scroll.steps_x,
		steps_y = pending_scroll.steps_y, source = pending_scroll.source, has_ended_x = pending_scroll.has_ended_x,
		has_ended_y = pending_scroll.has_ended_y, time_ms = pending_scroll.time_ms })
end

function Window:set_cursor_shape(shape)
	--: is(shape, windows.MouseCursorShape)
	--: returns()
	self.cursor:set_shape(shape)
end

function Window:hide_cursor()
	--: returns()
	self.cursor:hide()
end

-- Keyboard

function Window:load_keymap(format, descriptor, size)
	--: is(format, Number); is(descriptor, Optional(libc.Descriptor)); is(size, Number)
	--: returns()
	self.held_key = nil
	if not descriptor then return end
	local text = self.system.descriptors.read_file_and_close(descriptor, size)
	-- Format 0 means that there is no keymap, possibly only for now.
	if format ~= 1 then return end
	if not text then return self.system.log("cannot read the compositor's keymap: its file is too short") end
	local keyboard, keymap_error = self.system.read_keymap((text:gsub("%z+$", "")))
	if not keyboard then return self.system.log("cannot read the compositor's keymap: " .. tostring(keymap_error)) end
	self.window_keyboard:set_keyboard(keyboard)
end

function Window:handle_keyboard_event(opcode, payload, descriptor)
	--: is(opcode, Number); is(payload, String); is(descriptor, Optional(libc.Descriptor))
	--: returns()
	if opcode == 0 then -- keymap
		self:load_keymap(read_u32(payload, 0), descriptor, read_u32(payload, 4))
	elseif opcode == 1 then -- enter
		self.input_serial, self.keyboard_surface_id = read_u32(payload, 0), read_u32(payload, 4)
		self:set_keyboard_focus(true)
		self.window_keyboard:set_keyboard_focus_position(self:get_keyboard_focus_position())
	elseif opcode == 2 then -- leave
		self.keyboard_surface_id, self.held_key = nil, nil
	elseif opcode == 3 then -- key
		self.input_serial = read_u32(payload, 0)
		self.popups.input_serial = self.input_serial
		-- The keycodes of X11 and of keymaps are 8 more than those of the kernel.
		local time_ms, keycode, is_pressed = read_u32(payload, 4), read_u32(payload, 8) + 8, read_u32(payload, 12) == 1
		if not is_pressed and self.held_key and self.held_key.keycode == keycode then self.held_key = nil end
		self.window_keyboard:process_key(keycode, keycode - 8, time_ms, is_pressed, false)
		local keyboard = self.window_keyboard.keyboard
		if is_pressed and keyboard and keyboard:can_key_repeat(keycode) and self.repeat_rate_hz > 0 then
			local now_ms = self.system.now_ms()
			local held_key = { keycode = keycode, next_repeat_at_ms = now_ms + self.repeat_delay_ms,
				compositor_time_offset_ms = time_ms - now_ms }
			--: is(held_key, HeldKey)
			self.held_key = held_key
		end
	elseif opcode == 4 then -- modifiers
		local modifier_state = { depressed_modifier_mask = read_u32(payload, 4), latched_modifiers_mask = read_u32(payload, 8),
			locked_modifiers_mask = read_u32(payload, 12), keyboard_layout_index = read_u32(payload, 16) }
		--: is(modifier_state, window_keyboards.KeyboardModifierState)
		self.window_keyboard:set_modifier_state(modifier_state)
		-- Compositors move windows with shortcuts and drags that start with one of these keys, without reporting that.
		local modifiers = self:get_pressed_modifiers()
		self.popups.may_be_moving = modifiers.is_alt_pressed or modifiers.is_super_pressed
		self.popups:schedule_repositioning()
		if self.seat then self.seat.selections:on_modifiers_changed() end
	elseif opcode == 5 then -- repeat_info
		self.repeat_rate_hz, self.repeat_delay_ms = read_i32(payload, 0), read_i32(payload, 4)
		if self.repeat_rate_hz <= 0 then self.held_key = nil end
	end
end

function Window:set_keyboard_focus(has_keyboard_focus)
	--: is(has_keyboard_focus, Boolean)
	--: returns()
	self.held_key = nil
	if self.has_keyboard_focus == has_keyboard_focus then return end
	self.has_keyboard_focus = has_keyboard_focus
	if not has_keyboard_focus then self.popups.may_be_moving = false end
	self:schedule_position_check()
	self.window_keyboard:set_window_focused(has_keyboard_focus)
	push_event(self.event_queue, { discriminator = "focus", is_window_focused = has_keyboard_focus })
end

-- Processes everything that has arrived, and returns whether other connections received something meanwhile. When the keyboard focus moves
-- between surfaces of the window, the leave and enter events arrive together, so the focus is only lost if there is none at the end.
function Window:process_pending_events()
	--: returns(Boolean)
	local connection, were_others_served = self.connection, false
	while not connection.disconnect_reason do
		local has_received, has_served_others = connection:dispatch_events(0)
		were_others_served = were_others_served or has_served_others
		if not has_received then break end
	end
	if self.has_keyboard_focus and not self.keyboard_surface_id then
		self:set_keyboard_focus(false)
		local focus_mode_watch = self.system.keyboard_focus_mode_watch
		if self.options.should_request_close_on_press_outside_window and not self.screen_covering_surfaces and not self.hyprland_focus_grab
			and focus_mode_watch
			and focus_mode_watch.does_keyboard_focus_move_only_on_press() then
			self:request_close_for_press_outside_window()
		end
	end
	self:update_hyprland_focus_grab()
	return were_others_served
end

-- Repeats the held key for every interval that has passed, except for repetitions that are more than one interval overdue.
function Window:repeat_held_key(now_ms)
	--: is(now_ms, Number)
	--: returns()
	local held_key = self.held_key
	while held_key and now_ms >= held_key.next_repeat_at_ms do
		local interval_ms = 1000 / self.repeat_rate_hz
		local time_ms = floor(held_key.next_repeat_at_ms + held_key.compositor_time_offset_ms) % 2 ^ 32
		held_key.next_repeat_at_ms = max(held_key.next_repeat_at_ms + interval_ms, now_ms - interval_ms)
		self.window_keyboard:process_key(held_key.keycode, held_key.keycode - 8, time_ms, true, true)
		held_key = self.held_key
	end
end

-- Input method

function Window:set_focused_text_field(text_field)
	--: is(text_field, Optional(windows.FocusedTextField))
	--: returns()
	local state = nil --: is(state, Optional(ScaledTextInputState))
	if text_field then
		local caret_rect, scale, x, y = text_field.caret_rect, self.scale, 0, 0
		local popup = text_field.popup and self.popups:find_open_popup(text_field.popup)
		if popup then
			scale = popup.scale
			x, y = popup:get_logical_position()
		end
		state = { text = text_field.text, cursor_byte = text_field.cursor_byte, anchor_byte = text_field.anchor_byte,
			is_multiline = text_field.is_multiline, purpose = text_field.purpose, scale = scale, caret_rect = { x = x + caret_rect.x / scale,
				y = y + caret_rect.y / scale, width = caret_rect.width / scale, height = caret_rect.height / scale } }
	end
	if self.seat and self.seat.text_input then return self.seat.text_input:set_state(state) end
	self.window_keyboard:set_focused_text_field(state, self:get_keyboard_focus_position())
end

-- Returns the position of the surface with the keyboard focus relative to the window, in logical pixels.
function Window:get_keyboard_focus_position()
	--: returns(Number, Number)
	local popup = self.keyboard_surface_id and self.popups:find_by_surface_id(self.keyboard_surface_id)
	if popup then return popup:get_logical_position() end
	return 0, 0
end

-- Data exchange

function Window:read_clipboard_text(selection_name, callback)
	--: is(selection_name, SelectionName); is(callback, Function({ Optional(String) }, {}))
	--: returns()
	if self.seat then
		self.seat.selections:read_text(selection_name, callback)
	else
		call_during_poll(self.event_queue, function() callback(nil) end)
	end
end

function Window:set_data_source(selection_name, data_source)
	--: is(selection_name, SelectionName); is(data_source, DataSource)
	--: returns()
	if self.seat then self.seat.selections:set_data_source(selection_name, data_source, self.input_serial) end
end

function Window:clear_selection(selection_name)
	--: is(selection_name, SelectionName)
	--: returns()
	if self.seat then self.seat.selections:set_data_source(selection_name, nil, self.input_serial) end
end

function Window:get_data_offer(selection_name)
	--: is(selection_name, SelectionName)
	--: returns(Optional(data_exchange.DataOffer))
	return self.seat and self.seat.selections:get_data_offer(selection_name) or nil
end

function Window:start_drag(data_source, icon, popup)
	--: is(data_source, DataSource); is(icon, Optional(windows.DragIcon)); is(popup, Optional(popups.Popup))
	--: returns(Boolean)
	local seat, serial = self.seat, self.button_serial
	if not seat or not serial or not self:get_pointer_target() then return false end
	local origin_popup = popup and self.popups:find_open_popup(popup)
	if self.drag_icon_surface then self.drag_icon_surface:close() end
	self.drag_icon_surface = nil
	local icon_surface = icon and create_surface(self.surface_context, icon.width, icon.height, self.scale, true) or nil
	if icon_surface then icon_surface:update_device_size() end
	local origin_surface_id = origin_popup and origin_popup.surface.id or self.surface.id
	if not seat.selections:start_drag(data_source, serial, origin_surface_id, icon_surface and icon_surface.id,
		self:get_pressed_modifiers()) then
		if icon_surface then icon_surface:close() end
		return false
	end
	self.drag_icon_surface = icon_surface
	if icon_surface and icon then icon_surface:present_frame(icon.display_list, {}) end
	return true
end

-- Frames, events and closing

function Window:can_draw_frame()
	--: returns(Boolean)
	return self.is_configured and self.surface:can_draw_frame()
end

function Window:present_frame(display_list, changed_rects)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(region.PixelBounds))
	--: returns()
	if self.is_configured then self.surface:present_frame(display_list, changed_rects) end
end

function Window:get_next_poll_deadline_ms()
	--: returns(Optional(Number))
	local deadline_ms = nil --: is(deadline_ms, Optional(Number))
	local function include(other_deadline_ms)
		--: is(other_deadline_ms, Optional(Number))
		--: returns()
		if other_deadline_ms then deadline_ms = min(deadline_ms or other_deadline_ms, other_deadline_ms) end
	end
	include(self.held_key and self.held_key.next_repeat_at_ms)
	include(self.window_keyboard:get_next_deadline_ms())
	include(self.pointer_pass_through and self.next_pass_through_check_at_ms)
	include(self.next_position_check_at_ms)
	include(self.next_surroundings_request_at_ms)
	include(self.resizing_ends_at_ms)
	include(self.popups:get_next_run_at_ms())
	return deadline_ms
end

function Window:run_timers()
	--: returns()
	local now_ms = self.system.now_ms()
	self.popups:run_timers(now_ms)
	self:repeat_held_key(now_ms)
	self.window_keyboard:deliver_overdue_keys(now_ms)
	local position_check_at_ms = self.next_position_check_at_ms
	if position_check_at_ms and now_ms >= position_check_at_ms then self:check_position(do_nothing) end
	local surroundings_request_at_ms = self.next_surroundings_request_at_ms
	if surroundings_request_at_ms and now_ms >= surroundings_request_at_ms then self:request_popup_surroundings() end
	local resizing_ends_at_ms = self.resizing_ends_at_ms
	if resizing_ends_at_ms and now_ms >= resizing_ends_at_ms then
		self.resizing_ends_at_ms = nil
		if self.window_positioner then self.window_positioner.end_resizing() end
		self:schedule_position_check()
	end
	if self.pointer_pass_through and now_ms >= self.next_pass_through_check_at_ms then
		self.next_pass_through_check_at_ms = now_ms + PASS_THROUGH_CHECK_INTERVAL_MS
		self.pointer_pass_through.update()
	end
end

function Window:poll(timeout_ms)
	--: is(timeout_ms, Number)
	--: returns(List(WindowEvent))
	local connection, now_ms, event_queue = self.connection, self.system.now_ms, self.event_queue
	local poll_deadline_ms = timeout_ms >= 0 and now_ms() + timeout_ms or nil
	self:run_timers()
	while #event_queue.events == 0 and #event_queue.callbacks == 0 and not connection.disconnect_reason do
		local wake_at_ms, has_deferred_work = self:get_next_poll_deadline_ms(), self.surface:has_deferred_work()
		if has_deferred_work then wake_at_ms = now_ms() end
		if poll_deadline_ms and (not wake_at_ms or poll_deadline_ms < wake_at_ms) then wake_at_ms = poll_deadline_ms end
		local _, were_others_served = connection:dispatch_events(wake_at_ms and max(0, ceil(wake_at_ms - now_ms())) or -1)
		if self.has_keyboard_focus and not self.keyboard_surface_id then
			were_others_served = self:process_pending_events() or were_others_served
		end
		self:run_timers()
		if has_deferred_work and not were_others_served then self.surface:run_deferred_work(now_ms) end
		if were_others_served or poll_deadline_ms and now_ms() >= poll_deadline_ms then break end
	end
	self:process_pending_events()
	if connection.disconnect_reason then
		self.disconnect_reason = connection.disconnect_reason
		push_event(event_queue, { discriminator = "close" })
	end
	local callbacks = event_queue.callbacks
	event_queue.callbacks = {}
	for _, callback in ipairs(callbacks) do callback() end
	local events = event_queue.events
	event_queue.events = {}
	return events
end

-- Closes the window after the connection has ended, and returns the last events, which report that the focus, the pointer and the popups
-- are gone.
function Window:close_after_disconnect()
	--: returns(List(WindowEvent))
	self.popups:close_all(true)
	self:end_input()
	local events = self.event_queue.events
	self.event_queue.events = {}
	self:close()
	return events
end

function Window:close()
	--: returns()
	if self.hyprland_focus_grab then self.hyprland_focus_grab:close() end
	if self.screen_covering_surfaces then self.screen_covering_surfaces:close() end
	self.window_keyboard:close()
	self.popups:close_all(false)
	if self.drag_icon_surface then self.drag_icon_surface:close() end
	local connection, selections = self.connection, self.seat and self.seat.selections
	-- Offered data belongs to the connection, so that has to stay open until another program replaces the data.
	local must_stay_connected = selections and selections:is_owner() and not connection.disconnect_reason
	if must_stay_connected then
		if self.background_blur then self.background_blur:release_surface() end
		self:leave_session()
		self:destroy_surface()
	else
		self.surface.frame_renderer:close()
	end
	local dmabuf = self.surface_context.dmabuf
	if dmabuf then dmabuf.stop_image_sharing() end
	if must_stay_connected and selections then
		connection.owns_clipboard = selections:owns_clipboard()
		connection:keep_open_while(function()
			connection.owns_clipboard = selections:owns_clipboard()
			return selections:is_owner()
		end)
	else
		connection:close()
	end
end
--: extends(Window, windows.Window)

return M
