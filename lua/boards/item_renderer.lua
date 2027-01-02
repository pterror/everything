-- How the items of a board look, in windows and in pages: which shapes, lines and letters each consists of. A Pen draws them (boards/window_renderer.lua, page/boards/window_renderer.js).
--
--   painting.visible(board, area, scale, moved) -> the items that are seen in this area, in the order in which they're drawn: groups first. scale: logical pixels per unit of the board. What is smaller than half a pixel is left out
--     moved: nil, or a Moved: the items with these ids are drawn dx, dy further than their place says. That is how a drag moves many items without a new board for each movement
--   painting.around(board) -> the box around everything on it, or nil if there's nothing
--   painting.find_items_with_unreadable_text(items, scale) -> the ids of those for whose letters bars are drawn
--   painting.needs(item, sources) -> what sources have for it now: the file, or the picture, or why there's none. It has to be drawn again when one of these is another one
--   painting.item(pen, item, shape_text_padding, colors, sources, is_far): draws it, in units of the board. shape_text_padding: of the board. Its rotation and opacity aren't applied: whoever holds the pen does that, around the middle of its place
--   painting.color(text, colors) -> 0xAARRGGBB of a color as a board has it, or nil if it's none
--   painting.address(item) -> what a double click on it opens, and whether that's a path as JSON Canvas has it; nil: nothing
--
-- Not drawn as in Excalidraw: hatching, rough lines, and the pressure of a pen (docs/boards.md).
local boards = require("boards.board")
local changing = require("boards.dependent_edits")
local displayed_text = require("boards.displayed_text")
local kinds = require("files.file_categories")
local looks = require("ui.style_sheets")
local pixel_images = require("draw.pixel_image")
local shape_outlines = require("boards.shape_outlines")

local M = {}

--: local Item = boards.Item
--: local Point = boards.Point
--: Box = { x = Number, y = Number, w = Number, h = Number }
--: ItemTranslation = { ids = Set(String), dx = Number, dy = Number }
-- is_wrapped: lines are broken to fit the width of the box. is_middle: in the middle of its height. is_cut: what doesn't fit isn't seen. is_bare: nothing of the board is behind it, so it has to stand out from whatever is.
--: Words = { text = String, size = Number, align = boards.Align, is_wrapped = Boolean, is_middle = Boolean, is_cut = Boolean, is_bare = Boolean }
-- Which part of a picture is seen, from 0 to 1.
--: Part = { x = Number, y = Number, w = Number, h = Number }
-- shape: a filled "rectangle" or "ellipse"; border: the edge of one, inside its box. round: of the corners. polygon, stroke: x1, y1, x2, y2, …
-- measure(words, width) -> its width and height
local Pen = {} --: is_interface(Pen)
function Pen.shape(shape_name, box, corner_radius, fill_color)
	--: is(shape_name, String); is(box, Box); is(corner_radius, Number); is(fill_color, Number)
	--: returns()
end
function Pen.border(shape_name, box, corner_radius, border_width, line_color)
	--: is(shape_name, String); is(box, Box); is(corner_radius, Number); is(border_width, Number); is(line_color, Number)
	--: returns()
end
function Pen.polygon(points, fill_color)
	--: is(points, List(Number)); is(fill_color, Number)
	--: returns()
end
function Pen.stroke(points, line_width, line_color)
	--: is(points, List(Number)); is(line_width, Number); is(line_color, Number)
	--: returns()
end
function Pen.words(words, box, text_color)
	--: is(words, Words); is(box, Box); is(text_color, Number)
	--: returns()
end
function Pen.measure(words, max_width)
	--: is(words, Words); is(max_width, Number)
	--: returns(Number, Number)
end
function Pen.picture(image, box, visible_part, is_mirrored_across, is_mirrored_down)
	--: is(image, pixel_images.PixelImage); is(box, Box); is(visible_part, Part); is(is_mirrored_across, Boolean); is(is_mirrored_down, Boolean)
	--: returns()
end
-- is_dark: the background is dark, so the colors of a drawing that was made on white are turned around, as Excalidraw does it.
--: Colors = { ink = Number, muted_color = Number, line = Number, raised = Number, is_dark = Boolean }
-- A file on the board. image, text: its preview. why: why there is none.
--: FilePreview = { name = String, image = Optional(pixel_images.PixelImage), text = Optional(String), error_message = Optional(String) }
-- picture(address): the picture in a data: URL, or nil and why it isn't there, "" while it's being read.
local Sources = {} --: is_interface(Sources)
function Sources.picture(address)
	--: is(address, String)
	--: returns(Optional(pixel_images.PixelImage), String)
end
function Sources.file(address)
	--: is(address, String)
	--: returns(FilePreview)
end

local abs, atan2, cos, floor, max, min, sin = math.abs, math.atan2, math.cos, math.floor, math.max, math.min, math.sin

local WIDE, TEXT, SMALL = 2, 20, 14
-- Between the edge of something and the text in it.
local EDGE, CARD_EDGE = 5, 12
local ROUND, CARD_ROUND = 0.25, 8
-- The most that corners of a shape are rounded, as Excalidraw does it.
local MOST_ROUND = 32
local TIP = 0.35
-- A pen draws about this many times as wide as Excalidraw's strokeWidth says. Estimated from its strokes without pressure.
local PEN = 2.5
-- Logical pixels: letters below this height can't be read.
local READABLE = 3
-- What is drawn beside the place of an item: a wide line, the tip of an arrow, the name of a group. Text beside a line can go further.
local BESIDE, BESIDE_LINE = 40, 240
-- A dashed line that would have more dashes than this is drawn solid: the coordinates in a file can be as large as they like.
local MAX_DASH_COUNT = 5000
-- How many straight parts a curve has between two points.
local PARTS = 8

-- Obsidian's colors for "1" to "6".
local NAMED = { red = "#fb464c", orange = "#e9973f", yellow = "#d9b800", green = "#44cf6e", cyan = "#3fc4c2", purple = "#a882ff", black = "#000000", white = "#ffffff", gray = "#808080", blue = "#0000ff" } --: is(NAMED, Map(String, String))

local function byte(value)
	--: is(value, Number)
	--: returns(Number)
	return max(0, min(255, floor(value + 0.5)))
end

-- Excalidraw's filter for its dark mode: invert(93%) hue-rotate(180deg), with the numbers of the CSS filters.
local function turned_around(color)
	--: is(color, Number)
	--: returns(Number)
	local alpha = floor(color / 2 ^ 24)
	local r, g, b = 237.15 - 0.86 * (floor(color / 2 ^ 16) % 256), 237.15 - 0.86 * (floor(color / 2 ^ 8) % 256), 237.15 - 0.86 * (color % 256)
	return alpha * 2 ^ 24 + byte(-0.574 * r + 1.43 * g + 0.144 * b) * 2 ^ 16 + byte(0.426 * r + 0.43 * g + 0.144 * b) * 2 ^ 8 + byte(0.426 * r + 1.43 * g - 0.856 * b)
end

local function thinner(color, part)
	--: is(color, Number); is(part, Number)
	--: returns(Number)
	return byte(floor(color / 2 ^ 24) * part) * 2 ^ 24 + color % 2 ^ 24
end

function M.color(text, colors)
	--: is(text, Optional(String)); is(colors, Colors)
	--: returns(Optional(Number))
	if not text then return nil end
	local named = NAMED[text]
	local digits = {} --: is(digits, List(String))
	for one in (named or text):gmatch("%x") do digits[#digits + 1] = one end
	if not named and not text:find("^#%x+$") then return nil end
	if #digits == 3 or #digits == 4 then
		local twice = {} --: is(twice, List(String))
		for _, one in ipairs(digits) do
			twice[#twice + 1] = one
			twice[#twice + 1] = one
		end
		digits = twice
	end
	if #digits ~= 6 and #digits ~= 8 then return nil end
	local rgb = "" --: is(rgb, String)
	for i, one in ipairs(digits) do if i <= 6 then rgb = rgb .. one end end
	local alpha = #digits == 8 and looks.parse_hex_digits((digits[7] or "") .. (digits[8] or "")) % 256 or 255
	local out = looks.parse_hex_digits(rgb) % 2 ^ 24 + alpha * 2 ^ 24
	-- The names are made for both.
	return colors.is_dark and not named and turned_around(out) or out
end

function M.address(item)
	--: is(item, Item)
	--: returns(Optional(String), Boolean)
	local what, link = item.content, item.metadata.link
	if what.discriminator == "file" then return what.address, true elseif what.discriminator == "address" then return what.address ~= "" and what.address or nil, false else return link, false end
end

-- Which are seen -------------------------------------------------------------------------------------------

function M.find_bounding_box(board)
	--: is(board, boards.Board)
	--: returns(Optional(Box))
	local left, top, right, bottom = math.huge, math.huge, -math.huge, -math.huge
	for _, one in ipairs(board.items) do
		local at = one.rectangle
		local w, h = at.width, at.height
		if at.turned_radians ~= 0 then
			local c, s = abs(cos(at.turned_radians)), abs(sin(at.turned_radians))
			w, h = w * c + h * s, w * s + h * c
		end
		local x, y = at.x + at.width / 2, at.y + at.height / 2
		left, top, right, bottom = min(left, x - w / 2), min(top, y - h / 2), max(right, x + w / 2), max(bottom, y + h / 2)
	end
	if left > right then return nil end
	return { x = left, y = top, w = right - left, h = bottom - top }
end

function M.visible(board, area, scale, moved)
	--: is(board, boards.Board); is(area, Box); is(scale, Number); is(moved, Optional(ItemTranslation))
	--: returns(List(Item))
	local groups, others, least, right, bottom = {}, {}, 0.5 / scale, area.x + area.w, area.y + area.h --: is(groups, List(Item)); is(others, List(Item))
	local ids, dx, dy = moved and moved.ids, moved and moved.dx or 0, moved and moved.dy or 0
	for _, one in ipairs(board.items) do
		local at, kind = one.rectangle, one.content.discriminator
		local beside, x, y = kind == "line" and BESIDE_LINE or BESIDE, at.x, at.y
		if ids and ids[one.id] then x, y = x + dx, y + dy end
		-- However it's turned.
		if at.turned_radians ~= 0 then beside = beside + max(at.width, at.height) / 2 end
		if x - beside > right or y - beside > bottom or x + at.width + beside < area.x or y + at.height + beside < area.y or at.width < least and at.height < least then continue end
		if kind == "group" then groups[#groups + 1] = one else others[#others + 1] = one end
	end
	for _, one in ipairs(others) do groups[#groups + 1] = one end
	return groups
end

local function size_of(item)
	--: is(item, Item)
	--: returns(Number)
	local what = item.content
	return item.style.text_size or (what.discriminator == "file" or what.discriminator == "group" or what.discriminator == "address" or what.discriminator == "unknown" or what.discriminator == "text" and what.is_markdown) and SMALL or TEXT
end

local function is_text_too_small(item, scale)
	--: is(item, Item); is(scale, Number)
	--: returns(Boolean)
	return size_of(item) * scale < READABLE
end

-- Returns the ids of the items whose text is drawn as bars, because it's too small to read or there is too much text (boards.displayed_text).
-- items: the visible ones, from back to front.
function M.find_items_with_unreadable_text(items, scale)
	--: is(items, List(Item)); is(scale, Number)
	--: returns(Set(String))
	local item_ids = displayed_text.find_items_with_too_much_text(items, function(item) return is_text_too_small(item, scale) end)
	for _, item in ipairs(items) do if is_text_too_small(item, scale) then item_ids[item.id] = true end end
	return item_ids
end

-- Drawing ----------------------------------------------------------------------------------------------------

local function flat(points)
	--: is(points, List(Point))
	--: returns(List(Number))
	local out = {} --: is(out, List(Number))
	for _, one in ipairs(points) do
		out[#out + 1] = one.x
		out[#out + 1] = one.y
	end
	return out
end

-- A curve through these points (Catmull-Rom).
local function curved(points)
	--: is(points, List(Point))
	--: returns(List(Point))
	if #points < 3 then return points end
	local out = { points[1] or { x = 0, y = 0 } } --: is(out, List(Point))
	for i = 1, #points - 1 do
		local b, c = points[i], points[i + 1]
		if not b or not c then break end
		local a, d = points[i - 1] or b, points[i + 2] or c
		for part = 1, PARTS do
			local t = part / PARTS
			local function along(p, q, r, s)
				--: is(p, Number); is(q, Number); is(r, Number); is(s, Number)
				--: returns(Number)
				return 0.5 * (2 * q + (r - p) * t + (2 * p - 5 * q + 4 * r - s) * t * t + (3 * q - p - 3 * r + s) * t * t * t)
			end
			out[#out + 1] = { x = along(a.x, b.x, c.x, d.x), y = along(a.y, b.y, c.y, d.y) }
		end
	end
	return out
end

local function stroke(pen, points, wide, color, dash)
	--: is(pen, Pen); is(points, List(Point)); is(wide, Number); is(color, Number); is(dash, Optional(boards.Dash))
	--: returns()
	if #points < 2 then return end
	if not dash then return pen.stroke(flat(points), wide, color) end
	local on, off = dash == "dashed" and 8 or 1.5, dash == "dashed" and 8 + wide or 6 + wide
	local first, length = points[1] or { x = 0, y = 0 }, 0
	for i = 2, #points do
		local from, to = points[i - 1], points[i]
		if from and to then length = length + ((to.x - from.x) ^ 2 + (to.y - from.y) ^ 2) ^ 0.5 end
	end
	if not (length / (on + off) <= MAX_DASH_COUNT) then return pen.stroke(flat(points), wide, color) end
	local piece, left, is_on = { first.x, first.y }, on, true --: is(piece, List(Number))
	for i = 2, #points do
		local from, to = points[i - 1], points[i]
		if not from or not to then break end
		local long, done = ((to.x - from.x) ^ 2 + (to.y - from.y) ^ 2) ^ 0.5, 0
		while long - done > left do
			done = done + left
			local x, y = from.x + (to.x - from.x) * done / long, from.y + (to.y - from.y) * done / long
			if is_on then
				piece[#piece + 1] = x
				piece[#piece + 1] = y
				pen.stroke(piece, wide, color)
			end
			piece, is_on = { x, y }, not is_on
			left = is_on and on or off
		end
		left = left - (long - done)
		if is_on then
			piece[#piece + 1] = to.x
			piece[#piece + 1] = to.y
		end
	end
	if is_on and #piece > 2 then pen.stroke(piece, wide, color) end
end

-- Letters, or a bar for each of the first lines where they can't be read.
local function write(pen, words, box, color, is_far)
	--: is(pen, Pen); is(words, Words); is(box, Box); is(color, Number); is(is_far, Boolean)
	--: returns()
	if words.text == "" then return end
	if not is_far then return pen.words(words, box, color) end
	local lines = max(1, min(words.is_wrapped and 6 or 40, floor(box.h / (words.size * 1.25))))
	local long = words.is_wrapped and 0.8 or 1
	local high = words.size * 1.25
	local y = box.y + (words.is_middle and max(0, (box.h - lines * high) / 2) or 0)
	for i = 0, lines - 1 do pen.shape("rectangle", { x = box.x + box.w * (1 - long) / 2, y = y + i * high + high * 0.3, w = box.w * long, h = high * 0.4 }, 0, thinner(color, 0.4)) end
end

local function inside(box, across, down)
	--: is(box, Box); is(across, Number); is(down, Number)
	--: returns(Box)
	return { x = box.x + across, y = box.y + down, w = max(1, box.w - 2 * across), h = max(1, box.h - 2 * down) }
end

-- What Markdown says about the lines of a text, as far as it changes how large they are: headings and items of lists. The signs for bold, code and links are left out.
--: Block = { text = String, scale = Number }
local function blocks(text)
	--: is(text, String)
	--: returns(List(Block))
	local out = {} --: is(out, List(Block))
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		local signs, heading = line:match("^(#+)%s+(.*)$")
		local scale = 1
		if signs and heading then
			line = heading
			scale = signs == "#" and 1.6 or signs == "##" and 1.4 or signs == "###" and 1.2 or 1.1
		end
		local before, item = line:match("^(%s*)[-*+]%s+(.*)$")
		if before and item then line = before .. "• " .. item end
		line = line:gsub("%*%*", ""):gsub("__", ""):gsub("`", ""):gsub("%[%[[^%]|]*|([^%]]+)%]%]", "%1"):gsub("%[%[([^%]]*)%]%]", "%1"):gsub("%[([^%]]*)%]%(([^)]*)%)", "%1")
		out[#out + 1] = { text = line, scale = scale }
	end
	return out
end

local function card(pen, box, item, colors)
	--: is(pen, Pen); is(box, Box); is(item, Item); is(colors, Colors)
	--: returns()
	local color = M.color(item.style.color, colors)
	pen.shape("rectangle", box, CARD_ROUND, color and thinner(color, 0.15) or colors.raised)
	pen.border("rectangle", box, CARD_ROUND, color and 2 or 1, color or colors.line)
end

local function markdown(pen, text, box, color, is_far)
	--: is(pen, Pen); is(text, String); is(box, Box); is(color, Number); is(is_far, Boolean)
	--: returns()
	local whole = inside(box, CARD_EDGE, CARD_EDGE)
	if is_far then return write(pen, { text = text, size = SMALL, align = "left", is_wrapped = true, is_middle = false, is_cut = true, is_bare = true }, whole, color, true) end
	local y, bottom = whole.y, whole.y + whole.h
	for _, one in ipairs(blocks(text)) do
		if y >= bottom then break end
		local words = { text = one.text == "" and " " or one.text, size = SMALL * one.scale, align = "left", is_wrapped = true, is_middle = false, is_cut = true, is_bare = true } --: is(words, Words)
		local _, high = pen.measure(words, whole.w)
		pen.words(words, { x = whole.x, y = y, w = whole.w, h = min(high, bottom - y) }, color)
		y = y + high
	end
end

local ALL = { x = 0, y = 0, w = 1, h = 1 } --: is(ALL, Part)

-- As large as it fits into the box, in its middle.
local function fitted(image, box)
	--: is(image, pixel_images.PixelImage); is(box, Box)
	--: returns(Box)
	local by = min(box.w / max(1, image.width), box.h / max(1, image.height))
	local w, h = image.width * by, image.height * by
	return { x = box.x + (box.w - w) / 2, y = box.y + (box.h - h) / 2, w = w, h = h }
end

local function note(pen, text, box, color, is_far, is_middle)
	--: is(pen, Pen); is(text, String); is(box, Box); is(color, Number); is(is_far, Boolean); is(is_middle, Boolean)
	--: returns()
	write(pen, { text = text, size = SMALL, align = is_middle and "center" or "left", is_wrapped = true, is_middle = is_middle, is_cut = true, is_bare = true }, box, color, is_far)
end

-- Where on the card of a file its content is, below its name.
function M.file_room(box)
	--: is(box, Box)
	--: returns(Box)
	local head = SMALL * 1.5
	return inside({ x = box.x, y = box.y + head + CARD_EDGE, w = box.w, h = max(1, box.h - head - CARD_EDGE) }, CARD_EDGE, CARD_EDGE / 2)
end

local function file(pen, item, box, colors, there, is_far)
	--: is(pen, Pen); is(item, Item); is(box, Box); is(colors, Colors); is(there, FilePreview); is(is_far, Boolean)
	--: returns()
	local image = there.image
	-- A picture speaks for itself.
	if image and kinds.category_id_from_file_name(there.name) == "image" then return pen.picture(image, fitted(image, box), ALL, false, false) end
	card(pen, box, item, colors)
	local head = SMALL * 1.5
	local below = M.file_room(box)
	write(pen, { text = there.name, size = SMALL, align = "left", is_wrapped = false, is_middle = false, is_cut = true, is_bare = true }, { x = box.x + CARD_EDGE, y = box.y + CARD_EDGE * 0.7, w = max(1, box.w - 2 * CARD_EDGE), h = head }, colors.ink, is_far)
	if there.error_message then return note(pen, there.error_message, below, colors.muted_color, is_far, false) end
	if image then return pen.picture(image, fitted(image, below), ALL, false, false) end
	if there.text then note(pen, there.text, below, colors.muted_color, is_far, false) end
end

local function corners_of(box)
	--: is(box, Box)
	--: returns(List(Point))
	return { { x = box.x + box.w / 2, y = box.y }, { x = box.x + box.w, y = box.y + box.h / 2 }, { x = box.x + box.w / 2, y = box.y + box.h }, { x = box.x, y = box.y + box.h / 2 }, { x = box.x + box.w / 2, y = box.y } }
end

-- The edge of a shape as a line that comes back to where it began, for one that is dashed.
local function edge_of(kind, box, round)
	--: is(kind, boards.ShapeKind); is(box, Box); is(round, Number)
	--: returns(List(Point))
	local out, x, y, across, down = {}, box.x + box.w / 2, box.y + box.h / 2, box.w / 2, box.h / 2 --: is(out, List(Point))
	local function arc(middle_x, middle_y, wide, high, from, to)
		--: is(middle_x, Number); is(middle_y, Number); is(wide, Number); is(high, Number); is(from, Number); is(to, Number)
		--: returns()
		local count = max(1, floor((to - from) * 32 + 0.5))
		for i = 0, count do
			local at = (from + (to - from) * i / count) * 2 * math.pi
			out[#out + 1] = { x = middle_x + wide * cos(at), y = middle_y + high * sin(at) }
		end
	end
	if kind == "ellipse" then arc(x, y, across, down, 0, 1) else
		arc(x + across - round, y - down + round, round, round, -0.25, 0)
		arc(x + across - round, y + down - round, round, round, 0, 0.25)
		arc(x - across + round, y + down - round, round, round, 0.25, 0.5)
		arc(x - across + round, y - down + round, round, round, 0.5, 0.75)
		out[#out + 1] = { x = x + across - round, y = y - down }
	end
	return out
end

local function shape(pen, item, content, box, colors)
	--: is(pen, Pen); is(item, Item); is(content, boards.Shape); is(box, Box); is(colors, Colors)
	--: returns()
	local look, kind = item.style, content.shape
	local fill, wide, color = M.color(look.fill, colors), look.line_width or WIDE, M.color(look.color, colors) or colors.ink
	if kind == "sticky_note" then return pen.shape("rectangle", box, 0, fill or colors.raised) end
	local outline = shape_outlines.find_shape_outline(content, box.w, box.h)
	if outline then
		for _, point in ipairs(outline) do point.x, point.y = box.x + point.x, box.y + point.y end
		if fill then pen.polygon(flat(outline), fill) end
		if wide <= 0 then return end
		-- Past the first corner, so that the line has no ends there.
		local first, second = outline[1], outline[2]
		if first then outline[#outline + 1] = first end
		if second then outline[#outline + 1] = second end
		stroke(pen, outline, wide, color, look.dash)
		for _, points in ipairs(shape_outlines.list_inner_lines(content, box.w, box.h)) do
			for _, point in ipairs(points) do point.x, point.y = box.x + point.x, box.y + point.y end
			stroke(pen, points, wide, color, look.dash)
		end
		return
	end
	local round = look.is_rounded and kind == "rectangle" and min(MOST_ROUND, min(box.w, box.h) * ROUND) or 0
	if kind == "diamond" then
		local corners = corners_of(box)
		if fill then pen.polygon(flat(corners), fill) end
		if wide > 0 then stroke(pen, corners, wide, color, look.dash) end
		return
	end
	if fill then pen.shape(kind, box, round, fill) end
	if wide <= 0 then return end
	if look.dash then return stroke(pen, edge_of(kind, box, round), wide, color, look.dash) end
	-- The middle of the line is on the edge.
	pen.border(kind, inside(box, -wide / 2, -wide / 2), round > 0 and round + wide / 2 or 0, wide, color)
end

-- What of the line isn't in this box.
local function outside(points, box)
	--: is(points, List(Point)); is(box, Box)
	--: returns(List(List(Point)))
	local out, piece = {}, {} --: is(out, List(List(Point))); is(piece, List(Point))
	for i = 1, #points - 1 do
		local from, to = points[i], points[i + 1]
		if not from or not to then break end
		if #piece == 0 then piece = { from } end
		-- From where to where the line is inside, as parts of its length (Liang and Barsky).
		local first, last, dx, dy = 0, 1, to.x - from.x, to.y - from.y
		local function limit(by, far)
			--: is(by, Number); is(far, Number)
			--: returns()
			if by == 0 then if far < 0 then first, last = 1, 0 end elseif by < 0 then first = max(first, far / by) else last = min(last, far / by) end
		end
		limit(-dx, from.x - box.x)
		limit(dx, box.x + box.w - from.x)
		limit(-dy, from.y - box.y)
		limit(dy, box.y + box.h - from.y)
		if first < last then
			if first > 0 then
				piece[#piece + 1] = { x = from.x + dx * first, y = from.y + dy * first }
				out[#out + 1] = piece
			end
			piece = last < 1 and { { x = from.x + dx * last, y = from.y + dy * last }, to } or {}
		else piece[#piece + 1] = to end
	end
	if #piece > 1 then out[#out + 1] = piece end
	return out
end

local function line(pen, item, what, colors, is_far)
	--: is(pen, Pen); is(item, Item); is(what, boards.Line); is(colors, Colors); is(is_far, Boolean)
	--: returns()
	local look = item.style
	local wide, color, points = look.line_width or WIDE, M.color(look.color, colors) or colors.ink, changing.list_path_points(item)
	if look.is_rounded and not what.is_square and not what.is_circular_arc then points = curved(points) end
	local function tip(at, from)
		--: is(at, Optional(Point)); is(from, Optional(Point))
		--: returns()
		if not at or not from then return end
		local far = ((at.x - from.x) ^ 2 + (at.y - from.y) ^ 2) ^ 0.5
		if far == 0 then return end
		local long, angle = 8 + 4 * wide, atan2(from.y - at.y, from.x - at.x)
		pen.stroke({ at.x + long * cos(angle - TIP), at.y + long * sin(angle - TIP), at.x, at.y, at.x + long * cos(angle + TIP), at.y + long * sin(angle + TIP) }, wide, color)
	end
	local text = what.text and displayed_text.get_displayed_text(what.text)
	if text and text ~= "" then
		local words, x, y = { text = text, size = look.text_size or SMALL, align = "center", is_wrapped = false, is_middle = true, is_cut = false, is_bare = true }, changing.middle(item) --: is(words, Words)
		local w, h = pen.measure(words, 1)
		local box = { x = x - w / 2, y = y - h / 2, w = w, h = h } --: is(box, Box)
		for _, piece in ipairs(outside(points, inside(box, -EDGE, -EDGE))) do stroke(pen, piece, wide, color, look.dash) end
		write(pen, words, box, M.color(look.label_text_color, colors) or color, is_far)
	else stroke(pen, points, wide, color, look.dash) end
	if what.source_end.has_arrow then tip(points[1], points[2]) end
	if what.target_end.has_arrow then tip(points[#points], points[#points - 1]) end
end

function M.get_item_resources(item, sources)
	--: is(item, Item); is(sources, Sources)
	--: returns(Optional(FilePreview), Optional(pixel_images.PixelImage), String)
	local what, address = item.content, nil --: is(address, Optional(String))
	if what.discriminator == "file" then return sources.file(what.address), nil, "" elseif what.discriminator == "picture" then address = what.address else return nil, nil, "" end
	if not address then return nil, nil, "" end
	local image, why = sources.picture(address)
	return nil, image, why
end

function M.item(pen, item, shape_text_padding, colors, sources, is_far)
	--: is(pen, Pen); is(item, Item); is(shape_text_padding, Optional(Number)); is(colors, Colors); is(sources, Sources); is(is_far, Boolean)
	--: returns()
	local what, look, place = item.content, item.style, item.rectangle
	local box, color = { x = place.x, y = place.y, w = place.width, h = place.height }, M.color(look.color, colors) --: is(box, Box)
	if what.discriminator == "text" then
		if what.is_markdown then
			card(pen, box, item, colors)
			return markdown(pen, displayed_text.get_displayed_text(what.text), box, colors.ink, is_far)
		end
		write(pen, { text = displayed_text.get_displayed_text(what.text), size = look.text_size or TEXT, align = look.align or "left", is_wrapped = what.is_wrapped, is_middle = false, is_cut = false, is_bare = true }, box, color or colors.ink, is_far)
	elseif what.discriminator == "shape" then
		shape(pen, item, what, box, colors)
		local text = what.text and displayed_text.get_displayed_text(what.text)
		if not text or text == "" then return end
		-- The largest box in it.
		local by = shape_text_padding and 0 or what.shape == "ellipse" and 0.146 or what.shape == "diamond" and 0.25 or 0
		local align, vertical_align = look.align or "center", look.vertical_text_align
		local words = { text = text, size = look.text_size or TEXT, align = align, is_wrapped = true, is_middle = not vertical_align, is_cut = false, is_bare = M.color(look.fill, colors) == nil } --: is(words, Words)
		local text_box = inside(box, box.w * by + EDGE, box.h * by + EDGE)
		if shape_text_padding then
			-- The other edges keep the usual distance, so that a wider font than the one of the other app wraps at the same words.
			local extra_x, extra_y = align ~= "center" and shape_text_padding - EDGE or 0, vertical_align and shape_text_padding - EDGE or 0
			if align == "left" then text_box.x = text_box.x + extra_x end
			if vertical_align == "top" then text_box.y = text_box.y + extra_y end
			text_box.w, text_box.h = max(1, text_box.w - extra_x), max(1, text_box.h - extra_y)
		end
		if vertical_align == "bottom" then
			local _, text_height = pen.measure(words, text_box.w)
			text_box.y = text_box.y + text_box.h - text_height
			text_box.h = text_height
		end
		write(pen, words, text_box, M.color(look.label_text_color, colors) or color or colors.ink, is_far)
	elseif what.discriminator == "line" then line(pen, item, what, colors, is_far)
	elseif what.discriminator == "stroke" then
		local points, wide = changing.get_absolute_points(item), (look.line_width or WIDE) * (what.is_free and PEN or 1)
		if look.is_rounded and not what.is_free then points = curved(points) end
		local first, last, fill = points[1], points[#points], M.color(look.fill, colors)
		if not first or not last then return end
		if fill and #points > 2 and abs(first.x - last.x) + abs(first.y - last.y) < 1 then pen.polygon(flat(points), fill) end
		if #points == 1 then
			local beside = { x = first.x + 0.01, y = first.y } --: is(beside, Point)
			points[#points + 1] = beside
		end
		stroke(pen, points, wide, color or colors.ink, look.dash)
	elseif what.discriminator == "group" then
		-- A frame of Excalidraw is only a line.
		if color and not look.line_width then pen.shape("rectangle", box, CARD_ROUND, thinner(color, 0.08)) end
		pen.border("rectangle", box, CARD_ROUND, 1.5, color or colors.line)
		write(pen, { text = displayed_text.get_displayed_text(what.text), size = SMALL, align = "left", is_wrapped = false, is_middle = false, is_cut = false, is_bare = true }, { x = box.x, y = box.y - SMALL * 1.6, w = box.w, h = SMALL * 1.4 }, color or colors.muted_color, is_far)
	elseif what.discriminator == "file" then file(pen, item, box, colors, sources.file(what.address), is_far)
	elseif what.discriminator == "address" then
		card(pen, box, item, colors)
		note(pen, what.address, inside(box, CARD_EDGE, CARD_EDGE), colors.ink, is_far, true)
	elseif what.discriminator == "picture" then
		local image, why = nil, "The image isn't in the file." --: is(image, Optional(pixel_images.PixelImage)); is(why, String)
		if what.address then image, why = sources.picture(what.address) end
		local crop = what.crop
		if image then
			local part = crop and crop.of_width > 0 and crop.of_height > 0 and { x = crop.x / crop.of_width, y = crop.y / crop.of_height, w = crop.width / crop.of_width, h = crop.height / crop.of_height } or ALL --: is(part, Part)
			return pen.picture(image, box, part, what.is_mirrored_across, what.is_mirrored_down)
		end
		pen.border("rectangle", box, CARD_ROUND, 1, colors.line)
		if why ~= "" then note(pen, why, inside(box, CARD_EDGE, CARD_EDGE), colors.muted_color, is_far, true) end
	else
		stroke(pen, edge_of("rectangle", box, CARD_ROUND), 1, colors.muted_color, "dashed")
		note(pen, "Can't show “" .. what.name .. "”.", inside(box, CARD_EDGE, CARD_EDGE), colors.muted_color, is_far, true)
	end
end

M.Pen = Pen
M.Sources = Sources

return M
