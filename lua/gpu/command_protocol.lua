-- What the process that has the lists tells the one that has the card, as
-- bytes: pictures by numbers of its own, records and pixels, and the steps of
-- gpu.vulkan_device. One writes it (draw.gpu_painter), the other does it.
--
--   orders.pack(memory, words, count, steps, pictures) -> an order: a list of Bytes, one after the other. words: UInt32s,
--     of which the first `count` are used, at least 1; steps: a list of numbers that `code` made; pictures: UInt32s whose
--     words follow. They're not copied, so nothing may write to them until the order is sent
--   orders.code[kind](out, ...) adds one of these steps to out:
--     picture(out, id, kind, w, h), kind as gpu.vulkan_device has it; gone(out, id)
--     upload(out, into, at, x, y, w, h): at: the word where its pixels begin
--     copy(out, from, into, x, y, w, h, to_x, to_y)
--     records(out, id, at, count): these words are records that stay there
--     update_records(out, id, at, to_word, count): these words replace those of kept records from word `to_word` on,
--       before the steps of this order run
--     draw(out, into, x, y, w, h, clear, left, top, draws, maps): draws:
--       { first, count, masks, picture, behind, how, map, ... }, seven
--       numbers for each, 0 for no picture; how: orders.over, orders.replaces,
--       orders.plain: over, and all its items are plain (gpu.interface), or orders.planes: converts a picture of a film (planes.frag); map: which one of maps, from 1.
--       maps: { records, items, x0, y0, x1, y1, ... }, MAP numbers for each:
--       records: 0 for this order's; items: the word at which they begin; the
--       clip; then the bits of gpu.interface's reals
--     read(out, from, x, y, w, h, at): answered with these pixels, which belong
--       at that byte of the caller's memory
--     solid(out, into, clear, draws): triangles into a picture of the kind "solid" (gpu.vulkan_device). draws: { records, picture,
--       blends, count, x, y, w, h, pixels, index_at, index_size, constants..., ... }: eleven numbers and then gpu.triangle_pipeline.CONSTANTS for each; records: which were kept
--       under this number, never this order's; picture: 0 for none; blends: 1 or 0
--     shrink(out, from, into, by, x, y, w, h): this part of a "color" picture from a "solid" one that is `by` times as large
--   orders.run(card, memory, source, there) -> a Ticket and the Answers, or
--     nil and why not. there: what stays from one order to the next: { pictures
--     = {}, records = {}, before = {} } at first. The caller may add pictures
--     to it; before: by their number, what is called before one is written to. source: { size, read(into, from, count) },
--     which writes these bytes of the order at the start of `into`
local gpu = require("gpu.vulkan_device")
local interface = require("gpu.interface")
local solid = require("gpu.triangle_pipeline")
local memories = require("bind.memory")

--: local Bytes = memories.Bytes
--: local Card = gpu.Card
--: local Picture = gpu.Picture
--: local Room = gpu.Room
--: local Ticket = gpu.Ticket
--: local Step = gpu.Step
--: local Draw = gpu.Draw
--: There = { pictures = Map(Number, Picture), records = Map(Number, gpu.Buffer), before = Map(Number, Function({}, {})) }
--: Source = { size = Number, read = Function({ Bytes, Number, Number }, {}) }
--: Answer = { room = Room, at = Number, size = Number }

local PICTURE, GONE, UPLOAD, COPY, DRAW, READ, RECORDS, SOLID, SHRINK, UPDATE_RECORDS = 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
local KINDS = { "mask", "color", "solid" }
-- How many numbers a draw of a "solid" step has before its constants.
local SOLID_FIELDS = 11
local HEAD = 3 -- how many steps' numbers, words of data, a sign that it's an order
local SIGN = 0x6f726431
local FIELDS = 7

local M = { source_over = 0, replaces = 1, plain = 2, planes = 3 }

local MAP = 6 + #interface.reals
M.MAP = MAP

local function add(out, ...)
	--: is(out, List(Number))
	--: returns()
	for _, value in ipairs({ ... }) do out[#out + 1] = value end
end

M.code = {
	picture = function(out, id, kind, w, h) add(out, PICTURE, id, kind == "mask" and 1 or kind == "solid" and 3 or 2, w, h) end,
	gone = function(out, id) add(out, GONE, id) end,
	upload = function(out, into, at, x, y, w, h) add(out, UPLOAD, into, at, x, y, w, h) end,
	copy = function(out, from, into, x, y, w, h, to_x, to_y) add(out, COPY, from, into, x, y, w, h, to_x, to_y) end,
	records = function(out, id, at, count) add(out, RECORDS, id, at, count) end,
	update_records = function(out, id, at, to_word, count)
		--: is(out, List(Number)); is(id, Number); is(at, Number); is(to_word, Number); is(count, Number)
		--: returns()
		add(out, UPDATE_RECORDS, id, at, to_word, count)
	end,
	draw = function(out, into, x, y, w, h, clear, left, top, draws, maps)
		--: is(clear, Boolean)
		--: is(draws, List(Number))
		--: is(maps, List(Number))
		add(out, DRAW, into, x, y, w, h, clear and 1 or 0, left, top, #draws / FIELDS, #maps / MAP)
		for _, value in ipairs(maps) do out[#out + 1] = value end
		for _, value in ipairs(draws) do out[#out + 1] = value end
	end,
	read = function(out, from, x, y, w, h, at) add(out, READ, from, x, y, w, h, at) end,
	shrink = function(out, from, into, by, x, y, w, h) add(out, SHRINK, from, into, by, x, y, w, h) end,
	solid = function(out, into, clear, draws)
		--: is(clear, Boolean)
		--: is(draws, List(Number))
		add(out, SOLID, into, clear and 1 or 0, #draws / (SOLID_FIELDS + solid.CONSTANTS))
		for _, value in ipairs(draws) do out[#out + 1] = value end
	end,
}

function M.pack(memory, words, count, steps, pictures)
	--: is(memory, memories.Memory)
	--: is(words, memories.UInt32s)
	--: is(count, Number)
	--: is(steps, List(Number))
	--: is(pictures, List(memories.UInt32s))
	--: returns(List(Bytes))
	local all, size = memory.UInt32s(HEAD + #steps), count
	for _, picture in ipairs(pictures) do size = size + picture:size() end
	all:set(0, SIGN)
	all:set(1, #steps)
	all:set(2, size)
	for index, value in ipairs(steps) do all:set(HEAD + index - 1, value % 2 ^ 32) end
	local order = { all:bytes(), words:subarray(0, count):bytes() }
	--: is(order, List(Bytes))
	for _, picture in ipairs(pictures) do order[#order + 1] = picture:bytes() end
	return order
end

function M.run(card, memory, source, there)
	--: is(card, Card)
	--: is(memory, memories.Memory)
	--: is(source, Source)
	--: is(there, There)
	--: returns(Optional(Ticket), Optional(OneOf(String, List(Answer))))
	local pictures, kept = there.pictures, there.records
	local head, size = memory.UInt32s(HEAD), math.floor(source.size / 4)
	if size >= HEAD then source.read(head:bytes(), 0, 4 * HEAD) end
	if size < HEAD or head:get(0) ~= SIGN or HEAD + head:get(1) + head:get(2) ~= size then return nil, "this is no order" end
	local at, stop = HEAD, HEAD + head:get(1)
	local all = memory.UInt32s(stop)
	source.read(all:bytes(), 0, 4 * stop)
	-- The words from `from` on, on the card.
	local function on_card(from, count)
		--: is(from, Number); is(count, Number)
		--: returns(Optional(gpu.Buffer), Optional(String))
		return card:filled(4 * count, function(into) source.read(into, 4 * (stop + from), 4 * count) end)
	end
	local data, why = on_card(0, size - stop)
	if not data then return nil, why end
	local records, floats = data, all:floats()
	local function number()
		if at >= stop then error("this order isn't whole", 0) end
		at = at + 1
		return all:get(at - 1)
	end
	local function signed()
		local value = number()
		return value < 2 ^ 31 and value or value - 2 ^ 32
	end
	local function picture()
		local id = number()
		return pictures[id] or error("there is no picture " .. id, 0)
	end
	local steps, rooms, gone = {}, {}, {}
	local gone_records = {}
	--: is(steps, List(Step)); is(rooms, List(Answer)); is(gone, List(Picture)); is(gone_records, List(gpu.Buffer))
	while at < stop do
		local kind = number()
		if kind == PICTURE then
			local id, what, w, h = number(), KINDS[number()] or "", number(), number()
			if pictures[id] then error("there is a picture " .. id .. " already", 0) end
			local new, trouble = card:picture(what, w, h)
			if not new then return nil, trouble end
			pictures[id] = new
		elseif kind == GONE then
			local id = number()
			gone[#gone + 1], pictures[id] = pictures[id], nil
			gone_records[#gone_records + 1], kept[id] = kept[id], nil
		elseif kind == RECORDS then
			local id, from, count = number(), number(), number()
			if kept[id] then error("there are records " .. id .. " already", 0) end
			local new, trouble = on_card(from, count)
			if not new then return nil, trouble end
			kept[id] = new
		elseif kind == UPDATE_RECORDS then
			local id, from, to_word, count = number(), number(), number(), number()
			local updated = kept[id] or error("there are no records " .. id, 0)
			if from + count > size - stop or 4 * (to_word + count) > updated.size then error("these words aren't there", 0) end
			local trouble = card:overwrite_buffer_bytes(updated, 4 * to_word, 4 * count, function(into) source.read(into, 4 * (stop + from), 4 * count) end)
			if trouble then return nil, trouble end
		elseif kind == UPLOAD then
			steps[#steps + 1] = { discriminator = "upload", into = picture(), from = records, parts = { { at = 4 * number(), x = number(), y = number(), w = number(),
				h = number() } } }
		elseif kind == COPY then
			local copied, before = picture(), there.before[all:get(at)]
			if before then before() end
			steps[#steps + 1] = { discriminator = "copy", from = copied, into = picture(), x = number(), y = number(), w = number(), h = number(), to_x = number(),
				to_y = number() }
		elseif kind == DRAW then
			local step = { discriminator = "draw", into = picture(), x = number(), y = number(), w = number(), h = number(), clear = number() == 1,
				left = signed(), top = signed(), draws = {} }
			--: is(step, gpu.Drawing)
			local count, maps = number(), {}
			--: is(maps, List(gpu.By))
			for index = 1, number() do
				local id, items = number(), number()
				local by = { records = id == 0 and records or kept[id] or error("there are no records " .. id, 0), items = items, x0 = number(), y0 = number(), x1 = number(),
					y1 = number(), reals = {} }
				--: is(by, gpu.By)
				for place = 1, #interface.reals do
					by.reals[place] = floats:get(at)
					at = at + 1
				end
				maps[index] = by
			end
			for index = 1, count do
				local first, items, masks, own, behind, how = number(), number(), number(), number(), number(), number()
				local draw = { first = first, count = items, masks = pictures[masks], picture = pictures[own], behind = pictures[behind], replaces = how == M.replaces, is_plain = how == M.plain, is_planes = how == M.planes,
					by = maps[number()] or error("there is no such map", 0) }
				--: is(draw, Draw)
				step.draws[index] = draw
			end
			steps[#steps + 1] = step
		elseif kind == SOLID then
			local step = { discriminator = "solid", into = picture(), clear = number() == 1, draws = {} }
			--: is(step, gpu.Solid)
			for index = 1, number() do
				local id, own = number(), number()
				local draw = { records = kept[id] or error("there are no records " .. id, 0), picture = pictures[own], blends = number() == 1, count = number(), x = number(), y = number(), w = number(),
					h = number(), pixels = number(), index_at = number(), index_size = number(), constants = {} }
				--: is(draw, gpu.SolidDraw)
				for place = 1, solid.CONSTANTS do draw.constants[place] = number() end
				step.draws[index] = draw
			end
			steps[#steps + 1] = step
		elseif kind == SHRINK then
			steps[#steps + 1] = { discriminator = "shrink", from = picture(), into = picture(), by = number(), x = number(), y = number(), w = number(), h = number() }
		elseif kind == READ then
			local step_from, x, y, w, h, place = picture(), number(), number(), number(), number(), number()
			local room, trouble = card:room(w * h * 4)
			if not room then return nil, trouble end
			rooms[#rooms + 1] = { room = room, at = place, size = w * h * 4 }
			steps[#steps + 1] = { discriminator = "read", from = step_from, x = x, y = y, w = w, h = h, into = room }
		else
			error("there is no step " .. kind, 0)
		end
	end
	local ticket, trouble = card:run(steps)
	-- What was drawn with them in this order keeps them for so long.
	for _, one in ipairs(gone) do card:let_go(one) end
	for _, one in ipairs(gone_records) do card:give_back(one) end
	card:give_back(data)
	if not ticket then return nil, trouble end
	return ticket, rooms
end

return M
