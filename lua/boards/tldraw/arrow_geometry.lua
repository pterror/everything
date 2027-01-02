-- Where an arrow of tldraw is drawn. Its file only says to which points of which shapes the ends are attached, and how far it is bent: it
-- is drawn up to the outlines of these shapes.
local boards = require("boards.board")
local circular_arcs = require("boards.circular_arcs")

local M = {}

--: local Point = boards.Point

local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt

-- attachment_point: Where the end would be if nothing was in front of it: inside the shape that it's attached to, or a free point.
-- shape_outline: Of the shape that it's attached to, without repeating the first corner. nil: the arrow isn't cut off at a shape.
-- gap_length: How far the end stays away from that outline.
--: ArrowEndGeometry = { attachment_point = Point, shape_outline = Optional(List(Point)), gap_length = Number }

-- The lengths along the path at which it crosses the outline.
local function list_crossings(path_points, path_lengths, outline)
	--: is(path_points, List(Point)); is(path_lengths, List(Number)); is(outline, List(Point))
	--: returns(List(Number))
	local crossings = {} --: is(crossings, List(Number))
	for i = 1, #path_points - 1 do
		local from, to, length_before = path_points[i], path_points[i + 1], path_lengths[i]
		if not from or not to or not length_before then break end
		local dx, dy = to.x - from.x, to.y - from.y
		local previous = outline[#outline]
		for _, corner in ipairs(outline) do
			if previous then
				local edge_x, edge_y = corner.x - previous.x, corner.y - previous.y
				local denominator = dx * edge_y - dy * edge_x
				if denominator ~= 0 then
					local along_path = ((previous.x - from.x) * edge_y - (previous.y - from.y) * edge_x) / denominator
					local along_edge = ((previous.x - from.x) * dy - (previous.y - from.y) * dx) / denominator
					if along_path >= 0 and along_path <= 1 and along_edge >= 0 and along_edge <= 1 then crossings[#crossings + 1] = length_before + along_path * sqrt(dx * dx + dy * dy) end
				end
			end
			previous = corner
		end
	end
	return crossings
end

local function find_nearest_number(numbers, wanted)
	--: is(numbers, List(Number)); is(wanted, Number)
	--: returns(Optional(Number))
	local nearest = nil --: is(nearest, Optional(Number))
	for _, number in ipairs(numbers) do if not nearest or abs(number - wanted) < abs(nearest - wanted) then nearest = number end end
	return nearest
end

-- Returns the two ends of a straight arrow, or three points of one that is the arc of a circle.
-- bulge: As circular_arcs.measure_arc_bulge returns it, of the arc between the attachment points. 0: the arrow is straight.
-- min_length: An arrow that would be shorter than this is drawn without the gaps.
function M.find_arrow_points(start_geometry, end_geometry, bulge, min_length)
	--: is(start_geometry, ArrowEndGeometry); is(end_geometry, ArrowEndGeometry); is(bulge, Number); is(min_length, Number)
	--: returns(List(Point))
	local first, last = start_geometry.attachment_point, end_geometry.attachment_point
	local path_points = { first, last } --: is(path_points, List(Point))
	if bulge ~= 0 then path_points = circular_arcs.list_arc_points(first, circular_arcs.find_arc_middle(first, last, bulge), last) end
	local path_lengths, total_length, previous = {}, 0, nil --: is(path_lengths, List(Number)); is(previous, Optional(Point))
	for i, point in ipairs(path_points) do
		if previous then total_length = total_length + sqrt((point.x - previous.x) ^ 2 + (point.y - previous.y) ^ 2) end
		path_lengths[i], previous = total_length, point
	end
	-- If a path leaves a shape more than once: a straight arrow is drawn between the shapes, and an arc begins a quarter along the way.
	local start_length, end_length = 0, total_length
	local start_outline, end_outline = start_geometry.shape_outline, end_geometry.shape_outline
	local start_crossing = start_outline and find_nearest_number(list_crossings(path_points, path_lengths, start_outline), bulge == 0 and total_length or total_length * 0.25)
	local end_crossing = end_outline and find_nearest_number(list_crossings(path_points, path_lengths, end_outline), bulge == 0 and 0 or total_length * 0.75)
	start_length, end_length = start_crossing or start_length, end_crossing or end_length
	-- The shapes overlap.
	if start_length >= end_length then start_length, end_length = 0, total_length end
	local start_gap, end_gap = start_crossing and start_geometry.gap_length or 0, end_crossing and end_geometry.gap_length or 0
	if end_length - start_length - start_gap - end_gap >= min_length then start_length, end_length = start_length + start_gap, end_length - end_gap end
	local function find_point_at(length)
		--: is(length, Number)
		--: returns(Point)
		for i = 1, #path_points - 1 do
			local from, to, from_length, to_length = path_points[i], path_points[i + 1], path_lengths[i], path_lengths[i + 1]
			if from and to and from_length and to_length and to_length > from_length and length <= to_length then
				local part = max(0, min(1, (length - from_length) / (to_length - from_length)))
				return { x = from.x + (to.x - from.x) * part, y = from.y + (to.y - from.y) * part }
			end
		end
		return last
	end
	if bulge == 0 then return { find_point_at(start_length), find_point_at(end_length) } end
	return { find_point_at(start_length), find_point_at((start_length + end_length) / 2), find_point_at(end_length) }
end

-- A rectangle around what an end is attached to. Of a free end: only its point.
--: ArrowEndBox = { box_left = Number, box_top = Number, box_right = Number, box_bottom = Number }

-- Returns the four points of an arrow with right angles between two boxes that lie beside or above each other, or nil for others.
-- start_point, end_point: Where the ends are attached. middle_fraction: How far the middle part is along the way, from 0 to 1.
-- start_gap, end_gap: How far the ends stay away from the boxes.
function M.find_right_angled_arrow_points(start_point, end_point, start_box, end_box, middle_fraction, start_gap, end_gap)
	--: is(start_point, Point); is(end_point, Point); is(start_box, ArrowEndBox); is(end_box, ArrowEndBox); is(middle_fraction, Number); is(start_gap, Number); is(end_gap, Number)
	--: returns(Optional(List(Point)))
	local distance_x, distance_y = max(end_box.box_left - start_box.box_right, start_box.box_left - end_box.box_right), max(end_box.box_top - start_box.box_bottom, start_box.box_top - end_box.box_bottom)
	if max(distance_x, distance_y) < start_gap + end_gap + 1 then return nil end
	local is_horizontal = distance_x >= distance_y
	local function find_route(start_low, start_high, end_low, end_high)
		--: is(start_low, Number); is(start_high, Number); is(end_low, Number); is(end_high, Number)
		--: returns(Number, Number, Number)
		local direction = end_low > start_high and 1 or -1
		local from, to = direction > 0 and start_high or start_low, direction > 0 and end_low or end_high
		return from + direction * start_gap, from + (to - from) * middle_fraction, to - direction * end_gap
	end
	if is_horizontal then
		local from, middle, to = find_route(start_box.box_left, start_box.box_right, end_box.box_left, end_box.box_right)
		return { { x = from, y = start_point.y }, { x = middle, y = start_point.y }, { x = middle, y = end_point.y }, { x = to, y = end_point.y } }
	end
	local from, middle, to = find_route(start_box.box_top, start_box.box_bottom, end_box.box_top, end_box.box_bottom)
	return { { x = start_point.x, y = from }, { x = start_point.x, y = middle }, { x = end_point.x, y = middle }, { x = end_point.x, y = to } }
end

return M
