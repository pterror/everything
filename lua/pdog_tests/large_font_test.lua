-- Large fonts, whose glyphs are read one by one (text.one_glyph), against
-- HarfBuzz reading the same font whole: the small fonts in the repository
-- taken for large ones, and fonts of CFF2 outlines and of bitmaps made here.
local font_file = require("text.font_file")
local support = ...

local eq, hb, memory = support.eq, support.hb, support.memory

local u16, u32 = support.encode_uint16_big_endian, support.encode_uint32_big_endian

-- A file of these bytes.
local function file_of(bytes)
	local view = memory.view(bytes)
	return {
		size = function() return #bytes end,
		close = function() end,
		read_at = function(_, from, count)
			local first = math.min(from, #bytes)
			return view:subarray(first, math.min(count, #bytes - first))
		end,
	}
end

-- The face read whole and the one whose glyphs aren't, or nil.
local function both(bytes)
	return hb.create_face(memory.view(bytes), 0), hb.create_large_face(assert(font_file.list_face_tables(file_of(bytes))[1]), 0)
end

local function tables_of(bytes)
	local tables = {}
	for tag, one in pairs(assert(font_file.list_face_tables(file_of(bytes))[1])) do tables[tag] = one:read_all_bytes():text(0, one.size) end
	return tables
end

-- All of plain data as text.
local function text_of(value)
	if type(value) ~= "table" then return tostring(value) end
	local keys, parts = {}, {}
	for key in pairs(value) do keys[#keys + 1] = key end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	for i, key in ipairs(keys) do parts[i] = tostring(key) .. "=" .. text_of(value[key]) end
	return "{" .. table.concat(parts, " ") .. "}"
end

local function same_glyph(a, b, glyph)
	eq(text_of(b:get_glyph_extents(glyph)), text_of(a:get_glyph_extents(glyph)), "extents of " .. glyph)
	eq(text_of(b:get_outline(glyph)), text_of(a:get_outline(glyph)), "outline of " .. glyph)
	eq(b:find_color_format(glyph), a:find_color_format(glyph), "color of " .. glyph)
	eq(text_of(b:list_paint_operations(glyph, 0)), text_of(a:list_paint_operations(glyph, 0)), "paint of " .. glyph)
end

-- Compares every step-th glyph; returns the fonts.
local function compare(bytes, variations, step)
	local whole, large = both(bytes)
	assert(large and large.glyph_source, "it is read whole")
	eq(large.glyph_count, whole.glyph_count, "glyphs")
	local a, b = hb.create_font(whole, whole.units_per_em, variations), hb.create_font(large, large.units_per_em, variations)
	for glyph = 0, whole.glyph_count - 1, step or 1 do same_glyph(a, b, glyph) end
	assert(large.glyph_source, "a glyph made it whole")
	return a, b, large
end

local function shape(font, text, script, rtl)
	local glyphs = {}
	font:shape(text, 0, #text, rtl or false, script, nil, function(...) glyphs[#glyphs + 1] = { ... } end)
	return text_of(glyphs)
end

-- One glyph from x 100 to 400 by default, to 600 at the heaviest weight, in
-- CFF2: a subroutine of the font dictionary draws the rest of the box.
local function cff2_font()
	local function op(...) return string.char(...) end
	local function int(v) return op(28) .. u16(v % 65536) end
	local function index(items)
		local offsets, at = { u16(1) }, 1
		for i, item in ipairs(items) do
			at = at + #item
			offsets[i + 1] = u16(at)
		end
		return u32(#items) .. (#items > 0 and op(2) .. table.concat(offsets) .. table.concat(items) or "")
	end
	local HMOVETO, HLINETO, VLINETO, BLEND, CALL = op(22), op(6), op(7), op(16), op(10)
	-- Subroutine 0 is called -107, as there are few.
	local box = int(100) .. HMOVETO .. int(300) .. int(200) .. int(1) .. BLEND .. HLINETO .. int(-107) .. CALL
	local routine = int(700) .. VLINETO .. int(-300) .. int(-200) .. int(1) .. BLEND .. HLINETO
	local glyphs = index({ int(50) .. HMOVETO .. int(10) .. int(10) .. op(5), box, "" })
	-- One region of one axis, from 0 over 1 to 1.
	local regions = u16(1) .. u16(1) .. u16(0) .. u16(16384) .. u16(16384)
	local data = u16(0) .. u16(0) .. u16(1) .. u16(0)
	local store = u16(1) .. u32(12) .. u16(1) .. u32(12 + #regions) .. regions .. data
	local private = int(4) .. op(19)
	local routines = index({ routine })
	local top_size = 4 + 5 + 4
	local store_at = 5 + top_size + 4
	local glyphs_at = store_at + 2 + #store
	local private_at = glyphs_at + #glyphs
	local fonts_at = private_at + #private + #routines
	local top = int(glyphs_at) .. op(17) .. int(fonts_at) .. op(12, 36) .. int(store_at) .. op(24)
	eq(#top, top_size)
	local cff2 = op(2, 0, 5) .. u16(top_size) .. top .. index({}) .. u16(#store) .. store .. glyphs .. private .. routines
		.. index({ int(#private) .. int(private_at) .. op(18) })

	local tables = tables_of(assert(support.read(support.test_font("var.ttf"))))
	local out = { ["CFF2"] = cff2, maxp = "\0\0\80\0" .. u16(3), hhea = tables.hhea:sub(1, 34) .. u16(1),
		hmtx = u16(1000) .. u16(100) .. u16(0) .. u16(0) }
	for _, tag in ipairs({ "head", "fvar", "name", "OS/2", "cmap" }) do out[tag] = tables[tag] end
	return font_file.serialize_font(out)
end

-- var.ttf with an HVAR table that changes no width, and a gvar table whose
-- glyph 1 moves by a region that the table shares among glyphs.
local function variable_font()
	local out = tables_of(assert(support.read(support.test_font("var.ttf"))))
	local store = u16(1) .. u32(12) .. u16(1) .. u32(22) .. u16(1) .. u16(1) .. u16(0) .. u16(16384) .. u16(16384)
		.. u16(0) .. u16(0) .. u16(1) .. u16(0)
	out.HVAR = u16(1) .. u16(0) .. u32(20) .. u32(0) .. u32(0) .. u32(0) .. store
	-- All four corners and four points for the metrics move right, by 0 to 70 units.
	local moves = string.char(0, 7, 0, 10, 20, 30, 40, 50, 60, 70, 135)
	local glyph = u16(1) .. u16(8) .. u16(#moves) .. u16(0x2000) .. moves .. "\0"
	local glyphs = assert(out.maxp):byte(6)
	local offsets = u32(0) .. u32(0) .. u32(#glyph):rep(glyphs - 1)
	local shared = u16(16384)
	out.gvar = u16(1) .. u16(0) .. u16(1) .. u16(1) .. u32(20 + #offsets) .. u16(glyphs) .. u16(1)
		.. u32(20 + #offsets + #shared) .. offsets .. shared .. glyph
	return font_file.serialize_font(out)
end

local PNG = "\137PNG\r\n\26\n"

-- Glyphs 1 and 2 have a bitmap each, whose sizes the index has in 16 and in 32
-- bits. Both have a larger one as well.
local function bitmap_font()
	local function image(data) return string.char(20, 18, 1, 15, 20) .. u32(#data) .. data end
	local one, two, large = image(PNG .. "one"), image(PNG .. "the second"), image(PNG .. "large")
	local cbdt = u16(3) .. u16(0) .. one .. two .. large .. large
	local short = u16(3) .. u16(17) .. u32(4) .. u16(0) .. u16(#one)
	local long = u16(1) .. u16(17) .. u32(4 + #one) .. u32(0) .. u32(#two)
	local subtables = u16(1) .. u16(1) .. u32(16) .. u16(2) .. u16(2) .. u32(16 + #short) .. short .. long
	local line = string.char(18, 238, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0)
	local others = u16(1) .. u16(2) .. u32(8) .. u16(3) .. u16(17) .. u32(4 + #one + #two) .. u16(0) .. u16(#large) .. u16(2 * #large)
		.. u16(0)
	local cblc = u16(3) .. u16(0) .. u32(2)
		.. u32(104) .. u32(#subtables) .. u32(2) .. u32(0) .. line .. line .. u16(1) .. u16(2) .. string.char(20, 20, 32, 1)
		.. u32(104 + #subtables) .. u32(#others) .. u32(1) .. u32(0) .. line .. line .. u16(1) .. u16(2)
		.. string.char(40, 40, 32, 1) .. subtables .. others
	local out = tables_of(assert(support.read(support.test_font("cff.otf"))))
	out["CFF "], out.CBLC, out.CBDT = nil, cblc, cbdt
	return font_file.serialize_font(out)
end

local function small(name) return assert(support.read(support.test_font(name))) end

local T = {}

function T.glyf_outlines_are_the_same()
	local a, b, large = compare(assert(support.read(support.BUNDLED)), nil, 41)
	-- Composites.
	for _, cp in ipairs({ 0xc4, 0xe9, 0x1ed8 }) do same_glyph(a, b, assert(a:find_glyph(cp))) end
	eq(shape(b, "Hello, office", "Latn"), shape(a, "Hello, office", "Latn"))
	assert(large.glyph_source)
end

function T.gvar_moves_points_the_same()
	local bytes, seen = variable_font(), {}
	for i, weight in ipairs({ 100, 437, 900 }) do seen[i] = text_of(compare(bytes, { wght = weight }):get_outline(1)) end
	assert(seen[1] ~= seen[2] and seen[2] ~= seen[3], "the weight changes the outline")
end

-- HarfBuzz asks gvar for each width then.
function T.a_variable_font_without_hvar_is_read_whole()
	local _, large = both(small("var.ttf"))
	eq(large, nil)
end

function T.cff_outlines_are_the_same() compare(small("cff.otf")) end

function T.cff2_outlines_are_the_same()
	local bytes = cff2_font()
	for _, case in ipairs({ { 100, 400 }, { 900, 600 } }) do
		local a = compare(bytes, { wght = case[1] })
		local box = a:get_glyph_extents(1)
		eq(assert(box).width + 100, case[2], "right edge at weight " .. case[1])
	end
end

function T.bitmaps_are_the_same()
	local a = compare(bitmap_font())
	eq(a:find_color_format(0), nil) eq(a:find_color_format(1), "png") eq(a:find_color_format(2), "png")
end

-- Color layers are glyphs of their own.
function T.a_font_of_layers_is_read_whole()
	local _, large = both(small("colrv1.ttf"))
	eq(large, nil)
end

function T.a_small_font_is_read_whole()
	eq(hb.create_large_face(assert(font_file.list_face_tables(file_of(small("var.ttf")))[1])), nil)
end

-- HarfBuzz looks at outlines to place marks that the font doesn't place.
function T.marks_without_positions_need_the_whole_font()
	local whole, large = both(small("cff.otf"))
	assert(large and not large.has_positions)
	local a, b = hb.create_font(whole, whole.units_per_em), hb.create_font(large, large.units_per_em)
	eq(shape(b, "OI", "Latn"), shape(a, "OI", "Latn"))
	assert(large.glyph_source, "letters don't need it")
	eq(shape(b, "O\204\129", "Latn"), shape(a, "O\204\129", "Latn"))
	assert(not large.glyph_source, "a mark does")
	same_glyph(a, b, 1)
end

-- A glyph id past the last one: HarfBuzz knows what to do.
function T.a_glyph_that_isnt_there()
	local whole, large = both(small("cff.otf"))
	same_glyph(hb.create_font(whole, whole.units_per_em), hb.create_font(assert(large), whole.units_per_em), whole.glyph_count + 5)
end

function T.the_file_may_change_while_it_is_open()
	local bytes = assert(support.read(support.BUNDLED))
	local file = file_of(bytes)
	local content = file
	local changing = { size = file.size, close = file.close, read_at = function(_, from, count) return content:read_at(from, count) end }
	local font
	local function open()
		content = file
		local large = assert(hb.create_large_face(assert(font_file.list_face_tables(changing)[1]), 0))
		font = hb.create_font(large, large.units_per_em)
	end
	for _, now in ipairs({ "", bytes:sub(1, 100000), ("\255"):rep(#bytes), bytes:reverse() }) do
		open()
		local before = text_of(font:get_outline(40))
		content = file_of(now)
		eq(text_of(font:get_outline(40)), before, "what was read")
		for glyph = 41, 60 do
			font:get_outline(glyph)
			font:get_glyph_extents(glyph)
		end
		shape(font, "Hello", "Latn")
	end
end

function T.a_table_past_the_end_of_the_file()
	local bytes = small("cff.otf")
	for i = 0, bytes:byte(6) - 1 do
		local at = 12 + 16 * i
		if bytes:sub(at + 1, at + 4) == "CFF " then bytes = bytes:sub(1, at + 12) .. ("\255"):rep(4) .. bytes:sub(at + 17) end
	end
	local _, large = both(bytes)
	assert(hb.create_font(assert(large), 1000):get_outline(1))
	local tables = assert(font_file.list_face_tables(file_of(bytes))[1])
	assert(assert(tables["CFF "]).size < #bytes, "no more than the file has")
end

-- A byte replaced by an extreme one, and some files cut short.
function T.damaged_fonts_dont_raise()
	local seed = 7
	local function random(n)
		seed = seed * 16807 % 2147483647
		return seed % n
	end
	local count = 0
	for _, bytes in ipairs({ small("cff.otf"), variable_font(), cff2_font(), bitmap_font() }) do
		for _ = 1, 150 do
			local at = 1 + random(#bytes)
			local damaged = bytes:sub(1, at - 1) .. string.char(({ 0, 1, 127, 128, 255 })[1 + random(5)]) .. bytes:sub(at + 1)
			if random(4) == 0 then damaged = damaged:sub(1, random(#damaged)) end
			local tables = font_file.list_face_tables(file_of(damaged))[1]
			local large = tables and hb.create_large_face(tables, 0)
			if large then
				count = count + 1
				local font = hb.create_font(large, 1000, { wght = 500 })
				for glyph = 0, 3 do
					font:get_outline(glyph)
					font:get_glyph_extents(glyph)
					if font:find_color_format(glyph) then font:list_paint_operations(glyph, 0) end
				end
				shape(font, "OI", "Latn")
			end
		end
	end
	assert(count > 300, count .. " were split")
end

return T
