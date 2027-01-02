-- Remembers which ports of this computer have served the app's own page, and which have served folders. A port may only ever do one of them:
-- what a page stores in a browser belongs to its origin, which includes the port, and stays there when another program uses the port later.
-- A script in a served folder could otherwise read what the app's page has stored, or install a service worker that replaces it.
--: local file_systems = require("files.file_system")
local path = require("path")

local M = {}

--: PortContent = OneOf("app page", "folder")

-- directory: For this record only. All instances of the app have to use the same one.
-- claim_port(port, port_content): Records what the port serves. Call it while listening on the port, so that no other instance can claim
--   the port at the same time. Returns an error message if the port has served the other content, or nil.
local BrowserOriginPorts = {} --: is_interface(BrowserOriginPorts)
function BrowserOriginPorts.claim_port(claimed_port, port_content)
	--: is(claimed_port, Number); is(port_content, PortContent)
	--: returns(Optional(String))
end

function M.create_browser_origin_ports(file_system, directory, log)
	--: is(file_system, file_systems.FileSystem); is(directory, String); is(log, Function({ String }, {}))
	--: returns(BrowserOriginPorts)
	return { claim_port = function(port, port_content)
		local record_path = path.join(directory, ("%d"):format(port))
		local recorded_content = file_system.read_file(record_path)
		if recorded_content == port_content then return nil end
		if recorded_content == "app page" then return ("Port %d can't serve folders, because Pandora's Glass has used it for its own page. Choose another port."):format(port) end
		if recorded_content == "folder" then return ("Port %d can't be used for the page of Pandora's Glass, because it has served a folder. Choose another port."):format(port) end
		local is_written, error_message = file_system.create_private_directories(directory)
		if is_written then is_written, error_message = file_system.replace_file(record_path, port_content) end
		if not is_written then log(("Can't record what port %d is used for: %s"):format(port, tostring(error_message))) end
		return nil
	end }
end

M.BrowserOriginPorts = BrowserOriginPorts
return M
