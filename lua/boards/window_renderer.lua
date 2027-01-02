-- Draws a board (boards.board) in a window. page/boards/window_renderer.js is the one for pages. What is drawn is up to boards.item_renderer.
--
--   drawn.new(font, now_ms) -> Drawn. font(size) -> the letters of that size, as text.layout wants them
--     draw(list, board, x, y, scale, area, look, moved) -> whether all of it is there; false: it took longer than MOST_MS, and the rest is left out. The part of the board in this area. x, y: the point of the board that lies at 0, 0. scale: logical pixels per unit. area: in units of the board
--       What an item looks like is kept as long as the item is, also if it's only moved or turned. moved: as painting.visible has it, or nil
--     measure(text, size) -> the width and height of such a text on a board
--     go_on() -> makes what was left out, for so long again; whether that is all. Then it can be drawn
local boards = require("boards.board")
local displayed_text = require("boards.displayed_text")
local display = require("draw.display_list")
local harfbuzz = require("text.harfbuzz")
local layouts = require("text.layout")
local painting = require("boards.item_renderer")
local pixel_images = require("draw.pixel_image")
local shapes = require("draw.shape")

local abs = math.abs

local M = {}

-- For what is new in one drawing. 20,000 new items would take 120 ms.
local MOST_MS = 6

--: extends(layouts.TextLayout, display.RecordableTextLayout)
--: local Item = boards.Item
--: local Box = painting.Box
-- halo: around letters, where what is behind them isn't known. sources, colors, halo: the same ones as long as nothing about them has changed.
-- back: 0xAARRGGBB of what lies behind the board.
--: BoardRenderOptions = { background_color = Optional(Number), colors = painting.Colors, text_halo = Optional(display.Halo), sources = painting.Sources }
-- look, x, y, width, height: of the item that it was made of. The item itself isn't in it: these are values of tables with weak keys, and such a table never lets go of a key that its own value refers to.
--: Kept = {
--:   look = boards.ItemStyle,
--:   x = Number,
--:   y = Number,
--:   width = Number,
--:   height = Number,
--:   list = display.DisplayList,
--:   is_far = Boolean,
--:   colors = painting.Colors,
--:   halo = Optional(display.Halo),
--:   there = Optional(painting.FilePreview),
--:   image = Optional(pixel_images.PixelImage),
--:   why = String,
--: }
--: Drawn = { draw = Function({ display.DisplayList, boards.Board, Number, Number, Number, Box, BoardRenderOptions, Optional(painting.ItemTranslation) }, { Boolean }), measure = Function({ String, Number }, { Number, Number }), prepare_next_items = Function({}, { Boolean }) }

local function shape_of(kind, box, round, border)
	--: is(kind, String); is(box, Box); is(round, Number); is(border, Optional(Number))
	--: returns(shapes.Shape)
	local across, down = box.w / 2, box.h / 2
	return { x = box.x, y = box.y, width = box.w, height = box.h, corner_radius = kind ~= "ellipse" and round or nil, corners = kind == "ellipse" and { across, down, across, down, across, down, across, down } or nil, border = border }
end

function M.new(font, now_ms)
	--: is(font, Function({ Number }, { layouts.TextStyle })); is(now_ms, Function({}, { Number }))
	--: returns(Drawn)
	local known = weak_map() --: is(known, Map(Item, Kept))
	local by_what = weak_map() --: is(by_what, Map(boards.ItemContent, Kept))
	local kept_text_bytes = 0
	local function laid(words, width)
		--: is(words, painting.Words); is(width, Number)
		--: returns(layouts.TextLayout)
		local style = font(words.size)
		local layout = layouts.create_layout(words.text, { fonts = style.fonts, size = words.size, alignment = words.align })
		if words.is_wrapped then layout:set_width(width) end
		return layout
	end
	local function pen_on(list, halo)
		--: is(list, display.DisplayList); is(halo, Optional(display.Halo))
		--: returns(painting.Pen)
		return { shape = function(kind, box, round, color) list:shape(shape_of(kind, box, round, nil), color) end,
			border = function(kind, box, round, wide, color) list:shape(shape_of(kind, box, round, wide), color) end,
			polygon = function(points, color)
				local contour = {} --: is(contour, harfbuzz.GlyphContour)
				for i = 1, #points - 1, 2 do
					local point = { points[i] or 0, points[i + 1] or 0, 1 } --: is(point, harfbuzz.OutlinePoint)
					contour[#contour + 1] = point
				end
				list:shape({ path = { contour } }, color)
			end, stroke = function(points, wide, color) list:stroke(points, wide, color) end,
			measure = function(words, width)
				local layout = laid(words, width)
				return layout.width, layout.height
			end, words = function(words, box, color)
				local layout = laid(words, box.w)
				if not words.is_wrapped then layout:set_width(nil, math.max(box.w, layout.width)) end
				-- What is wider than its box goes on evenly on both sides, if it's in its middle.
				local x = words.align == "center" and not words.is_wrapped and box.x + math.min(0, box.w - layout.width) / 2 or box.x
				local y = words.is_middle and box.y + (box.h - layout.height) / 2 or box.y
				if not words.is_cut or layout.height <= box.h and layout.width <= box.w then return list:text(layout, x, y, color, nil, words.is_bare and halo or nil) end
				local inside = display.new()
				inside:text(layout, x, math.max(y, box.y), color, nil, words.is_bare and halo or nil)
				list:group(inside, { clip_rect = { x = box.x, y = box.y, width = box.w, height = box.h } })
			end, picture = function(image, box, part, is_across, is_down)
				local own, w, h = display.new(), box.w / part.w, box.h / part.h
				own:shape({ x = box.x, y = box.y, width = box.w, height = box.h }, { discriminator = "image", image = image, x = box.x - part.x * w, y = box.y - part.y * h, width = w, height = h })
				if not is_across and not is_down then return list:group(own, {}) end
				list:group(own, { transform = { a = is_across and -1 or 1, b = 0, c = 0, d = is_down and -1 or 1, e = is_across and 2 * box.x + box.w or 0, f = is_down and 2 * box.y + box.h or 0 } })
			end }
	end

	-- What was left out: from `at` on it isn't made yet.
	local left, at, how, left_shape_text_padding = {}, 1, nil, nil --: is(left, List(Item)); is(how, Optional(BoardRenderOptions)); is(left_shape_text_padding, Optional(Number))
	local item_ids_with_unreadable_text = {} --: is(item_ids_with_unreadable_text, Set(String))
	local function made(item, shape_text_padding, look)
		--: is(item, Item); is(shape_text_padding, Optional(Number)); is(look, BoardRenderOptions)
		--: returns(Optional(Kept), Boolean, Optional(Function({}, { Kept })))
		local there, image, why = painting.get_item_resources(item, look.sources)
		local is_far, before = item_ids_with_unreadable_text[item.id] == true, known[item]
		if not before then
			-- The same one at another place.
			local other = by_what[item.content]
			if other and other.look == item.style and abs(other.width - item.rectangle.width) < 0.001 and abs(other.height - item.rectangle.height) < 0.001 then before, known[item] = other, other end
		end
		if before and before.is_far == is_far and before.colors == look.colors and before.halo == look.text_halo and before.there == there and before.image == image and before.why == why then return before, true end
		return before, false, function()
			local place = item.rectangle
			local new = { look = item.style, x = place.x, y = place.y, width = place.width, height = place.height, list = display.new(), is_far = is_far, colors = look.colors, halo = look.text_halo, there = there, image = image, why = why } --: is(new, Kept)
			known[item], by_what[item.content] = new, new
			if not is_far then kept_text_bytes = kept_text_bytes + displayed_text.count_displayed_text_bytes(item) end
			painting.item(pen_on(new.list, look.text_halo), item, shape_text_padding, look.colors, look.sources, is_far)
			return new
		end
	end

	return { measure = function(text, size)
		local layout = laid({ text = text, size = size, align = "left", is_wrapped = false, is_middle = false, is_cut = false, is_bare = true }, 0)
		return layout.width, layout.height
	end, prepare_next_items = function()
		local look, until_ms = how, now_ms() + MOST_MS
		while look and at <= #left and now_ms() < until_ms do
			local item = left[at]
			if item then
				local _, _, make = made(item, left_shape_text_padding, look)
				if make then make() end
			end
			at = at + 1
		end
		return at > #left
	end, draw = function(list, board, x, y, scale, area, look, moved)
		local all, until_ms, is_whole = display.new(), now_ms() + MOST_MS, true
		-- run: those that are moved and follow each other, which get one map together instead of one each.
		local ids, run = moved and moved.ids, nil --: is(run, Optional(display.DisplayList))
		local function end_run()
			--: returns()
			if run and moved then all:group(run, { transform = { a = 1, b = 0, c = 0, d = 1, e = moved.dx, f = moved.dy } }) end
			run = nil
		end
		left, at, how, left_shape_text_padding = {}, 1, look, board.shape_text_padding
		if kept_text_bytes > displayed_text.MAX_KEPT_TEXT_BYTES then known, by_what, kept_text_bytes = weak_map(), weak_map(), 0 end
		local visible_items = painting.visible(board, area, scale, moved)
		item_ids_with_unreadable_text = painting.find_items_with_unreadable_text(visible_items, scale)
		if look.background_color then all:shape({ x = area.x, y = area.y, width = area.w, height = area.h }, look.background_color) end
		for _, item in ipairs(visible_items) do
			local before, _, make = made(item, board.shape_text_padding, look)
			if make and now_ms() > until_ms then left[#left + 1], is_whole = item, false elseif make then before = make() end
			if not before then continue end
			local place, opacity = item.rectangle, item.style.opacity
			-- Lines have their points where they are.
			local dx, dy, into = place.x - before.x, place.y - before.y, all
			if ids and ids[item.id] then
				local own = run or display.new()
				run, into = own, own
			else end_run() end
			if place.turned_radians == 0 and not opacity and dx == 0 and dy == 0 then into:group(before.list, {}) else
				local rotation = display.create_rotation_scale_affine(place.x + place.width / 2, place.y + place.height / 2, place.turned_radians, 1, 1)
				local a, b, c, d = rotation.a, rotation.b, rotation.c, rotation.d
				into:group(before.list, { transform = { a = a, b = b, c = c, d = d, e = a * dx + c * dy + rotation.e, f = b * dx + d * dy + rotation.f }, opacity = opacity })
			end
		end
		end_run()
		list:group(all, { transform = { a = scale, b = 0, c = 0, d = scale, e = -x * scale, f = -y * scale } })
		return is_whole
	end }
end

return M
