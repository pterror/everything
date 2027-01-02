-- Fades areas of the content of a window, up to fully transparent, where it covers another window that has to stay readable
-- (pdog.window_states). There is one object for each window.
local display_lists = require("draw.display_list")
local region = require("draw.region")

local ceil, floor, max, min = math.ceil, math.floor, math.max, math.min

--: local Rect = region.PixelBounds
-- In logical pixels. fade_amount: from 0 to 1, how much to remove.
--: FadedArea = { x = Number, y = Number, width = Number, height = Number, fade_amount = Number }

local M = {}

local WindowFade = {}
WindowFade.__index = WindowFade

function M.new()
	--: returns(WindowFade)
	local faded_areas, previous_faded_areas = {}, {} --: is(faded_areas, List(FadedArea)); is(previous_faded_areas, List(FadedArea))
	return setmetatable({ faded_areas = faded_areas, previous_faded_areas = previous_faded_areas, areas_signature = "", has_changed = false }, WindowFade)
end

-- Returns whether anything has changed.
function WindowFade:set_faded_areas(faded_areas)
	--: is(faded_areas, List(FadedArea))
	--: returns(Boolean)
	local visible_areas, parts = {}, {} --: is(visible_areas, List(FadedArea)); is(parts, List(String))
	for _, faded_area in ipairs(faded_areas) do
		if faded_area.fade_amount > 0 and faded_area.width > 0 and faded_area.height > 0 then
			visible_areas[#visible_areas + 1] = faded_area
			parts[#parts + 1] = ("%g %g %g %g %g"):format(faded_area.x, faded_area.y, faded_area.width, faded_area.height, faded_area.fade_amount)
		end
	end
	local key = table.concat(parts, ";")
	if key == self.areas_signature then return false end
	for _, faded_area in ipairs(self.faded_areas) do self.previous_faded_areas[#self.previous_faded_areas + 1] = faded_area end
	self.faded_areas, self.areas_signature, self.has_changed = visible_areas, key, true
	return true
end

-- Returns the faded display list and what has to be drawn again. changed_rects: what has changed in the original list, in device pixels.
function WindowFade:apply_to_display_list(display_list, changed_rects, width, height, pixels_per_unit)
	--: is(display_list, display_lists.DisplayList); is(changed_rects, List(Rect)); is(width, Number); is(height, Number); is(pixels_per_unit, Number)
	--: returns(display_lists.DisplayList, List(Rect))
	if not self.has_changed and #self.faded_areas == 0 then return display_list, changed_rects end
	local redrawn_rects = {} --: is(redrawn_rects, List(Rect))
	for i, changed_rect in ipairs(changed_rects) do redrawn_rects[i] = changed_rect end
	local function add_redrawn_area(faded_area)
		--: is(faded_area, FadedArea)
		--: returns()
		local x0, y0, x1, y1 = max(0, floor(faded_area.x * pixels_per_unit) - 1), max(0, floor(faded_area.y * pixels_per_unit) - 1), min(width * pixels_per_unit, ceil((faded_area.x + faded_area.width) * pixels_per_unit) + 1), min(height * pixels_per_unit, ceil((faded_area.y + faded_area.height) * pixels_per_unit) + 1)
		if x0 < x1 and y0 < y1 then redrawn_rects[#redrawn_rects + 1] = { x0, y0, x1, y1 } end
	end
	if self.has_changed then
		for _, previous_faded_area in ipairs(self.previous_faded_areas) do add_redrawn_area(previous_faded_area) end
		for _, faded_area in ipairs(self.faded_areas) do add_redrawn_area(faded_area) end
	end
	self.previous_faded_areas, self.has_changed = {}, false
	if #self.faded_areas == 0 then return display_list, redrawn_rects end
	local faded_list = display_lists.new()
	faded_list:group(display_list, {})
	local function snap_to_device_pixel_boundary(position)
		--: is(position, Number)
		--: returns(Number)
		return floor(position * pixels_per_unit + 0.5) / pixels_per_unit
	end
	-- One operation for each area, however they overlap. The edges are on whole pixels, because there would be visible lines where two areas
	-- meet otherwise.
	for _, faded_area in ipairs(self.faded_areas) do
		local x, y = snap_to_device_pixel_boundary(faded_area.x), snap_to_device_pixel_boundary(faded_area.y)
		faded_list:reduce_alpha_in_rectangle(x, y, snap_to_device_pixel_boundary(faded_area.x + faded_area.width) - x, snap_to_device_pixel_boundary(faded_area.y + faded_area.height) - y, faded_area.fade_amount)
	end
	return faded_list, redrawn_rects
end

return M
