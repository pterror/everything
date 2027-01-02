-- Whether a page looks as the window does: descriptions and looks, each shown in a window (ui.window_renderer, ui.test_window) and by
-- browsers (ui.page, data/tests/browser.js), and then every box and line of text compared.
--
-- CHROMIUM and FIREFOX say where the browsers are, if not in PATH, and are skipped if they are nowhere. PAGES: how many
-- random descriptions each part gets (30); SEED: the first of them (1); KEEP=1 keeps the pages of a test that
-- failed, and what was seen in the window as N.want beside N.out. A failure says the seed.
local handed = require("pdog_tests.handed")
local changes = require("object_store.change_tracking")
local choices = require("ui.choice")
local controls = require("ui.control")
local elements = require("ui.elements")
local images = require("text.glyphs")
local keeping = require("ui.persistent_state")
local lays = require("ui.layout_styles")
local layouts = require("text.layout")
local lists = require("ui.list")
local meanings = require("ui.accessibility_tree")
local looks = require("ui.style_sheets")
local filling_css = require("ui.object_fit_css")
local markup = require("ui.markup")
local memory = require("bind.memory")
local pages = require("ui.page")
local persons = require("ui.user_preferences")
local pixel_images = require("draw.pixel_image")
local planes = require("ui.zoomable_plane")
local png = require("draw.png_decoder")
local raster = require("draw.raster")
local shown = require("ui.window_renderer")
local styles = require("ui.style_sheet_css")
local things = require("ui.page_description")
local tree = require("ui.element_tree")
local trials = require("ui.test_window")
local types = require("ui.layouts.layout_interface")

--: Png = { decode = Function({ String }, { Optional(pixel_images.PixelImage), Optional(String) }) }
local support = ... or error("lua/pdog_tests/run.lua runs this", 0)
--: is(support, handed.Support)

local M = {}
--: is(M, Map(String, Function({}, {})))

local floor = math.floor

-- Always the same after the same seed (Park and Miller's).
local drawn = 1
local function seeded(seed)
	--: is(seed, Number)
	--: returns()
	drawn = (seed * 7919 + 1) % 2147483647
end
-- A whole number from a to b, or from 1 to a.
local function random(a, b)
	--: is(a, Number)
	--: is(b, Optional(Number))
	--: returns(Number)
	drawn = drawn * 48271 % 2147483647
	local from, to = b and a or 1, b or a
	return from + floor(drawn / 2147483647 * (to - from + 1))
end

-- painted: what is drawn is compared, too, pixel by pixel; some: how many of them can be another, SOME if it doesn't say.
-- weighted: with a font of all weights that has nothing but the letter I.
-- What a person does, and to which thing: hover, press (and hold), click or focus. path: its name in the window; id: in the page. so: what
-- else they want.
--: Act = { does = String, path = String, id = String }
--: Case = { name = String, page = Function({ keeping.UiState }, { things.Page }), act = Optional(Act), so = Optional(String), sizes = List(Number), high = Optional(Number), painted = Optional(Boolean), some = Optional(Number), weighted = Optional(Boolean), said = Optional(Boolean), also = Optional(Function({ List(Seen), Boolean }, {})) }
-- A box, a picture or a line of text. rgb: of its fill, border and ring, or of the text.
-- tight: a line that hardly fits. room: how wide a line can be there.
--: Seen = { kind = String, name = String, numbers = List(Number), colors = List(String), tight = Optional(Boolean), room = Optional(Number) }

-- What is lower isn't seen in a window, so a page that is higher isn't compared.
local HIGH = 3000
-- Logical pixels. Browsers lay out in 64ths, and that adds up. What they say of a line of text is where its letters are, which
-- they put on whole pixels; where the line is, the boxes around it say.
-- A line that fits by less may not fit there.
local NEAR, NEAR_LINE = 0.35, 1.5
-- What browsers round the widths of the letters of a line by, together: 64ths, and 60ths in Firefox.
local HAIR = 0.1
local glyphs, fonts = support.glyphs(), support.style(16).fonts

local function hex(color)
	--: is(color, Optional(Number))
	--: returns(String)
	return ("%08x"):format(color or 0)
end

-- Written when the dialog of a page opens.
local opened = changes.create_change_log()

-- What stands for any picture that a page names: only its size matters here.
local CAT = { pixels = support.memory.UInt32s(40 * 24), width = 40, height = 24 }
--: is(CAT, pixel_images.PixelImage)
for y = 0, CAT.height - 1 do
	for x = 0, CAT.width - 1 do
		local side = (x < 8 or x >= 32 or y < 6 or y >= 18) and 0x203080 or x + y < 32 and 0xe0b040 or 0x40a070
		CAT.pixels:set(y * CAT.width + x, 0xff000000 + side)
	end
end
-- A BMP file, 24 bits for a pixel, the lowest line first.
local function bmp_of(px, w, h, stride)
	--: is(px, memory.UInt32s)
	--: is(w, Number)
	--: is(h, Number)
	--: is(stride, Number)
	--: returns(String)
	local function number(n, bytes)
		--: is(n, Number)
		--: is(bytes, Number)
		--: returns(String)
		local out = {}
		--: is(out, List(String))
		for i = 1, bytes do out[i] = string.char(floor(n / 256 ^ (i - 1)) % 256) end
		return table.concat(out)
	end
	local size = (w * 3 + w % 4) * h
	local out = { "BM", number(54 + size, 4), number(0, 4), number(54, 4), number(40, 4), number(w, 4), number(h, 4), number(1, 2), number(24, 2),
		number(0, 4), number(size, 4), number(2835, 4), number(2835, 4), number(0, 8) }
	--: is(out, List(String))
	for y = h - 1, 0, -1 do
		for x = 0, w - 1 do out[#out + 1] = number(px:get(y * stride + x), 3) end
		out[#out + 1] = number(0, w % 4)
	end
	return table.concat(out)
end
local function cat() return { url = "cat.bmp", width = CAT.width, height = CAT.height } end
--: is(cat, filling_css.GetPictureResource)

-- In the window ----------------------------------------------------------------------------------

-- at: where it goes among what is seen. What holds others draws its ring over them, as a drawing of its own; a browser says
-- it of the box.
local function box_in(node, seen, at)
	--: is(node, tree.Node)
	--: is(seen, List(Seen))
	--: is(at, Number)
	--: returns()
	local box = { kind = "box", name = node.path, numbers = { node.drawn_x, node.drawn_y, node.width, node.height, 0 }, colors = { hex(nil), hex(nil), hex(nil) } }
	--: is(box, Seen)
	local ops = node.display_list and node.display_list.operations or {}
	local first = ops[1]
	-- One with round corners is cut to them.
	if first and first.discriminator == "group" and first.clip_shape and #ops == 1 then ops = first.contents.operations else end
	for _, op in ipairs(ops) do
		if op.discriminator == "round_rect" then
			if op.border_width == 2 then box.colors[3], box.numbers[5] = hex(op.border_color), op.corner_radius else
				box.colors[1], box.numbers[5] = hex(op.fill_color), op.corner_radius
				if op.border_width == 1 then box.colors[2] = hex(op.border_color) end
			end
		elseif op.discriminator == "shape" then
			local shape, paint = op.shape, op.paint
			if type(paint) == "table" and paint.discriminator == "image" and (shape.width or 0) <= 0 then
				-- Nothing is seen of it.
			elseif type(paint) == "table" and paint.discriminator == "image" then
				local numbers = { node.drawn_x + (shape.x or 0), node.drawn_y + (shape.y or 0), shape.width or 0, shape.height or 0 }
				--: is(numbers, List(Number))
				seen[#seen + 1] = { kind = "picture", name = "", numbers = numbers, colors = {} }
			else
				-- A mark, or something behind a thing.
			end
		else
			-- Marks don't say where anything is.
		end
	end
	if table.concat(box.colors) == ("0"):rep(24) then return end
	local under = seen[at]
	if at <= #seen and under and under.name == (node.path:match("^(.*)/") or "") .. "/#1" and under.kind == "box" then under.colors[3] = box.colors[3]
	else table.insert(seen, at, box) end
end

local function lines_in(node, words, color, seen)
	--: is(node, tree.Node)
	--: is(words, String)
	--: is(color, Number)
	--: is(seen, List(Seen))
	--: returns()
	local layout = node.text_layout
	for _, line in ipairs(layout and layout.lines or {}) do
		local text = words:sub(line.start_byte + 1, line.end_byte):gsub("^%s+", ""):gsub("%s+$", "")
		if text ~= "" and layout then
			local over = line.width - layout.max_width
			-- A mark of direction can stand alone here where there is no room for a single letter, but not in browsers.
			local one = { kind = "text", name = text, tight = over > -NEAR and over < NEAR or text == "\226\128\143", room = layout.max_width, colors = { hex(color) },
				numbers = { node.drawn_x + line.x, node.drawn_y + line.top + line.height / 2, line.width, layout and layout.size or 0 } }
			--: is(one, Seen)
			seen[#seen + 1] = one
		end
	end
end

-- last: gets what stands at the end of a page, though it is shown from where it is opened.
local function walk(node, seen, last)
	--: is(node, tree.Node)
	--: is(seen, List(Seen))
	--: is(last, List(Seen))
	--: returns()
	local el = node.element
	if node.y == -math.huge or el.control and el.control.role == "scrollbar" then return end
	if el.control and el.control.role == "dialog" and seen ~= last then return walk(node, last, last) end

	if el.discriminator == "drawing" then box_in(node, seen, #seen + 1) elseif el.discriminator == "text" then
		if not el.editor then lines_in(node, el.text, el.color, seen) end
	else
		local before = #seen + 1
		for _, child in ipairs(node.children) do
			if child.element.discriminator == "drawing" and not child.element.control then box_in(child, seen, before)
			-- Browsers don't say where they write what is chosen.
			elseif not (el.control and el.control.role == "combobox") then walk(child, seen, last) end
		end
	end
end

-- What is seen of it in a window, where the pointer has to be for what is done, and whether that can be reached: rows that
-- begin below the window aren't made, and something wider than the window can begin beside it.
-- The same ones for a weight, as text in others is another text.
local by_weight = {}
--: is(by_weight, Map(Number, layouts.LayoutFonts))
local function weighing(weight)
	--: is(weight, Number)
	--: returns(layouts.LayoutFonts)
	local own = by_weight[weight] or support.weighing(weight)
	by_weight[weight] = own
	return own
end

-- Whether something in it that can be there begins or ends less than a pixel from there.
local function on_an_edge(node, x, y)
	--: is(x, Number)
	--: is(node, tree.Node)
	--: is(y, Number)
	--: returns(Boolean)
	if x >= node.drawn_x and x <= node.drawn_x + node.width and (math.abs(node.drawn_y - y) < 1 or math.abs(node.drawn_y + node.height - y) < 1) then return true end
	for _, child in ipairs(node.children) do
		if on_an_edge(child, x, y) then return true end
	end
	return false
end

local function window(case, page, kept, w, rtl, scale)
	--: is(scale, Number)
	--: is(case, Case)
	--: is(page, things.Page)
	--: is(kept, keeping.UiState)
	--: is(w, Number)
	--: is(rtl, Boolean)
	--: returns(List(Seen), raster.Surface, Number, Number, Boolean, tree.UI)
	local person, clock, so = persons.new(case.weighted and weighing(400) or fonts, scale, rtl, case.weighted and weighing or nil), { now_ms = 0 }, case.so or ""
	person.prefers_dark_colors, person.prefers_reduced_motion, person.has_no_hover = so == "dark", so == "still", so == "no_hover"
	--: is(clock, trials.TestClock)
	local t = trials.new({ user_preferences = person, glyphs = case.weighted and support.glyphs() or glyphs, memory = support.memory, pixel_row_blender = support.pixel_row_blender, ui_state = kept, width = w, height = case.high or HIGH, clock = clock,
		create_root_element = shown.new({ user_preferences = person, ui_state = kept, get_page = function()
				opened:record_read("dialog")
				return page
			end, find_picture = function() return CAT end }) })
	local act, x, y, clear = case.act, 0, 0, true
	local node = act and t.ui.tree_state.nodes_by_path[act.path]
	-- Where data/tests/browser.js leaves the pointer, too, if something fills the page and so is there. A table doesn't: in a window it reaches down to
	-- the edge, in a page to its last row.
	local main, fills = page.main_element, false
	if main.discriminator == "plane" then fills = true elseif main.discriminator == "field" then fills = main.text_field.edited_text.multiline else fills = false end
	local function away()
		--: returns()
		if fills then t.input:move_pointer(w - 1, (case.high or HIGH) - 1) else t.input:move_pointer(0, 0) end
	end
	if fills and (not act or act.does == "focus") then
		away()
		t:process_pending_changes()
	end
	if act and node then
		local at_x, at_y = tree.compute_bounding_box(node, node.drawn_x + math.min(node.width / 2, 30), node.drawn_y + node.height / 2, 0, 0)
		-- Between two boxes, browsers round to one or the other.
		x, y = floor(at_x), floor(at_y)
		for _ = 1, 5 do
			if on_an_edge(t.ui.root, x, y) then y = y + 2 end
		end
		if act.does == "focus" then t.ui:set_focus(act.path, true) else
			-- Where the edge of something turned is, a browser can find what is beside it.
			local over = nil
			--: is(over, Optional(String))
			for _, by in ipairs(case.painted and { { -2, 0 }, { 2, 0 }, { 0, -2 }, { 0, 2 } } or {}) do
				t.input:move_pointer(x + by[1], y + by[2])
				local there = t.input.innermost_hovered_path or ""
				clear, over = clear and (over or there) == there, there
			end
			t.input:move_pointer(x, y)
			if act.does == "press" or act.does == "click" then t.input:press_button(x, y, "left", { device = "mouse", is_shift_pressed = false, is_ctrl_pressed = false, time_ms = t.clock.now_ms }) end
			if act.does == "click" then
				t:process_pending_changes()
				t.input:release_button(x, y)
				t:process_pending_changes()
				away()
			end
		end
		t:process_pending_changes()
	end
	local seen, last = {}, {}
	--: is(seen, List(Seen))
	--: is(last, List(Seen))
	walk(t.ui.root, seen, last)
	for _, one in ipairs(last) do seen[#seen + 1] = one end
	-- A browser opens its list as the button goes down on a select, which may be what lies over the thing that was meant.
	local held = t.ui.tree_state.pressed_path
	local under = held and t.ui.tree_state.nodes_by_path[held]
	if case.painted and under and under.element.control and under.element.control.role == "combobox" then return seen, t.surface, x, y, false, t.ui end
	return seen, t.surface, x, y, clear and (not act or node ~= nil and x >= 0 and x < w and y >= 0 and y < (case.high or HIGH)), t.ui
end

-- In browsers ------------------------------------------------------------------------------------

-- The page gets the font of the window, the height of its lines, and the room that it keeps for its scroll bar.
local SAME = [[
@font-face { font-family: same; src: url(/font); }
html { font-family: same; line-height: 1.485; }
main:not(:has(> :is(textarea, figure))), aside { padding-inline-end: 14px; }
]]

local WEIGHTS = [[
@font-face { font-family: weights; src: url(weights.ttf); font-weight: 100 900; }
html { font-family: weights; line-height: 1; }
]]

local function parsed(text)
	--: is(text, String)
	--: returns(List(Seen))
	local seen = {}
	--: is(seen, List(Seen))
	for line in text:gmatch("[^\n]+") do
		local parts = {}
		--: is(parts, List(String))
		for part in (line .. "\t"):gmatch("([^\t]*)\t") do parts[#parts + 1] = part end
		local numbers, colors = {}, {}
		--: is(numbers, List(Number))
		--: is(colors, List(String))
		for i = 3, #parts do
			local part = parts[i] or ""
			-- Colors have no point, and lengths always do.
			if part:find(".", 1, true) then numbers[#numbers + 1] = tonumber(part) or 0 else colors[#colors + 1] = part end
		end
		seen[#seen + 1] = { kind = parts[1] or "", name = parts[2] or "", numbers = numbers, colors = colors }
	end
	return seen
end

local function told(one)
	--: is(one, Optional(Seen))
	--: returns(String)
	if not one then return "nothing" end
	local numbers = {}
	--: is(numbers, List(String))
	for i, n in ipairs(one.numbers) do numbers[i] = ("%.2f"):format(n) end
	return one.kind .. " " .. one.name .. " at " .. table.concat(numbers, " ") .. " in " .. table.concat(one.colors, " ")
end

-- Firefox makes each field a whole number of pixels high, which moves what is below it.
local FIELD_OFF = 0.5
-- Parts of the size of a text. CUT: where a word is broken, Firefox keeps the room between the letters as it was. SPACE: of
-- some lines that end with a space it leaves room for that, on either side.
local CUT, SPACE = 0.025, 0.3

-- RIGHT-TO-LEFT MARK
local MARK = "\226\128\143"

-- What is different; nil if nothing is.
local function compare(want, got, near, cut)
	--: is(want, List(Seen))
	--: is(got, List(Seen))
	--: is(near, Number)
	--: is(cut, Number)
	--: returns(Optional(String))
	for i = 1, math.max(#want, #got) do
		local a, b = want[i], got[i]
		local same = a ~= nil and b ~= nil and a.kind == b.kind and (a.kind == "box" or a.name == b.name) and #a.numbers == #b.numbers
			and table.concat(a.colors) == table.concat(b.colors)
		if a and b and same then
			-- The page of a window is as high as that, and so is a table in it.
			local open = b.kind == "box" and (b.name:find("^body") or b.name:find("^table")) ~= nil
			for n, value in ipairs(a.numbers) do
				-- What browsers round adds up from one thing to the next below it.
				local can = ((n == 2 or n == 4) and near or NEAR) + ((n == 2 or n == 4) and value / 2000 or 0)
				if a.kind == "text" then can = can + (n == 2 and NEAR_LINE or cut * (a.numbers[4] or 0)) end
				-- With the mark in it, that room counts as a part of the line.
				if (n == 1 or n == 3 and a.name:find(MARK, 1, true)) and cut > 0 then can = can + SPACE * (a.numbers[4] or 0) end
				if math.abs(value - (b.numbers[n] or 0)) > can and not (open and n == 4) then same = false end
			end
		end
		if not same then return "window: " .. told(a) .. "\n  page: " .. told(b) end
	end
	return nil
end

-- By how much a color can be another, and how many pixels can be: what blurs, enlarges and smooths edges isn't the same in
-- any two programs. An edge can also be a pixel beside where it was.
local SHADE, SOME = 24, 40

-- Whether a color lies between those that are at x, y and around it in px, each of its parts for itself.
local function between(color, px, stride, w, h, x, y)
	--: is(color, Number)
	--: is(px, memory.UInt32s)
	--: is(stride, Number)
	--: is(w, Number)
	--: is(h, Number)
	--: is(x, Number)
	--: is(y, Number)
	--: returns(Boolean)
	for shift = 0, 16, 8 do
		local least, most, value = 255, 0, floor(color / 2 ^ shift) % 256
		for v = math.max(0, y - 1), math.min(h - 1, y + 1) do
			for u = math.max(0, x - 1), math.min(w - 1, x + 1) do
				local other = floor(px:get(v * stride + u) / 2 ^ shift) % 256
				least, most = math.min(least, other), math.max(most, other)
			end
		end
		if value < least - SHADE or value > most + SHADE then return false end
	end
	return true
end

-- What is drawn differently; nil if nothing is.
local function compare_pixels(surface, file, some)
	--: is(surface, raster.Surface)
	--: is(file, String)
	--: is(some, Number)
	--: returns(Optional(String))
	local image, why = support.png.decode(file)
	if not image then return "the picture can't be read: " .. (why or "") end
	if image.width ~= surface.width or image.height ~= surface.height then return ("the picture is %d by %d"):format(image.width, image.height) end
	local w, h, a, b, stride = image.width, image.height, surface.pixels, image.pixels, surface.stride
	local function near(p, q)
		--: is(p, Number)
		--: is(q, Number)
		--: returns(Boolean)
		for shift = 0, 16, 8 do
			local d = floor(p / 2 ^ shift) % 256 - floor(q / 2 ^ shift) % 256
			if d > SHADE or d < -SHADE then return false end
		end
		return true
	end
	local wrong, first = 0, ""
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local mine, its = a:get(y * stride + x), b:get(y * w + x)
			if mine ~= its and not near(mine, its) then
				-- An edge that covers a part of a pixel gives it a color between those beside it.
				if not between(mine, b, w, w, h, x, y) or not between(its, a, stride, w, h, x, y) then
					wrong = wrong + 1
					if wrong == 1 then first = ("first at %d, %d: %08x in the window, %08x in the page"):format(x, y, mine, its) end
				end
			end
		end
	end
	if wrong > some then return ("%d pixels are drawn in another color, %s"):format(wrong, first) end
	return nil
end

-- By how much a letter can stand closer to the next, of the size of the text.
local CLOSER = 0.05

-- What there is without where it is and where lines end.
local function contents(seen, from)
	--: is(seen, List(Seen))
	--: is(from, Number)
	--: returns(String)
	local out = {}
	--: is(out, List(String))
	for i = from, #seen do
		local one = seen[i]
		if one then out[#out + 1] = one.kind == "text" and one.name:gsub("%s", "") or one.kind .. table.concat(one.colors) end
	end
	return table.concat(out)
end

local function texts_of(seen)
	--: is(seen, List(Seen))
	--: returns(List(Seen))
	local out = {}
	--: is(out, List(Seen))
	for _, one in ipairs(seen) do
		if one.kind == "text" then out[#out + 1] = one end
	end
	return out
end

-- Whether all that differs is that Firefox keeps a piece of a broken word on a line that is too narrow for it: it measures the
-- piece within the word, where the letter after it can stand closer. The window measures it as it's drawn. What comes after it
-- is somewhere else then, but has to be the same. near: nil if nobody knows where things are. A mark for the direction, which nobody sees, it keeps with the next letter.
local function keeps_too_wide(want, got, near)
	--: is(want, List(Seen))
	--: is(got, List(Seen))
	--: is(near, Optional(Number))
	--: returns(Boolean)
	for i, one in ipairs(want) do
		local other = got[i]
		if other and one.kind == "text" and other.kind == "text" and other.name ~= one.name then
			local room, longer = one.room, #other.name > #one.name and other.name:sub(1, #one.name) == one.name
			if not room or not longer or not other.name:gsub("’", ""):gsub(MARK, ""):find("^[%w,()]+$") then return false end
			local alone = layouts.create_layout(other.name, { fonts = fonts, size = other.numbers[4] or 0 }).width
			if alone <= room or one.name ~= MARK and alone > room + CLOSER * (other.numbers[4] or 0) then return false end
			-- Up to there, boxes around it are higher or lower by now, but nothing else is.
			for n = 1, near and i - 1 or 0 do
				local a, b = want[n], got[n]
				if a and b and a.kind == "text" and compare({ a }, { b }, near or 0, CUT) then return false end
			end
			return contents(want, 1) == contents(got, 1)
		end
	end
	return false
end

-- Whether all that differs is that Firefox doesn't break a word which the window breaks: something across several columns, in what
-- gives way, it makes as wide as its longest word, though the look says that it can be narrower. Chromium does as it says. What
-- stands beside it, and comes before it, can break elsewhere then, too.
local function keeps_whole(want, got)
	--: is(want, List(Seen))
	--: is(got, List(Seen))
	--: returns(Boolean)
	if contents(want, 1) ~= contents(got, 1) then return false end
	local there = {}
	--: is(there, Map(String, Boolean))
	for _, other in ipairs(got) do there[other.name] = true end
	for _, one in ipairs(want) do
		for _, other in ipairs(one.kind == "text" and not there[one.name] and got or {}) do
			if other.kind == "text" and other.name:sub(1, #one.name) == one.name and other.name:sub(#one.name, #one.name + 1):find("^%w%w$") then return true end
		end
	end
	return false
end

-- What each says to a screen reader -------------------------------------------------------------------

-- Not compared: text and bars; what only one of them has a word for (parts of a page, what a browser makes of its own
-- controls).
local UNSAID = { window = true, text = true, scrollbar = true, RootWebArea = true, banner = true, main = true, search = true, paragraph = true, generic = true, none = true,
	StaticText = true, InlineTextBox = true, LabelText = true, LineBreak = true, MenuListPopup = true, rowgroup = true }
--: is(UNSAID, Map(String, Boolean))
-- The same by another name.
local SAME_ROLE = { image = "img", searchbox = "textbox", DisclosureTriangle = "button" }
--: is(SAME_ROLE, Map(String, String))

-- role, name and what is so, of all that there is in the order of the description.
local function said_in(ui)
	--: is(ui, tree.UI)
	--: returns(List(String))
	local meaning, out = meanings.new(ui), {}
	--: is(out, List(String))
	local function go(id)
		--: is(id, String)
		--: returns(Boolean)
		local about = meaning:describe_object(id)
		if not about then return true end
		local is = about.control
		-- Nothing else can be used then, and browsers say nothing of it.
		if is.is_modal then for i = #out, 1, -1 do out[i] = nil end end
		if not UNSAID[is.role] then
			out[#out + 1] = table.concat({ is.role, is.name or "", is.value_text or "", is.checked_state or "", is.is_expanded == nil and "" or tostring(is.is_expanded), is.is_selected and "selected" or "",
				is.is_disabled and "disabled" or "", about.is_focused and "focused" or "" }, "\t"):gsub("%s*\n%s*", " ")
			for i in ipairs(is.column_names or {}) do
				local column = meaning:describe_object(id .. "#" .. i)
				out[#out + 1] = column and column.control.role .. "\t" .. (column.control.name or "") or "nothing"
			end
		end
		for i = 1, about.child_count do
			local child = meaning:get_child_id(id, i)
			if child and not go(child) then return false end
		end
		return not is.is_modal
	end
	go("")
	-- The first is what holds all, with the title.
	if out[1] and out[1]:find("^group\t") then table.remove(out, 1) end
	return out
end

-- What is left to compare of what one of them says. A cell and a
-- row are called by what is in them, which each puts together in its own way. Without a script a page can't say
-- that a check is neither on nor off.
local function comparable(lines)
	--: is(lines, List(String))
	--: returns(List(String))
	local out, in_list = {}, false
	--: is(out, List(String))
	for i, line in ipairs(lines) do
		local role, name, rest = line:match("^([^\t]*)\t([^\t]*)(.*)$")
		role, name, rest = role or "", name or "", rest or ""
		if role == "MenuListPopup" then in_list = true elseif role ~= "option" then in_list = false end
		local of_columns = role == "row" and (lines[i + 1] or ""):find("^columnheader\t") ~= nil
		if not (UNSAID[role] or role == "option" and in_list or role == "group" and name == "" or of_columns) then
			if role == "row" or role == "cell" or role == "gridcell" then name = "" end
			out[#out + 1] = ((SAME_ROLE[role] or role) .. "\t" .. name .. rest:gsub("\tmixed\t", "\tfalse\t")):gsub("%s+$", "")
		end
	end
	return out
end

-- What one says and the other doesn't, or nil.
local function compare_said(kind, asked, said)
	--: is(kind, String)
	--: is(asked, String)
	--: is(said, String)
	--: returns(Optional(String))
	local want, got = {}, {}
	--: is(want, List(String))
	--: is(got, List(String))
	for line in asked:gmatch("[^\n]+") do want[#want + 1] = line end
	for line in said:gmatch("[^\n]+") do got[#got + 1] = line end
	if kind == "chromium" then
		got = comparable(got)
		for i = 1, math.max(#want, #got) do
			if want[i] ~= got[i] then return ("window: %s\n  page: %s"):format(want[i] or "nothing", got[i] or "nothing") end
		end
		return nil
	end
	local many = {}
	--: is(many, Map(String, Number))
	for _, line in ipairs(want) do
		local one, role = line:match("^[^\t]*\t[^\t]*") or line .. "\t", (line:match("^[^\t]*") or "") .. "\t"
		many[one] = (many[one] or 0) + 1
		if one ~= role then many[role] = (many[role] or 0) + 1 end
	end
	for _, line in ipairs(got) do
		local one, there = line:match("^([^\t]*\t[^\t]*)\t(%d+)$")
		-- Firefox counts the row with the names of the columns, too.
		if one and one ~= "row\t" and many[one] ~= tonumber(there) then return ("%s: %d in the window, %s in the page"):format(one, many[one] or 0, there or "") end
	end
	return nil
end

local function browser(kind)
	--: is(kind, String)
	--: returns(String, String)
	local bun = support.program("BUN", "bun", "", "")
	local path = kind == "firefox" and support.program("FIREFOX", "firefox", "", "")
		or kind == "chromium" and support.program("CHROMIUM", "chromium", "", "") or nil
	return bun or "", path or ""
end

-- All cases, in both directions and at each of their sizes.
-- scale: how much larger than usual the person wants text; 1 if it's nil.
local function check(kind, cases, scale)
	--: is(kind, String)
	--: is(cases, List(Case))
	--: is(scale, Optional(Number))
	--: returns()
	local bun, path = browser(kind)
	local keep_all = support.setting("KEEP", 0) ~= 0
	local directory, jobs, wants, n = support.directory(), {}, {}, 0
	--: is(jobs, List(String))
	--: is(wants, Map(String, List(Seen)))
	-- The same in a window that is so much wider.
	local again = {}
	--: is(again, Map(String, Function({ Number }, { List(Seen), raster.Surface })))
	local drawn_by = {}
	--: is(drawn_by, Map(String, raster.Surface))
	local allowed = {}
	--: is(allowed, Map(String, Number))
	local done, why = pcall(function()
		directory.write("base.css", pages.BASE_CSS)
		directory.write("same.css", SAME)
		directory.write("text", tostring(16 * (scale or 1)))
		directory.write("weights.css", WEIGHTS)
		directory.write("weights.ttf", assert(support.read(support.WEIGHTS)))
		directory.write("cat.bmp", bmp_of(CAT.pixels, CAT.width, CAT.height, CAT.width))
		for _, case in ipairs(cases) do
			for _, rtl in ipairs({ false, true }) do
				n = n + 1
				local file = "p" .. n
				for _, w in ipairs(case.sizes) do
					local kept = keeping.new()
					local page = case.page(kept)
					-- Before the window, which takes the focus to what asks for it.
					if w == case.sizes[1] then
						directory.write(file .. ".css", pages.create_css(page, cat))
						directory.write(file .. ".html", pages.create_html(page, { language = "en", is_right_to_left = rtl, max_table_rows = 100, get_picture_resource = cat,
							style_sheet_urls = { "base.css", file .. ".css", "same.css", case.weighted and "weights.css" or nil } }))
					end
					local seen, surface, x, y, whole, ui = window(case, page, kept, w, rtl, scale or 1)
					local also = case.also
					if also then also(seen, rtl) end
					for _, one in ipairs(seen) do
						local y, h = one.numbers[2] or 0, one.kind == "box" and one.name ~= "/#1/#1/#1" and not one.name:find("^/[%w-]+/#1$") and one.numbers[4] or 0
						whole = whole and y + h < (case.high or HIGH)
					end
					local name = ("%s, %d wide, from the %s"):format(case.name, w, rtl and "right" or "left")
					wants[name] = seen
					again[name] = function(by)
						local its = keeping.new()
						local other, drawn = window(case, case.page(its), its, w + by, rtl, scale or 1)
						if also then also(other, rtl) end
						return other, drawn
					end
					if case.painted then drawn_by[name], allowed[name] = surface, case.some end
					local act = case.act
					if whole then
						jobs[#jobs + 1] = table.concat({ #jobs + 1, file .. ".html", w, case.high or HIGH, act and act.does or "none", x, y,
							act and act.id or "", case.so or "", name, case.painted and "painted" or case.said and "said" or nil }, "\t")
						if case.said then directory.write(#jobs .. ".ask", table.concat(comparable(said_in(ui)), "\n")) end
					end
				end
			end
		end
		if #jobs == 0 then error("none of these pages is seen as a whole, so none can be compared", 0) end
		directory.write("jobs", table.concat(jobs, "\n"))
		local ok, printed = support.run(300, bun, support.root .. "/data/tests/browser.js", kind, path, directory.path, support.BUNDLED)
		if not ok then
			error(printed == "" and ("%s didn't get through its %d pages in %d s"):format(kind, #jobs, 300) or kind .. " didn't work: " .. printed, 0)
		end
		local wrong = {}
		--: is(wrong, List(String))
		-- By page: a line that hardly fits in one width often does in the others, and in both directions.
		local pages_of, doubtful, all, unsure = {}, {}, 0, 0
		--: is(pages_of, Map(String, Boolean))
		--: is(doubtful, Map(String, Boolean))
		for i, job in ipairs(jobs) do
			local name = job:gsub("\tpainted$", ""):gsub("\tsaid$", ""):match("[^\t]*$") or ""
			local of = name:gsub(", %d+ wide.*", "")
			if not pages_of[of] then pages_of[of], all = true, all + 1 end
			local want, near = wants[name] or {}, NEAR
			for _, one in ipairs(kind == "firefox" and want or {}) do
				if one.kind == "box" and one.name:find("field") or one.name:find("/search/") then near = near + FIELD_OFF end
			end
			local tight = false
			for _, one in ipairs(want) do tight = tight or one.tight == true end
			local got = parsed(directory.read(i .. ".out"))
			local different = compare(want, got, near, kind == "firefox" and CUT or 0)
			local surface = drawn_by[name]
			if surface then tight = false end
			-- Of what is painted in a group of its own, nothing says where it is; so there only what is written counts.
			local wanted, there = surface and texts_of(want) or want, surface and texts_of(got) or got
			-- A word that just doesn't fit in the window can just fit there.
			for i, one in ipairs(wanted) do
				local other = there[i]
				if other and one.kind == "text" and other.name ~= one.name then
					local room = one.room
					tight = tight or one.tight == true or room ~= nil and other.name:sub(1, #one.name) == one.name and math.abs((other.numbers[3] or 0) - room) < NEAR
					-- Nor does a line always fit in Firefox in a box that is as wide as the line is.
					for _, box in ipairs(kind == "firefox" and one.name:sub(1, #other.name) == other.name and got or {}) do
						local x, y, w, h = box.numbers[1] or 0, box.numbers[2] or 0, box.numbers[3] or 0, box.numbers[4] or 0
						local at, down = other.numbers[1] or 0, other.numbers[2] or 0
						tight = tight or box.kind == "box" and math.abs(w - (one.numbers[3] or 0)) < NEAR and at > x - NEAR and at < x + w and down > y - NEAR and down < y + h
					end
					break
				end
			end
			if different and kind == "firefox" and keeps_too_wide(wanted, there, not surface and near or nil) then tight = true end
			if different and kind == "firefox" and keeps_whole(wanted, there) then tight = true end
			if job:find("\tsaid$") then different, tight = compare_said(kind, directory.read(i .. ".ask"), directory.read(i .. ".said")), false end
			-- A window doesn't say of a line that fits how much room there was. If the page is like a window that is wider or narrower by a
			-- hair, a line hardly fits.
			local anew = again[name]
			if different and anew and not tight and not surface and not job:find("\tsaid$") then
				for _, by in ipairs({ -HAIR, HAIR }) do tight = tight or not compare(anew(by), got, near, kind == "firefox" and CUT or 0) end
			end
			-- Nothing says where the boxes of what is painted are, but it can be seen.
			if surface then different = compare_pixels(surface, directory.read(i .. ".png"), allowed[name] or SOME) end
			if surface and different and anew then
				-- If a line hardly fits, a window that is narrower by a hair is as the page.
				local _, narrower = anew(-HAIR)
				tight = tight or narrower.width == surface.width and not compare_pixels(narrower, directory.read(i .. ".png"), allowed[name] or SOME)
			end
			local body = got[1]
			-- Sometimes only the page says that it is higher.
			local high = body and (body.numbers[4] or 0) > (tonumber(job:match("^[^\t]*\t[^\t]*\t[^\t]*\t(%d+)") or "") or 0)
			if different and not high and tight and not doubtful[of] then doubtful[of], unsure = true, unsure + 1 end
			if different and not high and not tight then
				wrong[#wrong + 1] = ("%s\n%s\nin the page, %s"):format(name, different, directory.read(i .. ".so"))
				if keep_all then
					local all = {}
					--: is(all, List(String))
					for n, one in ipairs(want) do all[n] = told(one) end
					directory.write(i .. ".want", table.concat(all, "\n"))
					if surface then directory.write(i .. ".bmp", bmp_of(surface.pixels, surface.width, surface.height, surface.stride)) end
				end
			end
		end
		-- They are only left out where they differ, but there mustn't be many.
		if keep_all then directory.write("doubtful", ("%d of %d"):format(unsure, all)) end
		if unsure > math.max(3, all / 10) then error(("%d of %d pages aren't the same, but have lines that hardly fit"):format(unsure, all), 0) end
		if #wrong > 0 then
			local first = {}
			--: is(first, List(String))
			for i = 1, math.min(#wrong, keep_all and #wrong or 12) do first[i] = wrong[i] end
			error(("%d of %d aren't the same in %s:\n%s"):format(#wrong, #jobs, kind, table.concat(first, "\n")), 0)
		end
	end)
	local keep = support.setting("KEEP", 0) ~= 0
	if not keep then directory.remove() end
	if not done then error(why .. (keep and "\nThe pages are in " .. directory.path or ""), 0) end
end

-- Each word ----------------------------------------------------------------------------------------

local function color(value)
	--: is(value, Number)
	--: returns(looks.Color)
	return looks.create_color(("c%06x"):format(value), 0xff000000 + value)
end

local function count_source(names)
	--: is(names, List(String))
	--: returns(controls.ItemSource)
	local source = support.create_text_list_item_source(names)
	--: is(source, controls.ItemSource)
	return source
end

local function nothing()
	--: returns()
end

-- Everything there is, once or twice. row_look, cells: the rules of the table.
local function sample(sheet, kept)
	--: is(sheet, looks.StyleSheet)
	--: is(kept, keeping.UiState)
	--: returns(things.Page)
	local source, choice = count_source({ "one", "two", "three" }), kept:get_list_selection("rows")
	choice:set_selected_keys_and_activate_first({ "two" })
	local list = lists.new({ name = "Rows", item_source = source, source_queries = kept:get_item_query_queue():create_queries_for_source(source), list_selection = choice, open_items = nothing })
	local first, second = looks.merge_rules(sheet.first, nil), looks.merge_rules(sheet.second, nil)
	first.name, second.name = "first", "second"
	local field = kept:get_text_field("name", { text = "Some words", now_ms = function() return 0 end })
	return { title = "Sample", style_sheet = sheet, header_elements = {
		{ discriminator = "heading", key = "heading", text = "What there is" },
		{ discriminator = "text", key = "text", style_rule = sheet.words, text = "A text of several words, which needs more than one line on a small screen, and a mountain" },
		{ discriminator = "group", key = "group", style_rule = sheet.frame, state_names = { "warm" }, children = {
			{ discriminator = "button", key = "button", style_rule = sheet.push, text = "Do it", press = nothing },
			{ discriminator = "button", key = "off", text = "Not now", is_disabled = true, press = nothing },
			{ discriminator = "field", key = "field", accessible_name = "Name", text_field = field },
			{ discriminator = "text", key = "inner", style_rule = sheet.inner, text = "Inside" },
		} },
	}, main_element = { discriminator = "table", key = "table", accessible_name = "Rows", style_rule = sheet.rows, row_style_rule = sheet.line, columns = { { name = "First" }, { name = "Second" } },
		item_source = source, list_box = list, get_row_state_names = function(id) return id == "three" and { "warm" } or {} end,
		create_row_cells = function(id) return { { style_rule = first, text = "Number " .. id }, { style_rule = second, text = "and what belongs to it" } } end } }
end

-- Every kind has a fill, so that all boxes are seen.
local function plain()
	--: returns(looks.StyleSheet)
	return looks.create_style_sheet({
		page = { background_color = color(0xf0f0f0), text_color = color(0x101010) }, top = { background_color = color(0xe0e0e0) }, heading = { background_color = color(0xd0d0d0) },
		text = { background_color = color(0xc0c0c0) }, button = { background_color = color(0xb0b0b0) }, field = { background_color = color(0xa0a0a0) }, group = { background_color = color(0xd0e0f0) },
		table = { background_color = color(0xe0d0c0) }, row = { background_color = color(0xf0e0d0) }, cell = { background_color = color(0xd0f0e0) },
		words = {}, frame = {}, push = {}, inner = {}, rows = {}, line = {}, first = {}, second = {},
	})
end

-- The other kinds, once or twice. With them, the page of a window is asked for again after a dialog was opened.
local function others(sheet, kept)
	--: is(sheet, looks.StyleSheet)
	--: is(kept, keeping.UiState)
	--: returns(things.Page)
	local few = count_source({ "Alpha", "Beta", "Gamma" })
	local cell, last = looks.merge_rules(sheet.first, nil), looks.merge_rules(sheet.second, nil)
	cell.name, last.name = "first", "second"
	local spread = looks.merge_rules(sheet.beside, nil)
	spread.name, spread.should_show_all_options = "beside", true
	local long = kept:get_text_field("long", { text = "Some words\nand more", now_ms = function() return 0 end, is_multiline = true })
	local function items()
		--: returns(List(things.MenuItem))
		return { { key = "new", text = "New", press = nothing }, { key = "off", text = "Not now", is_disabled = true, press = nothing },
			{ key = "on", text = "Wrap lines", checked_state = "true", press = nothing, has_separator_above = true }, { key = "of", text = "Numbers", checked_state = "false", press = nothing },
			{ key = "more", text = "More of it", list_submenu_items = function() return { { key = "deep", text = "Deeper", press = nothing } } end } }
	end
	local dialog = { discriminator = "dialog", key = "ask", style_rule = sheet.ask, accessible_name = "Really?", is_open = false, close = nothing, children = {
		{ discriminator = "text", key = "asked", text = "Something is asked here" }, { discriminator = "button", key = "yes", text = "Yes", press = nothing, closed_dialog_key = "ask" } } }
	--: is(dialog, things.DialogElement)
	local choice = kept:get_list_selection("spots")
	choice:set_selected_keys_and_activate_first({ "two" })
	local spots = lists.new({ name = "Spots", item_source = few, source_queries = kept:get_item_query_queue():create_queries_for_source(few), list_selection = choice, open_items = nothing })
	return { title = "Others", style_sheet = sheet, header_elements = {
		{ discriminator = "group", key = "bar", style_rule = sheet.bar, children = {
			{ discriminator = "button", key = "menu", style_rule = sheet.push, text = "Menu", list_menu_items = items },
			{ discriminator = "button", key = "ask-it", style_rule = sheet.push, text = "Ask", picture_name = "cat", opened_dialog_key = "ask", press = function()
				dialog.is_open = true
				opened:record_change("dialog")
			end },
			{ discriminator = "link", key = "link", style_rule = sheet.link_to, text = "A place", target_url = "/there" },
			{ discriminator = "link", key = "way", style_rule = sheet.link_to, text = "Another place", picture_name = "cat", target_url = "#here" },
		} },
	}, main_element = { discriminator = "group", key = "all", style_rule = sheet.frame, children = {
		{ discriminator = "picture", key = "cat", style_rule = sheet.seen, picture_name = "cat", alternative_text = "A cat" },
		{ discriminator = "check", key = "yes-or-no", style_rule = sheet.tick, text = "Yes or no", checked_state = "true", set_checked = nothing },
		{ discriminator = "check", key = "partly", style_rule = sheet.tick, text = "Only partly, with words enough for more than one line where there is little room", checked_state = "mixed", set_checked = nothing },
		{ discriminator = "check", key = "never", text = "Never", checked_state = "false", is_disabled = true, set_checked = nothing },
		{ discriminator = "one_of", key = "pick", style_rule = sheet.pick, accessible_name = "Pick", item_source = few, selected_key = "Beta", set_selected_key = nothing },
		{ discriminator = "one_of", key = "all-of", style_rule = spread, accessible_name = "All", item_source = few, selected_key = "Gamma", set_selected_key = nothing },
		{ discriminator = "unfold", key = "unfold", style_rule = sheet.more, text = "Unfold it", is_open = true, set_open = nothing, content = { discriminator = "text", key = "hidden", style_rule = sheet.inner, text = "What is inside" } },
		{ discriminator = "unfold", key = "folded", text = "Folded", is_open = false, set_open = nothing, content = { discriminator = "text", key = "unseen", text = "Not seen" } },
		{ discriminator = "field", key = "long", style_rule = sheet.area, accessible_name = "Words", text_field = long },
		{ discriminator = "plane", key = "map", style_rule = sheet.map, accessible_name = "Map", content_width = 400, content_height = 240, picture_name = "cat", plane_view = kept:get_plane_view("map"), list_box = spots,
			marks = { { key = "one", style_rule = sheet.spot, x = 20, y = 30, width = 120, height = 90 }, { key = "two", x = 201, y = 101, width = 99, height = 77 } } },
		{ discriminator = "table", key = "small", accessible_name = "Small", style_rule = sheet.rows, row_style_rule = sheet.line, columns = { { name = "What" }, { name = "Which" } }, item_source = few,
			create_row_cells = function(id) return { { style_rule = cell, text = id }, { style_rule = last, page_element = { discriminator = "check", key = "each", text = "It is", checked_state = id == "Beta" and "true" or "false", set_checked = nothing } } } end },
	} }, dialogs = { dialog } }
end

-- As `plain`, for the other kinds.
local function plain_others()
	--: returns(looks.StyleSheet)
	local sheet = plain()
	local all = { picture = 0xb0c0d0, link = 0xc0d0b0, check = 0xd0b0c0, box = 0xffffff, one_of = 0xc0b0d0, choices = 0xb0d0c0, unfold = 0xd0c0b0, summary = 0xe0c0e0,
		menu = 0xf8f8f0, item = 0xe8e8d0, dialog = 0xf0f8f8, plane = 0xc8d8f8, mark = 0xf0c8a8 }
	--: is(all, Map(String, Number))
	for kind, fill in pairs(all) do sheet[kind] = { background_color = color(fill) } end
	for _, name in ipairs({ "seen", "link_to", "tick", "pick", "beside", "more", "area", "map", "spot", "ask", "bar" }) do sheet[name] = {} end
	return looks.create_style_sheet(sheet)
end

local ARRANGED = {
	down = { discriminator = "down", gap_rem = 0.5 }, across = { discriminator = "across", gap_rem = 0.75 }, tiles = { discriminator = "tiles", gap_rem = 0.25, min_column_width_rem = 9 },
	places = { discriminator = "places", gap_rem = 0.5, columns = { { discriminator = "share", flex_factor = 1 }, { discriminator = "fit" }, { discriminator = "fixed", size_rem = 6 } },
		area_names_by_row = { { "push", "push", "inner" }, { "field", "button", "inner" } } },
	line = { discriminator = "places", gap_rem = 1, columns = { { discriminator = "fit" }, { discriminator = "share", flex_factor = 2 } }, area_names_by_row = { { "first", "second" } } },
}
--: is(ARRANGED, Map(String, lays.LayoutStyle))

-- words: what is said, by the name of the word; on: the rules that say it.
--: Said = { word = String, says = looks.StyleRule, on = List(String) }
local ALL = { "page", "top", "heading", "words", "frame", "push", "inner", "field", "rows", "line", "first" }
--: is(ALL, List(String))
-- Those with an edge.
local EDGED = { "top", "heading", "words", "frame", "push", "inner", "field", "rows", "line", "first" }
--: is(EDGED, List(String))
local WORDS = {
	{ word = "lay: down", says = { layout = ARRANGED.down }, on = { "top", "frame", "rows", "line" } },
	{ word = "lay: across", says = { layout = ARRANGED.across }, on = { "top", "frame", "line" } },
	{ word = "lay: tiles", says = { layout = ARRANGED.tiles }, on = { "top", "frame", "rows", "line" } },
	{ word = "lay: places", says = { layout = ARRANGED.places }, on = { "frame" } },
	{ word = "lay: places in rows", says = { layout = ARRANGED.line }, on = { "line" } },
	{ word = "across", says = { padding_inline_rem = 1.25 }, on = ALL }, { word = "down", says = { padding_block_rem = 0.75 }, on = ALL },
	{ word = "before", says = { padding_inline_start_rem = 1.5 }, on = ALL }, { word = "after", says = { padding_inline_end_rem = 1.5 }, on = ALL },
	{ word = "top", says = { padding_top_rem = 0.5 }, on = ALL }, { word = "bottom", says = { padding_bottom_rem = 0.5 }, on = ALL },
	{ word = "least_w", says = { min_width_rem = 50 }, on = { "top", "heading", "words", "frame", "push", "inner", "field", "line", "first" } },
	{ word = "most_w", says = { max_width_rem = 5 }, on = { "heading", "words", "frame", "push", "inner", "field", "line", "first" } },
	{ word = "least_h", says = { min_height_rem = 5 }, on = { "top", "heading", "words", "frame", "push", "inner", "field", "line", "first" } },
	{ word = "size", says = { font_size_rem = 1.5 }, on = ALL }, { word = "color", says = { text_color = color(0x902010) }, on = ALL },
	{ word = "align: center", says = { text_align = "center" }, on = ALL }, { word = "align: end", says = { text_align = "end" }, on = ALL },
	{ word = "fill", says = { background_color = color(0x80c0a0) }, on = ALL }, { word = "line", says = { border_color = color(0x2060a0) }, on = EDGED },
	{ word = "round", says = { corner_radius_rem = 0.5 }, on = EDGED }, { word = "ring", says = { outline_color = color(0xa06020) }, on = EDGED },
}
--: is(WORDS, List(Said))

local PRESSED_MENU, PRESSED_ASK = { does = "click", path = "/bar/menu", id = "menu" }, { does = "click", path = "/bar/ask-it", id = "ask-it" }
--: is(PRESSED_MENU, Act)
--: is(PRESSED_ASK, Act)
-- on: rules of `others`. Those of a menu and of a dialog are only seen while it is open.
local NO_PLANE = { "seen", "link_to", "tick", "box", "pick", "beside", "more", "summary", "area", "ask", "menu", "item", "push" }
local OTHERS = { "map", "spot", unpack(NO_PLANE) }
--: is(NO_PLANE, List(String))
--: is(OTHERS, List(String))
local PARTLY = {
	-- A plane can't have any room inside, and neither can a mark.
	across = NO_PLANE, down = NO_PLANE, before = NO_PLANE, after = NO_PLANE, top = NO_PLANE, bottom = NO_PLANE,
	["lay: down"] = { "ask", "more", "tick", "beside" }, ["lay: across"] = { "beside", "tick" }, ["lay: tiles"] = {}, ["lay: places"] = {}, ["lay: places in rows"] = {},
	least_w = { "link_to", "tick", "pick", "beside", "more", "area", "map", "ask", "menu", "push" },
	most_w = { "link_to", "tick", "pick", "beside", "more", "area", "map", "push" },
	least_h = { "link_to", "tick", "pick", "beside", "more", "area", "map", "ask", "menu", "item", "push" },
	size = { "link_to", "tick", "pick", "beside", "more", "summary", "area", "map", "ask", "menu", "item", "push" },
}
--: is(PARTLY, Map(String, List(String)))

-- moved: gets the words that make a difference.
local function other_cases()
	--: returns(List(Case))
	local cases = {}
	--: is(cases, List(Case))
	for _, said in ipairs(WORDS) do
		for _, name in ipairs(PARTLY[said.word] or OTHERS) do
			local sheet = plain_others()
			sheet[name] = looks.merge_rules(sheet[name], said.says)
			looks.create_style_sheet(sheet)
			cases[#cases + 1] = { name = said.word .. " of " .. name, sizes = { 700 }, high = 1200, page = function(kept) return others(sheet, kept) end,
				act = (name == "menu" or name == "item") and PRESSED_MENU or name == "ask" and PRESSED_ASK or nil }
		end
	end
	return cases
end

local function word_cases(kind, moved)
	--: is(kind, String)
	--: is(moved, Map(String, Boolean))
	--: returns(List(Case))
	local cases = {}
	--: is(cases, List(Case))
	for _, said in ipairs(WORDS) do
		for _, name in ipairs(said.on) do
			-- See ui.page's BASE: a group is as wide as the field in it here.
			if kind == "firefox" and said.word == "lay: across" and name == "top" then name = "frame" end
			local sheet = plain()
			sheet[name] = looks.merge_rules(sheet[name], said.says)
			looks.create_style_sheet(sheet)
			cases[#cases + 1] = { name = said.word .. " of " .. name, sizes = { 700 }, high = 900, page = function(kept) return sample(sheet, kept) end,
				also = function(seen, rtl)
					local before, kept = { name = "", sizes = { 700 }, high = 900, page = function(kept) return sample(plain(), kept) end }, keeping.new()
					--: is(before, Case)
					local other = window(before, before.page(kept), kept, 700, rtl, 1)
					if compare(other, seen, NEAR, 0) then moved[said.word] = true end
				end }
		end
	end
	return cases
end

-- Each condition -------------------------------------------------------------------------------------

-- on: the rule that has the condition; met: how many of what is seen then has the color that it gives.
--: Asked = { name = String, on = String, when = looks.ConditionalStyle, act = Optional(Act), so = Optional(String), w = Optional(Number), met = Number, only = Optional(String) }
local MET = 0x33cc33
local BUTTON, FIELD = { does = "", path = "/group/button", id = "button" }, { does = "", path = "/group/field/field", id = "field" }
--: is(BUTTON, Act)
--: is(FIELD, Act)
local function does(what, where)
	--: is(what, String)
	--: is(where, Act)
	--: returns(Act)
	return { does = what, path = where.path, id = where.id }
end

local CONDITIONS = {
	{ name = "hovered button", on = "push", when = { is_hovered = true }, act = does("hover", BUTTON), met = 1 },
	{ name = "button that isn't hovered", on = "push", when = { is_hovered = true }, met = 0 },
	{ name = "hovered field", on = "field", when = { is_hovered = true }, act = does("hover", FIELD), met = 1 },
	{ name = "group with something hovered in it", on = "frame", when = { is_hovered = true }, act = does("hover", BUTTON), met = 1 },
	{ name = "hovered row", on = "line", when = { is_hovered = true }, act = { does = "hover", path = "/table/rows/one/first", id = "" }, met = 1 },
	{ name = "hovered cell", on = "first", when = { is_hovered = true }, act = { does = "hover", path = "/table/rows/one/first", id = "" }, met = 1 },
	{ name = "hovered text", on = "words", when = { is_hovered = true }, act = { does = "hover", path = "/text", id = "" }, met = 1 },
	{ name = "pressed button", on = "push", when = { is_pressed = true }, act = does("press", BUTTON), met = 1 },
	{ name = "button that is only hovered", on = "push", when = { is_pressed = true }, act = does("hover", BUTTON), met = 0 },
	{ name = "group with something pressed in it", on = "frame", when = { is_pressed = true }, act = does("press", BUTTON), met = 1 },
	-- What does nothing is held down, too.
	{ name = "group with a text pressed in it", on = "frame", when = { is_pressed = true }, act = { does = "press", path = "/group/inner", id = "" }, met = 1 },
	{ name = "pressed text", on = "words", when = { is_pressed = true }, act = { does = "press", path = "/text", id = "" }, met = 1 },
	{ name = "chosen row", on = "line", when = { is_selected_or_checked = true }, met = 1 },
	{ name = "active button", on = "push", when = { is_focused = true }, act = does("focus", BUTTON), met = 1 },
	{ name = "active button, after a press", on = "push", when = { is_focused = true }, act = does("press", BUTTON), met = 0 },
	{ name = "active field", on = "field", when = { is_focused = true }, act = does("focus", FIELD), met = 1 },
	{ name = "active field, after a press", on = "field", when = { is_focused = true }, act = does("press", FIELD), met = 1 },
	{ name = "active row", on = "line", when = { is_focused = true }, act = { does = "focus", path = "/table/rows", id = "two" }, met = 1 },
	{ name = "active table", on = "rows", when = { is_focused = true }, act = { does = "focus", path = "/table/rows", id = "two" }, met = 1 },
	{ name = "active group", on = "frame", when = { is_focused = true }, act = does("focus", BUTTON), met = 1 },
	{ name = "within an active table", on = "first", when = { ancestor_style_name = "rows", is_focused = true }, act = { does = "focus", path = "/table/rows", id = "two" }, met = 3 },
	{ name = "off", on = "button", when = { is_disabled = true }, met = 1 },
	{ name = "state of a group", on = "frame", when = { state_name = "warm" }, met = 1 },
	{ name = "state that it isn't in", on = "frame", when = { state_name = "cold" }, met = 0 },
	{ name = "state of a row", on = "line", when = { state_name = "warm" }, met = 1 },
	{ name = "within a hovered group", on = "inner", when = { ancestor_style_name = "frame", is_hovered = true }, act = does("hover", BUTTON), met = 1 },
	{ name = "within a group that isn't hovered", on = "inner", when = { ancestor_style_name = "frame", is_hovered = true }, met = 0 },
	{ name = "within a kind", on = "push", when = { ancestor_style_name = "top" }, met = 1 },
	{ name = "within a chosen row", on = "first", when = { ancestor_style_name = "line", is_selected_or_checked = true }, met = 1 },
	{ name = "within an active row", on = "first", when = { ancestor_style_name = "line", is_focused = true }, act = { does = "focus", path = "/table/rows", id = "two" }, met = 1 },
	{ name = "within a row in a state", on = "second", when = { ancestor_style_name = "row", state_name = "warm" }, met = 1 },
	{ name = "below", on = "frame", when = { page_width_below_rem = 32 }, w = 511, met = 1 }, { name = "not below", on = "frame", when = { page_width_below_rem = 32 }, w = 512, met = 0 },
	{ name = "above", on = "frame", when = { page_width_from_rem = 32 }, w = 512, met = 1 }, { name = "not above", on = "frame", when = { page_width_from_rem = 32 }, w = 511, met = 0 },
	{ name = "between two widths", on = "frame", when = { page_width_from_rem = 20, page_width_below_rem = 40 }, w = 480, met = 1 },
	{ name = "two at once", on = "push", when = { is_hovered = true, page_width_below_rem = 40 }, act = does("hover", BUTTON), w = 600, met = 1 },
	{ name = "dark", on = "words", when = { prefers_dark_colors = true }, so = "dark", met = 1, only = "chromium" }, { name = "not dark", on = "words", when = { prefers_dark_colors = true }, met = 0, only = "chromium" },
	{ name = "still", on = "words", when = { prefers_reduced_motion = true }, so = "still", met = 1, only = "chromium" }, { name = "not still", on = "words", when = { prefers_reduced_motion = true }, met = 0, only = "chromium" },
	{ name = "no_hover", on = "words", when = { has_no_hover = true }, so = "no_hover", met = 1, only = "chromium" },
}
--: is(CONDITIONS, List(Asked))

local TICK, PICK, AREA, LINK = { does = "", path = "/main/all/all/all/yes-or-no", id = "yes-or-no" }, { does = "", path = "/main/all/all/all/pick", id = "pick" },
	{ does = "", path = "/main/all/all/all/long/all/all/field", id = "long" }, { does = "", path = "/bar/link", id = "link" }
--: is(TICK, Act)
--: is(PICK, Act)
--: is(AREA, Act)
--: is(LINK, Act)
local MAP = { does = "", path = "/main/all/all/all/map/all", id = "map" }
local SPOT = { does = "", path = "/main/all/all/all/map/all/all/one", id = "map/one" }
--: is(SPOT, Act)
--: is(MAP, Act)
local RADIO, UNFOLD, EACH = { does = "", path = "/main/all/all/all/all-of/Gamma", id = "all-of" }, { does = "", path = "/main/all/all/all/unfold/summary", id = "unfold" },
	{ does = "", path = "/main/all/all/all/small/rows/Beta/second/each", id = "Beta/second/each" }
--: is(RADIO, Act)
--: is(UNFOLD, Act)
--: is(EACH, Act)
local OTHER_CONDITIONS = {
	{ name = "chosen check", on = "tick", when = { is_selected_or_checked = true }, met = 1 }, { name = "chosen checks", on = "check", when = { is_selected_or_checked = true }, met = 3 },
	{ name = "chosen box", on = "box", when = { is_selected_or_checked = true }, met = 3 }, { name = "mixed box", on = "box", when = { state_name = "mixed" }, met = 1 },
	{ name = "mixed check", on = "tick", when = { state_name = "mixed" }, met = 1 }, { name = "box of one", on = "box", when = { state_name = "one" }, met = 3 },
	{ name = "check of one", on = "check", when = { state_name = "one" }, met = 3 }, { name = "chosen box of one", on = "box", when = { state_name = "one", is_selected_or_checked = true }, met = 1 },
	{ name = "check that is off", on = "check", when = { is_disabled = true }, met = 1 }, { name = "box that is off", on = "box", when = { is_disabled = true }, met = 1 },
	{ name = "hovered check", on = "check", when = { is_hovered = true }, act = does("hover", TICK), met = 1 },
	{ name = "box within a hovered check", on = "box", when = { ancestor_style_name = "check", is_hovered = true }, act = does("hover", TICK), met = 1 },
	{ name = "pressed check", on = "check", when = { is_pressed = true }, act = does("press", TICK), met = 1 },
	{ name = "active check", on = "check", when = { is_focused = true }, act = does("focus", TICK), met = 1 },
	{ name = "active box", on = "box", when = { is_focused = true }, act = does("focus", TICK), met = 1 },
	{ name = "active box of one", on = "box", when = { is_focused = true }, act = does("focus", RADIO), met = 1 },
	{ name = "active choices", on = "beside", when = { is_focused = true }, act = does("focus", RADIO), met = 1 },
	{ name = "hovered list that opens", on = "pick", when = { is_hovered = true }, act = does("hover", PICK), met = 1 },
	{ name = "active list that opens", on = "pick", when = { is_focused = true }, act = does("focus", PICK), met = 1 },
	{ name = "hovered link", on = "link_to", when = { is_hovered = true }, act = does("hover", LINK), met = 1 },
	{ name = "active link", on = "link_to", when = { is_focused = true }, act = does("focus", LINK), met = 1 },
	{ name = "active field of several lines", on = "area", when = { is_focused = true }, act = does("focus", AREA), met = 1 },
	{ name = "hovered field of several lines", on = "area", when = { is_hovered = true }, act = does("hover", AREA), met = 1 },
	{ name = "active plane", on = "map", when = { is_focused = true }, act = does("focus", MAP), met = 1 },
	{ name = "hovered plane", on = "map", when = { is_hovered = true }, act = does("hover", MAP), met = 1 },
	{ name = "hovered mark", on = "spot", when = { is_hovered = true }, act = does("hover", SPOT), met = 1 },
	{ name = "pressed mark", on = "spot", when = { is_pressed = true }, act = does("press", SPOT), met = 1 },
	{ name = "chosen mark", on = "mark", when = { is_selected_or_checked = true }, met = 1 },
	{ name = "mark within a hovered plane", on = "mark", when = { ancestor_style_name = "plane", is_hovered = true }, act = does("hover", SPOT), met = 2 },
	{ name = "hovered summary", on = "summary", when = { is_hovered = true }, act = does("hover", UNFOLD), met = 1 },
	{ name = "active summary", on = "summary", when = { is_focused = true }, act = does("focus", UNFOLD), met = 1 },
	{ name = "active unfold", on = "more", when = { is_focused = true }, act = does("focus", UNFOLD), met = 1 },
	{ name = "row with something active in it", on = "first", when = { ancestor_style_name = "rows", is_focused = true }, act = does("focus", EACH), met = 3 },
	{ name = "cell with something active in it", on = "second", when = { is_focused = true }, act = does("focus", EACH), met = 1 },
	{ name = "hovered picture", on = "seen", when = { is_hovered = true }, act = { does = "hover", path = "/main/all/all/all/cat", id = "" }, met = 1 },
	{ name = "active item", on = "item", when = { is_focused = true }, act = PRESSED_MENU, met = 1 },
	{ name = "chosen item", on = "item", when = { is_selected_or_checked = true }, act = PRESSED_MENU, met = 1 },
	{ name = "item that is off", on = "item", when = { is_disabled = true }, act = PRESSED_MENU, met = 1 },
	{ name = "button whose menu is open", on = "button", when = { is_open = true }, act = PRESSED_MENU, met = 1 },
	{ name = "button whose menu isn't open", on = "button", when = { is_open = true }, met = 0 },
	{ name = "button whose dialog is open", on = "button", when = { is_open = true }, act = PRESSED_ASK, met = 0 },
	{ name = "items without a menu of their own", on = "item", when = { is_open = true }, act = PRESSED_MENU, met = 0 },
	{ name = "list that isn't open", on = "pick", when = { is_open = true }, met = 0 },
	{ name = "open unfold", on = "more", when = { is_open = true }, met = 1 }, { name = "open summary", on = "summary", when = { is_open = true }, met = 1 },
	{ name = "within an open unfold", on = "summary", when = { ancestor_style_name = "more", is_open = true }, met = 1 },
	{ name = "active dialog", on = "ask", when = { is_focused = true }, act = PRESSED_ASK, met = 1 },
}
--: is(OTHER_CONDITIONS, List(Asked))

-- What has the focus where the look says nothing about that; also where it has rings of its own for something else.
local function focus_cases()
	--: returns(List(Case))
	local cases = {}
	--: is(cases, List(Case))
	local function add(name, act, page)
		--: is(name, String)
		--: is(act, Act)
		--: is(page, Function({ looks.StyleSheet, keeping.UiState }, { things.Page }))
		--: returns()
		for _, how in ipairs({ "nothing about it", "another ring", "its own" }) do
			local sheet = page == others and plain_others() or plain()
			for _, one in ipairs({ "button", "link", "field", "one_of", "box", "summary", "row", "item" }) do
				if how == "another ring" then sheet[one] = looks.merge_rules(sheet[one], { conditional_styles = { { state_name = "cold", outline_color = color(0x2040c0) } } })
				elseif how == "its own" then sheet[one] = looks.merge_rules(sheet[one], { conditional_styles = { { is_focused = true, outline_color = color(0x20c040) } } }) end
			end
			looks.create_style_sheet(sheet)
			cases[#cases + 1] = { name = name .. ", where the look says " .. how, sizes = { 700 }, high = 1200, act = act, page = function(kept) return page(sheet, kept) end,
				also = function(seen)
					local rings = 0
					for _, one in ipairs(seen) do
						if one.kind == "box" and one.colors[3] ~= hex(nil) then rings = rings + 1 end
					end
					if rings ~= 1 then error(("%s: there are %d rings"):format(name, rings), 0) end
				end }
		end
	end
	add("button", does("focus", BUTTON), sample)
	add("field", does("focus", FIELD), sample)
	add("row", { does = "focus", path = "/table/rows", id = "two" }, sample)
	for name, act in pairs({ check = TICK, ["list that opens"] = PICK, ["field of several lines"] = AREA, link = LINK, ["one of several"] = RADIO, summary = UNFOLD,
		["check in a row"] = EACH, ["button with a menu"] = PRESSED_MENU }) do
		add(name, act.does == "" and does("focus", act) or act, others)
	end
	return cases
end

local NO_ROOM = { map = true, spot = true, mark = true }
--: is(NO_ROOM, Map(String, Boolean))

local function condition_cases(kind, all)
	--: is(kind, String)
	--: is(all, List(Asked))
	--: returns(List(Case))
	local cases = {}
	--: is(cases, List(Case))
	for _, asked in ipairs(all) do
		-- A paint that needs nothing arranged anew, and one that does.
		for _, large in ipairs({ false, true }) do
			if not asked.only or asked.only == kind then
				local when = looks.get_declarations({ background_color = color(MET), padding_block_rem = large and not NO_ROOM[asked.on] and 0.5 or nil, font_size_rem = large and 1.25 or nil })
				local w = asked.when
				when.is_hovered, when.is_pressed, when.is_selected_or_checked, when.is_focused, when.is_open, when.is_disabled, when.state_name = w.is_hovered, w.is_pressed, w.is_selected_or_checked, w.is_focused, w.is_open, w.is_disabled, w.state_name
				when.ancestor_style_name, when.page_width_below_rem, when.page_width_from_rem, when.prefers_dark_colors, when.prefers_reduced_motion, when.has_no_hover = w.ancestor_style_name, w.page_width_below_rem, w.page_width_from_rem, w.prefers_dark_colors, w.prefers_reduced_motion, w.has_no_hover
				local sheet = all == CONDITIONS and plain() or plain_others()
				sheet[asked.on] = looks.merge_rules(sheet[asked.on], { conditional_styles = { when } })
				looks.create_style_sheet(sheet)
				local name = asked.name .. (large and ", larger" or "")
				cases[#cases + 1] = { name = name, sizes = { asked.w or 700 }, high = all == CONDITIONS and 900 or 1200, act = asked.act, so = asked.so,
					page = function(kept) return (all == CONDITIONS and sample or others)(sheet, kept) end, also = function(seen)
						local met = 0
						for _, one in ipairs(seen) do
							if one.colors[1] == hex(0xff000000 + MET) then met = met + 1 end
						end
						if met ~= asked.met then error(("%s: met %d times, not %d"):format(name, met, asked.met), 0) end
					end }
			end
		end
	end
	return cases
end

-- Where what a kind says on conditions and what a rule over it says have to be told apart by more than their order.
local function over_cases()
	--: returns(List(Case))
	local red, blue, green = color(0xc03020), color(0x2040c0), color(0x20c040)
	local twice, own = plain(), plain()
	-- The first gives way to how the focus is shown, but the second wins over it.
	twice.button = { conditional_styles = { { is_hovered = true, outline_color = red, background_color = red, font_size_rem = 1.25 }, { is_hovered = true, background_color = blue, font_size_rem = 2 } } }
	twice.push = { background_color = green, font_size_rem = 1.75 }
	-- With a way of its own to show the focus, a row keeps the ring that all have.
	own.row, own.line = { outline_color = red }, { conditional_styles = { { is_focused = true, background_color = blue } } }
	looks.create_style_sheet(twice)
	looks.create_style_sheet(own)
	local cases = {
		{ name = "two of the kind on the same condition", sizes = { 700 }, high = 1200, act = does("hover", BUTTON), page = function(kept) return sample(twice, kept) end },
		{ name = "the ring of the kind", sizes = { 700 }, high = 1200, act = { does = "focus", path = "/table/rows", id = "two" }, page = function(kept) return sample(own, kept) end },
	}
	--: is(cases, List(Case))
	return cases
end

-- Random ones ----------------------------------------------------------------------------------------

local TEXTS = { "a", "of", "song", "winter", "Lanterns", "mountain", "sunrise", "extraordinary", "1,204", "it’s", "日本", "歌の名前", "(live)", "re-recorded",
	-- Letters of this font, but in a paragraph from right to left.
	"\226\128\143right" }
--: is(TEXTS, List(String))

local function some(most)
	--: is(most, Number)
	--: returns(String)
	local words = {}
	--: is(words, List(String))
	for i = 1, random(1, most) do words[i] = TEXTS[random(#TEXTS)] or "" end
	return table.concat(words, " ")
end

local function maybe(chance)
	--: is(chance, Number)
	--: returns(Boolean)
	return random(1000) <= chance * 1000
end
local function quarter(most)
	--: is(most, Number)
	--: returns(Number)
	return random(0, most * 4) / 4
end
local function any_color()
	--: returns(looks.Color)
	return color(random(0, 0xffffff))
end

-- Something that covers a share and another column, and has a width of its own or says how narrow it can be, makes the share
-- wider, but not in Firefox. So its random pages have nothing that covers both. Nor do they have something that covers two shares
-- if something else stands in only one of them: Firefox looks at that first, and the others at both at once. With two that are as wide as
-- what is in them, it makes what is around them narrower than both are then, and a line in there breaks.
local for_firefox = false
-- The columns left and right of a border in a grid of areas, whether a line has one area across both, and whether a line has an area end between them.
local function compare_adjacent_grid_columns(columns, lines, c)
	--: is(columns, List(types.ColumnSize))
	--: is(lines, List(List(String)))
	--: is(c, Number)
	--: returns(Optional(types.ColumnSize), Optional(types.ColumnSize), Boolean, Boolean)
	local a, b, both, one = columns[c - 1], columns[c], false, false
	for _, line in ipairs(lines) do
		if line[c] ~= line[c - 1] then one = true elseif line[c] ~= "." then both = true end
	end
	return a, b, both, one
end

local function covers_a_share(columns, lines)
	--: is(columns, List(types.ColumnSize))
	--: is(lines, List(List(String)))
	--: returns(Boolean)
	for c = 2, #columns do
		local a, b, both, one = compare_adjacent_grid_columns(columns, lines, c)
		if a and b and both and ((a.discriminator == "share") ~= (b.discriminator == "share") or a.discriminator == "share" and one) then return true end
	end
	return false
end
local function covers_what_fits(columns, lines, c)
	--: is(columns, List(types.ColumnSize))
	--: is(lines, List(List(String)))
	--: is(c, Number)
	--: returns(Boolean)
	local a, b, both, one = compare_adjacent_grid_columns(columns, lines, c)
	return a ~= nil and b ~= nil and a.discriminator == "fit" and b.discriminator == "fit" and both and one
end

-- names: what is in it, each with a rule of its own, for places.
local function any_lay(names)
	--: is(names, List(String))
	--: returns(lays.LayoutStyle)
	local gap = maybe(0.6) and quarter(1) or nil
	local which = random(names[1] and 4 or 3)
	if which == 1 then return { discriminator = "down", gap_rem = gap } elseif which == 2 then return { discriminator = "across", gap_rem = gap }
	elseif which == 3 then return { discriminator = "tiles", gap_rem = gap, min_column_width_rem = random(4, 14) } end
	local columns, lines, count = {}, {}, random(1, 3)
	--: is(columns, List(types.ColumnSize))
	--: is(lines, List(List(String)))
	for c = 1, count do
		local size = random(3)
		columns[c] = size == 1 and { discriminator = "fixed", size_rem = random(2, 8) } or size == 2 and { discriminator = "fit" } or { discriminator = "share", flex_factor = random(3) }
	end
	-- Each name in some of the next places of its line, sometimes over two lines.
	local i = 1
	while names[i] do
		local line, c = {}, 1
		--: is(line, List(String))
		while c <= count do
			local name, wide = names[i], random(1, count - c + 1)
			for at = c, c + wide - 1 do line[at] = name or "." end
			i, c = i + 1, c + wide
		end
		lines[#lines + 1] = line
		if maybe(0.25) then lines[#lines + 1] = line end
	end
	if for_firefox and covers_a_share(columns, lines) then
		for c, column in ipairs(columns) do
			columns[c] = column.discriminator == "share" and { discriminator = "fit" } or column
		end
	end
	for c = 2, for_firefox and #columns or 0 do
		if covers_what_fits(columns, lines, c) then columns[c] = { discriminator = "fixed", size_rem = 4 } end
	end
	return { discriminator = "places", gap_rem = gap, columns = columns, area_names_by_row = lines }
end

-- A few words of a look. holds: whether it can be arranged, and what is in it.
local function any_words(chance, holds)
	--: is(chance, Number)
	--: is(holds, Optional(List(String)))
	--: returns(looks.ConditionalStyle)
	local w = {}
	--: is(w, looks.ConditionalStyle)
	if holds and maybe(chance * 2) then w.layout = any_lay(holds) end
	if maybe(chance) then w.padding_inline_rem = quarter(2) end
	if maybe(chance) then w.padding_block_rem = quarter(1) end
	if maybe(chance / 2) then w.padding_inline_start_rem = quarter(2) end
	if maybe(chance / 2) then w.padding_inline_end_rem = quarter(2) end
	if maybe(chance / 2) then w.padding_top_rem = quarter(2) end
	if maybe(chance / 2) then w.padding_bottom_rem = quarter(2) end
	if maybe(chance / 3) then w.min_width_rem = random(2, 12) end
	if maybe(chance / 3) then w.max_width_rem = random(8, 30) end
	if maybe(chance / 3) then w.min_height_rem = random(1, 6) end
	if maybe(chance) then w.font_size_rem = random(3, 8) / 4 end
	if maybe(chance) then w.text_color = any_color() end
	if maybe(chance / 2) then w.text_align = ({ "start", "center", "end" })[random(3)] end
	if maybe(chance) then w.background_color = any_color() end
	if maybe(chance / 2) then w.border_color = any_color() end
	if maybe(chance / 2) then w.corner_radius_rem = random(0, 4) / 4 end
	if maybe(chance / 3) then w.outline_color = any_color() end
	return w
end

local function any_condition(w, around)
	--: is(w, looks.ConditionalStyle)
	--: is(around, List(String))
	--: returns()
	local which = random(9)
	if which == 1 then w.is_hovered = true elseif which == 2 then w.is_pressed = true elseif which == 3 then w.is_selected_or_checked = true
	elseif which == 4 then w.is_focused = true elseif which == 5 then w.is_disabled = true elseif which == 6 then w.state_name = "warm"
	elseif which == 7 then w.page_width_below_rem = random(24, 56) elseif which == 8 then w.is_open = true else w.page_width_from_rem = random(24, 56) end
	if #around > 0 and which ~= 5 and maybe(0.25) then w.ancestor_style_name = around[random(#around)] end
	if maybe(0.15) then w.page_width_below_rem = random(30, 60) end
end

local function any_rule(kind, around, holds)
	--: is(kind, String)
	--: is(around, List(String))
	--: is(holds, Optional(List(String)))
	--: returns(looks.StyleRule)
	local rule = looks.resolve_conditions({}, function() return false end)
	local words = any_words(0.3, holds)
	rule = looks.resolve_conditions({ conditional_styles = { words } }, function() return true end)
	-- So that it can be seen where it is.
	if maybe(0.7) or kind == "field" then rule.background_color = any_color() end
	if maybe(0.5) then
		local when = {}
		--: is(when, List(looks.ConditionalStyle))
		for i = 1, random(3) do
			local w = any_words(0.25, holds)
			any_condition(w, around)
			if w.is_hovered or w.is_pressed or w.is_focused then
				-- What moves away from under the pointer would only flicker.
				local only = looks.get_declarations({ background_color = w.background_color, text_color = w.text_color, corner_radius_rem = w.corner_radius_rem, outline_color = w.outline_color })
				only.is_hovered, only.is_pressed, only.is_focused, only.ancestor_style_name, only.page_width_below_rem = w.is_hovered, w.is_pressed, w.is_focused, w.ancestor_style_name, w.page_width_below_rem
				w = only
			end
			when[i] = w
		end
		rule.conditional_styles = when
	end
	return rule
end

-- What there is to do something to.
-- fields: whether there are fields and tiles in groups. How wide those would like to be is another matter in Firefox than in
-- Chromium, whom the window follows (ui.page's BASE; ui.layouts.tile_grid).
--: Made = { fields = Boolean, sheet = looks.StyleSheet, targets = List(Act), count = Number, kept = keeping.UiState }

local function name_for(made, kind)
	--: is(made, Made)
	--: is(kind, String)
	--: returns(String)
	made.count = made.count + 1
	return kind .. "-" .. made.count
end

local function is_tiles(lay)
	--: is(lay, Optional(lays.LayoutStyle))
	--: returns(Boolean)
	return lay ~= nil and lay.discriminator == "tiles"
end

-- Firefox gets no tiles in groups. Elsewhere they have no widest width there: how many columns that makes in something that
-- is as wide as what is in it depends in browsers on what that is.
local function only_tiles_that_agree(rule, tiles)
	--: is(rule, looks.StyleRule)
	--: is(tiles, Boolean)
	--: returns()
	local any = is_tiles(rule.layout)
	if any and not tiles then rule.layout = nil end
	for _, w in ipairs(rule.conditional_styles or {}) do
		if is_tiles(w.layout) then
			any = true
			if not tiles then w.layout = nil end
		end
	end
	if not any or not tiles then return end
	rule.max_width_rem = nil
	for _, w in ipairs(rule.conditional_styles or {}) do w.max_width_rem = nil end
end

local any_other

-- Also from the rules that only hold in some state. padding_inline_rem: what the rule itself then says.
local function remove_inline_padding_and_border_color(rule, padding_inline_rem)
	--: is(rule, looks.StyleRule)
	--: is(padding_inline_rem, Optional(Number))
	--: returns()
	rule.padding_inline_rem, rule.padding_inline_start_rem, rule.padding_inline_end_rem, rule.border_color = padding_inline_rem, nil, nil, nil
	for _, w in ipairs(rule.conditional_styles or {}) do w.padding_inline_rem, w.padding_inline_start_rem, w.padding_inline_end_rem, w.border_color = nil, nil, nil, nil end
end
local function remove_all_padding_from_style_rule(rule)
	--: is(rule, looks.StyleRule)
	--: returns()
	for _, w in ipairs({ rule, unpack(rule.conditional_styles or {}) }) do w.padding_inline_rem, w.padding_block_rem, w.padding_inline_start_rem, w.padding_inline_end_rem, w.padding_top_rem, w.padding_bottom_rem = nil, nil, nil, nil, nil, nil end
end

local function any_thing(made, path, around, deep)
	--: is(made, Made)
	--: is(path, String)
	--: is(around, List(String))
	--: is(deep, Number)
	--: returns(things.PageElement)
	local which = random(deep > 0 and 12 or 9)
	if which == 4 and deep < 3 and not made.fields then which = 3 end
	if which > 4 and which < 10 then return any_other(made, path, around, deep) end
	local kind = which == 1 and "heading" or which == 2 and "text" or which == 3 and "button" or which == 4 and "field" or "group"
	local key = name_for(made, kind)
	local states = maybe(0.3) and { "warm" } or nil
	if kind == "group" then
		local inner, children, names = { key, "group" }, {}, {}
		--: is(inner, List(String))
		--: is(children, List(things.PageElement))
		--: is(names, List(String))
		for _, one in ipairs(around) do inner[#inner + 1] = one end
		for i = 1, random(1, 4) do
			local child = any_thing(made, path .. "/" .. key, inner, deep - 1)
			children[i], names[i] = child, child.key
		end
		local rule = any_rule(kind, around, names)
		only_tiles_that_agree(rule, made.fields)
		made.sheet[key] = rule
		made.targets[#made.targets + 1] = { does = "hover", path = path .. "/" .. key, id = key }
		return { discriminator = "group", key = key, style_rule = rule, state_names = states, children = children }
	end
	local rule = any_rule(kind, around, nil)
	made.sheet[key] = rule
	if kind == "field" and deep < 3 then
		-- See ui.page's BASE.
		remove_inline_padding_and_border_color(rule, 0)
	end
	if kind == "heading" then return { discriminator = "heading", key = key, style_rule = rule, state_names = states, text = some(5) }
	elseif kind == "text" then return { discriminator = "text", key = key, style_rule = rule, state_names = states, text = some(14) }
	elseif kind == "button" then
		local off = maybe(0.2)
		if not off then
			for _, what in ipairs({ "hover", "press", "focus" }) do made.targets[#made.targets + 1] = { does = what, path = path .. "/" .. key, id = key } end
		end
		return { discriminator = "button", key = key, style_rule = rule, state_names = states, text = some(4), is_disabled = off, press = nothing }
	end
	for _, what in ipairs({ "hover", "press", "focus" }) do
		made.targets[#made.targets + 1] = { does = what, path = path .. "/" .. key .. "/field", id = key }
	end
	return { discriminator = "field", key = key, style_rule = rule, state_names = states, accessible_name = key,
		text_field = made.kept:get_text_field(key, { text = "abc", now_ms = function() return 0 end }) }
end

-- What can't be said of a mark.
local function like_a_mark(rule)
	--: is(rule, looks.StyleRule)
	--: returns()
	for _, w in ipairs({ rule, unpack(rule.conditional_styles or {}) }) do
		w.padding_inline_rem, w.padding_block_rem, w.padding_inline_start_rem, w.padding_inline_end_rem, w.padding_top_rem, w.padding_bottom_rem, w.min_width_rem, w.max_width_rem, w.min_height_rem = nil, nil, nil, nil, nil, nil, nil, nil, nil
	end
	for _, w in ipairs(rule.conditional_styles or {}) do
		if not w.ancestor_style_name then w.is_focused, w.is_open, w.is_disabled = nil, nil, nil end
	end
end

-- One of the kinds that came later. The same as in any_thing holds for what is as wide as a field.
function any_other(made, path, around, deep)
	--: is(made, Made)
	--: is(path, String)
	--: is(around, List(String))
	--: is(deep, Number)
	--: returns(things.PageElement)
	local which = random(9)
	if deep < 3 and (which == 9 or not made.fields and (which == 2 or which == 5)) then which = 1 end
	if deep < 1 and which == 6 then which = 7 end
	local kind = ({ "check", "one_of", "choices", "link", "field", "unfold", "picture", "button", "plane" })[which] or ""
	local key, states, picture, menu = name_for(made, kind), maybe(0.3) and { "warm" } or nil, maybe(0.5), maybe(0.5)
	path = path .. "/" .. key
	-- Only what has a picture is arranged by its rule.
	local names = kind == "check" and { "box", "text" } or picture and (kind == "button" and menu and { "picture", "text", "mark" } or (kind == "link" or kind == "button") and { "picture", "text" }) or nil
	local rule = any_rule(kind, around, names)
	only_tiles_that_agree(rule, false)
	made.sheet[key] = rule
	local function targets(at)
		--: is(at, String)
		--: returns()
		for _, what in ipairs({ "hover", "press", "focus" }) do
			-- Browsers give a check the focus only when its label is let go.
			if what ~= "press" or kind ~= "check" then made.targets[#made.targets + 1] = { does = what, path = at, id = key } end
		end
	end
	if kind == "check" then
		targets(path)
		return { discriminator = "check", key = key, style_rule = rule, state_names = states, text = some(8), checked_state = ({ "true", "false", "mixed" })[random(3)] or "false", set_checked = nothing }
	elseif kind == "one_of" or kind == "choices" then
		local source, spread = count_source({ "one", "two of them", "three" }), kind == "choices"
		if spread then rule.should_show_all_options = true else
			if deep < 3 then remove_inline_padding_and_border_color(rule, 0) end
			-- A press opens the list, and a browser has it in a window of its own.
			made.targets[#made.targets + 1] = { does = maybe(0.5) and "hover" or "focus", path = path, id = key }
		end
		return { discriminator = "one_of", key = key, style_rule = rule, state_names = states, accessible_name = key, item_source = source, selected_key = maybe(0.8) and "two of them" or nil, set_selected_key = nothing }
	elseif kind == "link" then
		targets(path)
		return { discriminator = "link", key = key, style_rule = rule, state_names = states, text = some(4), picture_name = picture and "cat" or nil, target_url = "#" .. key }
	elseif kind == "field" then
		if deep < 3 then remove_inline_padding_and_border_color(rule, 0) end
		targets(path .. "/all/all/field")
		return { discriminator = "field", key = key, style_rule = rule, state_names = states, accessible_name = key,
			text_field = made.kept:get_text_field(key, { text = "abc\ndef", now_ms = function() return 0 end, is_multiline = true }) }
	elseif kind == "unfold" then
		local inner = { key, "unfold" }
		--: is(inner, List(String))
		for _, one in ipairs(around) do inner[#inner + 1] = one end
		targets(path .. "/summary")
		return { discriminator = "unfold", key = key, style_rule = rule, state_names = states, text = some(3), is_open = maybe(0.7), set_open = nothing, content = any_thing(made, path, inner, deep - 1) }
	elseif kind == "plane" then
		remove_all_padding_from_style_rule(rule)
		targets(path .. "/all")
		-- As flat as the picture that stands for all.
		local w, marks = random(4, 200) * 5, {}
		--: is(marks, List(planes.PlaneMark))
		for i = 1, maybe(0.5) and random(3) or 0 do
			local name, inner = name_for(made, "mark"), { key, "plane" }
			--: is(inner, List(String))
			for _, one in ipairs(around) do inner[#inner + 1] = one end
			local own = any_rule("mark", inner, nil)
			like_a_mark(own)
			made.sheet[name] = own
			marks[i] = { key = name, style_rule = own, state_names = maybe(0.3) and { "warm" } or nil, x = random(0, w - 4), y = random(0, w / 5), width = random(1, w / 4), height = random(1, w / 4) }
			for _, what in ipairs({ "hover", "press" }) do made.targets[#made.targets + 1] = { does = what, path = path .. "/all/all/" .. name, id = key .. "/" .. name } end
		end
		return { discriminator = "plane", key = key, style_rule = rule, state_names = states, accessible_name = key, content_width = w, content_height = w * 3 / 5, picture_name = maybe(0.7) and "cat" or nil, plane_view = made.kept:get_plane_view(key), marks = marks }
	elseif kind == "picture" then return { discriminator = "picture", key = key, style_rule = rule, state_names = states, picture_name = "cat", alternative_text = key } end
	targets(path)
	return { discriminator = "button", key = key, style_rule = rule, state_names = states, text = some(3), picture_name = picture and "cat" or nil,
		list_menu_items = menu and function() return { { key = "one", text = "One", press = nothing } } end or nil, press = nothing }
end

local function any_table(made)
	--: is(made, Made)
	--: returns(things.PageElement)
	local names, cells, keys, texts = {}, {}, {}, {}
	--: is(names, List(String))
	--: is(cells, List(looks.StyleRule))
	--: is(keys, List(String))
	--: is(texts, Map(String, String))
	for i = 1, random(1, 4) do
		names[i] = name_for(made, "cell")
		local rule = any_rule("cell", { "row", "table" }, nil)
		cells[i], made.sheet[names[i] or ""] = rule, rule
	end
	for i = 1, random(1, 7) do
		keys[i] = "row-" .. i
		for c = 1, #names do texts[i .. " " .. c] = some(6) end
	end
	local row, whole = any_rule("row", { "table" }, names), any_rule("table", {}, nil)
	if maybe(0.4) then
		if maybe(0.5) then whole.layout = { discriminator = "tiles", gap_rem = maybe(0.5) and quarter(1) or nil, min_column_width_rem = random(8, 20) } else whole.layout = { discriminator = "down", gap_rem = quarter(1) } end
	end

	made.sheet["line"], made.sheet["rows"] = row, whole
	local source, list = count_source(keys), nil
	--: is(list, Optional(lists.ListBox))
	if maybe(0.7) then
		local choice = made.kept:get_list_selection("rows")
		choice:set_selected_keys_and_activate_first({ keys[random(#keys)] })
		list = lists.new({ name = "Rows", item_source = source, source_queries = made.kept:get_item_query_queue():create_queries_for_source(source), list_selection = choice, open_items = nothing })
		made.targets[#made.targets + 1] = { does = "focus", path = "/main-table/rows", id = choice.active_key or "" }
	end
	made.targets[#made.targets + 1] = { does = "hover", path = "/main-table/rows/" .. (keys[1] or ""), id = "" }
	local columns = {}
	--: is(columns, List(things.TableColumn))
	for i, name in ipairs(names) do columns[i] = { name = name } end
	return { discriminator = "table", key = "main-table", accessible_name = "Rows", style_rule = whole, row_style_rule = row, columns = columns, item_source = source, list_box = list,
		get_row_state_names = function(id) return id == "row-2" and { "warm" } or {} end,
		create_row_cells = function(id)
			local out, i = {}, id:match("%d+") or ""
			--: is(out, List(things.TableCell))
			for c, rule in ipairs(cells) do out[c] = { style_rule = rule, text = texts[i .. " " .. c] or "" } end
			return out
		end }
end

local function random_case(kind, seed)
	--: is(kind, String)
	--: is(seed, Number)
	--: returns(Case)
	-- The same for each window, which has a `kept` of its own.
	local function make(kept)
		--: is(kept, keeping.UiState)
		--: returns(things.Page, List(Act))
		seeded(seed)
		for_firefox = kind == "firefox"
		local made = { fields = kind == "chromium", sheet = {}, targets = {}, count = 0, kept = kept }
		--: is(made, Made)
		local top, sheet = {}, made.sheet
		--: is(top, List(things.PageElement))
		for i = 1, random(1, 4) do top[i] = any_thing(made, "", {}, 3) end
		local main = maybe(0.7) and any_table(made) or any_thing(made, "/main/all/all", {}, 3)
		local side = nil
		--: is(side, Optional(things.GroupElement))
		local fills = false
		if main.discriminator == "plane" then fills = true elseif main.discriminator == "field" then fills = main.text_field.edited_text.multiline else fills = false end
		if fills then
			local beside = {}
			--: is(beside, List(things.PageElement))
			for i = 1, random(1, 5) do beside[i] = any_thing(made, "/side/all/all/beside", { "beside" }, 2) end
			side = { discriminator = "group", key = "beside", children = beside }
		end
		for _, one in ipairs({ "heading", "text", "button", "field", "group", "row", "cell", "check", "box", "one_of", "choices", "link", "unfold", "summary", "picture", "plane", "mark" }) do
			if maybe(0.4) then
				local rule = any_rule(one, {}, nil)
				if one == "mark" then like_a_mark(rule) end
				-- What holds for each of a kind has no lengths of its own that would stand in the way of all others.
				rule.min_width_rem, rule.max_width_rem = nil, nil
				if one == "plane" then
					remove_all_padding_from_style_rule(rule)
				end
				if one == "group" then
					for _, w in ipairs(rule.conditional_styles or {}) do w.max_width_rem = nil end
				end
				if one == "field" or one == "one_of" then
					remove_inline_padding_and_border_color(rule, nil)
				end
				sheet[one] = rule
			end
		end
		sheet.page = { background_color = any_color(), text_color = any_color(), font_size_rem = maybe(0.3) and 1.25 or nil }
		if maybe(0.7) then sheet.top = any_rule("top", {}, {})
			for _, w in ipairs(sheet.top.conditional_styles or {}) do w.is_hovered, w.is_pressed, w.is_focused = nil, nil, nil end end
		looks.create_style_sheet(sheet)
		return { title = "Random", style_sheet = sheet, header_elements = top, main_element = main, sidebar = side }, made.targets
	end
	local _, targets = make(keeping.new())
	local act = maybe(0.7) and targets[random(math.max(1, #targets))] or nil
	return { name = "seed " .. seed, act = act, sizes = { 390, 640, 1000 }, page = function(kept) return (make(kept)) end }
end

-- The arrow of a button that is too narrow for it, over the field beside it: what is pressed there is the field.
local function arrow_cases()
	--: returns(List(Case))
	return { { name = "a field below an arrow", sizes = { 640 }, high = 600, act = { does = "press", path = "/beside/field/field", id = "field" }, page = function(kept)
		local sheet = plain()
		sheet.beside = { layout = { discriminator = "places", gap_rem = 0, columns = { { discriminator = "fixed", size_rem = 6 }, { discriminator = "fixed", size_rem = 2 } }, area_names_by_row = { { "push", "name" } } } }
		-- So that the arrow is in the middle of the field.
		sheet.push, sheet.name = { padding_inline_rem = 2.75 }, { padding_inline_rem = 0, conditional_styles = { { is_focused = true, background_color = color(0x803020) } } }
		looks.create_style_sheet(sheet)
		return { title = "Arrow", style_sheet = sheet, header_elements = { { discriminator = "group", key = "beside", style_rule = sheet.beside, children = {
			{ discriminator = "button", key = "push", style_rule = sheet.push, text = "sunrises", list_menu_items = function() return { { key = "one", text = "One", press = nothing } } end },
			{ discriminator = "field", key = "field", style_rule = sheet.name, accessible_name = "Name", text_field = kept:get_text_field("name", { text = "", now_ms = function() return 0 end }) },
		} } }, main_element = { discriminator = "text", key = "main", text = "Main" } }
	end } }
end

-- What is drawn ---------------------------------------------------------------------------------------

local RED, BLUE, HALF, SHADE_OF = looks.create_color("red", 0xffd03020), looks.create_color("blue", 0xff3060c0), looks.create_color("half", 0x8020a050), looks.create_color("shade", 0x99000000)
local STOPS = { { offset = 0, color = RED }, { offset = 0.3, color = HALF }, { offset = 1, color = BLUE } }
--: is(STOPS, List(looks.GradientStop))
local TWO = { { offset = 0, color = RED }, { offset = 0.1, color = BLUE } }
--: is(TWO, List(looks.GradientStop))
local DIAGONAL = { discriminator = "linear", angle_degrees = 45, stops = STOPS }
--: is(DIAGONAL, looks.BackgroundLayer)
local FAINT = { discriminator = "linear", angle_degrees = 90, stops = { { offset = 0, color = HALF }, { offset = 1, color = looks.NONE } } }
--: is(FAINT, looks.BackgroundLayer)

--: Drawn = { name = String, says = looks.StyleRule }
local PAINTS = {
	{ name = "a gradient", says = { background_layers = { DIAGONAL } } },
	{ name = "a gradient in round corners with a line", says = { background_layers = { DIAGONAL }, corner_radius_rem = 0.75, border_color = BLUE } },
	{ name = "stripes", says = { background_layers = { { discriminator = "linear", angle_degrees = 120, stops = TWO, is_repeating = true } } } },
	{ name = "a gradient from the middle", says = { background_layers = { { discriminator = "radial", center_x = 0.3, center_y = 0.6, radius_x = 0.5, radius_y = 0.7, stops = STOPS } } } },
	{ name = "rings", says = { background_layers = { { discriminator = "radial", center_x = 0.5, center_y = 0.5, radius_x = 0.6, radius_y = 1.2, stops = { { offset = 0, color = RED }, { offset = 0.4, color = BLUE } }, is_repeating = true } } } },
	{ name = "a gradient around", says = { background_layers = { { discriminator = "conic", center_x = 0.4, center_y = 0.5, angle_degrees = 30, stops = STOPS } } } },
	{ name = "a whole picture", says = { background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "fit" } } } },
	{ name = "a picture that fills", says = { max_width_rem = 6, background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "cover" } } } },
	{ name = "a picture as tiles", says = { background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "tile" } } } },
	{ name = "a picture as large tiles", says = { background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "tile", image_width_rem = 4 } }, corner_radius_rem = 1 } },
	{ name = "two over a color", says = { background_color = BLUE, background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "tile" }, FAINT } } },
	{ name = "a frame", says = { background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "nine_patch", slice_insets_px = { 6, 8, 6, 8 }, border_widths_rem = { 0.375, 0.5, 0.375, 0.5 } } } } },
	{ name = "a frame with repeated sides", says = { background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "tiled_nine_patch", slice_insets_px = { 6, 8, 6, 8 }, border_widths_rem = { 0.375, 0.5, 0.375, 0.5 } } } } },
	{ name = "a frame over a shadow inside", says = { background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "nine_patch", slice_insets_px = { 6, 8, 6, 8 }, border_widths_rem = { 0.375, 0.5, 0.375, 0.5 } } },
		shadows = { { offset_x_rem = 0, offset_y_rem = 0.5, blur_radius_rem = 1, color = SHADE_OF, is_inset = true } } } },
	{ name = "something in front", says = { foreground_layers = { FAINT } } },
	{ name = "something in front within a line", says = { foreground_layers = { DIAGONAL }, border_color = RED, corner_radius_rem = 0.5 } },
	{ name = "a shadow", says = { shadows = { { offset_x_rem = 0.25, offset_y_rem = 0.25, blur_radius_rem = 0.75, color = SHADE_OF } } } },
	{ name = "a hard shadow", says = { shadows = { { offset_x_rem = 0.25, offset_y_rem = 0.25, blur_radius_rem = 0, spread_rem = 0.125, color = SHADE_OF } }, corner_radius_rem = 0.5 } },
	{ name = "a shadow inside", says = { shadows = { { offset_x_rem = 0, offset_y_rem = 0.125, blur_radius_rem = 0.75, color = SHADE_OF, is_inset = true } }, corner_radius_rem = 0.5, border_color = RED } },
	{ name = "two shadows", says = { shadows = { { offset_x_rem = 0, offset_y_rem = 0, blur_radius_rem = 1, color = RED }, { offset_x_rem = 0.25, offset_y_rem = 0.25, blur_radius_rem = 0, color = BLUE } } } },
	{ name = "solid", says = { opacity = 0.4 } }, { name = "turned", says = { rotation_degrees = 12 } }, { name = "scaled down", says = { scale = 0.75 } },
	{ name = "scaled up and turned", says = { scale = 1.25, rotation_degrees = -20 } }, { name = "multiplied", says = { blend_mode = "multiply" } },
	{ name = "blended by difference", says = { blend_mode = "difference" } }, { name = "blended as a color", says = { blend_mode = "color" } },
	{ name = "cut round", says = { clip_shape = { discriminator = "round", corner_radius_rem = 1 } } }, { name = "cut to an ellipse", says = { clip_shape = { discriminator = "ellipse" } } },
	{ name = "cut to points", says = { clip_shape = { discriminator = "points", points = { { 0, 0 }, { 1, 0.25 }, { 0.75, 1 }, { 0.1, 0.8 } } }, shadows = { { offset_x_rem = 0, offset_y_rem = 0, blur_radius_rem = 0.5, color = SHADE_OF } } } },
}
--: is(PAINTS, List(Drawn))
-- For all kinds; what one of them can't have is left out.
local SEVERAL = {
	{ name = "a shadow", says = { corner_radius_rem = 0.5, shadows = { { offset_x_rem = 0.125, offset_y_rem = 0.125, blur_radius_rem = 0.5, color = SHADE_OF } } } },
	{ name = "things behind", says = { background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "tile" }, FAINT }, corner_radius_rem = 0.5, shadows = { { offset_x_rem = 0.125, offset_y_rem = 0.125, blur_radius_rem = 0.5, color = SHADE_OF } } } },
	{ name = "a frame", says = { background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "nine_patch", slice_insets_px = { 6, 8, 6, 8 }, border_widths_rem = { 0.25, 0.25, 0.25, 0.25 } } } } },
	{ name = "something in front", says = { foreground_layers = { FAINT }, border_color = RED } },
	{ name = "a ring", says = { outline_color = RED, corner_radius_rem = 0.5 } },
	{ name = "a ring below something in front", says = { outline_color = RED, foreground_layers = { DIAGONAL } } },
	{ name = "turned and translucent", says = { rotation_degrees = 5, opacity = 0.6, scale = 0.9 } },
	{ name = "cut and blended", says = { clip_shape = { discriminator = "ellipse" }, blend_mode = "multiply", max_width_rem = 8 } },
}
--: is(SEVERAL, List(Drawn))

-- What a letter looks like is another matter in each program, so there are none to be seen.
local function unwritten(sheet)
	--: is(sheet, looks.StyleSheet)
	--: returns(looks.StyleSheet)
	for _, rule in pairs(sheet) do
		rule.text_color = nil
		for _, w in ipairs(rule.conditional_styles or {}) do w.text_color = nil end
	end
	local page = sheet.page
	if page then page.text_color = looks.NONE end
	return sheet
end

local function paint_cases()
	--: returns(List(Case))
	local cases = {}
	--: is(cases, List(Case))
	local function add(drawn, name, kind, other)
		--: is(drawn, Drawn)
		--: is(name, String)
		--: is(kind, String)
		--: is(other, Boolean)
		--: returns()
		local sheet = unwritten(other and plain_others() or plain())
		sheet[name] = looks.merge_rules(sheet[name], drawn.says)
		looks.create_style_sheet(sheet)
		if not pcall(function()
			looks.validate_rule(kind, sheet[name] or {})
			if kind == "table" and not other then looks.validate_rule("main", sheet[name] or {}) end
		end) then return end

		cases[#cases + 1] = { name = drawn.name .. " of " .. name .. (other and " among others" or ""), sizes = { 480 }, high = other and 1500 or 700, painted = true,
			act = (name == "menu" or name == "item") and PRESSED_MENU or name == "ask" and PRESSED_ASK or nil,
			page = function(kept) return (other and others or sample)(sheet, kept) end }
	end
	for _, drawn in ipairs(PAINTS) do
		add(drawn, "frame", "group", false)
		add(drawn, "push", "button", false)
	end
	-- What somebody draws on a plane, as a look says it and as it is if none does.
	local ITS = { border_color = RED, corner_radius_rem = 0.5, background_color = HALF }
	--: is(ITS, looks.StyleRule)
	for name, own in pairs({ ["a look of its own"] = ITS, ["no look"] = false }) do
		local sheet = looks.create_style_sheet({ page = { background_color = color(0xe0e8f0) }, plane = { background_color = color(0xc8d8f8) }, mark = { border_color = RED, background_color = color(0xf0c8a8) }, draft = own or nil })
		cases[#cases + 1] = { name = "an area with " .. name, sizes = { 480 }, high = 500, painted = true, page = function(kept)
			local plane = kept:get_plane_view("map")
			plane:select_area(nothing, { x = 60, y = 50, width = 120, height = 77 })
			-- There is no focus here.
			plane.is_focus_requested = false
			return { title = "Drawing", style_sheet = sheet, header_elements = {}, main_element = { discriminator = "plane", key = "map", accessible_name = "Map", content_width = 400, content_height = 240, picture_name = "cat", plane_view = plane,
				marks = { { key = "one", x = 20, y = 30, width = 120, height = 90 } } } }
		end }
	end
	for _, drawn in ipairs(SEVERAL) do
		for name, kind in pairs({ page = "page", top = "top", words = "text", field = "field", rows = "table", line = "row", first = "cell" }) do add(drawn, name, kind, false) end
		for name, kind in pairs({ seen = "picture", link_to = "link", tick = "check", box = "box", pick = "one_of", beside = "choices", more = "unfold", summary = "summary",
			area = "field", map = "plane", spot = "mark", ask = "dialog", menu = "menu", item = "item", rows = "table", line = "row", first = "cell" }) do add(drawn, name, kind, true) end
	end
	return cases
end

-- What the page and its top say about what is behind them, each not at all, always, or in a window that is wide enough.
local function top_cases()
	--: returns(List(Case))
	local cases, ways, ENOUGH = {}, { "never", "always", "if wide" }, 25
	--: is(cases, List(Case))
	local function say(rule, way, says)
		--: is(rule, looks.StyleRule)
		--: is(way, String)
		--: is(says, looks.StyleRule)
		--: returns(looks.StyleRule)
		if way == "always" then return looks.merge_rules(rule, says) end
		if way == "never" then return rule end
		local new, when, w = looks.merge_rules(rule, nil), {}, looks.get_declarations(says)
		--: is(when, List(looks.ConditionalStyle))
		for i, old in ipairs(rule.conditional_styles or {}) do when[i] = old end
		w.page_width_from_rem = ENOUGH
		when[#when + 1], new.conditional_styles = w, when
		return new
	end
	for _, page in ipairs({ "always", "if wide" }) do
		for _, fill in ipairs(ways) do
			for _, behind in ipairs(ways) do
				cases[#cases + 1] = { name = ("page %s, fill of the top %s, picture of the top %s"):format(page, fill, behind), sizes = { 340, 480 }, high = 700, painted = true,
					page = function(kept)
						local sheet = unwritten(plain())
						sheet.page = say(sheet.page or {}, page, { background_layers = { DIAGONAL } })
						-- With room around what is in it, or nothing of it would be seen.
						sheet.top = say(say({ padding_inline_rem = 3, padding_block_rem = 2 }, fill, { background_color = color(0xe0e0e0) }), behind, { background_layers = { { discriminator = "picture", picture_name = "cat", fit_mode = "fit" } } })
						return sample(sheet, kept)
					end }
			end
		end
	end
	-- Beside it and at its corners the page is seen, and not what sticks out of main.
	local narrow = unwritten(plain())
	narrow.page, narrow.top = { background_color = color(0xffffff), background_layers = { DIAGONAL } }, { max_width_rem = 15, corner_radius_rem = 1.5, background_color = color(0xe0e0e0) }
	narrow.line = looks.merge_rules(narrow.line, { rotation_degrees = 20, scale = 1.25 })
	looks.create_style_sheet(narrow)
	cases[#cases + 1] = { name = "a narrow top with round corners", sizes = { 480 }, high = 700, painted = true, some = 1000, page = function(kept) return sample(narrow, kept) end }
	return cases
end

-- What stands beside a main that fills the page, and below it in a narrow one.
local function side_cases()
	--: returns(List(Case))
	local cases = {}
	--: is(cases, List(Case))
	for _, long in ipairs({ false, true }) do
		for _, main in ipairs({ "plane", "field" }) do
			cases[#cases + 1] = { name = ("%s beside a %s"):format(long and "much" or "little", main), sizes = { 390, 640, 767, 768, 1000 }, high = 600, painted = true, page = function(kept)
				local sheet = unwritten(plain())
				sheet.beside = { background_color = color(0xdbe7ff), border_color = RED, padding_inline_rem = 1, padding_block_rem = 0.5, layout = { discriminator = "down", gap_rem = 0.5 } }
				-- With room beside it, so that the page is seen there.
				sheet.top = { max_width_rem = 30, background_color = HALF, padding_block_rem = 0.5 }
				looks.create_style_sheet(sheet)
				local all = sample(sheet, kept)
				local children = {}
				--: is(children, List(things.PageElement))
				for i = 1, long and 40 or 2 do
					children[i] = { discriminator = "group", key = ("part %d"):format(i), children = { { discriminator = "text", key = "words", text = ("Some words. "):rep(i % 9 + 1) },
						{ discriminator = "button", key = "press", text = ("Press %d"):format(i), press = nothing } } }
				end
				all.sidebar = { discriminator = "group", key = "beside", style_rule = sheet.beside, children = children }
				if main == "plane" then all.main_element = { discriminator = "plane", key = "map", accessible_name = "Map", content_width = 400, content_height = 640, picture_name = "cat", plane_view = kept:get_plane_view("map") }
				else all.main_element = { discriminator = "field", key = "writing", accessible_name = "Writing", text_field = kept:get_text_field("writing", { text = ("Many more words. "):rep(4), is_multiline = true, now_ms = function() return 0 end }) } end
				return all
			end }
		end
	end
	return cases
end

-- Those that are compared by themselves only. Whether half a tile more is one more hangs by a hair, and so does where each of
-- many thin rings goes. Browsers smooth what they enlarge without what of the picture is cut off. Firefox doesn't smooth where one tile meets the next, and lets a turned shadow shine through where two
-- parts of a box over it meet.
local BY_A_HAIR = { ["a frame with repeated sides"] = true, rings = true, ["a picture as large tiles"] = true, ["two shadows"] = true,
	["a picture that fills"] = true }
--: is(BY_A_HAIR, Map(String, Boolean))

local function put_paint(rule, from)
	--: is(rule, looks.StyleRule)
	--: is(from, looks.StyleRule)
	--: returns()
	rule.background_layers, rule.foreground_layers, rule.shadows, rule.background_color, rule.border_color, rule.corner_radius_rem = from.background_layers, from.foreground_layers, from.shadows, from.background_color, from.border_color, from.corner_radius_rem
	rule.opacity, rule.rotation_degrees, rule.scale, rule.blend_mode, rule.clip_shape, rule.max_width_rem = from.opacity, from.rotation_degrees, from.scale, from.blend_mode, from.clip_shape, from.max_width_rem
end

-- A random description whose rules say some of PAINTS as well, always or on a condition.
local function drawn_case(kind, seed)
	--: is(kind, String)
	--: is(seed, Number)
	--: returns(Case)
	local case = random_case(kind, seed)
	local function make(kept)
		--: is(kept, keeping.UiState)
		--: returns(things.Page)
		local page = case.page(kept)
		local sheet, names = page.style_sheet, {}
		--: is(names, List(String))
		for name in pairs(sheet) do names[#names + 1] = name end
		table.sort(names)
		seeded(seed)
		-- Pixels of thin lines are covered in part where they are scaled or stand on a slope, and each program does that in
		-- its own way.
		for _, rule in pairs(sheet) do
			rule.border_color = nil
			for _, w in ipairs(rule.conditional_styles or {}) do w.border_color = nil end
		end
		for _, name in ipairs(names) do
			local rule, one = sheet[name], PAINTS[random(#PAINTS)]
			if one and BY_A_HAIR[one.name] then one = nil end
			if rule and one and maybe(0.4) then
				local before, whens = looks.merge_rules(rule, nil), rule.conditional_styles
				if maybe(0.3) then
					local when, w = {}, looks.get_declarations(one.says)
					--: is(when, List(looks.ConditionalStyle))
					for i, old in ipairs(whens or {}) do when[i] = old end
					if maybe(0.5) then w.state_name = "warm" else w.page_width_from_rem = 30 end
					when[#when + 1], rule.conditional_styles = w, when
				else put_paint(rule, looks.merge_rules(rule, one.says)) end
				rule.border_color = nil
				-- What this kind can't look like stays out.
				if not pcall(function() return pages.create_css(page, cat) end) then
					put_paint(rule, before)
					rule.conditional_styles = whens
				end
			end
		end
		unwritten(sheet)
		return page
	end
	return { name = "drawn with seed " .. seed, act = case.act, sizes = { 640 }, painted = true, some = 6000, page = make }
end

-- Each heavier than the one before, and one that is only so on a condition.
local function weight_cases()
	--: returns(List(Case))
	local cases = {}
	--: is(cases, List(Case))
	local sheet = { page = { font_size_rem = 3, background_color = looks.create_color("white", 0xffffffff) }, thin = { font_weight = 100 }, usual = {}, bold = { font_weight = 700 }, black = { font_weight = 900 },
		sometimes = { font_weight = 200, conditional_styles = { { page_width_below_rem = 30, font_weight = 800 } } } }
	--: is(sheet, looks.StyleSheet)
	looks.create_style_sheet(sheet)
	cases[1] = { name = "weights", sizes = { 390, 640 }, high = 400, painted = true, weighted = true, page = function()
		local children = {}
		--: is(children, List(things.PageElement))
		for i, name in ipairs({ "thin", "usual", "bold", "black", "sometimes" }) do
			local one = { discriminator = "text", key = name, style_rule = sheet[name], text = "IIII" }
			--: is(one, things.TextElement)
			children[i] = one
		end
		return { title = "Weights", style_sheet = sheet, header_elements = {}, main_element = { discriminator = "group", key = "all", children = children } }
	end }
	return cases
end

-- Meters with and without a track, in two sizes, below a text as in the cells of a list (pdog.list_view).
local function meter_cases()
	--: returns(List(Case))
	local sheet = looks.create_style_sheet({ page = { background_color = color(0xffffff), text_color = looks.NONE }, number_with_meter = { layout = { discriminator = "down", gap_rem = 0.0625 }, padding_top_rem = 0.25 },
		low_meter = { element_kind = "meter", font_size_rem = 0.5, text_color = color(0x2a6fdb) }, usual_meter = { element_kind = "meter", text_color = color(0x2a6fdb) } })
	local cases = {} --: is(cases, List(Case))
	for _, is_track_hidden in ipairs({ false, true }) do
		cases[#cases + 1] = { name = is_track_hidden and "meters without a track" or "meters with a track", sizes = { 390 }, high = 400, painted = true, page = function()
			local children = {} --: is(children, List(things.PageElement))
			for i, value in ipairs({ 0, 0.25, 0.7, 1 }) do
				children[i] = { discriminator = "group", key = "number " .. i, style_rule = sheet.number_with_meter, children = { { discriminator = "text", key = "number", text = tostring(value) },
					{ discriminator = "meter", key = "low", style_rule = sheet.low_meter, accessible_name = "Low", value = value, value_text = tostring(value), is_track_hidden = is_track_hidden },
					{ discriminator = "meter", key = "usual", style_rule = sheet.usual_meter, accessible_name = "Usual", value = value, value_text = tostring(value), is_track_hidden = is_track_hidden } } }
			end
			return { title = "Meters", style_sheet = sheet, header_elements = {}, main_element = { discriminator = "group", key = "all", children = children } }
		end }
	end
	return cases
end

local PARTS = 4
local count, first = support.setting("PAGES", 30), support.setting("SEED", 1)
for _, kind in ipairs({ "chromium", "firefox" }) do
	M["what_is_drawn_in_" .. kind] = function()
		local all = paint_cases()
		-- Not all at once, as each keeps a picture until the browser has its own.
		for at = 1, #all, 70 do
			local some = {}
			--: is(some, List(Case))
			for i = at, math.min(#all, at + 69) do some[#some + 1] = all[i] end
			check(kind, some)
		end
	end
	M["meters_in_" .. kind] = function() check(kind, meter_cases()) end
	M["weights_in_" .. kind] = function() check(kind, weight_cases()) end
	M["each_word_in_" .. kind] = function()
		local moved = {}
		--: is(moved, Map(String, Boolean))
		check(kind, word_cases(kind, moved))
		for _, said in ipairs(WORDS) do
			-- One that does nothing would be the same everywhere.
			if not moved[said.word] then error(said.word .. " does nothing", 0) end
		end
	end
	M["each_word_of_others_in_" .. kind] = function() check(kind, other_cases()) end
	M["each_condition_in_" .. kind] = function() check(kind, condition_cases(kind, CONDITIONS)) end
	M["each_condition_of_others_in_" .. kind] = function() check(kind, condition_cases(kind, OTHER_CONDITIONS)) end
	M["a_rule_over_a_kind_in_" .. kind] = function() check(kind, over_cases()) end
	M["the_focus_in_" .. kind] = function() check(kind, focus_cases()) end
	M["beside_main_in_" .. kind] = function() check(kind, side_cases()) end
	M["behind_the_top_in_" .. kind] = function() check(kind, top_cases()) end
	M["an_arrow_over_a_field_in_" .. kind] = function() check(kind, arrow_cases()) end
	M["random_drawn_in_" .. kind] = function()
		local cases = {}
		--: is(cases, List(Case))
		for i = 1, count do cases[i] = drawn_case(kind, first + i - 1) end
		check(kind, cases)
	end
	for part = 1, PARTS do
		M[("random_%d_in_%s"):format(part, kind)] = function()
			local cases = {}
			--: is(cases, List(Case))
			for i = 1, count do cases[i] = random_case(kind, first + (part - 1) * count + i - 1) end
			check(kind, cases)
		end
	end
end

return M
