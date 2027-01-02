-- The interface that draw.display_list draws with. draw.cpu_painter implements it for surfaces in memory, and draw.gpu_painter for the
-- graphics card. Both get the same calls in device pixels, so that positions are only calculated in draw.display_list and draw.shape.
local blends = require("draw.blend")
local distortions = require("draw.distortion")
local filters = require("draw.filter")
local glyph_rasterizers = require("text.glyph_rasterizer")
local paints = require("draw.paint")
local harfbuzz = require("text.harfbuzz")
local memories = require("bind.memory")
local movable_groups = require("draw.movable_group")
local shape_coverages = require("draw.shape_coverage")

--: local Affine = harfbuzz.AffineTransform
--: local Coverage = shape_coverages.Coverage
-- For aligning boxes to whole pixels: the origin in logical pixels, and the number of device pixels per logical pixel.
--: PixelAlignment = { origin_x = Number, origin_y = Number, scale = Number }
-- to_device: from the content's coordinates to device pixels. pixel_alignment: nil if boxes aren't aligned to whole pixels.
--: ContentPlacement = { to_device = Affine, pixel_alignment = Optional(PixelAlignment) }
-- A table that is the same one as long as the content is.
--: ContentIdentity = { discriminator = "content_identity" }
--: DrawContent = Function({ Painter, ContentPlacement }, {})
-- clip_coverage: nil if the group isn't clipped to a shape.
-- is_isolated: the content only blends with itself.
-- blends_with_backdrop: the content blends with what is behind the group, although the group is clipped or translucent.
-- content_replaces_backdrop: the content takes the place of what is behind the group, as far as clip_coverage and opacity reach, instead of
--   being drawn over it. Where it draws nothing, that leaves less of what was there.
-- nesting_depth: the number of groups around the content, including this one.
--: CompositingOptions = {
--:   clip_coverage = Optional(Coverage), opacity = Number, blend_mode = blends.BlendMode, is_isolated = Boolean, blends_with_backdrop = Boolean,
--:   content_replaces_backdrop = Boolean, nesting_depth = Number,
--: }
-- x0, y0, x1, y1: the clip, in whole pixels. Everything is only drawn within it.
-- width: of the target.
-- is_slow_at_distortion: whether distorting many pixels takes too long for every frame.
-- is_content_moving, is_content_resizing_or_rotating: whether what is drawn now is in a movable group of which this is true.
--
-- clip(x0, y0, x1, y1): sets the clip. It's limited to the target.
-- fill(x, y, width, height, color)
-- round_rect(x, y, width, height, radius, fill_color, border_width, border_color)
-- stroke(points, line_width, color): a polyline through { x, y, x, y, ... }.
-- mask(glyph_image, x, y, color), image(pixels, width, height, x, y, is_opaque): the top left corner is at a whole pixel.
--   is_opaque: no pixel is transparent, which makes it faster. nil: unknown.
-- fill_coverage_with_paint(coverage, paint, from_device): from_device converts device pixels to the paint's coordinates.
-- draw_composited_group(options, draw_contents)
-- draw_distorted_group(distortion, is_coarse, draw_contents): calls draw_contents for each level of the distortion, with a painter on which
--   the level's first pixel is at 0, 0. is_coarse: one result for two by two pixels is enough.
-- draw_filtered_group(filter_plan, x0, y0, x1, y1, draw_contents): the box is the one that the plan was made for. draw_contents gets a
--   painter on which the first pixel of the plan's content_area is at 0, 0.
-- draw_movable_group(movable, content_identity, to_device, placement_at_rest, x0, y0, x1, y1, draw_contents): a painter can draw the
--   content at another placement, cache the result, and show it transformed. to_device: where it's now. placement_at_rest: nil while
--   it's moving. x0, y0, x1, y1: its bounds, in its own coordinates.
--: Painter = {
--:   x0 = Number, y0 = Number, x1 = Number, y1 = Number, width = Number, coverage_factory = shape_coverages.CoverageFactory,
--:   is_slow_at_distortion = Boolean, is_content_moving = Boolean, is_content_resizing_or_rotating = Boolean,
--:   clip = Method({ Number, Number, Number, Number }, {}),
--:   fill = Method({ Number, Number, Number, Number, Number }, {}),
--:   round_rect = Method({ Number, Number, Number, Number, Number, Optional(Number), Number, Optional(Number) }, {}),
--:   stroke = Method({ List(Number), Number, Number }, {}),
--:   mask = Method({ glyph_rasterizers.GlyphBitmap, Number, Number, Number }, {}),
--:   image = Method({ memories.UInt32s, Number, Number, Number, Number, Optional(Boolean) }, {}),
--:   fill_coverage_with_color = Method({ Coverage, Number }, {}),
--:   fill_coverage_with_paint = Method({ Coverage, paints.Paint, Affine }, {}),
--:   draw_composited_group = Method({ CompositingOptions, Function({ Painter }, {}) }, {}),
--:   draw_distorted_group = Method({ distortions.Distortion, Boolean, Function({ Painter, distortions.DistortionLevel }, {}) }, {}),
--:   draw_filtered_group = Method({ filters.FilterPlan, Number, Number, Number, Number, Function({ Painter }, {}) }, {}),
--:   draw_movable_group = Method({
--:     movable_groups.MovableTransform, ContentIdentity, Affine, Optional(ContentPlacement), Number, Number, Number, Number, DrawContent,
--:   }, {}),
--: }

return {}
