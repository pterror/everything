-- Without a compositing manager, a pixel of an X11 window is either shown or not. This finds the area of the pixels that are mostly opaque.
local memory = require("bind.memory")
local region = require("draw.region")

local MIN_SHOWN_PIXEL = 0x80000000

local M = {}

-- pixels: Premultiplied ARGB in rows of `width` pixels.
-- Returns the area as rectangles from top to bottom, which the Shape extension calls YXBanded, and a text that is equal for equal areas.
function M.list_opaque_rects(pixels, width, height)
	--: is(pixels, memory.UInt32s); is(width, Number); is(height, Number)
	--: returns(List(region.PixelBounds), String)
	local rects, row_keys = {}, {} --: is(rects, List(region.PixelBounds)); is(row_keys, List(String))
	local previous_key, previous_rects = "", {} --: is(previous_rects, List(region.PixelBounds))
	for y = 0, height - 1 do
		local edges, row_offset, is_shown = {}, y * width, false --: is(edges, List(Number))
		for x = 0, width - 1 do
			local is_pixel_shown = pixels:get(row_offset + x) >= MIN_SHOWN_PIXEL
			if is_pixel_shown ~= is_shown then
				edges[#edges + 1] = x
				is_shown = is_pixel_shown
			end
		end
		if is_shown then edges[#edges + 1] = width end
		local key = table.concat(edges, " ")
		if key == previous_key then
			for _, rect in ipairs(previous_rects) do rect[4] = y + 1 end
		else
			previous_key, previous_rects = key, {}
			row_keys[#row_keys + 1] = y .. ":" .. key
			for index = 1, #edges, 2 do
				local rect = { edges[index] or 0, y, edges[index + 1] or 0, y + 1 } --: is(rect, region.PixelBounds)
				rects[#rects + 1], previous_rects[#previous_rects + 1] = rect, rect
			end
		end
	end
	row_keys[#row_keys + 1] = tostring(height)
	return rects, table.concat(row_keys, "\n")
end

return M
