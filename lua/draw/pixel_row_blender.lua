-- What draw.raster does to whole rows of pixels. Each process creates one PixelRowBlender and hands it to what makes surfaces.

--: local memories = require("bind.memory")

local PixelRowBlender = {} --: is_interface(PixelRowBlender)

-- Draws pixel_count source pixels over the destination pixels ("source over"). Both are premultiplied 0xAARRGGBB.
function PixelRowBlender.blend_premultiplied_pixels_source_over(destination_pixels, destination_first_index, source_pixels, source_first_index, pixel_count)
	--: is(destination_pixels, memories.UInt32s); is(destination_first_index, Number); is(source_pixels, memories.UInt32s); is(source_first_index, Number); is(pixel_count, Number)
	--: returns()
end

-- Mixes the opaque color into pixel_count premultiplied destination pixels. Its share of a pixel is the mask's byte times the
-- color's alpha. color: 0xAARRGGBB, not premultiplied, as a whole number from 0 to 2^32 - 1.
function PixelRowBlender.blend_color_through_mask(destination_pixels, destination_first_index, mask_bytes, mask_first_index, pixel_count, color)
	--: is(destination_pixels, memories.UInt32s); is(destination_first_index, Number); is(mask_bytes, memories.Bytes); is(mask_first_index, Number); is(pixel_count, Number); is(color, Number)
	--: returns()
end

-- What is handed the blender, or hands it on.
--: PixelRowBlenderHolder = { pixel_row_blender = PixelRowBlender }
--: is_data_type(PixelRowBlenderHolder)

return { PixelRowBlender = PixelRowBlender }
