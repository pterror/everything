-- Help with code from installed programs that know a language: which there are, for which files, and where each runs. Whatever shows the help only knows LanguageAssistants (writing.language_assistant).
--
--   code_help(app_settings, built_in_languages, get_path_from_address, get_folder, file_system, event_loop, get_current_unix_seconds, installed_programs, create_command_runner, cpu_architecture, home_folder_path, get_max_watched_folders) -> help(around, field), for pdog.viewers.text; nil on a system that doesn't say which programs it has
--     built_in_languages: writing.languages' list. get_path_from_address(at): the path of a file of the disk, or nil. get_folder(path): the folder there
--
-- One server runs for a folder of files that belong together, and all open texts share it. It starts once one of them is edited or something is asked about it, and ends with the last one (writing.language_client).
-- It reads texts that can come from anybody, and some can be made to run code by them. So it's always shut in, and gets the folder only for reading. There is no way around that here: for a server that needs more, that
-- would have to be allowed for one folder by the person.
-- One that can't be used is asked, too: why it can't is what it answers, so whoever asks for a definition hears it.
local file_systems = require("files.file_system")
local abilities = require("computer.platform_interface")
local fields = require("ui.text_field")
local field_help = require("ui.field_help")
local left_out = require("folders.ignore_rules")
local followed_files = require("folders.file_watcher")
local language_assistants = require("writing.language_assistant")
local installs = require("commands.installed_programs")
local languages = require("writing.languages")
local lsp = require("writing.language_client")
local own_settings = require("pdog.settings")
local results = require("results")
local running = require("commands.process_runner")
local server_entry = require("writing.language_servers.server_entry")
local text_help = require("pdog.text_help")
local way = require("pdog.viewer")
local words = require("commands.argument_list")

local ALL = { require("writing.language_servers.clangd"), require("writing.language_servers.typescript"), require("writing.language_servers.nixd"), require("writing.language_servers.pdog_lua") }
--: is(ALL, List(server_entry.ServerEntry))

-- How long a server may take for an answer (ms). It can have to read a whole project first, and nothing waits for it.
local PATIENCE_MS = 30000
-- The share of the folders that this user's programs can follow, for one server; and the most.
local SHARE, MOST_FOLLOWED = 1 / 8, 4096

-- A text that is open. helped_by: how to take away the LanguageAssistant of each entry, by its name in the settings
--: HelpedField = { field_helps = field_help.Help, around_it = way.ViewerContext, in_language = String, helped_by = Map(String, Function({}, {})) }

return function(app_settings, built_in_languages, get_path_from_address, get_folder, file_system, event_loop, get_current_unix_seconds, installed_programs, create_command_runner, cpu_architecture, home_folder_path, get_max_watched_folders)
	--: is(app_settings, own_settings.Settings); is(built_in_languages, List(languages.Language)); is(get_path_from_address, Function({ String }, { Optional(String) })); is(get_folder, left_out.GetFolder)
	--: is(file_system, file_systems.FileSystem); is(event_loop, results.EventLoop); is(get_current_unix_seconds, Function({}, { Number })); is(installed_programs, Optional(installs.InstalledPrograms)); is(create_command_runner, Optional(Function({ Optional(String) }, { running.ProgramOpener }))); is(cpu_architecture, Optional(String)); is(home_folder_path, String); is(get_max_watched_folders, Function({}, { Optional(Number) }))
	local installed, commands_in, architecture = installed_programs, create_command_runner, cpu_architecture
	if not installed or not commands_in or not architecture then return nil end
	local tools = event_loop
	local lookup = { find_installed = function(name) return installs.find_program_path(installed, name) end, is_existing_file = function(path) return file_system.find_file_type(path) == "file" end, processor_architecture = architecture } --: is(lookup, server_entry.ServerStartContext)
	local confined, confiner = nil, nil --: is(confined, Optional(running.ProgramOpener)); is(confiner, Optional(String))
	local function commands_now()
		--: returns(Optional(running.ProgramOpener))
		local path = installs.find_program_path(installed, "bwrap")
		if not path then return nil end
		if path ~= confiner then confined, confiner = commands_in(path), path end
		return confined
	end

	-- The home folder and those around it hold far more than one project, so a server never gets one of them.
	local home = home_folder_path:gsub("/+$", "")
	local function is_around_home(folder)
		--: is(folder, String)
		--: returns(Boolean)
		return (home .. "/"):sub(1, #folder + 1) == folder .. "/"
	end
	local function root_of(entry, folder)
		--: is(entry, server_entry.ServerEntry); is(folder, String)
		--: returns(Optional(String))
		local at, named = folder, nil --: is(named, Optional(String))
		while at ~= "" and not is_around_home(at) do
			for _, name in ipairs(entry.root_marker_paths) do if not named and file_system.find_file_type(at .. "/" .. name) then named = at end end
			if entry.requires_root_marker and named then return named end
			if not entry.requires_root_marker and file_system.find_file_type(at .. "/.git") then return at end
			at = at:match("^(.*)/[^/]*$") or ""
		end
		if entry.requires_root_marker then return nil end
		return named or not is_around_home(folder) and folder or nil
	end

	local open_ones = {} --: is(open_ones, List(HelpedField))
	local function each_open(run)
		--: is(run, Function({ HelpedField }, {}))
		--: returns()
		for _, one in ipairs({ unpack(open_ones) }) do run(one) end
	end

	-- The LanguageAssistant of an entry for a folder. It's looked for anew whenever a text is opened there, as it may have been installed meanwhile.
	local by_folder = {} --: is(by_folder, Map(String, language_assistants.LanguageAssistant))
	local function get_assistant(entry, root)
		--: is(entry, server_entry.ServerEntry); is(root, String)
		--: returns(language_assistants.LanguageAssistant)
		local key = entry.setting_name .. "\0" .. root
		local known = by_folder[key]
		if known then return known end
		local made, made_for, own = nil, "", nil --: is(made, Optional(language_assistants.LanguageAssistant)); is(own, Optional(language_assistants.LanguageAssistant))
		local function find()
			--: returns(Optional(language_assistants.LanguageAssistant), Optional(String))
			local start = entry.find_start(root, lookup)
			if not start then return nil, entry.display_name .. " isn't installed" end
			local commands = commands_now()
			if not commands then return nil, entry.display_name .. " needs bubblewrap, which isn't installed" end
			local path, most_bytes = file_system.realpath(start.program_path) or start.program_path, app_settings.now().code_help.max_server_memory_mebibytes.value * 2 ^ 20
			local id = path .. "\0" .. most_bytes .. "\0" .. (confiner or "")
			local before = made
			if before and made_for == id then return before end
			local program = commands.open(path)
			if not program then return nil, entry.display_name .. " isn't installed" end
			if before then before.close(function() end) end
			local list = {} --: is(list, List(words.Argument))
			for i, one in ipairs(start.arguments) do list[i] = words.create_raw_argument(one) end
			local limit = get_max_watched_folders()
			local new = lsp.create_assistant({ event_loop = tools, server_name = entry.display_name, program = program, server_command = words.create_call(program.name, {}, list), folder = get_folder(root), folder_capability = commands.create_path_capability(root, "read"), home_folder_capability = nil,
				language_id_by_extension = entry.language_id_by_extension, response_timeout_ms = PATIENCE_MS, max_memory_bytes = most_bytes, watch_files = followed_files({ now_ms = event_loop.now_ms, now_unix_seconds = get_current_unix_seconds, schedule = event_loop.schedule }, get_folder,
					root, file_system.find_file_type, limit and math.min(MOST_FOLLOWED, math.floor(limit * SHARE)) or MOST_FOLLOWED), on_refresh_needed = function() each_open(function(one) one.field_helps:request_problems_again(own) end) end })
			made, made_for = new, id
			return new, nil
		end
		local new = { open = function(text, told)
			--: is(text, language_assistants.TextToOpen); is(told, results.ResultCallback(language_assistants.OpenText))
			local there, why = find()
			if not there then return results.deliver_later(tools, told, results.failed(why or "")) end
			return there.open(text, told)
		end, close = function(told)
			local there = made
			made, by_folder[key] = nil, nil
			if there then return there.close(told) end
			return results.deliver_later(tools, told, results.success_without_value)
		end } --: is(new, language_assistants.LanguageAssistant)
		own, by_folder[key] = new, new
		return new
	end

	local function update(one)
		--: is(one, HelpedField)
		--: returns()
		local now = app_settings.now().code_help
		local switches = { clangd = now.clangd.value, typescript = now.typescript.value, nixd = now.nixd.value, pdog_lua = now.pdog_lua.value }
		--: is(switches, Map(String, Boolean))
		local path = get_path_from_address(one.around_it.get_address())
		local folder = path and path:match("^(.*)/[^/]*$")
		if not path or not folder then return end
		for _, entry in ipairs(ALL) do
			local id, is_for = entry.setting_name, false
			local switch, remove = switches[id], one.helped_by[id]
			for _, name in ipairs(entry.language_names) do is_for = is_for or name == one.in_language end
			is_for = is_for and now.enabled.value and switch == true
			if is_for and not remove then
				local root = root_of(entry, folder)
				if root then one.helped_by[id] = one.field_helps:add_assistant(get_assistant(entry, root), path:sub(#root + 2), root, true) end
			elseif remove and not is_for then
				one.helped_by[id] = nil
				remove()
			end
		end
	end
	app_settings.follow(function()
		each_open(update)
		return {}
	end)

	return function(around, field)
		--: is(around, way.ViewerContext); is(field, fields.Field)
		if around.is_derived or around.is_draft then return end
		local language = languages.find_language_by_file(built_in_languages, around.resource.name, field.edited_text:get_text_range(0, 4096))
		if not language then return end
		local new = { field_helps = text_help(around, tools, field, "text"), around_it = around, in_language = language.name, helped_by = {} } --: is(new, HelpedField)
		open_ones[#open_ones + 1] = new
		new.field_helps:add_close_listener(function() for i, one in ipairs(open_ones) do if one == new then table.remove(open_ones, i) break end end end)
		update(new)
	end
end

