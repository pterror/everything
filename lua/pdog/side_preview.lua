-- The preview beside what a folder's window shows: what is chosen there, shown by its own Way (pdog.embedded_viewer). Hidden, it does nothing.
--
--   side_preview(formatted_text_view_constructor, options) -> what preview_beside of pdog.presentation returns for the options
--   One chosen thing fills it. Up to MOST of them are each shown like that, side by side or below each other, whichever keeps them nearer to square; of more, the view's tiles are shown
--   instead (way.Several). Below either: how many they are, what the view says of them together, and the actions that the menu has for them, as buttons.
local changes = require("object_store.change_tracking")
local elements = require("ui.elements")
local json = require("web.json")
local keeping = require("ui.persistent_state")
local many = require("pdog.large_selection")
local formatted_text_view = require("ui.formatted_text_view")
local nested = require("pdog.embedded_viewer")
local arranging = require("pdog.list_sorting")
local things = require("ui.page_description")
local way = require("pdog.viewer")
local presentations = require("pdog.presentation")
local shown = require("ui.window_renderer")
local thing = require("pdog.resource")
local timers = require("ui.timer")
local controls = require("ui.control")

--: local Thing = thing.Resource

-- What is chosen has to stay so for this long until it's opened (ms), so that moving through a folder with the arrow keys opens nothing on the way.
local SETTLED_MS = 120
-- Logical pixels. EDGE: how wide what is dragged between the two is.
local LEAST, EDGE = 80, 7
-- The name, in what a window remembers (presentation.REMEMBERED), of what it grew by for a preview.
local GREW = "preview_grew"
-- So many chosen things are each shown by their Way; more are shown as tiles.
local MOST = 4
-- Of several things: how much of the height what is said below their previews may take.
local MOST_BELOW = 0.5
-- One that is shown: at: its address. why: why it couldn't be opened, as a fragment.
--: Current = {
--:   at = String,
--:   one = nested.Nested,
--:   why = Optional(String),
--: }
-- What is said of several chosen things, as it was when they had last stayed the same for SETTLED_MS.
--: Facts = {
--:   count = Number,
--:   summed = arranging.Summed,
--:   actions = List(presentations.Offer),
--: }

local function line(list, w, h, args, status) list:fill(status.is_hovered and w / 2 - 1.5 or w / 2 - 0.5, 0, status.is_hovered and 3 or 1, h, args[1] or 0) end
--: is(line, elements.DrawFunction)

local FULL = { measure_intrinsic_widths = function() return 0, 0 end, place_children = function(children, room)
	for i = 1, children.count do
		children.get_child(i):measure(room.width, room.height)
		children.get_child(i):set_position(0, 0)
	end
	return room.width, room.height or 0
end } --: is(FULL, elements.LayoutManager)
-- The last child is at the lower edge: as high as it needs if is_tight is false, and MOST_BELOW of the height if it's true or if it needs more, which too_high() is then told.
-- The others share the rest in a grid of cells that are as near to square as it goes.
local function split(is_tight, too_high)
	--: is(is_tight, Boolean); is(too_high, Function({}, {}))
	--: returns(elements.LayoutManager)
	local own = { measure_intrinsic_widths = function() return 0, 0 end, place_children = function(children, room)
		local w, h, count = room.width, room.height or 0, children.count - 1
		local below, most = children.get_child(children.count), math.floor((room.height or 0) * MOST_BELOW)
		local low = most
		if not is_tight then
			local _, needed = below:measure(w, nil)
			if needed > most then too_high() else low = needed end
		end
		below:measure(w, low)
		below:set_position(0, h - low)
		local high = math.max(0, h - low)
		local columns = math.max(1, math.min(count, math.floor(math.sqrt(count * w / math.max(high, 1)) + 0.5)))
		local lines = math.ceil(count / columns)
		local cell_w, cell_h = math.floor(w / columns), math.floor(high / lines)
		for i = 1, count do
			local column = (i - 1) % columns
			children.get_child(i):measure(cell_w, cell_h)
			children.get_child(i):set_position((room.is_right_to_left and columns - 1 - column or column) * cell_w, math.floor((i - 1) / columns) * cell_h)
		end
		return w, h
	end } --: is(own, elements.LayoutManager)
	return own
end
local EMPTY = { discriminator = "group", layout_manager = FULL, children = {} } --: is(EMPTY, elements.Element)

return function(formatted_text_view_constructor, o)
	--: is(formatted_text_view_constructor, formatted_text_view.CreateFormattedTextView); is(o, presentations.SidePreviewContext)
	local options, side, noted = o.main_window_options, o.preview_panel, changes.create_change_log()
	local all_timers = options.ui_state:get_timer_queue()
	local dragged = nil --: is(dragged, Optional(Number))
	-- currents: those that are shown, in the order of what is chosen. currents_at: their addresses, each followed by a line break.
	local currents, currents_at = {}, "" --: is(currents, List(Current))
	-- wanted: what is chosen now, and is shown soon.
	local wanted, wanted_at, waiting = {}, "", nil --: is(wanted, List(Thing)); is(waiting, Optional(timers.Timer))
	-- Whether what is said below several previews needs more room than it gets, so that it scrolls. Until the chosen things are others.
	local is_tight = false
	local says = "" --: is(says, String)
	local function tell(text)
		--: is(text, String)
		--: returns()
		if text == says then return end
		says = text
		noted:record_change("says")
	end
	local function follow()
		waiting = nil
		if wanted_at == currents_at then return end
		-- What stays chosen stays open.
		local before, all = {}, {} --: is(before, Map(String, Current)); is(all, List(Current))
		for _, each in ipairs(currents) do before[each.at] = each end
		local new = {} --: is(new, List({ thing = Thing, own = Current }))
		for _, one in ipairs(wanted) do
			local there = before[one.address]
			if there then
				before[one.address], all[#all + 1] = nil, there
			else
				local own = { at = one.address, one = nested.new({ formatted_text_view_constructor = formatted_text_view_constructor, person = o.person, is_quiet = true, window = o.window, close = o.close }), why = nil } --: is(own, Current)
				new[#new + 1], all[#all + 1] = { thing = one, own = own }, own
			end
		end
		currents, currents_at = all, wanted_at
		for _, gone in pairs(before) do gone.one.close(false) end
		noted:record_change("current")
		for _, each in ipairs(new) do
			local own = each.own
			o.open(each.thing, own.one.presentation, function(is_open, why)
				if is_open then return end
				own.why = why
				noted:record_change("current")
			end)
		end
	end
	local function want(all)
		--: is(all, List(Thing))
		--: returns()
		local ats = {} --: is(ats, List(String))
		for i, one in ipairs(all) do ats[i] = one.address .. "\n" end
		local at = table.concat(ats)
		wanted = all
		if at == wanted_at then return end
		wanted_at = at
		if is_tight then
			is_tight = false
			noted:record_change("tight")
		end
		if waiting then all_timers:cancel_timer(waiting) end
		waiting = all_timers:schedule_after(SETTLED_MS, follow)
	end
	-- What is said of several: made again SETTLED_MS after anything of it was different, as moving through a folder with Shift and the arrow keys changes it at each step.
	local facts, facts_due = nil, nil --: is(facts, Optional(Facts)); is(facts_due, Optional(timers.Timer))
	-- The one that the page was last made of, for the pictures of its tiles.
	local several_shown = nil --: is(several_shown, Optional(way.Several))
	local function gather()
		facts_due = nil
		local ask = side.get_width_px() and side.several
		local several = ask and ask()
		facts = several and { count = several.count, summed = several.summed(), actions = o.actions() } or nil
		noted:record_change("facts")
	end
	local function gather_soon()
		if facts_due then all_timers:cancel_timer(facts_due) end
		facts_due = all_timers:schedule_after(SETTLED_MS, gather)
	end

	-- The window grows by the width of the preview, and gives that back afterwards if nobody has changed its size.
	-- What it grew by is the window's (GREW in options.remembered: w: how wide it was then; by: of that, what it grew by; false: nothing), not this folder's: the next folder
	-- that is shown in the window has it too, so that a preview there takes that room instead of more, and hiding one gives it back.
	local was_shown = side.get_width_px() ~= nil
	local function grown()
		--: returns(Optional({ w = Number, by = Number }))
		local kept = options.saved_presentation_state[GREW]
		if type(kept) == "table" and kept.discriminator == "object" then
			local w, by = kept.fields.w, kept.fields.by
			if type(w) == "number" and type(by) == "number" then return { w = w, by = by } end
		else end
		return nil
	end
	local function resize(by)
		--: is(by, Number)
		--: returns()
		local window = o.window()
		if not window then return end
		local before_w, before_h = window.size()
		local last = grown()
		local has_room = last ~= nil and math.abs(last.w - before_w) <= 1
		if by > 0 and has_room then return end
		if last then options.remember(GREW, false) end
		if by < 0 then
			if not last or not has_room then return end
			by = -last.by
		end
		window.move_and_resize(function(room)
			local w = by < 0 and before_w + by or math.max(before_w, math.min(before_w + by, room.width))
			if w == before_w then return nil end
			if by > 0 then options.remember(GREW, { discriminator = "object", fields = { w = w, by = w - before_w } }) end
			return { x = by > 0 and math.min(0, math.max(room.x, room.x + room.width - w)) or 0, y = 0, width = w, height = before_h }
		end, function() end)
	end

	-- is_whole: everything is always seen, and it's as high as that takes; else it scrolls in the room it gets.
	local function page(is_whole)
		--: is(is_whole, Boolean)
		--: returns(things.Page)
		noted:record_read("says")
		noted:record_read("facts")
		local ask = side.get_width_px() and side.several
		local several = ask and ask() or nil
		if not is_whole then several_shown = several end
		if not several then return { title = "", style_sheet = options.get_theme().unknown, header_elements = {}, main_element = { discriminator = "text", key = "says", text = says } } end
		local look, now = several.look, facts
		local children = {} --: is(children, List(things.PageElement))
		local function whole()
			--: returns(things.Page)
			local all = { discriminator = "group", key = "several", style_rule = look.several, children = children } --: is(all, things.PageElement)
			return { title = "", style_sheet = look, header_elements = is_whole and { all } or {}, main_element = is_whole and { discriminator = "text", key = "nothing", text = "" } or all }
		end
		local create_tiles = several.tiles
		if not is_whole and several.count > MOST and create_tiles then children[1] = create_tiles() end
		local said = { { discriminator = "text", key = "count", style_rule = look.count, text = json.serialize_number(several.count) .. " items" } } --: is(said, List(things.PageElement))
		-- Until it has stayed the same for a moment, only how many they are is said.
		if not now or now.count ~= several.count then
			children[#children + 1] = { discriminator = "group", key = "facts", style_rule = look.facts, children = said }
			return whole()
		end
		local summed = now.summed
		if summed.kinds ~= "" then said[#said + 1] = { discriminator = "text", key = "kinds", style_rule = look.kinds, text = summed.kinds } end
		for i, line in ipairs(summed.lines) do
			said[#said + 1] = { discriminator = "group", key = "fact " .. i, style_rule = look.fact, children = { { discriminator = "text", key = "label", style_rule = look.fact_label, text = line.label }, { discriminator = "text", key = "text", style_rule = look.fact_text, text = line.text } } }
		end
		children[#children + 1] = { discriminator = "group", key = "facts", style_rule = look.facts, children = said }
		local unread = summed.unread
		if #unread > 0 then
			children[#children + 1] = { discriminator = "group", key = "unread", style_rule = look.unread, children = { { discriminator = "text", key = "count", style_rule = look.fact_label, text = #unread == 1 and "1 file not read" or json.serialize_number(#unread) .. " files not read" },
				{ discriminator = "button", key = "read", style_rule = look.action, text = "Read all", press = function() several.read(unread) end } } }
		end
		local buttons = {} --: is(buttons, List(things.PageElement))
		for i, one in ipairs(now.actions) do
			local id = one.id
			buttons[i] = { discriminator = "button", key = "do " .. id, style_rule = look.action, state_names = one.is_destructive and { "destructive" } or nil, text = one.label, press = function() o.run(id) end }
		end
		if #buttons > 0 then children[#children + 1] = { discriminator = "group", key = "actions", style_rule = look.actions, accessible_name = "Actions", children = buttons } end
		return whole()
	end
	-- Below several previews, where all of it has room. Another one than what scrolls, as that is never asked how high it would be.
	local ground_whole = shown.new({ user_preferences = o.person, ui_state = keeping.new(nil), get_page = function() return page(true) end })
	local NEEDED = split(false, function()
		all_timers:schedule_after(0, function()
			if is_tight then return end
			is_tight = true
			noted:record_change("tight")
		end)
	end)
	local TIGHT = split(true, function() end)
	local ground = shown.new({ user_preferences = o.person, ui_state = keeping.new(nil), get_page = function() return page(false) end, find_picture = function(name)
		local several = several_shown
		return several and several.pictures(name)
	end, get_document_view = function(name)
		local several = several_shown
		if not several then error("there is no document " .. name, 0) end
		return several.documents(name)
	end })
	local function pane()
		--: returns(elements.Element)
		noted:record_read("current")
		noted:record_read("tight")
		local chosen = o.contained_items.list_selected_resources()
		-- Asked also for what it reads: this is described again when something of the chosen things is different.
		local several = side.several and side.several() or nil
		local count = several and several.count or many.count(chosen)
		want(count <= MOST and chosen or {})
		if count ~= 1 then tell(count == 0 and "Select an item to preview it" or json.serialize_number(count) .. " items") end
		if count > 1 or facts then gather_soon() end
		local says_part = elements.create_part("says", ground)
		if #currents == 0 then return { discriminator = "group", layout_manager = FULL, clip_border = { border_width_px = 0, corner_radius_px = 0 }, children = { says_part } } end
		local children = {} --: is(children, List(elements.Element))
		for i, each in ipairs(currents) do
			local inside = each.one.element()
			if #currents == 1 then
				if each.why then tell(each.why) elseif count == 1 then tell("") end
				return { discriminator = "group", layout_manager = FULL, clip_border = { border_width_px = 0, corner_radius_px = 0 }, children = { inside or says_part } }
			end
			children[i] = { discriminator = "group", layout_manager = FULL, clip_border = { border_width_px = 0, corner_radius_px = 0 }, children = { inside or EMPTY } }
		end
		children[#children + 1] = is_tight and says_part or elements.create_part("says_whole", ground_whole)
		return { discriminator = "group", layout_manager = is_tight and TIGHT or NEEDED, children = children }
	end
	local function width_in(w)
		--: is(w, Number)
		--: returns(Number)
		return math.floor(math.max(math.min(LEAST, w / 2), math.min(dragged or side.get_width_px() or 0, w - EDGE - math.min(LEAST, w / 2))))
	end
	local arrange = { measure_intrinsic_widths = function() return 0, 0 end, place_children = function(children, room)
		local w, h, wide = room.width, room.height or 0, 0
		local content, edge, preview = children.get_child(1), children.count > 1 and children.get_child(2) or nil, children.count > 2 and children.get_child(3) or nil
		if edge and preview then
			wide = width_in(w)
			preview:measure(wide, h)
			preview:set_position(room.is_right_to_left and 0 or w - wide, 0)
			edge:measure(EDGE, h)
			edge:set_position(room.is_right_to_left and wide or w - wide - EDGE, 0)
			wide = wide + EDGE
		end
		content:measure(w - wide, h)
		content:set_position(room.is_right_to_left and wide or 0, 0)
		return w, h
	end } --: is(arrange, elements.LayoutManager)
	-- Another one for another width, as only that has it arranged again.
	local function arrange_now()
		--: returns(elements.LayoutManager)
		return { measure_intrinsic_widths = arrange.measure_intrinsic_widths, place_children = arrange.place_children }
	end
	local held_x = 0
	-- Its own box moves along while it's dragged, so the pointer is where that is now, and as far from its left edge as it was pressed.
	local function drag(d)
		--: is(d, controls.DragEvent)
		--: returns()
		local window = o.window()
		if not window then return end
		if d.is_start then held_x = d.x end
		local box = window.box(function(path) return path:match("[^/]*$") == "side_preview_edge" end)
		if not box then return end
		local w, x = (window.size()), box.x + d.x - held_x
		local wide = math.floor(math.max(LEAST, math.min(w - EDGE - LEAST, o.person.is_right_to_left and x or w - x - EDGE)) + 0.5)
		if d.is_end then
			dragged = nil
			if not d.is_start then side.set_wide(wide) end
		else dragged = wide end
		noted:record_change("wide")
	end
	local function around(root)
		--: is(root, Function({ String }, { elements.Element }))
		--: returns(Function({ String }, { elements.Element }))
		local content = elements.create_part("content", root)
		content.key = nil
		return function()
			noted:record_read("wide")
			local wide = side.get_width_px()
			if (wide ~= nil) ~= was_shown then
				was_shown = wide ~= nil
				all_timers:schedule_after(0, function() resize(wide or -1) end)
			end
			local children = { content } --: is(children, List(elements.Element))
			if wide then
				children[2] = { discriminator = "group", key = "side_preview_edge", layout_manager = FULL, control = { role = "separator", name = "Width of the preview", cursor_shape = "col_resize", should_preserve_focus = true, on_drag = drag }, children = { { discriminator = "drawing", width = 0, height = 0, draw = line, draw_arguments = { options.get_theme().colors.border_color } } } }
				children[3] = elements.create_part("side_preview", pane)
			elseif #currents > 0 or wanted_at ~= "" then
				wanted, wanted_at = {}, ""
				if waiting then all_timers:cancel_timer(waiting) end
				waiting = all_timers:schedule_after(0, follow)
			end
			return { discriminator = "group", layout_manager = arrange_now(), children = children }
		end
	end
	local out = nested.route(options, function()
		local all = {} --: is(all, List(nested.Nested))
		for i, each in ipairs(currents) do all[i] = each.one end
		return all
	end)
	out.around = { root = around, is_part = function(path)
		local last = path:match("[^/]*$")
		return last == "side_preview" or last == "side_preview_edge"
	end }
	return out
end
