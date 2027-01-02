-- Selecting on a board, and what is done with what is selected: moving, resizing, turning, the ends of lines, deleting, duplicating. It's the Hand of a plane (ui.zoomable_plane) while no other tool is in use. docs/boards.md has what each drag does.
--
--   selecting.new(options) -> Selecting. Options:
--     plane; origin(): the point of the board at the plane's top left corner
--     board(): the one that there is now, or nil. edit(edits, text): makes a change, which has to be in board() afterwards. text: what it does, such as "move 2 items"
--     changed(): what is shown is something else now
--     drag_of(input): "select area" or "pan view", or nil: what a drag that begins on empty space does, as pdog.viewer has it. With a key held for it (hold), from anywhere
--     can_change(): whether the board can be changed now. If not, things are only selected, and refused() is called for what would change it
--     open(item): a double click on it, or Enter. open_empty(x, y): a double click where nothing is
--   selecting.top(board, x, y, near) -> the item that a click there means, or nil. near: how far beside it still counts
--   selecting.holder(board, x, y, near) -> the id of what the end of a line holds on to if it's put there, or nil. That is also a shape without a fill around it, the smallest
--     new_id: boards.random_ids
--   Selecting: hand: for plane:use. key(name) -> whether it used it; name: "left", "shift+left", …, "escape" or "enter"
--     hold(id, is_down, input): as pdog.viewer's View has it: while the key of a drag such as "content:space+drag" is down, a drag is what that is bound to, also one that begins on an item
--     is_keyed() -> whether such a key is down: then the drag is the hand's in every tool
--     shown() -> the board as it's seen, and a painting.Moved or nil. What a drag only shifts is still at its old place in that board, and is in the Moved: so a movement of very many items makes no new item.
--       What a drag changes otherwise is as it's going to be: what is resized or turned, and lines of which one end stays
--     chosen() -> the ids, those that still exist. Not to be changed: it's the same list until the selection or the board changes
--     choose(ids), choose_all(), duplicate(). remove(verb): verb: how the step is called, "delete" if nil
--     lift() -> a Board of what is selected and what is in it, for boards.copying; nil: nothing is selected
--     paste(source, x, y, letters) -> how many of its items are on the board now, selected; the others it can't have. x, y, letters: as boards.copying's fit has them. Pasted there again, they lie beside the last ones
--     draw(list, scale, accent, paper): the frame around what is selected, its handles, and the area
local boards = require("boards.board")
local shape_outlines = require("boards.shape_outlines")
local changing = require("boards.dependent_edits")
local copying = require("boards.copying")
local display = require("draw.display_list")
local painting = require("boards.item_renderer")
local planes = require("ui.zoomable_plane")

local M = {}

--: local Board = boards.Board
--: local Item = boards.Item
--: local Place = boards.RotatedRectangle
--: local Point = boards.Point
--: local Edit = boards.Edit
--: Options = { can_change = Function({}, { Boolean }), refused = Function({}, {}), plane = planes.PlaneView, origin = Function({}, { Number, Number }), board = Function({}, { Optional(Board) }), edit = Function({ List(Edit), String }, {}), on_display_changed = Function({}, {}), find_drag_action = Function({ String }, { Optional(String) }), open = Function({ Item }, {}), open_empty = Function({ Number, Number }, {}), new_id = Function({}, { String }) }
--: is_data_type(Options)
--: Selecting = {
--:   hand = planes.PlaneTool,
--:   key = Function({ String }, { Boolean }),
--:   handle_drag_key = Function({ String, Boolean, Optional(String) }, { Boolean }),
--:   is_keyed = Function({}, { Boolean }),
--:   get_displayed_board = Function({}, { Optional(Board), Optional(painting.ItemTranslation) }),
--:   get_selected_ids = Function({}, { List(String) }),
--:   choose = Function({ List(String) }, {}),
--:   choose_all = Function({}, {}),
--:   remove = Function({ Optional(String) }, {}),
--:   lift = Function({}, { Optional(Board) }),
--:   paste = Function({ Board, Number, Number, Number }, { Number }),
--:   duplicate = Function({}, {}),
--:   draw = Function({ display.DisplayList, Number, Number, Number }, {}),
--: }
-- For a drag that moves, of one board. rigid: the ids of what it only shifts. soft: of what it changes otherwise. went: of what goes along with what is selected. small: a board of the soft ones and what their lines hold on to, or nil if there are none
--: Plan = { board = Board, rigid = Set(String), soft = Set(String), went = Set(String), small = Optional(Board) }
-- across, down: which side it moves: -1 the left or upper one, 1 the other, 0 none. x, y: on the board. number: of the point of a line, 0 for a side
--: Handle = { discriminator = OneOf("side", "turn", "point"), across = Number, down = Number, x = Number, y = Number, number = Number }
-- What the pointer does since it was pressed. from, now: on the board. taken: with Shift, what a click here takes out of the selection. opens: the second press of a double click was on this
--: Drag = { discriminator = OneOf("move", "handle", "area", "pan"), from = Point, now = Point, handle = Optional(Handle), before = List(String), taken = Optional(String), opens = Optional(Item), opens_empty = Boolean, again = Optional(Function({}, {})), is_moved = Boolean, shift = Boolean, unit = Number }

-- Logical pixels: how far from a line or a handle a press still hits it, for a finger too; the size of a handle; how far above the frame the one for turning is; what is less is a click; the frame around what is selected.
local NEAR, NEAR_FINGER, HANDLE, ABOVE, TINY, BESIDE = 6, 16, 8, 22, 3, 4
-- A handle in the middle of a side needs a side that is as long.
local LEAST_SIDE = 36
-- With Shift, in radians.
local TURNS = math.pi / 12
-- On the board: how far a copy is from the original.
local BY = 20
-- On the board: what differs by less was moved by the same.
local SAME = 0.000001

local abs, atan2, cos, floor, max, min, pi, sin, sqrt = math.abs, math.atan2, math.cos, math.floor, math.max, math.min, math.pi, math.sin, math.sqrt

local MOVES = { left = { x = -1, y = 0 }, right = { x = 1, y = 0 }, up = { x = 0, y = -1 }, down = { x = 0, y = 1 }, ["shift+left"] = { x = -10, y = 0 }, ["shift+right"] = { x = 10, y = 0 }, ["shift+up"] = { x = 0, y = -10 }, ["shift+down"] = { x = 0, y = 10 } }
--: is(MOVES, Map(String, Point))

local function around(x, y, middle_x, middle_y, radians)
	--: is(x, Number); is(y, Number); is(middle_x, Number); is(middle_y, Number); is(radians, Number)
	--: returns(Number, Number)
	if radians == 0 then return x, y end
	local c, s, dx, dy = cos(radians), sin(radians), x - middle_x, y - middle_y
	return middle_x + dx * c - dy * s, middle_y + dx * s + dy * c
end

local function is_near(points, x, y, near)
	--: is(points, List(Point)); is(x, Number); is(y, Number); is(near, Number)
	--: returns(Boolean)
	for i, a in ipairs(points) do
		local b = points[i + 1]
		if not b then break end
		local dx, dy = b.x - a.x, b.y - a.y
		local long = dx * dx + dy * dy
		local u = long > 0 and max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / long)) or 0
		local ex, ey = a.x + u * dx - x, a.y + u * dy - y
		if ex * ex + ey * ey <= near * near then return true end
	end
	return false
end

-- Whether the point is on it. What has no fill is only there at its edge, so that what is behind or in it can be reached.
local function is_on(item, point_x, point_y, near)
	--: is(item, Item); is(point_x, Number); is(point_y, Number); is(near, Number)
	--: returns(Boolean)
	local place, what = item.rectangle, item.content
	local x, y = around(point_x, point_y, place.x + place.width / 2, place.y + place.height / 2, -place.turned_radians)
	if x < place.x - near or y < place.y - near or x > place.x + place.width + near or y > place.y + place.height + near then
		-- The name of a group is above it.
		return what.discriminator == "group" and what.text ~= "" and x >= place.x and x <= place.x + place.width and y < place.y and y >= place.y - 24
	end
	if what.discriminator == "line" or what.discriminator == "stroke" then return is_near(changing.list_path_points(item), x, y, near + (item.style.line_width or 2) / 2) end
	local is_filled = what.discriminator ~= "group" and (item.style.fill ~= nil or what.discriminator ~= "shape")
	local u, v, wide, high = x - place.x - place.width / 2, y - place.y - place.height / 2, place.width / 2, place.height / 2
	local kind = what.discriminator == "shape" and what.shape or "rectangle"
	local outline = what.discriminator == "shape" and shape_outlines.find_shape_outline(what, place.width, place.height) or nil
	if outline then
		local first = outline[1]
		if is_filled and shape_outlines.is_point_in_polygon(outline, x - place.x, y - place.y) then return true end
		outline[#outline + 1] = first
		return is_near(outline, x - place.x, y - place.y, near)
	end
	local function is_in(by)
		--: is(by, Number)
		--: returns(Boolean)
		local a, b = wide + by, high + by
		if a <= 0 or b <= 0 then return false end
		if kind == "ellipse" then return (u / a) ^ 2 + (v / b) ^ 2 <= 1 end
		if kind == "diamond" then return abs(u) / a + abs(v) / b <= 1 end
		return abs(u) <= a and abs(v) <= b
	end
	return is_in(near) and (is_filled or not is_in(-near))
end

-- What a click means: the item, or all in the outermost group that it's in.
local function together(board, item)
	--: is(board, Board); is(item, Item)
	--: returns(List(String))
	local outer = nil --: is(outer, Optional(String))
	for _, one in ipairs(item.metadata.groups) do outer = one end
	if not outer then return { item.id } end
	local out = {} --: is(out, List(String))
	for _, one in ipairs(board.items) do
		for _, group in ipairs(one.metadata.groups) do if group == outer then out[#out + 1] = one.id break end end
	end
	return out
end

-- The box around all of these.
local function box_of(items)
	--: is(items, List(Item))
	--: returns(Place)
	local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
	for _, one in ipairs(items) do
		local at = one.rectangle
		local c, s = abs(cos(at.turned_radians)), abs(sin(at.turned_radians))
		local w, h, x, y = at.width * c + at.height * s, at.width * s + at.height * c, at.x + at.width / 2, at.y + at.height / 2
		left, top, right, bottom = min(left, x - w / 2), min(top, y - h / 2), max(right, x + w / 2), max(bottom, y + h / 2)
	end
	return { x = left, y = top, width = right - left, height = bottom - top, turned_radians = 0 }
end

local function moved_by(place, dx, dy)
	--: is(place, Place); is(dx, Number); is(dy, Number)
	--: returns(Place)
	return { x = place.x + dx, y = place.y + dy, width = place.width, height = place.height, turned_radians = place.turned_radians }
end

function M.top(board, x, y, near)
	--: is(board, Board); is(x, Number); is(y, Number); is(near, Number)
	--: returns(Optional(Item))
	for is_group = 0, 1 do
		for i = #board.items, 1, -1 do
			local one = board.items[i]
			-- Groups are drawn behind all others.
			if one and (one.content.discriminator == "group") == (is_group == 1) and not one.metadata.is_locked and is_on(one, x, y, near) then return one end
		end
	end
	return nil
end
local top_at = M.top

function M.holder(board, x, y, near)
	--: is(board, Board); is(x, Number); is(y, Number); is(near, Number)
	--: returns(Optional(String))
	local top = top_at(board, x, y, near)
	local kind = top and top.content.discriminator or "line"
	if top and kind ~= "line" and kind ~= "stroke" and kind ~= "group" and kind ~= "unknown" then return top.id end
	local best, least = nil, math.huge --: is(best, Optional(String))
	for _, one in ipairs(board.items) do
		local place, is_shape = one.rectangle, one.content.discriminator == "shape"
		if not is_shape or one.metadata.is_locked or place.width * place.height >= least then continue end
		local own_x, own_y = around(x, y, place.x + place.width / 2, place.y + place.height / 2, -place.turned_radians)
		if own_x >= place.x and own_y >= place.y and own_x <= place.x + place.width and own_y <= place.y + place.height then best, least = one.id, place.width * place.height end
	end
	return best
end

function M.new(o)
	--: is(o, Options)
	--: returns(Selecting)
	local plane = o.plane
	local selected, drag, hovered = {}, nil, nil --: is(selected, Set(String)); is(drag, Optional(Drag)); is(hovered, Optional(String))
	-- What the last double click opened. Another press right after it takes the focus from that, and what is under the pointer may have moved, so it opens the same again.
	local open_again = nil --: is(open_again, Optional(Function({}, {})))
	-- shown, shown_moved: what shown() gave last. from_board: what that was made of. is_stale: the drag went on since. plan: of the drag, from its first movement on.
	local shown, shown_moved, from_board, is_stale, plan = nil, nil, nil, true, nil
	--: is(shown, Optional(Board)); is(shown_moved, Optional(painting.ItemTranslation)); is(from_board, Optional(Board)); is(is_stale, Boolean); is(plan, Optional(Plan))
	-- selection: counts the changes of `selected`. of_items: what is selected on of_board, as of change of_selection: asked for at each drawing, and going through 20,000 items takes longer than drawing them.
	-- ids_known, box_known: the ids of of_items and the box around them, once they were asked for.
	local selection, of_board, of_selection, of_items = 0, nil, -1, {} --: is(of_board, Optional(Board)); is(of_items, List(Item))
	local ids_known, box_known = nil, nil --: is(ids_known, Optional(List(String))); is(box_known, Optional(Place))
	-- Where the last paste was asked for, and how many there were in a row.
	local pasted_at, pasted = nil, 0 --: is(pasted_at, Optional(Point)); is(pasted, Number)

	local function chosen_in(board)
		--: is(board, Board)
		--: returns(List(Item))
		if of_board == board and of_selection == selection then return of_items end
		local out = {} --: is(out, List(Item))
		-- Usually none or few of very many.
		if next(selected) ~= nil then for _, one in ipairs(board.items) do if selected[one.id] then out[#out + 1] = one end end end
		of_board, of_selection, of_items, ids_known, box_known = board, selection, out, nil, nil
		return out
	end
	local function ids_of(items)
		--: is(items, List(Item))
		--: returns(List(String))
		if items == of_items and ids_known then return ids_known end
		local out = {} --: is(out, List(String))
		for i, one in ipairs(items) do out[i] = one.id end
		if items == of_items then ids_known = out end
		return out
	end
	local function choose(ids)
		--: is(ids, List(String))
		--: returns()
		selected, selection = {}, selection + 1
		for _, id in ipairs(ids) do selected[id] = true end
		o.on_display_changed()
	end

	-- Of what is selected. unit: of the board per logical pixel.
	local function frame_of(items, unit)
		--: is(items, List(Item)); is(unit, Number)
		--: returns(Optional(Place))
		local only = items[1]
		if not only then return nil end
		local place = only.rectangle
		if items[2] then
			place = items == of_items and box_known or box_of(items)
			if items == of_items then box_known = place end
		end
		local beside = BESIDE * unit
		return { x = place.x - beside, y = place.y - beside, width = place.width + 2 * beside, height = place.height + 2 * beside, turned_radians = place.turned_radians }
	end
	local function handles_of(board, items, unit)
		--: is(board, Board); is(items, List(Item)); is(unit, Number)
		--: returns(List(Handle))
		local out, only, frame = {}, items[1], frame_of(items, unit) --: is(out, List(Handle))
		if not only or not frame or not o.can_change() then return out end
		local is_one = items[2] == nil
		if is_one and only.content.discriminator == "line" then
			for i, one in ipairs(changing.get_absolute_points(only)) do out[#out + 1] = { discriminator = "point", across = 0, down = 0, x = one.x, y = one.y, number = i } end
			return out
		end
		local x, y = frame.x + frame.width / 2, frame.y + frame.height / 2
		local function add(is, across, down, at_x, at_y)
			--: is(is, OneOf("side", "turn")); is(across, Number); is(down, Number); is(at_x, Number); is(at_y, Number)
			--: returns()
			local new_x, new_y = around(at_x, at_y, x, y, frame.turned_radians)
			out[#out + 1] = { discriminator = is, across = across, down = down, x = new_x, y = new_y, number = 0 }
		end
		-- One text has letters of one size, so it's only resized as a whole.
		local what = only.content
		local is_whole = not is_one or what.discriminator == "text" and not what.is_wrapped
		for down = -1, 1 do
			for across = -1, 1 do
				local is_corner = across ~= 0 and down ~= 0
				local is_long = (across == 0 and frame.width or frame.height) >= LEAST_SIDE * unit
				if is_corner or (across ~= 0 or down ~= 0) and is_long and not is_whole then add("side", across, down, x + across * frame.width / 2, y + down * frame.height / 2) end
			end
		end
		if is_one and only.content.discriminator ~= "group" and boards.supports_feature(board, "turned") then add("turn", 0, -1, x, frame.y - ABOVE * unit) end
		return out
	end
	local function handle_at(board, items, x, y, unit, near)
		--: is(board, Board); is(items, List(Item)); is(x, Number); is(y, Number); is(unit, Number); is(near, Number)
		--: returns(Optional(Handle))
		local best, least = nil, near * unit --: is(best, Optional(Handle))
		for _, one in ipairs(handles_of(board, items, unit)) do
			local far = max(abs(one.x - x), abs(one.y - y))
			if far <= least then best, least = one, far end
		end
		return best
	end

	-- The places of all that goes along, moved.
	local function places_moved(board, items, dx, dy)
		--: is(board, Board); is(items, List(Item)); is(dx, Number); is(dy, Number)
		--: returns(Map(String, Place))
		local places, numbers = {}, boards.numbers(board) --: is(places, Map(String, Place))
		for _, id in ipairs(changing.list_ids_with_descendants(board, ids_of(items))) do
			local one = board.items[numbers[id] or 0]
			if one then places[id] = moved_by(one.rectangle, dx, dy) end
		end
		return places
	end
	-- What lies in another frame after it was moved belongs to that one.
	local function reframed(board, items, places)
		--: is(board, Board); is(items, List(Item)); is(places, Map(String, Place))
		--: returns(List(Edit))
		local out = {} --: is(out, List(Edit))
		if not boards.supports_feature(board, "frames") then return out end
		local frames = {} --: is(frames, List(Item))
		for _, one in ipairs(board.items) do
			local is_frame = one.content.discriminator == "group"
			if is_frame then frames[#frames + 1] = one end
		end
		for _, item in ipairs(items) do
			local place, own = places[item.id], item.metadata
			if not place or item.content.discriminator == "group" or item.content.discriminator == "line" then continue end
			local x, y, frame = place.x + place.width / 2, place.y + place.height / 2, nil --: is(frame, Optional(String))
			for _, one in ipairs(frames) do
				local at = places[one.id] or one.rectangle
				if x >= at.x and y >= at.y and x <= at.x + at.width and y <= at.y + at.height then frame = one.id end
			end
			if frame ~= own.frame then
				local new_metadata = boards.copy_item_metadata(own)
				new_metadata.frame = frame
				out[#out + 1] = { discriminator = "belongs", id = item.id, metadata = new_metadata }
			end
		end
		return out
	end

	-- The side or corner opposite the handle stays where it is, however it's turned.
	local function resized(place, handle, x, y, is_even)
		--: is(place, Place); is(handle, Handle); is(x, Number); is(y, Number); is(is_even, Boolean)
		--: returns(Place)
		local middle_x, middle_y, radians = place.x + place.width / 2, place.y + place.height / 2, place.turned_radians
		local own_x, own_y = around(x, y, middle_x, middle_y, -radians)
		local w, h = place.width, place.height
		if handle.across ~= 0 then w = max(1, handle.across * (own_x - (middle_x - handle.across * place.width / 2))) end
		if handle.down ~= 0 then h = max(1, handle.down * (own_y - (middle_y - handle.down * place.height / 2))) end
		if is_even and place.width > 0 and place.height > 0 then
			local across, down = w / place.width, h / place.height
			local by = handle.across == 0 and down or handle.down == 0 and across or max(across, down)
			w, h = place.width * by, place.height * by
		end
		local new_x, new_y = middle_x + handle.across * (w - place.width) / 2, middle_y + handle.down * (h - place.height) / 2
		new_x, new_y = around(new_x, new_y, middle_x, middle_y, radians)
		return { x = new_x - w / 2, y = new_y - h / 2, width = w, height = h, turned_radians = radians }
	end

	-- How far a drag moves what is selected: with Shift along one axis.
	local function shift_of(now)
		--: is(now, Drag)
		--: returns(Number, Number)
		local dx, dy = now.now.x - now.from.x, now.now.y - now.from.y
		if now.shift then if abs(dx) > abs(dy) then dy = 0 else dx = 0 end end
		return dx, dy
	end

	local function planned(board, now)
		--: is(board, Board); is(now, Drag)
		--: returns(Plan)
		local dx, dy = shift_of(now)
		local places, numbers = places_moved(board, chosen_in(board), dx, dy), boards.numbers(board)
		local edits, times, rigid, soft, went, items, has = changing.create_transform_edits(board, places), {}, {}, {}, {}, {}, {}
		--: is(times, Map(String, Number)); is(rigid, Set(String)); is(soft, Set(String)); is(went, Set(String)); is(items, List(Item)); is(has, Set(String))
		local function take(id)
			--: is(id, Optional(String))
			--: returns()
			local item = id and board.items[numbers[id] or 0]
			if item and not has[item.id] then has[item.id], items[#items + 1] = true, item end
		end
		for _, one in ipairs(edits) do
			if one.discriminator == "add" then continue end
			times[one.id] = (times[one.id] or 0) + 1
		end
		for _, one in ipairs(edits) do
			if one.discriminator == "add" then continue end
			local id = one.id
			local item, to = board.items[numbers[id] or 0], nil --: is(to, Optional(Place))
			if not item then continue end
			if one.discriminator == "place" then to = one.rectangle else end
			local was, what = item.rectangle, item.content
			if to and times[id] == 1 and abs(to.x - was.x - dx) < SAME and abs(to.y - was.y - dy) < SAME and to.width == was.width and to.height == was.height and to.turned_radians == was.turned_radians then rigid[id] = true
			elseif not soft[id] then
				soft[id] = true
				take(id)
				local line = what.discriminator == "line" and what or nil
				if line then
					take(line.source_end.connected_item_id)
					take(line.target_end.connected_item_id)
				end
			end
		end
		for id in pairs(places) do went[id] = true end
		local small = items[1] and boards.replace_board_items(board, items) or nil --: is(small, Optional(Board))
		return { board = board, rigid = rigid, soft = soft, went = went, small = small }
	end
	-- What the drag does to those that it doesn't only shift.
	local function soft_edits(known, dx, dy)
		--: is(known, Plan); is(dx, Number); is(dy, Number)
		--: returns(List(Edit))
		local small, out, places = known.small, {}, {} --: is(out, List(Edit)); is(places, Map(String, Place))
		if not small then return out end
		for _, one in ipairs(small.items) do if known.went[one.id] then places[one.id] = moved_by(one.rectangle, dx, dy) end end
		for _, one in ipairs(changing.create_transform_edits(small, places)) do
			if one.discriminator == "add" then continue end
			if known.soft[one.id] then out[#out + 1] = one end
		end
		return out
	end

	-- What this drag does to the board, and how that is called.
	local function edits_of(board, now)
		--: is(board, Board); is(now, Drag)
		--: returns(List(Edit), String)
		local items, handle, none = chosen_in(board), now.handle, {} --: is(none, List(Edit))
		local only, dx, dy = items[1], now.now.x - now.from.x, now.now.y - now.from.y
		if not only or not now.is_moved then return none, "" end
		local name = items[2] and ("%d items"):format(#items) or "item"
		if now.discriminator == "move" then
			dx, dy = shift_of(now)
			local places = places_moved(board, items, dx, dy)
			local out = changing.create_transform_edits(board, places)
			for _, one in ipairs(reframed(board, items, places)) do out[#out + 1] = one end
			return out, "move " .. name
		elseif not handle or now.discriminator ~= "handle" then return none, "" end
		if handle.discriminator == "point" then
			local points, what = changing.get_absolute_points(only), only.content
			if what.discriminator ~= "line" then return none, "" end
			local count, from, to = #points, what.source_end, what.target_end
			for i in ipairs(points) do if i == handle.number then points[i] = now.now end end
			if handle.number == 1 or handle.number == count then
				-- An end holds on to what it's dropped on.
				local thing, other = M.holder(board, now.now.x, now.now.y, NEAR * now.unit), handle.number == 1 and to or from
				-- Not both to the same one.
				if thing == other.connected_item_id then thing = nil end
				if not thing and not boards.supports_feature(board, "free ends") then return none, "" end
				local old = handle.number == 1 and from or to
				local new = { connected_item_id = thing, has_arrow = old.has_arrow, is_aimed = thing ~= nil } --: is(new, boards.LineEnd)
				if handle.number == 1 then from = new else to = new end
				if count == 2 then
					local numbers = boards.numbers(board)
					local first, last = board.items[numbers[from.connected_item_id or ""] or 0], board.items[numbers[to.connected_item_id or ""] or 0]
					local a, b = points[1] or now.now, points[2] or now.now
					local start, stop = boards.get_line_endpoints(first and first.rectangle or { x = a.x, y = a.y, width = 0, height = 0, turned_radians = 0 }, last and last.rectangle or { x = b.x, y = b.y, width = 0, height = 0, turned_radians = 0 })
					points = { first and from.is_aimed and start or a, last and to.is_aimed and stop or b }
				end
			end
			return changing.reshaped(only, points, from, to), "change line"
		end
		local places = {} --: is(places, Map(String, Place))
		if handle.discriminator == "turn" then
			local place = only.rectangle
			local radians = atan2(now.now.y - place.y - place.height / 2, now.now.x - place.x - place.width / 2) + pi / 2
			if now.shift then radians = floor(radians / TURNS + 0.5) * TURNS end
			radians = radians % (2 * pi)
			places[only.id] = { x = place.x, y = place.y, width = place.width, height = place.height, turned_radians = radians }
			return changing.create_transform_edits(board, places), "turn item"
		end
		if not items[2] then
			local what = only.content
			places[only.id] = resized(moved_by(only.rectangle, 0, 0), handle, handle.x + dx - handle.across * BESIDE * now.unit, handle.y + dy - handle.down * BESIDE * now.unit, now.shift or what.discriminator == "picture" or what.discriminator == "text" and not what.is_wrapped)
			return changing.create_transform_edits(board, places), "resize item"
		end
		-- All of them by the same, so that nothing gets out of place.
		local box = box_of(items)
		local new = resized(box, handle, handle.x + dx - handle.across * BESIDE * now.unit, handle.y + dy - handle.down * BESIDE * now.unit, true)
		local by = box.width > 0 and new.width / box.width or box.height > 0 and new.height / box.height or 1
		for _, one in ipairs(items) do
			local at = one.rectangle
			places[one.id] = { x = new.x + (at.x - box.x) * by, y = new.y + (at.y - box.y) * by, width = at.width * by, height = at.height * by, turned_radians = at.turned_radians }
		end
		return changing.create_transform_edits(board, places), "resize " .. name
	end

	local function update()
		--: returns()
		is_stale = true
		if not drag then plan = nil end
		o.on_display_changed()
	end
	local function show()
		--: returns(Optional(Board), Optional(painting.ItemTranslation))
		local board, now = o.board(), drag
		-- Also when the board was changed meanwhile, such as by undoing.
		if board == from_board and not is_stale then return shown, shown_moved end
		from_board, shown, shown_moved, is_stale = board, board, nil, false
		if not board or not now or not now.is_moved or not o.can_change() then return board, nil end
		local edits = {} --: is(edits, List(Edit))
		if now.discriminator == "move" then
			local known = plan
			if not known or known.board ~= board then
				known = planned(board, now)
				plan = known
			end
			local dx, dy = shift_of(now)
			edits, shown_moved = soft_edits(known, dx, dy), { ids = known.rigid, dx = dx, dy = dy }
		elseif now.discriminator == "handle" then edits = edits_of(board, now) end
		if edits[1] then shown = boards.change(board, edits).board end
		return shown, shown_moved
	end

	-- Selects what is completely in the area, besides what was selected before.
	local function sweep(board, now)
		--: is(board, Board); is(now, Drag)
		--: returns()
		local left, top, right, bottom = min(now.from.x, now.now.x), min(now.from.y, now.now.y), max(now.from.x, now.now.x), max(now.from.y, now.now.y)
		selected, selection = {}, selection + 1
		for _, id in ipairs(now.before) do selected[id] = true end
		local known = {} --: is(known, Set(String))
		for _, one in ipairs(board.items) do
			if one.metadata.is_locked then continue end
			local at = one.rectangle
			-- Cheaper than its corners, for very many.
			if at.x + at.width < left or at.x > right or at.y + at.height < top or at.y > bottom then continue end
			local box = at.turned_radians == 0 and at or box_of({ one })
			if box.x >= left and box.y >= top and box.x + box.width <= right and box.y + box.height <= bottom then
				local outer = nil --: is(outer, Optional(String))
				for _, group in ipairs(one.metadata.groups) do outer = group end
				if not outer then selected[one.id] = true elseif not known[outer] then
					known[outer] = true
					for _, id in ipairs(together(board, one)) do selected[id] = true end
				end
			end
		end
	end

	local function point_of(at)
		--: is(at, planes.PlanePointerEvent)
		--: returns(Point)
		local x, y = o.origin()
		return { x = at.x + x, y = at.y + y }
	end
	-- In the window: the plane moves with it while it's panned.
	local function seen_at(at)
		--: is(at, planes.PlanePointerEvent)
		--: returns(Point)
		return { x = plane.left + at.x / at.units_per_pixel, y = plane.top + at.y / at.units_per_pixel }
	end
	local function input_of(at)
		--: is(at, planes.PlanePointerEvent)
		--: returns(String)
		return "content:" .. (at.button == "middle" and "middle+" or at.is_shift_pressed and "shift+" or at.is_ctrl_pressed and "ctrl+" or "") .. "drag"
	end
	local function is_in_frame(frame, x, y)
		--: is(frame, Optional(Place)); is(x, Number); is(y, Number)
		--: returns(Boolean)
		if not frame then return false end
		local own_x, own_y = around(x, y, frame.x + frame.width / 2, frame.y + frame.height / 2, -frame.turned_radians)
		return own_x >= frame.x and own_y >= frame.y and own_x <= frame.x + frame.width and own_y <= frame.y + frame.height
	end

	-- The key that is down for a drag: what the drag is called with it, what it does, and whether a drag has begun since.
	local keyed = nil --: is(keyed, Optional({ id = String, input = String, is_used = Boolean }))

	local hand = { uses_middle_button = true, on_pointer_down = function(at)
		local board, p = o.board(), point_of(at)
		if not board then return end
		local near = at.device == "touch" and NEAR_FINGER or NEAR
		local function start(is, handle, taken)
			--: is(is, OneOf("move", "handle", "area", "pan")); is(handle, Optional(Handle)); is(taken, Optional(String))
			--: returns()
			local from = is == "pan" and seen_at(at) or p
			drag = { discriminator = is, from = from, now = from, handle = handle, before = {}, taken = taken, opens = nil, opens_empty = false, again = nil, is_moved = false, shift = at.is_shift_pressed, unit = at.units_per_pixel }
			update()
		end
		local with_key = at.button ~= "middle" and keyed or nil
		local does = o.find_drag_action(with_key and with_key.input or input_of(at))
		if at.button == "middle" then
			if does == "pan view" then start("pan", nil, nil) end
			return
		end
		if with_key then
			with_key.is_used = true
			open_again = nil
			if does == "pan view" then return start("pan", nil, nil) end
			if does ~= "select area" then return end
			if not at.is_shift_pressed then selected, selection = {}, selection + 1 end
			start("area", nil, nil)
			local now = drag
			if now and at.is_shift_pressed then now.before = ids_of(chosen_in(board)) end
			return
		end
		local again = at.press_count > 2 and open_again or nil
		open_again = nil
		if again then
			start("area", nil, nil)
			local now = drag
			if now then now.again, now.before = again, ids_of(chosen_in(board)) end
			return
		end
		local items = chosen_in(board)
		local handle = handle_at(board, items, p.x, p.y, at.units_per_pixel, near)
		if handle then return start("handle", handle, nil) end
		local item = top_at(board, p.x, p.y, near * at.units_per_pixel)
		if item then
			if at.press_count == 2 and not at.is_shift_pressed then
				if not selected[item.id] then choose({ item.id }) end
				start("move", nil, nil)
				local now = drag
				if now then now.opens = item end
				return
			end
			if at.is_shift_pressed then
				local is_there = selected[item.id] == true
				if not is_there then
					selection = selection + 1
					for _, id in ipairs(together(board, item)) do selected[id] = true end
				end
				return start("move", nil, is_there and item.id or nil)
			end
			if not selected[item.id] then choose(together(board, item)) end
			return start("move", nil, nil)
		end
		-- Inside of what is selected, also where it's empty.
		if not at.is_shift_pressed and at.press_count == 1 and is_in_frame(frame_of(items, at.units_per_pixel), p.x, p.y) then return start("move", nil, nil) end
		local before = at.is_shift_pressed and ids_of(items) or {} --: is(before, List(String))
		if not at.is_shift_pressed then selected, selection = {}, selection + 1 end
		-- A finger has no wheel and no other button to move the board with.
		start(does == "pan view" and not at.is_shift_pressed and "pan" or at.device == "touch" and "pan" or "area", nil, nil)
		local now = drag
		if now then now.before, now.opens_empty = before, at.press_count == 2 and not at.is_shift_pressed end
	end, on_pointer_move = function(at)
		local board, now = o.board(), drag
		if not board or not now then return end
		if now.discriminator == "pan" then
			local p = seen_at(at)
			plane:scroll_by(now.now.x - p.x, now.now.y - p.y)
			now.now = p
			return
		end
		now.now, now.shift = point_of(at), at.is_shift_pressed
		if max(abs(now.now.x - now.from.x), abs(now.now.y - now.from.y)) >= TINY * at.units_per_pixel then now.is_moved = true end
		if not now.is_moved then return end
		if now.discriminator == "area" then sweep(board, now) end
		update()
	end, on_pointer_up = function()
		local board, now = o.board(), drag
		local taken, opens = now and now.taken, now and now.opens
		drag = nil
		local again, from = now and now.again, now and now.from
		if now and from and now.opens_empty then again = function() o.open_empty(from.x, from.y) end end
		if opens then again = function() o.open(opens) end end
		if again and now and not now.is_moved then
			open_again = again
			if opens then choose({ opens.id }) end
			again()
			return update()
		end
		if board and now and (now.discriminator == "move" or now.discriminator == "handle") then
			if now.is_moved and not o.can_change() then o.refused() elseif now.is_moved then
				local edits, text = edits_of(board, now)
				if edits[1] then o.edit(edits, text) end
			elseif taken then
				local gone = {} --: is(gone, Set(String))
				local numbers = boards.numbers(board)
				local item = board.items[numbers[taken] or 0]
				for _, id in ipairs(item and together(board, item) or {}) do gone[id] = true end
				local left = {} --: is(left, List(String))
				for _, one in ipairs(chosen_in(board)) do if not gone[one.id] then left[#left + 1] = one.id end end
				choose(left)
			end
		end
		update()
	end, cancel_stroke = function()
		local was = drag ~= nil
		drag = nil
		if was then update() end
		return was
	end, get_cursor_shape = function(at)
		local board, now = o.board(), drag
		if now and now.discriminator == "pan" then return "grabbing" end
		if not now and keyed and keyed.id == "pan view" then return "grab" end
		if not at or not board then return nil end
		if now and now.discriminator ~= "handle" then return nil end
		local p, items = point_of(at), chosen_in(board)
		local handle = now and now.handle or handle_at(board, items, p.x, p.y, at.units_per_pixel, NEAR)
		if handle then
			if handle.discriminator == "turn" then return now and "grabbing" or "grab" elseif handle.discriminator == "point" then return "crosshair" end
			-- The side that it's at as it's seen.
			local only = items[1]
			local radians = only and not items[2] and only.rectangle.turned_radians or 0
			local eighth = floor((atan2(handle.down, handle.across) + radians) / (pi / 4) + 0.5) % 8
			return eighth == 0 and "e_resize" or eighth == 1 and "se_resize" or eighth == 2 and "s_resize" or eighth == 3 and "sw_resize" or eighth == 4 and "w_resize" or eighth == 5 and "nw_resize" or eighth == 6 and "n_resize" or "ne_resize"
		end
		return o.can_change() and (top_at(board, p.x, p.y, NEAR * at.units_per_pixel) or is_in_frame(frame_of(items, at.units_per_pixel), p.x, p.y)) and "move" or nil
	end } --: is(hand, planes.PlaneTool)

	local function move_by(dx, dy)
		--: is(dx, Number); is(dy, Number)
		--: returns(Boolean)
		local board = o.board()
		local items = board and chosen_in(board) or {}
		if not board or not items[1] then return false end
		if not o.can_change() then
			o.refused()
			return true
		end
		local places = places_moved(board, items, dx, dy)
		local edits = changing.create_transform_edits(board, places)
		for _, one in ipairs(reframed(board, items, places)) do edits[#edits + 1] = one end
		o.edit(edits, items[2] and ("move %d items"):format(#items) or "move item")
		update()
		return true
	end

	return { hand = hand, handle_drag_key = function(id, is_down, input)
		local now = keyed
		if is_down then
			if not input or o.find_drag_action(input) ~= id then return false end
			keyed = { id = id, input = input, is_used = false }
			return true
		end
		if not now or now.id ~= id then return false end
		keyed = nil
		return now.is_used
	end, is_keyed = function() return keyed ~= nil end, key = function(name)
		local way, board = MOVES[name], o.board()
		if way then return move_by(way.x, way.y) end
		local items = board and chosen_in(board) or {}
		local only = items[1]
		if not only then return false end
		if name == "escape" then
			if not hand.cancel_stroke() then choose({}) end
			return true
		elseif name == "enter" and not items[2] then
			o.open(only)
			return true
		end
		return false
	end, get_displayed_board = show, get_selected_ids = function()
		local board = o.board()
		return board and ids_of(chosen_in(board)) or {}
	end, choose = choose, choose_all = function()
		local board, out = o.board(), {} --: is(out, List(String))
		for _, one in ipairs(board and board.items or {}) do if not one.metadata.is_locked then out[#out + 1] = one.id end end
		choose(out)
	end, remove = function(verb)
		local board = o.board()
		local items = board and chosen_in(board) or {}
		if not board or not items[1] then return end
		o.edit(changing.removed(board, ids_of(items)), (verb or "delete") .. (items[2] and (" %d items"):format(#items) or " item"))
		choose({})
	end, lift = function()
		local board = o.board()
		local items = board and chosen_in(board) or {}
		if not board or not items[1] then return nil end
		local has, out = {}, {} --: is(has, Set(String)); is(out, List(Item))
		for _, id in ipairs(changing.list_ids_with_descendants(board, ids_of(items))) do has[id] = true end
		for _, one in ipairs(board.items) do if has[one.id] then out[#out + 1] = one end end
		return { items = out, supported_features = board.supported_features, background = nil }
	end, paste = function(source, x, y, letters)
		local board, last = o.board(), pasted_at
		if not board then return 0 end
		pasted = last and last.x == x and last.y == y and pasted + 1 or 0
		pasted_at = { x = x, y = y }
		local edits, ids = copying.fit(source, board, o.new_id, x + pasted * BY, y + pasted * BY, letters)
		if not edits[1] then return 0 end
		o.edit(edits, ids[2] and ("paste %d items"):format(#ids) or "paste item")
		choose(ids)
		return #ids
	end, duplicate = function()
		local board = o.board()
		local items = board and chosen_in(board) or {}
		if not board or not items[1] then return end
		local edits, ids = changing.copies(board, changing.list_ids_with_descendants(board, ids_of(items)), o.new_id, BY, BY)
		if not edits[1] then return end
		o.edit(edits, items[2] and ("duplicate %d items"):format(#items) or "duplicate item")
		choose(ids)
	end, draw = function(list, scale, accent, paper)
		local board, moved = show()
		local now = drag
		-- What is only shifted is selected where the board has it.
		if moved then board = o.board() end
		if not board then return end
		local left, top = o.origin()
		local function outline(points)
			--: is(points, List(Point))
			--: returns()
			local flat = {} --: is(flat, List(Number))
			for _, one in ipairs(points) do
				flat[#flat + 1] = (one.x - left) * scale
				flat[#flat + 1] = (one.y - top) * scale
			end
			list:stroke(flat, 1.5, accent)
		end
		local function frame(place)
			--: is(place, Place)
			--: returns()
			local x, y, points = place.x + place.width / 2, place.y + place.height / 2, {} --: is(points, List(Point))
			for i = 0, 4 do
				local across, down = (i == 1 or i == 2) and 1 or -1, (i == 2 or i == 3) and 1 or -1
				local at_x, at_y = around(x + across * place.width / 2, y + down * place.height / 2, x, y, place.turned_radians)
				points[#points + 1] = { x = at_x, y = at_y }
			end
			outline(points)
		end
		local items, unit = chosen_in(board), 1 / scale
		local only, whole = items[1], frame_of(items, unit)
		if whole and moved then whole = moved_by(whole, moved.dx, moved.dy) end
		local is_line = only ~= nil and items[2] == nil and only.content.discriminator == "line"
		if whole and not is_line then frame(whole) end
		if not now or now.discriminator == "area" or now.discriminator == "pan" then
			for _, one in ipairs(handles_of(board, items, unit)) do
				local x, y, size = (one.x - left) * scale, (one.y - top) * scale, HANDLE
				list:round_rect(x - size / 2, y - size / 2, size, size, one.discriminator == "side" and 2 or size / 2, paper, 1.5, accent)
			end
		end
		if now and now.discriminator == "area" and now.is_moved then
			local x, y = min(now.from.x, now.now.x), min(now.from.y, now.now.y)
			frame({ x = x, y = y, width = abs(now.from.x - now.now.x), height = abs(now.from.y - now.now.y), turned_radians = 0 })
		end
	end }
end

return M
