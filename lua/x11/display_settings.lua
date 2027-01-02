-- The scale of the display from the settings of the desktop. X11 itself has none: programs agree on a resolution in dots per inch (DPI),
-- where 96 means a scale of 1. It comes from XSETTINGS (https://specifications.freedesktop.org/xsettings-spec/latest/), or else from the
-- resource Xft.dpi of the root window.
local wire = require("x11.wire_format")

local floor, max, min = math.floor, math.max, math.min

local M = {}

local UNSCALED_DPI, DPI_UNITS = 96, 1024
-- A window's scale is a multiple of 1/120.
local SCALE_STEPS, MIN_SCALE, MAX_SCALE = 120, 0.5, 8
-- In logical pixels.
local DEFAULT_CURSOR_SIZE = 24

-- Returns the integer and string settings by name, or nil if the property isn't valid. Ignores colors.
function M.parse_xsettings(property_bytes)
	--: is(property_bytes, String)
	--: returns(Optional(Map(String, OneOf(Number, String))))
	-- The owner's byte order: 0 is little-endian. Another order would need a desktop on another computer.
	if #property_bytes < 12 or wire.read_u8(property_bytes, 0) ~= 0 then return nil end
	local settings, offset = {}, 12 --: is(settings, Map(String, OneOf(Number, String)))
	for _ = 1, wire.read_u32(property_bytes, 8) do
		if offset + 8 > #property_bytes then return nil end
		local setting_type, name_bytes = wire.read_u8(property_bytes, offset), wire.read_u16(property_bytes, offset + 2)
		local name = property_bytes:sub(offset + 5, offset + 4 + name_bytes)
		-- The serial of the last change follows the name.
		offset = offset + 4 + name_bytes + (4 - name_bytes % 4) % 4 + 4
		if setting_type == 0 then
			settings[name] = wire.read_i32(property_bytes, offset)
			offset = offset + 4
		elseif setting_type == 1 then
			local text_bytes = wire.read_u32(property_bytes, offset)
			settings[name] = property_bytes:sub(offset + 5, offset + 4 + text_bytes)
			offset = offset + 4 + text_bytes + (4 - text_bytes % 4) % 4
		elseif setting_type == 2 then
			offset = offset + 8
		else
			return nil
		end
	end
	return settings
end

-- Returns a resource of RESOURCE_MANAGER, which `xrdb` sets, or nil.
function M.find_resource(resource_manager_text, resource_name)
	--: is(resource_manager_text, String); is(resource_name, String)
	--: returns(Optional(String))
	for line in resource_manager_text:gmatch("[^\n]+") do
		local name, value = line:match("^%s*([^:!]-)%s*:%s*(.-)%s*$")
		if name == resource_name then return value end
	end
	return nil
end

-- Returns the cursor theme's name, or nil if the desktop doesn't choose one, and the size of cursors in device pixels.
function M.find_cursor_settings(xsettings, resource_manager_text, display_scale)
	--: is(xsettings, Optional(Map(String, OneOf(Number, String)))); is(resource_manager_text, String); is(display_scale, Number)
	--: returns(Optional(String), Number)
	local theme_setting, size_setting = xsettings and xsettings["Gtk/CursorThemeName"], xsettings and xsettings["Gtk/CursorThemeSize"]
	local theme_name = type(theme_setting) == "string" and theme_setting ~= "" and theme_setting or nil
	local size = type(size_setting) == "number" and size_setting > 0 and size_setting or nil
	return theme_name or M.find_resource(resource_manager_text, "Xcursor.theme"),
		size or tonumber(M.find_resource(resource_manager_text, "Xcursor.size") or "") or floor(DEFAULT_CURSOR_SIZE * display_scale + 0.5)
end

-- xsettings: nil: No program provides them.
function M.compute_display_scale(xsettings, resource_manager_text)
	--: is(xsettings, Optional(Map(String, OneOf(Number, String)))); is(resource_manager_text, String)
	--: returns(Number)
	local setting = xsettings and xsettings["Xft/DPI"]
	local dpi = type(setting) == "number" and setting > 0 and setting / DPI_UNITS or nil
	dpi = dpi or tonumber(M.find_resource(resource_manager_text, "Xft.dpi") or "") or UNSCALED_DPI
	return max(MIN_SCALE, min(MAX_SCALE, floor(dpi / UNSCALED_DPI * SCALE_STEPS + 0.5) / SCALE_STEPS))
end

return M
