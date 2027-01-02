-- The preview beside what a folder's window in a page shows: what is chosen there, by its own Way (pdog.presentation's preview_beside). It's docked in the window (browser_client.window_layout) as an `article` of its own, so that the keys
-- and the focus of one don't reach the other.
--
--   side_preview({ browser, desk, owner, open }) -> preview_beside. owner() -> a function that gives the id of the window that is opened next, once that is open: until then it isn't known whether it gets a window or goes on in one. open: opens a presentation's Options as what a Named says
local browsers = require("web.browser")
local changes = require("object_store.change_tracking")
local desks = require("browser_client.window_layout")
local parts = require("browser_client.javascript_modules")
local presentations = require("pdog.presentation")
local thing = require("pdog.resource")

--: Options = {
--:   browser = browsers.Window,
--:   desk = desks.Desk,
--:   owner = Function({}, { Function({}, { String }) }),
--:   open = Function({ parts.Named, presentations.WindowOptions }, { Optional(presentations.Window), Optional(String) }),
--: }
--: is_data_type(Options)

-- What is chosen has to stay so for this long until it's opened (ms), so that moving through a folder with the arrow keys asks the computer for nothing on the way.
local SETTLED_MS = 150

return function(o)
	--: is(o, Options)
	return function(beside)
		--: is(beside, presentations.SidePreviewContext)
		local browser, desk, side, options, owner_of = o.browser, o.desk, beside.preview_panel, beside.main_window_options, o.owner()
		local document = browser.document
		local inside = document.createElement("div")
		inside.className = "docked"
		inside.setAttribute("role", "region")
		inside.setAttribute("aria-label", "Side preview")
		-- It only gets the focus through the person: what takes it when it opens, such as a board, gives it back.
		local is_used = false
		local before = browser.HTMLElement.of(document.activeElement) --: is(before, Optional(browsers.HTMLElement))
		inside.listen.pointerdown(function() is_used = true end, { capture = true })
		local gone = browser.AbortController.new()
		document.listen.keydown(function(e) if e.key == "Tab" then is_used = true end end, { capture = true, signal = gone.signal })
		inside.listen.focusin(function()
			if is_used then return end
			if before and before.isConnected then before.focus({ preventScroll = true }) else desk.focus() end
		end)
		local undock = nil --: is(undock, Optional(Function({}, {})))
		local timer, is_over = nil, false --: is(timer, Optional(browsers.Timer))
		-- shown_at: what is shown or being opened. number: counts those, as one can arrive after the next was asked for.
		local shown_at, number, let_go = nil, 0, nil --: is(shown_at, Optional(String)); is(let_go, Optional(Function({ Boolean }, {})))
		local function say(text)
			--: is(text, String)
			--: returns()
			local node = document.createElement("p")
			node.role, node.textContent = "status", text
			inside.replaceChildren(node)
		end
		local function clear()
			local close = let_go
			let_go, shown_at, number = nil, nil, number + 1
			is_used = inside.contains(document.activeElement)
			if close then close(false) end
		end
		local function show(one)
			--: is(one, thing.Resource)
			--: returns()
			if one.address == shown_at then return end
			clear()
			shown_at = one.address
			if not is_used then before = browser.HTMLElement.of(document.activeElement) end
			local own = number
			local function open(own_options)
				--: is(own_options, presentations.WindowOptions)
				if own ~= number then return nil, "it isn't wanted any more" end
				let_go = own_options.on_closed
				-- What it has no use for is for the folder, such as the key that hides it.
				local press, outer = own_options.press, options.press
				own_options.press = function(name, is_in_text, event) return press(name, is_in_text, event) or outer(name, is_in_text, event) end
				return o.open({ docked = { owner = owner_of(), inside = inside, close = beside.close }, id = "", above = function() return {} end, takes_files = false }, own_options)
			end
			beside.open(one, { preview_beside = nil, REMEMBERED = {}, open = open, open_palette = function() return nil, "there is no room for it here" end }, function(is_open, why)
				if not is_open and own == number then say(why) end
			end)
		end
		local function follow()
			timer = nil
			local chosen = beside.contained_items.list_selected_resources()
			local one = chosen[1]
			if #chosen == 1 and one then return show(one) end
			clear()
			say(#chosen == 0 and "Select a file to preview it" or "Several items are selected")
		end
		local reader, was_hidden = nil, false --: is(reader, Optional(changes.ChangeReader)); is(was_hidden, Boolean)
		-- What it depends on is read here, and again after each change.
		local function look()
			--: returns()
			local now = reader
			if is_over or not now then return end
			local wide = changes.track_reads(now, function()
				beside.contained_items.list_selected_resources()
				return side.get_width_px() or 0
			end) or 0
			browser.clearTimeout(timer)
			timer = nil
			if wide == 0 then
				was_hidden = true
				local take_out, had_focus = undock, inside.contains(document.activeElement)
				undock = nil
				clear()
				if take_out then take_out() end
				if had_focus then desk.focus() end
				return
			end
			if undock then desk.place() else
				undock = desk.dock(owner_of(), inside, function() return changes.run_untracked(function() return side.get_width_px() or 0 end) end, side.set_wide, was_hidden)
			end
			timer = browser.setTimeout(follow, SETTLED_MS)
		end
		reader = changes.create_change_reader(function() browser.queueMicrotask(look) end)
		-- Once the window is on the desk.
		browser.queueMicrotask(look)
		local closed = options.on_closed
		options.on_closed = function(is_lost)
			is_over = true
			gone.abort()
			browser.clearTimeout(timer)
			local own, take_out = reader, undock
			if own then changes.stop_tracking_reads(own) end
			reader, undock = nil, nil
			clear()
			if take_out then take_out() end
			closed(is_lost)
		end
		return options
	end
end
