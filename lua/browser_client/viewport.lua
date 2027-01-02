-- What a page is seen through and scrolled in: the browser's window, or an element that has several of them beside each other (browser_client.presentation).
--
--   port.new(browser, root, signal) -> a Port. root: what the page is in
--     port.node(): what is scrolled. port.top(), port.bottom(): its edges in the browser's window. port.below_header(): where what is under its header begins
--     port.y(), port.to(y), port.by(by)
--     port.uncover(node): a field that somebody types in comes out from under the top, as browsers take what is behind that for seen
--     port.hold_still(is_other) -> to be called after a change, and itself before it. is_other: something else will be shown, which has no place to keep
--
-- What the page is about stays where it is on the screen when the top gets higher or lower, so that nobody presses something else than what was there; as ui.element_tree does it in a window. A message that comes lies over what was below the top, and
-- whoever scrolls up sees that again.
-- The page is scrolled for that. Where it can't be scrolled that far, its main part gets room before or after it, until somebody has scrolled past that.
local browsers = require("web.browser")

local M = {}

--: Port = { node = Function({}, { browsers.HTMLElement }), top = Function({}, { Number }), bottom = Function({}, { Number }), below_header = Function({}, { Number }), y = Function({}, { Number }), to = Function({ Number }, {}), by = Function({ Number }, {}), uncover = Function({ browsers.Element }, {}), hold_still = Function({ Boolean }, { Function({}, {}) }) }

-- How long nobody scrolls before the room above goes, as the page is scrolled for that (ms).
local RESTS = 150

local abs, max, min = math.abs, math.max, math.min

function M.new(browser, root, signal)
	--: is(browser, browsers.Window); is(root, browsers.HTMLElement); is(signal, browsers.AbortSignal)
	--: returns(Port)
	local document = browser.document
	-- The room before and after the main part (CSS pixels).
	local over, under, width, rests = 0, 0, root.clientWidth, nil --: is(rests, Optional(browsers.Timer))

	-- Whether that is the root is up to the style sheet, which can say otherwise later.
	local function node()
		--: returns(browsers.HTMLElement)
		return root ~= document.body and browser.getComputedStyle(root).overflowY ~= "visible" and root or document.documentElement
	end
	local function top()
		local one = node()
		return one == root and one.getBoundingClientRect().top + one.clientTop or 0
	end
	local function bottom() return top() + node().clientHeight end
	local function y() return node().scrollTop end
	local function to(at)
		--: is(at, Number)
		--: returns()
		node().scrollTo({ top = at, behavior = "instant" })
	end
	local function by(far)
		--: is(far, Number)
		--: returns()
		node().scrollBy({ top = far, behavior = "instant" })
	end
	local function header_height()
		local header = root.querySelector(":scope > header")
		return header and header.getBoundingClientRect().height or 0
	end
	local function main_part() return browser.HTMLElement.of(root.querySelector(":scope > :is(main, section)")) end
	local function set_room(main, before, after)
		--: is(main, browsers.HTMLElement); is(before, Number); is(after, Number)
		--: returns()
		main.style.marginBlock = (before ~= 0 or after ~= 0) and before .. "px " .. after .. "px" or ""
	end
	-- The page's, without the room.
	local function height_of(main)
		--: is(main, browsers.HTMLElement)
		--: returns(Number)
		local style = browser.getComputedStyle(root)
		return main.getBoundingClientRect().bottom - top() + y() - over + browser.parseFloat(style.paddingBottom) + browser.parseFloat(style.borderBottomWidth)
	end
	-- Has main begin so far below its place under the top; less than 0: that much of it is scrolled away. most: how much room there may be after it.
	local function put(offset, most)
		--: is(offset, Number); is(most, Number)
		--: returns()
		local main = main_part()
		if not main then return end
		local at, ends = max(0, -offset), height_of(main)
		over = max(0, offset)
		under = at > 0 and min(most, max(0, at + node().clientHeight - ends)) or 0
		set_room(main, over, under)
		-- Or the room after main would be outside of the root, and the header, which stays in that, would be scrolled away.
		if under == 0 then root.style.display = "" elseif browser.getComputedStyle(root).display == "block" then root.style.display = "flow-root" end
		if abs(at - y()) >= 0.5 then to(at) end
	end

	local watcher = browser.ResizeObserver.new(function()
		local now = root.clientWidth
		if now == 0 or now == width then return end
		width = now
		-- Another height is also what phones say while somebody scrolls.
		if over ~= 0 or under ~= 0 then put(min(0, over - y()), 0) end
	end)
	watcher.observe(root)
	signal.listen.abort(function() watcher.disconnect() end)
	document.listen.scroll(function(e)
		local is_whole = browser.Document.of(e.target) == document
		if not is_whole and browser.Element.of(e.target) ~= root then return end
		if under ~= 0 and over == 0 then put(-y(), under) end
		browser.clearTimeout(rests)
		if over ~= 0 then rests = browser.setTimeout(function() if over ~= 0 and y() > 0 then put(over - y(), under) end end, RESTS) end
	end, { capture = true, passive = true, signal = signal })

	return { node = node, top = top, bottom = bottom, y = y, to = to, by = by, below_header = function() return top() + header_height() end, uncover = function(field)
		local main = main_part()
		local hidden = top() + header_height() - field.getBoundingClientRect().top
		if hidden >= 1 and main and main.contains(field) and field.localName ~= "textarea" then by(-hidden) end
	end, hold_still = function(is_other)
		local main, height = main_part(), header_height()
		-- What fills the page (ui.style_sheet_css) scrolls by itself.
		if not main or main.querySelector(":scope > :is(textarea, figure, iframe, canvas)") then return function() end end
		if is_other then return function() put(min(0, over - y()), 0) end end
		-- A browser scrolls a page that gets shorter, and wouldn't say then where it was; so there is enough room meanwhile, if the top gets lower.
		set_room(main, over, under + height)
		return function()
			local far = header_height() - height
			-- As far as it could be scrolled if the top was as before.
			local at = min(y(), max(0, height_of(main) - far + over + under - node().clientHeight))
			if abs(far) >= 0.01 then put(over - at - far, math.huge) else set_room(main, over, under) end
		end
	end }
end

return M
