-- The program in a browser: the windows of things (pdog.resource_window), shown by browser_client.presentation. What things are, and what can be seen of them, comes from the computer; everything else is done here.
-- lua/browser_client/startup/main.lua starts it.
--
-- The address of the page says which window is active: after "?" is the address of its thing, as web.resource_server has it. So each has a link of its own, and the browser goes back and forth between them.
-- A folder that is opened from a folder is shown in the same window (pdog.navigation). Each such step is one of the browser's history, so its Back and Forward do what the window's do
-- if that is where they lead; the window's own Back and Forward add no step there.
-- What belongs only to the UI, such as how far somebody has scrolled, is kept for each thing, also after its window was closed.
local arounds = require("pdog.window_layout")
local asking = require("browser_client.resource_requests")
local arranging = require("pdog.list_sorting")
local bindings = require("ui.input_bindings")
local browsers = require("web.browser")
local carried = require("web.codec")
local described = require("web.type_descriptions")
local declared = require("data.declared")
local declared_settings = require("pdog.settings_schema")
local contents = require("browser_client.file_urls")
local doing = require("pdog.undoable_actions")
local new_item_saving_module = require("pdog.new_item_saving")
local parsing = require("pdog.typed_save_path_parsing")
local destination_lookup = require("pdog.save_destination_lookup")
local replacing = require("pdog.existing_file_replacement_decision")
local item_access = require("pdog.read_only_item_access")
local prompts = require("pdog.status_line_text_prompt")
local fields = require("ui.text_field")
local file_codec = require("files.file_codec")
local file_types = require("files.file_types")
local files = require("files.file")
local files_there = require("pdog.remote_file_operations")
local folder_types = require("folders.folder_types")
local following = require("pdog.folder_watcher")
local going = require("browser_client.navigation")
local dropping = require("pdog.drop_actions")
local handed = require("pdog.item_transfer")
local in_page = require("browser_client.javascript_modules")
local json = require("web.json")
local links = require("pdog.link_targets")
local link_files = require("files.internet_shortcuts")
--: local page_settings_module = require("browser_client.browser_appearance")
local look_changes = require("pdog.appearance_changes")
local settings_editors = require("pdog.settings_editor")
local settings_subjects = require("pdog.settings_subjects_of_windows")
--: local settings_documents_for_device = require("pdog.settings_documents_for_device")
local looking = require("pdog.appearance_layers")
--: local viewing_settings = require("pdog.viewers.settings")
local looks = require("ui.style_sheets")
local offering = require("browser_client.drag_and_copy")
local offered = require("pdog.available_actions")
local palettes = require("ui.palette")
local page_presentations = require("browser_client.presentation")
local page_reach = require("browser_client.resource_client")
local pasting = require("pdog.clipboard_actions")
local presentations = require("pdog.presentation")
local results = require("results")
local search = require("browser_client.search")
local recently_closed = require("pdog.recently_closed")
local search_codec = require("pdog.search_codec")
local selections = require("window.data_exchange")
local shipped = require("pdog.default_configuration")
local slots = require("actions.menu_slot_assignment")
local smalls_of = require("pdog.thumbnails")
local symbols = require("pdog.symbols")
local text = require("pdog.viewers.text")
local texts = require("unicode.text_operations")
local thing = require("pdog.resource")
local thing_windows = require("pdog.resource_window")
local tolds = require("browser_client.event_stream_client")
local transfer = require("browser_client.data_transfer")
local unsaved_texts = require("browser_client.unsaved_changes")
local uploading = require("browser_client.upload")
local usages = require("actions.usage_tracker")
local views = require("browser_client.viewers")
local values = require("web.json_validation")
local way = require("pdog.viewer")
--: local json_codec_types = require("web.json_codec_types")

--: local Json = json.Json
--: local Own = thing_windows.ResourceWindow
--: local Thing = thing.Resource
--: local Above = in_page.Above
--: local Parts = in_page.Parts

-- How large thumbnails are (device pixels), and how many windows there are at most where only one is seen at a time.
local SMALL, MOST_HIDDEN = 320, 8
-- How long after typing it's kept, and how long an error stays (ms).
local KEEP_MS, ERROR_MS = 300, 5000
-- So many links are followed one after the other, as they can lead to each other.
local MOST_LINKS = 10
-- Where the computer gives out the folder that is shared, what does things with its files, and what was moved to the trash from here (pdog.web_page).
local SHARED, REMOTE_FILES, REMOVED = "shared", "files", "removed"

-- What the computer says in the page. settings_documents: of the computer and of this device (pdog.web_page). begins: the address of what the page shows if its own says nothing. name: what the outermost folder is called.
-- can_change: this device can change files; can_arrange: also add, move and remove them. has_models: the computer draws 3D models.
--: First = { settings_documents_of_page = settings_documents_for_device.SettingsDocumentsForDevice, begins = String, name = String, can_change = Boolean, can_arrange = Boolean, has_models = Boolean }

--: Open = { id = String, own = Own }
--: local How = going.How

-- What things can be. Made here, as the program's function is at LuaJIT's limit of 60 upvalues.
local TYPES = described.merge({}, { folder_types, file_types })

local function field_of(value, name)
	--: is(value, Optional(Json))
	--: is(name, String)
	--: returns(Optional(Json))
	if type(value) == "table" and value.discriminator == "object" then return value.fields[name] end
	return nil
end
local function text_in(value, name)
	--: is(value, Optional(Json)); is(name, String)
	--: returns(Optional(String))
	local one = field_of(value, name)
	return type(one) == "string" and one or nil
end
local function texts_in(value, name)
	--: is(value, Optional(Json)); is(name, String)
	--: returns(List(String))
	local all, out = field_of(value, name), {} --: is(out, List(String))
	if type(all) ~= "table" or all.discriminator ~= "list" then return out end
	for _, one in ipairs(all.items) do if type(one) == "string" then out[#out + 1] = one end end
	return out
end

local function first_of(browser)
	--: is(browser, browsers.Window)
	--: returns(First)
	local node = browser.document.querySelector('head > script[type="application/json"]')
	local said = json.parse(node and node.textContent or "{}")
	local settings_documents, saved_documents = {}, field_of(said, "settings_documents") --: is(settings_documents, List(settings_documents_for_device.SettingsDocumentForDevice))
	for i, document in ipairs(type(saved_documents) == "table" and saved_documents.discriminator == "list" and saved_documents.items or {}) do
		settings_documents[i] = { settings_document_id = text_in(document, "settings_document_id") or "", fields_json = text_in(document, "fields_json") or "{}", can_device_change = field_of(document, "can_device_change") == true }
	end
	return { settings_documents_of_page = { settings_documents = settings_documents }, begins = text_in(said, "begins") or SHARED, name = text_in(said, "name") or "", can_change = field_of(said, "can_change") == true, can_arrange = field_of(said, "can_arrange") == true,
		has_models = field_of(said, "has_models") == true }
end

-- Each function has one time; another one replaces it, and none takes it away.
local function waking(browser)
	--: is(browser, browsers.Window)
	--: returns(Function({ Function({}, {}), Optional(Number) }, {}))
	local timers = {} --: is(timers, Map(Function({}, {}), browsers.Timer))
	return function(act, time)
		--: is(act, Function({}, {}))
		browser.clearTimeout(timers[act])
		timers[act] = nil
		if not time then return end
		timers[act] = browser.setTimeout(function()
			timers[act] = nil
			act()
		end, time - browser.performance.now())
	end
end

-- As words.of in lua/pdog/display_text.lua, in the browser's language.
local function writing(browser)
	--: is(browser, browsers.Window)
	--: returns(arranging.PropertyFormatter)
	local bytes, units = {}, { "byte", "kilobyte", "megabyte", "gigabyte", "terabyte" } --: is(bytes, List(browsers.Format))
	for i, unit in ipairs(units) do
		bytes[i] = browser.Intl.NumberFormat.new(nil, { style = "unit", unit = unit, unitDisplay = i == 1 and "long" or "short", maximumFractionDigits = i == 1 and 0 or 1 })
	end
	local numbers, times = browser.Intl.NumberFormat.new(), browser.Intl.DateTimeFormat.new(nil, { dateStyle = "medium", timeStyle = "short" })
	return function(name, value)
		--: is(name, String); is(value, Optional(Json))
		if type(value) == "string" then return value end
		if type(value) ~= "number" then return nil end
		if name:find("_unix_seconds$") then return times.format(value * 1000) end
		if not name:find("_bytes$") then return numbers.format(value) end
		local step = 1
		while step < #bytes and value >= 1000 ^ step do step = step + 1 end
		local unit = bytes[step]
		return unit and unit.format(value / 1000 ^ (step - 1))
	end
end

local function two(number)
	--: is(number, Number)
	--: returns(String)
	return (number < 10 and "0" or "") .. number
end

-- A page knows neither the computer's home folder nor its paths, has no folder windows that could take a save prompt over, and replaces nothing.
--: local reaching = require("pdog.resource_client")
--: PageNewItemSavingDependencies = { page_resource_client = reaching.ResourceClient, page_type_descriptions = described.TypeDescriptions, page_create_file = Function({ String, doing.Content, String, doing.Added }, {}), page_log = Function({ String }, {}), list_window_owns = Function({}, { List(thing_windows.ResourceWindow) }) }
--: is_data_type(PageNewItemSavingDependencies)
local function create_page_new_item_saving(page)
	--: is(page, PageNewItemSavingDependencies)
	--: returns(new_item_saving_module.NewItemSaving, prompts.StatusLinePromptHost, Function({ prompts.StatusLinePromptViewDependencies }, { prompts.StatusLinePromptView }))
	local save_prompt_host = prompts.create_status_line_prompt_host(function()
		for _, own in ipairs(page.list_window_owns()) do own.placing() end
	end)
	local saved_item_access = item_access.create_read_only_item_access(page.page_resource_client, page.page_type_descriptions)
	local new_item_saving = new_item_saving_module.create_new_item_saving({
		parse_typed_path = parsing.parse_typed_save_path,
		look_up_destination = destination_lookup.create_save_destination_lookup({ find_resource_at_address = saved_item_access.find_resource_at_address, find_entry_in_folder = saved_item_access.find_entry_in_folder,
			find_child_item_address = saved_item_access.find_child_item_address, find_containing_folder_address = saved_item_access.find_containing_folder_address,
			find_local_folder_address = nil, find_local_folder_path = nil,
			find_displayed_folder_path = function() return nil end, local_home_folder_path = nil, destination_type_descriptions = page.page_type_descriptions }),
		decide_about_existing_file = replacing.create_existing_file_replacement_decision({ is_same_file_address = function(address, other_address) return address == other_address end, has_unsaved_changes = function() return false end, ask_to_confirm = nil }),
		new_item_prompt_host = save_prompt_host,
		find_default_folder_address = function(item_address)
			local folder = thing.split_entry_address(item_address)
			return folder
		end,
		show_folder_with_prompt = nil,
		written_item_access = saved_item_access,
		create_new_item_file = page.page_create_file, replaced_file_operations = nil,
		adjust_unfinished_save_count = function() end,
		report_save_failure_of_closed_window = function(message) page.page_log(message) end,
	})
	return new_item_saving, save_prompt_host, prompts.create_status_line_prompt_view
end

local function create_settings_editors(settings_document_store, appearance_layers, create_settings_viewers)
	--: is(settings_document_store, settings_editors.SettingsDocumentStore); is(appearance_layers, looking.AppearanceLayers); is(create_settings_viewers, Function({ viewing_settings.SettingsViewerDependencies }, { List(way.Viewer) }))
	--: returns(settings_editors.SettingsEditor, look_changes.AppearanceEditor, settings_subjects.SettingsSubjectsOfWindows, List(way.Viewer))
	local settings_editor = settings_editors.create_settings_editor({ settings_document_store = settings_document_store })
	local settings_subjects_of_windows = settings_subjects.create_settings_subjects_of_windows()
	local viewers_of_settings = create_settings_viewers({ settings_subjects_of_windows = settings_subjects_of_windows, settings_editor = settings_editor, are_dark_colors_shown = appearance_layers.is_dark })
	return settings_editor, look_changes.new({ appearance_layers = appearance_layers, settings_editor = settings_editor }), settings_subjects_of_windows, viewers_of_settings
end

return function(json_codecs, browser, parts)
	--: is(json_codecs, json_codec_types.PageProgramJsonCodecs); is(browser, browsers.Window); is(parts, Parts)
	local document, location, history, storage = browser.document, browser.location, browser.history, browser.sessionStorage
	local first = first_of(browser)
	local asker = asking.new(browser, tolds.new(browser), parts.bytes, parts.is_old_wanted)
	local side = asker.side
	local function log(message)
		--: is(message, String)
		--: returns()
		browser.console.warn(message)
	end
	local function now_ms() return browser.performance.now() end
	local wake = waking(browser)

	local types = TYPES
	local reach = page_reach.new(side, types)
	local follow = following.new({ resource_client = reach, path_from_address = function() return nil end, now_ms = now_ms, schedule = wake })

	local blank = parts.picture_of('<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"/>', 1, 1)

	-- Where the address leads that is written in the thing at `from`. What begins at the root does so at what is shared.
	local function linked(from, address)
		--: is(from, String); is(address, String)
		--: returns(Optional(String))
		local names, is_rooted = links.names(address)
		local at = is_rooted and first.begins or thing.split_entry_address(from) --: is(at, Optional(String))
		for _, one in ipairs(names or {}) do
			if not at then break end
			if one == ".." then at = thing.split_entry_address(at) else at = thing.in_folder(reach, at, one) end
		end
		return names and at or nil
	end
	local file_kind = file_codec.File(side)
	local function file_of(part)
		--: is(part, Thing)
		--: returns(files.File)
		return file_kind.read({ discriminator = "object", fields = part.value })
	end

	-- Look ---------------------------------------------------------------------------------------------------------------

	-- On a desktop, whether anything is blurred is also up to the desktop, which a page doesn't know. So it only blurs if the settings say so.
	local no_effects = {} --: is(no_effects, List(json.Json))
	local look = looking.new(declared.apply_changes(shipped.default_appearance, { { names = { "default", "backdrop_effects", "default" }, value = { discriminator = "list", items = no_effects } } }))
	local settings = declared_settings.NONE
	-- All browsers can.
	look.blurs(true)
	local seen = look.get_theme
	-- What is behind the windows, and what a page of one is on. A look can be transparent, for the desktop behind a window; here it's this.
	local function dress()
		local style = document.documentElement.style
		style.background = looks.format_hex_color(0xff000000 + seen(nil, nil).colors.background_color % 2 ^ 24)
		style.colorScheme = look.is_dark() and "dark" or "light"
	end
	local is_dark = browser.matchMedia("(prefers-color-scheme: dark)")
	look.by_desktop(is_dark.matches)
	is_dark.listen.change(function()
		look.by_desktop(is_dark.matches)
		dress()
	end)
	local show_error_in_active_window = nil --: is(show_error_in_active_window, Optional(Function({ String }, {})))
	local page_settings = nil --: is(page_settings, Optional(page_settings_module.PageSettings))
	local function use_settings()
		--: returns()
		local documents = page_settings and page_settings.settings_document_store.list_settings_documents() or {}
		look.set(documents)
		settings = (settings_editors.read_effective_settings(documents))
		dress()
	end
	local here = parts.create_page_settings({ page_window = browser, first_settings_documents = first.settings_documents_of_page, share_name = first.name, on_settings_changed = use_settings, show_settings_error = function(message)
		log(message)
		if show_error_in_active_window then show_error_in_active_window(message) end
	end, log_settings_message = log })
	page_settings = here
	use_settings()
	local settings_editor, appearance_editor, settings_subjects_of_windows, viewers_of_settings = create_settings_editors(here.settings_document_store, look, parts.create_settings_viewers)

	-- These keys are the browser's: its zoom also enlarges the menus, it reloads the page, and Ctrl+N, Ctrl+Tab and Ctrl+Page Down are for its own windows and tabs, which a page never hears of.
	local bound = bindings.create_binding_index(shipped.bindings, { larger = {}, smaller = {}, reset_zoom = {}, reload = {}, reopen_closed = {}, new_tab = {}, next_tab = {}, previous_tab = {} })
	-- What isn't there in a page yet, and what this device isn't allowed to do.
	local without = { quit = true, edit_look = true, behind_picture = true, click_through = true, not_click_through = true } --: is(without, Set(String))
	for _, id in ipairs(first.can_change and {} or { "save", "edit", "crop" }) do without[id] = true end
	for _, id in ipairs(first.can_arrange and {} or { "take", "put", "upload", "save_as", "save_without_metadata" }) do without[id] = true end
	local people = {} --: is(people, Map(String, shipped.Person))
	for id, one in pairs(shipped.people) do
		if (first.can_change or not one.of_interface) and not without[id] then people[id] = one end
	end

	local function link_to(at)
		--: is(at, String)
		--: returns(String)
		return "?" .. browser.encodeURI(at)
	end
	local function wanted()
		--: returns(String)
		local at = location.search:match("^%?(.+)$")
		return at and browser.decodeURIComponent(at) or first.begins
	end

	-- Windows ------------------------------------------------------------------------------------------------------------

	-- Those of the active window are the last. id: what the window is called for the presentation: its tabs have the same. What it shows can be moved, so its address is only known from itself.
	local windows, count = {}, 0 --: is(windows, List(Open))
	-- browser_client.navigation, once things can be opened.
	local moves_now = nil --: is(moves_now, Optional(going.Going))
	-- What that window shows: of its tabs, the one in front.
	local function find_window(id)
		--: is(id, Optional(String))
		--: returns(Optional(Own))
		local found = nil --: is(found, Optional(Own))
		for _, one in ipairs(windows) do if one.id == id and (not found or one.own.is_shown_tab()) then found = one.own end end
		return found
	end
	-- as: the Way that was asked for (way.Way.asked), as "Show as card" does; nil: the window of the thing itself.
	local function window_at(at, as)
		--: is(at, String); is(as, Optional(String))
		--: returns(Optional(Open))
		for _, one in ipairs(windows) do if one.own.resource.address == at and one.own.requested_viewer_id == as then return one end end
		return nil
	end
	local function id_of(own)
		--: is(own, Own)
		--: returns(Optional(String))
		for _, one in ipairs(windows) do if one.own == own then return one.id end end
		return nil
	end

	-- What each had, with those that are gone, by the address of the thing; and these addresses, the first one first.
	local kept, order = {}, {} --: is(kept, Map(String, Json)); is(order, List(String))
	-- Each connection has a path of its own, and all of them share the storage.
	local stored = "windows " .. location.pathname
	local before = json.parse(storage.getItem(stored) or "null")
	local were_open, kept_before = texts_in(before, "open"), field_of(before, "kept")
	for _, at in ipairs(texts_in(before, "order")) do
		local one = field_of(kept_before, at)
		if one ~= nil then
			kept[at] = one
			order[#order + 1] = at
		end
	end
	local function unix_time()
		--: returns(Number)
		return browser.Date.new().getTime() / 1000
	end
	-- Of each it has only the address: what the window was like is in `kept`.
	-- is_passing: those that close to save memory, without the person. is_replaced: those whose changes are in the file that is shown instead now (save_as).
	local closed = { list = recently_closed.new({ saved_state = field_of(before, "closed"), now_unix_seconds = unix_time }), is_passing = {}, last = function() return nil end, is_replaced = {} } --: is(closed, { is_replaced = Set(Own), list = recently_closed.ClosedWindowHistory, is_passing = Set(Own), last = Function({}, { Optional(recently_closed.ReopenClosedAction) }) })
	local not_saved = unsaved_texts.new({ storage = browser.localStorage, share = first.name, log = log })
	-- The fields that somebody has typed in, by their names.
	local typed_in = {} --: is(typed_in, Map(Own, Map(String, fields.Field)))
	-- Those that had something to save.
	local had_unsaved = {} --: is(had_unsaved, Set(Own))
	local is_told = false
	local function keep(own)
		--: is(own, Own)
		--: returns()
		-- What is kept belongs to the window of the thing itself.
		if own.requested_viewer_id then return end
		local at, out, typed, moves = own.resource.address, own.serialize_state(), typed_in[own], moves_now
		if moves then out = moves.state(own, out) end
		if kept[at] == nil then order[#order + 1] = at end
		kept[at] = out
		-- It stays unsaved until the computer has confirmed that the file has it. If it isn't when the window opens, what is kept may belong to something that isn't shown, such as a table.
		if not own.is_unsaved() then
			if not typed and not had_unsaved[own] then return end
			typed_in[own], had_unsaved[own] = nil, nil
			not_saved.drop(at)
			return
		end
		had_unsaved[own] = true
		if not typed then return end
		local now = {} --: is(now, Map(String, String))
		for name, field in pairs(typed) do now[name] = field:get_text() end
		if not_saved.keep(at, out, now) or is_told then return end
		is_told = true
		own.show_message("This browser can't keep unsaved changes. Save them before you close the page.")
	end
	local function save()
		local open_now, all = {}, {} --: is(open_now, List(Json)); is(all, List(Json))
		for _, one in ipairs(windows) do
			keep(one.own)
			if not one.own.requested_viewer_id then open_now[#open_now + 1] = one.own.resource.address end
		end
		for _, at in ipairs(order) do all[#all + 1] = at end
		local value = { discriminator = "object", fields = { open = { discriminator = "list", items = open_now }, order = { discriminator = "list", items = all }, kept = { discriminator = "object", fields = kept }, closed = closed.list.serialize_state() } } --: is(value, Json)
		storage.setItem(stored, json.serialize(value))
	end
	browser.listen.pagehide(save)
	-- A window has closed. -> whether what it showed is let go
	local function ended(own)
		--: is(own, Own)
		--: returns(Boolean)
		if not closed.is_replaced[own] then keep(own) end
		closed.is_replaced[own] = nil
		local moves = moves_now
		if moves then moves.left(own) end
		-- Where somebody was before goes on with the window, or is of no use any more: only what the person closes is opened again with it.
		local left = closed.is_passing[own] and not own.requested_viewer_id and field_of(kept[own.resource.address], "visits") ~= nil and kept[own.resource.address]
		if type(left) == "table" and left.discriminator == "object" then
			local fields = {} --: is(fields, Map(String, Json))
			for name, one in pairs(left.fields) do if name ~= "visits" then fields[name] = one end end
			kept[own.resource.address] = { discriminator = "object", fields = fields }
		else end
		if not closed.is_passing[own] then closed.list.add_closed_window({ address = own.resource.address, name = own.resource.name, requested_viewer_id = own.requested_viewer_id, state = { discriminator = "object", fields = {} } }) end
		closed.is_passing[own] = nil
		typed_in[own], had_unsaved[own] = nil, nil
		for i, one in ipairs(windows) do
			if one.own == own then
				table.remove(windows, i)
				break
			end
		end
		save()
		return true
	end

	local function name_of(at)
		--: is(at, String)
		--: returns(String)
		local there = window_at(at, nil)
		local _, name = thing.split_entry_address(at)
		return there and there.own.resource.name or name or first.name
	end
	local function is_removed(at)
		--: is(at, String)
		--: returns(Boolean)
		return texts.starts_with(at, REMOVED .. "/")
	end
	-- The folders that it's in, the outermost first.
	local function above(at)
		--: is(at, String)
		--: returns(List(Above))
		local out = {} --: is(out, List(Above))
		if is_removed(at) then return out end
		local place = thing.split_entry_address(at)
		while place do
			table.insert(out, 1, { name = name_of(place), to = link_to(place) })
			place = thing.split_entry_address(place)
		end
		return out
	end

	local open_at = nil --: is(open_at, Optional(Function({ String, Optional(String), Optional(Function({ Optional(Own), String }, {})), Number, Optional(How) }, {})))
	-- Has the window of what is at that address in front, and makes it if there is none.
	local function open(at, told)
		--: is(at, String); is(told, Optional(Function({ Optional(Own), String }, {})))
		--: returns()
		if open_at then open_at(at, nil, told, 0) end
	end
	local function go(at)
		--: is(at, String)
		--: returns()
		if at ~= wanted() then history.pushState(nil, "", link_to(at)) end
		open(at, nil)
	end
	-- The same from a window: a folder, and what is shown as one, goes on in a window that shows such a place (pdog.navigation), unless a window shows it already.
	local go_from = function(at, from)
		--: is(at, String); is(from, Optional(Own))
		--: returns()
		go(at)
	end

	local shown = page_presentations.new(browser, parts.bridge, { log = log, bindings = bound, activated = function(id)
		dress()
		if not id then
			go(first.begins)
			return
		end
		local others, its = {}, {} --: is(others, List(Open)); is(its, List(Open))
		for _, one in ipairs(windows) do
			local to = one.id == id and its or others
			to[#to + 1] = one
		end
		windows = others
		for _, one in ipairs(its) do windows[#windows + 1] = one end
		local own = find_window(id)
		if not own then return end
		document.title = own.resource.name
		if own.resource.address ~= wanted() then history.replaceState(nil, "", link_to(own.resource.address)) end
	end, tabs_above = function() return settings.tabs.strip_position.value == "above_controls" end })

	local ways = {} --: is(ways, List(way.Viewer))
	local usage = usages.create_usage_tracker({}, function() end)
	local smalls = smalls_of(json_codecs.file_byte_range_codec, { schedule_thumbnail_release = function(release_thumbnails, delay_ms) wake(release_thumbnails, now_ms() + delay_ms) end, on_thumbnails_released = function() end, disk_cache = nil, resource_client = reach, types = types, viewers = ways, get_max_size_px = function() return SMALL end, most_bytes = 0,
		-- Where a link leads isn't known here, so it has no thumbnail of that.
		target_of = function(at) return at end,
		-- The computer draws a model's preview with its own settings; a change there isn't heard of here.
		get_preview_settings_key = function() return "" end, follow_look = function() return function() end end })
	local function small_of(at)
		--: is(at, String)
		--: returns(Optional(palettes.ItemThumbnail))
		local small = smalls.find_thumbnail_by_address(at)
		return small and { image = small.picture, text = small.text }
	end

	-- Files --------------------------------------------------------------------------------------------------------------

	-- Those that show what is at that address.
	local function looked(at)
		--: is(at, String)
		--: returns()
		for _, one in ipairs(windows) do if one.own.resource.address == at then one.own.check_for_changes() end end
	end
	local work = doing.new({ find_item_containing_folder = parts.find_item_containing_folder, resource_client = reach, types = types, folder_change_json_codecs = json_codecs.folder_change_json_codecs, files = files_there(json_codecs.folder_change_json_codecs, json_codecs.remote_files_json_codecs, reach, REMOTE_FILES, REMOVED), is_user_facing_function = function(name)
		local one = people[name]
		return one ~= nil and one.of_interface == true
	end, on_folder_content_changed = looked, on_resource_moved = function(from, to, name)
		-- The new address of something that was at `at`.
		local function after(at)
			--: is(at, String)
			--: returns(Optional(String))
			if at == from then return to end
			local rest = texts.strip_prefix(at, from .. "/")
			return rest and to .. "/" .. rest
		end
		local new_order = {} --: is(new_order, List(String))
		for _, at in ipairs(order) do
			local now, out = after(at), kept[at]
			new_order[#new_order + 1] = now or at
			if now and out ~= nil then
				kept[at] = nil
				kept[now] = out
				not_saved.move(at, now)
			end
		end
		order = new_order
		appearance_editor.update_moved_addresses(after)
		closed.list.update_moved_addresses(function(at) return after(at), at == from and name or nil end)
		local from_folder, old = thing.split_entry_address(from)
		local to_folder = thing.split_entry_address(to)
		for _, one in ipairs(windows) do
			local own = one.own
			local at, own_name = own.resource.address, own.resource.name
			local now = after(at)
			if now then own.update_address(now, at == from and name or own_name) end
			local been = own.visits
			if been then been.update_moved_addresses(function(there) return after(there), there == from and name or nil end) end
			if at == from_folder and at == to_folder and old then own.renamed(old, name) end
		end
		local own = find_window(shown.active())
		if own and own.resource.address ~= wanted() then
			document.title = own.resource.name
			history.replaceState(nil, "", link_to(own.resource.address))
		end
		save()
	end, another = function(at)
		looked(at)
		local folder_at = thing.split_entry_address(at)
		if folder_at then looked(folder_at) end
	end })
	local pasted = pasting.new({ resource_client = reach, types = types, work = work, key = function(at) return at end, cancel_key = function() return bindings.find_command_key_label(bound, "cancel") end, adjust_active_operation_count = function() end, log = log, schedule = wake, now_ms = now_ms,
		own_folder = function(told) told(SHARED, "") end, open = function(at, _, told) open(at, told) end,
		prepare_copy_with_unsaved_changes = function(things, _, on_prepared) on_prepared(things, work) end })
	local uploads = uploading.new({ folder_change_json_codecs = json_codecs.folder_change_json_codecs, browser = browser, bytes = parts.bytes, reach = reach, doing = work, now_ms = now_ms })
	local drops = dropping.new({ dragged_items = parts.dragged_items, keys = shipped.drop_action_by_modifiers, can_link = false })
	local function stamp()
		--: returns(String)
		local now = browser.Date.new()
		return now.getFullYear() .. "-" .. two(now.getMonth() + 1) .. "-" .. two(now.getDate()) .. " " .. two(now.getHours()) .. "." .. two(now.getMinutes()) .. "." .. two(now.getSeconds())
	end
	local function take(given, to, from)
		--: is(given, selections.DataOffer); is(to, Optional(Thing)); is(from, Optional(Own))
		--: returns()
		-- Beside a file whose window it is.
		local folder_at = to and to.versioned_address
		local does = drops.verb(given, to)
		local beside = from and thing.split_entry_address(from.resource.address)
		if given.media_types[handed.OWN] then
			given.read(handed.OWN, function(own) if own then pasted.insert_transferred_items(own, folder_at, from, nil, does) end end)
		elseif not (from and uploads.add_from(given, folder_at or beside or SHARED, from, "Image " .. stamp())) then
			selections.read_text(given, function(content)
				if not content or content == "" then return end
				local link = link_files.find_web_address(content)
				if link then return pasted.create_file(link_files.create_shortcut_file_name(link, nil), link_files.create_shortcut_content(link), folder_at, from) end
				pasted.create_file("Text " .. stamp() .. ".txt", content, folder_at, from)
			end)
		end
	end

	-- Search -------------------------------------------------------------------------------------------------------------

	local function known(at)
		--: is(at, String)
		--: returns(search.Found)
		local there, names = window_at(at), {} --: is(names, List(String))
		for _, one in ipairs(above(at)) do names[#names + 1] = one.name end
		return { at = at, name = name_of(at), is_folder = at == SHARED or there ~= nil and there.own.folder() ~= nil, note = table.concat(names, " / ") }
	end
	-- Opens the thing there as it was before a reload, or when it was closed: as a tab of the window that it was one of, if that is there. done(): after that.
	local open_kept = nil --: is(open_kept, Optional(Function({ String, Function({}, {}) }, {})))
	local function reopen(entry)
		--: is(entry, recently_closed.Entry)
		--: returns()
		closed.list.remove_entry(entry)
		if open_kept and not entry.requested_viewer_id then open_kept(entry.address, function() end) elseif open_at then open_at(entry.address, entry.requested_viewer_id, nil, 0, { is_back = true }) end
	end
	-- As pdog.program has it.
	local function continue_window_with_saved_file(own, saved_address, taken, finished)
		--: is(own, Own); is(saved_address, String); is(taken, Function({ Boolean }, {})); is(finished, Function({}, {}))
		--: returns()
		local from, to = own.resource.address, thing.strip_version(saved_address)
		local function show_opening_failure(why)
			--: is(why, String)
			--: returns()
			-- The file is written, so this isn't a failure to save it.
			taken(false)
			own.show_message("Saved, but it can't be opened: " .. why)
			finished()
		end
		local go_on = open_at
		if not go_on then return show_opening_failure("this page can't open it.") end
		taken(true)
		kept[to] = own.serialize_state()
		order[#order + 1] = to
		go_on(to, nil, function(new, trouble)
			if not new then return show_opening_failure(trouble) end
			closed.is_passing[own], closed.is_replaced[own] = true, true
			own.close()
			kept[from] = nil
			not_saved.drop(from)
			history.replaceState(nil, "", link_to(to))
			save()
			new.show_message("Saved as “" .. new.resource.name .. "”")
			finished()
		end, 0)
	end
	local new_item_saving, save_prompt_host, create_save_prompt_view = create_page_new_item_saving({ page_resource_client = reach, page_type_descriptions = types, page_create_file = function(name, content, folder_address, on_created) work.create_file(name, content, folder_address, on_created) end, page_log = log, list_window_owns = function()
		local out = {} --: is(out, List(Own))
		for i, one in ipairs(windows) do out[i] = one.own end
		return out
	end })
	closed.last = function()
		local last = closed.list.list_entries()[1]
		if not last then return nil end
		return { name = last.name, run = function() reopen(last) end }
	end
	local searching = search.new({ closed = closed.list, reopen = reopen, now_unix_seconds = unix_time, windows = function()
		local out = {} --: is(out, List(Own))
		for i, one in ipairs(windows) do out[i] = one.own end
		return out
	end, recent = function()
		local out = {} --: is(out, List(String))
		for i = #windows, 1, -1 do
			local one = windows[i]
			if one and kept[one.own.resource.address] == nil then out[#out + 1] = one.own.resource.address end
		end
		for i = #order, 1, -1 do out[#out + 1] = order[i] end
		return out
	end, begins = first.begins, known = known, small_of = small_of, go = function(at, from) go_from(at, from) end, look = here, show = shown.own.open_palette, seen = function() return seen(nil, nil) end, blank = blank, now_ms = now_ms, wake = wake, log = log })
	local find = searching.find

	-- The functions of a thing without those that change something: a page has one window for each file, which alone keeps what is typed.
	local function only_read(value)
		--: is(value, Json)
		--: returns(Json)
		if type(value) ~= "table" or value.discriminator ~= "object" then return value end
		local out = {} --: is(out, Map(String, Json))
		for name, one in pairs(value.fields) do
			if name == "can" and type(one) == "table" and one.discriminator == "list" then
				local items = {} --: is(items, List(Json))
				for _, each in ipairs(one.items) do if type(each) == "string" and texts.starts_with(each, "read") then items[#items + 1] = each end end
				out[name] = { discriminator = "list", items = items }
			else out[name] = only_read(one) end
		end
		return { discriminator = "object", fields = out }
	end
	local for_inside = nil --: is(for_inside, Optional(thing_windows.Program))
	local function open_inside(one, place, told)
		--: is(one, Thing); is(place, presentations.Presentation); is(told, Function({ Optional(Own), String }, {}))
		--: returns()
		reach.find_resource(one.address, function(found)
			local now = for_inside
			if found.discriminator ~= "done" then return told(nil, results.error_message_from_result(found)) end
			local new = thing.read(types, found.value.type_name, only_read(found.value.value))
			if not new or not now then return told(nil, "unsupported type.") end
			if new.type_name == thing.LINK then return told(nil, "Open the link to see its target.") end
			thing_windows.open(json_codecs.expected_content_size_json_codec, json_codecs.file_byte_range_codec, now, { address = one.address, versioned_address = found.value.address, type_name = new.type_name, name = new.name ~= "" and new.name or one.name, value = new.value, can = new.can }, nil, told, nil, nil,
				{ is_read_only = true, windows = place, on_window_closed = function() return true end, on_window_finished_writing = function() end, on_workspace_restored = function() end, on_window_focused = function() end })
		end)
	end

	-- What windows can ask for -------------------------------------------------------------------------------------------

	local groups = {} --: is(groups, List(offered.Group))
	for _, one in ipairs(shipped.groups) do groups[#groups + 1] = { label = one.label, ids = one.ids } end
	local program = { window_replacements = parts.window_replacements, on_tab_settings_changed = function() end, settings_subjects_of_windows = settings_subjects_of_windows, create_window_control_rows = nil --[[ the page doesn't have the row that a person arranges yet, but the most used actions ]], trash = nil --[[ a device isn't handed the computer's trash ]], revisit_text = nil --[[ no LanguageAssistant here tells places ]], travel = nil --[[ set below, once things can be opened ]], steps_in = nil --[[ nothing goes to a thing's neighbors in its window ]], tabs = nil --[[ set below as well ]], is_read_only = nil --[[ only what is shown in another window ]], change_files = nil, go_to_location = nil --[[ what a page shows has no path on a disk here ]], place_actions = nil --[[ a page reaches no other machines ]], measure = nil --[[ a page measures through the folders' lists ]], is_draft = function() return false end, create_files_with_shown_content = function(_, _, on_created) on_created({}) end, resource_client = reach, types = types, viewers = ways, people = people, bindings = bound, follow = follow,
		-- What windows on the desktop can do besides. Of this computer only, or not possible in a browser: the shelf, another version of the program, being the one that opens files, sharing, what is dragged from other programs (only read when it's dropped).
		can_cut = nil, is_broken_link = nil, empty_text_of = nil, restart = nil, reopen_closed = closed.last, continue_window_with_saved_file = continue_window_with_saved_file, open_with = nil, switches = {}, share = nil, drop_preview = nil, file_with = nil,
		-- Other programs ask through the program on the desktop (docs/asking.md).
		find_external_question = nil, on_window_closing = nil,
		-- What a page keeps is in the browser's storage, not in the program's folders.
		loses = nil,
		-- The things of a folder are all there anyway (pdog.large_selection).
		large_selections = nil, sample = nil,
		-- Drives are this computer's (docs/lists.md): a page has neither their list nor "Mount" for a disk image.
		open_represented_folder = nil, mount_image = nil,
		-- A page's fields can't show the text of another one yet.
		compare = nil,
		-- A file has one window in a page. A place gets another one.
		open_again = function(one, by, _, view)
			local there = window_at(one.address, nil)
			if there and by and there.own == by and not by.is_navigation_container() then return by.show_message("A file has only one window in a web page.") end
			if one.address ~= wanted() then history.pushState(nil, "", link_to(one.address)) end
			if open_at then open_at(one.address, nil, nil, 0, { is_again = true, wanted = view and { view = view } or nil }) end
		end,
		views_of = nil,
		find_default_view_setting = nil,
		open_inside = open_inside,
		-- What is shared can only be moved to the trash from another device.
		delete = nil,
		-- What a page doesn't have yet: where a file is from on the web, search in files, the next file in the same window.
		origin_of = nil, open_link = nil, download_from = nil, find_around = nil, switch = nil,
		-- Folders are listed with what the computer sends about each thing (listed.list). Reading only their names has to be on the computer that has them.
		list = nil,
		-- What a page remembers of its windows is its own (in_page.writing).
		kept_view = nil, keep_view = nil,
		-- Copying out of an archive is only built for the computer that has the files (docs/archives.md).
		unpack = nil, pack = nil, pack_formats = nil,
		new_item_saving = new_item_saving, save_prompt_host = save_prompt_host, create_save_prompt_view = create_save_prompt_view, finish_adding_saved_file = nil,
		palette = shipped.palette, color_dialog = shown.colors.dialog, pick_color = shown.colors.pick_color,
		appearance = { get_theme = seen, seen_in = look.seen_in, is_dark = look.is_dark, appearance_editor = appearance_editor, settings_editor = settings_editor },
		follow_link = function(from, address, say)
			if links.is_web(address) then
				browser.open(address, "_blank", "noopener,noreferrer")
				return
			end
			local at = linked(from, address)
			if at then go(at) else say("Can't open the link: " .. address) end
		end,
		link_to = function(one) return link_to(one.address) end, find_live_config_file = function() return nil end, display_path_from_address = function() return nil end, says_of = function(at) return is_removed(at) and "In the trash" or nil end, files_at = function() return nil end, indexing_of = function() return nil end,
		confirm = function(asked)
			local about = asked.description
			local more = type(about) == "string" and about or type(about) == "function" and about() or ""
			if browser.confirm(asked.question .. "\n\n" .. (more ~= "" and more .. "\n\n" or "") .. "“OK” means “" .. asked.yes .. "”.") then asked.run() end
		end, clock = function()
			-- In seconds since 1970, with the midnight of this device.
			local now = browser.Date.new()
			return { now_unix_seconds = now.getTime() / 1000, midnight = browser.Date.new(now.getFullYear(), now.getMonth(), now.getDate()).getTime() / 1000 }
		end, format_property = writing(browser), cut_state = pasted.cut_state, move = pasted.move, stop_copying = function(own) return uploads.stop(own) or pasted.stop_copying(own) end,
		create_file = function(name, content, folder_at, own, said) pasted.create_file(name, content, folder_at, own, nil, said) end, save_state_immediately = keep, edited = function(own, name, _, _, field)
			local typed = typed_in[own] or {} --: is(typed, Map(String, fields.Field))
			typed[name] = field
			typed_in[own] = typed
			wake(save, now_ms() + KEEP_MS)
		end, texts = function(at)
			local one, out = not_saved.find(at), {} --: is(out, Map(String, fields.SavedFieldState))
			for name, content in pairs(one and one.texts or {}) do out[name] = { content = fields.create_content_from_text(content), anchor = 0, caret = 0, affinity = "down", undo_stack = {}, redo_stack = {} } end
			return out
		end, adopt = function() end, open_look = function() end, open_licenses = nil, history = nil --[[ a page's windows are not in the record of steps ]], open_history = nil, open_as = function(one, as) if open_at then open_at(one.address, as, nil, 0) end end, buttons = { max_button_count = shipped.most_buttons, changes = shipped.changes, offers = shipped.offers, groups = groups, keeps_more = true }, first_slots = shipped.slots, layout = arounds.identity_layout,
		undoable_actions = work, find_thumbnail = smalls.find_thumbnail, refresh_thumbnails = smalls.refresh_thumbnails, usage = usage, slots = slots.create_slot_assigner({ is_manual_placement_only = function(id)
			local one = people[id]
			return one ~= nil and one.is_excluded_from_quick_access == true
		end, find_group = function(id)
			local one = people[id]
			return one and one.slot_group
		end, slot_count = 8, usage_tracker = usage, slots_by_context = {}, on_slots_changed = function() end }), windows = shown.own,
		person_of = parts.person_of, now_ms = now_ms, log = log, save = save, open = function(one) go(one.address) end, open_command_palette = function(from) find(from, nil, nil, nil) end, go_to_symbol = function(from)
			local field = from.text()
			local list = field and symbols.create_symbol_list(field, function(place) field:select_quoted_text(place) end)
			return list and function() find(from, nil, list, nil) end
		end, pick_folder = function(from, got) find(from, got, nil, nil) end, choose = function(from, list) find(from, nil, list, nil) end, folders = function()
			local many = 0
			for _, one in ipairs(windows) do if one.own.folder() then many = many + 1 end end
			return many
		end, pending_folder_pick = nil, download = function(things) contents.download(browser, types, things) end, handle_drop_or_paste = take, drop_actions = drops, offer = function(things, verb)
			if verb == "carry" then drops.set_dragged_items(things, "move", true) end
			return offering.offer(things, verb, contents.dragged(browser, types, things)), nil
		end, find_accepted_media_type = function(given)
			if not first.can_arrange then return nil end
			return given.media_types[handed.OWN] and handed.OWN or given.media_types[transfer.FILES] and transfer.FILES or selections.find_text_type(given.media_types)
		end, on_window_closed = ended, quit = function() end, on_window_finished_writing = function() end, on_workspace_restored = function() end, on_window_focused = function() end } --: is_whole(program, thing_windows.Program)
	for_inside = program

	-- Opening ------------------------------------------------------------------------------------------------------------

	-- Those that are being opened.
	local opening = {} --: is(opening, Set(String))
	-- Where a link leads, or nil if that isn't in what is shared: the computer doesn't say it then.
	local function target_of(at, leads_to)
		--: is(at, String); is(leads_to, String)
		--: returns(Optional(String))
		local to = thing.split_entry_address(at)
		if leads_to == "" then return nil end
		for part in leads_to:gmatch("[^/]+") do
			if not to then return nil end
			if part == ".." then to = thing.split_entry_address(to) elseif part ~= "." then to = thing.in_folder(reach, to, part) end
		end
		return to
	end
	open_at = function(at, as, told, links, how)
		local into, from, wanted_as = how and how.into, how and how.from, how and how.wanted
		local apart = wanted_as and wanted_as.fallback_target
		local there, key = window_at(at, as), as and at .. "?" .. as or at
		-- What goes on in a window is shown there whatever else shows it, and a place can have several windows. A file has one.
		local is_another = there ~= nil and there.own.is_navigation_container() and (into ~= nil or how ~= nil and how.is_again == true)
		if there and not is_another then
			there.own.bring_to_front()
			if told then told(there.own, "") end
			return
		end
		-- The window that it goes on in says itself what it's waiting for (pdog.navigation).
		if not from then
			if opening[key] then return end
			opening[key] = true
		end
		local name = name_of(at)
		local function fail(why)
			--: is(why, String)
			--: returns()
			if not from then opening[key] = nil end
			local message = name .. ": " .. why
			log(message)
			-- The window that it would have gone on in says it.
			if not into then
				local node = document.createElement("p")
				node.role, node.textContent = "alert", message
				document.body.append(node)
				browser.setTimeout(function() node.remove() end, ERROR_MS)
			end
			if told then told(nil, why) end
		end
		reach.find_resource(at, function(found)
			if found.discriminator ~= "done" then return fail(results.error_message_from_result(found)) end
			local one = thing.read(types, found.value.type_name, found.value.value)
			if not one then return fail("unsupported type.") end
			if one.type_name == thing.LINK then
				local leads_to = one.value.link_target
				local to = type(leads_to) == "string" and target_of(at, leads_to) or nil
				if not to then return fail("the link's target isn't shared with this device.") end
				if links >= MOST_LINKS then return fail("too many levels of links.") end
				if not from then opening[key] = nil end
				if open_at then open_at(to, as, told, links + 1, how) end
				return
			end
			count = count + 1
			local own_name, new_id = one.name ~= "" and one.name or name, tostring(count)
			-- Its id becomes that of another window on the desk, if it goes on there or is a tab of it.
			local named = { docked = nil, id = new_id, above = function() return above(at) end, takes_files = first.can_arrange and thing.find_part_of_type(types, one, "folders.folder.Folder") ~= nil } --: is(named, in_page.Named)
			shown.name(named)
			-- own_state: what the page kept of the thing itself.
			local out, own_state = how and how.state, nil --: is(out, Optional(Json)); is(own_state, Optional(Json))
			if not as then
				local unsaved = not_saved.find(at)
				own_state = kept[at]
				if own_state == nil and unsaved then own_state = unsaved.out end
			end
			if out == nil then out = own_state end
			local asked = wanted_as --: is(asked, Optional(thing_windows.ViewRequest))
			if wanted_as and apart then asked = { view = wanted_as.view, views = wanted_as.views, fallback_target = { saved_state = own_state, target_presentation = apart.target_presentation, opened = nil } } end
			thing_windows.open(json_codecs.expected_content_size_json_codec, json_codecs.file_byte_range_codec, program, { address = at, versioned_address = found.value.address, type_name = one.type_name, name = own_name, value = one.value, can = one.can }, out, function(own, why)
				if not own then return fail(why) end
				if not from then opening[key] = nil end
				local id, moves = named.id, moves_now
				-- What is moved has another address by then.
				named.above = function() return above(own.resource.address) end
				windows[#windows + 1] = { id = id, own = own }
				if how and how.is_back and moves then moves.restore(own, out) end
				local opened = apart and apart.opened
				if opened and not own.is_navigation_container() then opened(own) end
				-- Where only one is seen, the others are there so that going back takes no time.
				local oldest = windows[1]
				if id == new_id and shown.is_single() and #windows > MOST_HIDDEN and oldest then
					closed.is_passing[oldest.own] = true
					oldest.own.close()
				end
				if not as then closed.list.returned(at) end
				save()
				if told then told(own, "") end
			end, as, nil, nil, into, asked)
		end)
	end

	-- From place to place in one window ----------------------------------------------------------------------------------

	show_error_in_active_window = function(message)
		local active_window = find_window(shown.active())
		if active_window then active_window.show_message(message) end
	end
	local moves = going.new({ window_replacements = parts.window_replacements, browser = browser, reach = reach, types = types, open = function(at, told, how) if open_at then open_at(at, nil, told, 0, how) else told(nil, "") end end, go = go, kept = function(at) return kept[at] end,
		quietly = function(own, is_quiet) closed.is_passing[own] = is_quiet or nil end, is_removed = is_removed, name_of = name_of, link_to = link_to, wanted = wanted, shows = function(at) return window_at(at, nil) ~= nil end,
		is_open = function(own) return id_of(own) ~= nil end, own_of = function(id)
			for _, one in ipairs(windows) do if one.own.id == id then return one.own end end
			return nil
		end, count = function() return #windows end, find = function(own, got) find(own, nil, nil, got) end, opens_in = function(one, as_place)
			local now = settings.tabs
			return (as_place or thing.find_part_of_type(types, one, "folders.folder.Folder")) and now.open_folder_in.value or now.open_file_in.value
		end, changed = save })
	moves_now, program.travel, program.tabs = moves, moves.travel, moves.tabs
	go_from = function(at, from) if not moves.from(at, from) then go(at) end end
	open_kept = function(at, done)
		moves.open_kept(kept[at], function(into, opened)
			local many, go_on = #windows, open_at
			if not go_on then return done() end
			go_on(at, nil, function(own)
				-- One that was there already is no tab of that window.
				opened(#windows > many and own or nil)
				done()
			end, 0, { into = into, is_back = true })
		end)
	end

	-- What the computer does for the views -------------------------------------------------------------------------------

	carried.call_remote_method(side, "search", "", "reads", nil, search_codec.Search(side), function(found) if found.discriminator == "done" then searching.set_there(found.value) else log(results.error_message_from_result(found)) end end)
	carried.call_remote_method(side, "settings", "", "reads", nil, json_codecs.create_device_settings_access_json_codec(side), function(found) if found.discriminator == "done" then here.connect_to_computer(found.value) else log(results.error_message_from_result(found)) end end)
	views.new({ settings_viewers = viewers_of_settings, browser = browser, shared_folder_address = SHARED, parts = parts, side = side, buffers = asker.buffers, reach = reach, file_of = file_of, seen = seen, blank = blank, can_change = first.can_change, has_models = first.has_models, linked = linked, sound = { first_volume = function() return settings.sound.default_volume_percent.value / 100 end, after = function() return settings.sound.after_playing.value end,
		master = function() return settings.sound.master_volume_percent.value / 100 end, display = function()
			local now = settings.sound
			return { visualization_type = now.visualization.value, shape = now.spectrum_shape.value, bars = now.spectrum_bars.value, scale = now.spectrum_scale.value, fall_ms = now.spectrum_fall_ms.value, hold_ms = now.spectrum_hold_ms.value }
		end }, view_of = function(format)
		local one = settings.default_view[format]
		return one and one.value or nil
	end, types = types, now_ms = now_ms, log = log }, function(all_ways, why)
		if not all_ways then
			local node = document.createElement("p")
			node.textContent = why
			document.body.append(node)
			return
		end
		for _, one in ipairs(all_ways) do ways[#ways + 1] = one end
		-- One after the other, so that they lie as they did. Opening the others changes the address.
		local active, all = wanted(), {} --: is(all, List(String))
		local was_active = false
		for _, at in ipairs(were_open) do was_active = was_active or at == active end
		for _, at in ipairs(shown.is_single() and {} or were_open) do if at ~= active then all[#all + 1] = at end end
		-- Each as it was, with where somebody was before in it, and as a tab of the window that it was one of.
		local function next_one(i)
			--: is(i, Number)
			--: returns()
			local at, go_on = all[i], open_kept
			if not go_on then return end
			if at then go_on(at, function() next_one(i + 1) end) elseif was_active then go_on(active, function() end) else open(active, nil) end
		end
		next_one(1)
	end)
	browser.listen.popstate(function()
		local at = wanted()
		-- The browser's Back and Forward are the window's, if they lead to where the window's do and no window shows that.
		if not moves.back_to(at, find_window(shown.active())) then open(at, nil) end
	end)

	-- A link to a thing is opened here, unless the person wants it elsewhere.
	document.listen.click(function(e)
		local target = browser.Element.of(e.target)
		local link = target and target.closest("a")
		local to = link and link.getAttribute("href")
		local at = to and to:match("^%?(.*)$")
		if not at or not link or e.defaultPrevented or e.ctrlKey or e.metaKey or e.shiftKey or e.altKey then return end
		e.preventDefault()
		go_from(browser.decodeURIComponent(at), find_window(shown.owner_of(link)))
	end)
end
