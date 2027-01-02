-- Draws images at another size or angle than their own, resampled with a Scaling of draw.resampling. The images can be pyramids of tiles
-- (image.mipmap_tiles). Used by the module for paints.
--
-- What the processor calculates for content that isn't moving is cached in square cells.
local bit = require("bit")
local affines = require("draw.affine")
local change_tracking = require("object_store.change_tracking")
local image_halving = require("draw.image_halving")
local harfbuzz = require("text.harfbuzz")
local memories = require("bind.memory")
local pixel_images = require("draw.pixel_image")
local resampling = require("draw.resampling")
local image_orientation = require("image.orientation")
local mipmap_tiles = require("image.mipmap_tiles")

local abs, ceil, floor, huge, max, min, sqrt = math.abs, math.ceil, math.floor, math.huge, math.max, math.min, math.sqrt
local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift
local PHASES = resampling.PHASES
-- For integer arithmetic on two channels at a time, multiplied by integer weights: ROUNDING_HALVES rounds both, and WEIGHT_BITS is the
-- number of bits in INTEGER_WEIGHT_SUM.
local ROUNDING_HALVES, WEIGHT_BITS, CHANNEL_PAIR_MASK, INTEGER_WEIGHT_SUM = 0x400040, 7, 0xff00ff, resampling.INTEGER_WEIGHT_SUM

--: local Affine = harfbuzz.AffineTransform
--: local Pixels = memories.UInt32s
--: local Scaling = resampling.Scaling
--: local Taps = resampling.Taps
--: TileImage = { tile = mipmap_tiles.MipmapTile, image = pixel_images.PixelImage, tile_placement = mipmap_tiles.TilePlacement, source_box = image_orientation.ImageRectangle }
-- An image that is available in several sizes, split into tiles.
-- is_animated: it's soon replaced by the next frame. Showing an approximation first would flicker, so it's never done for these.
local ImagePyramid = {} --: is_interface(ImagePyramid)
ImagePyramid.is_animated = {} --: is_interface_field(ImagePyramid.is_animated, Boolean)
ImagePyramid.width = {} --: is_interface_field(ImagePyramid.width, Number)
ImagePyramid.height = {} --: is_interface_field(ImagePyramid.height, Number)
ImagePyramid.coarsest_level = {} --: is_interface_field(ImagePyramid.coarsest_level, Number)
ImagePyramid.changes = {} --: is_interface_field(ImagePyramid.changes, change_tracking.ChangeLog)
function ImagePyramid.request_visible_tiles(visible_box, scale, frame_number, is_moving)
	--: is(visible_box, image_orientation.ImageRectangle); is(scale, Number); is(frame_number, Number); is(is_moving, Boolean)
	--: returns(List(TileImage), Boolean)
end
function ImagePyramid.tile(mipmap_tile)
	--: is(mipmap_tile, mipmap_tiles.MipmapTile)
	--: returns(Optional(pixel_images.PixelImage))
end
-- x, y, width, height: the box of the whole image. displayed_frame_number: from 0. Images that aren't animated have only this one.
-- visible_source_box: the part that can become visible by moving, in pixels of the image. nil: all of it.
-- The needed tiles are only determined when it's drawn, so zooming doesn't need a new list.
--: ImagePyramidPaint = { discriminator = "image_pyramid", image_pyramid = ImagePyramid, displayed_frame_number = Number, x = Number, y = Number, width = Number, height = Number, visible_source_box = Optional(image_orientation.ImageRectangle), scaling = Optional(Scaling) }
-- has_unreadable_pixels: the pixels are in a texture, so that the image can't be reduced here.
--: ScaledImagePaint = {
--:   discriminator = "image", image = pixel_images.PixelImage, has_unreadable_pixels = Optional(Boolean),
--:   x = Number, y = Number, width = Number, height = Number, scaling = Optional(Scaling),
--: }
-- What cells are cached for.
--: CellSource = {}
--: extends(pixel_images.PixelImage, CellSource); extends(ImagePyramid, CellSource)
-- Slow work that can be done after drawing an approximation. The box has to be drawn again after `run`.
--: DeferredRenderTask = { x0 = Number, y0 = Number, x1 = Number, y1 = Number, run = Function({}, {}) }
--: is_data_type(DeferredRenderTask)
-- x0, y0, x1, y1: the clip, in device pixels. Only rows and pixels within it can be requested.
-- left, top, right, bottom: the visible part of the target, in device pixels.
-- deferred_render_tasks: where slow work is added. nil: everything is calculated immediately.
--: PaintRegion = {
--:   x0 = Number, y0 = Number, x1 = Number, y1 = Number, left = Number, top = Number, right = Number, bottom = Number,
--:   is_content_moving = Boolean, is_content_resizing_or_rotating = Boolean,
--:   deferred_render_tasks = Optional(List(DeferredRenderTask)),
--: }
-- x0, y0, x1, y1: the part of the original that this draws, in its pixels, without x1 and y1.
-- x, y: the position of the image's top left corner in the original.
-- source_pixels_per_pixel: how many pixels of the original a pixel of the image is wide.
-- device_x0 to device_y1: a box in device pixels that contains all of it, with a small margin.
--: ScaledImagePart = {
--:   image = pixel_images.PixelImage, x0 = Number, y0 = Number, x1 = Number, y1 = Number, x = Number, y = Number,
--:   source_pixels_per_pixel = Number, horizontal_taps = Taps, vertical_taps = Taps,
--:   device_x0 = Number, device_y0 = Number, device_x1 = Number, device_y1 = Number,
--: }
-- device_to_source: from device pixels to pixels of the original.
-- is_approximation: `scaling` is a faster one than requested, because the content is being resized or rotated.
--: ScaledImagePlan = { discriminator = "scaled", device_to_source = Affine, image_parts = List(ScaledImagePart), scaling = Scaling, is_approximation = Boolean }

local M = {}

local ScaledImageRenderer = {}
ScaledImageRenderer.__index = ScaledImageRenderer

-- neighbor_mask: the bit at row * 3 + column is set if that neighbor was available. The tile itself is at 1, 1.
--: ImageWithMargin = { image = pixel_images.PixelImage, margin = Number, neighbor_mask = Number }
-- image_ids: the images it was calculated from.
--: Cell = { is_opaque = Boolean, pixels = Pixels, image_ids = List(Number), last_used = Number }
-- The cached cells of an image at one scale and angle. Positions that only differ by whole pixels use the same grid.
--: Grid = { from_device = Affine, scaling = Scaling, cells = Map(Number, Cell) }

-- LuaJIT returns blocks of at least 128 KB to the system as soon as they're collected, but smaller ones often never. A cell has 144 KB.
local CELL_SIZE = 192
-- 63 MB.
local MAX_CACHED_CELLS = 448
-- If fewer pixels than this aren't cached, they're calculated without showing an approximation first.
local MIN_PIXELS_FOR_PREVIEW = 2 ^ 20
-- The key of a cell is its row times this, plus its column.
local CELL_KEY_ROW_FACTOR = 2 ^ 20

function M.new(memory)
	--: is(memory, memories.Memory)
	--: returns(ScaledImageRenderer)
	local half_size_images, images_with_margin, grids_by_source, image_ids = weak_map(), weak_map(), weak_map(), weak_map()
	--: is(image_ids, Map(pixel_images.PixelImage, Number))
	--: is(half_size_images, Map(pixel_images.PixelImage, pixel_images.PixelImage))
	--: is(images_with_margin, Map(pixel_images.PixelImage, ImageWithMargin))
	--: is(grids_by_source, Map(CellSource, List(Grid)))
	return setmetatable({ memory = memory, half_size_images = half_size_images, images_with_margin = images_with_margin, grids_by_source = grids_by_source, image_ids = image_ids, last_image_id = 0, cached_cell_count = 0, use_count = 0 }, ScaledImageRenderer)
end

-- Cells store numbers instead of images, because references would keep the images from being collected.
function ScaledImageRenderer:get_image_id(image)
	--: is(image, pixel_images.PixelImage)
	--: returns(Number)
	local known_id = self.image_ids[image]
	if known_id then return known_id end
	self.last_image_id = self.last_image_id + 1
	self.image_ids[image] = self.last_image_id
	return self.last_image_id
end

-- The images -----------------------------------------------------------------------------------------------------------

function ScaledImageRenderer:get_half_size_image(image)
	--: is(image, pixel_images.PixelImage)
	--: returns(pixel_images.PixelImage)
	local known_image = self.half_size_images[image]
	if known_image then return known_image end
	local half_size_image = image_halving.create_half_size_image(self.memory, image, function() end)
	self.half_size_images[image] = half_size_image
	return half_size_image
end

-- Returns the tile with a margin copied from its neighbors, and the width of the margin, which can be larger than requested. Where there is
-- no neighbor, the margin repeats the outermost pixels of the tile.
function ScaledImageRenderer:add_margin(pyramid, tile_image, margin)
	--: is(pyramid, ImagePyramid)
	--: is(tile_image, TileImage)
	--: is(margin, Number)
	--: returns(pixel_images.PixelImage, Number)
	local image, tile = tile_image.image, tile_image.tile
	local neighbors, neighbor_mask = {}, 0
	--: is(neighbors, Map(Number, pixel_images.PixelImage))
	for index = 0, 8 do
		local column, row = tile.column + index % 3 - 1, tile.row + floor(index / 3) - 1
		if index ~= 4 and column >= 0 and row >= 0 then
			local neighbor = pyramid.tile({ mipmap_level = tile.mipmap_level, column = column, row = row, frame_number = tile.frame_number })
			if neighbor then neighbors[index], neighbor_mask = neighbor, bor(neighbor_mask, lshift(1, index)) end
		end
	end
	local known = self.images_with_margin[image]
	if known and known.margin >= margin and band(neighbor_mask, bit.bnot(known.neighbor_mask)) == 0 then return known.image, known.margin end
	local tile_width, tile_height = image.width, image.height
	local width, height = tile_width + 2 * margin, tile_height + 2 * margin
	local pixels = self.memory.UInt32s(width * height)
	-- Returns the coordinate in the neighbor for one outside of the tile. nil: the neighbor is too small.
	local function convert_to_neighbor(position, tile_size, neighbor_size)
		--: is(position, Number); is(tile_size, Number); is(neighbor_size, Number)
		--: returns(Optional(Number))
		if position < 0 then return mipmap_tiles.TILE_SIDE_PX + position end
		return position - tile_size < neighbor_size and position - tile_size or nil
	end
	local function get_pixel(x, y)
		--: is(x, Number); is(y, Number)
		--: returns(Number)
		local column, row = x < 0 and 0 or x >= tile_width and 2 or 1, y < 0 and 0 or y >= tile_height and 2 or 1
		local neighbor = neighbors[row * 3 + column]
		if neighbor then
			local neighbor_x, neighbor_y = column == 1 and x or convert_to_neighbor(x, tile_width, neighbor.width), row == 1 and y or convert_to_neighbor(y, tile_height, neighbor.height)
			if neighbor_x and neighbor_y and neighbor_x < neighbor.width and neighbor_y < neighbor.height then return neighbor.pixels:get(neighbor_y * neighbor.width + neighbor_x) end
		end
		return image.pixels:get(max(0, min(tile_height - 1, y)) * tile_width + max(0, min(tile_width - 1, x)))
	end
	for y = -margin, tile_height + margin - 1 do
		local offset = (y + margin) * width + margin
		if y >= 0 and y < tile_height then
			pixels:copy(offset, image.pixels, y * tile_width, tile_width)
			for x = 1, margin do
				pixels:set(offset - x, get_pixel(-x, y))
				pixels:set(offset + tile_width - 1 + x, get_pixel(tile_width - 1 + x, y))
			end
		else
			for x = -margin, tile_width + margin - 1 do pixels:set(offset + x, get_pixel(x, y)) end
		end
	end
	local image_with_margin = { image = { pixels = pixels, width = width, height = height }, margin = margin, neighbor_mask = neighbor_mask }
	--: is(image_with_margin, ImageWithMargin)
	self.images_with_margin[image] = image_with_margin
	return image_with_margin.image, margin
end

-- Plans -----------------------------------------------------------------------------------------------------------------

function ScaledImageRenderer:create_plan(paint, from_device, region)
	-- Returns nil if nothing is visible. from_device: from device pixels to the coordinates of the paint.
	--: is(paint, OneOf(ImagePyramidPaint, ScaledImagePaint))
	--: is(from_device, Affine)
	--: is(region, PaintRegion)
	--: returns(Optional(ScaledImagePlan))
	local pyramid, image, visible_source_box = nil, nil, nil
	--: is(pyramid, Optional(ImagePyramid)); is(image, Optional(pixel_images.PixelImage)); is(visible_source_box, Optional(image_orientation.ImageRectangle))
	if paint.discriminator == "image_pyramid" then pyramid, visible_source_box = paint.image_pyramid, paint.visible_source_box else image = paint.image end
	local width, height = pyramid and pyramid.width or image and image.width or 0, pyramid and pyramid.height or image and image.height or 0
	if width <= 0 or height <= 0 or paint.width <= 0 or paint.height <= 0 then return nil end
	local scale_x, scale_y = width / paint.width, height / paint.height
	local device_to_source = { a = from_device.a * scale_x, b = from_device.b * scale_y, c = from_device.c * scale_x, d = from_device.d * scale_y, e = (from_device.e - paint.x) * scale_x, f = (from_device.f - paint.y) * scale_y }
	--: is(device_to_source, Affine)
	local source_to_device = affines.invert(device_to_source)
	if not source_to_device then return nil end
	local scaling, is_approximation = paint.scaling or resampling.linear, false
	local approximate_scaling = scaling.scaling_while_resizing
	-- Results are cached, but only for content that keeps its size and angle.
	if approximate_scaling and region.is_content_resizing_or_rotating then scaling, is_approximation = approximate_scaling, true end
	-- The width and height of a device pixel, in pixels of the original.
	local source_pixels_per_column, source_pixels_per_row = sqrt(device_to_source.a * device_to_source.a + device_to_source.c * device_to_source.c), sqrt(device_to_source.b * device_to_source.b + device_to_source.d * device_to_source.d)
	local min_source_pixels, oversampling = min(source_pixels_per_column, source_pixels_per_row), 2 ^ scaling.source_oversampling_log2
	local image_parts = {}
	--: is(image_parts, List(ScaledImagePart))
	local is_axis_aligned = device_to_source.b == 0 and device_to_source.c == 0
	local function add_part(source_image, x0, y0, x1, y1, x, y, source_pixels_per_pixel)
		--: is(source_image, pixel_images.PixelImage)
		--: is(x0, Number); is(y0, Number); is(x1, Number); is(y1, Number); is(x, Number); is(y, Number); is(source_pixels_per_pixel, Number)
		--: returns()
		local device_x0, device_y0, device_x1, device_y1 = affines.transform_bounds(source_to_device, x0, y0, x1, y1)
		device_x0, device_y0, device_x1, device_y1 = floor(device_x0) - 1, floor(device_y0) - 1, ceil(device_x1) + 1, ceil(device_y1) + 1
		-- Extends the outer parts beyond the edges of the original, for pixels that are only partly covered. The part of the original
		-- itself is never reduced to the surface, because cached cells are also used for other surfaces and positions.
		local touches_left, touches_top, touches_right, touches_bottom = x0 <= 0, y0 <= 0, x1 >= width, y1 >= height
		if touches_left then x0 = -huge end
		if touches_top then y0 = -huge end
		if touches_right then x1 = huge end
		if touches_bottom then y1 = huge end
		if not is_axis_aligned then
			if touches_left or touches_top or touches_right or touches_bottom then device_x0, device_y0, device_x1, device_y1 = min(device_x0, region.left), min(device_y0, region.top), max(device_x1, region.right), max(device_y1, region.bottom) end
		else
			if device_to_source.a < 0 then touches_left, touches_right = touches_right, touches_left end
			if device_to_source.d < 0 then touches_top, touches_bottom = touches_bottom, touches_top end
			if touches_left then device_x0 = min(device_x0, region.left) end
			if touches_top then device_y0 = min(device_y0, region.top) end
			if touches_right then device_x1 = max(device_x1, region.right) end
			if touches_bottom then device_y1 = max(device_y1, region.bottom) end
		end
		if device_x0 >= region.right or device_y0 >= region.bottom or device_x1 <= region.left or device_y1 <= region.top then return end
		image_parts[#image_parts + 1] = { image = source_image, x0 = x0, y0 = y0, x1 = x1, y1 = y1, x = x, y = y, source_pixels_per_pixel = source_pixels_per_pixel, horizontal_taps = resampling.get_taps(self.memory, scaling, source_pixels_per_column / source_pixels_per_pixel),
			vertical_taps = resampling.get_taps(self.memory, scaling, source_pixels_per_row / source_pixels_per_pixel), device_x0 = device_x0, device_y0 = device_y0, device_x1 = device_x1, device_y1 = device_y1 }
	end
	-- Reduces the image until it has less than twice as many pixels as needed.
	local function halve_while_too_large(source_image, source_pixels_per_pixel)
		--: is(source_image, pixel_images.PixelImage)
		--: is(source_pixels_per_pixel, Number)
		--: returns(pixel_images.PixelImage, Number)
		while min_source_pixels / source_pixels_per_pixel >= 2 * oversampling * 0.995 and max(source_image.width, source_image.height) > 1 do source_image, source_pixels_per_pixel = self:get_half_size_image(source_image), source_pixels_per_pixel * 2 end
		return source_image, source_pixels_per_pixel
	end
	if image then
		local smaller_image, source_pixels_per_pixel = image, 1
		local has_unreadable_pixels = paint.discriminator == "image" and paint.has_unreadable_pixels
		if not has_unreadable_pixels then smaller_image, source_pixels_per_pixel = halve_while_too_large(image, 1) end
		add_part(smaller_image, 0, 0, width, height, 0, 0, source_pixels_per_pixel)
	elseif pyramid then
		local x0, y0, x1, y1 = affines.transform_bounds(device_to_source, region.left, region.top, region.right, region.bottom)
		if visible_source_box then x0, y0, x1, y1 = max(x0, visible_source_box.x), max(y0, visible_source_box.y), min(x1, visible_source_box.x + visible_source_box.width), min(y1, visible_source_box.y + visible_source_box.height) end
		x0, y0, x1, y1 = max(0, x0), max(0, y0), min(width, x1), min(height, y1)
		if x0 >= x1 or y0 >= y1 then return nil end
		local tile_images = pyramid.request_visible_tiles({ x = x0, y = y0, width = x1 - x0, height = y1 - y0 }, oversampling / min_source_pixels, paint.discriminator == "image_pyramid" and paint.displayed_frame_number or 0, region.is_content_resizing_or_rotating)
		for _, tile_image in ipairs(tile_images) do
			local placement, source_box, source_pixels_per_pixel = tile_image.tile_placement, tile_image.source_box, 2 ^ tile_image.tile.mipmap_level
			local image_to_draw, margin = tile_image.image, 0
			if tile_image.tile.mipmap_level == pyramid.coarsest_level then image_to_draw, source_pixels_per_pixel = halve_while_too_large(image_to_draw, source_pixels_per_pixel)
			else image_to_draw, margin = self:add_margin(pyramid, tile_image, scaling.source_oversampling_log2 > 0 and resampling.MAX_TAPS_PER_SIDE or 4) end
			add_part(image_to_draw, source_box.x, source_box.y, source_box.x + source_box.width, source_box.y + source_box.height, placement.x - margin * source_pixels_per_pixel, placement.y - margin * source_pixels_per_pixel, source_pixels_per_pixel)
		end
	end
	if #image_parts == 0 then return nil end
	return { discriminator = "scaled", device_to_source = device_to_source, image_parts = image_parts, scaling = scaling, is_approximation = is_approximation }
end

-- Resampling ------------------------------------------------------------------------------------------------------------

local function round_to_byte(value) return value <= 0 and 0 or value >= 255 and 255 or floor(value + 0.5) end

-- The components are premultiplied, so they are limited to the alpha.
local function pack_pixel(red, green, blue, alpha)
	alpha = round_to_byte(alpha)
	return bor(lshift(alpha, 24), lshift(min(alpha, round_to_byte(red)), 16), lshift(min(alpha, round_to_byte(green)), 8), min(alpha, round_to_byte(blue)))
end

-- For Scalings with integer weights: resampled rows, by slot, with two channels per number.
--: IntegerResampling = {
--:   horizontal_weights = memories.Int32s, vertical_weights = memories.Int32s, red_blue_rows = List(memories.Int32s),
--:   alpha_green_rows = List(memories.Int32s),
--: }
-- An image part that isn't rotated or skewed. Its rows are resampled horizontally first, and kept until their slot is needed for another.
-- first_source_columns, weight_offsets: for each device pixel, the first pixel of the image row and the offset of its weights.
-- resampled_rows: by slot, with four channels per pixel. Empty if integer_resampling is used.
-- row_by_slot: which row of the image each slot contains.
--: AxisAlignedPart = {
--:   integer_resampling = Optional(IntegerResampling), image_part = ScaledImagePart, first_visible_x = Number, visible_end_x = Number,
--:   first_source_columns = memories.Int32s, weight_offsets = memories.Int32s, resampled_rows = memories.Floats,
--:   row_by_slot = Map(Number, Number),
--: }

-- Returns the last pixel whose center is at or before a position, and the distance from its center, in steps of 1 / PHASES.
local function find_source_pixel(position, image_start, source_pixels_per_pixel)
	--: is(position, Number); is(image_start, Number); is(source_pixels_per_pixel, Number)
	--: returns(Number, Number)
	local pixel_position = (position - image_start) / source_pixels_per_pixel - 0.5
	local pixel = floor(pixel_position)
	local phase = floor((pixel_position - pixel) * PHASES + 0.5)
	if phase == PHASES then return pixel + 1, 0 end
	return pixel, phase
end

local function create_axis_aligned_part(memory, from_device, image_part, x0, x1)
	--: is(memory, memories.Memory)
	--: is(from_device, Affine)
	--: is(image_part, ScaledImagePart)
	--: is(x0, Number); is(x1, Number)
	--: returns(Optional(AxisAlignedPart))
	local width, first_x, end_x = x1 - x0, huge, -huge
	local first_source_columns, weight_offsets = memory.Int32s(width), memory.Int32s(width)
	for x = max(x0, image_part.device_x0), min(x1, image_part.device_x1) - 1 do
		local source_x = from_device.a * (x + 0.5) + from_device.e
		if source_x >= image_part.x0 and source_x < image_part.x1 then
			first_x, end_x = min(first_x, x), x + 1
			local source_column, source_phase = find_source_pixel(source_x, image_part.x, image_part.source_pixels_per_pixel)
			first_source_columns:set(x - x0, source_column + image_part.horizontal_taps.first_tap_offset) weight_offsets:set(x - x0, source_phase * image_part.horizontal_taps.tap_count)
		end
	end
	if first_x >= end_x then return nil end
	local horizontal_weights, vertical_weights, integer_resampling = image_part.horizontal_taps.integer_weights, image_part.vertical_taps.integer_weights, nil --: is(integer_resampling, Optional(IntegerResampling))
	if horizontal_weights and vertical_weights then
		local red_blue_rows, alpha_green_rows = {}, {} --: is(red_blue_rows, List(memories.Int32s)); is(alpha_green_rows, List(memories.Int32s))
		for slot = 1, image_part.vertical_taps.tap_count do red_blue_rows[slot], alpha_green_rows[slot] = memory.Int32s(width), memory.Int32s(width) end
		integer_resampling = { horizontal_weights = horizontal_weights, vertical_weights = vertical_weights, red_blue_rows = red_blue_rows, alpha_green_rows = alpha_green_rows }
	end
	return { integer_resampling = integer_resampling, image_part = image_part, first_visible_x = first_x, visible_end_x = end_x, first_source_columns = first_source_columns, weight_offsets = weight_offsets, resampled_rows = memory.Floats(integer_resampling and 0 or 4 * width * image_part.vertical_taps.tap_count), row_by_slot = {} }
end

-- Resamples a row of the image horizontally, if it isn't in its slot yet. Returns the offset of the slot in resampled_rows.
local function resample_row(part, source_row, left, width)
	--: is(part, AxisAlignedPart)
	--: is(source_row, Number); is(left, Number); is(width, Number)
	--: returns(Number)
	local image_part, resampled_rows = part.image_part, part.resampled_rows
	local image, taps = image_part.image, image_part.horizontal_taps
	source_row = max(0, min(image.height - 1, source_row))
	local slot = source_row % image_part.vertical_taps.tap_count
	local slot_offset = 4 * width * slot
	if part.row_by_slot[slot] == source_row then return slot_offset end
	part.row_by_slot[slot] = source_row
	local pixels, weights, tap_count, last_column, first_source_columns, weight_offsets, row_offset = image.pixels, taps.weights, taps.tap_count, image.width - 1, part.first_source_columns, part.weight_offsets, source_row * image.width
	for x = part.first_visible_x - left, part.visible_end_x - left - 1 do
		local source_column, weight_offset, red, green, blue, alpha = first_source_columns:get(x), weight_offsets:get(x), 0, 0, 0, 0
		for tap = 0, tap_count - 1 do
			local color, weight = pixels:get(row_offset + max(0, min(last_column, source_column + tap))), weights:get(weight_offset + tap)
			alpha, red = alpha + rshift(color, 24) * weight, red + band(rshift(color, 16), 255) * weight
			green, blue = green + band(rshift(color, 8), 255) * weight, blue + band(color, 255) * weight
		end
		local offset = slot_offset + 4 * x
		resampled_rows:set(offset, red) resampled_rows:set(offset + 1, green) resampled_rows:set(offset + 2, blue) resampled_rows:set(offset + 3, alpha)
	end
	return slot_offset
end

-- The same with integer weights. Returns the slot.
local function resample_row_with_integers(part, integer_resampling, source_row, left)
	--: is(part, AxisAlignedPart); is(integer_resampling, IntegerResampling)
	--: is(source_row, Number); is(left, Number)
	--: returns(Number)
	local image_part = part.image_part
	local image, tap_count = image_part.image, image_part.horizontal_taps.tap_count
	source_row = max(0, min(image.height - 1, source_row))
	local slot = source_row % image_part.vertical_taps.tap_count + 1
	local red_blue_row, alpha_green_row = integer_resampling.red_blue_rows[slot], integer_resampling.alpha_green_rows[slot]
	if part.row_by_slot[slot] == source_row or not red_blue_row or not alpha_green_row then return slot end
	part.row_by_slot[slot] = source_row
	local pixels, weights, first_source_columns, weight_offsets, row_offset, last_column, first_x, last_x = image.pixels, integer_resampling.horizontal_weights, part.first_source_columns, part.weight_offsets, source_row * image.width, image.width - 1, part.first_visible_x - left, part.visible_end_x - left - 1
	-- If no index is outside of the row, which is the usual case, they don't have to be limited, which is faster.
	local column_at_start, column_at_end = first_source_columns:get(first_x), first_source_columns:get(last_x)
	local is_within = min(column_at_start, column_at_end) >= 0 and max(column_at_start, column_at_end) + tap_count - 1 <= last_column
	if tap_count == 2 and is_within then
		for x = first_x, last_x do
			local offset, weight_offset = row_offset + first_source_columns:get(x), weight_offsets:get(x)
			local color0, color1, weight0 = pixels:get(offset), pixels:get(offset + 1), weights:get(weight_offset)
			local weight1 = INTEGER_WEIGHT_SUM - weight0
			red_blue_row:set(x, band(rshift(band(color0, CHANNEL_PAIR_MASK) * weight0 + band(color1, CHANNEL_PAIR_MASK) * weight1 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK))
			alpha_green_row:set(x, band(rshift(band(rshift(color0, 8), CHANNEL_PAIR_MASK) * weight0 + band(rshift(color1, 8), CHANNEL_PAIR_MASK) * weight1 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK))
		end
		return slot
	elseif tap_count == 4 and is_within then
		for x = first_x, last_x do
			local offset, weight_offset = row_offset + first_source_columns:get(x), weight_offsets:get(x)
			local color0, color1, color2, color3, weight0, weight1, weight2 = pixels:get(offset), pixels:get(offset + 1), pixels:get(offset + 2), pixels:get(offset + 3), weights:get(weight_offset), weights:get(weight_offset + 1), weights:get(weight_offset + 2)
			local weight3 = INTEGER_WEIGHT_SUM - weight0 - weight1 - weight2
			red_blue_row:set(x, band(rshift(band(color0, CHANNEL_PAIR_MASK) * weight0 + band(color1, CHANNEL_PAIR_MASK) * weight1 + band(color2, CHANNEL_PAIR_MASK) * weight2 + band(color3, CHANNEL_PAIR_MASK) * weight3 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK))
			alpha_green_row:set(x, band(rshift(band(rshift(color0, 8), CHANNEL_PAIR_MASK) * weight0 + band(rshift(color1, 8), CHANNEL_PAIR_MASK) * weight1 + band(rshift(color2, 8), CHANNEL_PAIR_MASK) * weight2 + band(rshift(color3, 8), CHANNEL_PAIR_MASK) * weight3 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK))
		end
		return slot
	elseif tap_count == 2 then
		for x = first_x, last_x do
			local source_column, weight_offset = first_source_columns:get(x), weight_offsets:get(x)
			local color0, color1, weight0, weight1 = pixels:get(row_offset + max(0, min(last_column, source_column))), pixels:get(row_offset + max(0, min(last_column, source_column + 1))), weights:get(weight_offset), weights:get(weight_offset + 1)
			red_blue_row:set(x, band(rshift(band(color0, CHANNEL_PAIR_MASK) * weight0 + band(color1, CHANNEL_PAIR_MASK) * weight1 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK))
			alpha_green_row:set(x, band(rshift(band(rshift(color0, 8), CHANNEL_PAIR_MASK) * weight0 + band(rshift(color1, 8), CHANNEL_PAIR_MASK) * weight1 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK))
		end
		return slot
	end
	red_blue_row:fill(first_x, last_x - first_x + 1, ROUNDING_HALVES)
	alpha_green_row:fill(first_x, last_x - first_x + 1, ROUNDING_HALVES)
	for tap = 0, tap_count - 1 do
		for x = first_x, last_x do
			local color, weight = pixels:get(row_offset + max(0, min(last_column, first_source_columns:get(x) + tap))), weights:get(weight_offsets:get(x) + tap)
			red_blue_row:set(x, red_blue_row:get(x) + band(color, CHANNEL_PAIR_MASK) * weight)
			alpha_green_row:set(x, alpha_green_row:get(x) + band(rshift(color, 8), CHANNEL_PAIR_MASK) * weight)
		end
	end
	for x = first_x, last_x do
		red_blue_row:set(x, band(rshift(red_blue_row:get(x), WEIGHT_BITS), CHANNEL_PAIR_MASK))
		alpha_green_row:set(x, band(rshift(alpha_green_row:get(x), WEIGHT_BITS), CHANNEL_PAIR_MASK))
	end
	return slot
end

-- Calculates the pixels of a plan from x0 to x1, row by row.
local ScaledRowWriter = {}
ScaledRowWriter.__index = ScaledRowWriter

-- known_part_by_image_part: shared by cells in the same column, whose rows can be the ones after those of the cell above. It's filled here.
-- nil: not shared.
local function create_scaled_row_writer(memory, from_device, image_parts, x0, x1, known_part_by_image_part)
	--: is(known_part_by_image_part, Optional(Map(ScaledImagePart, AxisAlignedPart)))
	--: is(memory, memories.Memory)
	--: is(from_device, Affine)
	--: is(image_parts, List(ScaledImagePart))
	--: is(x0, Number); is(x1, Number)
	--: returns(ScaledRowWriter)
	local is_upright, axis_aligned_parts = from_device.b == 0 and from_device.c == 0, {}
	--: is(axis_aligned_parts, List(AxisAlignedPart))
	if is_upright then
		for _, image_part in ipairs(image_parts) do
			local axis_aligned_part = known_part_by_image_part and known_part_by_image_part[image_part] or create_axis_aligned_part(memory, from_device, image_part, x0, x1)
			if axis_aligned_part then
				axis_aligned_parts[#axis_aligned_parts + 1] = axis_aligned_part
				if known_part_by_image_part then known_part_by_image_part[image_part] = axis_aligned_part end
			end
		end
	end
	-- Two channels per number.
	local red_blue_sums, alpha_green_sums = memory.Int32s(x1 - x0), memory.Int32s(x1 - x0)
	return setmetatable({ from_device = from_device, image_parts = image_parts, x0 = x0, x1 = x1, is_upright = is_upright, axis_aligned_parts = axis_aligned_parts, channel_sums = memory.Floats(4 * (x1 - x0)), red_blue_sums = red_blue_sums, alpha_green_sums = alpha_green_sums }, ScaledRowWriter)
end

-- Writes pixels from_x to to_x of row y. Pixel x is written to out[offset + x]. to_x isn't included.
function ScaledRowWriter:write_row_part(y, out, offset, from_x, to_x)
	--: is(out, Pixels)
	--: is(y, Number); is(offset, Number); is(from_x, Number); is(to_x, Number)
	--: returns()
	out:fill(offset + from_x, to_x - from_x, 0)
	if self.is_upright then return self:write_axis_aligned_row_part(y, out, offset, from_x, to_x) end
	local from_device = self.from_device
	for _, image_part in ipairs(self.image_parts) do
		if y >= image_part.device_y0 and y < image_part.device_y1 then
			local image, horizontal_taps, vertical_taps = image_part.image, image_part.horizontal_taps, image_part.vertical_taps
			local pixels, width, last_column, last_row, first_column_offset, first_row_offset = image.pixels, image.width, image.width - 1, image.height - 1, horizontal_taps.first_tap_offset, vertical_taps.first_tap_offset
			local column_tap_count, row_tap_count, column_weights, row_weights = horizontal_taps.tap_count, vertical_taps.tap_count, horizontal_taps.weights, vertical_taps.weights
			for x = max(from_x, image_part.device_x0), min(to_x, image_part.device_x1) - 1 do
				local source_x, source_y = from_device.a * (x + 0.5) + from_device.c * (y + 0.5) + from_device.e, from_device.b * (x + 0.5) + from_device.d * (y + 0.5) + from_device.f
				if source_x >= image_part.x0 and source_x < image_part.x1 and source_y >= image_part.y0 and source_y < image_part.y1 then
					local source_column, column_phase = find_source_pixel(source_x, image_part.x, image_part.source_pixels_per_pixel)
					local source_row, row_phase = find_source_pixel(source_y, image_part.y, image_part.source_pixels_per_pixel)
					local red, green, blue, alpha = 0, 0, 0, 0
					for row_tap = 0, row_tap_count - 1 do
						local row_offset, weight = max(0, min(last_row, source_row + first_row_offset + row_tap)) * width, row_weights:get(row_phase * row_tap_count + row_tap)
						if weight ~= 0 then
							for column_tap = 0, column_tap_count - 1 do
								local color, pixel_weight = pixels:get(row_offset + max(0, min(last_column, source_column + first_column_offset + column_tap))), weight * column_weights:get(column_phase * column_tap_count + column_tap)
								alpha, red = alpha + rshift(color, 24) * pixel_weight, red + band(rshift(color, 16), 255) * pixel_weight
								green, blue = green + band(rshift(color, 8), 255) * pixel_weight, blue + band(color, 255) * pixel_weight
							end
						end
					end
					out:set(offset + x, pack_pixel(red, green, blue, alpha))
				end
			end
		end
	end
end

-- Writes one row of a part with integer weights. source_row, phase: as returned by find_source_pixel.
function ScaledRowWriter:write_with_integers(part, integer_resampling, source_row, phase, out, offset, x0, x1)
	--: is(part, AxisAlignedPart); is(integer_resampling, IntegerResampling); is(source_row, Number); is(phase, Number)
	--: is(out, Pixels); is(offset, Number); is(x0, Number); is(x1, Number)
	--: returns()
	local left, tap_count, weights = self.x0, part.image_part.vertical_taps.tap_count, integer_resampling.vertical_weights
	local first_row, first_index, last_index = source_row + part.image_part.vertical_taps.first_tap_offset, x0 - left, x1 - left - 1
	offset = offset + left
	if tap_count == 2 then
		local weight0, weight1 = weights:get(phase * 2), weights:get(phase * 2 + 1)
		local slot0 = resample_row_with_integers(part, integer_resampling, weight0 ~= 0 and first_row or first_row + 1, left)
		local slot1 = weight1 ~= 0 and resample_row_with_integers(part, integer_resampling, first_row + 1, left) or slot0
		local red_blue0, alpha_green0, red_blue1, alpha_green1 = integer_resampling.red_blue_rows[slot0], integer_resampling.alpha_green_rows[slot0], integer_resampling.red_blue_rows[slot1], integer_resampling.alpha_green_rows[slot1]
		if not red_blue0 or not alpha_green0 or not red_blue1 or not alpha_green1 then return end
		for x = first_index, last_index do
			out:set(offset + x, bor(band(rshift(red_blue0:get(x) * weight0 + red_blue1:get(x) * weight1 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK), lshift(band(rshift(alpha_green0:get(x) * weight0 + alpha_green1:get(x) * weight1 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK), 8)))
		end
		return
	end
	if tap_count == 4 then
		local slot0, slot1, slot2, slot3 = resample_row_with_integers(part, integer_resampling, first_row, left), resample_row_with_integers(part, integer_resampling, first_row + 1, left), resample_row_with_integers(part, integer_resampling, first_row + 2, left), resample_row_with_integers(part, integer_resampling, first_row + 3, left)
		local weight0, weight1, weight2, weight3 = weights:get(phase * 4), weights:get(phase * 4 + 1), weights:get(phase * 4 + 2), weights:get(phase * 4 + 3)
		local red_blue_rows, alpha_green_rows = integer_resampling.red_blue_rows, integer_resampling.alpha_green_rows
		local red_blue0, red_blue1, red_blue2, red_blue3, alpha_green0, alpha_green1, alpha_green2, alpha_green3 = red_blue_rows[slot0], red_blue_rows[slot1], red_blue_rows[slot2], red_blue_rows[slot3], alpha_green_rows[slot0], alpha_green_rows[slot1], alpha_green_rows[slot2], alpha_green_rows[slot3]
		if not red_blue0 or not red_blue1 or not red_blue2 or not red_blue3 or not alpha_green0 or not alpha_green1 or not alpha_green2 or not alpha_green3 then return end
		for x = first_index, last_index do
			out:set(offset + x, bor(band(rshift(red_blue0:get(x) * weight0 + red_blue1:get(x) * weight1 + red_blue2:get(x) * weight2 + red_blue3:get(x) * weight3 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK),
				lshift(band(rshift(alpha_green0:get(x) * weight0 + alpha_green1:get(x) * weight1 + alpha_green2:get(x) * weight2 + alpha_green3:get(x) * weight3 + ROUNDING_HALVES, WEIGHT_BITS), CHANNEL_PAIR_MASK), 8)))
		end
		return
	end
	local red_blue_sums, alpha_green_sums = self.red_blue_sums, self.alpha_green_sums
	red_blue_sums:fill(first_index, last_index - first_index + 1, ROUNDING_HALVES)
	alpha_green_sums:fill(first_index, last_index - first_index + 1, ROUNDING_HALVES)
	for tap = 0, tap_count - 1 do
		local weight = weights:get(phase * tap_count + tap)
		if weight ~= 0 then
			local slot = resample_row_with_integers(part, integer_resampling, first_row + tap, left)
			local red_blue_row, alpha_green_row = integer_resampling.red_blue_rows[slot], integer_resampling.alpha_green_rows[slot]
			if red_blue_row and alpha_green_row then
				for x = first_index, last_index do
					red_blue_sums:set(x, red_blue_sums:get(x) + red_blue_row:get(x) * weight)
					alpha_green_sums:set(x, alpha_green_sums:get(x) + alpha_green_row:get(x) * weight)
				end
			end
		end
	end
	for x = first_index, last_index do out:set(offset + x, bor(band(rshift(red_blue_sums:get(x), WEIGHT_BITS), CHANNEL_PAIR_MASK), lshift(band(rshift(alpha_green_sums:get(x), WEIGHT_BITS), CHANNEL_PAIR_MASK), 8))) end
end

function ScaledRowWriter:write_axis_aligned_row_part(y, out, offset, from_x, to_x)
	--: is(out, Pixels)
	--: is(y, Number); is(offset, Number); is(from_x, Number); is(to_x, Number)
	--: returns()
	local from_device, left, width, channel_sums = self.from_device, self.x0, self.x1 - self.x0, self.channel_sums
	local source_y = from_device.d * (y + 0.5) + from_device.f
	for _, part in ipairs(self.axis_aligned_parts) do
		local image_part = part.image_part
		local x0, x1 = max(from_x, part.first_visible_x), min(to_x, part.visible_end_x)
		if source_y >= image_part.y0 and source_y < image_part.y1 and x0 < x1 then
			local source_row, phase = find_source_pixel(source_y, image_part.y, image_part.source_pixels_per_pixel)
			local integer_resampling = part.integer_resampling
			if integer_resampling then
				self:write_with_integers(part, integer_resampling, source_row, phase, out, offset, x0, x1)
				continue
			end
			local vertical_taps, resampled_rows, offset_in_sums, channel_count = image_part.vertical_taps, part.resampled_rows, 4 * (x0 - left), 4 * (x1 - x0)
			channel_sums:fill(offset_in_sums, channel_count, 0)
			for tap = 0, vertical_taps.tap_count - 1 do
				local weight = vertical_taps.weights:get(phase * vertical_taps.tap_count + tap)
				if weight ~= 0 then
					local slot_offset = resample_row(part, source_row + vertical_taps.first_tap_offset + tap, left, width)
					for index = offset_in_sums, offset_in_sums + channel_count - 1 do channel_sums:set(index, channel_sums:get(index) + resampled_rows:get(slot_offset + index) * weight) end
				end
			end
			for x = x0, x1 - 1 do
				local index = 4 * (x - left)
				out:set(offset + x, pack_pixel(channel_sums:get(index), channel_sums:get(index + 1), channel_sums:get(index + 2), channel_sums:get(index + 3)))
			end
		end
	end
end

-- For content that is moving.
local UncachedRows = {}
UncachedRows.__index = UncachedRows

function UncachedRows:write_row(y, out, x0, x1)
	--: is(y, Number); is(out, Pixels); is(x0, Number); is(x1, Number)
	--: returns()
	self.row_writer:write_row_part(y, out, 0, x0, x1)
end

-- Copies pixels from cached cells. origin_x, origin_y: the device pixel at the origin of the grid.
local CachedRows = {}
CachedRows.__index = CachedRows

-- Returns the grid, and the device pixel at its origin.
function ScaledImageRenderer:get_cell_grid(source, from_device, scaling)
	--: is(source, CellSource)
	--: is(from_device, Affine)
	--: is(scaling, Scaling)
	--: returns(Grid, Number, Number)
	local grids, origin_x, origin_y, grid_affine = self.grids_by_source[source] or {}, 0, 0, from_device
	--: is(grids, List(Grid))
	if from_device.b == 0 and from_device.c == 0 then
		origin_x, origin_y = floor(-from_device.e / from_device.a), floor(-from_device.f / from_device.d)
		local affine_from_origin = { a = from_device.a, b = 0, c = 0, d = from_device.d, e = from_device.e + from_device.a * origin_x, f = from_device.f + from_device.d * origin_y }
		--: is(affine_from_origin, Affine)
		grid_affine = affine_from_origin
	end
	local function is_near(value, other, magnitude)
		--: is(value, Number); is(other, Number); is(magnitude, Number)
		--: returns(Boolean)
		return abs(value - other) <= 1e-5 * abs(magnitude)
	end
	for _, grid in ipairs(grids) do
		local other_affine = grid.from_device
		if grid.scaling == scaling and abs(other_affine.a - grid_affine.a) + abs(other_affine.b - grid_affine.b) + abs(other_affine.c - grid_affine.c) + abs(other_affine.d - grid_affine.d) < 1e-9 * (abs(grid_affine.a) + abs(grid_affine.b))
			and is_near(other_affine.e, grid_affine.e, abs(grid_affine.a) + abs(grid_affine.c)) and is_near(other_affine.f, grid_affine.f, abs(grid_affine.b) + abs(grid_affine.d)) then return grid, origin_x, origin_y end
	end
	local new_grid = { from_device = grid_affine, scaling = scaling, cells = {} }
	--: is(new_grid, Grid)
	grids[#grids + 1] = new_grid
	self.grids_by_source[source] = grids
	return new_grid, origin_x, origin_y
end

-- If there are too many cells, removes the quarter that wasn't used for the longest time.
function ScaledImageRenderer:evict_old_cells()
	--: returns()
	local uses = {}
	--: is(uses, List(Number))
	for _, grids in pairs(self.grids_by_source) do
		for _, grid in ipairs(grids) do
			for _, cell in pairs(grid.cells) do uses[#uses + 1] = cell.last_used end
		end
	end
	self.cached_cell_count = #uses
	if #uses <= MAX_CACHED_CELLS then return end
	table.sort(uses)
	local last_evicted_use = uses[floor(#uses / 4)] or 0
	for _, grids in pairs(self.grids_by_source) do
		for index = #grids, 1, -1 do
			local grid, remaining_count = grids[index], 0
			if grid then
				for key, cell in pairs(grid.cells) do
					if cell.last_used <= last_evicted_use then grid.cells[key], self.cached_cell_count = nil, self.cached_cell_count - 1 else remaining_count = remaining_count + 1 end
				end
				if remaining_count == 0 then table.remove(grids, index) end
			end
		end
	end
end

-- Returns the cell, or nil and a function that creates it.
function CachedRows:find_cell(column, row)
	--: is(column, Number); is(row, Number)
	--: returns(Optional(Cell), Optional(Function({}, { Cell })))
	local scaler, grid, image_ids, image_parts = self.scaler, self.grid, {}, {}
	--: is(image_ids, List(Number))
	--: is(image_parts, List(ScaledImagePart))
	local x, y = column * CELL_SIZE, row * CELL_SIZE
	for _, image_part in ipairs(self.image_parts) do
		if image_part.device_x0 < x + CELL_SIZE and image_part.device_x1 > x and image_part.device_y0 < y + CELL_SIZE and image_part.device_y1 > y then image_ids[#image_ids + 1], image_parts[#image_parts + 1] = scaler:get_image_id(image_part.image), image_part end
	end
	local key = row * CELL_KEY_ROW_FACTOR + column
	local known_cell = grid.cells[key]
	if known_cell and #known_cell.image_ids == #image_ids then
		local is_same = true
		for index, image_id in ipairs(image_ids) do is_same = is_same and known_cell.image_ids[index] == image_id end
		if is_same then
			known_cell.last_used = scaler.use_count
			return known_cell, nil
		end
	end
	return nil, function()
		local known_part_by_image_part = self.known_parts_by_column[column] or {} --: is(known_part_by_image_part, Map(ScaledImagePart, AxisAlignedPart))
		self.known_parts_by_column[column] = known_part_by_image_part
		local pixels, row_writer = scaler.memory.UInt32s(CELL_SIZE * CELL_SIZE), create_scaled_row_writer(scaler.memory, grid.from_device, image_parts, x, x + CELL_SIZE, known_part_by_image_part)
		local row_step = grid.scaling.skips_source_pixels and 2 or 1
		for line = 0, CELL_SIZE - 1 do
			if line % row_step == 0 then row_writer:write_row_part(y + line, pixels, line * CELL_SIZE - x, x, x + CELL_SIZE) else pixels:copy(line * CELL_SIZE, pixels, (line - 1) * CELL_SIZE, CELL_SIZE) end
		end
		if not grid.cells[key] then scaler.cached_cell_count = scaler.cached_cell_count + 1 end
		local common_bits = 0xffffffff
		for index = 0, CELL_SIZE * CELL_SIZE - 1 do common_bits = band(common_bits, pixels:get(index)) end
		local cell = { is_opaque = rshift(common_bits, 24) == 255, pixels = pixels, image_ids = image_ids, last_used = scaler.use_count }
		--: is(cell, Cell)
		grid.cells[key] = cell
		return cell
	end
end

-- Not written in the loop of write_row: LuaJIT doesn't compile a loop with a closure that captures the loop's variable.
local function create_cell_render_function(cached_rows, column, row)
	--: is(cached_rows, CachedRows); is(column, Number); is(row, Number)
	--: returns(Function({}, {}))
	return function() cached_rows:get_cell(column, row) end
end

function CachedRows:write_row(y, out, x0, x1)
	--: is(y, Number); is(out, Pixels); is(x0, Number); is(x1, Number)
	--: returns()
	local left, row = self.origin_x, floor((y - self.origin_y) / CELL_SIZE)
	local line = y - self.origin_y - row * CELL_SIZE
	if row ~= self.current_row then self.current_row, self.current_cells = row, {} end
	self.is_opaque = true
	for column = floor((x0 - left) / CELL_SIZE), floor((x1 - 1 - left) / CELL_SIZE) do
		local cell = self.current_cells[column]
		if not cell then
			local known_cell, create_cell = self:find_cell(column, row)
			local preview_rows, deferred_render_tasks = self.preview_rows, self.deferred_render_tasks
			if known_cell then
				cell = known_cell
			elseif create_cell and preview_rows and deferred_render_tasks then
				cell = preview_rows:get_cell(column, row)
				local deferred_render_task = { x0 = left + column * CELL_SIZE, y0 = self.origin_y + row * CELL_SIZE, x1 = left + (column + 1) * CELL_SIZE, y1 = self.origin_y + (row + 1) * CELL_SIZE, run = create_cell_render_function(self, column, row) }
				--: is(deferred_render_task, DeferredRenderTask)
				deferred_render_tasks[#deferred_render_tasks + 1] = deferred_render_task
			elseif create_cell then
				cell = create_cell()
			end
			if not cell then
				self.is_opaque = false
				return
			end
			self.current_cells[column] = cell
		end
		self.is_opaque = self.is_opaque and cell.is_opaque
		local from_x, to_x = max(x0, left + column * CELL_SIZE), min(x1, left + (column + 1) * CELL_SIZE)
		out:copy(from_x, cell.pixels, line * CELL_SIZE + from_x - left - column * CELL_SIZE, to_x - from_x)
	end
end

function CachedRows:get_cell(column, row)
	--: is(column, Number); is(row, Number)
	--: returns(Optional(Cell))
	local cell, create_cell = self:find_cell(column, row)
	if cell then return cell end
	return create_cell and create_cell() or nil
end

-- preview_scaling: what to draw until the deferred tasks are done. nil: the plan's scaling_while_resizing. Without deferred_render_tasks,
-- there is no approximation.
function ScaledImageRenderer:create_cached_rows(source, plan, deferred_render_tasks, preview_scaling)
	--: is(preview_scaling, Optional(Scaling))
	--: is(source, CellSource)
	--: is(plan, ScaledImagePlan)
	--: is(deferred_render_tasks, Optional(List(DeferredRenderTask)))
	--: returns(CachedRows)
	local grid, origin_x, origin_y = self:get_cell_grid(source, plan.device_to_source, plan.scaling)
	local image_parts, current_cells, approximate_scaling = {}, {}, preview_scaling or plan.scaling.scaling_while_resizing
	--: is(image_parts, List(ScaledImagePart))
	--: is(current_cells, Map(Number, Cell))
	for index, image_part in ipairs(plan.image_parts) do
		image_parts[index] = { image = image_part.image, x0 = image_part.x0, y0 = image_part.y0, x1 = image_part.x1, y1 = image_part.y1, x = image_part.x, y = image_part.y, source_pixels_per_pixel = image_part.source_pixels_per_pixel, horizontal_taps = image_part.horizontal_taps, vertical_taps = image_part.vertical_taps, device_x0 = image_part.device_x0 - origin_x, device_y0 = image_part.device_y0 - origin_y,
			device_x1 = image_part.device_x1 - origin_x, device_y1 = image_part.device_y1 - origin_y }
	end
	local preview_rows = nil
	--: is(preview_rows, Optional(CachedRows))
	if approximate_scaling and deferred_render_tasks then
		local device_to_source, approximate_parts = plan.device_to_source, {}
		--: is(approximate_parts, List(ScaledImagePart))
		local source_pixels_per_column, source_pixels_per_row = sqrt(device_to_source.a * device_to_source.a + device_to_source.c * device_to_source.c), sqrt(device_to_source.b * device_to_source.b + device_to_source.d * device_to_source.d)
		for index, image_part in ipairs(plan.image_parts) do
			approximate_parts[index] = { image = image_part.image, x0 = image_part.x0, y0 = image_part.y0, x1 = image_part.x1, y1 = image_part.y1, x = image_part.x, y = image_part.y, source_pixels_per_pixel = image_part.source_pixels_per_pixel, horizontal_taps = resampling.get_taps(self.memory, approximate_scaling, source_pixels_per_column / image_part.source_pixels_per_pixel),
				vertical_taps = resampling.get_taps(self.memory, approximate_scaling, source_pixels_per_row / image_part.source_pixels_per_pixel), device_x0 = image_part.device_x0, device_y0 = image_part.device_y0, device_x1 = image_part.device_x1, device_y1 = image_part.device_y1 }
		end
		local approximate_plan = { discriminator = "scaled", device_to_source = device_to_source, image_parts = approximate_parts, scaling = approximate_scaling, is_approximation = true }
		--: is(approximate_plan, ScaledImagePlan)
		preview_rows = self:create_cached_rows(source, approximate_plan, nil, nil)
	end
	local is_opaque, known_parts_by_column = nil, {} --: is(is_opaque, Optional(Boolean)); is(known_parts_by_column, Map(Number, Map(ScaledImagePart, AxisAlignedPart)))
	return setmetatable({ known_parts_by_column = known_parts_by_column, scaler = self, grid = grid, image_parts = image_parts, origin_x = origin_x, origin_y = origin_y, current_row = huge, current_cells = current_cells, is_opaque = is_opaque, preview_rows = preview_rows, deferred_render_tasks = deferred_render_tasks }, CachedRows)
end

-- Returns how many pixels of the visible part aren't cached, or 0 if the visible part is small.
function ScaledImageRenderer:count_uncached_pixels(source, plan, region)
	--: is(source, CellSource); is(plan, ScaledImagePlan); is(region, PaintRegion)
	--: returns(Number)
	local visible_x0, visible_y0, visible_x1, visible_y1 = huge, huge, -huge, -huge
	for _, image_part in ipairs(plan.image_parts) do visible_x0, visible_y0, visible_x1, visible_y1 = min(visible_x0, image_part.device_x0), min(visible_y0, image_part.device_y0), max(visible_x1, image_part.device_x1), max(visible_y1, image_part.device_y1) end
	visible_x0, visible_y0, visible_x1, visible_y1 = max(visible_x0, region.x0), max(visible_y0, region.y0), min(visible_x1, region.x1), min(visible_y1, region.y1)
	if (visible_x1 - visible_x0) * (visible_y1 - visible_y0) < MIN_PIXELS_FOR_PREVIEW or visible_x1 <= visible_x0 then return 0 end
	local grid, origin_x, origin_y = self:get_cell_grid(source, plan.device_to_source, plan.scaling)
	local uncached_cell_count = 0
	for row = floor((visible_y0 - origin_y) / CELL_SIZE), floor((visible_y1 - 1 - origin_y) / CELL_SIZE) do
		for column = floor((visible_x0 - origin_x) / CELL_SIZE), floor((visible_x1 - 1 - origin_x) / CELL_SIZE) do if not grid.cells[row * CELL_KEY_ROW_FACTOR + column] then uncached_cell_count = uncached_cell_count + 1 end end
	end
	return uncached_cell_count * CELL_SIZE * CELL_SIZE
end

function ScaledImageRenderer:create_rows(paint, from_device, region)
	--: is(paint, OneOf(ImagePyramidPaint, ScaledImagePaint))
	--: is(from_device, Affine)
	--: is(region, PaintRegion)
	--: returns(Optional(OneOf(UncachedRows, CachedRows)))
	local plan = self:create_plan(paint, from_device, region)
	if not plan then return nil end
	if region.is_content_moving then
		local is_opaque = nil --: is(is_opaque, Optional(Boolean))
		return setmetatable({ is_opaque = is_opaque, row_writer = create_scaled_row_writer(self.memory, plan.device_to_source, plan.image_parts, region.x0, region.x1, nil) }, UncachedRows)
	end
	self.use_count = self.use_count + 1
	if self.cached_cell_count > MAX_CACHED_CELLS then self:evict_old_cells() end
	local source = nil --: is(source, Optional(CellSource))
	local is_animated = false
	if paint.discriminator == "image_pyramid" then source, is_animated = paint.image_pyramid, paint.image_pyramid.is_animated else source = paint.image end
	if not source then return nil end
	local preview_scaling = not is_animated and plan.scaling.preview_scaling or nil
	if preview_scaling and self:count_uncached_pixels(source, plan, region) < MIN_PIXELS_FOR_PREVIEW then preview_scaling = nil end
	return self:create_cached_rows(source, plan, region.deferred_render_tasks, preview_scaling)
end

M.ImagePyramid = ImagePyramid

return M
