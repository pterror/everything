-- JSON Canvas (https://jsoncanvas.org/spec/1.0), as Obsidian has it in files called .canvas. All lines are straight or bent by whoever shows them, so an end is only the middle of a side.
-- Not known: how the picture behind a group is laid. It stays.
--
--   canvas.reader(tools) -> a boards.board Reader
local boards = require("boards.board")
local changing = require("boards.dependent_edits")
local readers = require("boards.reader")
local json_items = require("boards.json_items")
local json = require("web.json")
local json_places = require("boards.json_places")
local schema = require("net.json_schema")

local M = {}

--: local Json = json.Json
--: local JsonPlace = json_places.Place
--: local Item = boards.Item
--: local Place = boards.RotatedRectangle
--: local Point = boards.Point
--: Read = { root = JsonPlace, file = boards.File, numbers = Map(String, Number), edges = Map(String, Number), by_id = Map(String, Item) }

M.FORMAT = "canvas"

local COLORS = { "red", "orange", "yellow", "green", "cyan", "purple" } --: is(COLORS, List(String))
-- What a node or an edge without an id is called here, and in the file once something in that changes, since it's told by its number until then.
local NAMELESS = "?"
local HOLDS = { "text", "file", "address", "group", "line", "line corners", "color", "order" } --: is(HOLDS, List(String))

local function text_in(fields, name)
	--: is(fields, schema.Fields); is(name, String)
	--: returns(Optional(String))
	return schema.text_from_json(fields[name])
end
local function number_in(fields, name)
	--: is(fields, schema.Fields); is(name, String)
	--: returns(Number)
	return schema.number_from_json(fields[name]) or 0
end
local function look_in(place)
	--: is(place, schema.Fields)
	--: returns(boards.ItemStyle)
	local color = text_in(place, "color")
	for i, one in ipairs(COLORS) do if color == tostring(i) then color = one break end end
	return { color = color, fill = nil, line_width = nil, opacity = nil, text_size = nil, dash = nil, align = nil, is_rounded = true }
end
local function whole(number)
	--: is(number, Number)
	--: returns(Number)
	return math.floor(number + 0.5)
end
local function no_belongs()
	--: returns(boards.ItemMetadata)
	return { groups = {}, frame = nil, link = nil, is_locked = false }
end

local function what_of(place)
	--: is(place, schema.Fields)
	--: returns(boards.ItemContent)
	local kind = text_in(place, "type") or ""
	if kind == "text" then return { discriminator = "text", text = text_in(place, "text") or "", is_markdown = true, is_wrapped = true }
	elseif kind == "file" then
		local part = text_in(place, "subpath")
		return { discriminator = "file", address = text_in(place, "file") or "", subpath = part and part:gsub("^#", "") }
	elseif kind == "link" then return { discriminator = "address", address = text_in(place, "url") or "" }
	elseif kind == "group" then return { discriminator = "group", text = text_in(place, "label") or "" }
	else return { discriminator = "unknown", name = kind } end
end

local SIDES = { "top", "right", "bottom", "left" } --: is(SIDES, List(String))
local function side_of(place, side)
	--: is(place, Place); is(side, String)
	--: returns(Point)
	local x, y = place.x + place.width / 2, place.y + place.height / 2
	if side == "top" then y = place.y elseif side == "bottom" then y = place.y + place.height
	elseif side == "left" then x = place.x elseif side == "right" then x = place.x + place.width end
	return { x = x, y = y }
end

local function fields_of(item, by_id)
	--: is(item, Item); is(by_id, Map(String, Item))
	--: returns(Optional(schema.Fields), Optional(String))
	local place, what, fields = item.rectangle, item.content, {} --: is(fields, schema.Fields)
	local color = item.style.color
	for i, one in ipairs(COLORS) do if color == one then color = tostring(i) break end end
	if color then fields.color = color end
	if what.discriminator == "line" then
		local points = changing.get_absolute_points(item)
		local function add(name, own, point)
			--: is(name, String); is(own, boards.LineEnd); is(point, Optional(Point))
			--: returns(Boolean)
			local thing = by_id[own.connected_item_id or ""]
			if not thing then return false end
			fields[name .. "Node"] = thing.id
			if own.is_aimed or not point then return true end
			local best, side = math.huge, ""
			for _, one in ipairs(SIDES) do
				local at = side_of(thing.rectangle, one)
				local far = (at.x - point.x) ^ 2 + (at.y - point.y) ^ 2
				if far < best then best, side = far, one end
			end
			fields[name .. "Side"] = side
			return true
		end
		if not add("from", what.source_end, points[1]) or not add("to", what.target_end, points[#points]) then return nil, "a JSON Canvas edge must connect two nodes" end
		if what.source_end.has_arrow then fields.fromEnd = "arrow" end
		if not what.target_end.has_arrow then fields.toEnd = "none" end
		if what.text and what.text ~= "" then fields.label = what.text end
		return fields, nil
	end
	if place.turned_radians ~= 0 then return nil, "JSON Canvas has no rotation" end
	fields.x, fields.y, fields.width, fields.height = whole(place.x), whole(place.y), whole(place.width), whole(place.height)
	if what.discriminator == "text" then fields.type, fields.text = "text", what.text
	elseif what.discriminator == "file" then
		fields.type, fields.file = "file", what.address
		if what.subpath then fields.subpath = "#" .. what.subpath end
	elseif what.discriminator == "address" then fields.type, fields.url = "link", what.address
	elseif what.discriminator == "group" then
		fields.type = "group"
		if what.text ~= "" then fields.label = what.text end
	elseif what.discriminator == "unknown" then fields.type = what.name
	else return nil, ("JSON Canvas has no %s"):format(what.discriminator) end
	return fields, nil
end

local function read_all(content, pause)
	--: is(content, String); is(pause, Optional(Function({}, {})))
	--: returns(Optional(Read), Optional(String))
	local nodes, lines, by_id, numbers, edges, all_nodes, all_edges, is_wrong = {}, {}, {}, {}, {}, {}, {}, false
	-- An edge can come before the nodes that it's between.
	--: is(all_nodes, List(schema.Fields)); is(all_edges, List(schema.Fields)); is(is_wrong, Boolean)
	local function keep(all)
		--: is(all, List(schema.Fields))
		--: returns(Function({ Number, Json }, {}))
		return function(_, value)
			--: is(value, Json)
			local fields = schema.fields_from_json(value)
			if fields then all[#all + 1] = fields else is_wrong = true end
		end
	end
	local root, why = json_places.outline(content, { nodes = keep(all_nodes), edges = keep(all_edges) }, pause)
	if not root then return nil, why end
	if is_wrong then return nil, "a node or an edge isn't an object" end
	--: is(nodes, List(Item)); is(lines, List(Item)); is(by_id, Map(String, Item)); is(numbers, Map(String, Number)); is(edges, Map(String, Number))
	local function id_of(place, sign, number)
		--: is(place, schema.Fields); is(sign, String); is(number, Number)
		--: returns(String)
		local id = text_in(place, "id") or ""
		return (id == "" or by_id[id]) and NAMELESS .. sign .. number or id
	end
	for number, place in ipairs(all_nodes) do
		if pause then pause() end
		local id = id_of(place, "", number)
		local at = { x = number_in(place, "x"), y = number_in(place, "y"), width = number_in(place, "width"), height = number_in(place, "height"), turned_radians = 0 } --: is(at, Place)
		local own = { id = id, rectangle = at, style = look_in(place), metadata = no_belongs(), content = what_of(place) } --: is(own, Item)
		nodes[#nodes + 1], by_id[id], numbers[id] = own, own, number
	end
	for number, place in ipairs(all_edges) do
		if pause then pause() end
		local from, to = by_id[text_in(place, "fromNode") or ""], by_id[text_in(place, "toNode") or ""]
		-- One that leads nowhere is seen by nobody.
		if not from or not to then continue end
		local from_side, to_side, id = text_in(place, "fromSide"), text_in(place, "toSide"), id_of(place, "line ", number)
		local start, stop = boards.get_line_endpoints(from.rectangle, to.rectangle)
		if from_side then start = side_of(from.rectangle, from_side) end
		if to_side then stop = side_of(to.rectangle, to_side) end
		local at, points = changing.boxed({ start, stop })
		local own = { id = id, rectangle = at, style = look_in(place), metadata = no_belongs(), content = { discriminator = "line", relative_points = points, source_end = { connected_item_id = from.id, has_arrow = text_in(place, "fromEnd") == "arrow", is_aimed = not from_side },
			target_end = { connected_item_id = to.id, has_arrow = text_in(place, "toEnd") ~= "none", is_aimed = not to_side }, text = text_in(place, "label"), is_square = false } } --: is(own, Item)
		lines[#lines + 1], by_id[id], edges[id] = own, own, number
	end
	-- Edges are in a list of their own, and are seen below the nodes.
	for _, one in ipairs(nodes) do lines[#lines + 1] = one end
	local board = { items = lines, supported_features = HOLDS } --: is(board, boards.Board)
	return { root = root, file = { format = M.FORMAT, content = content, board = board }, numbers = numbers, edges = edges, by_id = by_id }, nil
end

local function read(content, pause)
	--: is(content, String); is(pause, Optional(Function({}, {})))
	--: returns(Optional(boards.File), Optional(String))
	local all, why = read_all(content, pause)
	return all and all.file, why
end

-- was: what read_all made of content.
local function write_over(was, content, board, pause)
	--: is(was, Read); is(content, String); is(board, boards.Board); is(pause, Optional(Function({}, {})))
	--: returns(Optional(boards.File), Optional(String))
	local by_id, nodes, edges, no_nodes, no_edges = {}, {}, {}, {}, {}
	--: is(by_id, Map(String, Item)); is(nodes, List(json_items.Wanted)); is(edges, List(json_items.Wanted)); is(no_nodes, List(Number)); is(no_edges, List(Number))
	local nameless, has_nameless = {}, false --: is(nameless, List({ id = String, wanted = json_items.Wanted })); is(has_nameless, Boolean)
	for _, one in ipairs(board.items) do by_id[one.id] = one end
	for id, number in pairs(was.numbers) do if not by_id[id] then no_nodes[#no_nodes + 1] = number end end
	for id, number in pairs(was.edges) do if not by_id[id] then no_edges[#no_edges + 1] = number end end
	for _, one in ipairs(board.items) do
		if pause then pause() end
		local fields, problem = fields_of(one, by_id)
		if not fields then return nil, problem end
		local before, number = was.by_id[one.id], was.numbers[one.id] or was.edges[one.id]
		local old = before and fields_of(before, was.by_id) or {}
		local set, gone = json_items.different(old, fields)
		if not number then set.id = one.id end
		local wanted = { number = number, set = set, gone = gone } --: is(wanted, json_items.Wanted)
		if number and one.id:find(NAMELESS, 1, true) == 1 then nameless[#nameless + 1], has_nameless = { id = one.id, wanted = wanted }, true end
		local is_line = one.content.discriminator == "line"
		if is_line then edges[#edges + 1] = wanted else nodes[#nodes + 1] = wanted end
	end
	local function written()
		--: returns(Optional(String), Optional(String))
		local text, problem = json_items.write(content, was.root, "nodes", nodes, no_nodes, pause)
		local root = was.root
		if text and text ~= content then
			local again, trouble = json_places.outline(text, { nodes = function() end, edges = function() end }, pause)
			if not again then return nil, trouble end
			root = again
		end
		if text then text, problem = json_items.write(text, root, "edges", edges, no_edges, pause) end
		return text, problem
	end
	local text, problem = written()
	if text and text ~= content and has_nameless then
		for _, one in ipairs(nameless) do one.wanted.set.id = one.id end
		text, problem = written()
	end
	if not text then return nil, problem end
	return { format = M.FORMAT, content = text, board = board }, nil
end

local function write(content, board, pause)
	--: is(content, String); is(board, boards.Board); is(pause, Optional(Function({}, {})))
	--: returns(Optional(boards.File), Optional(String))
	local was, why = read_all(content, pause)
	if not was then return nil, why end
	return write_over(was, content, board, pause)
end

local function change(content, edits, pause)
	--: is(content, String); is(edits, List(boards.Edit)); is(pause, Optional(Function({}, {})))
	--: returns(Optional(boards.File), List(boards.Edit), Optional(String))
	local none = {} --: is(none, List(boards.Edit))
	local was, why = read_all(content, pause)
	if not was then return nil, none, why end
	local new = boards.change(was.file.board, edits)
	if pause then pause() end
	local file, problem = write_over(was, content, new.board, pause)
	return file, file and new.unfit or none, problem
end

function M.reader(_)
	--: is(_, readers.BoardReaderDependencies)
	--: returns(readers.BoardCodec)
	return { format = M.FORMAT, read = read, write = write, change = change, new = function() return read('{\n\t"nodes":[],\n\t"edges":[]\n}') or error("it can be read") end }
end

return M
