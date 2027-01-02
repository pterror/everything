-- Drawings of Excalidraw (https://docs.excalidraw.com/docs/codebase/json-schema and packages/element/src/types.ts in its sources), files called .excalidraw.
-- A text in a shape is an element of its own there; here it's the text of the shape, or of the line, and goes along with it.
-- How wide a text is depends on the font, which isn't looked at here: it's estimated, until Excalidraw measures it when somebody edits it.
-- Not known, and kept: how something is hatched, how rough it looks, the pressure of a pen, customData. Not read: drawings within Markdown, as the plugin for Obsidian keeps them.
--
--   excalidraw.reader(tools) -> a boards.board Reader
local boards = require("boards.board")
local changing = require("boards.dependent_edits")
local readers = require("boards.reader")
local hash = require("web.hash")
local json = require("web.json")
local json_items = require("boards.json_items")
local json_places = require("boards.json_places")
local schema = require("net.json_schema")

local M = {}

--: local Json = json.Json
--: local JsonPlace = json_places.Place
--: local Item = boards.Item
--: local Place = boards.RotatedRectangle
--: local Point = boards.Point
--: local Fields = schema.Fields
-- What is kept of an element of the file besides its item, as all of it would be too much for a large one. text: the one with the text in it.
--: Element = { id = String, version = Number, number = Number, kind = String, item = Optional(Item), text = Optional(Words) }
-- A text that is in another element. text_size, align: of its Look
--: Words = { id = String, number = Number, container = String, text = String, place = Place, text_size = Optional(Number), align = Optional(boards.Align), own = Optional(Item) }
--: Read = { root = JsonPlace, file = boards.File, elements = Map(String, Element) }

M.FORMAT = "excalidraw"

local FONT_PIXELS, LINE, WIDE = 20, 1.25, 0.55
local SHAPES = { rectangle = "rectangle", ellipse = "ellipse", diamond = "diamond", stickynote = "rectangle" } --: is(SHAPES, Map(String, boards.ShapeKind))
local DASHES = { dashed = "dashed", dotted = "dotted" } --: is(DASHES, Map(String, boards.Dash))
local ALIGNS = { left = "left", center = "center", right = "right" } --: is(ALIGNS, Map(String, boards.Align))
local HOLDS = { "text", "shape", "address", "group", "picture", "stroke", "line", "turned", "free ends", "shape text", "line corners", "frames", "groups", "links", "locked", "order", "color", "fill", "line_width", "opacity", "text_size", "dash", "align", "is_rounded" } --: is(HOLDS, List(String))

local function text_in(fields, name)
	--: is(fields, Fields); is(name, String)
	--: returns(Optional(String))
	return schema.text_from_json(fields[name])
end
local function number_in(fields, name)
	--: is(fields, Fields); is(name, String)
	--: returns(Number)
	return schema.number_from_json(fields[name]) or 0
end
local function place_of(fields)
	--: is(fields, Fields)
	--: returns(Place)
	return { x = number_in(fields, "x"), y = number_in(fields, "y"), width = number_in(fields, "width"), height = number_in(fields, "height"), turned_radians = number_in(fields, "angle") }
end
local function object(fields)
	--: is(fields, Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end
local function list(items)
	--: is(items, List(Json))
	--: returns(Json)
	return { discriminator = "list", items = items }
end
local NOTHING = { discriminator = "null" } --: is(NOTHING, Json)

-- How much room a text takes.
local function measured(text, font_pixels)
	--: is(text, String); is(font_pixels, Number)
	--: returns(Number, Number)
	local longest, count = 0, 0
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		local _, letters = line:gsub("[^\128-\191]", "")
		longest, count = math.max(longest, letters), count + 1
	end
	return longest * font_pixels * WIDE, count * font_pixels * LINE
end

-- The points of a line on the board, turned as the element is, since no line is turned here.
local function points_of(fields)
	--: is(fields, Fields)
	--: returns(List(Point))
	local all, x, y = {}, number_in(fields, "x"), number_in(fields, "y") --: is(all, List(Point))
	for _, one in ipairs(schema.items_from_json(fields.points) or {}) do
		local own = schema.items_from_json(one) or {}
		all[#all + 1] = { x = x + (schema.number_from_json(own[1]) or 0), y = y + (schema.number_from_json(own[2]) or 0) }
	end
	return all
end
local function turned(points, radians)
	--: is(points, List(Point)); is(radians, Number)
	--: returns(List(Point))
	if radians == 0 then return points end
	local around, all, c, s = changing.boxed(points), {}, math.cos(radians), math.sin(radians) --: is(all, List(Point))
	local middle_x, middle_y = around.x + around.width / 2, around.y + around.height / 2
	for i, one in ipairs(points) do
		local dx, dy = one.x - middle_x, one.y - middle_y
		all[i] = { x = middle_x + dx * c - dy * s, y = middle_y + dx * s + dy * c }
	end
	return all
end

-- Reading ----------------------------------------------------------------------------------------------

local function look_of(fields)
	--: is(fields, Fields)
	--: returns(boards.ItemStyle)
	local fill = text_in(fields, "backgroundColor")
	return { color = text_in(fields, "strokeColor"), fill = fill ~= "transparent" and fill or nil, line_width = schema.number_from_json(fields.strokeWidth), opacity = fields.opacity ~= nil and number_in(fields, "opacity") / 100 or nil,
		text_size = schema.number_from_json(fields.fontSize), dash = DASHES[text_in(fields, "strokeStyle") or ""], align = ALIGNS[text_in(fields, "textAlign") or ""], is_rounded = schema.fields_from_json(fields.roundness) ~= nil }
end

-- thing: also if there's no such element, which is only known at the end.
local function end_of(fields, binding, arrow)
	--: is(fields, Fields); is(binding, String); is(arrow, String)
	--: returns(boards.LineEnd)
	local own, is_aimed = schema.fields_from_json(fields[binding]), false
	if own then
		local fixed = schema.items_from_json(own.fixedPoint)
		local x, y = fixed and schema.number_from_json(fixed[1]), fixed and schema.number_from_json(fixed[2])
		-- Excalidraw avoids exactly the middle, so as not to switch between two sides.
		if x and y then is_aimed = text_in(own, "mode") ~= "inside" and math.abs(x - 0.5) < 0.01 and math.abs(y - 0.5) < 0.01
		else is_aimed = own.focus ~= nil and number_in(own, "focus") == 0 end
	end
	return { connected_item_id = own and text_in(own, "elementId"), has_arrow = text_in(fields, arrow) ~= nil, is_aimed = is_aimed }
end

local function sign_in(fields, number)
	--: is(fields, Fields); is(number, Number)
	--: returns(Boolean)
	local scale = schema.items_from_json(fields.scale)
	return scale ~= nil and (schema.number_from_json(scale[number]) or 1) < 0
end

-- Without the text that is in it, and with the names of files instead of the pictures, until all is read.
local function item_of(id, kind, fields)
	--: is(id, String); is(kind, String); is(fields, Fields)
	--: returns(Optional(Item))
	local at, shape, what = place_of(fields), SHAPES[kind], nil --: is(what, Optional(boards.ItemContent))
	if shape then what = { discriminator = "shape", shape = shape, text = nil }
	elseif kind == "text" then what = { discriminator = "text", text = text_in(fields, "originalText") or text_in(fields, "text") or "", is_markdown = false, is_wrapped = fields.autoResize ~= nil and fields.autoResize ~= true }
	elseif kind == "frame" or kind == "magicframe" then what = { discriminator = "group", text = text_in(fields, "name") or "" }
	elseif kind == "arrow" then
		local around, points = changing.boxed(turned(points_of(fields), at.turned_radians))
		if #points == 0 then return nil end
		at = around
		what = { discriminator = "line", relative_points = points, source_end = end_of(fields, "startBinding", "startArrowhead"), target_end = end_of(fields, "endBinding", "endArrowhead"), text = nil, is_square = fields.elbowed == true }
	elseif kind == "line" or kind == "freedraw" then
		local radians, around, points = at.turned_radians, changing.boxed(points_of(fields))
		around.turned_radians, at = radians, around
		what = { discriminator = "stroke", relative_points = points, is_free = kind == "freedraw" }
	elseif kind == "image" then
		local crop = schema.fields_from_json(fields.crop)
		local cut = crop and { x = number_in(crop, "x"), y = number_in(crop, "y"), width = number_in(crop, "width"), height = number_in(crop, "height"), of_width = number_in(crop, "naturalWidth"), of_height = number_in(crop, "naturalHeight") } or nil --: is(cut, Optional(boards.Crop))
		what = { discriminator = "picture", address = text_in(fields, "fileId"), crop = cut, is_mirrored_across = sign_in(fields, 1), is_mirrored_down = sign_in(fields, 2) }
	elseif kind == "embeddable" or kind == "iframe" then what = { discriminator = "address", address = text_in(fields, "link") or "" }
	else what = { discriminator = "unknown", name = kind } end
	if not what then return nil end
	local groups = {} --: is(groups, List(String))
	for _, one in ipairs(schema.items_from_json(fields.groupIds) or {}) do groups[#groups + 1] = schema.text_from_json(one) end
	return { id = id, rectangle = at, style = look_of(fields), content = what, metadata = { groups = groups, frame = text_in(fields, "frameId"), link = what.discriminator ~= "address" and text_in(fields, "link") or nil, is_locked = fields.locked == true } }
end

local function read_all(content, pause)
	--: is(content, String); is(pause, Optional(Function({}, {})))
	--: returns(Optional(Read), Optional(String))
	local there, order, inside, items = {}, {}, {}, {} --: is(there, Map(String, Element)); is(order, List(Element)); is(inside, List(Words)); is(items, List(Item))
	local root, why = json_places.outline(content, { elements = function(number, value)
		local fields = schema.fields_from_json(value)
		local id = fields and text_in(fields, "id") or ""
		if not fields or fields.isDeleted == true or id == "" or there[id] then return end
		local kind = text_in(fields, "type") or ""
		local own = { id = id, version = number_in(fields, "version"), number = number, kind = kind, item = item_of(id, kind, fields), text = nil } --: is(own, Element)
		there[id], order[#order + 1] = own, own
		local container = kind == "text" and text_in(fields, "containerId")
		if container then
			inside[#inside + 1] = { id = id, number = number, container = container, text = text_in(fields, "originalText") or text_in(fields, "text") or "", place = place_of(fields), text_size = schema.number_from_json(fields.fontSize), align = ALIGNS[text_in(fields, "textAlign") or ""], own = own.item }
		end
	end }, pause)
	if not root then return nil, why end
	local kind, all, files = root.fields.type, root.fields.elements, root.fields.files
	if not kind or kind.value ~= "excalidraw" or not all then return nil, "it isn't an Excalidraw file" end
	for _, one in ipairs(inside) do
		local around, own = there[one.container], there[one.id]
		if around and own and not around.text then around.text, own.item = one, nil end
	end
	local contents = files and schema.fields_from_json(files.value) or {}
	for _, own in ipairs(order) do
		if pause then pause() end
		local item = own.item
		if not item then continue end
		local what, belongs, look, text = item.content, item.metadata, item.style, own.text
		if belongs.frame and not there[belongs.frame] then belongs.frame = nil end
		if what.discriminator == "line" then
			for _, one in ipairs({ what.source_end, what.target_end }) do if not one.connected_item_id or not there[one.connected_item_id] then one.connected_item_id, one.is_aimed = nil, false end end
			what.text = text and text.text
		elseif what.discriminator == "shape" then what.text = text and text.text
		elseif what.discriminator == "picture" then
			local file = schema.fields_from_json(contents[what.address or ""])
			what.address = file and text_in(file, "dataURL")
		else end
		if text then look.text_size, look.align = text.text_size, text.align end
		items[#items + 1] = item
	end
	local state = root.fields.appState
	local shown = state and schema.fields_from_json(state.value)
	local board = { items = items, supported_features = HOLDS, background = shown and text_in(shown, "viewBackgroundColor") } --: is(board, boards.Board)
	return { root = root, file = { format = M.FORMAT, content = content, board = board }, elements = there }, nil
end

local function read(content, pause)
	--: is(content, String); is(pause, Optional(Function({}, {})))
	--: returns(Optional(boards.File), Optional(String))
	local all, why = read_all(content, pause)
	return all and all.file, why
end

-- Writing ----------------------------------------------------------------------------------------------

-- Points as an element has them, with where it begins.
local function put_points(fields, points)
	--: is(fields, Fields); is(points, List(Point))
	--: returns()
	local first, items = points[1] or { x = 0, y = 0 }, {} --: is(items, List(Json))
	for i, one in ipairs(points) do items[i] = list({ one.x - first.x, one.y - first.y }) end
	fields.x, fields.y, fields.points = first.x, first.y, list(items)
end

-- What is there of an item in the fields of its element. Of `was` and of what it's now, only the difference is written, so nothing here has to be as Excalidraw would say it.
local function fields_of(item)
	--: is(item, Item)
	--: returns(Fields)
	local place, look, belongs, what, groups = item.rectangle, item.style, item.metadata, item.content, {} --: is(groups, List(Json))
	for i, one in ipairs(belongs.groups) do groups[i] = one end
	local fields = { x = place.x, y = place.y, width = place.width, height = place.height, angle = place.turned_radians, backgroundColor = look.fill or "transparent", strokeStyle = look.dash or "solid", groupIds = list(groups), frameId = belongs.frame or NOTHING,
		link = belongs.link or NOTHING, locked = belongs.is_locked, roundness = look.is_rounded and object({ type = what.discriminator == "shape" and what.shape == "rectangle" and 3 or 2 }) or NOTHING } --: is(fields, Fields)
	if look.color then fields.strokeColor = look.color end
	if look.line_width then fields.strokeWidth = look.line_width end
	if look.opacity then fields.opacity = math.floor(look.opacity * 100 + 0.5) end
	if what.discriminator == "text" then
		fields.text, fields.originalText, fields.autoResize, fields.fontSize, fields.textAlign = what.text, what.text, not what.is_wrapped, look.text_size or FONT_PIXELS, look.align or "left"
	elseif what.discriminator == "group" then fields.name = what.text ~= "" and what.text or NOTHING
	elseif what.discriminator == "address" then fields.link = what.address
	elseif what.discriminator == "stroke" then put_points(fields, changing.get_absolute_points(item))
	elseif what.discriminator == "line" then
		put_points(fields, changing.get_absolute_points(item))
		local function put_end(own, binding, arrow)
			--: is(own, boards.LineEnd); is(binding, String); is(arrow, String)
			--: returns()
			-- The way that Excalidraw converts when it reads it, as it knows the font and so how large everything is.
			fields[binding] = own.connected_item_id and object({ elementId = own.connected_item_id, focus = 0, gap = 1 }) or NOTHING
			fields[arrow] = own.has_arrow and "arrow" or NOTHING
		end
		put_end(what.source_end, "startBinding", "startArrowhead")
		put_end(what.target_end, "endBinding", "endArrowhead")
	elseif what.discriminator == "picture" then
		local crop = what.crop
		fields.scale = list({ what.is_mirrored_across and -1 or 1, what.is_mirrored_down and -1 or 1 })
		fields.crop = crop and object({ x = crop.x, y = crop.y, width = crop.width, height = crop.height, naturalWidth = crop.of_width, naturalHeight = crop.of_height }) or NOTHING
	else return fields end
	return fields
end

local function words_of(item)
	--: is(item, Item)
	--: returns(Optional(String))
	local what = item.content
	if what.discriminator == "shape" or what.discriminator == "line" then return what.text ~= "" and what.text or nil else return nil end
end

local function type_of(item)
	--: is(item, Item)
	--: returns(Optional(String))
	local what = item.content
	if what.discriminator == "text" then return not what.is_markdown and "text" or nil elseif what.discriminator == "shape" then return what.shape elseif what.discriminator == "address" then return "embeddable" elseif what.discriminator == "group" then return "frame"
	elseif what.discriminator == "picture" then return "image" elseif what.discriminator == "stroke" then return what.is_free and "freedraw" or "line" elseif what.discriminator == "line" then return "arrow" else return nil end
end

function M.reader(tools)
	--: is(tools, readers.BoardReaderDependencies)
	--: returns(readers.BoardCodec)
	local function random_number()
		--: returns(Number)
		local a, b, c, d = tools.random_bytes(4):byte(1, 4)
		return ((a or 0) % 128) * 16777216 + (b or 0) * 65536 + (c or 0) * 256 + (d or 0)
	end
	local function now_ms()
		--: returns(Number)
		return math.floor(tools.now_unix_seconds() * 1000)
	end

	local function element(id, kind, fields)
		--: is(id, String); is(kind, String); is(fields, Fields)
		--: returns(Fields)
		local all = { id = id, type = kind, angle = 0, strokeColor = "#1e1e1e", backgroundColor = "transparent", fillStyle = "solid", strokeWidth = 2, strokeStyle = "solid", roughness = 1, opacity = 100,
			groupIds = list({}), frameId = NOTHING, roundness = NOTHING, seed = random_number(), version = 1, versionNonce = random_number(), isDeleted = false, boundElements = list({}), updated = now_ms(), link = NOTHING, locked = false } --: is(all, Fields)
		if kind == "text" then
			all.fontSize, all.fontFamily, all.textAlign, all.verticalAlign, all.containerId, all.lineHeight, all.autoResize = FONT_PIXELS, 5, "left", "top", NOTHING, LINE, true
		elseif kind == "arrow" or kind == "line" then
			all.lastCommittedPoint, all.startBinding, all.endBinding, all.startArrowhead, all.endArrowhead = NOTHING, NOTHING, NOTHING, NOTHING, NOTHING
		elseif kind == "freedraw" then all.pressures, all.simulatePressure = list({}), true
		elseif kind == "image" then all.status, all.scale = "saved", list({ 1, 1 }) end
		for name, value in pairs(fields) do all[name] = value end
		return all
	end

	-- was: what read_all made of content.
	local function write_over(was, content, board, pause)
		--: is(was, Read); is(content, String); is(board, boards.Board); is(pause, Optional(Function({}, {})))
		--: returns(Optional(boards.File), Optional(String))
		local list_there = was.root.fields.elements
		-- All fields that an element has in the file.
		local function fields_in(number)
			--: is(number, Number)
			--: returns(Fields)
			local place = list_there and list_there.items[number]
			return place and schema.fields_from_json(json_places.open(content, place).value) or {}
		end
		local there, now, wanted, dropped, pictures, needs = was.elements, {}, {}, {}, {}, {}
		--: is(now, Set(String)); is(wanted, List(json_items.Wanted)); is(dropped, List(Number)); is(pictures, List({ id = String, address = String })); is(needs, Map(String, Map(String, String)))
		-- What each thing says that refers to it: lines and texts, by id. "": not any more.
		local function refer(thing, id, kind)
			--: is(thing, Optional(String)); is(id, String); is(kind, String)
			--: returns()
			if not thing then return end
			local own = needs[thing] or {}
			needs[thing], own[id] = own, kind
		end
		for _, item in ipairs(board.items) do now[item.id] = true end
		for id, own in pairs(there) do
			local item = own.item
			if not item or now[id] then continue end
			dropped[#dropped + 1] = own.number
			if own.text then dropped[#dropped + 1] = own.text.number end
			local line = item.content.discriminator == "line" and item.content or nil
			if line then
				refer(line.source_end.connected_item_id, id, "")
				refer(line.target_end.connected_item_id, id, "")
			end
		end
		local function changed(fields)
			--: is(fields, Fields)
			--: returns()
			-- By these Excalidraw knows which of two is the newer one.
			fields.versionNonce, fields.updated = random_number(), now_ms()
		end
		local by_id, versions = {}, {} --: is(by_id, Map(String, json_items.Wanted)); is(versions, Map(Number, Number))
		for _, one in pairs(there) do versions[one.number] = one.version end
		for _, item in ipairs(board.items) do
			if pause then pause() end
			local id, what, look = item.id, item.content, item.style
			local own, words = there[id], words_of(item)
			local before = own and own.item
			local fields = fields_of(item)
			local one = { number = own and own.number, set = fields, gone = {} } --: is(one, json_items.Wanted)
			local line, line_before = what.discriminator == "line" and what or nil, before and before.content.discriminator == "line" and before.content or nil
			if line_before and line then
				if line_before.source_end.connected_item_id ~= line.source_end.connected_item_id then refer(line_before.source_end.connected_item_id, id, "") end
				if line_before.target_end.connected_item_id ~= line.target_end.connected_item_id then refer(line_before.target_end.connected_item_id, id, "") end
			end
			if line then
				if line_before == nil or line_before.source_end.connected_item_id ~= line.source_end.connected_item_id then refer(line.source_end.connected_item_id, id, "arrow") end
				if line_before == nil or line_before.target_end.connected_item_id ~= line.target_end.connected_item_id then refer(line.target_end.connected_item_id, id, "arrow") end
			end
			local picture, picture_before = what.discriminator == "picture" and what or nil, before and before.content.discriminator == "picture" and before.content or nil
			local address = picture and picture.address
			if address and (not picture_before or picture_before.address ~= address) then
				local file = hash.hex_from_bytes(hash.sha256(address)):sub(1, 40)
				fields.fileId = file
				pictures[#pictures + 1] = { id = file, address = address }
			end
			if before and own then
				one.set, one.gone = json_items.different(fields_of(before), fields)
				if line and (one.set.points or one.set.x or one.set.y) and number_in(fields_in(own.number), "angle") ~= 0 then one.set.angle = 0 end
				if one.set.height and own.kind == "stickynote" then one.set.baseHeight = item.rectangle.height end
			else
				local kind = type_of(item)
				if not kind then return nil, what.discriminator == "text" and "Excalidraw has no Markdown text" or ("Excalidraw has no %s"):format(what.discriminator) end
				if #changing.get_absolute_points(item) == 1 then return nil, "a line needs two points" end
				one.set = element(id, kind, fields)
			end
			wanted[#wanted + 1], by_id[id] = one, one
			-- The text in it.
			local text = own and own.text
			local text_before = before and words_of(before)
			if text and not words then
				dropped[#dropped + 1] = text.number
				refer(id, text.id, "")
			elseif words then
				local size, x, y = look.text_size or FONT_PIXELS, changing.middle(item)
				local set, width, height = {}, measured(words, size) --: is(set, Fields)
				if text and before and text_before then
					local has_grown = words ~= text_before or size ~= (before.style.text_size or FONT_PIXELS)
					if words ~= text_before then set.text, set.originalText = words, words end
					if size ~= (before.style.text_size or FONT_PIXELS) then set.fontSize = size end
					if look.align and look.align ~= before.style.align then set.textAlign = look.align end
					if before.rectangle.turned_radians ~= item.rectangle.turned_radians then set.angle = item.rectangle.turned_radians end
					if look.color and look.color ~= before.style.color then set.strokeColor = look.color end
					local at, was_x, was_y = text.place, changing.middle(before)
					local text_x, text_y = at.x + x - was_x, at.y + y - was_y
					if has_grown then
						if look.align ~= "left" then text_x = text_x + (at.width - width) * (look.align == "right" and 1 or 0.5) end
						text_y = text_y + (at.height - height) / 2
						set.width, set.height = width, height
					end
					if text_x ~= at.x then set.x = text_x end
					if text_y ~= at.y then set.y = text_y end
					wanted[#wanted + 1] = { number = text.number, set = set, gone = {} }
				else
					local text_id = hash.hex_from_bytes(tools.random_bytes(10))
					set = { x = x - width / 2, y = y - height / 2, width = width, height = height, text = words, originalText = words, fontSize = size, textAlign = look.align or "center", verticalAlign = "middle", containerId = id, angle = item.rectangle.turned_radians,
						frameId = fields.frameId, groupIds = fields.groupIds }
					if look.color then set.strokeColor = look.color end
					wanted[#wanted + 1] = { number = nil, set = element(text_id, "text", set), gone = {} }
					refer(id, text_id, "text")
				end
			end
		end
		for thing, all in pairs(needs) do
			local one, own, kept, has = by_id[thing], there[thing], {}, {} --: is(kept, List(Json)); is(has, Set(String))
			if not one then continue end
			for _, each in ipairs(own and schema.items_from_json(fields_in(own.number).boundElements) or {}) do
				local bound = schema.fields_from_json(each)
				local id = bound and text_in(bound, "id") or ""
				if all[id] ~= "" and not has[id] then kept[#kept + 1], has[id] = each, true end
			end
			local ids = {} --: is(ids, List(String))
			for id, kind in pairs(all) do if kind ~= "" and not has[id] then ids[#ids + 1] = id end end
			table.sort(ids)
			for _, id in ipairs(ids) do kept[#kept + 1] = object({ id = id, type = all[id] or "" }) end
			one.set.boundElements = list(kept)
		end
		for _, one in ipairs(wanted) do
			local number = one.number
			if number and (next(one.set) or next(one.gone)) then
				one.set.version = (versions[number] or 0) + 1
				changed(one.set)
			end
		end
		local text, root = content, was.root
		if #pictures > 0 then
			local changes, files = json_places.changes(text), was.root.fields.files
			local known = files and schema.fields_from_json(files.value) or {}
			local all = {} --: is(all, Fields)
			for _, one in ipairs(pictures) do
				local file = object({ mimeType = one.address:match("^data:([^;,]+)") or "image/png", id = one.id, dataURL = one.address, created = now_ms(), lastRetrieved = now_ms() })
				all[one.id] = file
				if files and not known[one.id] then changes.set(files, one.id, file) end
			end
			if not files then changes.set(was.root, "files", object(all)) end
			text = changes.text()
			local again, problem = json_places.outline(text, { elements = function() end }, pause)
			if not again then return nil, problem end
			root = again
		end
		local new, problem = json_items.write(text, root, "elements", wanted, dropped, pause)
		if not new then return nil, problem end
		return { format = M.FORMAT, content = new, board = board }, nil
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
	return { format = M.FORMAT, read = read, write = write, change = change, new = function() return read('{\n  "type": "excalidraw",\n  "version": 2,\n  "source": "https://excalidraw.com",\n  "elements": [],\n  "appState": {},\n  "files": {}\n}\n', nil) or error("it can be read") end }
end

return M
