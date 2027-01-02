-- lua/boards: what others wrote on a board stays as they wrote it, but for what is changed. The example is from https://jsoncanvas.org.
local support = ...
local neighbors = require("pdog_tests.neighbors")
local json = require("web.json")
local displayed_text = require("boards.displayed_text")
local drawings = require("drawings.drawing")

local function reader_of(world, module)
	return module.reader({ now_ms = world.tools.now_ms, schedule = world.tools.schedule, random_bytes = world.tools.random_bytes, now_unix_seconds = function() return 1798243200 end })
end
local IMPLS = {}
function IMPLS.canvas(world) return reader_of(world, require("boards.canvas")) end
function IMPLS.excalidraw(world) return reader_of(world, require("boards.excalidraw")) end
function IMPLS.tldraw(world) return reader_of(world, { reader = require("boards.tldraw").create_tldraw_board_codec }) end

local function place(x, y, width, height) return { x = x, y = y, width = width, height = height, turned_radians = 0 } end
local LOOK, BELONGS = { is_rounded = true }, { groups = {}, is_locked = false }
local function new(id, what, at) return { discriminator = "add", item = { id = id, rectangle = at, style = LOOK, metadata = BELONGS, content = what } } end
local function called(file, id) for _, one in ipairs(file.board.items) do if one.id == id then return one end end end
-- The file after the edits, all of which have to fit.
local function change(reader, content, edits)
	local file, unfit, why = reader.change(content, edits)
	assert(file, why)
	support.eq(#unfit, 0, "what doesn't fit")
	return file
end

local CHECKS_OF = {}
function CHECKS_OF.canvas(_, reader, eq)
	local content = [[
{
	"nodes":[
		{"id":"754a8ef995f366bc","type":"group","x":-300,"y":-460,"width":610,"height":200,"label":"JSON Canvas"},
		{"id":"8132d4d894c80022","type":"file","file":"readme.md","x":-280,"y":-200,"width":570,"height":560,"color":"6","subpath":"#Part"},
		{"id":"7efdbbe0c4742315","type":"text","text":"Learn \u00e4","x":-280,"y":-440,"width":217,"height":80,"of":{"a plugin": [1.50, null]}},
		{"id":"0ba565e7f30e0652","type":"link","url":"https://example.org","x":360,"y":-400,"width":400,"height":400,"color":"#FF0000"},
		{"id":"new","type":"later","x":0,"y":0,"width":1,"height":1}
	],
	"edges":[
		{"id":"6fa11ab87f90b8af","fromNode":"7efdbbe0c4742315","fromSide":"right","toNode":"8132d4d894c80022","toSide":"left","toEnd":"none"},
		{"id":"x","fromNode":"nowhere","toNode":"8132d4d894c80022"}
	], "metadata": {"version": "1.0-1.0"}
}
]]
	local file = assert(reader.read(content))
	local kinds, lines = {}, {}
	for _, one in ipairs(file.board.items) do
		if one.content.discriminator == "line" then lines[#lines + 1] = one else kinds[#kinds + 1] = one.content.discriminator .. (one.style.color and " " .. one.style.color or "") end
	end
	eq(table.concat(kinds, ", "), "group, file purple, text, address #FF0000, unknown", "things")
	local FILE, TEXT, LINE = "8132d4d894c80022", "7efdbbe0c4742315", "6fa11ab87f90b8af"
	eq(called(file, FILE).content.address .. called(file, FILE).content.subpath .. called(file, TEXT).content.text .. called(file, "new").content.name, "readme.mdPartLearn älater", "what they say")
	eq(#lines, 1, "one leads nowhere")
	local at, points = lines[1].rectangle, lines[1].content.relative_points
	eq(table.concat({ at.x + points[1].x, at.y + points[1].y, at.x + points[2].x, at.y + points[2].y, tostring(lines[1].content.target_end.has_arrow) }, " "), "-63 -400 -280 80 false", "from side to side")
	eq(change(reader, content, {}).content, content, "nothing changed")
	-- Only what changes is another one.
	local changed = change(reader, content, { { discriminator = "what", id = TEXT, content = { discriminator = "text", text = "So \"it\" is", is_markdown = true, is_wrapped = true } }, { discriminator = "place", id = "new", rectangle = place(0, 7.4, 1, 1) } })
	eq(changed.content, (content:gsub('"Learn \\u00e4"', function() return '"So \\"it\\" is"' end):gsub('"later","x":0,"y":0', '"later","x":0,"y":7')), "only that")
	changed = change(reader, content, { { discriminator = "remove", id = TEXT }, { discriminator = "remove", id = LINE } })
	eq(changed.content, (content:gsub('[^\n]*7efdbbe0c4742315","type[^\n]*\n', ""):gsub('%s*{"id":"6fa[^\n]*', "")), "with its line")
	changed = change(reader, "", { new("one", { discriminator = "file", address = "a.md", subpath = "^x" }, place(0, 0, 10, 10)) })
	eq(called(assert(reader.read(changed.content)), "one").content.address .. called(changed, "one").content.subpath, "a.md^x", "in a file that was empty")
	eq(reader.change(content, { new("one", { discriminator = "shape", shape = "ellipse" }, place(0, 0, 1, 1)) }), nil, "there are no shapes")
	eq(reader.read("[1, 2"), nil, "not a board")
	eq(reader.read("[]"), nil, "not a board either")
end

function CHECKS_OF.excalidraw(_, reader, eq)
	local file = change(reader, reader.new().content, { new("one", { discriminator = "shape", shape = "diamond", text = "Is it ripe?" }, place(0, 0, 200, 100)), new("two", { discriminator = "text", text = "A text\nof two lines", is_markdown = false, is_wrapped = false }, place(0, 900, 1, 1)) })
	-- A field that nobody knows, and a number that is written another way, stay.
	local UNKNOWN = '"of":{"b" : 1.50,"a":[ ]}'
	local content, count = file.content:gsub('"version":%d+', function(version) return UNKNOWN .. "," .. version end)
	assert(count >= 3, "a text in a shape is an element of its own")
	local changed = change(reader, content, { { discriminator = "what", id = "one", content = { discriminator = "shape", shape = "diamond", text = "Is it?" } } })
	eq(called(assert(reader.read(changed.content)), "one").content.text, "Is it?")
	local _, left = changed.content:gsub('"of":{"b" : 1.50,"a":%[ %]}', "")
	eq(left, count, "unknown fields")
	-- Its text goes along with it.
	local without = change(reader, changed.content, { { discriminator = "remove", id = "one" } })
	local kept = 0
	for _, one in ipairs(assert(json.parse(without.content, 100)).fields.elements.items) do if one.fields.isDeleted ~= true then kept = kept + 1 end end
	eq(kept, 1, "only the other text")
	eq(reader.read("[1, 2"), nil, "not a board")
end

-- A file with these records. schema: as the file has it.
local function create_tldraw_file_content(schema, records)
	return ('{"tldrawFileFormatVersion":1,"schema":%s,"records":[\n{"typeName":"document","id":"document:document","gridSize":10},\n{"typeName":"page","id":"page:one","name":"One","index":"a1"}%s\n]}'):format(schema, #records > 0 and ",\n" .. table.concat(records, ",\n") or "")
end
local CURRENT_TLDRAW_SCHEMA = '{"schemaVersion":2,"sequences":{"com.tldraw.store":5,"com.tldraw.shape":4,"com.tldraw.shape.geo":14,"com.tldraw.shape.arrow":8,"com.tldraw.shape.frame":1,"com.tldraw.shape.image":7,"com.tldraw.binding.arrow":1}}'
local function create_tldraw_rectangle(id, parent_id, x, y, rotation)
	return ('{"typeName":"shape","id":"shape:%s","type":"geo","parentId":"%s","index":"a1","x":%s, "y":%s,"rotation":%s,"opacity":0.5,"isLocked":false,"meta":{"b" : 1.50},"props":{"geo":"rectangle","w":100,"h":50,"growY":0,"color":"blue","labelColor":"black","fill":"pattern","dash":"draw","size":"m","font":"draw","align":"middle","verticalAlign":"middle","url":"","scale":1,"flipX":false,"flipY":false,"richText":{"type":"doc","content":[{"type":"paragraph","content":[{"type":"text","text":"Bold","marks":[{"type":"bold"}]}]},{"type":"paragraph"}]},"ofNobody":[ ]}}'):format(id, parent_id, x, y, rotation)
end

function CHECKS_OF.tldraw(_, reader, eq)
	local function edit_rectangle(id, rectangle) return { discriminator = "place", id = id, rectangle = rectangle } end
	local frame = '{"typeName":"shape","id":"shape:frame","type":"frame","parentId":"page:one","index":"a2","x":1000,"y":100,"rotation":0,"opacity":1,"isLocked":false,"meta":{},"props":{"w":300,"h":200,"name":"A frame","color":"black"}}'
	local arrow = '{"typeName":"shape","id":"shape:arrow","type":"arrow","parentId":"page:one","index":"a4","x":0,"y":0,"rotation":0,"opacity":1,"isLocked":false,"meta":{},"props":{"kind":"arc","start":{"x":0,"y":0},"end":{"x":9,"y":0},"bend":0,"arrowheadStart":"none","arrowheadEnd":"arrow","color":"red","size":"m","dash":"solid"}}'
	local function create_binding(terminal, shape_id) return ('{"typeName":"binding","id":"binding:%s","type":"arrow","fromId":"shape:arrow","toId":"shape:%s","meta":{},"props":{"terminal":"%s","normalizedAnchor":{"x":0.5,"y":0.5},"isExact":false,"isPrecise":false,"snap":"none"}}'):format(terminal, shape_id, terminal) end
	local content = create_tldraw_file_content(CURRENT_TLDRAW_SCHEMA, {
		create_tldraw_rectangle("first", "page:one", 0, 0, 0), frame, create_tldraw_rectangle("inside", "shape:frame", 20, 30, 0), arrow, create_binding("start", "first"), create_binding("end", "inside"),
	})
	local file = assert(reader.read(content))
	eq(file.board.read_only_reason, nil, "it can be changed")
	eq(called(file, "inside").rectangle.x .. " " .. called(file, "inside").rectangle.y .. " " .. called(file, "inside").metadata.frame .. " " .. called(file, "inside").content.text, "1020 130 frame Bold\n", "inside the frame")
	local line = called(file, "arrow").content
	eq(line.source_end.connected_item_id .. " " .. line.target_end.connected_item_id .. " " .. tostring(line.target_end.is_aimed), "first inside true", "the arrow is attached")
	eq(change(reader, content, {}).content, content, "nothing changed")
	eq(assert(reader.write(content, file.board)).content, content, "nothing changed either")

	-- What is in a frame is relative to it, so only the frame gets another place in the file.
	local moved = { edit_rectangle("frame", place(1007, 100, 300, 200)), edit_rectangle("inside", place(1027, 130, 100, 50)) }
	eq(change(reader, content, moved).content, (content:gsub('"x":1000,', '"x":1007,')), "only the frame")
	local changed = change(reader, content, { { discriminator = "what", id = "first", content = { discriminator = "shape", shape = "rectangle", text = "Bold\nplain" } } })
	local function without_first_rich_text(text) return (text:gsub('"richText":%b{}', "", 1)) end
	eq(without_first_rich_text(changed.content), without_first_rich_text(content), "only the text")
	local paragraphs = json.parse(changed.content, 100).fields.records.items[3].fields.props.fields.richText.fields.content.items
	eq(paragraphs[1].fields.content.items[1].fields.marks.items[1].fields.type .. " " .. paragraphs[2].fields.content.items[1].fields.text, "bold plain", "the other paragraph keeps its format")
	-- Without the shape that it's attached to, the arrow isn't attached any more.
	local without = change(reader, content, { { discriminator = "remove", id = "first" } })
	eq(without.content:find("binding:start", 1, true) or without.content:find("shape:first", 1, true), nil, "the binding goes with the shape")
	eq(called(assert(reader.read(without.content)), "arrow").content.source_end.connected_item_id, nil)

	-- A new item in an older file has only the fields that this version had: tldraw refuses the whole file otherwise.
	local old_schema = '{"schemaVersion":1,"storeVersion":4,"recordVersions":{"shape":{"version":3,"subTypeKey":"type","subTypeVersions":{"geo":7,"arrow":1}},"page":{"version":1}}}'
	local old = change(reader, create_tldraw_file_content(old_schema, {}), { new("one", { discriminator = "shape", shape = "star", text = "Old" }, place(1, 2, 30, 40)) })
	local record = json.parse(old.content, 100).fields.records.items[3].fields
	eq(record.props.fields.text .. " " .. tostring(record.props.fields.richText) .. " " .. tostring(record.props.fields.scale) .. " " .. record.props.fields.geo, "Old nil nil star", "the fields of its version")
	eq(called(assert(reader.read(old.content)), "one").rectangle.width, 30)

	local newer = assert(reader.read((content:gsub('"com.tldraw.shape.geo":14', '"com.tldraw.shape.geo":9999'))))
	eq(newer.board.read_only_reason ~= nil and #newer.board.items, 4, "a newer file can be seen")
	eq(reader.change(newer.content, { { discriminator = "remove", id = "first" } }), nil, "but not changed")

	-- Parents in a circle, and a picture that would be loaded from the web.
	local hostile = assert(reader.read(create_tldraw_file_content(CURRENT_TLDRAW_SCHEMA, {
		create_tldraw_rectangle("a", "shape:b", 0, 0, 0), create_tldraw_rectangle("b", "shape:a", 0, 0, 0), create_tldraw_rectangle("c", "page:one", 1e300, 0, 0),
		'{"typeName":"asset","id":"asset:web","type":"image","meta":{},"props":{"src":"https://example.org/a.png","w":1,"h":1}}',
		'{"typeName":"shape","id":"shape:web","type":"image","parentId":"page:one","index":"a1","x":0,"y":0,"rotation":0,"props":{"w":10,"h":10,"assetId":"asset:web"}}',
	})))
	eq(#hostile.board.items, 2, "the circle is on no page")
	eq(called(hostile, "web").content.address, nil, "nothing is loaded from the web")
	eq(#hostile.board.display_losses, 2, "both are reported")

	-- A text that would take gigabytes if all of it were laid out, and many texts on top of each other.
	local long_text = ("é "):rep(1000000)
	local long = assert(reader.read((content:gsub('"Bold"', function() return '"' .. long_text .. '"' end, 1))))
	eq(#displayed_text.get_displayed_text(called(long, "first").content.text) < 100000, true, "only the beginning is laid out")
	eq(#long.board.display_losses, 1, "which is reported")
	local crowded = {}
	for i = 1, 50 do crowded[i] = { id = "crowded " .. i, rectangle = place(0, 0, 9, 9), style = {}, metadata = { groups = {} }, content = { discriminator = "shape", shape = "rectangle", text = ("x"):rep(20000) } } end
	local without_text = displayed_text.find_items_with_too_much_text(crowded, function() return false end)
	eq(tostring(without_text["crowded 1"]) .. " " .. tostring(without_text["crowded 40"]) .. " " .. tostring(without_text["crowded 41"]) .. " " .. tostring(without_text["crowded 50"]), "true true nil nil", "the texts in front are shown")

	local first_version = '{"name":"Old","document":{"version":15.5,"pages":{"page":{"id":"page","name":"Page","childIndex":1,"bindings":{},"shapes":{"r":{"id":"r","type":"rectangle","parentId":"page","childIndex":1,"point":[5,6],"size":[70,80],"rotation":0,"label":"Hi","style":{"color":"indigo","size":"small","dash":"solid","isFilled":false}}}}},"assets":{}}}'
	local converted = assert(reader.read(first_version))
	eq(called(converted, "r").rectangle.x .. " " .. called(converted, "r").rectangle.height .. " " .. called(converted, "r").content.text, "5 80 Hi", "a file of tldraw 1")
	eq(change(reader, first_version, {}).content, first_version, "it stays one until something changes")
	local moved_old = change(reader, first_version, { edit_rectangle("r", place(9, 6, 70, 80)) })
	eq(called(assert(reader.read(moved_old.content)), "r").rectangle.x, 9)
	eq(reader.read("[1, 2"), nil, "not a board")
	eq(reader.read("{}"), nil, "not a board either")
end

local tests = {}
for of, check in pairs(CHECKS_OF) do tests["own_" .. of] = neighbors.each(support, { [of] = IMPLS[of] }, { own = check })["own_" .. of] end

function tests.a_drawing_item_keeps_text_that_is_not_utf8()
	local text = "caf\233"
	local item = new("one", { discriminator = "text", text = text, is_markdown = false, is_wrapped = false }, place(0, 0, 10, 10)).item
	local saved = json.serialize_surrogateescape(drawings.serialize_items({ item }))
	local items = drawings.parse_items((json.parse_surrogateescape(saved)))
	support.eq(#items, 1)
	support.eq(items[1].content.text, text)
end
return tests
