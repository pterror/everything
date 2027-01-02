-- Shows a list of things as tiles with previews or as a list with columns, sorted and filtered: the view of a folder, and of every other list. What kind of list it is, and what is in it, comes
-- from the Way that uses it; this file knows neither folders nor where things come from.
--
--   list_view.new(o, around, feed) -> Shown. o: blank: an empty picture. draw_table(table, options): a small drawing of a table's first rows; nil: not supported here.
--       item_list_scroll_bar_width_rem: what the renderer leaves free for the scroll bar beside the rows, but not beside their column headers
--       search: finding and replacing in files (pdog.finding_in_files); nil: not supported here
--       values: what is read from inside files for their columns (files.file_property_cache), for a Way that lists files; nil: nothing is
--       most_read(): to sort by what is inside files, more files than this are only read when the person asks for it ("read_all")
--     feed: what the Way says of its list:
--       kind: as pdog.list_sorting has it. Its sort, filter and layout are the settings' for lists of this kind (pdog.theme's lists), written by the window (way.Around's arrange). at_of(key): the address of the thing with this key. key_of(thing): the key of a thing of this list; nil: its name is. sample(keys): a list that stands for many things (way.Manys); nil: things are there anyway
--       reload(done): reads everything again; done(nil), or done(why). ask(): something may have changed
--       control(key): something to press on the row of this item, such as what plays it: a sign of SIGNS, what it's called, and what a press does, which neither chooses nor opens the item.
--         It's seen while the pointer is over the row, the row is chosen, or it's on (is_on); nil: this row has none. is_going: what it controls runs now. Over a
--         row's picture in the list layout, the control is then seen only while the pointer is over the row, and a small mark on the picture otherwise; there
--         it isn't seen for a chosen row either, so that the picture is
--       sign(key): a small sign before the name of this item that says how it stands, such as changed in its repository: text: one character. label: the same for who can't
--         see it. state: the state by which the look colors it; nil: this item has none
--       is_next_or_previous_target(key): as pdog.sorted_filtered_list's new takes it; nil: nothing here is one
--       progress(key): how far something has come with this item, from 0 to 1, shown on its row; seek(share, is_dragged): the person wants it elsewhere; nil: nothing goes on
--       find(key, got): got(the thing with a key that isn't directly in the list, as those of the squares that are in others), or got(nil); nil: there are none
--       measured: what the things take up with all that they contain (pdog.folder_size_measurement), for a kind with parts that are `measured`. It's asked to measure once such a part is shown or sorted by; nil: nothing is
--       stays_at_beginning: a view that shows the beginning of the list goes on showing it when rows come before the first, as in a list whose rows change places by themselves.
--         Else what is seen stays where it is, and what comes before it is above
--   Has: what the list has now. supply: as pdog.list_sorting has it. thing(key): made when it's asked for, so ask again rather than keep many
--   Shown:
--     view: the way.View. Hand it on once came() was called
--     came(has, trouble): this is all there is now. trouble: why it couldn't be read, with a `has` of nothing
--     changed(keys): in the `has` that came last, these are different, new or gone
--     is_closed()
--     order: what is shown, in the order it's shown in: count(), key_at(i), index_of(key), find_next_or_previous_target_key(key, step_direction)
--     how() -> the sort and the filter that it's shown with now, as pdog.list_sorting has them: copies
--     redraw(key): its row is drawn again, where it is; for what a Way shows of a thing that isn't in the supply
--     follow_list_order_changes(heard): heard() each time what is shown, or its order, may be different
--   What a change costs is in pdog.sorted_filtered_list; rows are made for what is seen.
local arranged = require("pdog.sorted_filtered_list")
local arranging = require("pdog.list_sorting")
local bindings = require("ui.input_bindings")
local pixel_images = require("draw.pixel_image")
local file_property_cache = require("files.file_property_cache")
local changes = require("object_store.change_tracking")
local choosers = require("ui.chooser")
local controls = require("ui.control")

local elements = require("ui.elements")
local invoking = require("actions.action")
local json = require("web.json")
local editors = require("text.editor")
local full_bar_value_trackers = require("pdog.full_bar_value_tracker")
local keeping = require("ui.persistent_state")
local listed = require("pdog.folder_snapshot")
local lists = require("ui.list")
local measuring = require("pdog.folder_size_measurement")
local looks = require("ui.style_sheets")
local percent = require("web.percent_encoding")
local seens = require("pdog.theme")
local shown = require("ui.window_renderer")
local squares = require("pdog.treemap")
local tables = require("tables.table")
local thing = require("pdog.resource")
local things = require("ui.page_description")
local toolbars = require("ui.toolbar")
local way = require("pdog.viewer")

local M = {}

--: local Json = json.Json
--: local Thing = thing.Resource
-- key: the name for its state in `kept`. size: of the letters. high: the height. Both in logical pixels
--: Small = {
--:   person = elements.UserPreferences,
--:   kept = keeping.UiState,
--:   key = String,
--:   size = Number,
--:   height_px = Number,
--:   get_theme = Function({}, { seens.Theme }),
--: }
--: extends(Small, way.Drawing)
--: Options = {
--:   search = Optional(Function({ way.ViewerContext, way.Files, Optional(Json), Function({}, {}) }, { way.Searching })),
--:   blank = pixel_images.PixelImage,
--:   create_full_bar_value_tracker = Function({ Function({}, { List(String) }), Function({ String, String }, { Optional(OneOf(String, Number)) }) }, { full_bar_value_trackers.FullBarValueTracker }),
--:   item_list_scroll_bar_width_rem = Number,
--:   draw_table = Optional(Function({ tables.Table, Small }, { shown.DocumentView })),
--:   values = Optional(file_property_cache.FilePropertyCache),
--:   most_read = Optional(Function({}, { Number })),
--: }
--: is_data_type(Options); extends(Options, full_bar_value_trackers.FullBarValueTrackerConstructorDependency)
local Feed = {} --: is_interface(Feed)
Feed.kind = {} --: is_interface_field(Feed.kind, arranging.Kind)
function Feed.at_of(list_item_key)
	--: is(list_item_key, String)
	--: returns(String)
end
Feed.key_of = {} --: is_interface_field(Feed.key_of, Optional(Function({ Thing }, { String })))
Feed.sample = {} --: is_interface_field(Feed.sample, Optional(Function({ List(String) }, { List(Thing) })))
function Feed.reload(on_reload_finished)
	--: is(on_reload_finished, Function({ Optional(String) }, {}))
	--: returns()
end
function Feed.ask()
	--: returns()
end
Feed.stays_at_beginning = {} --: is_interface_field(Feed.stays_at_beginning, Optional(Boolean))
Feed.measured = {} --: is_interface_field(Feed.measured, Optional(measuring.Measured))
Feed.find = {} --: is_interface_field(Feed.find, Optional(Function({ String, Function({ Optional(Thing) }, {}) }, {})))
Feed.control = {} --: is_interface_field(Feed.control, Optional(Function({ String }, { Optional(RowControl) })))
Feed.is_next_or_previous_target = {} --: is_interface_field(Feed.is_next_or_previous_target, Optional(Function({ String }, { Boolean })))
Feed.progress = {} --: is_interface_field(Feed.progress, Optional(Function({ String }, { Optional(RowProgress) })))
Feed.sign = {} --: is_interface_field(Feed.sign, Optional(Function({ String }, { Optional(RowSign) })))
--: RowSign = { text = String, label = String, state = String }
--: RowControl = {
--:   sign = String,
--:   label = String,
--:   is_on = Boolean,
--:   is_going = Boolean,
--:   press = Function({}, {}),
--: }
--: is_data_type(RowControl)
--: RowProgress = {
--:   share = Number,
--:   seek = Function({ Number, Boolean }, {}),
--:   wave = Optional(toolbars.Waveform),
--:   live = Optional(Function({}, { Number })),
--: }
--: is_data_type(RowProgress)
--: Said = {
--:   sort = Map(String, String),
--:   filter = Map(String, String),
--:   layout = Map(String, String),
--: }
--: Has = {
--:   supply = arranging.Supply,
--:   thing = Function({ String }, { Optional(Thing) }),
--: }
--: is_data_type(Has)
--: Order = {
--:   count = Function({}, { Number }),
--:   key_at = Function({ Number }, { Optional(String) }),
--:   index_of = Function({ String }, { Optional(Number) }),
--:   find_next_or_previous_target_key = Function({ String, Number }, { Optional(String) }),
--: }
--: extends(Order, arranged.NextOrPreviousTargetFinder)
--: Shown = {
--:   view = way.View,
--:   came = Function({ Has, Optional(String) }, {}),
--:   changed = Function({ List(String) }, {}),
--:   is_closed = Function({}, { Boolean }),
--:   order = Order,
--:   follow_list_order_changes = Function({ Function({}, {}) }, {}),
--:   how = Function({}, { Map(String, String), Map(String, String) }),
--:   redraw = Function({ String }, {}),
--: }

-- Logical pixels.
local WIDE, HIGH, CELLS = 760, 540, 8.5
-- What the matches in files need, so that a line of code usually fits beside its number and several files are visible.
local SEARCH_WIDE, SEARCH_HIGH = 1000, 800
local NONE = {} --: is(NONE, looks.StyleRule)
-- How wide a character in a square is on average, in sizes of the usual text: the look writes them at 0.6875 of that, and a character is about half as wide as high.
local SQUARE_LETTER = 0.6875 * 0.55
-- HELD: not dropped yet. AWAY: it would go into a folder that is here, but keeps its space, as otherwise that folder would move away from the pointer.
local ON, GOING = { "on" }, { "on", "going" } --: is(ON, List(String)); is(GOING, List(String))
local OVER, CUT, HELD, AWAY, NO_STATES = { "over" }, { "cut" }, { "held" }, { "away" }, {} --: is(HELD, List(String)); is(AWAY, List(String)); is(OVER, List(String)); is(CUT, List(String)); is(NO_STATES, List(String))
-- What a control shows. TODO: ui.toolbar's drawn signs, once a ui.page_description Button can have one.
local SIGNS = { play = "▶", pause = "⏸", again = "↻" } --: is(SIGNS, Map(String, String))
local NOTHING = { supply = arranging.supply(listed.snapshot_from_items({})), thing = function() return nil end } --: is(NOTHING, Has)

local function copy_of(map)
	--: is(map, Map(String, String))
	--: returns(Map(String, String))
	local out = {} --: is(out, Map(String, String))
	for key, one in pairs(map) do out[key] = one end
	return out
end
local function is_same(one, other)
	--: is(one, Map(String, String)); is(other, Map(String, String))
	--: returns(Boolean)
	for key, value in pairs(one) do if other[key] ~= value then return false end end
	for key in pairs(other) do if one[key] == nil then return false end end
	return true
end

function M.new(o, around, feed)
	--: is(o, Options); is(around, way.ViewerContext); is(feed, Feed)
	--: returns(Shown)
	local types, kept, noted, kind = around.types, around.kept, changes.create_change_log(), feed.kind
	local BEGINS_DOWN = {} --: is(BEGINS_DOWN, Set(String))
	for _, one in ipairs(kind.parts) do if one.begins_down then BEGINS_DOWN[one.id] = true end end
	local function said_now()
		--: returns(Said)
		local own = around.get_theme(kind.id, around.resource).lists[kind.id]
		return { sort = own and own.sort or kind.sort, filter = own and own.filter or {}, layout = own and own.layout or kind.layout }
	end
	local saved = around.saved_state
	local was, scale = type(saved) == "table" and saved.discriminator == "object" and saved.fields.scale or nil, 1
	if type(was) == "number" then scale = was end
	-- has: all that is in the list. order: what of it is shown, and where. version: another one whenever `has` has something else.
	local has, order, version, trouble, is_closed = NOTHING, arranged.new(feed.is_next_or_previous_target), 0, nil, false
	--: is(has, Has); is(trouble, Optional(String)); is(version, Number)
	-- While the person has a button down in the list or a menu of it open (way.View's keep_still), no row changes its place: changed_still are those that are different,
	-- new or gone since, all_changed_still: nobody knows which; they're filed when it ends. names_still: what the rows that were seen were called, for one that is gone meanwhile.
	local is_still, changed_still, all_changed_still, names_still = false, {}, false, {} --: is(changed_still, Set(String)); is(names_still, Map(String, String))
	-- The things that aren't directly in the list and were pointed at or chosen in the squares, by key.
	local deep, deep_count = {}, 0 --: is(deep, Map(String, Thing))
	-- Whether the layout is "squares" (pdog.treemap), where what is chosen needn't be in the list.
	local is_squared = false
	local function thing_at(key)
		--: is(key, String)
		--: returns(Optional(Thing))
		return has.thing(key) or deep[key]
	end
	local function key_of(one)
		--: is(one, Thing)
		--: returns(String)
		local own = feed.key_of
		return own and own(one) or one.name
	end
	local full_bar_value_tracker = o.create_full_bar_value_tracker(function() return has.supply.keys() end, function(key, part_id) return has.supply.value(key, part_id) end)
	local function is_there(key)
		--: is(key, String)
		--: returns(Boolean)
		return has.supply.mark(key) ~= nil
	end
	-- sort, midnight: what the order was made with.
	local sort, filing, midnight = {}, nil, 0 --: is(sort, Map(String, String)); is(filing, Optional(arranged.Filing))
	local filter = {} --: is(filter, Map(String, String))
	local saved_filter = type(saved) == "table" and saved.discriminator == "object" and saved.fields.filter or nil
	if type(saved_filter) == "table" and saved_filter.discriminator == "object" then
		for key, one in pairs(saved_filter.fields) do if type(one) == "string" then filter[key] = one end end
	else filter = copy_of(said_now().filter) end
	-- held: what is dragged over it, as an item that isn't there yet. held_key: its name, and a number if there is one of that name.
	local held, held_key = nil, nil --: is(held, Optional(way.Held)); is(held_key, Optional(String))
	local over = nil --: is(over, Optional(String))

	-- Whether the view is still to be told what stays in place after the last change (ui.control, Source).
	local stays_due = false
	-- The names whose previews were asked for since they were last made again.
	local shown_now = {} --: is(shown_now, Set(String))
	local function small_of(key)
		--: is(key, String)
		--: returns(Optional(way.Thumbnail))
		shown_now[key] = true
		local one, now = thing_at(key), held
		if not one and now and key == held_key then return now.small end
		return one and around.small(one)
	end
	local function is_cut(key)
		--: is(key, String)
		--: returns(Boolean)
		local ask = around.is_cut
		return ask ~= nil and is_there(key) and ask(feed.at_of(key))
	end
	local source = { count_items = function()
		noted:record_read("all")
		return order.count()
	end, find_key_at = function(i) return order.key_at(i) end, find_index_of = function(key) return order.index_of(key) end, get_name = function(key) return has.supply.name(key) .. (is_cut(key) and ", cut" or "") end, find_scroll_anchor = function(key)
		if not stays_due then return nil, false end
		stays_due = false
		-- Sorted by what is read from the files, rows come before the first as they are read, as in a list that changes by itself.
		local is_read = false
		for _, one in ipairs(kind.parts) do if one.id == sort.by and one.of then is_read = true end end
		return order.stays(key, feed.stays_at_beginning == true or is_read)
	end } --: is(source, controls.ItemSource)
	local choice = kept:get_list_selection("all")
	local list = nil --: is(list, Optional(lists.ListBox))
	-- From so many on, a few stand for all of them (way.Many). Making that many takes about 40 ms.
	local MANY = 200
	-- The last answer, since it's asked for several times in a row, and making thousands of things takes seconds.
	local last_version, last_keys, last_chosen, last_marks = -1, {}, {}, {} --: is(last_marks, Map(String, String)); is(last_keys, List(String)); is(last_chosen, List(Thing))
	local function chosen()
		--: returns(List(Thing))
		local keys = list and list:list_selected_keys() or {}
		if is_squared then
			keys = {}
			for key in pairs(choice:get_selected_key_set()) do keys[#keys + 1] = key end
			table.sort(keys)
		end
		local is_known = last_version == version and #keys == #last_keys
		if is_known then for i, key in ipairs(keys) do if last_keys[i] ~= key then is_known = false end end end
		if is_known then return last_chosen end
		local sample = feed.sample
		if sample and #keys >= MANY then
			local names = {} --: is(names, List(String))
			for i, key in ipairs(keys) do names[i] = key end
			last_version, last_keys, last_chosen, last_marks = version, names, sample(names), {}
			return last_chosen
		end
		-- After the list was read again, those that are still the same needn't be made again.
		local before = {} --: is(before, Map(String, Thing))
		for _, one in ipairs(last_chosen) do before[key_of(one)] = one end
		local out, names, marks = {}, {}, {} --: is(out, List(Thing)); is(names, List(String)); is(marks, Map(String, String))
		for _, key in ipairs(keys) do
			local mark, there = has.supply.mark(key), before[key]
			local one = there and mark and mark == last_marks[key] and there or thing_at(key)
			if one then out[#out + 1] = one end
			marks[key], names[#names + 1] = mark, key
		end
		last_version, last_keys, last_chosen, last_marks = version, names, out, marks
		return out
	end
	local made = lists.new({ name = around.resource.name, item_source = source, source_queries = kept:get_item_query_queue():create_queries_for_source(source), list_selection = choice, can_start_selection_frame = function(how) return around.drag_of("content:" .. how .. "drag", { "select area" }) ~= nil end, should_open_on_press = around.opens, on_modified_press = function(key, p)
		local id, one = around.drag_of(bindings.input_from_press_event(p), nil), thing_at(key)
		if not id or not one then return false end
		around.run(id, { one })
		return true
	end, open_items = function(keys)
		local all = {} --: is(all, List(Thing))
		for _, key in ipairs(keys) do
			local one = thing_at(key)
			if one then all[#all + 1] = one end
		end
		around.run("open", all)
	end })
	list = made
	made:request_focus()

	-- layout, parts and wides are as the settings say: what is shown of each item, and how wide its columns are; wides: nil as tiles.
	local layout, parts, wides = nil, {}, nil --: is(layout, Optional(Map(String, String))); is(parts, List(arranging.Part)); is(wides, Optional(List(Number)))
	local function lay_out()
		local wanted = said_now().layout
		if layout and is_same(layout, wanted) then return end
		local was_squares = layout ~= nil and layout.as == "squares"
		layout, parts, wides = copy_of(wanted), arranging.list_visible_columns(kind, wanted), nil
		is_squared = feed.measured ~= nil and kind.squares_by ~= nil and wanted.as == "squares"
		if was_squares and wanted.as ~= "squares" then
			-- What was chosen inside other things isn't in the list.
			local still = {} --: is(still, List(String))
			for key in pairs(choice:get_selected_key_set()) do if has.thing(key) then still[#still + 1] = key end end
			choice:set_selected_keys(still)
		end
		if (wanted.as or kind.layout.as) ~= "list" then return end
		local all = {} --: is(all, List(Number))
		for i, one in ipairs(parts) do all[i] = one.wide end
		wides = all
	end
	lay_out()
	-- Measuring: of what takes up the space (feed.measured), which begins when something is shown or sorted by that needs it.
	local measured, MEASURED = feed.measured, {} --: is(MEASURED, Set(String))
	for _, one in ipairs(kind.parts) do if one.measured then MEASURED[one.id] = true end end
	local function is_squares()
		--: returns(Boolean)
		return is_squared
	end
	-- Whether something that is shown now needs it; by_sort: the order does.
	local function needs_measured()
		--: returns(Boolean, Boolean)
		local by_sort, is_needed = MEASURED[said_now().sort.by or ""] == true, is_squares()
		for _, one in ipairs(parts) do is_needed = is_needed or MEASURED[one.id] == true end
		return is_needed or by_sort, by_sort
	end
	-- is_asked: the person has just chosen what needs it.
	local function measure_if_needed(is_asked)
		--: is(is_asked, Boolean)
		--: returns()
		if measured and needs_measured() then measured.want(is_asked) end
	end
	local function sheet()
		--: returns(looks.StyleSheet)
		return around.get_theme(kind.id, around.resource).folder(scale, wides, false, kind.can_items_have_thumbnails, o.item_list_scroll_bar_width_rem)
	end
	local function rule(name)
		--: is(name, String)
		--: returns(looks.StyleRule)
		return sheet()[name] or NONE
	end
	local function find_deep(key, got)
		--: is(key, String); is(got, Optional(Function({ Thing }, {})))
		--: returns()
		local known, find = thing_at(key), feed.find
		if known then
			if got then got(known) end
			return
		end
		if not find or key == "" then return end
		find(key, function(one)
			if not one or is_closed then return end
			if deep_count >= 200 then deep, deep_count = {}, 0 end
			if not deep[key] then deep[key], deep_count = one, deep_count + 1 end
			version = version + 1
			noted:record_change("page")
			if got then got(one) end
		end)
	end
	-- The layout "squares", once it's used.
	local squared = nil --: is(squared, Optional(squares.Squares))
	local function squares_now()
		--: returns(Optional(squares.Squares))
		local now, areas, by = squared, measured, nil --: is(by, Optional(arranging.Part))
		for _, one in ipairs(kind.parts) do if one.id == kind.squares_by then by = one end end
		if now or not areas or not by then return now end
		local root, written, name = type(saved) == "table" and saved.discriminator == "object" and saved.fields.squares_root or nil, around.written, by.name
		local new = nil --: is(new, Optional(squares.Squares))
		new = squares.new({ areas = areas, plane = kept:get_plane_view("squares"), choice = choice, list = made, rule = rule, label = around.resource.name, root = type(root) == "string" and root or nil,
			written = function(size) return written and written(name, size) or tostring(size) end, letter = SQUARE_LETTER * around.person.get_text_style(16).size,
			changed = function()
				local at = new and new.pointed()
				if at then find_deep(at, nil) end
				for key in pairs(choice:get_selected_key_set()) do find_deep(key, nil) end
				noted:record_change("page")
			end, open = function(key) find_deep(key, function(one) around.run("open", { one }) end) end, size = function()
				local w, h, size = 0, 0, around.window_size
				if size then w, h = size() end
				if w < 1 or h < 1 then return WIDE, HIGH end
				return w, h
			end })
		squared = new
		return new
	end
	-- The grids of table previews, by name. They're recreated when the table changes.
	local drawn = {} --: is(drawn, Map(String, { small = way.Thumbnail, size = Number, shown = shown.DocumentView }))
	local function cells_of(key, small)
		--: is(key, String); is(small, way.Thumbnail)
		--: returns(Optional(shown.DocumentView))
		local known, first, draw, draw_itself = drawn[key], small.table, o.draw_table, small.create_renderer
		if known and known.small == small and known.size == scale then return known.shown end
		local own = { person = around.person, kept = kept, key = key, size = CELLS * scale, height_px = seens.SIDE * scale * around.person.get_text_style(16).size - 2, get_theme = function() return around.get_theme(first and "table" or "document", around.resource) end } --: is(own, Small)
		local new = first and draw and draw(first, own) or draw_itself and draw_itself(own) or nil
		if not new then return nil end
		drawn[key] = { small = small, size = scale, shown = new }
		return new
	end
	local function name_of(key)
		--: is(key, String)
		--: returns(String)
		return not is_there(key) and names_still[key] or has.supply.name(key)
	end
	local function is_missing(key)
		--: is(key, String)
		--: returns(Boolean)
		local ask, one = around.is_missing, thing_at(key)
		return ask ~= nil and one ~= nil and ask(one)
	end
	local function states_of(key)
		--: is(key, String)
		--: returns(List(String))
		if over == key then return OVER elseif is_cut(key) or is_missing(key) then return CUT elseif key ~= held_key or is_there(key) then return NO_STATES end
		return (over or "") ~= "" and AWAY or HELD
	end
	local function text_of(part, key, small)
		--: is(part, arranging.Part); is(key, String); is(small, Optional(way.Thumbnail))
		--: returns(String)
		if not is_there(key) then return "" end
		local want = has.supply.want
		if want then want(key, part.id) end
		return arranging.text(kind, part, has.supply, key, around.written, small and small.count)
	end
	-- look: of its rule; nil: "control". Also: whether it is_going.
	local function control_of(key, look)
		--: is(key, String); is(look, Optional(String))
		--: returns(Optional(things.PageElement), Boolean)
		local control = feed.control and feed.control(key)
		if not control then return nil, false end
		local button = { discriminator = "button", key = "control", style_rule = rule(look or "control"), state_names = control.is_going and GOING or control.is_on and ON or nil, text = SIGNS[control.sign] or control.sign, accessible_name = control.label, press = control.press } --: is(button, things.PageElement)
		return button, control.is_going
	end
	local function progress_of(key)
		--: is(key, String)
		--: returns(Optional(things.PageElement))
		local progress = feed.progress and feed.progress(key)
		if not progress then return nil end
		local bar = { discriminator = "range", key = "progress", style_rule = rule("progress"), accessible_name = "Progress", value = progress.share, value_text = math.floor(progress.share * 100 + 0.5) .. "%", set_value = progress.seek, waveform = progress.wave, get_live_value = progress.live } --: is(bar, things.PageElement)
		return bar
	end
	-- The name of a thing as its cell, with the sign of the feed before it, if it has one. to: where the name leads as a link; nil: it's no link.
	local function title_of(key, to)
		--: is(key, String); is(to, Optional(String))
		--: returns(things.TableCell)
		local ask = feed.sign
		local sign = ask and is_there(key) and ask(key) or nil
		if not sign then
			local plain = { style_rule = rule("title"), text = name_of(key) } --: is(plain, things.TableCell)
			if to then plain = { style_rule = rule("title"), page_element = { discriminator = "link", key = "open", text = has.supply.name(key), target_url = to } } end
			return plain
		end
		local mark = { discriminator = "text", key = "sign", style_rule = rule("sign"), state_names = { sign.state }, text = sign.text, accessible_name = sign.label } --: is(mark, things.PageElement)
		local named = { discriminator = "text", key = "name", style_rule = rule("signed_name"), text = name_of(key) } --: is(named, things.PageElement)
		if to then named = { discriminator = "link", key = "open", style_rule = rule("signed_link"), text = has.supply.name(key), target_url = to } end
		local signed = { style_rule = rule("title"), page_element = { discriminator = "group", key = "signed", style_rule = rule("signed"), children = { mark, named } } } --: is(signed, things.TableCell)
		return signed
	end
	-- What a tile shows of a thing: its picture, or what stands for one. look(name): the rule of that name in the sheet of the tiles; size: theirs, as that sheet was made for.
	local function seen_of(key, small, look, size)
		--: is(key, String); is(small, Optional(way.Thumbnail)); is(look, Function({ String }, { looks.StyleRule })); is(size, Number)
		--: returns(things.TableCell)
		local one = thing_at(key)
		if small and small.picture then
			local whose = small.way
			local rounded = not small.is_shaped and whose and one and around.get_theme(whose, one).seen_in(size) or nil --: is(rounded, Optional(looks.StyleRule))
			return { style_rule = look("small"), page_element = { discriminator = "group", key = "middle", style_rule = look(rounded and "middle_rounded" or "middle"), children = { { discriminator = "picture", key = "picture", style_rule = rounded or look("seen"), picture_name = key, alternative_text = "" } } } }
		elseif one and thing.find_part_of_type(types, one, "folders.folder.Folder") then return { style_rule = look("place"), text = small and small.text or "" }
		elseif small and (small.table and o.draw_table or small.create_renderer) then return { style_rule = look("card"), page_element = { discriminator = "document", key = "cells", document_name = key, accessible_name = "" } }
		elseif small and small.text then return { style_rule = look("words"), text = small.text } end
		-- A row that is no file, such as a program without an icon: nothing is there, rather than an empty box.
		if one and not thing.find_part_of_type(types, one, "files.file.File") then return { style_rule = look("small"), text = "" } end
		return { style_rule = look("other"), text = key:match("%.(%w+)$") or "" }
	end
	local function row(key, is_unseen)
		--: is(key, String); is(is_unseen, Boolean)
		--: returns(List(things.TableCell))
		noted:record_read("entry " .. key)
		local one = thing_at(key)
		local small = nil --: is(small, Optional(way.Thumbnail))
		if not is_unseen then small = small_of(key) end
		local link_to = around.link_to
		local title = title_of(key, link_to and one and link_to(one) or nil)
		local cells = {} --: is(cells, List(things.TableCell))
		if kind.can_items_have_thumbnails then cells[1] = seen_of(key, small, rule, scale) end
		cells[#cells + 1] = title
		local texts = {} --: is(texts, List(String))
		for _, part in ipairs(parts) do
			local text = text_of(part, key, small)
			if text ~= "" then texts[#texts + 1] = text end
		end
		if is_missing(key) then texts = { "Missing" } end
		if #parts > 0 or texts[1] then cells[#cells + 1] = { style_rule = rule("note"), text = table.concat(texts, " · ") } end
		local control = control_of(key)
		if control then
			local extras, progress = { control }, progress_of(key) --: is(extras, List(things.PageElement))
			if progress then extras[2] = progress end
			cells[#cells + 1] = { style_rule = rule("extras"), page_element = { discriminator = "group", key = "extras", style_rule = rule("extras_group"), children = extras } }
		end
		return cells
	end
	local function list_row(key, is_unseen)
		--: is(key, String); is(is_unseen, Boolean)
		--: returns(List(things.TableCell))
		noted:record_read("entry " .. key)
		local one, icon = thing_at(key), { discriminator = "group", key = "box", children = {} } --: is(icon, things.PageElement)
		local small = nil --: is(small, Optional(way.Thumbnail))
		if not is_unseen then small = small_of(key) end
		local pictured, progress = small ~= nil and small.picture ~= nil, progress_of(key)
		local control, is_going = control_of(key, pictured and "icon_over" or nil)
		if pictured then
			-- The control is over the picture, where the arrangement of icon_middle has it, and so is the mark, below the control.
			local layers = { { discriminator = "picture", key = "picture", style_rule = rule("icon_seen"), picture_name = key, alternative_text = "" } } --: is(layers, List(things.PageElement))
			if is_going then layers[2] = { discriminator = "group", key = "going", style_rule = rule("icon_going"), children = { { discriminator = "group", key = "sign", style_rule = rule("icon_going_sign"), children = {
				{ discriminator = "group", key = "low", style_rule = rule("icon_going_low"), children = {} }, { discriminator = "group", key = "high", style_rule = rule("icon_going_high"), children = {} }, { discriminator = "group", key = "middle", style_rule = rule("icon_going_middle"), children = {} } } } } } end
			if control then layers[#layers + 1] = control end
			icon = { discriminator = "group", key = "middle", style_rule = rule("icon_middle"), children = layers }
		elseif control then icon = { discriminator = "group", key = "box", style_rule = rule("icon_control"), children = { control } }
		elseif one and thing.find_part_of_type(types, one, "folders.folder.Folder") then icon = { discriminator = "group", key = "box", style_rule = rule("folder_icon"), children = {} } end
		local link_to = around.link_to
		local title = title_of(key, link_to and one and link_to(one) or nil) --: is(title, things.TableCell)
		if progress then
			local name = link_to and one and { discriminator = "link", key = "open", text = has.supply.name(key), target_url = link_to(one) } or { discriminator = "text", key = "name", text = has.supply.name(key) } --: is(name, things.PageElement)
			title = { style_rule = rule("title"), page_element = { discriminator = "group", key = "going", style_rule = rule("title_group"), children = { name, progress } } }
		end
		local cells = {} --: is(cells, List(things.TableCell))
		if kind.can_items_have_thumbnails then cells[1] = { style_rule = rule("icon"), page_element = icon } end
		cells[#cells + 1] = title
		if parts[1] and is_missing(key) then cells[#cells + 1] = { style_rule = rule("part_1"), text = "Missing" } end
		for i = is_missing(key) and 2 or 1, #parts do
			local part = parts[i]
			if not part then break end
			local text, bar_scale = text_of(part, key, small), part.column_bar_scale
			local value = bar_scale and is_there(key) and has.supply.value(key, part.id) or nil
			if bar_scale and type(value) == "number" then
				noted:record_read("full bar value " .. part.id)
				local value_share = math.max(0, math.min(1, value / full_bar_value_tracker.get_full_bar_value(part.id, bar_scale)))
				cells[#cells + 1] = { style_rule = rule("part_" .. i), page_element = { discriminator = "group", key = "value_with_bar", style_rule = rule("value_with_bar"), children = {
					{ discriminator = "text", key = "value", text = text }, { discriminator = "meter", key = "bar", style_rule = rule("value_bar"), accessible_name = part.label, value = value_share, value_text = text, is_track_hidden = bar_scale.fixed_full_bar_value == nil } } } }
			else cells[#cells + 1] = { style_rule = rule("part_" .. i), text = text } end
		end
		return cells
	end

	-- Items that the user has just added, until they appear in the listing, and the selection at that time, which may change before then.
	local brought, chosen_then, waits, brought_told = nil, "", 0, nil --: is(brought, Optional(List(String))); is(waits, Number); is(brought_told, Optional(Function({}, {})))
	local function choice_now()
		--: returns(String)
		local all = {} --: is(all, List(String))
		for key in pairs(choice:get_selected_key_set()) do all[#all + 1] = key end
		table.sort(all)
		return table.concat(all, "/")
	end
	local function choose_brought()
		local names = brought
		if not names then return end
		if choice_now() ~= chosen_then then brought = nil return end
		for _, name in ipairs(names) do
			if is_there(name) then continue end
			waits = waits - 1
			if waits < 0 then brought = nil end
			return
		end
		brought = nil
		-- What the filter hides can't be chosen, and came() has said that it's hidden.
		local seen, at = {}, {} --: is(seen, List(String)); is(at, Map(String, Number))
		for _, name in ipairs(names) do
			if order.has(name) then seen[#seen + 1], at[name] = name, order.index_of(name) end
		end
		if #seen == 0 then return end
		names = seen
		table.sort(names, function(a, b) return (at[a] or 0) < (at[b] or 0) end)
		local first = names[1]
		choice:set_selected_keys(names)
		if first then choice:set_active_key(first) end
		made:request_focus()
		if brought_told then brought_told() end
	end
	local function clock()
		--: returns(arranging.Clock)
		return around.clock and around.clock() or { now_unix_seconds = 0, midnight = 0 }
	end
	-- What is dragged over it is shown where it would be, under a name that nothing here has.
	local function hold()
		local now_held = held
		local how = filing
		if not now_held or not how then
			held_key = nil
			return order.hold(nil, false, nil, "")
		end
		local key, n = now_held.name, 1
		while is_there(key) do
			n = n + 1
			key = now_held.name .. " " .. n
		end
		held_key = key
		order.hold(key, how.filed_of(key))
	end
	local list_order_followers = {} --: is(list_order_followers, List(Function({}, {})))
	local function tell_list_order_followers()
		--: returns()
		for _, heard in ipairs(list_order_followers) do heard() end
	end
	-- Sorts and filters all that is there. is_chosen: the person has chosen another order or filter, which is shown from its beginning, or where the selection is.
	local function arrange(is_chosen)
		--: is(is_chosen, Boolean)
		--: returns()
		local now = clock()
		sort, midnight = copy_of(said_now().sort), now.midnight
		local how = arranging.filing(kind, function() return has.supply end, sort, filter, now)
		filing = how
		-- What isn't shown can't stay chosen. Those that stay, in the order they had.
		local still, at = {}, {} --: is(still, List(String)); is(at, Map(String, Number))
		if is_chosen then
			for key in pairs(choice:get_selected_key_set()) do
				if order.has(key) then still[#still + 1], at[key] = key, order.index_of(key) end
			end
			table.sort(still, function(a, b) return (at[a] or 0) < (at[b] or 0) end)
		end
		order.show(has.supply, how)
		hold()
		if is_chosen then
			local left = {} --: is(left, List(String))
			for _, key in ipairs(still) do if order.has(key) then left[#left + 1] = key end end
			choice:set_selected_keys(left)
			local first = left[1]
			if first then choice:set_active_key(first) end
		end
		stays_due = is_chosen
		noted:record_change("all")
		tell_list_order_followers()
	end
	-- While all files are read to sort or filter them: how many there were to read, and about how many are left. to_read 0: nothing is being read.
	local to_read, left_to_read = 0, 0
	-- How many files the filter hides because they aren't read, and won't be unless somebody asks.
	local not_read = 0
	local function stop_reading()
		local reading, wanted = has.supply.reading, arranging.read_kinds(kind, { by = "name" }, filter)
		if reading then reading.stop() end
		to_read, left_to_read = 0, 0
		not_read = reading and wanted ~= "" and reading.left(wanted) or 0
		noted:record_change("all")
	end
	-- The kinds of files that the sort and the filter need read.
	local function kinds_to_read()
		--: returns(String)
		return arranging.read_kinds(kind, sort, filter)
	end
	-- Sorting or filtering by what is inside the files needs all of them read: that is said, and above o.most_read only done when asked (is_asked).
	local function read_to_sort(is_asked)
		--: is(is_asked, Boolean)
		--: returns()
		local reading, wanted = has.supply.reading, kinds_to_read()
		local left = reading and wanted ~= "" and reading.left(wanted) or 0
		not_read = 0
		if not reading or left == 0 then
			to_read, left_to_read = 0, 0
			return
		end
		local files_text = left == 1 and "1 file" or json.serialize_number(left) .. " files"
		-- to_read > 0: somebody asked for all of them, and the folder was listed again meanwhile.
		if is_asked or to_read > 0 or left <= (o.most_read and o.most_read() or 0) then
			reading.all(wanted)
			to_read, left_to_read = math.max(to_read - left_to_read + left, left), left
		else
			local for_filter = arranging.read_kinds(kind, { by = "name" }, filter)
			not_read = for_filter ~= "" and reading.left(for_filter) or 0
			local label = nil --: is(label, Optional(String))
			for _, one in ipairs(kind.parts) do if one.id == sort.by and one.of then label = one.label end end
			around.show_message((label and "Sorted by “" .. label .. "”" or "Filtered") .. " as far as it's known. “Read all” reads the other " .. files_text)
		end
	end
	local is_first = true
	-- keys: what is different, new or gone; nil: nobody knows, so all of it is compared.
	local function took(keys)
		--: is(keys, Optional(List(String)))
		--: returns()
		version = version + 1
		-- What is said of several chosen ones is of what they have now.
		noted:record_change("taken")
		for _, part_id in ipairs(full_bar_value_tracker.update_full_bar_values(keys)) do noted:record_change("full bar value " .. part_id) end
		if is_still then
			-- Each is drawn again where it is, with what it has now; what is gone keeps its row until the order is made again.
			for _, key in ipairs(keys or {}) do
				changed_still[key] = true
				noted:record_change("entry " .. key)
			end
			all_changed_still = all_changed_still or keys == nil
			return
		end
		for name in pairs(drawn) do if not is_there(name) then drawn[name] = nil end end
		local new, is_listed = {}, keys == nil --: is(new, List(String))
		if keys and to_read > 0 then
			-- Each row that is told as changed may be one that was read; when none seem left, they are counted.
			left_to_read = left_to_read - #keys
			if left_to_read <= 0 then
				local reading, wanted = has.supply.reading, kinds_to_read()
				left_to_read = reading and wanted ~= "" and reading.left(wanted) or 0
				if left_to_read == 0 then to_read = 0 end
			end
		end
		if keys and not_read > 0 then
			-- Rows that somebody looked at were read.
			local reading, wanted = has.supply.reading, arranging.read_kinds(kind, { by = "name" }, filter)
			not_read = reading and wanted ~= "" and reading.left(wanted) or 0
		end
		if filing ~= nil and is_same(sort, said_now().sort) and midnight == clock().midnight then
			if keys then new = order.changed(keys) else keys, new = order.came(has.supply) end
			if held and held_key and is_there(held_key) then hold() end
			stays_due = true
			noted:record_change("all")
			tell_list_order_followers()
		else
			keys = keys or has.supply.keys()
			for _, name in ipairs(keys) do if is_there(name) and not order.knows(name) then new[#new + 1] = name end end
			arrange(false)
			is_listed = true
		end
		if is_listed then read_to_sort(false) end
		-- A different item with the same name, or changed content.
		for _, name in ipairs(keys) do noted:record_change("entry " .. name) end
		if not is_first then
			local count, first = 0, nil --: is(first, Optional(String))
			for _, name in ipairs(new) do if not order.has(name) then count, first = count + 1, name end end
			if first then around.show_message(count == 1 and "“" .. has.supply.name(first) .. "” is hidden by the filter" or count .. " new items are hidden by the filter") end
		end
		-- It went while the window was closed, so its place isn't known. As the active one it would scroll to the beginning.
		local active = choice.active_key
		if is_first and active and not is_there(active) then choice:set_active_key(nil) end
		is_first = false
		choose_brought()
	end

	-- Sorting and filtering ----------------------------------------------------------------------------------------

	-- Not among the texts of the thing, which are kept with it.
	local words = keeping.new(nil):get_text_field("words", { text = filter.text, now_ms = around.now_ms, on_text_changed = function(text)
		local now = text()
		if (filter.text or "") == now then return end
		filter.text = now ~= "" and now or nil
		arrange(true)
		around.on_state_changed()
	end })
	-- A name with its value that the filter compares is shown as a token; the text stays what is typed and kept.
	words:set_token_reader(function(text)
		local pieces, out = has.supply.pieces, {} --: is(out, List(editors.TextToken))
		for _, piece in ipairs(pieces and pieces(text) or {}) do
			local colon = piece.colon
			if colon then out[#out + 1] = { start_byte = piece.from - 1, name_end_byte = colon - 1, end_byte = piece.to - 1 } end
		end
		return out
	end)
	-- How the piece at the caret could go on, as the filter's panel listed it last.
	local offered = {} --: is(offered, List(arranging.Suggestion))
	local function filter_by(new)
		--: is(new, Map(String, String))
		--: returns()
		filter = new
		if words:get_text() ~= (new.text or "") then
			words.edited_text:set_text(new.text or "")
			words:record_change()
		end
		arrange(true)
		read_to_sort(false)
		around.on_state_changed()
	end
	-- Finding in files ---------------------------------------------------------------------------------------------

	local searching, search_was = nil, type(saved) == "table" and saved.discriminator == "object" and saved.fields.search or nil
	--: is(searching, Optional(way.Searching)); is(search_was, Optional(Json))
	local was_searching = type(saved) == "table" and saved.discriminator == "object" and saved.fields.is_searching == true
	local give_back = function() end --: is_function(give_back, {}, {})
	local function end_search()
		local now = searching
		if not now then return false end
		search_was, searching = now.out(), nil
		now.close()
		give_back()
		noted:record_change("page")
		made:request_focus()
		-- At once, as the program can end right after.
		around.note()
		return true
	end
	local begin_search, in_files = o.search, around.files
	local function find_in_files()
		local now = searching
		if now then return now.ask() end
		if not begin_search or not in_files then return end
		if around.make_room then give_back = around.make_room(SEARCH_WIDE, SEARCH_HIGH) end
		searching = begin_search(around, in_files, search_was, function() end_search() end)
		noted:record_change("page")
		around.note()
	end
	local function find_text(text)
		--: is(text, Optional(String))
		--: returns()
		find_in_files()
		local now = searching
		if now and text then now.set_text(text) end
	end
	local write, write_all = around.arrange, around.arrange_all
	local arrange_here, arrange_all = write and function(new) write(kind.id, new) end or nil, write_all and function(what) write_all(kind.id, what) end or nil
	--: is(arrange_here, Optional(Function({ arranging.Arranged }, {}))); is(arrange_all, Optional(Function({ OneOf("sort", "filter", "layout") }, {})))
	local function sort_by(f)
		--: is(f, Function({ Map(String, String) }, {}))
		--: returns()
		if not arrange_here then return end
		local new = {} --: is(new, Map(String, String))
		for key, one in pairs(kind.sort) do new[key] = sort[key] or one end
		f(new)
		arrange_here({ sort = new, filter = nil, layout = nil })
		arrange(true)
		read_to_sort(false)
		measure_if_needed(true)
	end
	-- What it's sorted by already goes the other way.
	local function order_by(id)
		--: is(id, String)
		--: returns()
		sort_by(function(new)
			if new.by == id then
				new.direction = new.direction == "ascending" and "descending" or "ascending"
				return
			end
			new.by, new.direction = id, BEGINS_DOWN[id] and "descending" or "ascending"
		end)
	end
	local function said(key)
		--: is(key, String)
		--: returns(String)
		return sort[key] or kind.sort[key] or ""
	end
	local function change_layout(f)
		--: is(f, Function({ Map(String, String) }, {}))
		--: returns()
		if not arrange_here then return end
		local new = {} --: is(new, Map(String, String))
		for key, one in pairs(kind.layout) do new[key] = layout and layout[key] or one end
		f(new)
		arrange_here({ sort = nil, filter = nil, layout = new })
		lay_out()
		measure_if_needed(true)
		noted:record_change("page")
		noted:record_change("all")
	end
	local function layout_do(id)
		--: is(id, String)
		--: returns()
		local as, part = id:match("^layout_(.*)$"), id:match("^show_(.*)$")
		if id == "layout_for_all" then
			if arrange_all then arrange_all("layout") end
		elseif id == "side_preview" then change_layout(function(new) new.preview = new.preview == "true" and "false" or "true" end)
		elseif as then change_layout(function(new) new.as = as end)
		elseif part then
			change_layout(function(new)
				local now, was_there = {}, false --: is(now, List(String))
				for one in (new[new.as or ""] or ""):gmatch("%S+") do if one == part then was_there = true else now[#now + 1] = one end end
				if not was_there then now[#now + 1] = part end
				new[new.as or ""] = table.concat(now, " ")
			end)
		end
	end
	local laying = { id = "layout", label = around.label("layout"), get_value_text = function()
		noted:record_read("page")
		local how = is_squares() and "Squares" or wides and "List" or "Tiles"
		return how
	end, is_always_visible = function()
		noted:record_read("all")
		local is_needed, by_sort = needs_measured()
		return measured ~= nil and is_needed and not by_sort and measured.is_running()
	end, clear_value = function() if measured then measured.stop() end end, list_groups = function()
		noted:record_read("page")
		local is_on, choices = {}, {} --: is(is_on, Set(String)); is(choices, List(choosers.ChooserChoice))
		for _, one in ipairs(parts) do is_on[one.id] = true end
		for i, one in ipairs(arranging.list_available_columns(kind, has.supply)) do choices[i] = { id = "show_" .. one.id, label = one.label, is_checked = is_on[one.id] == true } end
		local beside = {} --: is(beside, List(choosers.ChooserChoice))
		if around.has_side_preview then beside[1] = { id = "side_preview", label = around.label("side_preview"), is_checked = layout ~= nil and layout.preview == "true" } end
		local views = { { id = "layout_list", label = "List", is_checked = wides ~= nil }, { id = "layout_tiles", label = "Tiles", is_checked = not wides and not is_squares() } } --: is(views, List(choosers.ChooserChoice))
		if measured and kind.squares_by then views[3] = { id = "layout_squares", label = "Squares", is_checked = is_squares() } end
		for _, one in ipairs(views) do one.icon_name, one.shortcut_text = around.sign(one.id), around.key(one.id) end
		if is_squares() then choices = {} end
		return { { label = "View", discriminator = "one", is_segmented = true, choices = views },
			{ label = wides and "Columns" or "Below the name", discriminator = "any", choices = choices }, { label = "", discriminator = "any", choices = beside }, { label = "", discriminator = "do", choices = arrange_all and { { id = "layout_for_all", label = around.label("layout_for_all"), is_checked = false } } or {} } }
	end, select_choice = layout_do } --: is(laying, choosers.Chooser)
	local SAYS = { sort_ascending = { "direction", "ascending" }, sort_descending = { "direction", "descending" }, names_natural = { "names", "natural" }, names_plain = { "names", "plain" },
		folders_first = { "folders", "first" }, folders_mixed = { "folders", "mixed" } } --: is(SAYS, Map(String, List(String)))
	local function sort_do(id)
		--: is(id, String)
		--: returns()
		local by, says = id:match("^sort_by_(.*)$"), SAYS[id]
		if by then order_by(by)
		elseif says then sort_by(function(new) new[says[1] or ""] = says[2] end)
		elseif id == "sort_for_all" and arrange_all then arrange_all("sort") end
	end
	local function choices_of(ids)
		--: is(ids, List(String))
		--: returns(List(choosers.ChooserChoice))
		local out = {} --: is(out, List(choosers.ChooserChoice))
		for i, id in ipairs(ids) do
			local says = SAYS[id]
			out[i] = { id = id, label = around.label(id), is_checked = says ~= nil and said(says[1] or "") == says[2] }
		end
		return out
	end
	local sorting = { id = "sort", label = around.label("sort"), get_value_text = function()
		noted:record_read("all")
		local how = around.label("sort_by_" .. said("by")) .. (said("direction") == "descending" and " ↓" or " ↑")
		return how
	end, is_always_visible = function()
		noted:record_read("all")
		return to_read > 0 or measured ~= nil and MEASURED[said("by")] == true and measured.is_running()
	end, clear_value = function()
		if to_read > 0 then stop_reading() end
		if measured then measured.stop() end
	end, list_groups = function()
		noted:record_read("all")
		local by = {} --: is(by, List(choosers.ChooserChoice))
		for i, id in ipairs(arranging.list_sort_keys(kind, has.supply)) do by[i] = { id = "sort_by_" .. id, label = around.label("sort_by_" .. id), is_checked = said("by") == id } end
		local out = { { label = "", discriminator = "one", choices = by }, { label = "", discriminator = "one", choices = choices_of({ "sort_ascending", "sort_descending" }) },
			{ label = "", discriminator = "one", choices = choices_of({ "names_natural", "names_plain" }) } } --: is(out, List(choosers.ChoiceGroup))
		if kind.has_folders then out[#out + 1] = { label = "", discriminator = "one", choices = choices_of({ "folders_mixed", "folders_first" }) } end
		if arrange_all then out[#out + 1] = { label = "", discriminator = "do", choices = choices_of({ "sort_for_all" }) } end
		return out
	end, select_choice = sort_do } --: is(sorting, choosers.Chooser)
	local function toggled(all, id)
		--: is(all, String); is(id, String)
		--: returns(Optional(String))
		local out, was_there = {}, false --: is(out, List(String))
		for one in all:gmatch("%S+") do if one == id then was_there = true else out[#out + 1] = one end end
		if not was_there then out[#out + 1] = id end
		return #out > 0 and table.concat(out, " ") or nil
	end
	local function is_usual()
		--: returns(Boolean)
		return is_same(filter, said_now().filter)
	end
	local filtering = { id = "filter", label = around.label("filter"), text_field = words, get_value_text = function()
		noted:record_read("all")
		if not next(filter) then return nil end
		local says = order.count() .. " of " .. order.total() .. " · " .. arranging.describe_filter(kind, filter)
		-- The sort control counts if the files are read for it too.
		local by_read = false
		for _, one in ipairs(kind.parts) do by_read = by_read or one.id == said("by") and one.of ~= nil end
		if to_read == 0 and not_read > 0 then return says .. " · " .. (not_read == 1 and "1 file not read" or json.serialize_number(not_read) .. " files not read") end
		if to_read == 0 or by_read then return says end
		return says .. " · read " .. json.serialize_number(to_read - left_to_read) .. " of " .. json.serialize_number(to_read) .. " files"
	end, is_always_visible = function()
		noted:record_read("all")
		return next(filter) ~= nil
	end, clear_value = function()
		-- What was only read for the filter isn't needed any more.
		local by_read = false
		for _, one in ipairs(kind.parts) do by_read = by_read or one.id == said("by") and one.of ~= nil end
		if to_read > 0 and not by_read then stop_reading() end
		filter_by({})
	end, list_completions = function()
		words:get_edit_revision()
		local suggest, _, caret = has.supply.suggest, words:get_selection()
		offered = suggest and suggest(words:get_text(), caret) or {}
		local out = {} --: is(out, List(choosers.ChooserChoice))
		for i, one in ipairs(offered) do out[i] = { id = tostring(i), label = one.label, secondary_text = one.note, is_checked = false } end
		return out
	end, accept_completion = function(id)
		for i, one in ipairs(offered) do if tostring(i) == id and words:replace_range(one.from_byte, one.to_byte, one.text) then words:request_focus() end end
	end, list_groups = function()
		noted:record_read("all")
		local out = {} --: is(out, List(choosers.ChoiceGroup))
		for _, group in ipairs(kind.groups) do
			local choices, inside, there = {}, group.of, has.supply.there --: is(choices, List(choosers.ChooserChoice))
			if inside then
				if not filter[group.id] and not (there and there(inside)) then continue end
				-- Counted once every such file is read: a count of those read so far would look like the folder's.
				local reading = has.supply.reading
				local counts = (not reading or reading.left(inside) == 0) and arranging.counts(group, has.supply) or nil
				for i, one in ipairs(group.choices) do choices[i] = { id = group.id .. " " .. one.id, label = one.label, secondary_text = counts and tostring(counts[one.id] or 0) or nil, is_checked = filter[group.id] == one.id } end
			elseif group.discriminator == "text" then
				local counts, wanted = {}, {} --: is(counts, Map(String, Number)); is(wanted, Set(String))
				for _, key in ipairs(has.supply.keys()) do
					local text = has.supply.said(key, group.name)
					if text then counts[text] = (counts[text] or 0) + 1 end
				end
				for id in (filter[group.id] or ""):gmatch("%S+") do wanted[id] = true end
				for _, one in ipairs(group.choices) do
					local count, is_on = counts[one.id] or 0, wanted[one.id] == true
					if count > 0 or is_on then choices[#choices + 1] = { id = group.id .. " " .. one.id, label = one.label, secondary_text = tostring(count), is_checked = is_on } end
				end
			elseif group.discriminator == "time" and not around.clock then continue
			else for i, one in ipairs(group.choices) do choices[i] = { id = group.id .. " " .. one.id, label = one.label, is_checked = filter[group.id] == one.id } end end
			out[#out + 1] = { label = group.label, discriminator = "any", choices = choices }
		end
		if arrange_all and not is_usual() then out[#out + 1] = { label = "", discriminator = "do", choices = choices_of({ "filter_always" }) } end
		return out
	end, select_choice = function(id)
		local what, one = id:match("^(%S+) (.*)$")
		local group = nil --: is(group, Optional(arranging.Group))
		for _, each in ipairs(kind.groups) do if each.id == what then group = each end end
		if not group or not one then return around.run(id, { around.resource }) end
		local new = copy_of(filter)
		if group.discriminator == "text" then new[group.id] = toggled(new[group.id] or "", one)
		else new[group.id] = new[group.id] ~= one and one or nil end
		filter_by(new)
	end } --: is(filtering, choosers.Chooser)
	local function actions()
		--: returns(List(invoking.Action))
		local out = {} --: is(out, List(invoking.Action))
		local function add(id, run)
			--: is(id, String); is(run, Function({}, {}))
			--: returns()
			out[#out + 1] = { id = id, required_parameters = {}, run = function(_, context)
				run()
				context.finish()
			end }
		end
		local files = in_files
		if files and files.texts.unsaved(files.path) > 0 then
			add("save_all", function()
				files.texts.save(files.path, function(count, why)
					around.show_message(why and "Not saved: " .. why or count == 1 and "Saved 1 file" or "Saved " .. count .. " files")
				end)
			end)
		end
		local now = searching
		if now then
			for _, one in ipairs(now.actions()) do out[#out + 1] = one end
			return out
		end
		if files and begin_search then add("find_in_files", find_in_files) end
		local reading = has.supply.reading
		if reading then
			add("read_all", function() read_to_sort(true) end)
			add("stop_reading", stop_reading)
		end
		if measured and measured.is_running() then add("stop_measuring", measured.stop) end
		if arrange_here then
			add("sort_by_name", function() order_by("name") end)
			for _, one in ipairs(kind.parts) do local id = one.id; add("sort_by_" .. id, function() order_by(id) end) end
			for _, id in ipairs({ "sort_ascending", "sort_descending", "names_natural", "names_plain", "folders_mixed", "folders_first", "sort_for_all" }) do
				local says = SAYS[id]
				if says and says[1] == "folders" and not kind.has_folders or id == "sort_for_all" and not arrange_all then continue end
				if not says or said(says[1] or "") ~= says[2] then add(id, function() sort_do(id) end) end
			end
			add(wides and "layout_tiles" or "layout_list", function() layout_do(wides and "layout_tiles" or "layout_list") end)
			local now_squares = is_squares() and squares_now() or nil
			if now_squares then
				add("layout_tiles", function() layout_do("layout_tiles") end)
				add("go_into", function() now_squares.go_into() end)
				add("go_out", function() now_squares.go_out() end)
			elseif measured and kind.squares_by then add("layout_squares", function() layout_do("layout_squares") end) end
			for _, one in ipairs(kind.parts) do add("show_" .. one.id, function() layout_do("show_" .. one.id) end) end
			if around.has_side_preview then add("side_preview", function() layout_do("side_preview") end) end
			if arrange_all then add("layout_for_all", function() layout_do("layout_for_all") end) end
			if arrange_all and not is_usual() then
				add("filter_always", function()
					local own = copy_of(filter)
					arrange_here({ sort = nil, filter = own, layout = nil })
					noted:record_change("all")
					around.show_message("“" .. around.resource.name .. "” now opens " .. (next(own) and "with this filter" or "without a filter"))
				end)
			end
		end
		if next(filter) then add("filter_none", function() filter_by({}) end) end
		return out
	end
	-- Above the list: the names of the columns. Pressing one sorts by it.
	local function head()
		--: returns(things.PageElement)
		local function named(name, id, label)
			--: is(name, String); is(id, String); is(label, String)
			--: returns(things.PageElement)
			local is_by = said("by") == id
			return { discriminator = "button", key = name, style_rule = rule(name), text = label .. (is_by and (said("direction") == "descending" and " ↓" or " ↑") or ""), accessible_name = around.label("sort_by_" .. id), press = arrange_here and function() order_by(id) end or nil }
		end
		local all = { named("head_title", "name", "Name") } --: is(all, List(things.PageElement))
		for i, one in ipairs(parts) do all[#all + 1] = named("head_" .. i, one.id, one.label) end
		return { discriminator = "group", key = "head", style_rule = rule("head"), accessible_name = "Columns", children = all }
	end
	local function picture_of(name)
		--: is(name, String)
		--: returns(Optional(pixel_images.PixelImage))
		local small = small_of(name)
		return small and small.picture or o.blank
	end
	local function document_of(name)
		--: is(name, String)
		--: returns(shown.DocumentView)
		local small = small_of(name)
		local cells = small and cells_of(name, small)
		if cells then return cells end
		local known = drawn[name]
		if not known then error("there is no table " .. name, 0) end
		return known.shown
	end
	-- Beside the list: what is said of the chosen things while they're several (way.Several). BESIDE: the size of their tiles, in sizes of the list's own at 100%.
	local BESIDE = 0.5
	local function beside_rule(name)
		--: is(name, String)
		--: returns(looks.StyleRule)
		return around.get_theme(kind.id, around.resource).folder(BESIDE, nil, true, kind.can_items_have_thumbnails, o.item_list_scroll_bar_width_rem)[name] or NONE
	end
	local function beside_row(key, is_unseen)
		--: is(key, String); is(is_unseen, Boolean)
		--: returns(List(things.TableCell))
		noted:record_read("entry " .. key)
		local small = nil --: is(small, Optional(way.Thumbnail))
		if not is_unseen then small = small_of(key) end
		return { seen_of(key, small, beside_rule, BESIDE) }
	end
	-- The chosen keys that the tiles beside the list were last made for, and their source: another one for other keys, as a source says by what it reads when it's different.
	local beside_keys, beside_source = {}, nil --: is(beside_keys, List(String)); is(beside_source, Optional(controls.ItemSource))
	local function several()
		--: returns(Optional(way.Several))
		noted:record_read("page")
		noted:record_read("all")
		noted:record_read("taken")
		if searching or is_squares() then return nil end
		local keys = made:list_selected_keys()
		if #keys < 2 then return nil end
		local is_same, tiled = #keys == #beside_keys, beside_source
		if is_same then for i, key in ipairs(keys) do is_same = is_same and beside_keys[i] == key end end
		if not is_same or not tiled then
			local index = {} --: is(index, Map(String, Number))
			for i, key in ipairs(keys) do index[key] = i end
			local new = { count_items = function() return #keys end, find_key_at = function(i) return keys[i] end, find_index_of = function(key)
				local i = index[key]
				return i or #keys + 1, i ~= nil
			end, get_name = function(key) return has.supply.name(key) end } --: is(new, controls.ItemSource)
			beside_keys, beside_source, tiled = keys, new, new
		end
		local supply, source = has.supply, tiled
		local own = { count = #keys, look = around.get_theme(kind.id, around.resource).folder(BESIDE, nil, true, kind.can_items_have_thumbnails, o.item_list_scroll_bar_width_rem), pictures = picture_of, documents = document_of, tiles = kind.can_items_have_thumbnails and function()
			return { discriminator = "table", key = "chosen", style_rule = beside_rule("table"), row_style_rule = beside_rule("row"), accessible_name = "Selected items", columns = { { name = "Preview" } }, content_key = "tiles", item_source = source, create_row_cells = beside_row }
		end or nil, summed = function() return arranging.summed(kind, supply, keys, around.written) end, read = function(unread)
			local want = supply.want
			if not want then return end
			for _, key in ipairs(unread) do
				for _, part in ipairs(kind.parts) do if part.of then want(key, part.id) end end
			end
		end } --: is(own, way.Several)
		return own
	end
	local is_due = false
	local view = { page = function()
		noted:record_read("page")
		local in_search = searching
		if in_search then return in_search.page(around.get_theme(kind.id, around.resource).search(scale)) end
		noted:record_read("all")
		lay_out()
		measure_if_needed(false)
		-- The settings were changed elsewhere, such as for all lists of this kind.
		if not is_first and not is_due and not is_same(sort, said_now().sort) then
			is_due = true
			kept:get_timer_queue():schedule_after(0, function()
				is_due = false
				arrange(true)
			end)
		end
		local now_squares, areas = is_squares() and squares_now() or nil, measured
		if now_squares and areas then
			local main = { discriminator = "text", key = "nothing", style_rule = rule("nothing"), text = trouble or areas.says() or areas.notes() or "", live_region_politeness = "status" } --: is(main, things.PageElement)
			if not trouble and areas.area("") then main = now_squares.thing() end
			return { title = around.resource.name, style_sheet = sheet(), header_elements = {}, main_element = main }
		end
		if squared then squared.leave() end
		local columns = {} --: is(columns, List(things.TableColumn))
		if kind.can_items_have_thumbnails then columns[1] = { name = "Preview" } end
		columns[#columns + 1] = { name = "Name" }
		if wides then for _, one in ipairs(parts) do columns[#columns + 1] = { name = one.label } end elseif #parts > 0 then columns[#columns + 1] = { name = "Properties" } end
		local main = { discriminator = "table", key = "all", style_rule = rule("table"), row_style_rule = rule("row"), state_names = over == "" and OVER or nil, accessible_name = around.resource.name, columns = columns, content_key = wides and "list" or "tiles",
			item_source = source, create_row_cells = wides and list_row or row, get_row_state_names = states_of, list_box = made, is_row_draggable = true } --: is(main, things.PageElement)
		if order.count() == 0 then
			made:restore_list_focus_when_list_reappears()
			main = { discriminator = "text", key = "nothing", style_rule = rule("nothing"), text = trouble or order.total() > 0 and "No items match the filter" or around.empty_text or "Empty folder", live_region_politeness = "status" }
		end
		return { title = around.resource.name, style_sheet = sheet(), header_elements = wides and order.count() > 0 and { head() } or {}, main_element = main }
	end, set_automatic_movement_paused = function(now)
		if now == is_still then return end
		is_still = now
		if squared then squared.keep_still(now) end
		if now then
			for key in pairs(shown_now) do if is_there(key) then names_still[key] = has.supply.name(key) end end
			return
		end
		local keys, is_all = {}, all_changed_still --: is(keys, List(String))
		for key in pairs(changed_still) do keys[#keys + 1] = key end
		changed_still, all_changed_still, names_still = {}, false, {}
		if is_closed then return end
		if is_all then took(nil) elseif #keys > 0 then took(keys) end
	end, notes = function()
		noted:record_read("page")
		noted:record_read("all")
		-- How far reading and measuring are is said here and not in the controls that started them: a control keeps its width while the window loads, so that what is
		-- right of it stays where it's clicked.
		if to_read > 0 then return "Read " .. json.serialize_number(to_read - left_to_read) .. " of " .. json.serialize_number(to_read) .. " files", true end
		if not measured or searching or not needs_measured() then return nil, false end
		local going = measured.says()
		if going then return going, true end
		return measured.notes(), false
	end, find_in_files = find_text, size = function() return WIDE, HIGH end, close = function(done)
		is_closed = true
		if measured then measured.stop() end
		local now = searching
		if now then now.close() end
		done()
	end, cancel = end_search, serialize_state = function()
		local own = {} --: is(own, Map(String, Json))
		for key, one in pairs(filter) do own[key] = one end
		local fields = { scale = scale, filter = { discriminator = "object", fields = own } } --: is(fields, Map(String, Json))
		if squared then fields.squares_root = squared.root() end
		local now = searching
		if now then search_was, fields.is_searching = now.out(), true end
		if search_was ~= nil then fields.search = search_was end
		return { discriminator = "object", fields = fields }
	end,
		actions = actions, choosers = function()
			noted:record_read("page")
			if searching then return {} end
			if arrange_here then return { sorting, filtering, laying } end
			return { filtering }
		end, pictures = picture_of, documents = document_of, zoom = function(by)
			scale = by and math.max(0.5, math.min(4, scale * by)) or 1
			noted:record_change("page")
			around.on_state_changed()
		end, check_for_changes = function()
			local links = {} --: is(links, List(Thing))
			for name in pairs(shown_now) do
				local one = thing_at(name)
				if one and one.type_name == thing.LINK then links[#links + 1] = one end
			end
			if #links > 0 then around.small_again(links) end
			-- Called after each of thousands of files that are moved.
			feed.ask()
		end, reload = function(done)
			local now = searching
			if now then now.again() end
			local all = {} --: is(all, List(Thing))
			-- Those that are shown; previews of others are made when they're shown.
			for name in pairs(shown_now) do
				local one = thing_at(name)
				if one then all[#all + 1] = one end
			end
			shown_now = {}
			around.small_again(all)
			feed.reload(done)
		end, is_paper = true, takes = function()
			noted:record_read("page")
			noted:record_read("all")
			-- An empty folder takes the pointer everywhere, otherwise the window could not be dragged.
			if searching or order.count() == 0 or is_squares() or around.get_theme(kind.id, around.resource).window > 0 then return nil end
			return { is_part = function(path)
				local outer, last = path:match("^(.*)/([^/]+)$")
				if not outer or not last then return false end
				-- The box of each item including its name, and the scroll bar.
				return last == "bar" or is_there(percent.decode(last)) and not is_there(percent.decode(outer:match("[^/]*$") or ""))
			end }
		end,
		side_preview = around.has_side_preview and { get_width_px = function()
			noted:record_read("page")
			local wide = layout and layout.preview == "true" and json.parse(layout.preview_wide or kind.layout.preview_wide or "") or nil
			return type(wide) == "number" and wide or nil
		end, set_wide = function(wide) change_layout(function(new) new.preview_wide = tostring(wide) end) end, several = several } or nil,
		things = { list_selected_resources = function() return searching and {} or chosen() end, has = function(one) return choice:is_key_selected(key_of(one)) end, choose = function(one) choice:set_selected_keys_and_activate_first({ key_of(one) }) end, came = function(names, told)
			-- It can take two listings until all of them are included.
			brought, chosen_then, waits, brought_told = names, choice_now(), 2, told
			choose_brought()
		end, held = function(now)
			if now == held then return end
			held = now
			hold()
			stays_due = false
			noted:record_change("all")
			if held_key then noted:record_change("entry " .. held_key) end
		end, renamed = function(from, to) if choice:is_key_selected(from) then choice:set_selected_keys_and_activate_first({ to }) end end, over = function(paths)
			local now = nil --: is(now, Optional(String))
			if searching then paths = nil end
			if paths then
				now = ""
				for _, path in ipairs(paths) do
					for part in path:gmatch("[^/]+") do
						local name = percent.decode(part)
						if is_there(name) and has.supply.is_folder(name) then now = name end
					end
				end
			end
			if now == over then return end
			over = now
			noted:record_change("page")
		end, hover = function(paths)
			local now = layout
			-- Tiles show their previews themselves.
			if searching or held or over or not wides or now and (now.hover == "false" or now.preview == "true" and around.has_side_preview) then return nil end
			for _, path in ipairs(paths) do
				for part in path:gmatch("[^/]+") do
					local key = percent.decode(part)
					if thing_at(key) then
						local small = small_of(key)
						if not small or not small.text and not small.picture then return nil end
						return { key = key, small = small }
					end
				end
			end
			return nil
		end, at = function(paths)
			if searching then return nil end
			local now_squares = is_squares() and squared or nil
			if now_squares then
				-- A square is the last part of its path, and can be in a thing that isn't in the list.
				for _, path in ipairs(paths) do
					local key = now_squares.key_of(percent.decode(path:match("[^/]*$") or ""))
					local one = key ~= "" and thing_at(key) or nil
					if one then return one end
					find_deep(key, nil)
				end
				return nil
			end
			for _, path in ipairs(paths) do
				for part in path:gmatch("[^/]+") do
					local one = thing_at(percent.decode(part))
					if one then return one end
				end
			end
			return nil
		end } } --: is(view, way.View)

	local is_begun = false
	local function begin()
		if is_begun then return end
		is_begun = true
		if was_searching then find_in_files() end
	end
	local own = { view = view, came = function(new, why)
		has, trouble = new, why
		took(nil)
		begin()
	end, changed = took, is_closed = function() return is_closed end, order = { count = order.count, key_at = order.key_at, index_of = function(key) return (order.index_of(key)) end, find_next_or_previous_target_key = order.find_next_or_previous_target_key },
		follow_list_order_changes = function(heard) list_order_followers[#list_order_followers + 1] = heard end,
		how = function() return copy_of(sort), copy_of(filter) end, redraw = function(key) noted:record_change("entry " .. key) end } --: is(own, Shown)
	return own
end

M.Feed = Feed
return M
