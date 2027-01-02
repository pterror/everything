-- How the windows of things are shown in a page (pdog.presentation): each is an `article`, and browser_client.window_layout has their places.
-- The tabs of a window are articles of their own, of which the desk shows one; the others stay in the page, hidden, and go on with what they do by themselves.
--
--   presentation.new(browser, bridge, shared) -> a Shown (browser_client.javascript_modules). bridge: what it needs that is still written in JavaScript
local backdrops = require("browser_client.backdrop")
local bars = require("browser_client.bar")
local bindings = require("ui.input_bindings")
local browsers = require("web.browser")
local changes = require("object_store.change_tracking")
local color_dialog = require("browser_client.color_dialog")
local copying = require("browser_client.copying")
local desks = require("browser_client.window_layout")
local fonts = require("browser_client.fonts")
local controls = require("ui.control")
local keys = require("browser_client.key_events")
local looks = require("ui.style_sheets")
local markings = require("ui.marking_menu")
local offering = require("browser_client.drag_and_copy")
local palettes = require("browser_client.palette")
local parts = require("browser_client.javascript_modules")
local pictures_of = require("browser_client.remote_images")
local pixel_images = require("draw.pixel_image")
local presentations = require("pdog.presentation")
local selections = require("window.data_exchange")
local side_previews = require("browser_client.side_preview")
local sheets = require("browser_client.sheets")
local showing = require("browser_client.dom_renderer")
local styles = require("browser_client.presentation_styles")
local things = require("ui.page_description")
local tiled = require("browser_client.image_tiles")
local transfer = require("browser_client.data_transfer")
local ways = require("pdog.viewer")
--: local window_states = require("pdog.window_states")

local M = {}

--: local Window = presentations.Window

-- Logical pixels: how far a pointer moves before it is a drag (as in browser_client.planes); the size of new windows.
local SLOP, FIRST_W, FIRST_H = 4, 640, 480
-- How long after something was done it's saved.
local SAVE_MS = 300
-- The attribute of a window's element that has the window's id on the desk.
local OWNER = "data-window"

-- The path of an element of a window by its id, which begins with the prefix of the window: undoes ui.markup's id_of. nil: it isn't one
local function path_of(browser, id)
	--: is(browser, browsers.Window); is(id, String)
	--: returns(Optional(String))
	local rest = id:match("^w%d+:(.*)$")
	if not rest then return nil end
	local out = {} --: is(out, List(String))
	for part in (rest .. "/"):gmatch("([^/]*)/") do
		-- As in ui.element_tree: a key can have a "/" itself.
		out[#out + 1] = part == "%" and "" or (browser.decodeURIComponent((part:gsub("%+", " "))):gsub("%%", "%%25"):gsub("/", "%%2F"):gsub("#", "%%23"))
	end
	return table.concat(out, "/")
end

local function picture_in(view, name)
	--: is(view, ways.View); is(name, String)
	--: returns(Optional(pixel_images.PixelImage))
	local pictures, large = view.pictures, view.find_large_image
	local own = pictures and pictures(name) or nil
	if own then return own end
	local seen = pictures_of.find_displayed_image(large and large(name) or nil)
	return seen and seen.picture or nil
end
local function large_in(view, name)
	--: is(view, ways.View); is(name, String)
	--: returns(Optional(tiled.Large))
	local large = view.find_large_image
	local seen = pictures_of.find_displayed_image(large and large(name) or nil)
	return seen and seen.large or nil
end

local function pixels(length)
	--: is(length, Number)
	--: returns(String)
	return math.floor(length + 0.5) .. "px"
end

-- How far a wheel or touchpad turns for one press of what is bound to it (CSS pixels), as in a window.
local WHEEL_STEP = 60

function M.new(browser, bridge, shared)
	--: is(browser, browsers.Window); is(bridge, parts.Bridge); is(shared, parts.Shared)
	--: returns(parts.Shown)
	local document = browser.document
	local own_sheet = browser.CSSStyleSheet.new()
	own_sheet.replaceSync(styles.CSS)
	document.adoptedStyleSheets.push(own_sheet)
	-- The states for which the settings can have another appearance. In a page, a window takes nothing away from the ones below it.
	local window_state_changes, window_state_by_window_id = changes.create_change_log(), {} --: is(window_state_by_window_id, Map(String, window_states.State))
	local desk = desks.new(browser, shared.activated, function(window_overlap)
		--: is(window_overlap, desks.WindowOverlap)
		local id, names = window_overlap.window_id, {} --: is(names, List(String))
		if window_overlap.is_inactive then names[#names + 1] = "unfocused" end
		if window_overlap.is_over_another_window then names[#names + 1] = "over_window" end
		local key, known_state = table.concat(names, " "), window_state_by_window_id[id]
		if (known_state and known_state.key or "") == key then return end
		window_state_by_window_id[id] = { names = names, is_unfocused = window_overlap.is_inactive, is_over = window_overlap.is_over_another_window, holes = {}, key = key }
		window_state_changes:record_change(id)
	end)
	local function get_window_state(id)
		--: is(id, String)
		--: returns(window_states.State)
		window_state_changes:record_read(id)
		return window_state_by_window_id[id] or { names = {}, is_unfocused = false, is_over = false, holes = {}, key = "" }
	end
	local bar, put_backdrop = bars.new(bridge.picture_of), backdrops.new(browser)
	-- copied: what was copied here last, as long as nothing else was. Browsers only tell what is on the clipboard when somebody pastes with their own keys or menu. pasted: what is being pasted right now.
	local copied = nil --: is(copied, Optional(selections.DataSource))
	local pasted = nil --: is(pasted, Optional(selections.DataOffer))
	local function on_clipboard()
		--: returns(Optional(selections.DataOffer))
		if pasted then return pasted end
		return copied and selections.create_local_offer(copied, function(run) browser.queueMicrotask(run) end) or nil
	end
	local function set_copied(offered)
		--: is(offered, Optional(selections.DataSource))
		--: returns()
		local before = copied
		copied = offered
		local ended = before and before.on_offer_ended
		if ended then ended("replaced") end
	end
	document.listen.copy(function() set_copied(nil) end)
	document.listen.cut(function() set_copied(nil) end)
	-- Dropped beside what takes it, a file would be opened instead of the page.
	local function refuse(e)
		--: is(e, browsers.DragEvent)
		--: returns()
		local data = e.dataTransfer
		if e.defaultPrevented or not data then return end
		for _, mime in ipairs(data.types) do
			if mime == transfer.FILES then
				e.preventDefault()
				data.dropEffect = "none"
			end
		end
	end
	-- A press beside the windows would give the focus to <body>, where no key reaches the active one. The way out of a frame, such as that of a PDF, which keeps all keys.
	document.listen.mousedown(function(e)
		local target, focused = browser.Element.of(e.target), document.activeElement
		if not target or not target.matches("html, body, .desk") then return end
		e.preventDefault()
		if not focused or focused == document.body or focused.matches("div[role=document]") then desk.focus() end
	end)
	document.listen.dragover(refuse)
	document.listen.drop(refuse)
	-- open_as, for what it opens in a window that is there.
	local open_here = nil --: is(open_here, Optional(Function({ parts.Named, presentations.WindowOptions, Optional(Boolean) }, { Optional(Window), Optional(String) })))
	-- What the next window is called, as the interface for all presentations has no word for it.
	local next_named = nil --: is(next_named, Optional(parts.Named))
	local count = 0

	-- How many tabs each window on the desk has, by its id.
	local tabs_in = {} --: is(tabs_in, Map(String, Number))
	-- instead: the window `named.id` is there already, and shows this from now on (Window.replace, Window.add).
	local function open_as(named, options, instead)
		--: is(named, parts.Named); is(options, presentations.WindowOptions); is(instead, Optional(Boolean))
		--: returns(Optional(Window), Optional(String))
		count = count + 1
		-- id: of the window on the desk; what is docked in one goes with it.
		local docked = named.docked
		local id = docked and docked.owner or named.id
		local view, passing, prefix = options.view, options.passing, "w" .. count .. ":"
		local gone = browser.AbortController.new()
		local signal = gone.signal
		local root, title = document.createElement("article"), options.title
		root.tabIndex = -1
		root.setAttribute("aria-label", title)
		if not docked then root.setAttribute(OWNER, id) end
		-- What the menu has now, and the ui.chooser whose panel is open.
		local items = {} --: is(items, List(things.MenuItem))
		local chooser = nil --: is(chooser, Optional(String))
		local chooser_noted = changes.create_change_log()
		local function open_chooser(which)
			--: is(which, Optional(String))
			--: returns()
			chooser = which
			local button = nil --: is(button, Optional(browsers.HTMLElement))
			-- As ui.markup writes the key into an id.
			if which then button = browser.HTMLElement.of(root.querySelector('[id$="/' .. ("chooser " .. which):gsub(" ", "+") .. '"]')) end
			if button then
				local box = button.getBoundingClientRect()
				root.style.setProperty("--panel-x", pixels(box.left))
				root.style.setProperty("--panel-y", pixels(math.max(8, math.min(box.bottom + 4, browser.innerHeight / 2))))
			end
			chooser_noted:record_change("open")
		end
		-- The pointer that is on the bar, where it went down, and whether it moves the window.
		local on_bar = nil --: is(on_bar, Optional(browsers.PointerEvent))
		local moves = false

		-- The keys of held bindings that are down in this view. key: the key that was pressed, for those.
		local holding = bindings.create_held_keys()
		local function press(name, is_in_text, text, is_unused, key)
			--: is(name, String); is(is_in_text, Boolean); is(text, Optional(String)); is(is_unused, Optional(Boolean)); is(key, Optional(controls.Key))
			--: returns(Boolean)
			return options.press(name, is_in_text, { is_button_pressed = false, text = text, is_fallback_pass = is_unused, held_keys = key and holding or nil, key_name = key and key.key_name, is_repeat = key and key.is_repeat })
		end
		-- The release comes to the document, also when the focus has left this view meanwhile.
		-- settled: what was set going by a key that is held or let go begins, as browser_client.dom_renderer has had its turn before.
		local settled = function() end --: is(settled, Function({}, {}))
		document.listen.keyup(function(e)
			bindings.release_keys(holding, keys.key_from_event(e).key_name)
			settled()
		end, { capture = true, signal = signal })
		browser.listen.blur(function()
			bindings.release_keys(holding, nil)
			settled()
		end, { signal = signal })
		-- What ends the offer of a field, if one is offered.
		local function offered()
			--: returns(Optional(Function({}, {})))
			for _, one in ipairs(options.controls()) do if one.id == "typed" then return one.offer_ends end end
			return nil
		end
		local function inside(x, y)
			--: is(x, Number); is(y, Number)
			--: returns(Number, Number)
			local box = root.getBoundingClientRect()
			return x - box.left, y - box.top
		end
		-- The paths of what lies there, from the inside out.
		local function at(x, y)
			--: is(x, Number); is(y, Number)
			--: returns(List(String))
			local box, out = root.getBoundingClientRect(), {} --: is(out, List(String))
			local node = document.elementFromPoint(box.left + x, box.top + y)
			while node and root.contains(node) do
				local path = path_of(browser, node.id)
				if path then out[#out + 1] = path end
				node = node.parentElement
			end
			return out
		end

		local close = nil --: is(close, Optional(Function({ Boolean }, {})))
		local function close_it() if close then close(false) end end

		local function page()
			--: returns(things.Page)
			local own, seen = options.page(), options.get_theme()
			local sheet = bars.with_rules(own.style_sheet, seen)
			local function rule(name)
				--: is(name, String)
				--: returns(Optional(looks.StyleRule))
				return sheet[name]
			end
			chooser_noted:record_read("open")
			local made = bar.of({ tabs_above = shared.tabs_above(), title = title, above = named.above(), controls = options.controls(), seen = seen, rule = rule, opened = chooser, open_chooser = open_chooser, close = not docked and close_it or nil, menu = function() return items end })
			local main, side = own.main_element, own.sidebar
			local dialogs, top = {}, { made.group } --: is(dialogs, List(things.DialogElement)); is(top, List(things.PageElement))
			for _, one in ipairs(own.dialogs or {}) do dialogs[#dialogs + 1] = one end
			for _, one in ipairs(made.panels) do dialogs[#dialogs + 1] = one end
			for _, one in ipairs(own.header_elements) do top[#top + 1] = one end
			if main.discriminator == "field" then
				local field = main.text_field
				local difference = nil --: is(difference, Optional(parts.Difference))
				if field:is_multiline() then difference = bridge.difference(field) end
				if difference then
					side = bars.changes(difference, function(line)
						local node = browser.HTMLElement.of(root.querySelector("main > textarea, section > textarea"))
						if node then bridge.show_line(node, line) end
					end, rule)
				end
				-- What can never be changed is a text, and no field.
				if not field:is_editable() and not field.try_begin_editing then main = bridge.read_only(main) end
			else end
			local out = { title = own.title, style_sheet = sheet, header_elements = top, main_element = main, sidebar = side, dialogs = dialogs, list_menu_items = own.list_menu_items } --: is_whole(out, things.Page)
			return out
		end

		-- The room and the buttons that were fitted last, and which of them were left out.
		local fitted = ""
		-- Leaves out the buttons that would need a second line, as the menu with all actions has them, too.
		local function fit()
			local row = document.getElementById(prefix .. "bar/" .. bars.BUTTONS)
			if not row then return end
			local all, width = {}, row.clientWidth --: is(all, List(browsers.HTMLElement))
			for i = 0, row.children.length - 1 do
				local one = browser.HTMLElement.of(row.children.item(i))
				if one then all[#all + 1] = one end
			end
			local function state()
				--: returns(String)
				local out = { tostring(width) } --: is(out, List(String))
				for _, one in ipairs(all) do out[#out + 1] = one.style.getPropertyValue("display") .. (one.textContent or "") end
				return table.concat(out, "\n")
			end
			if state() == fitted then return end
			for _, one in ipairs(all) do one.style.removeProperty("display") end
			-- Those with a sign aren't as high as those with a text.
			local first, over = all[1], {} --: is(over, List(browsers.HTMLElement))
			local below = first and first.offsetTop + first.offsetHeight or 0
			for _, one in ipairs(all) do if one.offsetTop >= below then over[#over + 1] = one end end
			for _, one in ipairs(over) do one.style.setProperty("display", "none") end
			fitted = state()
		end
		local watching = browser.ResizeObserver.new(fit)
		watching.observe(root)
		signal.listen.abort(function() watching.disconnect() end)

		local remembered = options.saved_presentation_state.place
		local known = nil --: is(known, Optional(desks.At))
		if type(remembered) == "table" and remembered.discriminator == "object" then
			local x, y = remembered.fields.x, remembered.fields.y
			if type(x) == "number" and type(y) == "number" then known = { x = x, y = y, is_filling = remembered.fields.is_filling == true } end
		else end
		local first = options.initial_size or { width = FIRST_W, height = FIRST_H }
		local function entry_of()
			--: returns(desks.Entry)
			local there = instead and desk.show(id, root) or nil
			if there then return there end
			if not docked then return desk.add(id, root, first.width, first.height, known) end
			docked.inside.replaceChildren(root)
			return { root = root, keep = function() end, moved = function() end, y = 0, is_shown = true }
		end
		local entry = entry_of()
		if not docked then tabs_in[id] = (tabs_in[id] or 0) + 1 end
		local function moved()
			local one = not docked and desk.stands(id) or nil
			if one then options.remember("place", { discriminator = "object", fields = { x = one.x, y = one.y, is_filling = one.is_filling } }) end
		end
		entry.moved = moved
		-- Outside of the panel of a chooser is its backdrop, which belongs to it.
		root.listen.click(function(e)
			local target = browser.Element.of(e.target)
			if not chooser or not target or not browser.HTMLDialogElement.of(e.target) then return end
			local box = target.getBoundingClientRect()
			if e.clientX < box.left or e.clientX > box.right or e.clientY < box.top or e.clientY > box.bottom then open_chooser(nil) end
		end, { signal = signal })

		local pictures = view.pictures
		local put_on = sheets.new(browser, bridge.addressed(function(name) return pictures and pictures(name) or nil end), root)
		local timer = nil --: is(timer, Optional(browsers.Timer))
		-- Lists find what is typed. As in a window of the desktop, what is bound to typing comes before that, so this has to hear of it first.
		root.listen.keydown(function(e)
			local target, key = browser.Element.of(e.target), keys.key_from_event(e)
			if e.isComposing or not target or bridge.is_text(target) or target.closest("menu, dialog, button") then return end
			for _, one in ipairs(bindings.list_inputs_from_key_event(key)) do
				if one == "character" and press(one, false, key.text) then
					e.preventDefault()
					e.stopImmediatePropagation()
				end
			end
		end, { capture = true, signal = signal })
		local shown = showing.new(browser, bridge.native, { create_formatted_text_nodes = bridge.formatted_text_converter, root = root, prefix = prefix, signal = signal, kept = options.ui_state, page = page, wear = function(now)
			local seen, is_paper, style = options.get_theme(), view.is_paper == true, root.style
			fonts.apply_font_styles(style, seen.font, seen.code_font)
			style.setProperty("--edge", is_paper and looks.format_hex_color(seen.line) or "transparent")
			put_backdrop(style, "backdrop", is_paper and seen.backdrop.window or {}, seen.window)
			put_backdrop(style, "marking", seen.backdrop.marking, seen.marking_opacity)
			put_backdrop(style, "panel", seen.backdrop.panel, seen.panel_opacity)
			style.setProperty("--round", seen.corner_radii_px.window .. "px")
			root.classList.toggle("clear", not is_paper or seen.window == 0)
			return put_on(now)
		end, pictures = bridge.addressed(function(name) return bar.pictures(name) or picture_in(view, name) end), large = function(name) return large_in(view, name) end, drawn = function(name) return bridge.document_in(view, name) end, share = function() return 1 end, bound = function(key)
			for _, one in ipairs(bindings.list_inputs_from_key_event(key)) do if press(one, false, key.text, nil, key) then return true end end
			return false
		end, noted = function()
			fit()
			if timer then return end
			timer = browser.setTimeout(function()
				timer = nil
				entry.keep()
				options.on_user_interaction()
			end, SAVE_MS)
		end, menu = function(x, y)
			local own_x, own_y = inside(x, y)
			options.press("right:down", false, { pointer_x = own_x, pointer_y = own_y, is_button_pressed = false })
		end, keep_still = function(is_still)
			local keep = view.set_automatic_movement_paused
			if keep then keep(is_still) end
		end })
		entry.keep = shown.keep
		settled = shown.settle

		close = function(is_lost)
			if signal.aborted then return end
			shown.keep()
			gone.abort()
			browser.clearTimeout(timer)
			local was_active, left = false, (tabs_in[id] or 1) - 1
			if docked then root.remove()
			elseif left > 0 then
				-- Another tab of the window is shown by then (pdog.tabs).
				tabs_in[id] = left
				root.remove()
			else
				tabs_in[id] = nil
				was_active = desk.remove(id)
			end
			options.on_closed(is_lost)
			desk.place()
			if not was_active then return end
			desk.focus()
			shared.activated(desk.active())
		end
		if not docked then root.focus({ preventScroll = true }) end
		options.on_focused()
		browser.queueMicrotask(function() if not signal.aborted and desk.active() == id then shared.activated(id) end end)

		-- The wheel over the content, where bindings come before scrolling, as in a window. Not with Ctrl, which is the browser's zoom.
		local turned, is_turn_taken = 0, false
		root.listen.wheel(function(e)
			local target = browser.Element.of(e.target)
			if e.defaultPrevented or e.ctrlKey or e.metaKey or e.shiftKey or not target or target.closest("header, menu, dialog") then return end
			local by = e.deltaY / (e.deltaMode == 0 and WHEEL_STEP or 1)
			if by == 0 then return end
			local name = by < 0 and "wheel:up" or "wheel:down"
			if #(shared.bindings.bindings_by_input["thing " .. name] or {}) == 0 then return end
			if turned * by < 0 then turned = 0 end
			turned = turned + by
			if math.abs(turned) >= 1 then
				-- One notch of a wheel comes as one event, and browsers differ in how far it goes.
				turned = 0
				local x, y = inside(e.clientX, e.clientY)
				is_turn_taken = options.press(name, false, { pointer_x = x, pointer_y = y, is_button_pressed = false })
				settled()
			end
			if is_turn_taken then e.preventDefault() end
		end, { passive = false, signal = signal })
		-- The bar, but nothing in it that does something itself.
		local function is_bar(e)
			--: is(e, browsers.MouseEvent)
			--: returns(Boolean)
			local target = browser.Element.of(e.target)
			return target ~= nil and not target.closest("a, button, input, menu") and target.closest("article > header") ~= nil
		end
		root.listen.pointerdown(function(e)
			desk.activate(id)
			local ends, target = offered(), browser.Element.of(e.target)
			if ends and target and bridge.is_text(target) and target.closest("article > header") then press("typed:click", false) elseif ends then ends() end
			if e.button == 0 and not desk.is_single() and is_bar(e) then on_bar, moves = e, false end
		end, { signal = signal })
		-- Once the finger is lifted, as it can also scroll to what is wanted.
		root.listen.click(function(e)
			local x, y = inside(e.clientX, e.clientY)
			local target = browser.Element.of(e.target)
			if not target or target.closest("article > header, menu") or not options.handle_pick_click(at(x, y)) then return end
			e.preventDefault()
			e.stopImmediatePropagation()
		end, { capture = true, signal = signal })
		-- A fast pointer has left the window by the first time that it says so.
		document.listen.pointermove(function(e)
			local from = on_bar
			if not from or from.pointerId ~= e.pointerId or moves then return end
			local across, down = e.clientX - from.clientX, e.clientY - from.clientY
			if across * across + down * down < SLOP * SLOP then return end
			local x, y = inside(from.clientX, from.clientY)
			moves = options.press("handle:drag", false, { pointer_x = x, pointer_y = y, is_button_pressed = false, control_id = "handle" })
			if moves then desk.drag(e) end
		end, { signal = signal })
		local function let_go() on_bar = nil end
		document.listen.pointerup(let_go, { capture = true, signal = signal })
		document.listen.pointercancel(let_go, { capture = true, signal = signal })
		root.listen.dblclick(function(e) if is_bar(e) then desk.fill(id) end end, { signal = signal })
		-- As ui.input's types: a text that is only read has fewer keys. It can also be moved through and copied with the browser's.
		local function types(e, key)
			--: is(e, browsers.KeyboardEvent); is(key, controls.Key)
			--: returns(Boolean)
			if not bridge.is_text(e.target) then return false end
			return not bridge.is_read_only(e.target) or key.key_name == "delete" or key.key_name == "backspace" or keys.is_typing(key, true, false)
		end
		-- After what has the focus had its turn, as browser_client.dom_renderer listens first.
		root.listen.keydown(function(e)
			if e.defaultPrevented or e.isComposing then return end
			local key = keys.key_from_event(e)
			local name = bindings.input_from_key_event(key)
			-- It closes the dialog, which the browser does.
			if key.key_name == "escape" and root.querySelector("dialog:modal") then return end
			local is_in_text, selected = types(e, key), browser.getSelection()
			-- What is selected is the browser's to copy, and it says itself what is pasted.
			if name == "ctrl+v" or name == "ctrl+c" and not (selected and selected.isCollapsed) then return end
			-- Only a held binding can have a key that changes others.
			local own = key.key_name
			if bindings.is_modifier(key) and own then
				if not key.is_repeat then press(own, is_in_text, nil, nil, key) end
				return settled()
			end
			for _, one in ipairs(bindings.list_inputs_from_key_event(key)) do
				if press(one, is_in_text, key.text, nil, key) then
					settled()
					return e.preventDefault()
				end
			end
		end, { capture = true, signal = signal })
		-- After what has the focus.
		root.listen.keydown(function(e)
			local key = keys.key_from_event(e)
			if e.isComposing or bindings.is_modifier(key) then return end
			local ends, is_in_text = offered(), types(e, key)
			if not e.defaultPrevented then
				for _, one in ipairs(bindings.list_inputs_from_key_event(key)) do
					if press(one, is_in_text, key.text, true) then
						e.preventDefault()
						break
					end
				end
			end
			if ends then ends() end
		end, { signal = signal })

		local function take(given)
			--: is(given, selections.DataOffer)
			--: returns()
			passing.on_drop_or_paste(given)
			passing.on_drag_over_changed(false, false)
		end
		-- The browser tells what has the selected text, which can be outside of the window that has the focus.
		document.listen.paste(function(e)
			local data, focused = e.clipboardData, document.activeElement
			local is_focused = focused ~= nil and focused ~= document.body
			if not data or not root.contains(is_focused and focused or browser.Element.of(e.target)) then return end
			pasted = transfer.given_of(browser, data, nil)
			if press("ctrl+v", bridge.is_text(e.target)) then e.preventDefault() end
			pasted = nil
		end, { signal = signal })
		local function under(e)
			--: is(e, browsers.DragEvent)
			--: returns()
			local x, y = inside(e.clientX, e.clientY)
			if passing.on_drag_moved then passing.on_drag_moved(at(x, y), x, y) end
		end
		local dragged_data_source = nil --: is(dragged_data_source, Optional(selections.DataSource))
		root.listen.dragstart(function(e)
			local data, selected = e.dataTransfer, browser.getSelection()
			-- Not a text that is selected.
			if not data or not browser.Element.of(e.target) or not (selected and selected.isCollapsed) then return end
			local x, y = inside(e.clientX, e.clientY)
			local offered = passing.find_draggable_content(at(x, y))
			if not offered then return end
			dragged_data_source = offered
			data.effectAllowed = "all"
			-- The browser gives other programs the address only of a link that is dragged itself.
			local row = browser.Element.of(e.target)
			local link = row and browser.HTMLAnchorElement.of(row.querySelector("a[href]"))
			if link then data.setData("text/uri-list", link.href) end
			for _, mime in ipairs(offered.media_types) do
				if mime:find("/x-", 1, true) or mime == offering.DOWNLOAD then offered.provide_data(mime, function(text) if text then data.setData(mime, text) end end) end
			end
		end, { signal = signal })
		root.listen.dragend(function()
			local on_offer_ended = dragged_data_source and dragged_data_source.on_offer_ended
			dragged_data_source = nil
			if on_offer_ended then on_offer_ended("canceled") end
		end, { signal = signal })
		root.listen.dragover(function(e)
			local data = e.dataTransfer
			if not data then return end
			local given = transfer.given_of(browser, data, e)
			-- Over what isn't a folder; otherwise takes() says it.
			data.dropEffect = given.media_types[transfer.FILES] and "copy" or "move"
			-- What is accepted depends on what is under the pointer.
			under(e)
			if not passing.find_accepted_media_type(given, true) then return passing.on_drag_over_changed(false, true) end
			e.preventDefault()
			passing.on_drag_over_changed(true, true)
		end, { signal = signal })
		root.listen.dragleave(function(e) if not root.contains(browser.Element.of(e.relatedTarget)) then passing.on_drag_over_changed(false, false) end end, { signal = signal })
		root.listen.drop(function(e)
			local data = e.dataTransfer
			if not data then return end
			local given = transfer.given_of(browser, data, e)
			under(e)
			if not passing.find_accepted_media_type(given, true) then return passing.on_drag_over_changed(false, false) end
			e.preventDefault()
			desk.activate(id)
			take(given)
		end, { signal = signal })

		local tools = {} --: is(tools, List(presentations.Tool))
		if named.takes_files then
			tools[1] = { id = "upload", run = function()
				transfer.pick(browser, function(given)
					if passing.on_drag_moved then passing.on_drag_moved({}, 0, 0) end
					take(given)
				end)
			end }
		end
		-- Something else in this window: what the desk shows there from now on.
		local function open_beside(new)
			--: is(new, presentations.WindowOptions)
			--: returns(Optional(Window), Optional(String))
			local open_again = open_here
			if signal.aborted or not open_again then return nil, "the window was closed." end
			-- What it was named as is the name of this window from now on, for what asked for the name before.
			local now = next_named or named
			next_named, now.id = nil, id
			-- Before the element in front is hidden, where nothing has a scroll position.
			entry.keep()
			return open_again({ docked = nil, id = id, above = function() return now.above() end, takes_files = now.takes_files }, new, true)
		end
		-- What is docked in a window goes with what it's docked to.
		local replace = not docked and function(new)
			--: is(new, presentations.WindowOptions)
			local window, why = open_beside(new)
			if not window then return nil, why end
			gone.abort()
			browser.clearTimeout(timer)
			tabs_in[id] = (tabs_in[id] or 1) - 1
			root.remove()
			options.on_closed(false)
			return window, nil
		end or nil
		local function come()
			if signal.aborted or entry.root == root then return end
			entry.keep()
			desk.show(id, root)
			entry.keep, entry.moved = shown.keep, moved
			if desk.active() ~= id then return end
			root.focus({ preventScroll = true })
			shared.activated(id)
		end
		-- The middle button on an item, as in a window.
		root.listen.mouseup(function(e)
			local target = browser.Element.of(e.target)
			if e.button ~= 1 or not target or target.closest("article > header, menu, dialog") then return end
			local x, y = inside(e.clientX, e.clientY)
			if options.press("item:middle", false, { pointer_x = x, pointer_y = y, is_button_pressed = false }) then e.preventDefault() end
		end, { signal = signal })
		return { state = function() return get_window_state(id) end, replace = replace, open_tab = not docked and open_beside or nil, come = not docked and come or nil, is_active_tab = function() return docked ~= nil or entry.root == root end, close = docked and docked.close or close_it, forget = function() end, switch_to_window = function() desk.activate(id) end, request_activation = function() desk.activate(id) end, set_title = function(now)
			title = now
			root.setAttribute("aria-label", title)
		end, size = function()
			if docked then return root.clientWidth, root.clientHeight end
			local one = desk.stands(id)
			return one and one.width or 0, one and one.height or 0
		end,
			-- The person says how large windows are here, and not what is in them.
			move_and_resize = function(_, cannot) cannot() end,
			copy = function(offered)
				if not copying.write_to_clipboard(browser, offered, true) then shared.log("The browser didn't allow copying.") end
				set_copied(offered)
			end, read_clipboard = function(hear) hear(on_clipboard()) end, clipboard = on_clipboard, open_chooser = open_chooser, list_element_paths_at = at, box = function(is_it)
				local nodes = root.querySelectorAll("[id]")
				for i = 0, nodes.length - 1 do
					local node = nodes.item(i)
					local path = node and path_of(browser, node.id)
					if node and path and is_it(path) then
						local box = node.getBoundingClientRect()
						local x, y = inside(box.left, box.top)
						return { x = x, y = y, width = box.width, height = box.height }
					end
				end
				return nil
			end, open_menu = function(x, y, _, in_slots, others, chosen)
				local out, slots = {}, {} --: is(out, List(things.MenuItem)); is(slots, List(Number))
				local function add(one, slot)
					--: is(one, markings.MarkingMenuItem); is(slot, Number)
					--: returns()
					out[#out + 1] = { state_names = one.is_destructive and { "destructive" } or nil, key = one.id, text = one.label, press = function() chosen("run", one.id, slot) end }
				end
				for slot in pairs(in_slots) do slots[#slots + 1] = slot end
				table.sort(slots)
				for _, slot in ipairs(slots) do
					local one = in_slots[slot]
					if one then add(one, slot) end
				end
				for _, one in ipairs(others) do add(one, 0) end
				items = out
				local box = root.getBoundingClientRect()
				shown.open_menu(prefix .. "bar/menu", box.left + x, box.top + y)
			end, hide_controls = function() return false end, move = function() return on_bar ~= nil and desk.move(id, on_bar) end,
			-- The browser says itself when something is dragged.
			drag = function() return false end, presentation_actions = tools }, nil
	end
	open_here = open_as
	local function open(options)
		--: is(options, presentations.WindowOptions)
		--: returns(Optional(Window), Optional(String))
		local named = next_named or { docked = nil, id = "", above = function() return {} end, takes_files = false } --: is(named, parts.Named)
		next_named = nil
		return open_as(named, options)
	end
	local preview_beside = side_previews({ browser = browser, desk = desk, owner = function()
		local named = next_named
		return function() return named and named.id or "" end
	end, open = function(named, options) return open_as(named, options, nil) end })

	return { colors = color_dialog.new(browser), own = { preview_beside = preview_beside, REMEMBERED = { "place" }, open = open, open_palette = function(options) return palettes.open(browser, bridge, put_backdrop, shared.bindings, shared.log, options) end },
		activate = desk.activate, active = desk.active, is_single = desk.is_single, name = function(named) next_named = named end, owner_of = function(node)
			local root = node.closest("article[" .. OWNER .. "]")
			return root and root.getAttribute(OWNER) or nil
		end }
end

return M
