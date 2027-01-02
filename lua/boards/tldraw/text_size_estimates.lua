-- Estimates how much space a text takes in tldraw. Its files don't say it: tldraw measures the text with its fonts whenever it shows it.
local M = {}

-- Relative to the text size, about those of common sans-serif fonts.
local NARROW_CHARACTERS, WIDE_CHARACTERS = "[iljtfrI.,:;'|!()%[%] ]", "[mwMW@%%]"
local NARROW_WIDTH, MEDIUM_WIDTH, WIDE_WIDTH, FULL_WIDTH = 0.3, 0.56, 0.86, 1

-- Returns the width of a text without line breaks, and its height if it is wrapped at max_width. nil: it isn't wrapped.
function M.estimate_text_size(text, text_size, line_height_factor, max_width)
	--: is(text, String); is(text_size, Number); is(line_height_factor, Number); is(max_width, Optional(Number))
	--: returns(Number, Number)
	local widest, line_count = 0, 0
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		local _, narrow_count = line:gsub(NARROW_CHARACTERS, "")
		local _, wide_count = line:gsub(WIDE_CHARACTERS, "")
		local _, character_count = line:gsub("[^\128-\191]", "")
		-- Chinese, Japanese and Korean characters, and emoji.
		local _, full_width_count = line:gsub("[\227-\244][\128-\191]+", "")
		local medium_count = math.max(0, character_count - narrow_count - wide_count - full_width_count)
		local width = text_size * (narrow_count * NARROW_WIDTH + medium_count * MEDIUM_WIDTH + wide_count * WIDE_WIDTH + full_width_count * FULL_WIDTH)
		widest = math.max(widest, width)
		line_count = line_count + (max_width and max_width > 0 and math.max(1, math.ceil(width / max_width)) or 1)
	end
	return widest, line_count * text_size * line_height_factor
end

return M
