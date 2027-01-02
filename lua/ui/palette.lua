-- A search field with a list of matching items, such as commands or files, like a combobox with a listbox in ARIA. The focus stays in the
-- field. The palette doesn't read keys itself, but provides commands for ui.input_bindings.
local input_bindings = require("ui.input_bindings")
local change_tracking = require("object_store.change_tracking")
local controls = require("ui.control")
local text_editors = require("text.editor")
local text_fields = require("ui.text_field")
local persistent_state = require("ui.persistent_state")
local list_boxes = require("ui.list")
local style_sheets = require("ui.style_sheets")
local pixel_images = require("draw.pixel_image")
local results = require("results")
local page_description = require("ui.page_description")
local timer_queues = require("ui.timer")

local M = {}

local DESTRUCTIVE = { "destructive" } --: is(DESTRUCTIVE, List(String))

-- symbol_text: displayed before the label instead of a picture, such as "✓" for the current choice.
--: ItemThumbnail = { image = Optional(pixel_images.PixelImage), text = Optional(String), symbol_text = Optional(String) }
-- key: only the first of several items with the same key is displayed, or the one with should_replace_same_key, whenever it's added. The
-- better rank of both applies.
-- is_creation_offer: it isn't something that was found, but offers to create it. If the user presses Enter before it appears, it isn't run.
-- rank: items with a lower rank come first, and before all without one. is_first: comes before all items without it, whenever it's added.
-- is_last: comes after the others while the field is empty.
-- alternative_palette_item_names: other names that people know it by, which aren't displayed; they are in search_terms too.
-- search_terms: additional terms that aren't displayed. secondary_text: displayed in a muted color. shortcut_text: a hint at the end of the
-- row.
-- get_thumbnail: called while drawing. should_keep_palette_open: the palette stays open when the item runs, such as for searching elsewhere
-- too.
-- run_in_location: for items that open something. Opens it in a "new_tab" or "new_window". nil: it can only open in one place.
--: PaletteItem = {
--:   is_destructive = Optional(Boolean), should_replace_same_key = Optional(Boolean), is_creation_offer = Optional(Boolean),
--:   should_keep_palette_open = Optional(Boolean), is_first = Optional(Boolean), rank = Optional(Number), is_last = Optional(Boolean),
--:   key = String, label = String, alternative_palette_item_names = Optional(List(String)), search_terms = Optional(String), secondary_text = Optional(String), shortcut_text = Optional(String),
--:   get_thumbnail = Optional(Function({}, { Optional(ItemThumbnail) })), run = Function({}, {}),
--:   run_in_location = Optional(Function({ String }, {})),
--: }
--: is_data_type(PaletteItem)
-- search(text, add, run_later): called after each change of the text. add(items) can be called any number of times, also later. Items for a
-- previous text are ignored.
-- run_later(callback): calls the callback when the user pauses typing, or immediately if nothing was typed. If the text changes before
-- that, doesn't call it.
--: SearchFunction = Function({ String, Function({ List(PaletteItem) }, {}), Function({ Function({}, {}) }, {}) }, { Optional(results.Operation) })
-- close_palette: called before an item runs, or when the user closes the palette. help_text: displayed while the field is empty.
-- get_no_results_message(text): returns the message if there are no results.
-- find_tokens: as in Field:set_token_reader().
-- find_shortcut_action(item): returns what a press on the last column of the active item does. nil: the column only displays the hint.
-- add_shortcut_label: its text for items without a hint.
-- find_hint, get_details_override: return texts that replace the shortcut_text and secondary_text of an item, because these can change
-- while the list is open.
--: PaletteOptions = {
--:   find_shortcut_action = Optional(Function({ PaletteItem }, { Optional(Function({}, {})) })), add_shortcut_label = Optional(String),
--:   find_hint = Optional(Function({ PaletteItem }, { Optional(String) })), get_details_override = Optional(Function({ PaletteItem }, { Optional(String) })),
--:   ui_state = persistent_state.UiState, now_ms = Function({}, { Number }), accessible_name = String, get_style_sheet = Function({}, { style_sheets.StyleSheet }),
--:   empty_image = pixel_images.PixelImage, help_text = String, get_no_results_message = Function({ String }, { String }),
--:   get_status_text = Optional(Function({}, { Optional(String) })), search = SearchFunction, close_palette = Function({}, {}),
--:   find_tokens = Optional(Function({ String }, { List(text_editors.TextToken) })),
--: }
--: is_data_type(PaletteOptions)
-- get_page, find_image: for ui.window_renderer. create_commands: returns "palette next", "palette before", "palette run", "palette run in
-- tab", "palette run in window" and "palette close".
-- list_items: returns all displayed items in order. The list must not be changed.
-- get_caret_offset: in bytes. replace_text(start, end, text): replaces a range and moves the caret to its end, for items that complete the
-- text. The search runs again for the new text.
--: Palette = {
--:   get_page = Function({}, { page_description.Page }), find_image = Function({ String }, { Optional(pixel_images.PixelImage) }),
--:   create_commands = Function({}, { input_bindings.Commands }), get_active_item = Function({}, { Optional(PaletteItem) }), list_items = Function({}, { List(PaletteItem) }),
--:   get_text = Function({}, { String }), set_text = Function({ String }, {}), select_all = Function({}, {}), repeat_search = Function({}, {}),
--:   invalidate_page = Function({}, {}), cancel_search = Function({}, {}), get_caret_offset = Function({}, { Number }),
--:   replace_text = Function({ Number, Number, String }, {}),
--: }

-- In milliseconds. Waiting for this long after the last key avoids searching while the user is still typing.
local TYPING_PAUSE_MS = 90
local EMPTY_STYLE_RULE = {} --: is(EMPTY_STYLE_RULE, style_sheets.StyleRule)

local function get_rank(item)
	--: is(item, PaletteItem)
	--: returns(Number)
	return item.is_first and 0 or item.rank or math.huge
end

function M.new(options)
	--: is(options, PaletteOptions)
	--: returns(Palette)
	local ui_state, noted, order, by_key, running, token, has_moved = options.ui_state, change_tracking.create_change_log(), {}, {}, nil, 0, false
	--: is(order, List(PaletteItem)); is(by_key, Map(String, Number)); is(running, Optional(results.Operation)); is(token, Number)
	local function item_of(key)
		--: is(key, Optional(String))
		--: returns(Optional(PaletteItem))
		local index = by_key[key or ""]
		return index and order[index] or nil
	end
	local source = { count_items = function()
		noted:record_read("all")
		return #order
	end, find_key_at = function(i)
		local item = order[i]
		return item and item.key
	end, find_index_of = function(key)
		local index = by_key[key]
		return index or #order + 1, index ~= nil
	end, get_name = function(key)
		local item = item_of(key)
		return item and item.label or key
	end } --: is(source, controls.ItemSource)
	local list_selection = ui_state:get_list_selection("all")
	local function get_active_item()
		--: returns(Optional(PaletteItem))
		return item_of(list_selection.active_key) or order[1]
	end
	local function run_item(item)
		--: is(item, Optional(PaletteItem))
		--: returns()
		if not item then return end
		if not item.should_keep_palette_open then options.close_palette() end
		item.run()
	end
	-- Returns whether the item was run. If it can only open in one place, it isn't.
	local function run_item_in_location(item, location)
		--: is(item, Optional(PaletteItem)); is(location, String)
		--: returns(Boolean)
		local run_in_location = item and item.run_in_location
		if not item or not run_in_location then return false end
		if not item.should_keep_palette_open then options.close_palette() end
		run_in_location(location)
		return true
	end
	local list_box = list_boxes.new({ name = options.accessible_name, item_source = source, source_queries = ui_state:get_item_query_queue():create_queries_for_source(source), list_selection = list_selection, should_open_on_single_press = true, open_items = function(keys) run_item(item_of(keys[1])) end })
	local function cancel_search()
		token = token + 1
		local previous_operation = running
		running = nil
		if previous_operation then previous_operation.cancel() end
	end
	-- is_current: the displayed items match the current text. should_run_first_item: run the first item as soon as they do.
	local is_current, should_run_first_item = true, false --: is(is_current, Boolean); is(should_run_first_item, Boolean)
	local timer, delayed_searches = nil, {} --: is(timer, Optional(timer_queues.Timer)); is(delayed_searches, List(Function({}, {})))
	-- is_typed: the text has changed, so the items for the previous text are removed immediately, because the user could run one of them.
	-- Otherwise, they stay until the first new ones arrive, to avoid flickering.
	local function start_search(search_text, is_typed)
		--: is(search_text, String); is(is_typed, Boolean)
		--: returns()
		cancel_search()
		local search_token, has_previous_items = token, true
		if is_typed then
			order, by_key, has_moved = {}, {}, false
			noted:record_change("all")
		end
		local new_operation = options.search(search_text, function(items)
			if search_token ~= token then return end
			if has_previous_items then order, by_key, has_previous_items, has_moved = {}, {}, false, false end
			for _, item in ipairs(items) do
				local rank, known_at = get_rank(item), by_key[item.key]
				local known_item = known_at and order[known_at]
				if known_at and known_item then
					if not item.should_replace_same_key or known_item.should_replace_same_key then continue end
					table.remove(order, known_at)
					rank = math.min(rank, get_rank(known_item))
					item.is_first, item.rank = known_item.is_first or item.is_first, rank < math.huge and rank or nil
				end
				local index = #order + 1
				while index > 1 and get_rank(order[index - 1] or item) > rank do index = index - 1 end
				-- An item that replaces another one with the same rank keeps its position.
				if known_at and index > known_at and get_rank(order[known_at] or item) >= rank then index = known_at end
				table.insert(order, index, item)
				for i = math.min(index, known_at or index), #order do by_key[(order[i] or item).key] = i end
			end
			local first_item = order[1]
			if first_item and not has_moved then list_selection:set_selected_keys_and_activate_first({ first_item.key }) end
			noted:record_change("all")
			-- If there are no items yet, Enter still waits.
			is_current = #order > 0
			if should_run_first_item and first_item then
				should_run_first_item = false
				-- The user hasn't seen yet that nothing else was found.
				if not first_item.is_creation_offer then run_item(first_item) end
			end
		end, function(run)
			if not is_typed then return run() end
			local scheduled_searches = delayed_searches
			scheduled_searches[#scheduled_searches + 1] = run
			if timer then return end
			timer = ui_state:get_timer_queue():schedule_after(TYPING_PAUSE_MS, function()
				timer, delayed_searches = nil, {}
				for _, run_search in ipairs(scheduled_searches) do if search_token == token then run_search() end end
			end)
		end)
		if search_token == token then running = new_operation end
	end
	local field = ui_state:get_text_field("words", { now_ms = options.now_ms, on_text_changed = function(text)
		local previous_timer = timer
		if previous_timer then ui_state:get_timer_queue():cancel_timer(previous_timer) end
		timer, delayed_searches = nil, {}
		is_current, should_run_first_item = false, false
		start_search(text(), true)
	end })
	field:set_token_reader(options.find_tokens)
	field:request_focus()
	start_search(field:get_text(), false)
	local function move_by_items(item_delta)
		--: is(item_delta, Number)
		--: returns()
		if #order == 0 then return end
		local active_index = by_key[list_selection.active_key or ""] or 0
		local item = order[(active_index - 1 + item_delta) % #order + 1]
		has_moved = true
		if item then list_selection:set_selected_keys_and_activate_first({ item.key }) end
	end
	local function get_thumbnail(key)
		--: is(key, String)
		--: returns(Optional(ItemThumbnail))
		local item = item_of(key)
		local load_thumbnail = item and item.get_thumbnail
		return load_thumbnail and load_thumbnail() or nil
	end
	local function create_row_cells(key)
		--: is(key, String)
		--: returns(List(page_description.TableCell))
		noted:record_read("all")
		local item, thumbnail = item_of(key), get_thumbnail(key)
		local style_sheet = options.get_style_sheet()
		local cell = { style_rule = style_sheet.small or EMPTY_STYLE_RULE, text = thumbnail and thumbnail.symbol_text or "" } --: is(cell, page_description.TableCell)
		if thumbnail and thumbnail.image then cell = { style_rule = style_sheet.small or EMPTY_STYLE_RULE, page_element = { discriminator = "picture", key = "picture", style_rule = style_sheet.seen, picture_name = key, alternative_text = "" } } end
		local note = item and item.secondary_text or thumbnail and thumbnail.text and thumbnail.text:gsub("%s+", " ") or ""
		local details_cell, details_override = { style_rule = style_sheet.note or EMPTY_STYLE_RULE, text = note }, item and options.get_details_override and options.get_details_override(item) --: is(details_cell, page_description.TableCell)
		if details_override then details_cell = { style_rule = style_sheet.note or EMPTY_STYLE_RULE, page_element = { discriminator = "text", key = "says", style_rule = style_sheet.says, text = details_override, live_region_politeness = "status" } } end
		local press = item and item == get_active_item() and options.find_shortcut_action and options.find_shortcut_action(item) or nil
		local shortcut_text = item and item.shortcut_text --: is(shortcut_text, Optional(String))
		if item and options.find_hint then shortcut_text = options.find_hint(item) end
		local hint = { style_rule = style_sheet.hint or EMPTY_STYLE_RULE, text = shortcut_text or "" } --: is(hint, page_description.TableCell)
		if item and press then hint = { style_rule = style_sheet.hint or EMPTY_STYLE_RULE, page_element = { discriminator = "button", key = "key", style_rule = style_sheet.key, text = shortcut_text or options.add_shortcut_label or "", press = function()
			press()
			-- Keep the focus in the text.
			field:request_focus()
		end } } end
		return { cell, { style_rule = style_sheet.label or EMPTY_STYLE_RULE, state_names = item and item.is_destructive and DESTRUCTIVE or nil, text = item and item.label or "" }, details_cell, hint }
	end
	return { get_active_item = get_active_item, list_items = function() return order end, cancel_search = cancel_search, get_text = function() return field:get_text() end, set_text = function(text)
		field.edited_text:set_text(text)
		field:record_change()
	end, get_caret_offset = function() return field.edited_text.caret end, replace_text = function(start_byte, end_byte, text)
		if field:replace_range(start_byte, end_byte, text) then field:request_focus() end
	end, select_all = function() field.edited_text:select_all() end, repeat_search = function() start_search(field:get_text(), false) end, invalidate_page = function() noted:record_change("all") end, get_page = function()
		noted:record_read("all")
		local style_sheet = options.get_style_sheet()
		local like = { { style_rule = style_sheet.small or EMPTY_STYLE_RULE, page_element = { discriminator = "picture", key = "picture", style_rule = style_sheet.seen, picture_name = "", alternative_text = "" } }, { style_rule = style_sheet.label or EMPTY_STYLE_RULE, text = "" }, { style_rule = style_sheet.note or EMPTY_STYLE_RULE, text = "" }, { style_rule = style_sheet.hint or EMPTY_STYLE_RULE, text = "" } } --: is(like, List(page_description.TableCell))
		local main = { discriminator = "table", key = "all", sample_cells = like, style_rule = style_sheet.table, row_style_rule = style_sheet.row, accessible_name = options.accessible_name, columns = { { name = "Preview" }, { name = "Name" }, { name = "Details" }, { name = "Shortcut" } }, item_source = source, create_row_cells = create_row_cells, list_box = list_box } --: is(main, page_description.PageElement)
		if #order == 0 then main = { discriminator = "text", key = "nothing", style_rule = style_sheet.nothing, text = options.get_no_results_message(field:get_text()), live_region_politeness = "status" } end
		local top = { { discriminator = "field", key = "words", style_rule = style_sheet.words, accessible_name = options.accessible_name, text_field = field } } --: is(top, List(page_description.PageElement))
		if field:get_text() == "" then top[2] = { discriminator = "text", key = "help", style_rule = style_sheet.help, text = options.help_text } end
		-- Only displayed while there are items. Otherwise, there is the message for no results.
		local status = #order > 0 and options.get_status_text and options.get_status_text() or nil
		if status then top[#top + 1] = { discriminator = "text", key = "status", style_rule = style_sheet.help, text = status, live_region_politeness = "status" } end
		return { title = options.accessible_name, style_sheet = style_sheet, header_elements = top, main_element = main }
	end, find_image = function(name)
		local thumbnail = get_thumbnail(name)
		return thumbnail and thumbnail.image or options.empty_image
	end, create_commands = function()
		return { ["palette next"] = input_bindings.command_from_function(function() move_by_items(1) end), ["palette before"] = input_bindings.command_from_function(function() move_by_items(-1) end), ["palette run"] = input_bindings.command_from_function(function() if is_current then run_item(get_active_item()) else should_run_first_item = true end end),
			["palette close"] = input_bindings.command_from_function(options.close_palette), ["palette run in tab"] = { run = function() return is_current and run_item_in_location(get_active_item(), "new_tab") end }, ["palette run in window"] = { run = function() return is_current and run_item_in_location(get_active_item(), "new_window") end } }
	end }
end

return M
