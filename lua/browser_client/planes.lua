-- The planes on the page (ui.page_description' Plane). The browser scrolls them; how large one is shown is said by ui.zoomable_plane, as in a window, and also what is seen of it once that has changed.
--
--   planes.new({ browser, native, matcher, root, prefix, signal, kept, soon, settle, large, share, pictures }) -> a Planes
--     native: what it needs that is written in JavaScript. draw_over(svg, over, w, h, seen): draws that into an SVG (page/drawings/svg_display_list.js); seen: the part that is wanted, if it asks for that. coalesced(e): the moves that the browser has joined into this one, without itself
--     prefix: what the ids in it begin with. soon(): called when update() has something to do. settle(): called after something was done. large(name): a picture that comes in tiles, or a part of one, by the names that pages have for them
--     planes.at(target) -> the plane that something is on, and its element. planes.has_way(node, key): whether the browser can scroll it for that key. planes.key(at, key): whether it has taken the key
--     planes.press(at, e, press): something on it was pressed, if the pointer didn't move it. planes.update(): brings all of them up to date. planes.keep(): where each is goes into what is kept
local browsers = require("web.browser")
local changes = require("object_store.change_tracking")
local controls = require("ui.control")
local filling_css = require("ui.object_fit_css")
local keeping = require("ui.persistent_state")
local markup = require("ui.markup")
local matching = require("browser_client.dom_update")
local planes = require("ui.zoomable_plane")
local spots = require("ui.scroll_position")
local things = require("ui.page_description")
local tiles = require("browser_client.image_tiles")
local texts = require("unicode.text_operations")

local M = {}

--: local HTMLElement = browsers.HTMLElement
--: local PointerEvent = browsers.PointerEvent
--: DrawOver = Function({ browsers.Element, planes.PlaneOverlay, Number, Number, Optional(controls.Box) }, {})
--: Native = { draw_over = DrawOver, coalesced = Function({ PointerEvent }, { List(PointerEvent) }) }
--: Options = { browser = browsers.Window, native = Native, matcher = matching.Matcher, root = HTMLElement, prefix = String, signal = browsers.AbortSignal, kept = keeping.UiState, soon = Function({}, {}), settle = Function({}, {}), large = Function({ String }, { Optional(tiles.Large) }), share = Function({}, { Number }), pictures = Optional(filling_css.GetPictureResource) }
--: is_data_type(Options)
--: At = { node = HTMLElement, el = things.PlaneElement }
--: Planes = { at = Function({ Optional(browsers.EventTarget) }, { Optional(At) }), has_way = Function({ HTMLElement, String }, { Boolean }), key = Function({ At, controls.Key }, { Boolean }), press = Function({ At, browsers.MouseEvent, controls.PressEvent }, {}), update = Function({}, {}), keep = Function({}, {}) }
-- at: where it was when it was as wide as that. drawn: which version of what lies over it was drawn, and how large. seen: the part that was drawn, of what is drawn only where it's seen.
--: One = { node = HTMLElement, reader = changes.ChangeReader, style = String, at = Optional(spots.ScrollAnchor), wide = Number, tiles = Optional(tiles.Shown), drawn = String, seen = Optional(controls.Box) }
-- The pointer that was put down on one last. is_hand: it's for the tool in use.
--: Held = { node = HTMLElement, id = Number, from = PointerEvent, moved = Boolean, up = Boolean, is_hand = Boolean }
-- The press before that, for those that follow at once.
--: Last = { time = Number, x = Number, y = Number, count = Number }
-- How far two fingers are apart, and where their middle is.
--: Pinch = { apart = Number, x = Number, y = Number }

-- How soon and how close a press has to come to count as the next one of a double click (ms, CSS pixels).
local AGAIN_MS, AGAIN_AT = 500, 5
-- How far a pointer moves before it is a drag, as in ui.input.
local SLOP = { mouse = 4, pen = 6, touch = 10 } --: is(SLOP, Map(String, Number))
local USUAL_SLOP = 4

local abs, max = math.abs, math.max

local function holds(a, b)
	--: is(a, controls.Box); is(b, controls.Box)
	--: returns(Boolean)
	return a.x <= b.x and a.y <= b.y and a.x + a.width >= b.x + b.width and a.y + a.height >= b.y + b.height
end

-- Where a pointer is in what is seen of the plane.
local function inside(node, x, y)
	--: is(node, HTMLElement); is(x, Number); is(y, Number)
	--: returns(Number, Number)
	local box = node.getBoundingClientRect()
	return x - box.left - node.clientLeft, y - box.top - node.clientTop
end

-- Tells it where it is, as the browser may have scrolled it.
local function stand(at)
	--: is(at, At)
	--: returns()
	local node = at.node
	local content_element_or_figure = node.firstElementChild or node --: is(content_element_or_figure, browsers.Element)
	local around, all = node.getBoundingClientRect(), content_element_or_figure.getBoundingClientRect()
	at.el.plane_view:set_position(all.left - around.left - node.clientLeft, all.top - around.top - node.clientTop)
end

function M.new(o)
	--: is(o, Options)
	--: returns(Planes)
	local browser, root, signal, settle = o.browser, o.root, o.signal, o.settle
	local document, all = browser.document, {} --: is(all, List(One))

	local function plane_at(target)
		--: is(target, Optional(browsers.EventTarget))
		--: returns(Optional(At))
		local one = browser.Element.of(target)
		local node = browser.HTMLElement.of(one and one.closest("figure"))
		local origin = node and o.matcher.origin(node)
		local from = origin and origin.from
		if not node or not from or from.discriminator ~= "thing" then return nil end
		local thing = from.page_element
		if thing.discriminator == "plane" then return { node = node, el = thing } end
		return nil
	end
	local function name_of(node)
		--: is(node, HTMLElement)
		--: returns(String)
		return texts.strip_prefix(node.id, o.prefix) or node.id
	end
	local function known_of(node)
		--: is(node, HTMLElement)
		--: returns(Optional(One))
		for _, one in ipairs(all) do if one.node == node then return one end end
		return nil
	end
	local function add(node)
		--: is(node, HTMLElement)
		--: returns(One)
		local one = { node = node, reader = changes.create_change_reader(o.soon), style = "", at = nil, wide = 0, tiles = nil, drawn = "", seen = nil } --: is(one, One)
		all[#all + 1] = one
		return one
	end
	-- As in a window: where it begins from the top, and from the side where the person begins to read.
	local function place_of(node, on)
		--: is(node, HTMLElement); is(on, browsers.Element)
		--: returns(spots.ScrollAnchor)
		local box, around = on.getBoundingClientRect(), node.getBoundingClientRect()
		local left = around.left + node.clientLeft
		local x = document.dir == "rtl" and left + node.clientWidth - box.right or box.left - left
		return { item_key = nil, item_index = 1, item_offset_px = box.top - around.top - node.clientTop, horizontal_offset_px = x }
	end

	-- What lies over the picture, and the pointer of the tool in use, which a finger would scroll away from, as from an area that is being drawn.
	local function draw(one, el)
		--: is(one, One); is(el, things.PlaneElement)
		--: returns()
		local node, hand, over = one.node, el.plane_view.tool, el.overlay
		local cursor = hand and (el.plane_view.tool_cursor_shape or hand.get_cursor_shape(nil) or ""):gsub("_", "-") or ""
		local style = node.style
		if style.cursor ~= cursor then style.cursor = cursor end
		local touch = (hand or el.plane_view:is_selecting_area()) and "none" or ""
		if style.touchAction ~= touch then style.touchAction = touch end
		local svg = over and node.querySelector(":scope > span > svg")
		if not svg or not over then return end
		local box = svg.getBoundingClientRect()
		local w, h = box.width, box.height
		local function key() return over.version .. " " .. w .. " " .. h .. " " .. svg.children.length end
		local visible, was, wide = nil, one.seen, nil --: is(visible, Optional(controls.Box)); is(wide, Optional(controls.Box))
		if over.needs_visible_box then
			local around = node.getBoundingClientRect()
			visible = { x = around.left + node.clientLeft - box.left, y = around.top + node.clientTop - box.top, width = node.clientWidth, height = node.clientHeight }
		end
		if w == 0 or one.drawn == key() and (not visible or was and holds(was, visible)) then return end
		-- Half as much again on each side, so that it isn't drawn for every step while it's scrolled.
		if visible then wide = { x = visible.x - visible.width / 2, y = visible.y - visible.height / 2, width = 2 * visible.width, height = 2 * visible.height } end
		one.seen = wide
		svg.setAttribute("viewBox", "0 0 " .. w .. " " .. h)
		o.native.draw_over(svg, over, w, h, wide)
		one.drawn = key()
	end

	-- is_resized: the browser has scrolled it already, if there is less of it now.
	local function put(node, is_resized)
		--: is(node, HTMLElement); is(is_resized, Boolean)
		--: returns()
		local at, on, one = plane_at(node), node.firstElementChild, known_of(node)
		if not at or not on then return end
		local el = at.el
		local plane, before = el.plane_view, nil --: is(before, Optional(spots.ScrollAnchor))
		if not one then
			before = o.kept:get_scroll_position(name_of(node)):get_scroll_anchor()
			one = add(node)
		elseif is_resized then before = one.at end
		local where, style = before or place_of(node, on), markup.format_plane_style(el, o.pictures)
		local name = el.picture_name
		local of, shown = name and o.large(name) or nil, one.tiles
		if (shown and shown.of) ~= of then
			if shown then shown.stop() end
			one.tiles = of and tiles.new(browser, of, o.share) or nil
		end
		changes.track_reads(one.reader, function()
			plane.changes:record_read("wanted")
			plane:scroll_to_active_mark(el)
			if of then
				of.changes:record_read("")
				o.share()
			end
			return true
		end)
		if one.style ~= style then
			one.style = style
			node.style.cssText = style
		end
		-- Its bars take up room, and are there as long as it is so large. To the fraction, which clientWidth hasn't.
		local box, is_rtl = node.getBoundingClientRect(), document.dir == "rtl"
		local room = { width = box.width - node.offsetWidth + node.clientWidth, height = box.height - node.offsetHeight + node.clientHeight } --: is(room, planes.ViewSize)
		local _, top, start = plane:update_layout(el.content_width, el.content_height, room, is_rtl, where.horizontal_offset_px or 0, where.item_offset_px)
		-- With a part of it fitted, the rest has bars, whose room the units of the style (cqw, cqh) don't leave out.
		local scale = plane.displayed_scale
		if plane.fitted_area and plane.fit_mode and scale then node.style.setProperty("--wide", tostring(el.content_width * scale) .. "px") end
		local left, down = max(0, -start) * (is_rtl and -1 or 1), max(0, -top)
		if abs(node.scrollLeft - left) >= 1 or abs(node.scrollTop - down) >= 1 then node.scrollTo({ left = left, top = down, behavior = "instant" }) end
		stand(at)
		one.at, one.wide = place_of(node, on), on.getBoundingClientRect().width
		local now = one.tiles
		if now then now.draw(node) end
		draw(one, el)
		if plane.is_focus_requested then
			plane.is_focus_requested = false
			node.focus({ preventScroll = true })
		end
	end

	local sizes = browser.ResizeObserver.new(function(entries)
		for _, entry in ipairs(entries) do
			local node = browser.HTMLElement.of(entry.target)
			if node and node.isConnected then put(node, true) end
		end
	end)
	signal.listen.abort(function() sizes.disconnect() end)
	root.listen.scroll(function(e)
		local node = browser.HTMLElement.of(e.target)
		local one, on = node and known_of(node), node and node.firstElementChild
		if not node or not one then return end
		if on and abs(on.getBoundingClientRect().width - one.wide) < 0.5 then one.at = place_of(node, on) end
		local shown = one.tiles
		if shown then shown.draw(node) end
		local at = one.seen and plane_at(node)
		if at then draw(one, at.el) end
	end, { capture = true, passive = true, signal = signal })

	-- The pointer -----------------------------------------------------------------------------------------------------------

	local held, last = nil, { time = 0, x = 0, y = 0, count = 0 } --: is(held, Optional(Held)); is(last, Last)
	-- Tells the tool in use what the pointer does. Whether it took it.
	local function hand_on(at, is, e)
		--: is(at, At); is(is, controls.PointerInputType); is(e, PointerEvent)
		--: returns(Boolean)
		local node = at.node
		local x, y = inside(node, e.clientX, e.clientY)
		stand(at)
		local point, button = at.el.plane_view:get_control(at.el).on_pointer_input, nil --: is(button, Optional(String))
		if is == "press" then button = "left" end
		return point ~= nil and point({ discriminator = is, button = button, x = x, y = y, element_width = node.clientWidth, element_height = node.clientHeight, scroll_dx = 0, scroll_dy = 0, press_count = last.count, is_shift_pressed = e.shiftKey, is_ctrl_pressed = e.ctrlKey or e.metaKey, device = e.pointerType })
	end
	local function drag(node, e, starts, ends)
		--: is(node, HTMLElement); is(e, PointerEvent); is(starts, Boolean); is(ends, Boolean)
		--: returns()
		local at = plane_at(node)
		if not at then return end
		local x, y = inside(node, e.clientX, e.clientY)
		stand(at)
		local by = at.el.plane_view:get_control(at.el).on_drag
		if by then by({ x = x, y = y, element_width = node.clientWidth, element_height = node.clientHeight, is_start = starts, is_end = ends, is_ctrl_pressed = e.ctrlKey, device = e.pointerType }) end
		settle()
	end
	-- A second finger came, or the browser took the pointer away.
	local function give_up()
		if not held or held.up then return end
		held.up = true
		local at = plane_at(held.node)
		if at then at.el.plane_view:cancel_drag() end
		settle()
	end
	root.listen.wheel(function(e)
		-- Browsers also say so of two fingers on a touchpad.
		local at = e.ctrlKey and plane_at(e.target) or nil
		if not at then return end
		e.preventDefault()
		local zoom, x, y = at.el.plane_view:get_control(at.el).zoom_at, inside(at.node, e.clientX, e.clientY)
		if zoom then zoom(e.deltaY, x, y) end
		settle()
	end, { capture = true, passive = false, signal = signal })
	root.listen.pointerdown(function(e)
		if held and not held.up and held.id ~= e.pointerId then return give_up() end
		held = nil
		local at = plane_at(e.target)
		if not at or e.button ~= 0 then return end
		local node, plane = at.node, at.el.plane_view
		local is_hand = plane.tool ~= nil
		-- A finger scrolls it by itself, as long as it has nothing to draw.
		if e.pointerType == "touch" and not plane:is_selecting_area() and not is_hand then return end
		local x, y = inside(node, e.clientX, e.clientY)
		-- Not on its bars.
		if x < 0 or y < 0 or x >= node.clientWidth or y >= node.clientHeight then return end
		held = { node = node, id = e.pointerId, from = e, moved = false, up = false, is_hand = is_hand }
		if not is_hand then return end
		local is_again = e.timeStamp - last.time < AGAIN_MS and abs(e.clientX - last.x) < AGAIN_AT and abs(e.clientY - last.y) < AGAIN_AT
		last = { time = e.timeStamp, x = e.clientX, y = e.clientY, count = is_again and last.count + 1 or 1 }
		node.setPointerCapture(e.pointerId)
		hand_on(at, "press", e)
		settle()
	end, { capture = true, signal = signal })
	root.listen.pointermove(function(e)
		local own = held
		if not own or own.id ~= e.pointerId or own.up then
			local over = nil --: is(over, Optional(At))
			if e.pointerType ~= "touch" then over = plane_at(e.target) end
			if over and over.el.plane_view.tool and not hand_on(over, "move", e) then settle() end
			return
		end
		if own.is_hand then
			local at = plane_at(own.node)
			if at then
				-- So that a fast line stays round.
				for _, one in ipairs(o.native.coalesced(e)) do hand_on(at, "move", one) end
				hand_on(at, "move", e)
			end
			return settle()
		end
		if not own.moved then
			-- Until then what lies under the pointer is pressed.
			if max(abs(e.clientX - own.from.clientX), abs(e.clientY - own.from.clientY)) < (SLOP[e.pointerType] or USUAL_SLOP) then return end
			own.moved = true
			own.node.setPointerCapture(e.pointerId)
			drag(own.node, own.from, true, false)
		end
		drag(own.node, e, false, false)
	end, { capture = true, signal = signal })
	root.listen.pointerup(function(e)
		local own = held
		if not own or own.id ~= e.pointerId or own.up then return end
		own.up = true
		local at = plane_at(own.node)
		if own.is_hand and at then
			hand_on(at, "release", e)
			return settle()
		end
		if own.moved then drag(own.node, e, false, true) end
	end, { capture = true, signal = signal })
	root.listen.pointercancel(function(e) if held and held.id == e.pointerId then give_up() end end, { capture = true, signal = signal })
	-- The browser would carry the picture away.
	root.listen.dragstart(function(e) if plane_at(e.target) then e.preventDefault() end end, { capture = true, signal = signal })

	-- Two fingers -----------------------------------------------------------------------------------------------------------

	local pinch = nil --: is(pinch, Optional(Pinch))
	local function between(node, touches)
		--: is(node, HTMLElement); is(touches, browsers.TouchList)
		--: returns(Optional(Pinch))
		local a, b = touches.item(0), touches.item(1)
		if touches.length ~= 2 or not a or not b then return nil end
		local x, y = inside(node, (a.clientX + b.clientX) / 2, (a.clientY + b.clientY) / 2)
		local across, along = a.clientX - b.clientX, a.clientY - b.clientY
		return { apart = max(1, math.sqrt(across * across + along * along)), x = x, y = y }
	end
	local function begin(e)
		--: is(e, browsers.TouchEvent)
		--: returns()
		local at = plane_at(e.target)
		pinch = at and between(at.node, e.touches) or nil
	end
	root.listen.touchstart(begin, { capture = true, passive = true, signal = signal })
	root.listen.touchend(begin, { capture = true, passive = true, signal = signal })
	root.listen.touchcancel(begin, { capture = true, passive = true, signal = signal })
	root.listen.touchmove(function(e)
		local at, before = plane_at(e.target), pinch
		if not at or not before or e.touches.length ~= 2 then return end
		if e.cancelable then e.preventDefault() end
		local now = between(at.node, e.touches)
		pinch = now
		if not now then return end
		at.el.plane_view:zoom_by(now.apart / before.apart, now.x, now.y)
		at.el.plane_view:scroll_by(before.x - now.x, before.y - now.y)
		settle()
	end, { capture = true, passive = false, signal = signal })

	return { at = plane_at, has_way = function(node, key)
		local across, is_rtl = abs(node.scrollLeft), document.dir == "rtl"
		local more = across + node.clientWidth < node.scrollWidth - 1
		if key == "up" or key == "page_up" or key == "home" then return node.scrollTop > 0 end
		if key == "down" or key == "page_down" or key == "end" then return node.scrollTop + node.clientHeight < node.scrollHeight - 1 end
		if key == "left" or key == "right" then
			if (key == "left") == is_rtl then return more end
			return across > 0
		end
		return false
	end, key = function(at, key)
		stand(at)
		local hear = at.el.plane_view:get_control(at.el).on_key
		return hear ~= nil and hear(key)
	end, press = function(at, e, press)
		local node, own = at.node, held
		local x, y = inside(node, e.clientX, e.clientY)
		if own and (own.moved or own.is_hand) or x >= node.clientWidth or y >= node.clientHeight then return end
		stand(at)
		local hear = at.el.plane_view:get_control(at.el).press
		if hear then hear({ x = x, y = y, element_width = node.clientWidth, element_height = node.clientHeight, press_count = press.press_count, is_shift_pressed = press.is_shift_pressed, is_ctrl_pressed = press.is_ctrl_pressed, device = press.device }) end
	end, update = function()
		for i = #all, 1, -1 do
			local one = all[i]
			if one and not one.node.isConnected then
				local shown = one.tiles
				if shown then shown.stop() end
				changes.stop_tracking_reads(one.reader)
				sizes.unobserve(one.node)
				table.remove(all, i)
			end
		end
		local nodes = root.querySelectorAll("figure")
		for i = 0, nodes.length - 1 do
			local node = browser.HTMLElement.of(nodes.item(i))
			local at, one = node and plane_at(node), node and known_of(node)
			if node and at then
				if not one or one.reader.is_invalidated or one.style ~= markup.format_plane_style(at.el, o.pictures) then
					put(node, false)
					if not one then sizes.observe(node) end
				else draw(one, at.el) end
			end
		end
	end, keep = function()
		for _, one in ipairs(all) do
			local on = one.node.firstElementChild
			if on and one.node.isConnected then
				local name = name_of(one.node)
				o.kept:get_scroll_position(name):set_scroll_anchor(place_of(one.node, on))
				o.kept:release_scroll_position(name)
			end
		end
	end }
end

return M
