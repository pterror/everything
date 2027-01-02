-- Reads the monitors with RandR (https://gitlab.freedesktop.org/xorg/proto/xorgproto/-/raw/master/randrproto.txt), and what an EDID says
-- about one.
local popups = require("window.popup")
local server_connections = require("x11.server_connection")
local wire = require("x11.wire_format")

local floor = math.floor
local u16, u32 = wire.u16, wire.u32
local read_u8, read_u16, read_i16, read_u32 = wire.read_u8, wire.read_u16, wire.read_i16, wire.read_u32

--: local DeviceRect = popups.DeviceRect
-- connector_name: Of the first output, such as "DP-1". identity_text: Manufacturer, model and serial number, "" if unknown.
-- monitor_rect: In the coordinates of the root window.
--: X11Monitor = { connector_name = String, identity_text = String, is_primary = Boolean, monitor_rect = DeviceRect }

local M = {}

local RANDR_QUERY_VERSION, RANDR_SELECT_INPUT, RANDR_GET_OUTPUT_PROPERTY, RANDR_GET_MONITORS = 0, 4, 15, 42
-- RRScreenChangeNotifyMask, RRCrtcChangeNotifyMask and RROutputChangeNotifyMask.
local RANDR_CHANGE_EVENTS = 1 + 2 + 4
-- The first version with monitors, which also describes one of several outputs, or several on one output.
local MAJOR_VERSION_WITH_MONITORS, MINOR_VERSION_WITH_MONITORS = 1, 5
local EDID_BYTES, EDID_DESCRIPTORS_OFFSET, EDID_DESCRIPTOR_BYTES, EDID_DESCRIPTOR_COUNT = 128, 54, 18, 4
local EDID_SERIAL_NUMBER_TAG, EDID_MODEL_TAG = 0xff, 0xfc

-- Returns manufacturer, model and serial number, separated by spaces, or "" if the EDID isn't valid (VESA E-EDID, release A, section 3).
function M.describe_edid(edid)
	--: is(edid, String)
	--: returns(String)
	if #edid < EDID_BYTES or edid:sub(1, 8) ~= "\0\255\255\255\255\255\255\0" then return "" end
	-- Three letters of 5 bits each.
	local letters = read_u8(edid, 8) * 256 + read_u8(edid, 9)
	local manufacturer = string.char(64 + floor(letters / 1024) % 32, 64 + floor(letters / 32) % 32, 64 + letters % 32)
	local model, serial_number = ("%04X"):format(read_u16(edid, 10)), nil --: is(serial_number, Optional(String))
	if read_u32(edid, 12) ~= 0 then serial_number = tostring(read_u32(edid, 12)) end
	for index = 0, EDID_DESCRIPTOR_COUNT - 1 do
		local offset = EDID_DESCRIPTORS_OFFSET + index * EDID_DESCRIPTOR_BYTES
		if read_u16(edid, offset) == 0 then
			local tag, text = read_u8(edid, offset + 3), edid:sub(offset + 6, offset + EDID_DESCRIPTOR_BYTES):gsub("\n.*$", ""):gsub("%s+$", "")
			if tag == EDID_MODEL_TAG and text ~= "" then model = text end
			if tag == EDID_SERIAL_NUMBER_TAG and text ~= "" then serial_number = text end
		end
	end
	return manufacturer .. " " .. model .. (serial_number and " " .. serial_number or "")
end

local function read_output_identity(connection, output_id)
	--: is(connection, server_connections.X11ServerConnection); is(output_id, Number)
	--: returns(String)
	local reply = connection:wait_for_reply(connection:get_extension_opcode("RANDR"), RANDR_GET_OUTPUT_PROPERTY, u32(output_id)
		.. u32(connection:get_atom("EDID")) .. u32(0) .. u32(0) .. u32(EDID_BYTES / 4) .. string.char(0, 0, 0, 0))
	if not reply or read_u8(reply, 1) ~= 8 then return "" end
	return M.describe_edid(reply:sub(33, 32 + read_u32(reply, 16)))
end

-- Asks for RRScreenChangeNotify and RRNotify on the root window. Call this once.
function M.subscribe_to_monitor_changes(connection)
	--: is(connection, server_connections.X11ServerConnection)
	--: returns()
	local opcode = connection:get_extension_opcode("RANDR")
	if opcode == 0 then return end
	connection:wait_for_reply(opcode, RANDR_QUERY_VERSION, u32(MAJOR_VERSION_WITH_MONITORS) .. u32(MINOR_VERSION_WITH_MONITORS))
	connection:send_request(opcode, RANDR_SELECT_INPUT, u32(connection.root_window) .. u16(RANDR_CHANGE_EVENTS) .. u16(0))
end

-- Waits for the server. Returns at least one monitor: without RandR 1.5, it's the whole root window.
function M.list_monitors(connection)
	--: is(connection, server_connections.X11ServerConnection)
	--: returns(List(X11Monitor))
	local monitors, opcode = {}, connection:get_extension_opcode("RANDR") --: is(monitors, List(X11Monitor))
	local reply = opcode ~= 0
		and connection:wait_for_reply(opcode, RANDR_GET_MONITORS, u32(connection.root_window) .. string.char(1, 0, 0, 0)) or nil
	local offset = 32
	for _ = 1, reply and read_u32(reply, 12) or 0 do
		if not reply then break end
		local output_count = read_u16(reply, offset + 6)
		local monitor = { connector_name = connection:wait_for_atom_names({ read_u32(reply, offset) })[1] or "",
			identity_text = output_count > 0 and read_output_identity(connection, read_u32(reply, offset + 24)) or "",
			is_primary = read_u8(reply, offset + 4) == 1, monitor_rect = { x = read_i16(reply, offset + 8),
				y = read_i16(reply, offset + 10), width = read_u16(reply, offset + 12), height = read_u16(reply, offset + 14) } }
		--: is(monitor, X11Monitor)
		if monitor.monitor_rect.width > 0 and monitor.monitor_rect.height > 0 then monitors[#monitors + 1] = monitor end
		offset = offset + 24 + output_count * 4
	end
	if #monitors > 0 then return monitors end
	local geometry = connection:wait_for_reply(server_connections.OPCODES.get_geometry, 0, u32(connection.root_window))
	local root_rect = { x = 0, y = 0, width = geometry and read_u16(geometry, 16) or 1, height = geometry and read_u16(geometry, 18) or 1 }
	--: is(root_rect, DeviceRect)
	return { { connector_name = "", identity_text = "", is_primary = true, monitor_rect = root_rect } }
end

-- Returns the common part of two rectangles, or nil if there is none.
function M.intersect_rects(rect, other_rect)
	--: is(rect, DeviceRect); is(other_rect, DeviceRect)
	--: returns(Optional(DeviceRect))
	local left, top = math.max(rect.x, other_rect.x), math.max(rect.y, other_rect.y)
	local right = math.min(rect.x + rect.width, other_rect.x + other_rect.width)
	local bottom = math.min(rect.y + rect.height, other_rect.y + other_rect.height)
	if right <= left or bottom <= top then return nil end
	return { x = left, y = top, width = right - left, height = bottom - top }
end

return M
