-- Display lists: recorded drawing operations in logical pixels, which are drawn at any origin and scale. A list knows the bounds of what it
-- draws, so it can be compared with the parts of the screen that need to be redrawn, and operations outside of the clip are skipped.
--
-- Colors are 0xAARRGGBB, not premultiplied. x0, y0, x1, y1 are the bounds of an operation or a list.
local affines = require("draw.affine")
local distortions = require("draw.distortion")
local blends = require("draw.blend")
local bounding_box_indexes = require("draw.bounding_box_index")
local fonts = require("text.fonts")
local glyph_rasterizers = require("text.glyph_rasterizer")
local filters = require("draw.filter")
local glyph_images = require("text.glyphs")
local layouts = require("text.layout")
local cpu_painters = require("draw.cpu_painter")
local painters = require("draw.painter")
local pixel_images = require("draw.pixel_image")
local raster = require("draw.raster")
local harfbuzz = require("text.harfbuzz")
local movable_groups = require("draw.movable_group")
local shape_coverages = require("draw.shape_coverage")
local paints = require("draw.paint")
local shapes = require("draw.shape")

local floor, ceil, min, max, huge = math.floor, math.ceil, math.min, math.max, math.huge
local sin, cos, abs, sqrt = math.sin, math.cos, math.abs, math.sqrt

--: RecordableTextLayout = { size = Number, lines = List(layouts.Line), get_ink_box = Method({}, { fonts.InkBox }) }
--: WithFontSize = { size = Number }
--: extends(layouts.TextLayout, WithFontSize)
--: LogicalRect = { x = Number, y = Number, width = Number, height = Number }
-- Text within these rectangles has another color, such as for selections. They're relative to the position of the text.
--: TextColorOverride = { color = Number, recolored_rects = List(LogicalRect) }
-- An outline around letters that keeps them readable on any background. width_em: its width, relative to the text size.
--: Halo = { color = Number, width_em = Number }
--: local ColoredRange = layouts.ColoredRange
--: local GlyphImages = glyph_images.GlyphImages
--: local Affine = harfbuzz.AffineTransform
--: local Painter = painters.Painter
--: ColorOrPaint = OneOf(Number, paints.Paint)

--: FillOperation = {
--:   discriminator = "fill", x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   x = Number, y = Number, width = Number, height = Number, color = Number,
--: }
--: RoundedRectangleOperation = {
--:   discriminator = "round_rect", x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   x = Number, y = Number, width = Number, height = Number, corner_radius = Number, fill_color = Optional(Number), border_width = Number,
--:   border_color = Optional(Number),
--: }
--: StrokeOperation = {
--:   discriminator = "stroke", x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   points = List(Number), line_width = Number, color = Number,
--: }
--: TextOperation = {
--:   discriminator = "text", x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   layout = RecordableTextLayout, x = Number, y = Number, color = Number, color_override = Optional(TextColorOverride),
--:   halo = Optional(Halo),
--: }
-- size: the font size of the layout that the line is from.
--: TextLineOperation = {
--:   discriminator = "text_line", x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   size = Number, line = layouts.DrawableLine, x = Number, y = Number, color = Number, color_override = Optional(TextColorOverride),
--:   colors = Optional(List(ColoredRange)), halo = Optional(Halo),
--: }
--: ImageOperation = {
--:   discriminator = "image", x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   image = pixel_images.PixelImage, x = Number, y = Number, is_opaque = Boolean,
--: }
--: ShapeOperation = {
--:   discriminator = "shape", x0 = Number, y0 = Number, x1 = Number, y1 = Number, shape = shapes.Shape, paint = ColorOrPaint,
--: }
-- has_blending: something in the group blends with what is behind it.
-- blends_with_backdrop: that includes what is behind the group.
-- is_alpha_reduction: its content replaces the backdrop (draw.painter's content_replaces_backdrop) instead of being drawn over it. nil: false.
-- movable: the bounds are unlimited if there is one.
--: GroupOperation = {
--:   discriminator = "group", x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   contents = DisplayListContent, has_blending = Boolean, blends_with_backdrop = Boolean, is_alpha_reduction = Optional(Boolean), translation_x = Number, translation_y = Number,
--:   transform = Optional(Affine), movable = Optional(movable_groups.MovableTransform), opacity = Number, blend_mode = blends.BlendMode,
--:   clip_shape = Optional(shapes.Shape), content_identity = painters.ContentIdentity,
--: }
--: DistortedGroupOperation = {
--:   discriminator = "distorted_group", x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   contents = DisplayListContent, map_to_source = distortions.MapToSource, is_moving = Boolean,
--: }
--: FilteredGroupOperation = {
--:   discriminator = "filtered_group", x0 = Number, y0 = Number, x1 = Number, y1 = Number,
--:   contents = DisplayListContent, filter = filters.ImageFilter, content_rect = LogicalRect,
--: }
--: DrawingOperation = OneOf(
--:   FillOperation, RoundedRectangleOperation, StrokeOperation, TextOperation, TextLineOperation, ImageOperation, ShapeOperation,
--:   GroupOperation, DistortedGroupOperation, FilteredGroupOperation)
--: local BoundingBox = bounding_box_indexes.BoundingBox
--: extends(FillOperation, BoundingBox); extends(RoundedRectangleOperation, BoundingBox); extends(StrokeOperation, BoundingBox)
--: extends(TextOperation, BoundingBox); extends(TextLineOperation, BoundingBox); extends(ImageOperation, BoundingBox)
--: extends(ShapeOperation, BoundingBox); extends(GroupOperation, BoundingBox); extends(DistortedGroupOperation, BoundingBox)
--: extends(FilteredGroupOperation, BoundingBox)
-- What a list contains, shared by all lists that it was added to.
-- is_closed: nothing can be added anymore.
-- identity: for painters that cache the rendered content.
-- bounding_boxes: nil: the list has few operations, or wasn't drawn yet.
-- has_opaque_image: also in the lists that it contains.
--: DisplayListContent = {
--:   operations = List(DrawingOperation), x0 = Number, y0 = Number, x1 = Number, y1 = Number, is_closed = Boolean,
--:   identity = painters.ContentIdentity, bounding_boxes = Optional(bounding_box_indexes.BoundingBoxIndex), has_opaque_image = Boolean,
--: }

-- How a list is added to another one. Each of these can be missing. They're applied in this order:
-- clip_shape or clip_rect: only what is inside of it is drawn. Only one of them is possible.
-- opacity: from 0 to 1.
-- blend_mode: how the whole group is mixed with what is behind it. nil: "normal".
-- transform or movable: only one of them is possible. A movable can be changed later, without a new list. Whoever displays the list has to
--   be notified then.
-- translation_x, translation_y: unlike with a transform, boxes are still aligned to whole device pixels.
--: GroupOptions = {
--:   clip_shape = Optional(shapes.Shape), clip_rect = Optional(LogicalRect), opacity = Optional(Number),
--:   blend_mode = Optional(blends.BlendMode), transform = Optional(Affine), movable = Optional(movable_groups.MovableTransform),
--:   translation_x = Optional(Number), translation_y = Optional(Number),
--: }

local M = {}

local image_by_glyph_image = weak_map()
--: is(image_by_glyph_image, Map(glyph_rasterizers.GlyphBitmap, pixel_images.PixelImage))

-- Larger than any screen.
local UNLIMITED_EXTENT = 1e7
-- In device pixels. Larger distorted groups are drawn at half resolution while they're moving, by painters that are slow at it.
local MIN_PIXELS_FOR_COARSE_DISTORTION = 400 * 400
local MIN_OPERATIONS_FOR_INDEX = 48

local function create_empty_content()
	--: returns(DisplayListContent)
	local operations = {}
	--: is(operations, List(DrawingOperation))
	return { operations = operations, x0 = huge, y0 = huge, x1 = -huge, y1 = -huge, is_closed = false, identity = { discriminator = "content_identity" }, bounding_boxes = nil, has_opaque_image = false }
end

local DisplayList = {}
DisplayList.__index = DisplayList

function M.new()
	--: returns(DisplayList)
	local contents = create_empty_content()
	return setmetatable({ contents = contents, operations = contents.operations, x0 = huge, y0 = huge, x1 = -huge, y1 = -huge, has_blending = false }, DisplayList)
end

-- Returns the two ends x0, y0, x1, y1 of a gradient through a box, as CSS defines them for linear-gradient(). angle: in radians, clockwise.
-- 0 is up.
function M.calculate_css_gradient_line(x, y, width, height, angle)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(angle, Number)
	--: returns(Number, Number, Number, Number)
	local sine, cosine = sin(angle), cos(angle)
	local half_length = (abs(width * sine) + abs(height * cosine)) / 2
	return x + width / 2 - sine * half_length, y + height / 2 + cosine * half_length, x + width / 2 + sine * half_length, y + height / 2 - cosine * half_length
end

-- Returns the transformation that scales, and then rotates by an angle in radians, clockwise, around the point x, y.
function M.create_rotation_scale_affine(x, y, angle, scale_x, scale_y)
	--: is(x, Number); is(y, Number); is(angle, Number); is(scale_x, Number); is(scale_y, Number)
	--: returns(Affine)
	local sine, cosine = sin(angle), cos(angle)
	local a, b, c, d = cosine * scale_x, sine * scale_x, -sine * scale_y, cosine * scale_y
	return { a = a, b = b, c = c, d = d, e = x - a * x - c * y, f = y - b * x - d * y }
end

-- After this, the list can't be changed anymore.
local function close_content(self)
	--: is(self, DisplayList)
	--: returns(DisplayListContent)
	local content = self.contents
	if not content.is_closed then content.is_closed, content.x0, content.y0, content.x1, content.y1 = true, self.x0, self.y0, self.x1, self.y1 end
	return content
end

local function add_operation(self, operation)
	--: is(self, DisplayList)
	--: is(operation, DrawingOperation)
	--: returns()
	if self.contents.is_closed then error("a list that was drawn or is in another one can't be added to", 0) end
	self.operations[#self.operations + 1] = operation
	self.x0, self.y0 = min(self.x0, operation.x0), min(self.y0, operation.y0)
	self.x1, self.y1 = max(self.x1, operation.x1), max(self.y1, operation.y1)
end

-- Recording -------------------------------------------------------------

function DisplayList:fill(x, y, width, height, color)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(color, Number)
	--: returns()
	if width <= 0 or height <= 0 then return end
	add_operation(self, { discriminator = "fill", x0 = x, y0 = y, x1 = x + width, y1 = y + height, x = x, y = y, width = width, height = height, color = color })
end

-- The border is inside the rectangle. fill_color, border_color: nil: not drawn.
function DisplayList:round_rect(x, y, width, height, corner_radius, fill_color, border_width, border_color)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(corner_radius, Number); is(fill_color, Optional(Number))
	--: is(border_width, Optional(Number)); is(border_color, Optional(Number))
	--: returns()
	if width <= 0 or height <= 0 then return end
	add_operation(self, { discriminator = "round_rect", x0 = x, y0 = y, x1 = x + width, y1 = y + height, x = x, y = y, width = width, height = height,
		corner_radius = corner_radius, fill_color = fill_color, border_width = border_width or 0, border_color = border_color })
end

-- Draws a polyline with round joins and ends. points: x, y, x, y, ...
function DisplayList:stroke(points, line_width, color)
	--: is(points, List(Number)); is(line_width, Number); is(color, Number)
	--: returns()
	local x0, y0, x1, y1 = huge, huge, -huge, -huge
	for index, value in ipairs(points) do
		if index % 2 == 1 then
			x0, x1 = min(x0, value), max(x1, value)
		else
			y0, y1 = min(y0, value), max(y1, value)
		end
	end
	if x0 > x1 then return end
	add_operation(self, { discriminator = "stroke", x0 = x0 - line_width / 2, y0 = y0 - line_width / 2, x1 = x1 + line_width / 2, y1 = y1 + line_width / 2,
		points = points, line_width = line_width, color = color })
end

-- In logical pixels. At small scales, a halo is drawn wider than its width_em.
local function calculate_halo_reach(halo, size)
	--: is(halo, Optional(Halo)); is(size, Number)
	--: returns(Number)
	return halo and halo.width_em * size * 1.5 + 2 or 0
end

-- x, y: the top left corner of the layout. The halo isn't drawn while the text is rotated or skewed.
function DisplayList:text(layout, x, y, color, color_override, halo)
	--: is(layout, RecordableTextLayout); is(x, Number); is(y, Number); is(color, Number)
	--: is(color_override, Optional(TextColorOverride)); is(halo, Optional(Halo))
	--: returns()
	local ink, halo_reach = layout:get_ink_box(), calculate_halo_reach(halo, layout.size)
	if ink.x0 > ink.x1 then return end
	add_operation(self, { discriminator = "text", x0 = x + ink.x0 - halo_reach, y0 = y + ink.y0 - halo_reach, x1 = x + ink.x1 + halo_reach, y1 = y + ink.y1 + halo_reach,
		layout = layout, x = x, y = y, color = color, color_override = color_override, halo = halo })
end

-- Draws one line of a layout. x, y: where its origin is drawn, which is line.x, line.top in the layout.
-- colors: ranges with other colors, in text order and without overlaps. A glyph has the color of the start of its cluster.
-- color_override: takes precedence over `colors`.
function DisplayList:text_line(layout, line, x, y, color, color_override, colors, halo)
	--: is(layout, WithFontSize); is(line, layouts.DrawableLine); is(x, Number); is(y, Number); is(color, Number)
	--: is(color_override, Optional(TextColorOverride)); is(colors, Optional(List(ColoredRange))); is(halo, Optional(Halo))
	--: returns()
	local ink, halo_reach = layouts.get_line_ink_box(line, layout.size), calculate_halo_reach(halo, layout.size)
	if ink.x0 > ink.x1 then return end
	add_operation(self, { discriminator = "text_line", x0 = x + ink.x0 - halo_reach, y0 = y + ink.y0 - halo_reach, x1 = x + ink.x1 + halo_reach, y1 = y + ink.y1 + halo_reach,
		size = layout.size, line = line, x = x, y = y, color = color, color_override = color_override, colors = colors, halo = halo })
end

-- Draws one image pixel per device pixel. width, height: the size in logical pixels that this has at the scale at which the list is drawn.
-- is_opaque: no pixel is transparent, which makes drawing faster. nil: unknown.
function DisplayList:image(image, x, y, width, height, is_opaque)
	--: is(image, pixel_images.PixelImage); is(x, Number); is(y, Number); is(width, Number); is(height, Number)
	--: is(is_opaque, Optional(Boolean))
	--: returns()
	add_operation(self, { discriminator = "image", x0 = x, y0 = y, x1 = x + width, y1 = y + height, image = image, x = x, y = y, is_opaque = is_opaque or false })
	if is_opaque then self.contents.has_opaque_image = true end
end

function DisplayList:shape(shape, paint)
	--: is(shape, shapes.Shape)
	--: is(paint, ColorOrPaint)
	--: returns()
	local x0, y0, x1, y1 = shapes.calculate_bounds(shape)
	if x0 >= x1 or y0 >= y1 then return end
	add_operation(self, { discriminator = "shape", x0 = x0, y0 = y0, x1 = x1, y1 = y1, shape = shape, paint = paint })
end

-- Draws another list as a whole. The same list can be drawn on its own and be in several groups, but nothing can be added to it afterwards.
-- What blends inside of a group only affects the content of the group, unless its only options are clip_rect and the translation.
function DisplayList:group(list, options)
	--: is(list, DisplayList)
	--: is(options, GroupOptions)
	--: returns()
	local clip_rect, clip_shape, transform, movable = options.clip_rect, options.clip_shape, options.transform, options.movable
	local opacity, blend_mode = min(1, options.opacity or 1), options.blend_mode or "normal"
	local blends_with_backdrop = not (clip_shape or transform or movable) and opacity >= 1 and blend_mode == "normal"
	if clip_rect then
		if clip_shape then error("a group has a clip_shape or a clip_rect", 0) end
		local clip_box = { x = clip_rect.x, y = clip_rect.y, width = clip_rect.width, height = clip_rect.height }
		--: is(clip_box, shapes.Shape)
		clip_shape = clip_box
	end
	if blend_mode ~= "normal" and not blends.separable_functions_by_mode[blend_mode] and not blends.non_separable_functions_by_mode[blend_mode] then
		error(("there is no blending %q"):format(blend_mode), 0)
	end
	local x0, y0, x1, y1 = list.x0, list.y0, list.x1, list.y1
	if clip_shape then
		local clip_x0, clip_y0, clip_x1, clip_y1 = shapes.calculate_bounds(clip_shape)
		x0, y0, x1, y1 = max(x0, clip_x0), max(y0, clip_y0), min(x1, clip_x1), min(y1, clip_y1)
	end
	if opacity <= 0 or x0 >= x1 or y0 >= y1 then return end
	if transform and movable then error("a group has a transform or a movable", 0) end
	if transform then x0, y0, x1, y1 = affines.transform_bounds(transform, x0, y0, x1, y1) end
	if movable then x0, y0, x1, y1 = -UNLIMITED_EXTENT, -UNLIMITED_EXTENT, UNLIMITED_EXTENT, UNLIMITED_EXTENT end
	local x, y = options.translation_x or 0, options.translation_y or 0
	if blend_mode ~= "normal" or blends_with_backdrop and list.has_blending then self.has_blending = true end
	add_operation(self, { discriminator = "group", x0 = x0 + x, y0 = y0 + y, x1 = x1 + x, y1 = y1 + y, contents = close_content(list), has_blending = list.has_blending, blends_with_backdrop = blends_with_backdrop, translation_x = x, translation_y = y, transform = transform,
		movable = movable, opacity = opacity, blend_mode = blend_mode, clip_shape = clip_shape, content_identity = (clip_shape or opacity < 1) and { discriminator = "content_identity" } or list.contents.identity })
	if list.contents.has_opaque_image then self.contents.has_opaque_image = true end
end

-- Multiplies the alpha of what the list has drawn within the rectangle so far by 1 - removed_alpha_fraction (destination-out).
function DisplayList:reduce_alpha_in_rectangle(x, y, width, height, removed_alpha_fraction)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(removed_alpha_fraction, Number)
	--: returns()
	local opacity = min(1, removed_alpha_fraction)
	if width <= 0 or height <= 0 or opacity <= 0 then return end
	-- A group without content that takes the place of what is behind it.
	local clip_shape = { x = x, y = y, width = width, height = height }
	--: is(clip_shape, shapes.Shape)
	self.has_blending = true
	add_operation(self, { discriminator = "group", x0 = x, y0 = y, x1 = x + width, y1 = y + height, contents = close_content(M.new()), has_blending = false, blends_with_backdrop = false, is_alpha_reduction = true, translation_x = 0, translation_y = 0, transform = nil,
		movable = nil, opacity = opacity, blend_mode = "normal", clip_shape = clip_shape, content_identity = { discriminator = "content_identity" } })
end

-- Draws another list distorted, within a box. map_to_source: returns the point of the list that is shown at a point of the box.
-- is_moving: the distortion changes with each frame, so it can be drawn less sharply.
function DisplayList:distorted_group(list, box, map_to_source, is_moving)
	--: is(list, DisplayList); is(box, LogicalRect); is(map_to_source, distortions.MapToSource); is(is_moving, Boolean)
	--: returns()
	if box.width <= 0 or box.height <= 0 or list.x0 >= list.x1 or list.y0 >= list.y1 then return end
	add_operation(self, { discriminator = "distorted_group", x0 = box.x, y0 = box.y, x1 = box.x + box.width, y1 = box.y + box.height, contents = close_content(list), map_to_source = map_to_source, is_moving = is_moving })
end

-- Draws the part of another list that is within a box, filtered. content_rect: where the list has content. The outermost pixels of the
-- content are repeated beyond it.
function DisplayList:filtered_group(list, box, image_filter, content_rect)
	--: is(list, DisplayList); is(box, LogicalRect); is(image_filter, filters.ImageFilter); is(content_rect, LogicalRect)
	--: returns()
	if box.width <= 0 or box.height <= 0 or list.x0 >= list.x1 or list.y0 >= list.y1 then return end
	add_operation(self, { discriminator = "filtered_group", x0 = box.x, y0 = box.y, x1 = box.x + box.width, y1 = box.y + box.height, contents = close_content(list), filter = image_filter, content_rect = content_rect })
end

-- Returns the device pixels that something within these bounds can touch. One more pixel on each side is for antialiasing and rounding.
local function calculate_device_bounds(x0, y0, x1, y1, origin_x, origin_y, scale)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number); is(origin_x, Number); is(origin_y, Number); is(scale, Number)
	--: returns(Number, Number, Number, Number)
	return floor((origin_x + x0) * scale) - 1, floor((origin_y + y0) * scale) - 1,
		ceil((origin_x + x1) * scale) + 1, ceil((origin_y + y1) * scale) + 1
end

-- Returns the device pixels x0, y0, x1, y1 that the list can touch, or nil if it's empty.
function DisplayList:get_device_bounds(origin_x, origin_y, scale)
	--: is(origin_x, Number); is(origin_y, Number); is(scale, Number)
	--: returns(Optional(Number), Optional(Number), Optional(Number), Optional(Number))
	if #self.operations == 0 then return nil end
	return calculate_device_bounds(self.x0, self.y0, self.x1, self.y1, origin_x, origin_y, scale)
end

-- Drawing ---------------------------------------------------------------

local function round(value) return floor(value + 0.5) end

-- Returns the device pixels x0, y0, x1, y1 of a rectangle.
local function round_to_device_pixels(x, y, width, height, scale)
	--: is(x, Number); is(y, Number); is(width, Number); is(height, Number); is(scale, Number)
	--: returns(Number, Number, Number, Number)
	return round(x * scale), round(y * scale), round((x + width) * scale), round((y + height) * scale)
end

local function find_color(colors, code_point_index)
	--: is(colors, List(ColoredRange))
	--: is(code_point_index, Number)
	--: returns(Optional(Number))
	local first, last = 1, #colors
	while first <= last do
		local middle = floor((first + last) / 2)
		local colored_range = colors[middle]
		if not colored_range then return nil end
		if code_point_index < colored_range.first_code_point_offset then last = middle - 1 elseif code_point_index > colored_range.last_code_point_offset then first = middle + 1 else return colored_range.color end
	end
	return nil
end

-- halo_width: in device pixels. The halo is drawn instead of the letters then.
local function draw_line(painter, glyphs, line, pixels_per_em, x, y, scale, default_color, colors, halo_width)
	--: is(painter, Painter); is(glyphs, GlyphImages); is(line, layouts.DrawableLine); is(pixels_per_em, Number); is(x, Number); is(y, Number)
	--: is(scale, Number); is(default_color, Number); is(colors, Optional(List(ColoredRange))); is(halo_width, Optional(Number))
	--: returns()
	local ink, halo_reach = layouts.get_line_ink_box(line, pixels_per_em / scale), halo_width and halo_width * 1.5 + 2 or 0
	if (y + ink.y0) * scale - 1 - halo_reach >= painter.y1 or (y + ink.y1) * scale + 1 + halo_reach <= painter.y0 then return end
	local baseline_y = round((y + line.ascent) * scale)
	for _, run in ipairs(line.glyph_runs) do
		local pen_x, pixels_per_font_unit = run.x, pixels_per_em / run.face.units_per_em
		for _, glyph in ipairs(run.glyphs) do
			local glyph_ink, shift = layouts.get_glyph_ink_box(run.face, glyph.glyph_id), glyph.drawing_offset
			local glyph_x = (x + (shift and pen_x + shift.x or pen_x)) * scale
			-- The images of glyphs can be up to two pixels larger than their outlines.
			if glyph_x + glyph_ink.x0 * pixels_per_font_unit - 2 - halo_reach < painter.x1 and glyph_x + glyph_ink.x1 * pixels_per_font_unit + 2 + halo_reach > painter.x0 then
				local color = colors and find_color(colors, run.cluster_base_offset + glyph.cluster_offset) or default_color
				local glyph_image, pixel_x = glyphs.get_glyph_image(run.face, glyph.glyph_id, pixels_per_em, glyph_x, color)
				if halo_width then glyph_image = glyphs.get_halo_mask(glyph_image, halo_width) end
				local left, top = pixel_x + glyph_image.left, baseline_y + (shift and round(shift.y * scale) or 0) - glyph_image.top
				if glyph_image.color_pixels then
					painter:image(glyph_image.color_pixels, glyph_image.width, glyph_image.height, left, top)
				elseif glyph_image.alpha then
					painter:mask(glyph_image, left, top, color)
				end
			end
			pen_x = pen_x + glyph.advance
		end
	end
end

-- halo_width_em: the halo is drawn instead of the letters.
local function draw_lines(painter, glyphs, operation, x, y, scale, color, is_single_color, halo_width_em)
	--: is(painter, Painter); is(glyphs, GlyphImages); is(operation, OneOf(TextOperation, TextLineOperation)); is(x, Number); is(y, Number)
	--: is(scale, Number); is(color, Number); is(is_single_color, Boolean); is(halo_width_em, Optional(Number))
	--: returns()
	if operation.discriminator == "text_line" then
		draw_line(painter, glyphs, operation.line, operation.size * scale, x, y, scale, color, not is_single_color and operation.colors or nil, halo_width_em and halo_width_em * operation.size * scale)
		return
	end
	local layout = operation.layout
	for _, line in ipairs(layout.lines) do
		draw_line(painter, glyphs, line, layout.size * scale, x + line.x, y + line.top, scale, color, nil, halo_width_em and halo_width_em * layout.size * scale)
	end
end

local function draw_text(painter, glyphs, operation, origin_x, origin_y, scale)
	--: is(painter, Painter); is(glyphs, GlyphImages); is(operation, OneOf(TextOperation, TextLineOperation))
	--: is(origin_x, Number); is(origin_y, Number); is(scale, Number)
	--: returns()
	local color_override, halo = operation.color_override, operation.halo
	-- All halos come first, because they would cover the letters next to them.
	if halo then draw_lines(painter, glyphs, operation, origin_x, origin_y, scale, halo.color, true, halo.width_em) end
	draw_lines(painter, glyphs, operation, origin_x, origin_y, scale, operation.color, false)
	if not color_override then return end
	local clip_x0, clip_y0, clip_x1, clip_y1 = painter.x0, painter.y0, painter.x1, painter.y1
	for _, rect in ipairs(color_override.recolored_rects) do
		local x0, y0, x1, y1 = round_to_device_pixels(origin_x + rect.x, origin_y + rect.y, rect.width, rect.height, scale)
		painter:clip(max(clip_x0, x0), max(clip_y0, y0), min(clip_x1, x1), min(clip_y1, y1))
		if painter.x0 < painter.x1 and painter.y0 < painter.y1 then draw_lines(painter, glyphs, operation, origin_x, origin_y, scale, color_override.color, true) end
	end
	painter:clip(clip_x0, clip_y0, clip_x1, clip_y1)
end

-- Like calculate_device_bounds, for bounds in the coordinates of a list.
local function calculate_placed_bounds(placement, x0, y0, x1, y1)
	--: is(placement, painters.ContentPlacement); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number)
	--: returns(Number, Number, Number, Number)
	local left, top, right, bottom = affines.transform_bounds(placement.to_device, x0, y0, x1, y1)
	return floor(left) - 1, floor(top) - 1, ceil(right) + 1, ceil(bottom) + 1
end

-- Transforms outlines before rasterizing them, and glyphs with several colors as images.
local function draw_transformed_line(painter, glyphs, line, size, x, y, placement, default_color, colors)
	--: is(painter, Painter); is(glyphs, GlyphImages); is(line, layouts.DrawableLine); is(size, Number); is(x, Number); is(y, Number)
	--: is(placement, painters.ContentPlacement); is(default_color, Number); is(colors, Optional(List(ColoredRange)))
	--: returns()
	local to_device = placement.to_device
	local device_scale, baseline_y = sqrt(abs(to_device.a * to_device.d - to_device.b * to_device.c)), y + line.ascent
	if device_scale == 0 then return end
	for _, run in ipairs(line.glyph_runs) do
		local face, pen_x, size_per_font_unit = run.face, x + run.x, size / run.face.units_per_em
		for _, glyph in ipairs(run.glyphs) do
			local glyph_ink, shift = layouts.get_glyph_ink_box(face, glyph.glyph_id), glyph.drawing_offset
			local glyph_x, glyph_y = shift and pen_x + shift.x or pen_x, shift and baseline_y + shift.y or baseline_y
			local x0, y0, x1, y1 = calculate_placed_bounds(placement, glyph_x + glyph_ink.x0 * size_per_font_unit, glyph_y - glyph_ink.y1 * size_per_font_unit, glyph_x + glyph_ink.x1 * size_per_font_unit, glyph_y - glyph_ink.y0 * size_per_font_unit)
			if x0 < painter.x1 and x1 > painter.x0 and y0 < painter.y1 and y1 > painter.y0 then
				local color = colors and find_color(colors, run.cluster_base_offset + glyph.cluster_offset) or default_color
				if face.has_color_glyphs and face.harfbuzz_font:find_color_format(glyph.glyph_id) then
					local glyph_image = glyphs.get_glyph_image(face, glyph.glyph_id, size * device_scale, 0, color)
					if glyph_image.color_pixels and glyph_image.width > 0 and glyph_image.height > 0 then
						local image = image_by_glyph_image[glyph_image]
						if not image then
							local new_image = { pixels = glyph_image.color_pixels, width = glyph_image.width, height = glyph_image.height }
							--: is(new_image, pixel_images.PixelImage)
							image = new_image
							image_by_glyph_image[glyph_image] = new_image
						end
						local left, top, width, height = glyph_x + glyph_image.left / device_scale, glyph_y - glyph_image.top / device_scale, glyph_image.width / device_scale, glyph_image.height / device_scale
						shapes.draw_shape(painter, { x = left, y = top, width = width, height = height }, { discriminator = "image", image = image, x = left, y = top, width = width, height = height }, placement)
					end
				else
					local contours = face.harfbuzz_font:get_outline(glyph.glyph_id)
					if contours and #contours > 0 then
						local source = shapes.create_outline_coverage(painter, contours, affines.multiply(to_device, { a = size_per_font_unit, b = 0, c = 0, d = -size_per_font_unit, e = glyph_x, f = glyph_y }),
							glyph_ink.x0, glyph_ink.y0, glyph_ink.x1, glyph_ink.y1)
						painter:fill_coverage_with_color(source, color)
					end
				end
			end
			pen_x = pen_x + glyph.advance
		end
	end
end

local drawing = {}

-- Returns false if it isn't known.
local function is_outside_clip(source, painter)
	--: is(source, shape_coverages.Coverage)
	--: is(painter, Painter)
	--: returns(Boolean)
	local shape_parameters = source.shape_parameters
	if shape_parameters.discriminator == "hole" then return is_outside_clip(shape_parameters.source, painter) end
	return shape_parameters.bounds.x0 >= painter.x1 or shape_parameters.bounds.x1 <= painter.x0 or shape_parameters.bounds.y0 >= painter.y1 or shape_parameters.bounds.y1 <= painter.y0
end

-- Draws contents that are clipped, transparent or blended as a whole, within a box in device pixels.
local function draw_composited(painter, x0, y0, x1, y1, placement, clip_shape, opacity, blend_mode, has_blending, blends_with_backdrop, content_replaces_backdrop, nesting_depth, draw_contents)
	--: is(painter, Painter); is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number); is(placement, painters.ContentPlacement)
	--: is(clip_shape, Optional(shapes.Shape)); is(opacity, Number); is(blend_mode, blends.BlendMode); is(has_blending, Boolean)
	--: is(blends_with_backdrop, Boolean); is(content_replaces_backdrop, Boolean); is(nesting_depth, Number); is(draw_contents, Function({ Painter }, {}))
	--: returns()
	local clip_x0, clip_y0, clip_x1, clip_y1 = painter.x0, painter.y0, painter.x1, painter.y1
	x0, y0, x1, y1 = max(clip_x0, x0), max(clip_y0, y0), min(clip_x1, x1), min(clip_y1, y1)
	if x0 >= x1 or y0 >= y1 then return end
	painter:clip(x0, y0, x1, y1)
	local source = nil
	if clip_shape then source = shapes.create_shape_coverage(painter, clip_shape, placement) end
	local shape_parameters = source and source.shape_parameters
	if shape_parameters and shape_parameters.discriminator == "hole" then
		-- Holes outside of the clip change nothing. Windows have several, such as those for the controls around them.
		if is_outside_clip(shape_parameters.hole, painter) then source = shape_parameters.source end
	else
		-- Without a hole.
	end
	if source and source.shape_parameters.discriminator == "box" then
		-- Whole pixels without round corners can be clipped directly.
		local corner_radii, bounds = source.shape_parameters.corner_radii, source.shape_parameters.bounds
		if corner_radii.top_left_x + corner_radii.top_right_x + corner_radii.bottom_right_x + corner_radii.bottom_left_x == 0 and bounds.x0 % 1 == 0 and bounds.y0 % 1 == 0 and bounds.x1 % 1 == 0 and bounds.y1 % 1 == 0 then
			painter:clip(max(x0, bounds.x0), max(y0, bounds.y0), min(x1, bounds.x1), min(y1, bounds.y1))
			source, clip_shape = nil, nil
		end
	end
	if painter.x0 >= painter.x1 or painter.y0 >= painter.y1 then
		-- Nothing is visible.
	elseif not source and not clip_shape and not content_replaces_backdrop and opacity >= 1 and blend_mode == "normal" and (blends_with_backdrop or not has_blending) then
		draw_contents(painter)
	elseif source or not clip_shape then
		painter:draw_composited_group({ clip_coverage = source, opacity = opacity, blend_mode = blend_mode, is_isolated = has_blending and not blends_with_backdrop, blends_with_backdrop = has_blending and blends_with_backdrop, content_replaces_backdrop = content_replaces_backdrop, nesting_depth = nesting_depth }, draw_contents)
	end
	painter:clip(clip_x0, clip_y0, clip_x1, clip_y1)
end

-- Moves the origin to x, y.
local function translate_placement(placement, x, y)
	--: is(placement, painters.ContentPlacement)
	--: is(x, Number)
	--: is(y, Number)
	--: returns(painters.ContentPlacement)
	local pixel_alignment = placement.pixel_alignment
	if pixel_alignment then return shapes.create_aligned_placement(pixel_alignment.origin_x + x, pixel_alignment.origin_y + y, pixel_alignment.scale) end
	return { to_device = affines.multiply(placement.to_device, { a = 1, b = 0, c = 0, d = 1, e = x, f = y }), pixel_alignment = nil }
end

-- Returns the placement for the current position of a movable. When it's at rest and only moved and scaled, the content is drawn at the new
-- scale, aligned to whole pixels.
local function apply_movable(placement, movable)
	--: is(placement, painters.ContentPlacement)
	--: is(movable, movable_groups.MovableTransform)
	--: returns(painters.ContentPlacement)
	local affine, pixel_alignment = movable.affine, placement.pixel_alignment
	if pixel_alignment and not movable.is_moving and affine.b == 0 and affine.c == 0 and affine.a == affine.d and affine.a > 0 then
		return shapes.create_aligned_placement((pixel_alignment.origin_x + affine.e) / affine.a, (pixel_alignment.origin_y + affine.f) / affine.a, pixel_alignment.scale * affine.a)
	end
	return { to_device = affines.multiply(placement.to_device, affine), pixel_alignment = nil }
end

local function draw_group(painter, operation, placement, glyphs, nesting_depth)
	--: is(painter, Painter); is(operation, GroupOperation); is(placement, painters.ContentPlacement); is(glyphs, GlyphImages)
	--: is(nesting_depth, Number)
	--: returns()
	local x0, y0, x1, y1 = calculate_placed_bounds(placement, operation.x0, operation.y0, operation.x1, operation.y1)
	local content_placement, affine, movable, content = placement, operation.transform, operation.movable, operation.contents
	if operation.translation_x ~= 0 or operation.translation_y ~= 0 then content_placement = translate_placement(content_placement, operation.translation_x, operation.translation_y) end
	if affine then content_placement = { to_device = affines.multiply(content_placement.to_device, affine), pixel_alignment = nil } end
	if movable then
		local function draw_contents(target_painter, movable_placement)
			--: is(target_painter, Painter)
			--: is(movable_placement, painters.ContentPlacement)
			local content_x0, content_y0, content_x1, content_y1 = calculate_placed_bounds(movable_placement, content.x0, content.y0, content.x1, content.y1)
			local was_moving, was_resizing_or_rotating = target_painter.is_content_moving, target_painter.is_content_resizing_or_rotating
			target_painter.is_content_moving, target_painter.is_content_resizing_or_rotating = was_moving or movable.is_moving, was_resizing_or_rotating or movable.is_resizing_or_rotating
			draw_composited(target_painter, content_x0, content_y0, content_x1, content_y1, movable_placement, operation.clip_shape, operation.opacity, operation.blend_mode, operation.has_blending, operation.blends_with_backdrop, operation.is_alpha_reduction == true, nesting_depth, function(layer_painter)
				--: is(layer_painter, Painter)
				drawing.contents(layer_painter, content, movable_placement, glyphs, nesting_depth + 1)
			end)
			target_painter.is_content_moving, target_painter.is_content_resizing_or_rotating = was_moving, was_resizing_or_rotating
		end
		--: is(draw_contents, painters.DrawContent)
		local movable_placement = apply_movable(content_placement, movable)
		-- The result of blending depends on what is behind the group, so it can't be cached.
		if operation.blend_mode ~= "normal" then return draw_contents(painter, movable_placement) end
		painter:draw_movable_group(movable, operation.content_identity, affines.multiply(content_placement.to_device, movable.affine), not movable.is_moving and movable_placement or nil, content.x0, content.y0, content.x1, content.y1, draw_contents)
		return
	end
	draw_composited(painter, x0, y0, x1, y1, content_placement, operation.clip_shape, operation.opacity, operation.blend_mode, operation.has_blending, operation.blends_with_backdrop, operation.is_alpha_reduction == true, nesting_depth, function(layer_painter)
		--: is(layer_painter, Painter)
		drawing.contents(layer_painter, content, content_placement, glyphs, nesting_depth + 1)
	end)
end

local function draw_distorted(painter, operation, placement, glyphs, nesting_depth)
	--: is(painter, Painter); is(operation, DistortedGroupOperation); is(placement, painters.ContentPlacement); is(glyphs, GlyphImages)
	--: is(nesting_depth, Number)
	--: returns()
	local content, to_device, pixel_alignment, from_device = operation.contents, placement.to_device, placement.pixel_alignment, affines.invert(placement.to_device)
	if not from_device then return end
	local x0, y0, x1, y1 = calculate_placed_bounds(placement, operation.x0, operation.y0, operation.x1, operation.y1)
	local content_x0, content_y0, content_x1, content_y1 = calculate_placed_bounds(placement, content.x0, content.y0, content.x1, content.y1)
	local is_coarse = operation.is_moving and painter.is_slow_at_distortion and (x1 - x0) * (y1 - y0) > MIN_PIXELS_FOR_COARSE_DISTORTION
	local distortion_plan = distortions.create_distortion(function(x, y)
		local u, v = operation.map_to_source(from_device.a * x + from_device.c * y + from_device.e, from_device.b * x + from_device.d * y + from_device.f)
		return to_device.a * u + to_device.c * v + to_device.e, to_device.b * u + to_device.d * v + to_device.f
	end, { x0 = content_x0, y0 = content_y0, x1 = content_x1, y1 = content_y1 }, max(x0, painter.x0), max(y0, painter.y0), min(x1, painter.x1), min(y1, painter.y1), is_coarse)
	if not distortion_plan then return end
	painter:draw_distorted_group(distortion_plan, is_coarse, function(layer_painter, level)
		--: is(layer_painter, Painter); is(level, distortions.DistortionLevel)
		local level_scale, level_placement = level.scale, nil --: is(level_placement, Optional(painters.ContentPlacement))
		if pixel_alignment then level_placement = shapes.create_aligned_placement(pixel_alignment.origin_x - level.x / (pixel_alignment.scale * level_scale), pixel_alignment.origin_y - level.y / (pixel_alignment.scale * level_scale), pixel_alignment.scale * level_scale) end
		local was_moving, was_resizing_or_rotating = layer_painter.is_content_moving, layer_painter.is_content_resizing_or_rotating
		layer_painter.is_content_moving, layer_painter.is_content_resizing_or_rotating = was_moving or operation.is_moving, was_resizing_or_rotating or operation.is_moving
		drawing.contents(layer_painter, content, level_placement or { to_device = affines.multiply({ a = level_scale, b = 0, c = 0, d = level_scale, e = -level.x, f = -level.y }, to_device), pixel_alignment = nil }, glyphs, nesting_depth + 1)
		layer_painter.is_content_moving, layer_painter.is_content_resizing_or_rotating = was_moving, was_resizing_or_rotating
	end)
end

-- For skewed content, the filter is only approximate.
local function draw_filtered(painter, operation, placement, glyphs, nesting_depth)
	--: is(painter, Painter); is(operation, FilteredGroupOperation); is(placement, painters.ContentPlacement); is(glyphs, GlyphImages)
	--: is(nesting_depth, Number)
	--: returns()
	local content, to_device, pixel_alignment, content_rect = operation.contents, placement.to_device, placement.pixel_alignment, operation.content_rect
	-- Not with calculate_placed_bounds: its additional pixels would be visible as lines.
	local group_x0, group_y0, group_x1, group_y1 = affines.transform_bounds(to_device, operation.x0, operation.y0, operation.x1, operation.y1)
	local left, top = round(group_x0), round(group_y0)
	local x0, y0, x1, y1 = max(left, painter.x0), max(top, painter.y0), min(round(group_x1), painter.x1), min(round(group_y1), painter.y1)
	if x0 >= x1 or y0 >= y1 then return end
	local content_x0, content_y0, content_x1, content_y1 = affines.transform_bounds(to_device, content_rect.x, content_rect.y, content_rect.x + content_rect.width, content_rect.y + content_rect.height)
	local plan = filters.create_filter_plan(operation.filter, sqrt(abs(to_device.a * to_device.d - to_device.b * to_device.c)), x0, y0, x1, y1, { x0 = content_x0, y0 = content_y0, x1 = content_x1, y1 = content_y1 }, left, top)
	painter:draw_filtered_group(plan, x0, y0, x1, y1, function(layer_painter)
		--: is(layer_painter, Painter)
		local content_scale, content_area = plan.content_scale, plan.content_area
		local filter_placement = { to_device = affines.multiply({ a = content_scale, b = 0, c = 0, d = content_scale, e = -content_area.x, f = -content_area.y }, to_device), pixel_alignment = nil } --: is(filter_placement, painters.ContentPlacement)
		if pixel_alignment then filter_placement = shapes.create_aligned_placement(pixel_alignment.origin_x - content_area.x / (pixel_alignment.scale * content_scale), pixel_alignment.origin_y - content_area.y / (pixel_alignment.scale * content_scale), pixel_alignment.scale * content_scale) end
		drawing.contents(layer_painter, content, filter_placement, glyphs, nesting_depth + 1)
	end)
end

-- For placements that aren't only an origin and a scale.
local function draw_transformed_operation(painter, operation, placement, glyphs, nesting_depth)
	--: is(painter, Painter); is(operation, DrawingOperation); is(placement, painters.ContentPlacement); is(glyphs, GlyphImages)
	--: is(nesting_depth, Number)
	--: returns()
	local to_device = placement.to_device
	if operation.discriminator == "fill" then
		shapes.draw_shape(painter, { x = operation.x, y = operation.y, width = operation.width, height = operation.height }, operation.color, placement)
	elseif operation.discriminator == "round_rect" then
		local radius, border_width, border, fill = max(0, min(operation.corner_radius, operation.width / 2, operation.height / 2)), operation.border_width, operation.border_color, operation.fill_color
		if not border then border_width = 0 end
		if fill then
			shapes.draw_shape(painter, { x = operation.x + border_width, y = operation.y + border_width, width = operation.width - 2 * border_width, height = operation.height - 2 * border_width, corner_radius = max(0, radius - border_width) }, fill, placement)
		end
		if border and border_width > 0 then shapes.draw_shape(painter, { x = operation.x, y = operation.y, width = operation.width, height = operation.height, corner_radius = radius, border = border_width }, border, placement) end
	elseif operation.discriminator == "stroke" then
		local device_points, points = {}, operation.points
		for index = 1, #points - 1, 2 do
			local x, y = points[index] or 0, points[index + 1] or 0
			device_points[index], device_points[index + 1] = to_device.a * x + to_device.c * y + to_device.e, to_device.b * x + to_device.d * y + to_device.f
		end
		-- Lines have the same width in all directions, even if the content is skewed.
		painter:stroke(device_points, operation.line_width * sqrt(abs(to_device.a * to_device.d - to_device.b * to_device.c)), operation.color)
	elseif operation.discriminator == "text" or operation.discriminator == "text_line" then
		if to_device.b == 0 and to_device.c == 0 and to_device.a == to_device.d and to_device.a > 0 then
			-- If it's only scaled, it's drawn like other text at that scale.
			draw_text(painter, glyphs, operation, operation.x + to_device.e / to_device.a, operation.y + to_device.f / to_device.a, to_device.a)
			return
		end
		local function draw_text_lines(layer_painter, color, is_single_color)
			--: is(layer_painter, Painter)
			--: is(is_single_color, Boolean)
			--: returns()
			if operation.discriminator == "text_line" then
				draw_transformed_line(layer_painter, glyphs, operation.line, operation.size, operation.x, operation.y, placement, color, not is_single_color and operation.colors or nil)
			else
				for _, line in ipairs(operation.layout.lines) do
					draw_transformed_line(layer_painter, glyphs, line, operation.layout.size, operation.x + line.x, operation.y + line.top, placement, color, nil)
				end
			end
		end
		draw_text_lines(painter, operation.color, false)
		local color_override = operation.color_override
		if not color_override then return end
		for _, rect in ipairs(color_override.recolored_rects) do
			local clip_shape = { x = operation.x + rect.x, y = operation.y + rect.y, width = rect.width, height = rect.height }
			--: is(clip_shape, shapes.Shape)
			local x0, y0, x1, y1 = calculate_placed_bounds(placement, operation.x + rect.x, operation.y + rect.y, operation.x + rect.x + rect.width, operation.y + rect.y + rect.height)
			draw_composited(painter, x0, y0, x1, y1, placement, clip_shape, 1, "normal", false, true, false, nesting_depth, function(layer_painter) draw_text_lines(layer_painter, color_override.color, true) end)
		end
	elseif operation.discriminator == "image" then
		local width, height = operation.x1 - operation.x0, operation.y1 - operation.y0
		shapes.draw_shape(painter, { x = operation.x, y = operation.y, width = width, height = height }, { discriminator = "image", image = operation.image, x = operation.x, y = operation.y, width = width, height = height }, placement)
	elseif operation.discriminator == "shape" then
		shapes.draw_shape(painter, operation.shape, operation.paint, placement)
	elseif operation.discriminator == "distorted_group" then
		draw_distorted(painter, operation, placement, glyphs, nesting_depth)
	elseif operation.discriminator == "filtered_group" then
		draw_filtered(painter, operation, placement, glyphs, nesting_depth)
	else
		draw_group(painter, operation, placement, glyphs, nesting_depth)
	end
end

-- placement: origin and scale as a placement, if there already is one.
local function draw_operation(painter, operation, placement, origin_x, origin_y, scale, glyphs, nesting_depth)
	--: is(painter, Painter); is(operation, DrawingOperation); is(placement, Optional(painters.ContentPlacement)); is(origin_x, Number)
	--: is(origin_y, Number); is(scale, Number); is(glyphs, GlyphImages); is(nesting_depth, Number)
	--: returns()
	if operation.discriminator == "fill" then
		local x0, y0, x1, y1 = round_to_device_pixels(origin_x + operation.x, origin_y + operation.y, operation.width, operation.height, scale)
		painter:fill(x0, y0, x1 - x0, y1 - y0, operation.color)
	elseif operation.discriminator == "round_rect" then
		local x0, y0, x1, y1 = round_to_device_pixels(origin_x + operation.x, origin_y + operation.y, operation.width, operation.height, scale)
		painter:round_rect(x0, y0, x1 - x0, y1 - y0, operation.corner_radius * scale, operation.fill_color, operation.border_width * scale, operation.border_color)
	elseif operation.discriminator == "stroke" then
		local device_points = {}
		for index, value in ipairs(operation.points) do device_points[index] = ((index % 2 == 1 and origin_x or origin_y) + value) * scale end
		painter:stroke(device_points, operation.line_width * scale, operation.color)
	elseif operation.discriminator == "text" or operation.discriminator == "text_line" then
		draw_text(painter, glyphs, operation, origin_x + operation.x, origin_y + operation.y, scale)
	elseif operation.discriminator == "image" then
		painter:image(operation.image.pixels, operation.image.width, operation.image.height, round((origin_x + operation.x) * scale), round((origin_y + operation.y) * scale), operation.is_opaque)
	elseif operation.discriminator == "shape" then
		shapes.draw_shape(painter, operation.shape, operation.paint, placement or shapes.create_aligned_placement(origin_x, origin_y, scale))
	elseif operation.discriminator == "distorted_group" then
		draw_distorted(painter, operation, placement or shapes.create_aligned_placement(origin_x, origin_y, scale), glyphs, nesting_depth)
	elseif operation.discriminator == "filtered_group" then
		draw_filtered(painter, operation, placement or shapes.create_aligned_placement(origin_x, origin_y, scale), glyphs, nesting_depth)
	else
		draw_group(painter, operation, placement or shapes.create_aligned_placement(origin_x, origin_y, scale), glyphs, nesting_depth)
	end
end

local function get_bounding_box_index(content)
	--: is(content, DisplayListContent)
	--: returns(Optional(bounding_box_indexes.BoundingBoxIndex))
	local bounding_boxes = content.bounding_boxes
	if not bounding_boxes and #content.operations >= MIN_OPERATIONS_FOR_INDEX then
		local operation_bounds = {}
		--: is(operation_bounds, List(bounding_box_indexes.BoundingBox))
		for index, operation in ipairs(content.operations) do operation_bounds[index] = operation end
		bounding_boxes = bounding_box_indexes(operation_bounds)
		content.bounding_boxes = bounding_boxes
	end
	return bounding_boxes
end

local function draw_operations(painter, content, placement, origin_x, origin_y, scale, glyphs, nesting_depth)
	--: is(painter, Painter); is(content, DisplayListContent); is(placement, Optional(painters.ContentPlacement)); is(origin_x, Number)
	--: is(origin_y, Number); is(scale, Number); is(glyphs, GlyphImages); is(nesting_depth, Number)
	--: returns()
	local operations, bounding_boxes = content.operations, get_bounding_box_index(content)
	-- In the coordinates of the list, with the additional pixels of calculate_device_bounds.
	local clip_x0, clip_y0, clip_x1, clip_y1 = (painter.x0 - 2) / scale - origin_x, (painter.y0 - 2) / scale - origin_y, (painter.x1 + 2) / scale - origin_x, (painter.y1 + 2) / scale - origin_y
	local index = 1
	--: is(index, Optional(Number))
	while index do
		if bounding_boxes then index = bounding_boxes:find_next_candidate(index, clip_x0, clip_y0, clip_x1, clip_y1) end
		local operation = index and operations[index]
		if not index or not operation then return end
		local x0, y0, x1, y1 = calculate_device_bounds(operation.x0, operation.y0, operation.x1, operation.y1, origin_x, origin_y, scale)
		if x0 < painter.x1 and x1 > painter.x0 and y0 < painter.y1 and y1 > painter.y0 then draw_operation(painter, operation, placement, origin_x, origin_y, scale, glyphs, nesting_depth) end
		index = index + 1
	end
end

-- nesting_depth: 1 for a list that isn't in a group.
function drawing.contents(painter, content, placement, glyphs, nesting_depth)
	--: is(painter, Painter); is(content, DisplayListContent); is(placement, painters.ContentPlacement); is(glyphs, GlyphImages)
	--: is(nesting_depth, Number)
	--: returns()
	local pixel_alignment = placement.pixel_alignment
	if pixel_alignment then return draw_operations(painter, content, placement, pixel_alignment.origin_x, pixel_alignment.origin_y, pixel_alignment.scale, glyphs, nesting_depth) end
	local from_device = affines.invert(placement.to_device)
	if not from_device then return end
	local clip_x0, clip_y0, clip_x1, clip_y1 = affines.transform_bounds(from_device, painter.x0 - 2, painter.y0 - 2, painter.x1 + 2, painter.y1 + 2)
	local operations, bounding_boxes, index = content.operations, get_bounding_box_index(content), 1
	--: is(index, Optional(Number))
	while index do
		if bounding_boxes then index = bounding_boxes:find_next_candidate(index, clip_x0, clip_y0, clip_x1, clip_y1) end
		local operation = index and operations[index]
		if not index or not operation then return end
		local x0, y0, x1, y1 = calculate_placed_bounds(placement, operation.x0, operation.y0, operation.x1, operation.y1)
		if x0 < painter.x1 and x1 > painter.x0 and y0 < painter.y1 and y1 > painter.y0 then draw_transformed_operation(painter, operation, placement, glyphs, nesting_depth) end
		index = index + 1
	end
end

-- Returns the first of the rows of a region that opaque images overwrite completely, and the row after the last one. Both are the same if
-- there are none.
local function find_overwritten_rows_in_content(content, origin_x, origin_y, scale, region_x0, region_y0, region_x1, region_y1)
	--: is(content, DisplayListContent)
	--: is(origin_x, Number); is(origin_y, Number); is(scale, Number)
	--: is(region_x0, Number); is(region_y0, Number); is(region_x1, Number); is(region_y1, Number)
	--: returns(Number, Number)
	local first_row, end_row = region_y0, region_y0
	if not content.has_opaque_image then return first_row, end_row end
	local function keep_if_taller(top, bottom)
		top, bottom = max(region_y0, top), min(region_y1, bottom)
		if bottom - top > end_row - first_row then first_row, end_row = top, bottom end
	end
	for _, operation in ipairs(content.operations) do
		if operation.discriminator == "image" then
			local x, y = round((origin_x + operation.x) * scale), round((origin_y + operation.y) * scale)
			if operation.is_opaque and x <= region_x0 and x + operation.image.width >= region_x1 then keep_if_taller(y, y + operation.image.height) end
		elseif operation.discriminator == "group" and not operation.transform and not operation.movable and operation.opacity >= 1 and operation.blend_mode == "normal" then
			local x, y, clip_shape, top, bottom = origin_x + operation.translation_x, origin_y + operation.translation_y, operation.clip_shape, region_y0, region_y1
			if clip_shape then
				local x0, y0, width, height, corner_radius = clip_shape.x, clip_shape.y, clip_shape.width, clip_shape.height, clip_shape.corner_radius or 0
				if not (x0 and y0 and width and height) or clip_shape.corners or clip_shape.blur or clip_shape.border or clip_shape.hole or (x + x0) * scale > region_x0 or (x + x0 + width) * scale < region_x1 then continue end
				-- Between the round corners. One more pixel is for rounding.
				local rounding_margin = corner_radius > 0 and 1 or 0
				top, bottom = ceil((y + y0 + corner_radius) * scale) + rounding_margin, floor((y + y0 + height - corner_radius) * scale) - rounding_margin
			end
			local content_first_row, content_end_row = find_overwritten_rows_in_content(operation.contents, x, y, scale, region_x0, region_y0, region_x1, region_y1)
			keep_if_taller(max(content_first_row, top), min(content_end_row, bottom))
		else
			-- Others are ignored, even if they're opaque.
		end
	end
	return first_row, end_row
end

-- For a list whose origin is at 0, 0: returns the first row of a region in device pixels, and the row after the last one, between which
-- nothing that was there before can be seen after drawing the list. Both are the same if there are none, or if it isn't known.
function DisplayList:find_overwritten_rows(x0, y0, x1, y1, scale)
	--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number); is(scale, Number)
	--: returns(Number, Number)
	return find_overwritten_rows_in_content(close_content(self), 0, 0, scale, x0, y0, x1, y1)
end

-- Draws within the painter's clip. origin_x, origin_y: where the list's origin is, in logical pixels. scale: device pixels per logical
-- pixel.
function DisplayList:draw_with_painter(painter, origin_x, origin_y, scale, glyphs)
	--: is(painter, Painter); is(origin_x, Number); is(origin_y, Number); is(scale, Number); is(glyphs, GlyphImages)
	--: returns()
	-- Without a placement, because most lists don't need one, and all of them are drawn for every frame.
	draw_operations(painter, close_content(self), nil, origin_x, origin_y, scale, glyphs, 1)
end

-- Draws within the surface's clip.
function DisplayList:draw_on_surface(surface, origin_x, origin_y, scale, glyphs)
	--: is(surface, raster.Surface); is(origin_x, Number); is(origin_y, Number); is(scale, Number); is(glyphs, GlyphImages)
	--: returns()
	self:draw_with_painter(cpu_painters.get_surface_painter(surface), origin_x, origin_y, scale, glyphs)
end

return M
