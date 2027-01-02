-- Finds the D-Bus address of IBus like ibus_get_address (ibusshare.c): $IBUS_ADDRESS, or else the address in the file that the daemon
-- writes for each display.
local path = require("path")

local function trim(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Returns nil if no daemon is running for this display.
return function(get_environment_variable, read_file, is_process_running)
	--: is(get_environment_variable, Function({ String }, { Optional(String) }))
	--: is(read_file, Function({ String }, { Optional(String), Optional(String) }))
	--: is(is_process_running, Function({ Number }, { Boolean }))
	--: returns(Optional(String))
	local function get_nonempty_environment_variable(name)
		local variable_value = get_environment_variable(name)
		return variable_value ~= "" and variable_value or nil
	end
	local configured_address = get_nonempty_environment_variable("IBUS_ADDRESS")
	if configured_address then return configured_address end
	local address_file_path = get_nonempty_environment_variable("IBUS_ADDRESS_FILE")
	if not address_file_path then
		-- Of an X11 display ":0.0", the file's name only has the number.
		local display_name = get_nonempty_environment_variable("WAYLAND_DISPLAY")
			or (get_nonempty_environment_variable("DISPLAY") or ""):match("^[^:]*:(%d+)")
		if not display_name then return nil end
		local machine_id = trim(read_file("/var/lib/dbus/machine-id") or read_file("/etc/machine-id") or "machine-id")
		local configuration_folder = get_nonempty_environment_variable("XDG_CONFIG_HOME") or path.join(get_nonempty_environment_variable("HOME") or "/", ".config")
		address_file_path = path.join(configuration_folder, "ibus", "bus", machine_id .. "-unix-" .. display_name)
	end
	local address_file_text = read_file(address_file_path)
	if not address_file_text then return nil end
	local address = address_file_text:match("\nIBUS_ADDRESS=([^\n]*)") or address_file_text:match("^IBUS_ADDRESS=([^\n]*)")
	local daemon_process_id = tonumber(address_file_text:match("IBUS_DAEMON_PID=(%d+)"))
	return address and daemon_process_id and is_process_running(daemon_process_id) and address or nil
end
