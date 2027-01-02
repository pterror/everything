-- Shows a description (ui.page_description) as the page, as ui.window_renderer does in a window: keeps the elements up to date and passes on what is done. Whatever a browser does by itself is left to it.
--
--   showing.new(browser, native, options) -> a Showing. native: what it needs that is written in JavaScript, of which the most is about fields for text:
--       texts(signal) -> update(all), for those that are colored, numbered, helped with, or have tokens (page/edited.js, colored.js, helped.js, tokened.js). select_again(node, field), note(node, field): puts back, or remembers, what is selected in it.
--       take_focus(node, field): the field has asked for it. typed(node, field): its text is that of the element now. when_idle(work): calls it once the browser has time
--     options: root: the element that has the page in it; prefix: what all ids in that begin with; signal: aborted when it's gone. wear(page): puts the style sheet of its look in place, as in browser_client.sheets
--       pictures: as for ui.markup. large, share: as in browser_client.planes. drawn(name): a document, as in browser_client.canvas_document. noted(): something may have changed that is worth keeping
--       bound(key): whether an action that this key is bound to took it; asked for keys that type, before a list uses them
--       menu(x, y): opens another menu where what is there has none of its own; not on fields, links and selected text, whose menus are the browser's
--     showing.settle(): something was done outside of it that may have set a timer, which begins with this
--     showing.keep(): puts into `kept` where one is by now, which only the browser knows: the places in tables, the focus and what is selected in fields. What was kept before is there again at the start
--     showing.open_menu(id, x, y): the menu of the thing with that id, there in the browser's window
local browsers = require("web.browser")
local changes = require("object_store.change_tracking")
local controls = require("ui.control")
local drawns = require("browser_client.canvas_document")
local fields = require("ui.text_field")
local filling_css = require("ui.object_fit_css")
local keeping = require("ui.persistent_state")
local keys = require("browser_client.key_events")
local lists = require("ui.list")
local markup = require("ui.markup")
local matching = require("browser_client.dom_update")
local menus = require("browser_client.menus")
local place_shown = require("browser_client.fragment_visibility")
local planes = require("browser_client.planes")
local ports = require("browser_client.viewport")
local rows = require("browser_client.table_rows")
local key_navigation_steps = require("ui.key_navigation_steps")
local texts = require("unicode.text_operations")
local things = require("ui.page_description")
local tiles = require("browser_client.image_tiles")
local weak = require("web.weak_map")

local M = {}

--: local HTMLElement = browsers.HTMLElement
--: local Table = things.TableElement
--: local Field = fields.Field
--: Written = { node = HTMLElement, thing = things.PageElement }
--: Native = { write = Function({ HTMLElement, String }, {}), put = Function({ browsers.Element, browsers.Element, Optional(browsers.Element) }, {}), keep_selection = Function({ browsers.Element, Function({}, {}) }, {}), draw_over = planes.DrawOver, coalesced = Function({ browsers.PointerEvent }, { List(browsers.PointerEvent) }), when_idle = Function({ Function({}, {}) }, {}),
--:   texts = Function({ browsers.AbortSignal }, { Function({ List(Written) }, {}) }), select_again = Function({ HTMLElement, Field }, {}), note = Function({ HTMLElement, Field }, {}), take_focus = Function({ HTMLElement, Field }, {}), typed = Function({ HTMLElement, Field }, {}) }
--: extends(Native, matching.Native)
--: extends(Native, planes.Native)
--: Options = { root = HTMLElement, prefix = String, signal = browsers.AbortSignal, kept = keeping.UiState, page = Function({}, { things.Page }), wear = Function({ things.Page }, { Boolean }), pictures = Optional(filling_css.GetPictureResource), create_formatted_text_nodes = Optional(markup.CreateFormattedTextNodes), drawn = Function({ String }, { Optional(drawns.Surface) }), large = Function({ String }, { Optional(tiles.Large) }), share = Function({}, { Number }), noted = Optional(Function({}, {})), menu = Optional(Function({ Number, Number }, {})), keep_still = Optional(Function({ Boolean }, {})),
--:   bound = Optional(Function({ controls.Key }, { Boolean })) }
--: is_data_type(Options)
--: extends(Options, markup.FormattedTextPageOptions)
--: Showing = { keep = Function({}, {}), settle = Function({}, {}), open_menu = Function({ String, Number, Number }, {}) }
-- A table on the page. shows, active, asked: as it was described last. first: the first line that was seen before that.
--: Shown = { rows = rows.Rows, el = Table, reader = changes.ChangeReader, shows = Optional(String), asked = Number, active = Optional(String), first = Optional(Number) }
--: Described = { page = things.Page, pieces = List(markup.HtmlNode) }
--: Row = { node = HTMLElement, table = Table, id = String }
-- What was selected and seen in a field for several lines.
--: Left = { value = String, from = Number, to = Number, direction = browsers.SelectionDirection, top = Number, across = Number }
--: Pressed = { node = HTMLElement, box = browsers.DOMRect }

-- What a press on a row can be on without being on something else that is pressed.
local IN_ROWS = { formatted_text = true, group = true, heading = true, link = true, picture = true, text = true } --: is(IN_ROWS, Set(String))
local MOVES = { up = true, down = true, left = true, right = true, page_up = true, page_down = true } --: is(MOVES, Set(String))

-- How it was pressed. A screen reader's press comes without a pointer; those of keys don't get here, as keydown took them.
local function press_of(e)
	--: is(e, browsers.ClickEvent)
	--: returns(controls.PressEvent)
	local device = e.pointerType or "mouse"
	if device == "" then device = e.detail == 0 and "reader" or "mouse" end
	return { x = 0, y = 0, element_width = 0, element_height = 0, press_count = e.detail, is_shift_pressed = e.shiftKey, is_ctrl_pressed = e.ctrlKey or e.metaKey, device = device }
end

-- The active line, and how often it was asked to be in view.
local function asked_of(el)
	--: is(el, Table)
	--: returns(Optional(String), Number)
	local list = el.list_box
	local is = list and list:get_grid_control()
	return is and is.active_item_key, is and is.scroll_request_id or 0
end

local function shows_of(page)
	--: is(page, things.Page)
	--: returns(Optional(String))
	local main = page.main_element
	if main.discriminator == "table" then return main.content_key end
	return nil
end

local function is_other_page(was, now)
	--: is(was, Optional(things.Page)); is(now, things.Page)
	--: returns(Boolean)
	if not was or was.style_sheet ~= now.style_sheet or was.main_element.discriminator ~= now.main_element.discriminator or was.main_element.key ~= now.main_element.key or shows_of(was) ~= shows_of(now) then return true end
	local main = now.main_element
	-- Nothing is there that could stay where it is.
	if main.discriminator == "table" then return main.item_source.count_items() == 0 end
	return false
end

local function is_text(node)
	--: is(node, Optional(browsers.Element))
	--: returns(Boolean)
	return node ~= nil and (node.localName == "input" or node.localName == "textarea")
end

function M.new(browser, native, o)
	--: is(browser, browsers.Window); is(native, Native); is(o, Options)
	--: returns(Showing)
	local document, root, prefix, signal, kept = browser.document, o.root, o.prefix, o.signal, o.kept
	local matcher, port, look_after = matching.new(browser, native), ports.new(browser, root, signal), place_shown.new(browser)
	local origin, asking, timers, is_rtl = matcher.origin, kept:get_item_query_queue(), kept:get_timer_queue(), document.dir == "rtl"
	local function options_of(is_unseen)
		--: is(is_unseen, Boolean)
		--: returns(markup.MarkupOptions)
		return { id_prefix = prefix, get_picture_resource = o.pictures, create_formatted_text_nodes = o.create_formatted_text_nodes, get_document_url = nil, is_picture_tiled = function(name) return o.large(name) ~= nil end, is_canvas_document = function(name) return o.drawn(name) ~= nil end, is_script_document = function(name)
			local one = o.drawn(name)
			return one ~= nil and one.is().role == "document"
		end, get_visible_rows = function() return 1, 0 end, is_unseen = is_unseen }
	end
	local options, unseen, tables = options_of(false), options_of(true), {} --: is(tables, Map(String, Shown))
	local now, is_due, is_updating, is_by_key, timer = nil, false, false, false, nil --: is(now, Optional(things.Page)); is(timer, Optional(browsers.Timer))
	-- What had the focus when it was kept, until it's there or the person goes elsewhere. A line can take a while to come.
	local wanted = kept:get_focus() --: is(wanted, Optional(keeping.SavedFocus))
	-- What had the focus before a field asked for it.
	local before_field = nil --: is(before_field, Optional(HTMLElement))
	local update, settle = function() end, function() end --: is(update, Function({}, {})); is(settle, Function({}, {}))
	local seen = { capture = true, signal = signal } --: is(seen, browsers.AddEventListenerOptions)
	local function soon()
		if is_due then return end
		is_due = true
		browser.queueMicrotask(function() update() end)
	end
	local function done() settle() end
	local reader, update_texts = changes.create_change_reader(soon), native.texts(signal)
	local all_planes = planes.new({ browser = browser, native = native, matcher = matcher, root = root, prefix = prefix, signal = signal, kept = kept, soon = soon, settle = done, large = o.large, share = o.share, pictures = o.pictures })
	local update_drawn = drawns.new({ browser = browser, matcher = matcher, root = root, find = o.drawn, settle = done, signal = signal })
	local function page_now()
		--: returns(things.Page)
		return now or o.page()
	end
	local all_menus = menus.new({ browser = browser, matcher = matcher, root = root, signal = signal, asking = asking, timers = timers, page = page_now, options = options, is_busy = function() return is_updating end, settle = done, other = o.menu })

	local function thing_at(target)
		--: is(target, Optional(browsers.EventTarget))
		--: returns(Optional(things.PageElement))
		local at = origin(target)
		local from = at and at.from
		if from and from.discriminator == "thing" then return from.page_element end
		return nil
	end
	local function range_of(target)
		--: is(target, Optional(browsers.EventTarget))
		--: returns(Optional(things.SliderElement))
		local thing = thing_at(target)
		if thing and thing.discriminator == "range" then return thing end
		return nil
	end

	local function field_of(target)
		--: is(target, Optional(browsers.EventTarget))
		--: returns(Optional(Field))
		local thing = thing_at(target)
		if thing and thing.discriminator == "field" then return thing.text_field end
		return nil
	end
	local function each(selector, act)
		--: is(selector, String); is(act, Function({ HTMLElement }, {}))
		--: returns()
		local all = root.querySelectorAll(selector)
		for i = 0, all.length - 1 do
			local node = browser.HTMLElement.of(all.item(i))
			if node then act(node) end
		end
	end

	-- Tables ------------------------------------------------------------------------------------------------------------------

	local function place_name(id, shows)
		--: is(id, String); is(shows, Optional(String))
		--: returns(String)
		return (texts.strip_prefix(id, prefix) or id) .. " " .. (shows or "")
	end
	-- Where one was in that of what a table shows; nil for its beginning.
	local function kept_place(id, shows)
		--: is(id, String); is(shows, Optional(String))
		--: returns(Optional(rows.Place))
		local at = kept:get_scroll_position(place_name(id, shows))
		local key = at.item_key
		if not key or at.item_index <= 1 then return nil end
		return { id = key, index = at.item_index, top = at.item_offset_px, first = at.item_index }
	end
	-- One that was left at its beginning begins there again, whatever is first by then.
	local function keep_place(id, shows, place)
		--: is(id, String); is(shows, Optional(String)); is(place, Optional(rows.Place))
		--: returns()
		local name = place_name(id, shows)
		if place and place.index > 1 then kept:get_scroll_position(name):set_scroll_anchor({ item_key = place.id, item_index = place.index, item_offset_px = place.top, horizontal_offset_px = nil }) else kept:get_scroll_position(name):set_scroll_anchor({ item_key = nil, item_index = 1, item_offset_px = 0, horizontal_offset_px = nil }) end
		kept:release_scroll_position(name)
	end

	-- before: what comes before its key in its id. place: where it stood.
	local function update_table(node, el, before, place)
		--: is(node, HTMLElement); is(el, Table); is(before, String); is(place, Optional(rows.Place))
		--: returns()
		local id = node.id
		local own = tables[id]
		if not own then
			local shown = rows.new({ browser = browser, matcher = matcher, when_idle = native.when_idle, table = node, port = port, el = el, soon = soon, shown = update_drawn, make = function(key, index, is_unseen)
				local one = tables[id]
				local piece = markup.create_row_from_table(page_now(), one and one.el or el, key, index, is_unseen and unseen or options, before)
				if piece.discriminator == "words" then error("a line is an element", 0) end
				return piece
			end })
			local active, asked = asked_of(el)
			local at = place or kept_place(id, el.content_key)
			tables[id] = { rows = shown, el = el, reader = changes.create_change_reader(soon), shows = el.content_key, asked = asked, active = active, first = at and at.first }
			shown:update(el)
			return shown:go(at)
		end
		local shows = own.shows
		own.el, own.shows, own.first = el, el.content_key, place and place.first
		own.rows:update(el)
		if shows == el.content_key then return own.rows:go(place) end
		keep_place(id, shows, place)
		-- Another list begins where it begins, not at its active line.
		own.active, own.asked = asked_of(el)
		local there = kept_place(id, el.content_key)
		own.rows:go(there)
		if not there then port.to(0) end
	end

	-- The active line of a list has the focus if the list has it, or the table itself while that line isn't there. It's brought into view when that is asked for.
	local function update_active(own, had_focus)
		--: is(own, Shown); is(had_focus, Boolean)
		--: returns()
		local list = own.el.list_box
		if not list then return end
		local is, why = changes.track_reads(own.reader, function() return list:get_grid_control() end)
		--: is(is, Optional(controls.ControlProperties))
		if not is then error(why or "", 0) end
		local active, asked, node = is.active_item_key, is.scroll_request_id or 0, nil --: is(node, Optional(HTMLElement))
		local wants_view = asked ~= own.asked or active ~= own.active
		if active and wants_view then node = own.rows:reveal(active, own.first) elseif active then node = own.rows:node(active) end
		-- It's brought into view once it's here.
		if not wants_view or node or not active then own.asked, own.active, own.first = asked, active, nil end
		own.rows:mark(node)
		local focused, heir = document.activeElement, node or own.rows.table
		if had_focus and not is_text(focused) and heir ~= focused then heir.focus({ preventScroll = true }) end
	end

	-- The table that has that in it, or whose menu has it and is closing.
	local function list_around(node)
		--: is(node, Optional(HTMLElement))
		--: returns(Optional(String))
		local id = all_menus.left_from(node)
		if id then return id end
		local whole = node and node.closest("table")
		return whole and whole.id
	end

	-- Bringing the page up to date --------------------------------------------------------------------------------------------

	local function describe()
		local made, why = changes.track_reads(reader, function()
			local described = o.page()
			local new = { page = described, pieces = markup.create_body_nodes(described, options) } --: is(new, Described)
			return new
		end)
		--: is(made, Optional(Described))
		if not made then error(why or "", 0) end
		local is_other, style = is_other_page(now, made.page), port.node().style
		now = made.page
		-- Otherwise the browser holds on to something, too.
		style.overflowAnchor = "none"
		local let_go = port.hold_still(is_other)
		-- Before another look moves them. The line that was active: what has changed may have made another one that.
		local places, old = {}, {} --: is(places, Map(String, rows.Place)); is(old, List(String))
		for id, own in pairs(tables) do places[id], old[#old + 1] = own.rows:place(own.active), id end
		if o.wear(made.page) then for _, own in pairs(tables) do own.rows:forget_heights() end end
		local y = port.y()
		matcher.match_all(root, made.pieces, nil)
		-- Firefox 160 can go to the beginning of a short page when something in its top goes.
		if port.y() ~= y then port.to(y) end
		each("table", function(node)
			local at = origin(node)
			local from = at and at.from
			if from and from.discriminator == "thing" then
				local thing = from.page_element --: is(thing, things.PageElement)
				if thing.discriminator == "table" then update_table(node, thing, from.id_prefix, places[node.id]) else end
			else end
		end)
		for _, id in ipairs(old) do
			local own = tables[id]
			if own and not document.getElementById(id) then
				own.rows:close()
				changes.stop_tracking_reads(own.reader)
				tables[id] = nil
			end
		end
		let_go()
		port.node().style.overflowAnchor = ""
		look_after()
	end

	local function focus_again()
		local own, focused = wanted, document.activeElement
		if not own then return end
		-- The person was faster.
		if focused and focused ~= root and focused ~= document.body and not focused.matches("[autofocus]") and not tables[focused.id] then
			wanted = nil
			return
		end
		local path = prefix .. own.path
		local node, shown = document.getElementById(path), tables[path]
		if not node then return end
		wanted, is_by_key = nil, own.is_focused_by_keyboard
		local active = shown and shown.active
		local line = shown and active and shown.rows:node(active) or node
		line.focus({ preventScroll = true })
	end

	local function update_fields()
		local written = {} --: is(written, List(Written))
		each("input, textarea, :is(main, section) > :is(p, pre)", function(node)
			local thing = thing_at(node)
			if not thing then return end
			written[#written + 1] = { node = node, thing = thing }
			if thing.discriminator ~= "field" then return end
			local field = thing.text_field
			native.select_again(node, field)
			if not field.is_focus_requested then return end
			field.is_focus_requested = false
			if document.activeElement ~= node then before_field = browser.HTMLElement.of(document.activeElement) end
			native.take_focus(node, field)
		end)
		update_texts(written)
	end
	local function update_dialogs()
		each("dialog", function(node)
			local at, dialog = origin(node), browser.HTMLDialogElement.of(node)
			local from = at and at.from
			if not dialog or not from or from.discriminator ~= "dialog" or from.dialog.is_open == dialog.open then return end
			if from.dialog.is_open then dialog.showModal() else dialog.close() end
		end)
	end

	update = function()
		is_due = false
		if signal.aborted then return end
		is_updating = true
		local focused = document.activeElement
		local list_with_focus = list_around(browser.HTMLElement.of(focused))
		if not now or reader.is_invalidated then describe() end
		all_planes.update()
		update_drawn()
		for _, own in pairs(tables) do own.rows:refresh(own.active) end
		for id, own in pairs(tables) do
			local list = own.el.list_box
			update_active(own, id == list_with_focus or list ~= nil and list.is_focus_requested)
			if list then list.is_focus_requested = false end
		end
		all_menus.update()
		update_fields()
		focus_again()
		-- A field that had the focus is gone. The body has it then, where no key reaches this window.
		if focused and focused ~= document.body and not focused.isConnected and document.activeElement == document.body then
			local heir = before_field
			if heir and heir.isConnected and root.contains(heir) then heir.focus({ preventScroll = true }) else root.focus({ preventScroll = true }) end
		end
		update_dialogs()
		is_updating = false
		local noted = o.noted
		if noted then noted() end
	end
	-- What follows from something that was done, or from time that has passed.
	-- is_down: a button or finger is down in the page. is_still: what keep_still was last told.
	local is_down, is_still, keep_still = false, false, o.keep_still
	local function tell_still()
		local is_now = is_down or all_menus.is_open()
		if is_now == is_still or not keep_still then return end
		is_still = is_now
		keep_still(is_now)
	end
	settle = function()
		tell_still()
		browser.clearTimeout(timer)
		local wait = timers:run_due_timers(browser.performance.now())
		if wait then timer = browser.setTimeout(done, wait) end
		asking:process_queries()
		-- A menu that closes gives the focus back.
		if is_due or all_menus.is_any() then update() end
	end
	-- Drawing can set a timer, and so can an answer of the computer, without anything being pressed. One that is set while they run is seen to there.
	local is_new_timer = false
	timers.on_timer_added = function()
		if is_new_timer then return end
		is_new_timer = true
		browser.queueMicrotask(function()
			is_new_timer = false
			if #timers.unscheduled_timers > 0 and not signal.aborted then settle() end
		end)
	end

	-- What is done with the pointer -------------------------------------------------------------------------------------------

	-- The row that a press there is one on: what is in it can be pressed by itself only if it's a control. A link leads to what the row stands for.
	local function row_at(target)
		--: is(target, Optional(browsers.EventTarget))
		--: returns(Optional(Row))
		local at = origin(target)
		while at do
			local from = at.from
			if from.discriminator == "row" then
				local html_row_node = browser.HTMLElement.of(at.node)
				return html_row_node and { node = html_row_node, table = from.table, id = from.id } or nil
			end
			if from.discriminator ~= "thing" or not IN_ROWS[from.page_element.discriminator] then return nil end
			at = origin(at.node.parentElement)
		end
		return nil
	end
	-- pressed: the button that a press began on, and where it was. What the press took the focus from can move it, and what others do.
	local is_closing, pressed = false, nil --: is(pressed, Optional(Pressed))
	local began_on = nil --: is(began_on, Optional(browsers.Element))
	-- What has presses of its own, also in a line of a list.
	local function is_control(at)
		--: is(at, matching.Origin)
		--: returns(Boolean)
		local from = at.from
		return from.discriminator == "thing" and (from.page_element.discriminator == "button" or from.page_element.discriminator == "range")
	end
	root.listen.pointerdown(function(e)
		if is_updating then return end
		is_by_key, is_down = false, true
		local node = browser.Element.of(e.target)
		began_on = node
		local button = browser.HTMLElement.of(node and node.closest("button"))
		pressed = button and { node = button, box = button.getBoundingClientRect() } or nil
		is_closing = all_menus.pressed(e)
		settle()
	end, seen)
	-- A browser would drag the line instead of moving the slider in it.
	root.listen.dragstart(function(e)
		if not (began_on and range_of(began_on)) then return end
		e.preventDefault()
		e.stopPropagation()
	end, { capture = true, signal = signal })
	-- The click comes after this, and is about what was there until now.
	local function released()
		if not is_down then return end
		browser.setTimeout(function()
			is_down = false
			settle()
		end, 0)
	end
	document.listen.pointerup(released, seen)
	-- Also when the browser begins to scroll or to drag.
	document.listen.pointercancel(released, seen)
	root.listen.mousedown(function(e)
		if is_updating then return end
		local at, row = origin(e.target), row_at(e.target)
		local from = at and at.from
		if is_closing or all_menus.is_held() or from and from.discriminator == "item" and from.item.is_disabled then e.preventDefault()
		elseif at and is_control(at) then
		elseif row and row.table.list_box and (e.shiftKey or e.detail >= 2) then
			-- Shift and a second press would select text.
			e.preventDefault()
			row.node.focus({ preventScroll = true })
		else end
		settle()
	end, seen)
	-- Passes on a click.
	local function click(e)
		--: is(e, browsers.ClickEvent)
		--: returns()
		if is_closing or all_menus.is_held() then
			is_closing = false
			e.preventDefault()
			return e.stopPropagation()
		end
		local node, began = browser.Element.of(e.target), pressed
		if began and node and not began.node.contains(node) and node.contains(began.node) then
			-- The browser gives the click to what is around both places.
			local box = began.box
			if e.clientX >= box.left and e.clientX < box.right and e.clientY >= box.top and e.clientY < box.bottom then return began.node.click() end
		end
		local at, row = origin(node), row_at(node)
		if not at then return end
		local from = at.from
		if row and not is_control(at) then
			-- With these keys, a link is the browser's.
			local is_link, list = from.discriminator == "thing" and from.page_element.discriminator == "link", row.table.list_box
			if is_link and (e.ctrlKey or e.metaKey or e.altKey) then return end
			if is_link then e.preventDefault() end
			local press = list and list:get_row_control(row.id).press
			if press then press(press_of(e)) end
			return
		elseif from.discriminator == "item" then
			-- The menu says whether its submenu is open.
			if from.item.list_submenu_items then e.preventDefault() end
			local is = all_menus.item_at(node)
			local press = is and is.press
			if press then press(press_of(e)) end
			return
		elseif from.discriminator == "thing" then
			local thing = from.page_element --: is(thing, things.PageElement)
			if thing.discriminator == "button" then
				if thing.is_disabled then return end
				local press = thing.press
				if press then press() end
				if not thing.list_menu_items then return end
				-- The browser would open it as well.
				e.preventDefault()
				return all_menus.open(thing, at.node.id, from.id_prefix, nil, nil)
			else end
		else end
		local plane = all_planes.at(node)
		if plane then all_planes.press(plane, e, press_of(e)) end
	end
	root.listen.click(function(e)
		if is_updating then return end
		click(e)
		settle()
	end, seen)

	-- Fields and the focus ----------------------------------------------------------------------------------------------------

	-- The rest of the page follows in the next frame: Firefox brings the caret into view only after this event, and scrolls anywhere if the page is another one by then.
	root.listen.keydown(function(e)
		local node = browser.Element.of(e.target)
		local field = node and node.localName == "input" and field_of(node) or nil
		if node and field and keys.is_typing(keys.key_from_event(e), false, field:is_editable()) then port.uncover(node) end
	end, {})
	-- Sets what a slider stands for.
	local function slide(node, is_dragged)
		--: is(node, Optional(browsers.EventTarget)); is(is_dragged, Boolean)
		--: returns(Boolean)
		local range, input = range_of(node), browser.HTMLInputElement.of(node)
		if range and input then range.set_value(input.valueAsNumber / 100, is_dragged) end
		return range ~= nil
	end
	root.listen.input(function(e)
		local node = browser.HTMLElement.of(e.target)
		if slide(node, true) then return settle() end
		local field = field_of(node)
		if not node or not field or not is_text(node) then return end
		port.uncover(node)
		-- What follows may be a timer, such as that of a search.
		browser.requestAnimationFrame(function() settle() end)
		is_due = true
		native.typed(node, field)
	end, {})
	local left = weak.create() --: is(left, weak.WeakTable(browsers.Element, Left))
	root.listen.focusout(function(e)
		if is_updating then return end
		local node, thing = browser.Element.of(e.target), thing_at(e.target) --: is(thing, Optional(things.PageElement))
		local area = browser.HTMLTextAreaElement.of(e.target)
		if node and area then left.set(node, { value = area.value, from = area.selectionStart, to = area.selectionEnd, direction = area.selectionDirection, top = node.scrollTop, across = node.scrollLeft }) end
		if node then matcher.leave(node) end
		-- Firefox also takes the focus away as it leaves the page, which isn't the person going elsewhere in it.
		if thing and thing.discriminator == "field" then
			local tell = thing.on_editing_ended
			if tell and document.hasFocus() and document.visibilityState == "visible" then tell("left") end
		else end
		settle()
	end, seen)
	root.listen.focusin(function(e)
		if is_updating then return end
		local node, area = browser.Element.of(e.target), browser.HTMLTextAreaElement.of(e.target)
		-- Chrome puts the caret at the start of a field that gets the focus back as a dialog closes.
		local was = node and area and left.get(node) or nil
		if node and area and was and area.selectionEnd == 0 and was.value == area.value then
			area.setSelectionRange(was.from, was.to, was.direction)
			node.scrollTop, node.scrollLeft = was.top, was.across
		end
		local heard, at = {}, origin(node) --: is(heard, List(controls.ControlProperties))
		if node and node.localName == "figure" then
			local plane = all_planes.at(node)
			if plane then heard[#heard + 1] = plane.el.plane_view:get_control(plane.el) end
		end
		local from, list = at and at.from, nil --: is(list, Optional(lists.ListBox))
		if from and from.discriminator == "row" then list = from.table.list_box elseif from and from.discriminator == "thing" then
			local thing = from.page_element --: is(thing, things.PageElement)
			if thing.discriminator == "table" then list = thing.list_box else end
		else end
		if list then heard[#heard + 1] = list:get_grid_control() end
		local item = all_menus.item_at(node)
		if item then heard[#heard + 1] = item end
		for _, is in ipairs(heard) do
			local tell = is.on_focus_change
			if tell then tell({ is_focused = true, is_by_keyboard = is_by_key }) end
		end
		settle()
	end, seen)
	-- What the browser shows already is taken back; the description says whether it is so.
	root.listen.change(function(e)
		if is_updating then return end
		if slide(browser.Element.of(e.target), false) then return settle() end
		local at, input = origin(e.target), browser.HTMLInputElement.of(e.target)
		local from = at and at.from
		if from and from.discriminator == "one" then
			from.choice_element.set_selected_key(from.key)
			reader.on_invalidated(reader)
		elseif from and from.discriminator == "thing" then
			local thing, choice = from.page_element, browser.HTMLSelectElement.of(e.target) --: is(thing, things.PageElement)
			if thing.discriminator == "check" then
				local set, was = thing.set_checked, thing.checked_state == "true"
				if input then
					local checked = input.checked
					input.checked = was
					set(checked)
				end
			elseif thing.discriminator == "one_of" then
				local set, was = thing.set_selected_key, thing.selected_key or ""
				if choice then
					local value = choice.value
					choice.value = was
					set(value)
				end
			else end
		else end
		settle()
	end, seen)
	root.listen.toggle(function(e)
		if is_updating then return end
		local thing, details = thing_at(e.target), browser.HTMLDetailsElement.of(e.target) --: is(thing, Optional(things.PageElement))
		if thing and thing.discriminator == "unfold" then
			local set, was = thing.set_open, thing.is_open
			if details and details.open ~= was then set(details.open) end
		else end
		settle()
	end, seen)
	root.listen.cancel(function(e)
		if is_updating then return end
		local at = origin(e.target)
		local from = at and at.from
		if from and from.discriminator == "dialog" then
			e.preventDefault()
			from.dialog.close()
		else end
		settle()
	end, seen)

	-- Where a text is only read, that begins editing. The browser has selected the word by then.
	root.listen.dblclick(function(e)
		local node, area = browser.Element.of(e.target), browser.HTMLTextAreaElement.of(e.target)
		local field = field_of(node)
		local opens = field and not field:is_editable() and field.try_begin_editing
		if not area or not opens or not opens() then return end
		area.setSelectionRange(area.selectionStart, area.selectionStart, "none")
		settle()
	end, seen)

	-- Keys --------------------------------------------------------------------------------------------------------------------

	-- How many items further the key goes in that table.
	local function steps_of(id, el, name)
		--: is(id, String); is(el, Table); is(name, String)
		--: returns(Optional(Number))
		local own, list = tables[id], el.list_box
		if not own or not list or not MOVES[name] then return nil end
		local active, index = list:get_grid_control().active_item_key, 0
		if active then index = el.item_source.find_index_of(active) or 0 end
		return key_navigation_steps.find_item_delta(name, own.rows:across(), is_rtl, own.rows:seen(), index, el.item_source.count_items())
	end
	-- Whether it was taken here; and if not, whether nothing around it is asked any more, either.
	local function press_on(node, thing, before, key)
		--: is(node, HTMLElement); is(thing, things.PageElement); is(before, String); is(key, controls.Key)
		--: returns(Boolean, Boolean)
		local name = key.key_name or ""
		if thing.discriminator == "field" then
			local tell, field = thing.on_editing_ended, thing.text_field
			if tell and (name == "escape" or name == "enter" and not field:is_multiline() and not key.is_repeat) then
				tell(name == "escape" and "escape" or "enter")
				return true, true
			end
			return false, keys.is_typing(key, field:is_multiline(), field:is_editable())
		elseif thing.discriminator == "table" then
			local list, by = thing.list_box, steps_of(node.id, thing, name)
			local is = list and list:get_grid_control()
			local hear = is and is.on_key
			if not is or not hear then return false, false end
			-- A key that types and that an action is bound to is the action's, as in a window: Space plays the chosen audio file instead of choosing it again. Not in a table of cells, which keeps its keys, nor in a dialog.
			local keeps, bound = is.should_capture_key, o.bound
			if bound and key.text and not key.is_ctrl_pressed and not key.is_alt_pressed and not key.is_super_pressed and not (keeps and keeps(key)) and not node.closest("dialog") and bound(key) then return true, true end
			-- Enter with Shift or Ctrl opens what is chosen elsewhere, if an action is bound to that; the list itself only knows Enter.
			if bound and name == "enter" and (key.is_shift_pressed or key.is_ctrl_pressed) and not key.is_repeat and not node.closest("dialog") and bound(key) then return true, true end
			if not by then return hear(key), false end
			return hear({ item_delta = by, compute_item_delta_from = function() return steps_of(node.id, thing, name) end, key_name = key.key_name, text = key.text, is_shift_pressed = key.is_shift_pressed, is_ctrl_pressed = key.is_ctrl_pressed, is_alt_pressed = key.is_alt_pressed, is_super_pressed = key.is_super_pressed, is_repeat = key.is_repeat, time_ms = key.time_ms }), false
		elseif thing.discriminator == "plane" then
			if all_planes.key({ node = node, el = thing }, key) then return true, true end
			return false, not key.is_ctrl_pressed and not key.is_alt_pressed and not key.is_super_pressed and all_planes.has_way(node, name)
		elseif thing.discriminator == "range" then
			return false, MOVES[name] or name == "home" or name == "end"
		elseif thing.discriminator == "button" then
			if thing.list_menu_items and not thing.is_disabled and (name == "up" or name == "down") then return all_menus.button_key(thing, node.id, before, key), true end
		else end
		if name == "enter" or name == "space" then return key.is_repeat, true end
		return false, false
	end
	-- The shortcut of a button anywhere in the page. Also taken if the button is off: a browser would undo in a field that somebody was in before.
	local function shortcut(key)
		--: is(key, controls.Key)
		--: returns(Boolean)
		local name, is_known = (key.is_ctrl_pressed and "ctrl+" or "") .. (key.is_alt_pressed and "alt+" or "") .. (key.is_shift_pressed and "shift+" or "") .. (key.is_super_pressed and "super+" or "") .. (key.key_name or ""), false
		local modal_dialog_or_root = root.querySelector("dialog:modal") or root --: is(modal_dialog_or_root, browsers.Element)
		local all = modal_dialog_or_root.querySelectorAll("[aria-keyshortcuts]")
		for i = 0, all.length - 1 do
			local thing = thing_at(all.item(i)) --: is(thing, Optional(things.PageElement))
			if thing and thing.discriminator == "button" then
				local press, is_on, has = thing.press, not thing.is_disabled, false
				for _, one in ipairs(thing.shortcuts or {}) do has = has or one == name end
				if has and is_on then
					if press then press() end
					return true
				end
				is_known = is_known or has
			else end
		end
		return is_known
	end
	-- Hands a key to what has the focus, and on to what is around that. Whether anybody took it.
	local function press_key(target, key)
		--: is(target, Optional(browsers.EventTarget)); is(key, controls.Key)
		--: returns(Boolean)
		local node = browser.Element.of(target)
		local inside = node and node.closest("menu")
		if inside then
			local menu = all_menus.menu_at(inside)
			local hear = menu and menu:get_menu_control().on_key
			return hear ~= nil and hear(key)
		end
		local at = origin(target)
		while at do
			local from = at.from
			if from.discriminator == "thing" then
				local html_node = browser.HTMLElement.of(at.node)
				if html_node then
					local takes, ends = press_on(html_node, from.page_element, from.id_prefix, key)
					if takes or ends then return takes end
				end
			else end
			at = origin(at.node.parentElement)
		end
		return shortcut(key)
	end
	root.listen.keydown(function(e)
		if is_updating then return end
		is_by_key = true
		-- A press leaves a caret in the text. If that text is gone since, Firefox takes the focus from the line at an arrow key that nobody uses.
		local selection, at = browser.getSelection(), origin(e.target)
		if at and at.from.discriminator == "row" and selection and selection.isCollapsed then selection.removeAllRanges() end
		if not e.isComposing and press_key(e.target, keys.key_from_event(e)) then e.preventDefault() end
		settle()
	end, seen)

	update()
	settle()
	local noted = o.noted
	if noted then
		root.listen.scroll(function() noted() end, { capture = true, passive = true, signal = signal })
		document.listen.selectionchange(function() noted() end, { signal = signal })
	end
	local function goes_elsewhere() wanted = nil end
	root.listen.pointerdown(goes_elsewhere, seen)
	root.listen.keydown(goes_elsewhere, seen)

	return { keep = function()
		for id, own in pairs(tables) do keep_place(id, own.shows, own.rows:place(own.active)) end
		all_planes.keep()
		local node, path = document.activeElement, nil --: is(path, Optional(String))
		-- A line stands for its list, which says itself which one is active.
		local whole = node and node.localName == "tr" and node.closest("table") or node
		if whole then path = texts.strip_prefix(whole.id, prefix) end
		-- While the window hasn't the focus, the page still says who has it there.
		if not wanted and root.contains(node) then kept:set_focus(path ~= "" and path or nil, is_by_key) end
		each("input, textarea", function(one)
			local field = field_of(one)
			if field then native.note(one, field) end
		end)
	end, settle = function() settle() end, open_menu = function(id, x, y)
		local at = origin(document.getElementById(id))
		local from = at and at.from
		if from and from.discriminator == "thing" then all_menus.open(from.page_element, id, from.id_prefix, x, y) else end
	end }
end

return M
