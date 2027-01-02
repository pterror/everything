-- Shapes, paints and groups (draw.shape, draw.paint, draw.shape_coverage, draw.display_list's shape and group), against
-- counting points and against drawing each part by itself. lua/pdog_tests/looks compares them with browsers.
local bit = require("bit")
local layout = require("text.layout")
local list = require("draw.display_list")
local opaque_regions = require("draw.opaque_region")
local raster = require("draw.raster")
local support = ...

local eq = support.eq
local band, rshift = bit.band, bit.rshift

local W, H = 60, 50
local BLACK, WHITE, NOTHING = 0xff000000, 0xffffffff, 0

local function surface(color)
	local s = raster.create_surface(support.memory, W, H, support.pixel_row_blender)
	s.pixels:fill(0, W * H, color)
	return s
end

local function drawn(fn, color, scale)
	local s, l = surface(color or BLACK), list.new()
	fn(l)
	l:draw_on_surface(s, 0, 0, scale or 1, support.glyphs())
	return s, l
end

local function channel(s, x, y, shift) return band(rshift(s.pixels:get(y * W + x), shift), 255) end

-- That s is nowhere further than off from want(x, y), 0 to 1, in white on black.
local function near(s, want, off)
	for y = 0, H - 1 do
		for x = 0, W - 1 do
			local is, should = channel(s, x, y, 0) / 255, want(x, y)
			assert(math.abs(is - should) <= off, ("pixel %d,%d: %.3f, expected %.3f"):format(x, y, is, should))
		end
	end
end

-- How much of a pixel lies where inside(x, y) is true, by n x n points in it.
local function counted(inside, n)
	return function(x, y)
		local hits = 0
		for i = 0, n - 1 do
			for j = 0, n - 1 do
				if inside(x + (i + 0.5) / n, y + (j + 0.5) / n) then hits = hits + 1 end
			end
		end
		return hits / (n * n)
	end
end

-- Whether a point lies in a box with corners of radius rx, ry.
local function in_box(x0, y0, x1, y1, rx, ry)
	return function(x, y)
		if x < x0 or x > x1 or y < y0 or y > y1 then return false end
		local dx, dy = math.max(x0 + rx - x, x - x1 + rx, 0) / rx, math.max(y0 + ry - y, y - y1 + ry, 0) / ry
		return dx * dx + dy * dy <= 1
	end
end

local T = {}

function T.a_box_covers_what_lies_in_it()
	local s = drawn(function(l) l:shape({ x = 5, y = 7, width = 40, height = 33, corners = { 15, 9, 15, 9, 15, 9, 15, 9 } }, WHITE) end)
	near(s, counted(in_box(5, 7, 45, 40, 15, 9), 16), 0.02)
end

function T.a_border_is_the_box_without_a_smaller_one()
	local s = drawn(function(l) l:shape({ x = 5, y = 7, width = 40, height = 33, corner_radius = 12, border = 5 }, WHITE) end)
	local outer, inner = in_box(5, 7, 45, 40, 12, 12), in_box(10, 12, 40, 35, 7, 7)
	near(s, counted(function(x, y) return outer(x, y) and not inner(x, y) end, 16), 0.02)
end

function T.a_turned_box()
	local angle = 0.4
	local s = drawn(function(l)
		local box = list.new()
		box:shape({ x = 10, y = 12, width = 36, height = 24, corner_radius = 8 }, WHITE)
		l:group(box, { transform = list.create_rotation_scale_affine(28, 24, angle, 1.1, 0.9) })
	end)
	local inside, c, sn = in_box(10, 12, 46, 36, 8, 8), math.cos(angle), math.sin(angle)
	near(s, counted(function(x, y)
		local dx, dy = x - 28, y - 24
		return inside(28 + (c * dx + sn * dy) / 1.1, 24 + (c * dy - sn * dx) / 0.9)
	end, 16), 0.02)
end

function T.a_path_with_a_hole()
	local s = drawn(function(l)
		l:shape({ path = { { { 5, 5, 1 }, { 50, 10, 1 }, { 20, 45, 1 } }, { { 20, 15, 1 }, { 22, 30, 1 }, { 32, 16, 1 } } } }, WHITE)
	end)
	local function in_triangle(ax, ay, bx, by, cx, cy)
		local function side(px, py, qx, qy, x, y) return (qx - px) * (y - py) - (qy - py) * (x - px) end
		return function(x, y)
			local a, b, c = side(ax, ay, bx, by, x, y), side(bx, by, cx, cy, x, y), side(cx, cy, ax, ay, x, y)
			return a >= 0 and b >= 0 and c >= 0 or a <= 0 and b <= 0 and c <= 0
		end
	end
	local outer, inner = in_triangle(5, 5, 50, 10, 20, 45), in_triangle(20, 15, 22, 30, 32, 16)
	near(s, counted(function(x, y) return outer(x, y) and not inner(x, y) end, 16), 0.03)
end

-- Backgrounds 3, 6.1.2: "each pixel being within 5% of its expected value", which is the
-- Gaussian of half the blur. This one is meant to be exact, so it's held to 1 %.
function T.a_blur_is_a_gaussian()
	local blur = 9
	local s = drawn(function(l) l:shape({ x = 12, y = 14, width = 34, height = 22, corner_radius = 10, blur = blur }, WHITE) end)
	local inside, sigma, reach = in_box(12, 14, 46, 36, 10, 10), blur / 2, 14
	-- The box in points of a quarter of a pixel, summed along one direction and then the other.
	local N, weights, total = 4, {}, 0
	for i = -reach * N, reach * N do
		weights[i] = math.exp(-(i / N) ^ 2 / (2 * sigma * sigma))
		total = total + weights[i]
	end
	local across = {}
	for j = -reach * N, (H + reach) * N do
		local row = {}
		for x = 0, W - 1 do
			local sum = 0
			for i = -reach * N, reach * N do
				if inside(x + 0.5 + i / N, (j + 0.5) / N) then sum = sum + weights[i] end
			end
			row[x] = sum / total
		end
		across[j] = row
	end
	near(s, function(x, y)
		local sum, of = 0, 0
		for i = -reach * N, reach * N - 1 do
			local w = math.exp(-((i + 0.5) / N) ^ 2 / (2 * sigma * sigma))
			sum, of = sum + w * across[(y * N + N / 2) + i][x], of + w
		end
		return sum / of
	end, 0.01)
end

function T.a_gradient_mixes_premultiplied()
	local s = drawn(function(l)
		l:shape({ x = 0, y = 0, width = W, height = H }, { discriminator = "linear", x0 = 0, y0 = 0, x1 = W, y1 = 0, color_stops = { { 0, 0xffff0000 }, { 1, 0x000000ff } } })
	end, NOTHING)
	for x = 0, W - 1 do
		local opacity = 255 * (1 - (x + 0.5) / W)
		assert(math.abs(channel(s, x, 9, 24) - opacity) <= 1)
		assert(math.abs(channel(s, x, 9, 16) - opacity) <= 1, "red goes as it lets through")
		eq(channel(s, x, 9, 0), 0, "and blue never comes")
	end
end

local function picture(w, h, get)
	local px = support.memory.UInt32s(w * h)
	for y = 0, h - 1 do for x = 0, w - 1 do px:set(y * w + x, get(x, y)) end end
	return { pixels = px, width = w, height = h }
end

function T.a_picture_as_large_as_it_is_stays_as_it_is()
	local image = picture(9, 7, function(x, y) return 0xff000000 + x * 65536 * 20 + y * 30 end)
	for scale = 1, 2 do
		local s = drawn(function(l)
			l:shape({ x = 4, y = 6, width = 9 / scale, height = 7 / scale }, { discriminator = "image", image = image, x = 4, y = 6, width = 9 / scale, height = 7 / scale })
		end, BLACK, scale)
		for y = 0, 6 do
			for x = 0, 8 do eq(bit.tobit(s.pixels:get((y + 6 * scale) * W + x + 4 * scale)), bit.tobit(image.pixels:get(y * 9 + x))) end
		end
	end
end

function T.a_picture_made_smaller_is_its_mean()
	local image = picture(80, 60, function(x, y) return (x + y) % 2 == 0 and WHITE or BLACK end)
	local s = drawn(function(l) l:shape({ x = 0, y = 0, width = 20, height = 15 }, { discriminator = "image", image = image, x = 0, y = 0, width = 20, height = 15 }) end)
	for y = 0, 14 do for x = 0, 19 do assert(math.abs(channel(s, x, y, 0) - 127.5) < 1) end end
end

function T.a_frame_keeps_its_corners()
	-- Edges of 2 pixels, the middle another color.
	local image = picture(8, 8, function(x, y)
		return (x < 2 or x > 5) and (y < 2 or y > 5) and 0xffff0000 or (x < 2 or x > 5 or y < 2 or y > 5) and 0xff00ff00 or 0xff0000ff
	end)
	local s = drawn(function(l)
		l:shape({ x = 0, y = 0, width = 50, height = 40 }, { discriminator = "image", image = image, x = 0, y = 0, width = 50, height = 40, nine_slice_insets = { 2, 2, 2, 2 },
			nine_slice_border_widths = { 6, 6, 6, 6 } })
	end)
	local function color(x, y) return bit.tohex(s.pixels:get(y * W + x)) end
	eq(color(5, 5), "ffff0000") eq(color(44, 34), "ffff0000") eq(color(6, 5), "ff00ff00") eq(color(25, 39), "ff00ff00")
	eq(color(6, 6), "ff0000ff") eq(color(43, 33), "ff0000ff")
end

local function overlapping(l)
	l:shape({ x = 5, y = 5, width = 30, height = 30, corner_radius = 6 }, 0xffff0000)
	l:shape({ x = 20, y = 15, width = 30, height = 30, corner_radius = 6 }, 0x8000ff00)
end

local function group(as, content)
	return function(l)
		local inner = list.new();
		(content or overlapping)(inner)
		l:group(inner, as)
	end
end

-- The largest difference between two surfaces' channels.
local function apart(a, b)
	local most = 0
	for i = 0, W * H - 1 do
		local p, q = a.pixels:get(i), b.pixels:get(i)
		for shift = 0, 24, 8 do most = math.max(most, math.abs(band(rshift(p, shift), 255) - band(rshift(q, shift), 255))) end
	end
	return most
end

function T.a_group_is_let_through_as_a_whole()
	-- By way of a surface of its own, which blending inside makes it take, and without.
	local cut = { x = 8, y = 8, width = 35, height = 30, corner_radius = 9 }
	local as = { opacity = 0.6, clip_shape = cut }
	local direct = drawn(group(as), 0xff406080)
	local layered = drawn(group(as, function(l)
		overlapping(l)
		l:group(list.new(), {})
		local none = list.new()
		none:shape({ x = 58, y = 48, width = 1, height = 1 }, WHITE)
		l:group(none, { blend_mode = "multiply" })
	end), 0xff406080)
	assert(apart(direct, layered) <= 2)
	eq(bit.tohex(direct.pixels:get(2 * W + 2)), "ff406080")
	assert(math.abs(channel(direct, 10, 20, 16) - (0.6 * 255 + 0.4 * 0x40)) <= 1)
end

function T.what_lets_through_can_be_put_on_something_later()
	-- Drawn onto nothing and that onto a color: as drawn onto the color.
	local function scene(l)
		l:shape({ x = 4, y = 6, width = 40, height = 30, corner_radius = 10, blur = 8 }, 0x80000000)
		overlapping(l)
		l:round_rect(12, 12, 30, 20, 5, 0x60ffffff, 2, 0xff102030)
		l:stroke({ 3, 3, 50, 40 }, 3, 0xa0c0a020)
	end
	local alone, onto = drawn(scene, NOTHING), drawn(scene, 0xff80a0c0)
	local under = surface(0xff80a0c0)
	raster.draw_image(under, alone.pixels, W, H, 0, 0)
	assert(apart(onto, under) <= 3)
end

function T.multiplying()
	local s = drawn(group({ blend_mode = "multiply" }, function(l) l:fill(0, 0, 30, 50, 0xff804020) end), 0xffff8040)
	eq(bit.tohex(s.pixels:get(0)), "ff802008") eq(bit.tohex(s.pixels:get(40)), "ffff8040")
	local worked, why = pcall(function() group({ blend_mode = "melt" })(list.new()) end)
	assert(not worked and (why:find("melt")))
end

-- One of each, some within others.
local function everything(image, text)
	return function(l)
		local card = list.new()
		card:shape({ x = 8, y = 10, width = 30, height = 24, corner_radius = 6, blur = 9, hole = { x = 8, y = 8, width = 30, height = 24, corner_radius = 6 } }, 0x80000000)
		card:shape({ x = 8, y = 8, width = 30, height = 24, corners = { 6, 4, 9, 6, 0, 0, 12, 12 } },
			{ discriminator = "radial", x = 20, y = 15, radius_x = 12, radius_y = 9, color_stops = { { 0, WHITE }, { 1, 0x80ff8000 } }, is_repeating = true })
		card:text(text, 9, 9, 0xff203040, { color = 0xffffffff, recolored_rects = { { x = 6, y = 0, width = 9, height = 20 } } })
		card:stroke({ 9, 9, 30, 30, 12, 28 }, 2, 0x90ff00ff)
		card:round_rect(20, 20, 15, 9, 4, 0x80ffffff, 1, 0xff000000)
		l:shape({ x = 0, y = 0, width = 60, height = 50 }, { discriminator = "conic", x = 30, y = 20, angle = 1, color_stops = { { 0, 0xff80c0ff }, { 1, 0xffffe0a0 } } })
		l:shape({ x = 2, y = 3, width = 50, height = 20 }, { discriminator = "image", image = image, x = 5, y = 4, width = 11, height = 13, is_tiled = true })
		l:group(card, { opacity = 0.7, clip_shape = { x = 5, y = 5, width = 32, height = 40, corner_radius = 10 } })
		l:group(card, { transform = list.create_rotation_scale_affine(23, 20, 0.5, 1.2, 1), blend_mode = "overlay" })
		l:group(card, { transform = { a = 0.8, b = 0, c = 0, d = 0.8, e = 20.3, f = 15.6 }, clip_shape = { path = { { { 5, 5, 1 }, { 50, 10, 1 }, { 20, 45, 1 } } } } })
	end
end

function T.a_part_drawn_anew_is_the_same_as_all_of_it()
	local fonts = support.fonts()
	local text = layout.create_layout("Ag fi", { fonts = fonts.create_font_list({ assert(fonts.load_face(support.BUNDLED)) }), size = 13 })
	local image = picture(9, 7, function(x, y) return x == y and 0 or 0xff000000 + x * 65536 * 20 + y * 30 end)
	local l, glyphs = list.new(), support.glyphs()
	everything(image, text)(l)
	for _, scale in ipairs({ 0.7, 1, 1.25 }) do
		local whole, parts = surface(0xff808080), surface(0xff808080)
		l:draw_on_surface(whole, 0.4, 0, scale, glyphs)
		for y = 0, H - 1, 17 do
			for x = 0, W - 1, 13 do
				raster.set_clip(parts, x, y, x + 13, y + 17)
				l:draw_on_surface(parts, 0.4, 0, scale, glyphs)
			end
		end
		eq(apart(whole, parts), 0)
	end
end

function T.the_bounds_hold_all_of_it()
	local shadow = group({ transform = list.create_rotation_scale_affine(30, 25, 0.7, 1, 1) }, function(l)
		l:shape({ x = 25, y = 22, width = 10, height = 6, blur = 6 }, WHITE)
	end)
	local s, l = drawn(shadow, NOTHING)
	local x0, y0, x1, y1 = l:get_device_bounds(0, 0, 1)
	assert(x0 > 0 and y0 > 0 and x1 < W and y1 < H, "no more than it needs")
	for y = 0, H - 1 do
		for x = 0, W - 1 do
			if x < x0 or x >= x1 or y < y0 or y >= y1 then eq(s.pixels:get(y * W + x), 0) end
		end
	end
end

function T.input_rectangles_tell_everywhere_from_nowhere()
	local function find(s) return opaque_regions.find_input_rectangles({ pixels = s.pixels, width = W, height = H, stride = W, memory = support.memory }, 1, 100) end
	eq(find(surface(BLACK)), nil)
	eq(#find(surface(NOTHING)), 0)
	local s = surface(NOTHING)
	for y = 10, 39 do for x = 20, 39 do s.pixels:set(y * W + x, BLACK) end end
	local rectangles = find(s)
	eq(#rectangles, 1)
	eq(("%d %d %d %d"):format(rectangles[1].x, rectangles[1].y, rectangles[1].width, rectangles[1].height), "20 10 20 30")
end

return T
