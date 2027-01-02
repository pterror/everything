-- The picture of a plane in tiles (image.tiled_image): <img> elements in its <picture>, each of the tiles at its place, the coarser ones below. The browser decodes them, and forgets that again when it needs the room.
--
--   tiles.new(browser, large, share) -> a Shown. share: as image.tiled_image has it
--     shown.of: that Large. shown.draw(node): shows in the figure what is seen of it. shown.stop()
local browsers = require("web.browser")
local changes = require("object_store.change_tracking")
local image_orientation = require("image.orientation")
local steps = require("image.mipmap_tiles")
local stepped = require("image.tiled_image")

local M = {}

--: local HTMLElement = browsers.HTMLElement
--: local Tile = steps.MipmapTile
-- Exactly one of the two: tiles: it comes in these. address: the browser has it as one file. part: what is seen of the original; nil: all. changes: "" is written there for anything new to draw.
--: Large = { width = Number, height = Number, part = Optional(image_orientation.ImageRectangle), changes = changes.ChangeLog, tiles = Optional(stepped.TiledImage(String)), address = Optional(String) }
--: Shown = { of = Large, draw = Function({ HTMLElement }, {}), stop = Function({}, {}) }
--: One = { img = HTMLElement, tile = Tile, is_decoded = Boolean }

-- For so long nobody has zoomed when it's fetched what is needed then (ms). What is in between would be paid for, too.
local RESTS_MS = 100
-- More pixels for one of a page aren't worth what they cost over a line.
local DENSEST = 2

local floor, max, min = math.floor, math.max, math.min

local function inside_of(browser, node)
	--: is(browser, browsers.Window); is(node, browsers.Element)
	--: returns(Optional(HTMLElement))
	local on = node.firstElementChild
	local inside = on and on.firstElementChild
	return inside and inside.localName == "picture" and browser.HTMLElement.of(inside) or nil
end

local function placed(x, y, w, h)
	--: is(x, Number); is(y, Number); is(w, Number); is(h, Number)
	--: returns(String)
	return "margin-left: " .. x .. "px; margin-top: " .. y .. "px; width: " .. w .. "px; height: " .. h .. "px"
end

local function image(browser, address)
	--: is(browser, browsers.Window); is(address, String)
	--: returns(HTMLElement)
	local img = browser.document.createElement("img")
	img.setAttribute("alt", "")
	img.setAttribute("src", address)
	return img
end

local function of_file(browser, of, part, address)
	--: is(browser, browsers.Window); is(of, Large); is(part, image_orientation.ImageRectangle); is(address, String)
	--: returns(Shown)
	local img = image(browser, address)
	return { of = of, draw = function(node)
		local inside = inside_of(browser, node)
		if not inside then return end
		if img.parentElement ~= inside then inside.append(img) end
		local by = inside.getBoundingClientRect().width / part.width
		inside.style.overflow = "clip"
		img.style.cssText = placed(-part.x * by, -part.y * by, of.width * by, of.height * by)
	end, stop = function() img.remove() end }
end

local function in_tiles(browser, of, part, source, share)
	--: is(browser, browsers.Window); is(of, Large); is(part, image_orientation.ImageRectangle); is(source, stepped.TiledImage(String)); is(share, Function({}, { Number }))
	--: returns(Shown)
	local viewer = stepped.create_view({ tiled_image = source, get_pixels_per_screen_pixel = share, is_remote = true }) --: is(viewer, stepped.TiledImageView(String))
	local all, scale, rests = {}, 0, nil --: is(all, Map(String, One)); is(rests, Optional(browsers.Timer))
	local draw = function(_) end --: is(draw, Function({ HTMLElement }, {}))

	-- Once all of these can be seen, the others go.
	local function clear(names)
		--: is(names, Set(String))
		--: returns()
		for name in pairs(names) do
			local one = all[name]
			if not one or not one.is_decoded then return end
		end
		local gone = {} --: is(gone, List(String))
		for name in pairs(all) do if not names[name] then gone[#gone + 1] = name end end
		for _, name in ipairs(gone) do
			local one = all[name]
			if one then one.img.remove() end
			all[name] = nil
		end
	end
	local function add(inside, tile, address, decoded)
		--: is(inside, HTMLElement); is(tile, Tile); is(address, String); is(decoded, Function({}, {}))
		--: returns()
		local name = steps.get_tile_key(tile)
		if all[name] then return end
		local img = image(browser, address)
		-- The first of those that are finer lies above it.
		local above = inside.firstElementChild
		while above do
			local is_finer = false
			for _, other in pairs(all) do is_finer = is_finer or other.img == above and other.tile.mipmap_level < tile.mipmap_level end
			if is_finer then break end
			above = above.nextElementSibling
		end
		local one = { img = img, tile = tile, is_decoded = false } --: is(one, One)
		all[name] = one
		inside.insertBefore(img, above)
		local function done()
			one.is_decoded = true
			decoded()
		end
		local decoding = browser.HTMLImageElement.of(img)
		if decoding then decoding.decode()["then"](done, done) end
	end

	draw = function(node)
		local inside = inside_of(browser, node)
		if not inside then return end
		local box, around = inside.getBoundingClientRect(), node.getBoundingClientRect()
		if box.width == 0 or node.clientWidth == 0 then return end
		local by, left, top = box.width / part.width, around.left + node.clientLeft - box.left, around.top + node.clientTop - box.top
		local x, y = max(0, left), max(0, top)
		local seen = { x = part.x + x / by, y = part.y + y / by, width = (min(box.width, left + node.clientWidth) - x) / by, height = (min(box.height, top + node.clientHeight) - y) / by } --: is(seen, image_orientation.ImageRectangle)
		if seen.width <= 0 or seen.height <= 0 then return end
		local density = browser.devicePixelRatio
		local now = by * min(DENSEST, density)
		if scale ~= 0 and math.abs(now / scale - 1) > 0.001 then
			browser.clearTimeout(rests)
			rests = browser.setTimeout(function()
				rests = nil
				if node.isConnected then draw(node) end
			end, RESTS_MS)
		end
		scale = now
		local pieces, is_all = viewer.select_tiles(seen, now, 0, rests ~= nil, 0)
		-- Two that can be seen through can't lie on each other, so all of them come together.
		local waits, names, has_names = source.has_alpha and not is_all, {}, false --: is(names, Set(String))
		if not waits or next(all) == nil then
			for _, piece in ipairs(pieces) do
				if not waits or piece.tile.mipmap_level == source.coarsest_mipmap_level then names[steps.get_tile_key(piece.tile)], has_names = true, true end
			end
			for _, piece in ipairs(pieces) do if names[steps.get_tile_key(piece.tile)] then add(inside, piece.tile, piece.image, function() clear(names) end) end end
		end
		-- At whole pixels of the screen, so that two beside each other leave no line between them.
		local function edge(from, v)
			--: is(from, Number); is(v, Number)
			--: returns(Number)
			return floor((from + v * by) * density + 0.5) / density - from
		end
		for _, one in pairs(all) do
			local at = steps.get_tile_placement(of.width, of.height, one.tile)
			local x0, y0 = edge(box.left, at.x - part.x), edge(box.top, at.y - part.y)
			one.img.style.cssText = placed(x0, y0, edge(box.left, at.x - part.x + at.width) - x0, edge(box.top, at.y - part.y + at.height) - y0)
		end
		if has_names then clear(names) end
		inside.style.overflow = (part.width < of.width or part.height < of.height) and "clip" or ""
	end
	return { of = of, draw = draw, stop = function()
		browser.clearTimeout(rests)
		viewer.release()
		for _, one in pairs(all) do one.img.remove() end
		all = {}
	end }
end

function M.new(browser, of, share)
	--: is(browser, browsers.Window); is(of, Large); is(share, Function({}, { Number }))
	--: returns(Shown)
	local part, source = of.part or { x = 0, y = 0, width = of.width, height = of.height }, of.tiles --: is(part, image_orientation.ImageRectangle)
	if source then return in_tiles(browser, of, part, source, share) end
	return of_file(browser, of, part, of.address or "")
end

return M
