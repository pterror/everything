-- Writes a changed board (boards.board) into the text of the .tldr file that it was read from (boards.tldraw.tldraw_file_reader). Only what
-- differs is written, in the version of the format that the file has. Everything else stays as it is, byte by byte.
--
-- A board has the place of each item on the plane, but a shape's place is relative to its parent, as are its opacity and its lock. So first
-- it's decided which parent each shape has, and then, from the pages inwards, what each shape needs for the item to come out as wanted.
local arrow_changes = require("boards.tldraw.arrow_changes")
local boards = require("boards.board")
local dependent_edits = require("boards.dependent_edits")
local hash = require("web.hash")
local json = require("web.json")
local json_items = require("boards.json_items")
local json_places = require("boards.json_places")
local json_schema = require("net.json_schema")
local record_formats = require("boards.tldraw.record_formats")
local shape_field_changes = require("boards.tldraw.shape_field_changes")
local shape_order = require("boards.tldraw.shape_order")
local tldraw_file_reader = require("boards.tldraw.tldraw_file_reader")
local tldraw_styles = require("boards.tldraw.tldraw_styles")

local M = {}

--: local Fields = json_schema.Fields
--: local Item = boards.Item
--: local PlaneTransform = tldraw_file_reader.PlaneTransform
--: local TldrawShape = tldraw_file_reader.TldrawShape

local abs, cos, max, min, pi, sin = math.abs, math.cos, math.max, math.min, math.pi, math.sin

local SHAPE_ID_PREFIX = "shape:"
-- Smaller differences come from rounding.
local MIN_ANGLE_DIFFERENCE, MIN_OPACITY_DIFFERENCE = 1e-8, 1e-6
local PAGE_TRANSFORM = { plane_origin_x = 0, plane_origin_y = 0, plane_rotation_radians = 0 } --: is(PAGE_TRANSFORM, PlaneTransform)

-- A shape of the changed board.
-- shape_before: nil if it's new. changed_board_item: nil for groups, and for shapes that the board doesn't have as items.
-- wanted_transform: On the page. nil: it moves along with its parent.
-- frontmost_item_number: Of its items, the greatest number on the board. nil: it has none.
-- record_fields: What changes of its record besides "props". For a new shape, all there is, including "props".
--: ShapeAfter = {
--:   shape_id = String, tldraw_shape_type = String, shape_before = Optional(TldrawShape), changed_board_item = Optional(Item), parent_record_id = String, wanted_transform = Optional(PlaneTransform), frontmost_item_number = Optional(Number),
--:   record_fields = Fields, changed_shape_props = json_places.ObjectChange,
--: }
--: extends(ShapeAfter, tldraw_file_reader.TldrawShapeIdentity)

local function get_angle_difference(a, b)
	--: is(a, Number); is(b, Number)
	--: returns(Number)
	return abs((a - b + pi) % (2 * pi) - pi)
end
local function is_length_different(a, b)
	--: is(a, Number); is(b, Number)
	--: returns(Boolean)
	return abs(a - b) > shape_field_changes.MIN_LENGTH_DIFFERENCE
end

-- Returns whether two items are on the same page and in the same groups and frame.
local function have_same_parents(a, b)
	--: is(a, boards.ItemMetadata); is(b, boards.ItemMetadata)
	--: returns(Boolean)
	if a.groups ~= b.groups then
		if #a.groups ~= #b.groups then return false end
		for i, group_id in ipairs(a.groups) do if group_id ~= b.groups[i] then return false end end
	end
	return a.frame == b.frame and a.containing_board_page_id == b.containing_board_page_id
end

-- Returns the transform with which a box comes to lie on the item's rectangle.
local function transform_from_rectangle(rectangle, box_x, box_y)
	--: is(rectangle, boards.RotatedRectangle); is(box_x, Number); is(box_y, Number)
	--: returns(PlaneTransform)
	local to_center_x, to_center_y, c, s = box_x + rectangle.width / 2, box_y + rectangle.height / 2, cos(rectangle.turned_radians), sin(rectangle.turned_radians)
	return {
		plane_origin_x = rectangle.x + rectangle.width / 2 - to_center_x * c + to_center_y * s, plane_origin_y = rectangle.y + rectangle.height / 2 - to_center_x * s - to_center_y * c,
		plane_rotation_radians = rectangle.turned_radians,
	}
end

-- Returns the text of the file with this board, or nil and why it can't be written. content: what `file` was read from.
-- create_random_bytes(count): for the ids of new records.
function M.write_tldraw_file(content, file, board, create_random_bytes, pause_function)
	--: is(content, String); is(file, tldraw_file_reader.TldrawFile); is(board, boards.Board); is(create_random_bytes, Function({ Number }, { String })); is(pause_function, Optional(Function({}, {})))
	--: returns(Optional(String), Optional(String))
	local pause, versions, shapes_before = pause_function or function() end, file.format_versions, file.shapes_by_id
	local record_list = file.json_root.fields.records
	if not record_list then return nil, "it isn't a tldraw file" end
	local first_page = file.tldraw_pages[1]
	local first_page_id, is_page_id = first_page and first_page.page_record_id or "", {} --: is(is_page_id, Set(String))
	for _, page in ipairs(file.tldraw_pages) do is_page_id[page.page_record_id] = true end

	local function read_record(record_number)
		--: is(record_number, Number)
		--: returns(Fields)
		local place = record_list.items[record_number]
		return place and json_schema.fields_from_json(json.parse(content:sub(place.from_byte, place.to_byte))) or {}
	end
	local function read_props(shape)
		--: is(shape, TldrawShape)
		--: returns(Fields)
		return json_schema.fields_from_json(read_record(shape.record_numbers[#shape.record_numbers] or 0).props) or {}
	end

	-- Which shapes there are ---------------------------------------------------------------------------------------

	local items_by_shape_id, shapes_after, shape_ids_after = {}, {}, {} --: is(items_by_shape_id, Map(String, Item)); is(shapes_after, Map(String, ShapeAfter)); is(shape_ids_after, List(String))
	for _, item in ipairs(board.items) do items_by_shape_id[SHAPE_ID_PREFIX .. item.id] = item end
	local function add_shape(shape_id, tldraw_shape_type, item, parent_id)
		--: is(shape_id, String); is(tldraw_shape_type, String); is(item, Optional(Item)); is(parent_id, String)
		--: returns(ShapeAfter)
		local shape = {
			shape_id = shape_id, tldraw_shape_type = tldraw_shape_type, shape_before = shapes_before[shape_id], changed_board_item = item, parent_record_id = parent_id, wanted_transform = nil, frontmost_item_number = nil,
			record_fields = {}, changed_shape_props = { replaced_fields = {}, removed_field_names = {} },
		} --: is(shape, ShapeAfter)
		shapes_after[shape_id], shape_ids_after[#shape_ids_after + 1] = shape, shape_id
		return shape
	end
	local function find_page_id(metadata)
		--: is(metadata, boards.ItemMetadata)
		--: returns(String)
		local page_id = metadata.containing_board_page_id
		return page_id and is_page_id[page_id] and page_id or first_page_id
	end
	-- Returns the shape id of a group of items, or nil if something else has this id.
	local function find_group_shape_id(group_id)
		--: is(group_id, String)
		--: returns(Optional(String))
		local shape_id = SHAPE_ID_PREFIX .. group_id
		local shape_before = shapes_before[shape_id]
		if items_by_shape_id[shape_id] or shape_before and shape_before.tldraw_shape_type ~= "group" then return nil end
		return shape_id
	end

	-- What the items say about the groups: each group is in the next one of an item's list. Where items disagree, it's directly on the page.
	local group_parent_ids, group_page_ids = {}, {} --: is(group_parent_ids, Map(String, String)); is(group_page_ids, Map(String, String))
	local function find_wanted_parent_id(item)
		--: is(item, Item)
		--: returns(String)
		local metadata, page_id = item.metadata, find_page_id(item.metadata)
		local frame_shape_id = metadata.frame and SHAPE_ID_PREFIX .. metadata.frame or ""
		local frame_item, is_group_of_frame = items_by_shape_id[frame_shape_id], {} --: is(is_group_of_frame, Set(String))
		local is_in_frame = frame_item ~= nil and frame_item ~= item and frame_item.content.discriminator == "group" and find_page_id(frame_item.metadata) == page_id
		if is_in_frame and frame_item then for _, group_id in ipairs(frame_item.metadata.groups) do is_group_of_frame[group_id] = true end end
		local parent_id, inner_group_id = nil, nil --: is(parent_id, Optional(String)); is(inner_group_id, Optional(String))
		local function set_parent(outer_id)
			--: is(outer_id, String)
			--: returns()
			if inner_group_id then
				local other_parent_id = group_parent_ids[inner_group_id]
				group_parent_ids[inner_group_id] = (not other_parent_id or other_parent_id == outer_id) and outer_id or group_page_ids[inner_group_id] or page_id
			else parent_id = outer_id end
		end
		for _, group_id in ipairs(metadata.groups) do
			local group_shape_id = find_group_shape_id(group_id)
			if is_group_of_frame[group_id] then break end
			if not group_shape_id or group_shape_id == inner_group_id then continue end
			group_page_ids[group_shape_id] = group_page_ids[group_shape_id] or page_id
			set_parent(group_shape_id)
			inner_group_id = group_shape_id
		end
		set_parent(is_in_frame and frame_shape_id or page_id)
		return parent_id or page_id
	end
	for _, item in ipairs(board.items) do
		pause()
		local shape_id = SHAPE_ID_PREFIX .. item.id
		local shape_before = shapes_before[shape_id]
		local item_before, tldraw_shape_type = shape_before and shape_before.board_item, shape_field_changes.find_tldraw_shape_type(item)
		if shape_before and item_before and item_before.content.discriminator == item.content.discriminator and (item.content.discriminator == "unknown" or item.content.discriminator == "address") then tldraw_shape_type = shape_before.tldraw_shape_type end
		if not tldraw_shape_type then return nil, item.content.discriminator == "text" and "tldraw has no Markdown text" or ("tldraw has no %s"):format(item.content.discriminator) end
		local parent_id = find_wanted_parent_id(item)
		local parent_id_before = shape_before and shape_before.parent_record_id or ""
		local parent_before = shapes_before[parent_id_before]
		-- Shapes can also have parents that the board doesn't show as such.
		if shape_before and item_before and have_same_parents(item_before.metadata, item.metadata) and (not parent_before or not parent_before.board_item or items_by_shape_id[parent_id_before]) then parent_id = parent_id_before end
		local content_after = item.content
		local address = content_after.discriminator == "address" and content_after.address or nil
		if address and not shape_field_changes.is_storable_address(address) then
			local is_old = item_before ~= nil and item_before.content.discriminator == "address" and item_before.content.address == address
			if not is_old then return nil, "tldraw can't store the address " .. address end
		end
		local stroke = content_after.discriminator == "stroke" and content_after or nil
		if stroke and #stroke.relative_points == 0 then return nil, "a stroke needs points" end
		add_shape(shape_id, tldraw_shape_type, item, parent_id)
	end
	-- Shapes that the board doesn't have as items go along with the one that contains them.
	local group_ids = {} --: is(group_ids, List(String))
	for shape_id, shape_before in pairs(shapes_before) do
		local placement = shape_before.page_placement
		if not placement or shape_before.board_item then continue end
		if shape_before.tldraw_shape_type == "group" then group_ids[#group_ids + 1] = shape_id continue end
		local parent_before = shapes_before[shape_before.parent_record_id]
		if not parent_before or not parent_before.board_item or items_by_shape_id[shape_before.parent_record_id] then add_shape(shape_id, shape_before.tldraw_shape_type, nil, shape_before.parent_record_id) end
	end
	for group_id in pairs(group_parent_ids) do if not shapes_before[group_id] then group_ids[#group_ids + 1] = group_id end end
	table.sort(group_ids)
	local is_group_id, is_group_kept = {}, {} --: is(is_group_id, Set(String)); is(is_group_kept, Set(String))
	for _, group_id in ipairs(group_ids) do is_group_id[group_id] = true end
	local function find_group_parent_id(group_id)
		--: is(group_id, String)
		--: returns(String)
		local shape_before = shapes_before[group_id]
		local parent_id = group_parent_ids[group_id] or shape_before and shape_before.parent_record_id or first_page_id
		if is_page_id[parent_id] or is_group_id[parent_id] or shapes_after[parent_id] then return parent_id end
		return shape_before and shape_before.page_placement and shape_before.page_placement.containing_page_record_id or first_page_id
	end
	local function keep_groups_around(shape_id)
		--: is(shape_id, String)
		--: returns()
		while is_group_id[shape_id] and not is_group_kept[shape_id] do
			is_group_kept[shape_id] = true
			shape_id = find_group_parent_id(shape_id)
		end
	end
	for _, shape_id in ipairs(shape_ids_after) do
		local shape = shapes_after[shape_id]
		if shape then keep_groups_around(shape.parent_record_id) end
	end
	for _, group_id in ipairs(group_ids) do
		-- A group that was empty before isn't this change's business.
		if shapes_before[group_id] and not file.shape_ids_by_parent_id[group_id] then is_group_kept[group_id] = true end
		if is_group_kept[group_id] then add_shape(group_id, "group", nil, find_group_parent_id(group_id)) end
	end

	-- What changes of each shape by itself ----------------------------------------------------------------------------

	local new_asset_records, asset_ids = {}, {} --: is(new_asset_records, List(Fields)); is(asset_ids, Map(String, String))
	local function find_image_asset_id(picture, rectangle)
		--: is(picture, boards.Picture); is(rectangle, boards.RotatedRectangle)
		--: returns(Optional(String))
		local address, crop = picture.address, picture.crop
		if not address or not address:find("^data:image/") then return nil end
		local asset_id = file.asset_id_by_content[address] or asset_ids[address]
		if asset_id then return asset_id end
		local new_asset_id = "asset:" .. hash.hex_from_bytes(hash.sha256(address)):sub(1, 40)
		asset_ids[address], new_asset_records[#new_asset_records + 1] = new_asset_id, record_formats.create_image_asset_record(versions, new_asset_id, address, crop and crop.of_width or rectangle.width, crop and crop.of_height or rectangle.height)
		return new_asset_id
	end
	local function find_attachable_item(item_id)
		--: is(item_id, String)
		--: returns(Optional(Item))
		local item = items_by_shape_id[SHAPE_ID_PREFIX .. item_id]
		return item and item.content.discriminator ~= "line" and item or nil
	end
	local function is_attachment_lost(item)
		--: is(item, Item)
		--: returns(Boolean)
		local line = item.content
		if line.discriminator ~= "line" then return false end
		local source_id, target_id = line.source_end.connected_item_id, line.target_end.connected_item_id
		return source_id ~= nil and not find_attachable_item(source_id) or target_id ~= nil and not find_attachable_item(target_id)
	end
	--: ArrowBindingChange = { changed_arrow_id = String, end_change = arrow_changes.ArrowEndBindingChange }
	local arrow_binding_changes = {} --: is(arrow_binding_changes, List(ArrowBindingChange))
	for _, shape_id in ipairs(shape_ids_after) do
		local shape = shapes_after[shape_id]
		local item, shape_before = shape and shape.changed_board_item, shape and shape.shape_before
		if not shape or not item then continue end
		pause()
		local item_before, placement_before = shape_before and shape_before.board_item, shape_before and shape_before.page_placement
		local transform_before = placement_before and placement_before.transform_to_page
		shape.wanted_transform = transform_before
		if item == item_before and not is_attachment_lost(item) then continue end
		local is_same_type = shape_before ~= nil and item_before ~= nil and shape_before.tldraw_shape_type == shape.tldraw_shape_type
		local item_content, content_before, image_asset_id = item.content, item_before and item_before.content, nil --: is(image_asset_id, Optional(String))
		local picture = item_content.discriminator == "picture" and item_content or nil
		local picture_before = content_before and content_before.discriminator == "picture" and content_before or nil
		if picture and not (picture_before and picture_before.address == picture.address) then image_asset_id = find_image_asset_id(picture, item.rectangle) end
		local props_before = shape_before and is_same_type and read_props(shape_before) or {}
		local field_changes = shape_field_changes.create_shape_field_changes(versions, shape.tldraw_shape_type, item, shape_before, props_before, image_asset_id)
		shape.changed_shape_props = field_changes.prop_changes
		if item_content.discriminator == "line" then
			local rectangle, rectangle_before = item.rectangle, item_before and item_before.rectangle
			local transform = transform_before or { plane_origin_x = rectangle.x, plane_origin_y = rectangle.y, plane_rotation_radians = 0 } --: is(transform, PlaneTransform)
			if rectangle_before and transform_before and is_same_type then
				local points, points_before, has_same_path = dependent_edits.get_absolute_points(item), dependent_edits.get_absolute_points(item_before or item), true
				local dx, dy = rectangle.x - rectangle_before.x, rectangle.y - rectangle_before.y
				for i, point in ipairs(points) do
					local point_before = points_before[i]
					if not point_before or is_length_different(point.x - dx, point_before.x) or is_length_different(point.y - dy, point_before.y) then has_same_path = false end
				end
				if has_same_path and #points == #points_before then transform = { plane_origin_x = transform_before.plane_origin_x + dx, plane_origin_y = transform_before.plane_origin_y + dy, plane_rotation_radians = transform_before.plane_rotation_radians } end
			end
			shape.wanted_transform = transform
			local fields, end_changes = arrow_changes.create_arrow_changes(versions, item, transform, find_attachable_item, is_same_type and shape_before or nil, function(id) return shapes_before[id] end)
			for name, value in pairs(fields) do shape.changed_shape_props.replaced_fields[name] = value end
			for _, end_change in ipairs(end_changes) do arrow_binding_changes[#arrow_binding_changes + 1] = { changed_arrow_id = shape_id, end_change = end_change } end
		elseif not transform_before or not is_same_type or not shape_before or not item_before or not shape_field_changes.are_rectangles_equal(item_before.rectangle, item.rectangle) or field_changes.changed_box_x ~= shape_before.box_x or field_changes.changed_box_y ~= shape_before.box_y then
			shape.wanted_transform = transform_from_rectangle(item.rectangle, field_changes.changed_box_x, field_changes.changed_box_y)
		else end
	end

	-- What depends on the parents ------------------------------------------------------------------------------------

	local unlocked_group_ids, group_corners = {}, {} --: is(unlocked_group_ids, Set(String)); is(group_corners, Map(String, PlaneTransform))
	for number = #board.items, 1, -1 do
		local item = board.items[number]
		local shape = item and shapes_after[SHAPE_ID_PREFIX .. item.id]
		if not item or not shape then break end
		shape.frontmost_item_number = number
		local group = shapes_after[shape.parent_record_id]
		-- The groups around one that has all this already have it too, except for new ones, whose corners all items decide.
		while group and group.tldraw_shape_type == "group" do
			local is_known = group.frontmost_item_number ~= nil and group.shape_before ~= nil and (item.metadata.is_locked or unlocked_group_ids[group.shape_id])
			if is_known then break end
			group.frontmost_item_number = group.frontmost_item_number or number
			if not item.metadata.is_locked then unlocked_group_ids[group.shape_id] = true end
			local corner = group_corners[group.shape_id]
			group_corners[group.shape_id] = { plane_origin_x = min(corner and corner.plane_origin_x or item.rectangle.x, item.rectangle.x), plane_origin_y = min(corner and corner.plane_origin_y or item.rectangle.y, item.rectangle.y), plane_rotation_radians = 0 }
			group = shapes_after[group.parent_record_id]
		end
	end
	local parent_states, shapes_by_parent_id = {}, {} --: is(parent_states, Map(String, tldraw_file_reader.TldrawInheritedState)); is(shapes_by_parent_id, Map(String, List(ShapeAfter)))
	local function update_from_parent(shape, parent)
		--: is(shape, ShapeAfter); is(parent, tldraw_file_reader.TldrawInheritedState)
		--: returns()
		local shape_before, item, fields = shape.shape_before, shape.changed_board_item, shape.record_fields
		local is_new, has_same_parent = not shape_before, shape_before ~= nil and shape_before.parent_record_id == shape.parent_record_id
		local local_before = shape_before and shape_before.local_transform
		local wanted = shape.wanted_transform
		if not wanted then
			local placement_before = shape_before and shape_before.page_placement
			if shape_before and has_same_parent then wanted = tldraw_file_reader.combine_transforms(parent.transform_to_page, shape_before.local_transform)
			else wanted = placement_before and placement_before.transform_to_page or group_corners[shape.shape_id] or PAGE_TRANSFORM end
		end
		local x, y = tldraw_file_reader.transform_point_back(parent.transform_to_page, wanted.plane_origin_x, wanted.plane_origin_y)
		local rotation = (wanted.plane_rotation_radians - parent.transform_to_page.plane_rotation_radians) % (2 * pi)
		if rotation < MIN_ANGLE_DIFFERENCE or 2 * pi - rotation < MIN_ANGLE_DIFFERENCE then rotation = 0 end
		if not local_before or is_length_different(x, local_before.plane_origin_x) then fields.x = x end
		if not local_before or is_length_different(y, local_before.plane_origin_y) then fields.y = y end
		if not local_before or get_angle_difference(rotation, local_before.plane_rotation_radians) > MIN_ANGLE_DIFFERENCE then fields.rotation = rotation end
		if not has_same_parent then fields.parentId = shape.parent_record_id end

		local own_opacity, is_locked = shape_before and shape_before.shape_opacity or 1, shape_before ~= nil and shape_before.is_shape_locked
		if item then
			local wanted_opacity, color_opacity = max(0, min(1, item.style.opacity or 1)), shape.tldraw_shape_type == "highlight" and tldraw_styles.HIGHLIGHTER_OPACITY or 1
			if abs(parent.accumulated_opacity * own_opacity * color_opacity - wanted_opacity) > MIN_OPACITY_DIFFERENCE and parent.accumulated_opacity > 0 then own_opacity = min(1, wanted_opacity / parent.accumulated_opacity / color_opacity) end
			if item.metadata.is_locked ~= (parent.is_locked_with_parents or is_locked) then is_locked = item.metadata.is_locked end
		elseif shape.tldraw_shape_type == "group" and unlocked_group_ids[shape.shape_id] then is_locked = false end
		local has_opacity_field = record_formats.get_format_version(versions, "com.tldraw.shape") >= 2
		if shape_before and own_opacity ~= shape_before.shape_opacity then
			if has_opacity_field then fields.opacity = own_opacity else shape.changed_shape_props.replaced_fields.opacity = record_formats.get_old_opacity_name(own_opacity) end
		end
		if shape_before and is_locked ~= shape_before.is_shape_locked then fields.isLocked = is_locked end

		local is_new_type = shape_before ~= nil and shape_before.tldraw_shape_type ~= shape.tldraw_shape_type
		if is_new or is_new_type then
			local new_fields = record_formats.create_shape_fields(versions, shape.tldraw_shape_type, shape.changed_shape_props.replaced_fields, own_opacity, is_locked)
			fields.type, fields.props, shape.changed_shape_props = shape.tldraw_shape_type, new_fields.props, { replaced_fields = {}, removed_field_names = {} }
			if is_new then
				fields.id, fields.typeName = shape.shape_id, "shape"
				for name, value in pairs(new_fields) do fields[name] = value end
			end
		end
		parent_states[shape.shape_id] = { transform_to_page = wanted, accumulated_opacity = parent.accumulated_opacity * own_opacity, is_locked_with_parents = parent.is_locked_with_parents or is_locked }
	end
	for _, shape_id in ipairs(shape_ids_after) do
		pause()
		local outer_shapes, is_outer, shape = {}, {}, shapes_after[shape_id] --: is(outer_shapes, List(ShapeAfter)); is(is_outer, Set(String))
		while shape and not parent_states[shape.shape_id] do
			outer_shapes[#outer_shapes + 1], is_outer[shape.shape_id] = shape, true
			if is_outer[shape.parent_record_id] or not shapes_after[shape.parent_record_id] and not is_page_id[shape.parent_record_id] then shape.parent_record_id = shape.changed_board_item and find_page_id(shape.changed_board_item.metadata) or first_page_id end
			shape = shapes_after[shape.parent_record_id]
		end
		for i = #outer_shapes, 1, -1 do
			local outer_shape = outer_shapes[i]
			if not outer_shape then break end
			update_from_parent(outer_shape, parent_states[outer_shape.parent_record_id] or { transform_to_page = PAGE_TRANSFORM, accumulated_opacity = 1, is_locked_with_parents = false })
			local siblings = shapes_by_parent_id[outer_shape.parent_record_id] or {}
			shapes_by_parent_id[outer_shape.parent_record_id], siblings[#siblings + 1] = siblings, outer_shape
		end
	end
	for _, siblings in pairs(shapes_by_parent_id) do
		pause()
		local ranked_shapes, ordered_shapes = {}, {} --: is(ranked_shapes, List({ wanted_position = Number, shape_to_order = ShapeAfter })); is(ordered_shapes, List(shape_order.OrderedShape))
		for _, shape in ipairs(siblings) do
			local wanted_position = shape.frontmost_item_number or not shape.shape_before and #board.items + 1
			if wanted_position then ranked_shapes[#ranked_shapes + 1] = { wanted_position = wanted_position, shape_to_order = shape } end
		end
		table.sort(ranked_shapes, function(a, b) return a.wanted_position < b.wanted_position end)
		for i, ranked_shape in ipairs(ranked_shapes) do
			local shape = ranked_shape.shape_to_order
			local shape_before = shape.shape_before
			ordered_shapes[i] = { ordered_shape_id = shape.shape_id, current_order_key = shape_before and shape_before.parent_record_id == shape.parent_record_id and shape_before.order_key or nil }
		end
		for shape_id, order_key in pairs(shape_order.create_missing_order_keys(ordered_shapes)) do
			local shape = shapes_after[shape_id]
			if shape then shape.record_fields.index = order_key end
		end
	end

	-- The records ------------------------------------------------------------------------------------------------------

	local wanted_records, removed_record_numbers, new_shapes = {}, {}, {} --: is(wanted_records, List(json_items.Wanted)); is(removed_record_numbers, List(Number)); is(new_shapes, List(json_items.Wanted))
	local function add_record(fields)
		--: is(fields, Fields)
		--: returns()
		new_shapes[#new_shapes + 1] = { number = nil, set = fields, gone = {}, inner_changes = nil }
	end
	local is_removed_shape_id, is_changed = {}, false --: is(is_removed_shape_id, Set(String))
	for shape_id, shape_before in pairs(shapes_before) do
		if not shape_before.page_placement or shapes_after[shape_id] then continue end
		is_removed_shape_id[shape_id] = true
		for _, record_number in ipairs(shape_before.record_numbers) do removed_record_numbers[#removed_record_numbers + 1] = record_number end
	end
	for _, shape_id in ipairs(shape_ids_after) do
		local shape = shapes_after[shape_id]
		if not shape then continue end
		local shape_before, prop_changes = shape.shape_before, shape.changed_shape_props
		if not shape_before then add_record(shape.record_fields) continue end
		local has_prop_changes = next(prop_changes.replaced_fields) ~= nil
		if next(shape.record_fields) ~= nil or has_prop_changes then
			wanted_records[#wanted_records + 1] = { number = shape_before.record_numbers[#shape_before.record_numbers], set = shape.record_fields, gone = {}, inner_changes = has_prop_changes and { props = prop_changes } or nil }
		end
	end
	local is_binding_replaced, is_binding_record_kept = {}, {} --: is(is_binding_replaced, Set(String)); is(is_binding_record_kept, Set(Number))
	for _, change in ipairs(arrow_binding_changes) do
		local end_change = change.end_change
		local attached_shape_id, binding_record_number = end_change.attached_shape_id, end_change.binding_record_number
		is_binding_replaced[change.changed_arrow_id .. " " .. end_change.bound_terminal_name] = true
		if not attached_shape_id then continue end
		local new_record = record_formats.create_binding_record(versions, "binding:" .. hash.hex_from_bytes(create_random_bytes(10)), change.changed_arrow_id, attached_shape_id, end_change.bound_terminal_name, end_change.anchor_x, end_change.anchor_y, end_change.is_fixed_at_anchor, end_change.is_fixed_at_anchor)
		if binding_record_number then
			local new_props = json_schema.fields_from_json(new_record.props) or {}
			wanted_records[#wanted_records + 1] = { number = binding_record_number, set = { toId = attached_shape_id }, gone = {}, inner_changes = { props = { replaced_fields = new_props, removed_field_names = {} } } }
			is_binding_record_kept[binding_record_number] = true
		else add_record(new_record) end
	end
	for _, binding in ipairs(file.tldraw_bindings) do
		local is_replaced = is_binding_replaced[binding.from_shape_id .. " " .. (binding.terminal_name or "")]
		-- A binding between shapes of which one isn't a shape of its type any more can't stay either.
		local arrow_after, arrow_before = shapes_after[binding.from_shape_id], shapes_before[binding.from_shape_id]
		local is_arrow_lost = arrow_after ~= nil and arrow_before ~= nil and arrow_before.tldraw_shape_type == "arrow" and arrow_after.tldraw_shape_type ~= "arrow"
		if not is_binding_record_kept[binding.stored_binding_record_number] and (is_replaced or is_arrow_lost or is_removed_shape_id[binding.from_shape_id] or is_removed_shape_id[binding.to_shape_id]) then
			removed_record_numbers[#removed_record_numbers + 1] = binding.stored_binding_record_number
		end
	end
	for _, asset_record in ipairs(new_asset_records) do add_record(asset_record) end
	is_changed = #wanted_records + #removed_record_numbers + #new_shapes > 0
	if not is_changed then return content, nil end
	if not file.has_page_record and first_page then add_record(record_formats.create_page_record(versions, first_page.page_record_id, first_page.page_name, first_page.page_order_key)) end
	-- In the order of the file, so that the records stay where they are.
	table.sort(wanted_records, function(a, b) return (a.number or 0) < (b.number or 0) end)
	for _, new_record in ipairs(new_shapes) do wanted_records[#wanted_records + 1] = new_record end
	return json_items.write(content, file.json_root, "records", wanted_records, removed_record_numbers, pause_function)
end

return M
