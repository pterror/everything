-- What of an arrow's record depends on the shapes that its ends are attached to: its ends, its bend, and the records that attach it.
local boards = require("boards.board")
local circular_arcs = require("boards.circular_arcs")
local dependent_edits = require("boards.dependent_edits")
local json_schema = require("net.json_schema")
local record_formats = require("boards.tldraw.record_formats")
local shape_field_changes = require("boards.tldraw.shape_field_changes")
local tldraw_file_reader = require("boards.tldraw.tldraw_file_reader")

local M = {}

--: local Fields = json_schema.Fields
--: local Item = boards.Item
--: local PlaneTransform = tldraw_file_reader.PlaneTransform
--: local Point = boards.Point
--: local RotatedRectangle = boards.RotatedRectangle
--: local TldrawShape = tldraw_file_reader.TldrawShape

local abs, acos, cos, max, min, pi, sin, sqrt, tan = math.abs, math.acos, math.cos, math.max, math.min, math.pi, math.sin, math.sqrt, math.tan

-- In pixels. Less comes from rounding.
local MIN_DISTANCE = 0.01

-- binding_record_number: The record that attached this end before. nil: there is none.
-- attached_shape_id: nil: the end isn't attached any more.
--: ArrowEndBindingChange = { bound_terminal_name = String, binding_record_number = Optional(Number), attached_shape_id = Optional(String), anchor_x = Number, anchor_y = Number, is_fixed_at_anchor = Boolean }
--: extends(ArrowEndBindingChange, tldraw_file_reader.ArrowEndAttachment)

-- Returns where a point is in a rectangle: 0 to 1 from its left to its right side and from its upper to its lower side.
local function find_anchor(rectangle, point)
	--: is(rectangle, RotatedRectangle); is(point, Point)
	--: returns(Number, Number)
	local dx, dy, c, s = point.x - rectangle.x - rectangle.width / 2, point.y - rectangle.y - rectangle.height / 2, cos(rectangle.turned_radians), sin(rectangle.turned_radians)
	return rectangle.width > 0 and (dx * c + dy * s) / rectangle.width + 0.5 or 0.5, rectangle.height > 0 and (dy * c - dx * s) / rectangle.height + 0.5 or 0.5
end
local function find_point_at_anchor(rectangle, anchor_x, anchor_y)
	--: is(rectangle, RotatedRectangle); is(anchor_x, Number); is(anchor_y, Number)
	--: returns(Point)
	local dx, dy, c, s = (anchor_x - 0.5) * rectangle.width, (anchor_y - 0.5) * rectangle.height, cos(rectangle.turned_radians), sin(rectangle.turned_radians)
	return { x = rectangle.x + rectangle.width / 2 + dx * c - dy * s, y = rectangle.y + rectangle.height / 2 + dx * s + dy * c }
end

-- Returns the bulge of the arc that goes from `first` to `last` and through any third point, or 0 if the three are on a line.
local function measure_bulge_through(first, point_between, last)
	--: is(first, Point); is(point_between, Point); is(last, Point)
	--: returns(Number)
	local ax, ay, bx, by = first.x - point_between.x, first.y - point_between.y, last.x - point_between.x, last.y - point_between.y
	local a, b, chord = sqrt(ax * ax + ay * ay), sqrt(bx * bx + by * by), sqrt((last.x - first.x) ^ 2 + (last.y - first.y) ^ 2)
	if a == 0 or b == 0 or chord == 0 then return 0 end
	local angle = acos(max(-1, min(1, (ax * bx + ay * by) / (a * b))))
	if angle < 1e-6 then return 0 end
	return chord / 2 * tan((pi - angle) / 2) * (circular_arcs.measure_arc_bulge(first, point_between, last) < 0 and -1 or 1)
end

-- transform: of the arrow's own coordinates, after the change. find_attachable_item(item_id): the item on the changed board, or nil if an
-- arrow can't be attached to it. shape_before: nil for a new arrow. get_shape_before(shape_id): of the file.
-- Returns the changed fields of "props", and the ends whose records have to change.
function M.create_arrow_changes(versions, item, transform, find_attachable_item, shape_before, get_shape_before)
	--: is(versions, Map(String, Number)); is(item, Item); is(transform, PlaneTransform); is(find_attachable_item, Function({ String }, { Optional(Item) })); is(shape_before, Optional(TldrawShape)); is(get_shape_before, Function({ String }, { Optional(TldrawShape) }))
	--: returns(Fields, List(ArrowEndBindingChange))
	local props, binding_changes = {}, {} --: is(props, Fields); is(binding_changes, List(ArrowEndBindingChange))
	local line, points = item.content, dependent_edits.get_absolute_points(item)
	if line.discriminator ~= "line" then return props, binding_changes end
	local arrow_before, item_before = shape_before and shape_before.tldraw_arrow, shape_before and shape_before.board_item
	local line_before = item_before and item_before.content.discriminator == "line" and item_before.content or nil
	local points_before = item_before and dependent_edits.get_absolute_points(item_before) or {}
	local has_binding_records = record_formats.has_binding_records(versions)
	local corner = { x = item.rectangle.x, y = item.rectangle.y } --: is(corner, Point)
	local first, last = points[1] or corner, points[#points] or corner
	local has_attached_item_moved, has_attachment_changed = false, false

	-- Returns the point that tldraw bends the arrow from: where the end is attached, or where it is.
	local function update_end(terminal_name, line_end, line_end_before, arrow_end_before, point, point_before)
		--: is(terminal_name, String); is(line_end, boards.LineEnd); is(line_end_before, Optional(boards.LineEnd)); is(arrow_end_before, Optional(tldraw_file_reader.TldrawArrowEnd)); is(point, Point); is(point_before, Optional(Point))
		--: returns(Point, RotatedRectangle)
		local attached_item_id = line_end.connected_item_id
		local attached_item = attached_item_id and find_attachable_item(attached_item_id)
		local point_rectangle = { x = point.x, y = point.y, width = 0, height = 0, turned_radians = 0 } --: is(point_rectangle, RotatedRectangle)
		local local_x, local_y = tldraw_file_reader.transform_point_back(transform, point.x, point.y)
		if attached_item and attached_item_id then
			local rectangle, anchor_x, anchor_y = attached_item.rectangle, 0.5, 0.5
			local attached_shape_before = get_shape_before("shape:" .. attached_item_id)
			local attached_item_before = attached_shape_before and attached_shape_before.board_item
			if not attached_item_before or not shape_field_changes.are_rectangles_equal(attached_item_before.rectangle, rectangle) then has_attached_item_moved = true end
			if not line_end.is_aimed then anchor_x, anchor_y = find_anchor(rectangle, point) end
			if arrow_end_before and line_end_before and point_before and attached_item_before and line_end_before.connected_item_id == attached_item_id and line_end_before.is_aimed == line_end.is_aimed then
				local anchor_x_before, anchor_y_before = find_anchor(attached_item_before.rectangle, point_before)
				local has_stayed = line_end.is_aimed or abs(anchor_x - anchor_x_before) * rectangle.width < MIN_DISTANCE and abs(anchor_y - anchor_y_before) * rectangle.height < MIN_DISTANCE
				if has_stayed then
					local is_precise = arrow_end_before.is_anchor_precise
					return find_point_at_anchor(rectangle, is_precise and arrow_end_before.anchor_x or 0.5, is_precise and arrow_end_before.anchor_y or 0.5), rectangle
				end
			end
			has_attachment_changed = true
			if has_binding_records then
				binding_changes[#binding_changes + 1] = { bound_terminal_name = terminal_name, binding_record_number = arrow_end_before and arrow_end_before.binding_record_number, attached_shape_id = "shape:" .. attached_item_id, anchor_x = anchor_x, anchor_y = anchor_y, is_fixed_at_anchor = not line_end.is_aimed }
				props[terminal_name] = record_formats.json_from_fields({ x = local_x, y = local_y })
			else props[terminal_name] = record_formats.create_old_attached_end(versions, "shape:" .. attached_item_id, anchor_x, anchor_y, not line_end.is_aimed) end
			return find_point_at_anchor(rectangle, anchor_x, anchor_y), rectangle
		end
		local is_attached_before = arrow_end_before ~= nil and arrow_end_before.attached_shape_id ~= nil
		if is_attached_before and arrow_end_before and point_before and line_end_before and not line_end_before.connected_item_id and abs(point.x - point_before.x) < MIN_DISTANCE and abs(point.y - point_before.y) < MIN_DISTANCE then
			-- It's attached to something that this program doesn't know.
			return point, point_rectangle
		end
		has_attachment_changed = has_attachment_changed or is_attached_before
		if is_attached_before or not arrow_end_before or abs(local_x - arrow_end_before.x) > MIN_DISTANCE or abs(local_y - arrow_end_before.y) > MIN_DISTANCE then
			props[terminal_name] = record_formats.create_free_arrow_end(versions, local_x, local_y)
			if is_attached_before and has_binding_records then binding_changes[#binding_changes + 1] = { bound_terminal_name = terminal_name, binding_record_number = arrow_end_before and arrow_end_before.binding_record_number, attached_shape_id = nil, anchor_x = 0.5, anchor_y = 0.5, is_fixed_at_anchor = false } end
		end
		return point, point_rectangle
	end
	local start_anchor, start_rectangle = update_end("start", line.source_end, line_before and line_before.source_end, arrow_before and arrow_before.arrow_start_end, first, points_before[1])
	local end_anchor, end_rectangle = update_end("end", line.target_end, line_before and line_before.target_end, arrow_before and arrow_before.arrow_target_end, last, points_before[#points_before])

	local was_square = line_before ~= nil and line_before.is_square
	local can_be_square = record_formats.has_shape_field(versions, "arrow", "kind")
	if can_be_square and (line_before and was_square ~= line.is_square or not line_before and line.is_square) then props.kind = line.is_square and "elbow" or "arc" end
	local has_path_changed = not line_before or #points ~= #points_before
	for i, point in ipairs(line.relative_points) do
		local other = line_before and line_before.relative_points[i]
		if not other or abs(other.x - point.x) > MIN_DISTANCE or abs(other.y - point.y) > MIN_DISTANCE then has_path_changed = true end
	end
	local second, third = points[2], points[3]
	if line.is_square then
		-- When a shape at one end has moved, tldraw puts the middle part where it belongs.
		if can_be_square and has_path_changed and (not has_attached_item_moved or not line_before) and #points == 4 and second and third then
			local is_horizontal = abs(second.y - first.y) < MIN_DISTANCE
			local function find_middle_fraction(start_low, start_length, end_low, end_length, middle)
				--: is(start_low, Number); is(start_length, Number); is(end_low, Number); is(end_length, Number); is(middle, Number)
				--: returns(Number)
				local is_ascending = end_low > start_low + start_length
				local from, to = is_ascending and start_low + start_length or start_low, is_ascending and end_low or end_low + end_length
				return from == to and 0.5 or max(0, min(1, (middle - from) / (to - from)))
			end
			if is_horizontal then props.elbowMidPoint = find_middle_fraction(start_rectangle.x, start_rectangle.width, end_rectangle.x, end_rectangle.width, second.x)
			else props.elbowMidPoint = find_middle_fraction(start_rectangle.y, start_rectangle.height, end_rectangle.y, end_rectangle.height, second.y) end
		end
		return props, binding_changes
	end
	if line.is_circular_arc and #points == 3 and second then
		local middle_before = line_before and line_before.is_circular_arc and points_before[2]
		local first_before, last_before = points_before[1], points_before[3]
		local bulge = circular_arcs.measure_arc_bulge(first, second, last)
		if not has_attachment_changed and middle_before and first_before and last_before and abs(circular_arcs.measure_arc_bulge(first_before, middle_before, last_before) - bulge) < MIN_DISTANCE then return props, binding_changes end
		props.bend = -measure_bulge_through(start_anchor, second, end_anchor)
	elseif line_before and line_before.is_circular_arc then props.bend = 0 end
	return props, binding_changes
end

return M
