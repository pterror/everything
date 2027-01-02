-- The menus of a page (ui.menu), each a <menu> that is a popover, and what opens them: a button, the right mouse button, or a finger that stays.
--
--   menus.new(o) -> a Menus. o:
--     page(), options: for ui.markup. is_busy(): the page is being changed right now, so what the browser tells isn't from the person. settle(): called after something was done. other(x, y): opens another menu where what is there has none of its own, or nil
--   Menus:
--     update(): opens and closes what has changed. is_any(): one was opened before. is_open(): one is open now. is_key(name): it's the id of a menu
--     menu_at(node) -> the menu that has this <menu>. item_at(target) -> what the item of a menu that is there does, if it's there to be chosen
--     open(owner, id, before, x, y): id: of the owner's element; before: what comes before its key in that. x, y: nil: beside it. button_key(owner, id, before, key) -> whether it took the key
--     left_from(node) -> the id of the table whose menu has that element in it and is closing, or nil
--     pressed(e) -> whether that press only closes the menus that are open. is_held(): the finger that is down has opened a menu, so it does nothing else
local asking = require("ui.item_queries")
local browsers = require("web.browser")
local controls = require("ui.control")
local markup = require("ui.markup")
local matching = require("browser_client.dom_update")
local menus = require("ui.menu")
local things = require("ui.page_description")
local timers = require("ui.timer")

local M = {}

--: local HTMLElement = browsers.HTMLElement
--: local Thing = things.PageElement
--: Options = { browser = browsers.Window, matcher = matching.Matcher, root = HTMLElement, signal = browsers.AbortSignal, asking = asking.ItemQueryQueue, timers = timers.TimerQueue, page = Function({}, { things.Page }), options = markup.MarkupOptions, is_busy = Function({}, { Boolean }), settle = Function({}, {}), other = Optional(Function({ Number, Number }, {})) }
--: is_data_type(Options)
--: Opened = { menu = menus.Menu, owner = Thing }
--: Menus = { update = Function({}, {}), is_any = Function({}, { Boolean }), is_open = Function({}, { Boolean }), menu_at = Function({ browsers.Element }, { Optional(menus.Menu) }), item_at = Function({ Optional(browsers.EventTarget) }, { Optional(controls.ControlProperties) }), open = Function({ Thing, String, String, Optional(Number), Optional(Number) }, {}),
--:   button_key = Function({ Thing, String, String, controls.Key }, { Boolean }), left_from = Function({ Optional(HTMLElement) }, { Optional(String) }), pressed = Function({ browsers.PointerEvent }, { Boolean }), is_held = Function({}, { Boolean }) }
-- What opens a menu there. node: what it belongs to. choose(): selects that before.
--: Way = { node = browsers.Element, choose = Function({}, {}), open = Function({}, {}) }
-- The finger that is down, or was a moment ago. held: what it has opened the menu of.
--: Hold = { x = Number, y = Number, held = Optional(browsers.Element), timer = Optional(browsers.Timer) }
-- The item that the pointer is on, and where the pointer was last.
--: Over = { node = Optional(browsers.Element), is = Optional(controls.ControlProperties), x = Number, y = Number }

-- Safari on iPhones and iPads sends no contextmenu for a long press (bugs.webkit.org/show_bug.cgi?id=213953), so it is noticed here: after the time and within the distance (CSS pixels) of the system itself there, UILongPressGestureRecognizer's.
-- React Aria waits as long. Elsewhere the browser does it, after the time that the person has set.
local HOLD_MS, HOLD_NEAR = 500, 10
-- So long after the finger came up, what the browser makes of the press still follows.
local AFTER_MS = 100

local function items_of(items)
	--: is(items, List(things.MenuItem))
	--: returns(List(menus.MenuItem))
	local out = {} --: is(out, List(menus.MenuItem))
	for i, one in ipairs(items) do
		local inner = one.list_submenu_items
		out[i] = { state_names = one.state_names, key = one.key, name = one.text, run = one.press, is_disabled = one.is_disabled, checked_state = one.checked_state, has_separator_above = one.has_separator_above, list_submenu_items = inner and function() return items_of(inner()) end or nil }
	end
	return out
end

local function items_now(owner)
	--: is(owner, Optional(Thing))
	--: returns(List(menus.MenuItem))
	local items = nil --: is(items, Optional(Function({}, { List(things.MenuItem) })))
	if owner then
		if owner.discriminator == "button" then items = owner.list_menu_items elseif owner.discriminator == "group" then items = owner.list_menu_items elseif owner.discriminator == "table" then items = owner.list_menu_items else end
	end
	return items and items_of(items()) or {}
end

function M.new(o)
	--: is(o, Options)
	--: returns(Menus)
	local browser, matcher, root, signal, settle = o.browser, o.matcher, o.root, o.signal, o.settle
	local document, origin, is_rtl = browser.document, matcher.origin, browser.document.dir == "rtl"
	local opened, hold = {}, nil --: is(opened, Map(String, Opened)); is(hold, Optional(Hold))
	local seen = { capture = true, signal = signal } --: is(seen, browsers.AddEventListenerOptions)

	-- The menu of a button, a group or a table, with its items as they are now.
	local function menu_of(id, owner, before)
		--: is(id, String); is(owner, Thing); is(before, String)
		--: returns(menus.Menu)
		local known = opened[id]
		if known then known.owner = owner else
			local own = { owner = owner, menu = menus.new({ name = "", item_query_queue = o.asking, timer_queue = o.timers, is_right_to_left = is_rtl, list_items = function()
				local one = opened[id]
				return items_now(one and one.owner)
			end }) } --: is(own, Opened)
			known = own
			opened[id] = own
		end
		local wanted, node = markup.create_nodes_from_page_element(o.page(), owner, o.options, before)[2], document.getElementById(id)
		if node and wanted and wanted.discriminator == "element" then matcher.match(node, wanted) else end
		return known.menu
	end

	local function item_of(target)
		--: is(target, Optional(browsers.EventTarget))
		--: returns(Optional(things.MenuItem))
		local at = origin(target)
		local from = at and at.from
		if from and from.discriminator == "item" then return from.item end
		return nil
	end

	-- Opens its element where the menu says.
	local function show_popover(node, menu, owner)
		--: is(node, HTMLElement); is(menu, menus.Menu); is(owner, Optional(HTMLElement))
		--: returns()
		local held, active = hold and hold.held, browser.HTMLElement.of(document.activeElement)
		if held then
			-- A mouse gives what the menu is about the focus as it goes down, a finger only when it comes up, which then does nothing else. Coming up also closes the menu, so it can be the second time.
			local held_html_element = browser.HTMLElement.of(held)
			if held_html_element then held_html_element.focus({ preventScroll = true }) end
			menu.is_focus_requested = true
			active = browser.HTMLElement.of(document.activeElement)
		end
		local _, x, y = menu:get_open_state()
		local style = node.style
		node.removeAttribute("style")
		-- Before it's shown, as it gets the focus then, and the page scrolls to wherever it is.
		if x and y then
			style.setProperty("position-area", "none")
			style.margin, style.left, style.top = "0", "0", "0"
			node.showPopover({})
		else node.showPopover(owner and { source = owner } or {}) end
		-- The browser gives the first item the focus. The menu says below which one gets it, if any.
		if active then active.focus({ preventScroll = true }) end
		if x and y then
			local box = node.getBoundingClientRect()
			style.left = math.max(0, math.min(is_rtl and x - box.width or x, browser.innerWidth - box.width)) .. "px"
			style.top = math.max(0, math.min(y, browser.innerHeight - box.height)) .. "px"
		end
	end

	-- Opens or closes its element, and gives the active item the focus.
	local function show(id, menu)
		--: is(id, String); is(menu, menus.Menu)
		--: returns()
		local node = document.getElementById(id)
		if not node then return end
		local is_open, owner, above = node.matches(":popover-open"), browser.HTMLElement.of(node.previousElementSibling), node.parentElement
		if not menu.is_menu_open then
			if not is_open then return end
			local had_focus = node.contains(document.activeElement)
			node.hidePopover()
			-- The browser gives the focus back only from the outermost menu.
			if had_focus and owner and above and above.closest("menu") then owner.focus({}) end
			return
		end
		if not is_open then show_popover(node, menu, owner) end
		local buttons = node.querySelectorAll("button")
		for _, item in ipairs(menu.items()) do
			local button = nil --: is(button, Optional(HTMLElement))
			for i = 0, buttons.length - 1 do
				local one = browser.HTMLElement.of(buttons.item(i))
				local own = one and one.closest("menu") == node and item_of(one) or nil
				if own and own.key == item.key then button = one end
			end
			local inner = button and button.nextElementSibling
			if item.list_submenu_items and inner then show(inner.id, menu:get_submenu(item)) end
			if menu.is_focus_requested and menu.active_key == item.key then
				menu.is_focus_requested = false
				if button then button.focus({}) end
			end
		end
	end

	local function menu_at(node)
		--: is(node, browsers.Element)
		--: returns(Optional(menus.Menu))
		local parent = node.parentElement
		local above = parent and parent.closest("menu")
		if not above then
			local one = opened[node.id]
			return one and one.menu
		end
		local menu, own = menu_at(above), item_of(node.previousElementSibling)
		if menu and own then for _, item in ipairs(menu.items()) do if item.key == own.key then return menu:get_submenu(item) end end end
		return nil
	end

	local function item_at(target)
		--: is(target, Optional(browsers.EventTarget))
		--: returns(Optional(controls.ControlProperties))
		local at, own = origin(target), item_of(target)
		if not at or not own or own.is_disabled then return nil end
		local above = at.node.closest("menu")
		local menu = above and menu_at(above)
		if menu then for _, item in ipairs(menu.items()) do if item.key == own.key then return menu:get_item_control(item) end end end
		return nil
	end

	local function open(owner, id, before, x, y)
		--: is(owner, Thing); is(id, String); is(before, String); is(x, Optional(Number)); is(y, Optional(Number))
		--: returns()
		local menu = menu_of("menu:" .. id, owner, before)
		if x and y then menu:open_at(x, y) else menu:open_menu() end
	end

	-- What opens the menu there of what target belongs to, if that has one.
	local function way_for(target, x, y)
		--: is(target, Optional(browsers.EventTarget)); is(x, Number); is(y, Number)
		--: returns(Optional(Way))
		local at = origin(target)
		while at do
			local node, from = at.node, at.from
			if from.discriminator == "row" then
				local all, id, before = from.table, from.id, from.id_prefix
				local list, whole = all.list_box, node.closest("table")
				if list and all.list_menu_items then
					return { node = node, choose = function() if not list.list_options.list_selection:is_key_selected(id) then list.list_options.list_selection:set_selected_keys_and_activate_first({ id }) end end, open = function() open(all, whole and whole.id or "", before, x, y) end }
				end
			elseif from.discriminator == "thing" then
				local thing, before = from.page_element, from.id_prefix --: is(thing, Thing)
				if thing.discriminator == "field" then return nil elseif thing.discriminator == "group" then
					if thing.list_menu_items then return { node = node, choose = function() end, open = function() open(thing, node.id, before, x, y) end } end
				else end
			else end
			at = origin(node.parentElement)
		end
		local other, node, selected = o.other, browser.Element.of(target), browser.getSelection()
		if not other or not node or node.closest("menu") or not selected or not selected.isCollapsed then return nil end
		return { node = node, choose = function() end, open = function() other(x, y) end }
	end

	-- A finger that stays -----------------------------------------------------------------------------------------------------

	local function let_go()
		if hold then browser.clearTimeout(hold.timer) end
		hold = nil
	end
	local function begin_hold(e)
		--: is(e, browsers.PointerEvent)
		--: returns()
		let_go()
		-- With a second finger it is another gesture.
		if e.pointerType ~= "touch" or not e.isPrimary then return end
		local x, y, node = e.clientX, e.clientY, browser.Element.of(e.target)
		local one = { x = x, y = y, held = nil, timer = nil } --: is(one, Hold)
		hold = one
		-- Only Safari there knows this property.
		if not browser.CSS.supports("-webkit-touch-callout", "none") or not node or node.closest("menu") or not way_for(node, x, y) then return end
		one.timer = browser.setTimeout(function()
			-- The page may have changed under the finger.
			local way = node.isConnected and way_for(node, x, y) or nil
			if not way or o.is_busy() then return end
			one.held = way.node
			way.choose()
			way.open()
			settle()
		end, HOLD_MS)
	end
	root.listen.pointermove(function(e)
		if not hold or hold.held then return end
		local dx, dy = e.clientX - hold.x, e.clientY - hold.y
		if dx * dx + dy * dy > HOLD_NEAR * HOLD_NEAR then let_go() end
	end, seen)
	-- A browser that begins to scroll cancels it.
	local function lift()
		local one = hold
		if not one or not one.held then return let_go() end
		-- What the browser makes of the press still follows: a click, and closing the menu, as the finger came up beside it.
		browser.setTimeout(function() if hold == one then let_go() end end, AFTER_MS)
	end
	root.listen.pointerup(lift, seen)
	root.listen.pointercancel(lift, seen)
	root.listen.touchend(function(e) if hold and hold.held and e.cancelable then e.preventDefault() end end, { capture = true, passive = false, signal = signal })

	-- The mouse ---------------------------------------------------------------------------------------------------------------

	-- A browser that asks for the menu while the button is down would close it when the button comes up.
	local when_up = nil --: is(when_up, Optional(Function({}, {})))
	root.listen.mouseup(function()
		if o.is_busy() then return end
		local run = when_up
		when_up = nil
		if run then run() end
		settle()
	end, seen)
	root.listen.contextmenu(function(e)
		if o.is_busy() then return end
		local way = nil --: is(way, Optional(Way))
		if hold and hold.held then e.preventDefault() else way = way_for(e.target, e.clientX, e.clientY) end
		if way then
			e.preventDefault()
			way.choose()
			local finger = hold
			if finger then
				browser.clearTimeout(finger.timer)
				finger.held = way.node
				way.open()
			elseif e.buttons ~= 0 then when_up = way.open else way.open() end
		end
		settle()
	end, seen)

	local over = { node = nil, is = nil, x = 0, y = 0 } --: is(over, Over)
	root.listen.pointermove(function(e)
		local from_x, from_y, above = over.x, over.y, {} --: is(above, List(controls.Box))
		over.x, over.y = e.clientX, e.clientY
		if e.pointerType ~= "touch" then
			local all = root.querySelectorAll("menu:popover-open")
			for i = 0, all.length - 1 do
				local one = all.item(i)
				local box = one and one.getBoundingClientRect()
				if box then above[#above + 1] = { x = box.left, y = box.top, width = box.width, height = box.height } end
			end
		end
		if #above == 0 and not over.is then return end
		local is = nil --: is(is, Optional(controls.ControlProperties))
		if #above > 0 then is = item_at(e.target) end
		local at = is and origin(e.target)
		local node, was = at and at.node, over.is
		if node ~= over.node and was then
			local left = was.on_pointer_leave
			if left then left() end
		end
		over.node, over.is = node, is
		local entered = is and is.on_pointer_enter
		if node and entered then
			-- What was moved by something else may lie there without having been entered.
			local before, box = origin(document.elementFromPoint(from_x, from_y)), node.getBoundingClientRect()
			entered({ x = e.clientX, y = e.clientY, element_x = e.clientX - box.left, element_y = e.clientY - box.top, open_overlay_boxes = above, was_over_element = before ~= nil and before.node == node })
		end
		settle()
	end, {})

	-- The browser has opened or closed a menu by itself. It takes no other changes before it is done with that.
	root.listen.toggle(function(e)
		local node = browser.Element.of(e.target)
		if o.is_busy() or not node or node.localName ~= "menu" then return end
		local is_open, at = node.matches(":popover-open"), origin(node.previousElementSibling)
		local from = at and at.from
		if is_open and from and from.discriminator == "thing" then menu_of(node.id, from.page_element, from.id_prefix) else end
		local menu = menu_at(node)
		-- The finger that opened it came up beside it. It is shown again, if it isn't yet.
		if menu and is_open and not menu.is_menu_open then menu:open_menu() elseif menu and not is_open and not (hold and hold.held) then menu:close() end
		settle()
	end, seen)

	return { update = function() for id, one in pairs(opened) do show(id, one.menu) end end, is_any = function() return next(opened) ~= nil end, is_open = function()
		for _, one in pairs(opened) do if one.menu.is_menu_open then return true end end
		return false
	end, menu_at = menu_at, item_at = item_at, open = open, button_key = function(owner, id, before, key)
		local hear = menu_of("menu:" .. id, owner, before):get_button_control().on_key
		return hear ~= nil and hear(key)
	end, left_from = function(node)
		for id, one in pairs(opened) do
			local own = document.getElementById(id)
			local before = own and own.contains(node) and own.previousElementSibling
			if not one.menu.is_menu_open and one.owner.discriminator == "table" and before then return before.id end
		end
		return nil
	end, pressed = function(e)
		local node, is_any = browser.Element.of(e.target), false
		for _, one in pairs(opened) do is_any = is_any or one.menu.is_menu_open end
		-- A press beside an open menu only closes it, as in a window.
		if not is_any or node and node.closest("menu") then
			begin_hold(e)
			return false
		end
		let_go()
		for _, one in pairs(opened) do if one.menu.is_menu_open then one.menu:close() end end
		return true
	end, is_held = function() return hold ~= nil and hold.held ~= nil end }
end

return M
