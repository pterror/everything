-- Finds the X server of this session, as libxcb does, and the cookie that it demands (Xsecurity(7)).
--: local file_system = require("files.file_system")
local server_connections = require("x11.server_connection")

--: X11ServerAddress = { server_socket_path = String, authorization_cookie = String }

local M = {}

-- Returns nil and an error message if there is no local X server.
function M.find_x11_server_address(getenv, files)
	--: is(getenv, Function({ String }, { Optional(String) })); is(files, file_system.FileSystem)
	--: returns(Optional(X11ServerAddress), Optional(String))
	local display = getenv("DISPLAY")
	if not display or display == "" then return nil, "no X server: DISPLAY isn't set" end
	local display_number = display:match("^:(%d+)") or display:match("^unix:(%d+)")
	if not display_number then return nil, "no X server: only those on this computer are supported, not DISPLAY=" .. display end
	local authority_paths, runtime_folder_path, home_folder_path = { getenv("XAUTHORITY") }, getenv("XDG_RUNTIME_DIR"), getenv("HOME")
	--: is(authority_paths, List(String))
	-- Programs started by the systemd of the session can lack the variable.
	if runtime_folder_path then
		for _, entry in ipairs(files.list_directory(runtime_folder_path) or {}) do
			if entry.name:find("^%.mutter%-Xwaylandauth") then authority_paths[#authority_paths + 1] = runtime_folder_path .. "/" .. entry.name end
		end
	end
	if home_folder_path then authority_paths[#authority_paths + 1] = home_folder_path .. "/.Xauthority" end
	local cookie = ""
	for _, authority_path in ipairs(authority_paths) do
		if cookie == "" then cookie = server_connections.find_authorization_cookie(files.read_file(authority_path) or "", display_number) end
	end
	return { server_socket_path = "/tmp/.X11-unix/X" .. display_number, authorization_cookie = cookie }, nil
end

return M
