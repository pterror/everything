-- The command palette, which is the search window: asks each of its sources (pdog.palette_sources) for what fits the typed text, and orders what they give in one list: by how well the text fits
-- the name, then by what was chosen before for this text, then by the order of the sources. It's shown above the windows, and closes when something is picked.
--
--   finder.open(options) -> Finder, or nil and why. options:
--     show: pdog.presentation's open_palette. words: the initial text. selects: it's selected, so that typing replaces it. quit(): ends the program; nil: that can't be done here
--     list: a Listed: shows this list instead, which does its own searching. nil: files and actions
--     message: said under the field for as long as this window is open, or nil
--     wants: "all"; or "folder": only for choosing a folder. sources: what is searched, the first first. chosen: counts what is picked, and orders by it; nil: nothing is counted
--     complete(path, told): the paths that begin with this one; nil: files have no paths here. It's asked for what begins with / or ~, with ./ or ../, with file://,
--       or with a quotation mark, as a path that was copied elsewhere
--     open(at, name): for a path that was completed. picked(at): only for "folder"; nil: canceled
--     take(given, is_read): something was pasted into this window. It closes once is_read is called. small(at): the preview of a thing. closed(lost)
--     conditions: the text can have conditions (pdog.search_query; pdog.condition_input makes this). tokens(text): each name with its value, shown as a
--       token. suggest(text, caret): how the piece at the caret could go on, listed among the items; picking one puts it in the text. nil: the text is words. Not for `list`
--     keys: for giving the actions here other keys: shown(id): its key now; listen: pdog.key_setting's. nil: that can't be done here
--   Finder: close(). copy(offered): to the clipboard; also works while one of its items runs. listed() -> the items that are listed, in their order, and whether a search for more was still going on when it closed
local arranging = require("pdog.list_sorting")
local bindings = require("ui.input_bindings")
local controls = require("ui.control")
local editors = require("text.editor")
local keeping = require("ui.persistent_state")
local key_setting = require("pdog.key_setting")
local pixel_images = require("draw.pixel_image")
local seens = require("pdog.theme")
local presentations = require("pdog.presentation")
local palettes = require("ui.palette")
local recently_closed = require("pdog.recently_closed")
local results = require("results")
local selections = require("window.data_exchange")
local sources = require("pdog.palette_sources")
local texts = require("unicode.text_operations")

local M = {}

--: Known = { at = String, name = String, is_folder = Boolean, note = String }
-- title: of the window. help: what can be typed. nothing(words): said if there is nothing. ask: as of ui.palette
local SearchableList = {} --: is_interface(SearchableList)
SearchableList.title = {} --: is_interface_field(SearchableList.title, String)
SearchableList.help = {} --: is_interface_field(SearchableList.help, String)
function SearchableList.nothing(search_words)
	--: is(search_words, String)
	--: returns(String)
end
SearchableList.ask = {} --: is_interface_field(SearchableList.ask, palettes.SearchFunction)
local Keys = {} --: is_interface(Keys)
function Keys.shown(action_id)
	--: is(action_id, String)
	--: returns(Optional(String))
end
function Keys.listen(action_id)
	--: is(action_id, String)
	--: returns(key_setting.Listening)
end
local Conditions = {} --: is_interface(Conditions)
function Conditions.suggest(search_text, caret_position)
	--: is(search_text, String); is(caret_position, Number)
	--: returns(List(arranging.Suggestion))
end
function Conditions.tokens(search_text)
	--: is(search_text, String)
	--: returns(List(editors.TextToken))
end
--: Options = { conditions = Optional(Conditions), keys = Optional(Keys), message = Optional(String), list = Optional(SearchableList), result_filter = String, initial_text = String, selects = Optional(Boolean), open_palette = Function({ presentations.PaletteOptions }, { Optional(presentations.PaletteWindow), Optional(String) }), quit = Optional(Function({}, {})), reopen = Optional(Function({}, { Optional(recently_closed.ReopenClosedAction) })), sources = List(sources.Source), chosen = Optional(sources.Chosen), schedule = Optional(Function({ Function({}, {}), Optional(Number) }, {})), complete = Optional(Function({ String, Function({ List(Known) }, {}) }, {})), open = Function({ String, String }, {}), picked = Function({ Optional(String) }, {}), find_thumbnail_by_address = Function({ String }, { Optional(palettes.ItemThumbnail) }),
--:   get_theme = Function({}, { seens.Theme }), blank = pixel_images.PixelImage, now_ms = Function({}, { Number }), find_accepted_media_type = Function({ selections.DataOffer }, { Optional(String) }), on_drop_or_paste = Function({ selections.DataOffer, Function({}, {}) }, {}), on_closed = Function({ Optional(String) }, {}) }
--: is_data_type(Options)
--: extends(Options, presentations.PaletteOpener)
--: Finder = { listed = Function({}, { List(palettes.PaletteItem), Boolean }), words = Function({}, { Optional(String) }), close = Function({}, {}), copy = Function({ selections.DataSource }, {}) }

-- Actions are only matched from the start of their words, so that “move” doesn't find “Remove”.
local function begins(text, words)
	--: is(text, String)
	--: is(words, String)
	--: returns(Boolean)
	text = " " .. texts.lowercase_ascii(text)
	for word in texts.lowercase_ascii(words):gmatch("%S+") do if not text:find(" " .. word, 1, true) then return false end end
	return true
end
M.matches_word_prefixes = begins
local function matches(text, words)
	--: is(text, String)
	--: is(words, String)
	--: returns(Boolean)
	text = texts.lowercase_ascii(text)
	for word in texts.lowercase_ascii(words):gmatch("%S+") do if not text:find(word, 1, true) then return false end end
	return true
end
M.matches = matches

-- That many are listed at once; typing finds the others.
local MOST_AMONG = 500
function M.searchable_list_from_items(title, items)
	--: is(title, String); is(items, List(palettes.PaletteItem))
	--: returns(SearchableList)
	return { title = title, help = "Text or file name", nothing = function(words) return "No matches for “" .. words .. "”" end, ask = function(words, give)
		--: is(words, String); is(give, Function({ List(palettes.PaletteItem) }, {}))
		local out = {} --: is(out, List(palettes.PaletteItem))
		for _, one in ipairs(items) do
			if #out == MOST_AMONG then break end
			if matches(one.label .. " " .. (one.search_terms or ""), words) then out[#out + 1] = one end
		end
		give(out)
		return nil
	end }
end

-- Whether a text is a path, which is completed as one and has no conditions.
local function is_path(words)
	--: is(words, String)
	--: returns(Boolean)
	return words:find("^[~/\"']") ~= nil or words:find("^%.%.?/") ~= nil or words:find("^file://") ~= nil
end


--: local Typed = { caret = Function({}, { Number }), replace = Function({ Number, Number, String }, {}) }

-- After so long, the window says which sources still look.
local SLOW_MS = 700

function M.open(o)
	--: is(o, Options)
	--: returns(Optional(Finder), Optional(String))
	local kept, opened, is_over, wants_folder, is_searching = keeping.new(nil), nil, false, o.result_filter == "folder", false --: is(is_searching, Boolean)
	--: is(opened, Optional(presentations.PaletteWindow))
	local again = nil --: is(again, Optional(Function({}, {})))
	-- Each source is opened when it's first asked. One that can't be had is only in `whys`, with why.
	local opened_by, whys, said = {}, {}, nil --: is(opened_by, Map(String, sources.Asked)); is(whys, Map(String, String)); is(said, Optional(String))
	-- Of the text that was asked last: the labels of the sources that haven't ended, in their order, what those that failed said, and since when it's looked.
	local looking, failed, asked_at, is_slow = {}, {}, 0, false --: is(looking, List(String)); is(failed, List(String))
	local changed = nil --: is(changed, Optional(Function({}, {})))
	-- What listens for the key of an action, and what came of the last one, until the next key. spoken_at: the key of that action's item.
	local listening, told, spoken_at = nil, nil, "" --: is(listening, Optional(key_setting.Listening)); is(told, Optional(String))
	local got_keys = {} --: is(got_keys, Set(String))
	local function status()
		--: returns(Optional(String))
		local parts = {} --: is(parts, List(String))
		if is_slow and #looking > 0 then parts[1] = "Still searching: " .. table.concat(looking, ", ") end
		for _, one in ipairs(failed) do parts[#parts + 1] = one end
		local own, message = #parts > 0 and table.concat(parts, " · ") or nil, o.message
		return own and message and own .. "\n" .. message or own or message
	end
	local function tell_slow()
		--: returns()
		-- Not by the clock: a timer of a browser can come a moment early, and each asking sets this one anew.
		if #looking == 0 then return end
		is_slow = true
		if changed then changed() end
	end
	local function finish(at)
		--: is(at, Optional(String))
		--: returns()
		if is_over then return end
		is_over = true
		if opened then opened.close() end
		if wants_folder then o.picked(at) end
	end
	local function item_of(one, is_first)
		--: is(one, Known)
		--: is(is_first, Boolean)
		--: returns(palettes.PaletteItem)
		return { is_first = is_first, key = one.at, label = one.name, secondary_text = one.note, shortcut_text = nil, get_thumbnail = function() return o.find_thumbnail_by_address(one.at) end, run = function()
			if wants_folder then return o.picked(one.at) end
			o.open(one.at, one.name)
		end }
	end
	local function action_of(item)
		--: is(item, palettes.PaletteItem)
		--: returns(Optional(String))
		return item.key:match("^do (.+)$")
	end
	local function begin_listening(item)
		--: is(item, palettes.PaletteItem)
		--: returns()
		local keys, id = o.keys, action_of(item)
		if not keys or not id then return end
		listening, told, spoken_at = keys.listen(id), nil, item.key
		if changed then changed() end
	end
	local function hear(key)
		--: is(key, controls.Key)
		--: returns(Boolean)
		local now = listening
		if not now then
			if told then
				told = nil
				if changed then changed() end
			end
			return false
		end
		local said_now = now.hear(key)
		if said_now then
			listening, told = nil, said_now ~= "" and said_now or nil
			for id in pairs(now.changed) do got_keys[id] = true end
		end
		if changed then changed() end
		return true
	end
	local list, conditions = o.list, o.conditions
	-- What replaces a piece of the typed text, once the palette is there.
	local typed = nil --: is(typed, Optional(Typed))
	local title = list and list.title or wants_folder and "Choose a folder" or o.selects and "Go to location" or "Search files and actions"
	local palette = palettes.new({ ui_state = kept, now_ms = o.now_ms, accessible_name = title, help_text = list and list.help or o.selects and "Path" or wants_folder and "Folder name" .. (o.complete and ", or a path such as ~/Documents" or "") or "Search files and actions", get_style_sheet = function() return o.get_theme().palette end, empty_image = o.blank, add_shortcut_label = "Add shortcut", find_shortcut_action = function(item)
		if not o.keys or not action_of(item) then return nil end
		return function() begin_listening(item) end
	end, find_hint = function(item)
		local keys, id = o.keys, action_of(item)
		if keys and id and got_keys[id] then return keys.shown(id) end
		return item.shortcut_text
	end, get_details_override = function(item)
		if item.key ~= spoken_at then return nil end
		return listening and listening.says() or told
	end, close_palette = function()
		-- `picked` or `open` has been called already.
		is_over = true
		local window = opened
		if window then
			window.allow_next_window_activation()
			window.close()
		end
	end, get_no_results_message = function(words) return list and list.nothing(words) or words == "" and "No recent items" or is_searching and "Searching…" or said or status() or "No results for “" .. words .. "”" end, get_status_text = function() return not list and status() or nil end, find_tokens = conditions and not list and function(text) return is_path(text) and {} or conditions.tokens(text) end or nil, search = function(words, add, later)
		if list then return list.ask(words, add, later) end
		said, looking, failed, asked_at, is_slow, is_searching = nil, {}, {}, o.now_ms(), false, false
		local complete = o.complete
		if complete and is_path(words) then
			later(function() complete(words, function(all)
				local out = {} --: is(out, List(palettes.PaletteItem))
				for _, one in ipairs(all) do if one.is_folder or not wants_folder then out[#out + 1] = item_of(one, true) end end
				add(out)
			end) end)
			return nil
		end
		local field = typed
		if conditions and field then
			local offered = {} --: is(offered, List(palettes.PaletteItem))
			for i, one in ipairs(conditions.suggest(words, field.caret())) do
				-- A value for a name that is typed comes first, as nothing else can be meant; a name for a word is ranked like what begins with the word, behind the things that do.
				offered[i] = { key = "condition " .. one.label, label = one.label, secondary_text = one.note or "", should_keep_palette_open = true, is_first = one.is_value or nil, rank = not one.is_value and sources.rank(2, 0, #o.sources, #o.sources) or nil, run = function() field.replace(one.from_byte, one.to_byte, one.text) end }
			end
			if #offered > 0 then add(offered) end
		end
		local queries, has_explicit_scope = sources.assign_search_texts(o.sources, words)
		local ready, stops = {}, {} --: is(ready, List({ search_source_query = sources.SearchSourceQuery, asked = sources.Asked, place = Number })); is(stops, List(results.Operation))
		local place_of = {} --: is(place_of, Map(String, Number))
		for place, source in ipairs(o.sources) do place_of[source.id] = place end
		for _, query in ipairs(queries) do
			local source = query.queried_source
			local now = opened_by[source.id]
			if not now and not whys[source.id] then
				local new, why = source.open({ copy = function(text)
					local window = opened
					if window then window.set_clipboard(selections.create_text_source(text)) end
				end })
				now = new
				if new then opened_by[source.id] = new else whys[source.id] = why or "It isn't available." end
			end
			if now then ready[#ready + 1] = { search_source_query = query, asked = now, place = place_of[source.id] or 0 }
			elseif query.is_queried_source_named then said = (said and said .. " " or "") .. source.label .. ": " .. (whys[source.id] or "") end
		end
		-- An address that no source has is said, instead of nothing being found.
		if has_explicit_scope and #queries == 0 then said = "No such source." end
		local left, is_any, chosen = #ready, false, o.chosen
		is_searching = left > 0
		if left == 0 then add({}) end
		-- Whoever asks again stops these; what comes from them afterwards is no more about what is shown.
		local mine, is_stopped = looking, false
		for i, one in ipairs(ready) do mine[i] = one.search_source_query.queried_source.label end
		for _, one in ipairs(ready) do
			local source, search_text, folded, is_ended = one.search_source_query.queried_source, one.search_source_query.text_for_queried_source, {}, false --: is(folded, List(String))
			local id, label = source.id, source.label
			for word in texts.lowercase_ascii(search_text):gmatch("%S+") do folded[#folded + 1] = word end
			local function ended(why)
				--: is(why, Optional(String))
				--: returns()
				if is_ended or is_stopped then return end
				is_ended = true
				for i, name in ipairs(mine) do if name == label then
					table.remove(mine, i)
					break
				end end
				if why then failed[#failed + 1] = label .. ": " .. why end
				left = left - 1
				if left == 0 then is_searching = false end
				if left == 0 and not is_any then add({}) elseif (why or is_slow) and changed then changed() end
			end
			local function ask() local running = one.asked.ask(search_text, function(entries)
				local items = {} --: is(items, List(palettes.PaletteItem))
				for i, entry in ipairs(entries) do
					local item = entry.item
					local own = id .. " " .. item.key
					if not item.is_first and not item.is_creation_offer and #folded > 0 then item.rank = sources.rank(entry.fit or sources.find_best_name_fit({ item.label, unpack(item.alternative_palette_item_names or {}) }, folded) or 5, chosen and chosen.score(search_text, own) or 0, one.place, #o.sources) end
					if chosen and not item.is_creation_offer then
						local run = item.run
						item.run = function()
							chosen.choose(search_text, own)
							run()
						end
					end
					items[i] = item
				end
				if #items == 0 then return end
				is_any = true
				add(items)
			end, ended, function() if again then again() end end)
			if running then stops[#stops + 1] = running end end
			if source.is_at_once then ask() else later(function() if not is_stopped then ask() end end) end
		end
		local wake = o.schedule
		if wake and #mine > 0 then wake(tell_slow, asked_at + SLOW_MS) end
		return { cancel = function()
			is_stopped = true
			for _, one in ipairs(stops) do one.cancel() end
		end }
	end })
	again, changed, typed = palette.repeat_search, palette.invalidate_page, { caret = palette.get_caret_offset, replace = palette.replace_text }
	if o.initial_text ~= "" then
		palette.set_text(o.initial_text)
		if o.selects then palette.select_all() end
	end
	local commands = palette.create_commands()
	local quit = o.quit
	if quit then commands.quit = bindings.command_from_function(quit) end
	local reopen = o.reopen and o.reopen()
	if reopen then commands.reopen_closed = bindings.command_from_function(function()
		reopen.run()
		finish(nil)
	end) end
	commands["palette set key"] = { run = function()
		local item = palette.get_active_item()
		if not o.keys or not item or not action_of(item) then return false end
		begin_listening(item)
		return true
	end }
	commands["palette close"] = bindings.command_from_function(function() finish(nil) end)
	local window, why = o.open_palette({ title = title, ui_state = kept, page = palette.get_page, pictures = palette.find_image, commands = commands, hear = hear, get_theme = o.get_theme, takes = function(given)
		return not (wants_folder or list) and o.find_accepted_media_type(given) or nil
	end, take = function(given)
		o.on_drop_or_paste(given, function() finish(nil) end)
	end, on_closed = function(lost)
		palette.cancel_search()
		-- It was closed from outside.
		if not is_over and wants_folder then o.picked(nil) end
		is_over = true
		o.on_closed(lost)
	end })
	if not window then return nil, why end
	opened = window
	return { copy = window.set_clipboard, close = function() finish(nil) end, listed = function() return palette.list_items(), is_searching end, words = function()
		if is_over or list or wants_folder then return nil end
		return palette.get_text()
	end }, nil
end

return M
