-- Arcs of circles through three points, as boards.board has them for lines that are a circular arc.
local boards = require("boards.board")

local M = {}

--: local Point = boards.Point

local abs, atan2, ceil, cos, max, pi, sin, sqrt = math.abs, math.atan2, math.ceil, math.cos, math.max, math.pi, math.sin, math.sqrt

-- How far the segments that an arc is drawn with may be from it, relative to its length: less than half a pixel if the arc is 4,000 pixels long.
local MAX_RELATIVE_DEVIATION = 1 / 8000
-- An arc that is flatter than this, relative to the distance between its ends, is a straight line.
local MIN_RELATIVE_BULGE = 0.0001

-- Returns how far `middle` is from the line between `first` and `last`. Positive: it's on the left of somebody who looks from `first` to
-- `last` on the board, whose y increases downwards.
function M.measure_arc_bulge(first, middle, last)
	--: is(first, Point); is(middle, Point); is(last, Point)
	--: returns(Number)
	local dx, dy = last.x - first.x, last.y - first.y
	local distance = sqrt(dx * dx + dy * dy)
	if distance == 0 then return 0 end
	return ((middle.x - first.x) * dy - (middle.y - first.y) * dx) / distance
end

-- Returns the middle of the arc between two points that has this bulge, as measure_arc_bulge returns it.
function M.find_arc_middle(first, last, bulge)
	--: is(first, Point); is(last, Point); is(bulge, Number)
	--: returns(Point)
	local dx, dy = last.x - first.x, last.y - first.y
	local distance = sqrt(dx * dx + dy * dy)
	local x, y = (first.x + last.x) / 2, (first.y + last.y) / 2
	if distance == 0 then return { x = x, y = y } end
	return { x = x + dy / distance * bulge, y = y - dx / distance * bulge }
end

-- Returns points along the arc that begins at `first`, goes through `middle` and ends at `last`, including these.
function M.list_arc_points(first, middle, last)
	--: is(first, Point); is(middle, Point); is(last, Point)
	--: returns(List(Point))
	local straight = { first, middle, last } --: is(straight, List(Point))
	local ax, ay, bx, by = middle.x - first.x, middle.y - first.y, last.x - first.x, last.y - first.y
	local cross, chord = 2 * (ax * by - ay * bx), sqrt(bx * bx + by * by)
	if abs(M.measure_arc_bulge(first, middle, last)) <= chord * MIN_RELATIVE_BULGE then return straight end
	local a, b = ax * ax + ay * ay, bx * bx + by * by
	local center_x, center_y = first.x + (by * a - ay * b) / cross, first.y + (ax * b - bx * a) / cross
	local radius = sqrt((first.x - center_x) ^ 2 + (first.y - center_y) ^ 2)
	local first_angle = atan2(first.y - center_y, first.x - center_x)
	-- From the first angle on, in the direction that reaches the middle before the end.
	local middle_turn = (atan2(middle.y - center_y, middle.x - center_x) - first_angle) % (2 * pi)
	local last_turn = (atan2(last.y - center_y, last.x - center_x) - first_angle) % (2 * pi)
	if middle_turn > last_turn then last_turn = last_turn - 2 * pi end
	-- A segment that covers the angle t is up to about radius * t^2 / 8 away from the arc.
	local segment_count = max(2, ceil(sqrt(abs(last_turn) / (8 * MAX_RELATIVE_DEVIATION))))
	local points = { first } --: is(points, List(Point))
	for i = 1, segment_count - 1 do
		local angle = first_angle + last_turn * i / segment_count
		points[#points + 1] = { x = center_x + radius * cos(angle), y = center_y + radius * sin(angle) }
	end
	points[#points + 1] = last
	return points
end

return M
