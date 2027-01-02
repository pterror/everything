-- Implements draw.painter's interface for surfaces in memory (draw.raster).
local distortions = require("draw.distortion")
local filters = require("draw.filter")
local glyph_rasterizers = require("text.glyph_rasterizer")
local paints = require("draw.paint")
local harfbuzz = require("text.harfbuzz")
local memories = require("bind.memory")
local painters = require("draw.painter")
local raster = require("draw.raster")
local resampled_images = require("draw.resampled_image")
local shape_coverages = require("draw.shape_coverage")

--: local Affine = harfbuzz.AffineTransform
--: local Painter = painters.Painter

local M = {}

local CpuPainter = {}
CpuPainter.__index = CpuPainter

-- The painter of this surface, with the surface's clip. There is one for each surface: a frame draws each list once for each rectangle that
-- changed, and mostly draws nothing.
function M.get_surface_painter(surface)
	--: is(surface, raster.Surface)
	--: returns(Painter)
	local surface_painter = surface.painter
	if not surface_painter then
		surface_painter = setmetatable({
			surface = surface, x0 = surface.x0, y0 = surface.y0, x1 = surface.x1, y1 = surface.y1, width = surface.width,
			coverage_factory = surface.coverage_factory, is_slow_at_distortion = true, is_content_moving = false,
			is_content_resizing_or_rotating = false,
		}, CpuPainter)
	end
	surface_painter.x0, surface_painter.y0, surface_painter.x1, surface_painter.y1 = surface.x0, surface.y0, surface.x1, surface.y1
	surface.painter = surface_painter
	return surface_painter
end

-- Draws content on another surface, as part of what this painter draws.
function CpuPainter:draw_on_other_surface(surface, draw)
	--: is(surface, raster.Surface); is(draw, Function({ Painter }, {}))
	--: returns()
	local other = M.get_surface_painter(surface)
	other.is_content_moving, other.is_content_resizing_or_rotating = self.is_content_moving, self.is_content_resizing_or_rotating
	draw(other)
	other.is_content_moving, other.is_content_resizing_or_rotating = false, false
end

function CpuPainter:draw_movable_group(_, _, to_device, placement_at_rest, _, _, _, _, draw_contents)
	--: is(to_device, Affine); is(placement_at_rest, Optional(painters.ContentPlacement)); is(draw_contents, painters.DrawContent)
	--: returns()
	local placement = placement_at_rest or { to_device = to_device, pixel_alignment = nil } --: is(placement, painters.ContentPlacement)
	draw_contents(self, placement)
end

function CpuPainter:clip(x0, y0, x1, y1)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns()
	local surface = self.surface
	raster.set_clip(surface, x0, y0, x1, y1)
	self.x0, self.y0, self.x1, self.y1 = surface.x0, surface.y0, surface.x1, surface.y1
end

function CpuPainter:fill(x, y, width, height, color)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(color, Number)
	--: returns()
	raster.fill_rectangle(self.surface, x, y, width, height, color)
end

function CpuPainter:round_rect(x, y, width, height, radius, fill_color, border_width, border_color)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(radius, Number)
	--: is(fill_color, Optional(Number)); is(border_width, Number); is(border_color, Optional(Number))
	--: returns()
	raster.draw_rounded_rectangle(self.surface, x, y, width, height, radius, fill_color, border_width, border_color)
end

function CpuPainter:stroke(points, line_width, color)
	--: is(points, List(Number)); is(line_width, Number); is(color, Number)
	--: returns()
	raster.draw_polyline(self.surface, points, line_width, color)
end

function CpuPainter:mask(glyph_image, x, y, color)
	--: is(glyph_image, glyph_rasterizers.GlyphBitmap); is(x, Number); is(y, Number); is(color, Number)
	--: returns()
	if glyph_image.alpha then raster.draw_mask(self.surface, glyph_image.alpha, glyph_image.width, glyph_image.height, x, y, color) end
end

function CpuPainter:image(pixels, width, height, x, y, is_opaque)
	--: is(pixels, memories.UInt32s); is(width, Number); is(height, Number); is(x, Number); is(y, Number)
	--: is(is_opaque, Optional(Boolean))
	--: returns()
	raster.draw_image(self.surface, pixels, width, height, x, y, is_opaque)
end

function CpuPainter:fill_coverage_with_color(coverage, color)
	--: is(coverage, shape_coverages.Coverage); is(color, Number)
	--: returns()
	raster.fill_coverage(self.surface, coverage, self.x0, self.y0, self.x1, self.y1, color, nil)
end

function CpuPainter:fill_coverage_with_paint(coverage, paint, from_device)
	--: is(coverage, shape_coverages.Coverage); is(paint, paints.Paint); is(from_device, Affine)
	--: returns()
	local surface = self.surface
	local region = {
		x0 = self.x0, y0 = self.y0, x1 = self.x1, y1 = self.y1, left = 0, top = 0, right = surface.width, bottom = surface.height,
		is_content_moving = self.is_content_moving, is_content_resizing_or_rotating = self.is_content_resizing_or_rotating,
		deferred_render_tasks = surface.deferred_render_tasks,
	}
	--: is(region, resampled_images.PaintRegion)
	local paint_rows = raster.get_paint_renderer(surface):create_rows(paint, from_device, region)
	if paint_rows then raster.fill_coverage(surface, coverage, self.x0, self.y0, self.x1, self.y1, 0, paint_rows) end
end

function CpuPainter:draw_composited_group(options, draw_contents)
	--: is(options, painters.CompositingOptions); is(draw_contents, Function({ Painter }, {}))
	--: returns()
	local surface, clip_coverage, opacity = self.surface, options.clip_coverage, options.opacity
	local x0, y0, x1, y1 = self.x0, self.y0, self.x1, self.y1
	local content_replaces_backdrop = options.content_replaces_backdrop
	if options.blend_mode == "normal" and not options.is_isolated then
		if not clip_coverage and opacity >= 1 and not content_replaces_backdrop then return draw_contents(self) end
		local backdrop = raster.get_group_surface(surface, options.nesting_depth)
		raster.save_backdrop(surface, backdrop, clip_coverage, opacity, x0, y0, x1, y1)
		if content_replaces_backdrop then raster.clear_rectangle(surface, x0, y0, x1, y1) end
		draw_contents(self)
		raster.apply_coverage_since_backdrop(surface, backdrop, clip_coverage, opacity, x0, y0, x1, y1)
	else
		local layer = raster.get_group_surface(surface, options.nesting_depth)
		raster.set_clip(layer, x0, y0, x1, y1)
		raster.clear_rectangle(layer, x0, y0, x1, y1)
		layer.deferred_render_tasks = surface.deferred_render_tasks
		self:draw_on_other_surface(layer, draw_contents)
		raster.composite_layer(surface, layer, options.blend_mode, clip_coverage, opacity, x0, y0, x1, y1)
	end
end

function CpuPainter:draw_distorted_group(distortion_plan, is_coarse, draw_contents)
	--: is(distortion_plan, distortions.Distortion); is(is_coarse, Boolean)
	--: is(draw_contents, Function({ Painter, distortions.DistortionLevel }, {}))
	--: returns()
	local surface = self.surface
	for index, level in ipairs(distortion_plan.levels) do
		local level_surface = raster.get_level_surface(surface, level.width, level.height)
		raster.set_clip(level_surface, 0, 0, level.width, level.height)
		raster.clear_rectangle(level_surface, 0, 0, level.width, level.height)
		self:draw_on_other_surface(level_surface, function(level_painter) draw_contents(level_painter, level) end)
		raster.draw_distorted_level(surface, level_surface, distortion_plan, index, is_coarse and 2 or 1)
	end
end

function CpuPainter:draw_filtered_group(filter_plan, x0, y0, x1, y1, draw_contents)
	--: is(filter_plan, filters.FilterPlan); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: is(draw_contents, Function({ Painter }, {}))
	--: returns()
	local surface, content_area, passes = self.surface, filter_plan.content_area, filter_plan.passes
	local width, height = content_area.width, content_area.height
	for index = 1, #passes - 1 do
		local pass = passes[index]
		if pass then width, height = math.max(width, pass.output_area.width), math.max(height, pass.output_area.height) end
	end
	-- The passes read one of two surfaces and write the other in turns.
	local source_surface = raster.get_level_surface(surface, width, height)
	raster.set_clip(source_surface, 0, 0, content_area.width, content_area.height)
	raster.clear_rectangle(source_surface, 0, 0, content_area.width, content_area.height)
	self:draw_on_other_surface(source_surface, draw_contents)
	local source_area, target_surface = content_area, #passes > 1 and raster.get_level_surface(source_surface, width, height) or source_surface
	for index, pass in ipairs(passes) do
		if index < #passes then
			raster.draw_filter_pass(target_surface, source_surface, source_area, pass)
			source_surface, target_surface, source_area = target_surface, source_surface, pass.output_area
		else raster.draw_last_filter_pass(surface, source_surface, source_area, pass, filter_plan, x0, y0, x1, y1) end
	end
end

--: extends(CpuPainter, Painter)

return M
