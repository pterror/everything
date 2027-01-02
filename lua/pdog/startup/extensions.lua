-- The programs on this computer that have extensions (docs/extensions.md), and what is done with those. This is the place that knows which programs there are; another kind of program is another
-- module beside extensions.vscode_relatives, and a line in `found`.
--
--   extensions.start(options, file_system, event_loop, find_app_folder_path, get_environment_variable, installed_programs, create_command_runner, network, get_current_unix_seconds, cpu_architecture, is_linux) -> { extensions_here, extension_actions, extension_list_actions, change_kept }
--     options: open_archive: pdog.resource_opener's. folder_on_disk(path): a folder.Folder. new_archives: files.archive_writer's. person_home: the home folder. shows_at(at, name). address_on_disk(path)
--       asks_person(asked): pdog.confirmation_dialog's window. tells_person(text). is_daily_update_check_on(): the setting
--     network: what marketplaces are asked through; nil: updates aren't looked for. cpu_architecture: "x86_64" or "aarch64"
--     extension_list_actions(at) -> "check_extension_updates" at the address of the list, else nothing
--     extensions_here: for pdog.viewers.extension. AT: the address of the list
--     extension_actions(things, done) -> "uninstall_extension" and "update_extension" for rows of the list. done: as pdog.undoable_actions's
--     change_kept(data) -> a change of an extension that a window kept, or nil
--
-- While checking is turned on, the marketplaces are asked once a day, and what is found is only marked in the list. Without that, they're only asked by "check_extension_updates".
--
-- A program is found by its command in the search path (PATH). Several names that lead to the same file are one program, under the first name of extensions.vscode_relatives' KNOWN.
local file_systems = require("files.file_system")
local app_folders = require("files.app_folders")
local process_runner = require("commands.process_runner")
local abilities = require("computer.platform_interface")
local changing = require("pdog.changing_extensions")
local confirms = require("pdog.confirmation_dialog")
--: local disk_module = require("pdog.disk")
local doing = require("pdog.undoable_actions")
local extensible = require("extensions.extensible")
local extension_ways = require("pdog.viewers.extension")
local files = require("files.file")
local folders = require("folders.folder")
local installs = require("commands.installed_programs")
local invoking = require("actions.action")
local json = require("web.json")
local listed = require("extensions.listed_extensions")
local openers = require("pdog.resource_opener")
local packings = require("files.archive_writer")
local relatives = require("extensions.vscode_relatives")
local installations = require("extensions.vscode_installation")
local create_vscode_gallery_marketplace = require("extensions.vscode_gallery_marketplace").create_vscode_gallery_marketplace
local create_gnome_website_marketplace = require("extensions.gnome_website_marketplace").create_gnome_website_marketplace
local create_gnome_shell_extensions = require("extensions.gnome_shell_extensions").create_gnome_shell_extensions
local networks = require("net.network")
local fetching = require("net.url_fetcher")
local marketplaces = require("extensions.extension_marketplace")
local urls = require("net.urls")
local results = require("results")
local thing = require("pdog.resource")
local way = require("pdog.viewer")
local codec = require("web.codec")
--: local thing_windows = require("pdog.resource_window")

local M = {}

--: local Thing = thing.Resource
--: StartingExtensions = {
--:   open_archive = Function({ openers.Inside, results.ResultCallback(folders.Folder) }, { results.Operation }),
--:   folder_on_disk = Function({ String }, { folders.Folder }),
--:   new_archives = packings.ArchivePacker,
--:   person_home = String,
--:   shows_at = Function({ String, String }, {}),
--:   address_on_disk = Function({ String }, { String }),
--:   asks_person = Function({ confirms.Asked }, {}),
--:   tells_person = Function({ String }, {}),
--:   is_daily_update_check_on = Function({}, { Boolean }),
--: }
--: is_data_type(StartingExtensions)
--: StartedExtensions = {
--:   extensions_here = extension_ways.ExtensionsHere,
--:   extension_actions = Function({ List(Thing), doing.Done }, { List(invoking.Action) }),
--:   change_kept = Function({ json.Json }, { Optional(way.Change) }),
--:   extension_list_actions = Function({ String }, { List(thing_windows.PlaceAction) }),
--: }

M.AT = "extensions"
M.TITLE = "Extensions"

local GNOME_WEBSITE = "https://extensions.gnome.org"
-- Where that website redirects the downloads of packages to.
local GNOME_DOWNLOAD_REDIRECT_HOST = "cdn.extensions.gnome.org"
local DAY_SECONDS = 86400
local MOST_UNPACKED_BYTES = 256 * 2 ^ 20
-- How often it's looked whether a daily check is due: soon after the setting is turned on, and after the computer has slept.
local UPDATE_DUE_LOOK_INTERVAL_MS = 60000

-- What the commands get of this program's environment: where a person's folders are, the variables by which these programs find their extensions, and how the network is reached.
local HANDED = { "HOME", "PATH", "USER", "LOGNAME", "SHELL", "LANG", "LC_ALL", "TMPDIR", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_STATE_HOME", "XDG_RUNTIME_DIR", "VSCODE_EXTENSIONS", "VSCODE_PORTABLE", "VSCODE_APPDATA",
	"VSCODE_AGENT_FOLDER", "CODE_SERVER_CONFIG", "VSCODE_GALLERY_SERVICE_URL", "EXTENSIONS_GALLERY", "XDG_DATA_DIRS", "DBUS_SESSION_BUS_ADDRESS", "http_proxy", "https_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS", "NIX_SSL_CERT_FILE" }

local function folder_and_name(path)
	--: is(path, String)
	--: returns(Optional(String), Optional(String))
	return path:match("^(.*)/([^/]+)/*$")
end

function M.start(disk_addresses, o, file_system, event_loop, find_app_folder_path, get_environment_variable, installed_programs, create_command_runner, network, get_current_unix_seconds, cpu_architecture, is_linux)
	--: is(disk_addresses, disk_module.DiskAddresses)
	--: is(o, StartingExtensions)
	--: is(file_system, file_systems.FileSystem); is(event_loop, results.EventLoop); is(find_app_folder_path, Function({ app_folders.AppFolderKind }, { Optional(String), Optional(String) })); is(get_environment_variable, Function({ String }, { Optional(String) })); is(installed_programs, Optional(installs.InstalledPrograms)); is(create_command_runner, Optional(Function({ Optional(String) }, { process_runner.ProgramOpener })))
	--: is(network, Optional(networks.Network)); is(get_current_unix_seconds, Function({}, { Number })); is(cpu_architecture, Optional(String)); is(is_linux, Boolean)
	--: returns(StartedExtensions)
	local tools = event_loop

	-- A new file at this path with what fill(writing.write, told) writes. Nothing is there unless all of it is.
	local function write_new(path, fill, told)
		--: is(path, String); is(fill, Function({ Function({ String, results.ResultCallback(results.NoValue) }, { results.Operation }), results.ResultCallback(results.NoValue) }, { results.Operation })); is(told, results.ResultCallback(results.NoValue))
		--: returns(results.Operation)
		local steps = results.create_operation_sequence()
		local parent, name = folder_and_name(path)
		local add = parent and o.folder_on_disk(parent).add_file_in_chunks
		if not add or not name then return results.deliver_later(tools, told, results.failed("files can't be added there")) end
		steps.set_current_operation(add({ name = name, size_bytes = nil }, function(begun)
			if begun.discriminator ~= "done" then return told(begun) end
			local writing = begun.value
			steps.set_current_operation(fill(writing.write, function(filled)
				if filled.discriminator ~= "done" then return writing.cancel(function() told(filled) end) end
				steps.set_current_operation(writing.finish(function(finished)
					if finished.discriminator ~= "done" then return told(finished) end
					told(results.success_without_value)
				end))
			end))
		end))
		return steps.operation
	end

	-- An installed extension as the .vsix file that it could have come from: only its folder "extension" is ever installed.
	-- root_name: what the folder is called in the archive; nil: its content is at the root.
	local function pack_as(folder, root_name, path, told)
		--: is(folder, String); is(root_name, Optional(String)); is(path, String); is(told, results.ResultCallback(results.NoValue))
		--: returns(results.Operation)
		local real = file_system.realpath(folder) or folder
		local parent, name = folder_and_name(real)
		local writer = o.new_archives.create_archive_writer("zip")
		if not parent or not name or not writer then return results.deliver_later(tools, told, results.failed("no archive can be written")) end
		local steps = results.create_operation_sequence()
		steps.set_current_operation(folders.get_entry_by_name(o.folder_on_disk(parent == "" and "/" or parent), name, function(found)
			if found.discriminator ~= "done" then
				writer.cancel_archive()
				return told(found)
			end
			local entry = found.value
			local function pack(items)
				--: is(items, List(packings.PackedItem))
				--: returns()
				steps.set_current_operation(write_new(path, function(write, filled)
					return o.new_archives.pack_items(writer, items, nil, write, function(written)
						if written.discriminator ~= "done" then return filled(written) end
						local loss = written.value[1]
						if loss then return filled(results.failed(loss.lost_item_description .. ": " .. loss.reason)) end
						filled(results.success_without_value)
					end)
				end, told))
			end
			if root_name then return pack({ { path = root_name, entry = entry } }) end
			if entry.discriminator ~= "folder" then return told(results.failed("it isn't a folder")) end
			steps.set_current_operation(results.list_all_ignoring_data_losses(entry.list, function(listed)
				if listed.discriminator ~= "done" then return told(listed) end
				local items = {} --: is(items, List(packings.PackedItem))
				for i, one in ipairs(listed.value) do items[i] = { path = one.name, entry = one } end
				pack(items)
			end))
		end))
		return steps.operation
	end

	-- A connection to one server only, over TLS.
	local function fetcher_for(network, server, redirect_host)
		--: is(network, networks.Network); is(server, urls.Url); is(redirect_host, Optional(String))
		--: returns(fetching.UrlFetcher)
		return fetching.create_url_fetcher({ dependencies = network.dependencies, has_cookies = false, headers = { { "User-Agent", "pdog" } }, get_allowed_connector = function(scheme, host, port)
			if scheme ~= "https" or host ~= server.host and host ~= redirect_host or port ~= server.port then return nil end
			local connector = network.create_tls_connector(host, port, nil)
			return connector
		end })
	end

	-- What VS Code calls the system that it runs on.
	local function target_platform()
		--: returns(String)
		local system = not is_linux and "win32" or file_system.find_file_type("/etc/alpine-release") and "alpine" or "linux"
		return system .. "-" .. (cpu_architecture == "aarch64" and "arm64" or "x64")
	end

	local function remove_folder_with_contents(path, told)
		--: is(path, String); is(told, results.ResultCallback(results.NoValue))
		--: returns(results.Operation)
		local parent, name = folder_and_name(path)
		if not parent or not name then return results.deliver_later(tools, told, results.failed("it can't be removed")) end
		local steps = results.create_operation_sequence()
		steps.set_current_operation(folders.get_entry_by_name(o.folder_on_disk(parent), name, function(entry_found)
			if entry_found.discriminator ~= "done" then return told(entry_found) end
			local entry = entry_found.value
			if entry.discriminator ~= "folder" then return told(results.failed("it isn't a folder")) end
			steps.set_current_operation(folders.remove_with_contents(entry, told))
		end))
		return steps.operation
	end

	local function unpack_extension_package(path, destination_path, told)
		--: is(path, String); is(destination_path, String); is(told, results.ResultCallback(results.NoValue))
		--: returns(results.Operation)
		local parent, name = folder_and_name(destination_path)
		if not parent or not name then return results.deliver_later(tools, told, results.failed("it can't be unpacked there")) end
		local steps = results.create_operation_sequence()
		steps.set_current_operation(o.open_archive({ path = path, within = {} }, function(opened)
			if opened.discriminator ~= "done" then return told(opened) end
			steps.set_current_operation(folders.copy_folder_concurrently(opened.value, { folder = o.folder_on_disk(parent), name = name }, { max_total_bytes = MOST_UNPACKED_BYTES, max_concurrent_file_copies = 1, should_skip_unreadable_files = false }, function(copied)
				if copied.discriminator ~= "done" then return told(copied) end
				local loss = copied.value.data_losses[1]
				if loss then return told(results.failed(loss.lost_item_description .. ": " .. loss.reason)) end
				told(results.success_without_value)
			end))
		end))
		return steps.operation
	end

	local function found()
		--: returns(List(extensible.ExtensibleProgram))
		local all, taken = {}, {} --: is(all, List(extensible.ExtensibleProgram)); is(taken, Set(String))
		local installed, commands_in = installed_programs, create_command_runner
		if not installed or not commands_in then return all end
		local environment = {} --: is(environment, List(String))
		for _, name in ipairs(HANDED) do
			local value = get_environment_variable(name)
			if value then environment[#environment + 1] = name .. "=" .. value end
		end
		local commands = commands_in(nil)
		local function pack_extension_folder(folder, path, told)
			--: is(folder, String); is(path, String); is(told, results.ResultCallback(results.NoValue))
			--: returns(results.Operation)
			return pack_as(folder, "extension", path, told)
		end
		for _, one in ipairs(relatives.KNOWN) do
			local path = installs.find_program_path(installed, one.command_name)
			local real = path and (file_system.realpath(path) or path)
			local program = path and real and not taken[real] and commands.open(path) or nil
			if real and program then
				taken[real] = true
				local installation = installations.read_vscode_installation(real, one.command_name, file_system, get_environment_variable)
				local url, marketplace = installation.installation_gallery_url, nil --: is(marketplace, Optional(marketplaces.ExtensionMarketplace))
				if url and network then
					marketplace = create_vscode_gallery_marketplace({ gallery_display_name = url.host == "open-vsx.org" and "Open VSX" or url.host, queried_gallery_url = url, gallery_url_fetcher = fetcher_for(network, url), program_target_platform = target_platform() })
				elseif not network then installation.update_check_obstacle = "there is no network" else end
				all[#all + 1] = relatives.new({ relative = one, own_command = program, command_working_directory = commands.create_path_capability(o.person_home, "read"), handed_environment = environment, command_event_loop = tools, disk_files = file_system, pack_folder = pack_extension_folder,
					installation_marketplace = marketplace, vscode_installation = installation })
			end
		end

		local function command_named(name)
			--: is(name, String)
			--: returns(Optional(process_runner.Program))
			local path = installs.find_program_path(installed, name)
			return path and commands.open(path) or nil
		end
		local shell, site = command_named("gnome-shell"), urls.parse_url(GNOME_WEBSITE)
		if shell and network and site then
			local data = get_environment_variable("XDG_DATA_HOME")
			local user_data = (data and data ~= "" and data or o.person_home .. "/.local/share") .. "/gnome-shell"
			local system = {} --: is(system, List(String))
			for folder in (get_environment_variable("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"):gmatch("[^:]+") do system[#system + 1] = folder:gsub("/+$", "") .. "/gnome-shell/extensions" end
			all[#all + 1] = create_gnome_shell_extensions({ gnome_shell_command = shell, gnome_extensions_command = command_named("gnome-extensions"), schema_compiler_command = command_named("glib-compile-schemas"),
				command_working_directory = commands.create_path_capability(o.person_home, "read"), handed_environment = environment, command_event_loop = tools, disk_files = file_system,
				user_extensions_folder = user_data .. "/extensions", staged_updates_folder = user_data .. "/extension-updates", system_extensions_folders = system,
				unpack_extension_package = unpack_extension_package, remove_folder_with_contents = remove_folder_with_contents,
				pack_folder = function(folder, path, told) return pack_as(folder, nil, path, told) end,
				write_new_file = function(path, bytes, told)
					return write_new(path, function(write, filled) return write(bytes, filled) end, told)
				end,
				gnome_marketplace = create_gnome_website_marketplace({ website_url = site, website_url_fetcher = fetcher_for(network, site, GNOME_DOWNLOAD_REDIRECT_HOST) }) })
		end
		return all
	end
	local programs = found()
	local state_folder = find_app_folder_path("state") or o.person_home
	local record_path = state_folder .. "/extension_updates.json"
	local known = listed(tools, programs, { read_update_record = function() return (file_system.read_file(record_path)) end, write_update_record = function(text)
		if file_system.create_private_directories(state_folder) then file_system.replace_file_without_sync(record_path, text) end
	end }, get_current_unix_seconds)
	local changes = changing.new({ listed_extensions = known, extensible_programs = programs, packages_folder = state_folder .. "/extension_packages", package_files = file_system,
		copy_package = function(file, path, told)
			return write_new(path, function(write, filled)
				return files.read_in_chunks(file, files.COPY_CHUNK_BYTES, write, function(read)
					if read.discriminator ~= "done" then return filled(read) end
					filled(results.success_without_value)
				end)
			end, told)
		end })

	local function find_file(steps, folder, names, told)
		--: is(steps, results.OperationSequence); is(folder, folders.Folder); is(names, List(String)); is(told, results.ResultCallback(files.File))
		--: returns()
		local function go_on(from, i)
			--: is(from, folders.Folder); is(i, Number)
			--: returns()
			steps.set_current_operation(folders.get_entry_by_name(from, names[i] or "", function(met)
				if met.discriminator ~= "done" then return told(met) end
				local entry = met.value
				if entry.discriminator == "folder" and names[i + 1] then return go_on(entry, i + 1) end
				if entry.discriminator ~= "file" or names[i + 1] then return told(results.failed("it isn't a file")) end
				told(results.success(entry.file))
			end))
		end
		go_on(folder, 1)
	end

	local here = { found_programs = programs, known_extensions = known, changes_extensions = changes, open_package = function(at, told)
		local steps = results.create_operation_sequence()
		local path, inside = disk_addresses.path_from_address(at), disk_addresses.inside_of(at)
		local within = {} --: is(within, List(String))
		local function hear_file(from)
			--: is(from, results.Result(files.File))
			if from.discriminator ~= "done" then return told(from) end
			local where = path or inside and inside.path or ""
			steps.set_current_operation(o.open_archive({ path = where, within = within }, function(opened)
				if opened.discriminator ~= "done" then return told(opened) end
				local package = { package_file = from.value, package_inside = opened.value } --: is(package, extension_ways.OpenedPackage)
				told(results.success(package))
			end))
		end
		--: is(hear_file, results.ResultCallback(files.File))
		if path then
			local parent, name = folder_and_name(path)
			find_file(steps, o.folder_on_disk(parent == "" and "/" or parent or "/"), { name or "" }, hear_file)
		elseif inside and #inside.names > 0 then
			for i, one in ipairs(inside.within) do within[i] = one end
			steps.set_current_operation(o.open_archive({ path = inside.path, within = inside.within }, function(outer)
				if outer.discriminator ~= "done" then return told(outer) end
				within[#within + 1] = table.concat(inside.names, "/")
				find_file(steps, outer.value, inside.names, hear_file)
			end))
		else return results.deliver_later(tools, told, results.failed("it isn't on this computer")) end
		return steps.operation
	end, open_installed = o.folder_on_disk, show_address = o.shows_at, address_of_path = o.address_on_disk } --: is(here, extension_ways.ExtensionsHere)

	-- One after the other, so that each is a step of its own that can be undone.
	local function in_turn(rows, act, done)
		--: is(rows, List(listed.ProgramExtension)); is(act, Function({ listed.ProgramExtension, doing.Done }, {})); is(done, doing.Done)
		--: returns()
		local function go_on(i)
			--: is(i, Number)
			--: returns()
			local one = rows[i]
			if not one then return end
			act(one, function(change, why)
				done(change, why)
				go_on(i + 1)
			end)
		end
		go_on(1)
	end

	-- What a check found, for the person who asked for it.
	local function check_when_asked()
		--: returns()
		o.tells_person("Checking for extension updates…")
		known.check_for_extension_updates(function(checked)
			if checked.discriminator ~= "done" then return o.tells_person("Can't check for extension updates: " .. results.error_message_from_result(checked) .. ".") end
			local count, troubles = checked.value.value.available_update_count, {} --: is(troubles, List(String))
			for i, one in ipairs(checked.value.data_losses) do
				if i > 3 then break end
				troubles[i] = "Can't check " .. one.lost_item_description .. ": " .. one.reason .. "."
			end
			local text = count == 0 and "No extension updates found." or count == 1 and "1 extension update available." or count .. " extension updates available."
			if count == 0 and #troubles > 0 then text = "" end
			if text ~= "" then table.insert(troubles, 1, text) end
			o.tells_person(table.concat(troubles, " "))
		end)
	end

	local can_check = false
	for _, program in ipairs(programs) do can_check = can_check or program.find_extension_updates ~= nil end
	if can_check then
		local function check_when_due()
			--: returns()
			local last = known.last_extension_update_check_unix_seconds()
			if o.is_daily_update_check_on() and (not last or get_current_unix_seconds() - last >= DAY_SECONDS or last > get_current_unix_seconds()) then known.check_for_extension_updates(function() end) end
			tools.schedule(check_when_due, tools.now_ms() + UPDATE_DUE_LOOK_INTERVAL_MS)
		end
		tools.schedule(check_when_due, tools.now_ms() + UPDATE_DUE_LOOK_INTERVAL_MS)
	end

	local own = { extensions_here = here, change_kept = changes.change_again, extension_list_actions = function(at)
		local out = {} --: is(out, List(thing_windows.PlaceAction))
		if at == M.AT and can_check then
			out[1] = { id = "check_extension_updates", run = check_when_asked }
		end
		return out
	end, extension_actions = function(all, done)
		local out, rows = {}, {} --: is(out, List(invoking.Action)); is(rows, List(listed.ProgramExtension))
		for _, one in ipairs(all) do
			local place, key = thing.split_entry_address(one.address)
			local row = place == M.AT and key and known.extension_at(key) or nil
			-- All of one program, as one question names it.
			if not row or rows[1] and rows[1].in_program ~= row.in_program then return out end
			local there = known.known_in(row.in_program)
			if row.there_extension.extension_fixed or there and there.program_fixed then return out end
			rows[#rows + 1] = row
		end
		local first = rows[1]
		if not first then return out end
		local program = first.in_program
		local extensions = {} --: is(extensions, List(extensible.InstalledExtension))
		for i, one in ipairs(rows) do extensions[i] = one.there_extension end
		local name = #rows == 1 and "“" .. first.there_extension.extension_name .. "”" or #rows .. " extensions"
		if program.remove_extension then
			out[#out + 1] = { id = "uninstall_extension", required_parameters = {}, run = function(_, context)
				context.finish()
				o.asks_person(changing.ask_to_uninstall(program, extensions, function()
					o.tells_person("Uninstalling " .. name .. " from " .. program.app_name .. "…")
					in_turn(rows, function(one, told) changes.uninstall_from(one.in_program, one.there_extension, told) end, done)
				end))
			end }
		end
		if program.update_extension then
			out[#out + 1] = { id = "update_extension", required_parameters = {}, run = function(_, context)
				context.finish()
				o.asks_person({ question = "Update " .. name .. " in " .. program.app_name .. "?", description = "Installs the newest version in its extension marketplace that " .. program.app_name .. " can run, and any extensions that version needs. " .. (program.activation_notice or ""), yes = "Update", run = function()
					o.tells_person("Updating " .. name .. " in " .. program.app_name .. "…")
					in_turn(rows, function(one, told) changes.update_in(one.in_program, one.there_extension, told) end, done)
				end })
			end }
		end
		return out
	end } --: is(own, StartedExtensions)
	return own
end

return M
