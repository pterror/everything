-- Where the windows in a page are: each is an element with a place that window.window_stack says, and is moved and resized with the pointer. Where two don't fit beside each other, the active one fills the page, which the browser then scrolls as any other.
--
--   desk.new(browser, activated, on_window_placed) -> a Desk. activated(id): another window is active, or none. on_window_placed: called for each window whenever one of them may have moved, and gets a WindowOverlap
--     desk.add(id, root, w, h, at) -> an Entry. at: where it was the last time, or nil. entry.keep() is called before another window becomes active, and entry.moved() when the person has put it elsewhere, so set these
--     desk.show(id, root) -> its Entry, or nil if there is no such window: the window shows this element from now on, where the one before was. That one stays in the page, hidden, until its owner removes it
--     desk.remove(id) -> whether it was active; then another one is now
--     desk.activate(id): brings it to the front. desk.active() -> its id, or nil
--     desk.is_single(): only one is shown at a time
--     desk.stands(id): window.window_stack's One, or nil: its own place and size, also while it fills the page
--     desk.place(): shows what has changed, after windows were removed. desk.focus(): the active one gets the keyboard focus
--     desk.fill(id): whether it fills the page is turned around
--     desk.dock(id, inside, width, resized, grows) -> undock(): `inside` takes the right part of the window, width() logical pixels wide, and has the window's left part end there. resized(width): the person dragged the edge between them.
--       grows: the window becomes that much wider, as far as the desk has room, and gives it back at undock() if nobody has resized it since
--       Where only one window is shown at a time there is no room, so it's hidden. desk.place() after width() changed
--       It belongs to the element that the window shows then, one of its tabs, and is hidden while the window shows another
--     desk.move(id, e): from now on that pointer moves the window -> whether that is possible. desk.drag(e): it has moved since it was pressed
local browsers = require("web.browser")
local stacks = require("window.window_stack")

local M = {}

-- Logical pixels: how far outside of a window it's still resized.
local EDGE = 10
-- Logical pixels: the least width of each part of a window with something docked, and the space between them, where they're resized.
local LEAST_PART, BETWEEN = 120, 8

--: Entry = { root = browsers.HTMLElement, keep = Function({}, {}), moved = Function({}, {}), y = Number, is_shown = Boolean }
--: is_data_type(Entry)
--: At = { x = Number, y = Number, is_filling = Boolean }
--: Held = { pointer = Number, x = Number, y = Number, by = Function({ Number, Number }, {}), done = Function({}, {}) }
--: Edge = { id = String, at = stacks.WindowGeometry, across = Number, down = Number }
-- grows: it makes the window wider. grown: how wide the window became for it, while it has that; before: how wide it was.
--: Dock = { grows = Boolean, grown = Optional(Number), before = Number, root = Optional(browsers.HTMLElement), inside = browsers.HTMLElement, width = Function({}, { Number }), resized = Function({ Number }, {}), dragged = Optional(Number) }
--: Desk = { show = Function({ String, browsers.HTMLElement }, { Optional(Entry) }), dock = Function({ String, browsers.HTMLElement, Function({}, { Number }), Function({ Number }, {}), Boolean }, { Function({}, {}) }), add = Function({ String, browsers.HTMLElement, Number, Number, Optional(At) }, { Entry }), remove = Function({ String }, { Boolean }), activate = Function({ String }, {}), active = Function({}, { Optional(String) }), is_single = Function({}, { Boolean }), stands = Function({ String }, { Optional(stacks.StackedWindow) }), fill = Function({ String }, {}), move = Function({ String, browsers.PointerEvent }, { Boolean }), drag = Function({ browsers.PointerEvent }, {}), place = Function({}, {}), focus = Function({}, {}) }

-- is_inactive, is_over_another_window: false where only one window is shown.
--: WindowOverlap = { window_id = String, is_inactive = Boolean, is_over_another_window = Boolean }

function M.new(browser, activated, on_window_placed)
	--: is(browser, browsers.Window); is(activated, Function({ Optional(String) }, {})); is(on_window_placed, Function({ WindowOverlap }, {}))
	--: returns(Desk)
	local document = browser.document
	local page, node = document.documentElement, document.createElement("main")
	node.className = "desk"
	document.body.replaceChildren(node)
	local all = {} --: is(all, Map(String, Entry))
	-- By the id of the window: one for each of its tabs that has something docked.
	local docks = {} --: is(docks, Map(String, List(Dock)))
	-- What is docked to the element that the window shows.
	local function dock_of(id)
		--: is(id, String)
		--: returns(Optional(Dock))
		local own = all[id]
		for _, one in ipairs(docks[id] or {}) do if own and one.root == own.root then return one end end
		return nil
	end
	local stack = stacks.create_window_stack(browser.innerWidth, browser.innerHeight)
	-- The window is wider by what is docked to what it shows, as far as the desk has room.
	local function grow(id, dock)
		--: is(id, String); is(dock, Dock)
		--: returns()
		local one = stack:find_window(id)
		if not one or not dock.grows or dock.grown or one.is_filling then return end
		local w = math.max(one.width, math.min(one.width + dock.width() + BETWEEN, page.clientWidth))
		dock.before, dock.grown = one.width, w
		stack:resize_window(id, math.max(0, math.min(one.x, page.clientWidth - w)), one.y, w, one.height)
	end
	-- It gives that back, if nobody has resized the window since.
	local function shrink(id, dock)
		--: is(id, String); is(dock, Dock)
		--: returns()
		local now, grown = stack:find_window(id), dock.grown
		dock.grown = nil
		if now and grown and now.width == grown then stack:resize_window(id, now.x, now.y, dock.before, now.height) end
	end
	local held = nil --: is(held, Optional(Held))

	local function docked_width(dock, w)
		--: is(dock, Dock); is(w, Number)
		--: returns(Number)
		return math.max(LEAST_PART, math.min(dock.dragged or dock.width(), w - LEAST_PART - BETWEEN))
	end

	-- Has every window where the stack says it is.
	local function place()
		local is_single, active = stack:shows_single_window(), stack:get_active_id()
		-- A window that fills the page is scrolled with it, and that place belongs to the document.
		if not node.classList.contains("overlaps") then
			for _, one in pairs(all) do if one.is_shown then one.y = page.scrollTop end end
		end
		node.classList.toggle("overlaps", not is_single)
		for id, one in pairs(all) do
			local at, root = stack:get_window_geometry(id), one.root
			if at then
				local style = root.style
				local function put(name, value)
					--: is(name, String); is(value, String)
					--: returns()
					if is_single then style.removeProperty(name) else style.setProperty(name, value) end
				end
				root.hidden = not at.is_visible
				root.classList.toggle("active", id == active)
				root.classList.toggle("filling", at.is_filling)
				put("left", at.x .. "px")
				put("top", at.y .. "px")
				local dock = dock_of(id)
				for _, other in ipairs(docks[id] or {}) do if other ~= dock then other.inside.hidden = true end end
				local docked = dock and docked_width(dock, at.width) or 0
				put("width", (dock and at.width - docked - BETWEEN or at.width) .. "px")
				if dock then
					local own = dock.inside.style
					dock.inside.hidden = is_single or not at.is_visible
					own.setProperty("left", at.x + at.width - docked .. "px")
					own.setProperty("top", at.y .. "px")
					own.setProperty("width", docked .. "px")
					own.setProperty("height", at.height .. "px")
					own.setProperty("z-index", tostring(at.order))
				end
				put("height", at.height .. "px")
				put("z-index", tostring(at.order))
				if is_single and at.is_visible and not one.is_shown then page.scrollTop = one.y end
				one.is_shown = is_single and at.is_visible
			end
		end
		for id in pairs(all) do on_window_placed({ window_id = id, is_inactive = not is_single and id ~= active, is_over_another_window = stack:is_window_over_another(id) }) end
	end

	local function activate(id)
		--: is(id, String)
		--: returns()
		local own = all[id]
		if not own then return end
		if stack:get_active_id() ~= id then
			for _, one in pairs(all) do one.keep() end
			stack:raise_window(id)
			place()
			activated(id)
		end
		local dock = dock_of(id)
		if not own.root.contains(document.activeElement) and not (dock and dock.inside.contains(document.activeElement)) then own.root.focus({ preventScroll = true }) end
	end

	browser.listen.resize(function()
		stack:set_area_size(page.clientWidth, browser.innerHeight)
		place()
	end)

	-- Resizing, by what is just outside of the edges, so that nothing in a window is covered: the highest window whose edge is there, and which of its edges: -1 for the left or upper one, 1 for the others.
	local function edge_at(e)
		--: is(e, browsers.PointerEvent)
		--: returns(Optional(Edge))
		if browser.Element.of(e.target) ~= node or stack:shows_single_window() then return nil end
		local x, y, found = e.clientX, e.clientY, nil --: is(found, Optional(Edge))
		for id in pairs(all) do
			local at = stack:get_window_geometry(id)
			if at and not at.is_filling and not (found and found.at.order > at.order) and x >= at.x - EDGE and x <= at.x + at.width + EDGE and y >= at.y - EDGE and y <= at.y + at.height + EDGE then
				found = { id = id, at = at, across = x < at.x and -1 or x > at.x + at.width and 1 or 0, down = y < at.y and -1 or y > at.y + at.height and 1 or 0 }
			end
		end
		return found
	end
	-- The window whose edge to what is docked is there.
	local function between_at(e)
		--: is(e, browsers.PointerEvent)
		--: returns(Optional(String), Optional(Dock))
		if browser.Element.of(e.target) ~= node or stack:shows_single_window() then return nil, nil end
		for id in pairs(docks) do
			local at, dock = stack:get_window_geometry(id), dock_of(id)
			local x = at and dock and at.x + at.width - docked_width(dock, at.width) or 0
			if at and dock and e.clientX >= x - BETWEEN and e.clientX <= x and e.clientY >= at.y and e.clientY <= at.y + at.height then return id, dock end
		end
		return nil, nil
	end
	local function hold(e, by, done)
		--: is(e, browsers.PointerEvent); is(by, Function({ Number, Number }, {})); is(done, Function({}, {}))
		--: returns()
		node.setPointerCapture(e.pointerId)
		held = { pointer = e.pointerId, x = e.clientX, y = e.clientY, by = by, done = done }
	end
	local function drag(e)
		--: is(e, browsers.PointerEvent)
		--: returns()
		if not held then return end
		held.by(e.clientX - held.x, e.clientY - held.y)
		place()
	end
	node.listen.pointerdown(function(e)
		local edge = nil --: is(edge, Optional(Edge))
		local docked_to, dock = between_at(e)
		if docked_to and dock and e.button == 0 then
			local at = stack:get_window_geometry(docked_to)
			local before = docked_width(dock, at and at.width or 0)
			activate(docked_to)
			return hold(e, function(dx) dock.dragged = before - dx end, function()
				local width = docked_width(dock, at and at.width or 0)
				dock.dragged = nil
				dock.resized(width)
			end)
		end
		if e.button == 0 then edge = edge_at(e) end
		if not edge then return end
		local id, at, across, down = edge.id, edge.at, edge.across, edge.down
		activate(id)
		hold(e, function(dx, dy) stack:resize_window(id, across < 0 and at.x + dx or at.x, down < 0 and at.y + dy or at.y, at.width + across * dx, at.height + down * dy) end, function()
			local own = all[id]
			if own then own.moved() end
		end)
	end)
	node.listen.pointermove(function(e)
		if held and held.pointer == e.pointerId then return drag(e) end
		if between_at(e) then return node.style.setProperty("cursor", "col-resize") end
		local edge = edge_at(e)
		local across, down = edge and edge.across or 0, edge and edge.down or 0
		if across == 0 and down == 0 then return node.style.removeProperty("cursor") end
		node.style.setProperty("cursor", down == 0 and "ew-resize" or across == 0 and "ns-resize" or across == down and "nwse-resize" or "nesw-resize")
	end)
	local function let_go()
		local was = held
		held = nil
		if was then was.done() end
	end
	node.listen.pointerup(function(e)
		drag(e)
		let_go()
	end)
	node.listen.pointercancel(let_go)

	return { dock = function(id, inside, width, resized, grows)
		local shows = all[id]
		local own = { grows = grows, grown = nil, before = 0, root = shows and shows.root, inside = inside, width = width, resized = resized, dragged = nil } --: is(own, Dock)
		local beside = docks[id] or {}
		beside[#beside + 1] = own
		docks[id] = beside
		node.append(inside)
		if dock_of(id) == own then grow(id, own) end
		place()
		return function()
			shrink(id, own)
			for i, one in ipairs(beside) do
				if one == own then
					table.remove(beside, i)
					break
				end
			end
			if #beside == 0 and docks[id] == beside then docks[id] = nil end
			inside.remove()
			place()
		end
	end, add = function(id, root, w, h, at)
		for _, one in pairs(all) do one.keep() end
		stack:add_window(id, w, h)
		if at then
			stack:move_window(id, at.x, at.y)
			stack:set_filling(id, at.is_filling)
		end
		node.append(root)
		local own = { root = root, keep = function() end, moved = function() end, y = 0, is_shown = false } --: is(own, Entry)
		all[id] = own
		place()
		return own
	end, show = function(id, root)
		local own = all[id]
		if not own then return nil end
		local before = own.root
		if before ~= root then
			local had = dock_of(id)
			if had then shrink(id, had) end
			if not root.isConnected then node.insertBefore(root, before) end
			-- Where the page scrolls a window that fills it, the new element begins at its top.
			own.root, own.is_shown, own.y = root, false, 0
			before.hidden = true
			before.classList.toggle("active", false)
			local has = dock_of(id)
			if has then grow(id, has) end
		end
		place()
		return own
	end, remove = function(id)
		local own, was_active = all[id], stack:get_active_id() == id
		stack:remove_window(id)
		all[id] = nil
		if own then own.root.remove() end
		return was_active
	end, place = place, activate = activate, active = function() return stack:get_active_id() end, is_single = function() return stack:shows_single_window() end, focus = function()
		local id = stack:get_active_id()
		local own = id and all[id]
		if own then own.root.focus({ preventScroll = true }) end
	end, stands = function(id)
		local one = stack:find_window(id)
		return one
	end, fill = function(id)
		local at, own = stack:get_window_geometry(id), all[id]
		if not at or not own then return end
		stack:set_filling(id, not at.is_filling)
		place()
		own.moved()
	end, move = function(id, e)
		local at, own = stack:get_window_geometry(id), all[id]
		if not at or not own or at.is_filling then return false end
		hold(e, function(dx, dy) stack:move_window(id, at.x + dx, at.y + dy) end, function() own.moved() end)
		return true
	end, drag = drag }
end

return M
