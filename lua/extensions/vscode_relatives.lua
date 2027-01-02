-- The extensions of VS Code and the programs that are made from it, as extensions.extensible has them. They're only asked and changed by their own commands, which know where the extensions
-- are: `--extensions-dir` in a wrapper, VSCODE_EXTENSIONS, a portable installation and code-server's settings can all put them elsewhere.
--
--   relatives.KNOWN: the names of their commands, and what people call them
--   relatives.new({ relative, own_command, runs_in, handed_environment, command_event_loop, disk_files, pack_folder, vscode_installation, installation_marketplace }) -> an ExtensibleProgram. relative: one of KNOWN. own_command: of commands.process_runner. runs_in: where it runs
--     handed_environment: "NAME=value" for each it is to have. It mustn't have VSCODE_IPC_HOOK_CLI, by which `code` in a terminal of its own asks the window there instead
--     pack_folder(folder, path, told): writes a new ZIP file to `path` in which the content of `folder` is called "extension"
--     vscode_installation: extensions.vscode_installation's. installation_marketplace: the marketplace that this program is set up for; nil: updates aren't looked for, and
--       the installation's update_check_obstacle says why
--
-- What the commands answer, tried with VS Code 1.147 and read in the source of all four (src/vs/platform/extensionManagement/common/extensionManagementCLI.ts, coder/code-server's src/node/cli.ts):
--   --list-extensions --show-versions: a line "publisher.name@version" for each that isn't built in
--   --locate-extension ID: the path of its folder, or nothing. It can be given several times
--   --install-extension FILE --force: without --force, an older version isn't installed, which is only said in the output of a run that succeeds. The file's name has to end in ".vsix"
--     One that came from a file is noted as pinned, which leaves it out of the automatic updates
--   --install-extension ID --force: the newest version, from the marketplace that the program is set up for
--   --uninstall-extension ID: also what is in its "extensionPack". Fails if another extension needs it
local json = require("web.json")
local results = require("results")
local running = require("commands.process_runner")
local extensible = require("extensions.extensible")
local manifests = require("extensions.vscode_manifest")
local on_disk = require("files.file_system")
--: local places = require("commands.path_capabilities")
--: local installations = require("extensions.vscode_installation")
local commands = require("extensions.extension_command")
local marketplaces = require("extensions.extension_marketplace")

local M = {}

--: local Nothing = results.NoValue
--: Relative = { command_name = String, relative_name = String }
--: RelativeParts = {
--:   relative = Relative,
--:   own_command = running.Program,
--:   command_working_directory = places.PathCapability,
--:   handed_environment = List(String),
--:   command_event_loop = results.EventLoop,
--:   disk_files = on_disk.FileSystem,
--:   pack_folder = Function({ String, String, results.ResultCallback(Nothing) }, { results.Operation }),
--:   vscode_installation = installations.VscodeInstallation,
--:   installation_marketplace = Optional(marketplaces.ExtensionMarketplace),
--: }
--: is_data_type(RelativeParts)
--: extends(RelativeParts, commands.ExtensionCommandSurroundings)
--: extends(RelativeParts, ExtensionFileAccess)
-- How an implementation of extensions.extensible reaches the files of extensions. pack_folder: writes a ZIP file of a folder; what the folder is called in it is the implementation's format.
--: ExtensionFileAccess = { disk_files = on_disk.FileSystem, pack_folder = Function({ String, String, results.ResultCallback(Nothing) }, { results.Operation }) }
--: is_data_type(ExtensionFileAccess)
--: WaitingCommand = { given_words = List(String), changes_something = Boolean, tell_output = results.ResultCallback(String) }
--: extends(WaitingCommand, commands.ExtensionCommandRequest)

M.KNOWN = { { command_name = "code", relative_name = "VS Code" }, { command_name = "codium", relative_name = "VSCodium" }, { command_name = "openvscode-server", relative_name = "OpenVSCode Server" },
	{ command_name = "code-server", relative_name = "code-server" } } --: is(M.KNOWN, List(Relative))

local STORE = "/nix/store/"

local function folder_of(path)
	--: is(path, String)
	--: returns(String)
	return path:match("^(.+)/[^/]+/*$") or "/"
end

function M.new(o)
	--: is(o, RelativeParts)
	--: returns(extensible.ExtensibleProgram)
	local tools, disk, called = o.command_event_loop, o.disk_files, o.relative.relative_name

	-- One command after the other, as two that change the same list of extensions could each write it without what the other did.
	local waiting, is_busy = {}, false --: is(waiting, List(WaitingCommand))
	local function go_on()
		--: returns()
		local asked = waiting[1]
		if is_busy or not asked then return end
		table.remove(waiting, 1)
		is_busy = true
		commands.run_extension_command({ command_program = o.own_command, command_working_directory = o.command_working_directory, handed_environment = o.handed_environment, command_event_loop = tools, program_called = called,
			given_words = asked.given_words, changes_something = asked.changes_something }, function(result)
			is_busy = false
			asked.tell_output(result)
			go_on()
		end)
	end
	-- What was begun isn't stopped halfway: nobody would know what is installed then. Only what still waits can be called off.
	local function ask(arguments, is_change, told)
		--: is(arguments, List(String)); is(is_change, Boolean); is(told, results.ResultCallback(String))
		--: returns(results.Operation)
		local asked = { given_words = arguments, changes_something = is_change, tell_output = told } --: is(asked, WaitingCommand)
		waiting[#waiting + 1] = asked
		tools.schedule(go_on, tools.now_ms())
		return { cancel = function()
			for i, one in ipairs(waiting) do
				if one == asked then
					table.remove(waiting, i)
					return told({ discriminator = "stopped" })
				end
			end
		end }
	end

	local function program_version()
		--: returns(Optional(String))
		local path = o.vscode_installation.installation_package_json_path
		local whole = path and json.parse(disk.read_file(path) or "")
		if type(whole) ~= "table" or whole.discriminator ~= "object" then return nil end
		local version = whole.fields.version
		return type(version) == "string" and version or nil
	end

	-- Why an extension's folder can't be changed, and why nothing can beside it.
	local function fixed_by(folder)
		--: is(folder, String)
		--: returns(Optional(String), Optional(String))
		local real, around = disk.realpath(folder) or folder, folder_of(folder)
		local real_around = (disk.realpath(around) or around) .. "/"
		if real_around:sub(1, #STORE) == STORE then return "it's managed by Nix", "its extensions are managed by Nix" end
		if not disk.can_write(around) then return "its folder can't be written to", "its extensions folder can't be written to" end
		if real:sub(1, #STORE) == STORE then return "it's managed by Nix", nil end
		if disk.is_link(folder) then return "it's a link to another folder", nil end
		return nil, nil
	end

	local function changing(arguments, told)
		--: is(arguments, List(String)); is(told, results.ResultCallback(Nothing))
		--: returns(results.Operation)
		return ask(arguments, true, function(result)
			if result.discriminator ~= "done" then return told(result) end
			told(results.success_without_value)
		end)
	end

	local marketplace = o.installation_marketplace

	local function find_updates(installed, told)
		--: is(installed, List(extensible.InstalledExtension)); is(told, results.ResultCallback(results.WithDataLosses(List(extensible.AvailableExtensionUpdate))))
		--: returns(results.Operation)
		local version = program_version()
		if not marketplace or not version then return results.deliver_later(tools, told, results.failed("the version of " .. called .. " can't be told")) end
		return marketplace.find_newer_fitting_versions(installed, version, told)
	end

	-- `--install-extension ID --force` takes the newest release, also where a pre-release is installed, so that one is asked for by name. The marketplace is only asked to find that out.
	local function update(id, told)
		--: is(id, String); is(told, results.ResultCallback(Nothing))
		--: returns(results.Operation)
		if not marketplace then return changing({ "--install-extension", id, "--force" }, told) end
		local steps = results.create_operation_sequence()
		steps.set_current_operation(ask({ "--list-extensions", "--show-versions" }, false, function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			for line in listed.value:gmatch("[^\r\n]+") do
				local there, version = line:match("^([^@]+)@(%S+)$")
				if there and version and there:lower() == id:lower() then
					local one = { extension_id = there, extension_name = there, extension_version = version, extension_about = nil, extension_folder = nil, also_removed_extension_ids = {}, extension_fixed = nil } --: is(one, extensible.InstalledExtension)
					return steps.set_current_operation(find_updates({ one }, function(found)
						if found.discriminator ~= "done" then return told(found) end
						local newer = found.value.value[1]
						local wanted = newer and newer.is_from_prerelease_channel and there .. "@prerelease" or there
						steps.set_current_operation(changing({ "--install-extension", wanted, "--force" }, told))
					end))
				end
			end
			told(results.failed("it isn't installed"))
		end))
		return steps.operation
	end

	local own = { program_id = o.relative.command_name, app_name = called, file_ending = "vsix", activation_notice = "Windows of " .. called .. " that are open now may need “Restart Extensions”.", file_notice = called .. " won't update it by itself.", list_extensions = function(told)
		local steps = results.create_operation_sequence()
		steps.set_current_operation(ask({ "--list-extensions", "--show-versions" }, false, function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			local all, by_id, arguments = {}, {}, {} --: is(all, List(extensible.InstalledExtension)); is(by_id, Map(String, extensible.InstalledExtension)); is(arguments, List(String))
			for line in listed.value:gmatch("[^\r\n]+") do
				local id, version = line:match("^(%w[%w-]*%.%w[%w._-]*)@(%S+)$")
				if id and version and not by_id[id:lower()] then
					local one = { extension_id = id, extension_name = id, extension_version = version, extension_about = nil, extension_folder = nil, also_removed_extension_ids = {}, extension_fixed = nil } --: is(one, extensible.InstalledExtension)
					all[#all + 1], by_id[id:lower()] = one, one
					arguments[#arguments + 1], arguments[#arguments + 2] = "--locate-extension", id
				end
			end
			local state = { extensions = all, installed_program_version = program_version(), program_fixed = nil } --: is(state, extensible.InstalledThere)
			if #all == 0 then return told(results.success_with_data_losses(state, {})) end
			steps.set_current_operation(ask(arguments, false, function(located)
				if located.discriminator ~= "done" then return told(located) end
				local losses, packs = {}, {} --: is(losses, List(results.DataLoss)); is(packs, Map(String, List(String)))
				for path in located.value:gmatch("[^\r\n]+") do
					local manifest = path:sub(1, 1) == "/" and manifests.read(disk.read_file(path .. "/package.json") or "", disk.read_file(path .. "/package.nls.json")) or nil
					local one = manifest and by_id[manifest.claimed_id:lower()]
					if manifest and one then
						local own_reason, reason_of_all = fixed_by(path)
						one.extension_name, one.extension_about, one.extension_folder, one.extension_fixed = manifest.claimed_name, manifest.claimed_about, path, own_reason
						state.program_fixed = state.program_fixed or reason_of_all
						packs[manifest.claimed_id:lower()] = manifest.brought_ids
					end
				end
				for _, one in ipairs(all) do
					if not one.extension_folder then
						losses[#losses + 1] = { lost_item_description = one.extension_id .. " in " .. called, reason = "its folder can't be read" }
						one.extension_fixed = "its folder can't be found"
					end
					local taken = { [one.extension_id:lower()] = true } --: is(taken, Set(String))
					local function take(id)
						--: is(id, String)
						--: returns()
						for _, other in ipairs(packs[id] or {}) do
							local found = by_id[other:lower()]
							if found and not taken[other:lower()] then
								taken[other:lower()] = true
								one.also_removed_extension_ids[#one.also_removed_extension_ids + 1] = found.extension_id
								take(other:lower())
							end
						end
					end
					take(one.extension_id:lower())
				end
				told(results.success_with_data_losses(state, losses))
			end))
		end))
		return steps.operation
	end, install_file = function(path, told) return changing({ "--install-extension", path, "--force" }, told) end, remove_extension = function(id, told) return changing({ "--uninstall-extension", id }, told) end,
		update_extension = update, find_extension_updates = marketplace and find_updates or nil, update_check_unavailable_reason = o.vscode_installation.update_check_obstacle, pack_extension = function(extension, path, told)
			local folder = extension.extension_folder
			if not folder then return results.deliver_later(tools, told, results.failed("its folder can't be found")) end
			return o.pack_folder(folder, path, told)
		end } --: is(own, extensible.ExtensibleProgram)
	return own
end

return M
