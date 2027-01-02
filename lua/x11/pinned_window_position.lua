-- Where a pinned window is on its monitor, and the space that it keeps free of other windows. All rectangles are in device pixels of the
-- root window.
local popups = require("window.popup")
local window_roles = require("window.window_role")

local floor, max = math.floor, math.max

--: local DeviceRect = popups.DeviceRect
--: local PinnedWindow = window_roles.PinnedWindow

local M = {}

local NO_GAPS = { top = 0, right = 0, bottom = 0, left = 0 } --: is(NO_GAPS, window_roles.EdgeGaps)

local function round(number)
	--: is(number, Number)
	--: returns(Number)
	return floor(number + 0.5)
end

-- Returns the start and the size on one axis.
local function place_on_axis(area_start, area_size, size, gap_before, gap_after, is_at_start, is_at_end)
	--: is(area_start, Number); is(area_size, Number); is(size, Number); is(gap_before, Number); is(gap_after, Number)
	--: is(is_at_start, Boolean); is(is_at_end, Boolean)
	--: returns(Number, Number)
	if is_at_start and is_at_end then return area_start + gap_before, max(1, area_size - gap_before - gap_after) end
	if is_at_start then return area_start + gap_before, size end
	if is_at_end then return area_start + area_size - gap_after - size, size end
	return area_start + round((area_size - size) / 2), size
end

-- area: The part of the monitor that the window is attached to.
-- logical_width, logical_height: The size on the axes where the edges don't determine it.
function M.compute_pinned_rect(pinned, area, logical_width, logical_height, scale)
	--: is(pinned, PinnedWindow); is(area, DeviceRect); is(logical_width, Number); is(logical_height, Number); is(scale, Number)
	--: returns(DeviceRect)
	local edges, gaps = pinned.edges, pinned.gaps or NO_GAPS
	local x, width = place_on_axis(area.x, area.width, max(1, round(logical_width * scale)), round(gaps.left * scale), round(gaps.right * scale),
		edges.left, edges.right)
	local y, height = place_on_axis(area.y, area.height, max(1, round(logical_height * scale)), round(gaps.top * scale),
		round(gaps.bottom * scale), edges.top, edges.bottom)
	return { x = x, y = y, width = width, height = height }
end

-- Returns the 12 values of _NET_WM_STRUT_PARTIAL: the space kept free at the left, right, top and bottom of the whole screen, then the start
-- and end of each. Returns nil if the window doesn't keep space free.
-- pinned_rect, area: As in compute_pinned_rect.
function M.compute_reserved_space(pinned, pinned_rect, area, screen_width_px, screen_height_px, scale)
	--: is(pinned, PinnedWindow); is(pinned_rect, DeviceRect); is(area, DeviceRect); is(screen_width_px, Number); is(screen_height_px, Number)
	--: is(scale, Number)
	--: returns(Optional(List(Number)))
	local mode, edge = pinned.reserved_space_mode, window_roles.find_reservable_edge(pinned)
	if mode.discriminator ~= "keeps free" or not edge then return nil end
	local is_horizontal = edge == "left" or edge == "right"
	local thickness = mode.reserved_size and round(mode.reserved_size * scale) or is_horizontal and pinned_rect.width or pinned_rect.height
	local gaps, values = pinned.gaps or NO_GAPS, {} --: is(values, List(Number))
	for index = 1, 12 do values[index] = 0 end
	if edge == "left" then
		values[1] = area.x + round(gaps.left * scale) + thickness
	elseif edge == "right" then
		values[2] = screen_width_px - area.x - area.width + round(gaps.right * scale) + thickness
	elseif edge == "top" then
		values[3] = area.y + round(gaps.top * scale) + thickness
	else
		values[4] = screen_height_px - area.y - area.height + round(gaps.bottom * scale) + thickness
	end
	local range_index = ({ left = 5, right = 7, top = 9, bottom = 11 })[edge] or 5
	local range_start, range_size = pinned_rect.x, pinned_rect.width
	if is_horizontal then range_start, range_size = pinned_rect.y, pinned_rect.height end
	values[range_index], values[range_index + 1] = range_start, range_start + range_size - 1
	return values
end

return M
