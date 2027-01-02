-- Connects to the X server of this session.
local descriptors = require("linux.descriptors")
--: local file_system = require("files.file_system")
local server_connections = require("x11.server_connection")
local socket_event_loops = require("linux.socket_event_loop")
local x11_server_addresses = require("linux.x11_server_address")

--: local X11ServerConnection = server_connections.X11ServerConnection
-- connect_to_x11_server(): Returns a new connection, or nil and an error message. With keep_open_while, the event loop serves it.
-- is_serving_x11_clipboard(): Returns whether a connection is only open because something that was copied is still on the clipboard.
--: X11ServerConnector = {
--:   connect_to_x11_server = Function({}, { Optional(X11ServerConnection), Optional(String) }),
--:   is_serving_x11_clipboard = Function({}, { Boolean }),
--: }

local M = {}

function M.create_x11_server_connector(getenv, files, socket_event_loop, descriptor_functions, log)
	--: is(getenv, Function({ String }, { Optional(String) })); is(files, file_system.FileSystem)
	--: is(socket_event_loop, socket_event_loops.SocketEventLoop); is(descriptor_functions, descriptors.DescriptorFunctions)
	--: is(log, Function({ String }, {}))
	--: returns(X11ServerConnector)
	local open_connections = {} --: is(open_connections, List(X11ServerConnection))
	local function connect_to_x11_server()
		--: returns(Optional(X11ServerConnection), Optional(String))
		local server_address, address_error = x11_server_addresses.find_x11_server_address(getenv, files)
		if not server_address then return nil, address_error end
		local socket, connect_error = socket_event_loop.connect_to_path(server_address.server_socket_path)
		if not socket then return nil, "no X server: " .. tostring(connect_error) end
		local connection, refusal = server_connections.create_server_connection(socket, descriptor_functions.close,
			server_address.authorization_cookie, log)
		if not connection then return nil, refusal end
		-- A window serves its connection while it waits. This serves it while other windows wait, and after its window was closed.
		if socket.fd then socket_event_loop.watch_descriptor(socket.fd, function() connection:dispatch_while_kept_open() end) end
		for index = #open_connections, 1, -1 do
			local other_connection = open_connections[index]
			if other_connection and other_connection.disconnect_reason then table.remove(open_connections, index) end
		end
		open_connections[#open_connections + 1] = connection
		return connection, nil
	end
	return { connect_to_x11_server = connect_to_x11_server, is_serving_x11_clipboard = function()
		for _, connection in ipairs(open_connections) do
			if not connection.disconnect_reason and connection.owns_clipboard and connection.should_stay_connected then return true end
		end
		return false
	end }
end

return M
