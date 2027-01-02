-- The areas in which a desktop blurs what is behind a window.
local popups = require("window.popup")

local ceil, floor, min, sqrt = math.ceil, math.floor, math.min, math.sqrt

local M = {}

-- Calls add_rect(x, y, width, height) for whole rectangles that cover the rounded ones, with one per row of pixels at rounded corners.
function M.visit_covering_rects(rounded_rects, add_rect)
	--: is(rounded_rects, List(popups.RoundedRect)); is(add_rect, Function({ Number, Number, Number, Number }, {}))
	--: returns()
	local function add(x, y, width, height)
		--: is(x, Number); is(y, Number); is(width, Number); is(height, Number)
		--: returns()
		if width > 0 and height > 0 then add_rect(x, y, width, height) end
	end
	for _, rect in ipairs(rounded_rects) do
		local x, y = ceil(rect.x), ceil(rect.y)
		local width, height = floor(rect.x + rect.width) - x, floor(rect.y + rect.height) - y
		local radius = floor(min(rect.corner_radius_px, width / 2, height / 2))
		for row = 0, radius - 1 do
			local distance = radius - row - 0.5
			local inset = ceil(radius - sqrt(radius * radius - distance * distance))
			add(x + inset, y + row, width - 2 * inset, 1)
			add(x + inset, y + height - 1 - row, width - 2 * inset, 1)
		end
		add(x, y + radius, width, height - 2 * radius)
	end
end

return M
