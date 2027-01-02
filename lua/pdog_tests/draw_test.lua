-- Drawing onto a surface (draw.raster) and display lists (draw.display_list).
local bit = require("bit")
local faded = require("ui.window_fade")
local layout = require("text.layout")
local list = require("draw.display_list")
local raster = require("draw.raster")
local support = ...

local eq = support.eq

local BLACK, WHITE = 0xff000000, 0xffffffff

local function surface(w, h)
	local s = raster.create_surface(support.memory, w, h, support.pixel_row_blender)
	raster.fill_rectangle(s, 0, 0, w, h, BLACK)
	return s
end

-- How white pixel (x, y) is, 0 to 1.
local function at(s, x, y) return bit.band(s.pixels:get(y * s.stride + x), 0xff) / 255 end

-- The distance from (px, py) to the segment (x0, y0)-(x1, y1).
local function distance(px, py, x0, y0, x1, y1)
	local dx, dy = x1 - x0, y1 - y0
	local l = dx * dx + dy * dy
	local t = l > 0 and math.max(0, math.min(1, ((px - x0) * dx + (py - y0) * dy) / l)) or 0
	return math.sqrt((px - x0 - t * dx) ^ 2 + (py - y0 - t * dy) ^ 2)
end

local T = {}

-- Within the clip, at any position, with the rounding that lua/pdog_tests/vector_operations_test.lua checks.
function T.a_mask_is_drawn_where_it_and_the_clip_overlap()
	local mask_width, mask_height = 7, 5
	local mask = support.memory.Bytes(mask_width * mask_height)
	for i = 0, mask_width * mask_height - 1 do mask:set(i, i * 7) end
	for _, position in ipairs({ { 2, 3 }, { -3, -2 }, { 16, 9 }, { 0, 0 }, { 30, 0 }, { 0, -9 } }) do
		local s = surface(20, 12)
		raster.set_clip(s, 1, 1, 19, 11)
		-- 0xFFFFFFFF as a signed number, as bit operations return it.
		raster.draw_mask(s, mask, mask_width, mask_height, position[1], position[2], -1)
		for y = 0, 11 do
			for x = 0, 19 do
				local mask_x, mask_y = x - position[1], y - position[2]
				local is_covered = x >= 1 and x < 19 and y >= 1 and y < 11 and mask_x >= 0 and mask_x < mask_width and mask_y >= 0 and mask_y < mask_height
				local level = is_covered and mask:get(mask_y * mask_width + mask_x) or 0
				eq(s.pixels:get(y * s.stride + x), 0xff000000 + level * 0x010101, ("pixel %d,%d with the mask at %d,%d"):format(x, y, position[1], position[2]))
			end
		end
	end
end

function T.a_break_alone_on_a_line_is_as_high_as_an_empty_one()
	local fonts = support.fonts()
	local other = assert(fonts.load_face(support.BUNDLED))
	other.has_glyph_by_code_point[10] = true -- as many fonts do; then the break is in one item with the text before it
	local style = { fonts = fonts.create_font_list({ assert(fonts.load_face(support.test_font("var.ttf"))), other }), size = 16 }
	-- At no width a cluster of two code points leaves its break behind.
	local text = layout.create_layout("か\227\130\153\n", style)
	text:set_width(0)
	local empty = layout.create_layout("", style).lines[1]
	eq(#text.lines, 3)
	assert(text.lines[1].ascent > empty.ascent, "the other font is higher")
	for i = 2, 3 do eq(text.lines[i].ascent, empty.ascent) eq(text.lines[i].height, empty.height) end
end

-- Drawing the content again for each of the parts that they cut each other into would take quadratically longer.
function T.forty_windows_over_one_take_away_from_it_together()
	local w, h, holes = 60, 50, {}
	for i = 1, 40 do holes[i] = { x = i, y = i, width = 10, height = 5, fade_amount = 0.5 } end
	local content, fainter, s = list.new(), faded.new(), surface(w, h)
	content:fill(0, 0, w, h, WHITE)
	fainter:set_faded_areas(holes)
	fainter:apply_to_display_list(content, {}, w, h, 1):draw_on_surface(s, 0, 0, 1, nil)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local left = 1
			for _, one in ipairs(holes) do
				if x >= one.x and x < one.x + one.width and y >= one.y and y < one.y + one.height then left = left * (1 - one.fade_amount) end
			end
			assert(math.abs(at(s, x, y) - left) < 0.01, ("pixel %d,%d: %.3f, expected %.3f"):format(x, y, at(s, x, y), left))
		end
	end
end

function T.a_polyline_covers_what_is_near_it()
	local points = { 5, 5, 40, 12, 38, 30, 8, 33, 8, 33, 20, 3 }
	local s = surface(48, 40)
	raster.draw_polyline(s, points, 5, WHITE)
	for y = 0, 39 do
		for x = 0, 47 do
			local d = math.huge
			for i = 1, #points - 3, 2 do
				d = math.min(d, distance(x + 0.5, y + 0.5, points[i], points[i + 1], points[i + 2], points[i + 3]))
			end
			local want = math.max(0, math.min(1, 3 - d))
			assert(math.abs(at(s, x, y) - want) < 0.02, ("pixel %d,%d: %.3f, expected %.3f"):format(x, y, at(s, x, y), want))
		end
	end
end

function T.a_polyline_without_length_is_a_dot()
	for _, points in ipairs({ { 10, 10, 10, 10 }, { 10, 10 }, { 10, 10, 10, 10, 10, 10 } }) do
		local s = surface(20, 20)
		raster.draw_polyline(s, points, 8, WHITE)
		eq(at(s, 10, 10), 1, "its middle") eq(at(s, 7, 10), 1) eq(at(s, 3, 10), 0) eq(at(s, 10, 17), 0)
	end
end

-- A plot of thousands of segments takes time by what it covers, not by
-- segments times pixels (hundreds of millions of distances here).
function T.a_long_polyline_is_fast()
	local s = surface(1000, 500)
	local points = {}
	for i = 0, 5000 do
		points[#points + 1] = i / 5
		points[#points + 1] = 250 + 240 * math.sin(i / 300)
	end
	local started = support.clock()
	raster.draw_polyline(s, points, 2, WHITE)
	local took = support.clock() - started
	eq(at(s, 0, 250), 1)
	assert(took < 0.5, took .. " s")
end

function T.a_round_rect_blends_each_pixel_once()
	-- Narrower than its corners and border, so no row has pixels that lie wholly inside.
	local s = surface(20, 40)
	raster.draw_rounded_rectangle(s, 5, 5, 10, 30, 5, 0x80ffffff, 3, 0x80ffffff)
	for y = 0, 39 do
		for x = 0, 19 do
			local white = at(s, x, y)
			assert(white <= 0x81 / 255, ("%d,%d is %g"):format(x, y, white))
			assert(math.abs(white - at(s, 19 - x, y)) <= 1 / 255, ("%d,%d isn't symmetrical"):format(x, y))
		end
	end
end

function T.replay_skips_text_outside_the_clip()
	local style = support.style(16)
	local text = layout.create_layout(("word "):rep(40) .. ("\nanother line"):rep(500), style)
	local real, asked = support.glyphs(), 0
	local glyphs = { get_glyph_image = function(...)
		asked = asked + 1
		return real.get_glyph_image(...)
	end }
	local l = list.new()
	l:text(text, 10, 10, WHITE)
	l:text(text, 10, 50000, WHITE)
	local whole = surface(300, 200)
	l:draw_on_surface(whole, 0, 0, 1, glyphs)
	local all_lines = asked
	assert(all_lines < 300, all_lines .. " glyphs for a 300 x 200 surface")
	-- Repainting part gives the same pixels as painting it all.
	asked = 0
	local part = surface(300, 200)
	raster.set_clip(part, 40, 60, 110, 90)
	l:draw_on_surface(part, 0, 0, 1, glyphs)
	assert(asked > 0 and asked < 40, asked .. " glyphs for 70 x 30 pixels")
	for y = 60, 89 do
		for x = 40, 109 do eq(part.pixels:get(y * 300 + x), whole.pixels:get(y * 300 + x), "pixel " .. x .. "," .. y) end
	end
	raster.set_clip(part, 0, 0, 5, 5)
	asked = 0
	l:draw_on_surface(part, 0, 0, 1, glyphs)
	eq(asked, 0, "glyphs for a corner without text")
end

function T.bounds_hold_what_is_drawn()
	local l = list.new()
	eq(l:get_device_bounds(0, 0, 1), nil)
	l:text(layout.create_layout("fjÅ", support.style(30)), 20, 20, WHITE)
	l:stroke({ 70, 60, 90, 60 }, 6, WHITE)
	for _, scale in ipairs({ 1, 1.25, 1.5, 2 }) do
		local s = surface(240, 200)
		l:draw_on_surface(s, 3, 2, scale, support.glyphs())
		local x0, y0, x1, y1 = l:get_device_bounds(3, 2, scale)
		for y = 0, 199 do
			for x = 0, 239 do
				assert(at(s, x, y) == 0 or (x >= x0 and x < x1 and y >= y0 and y < y1), x .. "," .. y .. " at " .. scale)
			end
		end
	end
end

-- In a frame every list is replayed once for each rectangle that changed, mostly to draw nothing.
function T.replaying_leaves_nothing_behind()
	local l, s, glyphs = list.new(), surface(20, 20), support.glyphs()
	l:fill(1, 1, 5, 5, WHITE)
	l:round_rect(8, 8, 9, 9, 3, WHITE, 1, BLACK)
	local function replay(count)
		for _ = 1, count do l:draw_on_surface(s, 1, 1, 1, glyphs) end
	end
	replay(200)
	support.collectgarbage()
	support.collectgarbage("stop")
	local before = support.collectgarbage("count")
	replay(1000)
	local each = support.collectgarbage("count") - before
	support.collectgarbage("restart")
	assert(each < 100, ("%.0f bytes"):format(each * 1.024))
end

return T
