-- The parts of the X11 implementation that need no X server. by_hand/x11_windows_test.lua tests the others.
local support = ...

local blur_rectangles = require("window.blur_rectangles")
local display_settings = require("x11.display_settings")
local launch_token = require("linux.launch_token")
local monitor_information = require("x11.monitor_information")
local pinned_window_positions = require("x11.pinned_window_position")
local program_windows = require("x11.program_windows")
local server_connections = require("x11.server_connection")
local transparency_shape = require("x11.transparency_shape")
local wire = require("x11.wire_format")
local x11_server_address = require("linux.x11_server_address")

local eq = support.eq

local T = {}

-- Returns a function that reads these environment variables.
local function create_environment(variables)
	return function(name) return variables[name] end
end

function T.the_scale_comes_from_the_desktop()
	local function encode_setting(setting_type, name, value)
		return string.char(setting_type, 0) .. wire.u16(#name) .. name .. ("\0"):rep(-#name % 4) .. wire.u32(7) .. value
	end
	local property = "\0\0\0\0" .. wire.u32(1) .. wire.u32(4) .. encode_setting(2, "Gtk/Color", ("\1"):rep(8))
		.. encode_setting(0, "Xft/DPI", wire.u32(144 * 1024)) .. encode_setting(1, "Gtk/CursorThemeName", wire.u32(5) .. "Plain\0\0\0")
		.. encode_setting(0, "Gtk/CursorThemeSize", wire.u32(48))
	local xsettings = assert(display_settings.parse_xsettings(property))
	eq(display_settings.compute_display_scale(xsettings, "Xft.dpi:\t96\n"), 1.5)
	local theme_name, cursor_size = display_settings.find_cursor_settings(xsettings, "", 1.5)
	eq(theme_name, "Plain") eq(cursor_size, 48)
	for byte_count = 0, #property - 1 do display_settings.parse_xsettings(property:sub(1, byte_count)) end
	eq(display_settings.parse_xsettings("\1" .. property:sub(2)), nil)

	local resources = "! Xft.dpi: 300\n*Xft.dpi:\t50\nXft.dpi:\t192\nXcursor.theme: Other\n"
	eq(display_settings.compute_display_scale(nil, resources), 2)
	theme_name, cursor_size = display_settings.find_cursor_settings(nil, resources, 2)
	eq(theme_name, "Other") eq(cursor_size, 48)
	eq(display_settings.compute_display_scale(nil, ""), 1)
	eq(display_settings.compute_display_scale(nil, "Xft.dpi: 1000000"), 8)
end

function T.an_edid_names_the_monitor()
	local function encode_descriptor(tag, text) return "\0\0\0" .. string.char(tag) .. "\0" .. text .. (" "):rep(13 - #text) end
	local start = "\0\255\255\255\255\255\255\0" .. "\16\172" .. "\52\18" .. wire.u32(77)
	local without_texts = start .. ("\1"):rep(128 - #start)
	eq(monitor_information.describe_edid(without_texts), "DEL 1234 77")
	local with_texts = start .. ("\1"):rep(54 - #start) .. encode_descriptor(0xfc, "U2720Q\n") .. encode_descriptor(0xff, "ABC123\n")
	eq(monitor_information.describe_edid(with_texts .. ("\1"):rep(128 - #with_texts)), "DEL U2720Q ABC123")
	eq(monitor_information.describe_edid(without_texts:sub(1, 127)), "")
	eq(monitor_information.describe_edid(("x"):rep(128)), "")
end

function T.transparent_pixels_are_cut_out()
	local width, height, pixels = 4, 4, support.memory.UInt32s(16)
	for index = 0, 15 do pixels:set(index, 0xffffffff) end
	pixels:set(0, 0) pixels:set(3, 0x7fffffff) pixels:set(13, 0)
	local rects, shape_key = transparency_shape.list_opaque_rects(pixels, width, height)
	local texts = {}
	for index, rect in ipairs(rects) do texts[index] = table.concat(rect, " ") end
	eq(table.concat(texts, ", "), "1 0 3 1, 0 1 4 3, 0 3 1 4, 2 3 4 4")
	pixels:set(5, 0x80000000)
	local _, same_shape_key = transparency_shape.list_opaque_rects(pixels, width, height)
	eq(same_shape_key, shape_key, "another color, but the same shape")
	pixels:set(5, 0)
	local _, other_shape_key = transparency_shape.list_opaque_rects(pixels, width, height)
	eq(other_shape_key ~= shape_key, true)
end

local function create_pinned_role(edge_names, reserved_space_mode)
	local edges = { top = false, right = false, bottom = false, left = false }
	for edge_name in edge_names:gmatch("%a+") do edges[edge_name] = true end
	return { discriminator = "pinned", level = "above windows", edges = edges, gaps = { top = 1, right = 2, bottom = 3, left = 4 },
		reserved_space_mode = reserved_space_mode, keyboard_focus_mode = "never" }
end

function T.pinned_windows_are_at_their_edges()
	local area = { x = 1000, y = 100, width = 800, height = 600 }
	local function place(edge_names)
		local rect = pinned_window_positions.compute_pinned_rect(create_pinned_role(edge_names, { discriminator = "ignores" }), area, 100, 50, 2)
		return ("%d %d %d %d"):format(rect.x, rect.y, rect.width, rect.height)
	end
	eq(place("top left right"), "1008 102 788 100")
	eq(place("bottom right"), "1596 594 200 100")
	eq(place(""), "1300 350 200 100")
end

function T.pinned_windows_reserve_space_on_the_whole_screen()
	local monitor = { x = 1000, y = 0, width = 800, height = 600 }
	local function reserve(edge_names, mode)
		local role = create_pinned_role(edge_names, mode)
		local rect = pinned_window_positions.compute_pinned_rect(role, monitor, 100, 50, 1)
		local values = pinned_window_positions.compute_reserved_space(role, rect, monitor, 1800, 900, 1)
		return values and table.concat(values, " ")
	end
	eq(reserve("top left right", { discriminator = "keeps free" }), "0 0 51 0 0 0 0 0 1004 1797 0 0")
	eq(reserve("bottom left right", { discriminator = "keeps free", reserved_size = 20 }), "0 0 0 323 0 0 0 0 0 0 1004 1797")
	eq(reserve("right top bottom", { discriminator = "keeps free" }), "0 102 0 0 0 0 1 596 0 0 0 0")
	eq(reserve("top left right", { discriminator = "stays out" }), nil)
end

function T.pinned_windows_keep_their_levels_without_a_window_manager()
	local requests = {}
	local connection = { send_fallible_request = function(_, major_opcode, _, body)
		eq(major_opcode, server_connections.OPCODES.configure_window)
		requests[#requests + 1] = (wire.read_u32(body, 8) == 1 and "lower " or "raise ") .. wire.read_u32(body, 0)
	end }
	local own_windows = program_windows.create_program_windows()
	local function add_window(pinned_level, window_ids)
		own_windows.open_windows[#own_windows.open_windows + 1] = { set_hidden_by_program = function() end, last_input_time = 0,
			find_unmanaged_window_id = function() return nil end, find_pinned_level = function() return pinned_level end,
			list_window_ids_from_bottom = function() return window_ids end }
	end
	add_window("above all", { 1, 2 }) add_window(nil, { 3 }) add_window("behind all", { 4, 5 })
	add_window("behind windows", { 6 }) add_window("above windows", { 7 })
	program_windows.restack_pinned_windows(own_windows, connection)
	eq(table.concat(requests, ", "), "lower 6, lower 5, lower 4, raise 7, raise 1, raise 2")
end

local function encode_authority_entry(display_number, protocol_name, cookie)
	local function encode_field(text) return string.char(math.floor(#text / 256), #text % 256) .. text end
	return "\1\0" .. encode_field("host") .. encode_field(display_number) .. encode_field(protocol_name) .. encode_field(cookie)
end

function T.the_server_is_found_by_its_display()
	local contents = { ["/home/a/.Xauthority"] = encode_authority_entry("1", "MIT-MAGIC-COOKIE-1", "other cookie....")
		.. encode_authority_entry("2", "XDM-AUTHORIZATION-1", "unknown protocol") .. encode_authority_entry("2", "MIT-MAGIC-COOKIE-1", "right cookie....") }
	local files = { read_file = function(path) return contents[path] end, list_directory = function() return nil end }
	local function find(variables) return x11_server_address.find_x11_server_address(create_environment(variables), files) end
	local address = assert(find({ DISPLAY = ":2.1", HOME = "/home/a" }))
	eq(address.server_socket_path, "/tmp/.X11-unix/X2") eq(address.authorization_cookie, "right cookie....")
	eq(assert(find({ DISPLAY = "unix:3", HOME = "/home/a" })).authorization_cookie, "")
	for _, display in ipairs({ "localhost:10.0", "example.org:0", "nonsense" }) do
		local remote_address, error_message = find({ DISPLAY = display })
		eq(remote_address, nil) assert(error_message:find(display, 1, true), error_message)
	end
	eq(find({}), nil)
end

function T.the_launch_token_fits_the_desktop()
	local function find(variables) return launch_token.find_launch_token(create_environment(variables)) end
	eq(find({ XDG_ACTIVATION_TOKEN = "a", DESKTOP_STARTUP_ID = "b" }), "a")
	eq(find({ DESKTOP_STARTUP_ID = "b_TIME5" }), "b_TIME5")
	eq(find({ DESKTOP_STARTUP_ID = "b_TIME5", WAYLAND_DISPLAY = "wayland-0" }), nil)
	eq(find({ XDG_ACTIVATION_TOKEN = "" }), nil)
end

function T.blurred_areas_follow_rounded_corners()
	local covered = {}
	blur_rectangles.visit_covering_rects({ { x = 0.5, y = 0, width = 20, height = 10, corner_radius_px = 4 } }, function(x, y, width, height)
		for row = y, y + height - 1 do
			eq(covered[row], nil, "each row once")
			covered[row] = { x, width }
		end
	end)
	for row = 0, 9 do
		local left, width = covered[row][1], covered[row][2]
		eq(left >= 1 and left + width <= 20, true)
		eq(covered[9 - row][2], width, "symmetric")
	end
	eq(covered[5][2], 19) eq(covered[0][2] < covered[1][2], true)
end

return T
