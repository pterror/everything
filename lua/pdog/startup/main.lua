-- The program, for a start that isn't passed on (pdog.startup.single_instance): puts everything together, and runs until it ends.
--
--   main(outside, start): returns once the program is over, or doesn't return where it ends with a status. start: what passing gives. outside:
--     computer(opts) -> what the program uses of the computer. root, is_linux, exit, execute, write: as passing has them
--     guarded(f) -> nil once f has returned, or what went wrong in it, with where. After Ctrl+C it's INTERRUPTED
--
-- What each part needs of the computer is said by computer.platform_interface; pdog.start is what makes `outside`.
local abilities = require("computer.platform_interface")
--: local file_system = require("files.file_system")
local answers_of = require("pdog.startup.action_results")
local around = require("pdog.window_layout")
local arranging = require("pdog.list_sorting")
local asking = require("pdog.external_questions")
local asks = require("pdog.open_requests")
local changes = require("object_store.change_tracking")
local colorers = require("pdog.open_text")
local copying = require("pdog.clipboard_history")
local dbus_bus_constructors = require("dbus.dbus_bus_constructor")
local dbus_services = require("dbus.service")
local declared = require("data.declared")
local desktop_presentation = require("pdog.desktop_presentation")
local display = require("draw.display_list")
local drawing = require("draw.raster")
local files_on_disk = require("files.file_system")
local following_files = require("pdog.path_watcher")
local indexes_of = require("pdog.startup.indexes")
local languages = require("writing.languages")
local leading = require("files.link_resolution")
local libc = require("c.libc")
local listed_here = require("pdog.local_folder_snapshot")
local looking = require("pdog.open_folder_search")
local looks = require("pdog.appearance")
local memories = require("bind.memory")
local notes_source = require("pdog.notes_source")
local on_disks = require("folders.disk_folder")
local origins = require("pdog.download_origin")
local own_places = require("files.app_folders")
local pixel_images = require("draw.pixel_image")

local passing = require("pdog.startup.single_instance")
local polled_connections = require("dbus.polled_connection")
local programs = require("pdog.program")
local results = require("results")
local saved_searches_of = require("pdog.saved_searches")
local servers_of = require("web.server")
local set_properties_of = require("pdog.set_properties")
local shipped = require("pdog.default_configuration")
local socket_event_loops = require("linux.socket_event_loop")
local starting_kept = require("pdog.startup.persistent_references")
local starting_remote = require("pdog.startup.remote")
local desktop_notification_display = require("notifications.desktop_notification_display")
local dbus_desktop_notification_server = require("notifications.dbus_desktop_notification_server")
local event_loop_delay_timer = require("timers.event_loop_delay_timer")
local network_http_client = require("net.network_http_client")
local notification_window_display = require("pdog.notification_window_display")
local pinned_notification_window = require("pdog.startup.notification_window")
local starting_notifications = require("pdog.startup.notifications")
local coroutine_condition_variable = require("coroutine_condition_variable")
local coroutine_tasks = require("coroutine_tasks")
local app_external_question_source = require("pdog.app_external_question_source")
local starting_tray = require("pdog.startup.tray")
local image_encoder = require("image.image_encoder")
--: local sandboxed_process = require("sandboxed_process.process")
local switches = require("pdog.toggles")
local trays = require("tray.tray")
local thing_windows = require("pdog.resource_window")
local things_at = require("pdog.address_resolution")
local ui_windows = require("ui.window")
local versions_of = require("pdog.versions")
local codec = require("web.codec")
local file_codec = require("files.file_codec")
local disk_module = require("pdog.disk")
local resource_opener_codec = require("pdog.resource_opener_codec")
local disk_addresses = disk_module.create_disk_addresses({ folder_to_open_json_codec = resource_opener_codec.Where(codec.DATA_ONLY_ENDPOINT), archive_to_open_json_codec = resource_opener_codec.Inside(codec.DATA_ONLY_ENDPOINT), remote_place_to_open_json_codec = resource_opener_codec.Place(codec.DATA_ONLY_ENDPOINT) })

--: extends(files_on_disk.FileSystem, leading.WatchPathInspector); extends(files_on_disk.FileSystem, versions_of.Files); extends(files_on_disk.FileSystem, origins.Options)
--: extends(on_disks.DiskFolders, listed_here.Disk)

--: ComputerOptions = { root = String, app_id = String, mixer_name = String, name = String, log = Function({ String }, {}), libraries = List(String), index_keeping = String, process_name = String,
--:   create_dbus_bus = Function({ dbus_bus_constructors.DbusConnectionDependencies }, { dbus_services.Bus }),
--:   create_polled_dbus_connector = Function({ polled_connections.PolledConnectionOptions }, { polled_connections.PolledConnector }),
--:   create_socket_event_loop = Function({ libc.Library, memories.Memory, Function({ String }, {}) }, { socket_event_loops.SocketEventLoop }),
--:   create_image_encoder = Function({ file_system.FileSystem, memories.Memory, String, Function({ sandboxed_process.SandboxedProcessOptions }, { Optional(sandboxed_process.SandboxedProcess), Optional(String) }), String, Optional(String) }, { image_encoder.ImageEncoder }) }
--: is_data_type(ComputerOptions)
--: extends(ComputerOptions, dbus_bus_constructors.DbusBusConstructorDependency); extends(ComputerOptions, polled_connections.PolledDbusConnectorConstructorDependency)
--: extends(ComputerOptions, socket_event_loops.SocketEventLoopConstructorDependency); extends(ComputerOptions, image_encoder.ImageEncoderConstructorDependency)
--: Outside = {
--:   root = String,
--:   is_linux = Boolean,
--:   computer = Function({ ComputerOptions }, { abilities.Computer }),
--:   exit = Function({ Number }, {}),
--:   execute = Function({ String }, { Number }),
--:   write = Function({ String }, {}),
--:   guarded = Function({ Function({}, {}) }, { Optional(String) }),
--: }

local APP_NAME = "Pandora's Glass"
-- NOTIFICATION_SERVICE_TIMEOUT_MS: How long the desktop's notification service may take to answer.
-- NOTIFICATIONS_CLOSING_TIMEOUT_MS: How long ending the program may wait until the notifications are withdrawn, also those on the phone.
local NOTIFICATION_SERVICE_TIMEOUT_MS, NOTIFICATIONS_CLOSING_TIMEOUT_MS = 5000, 2000
-- What `guarded` gives after Ctrl+C.
local INTERRUPTED = "interrupted!"

return function(outside, start)
	--: is(outside, Outside); is(start, passing.Start)
	local root, source, log, own_state, on_web, dropped, named, action = outside.root, start.source, start.log, start.state, start.web, start.dropped, start.named, start.action
	local sys = outside.computer({ root = root, app_id = "pdog", mixer_name = "Pandora's Glass", name = "pdog", log = log, libraries = { "tls", "sqlite" }, index_keeping = "pdog/index_start.lua", process_name = require("pdog.startup.process_names").name("pdog/start"), create_dbus_bus = require("pdog.startup.dbus").create_dbus_bus,
		create_polled_dbus_connector = require("pdog.startup.dbus").create_polled_dbus_connector, create_socket_event_loop = require("pdog.startup.socket_event_loop_implementation").create_socket_event_loop,
		create_image_encoder = require("pdog.startup.image_encoders").create_image_encoder })
	local home = sys.home_folder_path
	-- Where each kind of thing is kept: on the disk, or where nothing can be written there, in memory (files.app_folders). Everything below is handed the path and works the same in either.
	local function place_for(which)
		--: is(which, own_places.AppFolderKind)
		--: returns(own_places.AppFolder)
		local own = sys.app_folders
		return own and own.resolve_app_folder(which) or own_places.app_folder_from_path(sys.files, assert((sys.find_app_folder_path(which))))
	end
	local function place_named(path)
		--: is(path, String)
		--: returns(own_places.AppFolder)
		local own = sys.app_folders
		return own and own.choose_state_folder(path) or own_places.app_folder_from_path(sys.files, path)
	end
	local state_place = own_state and place_named(assert(sys.files.path_from_native_path(own_state), "no folder can be called that")) or place_for("state")
	local state = state_place.path
	local function prepare(path)
		--: is(path, String)
		--: returns()
		local ok, why = sys.files.create_private_directories(path)
		if not ok then log("Can't create " .. path .. ": " .. tostring(why)) end
	end
	prepare(state)

	local function asks_in(folder)
		--: is(folder, String)
		--: returns(asks.Asking)
		return asks.new({ files = sys.files, directory = folder .. "/asked", now_unix_seconds = sys.now_unix_seconds, random_bytes = sys.random_bytes })
	end
	local asked = asks_in(state)
	-- Another start looks for itself where it can write, and hands over what it asks for there.
	local function asked_in()
		--: returns(List(String))
		local out = { state .. "/asked" } --: is(out, List(String))
		for _, one in ipairs(state_place.list_other_existing_paths()) do out[#out + 1] = one .. "/asked" end
		return out
	end
	local wanted, not_there = asks.files_in(named, sys.files)
	for _, one in ipairs(not_there) do log(one) end
	if #named > 0 and #wanted == 0 then return outside.exit(1) end
	-- Before it's known which instance opens them, so that none is lost when several are started at once.
	local token = sys.find_launch_token()
	if dropped then
		local ok, trouble = asked.put_given(dropped, token)
		if not ok then log("Can't pass on what was dropped: " .. tostring(trouble)) end
	end
	-- Here no instance runs: it would have been told above.
	if start.is_handed and outside.is_linux and #named == 0 and not own_state and not on_web and outside.execute(("setsid -f '%s' </dev/null >/dev/null 2>&1"):format((sys.files.realpath(source .. "/bin/pdog") or source .. "/bin/pdog"):gsub("'", "'\\''"))) == 0 then return outside.exit(0) end
	if action and not start.is_passed then
		local ok, trouble = asked.put_action(action, start.arguments, token, "")
		if not ok then log("Can't pass on what to do: " .. tostring(trouble)) end
	elseif (#wanted > 0 or token) and not start.is_passed then
		local ok, trouble = asked.put(wanted, token)
		if not ok then log("Can't pass on what to open: " .. tostring(trouble)) end
	end

	local program, indexes_early = nil, nil --: is(program, Optional(programs.Program)); is(indexes_early, Optional(indexes_of.Indexes))
	-- For what only runs once they're there.
	local function app() return assert(program, "the program isn't there yet") end
	-- Where a start with `do` waits for its action's result: there once this is the one instance. nil where no system gives such a place.
	local answers = nil --: is(answers, Optional(answers_of.Answers))
	-- Whether the windows are gone and what is left is saved.
	local is_finishing = false
	-- done: called when the actions that were asked for allow other windows to open.
	local function hear_asked(is_start, done)
		-- An ending program can't do anything else any more, so that is for the next one: whoever asked for it starts that.
		local only = (is_finishing or program ~= nil and program.is_ending()) and "quit" or nil
		-- The same can have been asked for twice, such as by a start that failed.
		local paths, by, is_given, is_in, acts = {}, nil, false, {}, {}
		local all = asked.take(only)
		for _, folder in ipairs(state_place.list_other_existing_paths()) do for _, one in ipairs(asks_in(folder).take(only)) do all[#all + 1] = one end end
		for _, one in ipairs(all) do
			acts[#acts + 1] = one.action
			for _, path in ipairs(one.paths) do
				if not is_in[path] then paths[#paths + 1], is_in[path] = path, true end
			end
			by = one.token or by
			local dropped_here = one.given
			if dropped_here then
				is_given = true
				local it, trouble = require("pdog.external_drop").read(dropped_here, function(fn) sys.schedule(fn, sys.now_ms()) end)
				if it then app().dropped(it.given, it.spot) else app().say("Can't open the dropped item: " .. tostring(trouble)) end
			end
		end
		if #paths > 0 or not only and not is_start and not is_given and #acts == 0 then app().asked(paths, by) end
		-- All at once: the program can end before the last one's turn.
		local expected = {} --: is(expected, Map(Number, asking.Asker))
		local waited_for = answers
		if waited_for then for i, one in ipairs(acts) do if one.ticket then expected[i] = waited_for.expect(one.ticket) end end end
		local function go(i)
			local one = acts[i]
			if not one then return done() end
			-- It isn't done, and whoever waits hears that the program ended.
			if app().is_ending() and one.id ~= "quit" then return go(i + 1) end
			-- Where nobody waits, what went wrong is said beside a window.
			local waited = { input = function() return nil end, who = function() return nil end, known = function() end, gone = function() end, finish = function(status, text)
				if status == asks.EXIT.wrong then app().say(text) end
			end } --: is(waited, asking.Asker)
			app().act(one.id, one.args, by, expected[i] or waited, function() go(i + 1) end)
		end
		go(1)
	end
	-- Until the program is there, what is asked for waits in its folder.
	local free, why = sys.acquire_single_instance("pdog " .. state_place.preferred_path, function() if program then hear_asked(false, function() end) end end)
	if not free then
		if why ~= "it runs already" then log(why or "The program can't be started") end
		return outside.exit(why == "it runs already" and #not_there == 0 and 0 or 1)
	end
	-- What earlier runs could only keep in memory. If it can't be put into the folder now, the program goes on where it is. Nothing in the folder is open yet.
	local taken_over = {} --: is(taken_over, List(String))
	do
		local taking_over = require("pdog.startup.fallback_folder_merge")
		local stands = require("files.fallback_folders").create_fallback_folders(sys.files, sys.memory.view)
		local left = state_place.find_unmerged_fallback_folder()
		while left do
			local tells, why_not = taking_over.merge_fallback_folder(state, left, taking_over.list_moved_folders(stands, { place_for("data"), state_place }), sys.files, sys.memory, sys.replace_database_file, sys.random_bytes, sys.now_unix_seconds)
			if not tells then
				state_place = state_place.use_fallback_folder(left, why_not or "it can't be written to")
				state = state_place.path
				-- What this start asked for itself is found at the other places.
				asked = asks_in(state)
				break
			end
			for _, one in ipairs(tells) do taken_over[#taken_over + 1] = one log(one) end
			left = state_place.find_unmerged_fallback_folder()
		end
		state_place.initialize_fallback_folder()
		if state_place.is_fallback_folder then taking_over.begun(sys.files, state) end
		taking_over.lead_on(sys.files, stands, state, { place_for("data"), state_place })
	end
	if state_place.fallback_reason then log("The state is kept in memory: " .. state_place.fallback_reason) end
	local answering = sys.serve_requests
	if answering then
		prepare(state .. "/asked")
		asks.forget_results(sys.files, state .. "/asked", sys.now_unix_seconds())
		answers = require("pdog.startup.action_results")({ serve = answering, path = state .. "/asked/answer.socket", wake = sys.schedule, now_ms = sys.now_ms, log = log, read_input = require("pdog.startup.question_dependencies")(sys.files, sys.memory, asked_in).read_input, who_of = require("pdog.startup.question_dependencies")(sys.files, sys.memory, asked_in).who_of,
			is_untaken = function(ticket)
				if asked.has_ticket(ticket) then return true end
				for _, folder in ipairs(state_place.list_other_existing_paths()) do if asks_in(folder).has_ticket(ticket) then return true end end
				return false
			end, leave_result = function(ticket, result)
				-- Whoever waits for it reads it now, so it needn't be on the disk.
				local ok, why = sys.files.replace_file_without_sync(asks.result_path(state .. "/asked", ticket), result)
				if not ok then log("Can't leave the result of an action: " .. tostring(why)) end
			end })
	end

	local described = require("web.type_descriptions")
	local days, zones = require("times.days"), require("times.time_zones")
	-- How large pictures in lists are (device pixels: 8 lines of text on a screen of 200 %), and of how large files (bytes).
	local SMALL, MOST_FOR_SMALL = 320, 64 * 2 ^ 20
	-- Whether what people do is lost with the next start of the computer: by where it's kept, or as a file of the state can't be written at the moment. By the places alone, so what is saved elsewhere isn't meant, and nor is the cache.
	local is_kept_for_good = state_place.is_persistent and place_for("data").is_persistent and place_for("settings").is_persistent
	local unwritten, losing = {}, changes.create_change_log() --: is(unwritten, Set(String))
	-- Stays true when the file that failed is removed, which takes it out of `unwritten`.
	local has_state_file_write_failed = false
	local function loses()
		--: returns(Boolean)
		losing:record_read("losing")
		return not is_kept_for_good or next(unwritten) ~= nil
	end
	-- What the program saves for itself. So much may wait in memory before long texts wait instead (bytes).
	local saving, MOST_WAITING = sys.create_save_queue(function(path, is_failing)
		if path:sub(1, #state + 1) ~= state .. "/" then return end
		has_state_file_write_failed = has_state_file_write_failed or is_failing
		unwritten[path] = is_failing or nil
		losing:record_change("losing")
	end), 8 * 2 ^ 20
	local journal = require("pdog.journal").new({
		read = function(name) return saving.read(state .. "/" .. name) end,
		replace = function(name, bytes, done) saving.replace(state .. "/" .. name, bytes, done) end,
		begin = function(name, failed) return saving.create_file_writer(state .. "/" .. name, failed) end,
		remove = function(name) saving.remove(state .. "/" .. name) end,
		part = function(name, from, count) return saving.read_range(state .. "/" .. name, from, count) end,
		is_behind = function() return saving.get_unsaved_byte_count() > MOST_WAITING end,
		freed = function() sys.garbage_collection_scheduler.request_memory_release(true) end,
		list = function()
			local names = {}
			for i, one in ipairs(sys.files.list_directory(state) or {}) do names[i] = one.name end
			return names
		end,
	}, log)

	-- What there is ---------------------------------------------------------------------------------------
	--
	-- Each thing that is there from the start is a line in `begins`: what it's called in addresses, and what writes it. Only `open` is: nothing is there that nobody has opened.
	-- What a folder's listing shows, for finding again what another program moved (pdog.persistent_references), once that is there.
	local met = nil
	local disk = sys.create_disk_folders(nil, function(path, status) if met then met(path, status.device_id, status.inode_number, status.birth_time) end end)
	local trash = sys.create_trash(disk.get_folder)
	-- Folders on other machines: made once there are settings, which have the saved ones.
	local remote_early = nil --: is(remote_early, Optional(starting_remote.Remote))
	local tools_ = { now_ms = sys.now_ms, schedule = sys.schedule } --: is(tools_, results.EventLoop)
	local archive_formats = require("pdog.startup.archive_readers")(tools_, sys.now_unix_seconds, sys.memory, sys.libarchive)
	local opener = require("pdog.local_opener")({ place = function(address, told) return assert(remote_early, "no server can be reached yet").place(address, told) end, at = disk.get_folder, kind = function(path) return sys.files.find_file_type(path) end, home = home, tools = { now_ms = sys.now_ms, schedule = sys.schedule }, formats = archive_formats })
	local notations = require("colors.notation")
	local json = require("web.json")
	local clock = sys.read_time_zone_file()
	local zone = clock and zones.parse_tzif("here", clock) or zones.utc
	-- Beside a window, once there is one.
	local function say(text) if program then app().say(text) end end
	local clipboard = require("pdog.startup.clipboard")({ log = log, state = state, zone = zone, say = say, file_name = require("pdog.settings").NAME }, sys.files, tools_, sys.now_unix_seconds, sys.open_object_store, sys.system_clipboards)
	local history = clipboard.history
	local begins = { open = function(side) return require("pdog.resource_opener_codec").Opener(side).write(opener, "open") end,
		[copying.PLACE] = function(side) return require("folders.folder_codec").Folder(side).write(require("clipboard.history_folder").folder(history, tools_), copying.PLACE) end }
	-- What is at an address (pdog.address_resolution), for whatever keeps things by their addresses; made once the addresses can be reached.
	local things_early = nil --: is(things_early, Optional(things_at.ThingsAt))
	-- What keeps things by their keys (pdog.startup.persistent_references), once the addresses can be reached.
	local kept_early = nil --: is(kept_early, Optional(starting_kept.Kept))
	-- The shelf has a file as the address that it had when it was put there; where that file is by now is asked each time the shelf is read.
	local shelf_folder = require("pdog.shelf_folder").new({ history = history, folder_at = disk.get_folder, path_of = disk_addresses.path_from_address, now = function(path) return kept_early and kept_early.on_disk.now_at(path) end, find = function(at, told) assert(things_early, "nothing can be found yet").find(at, told) end, tools = tools_ })
	begins[require("pdog.shelf").PLACE] = function(side) return require("folders.folder_codec").Folder(side).write(shelf_folder.folder, require("pdog.shelf").PLACE) end
	-- What an address can lead to: with more here, other kinds of things are there.
	local types = described.merge({}, { require("folders.folder_types"), require("files.file_types"), require("pdog.resource_opener_types"), require("processes.program_rows_types"), require("schedules.service_rows_types"), require("audio_io.sound_graph_types"), require("audio_io.connection_store_types"), require("pdog.sound_rows_types"), require("pdog.history_rows_types"), require("files.trash_rows_types"), require("pdog.search_rows_types"), require("packages.installed_software_rows_types"), require("search.item_list_types"), require("disks.drive_rows_types") })

	-- Where things go that aren't put into a folder, and what is removed ------------------------------------

	local function made(path)
		local ok, trouble = sys.files.create_private_directories(path)
		if not ok then return nil, "Can't create " .. path .. ": " .. tostring(trouble) end
		return path
	end
	local function own() return made(assert((sys.find_app_folder_path("data"))) .. "/things") end

	local function clock_now()
		local now = sys.now_unix_seconds()
		local _, hour, minute, second = days.date_and_time_from_clock(zones.clock_from_unix_seconds(zone, now))
		local clock = { now_unix_seconds = now, midnight = now - (hour * 3600 + minute * 60 + second) } --: is(clock, arranging.Clock)
		return clock
	end
	local function date_text()
		local day, hour, minute, second = days.date_and_time_from_clock(zones.clock_from_unix_seconds(zone, sys.now_unix_seconds()))
		return ("%04d-%02d-%02dT%02d:%02d:%02d"):format(day.year, day.month, day.day, hour, minute, second)
	end

	-- What it's shown with ---------------------------------------------------------------------------------

	local count, session = 0, tostring(sys.now_unix_seconds())
	local reached = require("web.resource_server").new({ file_byte_range_codec = require("files.file_codec").Range(require("web.codec").DATA_ONLY_ENDPOINT), file_json_codec = require("files.file_codec").File(require("web.codec").DATA_ONLY_ENDPOINT), root_writers = begins, log = log, create_change_key = function()
		count = count + 1
		return session .. "-" .. count
	end })
	local reach = require("pdog.resource_client").create_local_client(reached, types)
	-- The title that the store keeps for a thing (looking.settable_in_store), once there is a store.
	local kept_title = nil --: is(kept_title, Optional(Function({ String, Function({ Optional(String) }, {}) }, {})))
	local things = things_at.new({ reach = reach, types = types, title = function(at, told) if kept_title then kept_title(at, told) else told(nil) end end })
	things_early = things
	local lists = require("pdog.local_folder_snapshot")({ disk = disk, reached = reached, reach = reach, types = types, path_of = disk_addresses.path_from_address })
	local given = require("pdog.startup.exported_files")(sys.files, sys.create_app_folder, sys.now_unix_seconds)
	local follow = require("pdog.folder_watcher").new({ resource_client = reach, path_from_address = disk_addresses.path_from_address, at_path = function(path) return disk_addresses.folder_address_from_path(reach, path) end, now_ms = sys.now_ms, schedule = sys.schedule })
	local kept = starting_kept.new(disk_addresses, { state = state, saving = saving, reach = reach, follow = follow, is_in_trash = trash.is_in_trash, log = log }, sys.files, tools_, sys.now_unix_seconds, sys.random_bytes)
	kept_early, met = kept, kept.on_disk.met
	local fonts = require("pdog.startup.fonts")(sys.fonts, root)
	local person_of = fonts.person_of
	local look_early = nil --: is(look_early, Optional(looks.Looks))
	local function look_now() return assert(look_early, "the look isn't there yet") end
	local person = person_of(function() return look_now().get_theme(nil, nil) end)
	local bus = sys.connect_accessibility_bus()
	local copies_early = nil --: is(copies_early, Optional(copying.Copies))
	local shows = { now_ms = sys.now_ms, open_window = sys.open_window, find_window_role_error = sys.find_window_role_error, garbage_collection_scheduler = sys.garbage_collection_scheduler } --: is(shows, ui_windows.WindowSystem)
	local windows = ui_windows.new(shows, bus and require("ui.atspi").new(bus, "Pandora's Glass"), function(offered) return copies_early and copies_early.heard(offered) or offered end)

	-- The settings ---------------------------------------------------------------------------------------
	--
	-- One file for the person to read and change (docs/settings.md). It's made when they first change something, or open it. Only this part opens it.
	local own_settings = require("pdog.settings")
	local declared_settings = require("pdog.settings_schema")
	local settings_at = assert((sys.find_app_folder_path("settings")))
	local settings_path = settings_at .. "/" .. own_settings.NAME
	-- early: what was wrong with the file before there were windows to say it in.
	local early = nil --: is(early, Optional(String))
	local function tell(why)
		log(why)
		if program then app().say(why) else early = why end
	end
	-- Where it's written: what a link leads to, if that can be; not one that Home Manager has put there, where what is changed would be gone with the next switch. Nor a file that somebody has made read-only, which could be replaced.
	local function settings_target()
		local is_link = sys.files.is_link(settings_path)
		if not is_link and not sys.files.find_file_type(settings_path) then return settings_path, nil end
		local target = sys.files.realpath(settings_path)
		local above = target and target:match("^(.*)/")
		if target and above and sys.files.can_write(target) and sys.files.can_write(above) then return target, nil end
		return nil, own_settings.NAME .. (is_link and " is a link to " .. tostring(target or sys.files.read_link(settings_path)) .. ", which is read-only" or " is read-only") .. ". Changes apply and are kept, but not in this file."
	end
	-- The names that the settings window offers where a declaration can't have them.
	local known_commands, known_types, known_cards = {}, {}, {} --: is(known_commands, List(declared.NameSuggestion)); is(known_types, List(declared.NameSuggestion)); is(known_cards, List(declared.NameSuggestion))
	local function add_known(all, name)
		--: is(all, List(declared.NameSuggestion)); is(name, String)
		--: returns()
		all[#all + 1] = { name = name }
	end
	for _, card in ipairs(sys.gpu_selector and sys.gpu_selector.list_gpus() or {}) do if card.id ~= "" then add_known(known_cards, card.id) end end
	for _, name in ipairs({ "folder", "picture", "film", "model", "data", "text", "unknown" }) do add_known(known_types, name) end
	do
		local seen = {}
		for _, list in ipairs({ shipped.bindings, require("ui.text_commands").key_bindings }) do for _, one in ipairs(list) do
			if not seen[one.id] then add_known(known_commands, one.id) end
			seen[one.id] = true
		end end
		-- Actions without a key can get one.
		for id in pairs(shipped.people) do if not seen[id] then add_known(known_commands, id) end end
		table.sort(known_commands, function(a, b) return a.name < b.name end)
	end
	local known_names = { commands = known_commands, types = known_types, graphics_cards = known_cards }
	local settings_data_type = require("data.declared").data_type_from_declaration(declared_settings.read, known_names)
	local settings_for_everything = own_settings.new({ problem = function()
		local _, why = settings_target()
		return why
	end, description = { data_type = settings_data_type, names = {}, initially_expanded_paths = { "appearance", "appearance/default" }, has_all = true, find_default_text = function(names)
		return look_early and look_early.holds(names)
	end, find_value_note = function(names, said) return look_early and look_early.note(names, said) end },
		now_ms = sys.now_ms, wake = sys.schedule, told = tell, read = function() return saving.read(sys.files.realpath(settings_path) or settings_path) end, write = function(bytes, done)
			local target, no = settings_target()
			if not target then return done(false, no or "") end
			local there, why = sys.files.create_private_directories(settings_at)
			if not there then return done(false, "Can't create " .. settings_at .. ": " .. tostring(why)) end
			saving.replace(target, bytes, function(ok, trouble)
				done(ok, trouble and "Can't save " .. own_settings.NAME .. ": " .. trouble or "")
			end)
		end })
	local device_settings = require("pdog.startup.device_settings")({ read_state_file = function(name) return saving.read(state .. "/" .. name) end, replace_state_file = function(name, bytes, on_replaced) saving.replace(state .. "/" .. name, bytes, on_replaced) end,
		remove_state_file = function(name)
			saving.remove(state .. "/" .. name)
			return nil
		end, list_device_settings_file_names = function()
			local file_names = {} --: is(file_names, List(String))
			if sys.files.find_file_type(state .. "/device_settings") == "dir" then
				for _, entry in ipairs(sys.files.list_directory(state .. "/device_settings") or {}) do file_names[#file_names + 1] = entry.name end
			end
			return file_names
		end, create_device_settings_folder = function()
			local is_there, error_message = sys.files.create_private_directories(state .. "/device_settings")
			return not is_there and "Can't create " .. state .. "/device_settings: " .. tostring(error_message) or nil
		end, settings_description = { data_type = settings_data_type, names = {}, initially_expanded_paths = {}, has_all = true, find_default_text = function() return nil end, find_value_note = function() return nil end }, settings_file_event_loop = { now_ms = sys.now_ms, schedule = sys.schedule }, log_settings_file_error = log, show_settings_of_this_device_error = tell })
	local settings, settings_document_store = require("pdog.layered_settings").create_layered_settings({ settings_for_everything = settings_for_everything, settings_of_device = device_settings.get_settings_of_this_device(), show_changed_layer = function(layer_description) if program then app().show_changed_layer(layer_description) end end })
	-- Its path without links; it's created if necessary. Or nil and why.
	local function settings_file()
		settings.flush()
		if not sys.files.find_file_type(settings_path) then
			local ok, why = sys.files.create_private_directories(settings_at)
			if ok then ok, why = sys.replace_file_without_sync(settings_path, "") end
			if not ok then return nil, "Can't save " .. own_settings.NAME .. ": " .. tostring(why) end
			settings.again()
		end
		return sys.files.realpath(settings_path) or settings_path, ""
	end
	local function open_settings()
		local path, why = settings_file()
		if path then app().asked({ path }) else app().say(why) end
	end
	local look = require("pdog.appearance").new({ first = shipped.default_appearance, settings = settings, settings_document_store = settings_document_store, usual_font = fonts.usual })
	look_early = look
	local settings_subjects_of_windows = require("pdog.settings_subjects_of_windows").create_settings_subjects_of_windows()
	-- changed: told when a machine comes or goes, once the windows are there to say it.
	local remote_places = starting_remote(disk_addresses, { root = root, state = state, log = log, confirm = function(asked) app().confirm(asked) end, changed = function(server) if program then app().remote_changed(server) end end,
		settings = function() return settings end, again = function(server) if program then app().look_again(server) end end },
		sys.files, tools_, sys.now_unix_seconds, sys.random_bytes, sys.installed_programs, sys.network, sys.serve_requests, sys.list_environment)
	remote_early = remote_places
	-- For other editors, which know settings.toml from this file (docs/settings.md). After the start, as nobody waits for it.
	sys.schedule(function()
		local folder = sys.find_app_folder_path("cache")
		if not folder or not sys.files.create_private_directories(folder) then return end
		-- The path of a copy (bin/pdog) names what its files are, and nothing in the Nix store changes.
		local program_path = sys.files.realpath(root) or root
		local is_program_immutable = source ~= root or program_path:sub(1, 11) == "/nix/store/"
		require("pdog.settings_schema_file")(folder .. "/settings.schema.json", is_program_immutable and program_path or nil, known_names, settings_data_type, saving, log)
	end, sys.now_ms() + 3000)
	local backgrounds = require("pdog.startup.checking_names")({ log = log, look = look, settings = settings, home = home, shipped_face = fonts.shipped_face, say = say }, sys.fonts, sys.read_image, tools_)
	local graphics = sys.gpu_selector
	if graphics then
		-- Why the usual card can't be used. It's only said once somebody chooses it.
		local unsaid = nil --: is(unsaid, Optional(String))
		local function card_changed()
			local wanted, before = settings.now().graphics_card, unsaid
			unsaid = nil
			graphics.select_gpu(wanted.value, function(why, was_counted_on)
				log(why)
				if wanted.explicit_value == nil and not was_counted_on then unsaid = why elseif program then app().say(why) end
			end)
			if before and wanted.explicit_value == nil then unsaid = before elseif before and wanted.explicit_value == "auto" and program then app().say(before) end
		end
		look.follow(card_changed)
		card_changed()
	end
	clipboard.follow(settings)
	require("pdog.startup.popups")(sys.popup_mode_selector and sys.popup_mode_selector.select_popup_mode, settings)
	-- It can be a link, or be in a linked folder, and it doesn't have to be there yet.
	require("pdog.path_watcher").new({ files = sys.files, follow = follow, at_of = function(path) return disk_addresses.folder_address_from_path(reach, path) end })(settings_path, function() settings.again() end)
	local tray_early = nil --: is(tray_early, Optional(starting_tray.TrayStart))
	sys.subscribe_to_dark_mode(look.by_desktop)
	sys.subscribe_to_reduced_motion(function(is_still)
		fonts.be_still(is_still)
		look.redress()
	end)
	local outlined_languages = nil --: is(outlined_languages, Optional(List(languages.Language)))
	local function outlined()
		outlined_languages = outlined_languages or require("writing.outlines").list_outline_languages(sys.syntax_languages)
		return outlined_languages
	end
	local since = nil --: is(since, Optional(colorers.Since))
	do
		-- Those of other version control systems would come after it in this list.
		local earlier = require("files.previous_versions").create_first_available_source({ sys.create_last_commit_source(disk.get_folder) })
		since = { of = function(at, told)
			local path = disk_addresses.path_from_address(at)
			if not path then return nil end
			return earlier.subscribe(path, told)
		end, later = function(f) sys.schedule(f, 0) end }
	end
	local coloring = { since = since, languages = sys.syntax_languages, colorer = sys.create_syntax_highlighter(function() return sys.syntax_languages end), language = sys.locale, outliner = sys.create_syntax_highlighter(outlined), outlined = outlined } --: is(coloring, colorers.Coloring)
	local schemas = require("pdog.startup.schemas")({ root = root, log = log, state = state, look = look, settings = settings, saving = saving, home = home, path_of = disk_addresses.path_from_address },
		sys.files, sys.memory, sys.now_unix_seconds, sys.find_app_folder_path, sys.get_storage_properties, sys.read_image, sys.network)
	local function target_of(at)
		local path = disk_addresses.path_from_address(at)
		local real = path and sys.files.realpath(path)
		return real and real ~= path and disk_addresses.entry_address_from_path(reach, real) or at
	end
	local function picture_of(list, w, h, scale)
		--: is(list, display.DisplayList); is(w, Number); is(h, Number); is(scale, Number)
		--: returns(drawing.Surface)
		local surface = drawing.create_surface(sys.memory, w, h, sys.pixel_row_blender)
		list:draw_on_surface(surface, 0, 0, scale, sys.glyphs)
		return surface
	end
	local models = require("pdog.startup.models")({ look = look, settings = settings, path_of = disk_addresses.path_from_address }, sys.files, sys.memory, tools_, sys.read_image, sys.model_gpu_process, sys.read_3d_model, sys.set_3d_model_limits)
	local character_names = require("pdog.character_names")({ read_file = function(path) return (sys.files.read_file(path)) end, memory = sys.memory, root = root })
	-- Properties that people set (docs/properties.md). Without the store there is nowhere for those that a thing can't keep itself, so nothing is offered.
	-- Searches saved as places (pdog.saved_searches), kept in the same store. They search as the search window does, which the program has once it's there.
	local searches_early = nil --: is(searches_early, Optional(saved_searches_of.SavedSearches))
	-- The places that aren't folders of a disk, by address (pdog.program's `places`), once the program has them.
	local places_known = {}
	-- What a row says of where the thing at an address is, whatever place that is: a web address itself; of what is in the trash, the trash; of a file or folder, the
	-- folder that it's in; of a row of a list, the list.
	local function where_is(at)
		if require("pdog.link_targets").is_web(at) then return at end
		local path = disk_addresses.path_from_address(require("pdog.resource").strip_version(at))
		if path then
			if trash.is_in_trash(path) then return require("pdog.trash_actions").TITLE end
			local folder = path:match("^(.+)/[^/]+/*$") or "/"
			return folder == home and "~" or folder:sub(1, #home + 1) == home .. "/" and "~" .. folder:sub(#home + 1) or folder
		end
		local place = require("pdog.resource").split_entry_address(at)
		local named = place and places_known[place]
		return named and named.name or place or ""
	end
	local keeper = clipboard.keeper
	local cache_folder_path = sys.find_app_folder_path("cache")
	local database_file_copier = cache_folder_path and require("pdog.startup.private_database_copies").create_database_file_copier(sys.files, cache_folder_path, sys.random_bytes) or nil
	local properties_made = nil --: is(properties_made, Optional(set_properties_of.SetProperties))
	if keeper then
		local places = require("pdog.address_references").in_store(require("search.stored_editable_properties")({ store = keeper.user_store, event_loop = tools_ }), kept.keeping, function(keys)
			kept.on_disk.hold(keys)
			kept.on_disk.sweep()
		end)
		kept_title = function(at, told)
			places.get_editable_properties(at).list_properties(function(listed) told(listed.discriminator == "done" and require("search.property").list_texts(listed.value, require("search.property").names.title)[1] or nil) end)
		end
		-- With the actions that import bookmarks into the same store (docs/bookmarks.md).
		local own_properties = require("pdog.startup.bookmarks")({ files = sys.files, open_database = sys.open_database, database_file_copier = database_file_copier, home = home, config = sys.getenv("XDG_CONFIG_HOME"), tools = tools_,
			kept = places, store = keeper.user_store, path_of = disk_addresses.path_from_address,
			properties = set_properties_of.new({ kept = places, path_of = disk_addresses.path_from_address, at_of = function(path) return disk_addresses.entry_address_from_path(reach, path) end, folder = disk.get_folder,
				kinds = require("search.stored_property_types")({ store = keeper.user_store }), find = things.find, where = where_is, today = function() return (days.date_and_time_from_clock(zones.clock_from_unix_seconds(zone, sys.now_unix_seconds()))) end }) })
		properties_made = own_properties
		own_properties.follow(function(keys) if searches_early then searches_early.changed(keys) end end)
	end
	local set_properties = properties_made
	local saved_searches = keeper and saved_searches_of.new({ store = keeper.user_store, tools = tools_, look = function(words, add, ended, reads, only) return app().search(words, add, ended, reads, only) end,
		in_store = set_properties and set_properties.find_kept or nil, path_of = disk_addresses.path_from_address, folder = disk.get_folder, roots = function() return app().searched_folders() end,
		begin = function(at, listing) begins[at] = function(side) return require("pdog.search_rows_codec").Listing(side).write(listing, at) end end }) or nil
	searches_early = saved_searches or nil
	local kind_of = set_properties and set_properties.kind_of or nil
	local extensions = require("pdog.startup.extensions").start(disk_addresses, { open_archive = opener.open_inside, folder_on_disk = disk.get_folder, new_archives = require("pdog.startup.archive_writers")(tools_, sys.now_unix_seconds, sys.memory, sys.libarchive), person_home = home,
		shows_at = function(at, title) app().open(at, title) end, address_on_disk = function(path) return disk_addresses.entry_address_from_path(reach, path) end, asks_person = function(asked) app().confirm(asked) end, tells_person = function(text) app().say(text) end,
		is_daily_update_check_on = function() return settings.now().extensions.check_for_extension_updates_daily.value end },
		sys.files, tools_, sys.find_app_folder_path, sys.getenv, sys.installed_programs, sys.create_command_runner, sys.network, sys.now_unix_seconds, sys.cpu_architecture, outside.is_linux)
	local function find_index_of_path(path) return indexes_early and indexes_early.folders.place(path) end
	local screenshot_draft_storage = require("pdog.startup.screenshot_draft_storage")(sys.start_computer_worker_process, sys.memory, tools_, sys.random_bytes, sys.files, function(why) app().say("Can't save the screenshot draft: " .. why) end)
	local file_property_readers = require("pdog.startup.file_property_readers")(saving, disk_addresses.path_from_address, function(path) return disk.get_folder(path) end, find_index_of_path,
		sys.files, sys.memory, tools_, sys.now_unix_seconds, sys.find_app_folder_path,
		screenshot_draft_storage.wrap_image_opener_for_screenshot_placeholders(function(image_source, on_image_opened) return sys.open_image_source(image_source, on_image_opened, nil) end))
	local media_playback = require("pdog.startup.media_playback")(settings, disk_addresses.path_from_address, log,
		sys.files, sys.memory, tools_, sys.now_unix_seconds, sys.find_app_folder_path, sys.get_storage_properties, sys.connect_dbus, sys.open_video, sys.play_video, sys.sound_output_device, sys.getenv("XDG_RUNTIME_DIR"), sys.lock_directory_exclusively)
	local desktop_applications = require("pdog.startup.desktop_applications").create_desktop_applications(sys.files, sys.getenv, sys.read_image)
	local sound_connection_view_options = require("pdog.startup.sound_connections").create_viewer_options(desktop_applications.desktop_icon_files, sys.read_image, sys.list_desktop_windows)
	local open_database = sys.open_database
	local create_database_copy_with_edits = open_database and database_file_copier and require("pdog.startup.database_copy_with_edits")(tools_, open_database, database_file_copier, sys.files) or nil
	local ways = require("pdog.startup.viewers")(disk_addresses, { settings_viewers = require("pdog.viewers.settings").create_settings_viewers({ settings_subjects_of_windows = settings_subjects_of_windows, settings_editor = look.settings_editor, are_dark_colors_shown = look.is_dark }), screenshot_draft_storage = screenshot_draft_storage, create_database_copy_with_edits = create_database_copy_with_edits, pixel_row_blender = sys.pixel_row_blender, things = things, where_is = where_is, file_property_readers = file_property_readers, media_playback = media_playback, sound_connection_view_options = sound_connection_view_options, read_application_icon = desktop_applications.read_application_icon, shown_extensions = extensions.extensions_here, properties = set_properties, character_names = character_names, saving = saving, settings = settings, person = person, coloring = coloring, schemas = schemas.data, loading = schemas.loading, families = fonts.families, model_way = models.way, unreadable = backgrounds.check, home = home, path_of = disk_addresses.path_from_address, folder = function(path) return disk.get_folder(path) end,
		open = function(at, title) app().open(at, title) end, at_of_path = function(path) return disk_addresses.entry_address_from_path(reach, path) end,
		index_of = find_index_of_path, wave_color = function() return look.get_theme(nil, nil).colors.secondary_text_color end, log = log,
		run_way = require("pdog.startup.script_runner")(sys.create_terminal_process_starter, sys.installed_programs, sys.list_environment, sys.files, tools_, disk_addresses.path_from_address),
		text_help = require("pdog.startup.text_assistance")(
			require("pdog.startup.text_checkers")({ settings = settings, languages = sys.syntax_languages, path_of = disk_addresses.path_from_address }, sys.files, tools_, sys.getenv, sys.installed_programs, sys.create_command_runner),
			require("pdog.startup.code_help")(settings, sys.syntax_languages, disk_addresses.path_from_address, function(path) return disk.get_folder(path) end, sys.files, tools_, sys.now_unix_seconds, sys.installed_programs, sys.create_command_runner, sys.cpu_architecture, sys.home_folder_path, sys.get_max_watched_folders),
			require("pdog.startup.emoji_shortcodes")(sys.files, sys.memory, root), tools_),
		repositories = require("pdog.startup.repositories")({ path_of = disk_addresses.path_from_address, log = log }, sys.files, tools_, sys.getenv, sys.installed_programs, sys.create_command_runner),
		above = function(at)
			local place = (disk_addresses.path_from_address(at) or "/"):match("^(.*)/[^/]+$")
			return place and disk_addresses.folder_address_from_path(reach, place == "" and "/" or place)
		end, picture_of = function(list, w, h) 
			local surface = picture_of(list, w, h, 1)
			local image = { pixels = surface.pixels, width = surface.width, height = surface.height } --: is(image, pixel_images.PixelImage)
			return image
		end },
		sys.files, tools_, sys.now_unix_seconds, sys.random_bytes, sys.memory, sys.read_image, sys.open_image_source, sys.open_video, sys.play_video, sys.sound_output_device, sys.gpu_selector, sys.image_encoder, sys.glyphs, sys.font_reader, sys.fonts, sys.user_font_folder_path, sys.syntax_languages, sys.pdf_support, sys.open_database, sys.network, sys.collect_garbage_for_ms)

	-- What is searched, and what is shared -----------------------------------------------------------------

	local function index_of(path)
		--: is(path, String)
		return assert(indexes_early, "nothing is indexed yet").folders.place(path)
	end
	local function has_index(path) return index_of(path) ~= nil end
	local notebooks = require("pdog.startup.notebooks")(sys.files, settings, has_index)
	local indexes = indexes_of({ log = log, state = state, settings = settings, properties = ways.metadata.property_reader, notebook_folders = notebooks.folders },
		sys.files, tools_, sys.now_unix_seconds, sys.find_app_folder_path, sys.create_disk_folders, sys.open_index, sys.get_storage_properties, sys.find_free_disk_bytes, sys.get_max_watched_folders, sys.find_power_supply, sys.set_frequent_garbage_collection)
	indexes_early = indexes
	local sources = require("pdog.startup.search_sources")(tools_, sys.now_unix_seconds, sys.random_bytes, zone)
	local shares = require("pdog.startup.sharing")({ character_names = character_names, log = log, state = state, source = source, home = home, saving = saving, settings = settings, settings_for_everything = settings_for_everything, list_settings_documents_of_computer = settings_document_store.list_settings_documents, device_settings = device_settings, look = look, reach = reach, types = types, disk = disk, trash = trash, models = models, ways = ways, coloring = coloring, schemas = schemas, sources = sources,
		notebook_folders = notebooks.folders, index_of = index_of, container_formats = archive_formats,
		-- In the usual state folder even if `state=` names another one, because browsers don't know that one.
		browser_origin_ports = require("pdog.browser_origin_ports").create_browser_origin_ports(sys.files, place_for("state").path .. "/browser_origin_ports", log) },
		sys.files, sys.memory, tools_, sys.now_unix_seconds, sys.random_bytes, sys.create_app_folder, sys.open_image_source, sys.open_video, sys.font_reader, sys.start_page_builder, sys.web_server, sys.list_local_ip_addresses, sys.collect_garbage_for_ms)
	local sharing = shares.sharing
	local people = {} --: is(people, Map(String, shipped.Person))
	for id, one in pairs(shipped.people) do people[id] = one end
	local tools, lens_names = require("pdog.startup.lenses")(sys.get_desktop_window_service, tools_, windows, person, settings, log)
	for id, one in pairs(lens_names) do people[id] = one end
	-- What a text can do by keys. The text runs these itself (ui.text_field_renderer); here they get their labels, and show their keys.
	local keys, commands = {}, require("ui.text_commands")
	for _, one in ipairs(shipped.bindings) do keys[#keys + 1] = one end
	for _, one in ipairs(commands.key_bindings) do keys[#keys + 1] = one end
	for _, one in ipairs(commands.commands) do if one.label then people[one.id] = { label = one.label, is_here = true } end end

	local copies = copying.new({ mark = "application/x-pdog-copy-" .. sys.random_bytes(8):gsub(".", function(c) return ("%02x"):format(c:byte() or 0) end), others = clipboard.others, switch = clipboard.switch, history = history, reach = reach, path_of = disk_addresses.path_from_address, shown = sys.files.native_path_from_path, read_file = sys.files.read_file, file_with = given.address_with, open_list = function(list) return app().open_list(list) end, open = function(at, name) app().open(at, name) end, confirm = function(asked) app().confirm(asked) end, settings = open_settings,
		say = function(text) app().say(text) end, front = function() return app().front() end, place_of = function(path) return sys.get_storage_properties(path, state) end, clear_clipboard = function() windows:clear_clipboard() end, small = function(at) return app().small(at) end,
		time_text = function(time)
			local day, hour, minute = days.date_and_time_from_clock(zones.clock_from_unix_seconds(zone, time))
			local today = days.date_and_time_from_clock(zones.clock_from_unix_seconds(zone, sys.now_unix_seconds()))
			local text = ("%d:%02d"):format(hour, minute)
			if day.year == today.year and day.month == today.month and day.day == today.day then return text end
			local MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" }
			return (MONTHS[day.month] or "") .. " " .. day.day .. (day.year ~= today.year and ", " .. day.year or "") .. ", " .. text
		end, now_ms = sys.now_ms, wake = sys.schedule, now_unix_seconds = sys.now_unix_seconds })
	copies_early = copies
	local shelf
	do
	-- Where files are put for a short time: other programs, or a restart, can remove them.
	local TEMPORARY = { "/tmp/", "/var/tmp/", (sys.getenv("TMPDIR") or "/tmp"):gsub("/*$", "/") .. "" }
	shelf = require("pdog.shelf").new(disk_addresses, { keep = function(paths)
		local keys = {} --: is(keys, List(String))
		-- What isn't there is either found again by the key that it has, or was never kept.
		for _, path in ipairs(paths) do if sys.files.find_file_type(path) then keys[#keys + 1] = kept.on_disk.key_for(path) end end
		kept.on_disk.hold(keys)
	end, history = history, folder = shelf_folder, reach = reach, things = things, place_of = function(path) return sys.get_storage_properties(path, state) end, kind = sys.files.find_file_type, size = function(path)
		local there = sys.files.status(path)
		return there and there.size or 0
	end, read_file = sys.files.read_file, lasts = function(path)
		if given.holds(path) then return "removed" end
		for _, one in ipairs(TEMPORARY) do if path:sub(1, #one) == one then return "unsure" end end
		-- What a sandboxed program gives through the document portal is there as long as that allows it.
		return path:find("^/run/user/%d+/doc/") and "unsure" or "stays"
	end, is_in_trash = trash.is_in_trash, copies = copies.known, offered_of = copies.offered_of, file_with = given.address_with, offer = function(things, verb) return require("pdog.item_transfer").offer(things, verb, disk_addresses.path_from_address, sys.files.native_path_from_path, sys.files.read_file) end,
		say = function(text) app().say(text) end, later = function(fn) sys.schedule(fn, sys.now_ms() + 1000) end })
	end
	tools[#tools + 1] = { id = "shelf", run = function() app().show_shelf(nil) end }
	tools[#tools + 1] = { id = "hide_all_windows", run = function() app().toggle_windows() end }
	local sound_connections = require("pdog.startup.sound_connections").places({ saving = saving, state = state, log = log, open = function(at, title) app().open(at, title) end }, tools_, sys.sound_graph, sound_connection_view_options)
	local servers, remote, saved_servers = shipped.sources.servers, remote_places.remote, remote_places.saved
	local remote_search = remote and saved_servers and servers and require("pdog.remote_source")({ id = "servers", label = servers.label, scope = servers.scope, saved = saved_servers, open = function(address, name)
		-- Only what the person asks for here logs in.
		remote.allow_login_to_address(address)
		app().open(disk_addresses.place_at(reach, address), name)
	end }) or nil
	local words = require("pdog.display_text").new({ zone = zone, now_unix_seconds = sys.now_unix_seconds })
	local list_service_sources = require("pdog.startup.init_system_service_sources")(disk.get_folder, sys.files, tools_, sys.now_unix_seconds, sys.getenv, sys.installed_programs, sys.create_command_runner, sys.connect_dbus)
	local listings = require("pdog.startup.lists")({ list_service_sources = list_service_sources, sounds = sound_connections.listed, extension_list = #extensions.extensions_here.found_programs > 0 and extensions.extensions_here.known_extensions or nil, software = require("pdog.startup.installed_software")(sys.start_computer_worker_process, sys.getenv, tools_, home), trash = trash, folder = disk.get_folder, interval_ms = function() return settings.now().live_list_interval_seconds.value * 1000 end, open = function(at, title) app().open(at, title) end, reach = reach, written = function(name, value) return words.of(name, value) end,
		say = say, notify = function(text, clicked) app().notify(text, clicked) end, notifies_drives = function() return settings.now().notify_connected_drives.value end },
		tools_, sys.now_unix_seconds, sys.create_process_listing, desktop_applications.find_process_application, sys.open_disks)
	for at, write in pairs(listings.begins) do reached.root_writers[at] = write end
	-- After the windows are there: it connects to the system's bus.
	if listings.watch_drives then sys.schedule(listings.watch_drives, sys.now_ms() + 3000) end
	for at, write in pairs(sound_connections.begins) do reached.root_writers[at] = write end
	-- Among the lists' actions, which also work without a window.
	for _, one in ipairs(sound_connections.tools) do listings.tools[#listings.tools + 1] = one end
	-- In every window's search too, as the shelf is.
	for _, one in ipairs(listings.tools) do tools[#tools + 1] = { id = one.id, run = function() one.run() end } end
	for _, one in ipairs(copies.tools) do tools[#tools + 1] = { id = one.id, run = function(inside) one.run(inside) end } end
	if remote_search then
		local function connect() app().open_list(remote_search.listed) end
		listings.tools[#listings.tools + 1] = { id = "connect_to_server", run = connect }
		tools[#tools + 1] = { id = "connect_to_server", run = connect }
	end
	local show_font = require("pdog.font_inspector")({ confirm = function(asked) app().confirm(asked) end, say = function(text) app().say(text) end, name_of = sys.fonts.get_display_name, shown = sys.files.native_path_from_path })
	tools[#tools + 1] = { id = show_font.id, run = function(inside, at) show_font.run(inside, at) end }
	local pick = require("pdog.eyedropper").new({ windows = windows, person = person, stands = sys.get_desktop_window_service, take_screens = sys.capture_all_screens, pick_elsewhere = sys.pick_color, picture_of = picture_of, style = ways.letters,
		colors = function() return look.get_theme(nil, nil).panel end, write = function(color) return notations.by_id(settings.now().color_notation.value).write(color) end,
		now_ms = sys.now_ms, wake = sys.schedule, log = log, say = function(text) app().say(text) end })
	-- inside: the window that it was called from, or nil
	local function copy_color(inside)
		pick(function(color, at)
			local own = at or inside
			if not color then return end
			local text = notations.by_id(settings.now().color_notation.value).write(color)
			if own then own.copy_text("clipboard", text) end
			app().say((own and "Copied " or "") .. text)
		end)
	end
	tools[#tools + 1] = { id = "pick_color", run = copy_color }
	tools[#tools + 1] = { id = "waiting", run = function() app().show_waiting() end }
	if sys.create_screen_capturer then tools[#tools + 1] = { id = "capture_screen", run = function() app().capture_screen() end } end
	copies.restore(function(fn) windows:run_at_next_use(fn) end)
	clipboard.watch(copies)

	local endings = shipped.supported_file_extensions
	for _, one in ipairs(sys.syntax_languages) do if #one.file_extensions > 0 then endings = endings .. " " .. table.concat(one.file_extensions, " ") end end

	local open_address, applications, bus_of = sys.open_url_with_default_app, sys.create_application_list, sys.connect_dbus
	local open_with_system = sys.find_file_association and sys.find_file_association(endings)
	local open_with = nil --: is(open_with, Optional(thing_windows.OpenWith))
	if open_with_system then open_with = { is_on = open_with_system.is_registered, set = open_with_system.set_registered } end
	local switched = {} --: is(switched, List(switches.ActionSwitch))
	local entry = outside.is_linux and require("pdog.startup.desktop_entry")(sys.files, sys.getenv, home, source, tools_, log, function() app().follow_keys() end) or nil
	if entry then switched[1] = entry end
	local desktop_tray = sys.create_desktop_tray
	if desktop_tray then
		-- Nobody waits for what the menu starts: what went wrong is said beside a window.
		local nobody = { input = function() return nil end, who = function() return nil end, known = function() end, gone = function() end, finish = function(_, why) if why ~= "" then app().say(why) end end } --: is(nobody, asking.Asker)
		local tray = starting_tray(desktop_tray(), settings, "Pandora's Glass", function() return sys.files.read_file(root .. "/data/built_from_source/tray.ico") end, log, function()
			local out = {} --: is(out, List(trays.TrayItem))
			for i, group in ipairs(shipped.tray) do
				for place, one in ipairs(app().offered_without_window(group)) do
					if one.offered_id ~= "hide_all_windows" or sys.set_windows_hidden then out[#out + 1] = { item_id = one.offered_id, item_label = one.offered_label, begins_group = i > 1 and place == 1 } end
				end
			end
			return out
		end, function(token) app().asked({}, token) end, function(id, token)
			if id == "find" then return app().asked({}, token) end
			app().act(id, "", token, nobody, function() end)
		end)
		tray_early, switched[#switched + 1] = tray, tray.icon_switch
	end
	local hiding = require("pdog.hiding").new({ set_hidden = sys.set_windows_hidden, stage = ways.stage, sound = function() return settings.now().sound.while_windows_hidden.value end })
	local versions = versions_of.new({ source = source, root = root, id_path = state .. "/newest", files = sys.files, execute = function(line) outside.execute(line) end, wake = sys.schedule, now_ms = sys.now_ms, own_state = own_state })
	local find_item_containing_folder = require("pdog.find_item_containing_folder")(require("pdog.item_locations")(disk_addresses, function(path) return (sys.files.realpath(path)) end, function(address_text)
		local remote_folders = remote_places.remote
		return remote_folders and remote_folders.find_address_without_links(address_text)
	end), require("pdog.large_selection").find_large_selection)
	local thumbnail_disk_cache = require("pdog.startup.thumbnails")(sys.open_preview_cache, sys.memory, settings, log, disk_addresses.path_from_address, ways.list)
	local made_program = require("pdog.program").new({ folder_json_codec = require("folders.folder_codec").Folder(codec.DATA_ONLY_ENDPOINT), folder_entry_destination_json_codec = require("folders.folder_codec").EntryDestination(codec.DATA_ONLY_ENDPOINT),
		new_file_json_codec = require("folders.folder_codec").NewFile(codec.DATA_ONLY_ENDPOINT), new_file_metadata_json_codec = require("folders.folder_codec").NewFileMetadata(codec.DATA_ONLY_ENDPOINT), new_link_json_codec = require("folders.folder_codec").NewLink(codec.DATA_ONLY_ENDPOINT),
		text_property_json_codec = require("search.property_codec").TextProperty(codec.DATA_ONLY_ENDPOINT) }, disk_addresses, file_codec.ExpectedContentSize(codec.DATA_ONLY_ENDPOINT), file_codec.Range(codec.DATA_ONLY_ENDPOINT), { loses_changes = loses, history = listings.history, versions = versions, stands = sys.get_desktop_window_service, hiding = { set = function(is_hidden, done)
		hiding.set(is_hidden, function(ok, why)
			done(ok, why)
			if tray_early then tray_early.menu_changed() end
		end)
	end }, action_switches = switched, origin_of = origins.new(sys.files), open_link = open_address and function(address, told) open_address(address, function(why) if why then told(why) end end) end, is_gone = things.is_gone, keeping = kept.keeping,
		download = sys.network and require("pdog.downloads")({ create_tcp_connector = sys.network.create_tcp_connector, create_tls_connector = sys.network.create_tls_connector, dependencies = sys.network.dependencies, max_content_bytes = 256 * 1024 * 1024 --[[ they're held in memory until they're complete ]] }), target_of = target_of, palette = shipped.palette, pick_color = function(got) pick(function(color) if color then got(color) end end) end, lists = listings.tools, copy_color = function() copy_color(nil) end, copies = copies, places = (function(all)
			places_known = all
			return saved_searches and saved_searches.named(all) or all
		end)(listings.named({ [copying.PLACE] = { name = "Clipboard history", empty = nil }, [require("pdog.shelf").PLACE] = { name = require("pdog.shelf").TITLE, empty = "Drag files, images or text here" }, [require("pdog.trash_actions").PLACE] = { name = require("pdog.trash_actions").TITLE, empty = shipped.list_empty.trash } })), shelf = shelf, properties = set_properties, started_extensions = extensions, conditions = function(scopes) return set_properties and set_properties.suggest(true, scopes) or require("pdog.condition_input").plain(scopes) end, searches = saved_searches or nil, open_with = open_with, reach = reach, types = types, ways = ways.list, windows = windows, person = person, person_of = person_of, journal = journal, hold_ending = sys.set_termination_deferred, now_unix_seconds = sys.now_unix_seconds, follow = follow, now_ms = sys.now_ms, wake = sys.schedule, log = log,
		present = function(bound)
			return require("pdog.desktop_presentation")({ formatted_text_view_constructor = function(placement) return require("pdog.startup.formatted_text_views").create_formatted_text_view(placement, function() return nil end) end, create_markdown_elements = function(markdown, options) return require("pdog.startup.markdown_elements").create_markdown_elements(markdown, options) end, create_row_control_area = require("pdog.startup.row_control_areas").create_revocable_row_control_area, create_action_button_control = require("pdog.startup.row_control_areas").create_revocable_action_button_control, create_height_limited_scrolling_element = require("ui.single_element_view").create_height_limited_scrolling_element, create_window_path_popup = function(popup_options) return require("pdog.desktop_window_path_popup").create_window_path_popup(popup_options) end, states = require("pdog.window_states").new({ stands = sys.get_desktop_window_service, wake = sys.schedule, now_ms = sys.now_ms }), windows = windows, person = person, bindings = bound, hands = shipped.control_tooltips, beside = shipped.side_controls, tools = tools, blurs = look.blurs, now_ms = sys.now_ms, log = log, picture_of = picture_of, tabs_above = function() return settings.now().tabs.strip_position.value == "above_controls" end })
		end,
		indexes = { folders = indexes.folders, open = function(bound, pending)
			return require("pdog.indexed_window").open({ folders = indexes.folders, shown = sys.files.native_path_from_path, bytes = require("pdog.display_text").bytes, open_settings = open_settings, seen = function() return look.get_theme(nil, nil) end, bindings = bound, windows = windows, person = person, log = log }, pending)
		end },
		share = function(path, bound)
			return require("pdog.sharing_window").open({ sharing = sharing, shown = sys.files.native_path_from_path, is_folder = function(which) return sys.files.find_file_type(which) == "dir" end, has_home = function(which) return which == "/" or (home .. "/"):sub(1, #which + 1) == which .. "/" end, open_settings = open_settings, memory = sys.memory, seen = function() return look.get_theme(nil, nil) end, bindings = bound, windows = windows, person = person, log = log }, path)
		end,
		find_item_containing_folder = find_item_containing_folder, create_random_name = function() return require("web.hash").hex_from_bytes(sys.random_bytes(8)) end, dragged_items = require("pdog.startup.dragged_items")(disk_addresses, reach, find_item_containing_folder, shelf.real_at),
		list = lists.list, measure = require("pdog.startup.disk_usage")(disk_addresses, disk), mount_image = listings.mount_image, move_all = disk.move_entries, smalls = require("pdog.thumbnails")(file_codec.Range(codec.DATA_ONLY_ENDPOINT), { schedule_thumbnail_release = function(release_thumbnails, delay_ms) sys.schedule(release_thumbnails, sys.now_ms() + delay_ms) end, on_thumbnails_released = function() sys.garbage_collection_scheduler.request_memory_release(false) end, disk_cache = thumbnail_disk_cache, glance = lists.glance, resource_client = reach, types = types, viewers = ways.list, get_max_size_px = function() return SMALL end, most_bytes = MOST_FOR_SMALL, target_of = target_of, follow_look = function(hear) return look.follow(hear) end, get_preview_settings_key = require("pdog.startup.preview_settings_keys").create_preview_settings_key_getter(look.get_theme, disk_addresses.path_from_address, models.way ~= nil) }),
		notebooks = notebooks,
		anywhere = require("pdog.startup.global_shortcuts")(sys.connect_global_shortcuts, sys.files, source, sys.getenv("HYPRLAND_INSTANCE_SIGNATURE") ~= nil, function() return entry ~= nil and not entry.is_turned_on() end),
		sources = (function()
			local out = sources.readings()
			do
				local look = looking.new({ tools = tools_, reach = reach, types = types, roots = function()
					local roots = {} --: is(roots, List(looking.Root))
					for i, one in ipairs(notebooks.folders()) do roots[i] = { at = disk_addresses.entry_address_from_path(reach, one.path), name = one.name, folder = disk.get_folder(one.path), path = one.path } end
					return roots
				end, read_properties = nil, folder_at = function(path) return disk.get_folder(path) end, index = index_of, names = indexes.names, titled = true, kind_of = kind_of })
				local function read(folder, paths, told) return require("notes.note_folder").read(tools_, disk.get_folder(folder.path), paths, told) end
				--: is(read, notes_source.Read)
				local function open(at, title) app().open(at, title) end
				for _, one in ipairs(sources.notes({ folders = notebooks.folders, look = look, has_texts = function(path) return has_index(path) end, path_of = disk_addresses.path_from_address, read = read, open = open })) do out[#out + 1] = one end
			end
			for _, one in ipairs(listings.sources) do out[#out + 1] = one end
			if saved_searches and shipped.sources.searches then out[#out + 1] = saved_searches.source("searches", shipped.sources.searches.label, shipped.sources.searches.scope, function(at, title) app().open(at, title) end) end
			if set_properties and shipped.sources.properties then out[#out + 1] = set_properties.source("properties", shipped.sources.properties.label, shipped.sources.properties.scope, function(at, title) app().open(at, title) end) end
			if remote_search then out[#out + 1] = remote_search.source end
			-- Other programs, last: for what this one has no way of its own for. Nothing of it is read or loaded before somebody types a text.
			local apps = shipped.sources.applications
			if apps and applications then
				out[#out + 1] = require("pdog.application_source")({ id = "applications", label = apps.label, scope = apps.scope, tools = tools_, say = function(text) app().say(text) end, load = function() return applications(disk.get_folder) end })
			end
			return out
		end)(),
		create_undoable_actions_for_drafts = require("pdog.undoable_actions_for_drafts").create_undoable_actions_for_drafts, create_shown_file_replacer = require("pdog.replacing_shown_files").create_shown_file_replacer,
		create_draft_files = require("pdog.draft_files").create_draft_files, screenshot_draft_file_extension = require("pdog.draft_files").SCREENSHOT_DRAFT_FILE_EXTENSION, create_draft_access = require("pdog.draft_access_for_actions").create_draft_access,
		window_replacements = require("pdog.window_replacements").create_window_replacements(),
		drafts_set_aside = require("pdog.drafts_set_aside").create_drafts_set_aside(sys.files, state .. "/drafts_set_aside", sys.random_bytes),
		wait_until_screenshot_draft_is_stored = screenshot_draft_storage.wait_until_screenshot_draft_is_stored, create_png_of_screenshot_draft = screenshot_draft_storage.create_png_of_screenshot_draft,
		-- Things that have no place yet, such as a picture of the screen: with the state, as they're unsaved changes of nothing (docs/capture.md).
		drop_draft = function(path) sys.files.remove_file_or_link(path) end,
		create_unsaved_changes_in_copies = require("pdog.unsaved_changes_in_copies").create_unsaved_changes_in_copies, unsaved_file_contents_constructor = require("pdog.unsaved_file_contents").create_unsaved_file_contents,
		unsaved_changes_offers_constructor = require("pdog.offers_with_unsaved_changes").create_unsaved_changes_in_offers, unsaved_changes_writing_constructor = require("pdog.copying_with_unsaved_changes").create_files_writing_unsaved_changes,
		copy_execute_permission = function(original_file_path, new_file_path) return require("files.execute_permission").copy_execute_permission(sys.files, original_file_path, new_file_path) end,
		remove_file_or_link_of_computer = function(path)
			local is_removed, why = sys.files.remove_file_or_link(path)
			return not is_removed and (why or "it can't be removed") or nil
		end,
		identifier_of_running_program = sys.random_bytes(8):gsub(".", function(character) return ("%02x"):format(character:byte() or 0) end),
		drafts = function() return made(state .. "/drafts") end, drafts_path = state .. "/drafts",

		capture_screen = require("pdog.startup.capture")(sys.create_screen_capturer, sys.memory, screenshot_draft_storage), blank_picture = require("pdog.startup.question_dependencies")(sys.files, sys.memory, asked_in).blank_picture,
		write_file = function(path, bytes)
			local ok, why = sys.files.replace_file(path, bytes)
			return not ok and (why or "it can't be written") or nil
		end,
		create_external_question_source = function(question_access)
			return app_external_question_source.create_app_external_question_source({ external_question_access = question_access, create_condition_variable = coroutine_condition_variable.create_condition_variable })
		end,
		create_control_rows_of_file_type = require("pdog.startup.window_control_rows")(settings, look.settings_editor, shipped.main_row_control_ids_by_view_id, shipped.default_suggested_action_ids_by_view_id,
			function(action_id) return people[action_id] and people[action_id].label or action_id end, function(layer_description) app().show_changed_layer(layer_description) end),
		shipped = {
			anywhere = shipped.default_global_shortcuts,
			sources = shipped.sources,
			people = people,
			bindings = keys,
			drops = shipped.drop_action_by_modifiers,
			slots = shipped.slots,
			most_buttons = shipped.most_buttons,
			changes = shipped.changes,
			offers = shipped.offers,
			groups = shipped.groups,
			layout = assert(around.layouts_by_name[shipped.window_layout_name]),
			blank = ways.blank,
		},
		remote = remote_places.places,
		update_paths_in_settings_of_browsers = device_settings.update_moved_addresses_of_devices, settings_subjects_of_windows = settings_subjects_of_windows, look = look, licenses = source .. "/licenses", settings = settings, settings_file = settings_file, applied = function(path) return (path == settings_path or path == sys.files.realpath(settings_path)) and settings.applied or nil end,
		file_system_of = function(path)
			local there = sys.files.status(path)
			return there and there.device_id
		end,
		trash = trash, make_folders = function(path)
			-- From the first folder that is missing on: those above it are there.
			local missing = {} --: is(missing, List(String))
			while path ~= "/" and path ~= "" and not sys.files.find_file_type(path) do
				missing[#missing + 1] = path
				path = path:match("^(.+)/[^/]+$") or "/"
			end
			for i = #missing, 1, -1 do
				local ok, why = sys.files.create_directory(assert(missing[i]))
				if not ok then return why or "the folder can't be created" end
			end
			return nil
		end, shown = sys.files.native_path_from_path, file_with = given.file_with, own = own, home = home, clock = clock_now, written = function(name, value) return words.of(name, value) end, date_text = date_text, parse_typed_save_path = require("pdog.typed_save_path_parsing").parse_typed_save_path, create_read_only_item_access = require("pdog.read_only_item_access").create_read_only_item_access, create_save_destination_lookup = require("pdog.save_destination_lookup").create_save_destination_lookup, create_existing_file_replacement_decision = require("pdog.existing_file_replacement_decision").create_existing_file_replacement_decision, create_status_line_prompt_host = require("pdog.status_line_text_prompt").create_status_line_prompt_host, create_status_line_prompt_view = require("pdog.status_line_text_prompt").create_status_line_prompt_view, create_new_item_saving = require("pdog.new_item_saving").create_new_item_saving, kind = sys.files.find_file_type, read_file = sys.files.read_file, is_file = function(path) return sys.files.find_file_type(path) == "file" end,
		open_place = function(address, told) return remote_places.place(address, told) end,
		open_inside = opener.open_inside, packing = require("pdog.startup.archive_writers")(tools_, sys.now_unix_seconds, sys.memory, sys.libarchive), given_place = given.place, room = sys.find_free_disk_bytes,
		folder = disk.get_folder, entry_transfers = disk, find = function(roots) return looking.new({ tools = tools_, reach = reach, types = types, roots = roots, read_properties = ways.metadata.property_reader, folder_at = function(path) return disk.get_folder(path) end, index = index_of, names = indexes.names, kind_of = kind_of }) end })

	program = made_program
	-- What of the notifications exists once. pdog.startup.notifications constructs everything else for each user.
	local delay_timer = event_loop_delay_timer.create_event_loop_delay_timer({ program_event_loop = tools_ })
	local http_client = sys.network and network_http_client.create_network_http_client({ computer_network = sys.network, create_condition_variable = coroutine_condition_variable.create_condition_variable }) or nil
	local notifications = starting_notifications.start_notifications({
		notifying_app_name = APP_NAME, delay_timer = delay_timer, external_question_source = made_program.external_question_source, phone_http_client = http_client,
		sent_ntfy_message_id_prefix = "pdog-" .. sys.random_bytes(8):gsub(".", function(character) return ("%02x"):format(character:byte() or 0) end) .. "-",
		notification_window_display = notification_window_display.create_notification_window_display({
			create_notification_window = function(description)
				return pinned_notification_window.create_pinned_notification_window({ app_windows = windows, notification_user_preferences = person, notification_key_bindings = made_program.key_binding_index,
					get_notification_theme = function() return look.get_theme(nil, nil) end, log_notification_window_error = log }, description)
			end,
			delay_timer = delay_timer, log_notification_display_error = log, create_condition_variable = coroutine_condition_variable.create_condition_variable,
		}),
		desktop_notification_display = bus_of and desktop_notification_display.create_desktop_notification_display({ desktop_notification_service = bus_of("session").service(dbus_desktop_notification_server.BUS_NAME),
			notification_service_timeout_ms = NOTIFICATION_SERVICE_TIMEOUT_MS, create_condition_variable = coroutine_condition_variable.create_condition_variable }) or nil,
		other_programs_notification_server = bus_of and dbus_desktop_notification_server.create_dbus_desktop_notification_server({ connect_to_desktop_bus = function() return bus_of("session") end, notification_server_name = APP_NAME,
			create_condition_variable = coroutine_condition_variable.create_condition_variable }) or nil,
	})
	-- Returns the topic in the settings, or nil if there is none, and why it can't be used, for people.
	local function find_phone_topic(notification_settings)
		--: is(notification_settings, declared_settings.Notifications)
		--: returns(Optional(starting_notifications.PhoneNotificationTopic), Optional(String))
		local url, topic_name, token_path = notification_settings.phone_server.value, notification_settings.phone_topic.value, notification_settings.phone_access_token_file.value
		if url == "" and topic_name == "" then return nil, nil end
		if topic_name == "" then return nil, "Notifications on the phone need phone_topic" end
		local url_problem = http_client and http_client.find_url_problem(url) or not http_client and "there is no network" or ""
		if url_problem ~= "" then return nil, "Can't use phone_server: " .. url_problem end
		local token, token_error = nil, nil --: is(token, Optional(String)); is(token_error, Optional(String))
		if token_path ~= "" then
			token, token_error = sys.files.read_file(token_path)
			if not token then return nil, "Can't read phone_access_token_file: " .. (token_error or token_path) end
		end
		return { phone_server_url = url, phone_topic_name = topic_name, phone_access_token = token and token:match("^%s*(.-)%s*$") or nil }, nil
	end
	settings.follow(function(now)
		local notification_settings, sources_on_phone = now.notifications, {} --: is(sources_on_phone, Set(String))
		for _, source_name in ipairs(notification_settings.phone_sources.value) do sources_on_phone[source_name] = true end
		local phone_topic, phone_problem = find_phone_topic(notification_settings)
		notifications.apply_notifications_setup({ phone_notification_topic = phone_topic, sends_questions_to_phone = sources_on_phone.questions or false,
			sends_other_programs_to_phone = sources_on_phone.other_programs or false, shows_notifications_from_phone = notification_settings.show_from_phone.value,
			shows_notifications_from_other_programs = notification_settings.show_from_other_programs.value })
		return { phone_problem }
	end)
	local page = nil --: is(page, Optional(servers_of.HostedSite))
	if on_web then
		local path = assert(sys.files.path_from_native_path(on_web), "no folder can be called that")
		assert(sys.files.find_file_type(path), path .. " doesn't exist")
		shares.prepare(function(why)
			if not why then page, why = shares.serve({ is_on = true, listen = { require("pdog.sharing").HERE }, port = 0, addresses = {}, changes_without_encryption = false, keeps_versions = true }, {}, {}, function() end) end
			if not page then return log(tostring(why)) end
			outside.write(page:create_invitation_link(require("pdog.sharing").serialize_share_grant(path, start.can_change, false)) .. "\n")
		end)
	end

	-- A mistake in one place isn't to close all windows: what is shown goes on from where it was. Only one that comes again and again ends the program, as it can't go on (so many in so many ms).
	local MOST_FAULTS, WITHIN_MS = 5, 2000
	local faults, is_started = {}, false --: is(faults, List(Number))
	local trouble = nil --: is(trouble, Optional(String))
	repeat
		trouble = outside.guarded(function()
			if not is_started then
				is_started = true
				-- Before the start, so that the search window isn't opened beside it.
				-- An action that was asked for with the start is done before the windows of the last run come back: a picture of the screen is of what was there.
				hear_asked(true, function() made_program.start() end)
				if tray_early then tray_early.begin_showing() end
				local said = early
				if said then sys.schedule(function() made_program.say(said) end, sys.now_ms() + 1000) end
				if #taken_over > 0 then sys.schedule(function() made_program.say(table.concat(taken_over, "\n")) end, sys.now_ms() + 1000) end
			end
			-- A thing is looked at before it has a window, and while there is none, nobody else waits for what comes.
			repeat
				windows:run()
				if made_program.is_opening() then sys.wait_for_events(100)
				-- Others can go on looking at what is shared.
				-- Nor does it end without a window if the person wants it to stay, to be called up again.
				-- Nor while something that was copied in a window is still on the clipboard: it would be gone with the program (docs/capture.md).
				elseif (sharing.handing() or sharing.is_preparing() or made_program.stays() or (sys.is_serving_clipboard ~= nil and sys.is_serving_clipboard())) and not made_program.is_ending() and not windows:has_open_windows() then sys.wait_for_events(sys.garbage_collection_scheduler.collect_garbage_before_waiting(-1)) end
			until not windows:has_open_windows() and not made_program.is_opening() and (made_program.is_ending() or not (sharing.handing() or sharing.is_preparing() or made_program.stays() or (sys.is_serving_clipboard ~= nil and sys.is_serving_clipboard())))
		end)
		local is_over = not trouble or trouble:sub(1, #INTERRUPTED) == INTERRUPTED
		if trouble and not is_over then
			faults[#faults + 1] = sys.now_ms()
			local last, first = faults[#faults], faults[#faults - MOST_FAULTS + 1]
			is_over = last and first and last - first < WITHIN_MS or false
			if not is_over then log(trouble) end
		end
	until is_over
	is_finishing = true
	made_program.finish()
	kept.on_disk.settle()
	local are_notifications_closed, closing_deadline_ms = false, sys.now_ms() + NOTIFICATIONS_CLOSING_TIMEOUT_MS
	-- An error here mustn't keep what follows from being saved.
	local closing_error = outside.guarded(function()
		coroutine_tasks.start_task(function()
			notifications.close_notifications()
			are_notifications_closed = true
		end)
		while not are_notifications_closed and sys.now_ms() < closing_deadline_ms do sys.wait_for_events(closing_deadline_ms - sys.now_ms()) end
	end)
	if closing_error then log(closing_error) end
	device_settings.save_settings_of_devices()
	saving.finish()
	-- What failed until now is part of the session: a setting that couldn't be saved, for example.
	made_program.finish()
	media_playback.delete_cover_art_directory()
	clipboard.close()
	sharing.stop()
	indexes.close()
	-- Nobody can use this page again.
	if page then device_settings.remove_settings_of_devices(page.device_registry:list_device_ids()) end
	if page then page:stop() end
	-- What was changed while the files were being written.
	device_settings.save_settings_of_devices()
	remote_places.close()
	disk.close()
	saving.finish()
	-- What was typed may only be in memory now. All of it is written once more, into a folder in memory if the state folder can't be written
	-- to. The databases in it are closed by now, so they can be copied.
	if has_state_file_write_failed then
		local session_rewrite_error = outside.guarded(function()
			local currently_chosen_state_folder = place_named(state_place.preferred_path)
			if currently_chosen_state_folder.is_fallback_folder and not state_place.is_fallback_folder then
				currently_chosen_state_folder.initialize_fallback_folder()
				require("pdog.startup.fallback_folder_merge").begun(sys.files, currently_chosen_state_folder.path)
				state = currently_chosen_state_folder.path
				log("The state is kept in memory: " .. (currently_chosen_state_folder.fallback_reason or ""))
			end
			made_program.rewrite_all_typed_texts()
			-- The session names a new file of a text only once it is written.
			saving.finish()
			made_program.finish()
			-- After the session, which can give more things a key.
			saving.replace(state .. "/" .. starting_kept.NAME, kept.on_disk.serialize_persistent_reference_records(), function(is_kept_file_saved, save_error_message) if not is_kept_file_saved then log("Can't save " .. starting_kept.NAME .. ": " .. (save_error_message or "")) end end)
		end)
		if session_rewrite_error then log(session_rewrite_error) end
		saving.finish()
	end
	if answers then answers.stop() end
	-- What stands in for the state and the data stays for the next start. Where a start only put what it asked for, nothing is left now, and only an empty folder can be removed so.
	for _, one in ipairs(state_place.list_other_existing_paths()) do
		if one ~= state_place.preferred_path then
			sys.files.remove_empty_directory(one .. "/asked")
			sys.files.remove_empty_directory(one)
		end
	end
	local own_folders = sys.app_folders
	if own_folders then own_folders.remove_fallback_cache_folder() end
	-- Thumbnails of deleted files mustn't stay because the program ended soon after. No window is open by now.
	if thumbnail_disk_cache then
		local thumbnail_deletion_error = outside.guarded(thumbnail_disk_cache.finish_forgetting_thumbnails)
		if thumbnail_deletion_error then log(thumbnail_deletion_error) end
	end
	free()
	if versions then versions.finish() end
	if trouble and trouble:sub(1, #INTERRUPTED) ~= INTERRUPTED then error(trouble, 0) end
end
