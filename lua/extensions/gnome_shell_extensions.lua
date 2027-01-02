-- The extensions of GNOME Shell, as extensions.extensible has them.
--
--   create_gnome_shell_extensions(parts) -> an ExtensibleProgram
--     gnome_shell_command: "gnome-shell", for its version. gnome_extensions_command: "gnome-extensions", by which a running shell is asked to uninstall; nil: there is none
--     schema_compiler_command: "glib-compile-schemas"; nil: there is none, and packages that need it are refused
--     user_extensions_folder: $XDG_DATA_HOME/gnome-shell/extensions. staged_updates_folder: $XDG_DATA_HOME/gnome-shell/extension-updates. system_extensions_folders: of XDG_DATA_DIRS
--     unpack_extension_package(path, destination_path, told): writes the content of the ZIP file at `path` into a new folder, and fails unless all of it is there.
--     remove_folder_with_contents(path, told). pack_folder(folder, path, told): writes a ZIP file with the content of `folder` at its root. write_new_file(path, bytes, told). gnome_marketplace: extensions.gnome.org's
--
-- The folders are read and written here, as GNOME Shell reads them, which also works while no GNOME session runs. Its own `gnome-extensions install` removes the old version before it moves the new
-- one in, which fails from another file system and then leaves none (subprojects/extensions-tool/src/command-install.c). Here the new version is unpacked and checked beside the extensions
-- folder, and then exchanged with the old one in one step. A running shell keeps the code that it loaded until the next login (js/ui/extensionSystem.js).
--
-- A GNOME Shell of its own, without being asked, downloads updates into staged_updates_folder and moves them in at the next login. What is staged for an extension is removed when it's installed or
-- removed here, so that it doesn't replace what was chosen.
local results = require("results")
local extensible = require("extensions.extensible")
local marketplaces = require("extensions.extension_marketplace")
local commands = require("extensions.extension_command")
local metadata = require("extensions.gnome_extension_metadata")
local running = require("commands.process_runner")
--: local places = require("commands.path_capabilities")
--: local relatives = require("extensions.vscode_relatives")
--: local on_disk = require("files.file_system")

local M = {}

--: local Nothing = results.NoValue
--: local Installed = extensible.InstalledExtension
--: local Done = results.ResultCallback(results.NoValue)
--: GnomeShellExtensionsParts = {
--:   gnome_shell_command = running.Program,
--:   gnome_extensions_command = Optional(running.Program),
--:   schema_compiler_command = Optional(running.Program),
--:   command_working_directory = places.PathCapability,
--:   handed_environment = List(String),
--:   command_event_loop = results.EventLoop,
--:   disk_files = on_disk.FileSystem,
--:   pack_folder = Function({ String, String, results.ResultCallback(Nothing) }, { results.Operation }),
--:   user_extensions_folder = String,
--:   staged_updates_folder = String,
--:   system_extensions_folders = List(String),
--:   unpack_extension_package = Function({ String, String, results.ResultCallback(Nothing) }, { results.Operation }),
--:   remove_folder_with_contents = Function({ String, results.ResultCallback(Nothing) }, { results.Operation }),
--:   write_new_file = Function({ String, String, results.ResultCallback(Nothing) }, { results.Operation }),
--:   gnome_marketplace = marketplaces.ExtensionMarketplace,
--: }
--: is_data_type(GnomeShellExtensionsParts)
--: extends(GnomeShellExtensionsParts, commands.ExtensionCommandSurroundings)
--: extends(GnomeShellExtensionsParts, relatives.ExtensionFileAccess)

local NIX_STORE_PREFIX = "/nix/store/"
local MOST_METADATA_BYTES = 2 ^ 20
-- Where new versions are prepared, beside the extensions folder so that it's on the same file system, and under a name that the shell doesn't look at.
local NEW_VERSION_FOLDER_PREFIX = "extension-being-installed-"

function M.create_gnome_shell_extensions(parts)
	--: is(parts, GnomeShellExtensionsParts)
	--: returns(extensible.ExtensibleProgram)
	local disk, tools = parts.disk_files, parts.command_event_loop
	local user_folder, marketplace = parts.user_extensions_folder, parts.gnome_marketplace
	local beside = user_folder:match("^(.+)/[^/]+$") or user_folder
	local prepared_count, paths_in_use = 0, {} --: is(paths_in_use, Set(String))

	local function run_gnome_command(program, given, changes, told)
		--: is(program, running.Program); is(given, List(String)); is(changes, Boolean); is(told, results.ResultCallback(String))
		--: returns()
		commands.run_extension_command({ command_program = program, command_working_directory = parts.command_working_directory, handed_environment = parts.handed_environment, command_event_loop = tools, program_called = "GNOME Shell",
			given_words = given, changes_something = changes }, told)
	end
	local function fail(told, why)
		--: is(told, Done); is(why, String)
		--: returns()
		told(results.failed(why))
	end
	local function later(told, result)
		--: is(told, Done); is(result, results.Result(results.NoValue))
		--: returns(results.Operation)
		return results.deliver_later(tools, told, result)
	end

	-- Removes a folder of ours and what is in it. told: whether it's gone.
	local function remove_folder(path, told)
		--: is(path, String); is(told, Done)
		--: returns()
		if disk.is_path_free(path) then return told(results.success_without_value) end
		if disk.is_link(path) or disk.find_file_type(path) ~= "dir" then
			local removed, why = disk.remove_file_or_link(path)
			return told(removed and results.success_without_value or results.failed(why or "it can't be removed"))
		end
		parts.remove_folder_with_contents(path, told)
	end
	-- A path beside the extensions folder that nothing is at. It counts as in use until it's taken out of paths_in_use.
	local function reserve_preparing_path(ending)
		--: is(ending, String)
		--: returns(String)
		while true do
			prepared_count = prepared_count + 1
			local path = beside .. "/" .. NEW_VERSION_FOLDER_PREFIX .. prepared_count .. ending
			if disk.is_path_free(path) then
				paths_in_use[path] = true
				return path
			end
		end
	end
	-- What an earlier run, or an install that failed to clean up, left behind.
	local function remove_leftovers(done)
		--: is(done, Function({}, {}))
		--: returns()
		local left = {} --: is(left, List(String))
		for _, entry in ipairs(disk.list_directory(beside) or {}) do
			local path = beside .. "/" .. entry.name
			if entry.name:sub(1, #NEW_VERSION_FOLDER_PREFIX) == NEW_VERSION_FOLDER_PREFIX and not paths_in_use[path] then left[#left + 1] = path end
		end
		local function next_one(i)
			--: is(i, Number)
			--: returns()
			local path = left[i]
			if not path then return done() end
			remove_folder(path, function() next_one(i + 1) end)
		end
		next_one(1)
	end

	local function read_metadata(folder)
		--: is(folder, String)
		--: returns(Optional(metadata.GnomeExtensionMetadata), Optional(String))
		local path = folder .. "/metadata.json"
		local stat = disk.stat(path)
		if not stat or stat.size > MOST_METADATA_BYTES then return nil, "it has no usable metadata.json" end
		return metadata.parse_gnome_extension_metadata(disk.read_file(path) or "")
	end

	local function fixed_by(folder, is_of_system)
		--: is(folder, String); is(is_of_system, Boolean)
		--: returns(Optional(String))
		if (disk.realpath(folder) or folder):sub(1, #NIX_STORE_PREFIX) == NIX_STORE_PREFIX then return "it's managed by Nix" end
		if is_of_system then return "it's installed for all users" end
		if disk.is_link(folder) then return "it's a link to another folder" end
		return nil
	end
	local function program_fixed_by()
		--: returns(Optional(String))
		local there = disk.realpath(user_folder) or user_folder
		if (there .. "/"):sub(1, #NIX_STORE_PREFIX) == NIX_STORE_PREFIX then return "its extensions are managed by Nix" end
		if disk.find_file_type(there) == "dir" and not disk.can_write(there) then return "its extensions folder can't be written to" end
		return nil
	end

	local function installed_now()
		--: returns(List(Installed), List(results.DataLoss))
		local all, losses, seen = {}, {}, {} --: is(all, List(Installed)); is(losses, List(results.DataLoss)); is(seen, Set(String))
		local function look(folder, is_of_system)
			--: is(folder, String); is(is_of_system, Boolean)
			--: returns()
			for _, entry in ipairs(disk.list_directory(folder) or {}) do
				local uuid, path = entry.name, folder .. "/" .. entry.name
				-- As the shell does, the one of the user hides one of the system with the same name.
				if not seen[uuid] and disk.find_file_type(path) == "dir" then
					seen[uuid] = true
					local own, why = read_metadata(path)
					if own and own.extension_uuid == uuid then
						all[#all + 1] = { extension_id = uuid, extension_name = own.gnome_extension_name, extension_version = own.gnome_extension_version, extension_about = own.gnome_extension_about, extension_folder = path,
							also_removed_extension_ids = {}, extension_fixed = fixed_by(path, is_of_system) }
					else losses[#losses + 1] = { lost_item_description = uuid .. " in GNOME Shell", reason = why or "its uuid isn't the name of its folder" } end
				end
			end
		end
		look(user_folder, false)
		for _, folder in ipairs(parts.system_extensions_folders) do look(folder, true) end
		return all, losses
	end

	local function shell_version(told)
		--: is(told, results.ResultCallback(String))
		--: returns()
		run_gnome_command(parts.gnome_shell_command, { "--version" }, false, function(said)
			if said.discriminator ~= "done" then return told(said) end
			local version = said.value:match("GNOME Shell (%d+%.?[%w.]*)")
			if not version then return told(results.failed("its version can't be told")) end
			told(results.success(version))
		end)
	end

	local function list(told)
		--: is(told, results.ResultCallback(results.WithDataLosses(extensible.InstalledThere)))
		--: returns(results.Operation)
		local is_stopped = false
		shell_version(function(version)
			if is_stopped then return end
			local all, losses = installed_now()
			local state = { extensions = all, installed_program_version = version.discriminator == "done" and version.value or nil, program_fixed = program_fixed_by() } --: is(state, extensible.InstalledThere)
			told(results.success_with_data_losses(state, losses))
		end)
		return { cancel = function()
			if is_stopped then return end
			is_stopped = true
			tools.schedule(function() told({ discriminator = "stopped" }) end, tools.now_ms())
		end }
	end

	local function drop_staged(uuid, told)
		--: is(uuid, String); is(told, Done)
		--: returns()
		remove_folder(parts.staged_updates_folder .. "/" .. uuid, told)
	end

	-- The extension's settings schemas, compiled as `gnome-extensions install` does. An extension with schemas that aren't compiled can't start.
	local function compile_schemas(folder, told)
		--: is(folder, String); is(told, Done)
		--: returns()
		local schemas, has_schemas = folder .. "/schemas", false
		for _, entry in ipairs(disk.list_directory(schemas) or {}) do
			if entry.name:find("%.gschema%.xml$") then has_schemas = true end
		end
		if not has_schemas then return told(results.success_without_value) end
		local compiler = parts.schema_compiler_command
		if not compiler then
			if disk.find_file_type(schemas .. "/gschemas.compiled") == "file" then return told(results.success_without_value) end
			return fail(told, "its settings can't be compiled, as glib-compile-schemas isn't installed")
		end
		run_gnome_command(compiler, { "--strict", schemas }, true, function(said)
			if said.discriminator ~= "done" then return fail(told, "its settings can't be compiled: " .. results.error_message_from_result(said)) end
			told(results.success_without_value)
		end)
	end

	-- Installs the package at `path`. expected_uuid: it must be this extension; nil: any. must_fit_version: refused unless a shell of this version loads it; nil: as it is.
	local function install_package(path, expected_uuid, must_fit_version, told)
		--: is(path, String); is(expected_uuid, Optional(String)); is(must_fit_version, Optional(String)); is(told, Done)
		--: returns()
		local fixed = program_fixed_by()
		if fixed then return fail(told, fixed) end
		local made, why_not = disk.create_private_directories(user_folder)
		if not made then return fail(told, why_not or "its extensions folder can't be created") end
		remove_leftovers(function()
			local prepared = reserve_preparing_path("")
			local function finish(result)
				--: is(result, results.Result(results.NoValue))
				--: returns()
				paths_in_use[prepared] = nil
				told(result)
			end
			local function give_up(why)
				--: is(why, String)
				--: returns()
				remove_folder(prepared, function() finish(results.failed(why)) end)
			end
			local function put_in_place(uuid)
				--: is(uuid, String)
				--: returns()
				local target = user_folder .. "/" .. uuid
				if fixed_by(target, false) and not disk.is_path_free(target) then return give_up(fixed_by(target, false) or "") end
				drop_staged(uuid, function(dropped)
					if dropped.discriminator ~= "done" then return give_up("the update that GNOME Shell has waiting can't be removed") end
					if disk.is_path_free(target) then
						local moved, why = disk.rename_without_replacing(prepared, target)
						if not moved then return give_up(why or "it can't be moved into place") end
						return finish(results.success_without_value)
					end
					local exchanged, why = disk.exchange_names(prepared, target)
					if not exchanged then return give_up("the installed version can't be replaced in one step: " .. (why or "unknown reason")) end
					-- The new version is in place. What is left of the old one is removed now or before the next install.
					remove_folder(prepared, function() finish(results.success_without_value) end)
				end)
			end
			parts.unpack_extension_package(path, prepared, function(unpacked)
				if unpacked.discriminator ~= "done" then return give_up("it can't be unpacked: " .. results.error_message_from_result(unpacked)) end
				local own, why = read_metadata(prepared)
				if not own then return give_up(why or "its metadata.json can't be read") end
				if expected_uuid and own.extension_uuid ~= expected_uuid then return give_up("the package is of another extension, " .. own.extension_uuid) end
				if must_fit_version and not metadata.can_shell_load_extension(own.supported_shell_versions, must_fit_version) then return give_up("it isn't made for GNOME Shell " .. must_fit_version) end
				if disk.find_file_type(prepared .. "/extension.js") ~= "file" then return give_up("it has no extension.js") end
				compile_schemas(prepared, function(compiled)
					if compiled.discriminator ~= "done" then return give_up(results.error_message_from_result(compiled)) end
					put_in_place(own.extension_uuid)
				end)
			end)
		end)
	end

	local function find_installed(uuid)
		--: is(uuid, String)
		--: returns(Optional(Installed))
		local all = installed_now()
		for _, one in ipairs(all) do if one.extension_id == uuid then return one end end
		return nil
	end

	local function remove(uuid, told)
		--: is(uuid, String); is(told, Done)
		--: returns(results.Operation)
		local one = find_installed(uuid)
		if not one then return later(told, results.failed("it isn't installed")) end
		local fixed = one.extension_fixed or program_fixed_by()
		if fixed then return later(told, results.failed(fixed)) end
		local path = user_folder .. "/" .. uuid
		local function move_away()
			--: returns()
			drop_staged(uuid, function(dropped)
				if dropped.discriminator ~= "done" then return told(dropped) end
				if disk.is_path_free(path) then return told(results.success_without_value) end
				-- Moved out in one step first, so that the shell never finds part of it.
				local away = reserve_preparing_path("")
				local moved, why = disk.rename_without_replacing(path, away)
				if not moved then return fail(told, why or "it can't be removed") end
				remove_folder(away, function()
					paths_in_use[away] = nil
					told(results.success_without_value)
				end)
			end)
		end
		local asker = parts.gnome_extensions_command
		-- A running shell also stops it right away. Without one, the command fails, and the folder is all there is to remove.
		if asker then run_gnome_command(asker, { "uninstall", uuid }, true, function() move_away() end)
		else tools.schedule(move_away, tools.now_ms()) end
		return { cancel = function() end }
	end

	local function update(uuid, told)
		--: is(uuid, String); is(told, Done)
		--: returns(results.Operation)
		local steps = results.create_operation_sequence()
		local one = find_installed(uuid)
		if not one then return later(told, results.failed("it isn't installed")) end
		local download = marketplace.download_extension_package
		shell_version(function(version)
			if version.discriminator ~= "done" then return told(version) end
			if not download then return fail(told, "nothing can be downloaded from " .. marketplace.marketplace_name) end
			steps.set_current_operation(marketplace.find_newer_fitting_versions({ one }, version.value, function(found)
				if found.discriminator ~= "done" then return told(found) end
				local newer = found.value.value[1]
				local loss = found.value.data_losses[1]
				if loss then return fail(told, loss.reason) end
				-- Nothing newer: nothing changes, which is seen by listing again.
				if not newer then return told(results.success_without_value) end
				steps.set_current_operation(download(newer, function(bytes)
					if bytes.discriminator ~= "done" then return told(bytes) end
					local made, why_not = disk.create_private_directories(beside)
					if not made then return fail(told, why_not or "its folder can't be created") end
					local path = reserve_preparing_path(".zip")
					steps.set_current_operation(parts.write_new_file(path, bytes.value, function(written)
						if written.discriminator ~= "done" then
							paths_in_use[path] = nil
							return told(written)
						end
						install_package(path, uuid, version.value, function(installed)
							disk.remove_file_or_link(path)
							paths_in_use[path] = nil
							told(installed)
						end)
					end))
				end))
			end))
		end)
		return steps.operation
	end

	local own = { program_id = "gnome-shell", app_name = "GNOME Shell", file_ending = "shell-extension.zip", activation_notice = "Log out and in again to load the change.", file_notice = nil,
		list_extensions = list,
		install_file = function(path, told)
			install_package(path, nil, nil, told)
			return { cancel = function() end }
		end,
		remove_extension = remove, update_extension = update,
		pack_extension = function(extension, path, told)
			local folder = extension.extension_folder
			if not folder then return later(told, results.failed("its folder can't be found")) end
			return parts.pack_folder(folder, path, told)
		end,
		find_extension_updates = function(installed, told)
			local steps = results.create_operation_sequence()
			shell_version(function(version)
				if version.discriminator ~= "done" then return told(version) end
				steps.set_current_operation(marketplace.find_newer_fitting_versions(installed, version.value, told))
			end)
			return steps.operation
		end,
		update_check_unavailable_reason = nil } --: is(own, extensible.ExtensibleProgram)
	return own
end

return M
