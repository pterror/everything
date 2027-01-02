-- A Win32 window and the image that it shows. windows.window and windows.popup are built on it.
local bit = require("bit")
local partial_redraw = require("draw.partial_redraw")
local glyph_modules = require("text.glyphs")
local display_lists = require("draw.display_list")
local monitor_lists = require("windows.monitors")
local window_event_dispatchers = require("windows.window_events")
local memories = require("bind.memory")
local data_exchanges = require("windows.data_exchange")
local raster = require("draw.raster")
local region = require("draw.region")
local buffer_strings = require("windows.buffer_strings")
local event_loops = require("windows.event_loop")
local win = require("c.win")
local windows = require("window.window")
--: local windows_os_window_hiding = require("windows.window_hiding")
--: local pixel_row_blenders = require("draw.pixel_row_blender")

-- What all windows of this program share.
-- monitor_change_handlers: For each open window of this program a function that is called after monitors or app bars have changed.
--: NativeWindowSystem = { c = win.Library, memory = memories.Memory, event_loop = event_loops.WindowsEventLoop, window_events = window_event_dispatchers.WindowEventDispatcher, monitors = monitor_lists.MonitorList, data_exchange = data_exchanges.DataExchange, glyph_images = glyph_modules.GlyphImages, monitor_change_handlers = Map(windows.Window, Function({}, {})), window_hiding = windows_os_window_hiding.WindowsOsWindowHiding, now_ms = Function({}, { Number }), log = Function({ String }, {}), pixel_row_blender = pixel_row_blenders.PixelRowBlender }
--: extends(NativeWindowSystem, pixel_row_blenders.PixelRowBlenderHolder)
--: is_data_type(NativeWindowSystem)

--: ShowState = OneOf("normal", "minimized", "maximized")

local SHOW_STATE_BY_CODE = { [0] = "normal", "minimized", "maximized" } --: is(SHOW_STATE_BY_CODE, Map(Number, ShowState))

-- x, y, width, height: The client area in device pixels. outer_width, outer_height: With the title bar and the borders. These, scale and
--   show_state are as they were at the last refresh_geometry(). A minimized window keeps its previous size.
-- window_number: As in windows.window_events.
-- is_drawn: Whether a frame was presented since the size last changed.
-- displayed_list: The display list of the last frame, or nil.
local NativeWindow = {}
NativeWindow.__index = NativeWindow

local function round(value)
	--: is(value, Number)
	--: returns(Number)
	return math.floor(value + 0.5)
end

-- Returns whether the size has changed.
function NativeWindow:refresh_geometry()
	--: returns(Boolean)
	local c, window_info = self.system.c, self.window_info
	if self.is_closed or not c.win_window_about(self.win_window, window_info) then return false end
	self.x, self.y, self.outer_width, self.outer_height, self.scale, self.show_state = window_info:get(0), window_info:get(1), window_info:get(6), window_info:get(7), window_info:get(8), SHOW_STATE_BY_CODE[window_info:get(9)] or "normal"
	local width, height = window_info:get(2), window_info:get(3)
	-- The client area of a minimized window is empty.
	if self.show_state == "minimized" or width < 1 or height < 1 or width == self.width and height == self.height then return false end
	self.width, self.height, self.surface, self.is_drawn = width, height, nil, false
	return true
end

function NativeWindow:move_and_resize(x, y, width, height)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number)
	--: returns()
	self.system.c.win_window_put(self.win_window, round(x), round(y), math.max(1, round(width)), math.max(1, round(height)))
end

-- Returns false while the previous frame isn't on the screen yet.
function NativeWindow:can_draw_frame()
	--: returns(Boolean)
	return not self.is_frame_pending and not self.is_closed
end

-- Must be called for each WIN_FRAME event of the window.
function NativeWindow:handle_frame_shown()
	--: returns()
	self.is_frame_pending = false
end

-- Raises an error if the previous frame isn't on the screen yet.
function NativeWindow:present_frame(display_list, changed_rects)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(region.PixelBounds))
	--: returns()
	if self.is_closed then return end
	if self.is_frame_pending then error("a frame can only be shown when can_draw_frame() is true", 0) end
	local c, surface, width, height = self.system.c, self.surface, self.width, self.height
	local clipped_rects = region.clip_to_size(changed_rects, width, height)
	if not surface then
		surface = raster.create_surface(self.system.memory, width, height, self.system.pixel_row_blender)
		self.surface = surface
		clipped_rects = region.clip_to_size({ { 0, 0, width, height } }, width, height)
	end
	partial_redraw.redraw_rectangles(surface, display_list, clipped_rects, self.scale, self.system.glyph_images, self.is_translucent)
	for _, rect in ipairs(clipped_rects) do
		local has_succeeded, error_code = c.win_window_draw(self.win_window, surface.pixels, width, height, rect[1], rect[2], rect[3], rect[4])
		if not has_succeeded then self.system.log("cannot show a picture: " .. buffer_strings(c, self.system.memory).error_message_from_code(error_code)) end
	end
	if c.win_window_present(self.win_window) then self.is_frame_pending = true end
	self.is_drawn, self.displayed_list = true, display_list
end

function NativeWindow:close()
	--: returns()
	if self.is_closed then return end
	self.is_closed = true
	self.system.window_events.remove_event_handler(self.window_number)
	self.system.c.win_window_close(self.win_window)
end

-- Opens a window, which stays invisible until its first frame. Returns nil and an error message if Windows refuses.
-- window_flags: The sum of constants such as WIN_FRAMED, see win_window_open in win.h.
-- owner_window: The window that this one always stays above; nil: none.
return function(system, window_flags, owner_window, title)
	--: is(system, NativeWindowSystem); is(window_flags, Number); is(owner_window, Optional(NativeWindow)); is(title, String)
	--: returns(Optional(NativeWindow), Optional(String))
	local c = system.c
	local win_window, error_code = c.win_window_open(window_flags, owner_window and owner_window.win_window, title)
	if not win_window then return nil, "Windows opens no window: " .. buffer_strings(c, system.memory).error_message_from_code(error_code) end
	local self = setmetatable({ system = system, win_window = win_window, window_number = c.win_window_number(win_window), window_info = system.memory.Doubles(c.WIN_WINDOW_ABOUT), x = 0, y = 0, width = 0, height = 0, outer_width = 0, outer_height = 0,
		scale = 1, show_state = "normal", surface = nil, displayed_list = nil, is_translucent = bit.band(window_flags, c.WIN_CLEAR) ~= 0, is_drawn = false, is_frame_pending = false, is_closed = false }, NativeWindow)
	--: is(self, NativeWindow)
	--: is(self.show_state, ShowState); is(self.displayed_list, Optional(display_lists.DisplayList))
	self:refresh_geometry()
	return self
end
