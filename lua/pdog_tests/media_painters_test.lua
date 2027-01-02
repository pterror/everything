-- The renderers: the same tests for each implementation of rendering.StepRenderer. What is meant is calculated here, or was calculated by hand; docs/making.md says why it is that.
local images = require("media.pixel_buffer")
local neighbors = require("pdog_tests.neighbors")
local painting = require("media.rendering")
local pictures = require("media.images")
local results = require("results")
local support = ...
local memory = support.memory

local IMPLS, CHECKS = {}, {}

function IMPLS.of_our_own(world) return require("media.lua_renderer")(world.tools, memory, support.hb) end
local function frame(left, top, width, height) return { left_px = left, top_px = top, width_px = width, height_px = height } end
-- An Image whose pixels are at(x, y) -> red, green, blue, opacity, from 0 to 1. x and y count from the corner.
local function image_of(own, at)
	local image = images.create_image(memory, own)
	for y = 0, own.height_px - 1 do
		for x = 0, own.width_px - 1 do
			for channel, value in ipairs({ at(x, y) }) do image.rgba_values:set((y * own.width_px + x) * 4 + channel - 1, math.floor(value * 65535 + 0.5)) end
		end
	end
	return image
end

local tools
local function given(image)
	return { discriminator = "source", source = { width_px = image.bounds.width_px, height_px = image.bounds.height_px, duration_seconds = nil, read_image = function(_, told) return results.deliver_later(tools, told, results.success(image)) end } }
end

local function create_image_rendering_task(world, renderer, picture, options)
	return function(told)
		return painting.render_image({ event_loop = world.tools, memory = memory, renderer = renderer }, { image = picture, scale = options.scale or 1, position_seconds = options.at or 0, bounds = options.bounds }, told)
	end
end

local function paint(world, painter, picture, options)
	options, tools = options or {}, world.tools
	return world.value(create_image_rendering_task(world, painter, picture, options))
end

-- Whether the painter does what `wanted` is. A step that it says it can't do ends the check, if all it has said is true: it refuses then, too.
local function compare(world, painter, name, picture, wanted, options)
	options, tools = options or {}, world.tools
	local refused
	local asked = { name = painter.name, max_error = painter.max_error, find_unsupported_reason = function(step)
		refused = refused or painter.find_unsupported_reason(step)
		return painter.find_unsupported_reason(step)
	end, render_step = painter.render_step }
	local result = world.ask(create_image_rendering_task(world, asked, picture, options))
	if refused then
		support.eq(result.discriminator, "failed", name)
		support.eq(result.error_message, refused, name)
		return nil
	end
	if result.discriminator ~= "done" then error(name .. ": " .. result.discriminator .. ": " .. (result.error_message or ""), 2) end
	local difference = images.measure_difference(result.value, wanted)
	-- What is given and calculated here has 16 bits, too.
	local most = (options.most or painter.max_error) + 2 / 65535
	if difference.max_difference > most then
		error(("%s: %s is %.2f of 255 off at %d, %d, and may be %.2f"):format(name, painter.name, difference.max_difference * 255, difference.max_x_px, difference.max_y_px, most * 255), 2)
	end
	return result.value
end

-- Something with sharp edges up to the borders, all opacities, and black, white and colors beside each other.
local function pattern(x, y)
	local opacity = y < 24 and 1 or (x % 24) / 23
	if (x + y) % 16 < 8 then return 1, x / 63, 0, opacity end
	return 0.5 + 0.5 * math.sin(x * 0.7 + y * 0.2), 0, y / 47, opacity
end
local function opaque_pattern(x, y)
	local r, g, b = pattern(x, y)
	return r, g, b, 1
end

local PATTERN, OPAQUE = image_of(frame(0, 0, 64, 48), pattern), image_of(frame(0, 0, 64, 48), opaque_pattern)

-- Numbers as they are mixed, colors times opacity.
local function get(image, x, y, mixing)
	local i = (y * image.bounds.width_px + x) * 4
	local all, opacity = {}, image.rgba_values:get(i + 3) / 65535
	for channel = 0, 2 do
		local value = image.rgba_values:get(i + channel) / 65535
		all[channel + 1] = (mixing == "sRGB" and value or images.linear_from_srgb(value)) * opacity
	end
	all[4] = opacity
	return all
end
local function cut(value) return math.max(0, math.min(1, value)) end
local function back(all, mixing)
	local opacity, out = cut(all[4]), {}
	for i = 1, 3 do
		local value = opacity > 0 and cut(all[i] / all[4]) or 0
		out[i] = mixing == "sRGB" and value or images.srgb_from_linear(value)
	end
	return out[1], out[2], out[3], opacity
end

-- What each new pixel is: the sum of all weight(x, y, from_x, from_y) times the old ones, which go on beyond the edges. reach: how far weights are looked for.
local function summed(image, own, across, down, mixing)
	local width, height, cache = image.bounds.width_px, image.bounds.height_px, {}
	for y = 0, height - 1 do
		cache[y] = {}
		for x = 0, own.width_px - 1 do
			local sum = { 0, 0, 0, 0 }
			for from, weight in pairs(across(x)) do
				local one = get(image, math.max(0, math.min(width - 1, from)), y, mixing)
				for i = 1, 4 do sum[i] = sum[i] + weight * one[i] end
			end
			cache[y][x] = sum
		end
	end
	return image_of(own, function(x, y)
		local sum = { 0, 0, 0, 0 }
		for from, weight in pairs(down(y)) do
			local one = cache[math.max(0, math.min(height - 1, from))][x]
			for i = 1, 4 do sum[i] = sum[i] + weight * one[i] end
		end
		return back(sum, mixing)
	end)
end

-- The integral of the Gaussian by adding up 400 narrow strips for each pixel.
local function gaussian(deviation)
	local weights, sum, reach = {}, 0, math.ceil(6 * deviation) + 1
	for i = -reach, reach do
		weights[i] = 0
		for j = 0, 399 do weights[i] = weights[i] + math.exp(-((i - 0.5 + (j + 0.5) / 400) / deviation) ^ 2 / 2) end
		sum = sum + weights[i]
	end
	return function(x)
		local all = {}
		for i = -reach, reach do all[x + i] = weights[i] / sum end
		return all
	end
end
function CHECKS.blurring(world, painter)
	for _, deviation in ipairs({ 0.5, 1.3, 4, 9.5, 20 }) do
		for _, mixing in ipairs({ "linear", "sRGB" }) do
			local weights = gaussian(deviation)
			compare(world, painter, ("blur by %s px of %s"):format(deviation, mixing), { discriminator = "blurred", input = given(PATTERN), standard_deviation_px = deviation, mixing_space = mixing }, summed(PATTERN, PATTERN.bounds, weights, weights, mixing))
		end
	end
end

local function resizing(kernel, from, to)
	local wide, lobes = math.max(1, from / to), kernel == "triangle" and 1 or 3
	local function sinc(x) return x == 0 and 1 or math.sin(math.pi * x) / (math.pi * x) end
	return function(x)
		local all, sum, middle = {}, 0, (x + 0.5) * from / to
		for i = math.floor(middle - lobes * wide) - 1, math.ceil(middle + lobes * wide) + 1 do
			local far = math.abs(i + 0.5 - middle) / wide
			if far < lobes then
				all[i] = kernel == "triangle" and 1 - far or sinc(far) * sinc(far / 3)
				sum = sum + all[i]
			end
		end
		for i, weight in pairs(all) do all[i] = weight / sum end
		return all
	end
end
function CHECKS.resizing(world, painter)
	for _, kernel in ipairs({ "triangle", "lanczos3" }) do
		for _, mixing in ipairs({ "linear", "sRGB" }) do
			for _, size in ipairs({ { 20, 15 }, { 25, 19 }, { 16, 32 }, { 150, 113 }, { 100, 20 }, { 1, 1 } }) do
				compare(world, painter, ("%s to %dx%d of %s"):format(kernel, size[1], size[2], mixing), { discriminator = "resized", input = given(PATTERN), width_px = size[1], height_px = size[2], kernel = kernel, mixing_space = mixing },
					summed(PATTERN, frame(0, 0, size[1], size[2]), resizing(kernel, 64, size[1]), resizing(kernel, 48, size[2]), mixing))
			end
		end
	end
end

-- Where in the old picture the new pixel is, and there bilinear.
local function moving(image, own, from, mixing)
	local width, height = image.bounds.width_px, image.bounds.height_px
	return image_of(own, function(x, y)
		local u, v = from(own.left_px + x + 0.5, own.top_px + y + 0.5)
		u, v = u - 0.5, v - 0.5
		local x0, y0, sum = math.floor(u), math.floor(v), { 0, 0, 0, 0 }
		for _, corner in ipairs({ { x0, y0, (x0 + 1 - u) * (y0 + 1 - v) }, { x0 + 1, y0, (u - x0) * (y0 + 1 - v) }, { x0, y0 + 1, (x0 + 1 - u) * (v - y0) }, { x0 + 1, y0 + 1, (u - x0) * (v - y0) } }) do
			if corner[1] >= 0 and corner[1] < width and corner[2] >= 0 and corner[2] < height then
				local one = get(image, corner[1], corner[2], mixing)
				for i = 1, 4 do sum[i] = sum[i] + corner[3] * one[i] end
			end
		end
		return back(sum, mixing)
	end)
end
function CHECKS.moving_and_turning(world, painter)
	for _, mixing in ipairs({ "linear", "sRGB" }) do
		compare(world, painter, "moved by 3.25, -1.5 of " .. mixing, { discriminator = "cropped", input = { discriminator = "translated", input = given(PATTERN), x_offset_px = 3.25, y_offset_px = -1.5, mixing_space = mixing }, left_px = 0, top_px = -5, width_px = 70, height_px = 50 },
			moving(PATTERN, frame(0, -5, 70, 50), function(x, y) return x - 3.25, y + 1.5 end, mixing))
		for _, degrees in ipairs({ 30, -100.5 }) do
			local cos, sin = math.cos(math.rad(degrees)), math.sin(math.rad(degrees))
			-- The box around the turned corners, to whole px.
			local wide, high = 64 * math.abs(cos) + 48 * math.abs(sin), 64 * math.abs(sin) + 48 * math.abs(cos)
			local left, top = math.floor(32 - wide / 2 + 0.5), math.floor(24 - high / 2 + 0.5)
			local own = frame(left, top, math.floor(32 + wide / 2 + 0.5) - left, math.floor(24 + high / 2 + 0.5) - top)
			compare(world, painter, ("turned by %s of %s"):format(degrees, mixing), { discriminator = "rotated", input = given(PATTERN), degrees_clockwise = degrees, mixing_space = mixing },
				moving(PATTERN, own, function(x, y) return 32 + (x - 32) * cos + (y - 24) * sin, 24 + (y - 24) * cos - (x - 32) * sin end, mixing))
		end
	end
end

local OTHER = image_of(frame(0, 0, 64, 48), function(x, y) return y / 47, (x % 7) / 6, 0.3, (y % 13) / 12 end)
function CHECKS.laying_over(world, painter)
	local function clip_add(a, b) return math.min(1, a + b) end
	-- W3C, Compositing and Blending Level 1: cs + cb - ... with colors times opacity.
	local formulas = {
		normal = function(a, b, oa) return a + b * (1 - oa) end,
		multiply = function(a, b, oa, ob, is_opacity) return is_opacity and oa + ob - oa * ob or a * b + a * (1 - ob) + b * (1 - oa) end,
		screen = function(a, b) return a + b - a * b end,
		add = function(a, b) return clip_add(a, b) end,
	}
	for _, blend in ipairs({ "normal", "multiply", "screen", "add" }) do
		for _, mixing in ipairs({ "linear", "sRGB" }) do
			for name, below in pairs({ see_through = PATTERN, opaque = OPAQUE }) do
				compare(world, painter, ("%s over %s of %s"):format(blend, name, mixing), { discriminator = "overlaid", below = given(below), above = given(OTHER), blend_mode = blend, mixing_space = mixing }, image_of(below.bounds, function(x, y)
					local a, b, sum = get(OTHER, x, y, mixing), get(below, x, y, mixing), {}
					for i = 1, 4 do sum[i] = formulas[blend](a[i], b[i], a[4], b[4], i == 4) end
					return back(sum, mixing)
				end))
			end
		end
	end
end
function CHECKS.mixing(world, painter)
	for _, mixing in ipairs({ "linear", "sRGB" }) do
		for name, mask in pairs({ none = false, a_mask = image_of(frame(0, 0, 64, 48), function(x, y) return x / 63, y / 47, 1, (x + y) % 5 / 4 end) }) do
			compare(world, painter, ("mixed by 0.3, mask: %s, of %s"):format(name, mixing), { discriminator = "mixed", from = given(PATTERN), to = given(OTHER), share = 0.3, mask = mask and given(mask) or nil, mixing_space = mixing }, image_of(PATTERN.bounds, function(x, y)
				local a, b, share, sum = get(PATTERN, x, y, mixing), get(OTHER, x, y, mixing), 0.3, {}
				if mask then
					local m = get(mask, x, y, "sRGB")
					share = share * (0.2126 * m[1] + 0.7152 * m[2] + 0.0722 * m[3])
				end
				for i = 1, 4 do sum[i] = a[i] * (1 - share) + b[i] * share end
				return back(sum, mixing)
			end))
		end
	end
end

local function color_of(picture, channel) return { discriminator = "channel", input_number = picture, channel = channel } end
function CHECKS.calculating(world, painter)
	local x, y, r, g, b = { discriminator = "x px" }, { discriminator = "y px" }, color_of(1, "red"), color_of(1, "green"), color_of(2, "blue")
	for _, mixing in ipairs({ "linear", "sRGB" }) do
		-- Every kind of formula, with what is negative or would be divided by 0.
		compare(world, painter, "a formula of " .. mixing, { discriminator = "calculated", inputs = { given(PATTERN), given(OTHER) }, mixing_space = mixing,
			red = { discriminator = "sum", operands = { { discriminator = "product", operands = { r, 0.5 } }, { discriminator = "quotient", dividend = x, divisor = 128 }, -0.05 } },
			green = { discriminator = "if less", left = { discriminator = "difference", minuend = g, subtrahend = 0.4 }, right = 0, value_if_less = { discriminator = "power", base = b, exponent = 0.5 }, value_otherwise = { discriminator = "power", base = { discriminator = "difference", minuend = 0.2, subtrahend = g }, exponent = 2 } },
			blue = { discriminator = "maximum", operands = { { discriminator = "minimum", operands = { { discriminator = "quotient", dividend = 1, divisor = { discriminator = "difference", minuend = y, subtrahend = 10.5 } }, 0.8, 0.9 } }, 0.1 } },
			opacity = { discriminator = "sum", operands = { 0.5, { discriminator = "product", operands = { 0.5, { discriminator = "sine", angle_radians = { discriminator = "product", operands = { x, 0.3 } } } } } } } },
			image_of(PATTERN.bounds, function(px, py)
				local function number(image, channel)
					local value = image.rgba_values:get((py * 64 + px) * 4 + channel) / 65535
					return mixing == "linear" and images.linear_from_srgb(value) or value
				end
				local far = py + 0.5 - 10.5
				local green = number(PATTERN, 1) - 0.4 < 0 and number(OTHER, 2) ^ 0.5 or 0
				local all = { number(PATTERN, 0) * 0.5 + (px + 0.5) / 128 - 0.05, green, math.max(math.min(far == 0 and 0 or 1 / far, 0.8), 0.1) }
				for i = 1, 3 do all[i] = mixing == "linear" and images.srgb_from_linear(cut(all[i])) or cut(all[i]) end
				return all[1], all[2], all[3], 0.5 + 0.5 * math.sin((px + 0.5) * 0.3)
			end))
	end
end

function CHECKS.gradients_and_colors(world, painter)
	local red, clear = { red = 1, green = 0, blue = 0, opacity = 1 }, { red = 0, green = 0, blue = 1, opacity = 0 }
	compare(world, painter, "a gradient", { discriminator = "cropped", left_px = -5, top_px = 0, width_px = 50, height_px = 8, input = { discriminator = "gradient", shape = "linear", start_x_px = 0, start_y_px = 0, end_x_px = 40, end_y_px = 0, stops = { { offset = 0, color = red }, { offset = 1, color = clear } }, mixing_space = "sRGB" } },
		-- Red times opacity from 1 to 0, blue is never seen as its opacity is 0.
		image_of(frame(-5, 0, 50, 8), function(x) return 1, 0, 0, cut(1 - (x - 4.5) / 40) end))
	compare(world, painter, "a round one", { discriminator = "cropped", left_px = -20, top_px = -20, width_px = 40, height_px = 40, input = { discriminator = "gradient", shape = "radial", start_x_px = 0, start_y_px = 0, end_x_px = 0, end_y_px = 16, stops = { { offset = 0, color = { red = 1, green = 1, blue = 1, opacity = 1 } }, { offset = 0.5, color = { red = 0, green = 0, blue = 0, opacity = 1 } } } } },
		image_of(frame(-20, -20, 40, 40), function(x, y)
			local value = images.srgb_from_linear(cut(1 - math.sqrt((x - 19.5) ^ 2 + (y - 19.5) ^ 2) / 8))
			return value, value, value, 1
		end))
	local s = 0.5
	compare(world, painter, "less saturated and brighter", { discriminator = "color adjusted", input = given(OPAQUE), brightness = 1.2, contrast = 0.9, saturation = s, mixing_space = "sRGB" }, image_of(OPAQUE.bounds, function(x, y)
		local all = get(OPAQUE, x, y, "sRGB")
		for i = 1, 3 do all[i] = (all[i] * 1.2 - 0.5) * 0.9 + 0.5 end
		local gray = 0.213 * all[1] + 0.715 * all[2] + 0.072 * all[3]
		return cut(gray + s * (all[1] - gray)), cut(gray + s * (all[2] - gray)), cut(gray + s * (all[3] - gray)), 1
	end))
end

function CHECKS.noise(world, painter)
	local function noisy(seed) return { discriminator = "cropped", left_px = 1000, top_px = 0, width_px = 200, height_px = 150, input = { discriminator = "noise", seed = seed, mean = 0.4, standard_deviation = 0.1 } } end
	if painter.find_unsupported_reason({ discriminator = "noise", bounds = frame(0, 0, 8, 8), seed = 1, mean = 0.4, standard_deviation = 0.1 }) then return end
	local one, again, other = paint(world, painter, noisy(1)), paint(world, painter, noisy(1)), paint(world, painter, noisy(2))
	support.eq(images.measure_difference(one, again).max_difference, 0)
	assert(images.measure_difference(one, other).mean_difference > 0.05, "another seed gives the same")
	-- A part of it is the same as that part.
	local part = paint(world, painter, noisy(1), { bounds = frame(1010, 10, 40, 40) })
	support.eq(images.measure_difference(part, images.crop_image(memory, one, part.bounds)).max_difference, 0)
	local sum, squares, beside, below, wide, far, n = 0, 0, 0, 0, 200, 0, 200 * 150
	local function at(x, y) return one.rgba_values:get((y * wide + x) * 4) / 65535 - 0.4 end
	for y = 0, 149 do
		for x = 0, 199 do
			local value = at(x, y)
			for channel = 1, 2 do support.eq(one.rgba_values:get((y * wide + x) * 4 + channel), one.rgba_values:get((y * wide + x) * 4)) end
			sum, squares = sum + value, squares + value * value
			if x > 0 then beside = beside + value * at(x - 1, y) end
			if y > 0 then below = below + value * at(x, y - 1) end
			if math.abs(value) > 0.2 then far = far + 1 end
		end
	end
	-- Four standard deviations of what each of these is for as many numbers that are really independent: 1 of 16000 seeds would be beyond.
	local function near(value, wanted, deviation, what) assert(math.abs(value - wanted) < 4 * deviation, ("%s: %.5f, not %.5f, by %s"):format(what, value, wanted, painter.name)) end
	near(sum / n, 0, 0.1 / math.sqrt(n), "the mean")
	near(squares / n, 0.01, 0.01 * math.sqrt(2 / n), "the variance")
	near(beside / n, 0, 0.01 / math.sqrt(n), "each with the next")
	near(below / n, 0, 0.01 / math.sqrt(n), "each with the one below")
	near(far / n, 0.0455, math.sqrt(0.0455 * 0.9545 / n), "beyond two deviations")
end

local FONT = { content = support.read(support.BUNDLED) }
-- What is wanted is how much of each pixel letters cover: painted 16 times as large, and averaged. Everything may be 0.1 px from where it belongs, which changes what an edge covers by 0.1.
function CHECKS.letters(world, painter)
	local own = require("media.lua_renderer")(world.tools, memory, support.hb)
	local color = { red = 1, green = 0.5, blue = 0, opacity = 0.8 }
	for _, size in ipairs({ 11, 40.5 }) do
		local text = { discriminator = "text", text = "Ab@%g\\1 AVATAR fi", font = FONT, size_px = size, color = color, left_px = 2.25, baseline_px = 0 }
		local place = frame(0, -math.ceil(size), math.ceil(size * 11), math.ceil(size * 1.4))
		local large = paint(world, own, { discriminator = "cropped", input = text, left_px = 0, top_px = place.top_px, width_px = place.width_px, height_px = place.height_px }, { scale = 16 })
		compare(world, painter, ("letters of %s px"):format(size), { discriminator = "cropped", input = text, left_px = place.left_px, top_px = place.top_px, width_px = place.width_px, height_px = place.height_px }, image_of(place, function(x, y)
			local sum = 0
			for down = 0, 15 do
				for right = 0, 15 do sum = sum + large.rgba_values:get(((y * 16 + down) * large.bounds.width_px + x * 16 + right) * 4 + 3) end
			end
			return color.red, color.green, color.blue, sum / 256 / 65535
		end), { most = 0.1 * color.opacity })
	end
end

local SQUARES = [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 10" width="20" height="10"><rect width="20" height="10" fill="#f00"/><rect x="2.5" y="1" width="10" height="5.25" fill="#00f"/><rect x="15" y="0" width="5" height="10" fill="#0f0" fill-opacity="0.5"/></svg>]]
function CHECKS.drawn_with_SVG(world, painter)
	for _, by in ipairs({ { 1, 1 }, { 4, 4 }, { 2, 6 } }) do
		local function part(from, to, at) return cut(at + 1 - from) - cut(at + 1 - to) end
		compare(world, painter, ("SVG of %dx%d"):format(20 * by[1], 10 * by[2]), { discriminator = "SVG", content = SQUARES, width_px = 20 * by[1], height_px = 10 * by[2] }, image_of(frame(0, 0, 20 * by[1], 10 * by[2]), function(x, y)
			local blue = part(2.5 * by[1], 12.5 * by[1], x) * part(1 * by[2], 6.25 * by[2], y)
			local green = 0.5 * part(15 * by[1], 20 * by[1], x)
			return (1 - blue) * (1 - green), green, blue * (1 - green), 1
		end), { most = 2 / 255 })
	end
end

function CHECKS.stopping(world, painter)
	tools = world.tools
	local running
	local picture = { discriminator = "blurred", input = { discriminator = "resized", input = given(PATTERN), width_px = 700, height_px = 500, kernel = "nearest" }, standard_deviation_px = 9, mixing_space = "sRGB" }
	local result = world.ask(function(told)
		running = painting.render_image({ event_loop = world.tools, memory = memory, renderer = painter }, { image = picture, scale = 1, position_seconds = 0 }, told)
		world.tools.schedule(function() running.cancel() end, world.tools.now_ms() + 20)
	end)
	support.eq(result.discriminator, "stopped")
	running.cancel()
end

function CHECKS.what_needs_no_painter(world, painter)
	local never = { name = "nobody", max_error = 0, find_unsupported_reason = function() return "nobody is asked" end, render_step = function() error("nobody is asked") end }
	if painter.name ~= "our own" then return end
	local function same(name, picture, own, at, options)
		support.eq(images.measure_difference(paint(world, never, picture, options), image_of(own, at)).max_difference, 0, name)
	end
	same("cropped", { discriminator = "cropped", input = given(PATTERN), left_px = 3, top_px = 5, width_px = 10, height_px = 8 }, frame(3, 5, 10, 8), function(x, y) return pattern(x + 3, y + 5) end)
	same("framed larger", { discriminator = "cropped", input = given(OPAQUE), left_px = -2, top_px = 0, width_px = 70, height_px = 48 }, frame(-2, 0, 70, 48), function(x, y)
		if x < 2 or x >= 66 then return 0, 0, 0, 0 end
		return opaque_pattern(x - 2, y)
	end)
	same("moved by whole px", { discriminator = "translated", input = given(PATTERN), x_offset_px = 2, y_offset_px = -3 }, PATTERN.bounds, pattern)
	same("turned right", { discriminator = "rotated", input = given(PATTERN), degrees_clockwise = 90 }, frame(8, -8, 48, 64), function(x, y) return pattern(y, 47 - x) end)
	same("turned left", { discriminator = "rotated", input = given(PATTERN), degrees_clockwise = -90 }, frame(8, -8, 48, 64), function(x, y) return pattern(63 - y, x) end)
	same("on its head", { discriminator = "rotated", input = given(PATTERN), degrees_clockwise = 540 }, PATTERN.bounds, function(x, y) return pattern(63 - x, 47 - y) end)
	same("as in a mirror, a part", { discriminator = "flipped", input = given(PATTERN), direction = "horizontal" }, frame(10, 3, 20, 20), function(x, y) return pattern(53 - x, y + 3) end, { bounds = frame(10, 3, 20, 20) })
	same("upside down", { discriminator = "flipped", input = given(PATTERN), direction = "vertical" }, PATTERN.bounds, function(x, y) return pattern(x, 47 - y) end)
	same("a color", { discriminator = "cropped", input = { discriminator = "color", color = { red = 1, green = 0.5, blue = 0, opacity = 0.25 } }, left_px = 0, top_px = 0, width_px = 3, height_px = 2 }, frame(0, 0, 3, 2), function() return 1, 0.5, 0, 0.25 end)
	same("each pixel four times", { discriminator = "resized", input = given(PATTERN), width_px = 128, height_px = 96, kernel = "nearest" }, frame(0, 0, 128, 96), function(x, y) return pattern(math.floor(x / 2), math.floor(y / 2)) end)
	-- One after the other, a jump into one, and nothing after the end. What changes with time is what it is then.
	local green, sequence = { discriminator = "cropped", input = { discriminator = "color", color = { red = 0, green = 1, blue = 0, opacity = 1 } }, left_px = 0, top_px = 0, width_px = 64, height_px = 48 }, nil
	sequence = { discriminator = "sequence", parts = { { input = given(PATTERN), duration_seconds = 2 }, { input = green, duration_seconds = 1 } } }
	same("the first", sequence, PATTERN.bounds, pattern, { at = 1.99 })
	same("the second", sequence, PATTERN.bounds, function() return 0, 1, 0, 1 end, { at = 2 })
	same("after the end", sequence, PATTERN.bounds, function() return 0, 0, 0, 0 end, { at = 3 })
	same("backwards", { discriminator = "retimed", input = sequence, start_seconds = 3, speed = -1 }, PATTERN.bounds, pattern, { at = 2 })
	local moving = { discriminator = "keyframes", keyframes = { { at_seconds = 0, value = 0, interpolation = "linear" }, { at_seconds = 10, value = 20, interpolation = "linear" } } }
	support.eq(paint(world, never, { discriminator = "translated", input = given(PATTERN), x_offset_px = moving, y_offset_px = 0 }, { at = 4 }).bounds.left_px, 8)
	-- Only then, and not at all otherwise.
	local only = pictures.replace_between(given(PATTERN), green, nil, 1, 2)
	same("before", only, PATTERN.bounds, pattern, { at = 0.5 })
	same("then", only, PATTERN.bounds, function() return 0, 1, 0, 1 end, { at = 1.5 })
	same("after", only, PATTERN.bounds, pattern, { at = 2 })
	-- What has no edges can't be painted, and nor can what makes no sense.
	for _, wrong in ipairs({ { discriminator = "color", color = { red = 0, green = 0, blue = 0, opacity = 1 } }, { discriminator = "resized", input = given(PATTERN), width_px = 0, height_px = 5 }, { discriminator = "sequence", parts = {} },
		{ discriminator = "calculated", inputs = { given(PATTERN) }, red = color_of(2, "red"), green = 0, blue = 0 }, { discriminator = "blurred", input = given(PATTERN), standard_deviation_px = 0 / 0 } }) do
		support.eq(world.ask(function(told) return painting.render_image({ event_loop = world.tools, memory = memory, renderer = painter }, { image = wrong, scale = 1, position_seconds = 0 }, told) end).discriminator, "failed")
	end
end

return neighbors.each(support, IMPLS, CHECKS)
