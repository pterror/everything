-- Compares what draw.display_list draws (lua/pdog_tests/looks/cases.lua) with what Chromium, with and without a GPU (which it computes itself), and Firefox do.
-- One that is no further from the nearest browser than those are from each other is as good as another browser would be.
local support = ...
local bit = require("bit")
local display = require("draw.display_list")
local cpu_painter = require("draw.cpu_painter")
local raster = require("draw.raster")
local layout = require("text.layout")
local band, bor, rshift, lshift = bit.band, bit.bor, bit.rshift, bit.lshift
local CELL, ACROSS = 160, 8
-- Up to 3 come from rounding: colors are kept in 8 bits, and are mixed two or three times.
local ROUNDED = 3

local M = {}

-- get: straight 0xAARRGGBB
local function picture(w, h, get)
	local p = { pixels = support.memory.UInt32s(w * h), width = w, height = h, get = get }
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local c = get(x, y)
			local a = rshift(c, 24)
			local function k(shift) return lshift(math.floor(band(rshift(c, shift), 255) * a / 255 + 0.5), shift) end
			p.pixels:set(y * w + x, bor(lshift(a, 24), k(16), k(8), k(0)))
		end
	end
	return p
end
local function rgb(r, g, b) return 0xff000000 + math.floor(r) * 65536 + math.floor(g) * 256 + math.floor(b) end
local function all_pictures()
	return {
		photo = picture(60, 40, function(x, y)
			local ring = (x - 20) ^ 2 + (y - 18) ^ 2
			if ring < 90 then return rgb(250, 220 - ring, 60) end
			if (x + 2 * y) % 13 < 2 then return rgb(30, 60, 40) end
			return rgb(60 + x * 3, 120 + y * 2, 220 - x * 2 - y)
		end),
		tile = picture(16, 16, function(x, y)
			return (x - 7.5) ^ 2 + (y - 7.5) ^ 2 < 30 and 0xffd03020 or (x + y) % 16 == 0 and 0xff20242b or 0x00000000
		end),
		frame = picture(30, 30, function(x, y)
			local d = math.min(x, y, 29 - x, 29 - y)
			if d >= 10 then return 0xfff4ecd0 end
			if d < 3 then return 0xff5a3010 end
			return (x + y) % 5 < 2 and 0xffc08030 or 0xffa06020
		end),
	}
end

-- The largest difference of a channel, and how many pixels differ by more than 1.
local function differ(a, b, i, scale)
	local most, more = 0, 0
	local cx, cy = ((i - 1) % ACROSS) * CELL * scale, math.floor((i - 1) / ACROSS) * CELL * scale
	for y = cy, cy + CELL * scale - 1 do
		for x = cx, cx + CELL * scale - 1 do
			local p, q, d = a.pixels:get(y * a.stride + x), b.pixels:get(y * b.stride + x), 0
			for s = 0, 16, 8 do d = math.max(d, math.abs(band(rshift(p, s), 255) - band(rshift(q, s), 255))) end
			most = math.max(most, d)
			if d > 1 then more = more + 1 end
		end
	end
	return most, more
end

-- A picture as a BMP, for the browsers: 32 bits with alpha need the longer head (BITMAPV4HEADER).
local function bmp(p)
	local function le(value, count)
		local out = {}
		for i = 1, count do out[i], value = string.char(value % 256), math.floor(value / 256) end
		return table.concat(out)
	end
	local rows = {}
	for y = p.height - 1, 0, -1 do for x = 0, p.width - 1 do rows[#rows + 1] = le(p.get(x, y) % 2 ^ 32, 4) end end
	local head = le(108, 4) .. le(p.width, 4) .. le(p.height, 4) .. le(1, 2) .. le(32, 2) .. le(3, 4) .. le(#rows * 4, 4) .. le(0, 16)
		.. le(0xff0000, 4) .. le(0xff00, 4) .. le(0xff, 4) .. le(0xff000000, 4) .. "BGRs" .. le(0, 48)
	return "BM" .. le(14 + #head + #rows * 4, 4) .. le(0, 4) .. le(14 + #head, 4) .. head .. table.concat(rows)
end

local function compare(scale)
	local chromium, firefox = support.program("CHROMIUM", "chromium"), support.program("FIREFOX", "firefox")
	local pictures, fonts = all_pictures(), support.fonts()
	local font = assert(fonts.load_face(support.BUNDLED))
	local cases = support.load("looks/cases.lua")(pictures, function(text, size) return layout.create_layout(text, { fonts = fonts.create_font_list({ font }), size = size }) end)
	local w, h = CELL * ACROSS, CELL * math.ceil(#cases / ACROSS)
	local directory = support.directory()
	directory.write("font.ttf", support.read(support.BUNDLED))
	for name, p in pairs(pictures) do directory.write(name .. ".bmp", bmp(p)) end
	local out = { "<!doctype html><meta charset=utf-8><title>looks</title><style>@font-face{font-family:T;src:url(font.ttf)}",
		"body{margin:0;background:#fff}",
		".c{position:absolute;width:160px;height:160px;overflow:hidden;isolation:isolate;background:#fff}</style>\n" }
	for i, c in ipairs(cases) do
		out[#out + 1] = ('<div class=c style="left:%dpx;top:%dpx">%s</div><!-- %s -->\n'):format(((i - 1) % ACROSS) * CELL, math.floor((i - 1) / ACROSS) * CELL,
			c.html:gsub("(%a+)%.png", "%1.bmp"), c.name)
	end
	-- Firefox doesn't heed its own setting for the scale when it takes a picture without a window.
	for name, zoom in pairs({ index = 1, zoomed = scale }) do directory.write(name .. ".html", (table.concat(out):gsub("body{", "body{zoom:" .. zoom .. ";"))) end

	local shots, names = {}, { "ours", "chromium", "chromium with a GPU", "firefox" }
	local s = raster.create_surface(support.memory, w * scale, h * scale, support.pixel_row_blender)
	local on = cpu_painter.get_surface_painter(s)
	on:fill(0, 0, w * scale, h * scale, 0xffffffff)
	for i, c in ipairs(cases) do
		local l = display.new()
		c.draw(l)
		local x, y = ((i - 1) % ACROSS) * CELL, math.floor((i - 1) / ACROSS) * CELL
		on:clip(x * scale, y * scale, (x + CELL) * scale, (y + CELL) * scale)
		l:draw_with_painter(on, x, y, scale, support.glyphs())
	end
	shots[1] = s
	local function shot(i, ...)
		local ok, said = support.run(100, "env", "HOME=" .. directory.path, "XDG_RUNTIME_DIR=" .. directory.path, ...)
		assert(ok, said)
		local image = assert(support.png.decode(directory.read(i .. ".png")))
		assert(image.width == w * scale and image.height == h * scale, ("%s: the picture is %d by %d"):format(names[i], image.width, image.height))
		shots[i] = { pixels = image.pixels, stride = image.width }
	end
	local function in_chromium(i, ...)
		local words = { "--headless", "--hide-scrollbars", "--force-color-profile=srgb", "--force-device-scale-factor=" .. scale, "--allow-file-access-from-files",
			"--user-data-dir=" .. directory.path .. "/profile" .. i, ("--window-size=%d,%d"):format(w, h), ("--screenshot=%s/%d.png"):format(directory.path, i) }
		for _, one in ipairs({ ... }) do words[#words + 1] = one end
		words[#words + 1] = "file://" .. directory.path .. "/index.html"
		shot(i, chromium, unpack(words))
	end
	in_chromium(2, "--disable-gpu")
	in_chromium(3, "--use-gl=angle", "--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--enable-gpu-rasterization", "--ignore-gpu-blocklist")
	assert(support.run(5, "mkdir", directory.path .. "/firefox"))
	directory.write("firefox/user.js", 'user_pref("gfx.color_management.mode", 0)')
	shot(4, firefox, "--headless", "--no-remote", "--profile", directory.path .. "/firefox", ("--window-size=%d,%d"):format(w * scale, h * scale), "--screenshot", directory.path .. "/4.png",
		"file://" .. directory.path .. "/zoomed.html")

	local wrong = {}
	for i, c in ipairs(cases) do
		local said, near, far = {}, 255, ROUNDED
		for p = 1, #names do
			for q = p + 1, #names do
				local most, more = differ(shots[p], shots[q], i, scale)
				if p > 1 then far = math.max(far, most) else near = math.min(near, most) end
				said[#said + 1] = ("%s and %s: %d of 255, %d pixels by more than 1"):format(names[p], names[q], most, more)
			end
		end
		if near > far then wrong[#wrong + 1] = c.name .. "\n  " .. table.concat(said, "\n  ") end
	end
	directory.remove()
	assert(#wrong == 0, ("%d of %d are further from the nearest browser than browsers are from each other:\n%s"):format(#wrong, #cases, table.concat(wrong, "\n")))
end

function M.what_is_drawn_is_as_near_as_browsers_are() compare(1) end
function M.also_at_twice_the_size() compare(2) end

return M
