-- Draws into surfaces in memory, only within the clip of the surface.
--
-- Positions are in pixels of the surface. Colors are 0xAARRGGBB, not premultiplied. Ranges of pixels don't include x1 and y1.
local bit = require("bit")
local distortions = require("draw.distortion")
local filters = require("draw.filter")
local blends = require("draw.blend")
local shape_coverages = require("draw.shape_coverage")
local paints = require("draw.paint")
local memories = require("bind.memory")
local painters = require("draw.painter")
local resampled_images = require("draw.resampled_image")
--: local pixel_row_blenders = require("draw.pixel_row_blender")

local band, bor, rshift, lshift, tobit = bit.band, bit.bor, bit.rshift, bit.lshift, bit.tobit
local floor, ceil, min, max, sqrt, abs = math.floor, math.ceil, math.min, math.max, math.sqrt, math.abs
local huge = math.huge

--: local Pixels = memories.UInt32s
-- pixels: rows of `stride` pixels each, premultiplied 0xAARRGGBB.
-- x0, y0, x1, y1: the clip, in whole pixels.
-- nearest_squared_distances, coverage_row, color_row: memory for calculating one row.
-- group_surfaces: by nesting depth, for get_group_surface. All surfaces that it returns share it.
-- level_surface: for get_level_surface.
-- painter: the one of draw.cpu_painter for this surface.
-- deferred_render_tasks: as in draw.resampled_image's PaintRegion.
--: Surface = {
--:   pixels = Pixels, width = Number, height = Number, stride = Number, x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   nearest_squared_distances = memories.Doubles, coverage_row = memories.Doubles, color_row = Pixels,
--:   coverage_factory = shape_coverages.CoverageFactory, memory = memories.Memory, group_surfaces = Map(Number, Surface),
--:   level_surface = Optional(Surface), painter = Optional(painters.Painter),
--:   deferred_render_tasks = Optional(List(resampled_images.DeferredRenderTask)),
--:   pixel_row_blender = pixel_row_blenders.PixelRowBlender,
--: }
--: extends(Surface, pixel_row_blenders.PixelRowBlenderHolder)

local M = {}

--: local FilterPass = filters.FilterPass
--: local FilterPlan = filters.FilterPlan

-- Returns a surface for existing pixels, whose clip is the whole surface. Its field `pixels` can be replaced by others of the same size.
-- pixel_row_blender: that of draw.pixel_row_blender.
function M.wrap_pixels(memory, pixels, width, height, pixel_row_blender)
	--: is(memory, memories.Memory)
	--: is(pixels, Pixels)
	--: is(width, Number); is(height, Number)
	--: is(pixel_row_blender, pixel_row_blenders.PixelRowBlender)
	--: returns(Surface)
	local group_surfaces = {}
	--: is(group_surfaces, Map(Number, Surface))
	local surface = { pixels = pixels, width = width, height = height, stride = width, x0 = 0, y0 = 0, x1 = width, y1 = height, nearest_squared_distances = memory.Doubles(width),
		coverage_row = memory.Doubles(width), color_row = memory.UInt32s(width), coverage_factory = shape_coverages.new(memory, width), memory = memory, group_surfaces = group_surfaces, level_surface = nil, painter = nil, deferred_render_tasks = nil,
		pixel_row_blender = pixel_row_blender }
	--: is(surface, Surface)
	return surface
end

-- Returns a surface with new pixels, which are all transparent.
function M.create_surface(memory, width, height, pixel_row_blender)
	--: is(memory, memories.Memory); is(width, Number); is(height, Number)
	--: is(pixel_row_blender, pixel_row_blenders.PixelRowBlender)
	--: returns(Surface)
	return M.wrap_pixels(memory, memory.UInt32s(width * height), width, height, pixel_row_blender)
end

-- One for each memory, so that all its surfaces share the caches of paints and images.
local paint_renderer_by_memory = weak_map()
--: is(paint_renderer_by_memory, Map(memories.Memory, paints.PaintRenderer))

function M.get_paint_renderer(surface)
	--: is(surface, Surface)
	--: returns(paints.PaintRenderer)
	local renderer = paint_renderer_by_memory[surface.memory]
	if not renderer then
		renderer = paints.new(surface.memory)
		paint_renderer_by_memory[surface.memory] = renderer
	end
	return renderer
end

-- Returns a surface of the same size for drawing a group. It still has the content of its last use. Pixels have the same positions as in
-- `surface`, so that anything drawn there looks exactly the same.
function M.get_group_surface(surface, nesting_depth)
	--: is(surface, Surface)
	--: is(nesting_depth, Number)
	--: returns(Surface)
	local group_surface = surface.group_surfaces[nesting_depth]
	if not group_surface then
		group_surface = M.create_surface(surface.memory, surface.width, surface.height, surface.pixel_row_blender)
		group_surface.group_surfaces = surface.group_surfaces
		surface.group_surfaces[nesting_depth] = group_surface
	end
	return group_surface
end

-- Returns a surface of at least this size for one level of a distorted group (draw.distortion) or for filtering. It still has the content
-- of its last use.
function M.get_level_surface(surface, min_width, min_height)
	--: is(surface, Surface)
	--: is(min_width, Number); is(min_height, Number)
	--: returns(Surface)
	local level_surface = surface.level_surface
	if not level_surface or level_surface.width < min_width or level_surface.height < min_height then
		-- In steps, so that no new one is needed for each size while the user resizes something.
		level_surface = M.create_surface(surface.memory, ceil(max(min_width, level_surface and level_surface.width or 0) / 256) * 256, ceil(max(min_height, level_surface and level_surface.height or 0) / 256) * 256,
			surface.pixel_row_blender)
		surface.level_surface = level_surface
	end
	return level_surface
end

-- Sets the clip to the part of the box, in whole pixels, that is within the surface. Returns the previous clip.
function M.set_clip(surface, x0, y0, x1, y1)
	--: is(surface, Surface); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns(Number, Number, Number, Number)
	local previous_x0, previous_y0, previous_x1, previous_y1 = surface.x0, surface.y0, surface.x1, surface.y1
	surface.x0, surface.y0 = max(0, x0), max(0, y0)
	surface.x1, surface.y1 = min(surface.width, x1), min(surface.height, y1)
	return previous_x0, previous_y0, previous_x1, previous_y1
end

-- Mixes source_share of 255 parts of `source` with the rest of `destination`. Both are premultiplied.
local function mix_pixels(destination, source, source_share)
	local destination_share = 255 - source_share
	local red_blue = band(source, 0xff00ff) * source_share + band(destination, 0xff00ff) * destination_share + 0x800080
	red_blue = band(rshift(red_blue + band(rshift(red_blue, 8), 0xff00ff), 8), 0xff00ff)
	local alpha_green = band(rshift(source, 8), 0xff00ff) * source_share + band(rshift(destination, 8), 0xff00ff) * destination_share + 0x800080
	return bor(red_blue, band(alpha_green + band(rshift(alpha_green, 8), 0xff00ff), 0xff00ff00))
end

-- Draws an opaque color over a pixel, with an opacity from 0 to 255. The alpha of `color` is ignored.
local function blend_color(destination, color, opacity) return mix_pixels(destination, bor(color, 0xff000000), opacity) end

-- Draws a pixel over another one. Both are premultiplied.
local function composite_pixel(destination, source)
	local destination_share = 255 - rshift(source, 24)
	local red_blue = band(destination, 0xff00ff) * destination_share + 0x800080
	red_blue = band(rshift(red_blue + band(rshift(red_blue, 8), 0xff00ff), 8), 0xff00ff)
	local alpha_green = band(rshift(destination, 8), 0xff00ff) * destination_share + 0x800080
	alpha_green = band(alpha_green + band(rshift(alpha_green, 8), 0xff00ff), 0xff00ff00)
	return bor(band(source, 0xff00ff) + red_blue, band(source, 0xff00ff00) + alpha_green)
end

local function get_alpha(color)
	return band(rshift(color, 24), 0xff)
end

-- Rounds the edges to whole pixels.
function M.fill_rectangle(surface, x, y, width, height, color)
	--: is(surface, Surface); is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(color, Number)
	--: returns()
	local x0, y0 = max(surface.x0, floor(x + 0.5)), max(surface.y0, floor(y + 0.5))
	local x1, y1 = min(surface.x1, floor(x + width + 0.5)), min(surface.y1, floor(y + height + 0.5))
	if x0 >= x1 or y0 >= y1 then return end
	local pixels, stride = surface.pixels, surface.stride
	local color_alpha = get_alpha(color)
	if color_alpha == 255 then
		local opaque_color = bor(color, 0xff000000)
		for row_y = y0, y1 - 1 do
			local row_offset = row_y * stride
			pixels:fill(row_offset + x0, x1 - x0, opaque_color)
		end
	elseif color_alpha > 0 then
		for row_y = y0, y1 - 1 do
			local row_offset = row_y * stride
			for offset = row_offset + x0, row_offset + x1 - 1 do pixels:set(offset, blend_color(pixels:get(offset), color, color_alpha)) end
		end
	end
end

-- The coverage, from 0 to 1, of a pixel whose center has this distance from an edge. Inside, the distance is negative.
local function coverage_from_signed_distance(signed_distance)
	if signed_distance <= -0.5 then return 1 end
	if signed_distance >= 0.5 then return 0 end
	return 0.5 - signed_distance
end

-- Draws a pixel of a rounded rectangle. beyond_x, beyond_y: how far its center lies outside of the inner rectangle, whose corners are the
-- centers of the round corners. Negative inside.
local function blend_edge_pixel(pixels, offset, beyond_x, beyond_y, radius, border_width, fill, fill_alpha, border, border_alpha)
	--: is(pixels, Pixels)
	--: returns()
	-- From the outer edge, negative inside.
	local outside_x, outside_y = max(beyond_x, 0), max(beyond_y, 0)
	local signed_distance = sqrt(outside_x * outside_x + outside_y * outside_y) + min(max(beyond_x, beyond_y), 0) - radius
	local shape_coverage = coverage_from_signed_distance(signed_distance)
	if shape_coverage <= 0 then return end
	local inner_coverage = border_width > 0 and coverage_from_signed_distance(signed_distance + border_width) or 1
	if fill_alpha > 0 and inner_coverage > 0 then
		local opacity = floor(inner_coverage * shape_coverage * fill_alpha + 0.5)
		if opacity > 0 then pixels:set(offset, blend_color(pixels:get(offset), fill, opacity)) end
	end
	if border_alpha > 0 and inner_coverage < 1 then
		local opacity = floor((shape_coverage - inner_coverage * shape_coverage) * border_alpha + 0.5)
		if opacity > 0 then pixels:set(offset, blend_color(pixels:get(offset), border, opacity)) end
	end
end

-- The border is inside the rectangle. fill, border: colors. nil: not drawn.
function M.draw_rounded_rectangle(surface, x, y, width, height, corner_radius, fill, border_width, border)
	--: is(surface, Surface); is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(corner_radius, Optional(Number))
	--: is(fill, Optional(Number))
	--: is(border_width, Optional(Number))
	--: is(border, Optional(Number))
	--: returns()
	border_width = (border and border_width) or 0
	-- A transparent color isn't drawn either.
	fill, border = fill or 0, border or 0
	corner_radius = max(0, min(corner_radius or 0, width / 2, height / 2))
	local x0, y0 = max(surface.x0, floor(x)), max(surface.y0, floor(y))
	local x1, y1 = min(surface.x1, ceil(x + width)), min(surface.y1, ceil(y + height))
	if x0 >= x1 or y0 >= y1 then return end
	local pixels, stride = surface.pixels, surface.stride
	local fill_alpha, border_alpha = get_alpha(fill), get_alpha(border)
	local center_x, center_y, inner_half_width, inner_half_height = x + width / 2, y + height / 2, width / 2 - corner_radius, height / 2 - corner_radius
	-- Where neither beyond_x nor beyond_y is above this, the fill covers pixels completely. The others are calculated one by one.
	local max_filled_beyond = min(0, corner_radius - border_width - 0.5)
	local opaque_fill = fill_alpha == 255 and bor(fill, 0xff000000)
	for pixel_y = y0, y1 - 1 do
		local row_offset = pixel_y * stride
		local beyond_y = abs(pixel_y + 0.5 - center_y) - inner_half_height
		local filled_x0, filled_x1 = x1, x1
		if beyond_y <= max_filled_beyond then
			filled_x0 = max(x0, ceil(center_x - inner_half_width - max_filled_beyond - 0.5))
			filled_x1 = max(filled_x0, min(x1, floor(center_x + inner_half_width + max_filled_beyond - 0.5) + 1))
			if fill_alpha > 0 then
				for offset = row_offset + filled_x0, row_offset + filled_x1 - 1 do pixels:set(offset, opaque_fill or blend_color(pixels:get(offset), fill, fill_alpha)) end
			end
		end
		for pixel_x = x0, min(filled_x0, x1) - 1 do
			blend_edge_pixel(pixels, row_offset + pixel_x, abs(pixel_x + 0.5 - center_x) - inner_half_width, beyond_y, corner_radius, border_width, fill, fill_alpha, border, border_alpha)
		end
		for pixel_x = filled_x1, x1 - 1 do
			blend_edge_pixel(pixels, row_offset + pixel_x, abs(pixel_x + 0.5 - center_x) - inner_half_width, beyond_y, corner_radius, border_width, fill, fill_alpha, border, border_alpha)
		end
	end
end

-- Returns the first and last x at which points at height y are within `radius` of a segment. The first is above the last if there are none.
local function find_x_range_near_segment(start_x, start_y, end_x, end_y, radius, y)
	local low, high = huge, -huge
	local from_start, from_end = y - start_y, y - end_y
	if abs(from_start) <= radius then
		local half_chord = sqrt(radius * radius - from_start * from_start)
		low, high = start_x - half_chord, start_x + half_chord
	end
	if abs(from_end) <= radius then
		local half_chord = sqrt(radius * radius - from_end * from_end)
		low, high = min(low, end_x - half_chord), max(high, end_x + half_chord)
	end
	-- The two edges parallel to the segment, at this distance on both sides.
	local delta_x, delta_y = end_x - start_x, end_y - start_y
	local length = sqrt(delta_x * delta_x + delta_y * delta_y)
	if length > 0 and delta_y ~= 0 then
		for side = -radius, radius, 2 * radius do
			local position = (from_start - side * delta_x / length) / delta_y
			if position >= 0 and position <= 1 then
				local x = start_x - side * delta_y / length + position * delta_x
				low, high = min(low, x), max(high, x)
			end
		end
	end
	return low, high
end

-- top, bottom: what the line covers vertically. first_pixel_x, last_pixel_x: what it covers in the current row.
--: Segment = { start_x = Number, start_y = Number, end_x = Number, end_y = Number, top = Number, bottom = Number, first_pixel_x = Number, last_pixel_x = Number }

-- Draws a polyline through points { x, y, x, y, ... } with round joins and ends. A segment without a length is a dot.
function M.draw_polyline(surface, points, line_width, color)
	--: is(surface, Surface); is(points, List(Number)); is(line_width, Number); is(color, Number)
	--: returns()
	local radius = line_width / 2 + 0.5
	local start_x, start_y = points[1], points[2]
	if not (start_x and start_y) then return end
	-- Sorted by `top`, so that each row only looks at the active ones.
	local segments = {}
	--: is(segments, List(Segment))
	local top, bottom = huge, -huge
	for index = 3, max(3, #points), 2 do
		local end_x, end_y = points[index] or start_x, points[index + 1] or start_y
		local segment = { start_x = start_x, start_y = start_y, end_x = end_x, end_y = end_y, top = min(start_y, end_y) - radius, bottom = max(start_y, end_y) + radius,
			first_pixel_x = 0, last_pixel_x = 0 }
		--: is(segment, Segment)
		segments[#segments + 1] = segment
		top, bottom = min(top, segment.top), max(bottom, segment.bottom)
		start_x, start_y = end_x, end_y
	end
	table.sort(segments, function(segment, other) return segment.top < other.top end)
	local pixels, stride, nearest_squared_distances = surface.pixels, surface.stride, surface.nearest_squared_distances
	local color_alpha = get_alpha(color)
	local active_segments, started_count = {}, 0
	for pixel_y = max(surface.y0, floor(top)), min(surface.y1, ceil(bottom)) - 1 do
		local center_y = pixel_y + 0.5
		local next_segment = segments[started_count + 1]
		while next_segment and next_segment.top <= center_y do
			active_segments[#active_segments + 1] = next_segment
			started_count = started_count + 1
			next_segment = segments[started_count + 1]
		end
		local has_ended_segment = false
		local x0, x1 = huge, -huge
		for _, segment in ipairs(active_segments) do
			if segment.bottom < center_y then
				has_ended_segment = true
			else
				local low, high = find_x_range_near_segment(segment.start_x, segment.start_y, segment.end_x, segment.end_y, radius, center_y)
				segment.first_pixel_x, segment.last_pixel_x = max(surface.x0, ceil(low - 0.5)), min(surface.x1 - 1, floor(high - 0.5))
				if segment.first_pixel_x <= segment.last_pixel_x then x0, x1 = min(x0, segment.first_pixel_x), max(x1, segment.last_pixel_x) end
			end
		end
		if has_ended_segment then
			local remaining_segments = {}
			for _, segment in ipairs(active_segments) do
				if segment.bottom >= center_y then remaining_segments[#remaining_segments + 1] = segment end
			end
			active_segments = remaining_segments
		end
		if x0 <= x1 then
			nearest_squared_distances:fill(x0, x1 - x0 + 1, huge)
			for _, segment in ipairs(active_segments) do
				local segment_x, segment_y = segment.start_x, segment.start_y
				local delta_x, delta_y = segment.end_x - segment_x, segment.end_y - segment_y
				local squared_length = delta_x * delta_x + delta_y * delta_y
				local inverse_squared_length = squared_length > 0 and 1 / squared_length or 0
				for pixel_x = segment.first_pixel_x, segment.last_pixel_x do
					local center_x = pixel_x + 0.5
					local position = max(0, min(1, ((center_x - segment_x) * delta_x + (center_y - segment_y) * delta_y) * inverse_squared_length))
					local distance_x, distance_y = segment_x + position * delta_x - center_x, segment_y + position * delta_y - center_y
					local squared_distance = distance_x * distance_x + distance_y * distance_y
					if squared_distance < nearest_squared_distances:get(pixel_x) then nearest_squared_distances:set(pixel_x, squared_distance) end
				end
			end
			local row_offset = pixel_y * stride
			for pixel_x = x0, x1 do
				local opacity = floor(coverage_from_signed_distance(sqrt(nearest_squared_distances:get(pixel_x)) - line_width / 2) * color_alpha + 0.5)
				if opacity > 0 then pixels:set(row_offset + pixel_x, blend_color(pixels:get(row_offset + pixel_x), color, opacity)) end
			end
		end
	end
end

-- Draws a color through a mask with one byte of coverage per pixel. x, y: the top left corner, a whole pixel. If they or the clip have a
-- fraction, each index is cut to a whole number by itself, as in composite_pixel_row_source_over.
function M.draw_mask(surface, mask, width, height, x, y, color)
	--: is(surface, Surface); is(mask, memories.Bytes); is(width, Number); is(height, Number); is(x, Number); is(y, Number); is(color, Number)
	--: returns()
	local x0, y0 = max(surface.x0, x), max(surface.y0, y)
	local x1, y1 = min(surface.x1, x + width), min(surface.y1, y + height)
	if x0 >= x1 or y0 >= y1 then return end
	local pixels, stride = surface.pixels, surface.stride
	if x0 % 1 == 0 and x1 % 1 == 0 and y0 % 1 == 0 and y % 1 == 0 and width % 1 == 0 then
		-- As the bit operations read it, which also take negative colors.
		local color_word = tobit(color) % 2 ^ 32
		for pixel_y = y0, y1 - 1 do
			surface.pixel_row_blender.blend_color_through_mask(pixels, pixel_y * stride + x0, mask, (pixel_y - y) * width + x0 - x, x1 - x0, color_word)
		end
		return
	end
	local color_alpha = get_alpha(color)
	for pixel_y = y0, y1 - 1 do
		local mask_offset = (pixel_y - y) * width - x
		local row_offset = pixel_y * stride
		for pixel_x = x0, x1 - 1 do
			local opacity = mask:get(mask_offset + pixel_x)
			if opacity > 0 then
				-- Doesn't change the opacity if color_alpha is 255.
				opacity = rshift(opacity * color_alpha + 255, 8)
				pixels:set(row_offset + pixel_x, blend_color(pixels:get(row_offset + pixel_x), color, opacity))
			end
		end
	end
end

-- Draws source_pixels[source_row_offset + x] over the surface's pixels[row_offset + x], for x from x0 to x1 - 1. Each
-- argument can have a fraction, as positions and clips can: each index is then cut to a whole number by itself, which the
-- operation on a whole row can't do.
local function composite_pixel_row_source_over(surface, row_offset, source_pixels, source_row_offset, x0, x1)
	--: is(surface, Surface); is(row_offset, Number); is(source_pixels, Pixels); is(source_row_offset, Number); is(x0, Number); is(x1, Number)
	--: returns()
	local pixels = surface.pixels
	if row_offset % 1 == 0 and source_row_offset % 1 == 0 and x0 % 1 == 0 and x1 % 1 == 0 then
		surface.pixel_row_blender.blend_premultiplied_pixels_source_over(pixels, row_offset + x0, source_pixels, source_row_offset + x0, x1 - x0)
	else
		for x = x0, x1 - 1 do pixels:set(row_offset + x, composite_pixel(pixels:get(row_offset + x), source_pixels:get(source_row_offset + x))) end
	end
end

-- x, y: the top left corner, a whole pixel. The image is premultiplied. is_opaque: no pixel is transparent, so that they can be copied.
-- nil: unknown.
function M.draw_image(surface, image_pixels, width, height, x, y, is_opaque)
	--: is(surface, Surface); is(image_pixels, Pixels); is(width, Number); is(height, Number); is(x, Number); is(y, Number)
	--: is(is_opaque, Optional(Boolean))
	--: returns()
	local x0, y0 = max(surface.x0, x), max(surface.y0, y)
	local x1, y1 = min(surface.x1, x + width), min(surface.y1, y + height)
	if x0 >= x1 or y0 >= y1 then return end
	local pixels, stride = surface.pixels, surface.stride
	if is_opaque then
		for pixel_y = y0, y1 - 1 do pixels:copy(pixel_y * stride + x0, image_pixels, (pixel_y - y) * width + x0 - x, x1 - x0) end
		return
	end
	for pixel_y = y0, y1 - 1 do composite_pixel_row_source_over(surface, pixel_y * stride, image_pixels, (pixel_y - y) * width - x, x0, x1) end
end

-- Draws a premultiplied color over a pixel, with a coverage from 0 to 255.
local function composite_with_coverage(pixels, offset, color, coverage_byte)
	--: is(pixels, Pixels)
	--: returns()
	if coverage_byte < 255 then color = mix_pixels(0, color, coverage_byte) end
	if rshift(color, 24) == 255 then pixels:set(offset, color) elseif color ~= 0 then pixels:set(offset, composite_pixel(pixels:get(offset), color)) end
end

-- Fills the covered part of the box with a color, or with a paint. paint_rows: as created by draw.paint, or nil to use
-- `color`.
function M.fill_coverage(surface, coverage, x0, y0, x1, y1, color, paint_rows)
	--: is(surface, Surface); is(coverage, shape_coverages.Coverage); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: is(color, Number); is(paint_rows, Optional(paints.PaintRows))
	--: returns()
	x0, y0, x1, y1 = max(surface.x0, x0), max(surface.y0, y0), min(surface.x1, x1), min(surface.y1, y1)
	local color_alpha = get_alpha(color)
	if x0 >= x1 or y0 >= y1 or not paint_rows and color_alpha == 0 then return end
	local pixels, stride, coverage_row, color_row = surface.pixels, surface.stride, surface.coverage_row, surface.color_row
	for y = y0, y1 - 1 do
		local covered_x0, covered_x1, even_x0, even_x1, even_coverage = coverage:write_row(y, coverage_row, x0, x1)
		local row_offset = y * stride
		if covered_x0 >= covered_x1 then
			-- The row is empty.
		elseif paint_rows then
			paint_rows:write_row(y, color_row, covered_x0, covered_x1)
			-- Copies opaque pixels that are covered completely, which are most of an image.
			local done_x0, done_x1 = covered_x1, covered_x1
			if paint_rows.is_opaque and even_coverage * 255 >= 254.5 and even_x1 > even_x0 then
				done_x0, done_x1 = even_x0, even_x1
				pixels:copy(row_offset + even_x0, color_row, even_x0, even_x1 - even_x0)
			end
			if done_x0 == covered_x1 and even_coverage * 255 >= 254.5 and even_x1 > even_x0 then
				-- They are covered completely, so the coverage isn't needed.
				done_x0, done_x1 = even_x0, even_x1
				composite_pixel_row_source_over(surface, row_offset, color_row, 0, even_x0, even_x1)
			end
			for x = covered_x0, done_x0 - 1 do composite_with_coverage(pixels, row_offset + x, color_row:get(x), floor((x >= even_x0 and x < even_x1 and even_coverage or coverage_row:get(x)) * 255 + 0.5)) end
			for x = done_x1, covered_x1 - 1 do composite_with_coverage(pixels, row_offset + x, color_row:get(x), floor(coverage_row:get(x) * 255 + 0.5)) end
		else
			for x = covered_x0, even_x0 - 1 do
				local opacity = floor(coverage_row:get(x) * color_alpha + 0.5)
				if opacity > 0 then pixels:set(row_offset + x, blend_color(pixels:get(row_offset + x), color, opacity)) end
			end
			local even_opacity = floor(even_coverage * color_alpha + 0.5)
			if even_opacity == 255 then
				pixels:fill(row_offset + even_x0, even_x1 - even_x0, bor(color, 0xff000000))
			elseif even_opacity > 0 then
				for x = row_offset + even_x0, row_offset + even_x1 - 1 do pixels:set(x, blend_color(pixels:get(x), color, even_opacity)) end
			end
			for x = even_x1, covered_x1 - 1 do
				local opacity = floor(coverage_row:get(x) * color_alpha + 0.5)
				if opacity > 0 then pixels:set(row_offset + x, blend_color(pixels:get(row_offset + x), color, opacity)) end
			end
		end
	end
end

-- Groups -----------------------------------------------------------------------

-- Makes the box fully transparent.
function M.clear_rectangle(surface, x0, y0, x1, y1)
	--: is(surface, Surface); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns()
	x0, y0, x1, y1 = max(surface.x0, x0), max(surface.y0, y0), min(surface.x1, x1), min(surface.y1, y1)
	if x0 >= x1 then return end
	for y = y0, y1 - 1 do surface.pixels:fill(y * surface.stride + x0, x1 - x0, 0) end
end

-- Copies to `backdrop` what apply_coverage_since_backdrop needs. The box has to be within the clip.
function M.save_backdrop(surface, backdrop, coverage, opacity, x0, y0, x1, y1)
	--: is(surface, Surface); is(backdrop, Surface); is(coverage, Optional(shape_coverages.Coverage)); is(opacity, Number)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns()
	local pixels, backdrop_pixels = surface.pixels, backdrop.pixels
	for y = y0, y1 - 1 do
		local row_offset, skipped_x0, skipped_x1 = y * surface.stride, x1, x1
		if coverage and opacity >= 1 then
			local _, _, even_x0, even_x1, even_coverage = coverage:write_row(y, surface.coverage_row, x0, x1)
			if even_coverage >= 1 and even_x0 < even_x1 then skipped_x0, skipped_x1 = even_x0, even_x1 end
		end
		if skipped_x0 > x0 then backdrop_pixels:copy(row_offset + x0, pixels, row_offset + x0, skipped_x0 - x0) end
		if x1 > skipped_x1 then backdrop_pixels:copy(row_offset + skipped_x1, pixels, row_offset + skipped_x1, x1 - skipped_x1) end
	end
end

-- Limits what was drawn since save_backdrop, which needs the same arguments, to the coverage and opacity. The result is the same as
-- drawing that on another surface and compositing it.
function M.apply_coverage_since_backdrop(surface, backdrop, coverage, opacity, x0, y0, x1, y1)
	--: is(surface, Surface); is(backdrop, Surface); is(coverage, Optional(shape_coverages.Coverage)); is(opacity, Number)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns()
	local pixels, backdrop_pixels, coverage_row = surface.pixels, backdrop.pixels, surface.coverage_row
	for y = y0, y1 - 1 do
		local row_offset = y * surface.stride
		local covered_x0, covered_x1, even_x0, even_x1, even_coverage = x0, x1, x0, x1, 1
		if coverage then covered_x0, covered_x1, even_x0, even_x1, even_coverage = coverage:write_row(y, coverage_row, x0, x1) end
		if covered_x0 >= covered_x1 then covered_x0, covered_x1, even_x0, even_x1 = x1, x1, x1, x1 end
		if covered_x0 > x0 then pixels:copy(row_offset + x0, backdrop_pixels, row_offset + x0, covered_x0 - x0) end
		if x1 > covered_x1 then pixels:copy(row_offset + covered_x1, backdrop_pixels, row_offset + covered_x1, x1 - covered_x1) end
		for x = covered_x0, even_x0 - 1 do pixels:set(row_offset + x, mix_pixels(backdrop_pixels:get(row_offset + x), pixels:get(row_offset + x), floor(coverage_row:get(x) * opacity * 255 + 0.5))) end
		local even_opacity = floor(even_coverage * opacity * 255 + 0.5)
		if even_opacity < 255 then
			for x = row_offset + even_x0, row_offset + even_x1 - 1 do pixels:set(x, mix_pixels(backdrop_pixels:get(x), pixels:get(x), even_opacity)) end
		end
		for x = even_x1, covered_x1 - 1 do pixels:set(row_offset + x, mix_pixels(backdrop_pixels:get(row_offset + x), pixels:get(row_offset + x), floor(coverage_row:get(x) * opacity * 255 + 0.5))) end
	end
end

-- One color channel of the result, from 0 to 255. The shares say how much of the source alone, of the backdrop alone and of both is
-- visible.
local function compose_channel(source_only_share, source, backdrop_only_share, backdrop, shared_share, blended)
	return floor((source_only_share * source + backdrop_only_share * backdrop + shared_share * max(0, min(1, blended))) * 255 + 0.5)
end

-- Draws a pixel over another one with a blend function (W3C Compositing and Blending 1, sections 5.1 and 9). opacity: from 0 to 1.
local function blend_pixel(destination, source, opacity, blend_channel, blend_colors)
	--: is(blend_channel, Optional(blends.SeparableBlendFunction))
	--: is(blend_colors, Optional(blends.NonSeparableBlendFunction))
	--: returns(Number)
	local source_alpha, backdrop_alpha = rshift(source, 24), rshift(destination, 24)
	if source_alpha == 0 or opacity <= 0 then return destination end
	local source_red, source_green, source_blue = band(rshift(source, 16), 255) / source_alpha, band(rshift(source, 8), 255) / source_alpha, band(source, 255) / source_alpha
	local backdrop_red, backdrop_green, backdrop_blue = 0, 0, 0
	if backdrop_alpha > 0 then backdrop_red, backdrop_green, backdrop_blue = band(rshift(destination, 16), 255) / backdrop_alpha, band(rshift(destination, 8), 255) / backdrop_alpha, band(destination, 255) / backdrop_alpha end
	local red, green, blue = source_red, source_green, source_blue
	if blend_channel then
		red, green, blue = blend_channel(backdrop_red, source_red), blend_channel(backdrop_green, source_green), blend_channel(backdrop_blue, source_blue)
	elseif blend_colors then
		red, green, blue = blend_colors(backdrop_red, backdrop_green, backdrop_blue, source_red, source_green, source_blue)
	end
	local source_opacity, backdrop_opacity = source_alpha / 255 * opacity, backdrop_alpha / 255
	local source_only_share, backdrop_only_share, shared_share = source_opacity * (1 - backdrop_opacity), backdrop_opacity * (1 - source_opacity), source_opacity * backdrop_opacity
	return bor(lshift(floor((source_opacity + backdrop_opacity - source_opacity * backdrop_opacity) * 255 + 0.5), 24), lshift(compose_channel(source_only_share, source_red, backdrop_only_share, backdrop_red, shared_share, red), 16),
		lshift(compose_channel(source_only_share, source_green, backdrop_only_share, backdrop_green, shared_share, green), 8), compose_channel(source_only_share, source_blue, backdrop_only_share, backdrop_blue, shared_share, blue))
end

-- Draws the box of a layer, as get_group_surface returns it, onto the surface. coverage: nil if the layer isn't clipped.
function M.composite_layer(surface, layer, blend_mode, coverage, opacity, x0, y0, x1, y1)
	--: is(surface, Surface); is(layer, Surface); is(blend_mode, blends.BlendMode); is(coverage, Optional(shape_coverages.Coverage))
	--: is(opacity, Number); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns()
	local pixels, layer_pixels, coverage_row = surface.pixels, layer.pixels, surface.coverage_row
	local blend_channel, blend_colors = blends.separable_functions_by_mode[blend_mode], blends.non_separable_functions_by_mode[blend_mode]
	local is_normal = not blend_channel and not blend_colors
	for y = y0, y1 - 1 do
		local row_offset = y * surface.stride
		local covered_x0, covered_x1, even_x0, even_x1, even_coverage = x0, x1, x0, x1, 1
		if coverage then covered_x0, covered_x1, even_x0, even_x1, even_coverage = coverage:write_row(y, coverage_row, x0, x1) end
		for x = covered_x0, covered_x1 - 1 do
			local color = layer_pixels:get(row_offset + x)
			if color ~= 0 then
				local pixel_opacity = (x >= even_x0 and x < even_x1 and even_coverage or coverage_row:get(x)) * opacity
				if is_normal then
					local opacity_byte = floor(pixel_opacity * 255 + 0.5)
					pixels:set(row_offset + x, composite_pixel(pixels:get(row_offset + x), opacity_byte < 255 and mix_pixels(0, color, opacity_byte) or color))
				else
					pixels:set(row_offset + x, blend_pixel(pixels:get(row_offset + x), color, pixel_opacity, blend_channel, blend_colors))
				end
			end
		end
	end
end

-- Draws the cells of a distortion that use this level. pixel_size: 2 calculates one result for two by two pixels.
function M.draw_distorted_level(surface, level_surface, distortion, level_index, pixel_size)
	--: is(surface, Surface); is(level_surface, Surface); is(distortion, distortions.Distortion); is(level_index, Number)
	--: is(pixel_size, Number)
	--: returns()
	local level = distortion.levels[level_index]
	if not level then return end
	local pixels, level_pixels, stride, level_stride, cell_size = surface.pixels, level_surface.pixels, surface.stride, level_surface.stride, distortion.cell_size
	local corner_us, corner_vs, level_index_by_cell, column_count = distortion.corner_us, distortion.corner_vs, distortion.level_index_by_cell, distortion.column_count
	local scale, level_x, level_y, level_width, level_height = level.scale, level.x + 0.5, level.y + 0.5, level.width, level.height
	-- Starts at multiples of pixel_size, so that the result doesn't depend on the clip.
	local x0, x1, y1 = max(level.left, surface.x0 - surface.x0 % pixel_size), min(level.right, surface.x1), min(level.bottom, surface.y1)
	for y = max(level.top, surface.y0 - surface.y0 % pixel_size), y1 - 1, pixel_size do
		local cell_y = (y + pixel_size / 2 - distortion.y) / cell_size
		local row = floor(cell_y)
		local fraction_y = cell_y - row
		for x = x0, x1 - 1, pixel_size do
			local cell_x = (x + pixel_size / 2 - distortion.x) / cell_size
			local column = floor(cell_x)
			if level_index_by_cell[row * column_count + column + 1] == level_index then
				local fraction_x, corner = cell_x - column, row * (column_count + 1) + column + 1
				local corner_below = corner + column_count + 1
				local top_left, top_right, bottom_left, bottom_right = corner_us[corner] or 0, corner_us[corner + 1] or 0, corner_us[corner_below] or 0, corner_us[corner_below + 1] or 0
				local u = top_left + (top_right - top_left) * fraction_x
				u = (u + (bottom_left + (bottom_right - bottom_left) * fraction_x - u) * fraction_y) * scale - level_x
				top_left, top_right, bottom_left, bottom_right = corner_vs[corner] or 0, corner_vs[corner + 1] or 0, corner_vs[corner_below] or 0, corner_vs[corner_below + 1] or 0
				local v = top_left + (top_right - top_left) * fraction_x
				v = (v + (bottom_left + (bottom_right - bottom_left) * fraction_x - v) * fraction_y) * scale - level_y
				-- In steps of 1/256, so that what isn't distorted stays as sharp as it was.
				u, v = floor(u * 256 + 0.5), floor(v * 256 + 0.5)
				local whole_u, whole_v = rshift(u, 8), rshift(v, 8)
				-- The level's margin is transparent, as is everything outside of it.
				if u >= 0 and v >= 0 and whole_u + 1 < level_width and whole_v + 1 < level_height then
					local offset, weight_u, weight_v = whole_v * level_stride + whole_u, band(u, 255), band(v, 255)
					local color00, color10, color01, color11 = level_pixels:get(offset), level_pixels:get(offset + 1), level_pixels:get(offset + level_stride), level_pixels:get(offset + level_stride + 1)
					local red_blue_top = band(rshift(band(color00, 0xff00ff) * (256 - weight_u) + band(color10, 0xff00ff) * weight_u, 8), 0xff00ff)
					local red_blue_bottom = band(rshift(band(color01, 0xff00ff) * (256 - weight_u) + band(color11, 0xff00ff) * weight_u, 8), 0xff00ff)
					local alpha_green_top = band(rshift(band(rshift(color00, 8), 0xff00ff) * (256 - weight_u) + band(rshift(color10, 8), 0xff00ff) * weight_u, 8), 0xff00ff)
					local alpha_green_bottom = band(rshift(band(rshift(color01, 8), 0xff00ff) * (256 - weight_u) + band(rshift(color11, 8), 0xff00ff) * weight_u, 8), 0xff00ff)
					local color = bor(band(rshift(red_blue_top * (256 - weight_v) + red_blue_bottom * weight_v, 8), 0xff00ff), band(alpha_green_top * (256 - weight_v) + alpha_green_bottom * weight_v, 0xff00ff00))
					if color ~= 0 then
						if pixel_size == 1 then pixels:set(y * stride + x, composite_pixel(pixels:get(y * stride + x), color))
						else
							for pixel_y = max(y, surface.y0), min(y + pixel_size, y1) - 1 do
								for pixel_x = max(x, surface.x0), min(x + pixel_size, x1) - 1 do pixels:set(pixel_y * stride + pixel_x, composite_pixel(pixels:get(pixel_y * stride + pixel_x), color)) end
							end
						end
					end
				end
			end
		end
	end
end

-- Filters (draw.filter) -----------------------------------------------------------------------------------------------

-- Calculates pixels x0 to x1 of row y of a filter pass, and writes them to target_row from target_offset on. source_surface: the result of
-- the previous pass, whose first pixel is the corner of source_area.
local function write_filter_row(target_row, target_offset, source_surface, source_area, pass, y, x0, x1)
	--: is(target_row, Pixels); is(target_offset, Number); is(source_surface, Surface); is(source_area, filters.FilterImageArea)
	--: is(pass, FilterPass); is(y, Number); is(x0, Number); is(x1, Number)
	--: returns()
	local pixels, stride, samples, source_pixels_per_pixel, sampling_bounds = source_surface.pixels, source_surface.stride, pass.samples, pass.source_pixels_per_pixel, pass.sampling_bounds
	-- The first and last pixel that a sample may use, relative to source_area.
	local left, top = max(0, floor(sampling_bounds.x0) - source_area.x), max(0, floor(sampling_bounds.y0) - source_area.y)
	local right, bottom = max(left, min(source_area.width, ceil(sampling_bounds.x1) - source_area.x) - 1), max(top, min(source_area.height, ceil(sampling_bounds.y1) - source_area.y) - 1)
	local has_whole_offsets = source_pixels_per_pixel == 1
	for sample_index = 1, #samples, 3 do has_whole_offsets = has_whole_offsets and (samples[sample_index] or 0) % 1 == 0 and (samples[sample_index + 1] or 0) % 1 == 0 end
	for x = x0, x1 - 1 do
		local alpha_sum, red, green, blue = 0, 0, 0, 0
		if has_whole_offsets then
			local u, v = x - source_area.x, y - source_area.y
			for sample_index = 1, #samples, 3 do
				local weight = samples[sample_index + 2] or 0
				local color = pixels:get(max(top, min(bottom, v + (samples[sample_index + 1] or 0))) * stride + max(left, min(right, u + (samples[sample_index] or 0))))
				alpha_sum, red, green, blue = alpha_sum + rshift(color, 24) * weight, red + band(rshift(color, 16), 255) * weight, green + band(rshift(color, 8), 255) * weight, blue + band(color, 255) * weight
			end
		else
			local u, v = (x + 0.5) * source_pixels_per_pixel - source_area.x - 0.5, (y + 0.5) * source_pixels_per_pixel - source_area.y - 0.5
			for sample_index = 1, #samples, 3 do
				local sample_u, sample_v, weight = max(left, min(right, u + (samples[sample_index] or 0))), max(top, min(bottom, v + (samples[sample_index + 1] or 0))), samples[sample_index + 2] or 0
				local whole_u, whole_v = floor(sample_u), floor(sample_v)
				local fraction_u, fraction_v, offset = sample_u - whole_u, sample_v - whole_v, whole_v * stride + whole_u
				local right_step, down_step = whole_u < right and 1 or 0, whole_v < bottom and stride or 0
				local color00, color10, color01, color11 = pixels:get(offset), pixels:get(offset + right_step), pixels:get(offset + down_step), pixels:get(offset + down_step + right_step)
				local weight00, weight10, weight01, weight11 = (1 - fraction_u) * (1 - fraction_v) * weight, fraction_u * (1 - fraction_v) * weight, (1 - fraction_u) * fraction_v * weight, fraction_u * fraction_v * weight
				alpha_sum = alpha_sum + rshift(color00, 24) * weight00 + rshift(color10, 24) * weight10 + rshift(color01, 24) * weight01 + rshift(color11, 24) * weight11
				red = red + band(rshift(color00, 16), 255) * weight00 + band(rshift(color10, 16), 255) * weight10 + band(rshift(color01, 16), 255) * weight01 + band(rshift(color11, 16), 255) * weight11
				green = green + band(rshift(color00, 8), 255) * weight00 + band(rshift(color10, 8), 255) * weight10 + band(rshift(color01, 8), 255) * weight01 + band(rshift(color11, 8), 255) * weight11
				blue = blue + band(color00, 255) * weight00 + band(color10, 255) * weight10 + band(color01, 255) * weight01 + band(color11, 255) * weight11
			end
		end
		target_row:set(target_offset + x - x0, bor(lshift(floor(alpha_sum + 0.5), 24), lshift(floor(red + 0.5), 16), lshift(floor(green + 0.5), 8), floor(blue + 0.5)))
	end
end

-- Writes the result of a pass to the top left corner of a surface.
function M.draw_filter_pass(surface, source_surface, source_area, pass)
	--: is(surface, Surface); is(source_surface, Surface); is(source_area, filters.FilterImageArea); is(pass, FilterPass)
	--: returns()
	local output_area = pass.output_area
	for y = 0, output_area.height - 1 do write_filter_row(surface.pixels, y * surface.stride, source_surface, source_area, pass, output_area.y + y, output_area.x, output_area.x + output_area.width) end
end

local function clamp_to_unit(value) return max(0, min(1, value)) end

-- Returns the noise of a pixel, from -0.5 to 0.5. data/shaders/item.frag has to calculate the same.
local function calculate_noise(x, y)
	local seed = (x * 1619 + y * 31337) % 65536
	return floor((seed * seed * 15731 + seed * 789221 + 1376312589) % 2 ^ 32 / 65536) % 256 / 255 - 0.5
end

-- Draws the result of the last pass over the surface, after applying the plan's color changes and noise to it.
function M.draw_last_filter_pass(surface, source_surface, source_area, pass, plan, x0, y0, x1, y1)
	--: is(surface, Surface); is(source_surface, Surface); is(source_area, filters.FilterImageArea); is(pass, FilterPass)
	--: is(plan, FilterPlan)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns()
	local pixels, color_row, color, noise = surface.pixels, surface.color_row, plan.color, plan.noise
	for y = max(y0, surface.y0), min(y1, surface.y1) - 1 do
		local drawn_x0, drawn_x1 = max(x0, surface.x0), min(x1, surface.x1)
		write_filter_row(color_row, drawn_x0, source_surface, source_area, pass, y, drawn_x0, drawn_x1)
		for x = drawn_x0, drawn_x1 - 1 do
			local pixel = color_row:get(x)
			local alpha = rshift(pixel, 24)
			if alpha > 0 and (color or noise) then
				local red, green, blue = band(rshift(pixel, 16), 255) / alpha, band(rshift(pixel, 8), 255) / alpha, band(pixel, 255) / alpha
				if color then
					-- In the same order and with the same limits as CSS's filter functions.
					local brightness, contrast = color.brightness, color.contrast
					red, green, blue = clamp_to_unit((clamp_to_unit(red * brightness) - 0.5) * contrast + 0.5), clamp_to_unit((clamp_to_unit(green * brightness) - 0.5) * contrast + 0.5), clamp_to_unit((clamp_to_unit(blue * brightness) - 0.5) * contrast + 0.5)
					local gray, saturation = 0.2126 * red + 0.7152 * green + 0.0722 * blue, color.saturation
					red, green, blue = clamp_to_unit(gray + (red - gray) * saturation), clamp_to_unit(gray + (green - gray) * saturation), clamp_to_unit(gray + (blue - gray) * saturation)
				end
				if noise then
					local noise_offset = calculate_noise(x - plan.noise_origin_x, y - plan.noise_origin_y) * noise.peak_to_peak_amplitude
					red, green, blue = clamp_to_unit(red + noise_offset), clamp_to_unit(green + noise_offset), clamp_to_unit(blue + noise_offset)
				end
				pixel = bor(lshift(alpha, 24), lshift(floor(red * alpha + 0.5), 16), lshift(floor(green * alpha + 0.5), 8), floor(blue * alpha + 0.5))
			end
			if alpha > 0 then pixels:set(y * surface.stride + x, composite_pixel(pixels:get(y * surface.stride + x), pixel)) end
		end
	end
end

return M
