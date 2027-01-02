-- Opens windows on an X server, using the protocol directly. Each window has its own connection, which its popups share.
-- docs/screens.md, "On X11", has the reasons.
local blur_rectangles = require("window.blur_rectangles")
--: local cards = require("linux.gpu_process")
local data_exchange = require("window.data_exchange")
--: local descriptors = require("linux.descriptors")
local desktop_states = require("x11.desktop_state")
local display_lists = require("draw.display_list")
local drag_sources = require("x11.drag_source")
--: local drop_targets = require("x11.drop_target")
local frame_buffer_pool = require("linux.frame_buffer_pool")
local frame_pixmaps = require("x11.frame_pixmaps")
local glyph_images = require("text.glyphs")
local input_method_clients = require("input.dbus_input_method")
local keyboards = require("input.keyboard")
--: local libc = require("c.libc")
local memory = require("bind.memory")
--: local monitor_information = require("x11.monitor_information")
local pinned_window_positions = require("x11.pinned_window_position")
local pointer_cursors = require("x11.pointer_cursor")
local pointer_devices = require("x11.pointer_devices")
local pointer_inputs = require("x11.pointer_input")
local popup_interface = require("window.popup")
local program_windows = require("x11.program_windows")
local region = require("draw.region")
local saved_positions = require("window.saved_position")
local selection_transfers = require("x11.selection_transfer")
--: local selections = require("x11.selections")
local server_connections = require("x11.server_connection")
local server_keymap = require("x11.server_keymap")
--: local shared_gpu_image_buffers = require("linux.shared_gpu_image_buffers")
local window_keyboards = require("input.window_keyboard")
local window_properties = require("x11.window_properties")
local window_roles = require("window.window_role")
local window_surfaces = require("x11.window_surface")
local windows = require("window.window")
local wire = require("x11.wire_format")
local x11_popups = require("x11.popup")
--: local pixel_row_blenders = require("draw.pixel_row_blender")

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min
local u16, u32, read_u8, read_u16, read_u32, read_i16 = wire.u16, wire.u32, wire.read_u8, wire.read_u16, wire.read_u32, wire.read_i16
local OPCODES, EVENT_TYPES = server_connections.OPCODES, pointer_devices.XI_EVENT_TYPES

--: local DataSource = data_exchange.DataSource
--: local Descriptor = libc.Descriptor
--: local DeviceRect = popup_interface.DeviceRect
--: local Keyboard = keyboards.Keyboard
--: local LogicalRect = display_lists.LogicalRect
--: local PinnedWindow = window_roles.PinnedWindow
--: local SelectionName = data_exchange.SelectionName
--: local WindowEvent = windows.WindowEvent
--: local WindowOptions = windows.WindowOptions
--: local WindowRole = window_roles.WindowRole
--: local X11ServerConnection = server_connections.X11ServerConnection
--: local X11SelectionTransfer = selection_transfers.X11SelectionTransfer

-- Return nil if the server can't show images on the graphics card.
--: CreateX11GpuImageBuffers = Function({ X11ServerConnection, frame_pixmaps.X11FramePixmaps, Function({ Descriptor }, { Optional(String) }),
--:   Function({ Descriptor }, {}) }, { Optional(shared_gpu_image_buffers.SharedGpuImageBuffers) })
--: CreateX11Selections = Function({ X11ServerConnection, X11SelectionTransfer, Function({ Function({}, {}) }, {}), Function({}, { Number }),
--:   Function({}, { Number }), Function({}, { Boolean }) }, { selections.X11Selections })
--: CreateX11DropTarget = Function({ X11ServerConnection, X11SelectionTransfer, Function({ Function({}, {}) }, {}),
--:   Function({}, { Optional(data_exchange.PressedModifiers) }), drop_targets.X11DragHandler }, { drop_targets.X11DropTarget })
-- The functions of the modules x11.selections, x11.drop_target and x11.dri3_image_buffers.
--: X11WindowConstructors = {
--:   create_x11_selections = CreateX11Selections, create_x11_drop_target = CreateX11DropTarget,
--:   create_x11_gpu_image_buffers = CreateX11GpuImageBuffers,
--: }
--: is_data_type(X11WindowConstructors)
-- What all windows of the program use.
-- x11_application_id: As in the name of the program's desktop file.
-- find_descriptor_path: Returns the path of the file that a descriptor belongs to, or nil.
-- read_x11_keymap(text): Returns nil and an error message if the keymap is invalid.
-- create_cursor_image_loader(theme_name, size_px): Returns a function that loads the image of a shape. theme_name: nil if the desktop doesn't
--   choose one.
--: X11WindowDependencies = {
--:   x11_program_windows = program_windows.X11ProgramWindows, x11_application_id = String, x11_process_id = Number,
--:   x11_host_name = String, x11_frame_pixel_memory = memory.Memory, read_window_clock_ms = Function({}, { Number }),
--:   log_x11_problem = Function({ String }, {}), find_descriptor_path = Function({ Descriptor }, { Optional(String) }),
--:   close_x11_descriptor = Function({ Descriptor }, {}), x11_glyph_images = glyph_images.GlyphImages,
--:   get_x11_window_gpu_process = Function({}, { cards.GpuProcess }),
--:   create_x11_frame_memory = Function({ Number }, { Optional(descriptors.SharedMemory), Optional(String) }),
--:   read_x11_keymap = Function({ String }, { Optional(Keyboard), Optional(String) }),
--:   create_cursor_image_loader = Function({ Optional(String), Number }, { pointer_cursors.LoadDeviceCursorImage }),
--:   create_x11_input_method = Function({ input_method_clients.InputMethodCallbacks }, { input_method_clients.InputMethodClient }),
--:   pixel_row_blender = pixel_row_blenders.PixelRowBlender,
--: }
--: extends(X11WindowDependencies, pixel_row_blenders.PixelRowBlenderHolder)
--: is_data_type(X11WindowDependencies)
--: X11EventQueue = { queued_window_events = List(WindowEvent), poll_callbacks = List(Function({}, {})) }
-- base_area: What the window is attached to, in device pixels of the root window. base_monitor_rect: The monitor when it was determined.
--: PinnedArea = { base_area = DeviceRect, base_monitor_rect = DeviceRect }
-- placed_area: nil for an ordinary window, or if the screen isn't connected.
--: PlacedSurface = { placed_surface = window_surfaces.X11Surface, placed_rect = DeviceRect, placed_area = Optional(PinnedArea) }
--: X11LogicalSize = { logical_width = Number, logical_height = Number }

-- How long after a move or a resize the position is saved.
local POSITION_CHECK_DELAY_MS = 400
-- The part of a screen that is assumed to be usable while the size of the window manager's frame is unknown.
local MAX_SCREEN_FRACTION = 0.9
local ESCAPE_KEYSYM = 0xff1b
local DESKTOP_NAME = "X11"
local POINTER_EVENT_NAMES = { "button_press", "button_release", "motion", "enter", "leave" } --: is(POINTER_EVENT_NAMES, List(String))
local KEY_EVENT_NAMES = { "key_press", "key_release" } --: is(KEY_EVENT_NAMES, List(String))
local PRESS_REPORTING_GRAB_RETRY_MS = 100
-- Core events.
local EXPOSE, UNMAP_NOTIFY, MAP_NOTIFY, REPARENT_NOTIFY, CONFIGURE_NOTIFY, PROPERTY_NOTIFY, CLIENT_MESSAGE = 12, 18, 19, 21, 22, 28, 33
local GENERIC_EVENT = 35
local CROSSING_MODE_GRAB, CROSSING_MODE_UNGRAB = 1, 2
-- Focus events that are about other windows: of a child, of the window under the pointer, and of no window.
local IGNORED_FOCUS_DETAILS = { [2] = true, [5] = true, [6] = true, [7] = true } --: is(IGNORED_FOCUS_DETAILS, Map(Number, Boolean))
local STRUCTURE_NOTIFY_MASK, CW_EVENT_MASK, CW_OVERRIDE_REDIRECT, INPUT_ONLY = 0x20000, 2048, 512, 2
local SYNC_INITIALIZE, SYNC_CREATE_COUNTER, SYNC_SET_COUNTER = 0, 2, 3
-- The directions of _NET_WM_MOVERESIZE.
local MOVE_DIRECTION = 8
local RESIZE_DIRECTIONS = { nw = 0, n = 1, ne = 2, e = 3, se = 4, s = 5, sw = 6, w = 7 } --: is(RESIZE_DIRECTIONS, Map(String, Number))
local REMOVE_STATE, ADD_STATE = 0, 1
local PINNED_WINDOW_TYPES = { ["behind all"] = "DESKTOP", ["behind windows"] = "DOCK", ["above windows"] = "DOCK", ["above all"] = "DOCK" }
--: is(PINNED_WINDOW_TYPES, Map(String, window_properties.X11WindowType))

-- Makes the tags and activation tokens of this program unique.
local last_window_number, last_token_number = 0, 0

local M = {}

-- window_rect: The content in device pixels of the root window.
-- parent_window_id, frame_window_id: The window manager's windows around the content, or the root window and the content itself.
-- position_correction_x, position_correction_y: How far the window will have moved once the server has processed the last request.
-- pinned_area: nil for an ordinary window, and while it waits for its screen.
-- size_before_pinning: nil if the window isn't pinned.
-- floating_size: The size when the window manager last let the window choose it.
-- window_workspace: nil if the window manager has none.
-- is_minimized, was_unmapped: The window manager or the program hides the window.
-- frame_extents: The sizes of the window manager's frame at the left, right, top and bottom; nil if unknown.
-- received_sync_value: From _NET_WM_SYNC_REQUEST, for the next ConfigureNotify event. sync_value_after_frame: To set after the next frame.
--   Each consists of the low and the high 32 bits.
-- grab_window_id: An invisible window that receives the events outside of this program while the input is grabbed.
-- is_pointer_grabbed_to_report_presses_outside_window: The pointer is held so that presses outside of the window arrive here, for
--   should_request_close_on_press_outside_window. next_press_reporting_grab_at_ms: When to try again after another program had the pointer.
-- is_server_focused: Whether the server gives the window the keyboard focus. has_keyboard_focus: As reported to the program.
-- has_initial_fixed_size: Whether the size limits that make the window float have to be removed after the first frame.
local X11Window = {}
X11Window.__index = X11Window

local function round(number)
	--: is(number, Number)
	--: returns(Number)
	return floor(number + 0.5)
end

-- Surface and role

-- Returns why a window can't have the role, or nil.
local function find_role_error(desktop_state, window_role)
	--: is(desktop_state, desktop_states.X11DesktopState); is(window_role, WindowRole)
	--: returns(Optional(String))
	if window_role.discriminator == "ordinary" then return nil end
	local keeps_space_free = window_role.reserved_space_mode.discriminator == "keeps free"
	if keeps_space_free then
		if not desktop_state.has_window_manager then return "without a window manager, other windows can't leave room" end
		if window_role.level == "above all" then return "on X11, a window above all others can't keep room free" end
	end
	return window_roles.find_validation_error(window_role)
end

-- Pinned windows that the window manager ignores are above fullscreen windows, too.
local function is_ignored_by_window_manager(desktop_state, window_role)
	--: is(desktop_state, desktop_states.X11DesktopState); is(window_role, WindowRole)
	--: returns(Boolean)
	return window_role.discriminator == "pinned" and (window_role.level == "above all" or not desktop_state.has_window_manager)
end

-- Returns where a pinned window belongs, or nil if its screen isn't connected.
local function find_pinned_area(desktop_state, pinned)
	--: is(desktop_state, desktop_states.X11DesktopState); is(pinned, PinnedWindow)
	--: returns(Optional(PinnedArea))
	local monitor = nil --: is(monitor, Optional(monitor_information.X11Monitor))
	if pinned.screen then monitor = desktop_state:find_monitor_by_name(pinned.screen) else monitor = desktop_state:find_active_monitor() end
	if not monitor then return nil end
	local ignores_reserved_space = pinned.reserved_space_mode.discriminator == "ignores"
	return { base_area = ignores_reserved_space and monitor.monitor_rect or desktop_state:compute_monitor_work_area(monitor),
		base_monitor_rect = monitor.monitor_rect }
end

-- Returns the rectangle where an ordinary window was in an earlier run, in device pixels, or nil.
local function find_saved_rect(desktop_state, placement, logical_width, logical_height)
	--: is(desktop_state, desktop_states.X11DesktopState); is(placement, Optional(saved_positions.WindowPlacement))
	--: is(logical_width, Number); is(logical_height, Number)
	--: returns(Optional(DeviceRect))
	if not placement then return nil end
	local screens, scale = desktop_state:list_monitor_geometries(), desktop_state.display_scale
	local sized_placement = saved_positions.with_size_if_missing(placement, logical_width, logical_height)
	local active_screen = screens[1]
	for _, screen in ipairs(screens) do if screen.is_active then active_screen = screen end end
	local screen = saved_positions.find_screen(sized_placement, screens) or active_screen
	if not screen then return nil end
	local box = saved_positions.compute_target_box(sized_placement, screens, screen)
	return { x = round(box.x * scale), y = round(box.y * scale), width = max(1, round(box.width * scale)),
		height = max(1, round(box.height * scale)) }
end

local function compute_centered_rect(area, width_px, height_px)
	--: is(area, DeviceRect); is(width_px, Number); is(height_px, Number)
	--: returns(DeviceRect)
	return { x = area.x + max(0, round((area.width - width_px) / 2)), y = area.y + max(0, round((area.height - height_px) / 2)),
		width = width_px, height = height_px }
end

-- Creates the X11 window for a role. It's shown with its first frame.
-- saved_rect: nil: The window manager chooses the position.
local function create_placed_surface(surface_resources, desktop_state, options, window_role, logical_width, logical_height, saved_rect)
	--: is(surface_resources, window_surfaces.SurfaceResources); is(desktop_state, desktop_states.X11DesktopState)
	--: is(options, WindowOptions); is(window_role, WindowRole)
	--: is(logical_width, Number); is(logical_height, Number); is(saved_rect, Optional(DeviceRect))
	--: returns(PlacedSurface)
	local scale = desktop_state.display_scale
	local rect = { x = 0, y = 0, width = max(1, round(logical_width * scale)), height = max(1, round(logical_height * scale)) }
	--: is(rect, DeviceRect)
	local pinned_area = nil --: is(pinned_area, Optional(PinnedArea))
	if window_role.discriminator == "pinned" then
		pinned_area = find_pinned_area(desktop_state, window_role)
		if pinned_area then
			rect = pinned_window_positions.compute_pinned_rect(window_role, pinned_area.base_area, window_role.width or logical_width,
				window_role.height or logical_height, scale)
		end
	else
		if saved_rect then
			rect = saved_rect
		elseif not desktop_state.has_window_manager then
			rect = compute_centered_rect(desktop_state:compute_monitor_work_area(desktop_state:find_active_monitor()), rect.width, rect.height)
		end
	end
	local surface = window_surfaces.create_window_surface(surface_resources, rect, scale, options.is_undecorated_and_transparent or false,
		is_ignored_by_window_manager(desktop_state, window_role))
	return { placed_surface = surface, placed_rect = rect, placed_area = pinned_area }
end

-- Shows the window in this surface from now on.
-- has_position: Whether the program determines the position, instead of the window manager.
function X11Window:use_surface(placed, has_position)
	--: is(placed, PlacedSurface); is(has_position, Boolean)
	--: returns()
	local connection, options, surface = self.connection, self.options, placed.placed_surface
	self.surface, self.window_rect, self.pinned_area = surface, placed.placed_rect, placed.placed_area
	self.is_waiting_for_screen = self.window_role.discriminator ~= "ordinary" and placed.placed_area == nil
	self.device_width, self.device_height, self.scale = surface.device_width, surface.device_height, surface.scale
	self.parent_window_id, self.frame_window_id = connection.root_window, surface.window_id
	self.is_maximized, self.is_size_determined_by_desktop, self.is_minimized, self.was_unmapped = false, false, false, false
	self.window_workspace, self.frame_extents = nil, nil
	self.is_initial_position_requested = has_position or self.window_role.discriminator ~= "ordinary"
	self:set_window_properties(self.is_initial_position_requested)
	self:watch_surface()
	self.input_devices:select_window_events(surface.window_id, options.should_report_touch_events or false)
	self.cursor:add_window(surface.window_id)
	self.drop_target:watch_window(surface.window_id)
end

-- Sets what the window manager has to know before the window is shown.
function X11Window:set_window_properties(has_position)
	--: is(has_position, Boolean)
	--: returns()
	local connection, window_id, window_role, options = self.connection, self.surface.window_id, self.window_role, self.options
	local window_tag = self.tag
	window_properties.set_title(connection, window_id, self.title)
	window_properties.set_program_identity(connection, window_id, self.window_dependencies.x11_application_id, self.window_dependencies.x11_process_id,
		self.window_dependencies.x11_host_name)
	window_properties.set_protocols(connection, window_id, self.sync_counter_id)
	if window_tag then connection:change_property(window_id, "_PDOG_WINDOW_TAG", "UTF8_STRING", 8, window_tag) end
	local is_pinned = window_role.discriminator == "pinned"
	if options.is_undecorated_and_transparent or is_pinned then window_properties.set_undecorated(connection, window_id) end
	self.has_initial_fixed_size = options.prefers_floating == true and not is_pinned
	self:send_size_hints(has_position)
	if window_role.discriminator == "ordinary" then
		window_properties.set_window_type(connection, window_id, "NORMAL")
		return window_properties.set_accepts_focus(connection, window_id, true)
	end
	window_properties.set_window_type(connection, window_id, PINNED_WINDOW_TYPES[window_role.level] or "DOCK")
	window_properties.set_accepts_focus(connection, window_id, window_role.keyboard_focus_mode ~= "never")
	local state_names = { "STICKY", "SKIP_TASKBAR", "SKIP_PAGER" } --: is(state_names, List(String))
	if window_role.level == "above all" then state_names[#state_names + 1] = "ABOVE" end
	-- "behind all" is the type DESKTOP. With the state BELOW, mutter 51.1 would place it on the level of "behind windows".
	if window_role.level == "behind windows" then state_names[#state_names + 1] = "BELOW" end
	window_properties.set_initial_states(connection, window_id, state_names)
	window_properties.set_initial_workspace(connection, window_id, desktop_states.ALL_WORKSPACES)
	self:send_reserved_space()
end

-- Some tiling window managers only let windows float that can't be resized, so those have a fixed size until they're shown.
function X11Window:send_size_hints(has_position)
	--: is(has_position, Boolean)
	--: returns()
	local options, surface, scale = self.options, self.surface, self.scale
	if self.window_role.discriminator ~= "ordinary" then
		return window_properties.set_size_hints(self.connection, surface.window_id, true, 1, 1, nil, nil, nil)
	end
	local width, height = surface.device_width, surface.device_height
	if self.has_initial_fixed_size then
		return window_properties.set_size_hints(self.connection, surface.window_id, has_position, width, height, nil, width, height)
	end
	window_properties.set_size_hints(self.connection, surface.window_id, has_position, max(1, ceil((options.min_width or 0) * scale)),
		max(1, ceil((options.min_height or 0) * scale)), self.has_aspect_ratio_lock and width / height or nil, nil, nil)
end

function X11Window:send_reserved_space()
	--: returns()
	local window_role, pinned_area = self.window_role, self.pinned_area
	if window_role.discriminator ~= "pinned" or not pinned_area then return end
	local screen_width, screen_height = 0, 0
	for _, monitor in ipairs(self.desktop_state.connected_monitors) do
		local rect = monitor.monitor_rect
		screen_width, screen_height = max(screen_width, rect.x + rect.width), max(screen_height, rect.y + rect.height)
	end
	window_properties.set_reserved_space(self.connection, self.surface.window_id, pinned_window_positions.compute_reserved_space(window_role,
		self.window_rect, pinned_area.base_area, screen_width, screen_height, self.scale))
end

function X11Window:watch_surface()
	--: returns()
	local surface = self.surface
	surface:set_event_handler(function(surface_event)
		self.device_width, self.device_height, self.scale = surface.device_width, surface.device_height, surface.scale
		if surface_event == "scale" then
			self:emit({ discriminator = "scale", scale = surface.scale })
		elseif surface_event == "frame" then
			self:emit({ discriminator = "frame" })
		elseif surface_event == "before_presenting" then
			self:apply_pinned_gaps()
		elseif surface_event == "after_presenting" then
			self:on_frame_presented()
		else
			local is_ordinary = self.window_role.discriminator == "ordinary"
			if is_ordinary and not self.is_size_determined_by_desktop then
				local floating_size = { logical_width = surface.logical_width, logical_height = surface.logical_height }
				--: is(floating_size, X11LogicalSize)
				self.floating_size = floating_size
			end
			self.window_rect = { x = self.window_rect.x, y = self.window_rect.y, width = surface.device_width, height = surface.device_height }
			self:emit({ discriminator = "resize", device_width = surface.device_width, device_height = surface.device_height })
		end
	end)
end

function X11Window:on_frame_presented()
	--: returns()
	local sync_value, surface = self.sync_value_after_frame, self.surface
	if sync_value and surface.presented_device_width == surface.device_width and surface.presented_device_height == surface.device_height then
		self:set_sync_counter(sync_value)
	end
end

-- Creates a new X11 window for another role. There are no further events for the old one.
function X11Window:replace_surface(logical_width, logical_height)
	--: is(logical_width, Number); is(logical_height, Number)
	--: returns()
	self.popups:close_all(true)
	self.popups:set_window_visible(false)
	self:cancel_drag()
	self.pointer_input:cancel()
	self.is_server_focused = false
	self:update_keyboard_focus()
	self:destroy_surface()
	self:use_surface(create_placed_surface(self.surface_resources, self.desktop_state, self.options, self.window_role, logical_width,
		logical_height, nil), false)
	self:update_decorations()
	self:emit({ discriminator = "resize", device_width = self.device_width, device_height = self.device_height })
end

function X11Window:destroy_surface()
	--: returns()
	self.cursor:remove_window(self.surface.window_id)
	self.surface:close()
end

function X11Window:find_role_error(window_role)
	--: is(window_role, WindowRole)
	--: returns(Optional(String))
	return find_role_error(self.desktop_state, window_role)
end

function X11Window:set_window_role(window_role)
	--: is(window_role, WindowRole)
	--: returns(Boolean, Optional(String))
	local role_error = self.connection.disconnect_reason or self:find_role_error(window_role)
	if role_error then return false, role_error end
	local old_role, surface = self.window_role, self.surface
	if old_role.discriminator == "ordinary" and window_role.discriminator == "ordinary" then return true, nil end
	local size = self.size_before_pinning
	if not size then
		local current_size = { logical_width = surface.logical_width, logical_height = surface.logical_height } --: is(current_size, X11LogicalSize)
		size = current_size
	end
	self.window_role = window_role
	if window_role.discriminator == "ordinary" then
		self.size_before_pinning = nil
	else
		self.size_before_pinning = size
		-- Window managers only read the level when a window is shown.
		if old_role.discriminator == "pinned" and old_role.level == window_role.level and old_role.screen == window_role.screen
			and old_role.keyboard_focus_mode == window_role.keyboard_focus_mode and self.pinned_area then
			if old_role.reserved_space_mode.discriminator ~= window_role.reserved_space_mode.discriminator then
				self.pinned_area = find_pinned_area(self.desktop_state, window_role)
			end
			self:place_pinned_window()
			return true, nil
		end
	end
	self:replace_surface(size.logical_width, size.logical_height)
	return true, nil
end

-- Moves and resizes a pinned window to where it belongs.
function X11Window:place_pinned_window()
	--: returns()
	local window_role, pinned_area, size = self.window_role, self.pinned_area, self.size_before_pinning
	if window_role.discriminator ~= "pinned" or not pinned_area then return end
	local surface = self.surface
	local rect = pinned_window_positions.compute_pinned_rect(window_role, pinned_area.base_area,
		window_role.width or size and size.logical_width or surface.logical_width,
		window_role.height or size and size.logical_height or surface.logical_height, self.scale)
	self.window_rect = rect
	self:send_reserved_space()
	if is_ignored_by_window_manager(self.desktop_state, window_role) or not surface.is_mapped then return surface:move_and_resize(rect) end
	window_properties.request_window_rect(self.connection, surface.window_id, rect)
end

-- Call this when the monitors or their work areas have changed.
function X11Window:update_pinned_area()
	--: returns()
	local window_role, old_area = self.window_role, self.pinned_area
	if window_role.discriminator ~= "pinned" then return end
	local new_area = find_pinned_area(self.desktop_state, window_role)
	if new_area == nil and old_area == nil then return end
	if not new_area or not old_area then return self:replace_surface(self.surface.logical_width, self.surface.logical_height) end
	local old_monitor, new_monitor = old_area.base_monitor_rect, new_area.base_monitor_rect
	local keeps_space_free = window_role.reserved_space_mode.discriminator == "keeps free"
	local ignores_reserved_space = window_role.reserved_space_mode.discriminator == "ignores"
	if keeps_space_free then
		-- The work area excludes the room that the window itself keeps free. So the distances to the edges of the monitor stay the same.
		if old_monitor.x == new_monitor.x and old_monitor.y == new_monitor.y and old_monitor.width == new_monitor.width
			and old_monitor.height == new_monitor.height then
			return
		end
		local area = old_area.base_area
		new_area.base_area = { x = area.x - old_monitor.x + new_monitor.x, y = area.y - old_monitor.y + new_monitor.y,
			width = max(1, area.width - old_monitor.width + new_monitor.width),
			height = max(1, area.height - old_monitor.height + new_monitor.height) }
	elseif not window_role.screen and (old_monitor.x ~= new_monitor.x or old_monitor.y ~= new_monitor.y) then
		-- The pointer is on another monitor now, but the window stays where it is as long as its monitor exists.
		for _, monitor in ipairs(self.desktop_state.connected_monitors) do
			local rect = monitor.monitor_rect
			if rect.x == old_monitor.x and rect.y == old_monitor.y then
				local same_monitor_area = { base_monitor_rect = rect,
					base_area = ignores_reserved_space and rect or self.desktop_state:compute_monitor_work_area(monitor) }
				--: is(same_monitor_area, PinnedArea)
				new_area = same_monitor_area
			end
		end
	end
	self.pinned_area = new_area
	self:place_pinned_window()
end

function X11Window:set_pinned_gaps(left, top)
	--: is(left, Number); is(top, Number)
	--: returns()
	local gaps = { left = left, top = top } --: is(gaps, windows.PinnedWindowOrigin)
	self.next_pinned_gaps = gaps
end

-- Call this before a frame is presented, so that the gaps change together with it.
function X11Window:apply_pinned_gaps()
	--: returns()
	local next_gaps, old_role = self.next_pinned_gaps, self.window_role
	self.next_pinned_gaps = nil
	if not next_gaps or old_role.discriminator ~= "pinned" then return end
	local old_gaps = old_role.gaps
	if old_gaps and old_gaps.left == next_gaps.left and old_gaps.top == next_gaps.top then return end
	local new_role = { discriminator = "pinned", level = old_role.level, edges = old_role.edges, gaps = { top = next_gaps.top,
		right = old_gaps and old_gaps.right or 0, bottom = old_gaps and old_gaps.bottom or 0, left = next_gaps.left }, width = old_role.width,
		height = old_role.height, reserved_space_mode = old_role.reserved_space_mode, screen = old_role.screen,
		keyboard_focus_mode = old_role.keyboard_focus_mode }
	--: is(new_role, PinnedWindow)
	self.window_role = new_role
	self:place_pinned_window()
end

-- Returns the gaps that the window had when an event was sent, or nil if it has none.
-- x, y: The window's position at that time.
function X11Window:find_pinned_origin(x, y)
	--: is(x, Number); is(y, Number)
	--: returns(Optional(windows.PinnedWindowOrigin))
	local window_role, rect = self.window_role, self.window_rect
	local gaps = window_role.discriminator == "pinned" and window_role.gaps or nil
	if not gaps then return nil end
	return { left = gaps.left + (x - rect.x) / self.scale, top = gaps.top + (y - rect.y) / self.scale }
end

-- Changes of the desktop

function X11Window:update_decorations()
	--: returns()
	local is_ordinary = self.window_role.discriminator == "ordinary"
	local uses_client_side_decorations = is_ordinary
		and (self.options.is_undecorated_and_transparent == true or not self.desktop_state.has_window_manager)
	if uses_client_side_decorations == self.uses_client_side_decorations then return end
	self.uses_client_side_decorations = uses_client_side_decorations
	self:emit_decoration_change()
end

function X11Window:emit_decoration_change()
	--: returns()
	self:emit({ discriminator = "decoration", uses_client_side_decorations = self.uses_client_side_decorations })
end

function X11Window:handle_desktop_change(change)
	--: is(change, desktop_states.DesktopStateChange)
	--: returns()
	local surface, desktop_state, is_pinned = self.surface, self.desktop_state, self.window_role.discriminator == "pinned"
	if change == "scale" then
		local logical_width, logical_height = surface.logical_width, surface.logical_height
		surface:set_scale(desktop_state.display_scale)
		self.popups:set_scale(desktop_state.display_scale)
		self.cursor:set_image_loader(self.window_dependencies.create_cursor_image_loader(desktop_state.cursor_theme_name, desktop_state.cursor_size_px))
		if is_pinned then self:place_pinned_window() else self:resize(logical_width, logical_height) end
	elseif change == "monitors" then
		self:update_pinned_area()
	elseif change == "workspace" then
		self:update_visibility()
	elseif change == "window_manager" then
		self:update_decorations()
		if is_pinned then self:replace_surface(surface.logical_width, surface.logical_height) end
	else
		self:update_blur_support()
		-- Whether the graphics card draws a window with transparent parts depends on this.
		if self.options.is_undecorated_and_transparent then self:replace_surface(surface.logical_width, surface.logical_height) end
	end
	self.are_popups_outdated = true
end

function X11Window:update_visibility()
	--: returns()
	local workspace, current_workspace = self.window_workspace, self.desktop_state.current_workspace
	local is_on_current_workspace = not workspace or not current_workspace or workspace == desktop_states.ALL_WORKSPACES
		or workspace == current_workspace
	self.surface:set_hidden(self.was_unmapped or self.is_minimized)
	self.popups:set_window_visible(self.surface.is_mapped and not self.is_minimized and is_on_current_workspace)
end

function X11Window:find_unmanaged_window_id()
	--: returns(Optional(Number))
	if not self.surface.is_mapped or not is_ignored_by_window_manager(self.desktop_state, self.window_role) then return nil end
	return self.surface.window_id
end

function X11Window:find_pinned_level()
	--: returns(Optional(window_roles.PinnedLevel))
	local window_role = self.window_role
	if window_role.discriminator == "ordinary" then return nil end
	return window_role.level
end

function X11Window:list_window_ids_from_bottom()
	--: returns(List(Number))
	local window_ids = { self.surface.window_id } --: is(window_ids, List(Number))
	for _, popup in ipairs(self.popups.open_popups) do window_ids[#window_ids + 1] = popup.surface.window_id end
	return window_ids
end

function X11Window:restack_pinned_windows_if_unmanaged()
	--: returns()
	if self.desktop_state.has_window_manager then return end
	program_windows.restack_pinned_windows(self.window_dependencies.x11_program_windows, self.connection)
end

-- Hides the window without closing it, or shows it again where it was.
function X11Window:set_hidden_by_program(is_hidden, takes_focus)
	--: is(is_hidden, Boolean); is(takes_focus, Boolean)
	--: returns()
	local connection, surface = self.connection, self.surface
	if is_hidden == self.is_hidden_by_program or not surface.last_display_list then return end
	self.is_hidden_by_program, self.takes_focus_when_mapped = is_hidden, takes_focus and not is_hidden
	if is_hidden then
		self.popups:close_all(true)
		return window_properties.withdraw_window(connection, surface.window_id)
	end
	-- The window manager has forgotten the window.
	local is_ordinary = self.window_role.discriminator == "ordinary"
	if is_ordinary then
		self:send_size_hints(true)
		window_properties.set_initial_states(connection, surface.window_id, self.is_maximized and { "MAXIMIZED_VERT", "MAXIMIZED_HORZ" } or {})
		if self.window_workspace then window_properties.set_initial_workspace(connection, surface.window_id, self.window_workspace) end
	end
	window_properties.request_window_rect(connection, surface.window_id, self.window_rect)
	surface:set_shown(true)
end

-- Size and position

function X11Window:get_available_size()
	--: returns(Optional(Number), Optional(Number))
	local desktop_state, scale, extents = self.desktop_state, self.desktop_state.display_scale, self.frame_extents
	local monitor = self.surface.is_mapped and desktop_state:find_monitor_of_rect(self.window_rect) or desktop_state:find_active_monitor()
	local work_area = desktop_state:compute_monitor_work_area(monitor)
	if extents then
		return floor((work_area.width - (extents[1] or 0) - (extents[2] or 0)) / scale),
			floor((work_area.height - (extents[3] or 0) - (extents[4] or 0)) / scale)
	end
	local fraction = self.uses_client_side_decorations and 1 or MAX_SCREEN_FRACTION
	return floor(work_area.width * fraction / scale), floor(work_area.height * fraction / scale)
end

-- Returns the work areas of the monitors that the window lies on, at least one, relative to the window in device pixels.
function X11Window:list_work_areas()
	--: returns(List(DeviceRect))
	local desktop_state, window_rect, work_areas = self.desktop_state, self.window_rect, {} --: is(work_areas, List(DeviceRect))
	local own_monitor = desktop_state:find_monitor_of_rect(window_rect)
	for _, monitor in ipairs(desktop_state.connected_monitors) do
		local rect = monitor.monitor_rect
		if monitor == own_monitor or rect.x < window_rect.x + window_rect.width and window_rect.x < rect.x + rect.width
			and rect.y < window_rect.y + window_rect.height and window_rect.y < rect.y + rect.height then
			-- Popups of pinned windows may cover panels.
			local area = self.window_role.discriminator == "pinned" and rect or desktop_state:compute_monitor_work_area(monitor)
			work_areas[#work_areas + 1] = { x = area.x - window_rect.x, y = area.y - window_rect.y, width = area.width, height = area.height }
		end
	end
	return work_areas
end

function X11Window:get_available_popup_size(can_span_monitors)
	--: is(can_span_monitors, Boolean)
	--: returns(Optional(Number), Optional(Number))
	local width, height = self:get_available_size()
	local work_areas, left, right = self:list_work_areas(), math.huge, -math.huge
	if not can_span_monitors or #work_areas < 2 then return width, height end
	for _, area in ipairs(work_areas) do left, right = min(left, area.x), max(right, area.x + area.width) end
	return floor((right - left) / self.scale), height
end

function X11Window:get_unconstrained_size()
	--: returns(Number, Number)
	return self.floating_size.logical_width, self.floating_size.logical_height
end

function X11Window:resize(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(Boolean)
	local surface = self.surface
	local is_pinned = self.window_role.discriminator == "pinned"
	if is_pinned then
		-- The window also gets this size when it becomes an ordinary one again.
		local size_before_pinning = { logical_width = width, logical_height = height } --: is(size_before_pinning, X11LogicalSize)
		self.size_before_pinning = size_before_pinning
		self:place_pinned_window()
		return false
	end
	if self.is_size_determined_by_desktop then return false end
	if not surface.is_map_requested then
		local width_px, height_px, desktop_state = surface:round_to_device_size(width), surface:round_to_device_size(height), self.desktop_state
		if desktop_state.has_window_manager or self.is_initial_position_requested then
			window_properties.request_window_size(self.connection, surface.window_id, width_px, height_px)
		else
			self.window_rect = compute_centered_rect(desktop_state:compute_monitor_work_area(desktop_state:find_active_monitor()), width_px, height_px)
			window_properties.request_window_rect(self.connection, surface.window_id, self.window_rect)
		end
		surface:set_device_size(width_px, height_px)
		if self.has_initial_fixed_size then self:send_size_hints(self.is_initial_position_requested) end
		return true
	end
	-- A "resize" event follows.
	self:move_and_resize(function(work_area)
		return { x = min(0, max(work_area.x, work_area.x + work_area.width - width)),
			y = min(0, max(work_area.y, work_area.y + work_area.height - height)), width = width, height = height }
	end, function() end)
	return false
end

function X11Window:move_and_resize(compute_rect, on_unsupported)
	--: is(compute_rect, windows.WindowRectCallback); is(on_unsupported, Function({}, {}))
	--: returns()
	if self.window_role.discriminator ~= "ordinary" or self.is_size_determined_by_desktop then return on_unsupported() end
	local scale, window_rect, desktop_state = self.scale, self.window_rect, self.desktop_state
	local work_area = desktop_state:compute_monitor_work_area(desktop_state:find_monitor_of_rect(window_rect))
	local extents = self.frame_extents or {}
	local left, top = extents[1] or 0, extents[3] or 0
	local rect = compute_rect({ x = (work_area.x + left - window_rect.x) / scale, y = (work_area.y + top - window_rect.y) / scale,
		width = (work_area.width - left - (extents[2] or 0)) / scale, height = (work_area.height - top - (extents[4] or 0)) / scale })
	if not rect then return end
	local floating_size = { logical_width = rect.width, logical_height = rect.height } --: is(floating_size, X11LogicalSize)
	self.floating_size = floating_size
	local offset_x, offset_y = round(rect.x * scale), round(rect.y * scale)
	if offset_x ~= 0 or offset_y ~= 0 then
		self:emit({ discriminator = "window_origin_moved", window_origin_offset_x_px = rect.x, window_origin_offset_y_px = rect.y })
		self.position_correction_x, self.position_correction_y = self.position_correction_x + offset_x, self.position_correction_y + offset_y
	end
	window_properties.request_window_rect(self.connection, self.surface.window_id, { x = window_rect.x + offset_x, y = window_rect.y + offset_y,
		width = self.surface:round_to_device_size(rect.width), height = self.surface:round_to_device_size(rect.height) })
end

function X11Window:set_maximized(is_maximized)
	--: is(is_maximized, Boolean)
	--: returns()
	local connection, window_id = self.connection, self.surface.window_id
	if not self.desktop_state:supports_hint("_NET_WM_STATE_MAXIMIZED_VERT") or self.window_role.discriminator ~= "ordinary" then return end
	if not self.surface.is_map_requested then
		return window_properties.set_initial_states(connection, window_id, is_maximized and { "MAXIMIZED_VERT", "MAXIMIZED_HORZ" } or {})
	end
	window_properties.send_to_window_manager(connection, window_id, "_NET_WM_STATE", { is_maximized and ADD_STATE or REMOVE_STATE,
		connection:get_atom("_NET_WM_STATE_MAXIMIZED_VERT"), connection:get_atom("_NET_WM_STATE_MAXIMIZED_HORZ"),
		window_properties.SOURCE_APPLICATION })
end

function X11Window:toggle_maximized()
	--: returns()
	self:set_maximized(not self.is_maximized)
end

-- Lets the window manager move or resize the window with the pointer whose button is pressed. Returns false if it can't.
function X11Window:start_window_manager_grab(direction)
	--: is(direction, Number)
	--: returns(Boolean)
	local press = self.pointer_input:get_held_press()
	local button = press and press.pressed_button
	if not press or not button or not self.desktop_state:supports_hint("_NET_WM_MOVERESIZE") then return false end
	self.input_devices:ungrab_device(press.press_device_id)
	self.pointer_input:forget_press()
	window_properties.send_to_window_manager(self.connection, self.surface.window_id, "_NET_WM_MOVERESIZE", { floor(press.pressed_root_x),
		floor(press.pressed_root_y), direction, button, window_properties.SOURCE_APPLICATION })
	return true
end

-- Moves or resizes the window with the pointer or finger until that is released.
-- compute_rect(offset_x, offset_y): Receives how far the pointer was moved, and returns the window's new rectangle, all in device pixels.
function X11Window:follow_press(compute_rect)
	--: is(compute_rect, Function({ Number, Number }, { DeviceRect }))
	--: returns()
	local press = self.pointer_input:get_held_press()
	if not press then return end
	local follower = { takes_over_events = false, follow_position = function(root_x, root_y)
		if self.is_size_determined_by_desktop then return end
		window_properties.request_window_rect(self.connection, self.surface.window_id,
			compute_rect(root_x - press.pressed_root_x, root_y - press.pressed_root_y))
	end, finish_following = function() end }
	--: is(follower, pointer_inputs.PressFollower)
	self.pointer_input:set_press_follower(follower)
end

function X11Window:begin_move()
	--: returns(Boolean)
	if self.window_role.discriminator ~= "ordinary" then return false end
	if self:start_window_manager_grab(MOVE_DIRECTION) then return true end
	local start_rect = self.window_rect
	self:follow_press(function(offset_x, offset_y)
		return { x = round(start_rect.x + offset_x), y = round(start_rect.y + offset_y), width = start_rect.width, height = start_rect.height }
	end)
	return false
end

-- Returns the new size when an edge is moved by an offset in device pixels.
function X11Window:compute_resized_size(start_rect, edge, offset_x, offset_y, aspect_ratio)
	--: is(start_rect, DeviceRect); is(edge, windows.ResizeEdge); is(offset_x, Number); is(offset_y, Number); is(aspect_ratio, Optional(Number))
	--: returns(Number, Number)
	local options, scale = self.options, self.scale
	local width, height = start_rect.width / scale, start_rect.height / scale
	if edge:find("e") then width = width + offset_x / scale elseif edge:find("w") then width = width - offset_x / scale end
	if edge:find("s") then height = height + offset_y / scale elseif edge:find("n") then height = height - offset_y / scale end
	width, height = max(options.min_width or 1, width), max(options.min_height or 1, height)
	if aspect_ratio and (edge == "n" or edge == "s") then
		width = height * aspect_ratio
	elseif aspect_ratio and (edge == "e" or edge == "w") then
		height = width / aspect_ratio
	elseif options.constrain_size then
		width, height = options.constrain_size(width, height)
	end
	return self.surface:round_to_device_size(width), self.surface:round_to_device_size(height)
end

function X11Window:begin_resize(edge, aspect_ratio)
	--: is(edge, windows.ResizeEdge); is(aspect_ratio, Optional(Number))
	--: returns()
	if self.window_role.discriminator ~= "ordinary" then return end
	-- The window manager doesn't know which sizes the program allows.
	local is_constrained = (aspect_ratio ~= nil or self.options.constrain_size ~= nil) and not self.is_size_determined_by_desktop
	if not is_constrained and self:start_window_manager_grab(RESIZE_DIRECTIONS[edge] or error("a window has no edge " .. tostring(edge))) then
		return
	end
	local start_rect = self.window_rect
	self:follow_press(function(offset_x, offset_y)
		local width, height = self:compute_resized_size(start_rect, edge, offset_x, offset_y, aspect_ratio)
		return { x = edge:find("w") and start_rect.x + start_rect.width - width or start_rect.x,
			y = edge:find("n") and start_rect.y + start_rect.height - height or start_rect.y, width = width, height = height }
	end)
end

function X11Window:set_aspect_ratio_lock(is_locked)
	--: is(is_locked, Boolean)
	--: returns()
	if self.has_aspect_ratio_lock == is_locked or not self.surface.is_mapped then return end
	self.has_aspect_ratio_lock = is_locked
	self:send_size_hints(true)
end

-- Saved position

-- Returns nil if the window manager determines the position.
function X11Window:read_placement()
	--: returns(Optional(saved_positions.WindowPlacement))
	local desktop_state, rect, scale, workspace = self.desktop_state, self.window_rect, self.scale, self.window_workspace
	if self.window_role.discriminator ~= "ordinary" or self.is_size_determined_by_desktop or not self.surface.is_mapped or self.is_minimized then
		return nil
	end
	local screens, own_monitor = desktop_state:list_monitor_geometries(), desktop_state:find_monitor_of_rect(rect)
	for _, screen in ipairs(screens) do
		if screen.name == own_monitor.connector_name then
			local is_sticky = workspace == desktop_states.ALL_WORKSPACES
			return saved_positions.placement_from_box({ x = floor(rect.x / scale), y = floor(rect.y / scale), width = round(rect.width / scale),
				height = round(rect.height / scale) }, screens, screen, { desktop_name = DESKTOP_NAME,
				workspace = workspace and not is_sticky and ("%d"):format(workspace) or nil, is_floating = true, is_sticky = is_sticky })
		end
	end
	return nil
end

function X11Window:schedule_position_check()
	--: returns()
	if self.options.session then self.next_position_check_at_ms = self.window_dependencies.read_window_clock_ms() + POSITION_CHECK_DELAY_MS end
end

function X11Window:report_placement_change()
	--: returns()
	local session = self.options.session
	self.next_position_check_at_ms = nil
	local placement = session and self:read_placement()
	if not session or not placement or saved_positions.is_same_placement(placement, self.last_placement) then return end
	self.last_placement = placement
	session.on_placement_changed(placement)
end

function X11Window:discard_saved_position()
	--: returns()
end

-- Requests to the window manager

function X11Window:set_title(title)
	--: is(title, String)
	--: returns()
	self.title = title
	window_properties.set_title(self.connection, self.surface.window_id, title)
end

-- No window manager offers this.
function X11Window:set_borderless(_)
	--: returns()
end

function X11Window:show_window_menu(x, y)
	--: is(x, Number); is(y, Number)
	--: returns()
	local press = self.pointer_input:get_held_press()
	if not press or not self.desktop_state:supports_hint("_GTK_SHOW_WINDOW_MENU") then return end
	self.input_devices:ungrab_device(press.press_device_id)
	self.pointer_input:forget_press()
	window_properties.send_to_window_manager(self.connection, self.surface.window_id, "_GTK_SHOW_WINDOW_MENU", { press.press_device_id,
		floor(self.window_rect.x + x), floor(self.window_rect.y + y) })
end

-- source_indication: SOURCE_APPLICATION or SOURCE_USER of window_properties.
function X11Window:activate(source_indication, event_time)
	--: is(source_indication, Number); is(event_time, Number)
	--: returns()
	local connection, window_id = self.connection, self.surface.window_id
	if self.desktop_state:supports_hint("_NET_ACTIVE_WINDOW") then
		return window_properties.send_to_window_manager(connection, window_id, "_NET_ACTIVE_WINDOW", { source_indication, event_time, 0 })
	end
	window_properties.restack_window(connection, window_id, nil)
	window_properties.focus_window(connection, window_id, event_time)
	self.popups:restack()
	self:restack_pinned_windows_if_unmanaged()
end

function X11Window:switch_to_window()
	--: returns()
	-- A window that "Hide all windows" withdrew is mapped again, and takes the keyboard once it is (handle_mapped).
	if self.is_hidden_by_program then return self:set_hidden_by_program(false, true) end
	self:activate(window_properties.SOURCE_USER, self.last_server_time)
end

-- The token is a startup id (https://specifications.freedesktop.org/startup-notification-spec/latest/), which contains the time.
function X11Window:create_activation_token()
	--: returns(Optional(String))
	last_token_number = last_token_number + 1
	return ("%s-%d-%d_TIME%d"):format(self.window_dependencies.x11_application_id, self.window_dependencies.x11_process_id, last_token_number, self.last_input_time)
end

function X11Window:request_activation(token)
	--: is(token, String)
	--: returns()
	self:activate(window_properties.SOURCE_APPLICATION, tonumber(token:match("_TIME(%d+)$") or "") or self.last_input_time)
end

-- Blur (the property of KWin and of other compositing managers that follow it)

function X11Window:update_blur_support()
	--: returns()
	local can_blur = self.desktop_state.has_compositing_manager
		and self.connection:wait_for_property(self.connection.root_window, "_KDE_NET_WM_BLUR_BEHIND_REGION") ~= nil
	if can_blur == self.can_blur then return end
	self.can_blur = can_blur
	self:emit_decoration_change()
end

-- Returns whether this changed anything. The effect applies immediately.
-- popup_x, popup_y: nil: It's the window itself. Otherwise the popup's position in it, because the window draws the effect there itself.
function X11Window:set_blurred_areas(surface, rounded_rects, popup_x, popup_y)
	--: is(surface, window_surfaces.X11Surface); is(rounded_rects, List(popup_interface.RoundedRect)); is(popup_x, Optional(Number))
	--: is(popup_y, Optional(Number))
	--: returns(Boolean)
	if not self.can_blur then return false end
	local values, scale = {}, surface.scale --: is(values, List(String))
	local device_rects = {} --: is(device_rects, List(popup_interface.RoundedRect))
	for index, rect in ipairs(rounded_rects) do
		device_rects[index] = { x = rect.x * scale, y = rect.y * scale, width = rect.width * scale, height = rect.height * scale,
			corner_radius_px = rect.corner_radius_px * scale }
	end
	local function add(x, y, width, height)
		--: is(x, Number); is(y, Number); is(width, Number); is(height, Number)
		--: returns()
		if width > 0 and height > 0 then values[#values + 1] = u32(x) .. u32(y) .. u32(width) .. u32(height) end
	end
	blur_rectangles.visit_covering_rects(device_rects, function(x, y, width, height)
		if not popup_x or not popup_y then return add(x, y, width, height) end
		-- Without what is over the window: above it, below it, and beside it.
		local window_left, window_top = -popup_x, -popup_y
		local window_right, window_bottom = window_left + self.device_width, window_top + self.device_height
		local right, bottom = x + width, y + height
		local middle_top, middle_bottom = max(y, min(bottom, window_top)), max(y, min(bottom, window_bottom))
		add(x, y, width, middle_top - y)
		add(x, middle_bottom, width, bottom - middle_bottom)
		add(x, middle_top, min(right, window_left) - x, middle_bottom - middle_top)
		local outer_left = max(x, window_right)
		add(outer_left, middle_top, right - outer_left, middle_bottom - middle_top)
	end)
	local encoded_areas = table.concat(values)
	local sent_areas = self.sent_blur_areas[surface.window_id] or ""
	if encoded_areas == sent_areas then return false end
	self.sent_blur_areas[surface.window_id] = encoded_areas
	if encoded_areas == "" then
		self.connection:delete_property(surface.window_id, "_KDE_NET_WM_BLUR_BEHIND_REGION")
	else
		self.connection:change_property(surface.window_id, "_KDE_NET_WM_BLUR_BEHIND_REGION", "CARDINAL", 32, encoded_areas)
	end
	return true
end

function X11Window:set_background_blur(rounded_rects)
	--: is(rounded_rects, List(popup_interface.RoundedRect))
	--: returns(Boolean)
	return self:set_blurred_areas(self.surface, rounded_rects, nil, nil)
end

-- Input

function X11Window:set_input_region(rects)
	--: is(rects, List(LogicalRect))
	--: returns()
	local scale, device_rects = self.scale, {} --: is(device_rects, List(region.PixelBounds))
	for index, rect in ipairs(rects) do
		device_rects[index] = { round(rect.x * scale), round(rect.y * scale), round((rect.x + rect.width) * scale),
			round((rect.y + rect.height) * scale) }
	end
	self.surface:set_input_shape(device_rects)
end

function X11Window:reset_input_region()
	--: returns()
	self.surface:set_input_shape(nil)
end

function X11Window:set_cursor_shape(shape)
	--: is(shape, windows.MouseCursorShape)
	--: returns()
	self.cursor:set_shape(shape)
end

function X11Window:hide_cursor()
	--: returns()
	self.cursor:hide()
end

function X11Window:get_pressed_modifiers()
	--: returns(data_exchange.PressedModifiers)
	if self.has_keyboard_focus then return self.window_keyboard:get_pressed_modifiers() end
	return { is_shift_pressed = false, is_ctrl_pressed = false, is_alt_pressed = false, is_super_pressed = false }
end

-- Returns the surface of the window or of one of its popups, and the popup.
function X11Window:find_pointer_target(window_id)
	--: is(window_id, Number)
	--: returns(Optional(pointer_inputs.X11PointerTarget))
	if window_id == self.surface.window_id then return { target_surface = self.surface, target_popup = nil } end
	local popup = self.popups:find_by_window_id(window_id)
	return popup and { target_surface = popup.surface, target_popup = popup } or nil
end

-- Takes the pointer and the keyboard from all programs, for menus and dragging.
-- is_own_window_preferred: The windows of this connection still receive their own events.
function X11Window:grab_input(is_own_window_preferred, on_grabbed)
	--: is(is_own_window_preferred, Boolean); is(on_grabbed, Function({ Boolean }, {}))
	--: returns()
	local input_devices, grab_window_id = self.input_devices, self.grab_window_id
	self.is_input_grabbed = true
	input_devices:grab_device(grab_window_id, input_devices.master_pointer_id, POINTER_EVENT_NAMES, is_own_window_preferred, function(is_grabbed)
		if not is_grabbed then self:release_input() end
		on_grabbed(is_grabbed)
	end)
	input_devices:grab_device(grab_window_id, input_devices.master_keyboard_id, KEY_EVENT_NAMES, is_own_window_preferred, function(is_grabbed)
		self.is_keyboard_grabbed = is_grabbed and self.is_input_grabbed
		self:update_keyboard_focus()
	end)
end

function X11Window:release_input()
	--: returns()
	if not self.is_input_grabbed then return end
	self.is_input_grabbed, self.is_keyboard_grabbed = false, false
	self.input_devices:ungrab_device(self.input_devices.master_pointer_id)
	self.input_devices:ungrab_device(self.input_devices.master_keyboard_id)
	self:update_keyboard_focus()
	self:grab_keyboard_if_exclusive()
	self:grab_pointer_to_report_presses_outside_window()
end

-- Holds the pointer while the window is shown, as menus do, if presses outside of the window are to be reported. The program's own
-- windows still get their events, and nothing else gets the press.
function X11Window:grab_pointer_to_report_presses_outside_window()
	--: returns()
	local input_devices = self.input_devices
	self.next_press_reporting_grab_at_ms = nil
	if not self.options.should_request_close_on_press_outside_window or not self.surface.is_mapped or self.is_input_grabbed then return end
	self.is_pointer_grabbed_to_report_presses_outside_window = true
	input_devices:grab_device(self.grab_window_id, input_devices.master_pointer_id, POINTER_EVENT_NAMES, true, function(is_grabbed)
		if is_grabbed then return end
		self.is_pointer_grabbed_to_report_presses_outside_window = false
		-- A window manager or another program has it, such as while it moves a window.
		self.next_press_reporting_grab_at_ms = self.window_dependencies.read_window_clock_ms() + PRESS_REPORTING_GRAB_RETRY_MS
	end)
end

function X11Window:stop_reporting_presses_outside_window()
	--: returns()
	self.next_press_reporting_grab_at_ms = nil
	if not self.is_pointer_grabbed_to_report_presses_outside_window then return end
	self.is_pointer_grabbed_to_report_presses_outside_window = false
	-- A menu's or drag's grab of the pointer has replaced this one.
	if not self.is_input_grabbed then self.input_devices:ungrab_device(self.input_devices.master_pointer_id) end
end

function X11Window:handle_press_outside_program()
	--: returns()
	self.popups:close_grabbing_popups()
	if self.options.should_request_close_on_press_outside_window then self:emit({ discriminator = "close" }) end
end

-- Gives a pinned window the keyboard as long as it exists, if its role says so.
function X11Window:grab_keyboard_if_exclusive()
	--: returns()
	local window_role, input_devices = self.window_role, self.input_devices
	if window_role.discriminator ~= "pinned" or window_role.keyboard_focus_mode ~= "all" or not self.surface.is_mapped
		or self.is_input_grabbed then
		return
	end
	input_devices:grab_device(self.surface.window_id, input_devices.master_keyboard_id, KEY_EVENT_NAMES, false, function(is_grabbed)
		self.is_keyboard_grabbed = is_grabbed
		self:update_keyboard_focus()
	end)
end

function X11Window:update_keyboard_focus()
	--: returns()
	local has_keyboard_focus = self.is_server_focused or self.is_keyboard_grabbed
	if has_keyboard_focus == self.has_keyboard_focus then return end
	self.has_keyboard_focus = has_keyboard_focus
	self.window_keyboard:set_window_focused(has_keyboard_focus)
	if has_keyboard_focus then self.selections:request_all_types() end
	self:emit({ discriminator = "focus", is_window_focused = has_keyboard_focus })
	self.popups:restack()
end

function X11Window:handle_focus_event(event, is_focused)
	--: is(event, String); is(is_focused, Boolean)
	--: returns()
	local mode = read_u8(event, 18)
	if read_u32(event, 24) ~= self.surface.window_id or IGNORED_FOCUS_DETAILS[read_u8(event, 19)] then return end
	if mode == CROSSING_MODE_GRAB or mode == CROSSING_MODE_UNGRAB then
		-- Another program has taken the keyboard for a shortcut, so releases aren't reported. The window keeps the focus.
		if not is_focused and not self.is_keyboard_grabbed then self.window_keyboard:release_pressed_keys(read_u32(event, 12)) end
		return
	end
	self.is_server_focused = is_focused
	self:update_keyboard_focus()
end

function X11Window:handle_key_event(event, is_pressed)
	--: is(event, String); is(is_pressed, Boolean)
	--: returns()
	local window_keyboard, keycode, time_ms = self.window_keyboard, read_u32(event, 16), read_u32(event, 12)
	local is_repeat = bit.band(read_u32(event, 56), pointer_devices.KEY_REPEAT_FLAG) ~= 0
	if is_pressed and not is_repeat then self:set_last_input_time(time_ms) end
	local modifier_state = { depressed_modifier_mask = read_u32(event, 60), latched_modifiers_mask = read_u32(event, 64),
		locked_modifiers_mask = read_u32(event, 68), keyboard_layout_index = read_u8(event, 79) }
	--: is(modifier_state, window_keyboards.KeyboardModifierState)
	window_keyboard:set_modifier_state(modifier_state)
	if self.drag_source then
		local keyboard = window_keyboard.keyboard
		if is_pressed and keyboard and keyboard:get_keysym(keycode) == ESCAPE_KEYSYM then self:cancel_drag() end
		return
	end
	window_keyboard:process_key(keycode, self.has_evdev_keycodes and keycode - 8 or nil, time_ms, is_pressed, is_repeat)
end

function X11Window:load_keymap()
	--: returns()
	local connection, window_dependencies = self.connection, self.window_dependencies
	self.is_keymap_outdated = false
	local rules = connection:wait_for_property(connection.root_window, "_XKB_RULES_NAMES")
	-- Only then are keycodes those of the kernel plus 8.
	self.has_evdev_keycodes = rules ~= nil and rules.property_bytes:match("^%Z*") == "evdev"
	local keymap_text = server_keymap.read_keymap_text(connection)
	if not keymap_text then return window_dependencies.log_x11_problem("cannot read the X server's keymap") end
	local keyboard, keymap_error = window_dependencies.read_x11_keymap(keymap_text)
	if not keyboard then return window_dependencies.log_x11_problem("cannot read the X server's keymap: " .. tostring(keymap_error)) end
	self.window_keyboard:set_keyboard(keyboard)
	self.window_keyboard:set_modifier_state(server_keymap.read_modifier_state(connection))
end

function X11Window:set_last_input_time(server_time)
	--: is(server_time, Number)
	--: returns()
	self.last_input_time = server_time
	-- Window managers compare this with the time of a request for the focus.
	self.connection:change_property(self.surface.window_id, "_NET_WM_USER_TIME", "CARDINAL", 32, u32(server_time))
end

function X11Window:before_press_event(press)
	--: is(press, pointer_inputs.LastPress)
	--: returns()
	self:set_last_input_time(press.server_press_time)
	local window_role = self.window_role
	local takes_focus = window_role.discriminator == "pinned" and window_role.keyboard_focus_mode == "when clicked"
		or window_role.discriminator == "ordinary" and not self.desktop_state.has_window_manager
	if takes_focus and not self.is_server_focused and not press.pressed_target.target_popup then
		if window_role.discriminator == "ordinary" then return self:activate(window_properties.SOURCE_APPLICATION, press.server_press_time) end
		window_properties.focus_window(self.connection, self.surface.window_id, press.server_press_time)
	end
end

-- Input methods on X11 expect the position of the caret in device pixels of the root window.
function X11Window:set_focused_text_field(text_field)
	--: is(text_field, Optional(windows.FocusedTextField))
	--: returns()
	self.focused_text_field = text_field
	if not text_field then return self.window_keyboard:set_focused_text_field(nil, 0, 0) end
	local caret_rect, x, y = text_field.caret_rect, self.window_rect.x, self.window_rect.y
	local popup = text_field.popup and self.popups:find_open_popup(text_field.popup)
	if popup then
		local popup_x, popup_y = popup:get_position()
		x, y = x + popup_x, y + popup_y
	end
	local text_input_state = { text = text_field.text, cursor_byte = text_field.cursor_byte,
		anchor_byte = text_field.anchor_byte, is_multiline = text_field.is_multiline, purpose = text_field.purpose, scale = 1,
		caret_rect = { x = x + caret_rect.x, y = y + caret_rect.y, width = caret_rect.width, height = caret_rect.height } }
	--: is(text_input_state, input_method_clients.ScaledTextInputState)
	self.window_keyboard:set_focused_text_field(text_input_state, 0, 0)
end

-- Data exchange

function X11Window:read_clipboard_text(selection_name, callback)
	--: is(selection_name, SelectionName); is(callback, Function({ Optional(String) }, {}))
	--: returns()
	self.selections:read_text(selection_name, callback)
end

function X11Window:set_data_source(selection_name, data_source)
	--: is(selection_name, SelectionName); is(data_source, DataSource)
	--: returns()
	self.selections:set_data_source(selection_name, data_source)
end

function X11Window:clear_selection(selection_name)
	--: is(selection_name, SelectionName)
	--: returns()
	self.selections:set_data_source(selection_name, nil)
end

function X11Window:get_data_offer(selection_name)
	--: is(selection_name, SelectionName)
	--: returns(Optional(data_exchange.DataOffer))
	return self.selections:get_data_offer(selection_name)
end

-- Shows the dragged image at the pointer.
function X11Window:open_drag_icon(icon, root_x, root_y)
	--: is(icon, windows.DragIcon); is(root_x, Number); is(root_y, Number)
	--: returns()
	local icon_surface = window_surfaces.create_window_surface(self.surface_resources, { x = floor(root_x), y = floor(root_y),
		width = max(1, round(icon.width * self.scale)), height = max(1, round(icon.height * self.scale)) }, self.scale, true, true)
	window_properties.set_window_type(self.connection, icon_surface.window_id, "DND")
	-- Otherwise, it would be the window that the pointer is on.
	icon_surface:set_input_shape({})
	icon_surface:present_frame(icon.display_list, {})
	self.drag_icon_surface = icon_surface
end

function X11Window:close_drag_icon()
	--: returns()
	if self.drag_icon_surface then self.drag_icon_surface:close() end
	self.drag_icon_surface = nil
end

function X11Window:cancel_drag()
	--: returns()
	local drag_source = self.drag_source
	if drag_source then drag_source:cancel() end
end

function X11Window:start_drag(data_source, icon, _)
	--: is(data_source, DataSource); is(icon, Optional(windows.DragIcon)); is(_, Optional(popup_interface.Popup))
	--: returns(Boolean)
	local press = self.pointer_input:get_held_press()
	if not press or self.drag_source then return false end
	local allows_move = data_source.allows_move == true and self:get_pressed_modifiers().is_shift_pressed
	local drag_source = drag_sources.start_drag(self.connection, self.transfer, data_source, press.server_press_time, allows_move,
		self.window_dependencies.read_window_clock_ms, function(is_accepted) self.cursor:set_drag_shape(is_accepted and "copy" or "no_drop") end, function(end_reason)
			self.drag_source = nil
			self.pointer_input:forget_press()
			self.cursor:set_drag_shape(nil)
			self:release_input()
			self:close_drag_icon()
			local on_offer_ended = data_source.on_offer_ended
			if on_offer_ended then on_offer_ended(end_reason) end
		end)
	self.drag_source = drag_source
	if icon then self:open_drag_icon(icon, press.pressed_root_x, press.pressed_root_y) end
	self.cursor:set_drag_shape("no_drop")
	-- The events of a finger arrive here without a grab.
	if press.pressed_button then
		self:grab_input(false, function(is_grabbed)
			if not is_grabbed and self.drag_source == drag_source then drag_source:cancel() end
		end)
	end
	local follower = { takes_over_events = true, follow_position = function(root_x, root_y, server_time)
		drag_source:move_to(root_x, root_y, server_time)
		local icon_surface = self.drag_icon_surface
		if icon_surface then
			window_properties.request_window_rect(self.connection, icon_surface.window_id, { x = floor(root_x), y = floor(root_y),
				width = icon_surface.device_width, height = icon_surface.device_height })
		end
	end, finish_following = function()
		self:release_input()
		self:close_drag_icon()
		self.cursor:set_drag_shape(nil)
		drag_source:release()
	end }
	--: is(follower, pointer_inputs.PressFollower)
	self.pointer_input:set_press_follower(follower)
	return true
end

-- Popups

function X11Window:open_popup(placement)
	--: is(placement, popup_interface.PopupPlacement)
	--: returns(Optional(popup_interface.Popup), Optional(String))
	return self.popups:open(nil, placement)
end

function X11Window:list_visible_popups()
	--: returns(List(windows.VisiblePopup))
	local visible_popups, scale = {}, self.scale --: is(visible_popups, List(windows.VisiblePopup))
	for _, popup in ipairs(self.popups.open_popups) do
		local surface, margin = popup.surface, popup.margin
		local width, height, display_list = surface.presented_device_width, surface.presented_device_height, surface.last_display_list
		if width and height and display_list then
			local x, y = popup:get_position()
			visible_popups[#visible_popups + 1] = { has_grab = popup.has_grab, display_list = display_list, x = x / scale, y = y / scale,
				box = { x = (x + margin.left) / scale, y = (y + margin.top) / scale, width = (width - margin.left - margin.right) / scale,
					height = (height - margin.top - margin.bottom) / scale } }
		end
	end
	return visible_popups
end

-- Events of the server

function X11Window:emit(window_event)
	--: is(window_event, WindowEvent)
	--: returns()
	self.event_queue.queued_window_events[#self.event_queue.queued_window_events + 1] = window_event
end

function X11Window:set_sync_counter(sync_value)
	--: is(sync_value, List(Number))
	--: returns()
	self.sync_value_after_frame = nil
	self.connection:send_request(self.connection:get_extension_opcode("SYNC"), SYNC_SET_COUNTER, u32(self.sync_counter_id or 0)
		.. u32(sync_value[2] or 0) .. u32(sync_value[1] or 0))
end

-- Call this when the position is known.
function X11Window:set_window_position(x, y)
	--: is(x, Number); is(y, Number)
	--: returns()
	local rect = self.window_rect
	if rect.x == x and rect.y == y then return end
	self.window_rect = { x = x, y = y, width = rect.width, height = rect.height }
	self.are_popups_outdated = true
	self:schedule_position_check()
	if self.focused_text_field then self:set_focused_text_field(self.focused_text_field) end
end

-- Reads the position in the root window, because events contain the one in the window manager's frame.
function X11Window:request_window_position()
	--: returns()
	local connection, surface = self.connection, self.surface
	connection:request_reply(OPCODES.translate_coordinates, 0, u32(surface.window_id) .. u32(connection.root_window) .. u16(0) .. u16(0),
		function(reply)
			if reply and surface == self.surface then self:set_window_position(read_i16(reply, 12), read_i16(reply, 14)) end
		end)
end

function X11Window:handle_configure(event)
	--: is(event, String)
	--: returns()
	local width, height, surface = read_u16(event, 20), read_u16(event, 22), self.surface
	local is_resized = width ~= surface.device_width or height ~= surface.device_height
	self.position_correction_x, self.position_correction_y = 0, 0
	-- Events that the window manager sends contain the position in the root window.
	if read_u8(event, 0) >= 128 or self.parent_window_id == self.connection.root_window then
		self:set_window_position(read_i16(event, 16), read_i16(event, 18))
	else
		self:request_window_position()
	end
	local sync_value = self.received_sync_value
	self.received_sync_value = nil
	if sync_value then
		self.sync_value_after_frame = sync_value
		if not is_resized then self:set_sync_counter(sync_value) end
	end
	if not is_resized then return end
	surface:set_device_size(width, height)
	self.are_popups_outdated = true
	self:schedule_position_check()
end

-- Finds the outermost window of the window manager's frame, and watches its changes.
function X11Window:find_frame_window(window_id)
	--: is(window_id, Number)
	--: returns()
	local connection, surface = self.connection, self.surface
	if window_id == connection.root_window then return end
	connection:request_reply(OPCODES.query_tree, 0, u32(window_id), function(reply)
		if not reply or surface ~= self.surface then return end
		local parent_id = read_u32(reply, 12)
		if parent_id ~= connection.root_window then return self:find_frame_window(parent_id) end
		self.frame_window_id = window_id
		if window_id ~= surface.window_id then
			connection:send_fallible_request(OPCODES.change_window_attributes, 0, u32(window_id) .. u32(CW_EVENT_MASK)
				.. u32(STRUCTURE_NOTIFY_MASK))
		end
		self.popups:restack()
	end)
end

function X11Window:handle_mapped()
	--: returns()
	local surface, session, window_role = self.surface, self.options.session, self.window_role
	local is_first = not self.has_been_shown
	self.was_unmapped = false
	surface:handle_mapped()
	self:update_visibility()
	self:request_window_position()
	self:find_frame_window(surface.window_id)
	self:restack_pinned_windows_if_unmanaged()
	if self.has_initial_fixed_size then
		self.has_initial_fixed_size = false
		self:send_size_hints(true)
	end
	self:grab_pointer_to_report_presses_outside_window()
	local is_ordinary = window_role.discriminator == "ordinary"
	if is_ordinary and not self.desktop_state.has_window_manager then
		window_properties.focus_window(self.connection, surface.window_id, 0)
	end
	self:grab_keyboard_if_exclusive()
	if self.takes_focus_when_mapped then
		self.takes_focus_when_mapped = false
		self:switch_to_window()
	end
	if not is_first then return end
	self.has_been_shown = true
	local placement = self.restored_placement
	if session and placement then
		local workspace, current_workspace = tonumber(placement.workspace or ""), self.desktop_state.current_workspace
		local is_elsewhere = workspace ~= nil and current_workspace ~= nil and workspace ~= current_workspace
		session.on_placement_restored(is_elsewhere and placement.workspace or nil)
	end
	self:schedule_position_check()
end

function X11Window:read_window_states()
	--: returns()
	local connection, surface = self.connection, self.surface
	connection:request_property(surface.window_id, connection:get_atom("_NET_WM_STATE"), false, function(property_value)
		if surface ~= self.surface then return end
		local states = {} --: is(states, Map(Number, Boolean))
		for _, state_atom in ipairs(server_connections.list_property_numbers(property_value)) do states[state_atom] = true end
		local function has_state(state_name)
			--: is(state_name, String)
			--: returns(Boolean)
			return states[connection:get_atom("_NET_WM_STATE_" .. state_name)] == true
		end
		local is_wide, is_high = has_state("MAXIMIZED_HORZ"), has_state("MAXIMIZED_VERT")
		local is_size_determined_by_desktop = is_wide or is_high or has_state("FULLSCREEN")
		-- A withdrawn window has no states. Those from before count when it's shown again.
		if not self.is_hidden_by_program then self.is_maximized = is_wide and is_high end
		self.is_minimized = has_state("HIDDEN")
		if is_size_determined_by_desktop ~= self.is_size_determined_by_desktop and not self.is_hidden_by_program then
			self.is_size_determined_by_desktop = is_size_determined_by_desktop
			self:emit_decoration_change()
		end
		self:update_visibility()
	end)
end

function X11Window:handle_property_change(property_atom)
	--: is(property_atom, Number)
	--: returns()
	local connection, surface = self.connection, self.surface
	if property_atom == connection:get_atom("_NET_WM_STATE") then return self:read_window_states() end
	local is_workspace = property_atom == connection:get_atom("_NET_WM_DESKTOP")
	if not is_workspace and property_atom ~= connection:get_atom("_NET_FRAME_EXTENTS") then return end
	connection:request_property(surface.window_id, property_atom, false, function(property_value)
		if surface ~= self.surface then return end
		local numbers = server_connections.list_property_numbers(property_value)
		if not is_workspace then
			self.frame_extents = #numbers == 4 and numbers or nil
			return
		end
		if self.is_hidden_by_program then return end
		self.window_workspace = numbers[1]
		self:update_visibility()
		self:schedule_position_check()
	end)
end

function X11Window:handle_client_message(event)
	--: is(event, String)
	--: returns()
	local connection = self.connection
	if self.drop_target:handle_drag_message(event) or self.drag_source and self.drag_source:handle_drag_answer(event) then return end
	if read_u32(event, 8) ~= connection:get_atom("WM_PROTOCOLS") or read_u32(event, 4) ~= self.surface.window_id then return end
	local protocol_atom = read_u32(event, 12)
	if protocol_atom == connection:get_atom("WM_DELETE_WINDOW") then
		self:emit({ discriminator = "close" })
	elseif protocol_atom == connection:get_atom("_NET_WM_SYNC_REQUEST") then
		self.received_sync_value = { read_u32(event, 20), read_u32(event, 24) }
	elseif protocol_atom == connection:get_atom("_NET_WM_PING") then
		window_properties.send_to_window_manager(connection, connection.root_window, "WM_PROTOCOLS", { protocol_atom, read_u32(event, 16),
			read_u32(event, 20), read_u32(event, 24), read_u32(event, 28) })
	end
end

function X11Window:handle_input_extension_event(event)
	--: is(event, String)
	--: returns()
	local event_type = read_u16(event, 8)
	self.last_server_time = read_u32(event, 12)
	if event_type == EVENT_TYPES.key_press or event_type == EVENT_TYPES.key_release then
		self:handle_key_event(event, event_type == EVENT_TYPES.key_press)
	elseif event_type == EVENT_TYPES.focus_in or event_type == EVENT_TYPES.focus_out then
		self:handle_focus_event(event, event_type == EVENT_TYPES.focus_in)
	else
		self.pointer_input:handle_device_event(event, event_type)
	end
end

-- Handles an event that the window manager or the server sends about one of the windows.
function X11Window:handle_structure_event(event, event_type)
	--: is(event, String); is(event_type, Number)
	--: returns()
	local window_id, surface = read_u32(event, event_type == EXPOSE and 4 or 8), self.surface
	local popup = self.popups:find_by_window_id(window_id)
	local affected_surface = window_id == surface.window_id and surface or popup and popup.surface
	local icon_surface = self.drag_icon_surface
	if icon_surface and icon_surface.window_id == window_id then affected_surface = icon_surface end
	if event_type == EXPOSE then
		if affected_surface then
			affected_surface:add_exposed_rect(read_u16(event, 8), read_u16(event, 10), read_u16(event, 12), read_u16(event, 14))
		end
	elseif window_id ~= surface.window_id then
		if event_type == MAP_NOTIFY and affected_surface then affected_surface:handle_mapped() end
		if event_type == UNMAP_NOTIFY and affected_surface then affected_surface:handle_unmapped() end
		if event_type == CONFIGURE_NOTIFY and window_id == self.frame_window_id then self.popups:restack() end
	elseif event_type == MAP_NOTIFY then
		self:handle_mapped()
	elseif event_type == UNMAP_NOTIFY then
		self.was_unmapped = true
		surface:handle_unmapped()
		self:stop_reporting_presses_outside_window()
		self:update_visibility()
	elseif event_type == CONFIGURE_NOTIFY then
		self:handle_configure(event)
		if self.frame_window_id == window_id then self.popups:restack() end
	elseif event_type == REPARENT_NOTIFY then
		self.parent_window_id, self.frame_window_id = read_u32(event, 12), surface.window_id
		self:request_window_position()
		self:find_frame_window(surface.window_id)
	end
end

function X11Window:handle_server_event(event)
	--: is(event, String)
	--: returns()
	local event_type, connection = read_u8(event, 0) % 128, self.connection
	if event_type == GENERIC_EVENT then
		if self.surface_resources.window_frame_pixmaps:handle_present_event(event) then return end
		if read_u8(event, 1) == connection:get_extension_opcode("XInputExtension") then self:handle_input_extension_event(event) end
		return
	end
	if event_type == PROPERTY_NOTIFY then self.last_server_time = read_u32(event, 12) end
	if self.transfer:handle_transfer_event(event) or self.selections:handle_owner_change(event)
		or self.desktop_state:handle_desktop_event(event) then
		return
	end
	local keyboard_change, modifier_state = server_keymap.read_keyboard_event(connection, event)
	if keyboard_change == "keymap" then
		self.is_keymap_outdated = true
	elseif modifier_state then
		self.window_keyboard:set_modifier_state(modifier_state)
		self.drop_target:on_modifiers_changed()
	elseif event_type == CLIENT_MESSAGE then
		self:handle_client_message(event)
	elseif event_type == PROPERTY_NOTIFY then
		if read_u32(event, 4) == self.surface.window_id then self:handle_property_change(read_u32(event, 8)) end
	elseif event_type == EXPOSE or event_type >= UNMAP_NOTIFY and event_type <= CONFIGURE_NOTIFY then
		self:handle_structure_event(event, event_type)
	end
end

-- Does what several events together require only once. Call this after events were handled.
function X11Window:finish_event_handling()
	--: returns()
	self.desktop_state:update_monitors()
	if self.is_keymap_outdated then self:load_keymap() end
	if self.are_popups_outdated then
		self.are_popups_outdated = false
		self.popups:update_positions()
	end
end

-- Frames, events and closing

function X11Window:can_draw_frame()
	--: returns(Boolean)
	return not self.is_waiting_for_screen and self.surface:can_draw_frame()
end

function X11Window:present_frame(display_list, changed_rects)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(region.PixelBounds))
	--: returns()
	if not self.is_waiting_for_screen then self.surface:present_frame(display_list, changed_rects) end
end

function X11Window:get_next_poll_deadline_ms()
	--: returns(Optional(Number))
	local deadline_ms = self.next_position_check_at_ms
	local function include(other_deadline_ms)
		--: is(other_deadline_ms, Optional(Number))
		--: returns()
		if other_deadline_ms then deadline_ms = min(deadline_ms or other_deadline_ms, other_deadline_ms) end
	end
	include(self.next_press_reporting_grab_at_ms)
	include(self.window_keyboard:get_next_deadline_ms())
	include(self.transfer:get_next_deadline_ms())
	include(self.drag_source and self.drag_source:get_next_deadline_ms())
	return deadline_ms
end

function X11Window:run_timers()
	--: returns()
	local now_ms, position_check_at_ms = self.window_dependencies.read_window_clock_ms(), self.next_position_check_at_ms
	self.window_keyboard:deliver_overdue_keys(now_ms)
	self.transfer:run_timers(now_ms)
	if self.drag_source then self.drag_source:run_timers(now_ms) end
	if position_check_at_ms and now_ms >= position_check_at_ms then self:report_placement_change() end
	local press_reporting_grab_at_ms = self.next_press_reporting_grab_at_ms
	if press_reporting_grab_at_ms and now_ms >= press_reporting_grab_at_ms then self:grab_pointer_to_report_presses_outside_window() end
end

function X11Window:list_surfaces()
	--: returns(List(window_surfaces.X11Surface))
	local surfaces = { self.surface } --: is(surfaces, List(window_surfaces.X11Surface))
	for _, popup in ipairs(self.popups.open_popups) do surfaces[#surfaces + 1] = popup.surface end
	if self.drag_icon_surface then surfaces[#surfaces + 1] = self.drag_icon_surface end
	return surfaces
end

-- Returns whether a surface had something to do.
function X11Window:run_deferred_work()
	--: returns(Boolean)
	local has_deferred_work = false
	for _, surface in ipairs(self:list_surfaces()) do
		if surface:has_deferred_work() then
			has_deferred_work = true
			surface:run_deferred_work(self.window_dependencies.read_window_clock_ms)
		end
	end
	return has_deferred_work
end

function X11Window:has_deferred_work()
	--: returns(Boolean)
	for _, surface in ipairs(self:list_surfaces()) do if surface:has_deferred_work() then return true end end
	return false
end

function X11Window:poll(timeout_ms)
	--: is(timeout_ms, Number)
	--: returns(List(WindowEvent))
	local connection, now_ms, event_queue = self.connection, self.window_dependencies.read_window_clock_ms, self.event_queue
	local poll_deadline_ms = timeout_ms >= 0 and now_ms() + timeout_ms or nil
	self.drop_target:answer_last_position()
	self:run_timers()
	while #event_queue.queued_window_events == 0 and #event_queue.poll_callbacks == 0 and not connection.disconnect_reason do
		local wake_at_ms, has_deferred_work = self:get_next_poll_deadline_ms(), self:has_deferred_work()
		if has_deferred_work then wake_at_ms = now_ms() end
		if poll_deadline_ms and (not wake_at_ms or poll_deadline_ms < wake_at_ms) then wake_at_ms = poll_deadline_ms end
		local _, were_others_served = connection:dispatch_events(wake_at_ms and max(0, ceil(wake_at_ms - now_ms())) or -1)
		self:finish_event_handling()
		self:run_timers()
		if has_deferred_work and not were_others_served then self:run_deferred_work() end
		if were_others_served or poll_deadline_ms and now_ms() >= poll_deadline_ms then break end
	end
	while not connection.disconnect_reason and connection:dispatch_events(0) do end
	self:finish_event_handling()
	if connection.disconnect_reason then
		self.disconnect_reason = connection.disconnect_reason
		self:emit({ discriminator = "close" })
	end
	local callbacks = event_queue.poll_callbacks
	event_queue.poll_callbacks = {}
	for _, callback in ipairs(callbacks) do callback() end
	local events = event_queue.queued_window_events
	event_queue.queued_window_events = {}
	return events
end

function X11Window:close()
	--: returns()
	local connection, transfer, selections = self.connection, self.transfer, self.selections
	self:cancel_drag()
	-- The connection, and so the grab, can outlive the window.
	self:stop_reporting_presses_outside_window()
	self.window_keyboard:close()
	self.popups:close_all(false)
	local open_windows = self.window_dependencies.x11_program_windows.open_windows
	for index = #open_windows, 1, -1 do if open_windows[index] == self then table.remove(open_windows, index) end end
	local gpu_image_buffers = self.surface_resources.gpu_image_buffers
	self:destroy_surface()
	if gpu_image_buffers then gpu_image_buffers.stop_image_sharing() end
	-- Offered data belongs to the connection, so that has to stay open until another program replaces the data.
	if connection.disconnect_reason or not transfer:is_providing() then
		transfer:close()
		return connection:close()
	end
	connection:set_event_handler(function(event) transfer:handle_transfer_event(event) end)
	connection.owns_clipboard = selections:owns_clipboard()
	connection:keep_open_while(function()
		connection.owns_clipboard = selections:owns_clipboard()
		local is_providing = transfer:is_providing()
		if not is_providing then transfer:close() end
		return is_providing
	end)
end
--: extends(X11Window, windows.Window)
--: extends(X11Window, program_windows.OpenX11Window)

-- Opening

-- Returns the id of a counter that tells the window manager when a frame was drawn, or nil if the server has none.
local function create_sync_counter(connection)
	--: is(connection, X11ServerConnection)
	--: returns(Optional(Number))
	local opcode = connection:get_extension_opcode("SYNC")
	if opcode == 0 or not connection:wait_for_reply(opcode, SYNC_INITIALIZE, string.char(3, 1, 0, 0)) then return nil end
	local counter_id = connection:allocate_resource_id()
	connection:send_request(opcode, SYNC_CREATE_COUNTER, u32(counter_id) .. u32(0) .. u32(0))
	return counter_id
end

local function create_grab_window(connection)
	--: is(connection, X11ServerConnection)
	--: returns(Number)
	local grab_window_id = connection:allocate_resource_id()
	connection:send_request(OPCODES.create_window, 0, u32(grab_window_id) .. u32(connection.root_window) .. u16(-1) .. u16(-1) .. u16(1)
		.. u16(1) .. u16(0) .. u16(INPUT_ONLY) .. u32(0) .. u32(CW_OVERRIDE_REDIRECT) .. u32(1))
	-- Only a window that is mapped can have a grab.
	connection:send_request(OPCODES.map_window, 0, u32(grab_window_id))
	return grab_window_id
end

-- Raises an error if the server lacks a required extension.
local function create_window(constructors, connection, window_dependencies, options, window_role)
	--: is(constructors, X11WindowConstructors); is(connection, X11ServerConnection); is(window_dependencies, X11WindowDependencies)
	--: is(options, WindowOptions); is(window_role, WindowRole)
	--: returns(X11Window)
	local created_window = nil --: is(created_window, Optional(X11Window))
	connection:load_atoms(window_properties.ATOM_NAMES)
	local window_frame_pixmaps, pixmap_error = frame_pixmaps.create_frame_pixmaps(connection)
	if not window_frame_pixmaps then error(pixmap_error or "the X server can't show frames", 0) end
	local input_devices, device_error = pointer_devices.create_pointer_devices(connection)
	if not input_devices then error(device_error or "the X server provides no input devices", 0) end
	if not server_keymap.subscribe_to_keyboard_changes(connection) then error("the X server lacks the extension XKEYBOARD", 0) end
	local event_queue = { queued_window_events = {}, poll_callbacks = {} } --: is(event_queue, X11EventQueue)
	-- No event is handled before the window exists.
	local function get_window()
		--: returns(X11Window)
		return created_window or error("the window doesn't exist yet")
	end
	local function emit(event)
		--: is(event, WindowEvent)
		--: returns()
		event_queue.queued_window_events[#event_queue.queued_window_events + 1] = event
	end
	local function call_during_poll(callback)
		--: is(callback, Function({}, {}))
		--: returns()
		event_queue.poll_callbacks[#event_queue.poll_callbacks + 1] = callback
	end
	local desktop_state = desktop_states.create_desktop_state(connection, function(change) get_window():handle_desktop_change(change) end)
	local role_error = find_role_error(desktop_state, window_role)
	if role_error then error(role_error, 0) end
	local transfer = selection_transfers.create_selection_transfer(connection, window_dependencies.x11_program_windows.transfers_by_window, window_dependencies.read_window_clock_ms)
	local window_selections = constructors.create_x11_selections(connection, transfer, call_during_poll, window_dependencies.read_window_clock_ms,
		function() return get_window().last_server_time end, function() return get_window().has_keyboard_focus end)
	local window_keyboard = window_keyboards.create_window_keyboard({ emit_window_event = emit,
		create_input_method_client = window_dependencies.create_x11_input_method })
	local cursor = pointer_cursors.create_pointer_cursor(connection,
		window_dependencies.create_cursor_image_loader(desktop_state.cursor_theme_name, desktop_state.cursor_size_px))
	local surface_resources = { server_connection = connection, window_frame_pixmaps = window_frame_pixmaps,
		create_frame_renderer = frame_buffer_pool.create_frame_renderer, frame_pixel_memory = window_dependencies.x11_frame_pixel_memory,
		create_frame_memory = window_dependencies.create_x11_frame_memory, glyph_image_cache = window_dependencies.x11_glyph_images,
		window_gpu_process = window_dependencies.get_x11_window_gpu_process(),
		gpu_image_buffers = constructors.create_x11_gpu_image_buffers(connection, window_frame_pixmaps, window_dependencies.find_descriptor_path,
			window_dependencies.close_x11_descriptor),
		is_transparency_available = function() return desktop_state.has_compositing_manager end,
		pixel_row_blender = window_dependencies.pixel_row_blender }
	--: is(surface_resources, window_surfaces.SurfaceResources)
	local drop_target = constructors.create_x11_drop_target(connection, transfer, call_during_poll,
		function() return window_keyboard:get_pressed_modifiers() end, function(drag_phase, data_offer, window_id, root_x, root_y)
			local window = get_window()
			local target = window:find_pointer_target(window_id)
			if not target then return end
			local x, y = root_x - window.window_rect.x, root_y - window.window_rect.y
			if target.target_popup then
				local popup_x, popup_y = target.target_popup:get_position()
				x, y = x - popup_x, y - popup_y
			end
			emit({ discriminator = "drag", drag_phase = drag_phase, data_offer = data_offer, x = x, y = y, popup = target.target_popup })
		end)
	local popups = x11_popups.create_popups({ surface_resources = surface_resources, get_window_rect = function() return get_window().window_rect end,
		get_window_scale = function() return get_window().scale end, list_work_areas = function() return get_window():list_work_areas() end,
		get_frame_window = function() return get_window().frame_window_id end, call_during_poll = call_during_poll,
		on_popup_surface_created = function(surface)
			input_devices:select_window_events(surface.window_id, options.should_report_touch_events or false)
			cursor:add_window(surface.window_id)
			drop_target:watch_window(surface.window_id)
		end, before_popup_surface_closes = function(surface)
			cursor:remove_window(surface.window_id)
			get_window().sent_blur_areas[surface.window_id] = nil
		end, grab_input = function(on_grabbed) get_window():grab_input(true, on_grabbed) end,
		release_input = function() get_window():release_input() end, set_blurred_areas = function(surface, rounded_rects, popup_x, popup_y)
			return get_window():set_blurred_areas(surface, rounded_rects, popup_x, popup_y)
		end }, function(popup_event, popup)
			if popup_event == "resize" then
				emit({ discriminator = "resize", device_width = popup.device_width, device_height = popup.device_height, popup = popup })
			elseif popup_event == "scale" then
				emit({ discriminator = "scale", scale = popup.scale, popup = popup })
			elseif popup_event == "popup_closed" then
				emit({ discriminator = "popup_closed", popup = popup })
			else
				emit({ discriminator = "frame", popup = popup })
			end
		end)
	local pointer_input = pointer_inputs.create_pointer_input({ input_devices = input_devices,
		find_target = function(window_id) return get_window():find_pointer_target(window_id) end, emit_pointer_event = emit,
		get_event_modifiers = function() return get_window():get_pressed_modifiers() end,
		get_window_position_correction = function() return get_window().position_correction_x, get_window().position_correction_y end,
		find_pinned_origin = function(x, y) return get_window():find_pinned_origin(x, y) end,
		is_input_grabbed = function()
			local window = get_window()
			return window.is_input_grabbed or window.is_pointer_grabbed_to_report_presses_outside_window
		end,
		before_press_event = function(press) get_window():before_press_event(press) end,
		on_press_outside = function() get_window():handle_press_outside_program() end })
	local grab_window_id = create_grab_window(connection)
	cursor:add_window(grab_window_id)
	last_window_number = last_window_number + 1
	local floating_size = { logical_width = options.width, logical_height = options.height } --: is(floating_size, X11LogicalSize)
	local session = options.session
	local saved_placement = session and (session.saved_placement
		or session.initial_position and saved_positions.placement_from_center_position(session.initial_position)) or nil
	local restored_placement = saved_placement and saved_positions.adapt_to_desktop(saved_placement, DESKTOP_NAME)
	local saved_rect = nil --: is(saved_rect, Optional(DeviceRect))
	local is_ordinary = window_role.discriminator == "ordinary"
	if is_ordinary then saved_rect = find_saved_rect(desktop_state, restored_placement, options.width, options.height) end
	local placed = create_placed_surface(surface_resources, desktop_state, options, window_role, options.width, options.height, saved_rect)
	--: is(placed, PlacedSurface)
	local self = setmetatable({ window_dependencies = window_dependencies, options = options, connection = connection, event_queue = event_queue,
		desktop_state = desktop_state, surface_resources = surface_resources,
		surface = placed.placed_surface,
		popups = popups, cursor = cursor, input_devices = input_devices, pointer_input = pointer_input, window_keyboard = window_keyboard,
		transfer = transfer, selections = window_selections, drop_target = drop_target, drag_source = nil, drag_icon_surface = nil,
		title = options.title, window_role = window_role, tag = ("%d-%d"):format(window_dependencies.x11_process_id, last_window_number),
		device_width = 1, device_height = 1, scale = desktop_state.display_scale, uses_client_side_decorations = false,
		needs_client_side_resize_edges = false, is_size_determined_by_desktop = false, is_maximized = false, can_blur = false,
		is_waiting_for_screen = false, disconnect_reason = nil, window_rect = placed.placed_rect, parent_window_id = connection.root_window,
		frame_window_id = connection.root_window, frame_extents = nil, position_correction_x = 0, position_correction_y = 0,
		pinned_area = nil, next_pinned_gaps = nil, size_before_pinning = nil,
		floating_size = floating_size, window_workspace = nil, is_minimized = false,
		was_unmapped = false, is_hidden_by_program = false, takes_focus_when_mapped = false, has_been_shown = false, has_initial_fixed_size = false, is_initial_position_requested = false, has_aspect_ratio_lock = false,
		sync_counter_id = create_sync_counter(connection), received_sync_value = nil, sync_value_after_frame = nil, sent_blur_areas = {},
		restored_placement = restored_placement, last_placement = session and session.saved_placement or nil, next_position_check_at_ms = nil,
		grab_window_id = grab_window_id, is_input_grabbed = false, is_keyboard_grabbed = false, is_server_focused = false,
		is_pointer_grabbed_to_report_presses_outside_window = false, next_press_reporting_grab_at_ms = nil,
		has_keyboard_focus = false, has_evdev_keycodes = false, is_keymap_outdated = false, are_popups_outdated = false,
		focused_text_field = nil, last_server_time = 0, last_input_time = 0 }, X11Window)
	--: is(self.drag_source, Optional(drag_sources.X11DragSource)); is(self.drag_icon_surface, Optional(window_surfaces.X11Surface))
	--: is(self.pinned_area, Optional(PinnedArea)); is(self.next_pinned_gaps, Optional(windows.PinnedWindowOrigin))
	--: is(self.size_before_pinning, Optional(X11LogicalSize)); is(self.floating_size, X11LogicalSize); is(self.frame_extents, Optional(List(Number)))
	--: is(self.window_workspace, Optional(Number)); is(self.received_sync_value, Optional(List(Number)))
	--: is(self.sync_value_after_frame, Optional(List(Number))); is(self.sent_blur_areas, Map(Number, String))
	--: is(self.focused_text_field, Optional(windows.FocusedTextField)); is(self.next_position_check_at_ms, Optional(Number))
	--: is(self.next_press_reporting_grab_at_ms, Optional(Number))
	created_window = self
	if not is_ordinary then
		local size_before_pinning = { logical_width = options.width, logical_height = options.height } --: is(size_before_pinning, X11LogicalSize)
		self.size_before_pinning = size_before_pinning
	end
	connection:set_event_handler(function(event) self:handle_server_event(event) end)
	self:use_surface(placed, saved_rect ~= nil)
	self:load_keymap()
	local saved_workspace = restored_placement and tonumber(restored_placement.workspace or "")
	if saved_rect and restored_placement and (restored_placement.is_sticky or saved_workspace) then
		window_properties.set_initial_workspace(connection, self.surface.window_id,
			restored_placement.is_sticky and desktop_states.ALL_WORKSPACES or saved_workspace or 0)
	end
	self.uses_client_side_decorations = is_ordinary and (options.is_undecorated_and_transparent == true or not desktop_state.has_window_manager)
	self:update_blur_support()
	table.insert(window_dependencies.x11_program_windows.open_windows, self)
	return self
end

M.find_role_error = find_role_error

-- connection: Only for this window, which closes it.
-- Returns nil and an error message if the server or the role doesn't allow the window.
function M.open_window(constructors, connection, window_dependencies, options, window_role)
	--: is(constructors, X11WindowConstructors); is(connection, X11ServerConnection); is(window_dependencies, X11WindowDependencies)
	--: is(options, WindowOptions); is(window_role, Optional(WindowRole))
	--: returns(Optional(windows.Window), Optional(String))
	local has_succeeded, window_or_error = pcall(function()
		return create_window(constructors, connection, window_dependencies, options, window_role or window_roles.ORDINARY)
	end)
	if has_succeeded and not connection.disconnect_reason then return window_or_error, nil end
	local open_error = connection.disconnect_reason or tostring(window_or_error)
	connection:close()
	return nil, open_error
end

return M
