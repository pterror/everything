-- What else changes on a board (boards.board) when something does, as edits: lines go along with what they hold on to, and what is in a frame with that. The same for every kind of board.
--
--   changing.moved(board, places) -> edits. places: the new ones of some items, by id. A stroke, a line and the letters of a text grow with their place. A line that is moved without what it holds on to lets go of that
--   changing.removed(board, ids) -> edits: also the lines that hold on to them, unless the board can have lines without. What is in a frame stays
--   changing.with_inside(board, ids) -> ids: also what is in those that are a "group", and in the ones in these
--   changing.copies(board, ids, new_id, dx, dy) -> edits that add copies of these, so far away, and the ids of those. Lines hold on to the copies, if what they hold on to is copied too. Not of what is "unknown", as nobody here could write it
--   changing.frame_at(board, place, places) -> the id of the frame that the middle of this place is in, or nil. places: where some are now, by id; nil: all are where the board says
--   changing.reshaped(item, points, from, to) -> edits: a line with these points and ends, or a stroke. points: on the board, not from its place on
--   changing.line(id, from, to, look, text) -> an Item: a line with an arrow from one item to another
--   changing.boxed(points) -> the Place around them, and the points from its left upper corner on. changing.points(item) -> those of a line or a stroke, on the board
--   changing.middle(item) -> where the text in it is, around what: the middle of a shape, or of a line along its points
local boards = require("boards.board")
local circular_arcs = require("boards.circular_arcs")

local M = {}

--: local Board = boards.Board
--: local Item = boards.Item
--: local Place = boards.RotatedRectangle
--: local Point = boards.Point
--: local Edit = boards.Edit
--: local Line = boards.Line

local abs, cos, max, min, sin = math.abs, math.cos, math.max, math.min, math.sin

function M.boxed(points)
	--: is(points, List(Point))
	--: returns(Place, List(Point))
	local first, out = points[1] or { x = 0, y = 0 }, {} --: is(out, List(Point))
	local left, right, top, bottom = first.x, first.x, first.y, first.y
	for _, one in ipairs(points) do left, right, top, bottom = min(left, one.x), max(right, one.x), min(top, one.y), max(bottom, one.y) end
	for i, one in ipairs(points) do out[i] = { x = one.x - left, y = one.y - top } end
	return { x = left, y = top, width = right - left, height = bottom - top, turned_radians = 0 }, out
end

function M.get_absolute_points(item)
	--: is(item, Item)
	--: returns(List(Point))
	local what, place, out = item.content, item.rectangle, {} --: is(out, List(Point))
	for i, one in ipairs((what.discriminator == "line" or what.discriminator == "stroke") and what.relative_points or {}) do out[i] = { x = place.x + one.x, y = place.y + one.y } end
	return out
end

-- Returns the points between which a line or a stroke is drawn: those of get_absolute_points, or more along a circular arc. The curves of
-- lines with rounded corners aren't included.
function M.list_path_points(item)
	--: is(item, Item)
	--: returns(List(Point))
	local content, points = item.content, M.get_absolute_points(item)
	local first, middle, last = points[1], points[2], points[3]
	if content.discriminator == "line" and content.is_circular_arc and first and middle and last then return circular_arcs.list_arc_points(first, middle, last) end
	return points
end

function M.middle(item)
	--: is(item, Item)
	--: returns(Number, Number)
	local points, place = item.content.discriminator == "line" and M.get_absolute_points(item) or {}, item.rectangle
	local half = math.floor(#points / 2)
	local middle, before = points[half + 1], #points % 2 == 0 and points[half] or nil
	if not middle then return place.x + place.width / 2, place.y + place.height / 2 end
	if before then return (before.x + middle.x) / 2, (before.y + middle.y) / 2 end
	return middle.x, middle.y
end

local function turned(x, y, place, radians)
	--: is(x, Number); is(y, Number); is(place, Place); is(radians, Number)
	--: returns(Number, Number)
	if radians == 0 then return x, y end
	local middle_x, middle_y, c, s = place.x + place.width / 2, place.y + place.height / 2, cos(radians), sin(radians)
	local dx, dy = x - middle_x, y - middle_y
	return middle_x + dx * c - dy * s, middle_y + dx * s + dy * c
end

-- Where a point goes that belongs to something that gets another place.
local function carried(point, from, to)
	--: is(point, Point); is(from, Place); is(to, Place)
	--: returns(Point)
	local x, y = turned(point.x, point.y, from, -from.turned_radians)
	local across, down = from.width > 0 and to.width / from.width or 1, from.height > 0 and to.height / from.height or 1
	x, y = turned(to.x + (x - from.x) * across, to.y + (y - from.y) * down, to, to.turned_radians)
	return { x = x, y = y }
end

-- The points of a line after its ends have moved, so that what was level or upright still is. before: as they were.
local function square(points, before)
	--: is(points, List(Point)); is(before, List(Point))
	--: returns()
	local count = #points
	local function follow(at, by)
		--: is(at, Number); is(by, Number)
		--: returns()
		local one, was, other, other_was = points[at], before[at], points[at + by], before[at + by]
		if not one or not was or not other or not other_was then return end
		if abs(was.y - other_was.y) <= abs(was.x - other_was.x) then other.y = one.y else other.x = one.x end
	end
	if count > 2 then
		follow(1, 1)
		follow(count, -1)
	end
end

local function end_of(one, thing)
	--: is(one, boards.LineEnd); is(thing, Optional(String))
	--: returns(boards.LineEnd)
	return { connected_item_id = thing, has_arrow = one.has_arrow, is_aimed = thing ~= nil and one.is_aimed }
end

-- Returns the three points of an arc after some of them have moved: its middle point is again halfway between the ends. If only the ends
-- have moved, the arc is as far from the straight line between them as before.
local function keep_circular_arc(points, points_before)
	--: is(points, List(Point)); is(points_before, List(Point))
	--: returns(List(Point))
	local first, middle, last = points[1], points[2], points[3]
	local first_before, middle_before, last_before = points_before[1], points_before[2], points_before[3]
	if not first or not middle or not last or not first_before or not middle_before or not last_before then return points end
	local has_middle_moved = abs(middle.x - middle_before.x) + abs(middle.y - middle_before.y) > 0.001
	local have_ends_moved = abs(first.x - first_before.x) + abs(first.y - first_before.y) + abs(last.x - last_before.x) + abs(last.y - last_before.y) > 0.001
	local bulge = has_middle_moved and not have_ends_moved and circular_arcs.measure_arc_bulge(first, middle, last) or circular_arcs.measure_arc_bulge(first_before, middle_before, last_before)
	-- All of it was resized.
	if has_middle_moved and have_ends_moved then
		local was_long, is_long = (last_before.x - first_before.x) ^ 2 + (last_before.y - first_before.y) ^ 2, (last.x - first.x) ^ 2 + (last.y - first.y) ^ 2
		if was_long > 0 then bulge = bulge * (is_long / was_long) ^ 0.5 end
	end
	return { first, circular_arcs.find_arc_middle(first, last, bulge), last }
end

function M.reshaped(item, points, from, to)
	--: is(item, Item); is(points, List(Point)); is(from, Optional(boards.LineEnd)); is(to, Optional(boards.LineEnd))
	--: returns(List(Edit))
	local what, place, own = item.content, M.boxed(points)
	local new = nil --: is(new, Optional(boards.ItemContent))
	if what.discriminator == "line" then
		if what.is_circular_arc then place, own = M.boxed(keep_circular_arc(points, M.get_absolute_points(item))) end
		local line = boards.copy_line(what)
		line.relative_points, line.source_end, line.target_end = own, from or what.source_end, to or what.target_end
		new = line
	elseif what.discriminator == "stroke" then
		place.turned_radians = item.rectangle.turned_radians
		new = { discriminator = "stroke", relative_points = own, is_free = what.is_free }
	else return {} end
	if not new then return {} end
	return { { discriminator = "place", id = item.id, rectangle = place }, { discriminator = "what", id = item.id, content = new } }
end

local function set_last(points, new)
	--: is(points, List(Point)); is(new, Point)
	--: returns()
	local count = #points
	for i in ipairs(points) do if i == count then points[i] = new end end
end

function M.create_transform_edits(board, places)
	--: is(board, Board); is(places, Map(String, Place))
	--: returns(List(Edit))
	local out, numbers = {}, boards.numbers(board) --: is(out, List(Edit))
	local function item_at(id)
		--: is(id, Optional(String))
		--: returns(Optional(Item))
		return id and board.items[numbers[id] or 0] or nil
	end
	for _, item in ipairs(board.items) do
		local what, was, now = item.content, item.rectangle, places[item.id]
		if what.discriminator == "line" then
			local before, points = M.get_absolute_points(item), {} --: is(points, List(Point))
			for i, one in ipairs(before) do points[i] = now and carried(one, was, now) or { x = one.x, y = one.y } end
			local from_item, to_item = item_at(what.source_end.connected_item_id), item_at(what.target_end.connected_item_id)
			local from_now, to_now = from_item and places[from_item.id], to_item and places[to_item.id]
			local from, to, count = what.source_end, what.target_end, #points
			local first, last = before[1], before[count]
			if now then
				if from.connected_item_id and not from_now then from = end_of(from, nil) end
				if to.connected_item_id and not to_now then to = end_of(to, nil) end
			end
			if not first or not last or not now and not from_now and not to_now then continue end
			-- All of it moves by the same: it stays the same line, which is less to write, to undo and to draw.
			local dx, dy, is_same = nil, nil, now ~= nil or from_now ~= nil and to_now ~= nil --: is(dx, Optional(Number)); is(dy, Optional(Number)); is(is_same, Boolean)
			local function goes_along(old, new)
				--: is(old, Place); is(new, Optional(Place))
				--: returns()
				if not new then return end
				local x, y = new.x - old.x, new.y - old.y
				if abs(new.width - old.width) + abs(new.height - old.height) + abs(new.turned_radians - old.turned_radians) > 0.001 or dx and abs(x - dx) > 0.001 or dy and abs(y - dy) > 0.001 then is_same = false end
				dx, dy = dx or x, dy or y
			end
			goes_along(was, now)
			if from_item then goes_along(from_item.rectangle, from_now) end
			if to_item then goes_along(to_item.rectangle, to_now) end
			if is_same and dx and dy and from == what.source_end and to == what.target_end then
				out[#out + 1] = { discriminator = "place", id = item.id, rectangle = { x = was.x + dx, y = was.y + dy, width = was.width, height = was.height, turned_radians = was.turned_radians } }
				continue
			end
			-- With both ends its bends go along, as far as they moved together.
			if not now and from_item and to_item and from_now and to_now then
				local dx, dy = from_now.x - from_item.rectangle.x, from_now.y - from_item.rectangle.y
				if abs(to_now.x - to_item.rectangle.x - dx) < 0.01 and abs(to_now.y - to_item.rectangle.y - dy) < 0.01 then for i, one in ipairs(before) do points[i] = { x = one.x + dx, y = one.y + dy } end end
			end
			if from_item and from_now and from.connected_item_id then points[1] = carried(first, from_item.rectangle, from_now) end
			if to_item and to_now and to.connected_item_id then set_last(points, carried(last, to_item.rectangle, to_now)) end
			if count == 2 and from_item and to_item and (from.is_aimed or to.is_aimed) then
				local start, stop = boards.get_line_endpoints(from_now or from_item.rectangle, to_now or to_item.rectangle)
				if from.is_aimed then points[1] = start end
				if to.is_aimed then set_last(points, stop) end
			end
			if what.is_square then square(points, before) end
			for _, one in ipairs(M.reshaped(item, points, from, to)) do out[#out + 1] = one end
			continue
		end
		if not now then continue end
		out[#out + 1] = { discriminator = "place", id = item.id, rectangle = now }
		if now.width == was.width and now.height == was.height then continue end
		local across, down = was.width > 0 and now.width / was.width or 1, was.height > 0 and now.height / was.height or 1
		if what.discriminator == "stroke" then
			local points = {} --: is(points, List(Point))
			for i, one in ipairs(what.relative_points) do points[i] = { x = one.x * across, y = one.y * down } end
			out[#out + 1] = { discriminator = "what", id = item.id, content = { discriminator = "stroke", relative_points = points, is_free = what.is_free } }
		elseif what.discriminator == "text" then
			local look, size = item.style, item.style.text_size
			if size and not what.is_wrapped and boards.supports_feature(board, "text_size") then
				local new_style = boards.copy_item_style(look)
				new_style.text_size = size * down
				out[#out + 1] = { discriminator = "look", id = item.id, style = new_style }
			end
		else continue end
	end
	return out
end

function M.removed(board, ids)
	--: is(board, Board); is(ids, List(String))
	--: returns(List(Edit))
	local gone, out = {}, {} --: is(gone, Set(String)); is(out, List(Edit))
	for _, id in ipairs(ids) do gone[id] = true end
	for _, item in ipairs(board.items) do
		local what, frame = item.content, item.metadata.frame
		if gone[item.id] then out[#out + 1] = { discriminator = "remove", id = item.id } continue end
		local line = what.discriminator == "line" and what or nil
		if line then
			local from, to = line.source_end, line.target_end
			local lets_from, lets_to = from.connected_item_id ~= nil and gone[from.connected_item_id] == true, to.connected_item_id ~= nil and gone[to.connected_item_id] == true
			if lets_from or lets_to then
				if not boards.supports_feature(board, "free ends") then out[#out + 1] = { discriminator = "remove", id = item.id } continue end
				local new = boards.copy_line(line)
				new.source_end, new.target_end = lets_from and end_of(from, nil) or from, lets_to and end_of(to, nil) or to
				out[#out + 1] = { discriminator = "what", id = item.id, content = new }
			end
		end
		if frame and gone[frame] then
			local new_metadata = boards.copy_item_metadata(item.metadata)
			new_metadata.frame = nil
			out[#out + 1] = { discriminator = "belongs", id = item.id, metadata = new_metadata }
		end
	end
	return out
end

function M.list_ids_with_descendants(board, ids)
	--: is(board, Board); is(ids, List(String))
	--: returns(List(String))
	local has, out, frames = {}, {}, {} --: is(has, Set(String)); is(out, List(String)); is(frames, List(Item))
	local function add(item)
		--: is(item, Item)
		--: returns()
		if has[item.id] then return end
		has[item.id], out[#out + 1] = true, item.id
		local is_group = item.content.discriminator == "group"
		if is_group then frames[#frames + 1] = item end
	end
	local numbers, has_frames = boards.numbers(board), boards.supports_feature(board, "frames")
	for _, id in ipairs(ids) do
		local item = board.items[numbers[id] or 0]
		if item then add(item) end
	end
	local at = 1
	while at <= #frames do
		local frame = frames[at]
		at = at + 1
		if not frame then continue end
		local around = frame.rectangle
		for _, item in ipairs(board.items) do
			local own = item.rectangle
			-- A line goes along with what it holds on to.
			local is_inside = item.metadata.frame == frame.id or not has_frames and item.content.discriminator ~= "line" and own.x >= around.x and own.y >= around.y and own.x + own.width <= around.x + around.width and own.y + own.height <= around.y + around.height
			if is_inside then add(item) end
		end
	end
	return out
end

function M.frame_at(board, place, places)
	--: is(board, Board); is(place, Place); is(places, Optional(Map(String, Place)))
	--: returns(Optional(String))
	if not boards.supports_feature(board, "frames") then return nil end
	local x, y, frame = place.x + place.width / 2, place.y + place.height / 2, nil --: is(frame, Optional(String))
	for _, one in ipairs(board.items) do
		local is_frame = one.content.discriminator == "group"
		if not is_frame then continue end
		local at = places and places[one.id] or one.rectangle
		if x >= at.x and y >= at.y and x <= at.x + at.width and y <= at.y + at.height then frame = one.id end
	end
	return frame
end

function M.copies(board, ids, new_id, dx, dy)
	--: is(board, Board); is(ids, List(String)); is(new_id, Function({}, { String })); is(dx, Number); is(dy, Number)
	--: returns(List(Edit), List(String))
	local copied, groups, out, new = {}, {}, {}, {} --: is(copied, Map(String, String)); is(groups, Map(String, String)); is(out, List(Edit)); is(new, List(String))
	for _, id in ipairs(ids) do copied[id] = new_id() end
	for _, item in ipairs(board.items) do
		local id, place, what, own, own_groups = copied[item.id], item.rectangle, item.content, item.metadata, {} --: is(own_groups, List(String))
		local is_unknown = what.discriminator == "unknown"
		if not id or is_unknown then continue end
		local line, new_what = what.discriminator == "line" and what or nil, what --: is(new_what, boards.ItemContent)
		if line then
			local from, to = line.source_end.connected_item_id, line.target_end.connected_item_id
			local new_from, new_to = from and copied[from], to and copied[to]
			if (not new_from or not new_to) and not boards.supports_feature(board, "free ends") then continue end
			local copy = boards.copy_line(line)
			copy.source_end, copy.target_end = end_of(line.source_end, new_from), end_of(line.target_end, new_to)
			new_what = copy
		end
		for _, group in ipairs(own.groups) do
			local known = groups[group] or new_id()
			groups[group] = known
			own_groups[#own_groups + 1] = known
		end
		local new_metadata = boards.copy_item_metadata(own)
		new_metadata.groups, new_metadata.frame = own_groups, own.frame and (copied[own.frame] or own.frame)
		out[#out + 1] = { discriminator = "add", above_item_id = nil, item = { id = id, rectangle = { x = place.x + dx, y = place.y + dy, width = place.width, height = place.height, turned_radians = place.turned_radians }, style = item.style, content = new_what, metadata = new_metadata } }
		new[#new + 1] = id
	end
	return out, new
end

function M.line(id, from, to, look, text)
	--: is(id, String); is(from, Item); is(to, Item); is(look, boards.ItemStyle); is(text, Optional(String))
	--: returns(Item)
	local start, stop = boards.get_line_endpoints(from.rectangle, to.rectangle)
	local place, points = M.boxed({ start, stop })
	return { id = id, rectangle = place, style = look, metadata = { groups = {}, frame = nil, link = nil, is_locked = false },
		content = { discriminator = "line", relative_points = points, source_end = { connected_item_id = from.id, has_arrow = false, is_aimed = true }, target_end = { connected_item_id = to.id, has_arrow = true, is_aimed = true }, text = text, is_square = false } }
end

return M
