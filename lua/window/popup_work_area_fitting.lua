-- Fits popups into the work areas of the monitors, for display servers that don't do that, or only for one monitor.
--: local display_lists = require("draw.display_list")
--: local popups = require("window.popup")
local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max
--: local LogicalRect = display_lists.LogicalRect
--: local PopupPlacement = popups.PopupPlacement

local M = {}

-- Returns the anchor point with the offset, in logical pixels, relative to the parent.
function M.get_popup_anchor_point(placement, scale)
	--: is(placement, PopupPlacement); is(scale, Number)
	--: returns(Number, Number)
	local rect, anchor = placement.anchor_rect, placement.anchor
	local x = anchor:find("left") and rect.x or anchor:find("right") and rect.x + rect.width or rect.x + rect.width / 2
	local y = anchor:find("top") and rect.y or anchor:find("bottom") and rect.y + rect.height or rect.y + rect.height / 2
	return (x + (placement.offset_x or 0)) / scale, (y + (placement.offset_y or 0)) / scale
end

-- Returns the position before any constraint adjustment, in logical pixels, relative to the parent.
local function get_unconstrained_position(placement, width, height, scale)
	--: is(placement, PopupPlacement); is(width, Number); is(height, Number); is(scale, Number)
	--: returns(Number, Number)
	local gravity = placement.gravity
	local x, y = M.get_popup_anchor_point(placement, scale)
	return gravity:find("left") and x - width or gravity:find("right") and x or x - width / 2,
		gravity:find("top") and y - height or gravity:find("bottom") and y or y - height / 2
end

-- The alignments on the other side along one axis. Those that are missing are the same on both sides.
local MIRRORED_HORIZONTALLY = { left = "right", right = "left", top_left = "top_right", top_right = "top_left",
	bottom_left = "bottom_right", bottom_right = "bottom_left" }

local MIRRORED_VERTICALLY = { top = "bottom", bottom = "top", top_left = "bottom_left", bottom_left = "top_left",
	top_right = "bottom_right", bottom_right = "top_right" }

--: is(MIRRORED_HORIZONTALLY, Map(String, popups.PopupAlignment)); is(MIRRORED_VERTICALLY, Map(String, popups.PopupAlignment))

-- Returns the position in an area by the rules of xdg_positioner: on the other side of the anchor if it only fits there, then slid into the
-- area, each if the placement allows it. A popup that is larger than the area starts at the area's top left corner.
-- area: In logical pixels, relative to the window.
-- scale: The window's.
local function fit_into_area(placement, width, height, scale, area)
	--: is(placement, PopupPlacement); is(width, Number); is(height, Number); is(scale, Number); is(area, LogicalRect)
	--: returns(Number, Number)
	local adjustments = {} --: is(adjustments, Set(String))
	for _, name in ipairs(placement.constraint_adjustments or {}) do adjustments[name] = true end
	local x, y = get_unconstrained_position(placement, width, height, scale)
	local right, bottom = area.x + area.width, area.y + area.height
	if adjustments.flip_x and (x < area.x or x + width > right) then
		local flipped_x = get_unconstrained_position({ anchor_rect = placement.anchor_rect, device_width = placement.device_width,
			device_height = placement.device_height, anchor = MIRRORED_HORIZONTALLY[placement.anchor] or placement.anchor,
			gravity = MIRRORED_HORIZONTALLY[placement.gravity] or placement.gravity, offset_x = placement.offset_x,
			offset_y = placement.offset_y }, width, height, scale)
		if flipped_x >= area.x and flipped_x + width <= right then x = flipped_x end
	end
	if adjustments.flip_y and (y < area.y or y + height > bottom) then
		local _, flipped_y = get_unconstrained_position({ anchor_rect = placement.anchor_rect, device_width = placement.device_width,
			device_height = placement.device_height, anchor = MIRRORED_VERTICALLY[placement.anchor] or placement.anchor,
			gravity = MIRRORED_VERTICALLY[placement.gravity] or placement.gravity, offset_x = placement.offset_x,
			offset_y = placement.offset_y }, width, height, scale)
		if flipped_y >= area.y and flipped_y + height <= bottom then y = flipped_y end
	end
	if adjustments.slide_x then x = max(area.x, min(x, right - width)) end
	if adjustments.slide_y then y = max(area.y, min(y, bottom - height)) end
	return floor(x + 0.5), floor(y + 0.5)
end

-- Returns the work area that contains the point, or the nearest one.
function M.find_nearest_work_area(work_areas, x, y)
	--: is(work_areas, List(display_lists.LogicalRect)); is(x, Number); is(y, Number)
	--: returns(Optional(display_lists.LogicalRect))
	local nearest, least = nil, math.huge --: is(nearest, Optional(display_lists.LogicalRect))
	for _, area in ipairs(work_areas) do
		local dx, dy = max(area.x - x, x - area.x - area.width, 0), max(area.y - y, y - area.y - area.height, 0)
		local distance = dx * dx + dy * dy
		if distance < least then nearest, least = area, distance end
	end
	return nearest
end

-- Returns how much of a rectangle is in the work areas, which may overlap.
local function compute_covered_area(work_areas, x, y, width, height)
	--: is(work_areas, List(display_lists.LogicalRect)); is(x, Number); is(y, Number); is(width, Number); is(height, Number)
	--: returns(Number)
	local xs, ys = { x, x + width }, { y, y + height }
	for _, area in ipairs(work_areas) do
		for _, edge in ipairs({ area.x, area.x + area.width }) do if edge > x and edge < x + width then xs[#xs + 1] = edge end end
		for _, edge in ipairs({ area.y, area.y + area.height }) do if edge > y and edge < y + height then ys[#ys + 1] = edge end end
	end
	table.sort(xs)
	table.sort(ys)
	local covered = 0
	for i = 2, #xs do
		for j = 2, #ys do
			local left, right, top, bottom = xs[i - 1] or 0, xs[i] or 0, ys[j - 1] or 0, ys[j] or 0
			for _, area in ipairs(work_areas) do
				if left >= area.x and right <= area.x + area.width and top >= area.y and bottom <= area.y + area.height then
					covered = covered + (right - left) * (bottom - top)
					break
				end
			end
		end
	end
	return covered
end

-- Returns the position nearest to x, y at which as much as possible of a rectangle is in the work areas. Such a position always has its own
-- coordinate or an edge at an edge of a work area on each axis.
-- gravity: As in xdg_positioner, a slide along the x axis goes in this direction if that covers as much, so that a row continues beyond a
-- gap between monitors and doesn't turn back onto itself.
local function find_most_covered_position(work_areas, x, y, width, height, can_slide_x, can_slide_y, gravity)
	--: is(work_areas, List(display_lists.LogicalRect)); is(x, Number); is(y, Number); is(width, Number); is(height, Number)
	--: is(can_slide_x, Boolean); is(can_slide_y, Boolean); is(gravity, String)
	--: returns(Number, Number)
	local xs, ys = { x }, { y }
	for _, area in ipairs(work_areas) do
		if can_slide_x then xs[#xs + 1], xs[#xs + 2] = area.x, area.x + area.width - width end
		if can_slide_y then ys[#ys + 1], ys[#ys + 2] = area.y, area.y + area.height - height end
	end
	local best_x, best_y, most, least = x, y, -1, math.huge
	for _, other_x in ipairs(xs) do
		for _, other_y in ipairs(ys) do
			local covered, distance = compute_covered_area(work_areas, other_x, other_y, width, height), math.abs(other_x - x) + math.abs(other_y - y)
			-- Differences below half a pixel are rounding errors.
			if covered > most + 0.5 or covered > most - 0.5 and distance < least then best_x, best_y, most, least = other_x, other_y, covered, distance end
		end
	end
	local direction = gravity:find("right") and 1 or gravity:find("left") and -1 or 0
	if (best_x - x) * direction < 0 then
		local nearest = math.huge
		for _, other_x in ipairs(xs) do
			local distance = (other_x - x) * direction
			if distance > 0 and distance < nearest and compute_covered_area(work_areas, other_x, best_y, width, height) > most - 0.5 then best_x, nearest = other_x, distance end
		end
	end
	return best_x, best_y
end

-- Like fit_into_area, for a placement that can span monitors. The reserved part at the right only counts at the outer edges, because what
-- follows there is a popup of its own, which avoids a gap or a step between the monitors by itself.
function M.compute_popup_position_across_work_areas(placement, width, height, scale, work_areas)
	--: is(placement, PopupPlacement); is(width, Number); is(height, Number); is(scale, Number); is(work_areas, List(LogicalRect))
	--: returns(Number, Number)
	local adjustments = {} --: is(adjustments, Set(String))
	for _, name in ipairs(placement.constraint_adjustments or {}) do adjustments[name] = true end
	local can_slide_x, can_slide_y = adjustments.slide_x or false, adjustments.slide_y or false
	local x, y = get_unconstrained_position(placement, width, height, scale)
	local visible_width = max(1, width - floor((placement.reserved_right_device_width or 0) / scale))
	if can_slide_x then
		-- Use the outer edges at the height where the popup will be, because the monitors can differ there.
		local _, slid_y = find_most_covered_position(work_areas, x, y, visible_width, height, can_slide_x, can_slide_y, placement.gravity)
		local left, right = math.huge, -math.huge
		for _, area in ipairs(work_areas) do
			if area.y < slid_y + height and slid_y < area.y + area.height then
				left, right = min(left, area.x), max(right, area.x + area.width)
			end
		end
		if left < right then x = max(left, min(x, right - width)) end
	end
	x, y = find_most_covered_position(work_areas, x, y, visible_width, height, can_slide_x, can_slide_y, placement.gravity)
	return floor(x + 0.5), floor(y + 0.5)
end

-- Returns the position for a parent that is the window, in logical pixels.
function M.compute_popup_position_in_work_areas(placement, width, height, scale, work_areas)
	--: is(placement, PopupPlacement); is(width, Number); is(height, Number); is(scale, Number); is(work_areas, List(LogicalRect))
	--: returns(Number, Number)
	if placement.can_span_monitors and #work_areas > 1 then return M.compute_popup_position_across_work_areas(placement, width, height, scale, work_areas) end
	local area = M.find_nearest_work_area(work_areas, M.get_popup_anchor_point(placement, scale))
	if area then return fit_into_area(placement, width, height, scale, area) end
	local x, y = get_unconstrained_position(placement, width, height, scale)
	return floor(x + 0.5), floor(y + 0.5)
end

return M
