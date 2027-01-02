-- Renders color glyphs (COLRv0, COLRv1, and PNG bitmaps in CBDT and sbix) into premultiplied pixels, from the paint operations of HarfBuzz
-- (text.harfbuzz).
--
-- Fills, gradients and images are composited source-over onto the current group, within the current clip. A group is composited onto the
-- one below it with its mode, as specified in the W3C's "Compositing and Blending", which COLRv1 refers to.
local bit = require("bit")
local blending = require("draw.blend")
local fonts = require("text.fonts")
local harfbuzz = require("text.harfbuzz")
local png_decoders = require("draw.png_decoder")
local memories = require("bind.memory")
local glyph_rasterizers = require("text.glyph_rasterizer")
local pixel_images = require("draw.pixel_image")
local affine = require("draw.affine")

--: local Affine = harfbuzz.AffineTransform
--: local Floats = memories.Floats
--: local Doubles = memories.Doubles
--: local PixelImage = pixel_images.PixelImage

local floor, ceil, min, max, abs, sqrt, atan2, pi =
	math.floor, math.ceil, math.min, math.max, math.abs, math.sqrt, math.atan2, math.pi
local band, rshift, lshift, bor = bit.band, bit.rshift, bit.lshift, bit.bor

local function invert_transform(transform)
	--: is(transform, Affine)
	--: returns(Optional(Affine))
	local determinant = transform.a * transform.d - transform.b * transform.c
	if determinant == 0 then return nil end
	local a, b, c, d = transform.d / determinant, -transform.b / determinant, -transform.c / determinant, transform.a / determinant
	return { a = a, b = b, c = c, d = d, e = -(a * transform.e + c * transform.f), f = -(b * transform.e + d * transform.f) }
end

-- The Porter-Duff operators: functions that return the factors Fa and Fb of source and backdrop from their alphas.
local PORTER_DUFF_FACTORS = {
	clear = function() return 0, 0 end,
	src = function() return 1, 0 end,
	dest = function() return 0, 1 end,
	src_over = function(source_alpha) return 1, 1 - source_alpha end,
	dest_over = function(_, backdrop_alpha) return 1 - backdrop_alpha, 1 end,
	src_in = function(_, backdrop_alpha) return backdrop_alpha, 0 end,
	dest_in = function(source_alpha) return 0, source_alpha end,
	src_out = function(_, backdrop_alpha) return 1 - backdrop_alpha, 0 end,
	dest_out = function(source_alpha) return 0, 1 - source_alpha end,
	src_atop = function(source_alpha, backdrop_alpha) return backdrop_alpha, 1 - source_alpha end,
	dest_atop = function(source_alpha, backdrop_alpha) return 1 - backdrop_alpha, source_alpha end,
	xor = function(source_alpha, backdrop_alpha) return 1 - backdrop_alpha, 1 - source_alpha end,
	plus = function() return 1, 1 end,
}

--: is(PORTER_DUFF_FACTORS, Map(String, Function({ Number, Number }, { Number, Number })))

-- Composites the source onto the backdrop with a Porter-Duff operator.
local function composite_layers(backdrop, source, pixel_count, get_factors)
	--: is(backdrop, Floats)
	--: is(source, Floats)
	--: returns()
	for offset = 0, 4 * pixel_count - 4, 4 do
		local source_factor, backdrop_factor = get_factors(source:get(offset + 3), backdrop:get(offset + 3))
		for i = offset, offset + 3 do backdrop:set(i, min(1, source:get(i) * source_factor + backdrop:get(i) * backdrop_factor)) end
	end
end

-- Composites the source onto the backdrop with a blend function, which gets the color of the backdrop and then that of the source, not
-- premultiplied.
local function blend_layers(backdrop, source, pixel_count, blend)
	--: is(backdrop, Floats)
	--: is(source, Floats)
	--: returns()
	for offset = 0, 4 * pixel_count - 4, 4 do
		local sr, sg, sb, sa = source:get(offset), source:get(offset + 1), source:get(offset + 2), source:get(offset + 3)
		if sa > 0 then
			local br, bg, bb, ba = backdrop:get(offset), backdrop:get(offset + 1), backdrop:get(offset + 2), backdrop:get(offset + 3)
			-- co = cs (1 - ab) + cb (1 - as) + as ab B(Cb, Cs)
			local vr, vg, vb = 0, 0, 0
			if ba > 0 then vr, vg, vb = br / ba, bg / ba, bb / ba end
			local r, g, b = blend(vr, vg, vb, sr / sa, sg / sa, sb / sa)
			local k = sa * ba
			backdrop:set(offset, sr * (1 - ba) + br * (1 - sa) + k * r)
			backdrop:set(offset + 1, sg * (1 - ba) + bg * (1 - sa) + k * g)
			backdrop:set(offset + 2, sb * (1 - ba) + bb * (1 - sa) + k * b)
			backdrop:set(offset + 3, sa + ba - k)
		end
	end
end

local function composite_by_mode(backdrop, source, pixel_count, composite_mode)
	--: is(composite_mode, String)
	--: returns()
	local get_factors, blend_component, blend = PORTER_DUFF_FACTORS[composite_mode], blending.separable_functions_by_mode[composite_mode], blending.non_separable_functions_by_mode[(composite_mode:gsub("^hsl_", ""))]
	if get_factors then return composite_layers(backdrop, source, pixel_count, get_factors) end
	if blend_component then
		blend = function(vr, vg, vb, ur, ug, ub) return blend_component(vr, ur), blend_component(vg, ug), blend_component(vb, ub) end
	end
	if not blend then error("no way to composite is called " .. composite_mode) end
	blend_layers(backdrop, source, pixel_count, blend)
end

-- stop_data: For each stop, its offset and its premultiplied r, g, b, a from 0 to 1.
--: ResolvedColorLine = { stop_count = Number, first_stop_offset = Number, last_stop_offset = Number, stop_data = Doubles, extend_mode = String }
--: TextColor = { r = Number, g = Number, b = Number, a = Number }

local function resolve_color_line(memory, color_line, text_color)
	--: is(memory, memories.Memory)
	--: is(color_line, harfbuzz.ColorLine)
	--: is(text_color, TextColor)
	--: returns(ResolvedColorLine)
	local resolved_stops = {}
	for i, color_stop in ipairs(color_line.color_stops) do
		local color = color_stop.color
		local r, g, b, a = color.r, color.g, color.b, color.a / 255
		if color.is_text_color then
			r, g, b = text_color.r, text_color.g, text_color.b
			a = a * text_color.a
		end
		resolved_stops[i] = { offset = color_stop.offset, r = r / 255 * a, g = g / 255 * a, b = b / 255 * a, a = a }
	end
	table.sort(resolved_stops, function(p, q) return p.offset < q.offset end)
	local stop_data = memory.Doubles(5 * #resolved_stops)
	local first_stop_offset, last_stop_offset = 0, 0
	for i, resolved_stop in ipairs(resolved_stops) do
		local data_offset = 5 * (i - 1)
		stop_data:set(data_offset, resolved_stop.offset)
		stop_data:set(data_offset + 1, resolved_stop.r)
		stop_data:set(data_offset + 2, resolved_stop.g)
		stop_data:set(data_offset + 3, resolved_stop.b)
		stop_data:set(data_offset + 4, resolved_stop.a)
		if i == 1 then first_stop_offset = resolved_stop.offset end
		last_stop_offset = resolved_stop.offset
	end
	return { stop_count = #resolved_stops, first_stop_offset = first_stop_offset, last_stop_offset = last_stop_offset, stop_data = stop_data, extend_mode = color_line.extend_mode }
end

local function extend_position(position, start_position, end_position, extend_mode)
	if extend_mode == "pad" or end_position <= start_position then return position end
	local length = end_position - start_position
	local repeated_position = (position - start_position) / length
	if extend_mode == "repeat" then
		return start_position + (repeated_position - floor(repeated_position)) * length
	end
	local reflected_position = repeated_position % 2
	if reflected_position > 1 then reflected_position = 2 - reflected_position end
	return start_position + reflected_position * length
end

-- Returns the premultiplied color of a color line at a position.
local function calculate_line_color(color_line, position)
	--: is(color_line, ResolvedColorLine)
	--: returns(Number, Number, Number, Number)
	local stop_data, last_data_offset = color_line.stop_data, 5 * (color_line.stop_count - 1)
	if last_data_offset < 0 then return 0, 0, 0, 0 end
	position = extend_position(position, color_line.first_stop_offset, color_line.last_stop_offset, color_line.extend_mode)
	if position <= color_line.first_stop_offset then return stop_data:get(1), stop_data:get(2), stop_data:get(3), stop_data:get(4) end
	if position >= color_line.last_stop_offset then return stop_data:get(last_data_offset + 1), stop_data:get(last_data_offset + 2), stop_data:get(last_data_offset + 3), stop_data:get(last_data_offset + 4) end
	local data_offset = 5
	while position > stop_data:get(data_offset) do data_offset = data_offset + 5 end
	local offset_below, offset_above = stop_data:get(data_offset - 5), stop_data:get(data_offset)
	local fraction = offset_above > offset_below and (position - offset_below) / (offset_above - offset_below) or 1
	local r, g, b, a = stop_data:get(data_offset - 4), stop_data:get(data_offset - 3), stop_data:get(data_offset - 2), stop_data:get(data_offset - 1)
	return r + (stop_data:get(data_offset + 1) - r) * fraction, g + (stop_data:get(data_offset + 2) - g) * fraction, b + (stop_data:get(data_offset + 3) - b) * fraction, a + (stop_data:get(data_offset + 4) - a) * fraction
end

-- Returns the premultiplied color at (u, v) in pixels of the image, from 0 to 1. The center of a pixel is at 0.5. Outside of the image, it
-- is transparent.
local function sample_bilinearly(image, u, v)
	--: is(image, PixelImage)
	--: returns(Number, Number, Number, Number)
	u, v = u - 0.5, v - 0.5
	local x0, y0 = floor(u), floor(v)
	local fx, fy = u - x0, v - y0
	local r, g, b, a = 0, 0, 0, 0
	for dy = 0, 1 do
		for dx = 0, 1 do
			local x, y = x0 + dx, y0 + dy
			if x >= 0 and y >= 0 and x < image.width and y < image.height then
				local weight = (dx == 1 and fx or 1 - fx) * (dy == 1 and fy or 1 - fy)
				local pixel = image.pixels:get(y * image.width + x)
				a = a + rshift(pixel, 24) * weight
				r = r + band(rshift(pixel, 16), 255) * weight
				g = g + band(rshift(pixel, 8), 255) * weight
				b = b + band(pixel, 255) * weight
			end
		end
	end
	return r / 255, g / 255, b / 255, a / 255
end

--: ColorGlyphPainter = { create_color_bitmap = Function({ fonts.Face, Number, Number, Number, Number }, { Optional(glyph_rasterizers.GlyphBitmap) }) }
return function(memory, glyph_rasterizer, png_decoder)
	--: returns(ColorGlyphPainter)
	--: is(memory, memories.Memory)
	--: is(glyph_rasterizer, glyph_rasterizers.GlyphRasterizer)
	--: is(png_decoder, png_decoders.PngDecoder)

	-- A layer has four numbers for each pixel: premultiplied r, g, b, a from 0 to 1.
	local function create_layer(pixel_count)
		return memory.Floats(pixel_count * 4)
	end

	-- Returns the image at half its size (box filter).
	local function halve_image(image)
		--: is(image, PixelImage)
		--: returns(PixelImage)
		local half_width, half_height = max(1, floor(image.width / 2)), max(1, floor(image.height / 2))
		local half_pixels = memory.UInt32s(half_width * half_height)
		for y = 0, half_height - 1 do
			local row_above, row_below = y * 2 * image.width, min(image.height - 1, y * 2 + 1) * image.width
			for x = 0, half_width - 1 do
				local left_column, right_column = x * 2, min(image.width - 1, x * 2 + 1)
				local r, g, b, a = 0, 0, 0, 0
				for sample_index = 0, 3 do
					local pixel = image.pixels:get((sample_index < 2 and row_above or row_below) + (sample_index % 2 == 0 and left_column or right_column))
					a = a + rshift(pixel, 24)
					r = r + band(rshift(pixel, 16), 255)
					g = g + band(rshift(pixel, 8), 255)
					b = b + band(pixel, 255)
				end
				half_pixels:set(y * half_width + x, bor(lshift(floor(a / 4 + 0.5), 24), lshift(floor(r / 4 + 0.5), 16),
					lshift(floor(g / 4 + 0.5), 8), floor(b / 4 + 0.5)))
			end
		end
		return { width = half_width, height = half_height, pixels = half_pixels }
	end

	local function decode_image(image)
		--: is(image, harfbuzz.GlyphImage)
		--: returns(Optional(PixelImage))
		local width, height = image.width, image.height
		if image.format == "png " then
			return (png_decoder.decode(image.data))
		end
		if image.format == "BGRA" and width > 0 and height > 0 and #image.data >= width * height * 4 then
			-- Rows of premultiplied BGRA from top to bottom, which is 0xAARRGGBB in little-endian memory.
			return { width = width, height = height, pixels = memory.uint32s_from_string(image.data:sub(1, width * height * 4)) }
		end
		return nil
	end

	-- The state of painting one glyph. Transforms, clips and groups are stacks, linked by `below`. coverage: How much of each pixel is
	-- drawn. layer: What the group has drawn.
	--: TransformStack = { transform = Affine, below = Optional(TransformStack) }
	--: ClipStack = { coverage = Floats, below = Optional(ClipStack) }
	--: GroupStack = { layer = Floats, below = Optional(GroupStack) }
	local Canvas = {}
	Canvas.__index = Canvas

	function Canvas:push_clip(contours)
		--: is(contours, List(harfbuzz.GlyphContour))
		--: returns()
		local coverage, clip = glyph_rasterizer.calculate_coverage(contours, self.width, self.height, self.transforms.transform), self.clips
		--: is(clip, ClipStack)
		for i = 0, self.width * self.height - 1 do coverage:set(i, coverage:get(i) * clip.coverage:get(i)) end
		self.clips = { coverage = coverage, below = clip }
	end

	-- Fills the clip source-over. get_color(x, y): Returns the premultiplied color at the center of a pixel, in font coordinates of the
	-- current transform.
	function Canvas:fill(get_color)
		--: is(get_color, Function({ Number, Number }, { Number, Number, Number, Number }))
		--: returns()
		local inverse = invert_transform(self.transforms.transform)
		if not inverse then return end
		local coverage, target_layer = self.clips.coverage, self.groups.layer
		for y = 0, self.height - 1 do
			for x = 0, self.width - 1 do
				local pixel_index = y * self.width + x
				local pixel_coverage = coverage:get(pixel_index)
				if pixel_coverage > 0 then
					local cx, cy = x + 0.5, y + 0.5
					local r, g, b, a = get_color(inverse.a * cx + inverse.c * cy + inverse.e, inverse.b * cx + inverse.d * cy + inverse.f)
					if a > 0 then
						r, g, b, a = r * pixel_coverage, g * pixel_coverage, b * pixel_coverage, a * pixel_coverage
						local data_offset, inverse_alpha = pixel_index * 4, 1 - a
						target_layer:set(data_offset, r + target_layer:get(data_offset) * inverse_alpha)
						target_layer:set(data_offset + 1, g + target_layer:get(data_offset + 1) * inverse_alpha)
						target_layer:set(data_offset + 2, b + target_layer:get(data_offset + 2) * inverse_alpha)
						target_layer:set(data_offset + 3, a + target_layer:get(data_offset + 3) * inverse_alpha)
					end
				end
			end
		end
	end

	function Canvas:fill_linear_gradient(gradient, color_line)
		--: is(gradient, harfbuzz.PaintLinearGradient)
		--: is(color_line, ResolvedColorLine)
		--: returns()
		-- Moves p1 parallel to p0p2 until p0p1 is perpendicular to p0p2 (COLRv1, PaintLinearGradient).
		local x0, y0 = gradient.x0, gradient.y0
		local qx, qy = gradient.x2 - x0, gradient.y2 - y0
		local q1x, q1y = gradient.x1 - x0, gradient.y1 - y0
		local qq = qx * qx + qy * qy
		local k = qq > 0 and (q1x * qx + q1y * qy) / qq or 0
		local dx, dy = q1x - k * qx, q1y - k * qy
		local dd = dx * dx + dy * dy
		if dd > 0 then
			self:fill(function(x, y) return calculate_line_color(color_line, ((x - x0) * dx + (y - y0) * dy) / dd) end)
		end
	end

	function Canvas:fill_radial_gradient(gradient, color_line)
		--: is(gradient, harfbuzz.PaintRadialGradient)
		--: is(color_line, ResolvedColorLine)
		--: returns()
		local x0, y0, r0 = gradient.x0, gradient.y0, gradient.r0
		local cdx, cdy, dr = gradient.x1 - x0, gradient.y1 - y0, gradient.r1 - r0
		local a = cdx * cdx + cdy * cdy - dr * dr
		self:fill(function(x, y)
			-- The largest t with r(t) >= 0 whose circle passes through the point (two-point conical gradient).
			local pdx, pdy = x - x0, y - y0
			local b = pdx * cdx + pdy * cdy + r0 * dr
			local c = pdx * pdx + pdy * pdy - r0 * r0
			local position
			if abs(a) < 1e-9 then
				if b == 0 then return 0, 0, 0, 0 end
				position = c / (2 * b)
				if r0 + position * dr < 0 then return 0, 0, 0, 0 end
			else
				local discriminant = b * b - a * c
				if discriminant < 0 then return 0, 0, 0, 0 end
				local discriminant_root = sqrt(discriminant)
				local t1, t2 = (b + discriminant_root) / a, (b - discriminant_root) / a
				if t1 < t2 then t1, t2 = t2, t1 end
				if r0 + t1 * dr >= 0 then
					position = t1
				elseif r0 + t2 * dr >= 0 then
					position = t2
				else
					return 0, 0, 0, 0
				end
			end
			return calculate_line_color(color_line, position)
		end)
	end

	function Canvas:fill_sweep_gradient(gradient, color_line)
		--: is(gradient, harfbuzz.PaintSweepGradient)
		--: is(color_line, ResolvedColorLine)
		--: returns()
		local cx, cy, start_angle, end_angle = gradient.center_x, gradient.center_y, gradient.start_angle, gradient.end_angle
		if end_angle == start_angle then return end
		self:fill(function(x, y)
			local angle = atan2(y - cy, x - cx)
			if angle < 0 then angle = angle + 2 * pi end
			return calculate_line_color(color_line, (angle - start_angle) / (end_angle - start_angle))
		end)
	end

	function Canvas:draw_image(image_operation)
		--: is(image_operation, harfbuzz.GlyphImage)
		--: returns()
		local extents = image_operation.extents
		if not extents or extents.width == 0 or extents.height == 0 then return end
		local decoded_image = decode_image(image_operation)
		if not decoded_image then return end
		local image = decoded_image
		local transform = self.transforms.transform
		-- How many pixels of the image are in one pixel of the canvas along x. The image is halved until this is below 2.
		local image_pixels_per_pixel = image.width / (abs(extents.width) * sqrt(transform.a * transform.a + transform.b * transform.b))
		while image_pixels_per_pixel >= 2 and (image.width > 1 or image.height > 1) do
			image = halve_image(image)
			image_pixels_per_pixel = image_pixels_per_pixel / 2
		end
		local xb, yb, ew, eh = extents.x_bearing, extents.y_bearing, extents.width, extents.height
		self:fill(function(x, y) return sample_bilinearly(image, (x - xb) / ew * image.width, (y - yb) / eh * image.height) end)
	end

	function Canvas:apply_operation(operation)
		--: is(operation, harfbuzz.PaintOperation)
		--: returns()
		if operation.discriminator == "push_transform" then
			self.transforms = { transform = affine.multiply(self.transforms.transform, operation.transform), below = self.transforms }
		elseif operation.discriminator == "pop_transform" then
			self.transforms = self.transforms.below or self.transforms
		elseif operation.discriminator == "push_clip_glyph" then
			self:push_clip(self.harfbuzz_font:get_outline(operation.glyph_id) or {})
		elseif operation.discriminator == "push_clip_box" then
			self:push_clip({ { { operation.x0, operation.y0, 1 }, { operation.x1, operation.y0, 1 }, { operation.x1, operation.y1, 1 }, { operation.x0, operation.y1, 1 } } })
		elseif operation.discriminator == "pop_clip" then
			self.clips = self.clips.below or self.clips
		elseif operation.discriminator == "color" then
			local color, text_color = operation.color, self.text_color
			local r, g, b, a = color.r, color.g, color.b, color.a / 255
			if color.is_text_color then
				self.uses_text_color = true
				r, g, b, a = text_color.r, text_color.g, text_color.b, a * text_color.a
			end
			r, g, b = r / 255 * a, g / 255 * a, b / 255 * a
			self:fill(function() return r, g, b, a end)
		elseif operation.discriminator == "linear" then
			self:fill_linear_gradient(operation, self:resolve_line(operation.color_line))
		elseif operation.discriminator == "radial" then
			self:fill_radial_gradient(operation, self:resolve_line(operation.color_line))
		elseif operation.discriminator == "sweep" then
			self:fill_sweep_gradient(operation, self:resolve_line(operation.color_line))
		elseif operation.discriminator == "image" then
			self:draw_image(operation)
		elseif operation.discriminator == "push_group" then
			self.groups = { layer = create_layer(self.width * self.height), below = self.groups }
		elseif operation.discriminator == "pop_group" then
			local group_below = self.groups.below
			if group_below then
				composite_by_mode(group_below.layer, self.groups.layer, self.width * self.height, operation.composite_mode)
				self.groups = group_below
			end
		end
	end

	function Canvas:resolve_line(color_line)
		--: is(color_line, harfbuzz.ColorLine)
		--: returns(ResolvedColorLine)
		for _, color_stop in ipairs(color_line.color_stops) do
			if color_stop.color.is_text_color then self.uses_text_color = true end
		end
		return resolve_color_line(memory, color_line, self.text_color)
	end

	-- Returns a premultiplied component from 0 to 255, at most as large as alpha.
	local function to_clamped_byte(component, alpha) return floor(min(alpha, max(0, component)) * 255 + 0.5) end

	-- Returns nil if the glyph has no color data that can be painted. subpixel_offset: How far its origin is to the right of a whole pixel.
	-- text_color_number: 0xAARRGGBB.
	local function create_color_bitmap(face, glyph_id, pixels_per_em, subpixel_offset, text_color_number)
		--: is(face, fonts.Face)
		--: is(glyph_id, Number); is(pixels_per_em, Number); is(subpixel_offset, Number); is(text_color_number, Number)
		--: returns(Optional(glyph_rasterizers.GlyphBitmap))
		local operations = face.harfbuzz_font:list_paint_operations(glyph_id, 0)
		if not operations or #operations == 0 then return nil end
		local pixels_per_unit = pixels_per_em / face.units_per_em
		local extents = face.harfbuzz_font:get_glyph_extents(glyph_id)
		if not extents or extents.width == 0 or extents.height == 0 then return { width = 0, height = 0, left = 0, top = 0 } end
		local left = floor(extents.x_bearing * pixels_per_unit + subpixel_offset) - 1
		local top = ceil(extents.y_bearing * pixels_per_unit) + 1
		local width = ceil((extents.x_bearing + extents.width) * pixels_per_unit + subpixel_offset) + 1 - left
		local height = top - floor((extents.y_bearing + extents.height) * pixels_per_unit) + 1
		local pixel_count = width * height
		local full_coverage = memory.Floats(pixel_count)
		full_coverage:fill(0, pixel_count, 1)
		local unclipped = { coverage = full_coverage, below = nil }
		--: is(unclipped, ClipStack)
		-- From font units (y up) to pixels of the canvas (y down).
		local base_transform = { a = pixels_per_unit, b = 0, c = 0, d = -pixels_per_unit, e = subpixel_offset - left, f = top }
		--: is(base_transform, Affine)
		local text_color = { r = band(rshift(text_color_number, 16), 255), g = band(rshift(text_color_number, 8), 255), b = band(text_color_number, 255), a = rshift(text_color_number, 24) / 255 }
		--: is(text_color, TextColor)
		local canvas = setmetatable({ width = width, height = height, harfbuzz_font = face.harfbuzz_font, transforms = { transform = base_transform, below = nil },
			clips = unclipped, groups = { layer = create_layer(pixel_count), below = nil }, uses_text_color = false, text_color = text_color }, Canvas)
		for _, operation in ipairs(operations) do canvas:apply_operation(operation) end
		local base_layer, color_pixels = canvas.groups.layer, memory.UInt32s(pixel_count)
		for i = 0, pixel_count - 1 do
			local data_offset = i * 4
			local alpha = min(1, max(0, base_layer:get(data_offset + 3)))
			color_pixels:set(i, bor(lshift(floor(alpha * 255 + 0.5), 24), lshift(to_clamped_byte(base_layer:get(data_offset), alpha), 16),
				lshift(to_clamped_byte(base_layer:get(data_offset + 1), alpha), 8), to_clamped_byte(base_layer:get(data_offset + 2), alpha)))
		end
		return { width = width, height = height, left = left, top = top, color_pixels = color_pixels, uses_text_color = canvas.uses_text_color }
	end

	return { create_color_bitmap = create_color_bitmap }
end
