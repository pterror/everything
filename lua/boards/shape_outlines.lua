-- The outlines of the shapes that are neither a rectangle, an ellipse nor a diamond (boards.board, ShapeKind), as points.
local boards = require("boards.board")

local M = {}

--: local Point = boards.Point

local abs, ceil, cos, max, min, pi, sin = math.abs, math.ceil, math.cos, math.max, math.min, math.pi, math.sin

-- How much of the smaller side the slanted parts of parallelograms, trapezoids and arrows take.
local SLANT = 0.38
-- Between the side of an arrow's shaft and that of its head, relative to the height of the head.
local SHAFT_INSET = 0.16
-- The approximate length of a cloud's bumps, how far they protrude relative to that, and the most that a cloud has, whatever its size.
local BUMP_LENGTH, BUMP_PROTRUSION, MIN_BUMP_COUNT, MAX_BUMP_COUNT = 70, 0.2, 6, 200
local POINTS_PER_BUMP, POINTS_PER_SEMICIRCLE, POINTS_PER_CURVE = 8, 24, 16
local CORNER_COUNTS = { triangle = 3, pentagon = 5, hexagon = 6, octagon = 8 } --: is(CORNER_COUNTS, Map(String, Number))
-- The four cubic Bézier curves of a heart: of each, two control points and the end. It starts at the bottom.
local HEART = {
	{ 0.375, 0.75, 0, 0.625, 0, 0.3 }, { 0, -0.08, 0.4625, -0.08, 0.5, 0.225 }, { 0.5375, -0.08, 1, -0.08, 1, 0.3 }, { 1, 0.625, 0.625, 0.75, 0.5, 1 },
} --: is(HEART, List(List(Number)))

local function points_from_coordinates(coordinates)
	--: is(coordinates, List(Number))
	--: returns(List(Point))
	local points = {} --: is(points, List(Point))
	for i = 1, #coordinates - 1, 2 do points[#points + 1] = { x = coordinates[i] or 0, y = coordinates[i + 1] or 0 } end
	return points
end

-- A polygon whose corners lie on an ellipse, the first at the top, stretched so that it fills the box.
-- inner_radius: where every second corner lies, relative to the others. nil: there are no such corners.
local function create_regular_polygon(corner_count, inner_radius, width, height)
	--: is(corner_count, Number); is(inner_radius, Optional(Number)); is(width, Number); is(height, Number)
	--: returns(List(Point))
	local points, step_count = {}, inner_radius and 2 * corner_count or corner_count --: is(points, List(Point))
	local left, right, top, bottom = 0, 0, 0, 0
	for i = 0, step_count - 1 do
		local angle, radius = 2 * pi * i / step_count - pi / 2, inner_radius and i % 2 == 1 and inner_radius or 1
		local x, y = radius * cos(angle), radius * sin(angle)
		points[#points + 1] = { x = x, y = y }
		left, right, top, bottom = min(left, x), max(right, x), min(top, y), max(bottom, y)
	end
	for _, point in ipairs(points) do point.x, point.y = (point.x - left) / (right - left) * width, (point.y - top) / (bottom - top) * height end
	return points
end

local function create_stadium(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(List(Point))
	local radius, points = min(width, height) / 2, {} --: is(points, List(Point))
	local is_wide = width > height
	local function add_semicircle(center_x, center_y, first_angle)
		--: is(center_x, Number); is(center_y, Number); is(first_angle, Number)
		--: returns()
		for i = 0, POINTS_PER_SEMICIRCLE do
			local angle = first_angle + pi * i / POINTS_PER_SEMICIRCLE
			points[#points + 1] = { x = center_x + radius * cos(angle), y = center_y + radius * sin(angle) }
		end
	end
	if is_wide then
		add_semicircle(width - radius, radius, -pi / 2)
		add_semicircle(radius, radius, pi / 2)
	else
		add_semicircle(radius, height - radius, 0)
		add_semicircle(radius, radius, pi)
	end
	return points
end

-- Returns the point at this distance along a stadium, clockwise, and the direction that leads out of the stadium there.
local function find_point_on_stadium(width, height, distance)
	--: is(width, Number); is(height, Number); is(distance, Number)
	--: returns(Point, Point)
	local radius = min(width, height) / 2
	local across, down, arc_length = width - 2 * radius, height - 2 * radius, pi * radius / 2
	-- From the left end of the upper side: each side, and the quarter of a circle after it. normal_x, normal_y: out of the side.
	local sides = {
		{ side_length = across, side_start_x = radius, side_start_y = 0, normal_x = 0, normal_y = -1, corner_center_x = width - radius, corner_center_y = radius },
		{ side_length = down, side_start_x = width, side_start_y = radius, normal_x = 1, normal_y = 0, corner_center_x = width - radius, corner_center_y = height - radius },
		{ side_length = across, side_start_x = width - radius, side_start_y = height, normal_x = 0, normal_y = 1, corner_center_x = radius, corner_center_y = height - radius },
		{ side_length = down, side_start_x = 0, side_start_y = height - radius, normal_x = -1, normal_y = 0, corner_center_x = radius, corner_center_y = radius },
	} --: is(sides, List({ side_length = Number, side_start_x = Number, side_start_y = Number, normal_x = Number, normal_y = Number, corner_center_x = Number, corner_center_y = Number }))
	local rest = distance
	for _, side in ipairs(sides) do
		if rest <= side.side_length then return { x = side.side_start_x - side.normal_y * rest, y = side.side_start_y + side.normal_x * rest }, { x = side.normal_x, y = side.normal_y } end
		rest = rest - side.side_length
		if rest <= arc_length and radius > 0 then
			local c, s = cos(rest / radius), sin(rest / radius)
			local normal = { x = side.normal_x * c - side.normal_y * s, y = side.normal_x * s + side.normal_y * c } --: is(normal, Point)
			return { x = side.corner_center_x + radius * normal.x, y = side.corner_center_y + radius * normal.y }, normal
		end
		rest = rest - arc_length
	end
	return { x = radius, y = 0 }, { x = 0, y = -1 }
end

local function create_cloud(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(List(Point))
	local function measure_perimeter(stadium_width, stadium_height)
		--: is(stadium_width, Number); is(stadium_height, Number)
		--: returns(Number)
		return pi * min(stadium_width, stadium_height) + 2 * abs(stadium_width - stadium_height)
	end
	local perimeter = measure_perimeter(width, height)
	local bump_count = min(MAX_BUMP_COUNT, max(MIN_BUMP_COUNT, ceil(perimeter / BUMP_LENGTH), ceil(perimeter / max(1, min(width, height)))))
	local protrusion = min(perimeter / bump_count * BUMP_PROTRUSION, width / 4, height / 4)
	local inner_width, inner_height = width - 2 * protrusion, height - 2 * protrusion
	local bump_length = measure_perimeter(inner_width, inner_height) / bump_count
	local points = {} --: is(points, List(Point))
	for bump = 0, bump_count - 1 do
		for i = 0, POINTS_PER_BUMP - 1 do
			local part = i / POINTS_PER_BUMP
			local point, normal = find_point_on_stadium(inner_width, inner_height, (bump + part) * bump_length)
			local outward = protrusion * sin(pi * part) ^ 0.6
			points[#points + 1] = { x = protrusion + point.x + normal.x * outward, y = protrusion + point.y + normal.y * outward }
		end
	end
	return points
end

local function create_heart(width, height)
	--: is(width, Number); is(height, Number)
	--: returns(List(Point))
	local points, x, y = {}, 0.5, 1 --: is(points, List(Point))
	for _, curve in ipairs(HEART) do
		local x1, y1, x2, y2, end_x, end_y = curve[1] or 0, curve[2] or 0, curve[3] or 0, curve[4] or 0, curve[5] or 0, curve[6] or 0
		for i = 1, POINTS_PER_CURVE do
			local t = i / POINTS_PER_CURVE
			local a, b, c, d = (1 - t) ^ 3, 3 * (1 - t) ^ 2 * t, 3 * (1 - t) * t ^ 2, t ^ 3
			points[#points + 1] = { x = (a * x + b * x1 + c * x2 + d * end_x) * width, y = (a * y + b * y1 + c * y2 + d * end_y) * height }
		end
		x, y = end_x, end_y
	end
	return points
end

local function mirror_points(points, mirroring, width, height)
	--: is(points, List(Point)); is(mirroring, Optional(boards.OutlineMirroring)); is(width, Number); is(height, Number)
	--: returns()
	for _, point in ipairs(points) do
		if mirroring == "horizontal" or mirroring == "both" then point.x = width - point.x end
		if mirroring == "vertical" or mirroring == "both" then point.y = height - point.y end
	end
end

-- Returns the corners of the shape's outline, from the top left corner of its box on. The first isn't repeated at the end.
-- nil for "rectangle", "ellipse", "diamond" and "sticky_note", which can be drawn without it.
function M.find_shape_outline(shape, width, height)
	--: is(shape, boards.Shape); is(width, Number); is(height, Number)
	--: returns(Optional(List(Point)))
	local kind, points = shape.shape, nil --: is(points, Optional(List(Point)))
	local corner_count = CORNER_COUNTS[kind]
	local slant, x, y = min(width, height) * SLANT, width * SHAFT_INSET, height * SHAFT_INSET
	if corner_count then points = create_regular_polygon(corner_count, nil, width, height)
	elseif kind == "star" then points = create_regular_polygon(5, 0.5, width, height)
	elseif kind == "stadium" then points = create_stadium(width, height)
	elseif kind == "cloud" then points = create_cloud(width, height)
	elseif kind == "heart" then points = create_heart(width, height)
	elseif kind == "crossed_box" or kind == "checked_box" then points = points_from_coordinates({ 0, 0, width, 0, width, height, 0, height })
	elseif kind == "trapezoid" then points = points_from_coordinates({ slant, 0, width - slant, 0, width, height, 0, height })
	elseif kind == "parallelogram_right" then points = points_from_coordinates({ slant, 0, width, 0, width - slant, height, 0, height })
	elseif kind == "parallelogram_left" then points = points_from_coordinates({ 0, 0, width - slant, 0, width, height, slant, height })
	elseif kind == "arrow_left" then points = points_from_coordinates({ slant, 0, slant, y, width, y, width, height - y, slant, height - y, slant, height, 0, height / 2 })
	elseif kind == "arrow_right" then points = points_from_coordinates({ 0, y, width - slant, y, width - slant, 0, width, height / 2, width - slant, height, width - slant, height - y, 0, height - y })
	elseif kind == "arrow_up" then points = points_from_coordinates({ width / 2, 0, width, slant, width - x, slant, width - x, height, x, height, x, slant, 0, slant })
	elseif kind == "arrow_down" then points = points_from_coordinates({ x, 0, width - x, 0, width - x, height - slant, width, height - slant, width / 2, height, 0, height - slant, x, height - slant })
	else return nil end
	if points then mirror_points(points, shape.outline_mirroring, width, height) end
	return points
end

-- Returns the lines inside the shape that belong to it, such as the check mark of a "checked_box".
function M.list_inner_lines(shape, width, height)
	--: is(shape, boards.Shape); is(width, Number); is(height, Number)
	--: returns(List(List(Point)))
	local lines = {} --: is(lines, List(List(Point)))
	if shape.shape == "crossed_box" then lines = { points_from_coordinates({ 0, 0, width, height }), points_from_coordinates({ width, 0, 0, height }) }
	elseif shape.shape == "checked_box" then
		local size = min(width, height) * 0.82
		local x, y = (width - size) / 2, (height - size) / 2
		lines = { points_from_coordinates({ x + size * 0.25, y + size * 0.52, x + size * 0.45, y + size * 0.82, x + size * 0.82, y + size * 0.22 }) }
	else return lines end
	for _, line in ipairs(lines) do mirror_points(line, shape.outline_mirroring, width, height) end
	return lines
end

-- Returns whether the point is inside the polygon with these corners.
function M.is_point_in_polygon(corners, x, y)
	--: is(corners, List(Point)); is(x, Number); is(y, Number)
	--: returns(Boolean)
	local is_inside, previous = false, corners[#corners]
	for _, corner in ipairs(corners) do
		if previous and (corner.y > y) ~= (previous.y > y) and x < (previous.x - corner.x) * (y - corner.y) / (previous.y - corner.y) + corner.x then is_inside = not is_inside end
		previous = corner
	end
	return is_inside
end

return M
