-- The search window of a page (pdog.command_palette), and what is searched in it: actions, open windows, what was open before, and what only the computer can search (pdog.search).
--
--   search.new(options) -> { find, set_there }
--     find(from, got, list, into): opens it. from: the window it's for. got(address): a folder is wanted. list: only what is in it. into(address): what is picked is given to this instead of being opened
--     set_there(search): the computer's, once it's known; until then, only what the page has itself is searched
--     options: windows(): the open ones, the last used last. recent(): addresses, the last used first. begins: the address that the page began with
--       known(at): what the page knows about it. small_of(at): its small version. go(at, from): opens it; from: the window that the search was opened for, where a folder can go on
--       look: browser_client.browser_appearance's. show: opens a palette. seen, blank, now_ms, wake, log: as elsewhere in the page
local finders = require("pdog.command_palette")
--: local page_settings_module = require("browser_client.browser_appearance")
local palettes = require("ui.palette")
local pixel_images = require("draw.pixel_image")
local presentations = require("pdog.presentation")
local recently_closed = require("pdog.recently_closed")
local results = require("results")
local searches = require("pdog.search")
local seens = require("pdog.theme")
local shipped = require("pdog.default_configuration")
local sources = require("pdog.palette_sources")
local thing_windows = require("pdog.resource_window")

local M = {}

--: local Own = thing_windows.ResourceWindow
--: Found = { at = String, name = String, is_folder = Boolean, note = String }
--: Options = { windows = Function({}, { List(Own) }), recent = Function({}, { List(String) }), closed = recently_closed.ClosedWindowHistory, reopen = Function({ recently_closed.Entry }, {}), now_unix_seconds = Function({}, { Number }), begins = String, known = Function({ String }, { Found }), small_of = Function({ String }, { Optional(palettes.ItemThumbnail) }), go = Function({ String, Optional(Own) }, {}), look = page_settings_module.PageSettings, show = Function({ presentations.PaletteOptions }, { Optional(presentations.PaletteWindow), Optional(String) }), seen = Function({}, { seens.Theme }), blank = pixel_images.PixelImage, now_ms = Function({}, { Number }), wake = Function({ Function({}, {}), Optional(Number) }, {}), log = Function({ String }, {}) }
--: is_data_type(Options)
--: Search = { find = Function({ Optional(Own), Optional(Function({ Optional(String) }, {})), Optional(finders.SearchableList), Optional(Function({ String }, {})) }, {}), set_there = Function({ searches.Search }, {}) }

function M.new(o)
	--: is(o, Options)
	--: returns(Search)
	local search, finder = nil, nil --: is(search, Optional(searches.Search)); is(finder, Optional(finders.Finder))
	-- As pdog.open_folder_search does on the computer. ended(whether there are contents that "all" would search besides)
	local function look_for(words, add, ended, reads)
		--: is(words, String); is(add, Function({ List(searches.Match) }, {})); is(ended, Function({ Boolean }, {})); is(reads, String)
		--: returns(results.Operation)
		local steps = results.create_operation_sequence()
		local function hear(result)
			--: is(result, results.Result(results.ListPage(searches.Match)))
			if result.discriminator ~= "done" then return ended(false) end
			local is_left_out, list_more = false, result.value.list_more
			add(result.value.items)
			if list_more then return steps.set_current_operation(list_more(hear)) end
			for _, loss in ipairs(result.value.data_losses) do is_left_out = is_left_out or loss.recognized_cause == "unsearched contents" end
			ended(is_left_out)
		end
		--: is(hear, results.ResultCallback(results.ListPage(searches.Match)))
		if search then steps.set_current_operation(search.search_files({ query = words, content_search_mode = reads }, hear)) else ended(false) end
		return steps.operation
	end

	-- Asks a source of the search window that only the computer has.
	local function ask_there(source, words, copy, add, ended)
		--: is(source, String); is(words, String); is(copy, Function({ String }, {})); is(add, Function({ List(sources.Entry) }, {})); is(ended, Function({ Optional(String) }, {}))
		--: returns(Optional(results.Operation))
		local there = search
		if not there or not words:find("%S") then
			ended(nil)
			return nil
		end
		local steps = results.create_operation_sequence()
		local function hear(result)
			--: is(result, results.Result(results.ListPage(searches.Row)))
			if result.discriminator ~= "done" then return ended(results.error_message_from_result(result)) end
			local rows, list_more = {}, result.value.list_more --: is(rows, List(sources.Entry))
			for _, row in ipairs(result.value.items) do
				local opens, copies, small = row.address_to_open, row.copies, nil --: is(small, Optional(Function({}, { Optional(palettes.ItemThumbnail) })))
				if opens then small = function() return o.small_of(opens) end end
				-- A note is the file it opens, so it and that file among the files are one row: here a file is known by its address.
				rows[#rows + 1] = { fit = row.fit, item = { key = source == "notes" and opens or row.key, label = row.label, secondary_text = row.secondary_text, is_first = row.is_first or nil, get_thumbnail = small, run = function()
					if opens then o.go(opens) elseif copies then copy(copies) end
				end } }
			end
			if #rows > 0 then add(rows) end
			if list_more then steps.set_current_operation(list_more(hear)) else ended(nil) end
		end
		--: is(hear, results.ResultCallback(results.ListPage(searches.Row)))
		steps.set_current_operation(there.ask({ source = source, query = words }, hear))
		return steps.operation
	end

	-- got(address): a folder is wanted. list: only what is in it.
	local function find(from, got, list, into)
		--: is(from, Optional(Own)); is(got, Optional(Function({ Optional(String) }, {}))); is(list, Optional(finders.SearchableList)); is(into, Optional(Function({ String }, {})))
		--: returns()
		-- Opens what was picked.
		local function go(at)
			--: is(at, String)
			--: returns()
			if into then into(at) else o.go(at, not list and from or nil) end
		end
		if finder then finder.close() end
		local function item_of(one, is_first)
			--: is(one, Found); is(is_first, Boolean)
			--: returns(palettes.PaletteItem)
			return { is_first = is_first, key = one.at, label = one.name, secondary_text = one.note, get_thumbnail = function() return o.small_of(one.at) end, run = function()
				if got then got(one.at) else go(one.at) end
			end }
		end
		-- As pdog.program has them on the computer.
		local searched = {} --: is(searched, List(sources.Source))
		local function add_source(id, is_at_once, begin)
			--: is(id, String); is(is_at_once, Boolean); is(begin, Function({ sources.SearchSourceDependencies }, { sources.SearchFunction }))
			--: returns()
			local said = shipped.sources[id]
			searched[#searched + 1] = { id = id, label = said and said.label or id, scope = said and said.scope or {}, activation_condition = "always", is_at_once = is_at_once, open = function(tools) return { ask = begin(tools) }, nil end }
		end
		if not got then
			add_source("actions", true, function() return function(typed, add, ended)
				local out = {} --: is(out, List(sources.Entry))
				local function offer(one)
					--: is(one, palettes.PaletteItem)
					--: returns()
					if not finders.matches_word_prefixes(one.label .. " " .. (one.search_terms or ""), typed) then return end
					if typed == "" then one.is_first = not one.is_last else one.is_last = nil end
					out[#out + 1] = { item = one }
				end
				for _, one in ipairs(from and from.actions() or {}) do offer(one) end
				if o.look.has_settings_of_this_device() then offer({ key = "do reset_look", label = "Reset the settings of this device", search_terms = "look appearance browser colors dark light opacity sort default", secondary_text = "", run = o.look.remove_settings_of_this_device }) end
				add(out)
				ended(nil)
				return nil
			end end)
			add_source("windows", true, function() return function(typed, add, ended)
				local out = {} --: is(out, List(sources.Entry))
				local windows = o.windows()
				for i = #windows, 1, -1 do
					local own = windows[i]
					if own and typed:find("%S") and own ~= from and finders.matches(own.resource.name, typed) then
						local at, name = own.resource.address, own.resource.name
						local note = o.known(at).note
						out[#out + 1] = { item = { key = at, label = name, secondary_text = (note ~= "" and note .. " · " or "") .. "Open window" .. (own.is_unsaved() and " · Unsaved" or ""), run = function() o.go(at) end } }
					end
				end
				add(out)
				ended(nil)
				return nil
			end end)
			add_source("closed", true, function() return function(typed, add, ended)
				local out = {} --: is(out, List(sources.Entry))
				for i, one in ipairs(o.closed.list_entries()) do
					if finders.matches(one.name, typed) then
						local note = o.known(one.address).note
						out[#out + 1] = { item = { key = "closed " .. i, label = one.name, secondary_text = (note ~= "" and note .. " · " or "") .. "Closed " .. recently_closed.format_elapsed_time(one, o.now_unix_seconds()), get_thumbnail = function() return o.small_of(one.address) end, run = function() o.reopen(one) end } }
					end
				end
				add(out)
				ended(nil)
				return nil
			end end)
		end
		add_source("recent", true, function() return function(typed, add, ended)
			local out, is_in = {}, {} --: is(out, List(sources.Entry)); is(is_in, Set(String))
			local function offer(at)
				--: is(at, String)
				--: returns()
				local one = o.known(at)
				if is_in[at] or not finders.matches(one.name, typed) or got and not one.is_folder then return end
				is_in[at] = true
				out[#out + 1] = { item = item_of(one, typed == "") }
			end
			for _, at in ipairs(o.recent()) do offer(at) end
			local home = o.known(o.begins)
			if finders.matches_word_prefixes(home.name, typed) then out[#out + 1] = { item = item_of(home, typed == "") } end
			add(out)
			ended(nil)
			return nil
		end end)
		-- Once somebody has asked for contents, all searches until this closes include them.
		local reads_all = false
		add_source("files", false, function() return function(typed, add, ended, again)
			if not typed:find("%S") then
				ended(nil)
				return nil
			end
			return look_for(typed, function(found)
				local out = {} --: is(out, List(sources.Entry))
				for _, one in ipairs(found) do
					if one.is_folder or not got then
						out[#out + 1] = { item = item_of({ at = one.address, name = one.name, is_folder = one.is_folder, note = table.concat(one.parent_folder_names, " / ") .. (one.line and " · " .. one.line or "") }, false), fit = one.rank >= 4 and one.rank or nil }
					end
				end
				add(out)
			end, function(is_left_out)
				if is_left_out and not got then
					add({ { item = { is_creation_offer = true, should_keep_palette_open = true, key = "contents", label = "Search file contents for “" .. (typed:match("^%s*(.-)%s*$") or typed) .. "”", secondary_text = "", run = function()
						reads_all = true
						again()
					end } } })
				end
				ended(nil)
			end, got and "names" or reads_all and "all" or "indexed")
		end end)
		for _, id in ipairs(search and not got and search.sources or {}) do
			add_source(id, false, function(tools) return function(typed, add, ended) return ask_there(id, typed, tools.copy, add, ended) end end)
		end
		local mine, why = finders.open({ list = list, open_palette = o.show, result_filter = got and "folder" or "all", initial_text = "", sources = searched, open = go, picked = function(at) if got then got(at) end end, find_thumbnail_by_address = o.small_of,
			get_theme = o.seen, blank = o.blank, now_ms = o.now_ms, schedule = o.wake, find_accepted_media_type = function() return nil end, on_drop_or_paste = function() end, on_closed = function() finder = nil end })
		if not mine then o.log(why or "") end
		finder = mine
	end

	return { find = find, set_there = function(there) search = there end }
end

return M
