-- Pictures by image.image_reader, as a program sees them. FFmpeg runs in locked processes.
--
-- The files in data/tests/picture/ were made with ImageMagick and avifenc from nothing that is somebody's. four.jpg, alpha.* and p3.avif have 48x32
-- pixels: red 200 30 40 at the upper left, green 30 180 60 at the upper right, blue 40 60 210 at the lower left, and light gray
-- 240 240 230. In alpha.*, green is half transparent (128 of 255) and blue wholly. p3.avif says that these numbers mean the colors of
-- Display P3. anim.*: 20x10, red, green and blue, for 0.2, 0.5 and 1 second. grid.avif is made of four tiles. bits.bmp: 9x7, one bit
-- for a pixel, all white but 3, 2.
local colors = require("image.colors")
local cropped_reader = require("image.cropped_reader")
local pictures = require("image.image_reader")
local support = ...
local eq, memory, c = support.eq, support.memory, support.libc

local locked_process_harness = require("pdog_tests.locked_process_test_harness")(support)
local sockets, signal, started, wait = locked_process_harness.socket_event_loop, locked_process_harness.signal_process, locked_process_harness.started_processes, locked_process_harness.wait_for_answer
local wait_until = locked_process_harness.wait_until
local fail, idle = locked_process_harness.raise_error, locked_process_harness.idle_socket
local function read_file(path) return (support.files.read_file(path)) end
local its = pictures.create_image_reader({ files = support.files, memory = memory, root = support.root, event_loop = sockets, now_ms = support.now_ms, start_process = locked_process_harness.start_process })

local function path_of(name) return support.root .. "/data/tests/picture/" .. name end
local function open(from) return assert(wait(function(done) its.open_image(type(from) == "string" and { path = path_of(from) } or from, done) end)) end
local function read(picture, options) return assert(wait(function(done) picture:read(options or {}, done) end)) end

-- Alpha, red, green and blue of a pixel.
local function at(image, x, y)
	local v = image.pixels:get(y * image.width + x)
	return { math.floor(v / 2 ^ 24), math.floor(v / 65536) % 256, math.floor(v / 256) % 256, v % 256 }
end
local function is_near(got, wanted, most, what)
	for i = 1, 4 do
		if math.abs(got[i] - wanted[i]) > most then error(("%s: %s, not %s"):format(what, table.concat(got, " "), table.concat(wanted, " ")), 2) end
	end
end
local COLORS = { R = { 255, 200, 30, 40 }, G = { 255, 30, 180, 60 }, B = { 255, 40, 60, 210 }, W = { 255, 240, 240, 230 } }
-- The four colors in the middle of the quarters, as in "RGBW": upper left, upper right, lower left, lower right.
local function has(image, wanted, what)
	local w, h = image.width, image.height
	for i, place in ipairs({ { 1, 1 }, { 3, 1 }, { 1, 3 }, { 3, 3 } }) do
		local x, y = math.floor(w * place[1] / 4), math.floor(h * place[2] / 4)
		is_near(at(image, x, y), COLORS[wanted:sub(i, i)], 3, what .. ", color " .. i)
	end
end

local function big(n, count)
	local out = {}
	for i = count, 1, -1 do out[i], n = string.char(n % 256), math.floor(n / 256) end
	return table.concat(out)
end
-- four.jpg with another segment behind its first two bytes.
local function with_segment(marker, bytes)
	local jpeg = assert(read_file(path_of("four.jpg")))
	return { bytes = jpeg:sub(1, 2) .. "\255" .. marker .. big(#bytes + 2, 2) .. bytes .. jpeg:sub(3) }
end
local function turned(way)
	return with_segment("\225", "Exif\0\0MM\0\42" .. big(8, 4) .. big(1, 2) .. big(0x112, 2) .. big(3, 2) .. big(1, 4) .. big(way, 2) .. "\0\0" .. big(0, 4))
end

-- An ICC profile for RGB. curve: a tag's bytes; the colors as X, Y and Z of red, green and blue.
local SRGB = { { 0.43607, 0.22249, 0.01392 }, { 0.38515, 0.71687, 0.09708 }, { 0.14307, 0.06061, 0.71410 } }
local function profile(curve, wanted)
	local tags, data = {}, {}
	local offset = 132 + 6 * 12
	for i, name in ipairs({ "r", "g", "b" }) do
		local xyz = "XYZ \0\0\0\0"
		for k = 1, 3 do xyz = xyz .. big(math.floor(wanted[i][k] * 65536 + 0.5), 4) end
		for _, one in ipairs({ { "XYZ", xyz }, { "TRC", curve } }) do
			tags[#tags + 1] = name .. one[1] .. big(offset, 4) .. big(#one[2], 4)
			data[#data + 1] = one[2]
			offset = offset + #one[2]
		end
	end
	return ("\0"):rep(16) .. "RGB XYZ " .. ("\0"):rep(12) .. "acsp" .. ("\0"):rep(88) .. big(6, 4) .. table.concat(tags) .. table.concat(data)
end
local function with_profile(bytes) return with_segment("\226", "ICC_PROFILE\0\1\1" .. bytes) end
local LINEAR = "curv\0\0\0\0" .. big(0, 4)

-- A box of ISO/IEC 14496-12. version: with that and flags of 0.
local function box(kind, content, version)
	return big(#content + (version and 12 or 8), 4) .. kind .. (version and string.char(version, 0, 0, 0) or "") .. content
end
-- Files as phones make them: of several pictures, all of them the one in alpha.avif, or its alpha. Each item:
--   { kind = "av01", "alpha", "broken", "grid" or "iovl", has = names of properties in their order, of = items, about = its data,
--     is_alpha_of = item }
-- The first item is the picture of the file. more: other properties by name.
local function made_of(items, more)
	local source = assert(read_file(path_of("alpha.avif")))
	local first = assert(source:find("av1C", 1, true))
	local second = assert(source:find("av1C", first + 4, true))
	local properties = { size = box("ispe", big(48, 4) .. big(32, 4), 0), color = source:sub(first - 4, first + 7), gray = source:sub(second - 4, second + 7),
		alpha = box("auxC", "urn:mpeg:mpegB:cicp:systems:auxiliary:alpha\0", 0), one = box("pixi", "\1\8", 0), three = box("pixi", "\3\8\8\8", 0) }
	for name, bytes in pairs(more or {}) do properties[name] = bytes end
	local numbers, all = {}, {}
	for name, bytes in pairs(properties) do
		all[#all + 1] = bytes
		numbers[name] = #all
	end
	local infos, references, associations, idat, data, places = {}, {}, {}, "", "", {}
	for id, item in ipairs(items) do
		local bytes = item.kind == "alpha" and source:sub(431, 456) or item.kind == "broken" and ("\0"):rep(76) or source:sub(457, 532)
		local is_derived = item.about ~= nil
		if is_derived then
			places[id] = { 1, #idat, #item.about }
			idat = idat .. item.about
			references[#references + 1] = box("dimg", big(id, 2) .. big(#item.of, 2) .. table.concat((function()
				local list = {}
				for i, one in ipairs(item.of) do list[i] = big(one, 2) end
				return list
			end)()))
		else
			places[id] = { 0, #data, #bytes }
			data = data .. bytes
		end
		if item.is_alpha_of then references[#references + 1] = box("auxl", big(id, 2) .. big(1, 2) .. big(item.is_alpha_of, 2)) end
		infos[id] = box("infe", big(id, 2) .. big(0, 2) .. (is_derived and item.kind or "av01") .. "\0", 2)
		local list = {}
		for i, name in ipairs(item.has) do list[i] = string.char(numbers[name]) end
		associations[id] = big(id, 2) .. string.char(#list) .. table.concat(list)
	end
	local head = box("ftyp", "avif\0\0\0\0avifmif1miaf")
	local function meta(from)
		local iloc = {}
		for id, place in ipairs(places) do
			iloc[id] = big(id, 2) .. big(place[1], 2) .. big(0, 2) .. big(1, 2) .. big(place[1] == 1 and place[2] or from + place[2], 4) .. big(place[3], 4)
		end
		return box("meta", box("hdlr", big(0, 4) .. "pict" .. ("\0"):rep(13), 0) .. box("pitm", big(1, 2), 0)
			.. box("iloc", "\68\0" .. big(#iloc, 2) .. table.concat(iloc), 1) .. box("iinf", big(#infos, 2) .. table.concat(infos), 0)
			.. box("iref", table.concat(references), 0) .. box("idat", idat)
			.. box("iprp", box("ipco", table.concat(all)) .. box("ipma", big(#associations, 4) .. table.concat(associations), 0)), 0)
	end
	return head .. meta(#head + #meta(0) + 8) .. box("mdat", data)
end
local function grid(columns, lines, w, h) return string.char(0, 0, lines - 1, columns - 1) .. big(w, 2) .. big(h, 2) end
local TILE = { kind = "av01", has = { "size", "color", "three" } }
-- By how many quarters against the clock, and across which axis. clap: size, and how far its middle is from that of the picture (half pixels).
local function irot(quarters) return box("irot", string.char(quarters)) end
local function imir(axis) return box("imir", string.char(axis)) end
local function clap(w, h, x, y)
	return box("clap", big(w, 4) .. big(1, 4) .. big(h, 4) .. big(1, 4) .. big(x % 2 ^ 32, 4) .. big(2, 4) .. big(y % 2 ^ 32, 4) .. big(2, 4))
end

local T = {}

function T.a_picture_made_of_tiles()
	local all = read(open("grid.avif"))
	eq(all.width, 256)
	eq(all.height, 256)
	-- Two beside each other, and four pixels less at the right and two at the bottom than they have together.
	local picture = open({ bytes = made_of({ { kind = "grid", about = grid(2, 1, 92, 30), of = { 2, 3 }, has = { "whole", "three" } }, TILE, TILE },
		{ whole = box("ispe", big(92, 4) .. big(30, 4), 0) }) })
	eq(picture.width, 92)
	eq(picture.height, 30)
	eq(picture.display_warning, nil)
	eq(picture.has_alpha, false)
	local image = read(picture)
	for i, x in ipairs({ 12, 36, 60, 84 }) do
		is_near(at(image, x, 8), COLORS[i % 2 == 1 and "R" or "G"], 3, "above, " .. x)
		is_near(at(image, x, 24), COLORS[i % 2 == 1 and "B" or "W"], 3, "below, " .. x)
	end
	-- Across the seam.
	local some = read(picture, { crop_rectangle = { x = 40, y = 3, width = 17, height = 5 } })
	for y = 0, 4 do
		for x = 0, 16 do is_near(at(some, x, y), at(image, x + 40, y + 3), 0, "a part at " .. x .. " " .. y) end
	end
	picture:close()
end

function T.a_cropped_image_is_read_with_all_options()
	local picture = open("four.jpg")
	local cropped = cropped_reader.create_cropped_source(picture, { x = 24, y = 0, width = 24, height = 16 })
	local image = read(cropped, { should_read_16_bit_channels = true })
	local channels = assert(image.rgba16_pixels, "it has no pixels with 16 bits per channel")
	-- The upper right quarter is green.
	local offset = (8 * 24 + 12) * 4
	for i = 0, 3 do
		local value = math.floor(channels:get(offset + i) / 257 + 0.5)
		assert(math.abs(value - ({ 30, 180, 60, 255 })[i + 1]) <= 3, "channel " .. i .. " is " .. value)
	end
	picture:close()
end

function T.pictures_that_lie_on_each_other()
	-- 60x40, blue green (0 128 128) where nothing is. The same picture is there twice, the first time 10 to the left and 5 above.
	local about = "\0\0" .. "\0\0\128\128\128\128\255\255" .. big(60, 2) .. big(40, 2) .. big(2 ^ 16 - 10, 2) .. big(2 ^ 16 - 5, 2) .. big(30, 2) .. big(20, 2)
	local image = read(open({ bytes = made_of({ { kind = "iovl", about = about, of = { 2, 3 }, has = { "whole", "three" } }, TILE, TILE },
		{ whole = box("ispe", big(60, 4) .. big(40, 4), 0) }) }))
	is_near(at(image, 5, 5), COLORS.R, 3, "the first")
	is_near(at(image, 25, 5), COLORS.G, 3, "the first, right")
	is_near(at(image, 5, 20), COLORS.B, 3, "the first, below")
	is_near(at(image, 34, 23), COLORS.R, 3, "the second is above it")
	is_near(at(image, 57, 28), COLORS.G, 3, "the second, right")
	is_near(at(image, 50, 5), { 255, 0, 128, 128 }, 3, "nothing")
	is_near(at(image, 10, 35), { 255, 0, 128, 128 }, 3, "nothing below")
end

function T.tiles_that_are_cut_turned_and_mirrored()
	-- Of 96x32, 40x20 are shown, whose middle is 24 to the left and 2 below: from 4 to 44 and from 8 to 28.
	local more = { whole = box("ispe", big(96, 4) .. big(32, 4), 0), cut = clap(40, 20, -48, 4), left = irot(1), across = imir(1), down = imir(0) }
	local function shown(...)
		local has_ = { "whole", "three" }
		for i = 1, select("#", ...) do has_[i + 2] = (select(i, ...)) end
		return open({ bytes = made_of({ { kind = "grid", about = grid(2, 1, 96, 32), of = { 2, 3 }, has = has_ }, TILE, TILE }, more) })
	end
	local function is_shown(wanted, w, h, ...)
		local picture = shown(...)
		local what = table.concat({ ... }, " ")
		eq(picture.width, w)
		eq(picture.height, h)
		local image = read(picture)
		eq(image.width, w)
		-- In the corners, as the colors don't meet in the middle.
		for i, place in ipairs({ { 2, 2 }, { w - 3, 2 }, { 2, h - 3 }, { w - 3, h - 3 } }) do
			is_near(at(image, place[1], place[2]), COLORS[wanted:sub(i, i)], 4, what .. ", corner " .. i)
		end
		picture:close()
	end
	is_shown("RGBW", 40, 20, "cut")
	is_shown("GWRB", 20, 40, "cut", "left")
	-- One after the other: the order matters.
	is_shown("WGBR", 20, 40, "cut", "left", "across")
	is_shown("RBGW", 20, 40, "cut", "across", "left")
	is_shown("RBGW", 20, 40, "cut", "left", "down")
	is_shown("BWRG", 40, 20, "cut", "down")
	-- A single picture, too: 20x10 around the middle of 48x32.
	local picture = open({ bytes = made_of({ { kind = "av01", has = { "size", "color", "three", "cut" } } }, { cut = clap(20, 10, 0, 0) }) })
	eq(picture.width, 20)
	eq(picture.height, 10)
	has(read(picture), "RGBW", "a single one")
end

function T.tiles_with_an_alpha_of_tiles()
	local whole = box("ispe", big(96, 4) .. big(32, 4), 0)
	local ALPHA = { kind = "alpha", has = { "size", "gray", "one" } }
	local picture = open({ bytes = made_of({ { kind = "grid", about = grid(2, 1, 96, 32), of = { 3, 4 }, has = { "whole", "three" } },
		{ kind = "grid", about = grid(2, 1, 96, 32), of = { 5, 6 }, has = { "whole", "one", "alpha" }, is_alpha_of = 1 }, TILE, TILE, ALPHA, ALPHA },
		{ whole = whole }) })
	eq(picture.has_alpha, true)
	local image = read(picture)
	for _, x in ipairs({ 0, 48 }) do
		is_near(at(image, x + 12, 8), COLORS.R, 3, "red")
		is_near(at(image, x + 36, 8), { 128, 15, 90, 30 }, 3, "green, half")
		is_near(at(image, x + 12, 24), { 0, 0, 0, 0 }, 3, "blue, not at all")
	end
end

function T.a_broken_tile_leaves_the_others()
	local whole = box("ispe", big(96, 4) .. big(32, 4), 0)
	local picture = open({ bytes = made_of({ { kind = "grid", about = grid(2, 1, 96, 32), of = { 2, 3 }, has = { "whole", "three" } }, TILE,
		{ kind = "broken", has = TILE.has } }, { whole = whole }) })
	eq(picture.display_warning, "a part of it may be damaged")
	local image = read(picture)
	is_near(at(image, 12, 8), COLORS.R, 3, "what is there")
	is_near(at(image, 60, 8), { 255, 0, 0, 0 }, 3, "what isn't")
	local none, why = wait(function(done)
		its.open_image({ bytes = made_of({ { kind = "grid", about = grid(1, 1, 48, 32), of = { 2 }, has = { "size", "three" } }, { kind = "broken", has = TILE.has } }) }, done)
	end)
	eq(none, nil)
	assert(why:find("a tile can't be decoded", 1, true), why)
end

function T.what_a_file_says_of_a_picture()
	local heif = support.library("image.heif_properties")
	local function about(bytes, id)
		local properties_of = heif.create_property_finder(function(from, count) return bytes:sub(from + 1, from + count) end)
		return properties_of and properties_of(id or 1)
	end
	local function of(...)
		local more, names = {}, {}
		for i = 1, select("#", ...) do
			names[i] = "own" .. i
			more[names[i]] = (select(i, ...))
		end
		return made_of({ { kind = "av01", has = names } }, more)
	end
	local size = box("ispe", big(48, 4) .. big(32, 4), 0)
	local one = about(of(size, box("colr", "nclx" .. big(9, 2) .. big(16, 2) .. big(5, 2) .. "\128")))
	eq(one.heif_colors.primaries, 9)
	eq(one.heif_colors.transfer_characteristics, 16)
	eq(one.heif_colors.matrix, 5)
	eq(one.heif_colors.is_full_range, true)
	eq(about(of(size, box("colr", "nclx" .. big(1, 2) .. big(13, 2) .. big(5, 2) .. "\0"))).heif_colors.is_full_range, false)
	eq(about(of(size, box("colr", "prof what isn't one"))).heif_colors, nil)
	-- Cut after it was turned: 32x48 then, and what is cut at the left was at the top.
	one = about(of(size, irot(1), clap(20, 48, -4, 0)))
	eq(("%d %d %d %d %d"):format(one.left, one.top, one.right, one.bottom, one.exif_orientation), "0 4 0 8 8")
	-- More than there is.
	one = about(of(size, clap(60, 32, 0, 0)))
	eq(one.left + one.top + one.right + one.bottom, 0)
	one = about(of(size, clap(20, 20, 200, 0)))
	eq(one.left + one.right, 0)
	eq(about(of(size), 2), nil)
	-- Any part of such a file, and with any byte changed: no error, and it ends.
	local whole = of(size, irot(1), clap(20, 48, -4, 0))
	for length = 0, #whole do about(whole:sub(1, length)) end
	for place = 1, #whole do
		for _, byte in ipairs({ "\0", "\1", "\127", "\255" }) do about(whole:sub(1, place - 1) .. byte .. whole:sub(place + 1)) end
	end
	eq(about(whole .. box("moov", "")) == nil, true)
end

function T.each_way_that_a_picture_can_be_turned()
	-- How the four colors stand if one turns or mirrors them by hand: Exif 2.32, 4.6.4, Orientation.
	for way, wanted in ipairs({ "RGBW", "GRWB", "WBGR", "BWRG", "RBGW", "BRWG", "WGBR", "GWRB" }) do
		local picture = open(turned(way))
		local is_on_side = way > 4
		eq(picture.width, is_on_side and 32 or 48)
		eq(picture.height, is_on_side and 48 or 32)
		local all = read(picture)
		eq(all.width, picture.width)
		eq(all.height, picture.height)
		has(all, wanted, "way " .. way)
		has(read(picture, { max_output_size = { width = 16, height = 16 } }), wanted, "small, way " .. way)
		-- Any part has the pixels of the whole.
		local part = { x = 5, y = 9, width = 23, height = 11 }
		local some = read(picture, { crop_rectangle = part })
		for y = 0, 10 do
			for x = 0, 22 do is_near(at(some, x, y), at(all, x + 5, y + 9), 0, "way " .. way .. " at " .. x .. " " .. y) end
		end
		picture:close()
	end
end

function T.sizes()
	local picture = open("four.jpg")
	eq(picture.format, "mjpeg")
	eq(picture.frame_count, 1)
	eq(picture.frame_durations_seconds, nil)
	eq(picture.display_warning, nil)
	eq(picture.has_alpha, false)
	local small = read(picture, { max_output_size = { width = 12, height = 100 } })
	eq(("%d %d %d %d"):format(small.width, small.height, small.full_width, small.full_height), "12 8 48 32")
	small = read(picture, { max_output_size = { width = 1000, height = 1000 } })
	eq(small.width .. " " .. small.height, "48 32")
	local large = read(picture, { output_size = { width = 96, height = 96 } })
	eq(large.width .. " " .. large.height, "96 96")
	has(large, "RGBW", "larger")
	local function refused(options, wanted)
		local image, why = wait(function(done) picture:read(options, done) end)
		eq(image, nil)
		assert(why:find(wanted, 1, true), why)
	end
	refused({ frame_number = 1 }, "the number of a picture can't be 1")
	refused({ crop_rectangle = { x = 40, y = 0, width = 9, height = 1 } }, "the width of a part can't be 9")
	refused({ crop_rectangle = { x = 0.5, y = 0, width = 9, height = 1 } }, "the left of a part can't be 0.5")
	refused({ output_size = { width = 2 ^ 20, height = 2 ^ 20 } }, "an image can't have 1048576x1048576 pixels")
	refused({ output_size = { width = 0, height = 5 } }, "the width of an image can't be 0")
	has(read(picture), "RGBW", "after what was refused")
	picture:close()
end

function T.colors_by_a_profile()
	local function light(v)
		v = v / 255
		return math.floor((v <= 0.0031308 and 12.92 * v or 1.055 * v ^ (1 / 2.4) - 0.055) * 255 + 0.5)
	end
	local picture = open(with_profile(profile(LINEAR, SRGB)))
	eq(picture.display_warning, nil)
	is_near(at(read(picture), 12, 8), { 255, light(200), light(30), light(40) }, 8, "without a curve")
	is_near(at(read(picture, { max_output_size = { width = 12, height = 8 } }), 3, 2), { 255, light(200), light(30), light(40) }, 8, "and small")
	has(read(picture, { should_keep_stored_colors = true }), "RGBW", "as stored")
	picture:close()

	-- Its red is the green of sRGB, and the other way round.
	local gamma = "para\0\0\0\0" .. big(3, 2) .. "\0\0" .. big(157286, 4) .. big(62119, 4) .. big(3417, 4) .. big(5072, 4) .. big(2651, 4)
	picture = open(with_profile(profile(gamma, { SRGB[2], SRGB[1], SRGB[3] })))
	is_near(at(read(picture), 12, 8), { 255, 30, 200, 40 }, 4, "red and green swapped")
	picture:close()

	-- One that says nothing else than sRGB, and one that nobody understands.
	eq(colors.create_color_conversion(profile(gamma, SRGB), memory), nil)
	picture = open(with_profile(profile("what\0\0\0\0", SRGB)))
	assert(picture.display_warning:find("its colors may be inaccurate", 1, true), picture.display_warning)
	has(read(picture), "RGBW", "with a profile that can't be read")
	picture:close()
end

function T.broken_profiles_are_a_reason_and_no_error()
	local whole = profile(LINEAR, SRGB)
	for size = 0, #whole - 1, 7 do
		local change, why = colors.create_color_conversion(whole:sub(1, size), memory)
		eq(change, nil)
		assert(why and why ~= "", "of the first " .. size .. " bytes")
	end
end

function T.colors_by_tags()
	local picture = open("p3.avif")
	-- By the matrices of Display P3 and sRGB. What sRGB can't show is cut off.
	is_near(at(read(picture), 12, 8), { 255, 217, 0, 25 }, 8, "red of Display P3")
	is_near(at(read(picture), 36, 24), { 255, 240, 240, 230 }, 4, "gray stays gray")
	picture:close()
end

function T.transparency()
	for _, name in ipairs({ "alpha.png", "alpha.avif" }) do
		local picture = open(name)
		eq(picture.has_alpha, true)
		local all = read(picture)
		is_near(at(all, 12, 8), COLORS.R, 1, name)
		is_near(at(all, 36, 8), { 128, 15, 90, 30 }, 2, name .. ", half")
		is_near(at(all, 12, 24), { 0, 0, 0, 0 }, 0, name .. ", nothing")
		is_near(at(read(picture, { should_keep_stored_colors = true }), 36, 8), { 128, 30, 180, 60 }, 2, name .. ", as stored")
		-- Each pixel in the middle has one column of red and two of green at half: no color comes from where nothing is seen.
		local small = read(picture, { output_size = { width = 1, height = 2 } })
		is_near(at(small, 0, 0), { 192, math.floor((200 + 15) / 2), 60, 35 }, 2, name .. ", the mean")
		is_near(at(small, 0, 1), { 128, 120, 120, 115 }, 2, name .. ", the mean with nothing")
		picture:close()
	end
end

function T.several_pictures_in_a_file()
	for _, name in ipairs({ "anim.gif", "anim.webp" }) do
		local picture = open(name)
		eq(picture.frame_count, 3)
		eq(table.concat(picture.frame_durations_seconds, " "), "0.2 0.5 1")
		local wanted = { [0] = { 255, 255, 0, 0 }, { 255, 0, 255, 0 }, { 255, 0, 0, 255 } }
		for _, number in ipairs({ 0, 1, 2, 1, 0, 2 }) do
			local image = read(picture, { frame_number = number })
			eq(image.frame_number, number)
			eq(image.frame_duration_seconds, picture.frame_durations_seconds[number + 1])
			is_near(at(image, 10, 5), wanted[number], 1, name .. " " .. number)
		end
		picture:close()
	end
end

function T.pixels_of_one_bit()
	local picture = open("bits.bmp")
	local some = read(picture, { crop_rectangle = { x = 3, y = 1, width = 5, height = 4 } })
	for y = 0, 3 do
		for x = 0, 4 do eq(at(some, x, y)[2], x == 0 and y == 1 and 0 or 255) end
	end
	picture:close()
end

function T.what_cant_be_read()
	local function refused(from, wanted)
		local picture, why = wait(function(done) its.open_image(from, done) end)
		eq(picture, nil)
		assert(why:find(wanted, 1, true), why)
		picture, why = wait(function(done) its.read_image(from, {}, done) end)
		eq(picture, nil)
		assert(why:find(wanted, 1, true), why)
	end
	refused({ path = path_of("nothing.png") }, "nothing.png")
	refused({ bytes = "" }, "it's empty")
	refused({ bytes = ("no picture at all, "):rep(1000) }, "this file can't be read")
	refused({ path = support.root .. "/data/tests/film/long.ogg" }, "it contains no picture")
end

function T.half_a_file_shows_what_is_there()
	local jpeg = assert(read_file(path_of("four.jpg")))
	local image, why = wait(function(done) its.read_image({ bytes = jpeg:sub(1, #jpeg - 20) }, {}, done) end)
	assert(image, why)
	is_near(at(image, 12, 8), COLORS.R, 4, "what is there")
	local picture = open({ bytes = jpeg:sub(1, #jpeg - 20) })
	eq(picture.display_warning, "a part of it may be damaged")
	picture:close()
end

function T.many_at_once()
	locked_process_harness.forget_started_processes()
	local count, most = 0, 0
	local requests = {}
	for i = 1, 14 do
		requests[i] = its.read_image({ path = path_of("four.jpg") }, { max_output_size = { width = 24, height = 24 } }, function(image, why)
			assert(image, why)
			assert(i ~= 13, "it was cancelled")
			count = count + 1
		end)
	end
	requests[13]:cancel()
	wait_until(function()
		local running = 0
		for _, process in ipairs(started) do
			if not process:find_exit_error_message() then running = running + 1 end
		end
		most = math.max(most, running)
		return count == 13
	end)
	assert(most <= 4, most .. " processes at once")
	eq(#started, 13)
end

function T.more_that_are_open_than_processes()
	local open_ones = {}
	for i = 1, 6 do open_ones[i] = open("four.jpg") end
	for _ = 1, 2 do
		for _, picture in ipairs(open_ones) do has(read(picture), "RGBW", "each in turn") end
	end
	-- Whoever closes one that is being read lets the others go on.
	local is_there = false
	for i = 1, 4 do open_ones[i]:read({}, function() error("it was closed") end) end
	open_ones[5]:read({}, function(image, why) is_there = assert(image, why) ~= nil end)
	idle:receive(16, 5)
	for i = 1, 4 do open_ones[i]:close() end
	wait_until(function() return is_there end)
	open_ones[5]:close()
	open_ones[6]:close()
end

function T.a_process_that_ends_is_an_error_and_then_there_is_a_new_one()
	locked_process_harness.forget_started_processes()
	local picture = open("four.jpg")
	signal(started[1], c.SIGKILL)
	local image = wait(function(done) picture:read({}, done) end)
	-- If its end was known by then, a new one was asked at once.
	if not image then image = read(picture) end
	has(image, "RGBW", "by the new one")
	eq(#started, 2)
	picture:close()
end

-- A content's file has no name that says what it is, and lies in a directory that only this user can look into.
function T.a_picture_of_a_store_is_opened_by_its_path()
	local directory, now = support.directory(), 0
	local keeper = assert(require("object_store.store").open({ library = support.sqlite, memory = memory, path = directory.path .. "/things", random_bytes = function(n) return ("r"):rep(n) end,
		now_unix_seconds = function() return 1 end, log = fail, now_ms = function()
			now = now + 1
			return now
		end, content_files = require("object_store.content_files").open_content_files({ files = support.files, memory = memory, directory = directory.path .. "/things-contents",
			random_bytes = function(n) return ("r"):rep(n) end, now_unix_seconds = function() return 1 end }) }))
	local content
	keeper.import_file(path_of("four.jpg"), function(one, why) content = assert(one, why) end)
	while keeper.process_pending_work(5) do end
	local picture = open({ path = keeper.get_content_path(content) })
	has(read(picture), "RGBW", "from the store")
	picture:close()
	keeper.close()
	directory.remove()
end

return T
