-- The desktop of an X server, for sessions without a Wayland compositor: opens windows, and provides what other windows and the screens show.
local desktop_states = require("x11.desktop_state")
--: local desktop_window_positions = require("window.desktop_window_positions")
local memories = require("bind.memory")
--: local other_windows = require("wayland.other_windows")
--: local pixel_images = require("draw.pixel_image")
local program_windows = require("x11.program_windows")
--: local screen_capture = require("screens.screen_capture")
local server_connections = require("x11.server_connection")
--: local window_roles = require("window.window_role")
--: local windows = require("window.window")
--: local x11_server_connector = require("linux.x11_server_connector")
--: local x11_windows = require("x11.window")

--: local X11ServerConnection = server_connections.X11ServerConnection
-- The functions of the modules x11.window, x11.desktop_windows and x11.screen_pictures.
--: X11DesktopConstructors = {
--:   open_window_on_x11_connection = Function({ X11ServerConnection, x11_windows.X11WindowDependencies, windows.WindowOptions,
--:     Optional(window_roles.WindowRole) }, { Optional(windows.Window), Optional(String) }),
--:   find_role_error_on_x11_desktop = Function({ desktop_states.X11DesktopState, window_roles.WindowRole }, { Optional(String) }),
--:   create_x11_window_service = Function({ X11ServerConnection, desktop_states.X11DesktopState, program_windows.X11ProgramWindows },
--:     { desktop_window_positions.DesktopWindowService, Function({ String }, {}) }),
--:   list_windows_on_x11_connection = Function({ X11ServerConnection, Function({ Optional(List(other_windows.WindowIdentity)) }, {}) }, {}),
--:   capture_screens_on_x11_connection = Function({ X11ServerConnection, memories.Memory,
--:     Function({ Optional(Map(String, pixel_images.PixelImage)), Optional(String) }, {}) }, {}),
--:   create_x11_screen_capturer = Function({ Function({}, { Optional(X11ServerConnection), Optional(String) }), memories.Memory },
--:     { screen_capture.ScreenCapturer }),
--: }
--: is_data_type(X11DesktopConstructors)
-- As the functions of computer.platform_interface.Computer without "x11" in their names.
--: X11Desktop = {
--:   open_x11_window = Function({ windows.WindowOptions, Optional(window_roles.WindowRole) }, { Optional(windows.Window), Optional(String) }),
--:   find_x11_window_role_error = Function({ window_roles.WindowRole }, { Optional(String) }),
--:   get_x11_desktop_window_service = Function({}, { Optional(desktop_window_positions.DesktopWindowService) }),
--:   set_x11_windows_hidden = Function({ Boolean, Function({ Boolean, Optional(String) }, {}) }, {}),
--:   list_x11_desktop_windows = Function({ Function({ Optional(List(other_windows.WindowIdentity)) }, {}) }, {}),
--:   capture_all_x11_screens = Function({ Function({ Optional(Map(String, pixel_images.PixelImage)), Optional(String) }, {}) }, {}),
--:   create_capturer_of_x11_screens = Function({}, { screen_capture.ScreenCapturer }),
--: }

local M = {}

function M.create_x11_desktop(constructors, window_dependencies, connector)
	--: is(constructors, X11DesktopConstructors); is(window_dependencies, x11_windows.X11WindowDependencies)
	--: is(connector, x11_server_connector.X11ServerConnector)
	--: returns(X11Desktop)
	local connect, memory = connector.connect_to_x11_server, window_dependencies.x11_frame_pixel_memory

	-- The service keeps its connection, because it's used up to 60 times per second.
	local service_connection, desktop_window_service = nil, nil
	--: is(service_connection, Optional(X11ServerConnection))
	--: is(desktop_window_service, Optional(desktop_window_positions.DesktopWindowService))
	local function get_x11_desktop_window_service()
		--: returns(Optional(desktop_window_positions.DesktopWindowService))
		if service_connection and not service_connection.disconnect_reason then return desktop_window_service end
		local connection = connect()
		if not connection then return nil end
		local desktop_state = desktop_states.create_desktop_state(connection, function() end)
		if not desktop_state.has_window_manager then
			connection:close()
			return nil
		end
		local service, handle_event = constructors.create_x11_window_service(connection, desktop_state, window_dependencies.x11_program_windows)
		connection:set_event_handler(handle_event)
		connection:keep_open_while(function() return true end)
		service_connection, desktop_window_service = connection, service
		return service
	end

	return { open_x11_window = function(window_options, window_role)
			local connection, connect_error = connect()
			if not connection then return nil, connect_error end
			return constructors.open_window_on_x11_connection(connection, window_dependencies, window_options, window_role)
		end, find_x11_window_role_error = function(window_role)
			local connection, connect_error = connect()
			if not connection then return connect_error or "no X server" end
			local role_error = constructors.find_role_error_on_x11_desktop(desktop_states.create_desktop_state(connection, function() end), window_role)
			connection:close()
			return role_error
		end, get_x11_desktop_window_service = get_x11_desktop_window_service, set_x11_windows_hidden = function(is_hidden, callback)
			program_windows.set_windows_hidden(window_dependencies.x11_program_windows, is_hidden)
			callback(true, nil)
		end, list_x11_desktop_windows = function(callback)
			local connection = connect()
			if not connection then return callback(nil) end
			local is_finished = false
			constructors.list_windows_on_x11_connection(connection, function(window_identities)
				is_finished = true
				callback(window_identities)
			end)
			connection:keep_open_while(function() return not is_finished end)
		end, capture_all_x11_screens = function(callback)
			local connection, connect_error = connect()
			if not connection then return callback(nil, connect_error) end
			constructors.capture_screens_on_x11_connection(connection, memory, callback)
		end, create_capturer_of_x11_screens = function() return constructors.create_x11_screen_capturer(connect, memory) end }
end

return M
