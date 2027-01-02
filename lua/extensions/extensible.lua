-- A program that has extensions, also called add-ons or plugins: whoever has one can list and change what is installed in it. docs/extensions.md has the reasons, and which programs fit.
--
--   ExtensibleProgram:
--     program_id: by which it's the same one next time, such as "code". A program that keeps extensions in several places, such as one for each profile, is one of these for each. app_name: for people
--     file_ending: the ending of the files that install_file takes, such as "vsix". nil: none can be installed from a file
--     afterwards: a sentence that says what else it takes until a change counts, such as a restart. nil: nothing
--     file_notice: a sentence on what is different for an extension that was installed from a file. nil: nothing
--     list_extensions(told): what is installed there now, with a loss for each extension that couldn't be read. Not what comes with the program itself
--     install_file(path, told): installs the extension in this file, also over another version, newer or older. The program can add others that this one needs
--     remove_extension(id, told). It also removes what the extension `takes_along`
--     update_extension(id, told): the program itself fetches the newest version from where it gets its extensions, which can also be the one that is there
--     pack_extension(extension, path, told): writes what is installed into a new file at this path, which install_file takes
--     find_extension_updates(installed_extensions, told): which of these have a newer version that this program can run, asked of the marketplace that it gets its extensions from. That sends the
--       list to a server, so it's only called when the person asks for it or has turned checking on. nil: updates can't be found out, and update_check_unavailable_reason says why, as a
--       sentence without a period
--     Each is nil where the program can't. "done" says that the program didn't report a failure: whoever has to know what is installed by then lists again
--   AvailableExtensionUpdate: updatable_extension_id, as it was asked about. available_version. is_from_prerelease_channel: it was found among pre-releases, as the installed version is one.
--     extension_package_url: where its marketplace has the package; nil: the program fetches it itself
--   InstalledThere: extensions. installed_program_version: the version of the program that has them; nil: unknown. program_fixed: why nothing can be installed or changed there, as a clause ("its extensions are managed by Nix"); nil: as far as is known, it can. A folder that
--     isn't known before something is in it can still refuse
--   InstalledExtension: extension_id: unique in its program. extension_name, extension_about: as it describes itself. extension_version: nil if it doesn't say. extension_folder: where it is
--     takes_along: the ids of other installed extensions that are removed with it. extension_fixed: why this one can't be changed or removed ("it's managed by Nix"); nil: it can
local results = require("results")

--: local Running = results.Operation
--: local Nothing = results.NoValue
--: InstalledExtension = {
--:   extension_id = String,
--:   extension_name = String,
--:   extension_version = Optional(String),
--:   extension_about = Optional(String),
--:   extension_folder = Optional(String),
--:   also_removed_extension_ids = List(String),
--:   extension_fixed = Optional(String),
--: }
--: AvailableExtensionUpdate = {
--:   updatable_extension_id = String,
--:   available_version = String,
--:   is_from_prerelease_channel = Boolean,
--:   extension_package_url = Optional(String),
--: }
--: InstalledThere = {
--:   extensions = List(InstalledExtension),
--:   installed_program_version = Optional(String),
--:   program_fixed = Optional(String),
--: }
local ExtensibleProgram = {} --: is_interface(ExtensibleProgram)
ExtensibleProgram.program_id = {} --: is_interface_field(ExtensibleProgram.program_id, String)
ExtensibleProgram.app_name = {} --: is_interface_field(ExtensibleProgram.app_name, String)
ExtensibleProgram.file_ending = {} --: is_interface_field(ExtensibleProgram.file_ending, Optional(String))
ExtensibleProgram.activation_notice = {} --: is_interface_field(ExtensibleProgram.activation_notice, Optional(String))
ExtensibleProgram.file_notice = {} --: is_interface_field(ExtensibleProgram.file_notice, Optional(String))
function ExtensibleProgram.list_extensions(on_extensions_listed)
	--: is(on_extensions_listed, results.ResultCallback(results.WithDataLosses(InstalledThere)))
	--: returns(Running)
end
ExtensibleProgram.install_file = {} --: is_interface_field(ExtensibleProgram.install_file, Optional(Function({ String, results.ResultCallback(Nothing) }, { Running })))
ExtensibleProgram.remove_extension = {} --: is_interface_field(ExtensibleProgram.remove_extension, Optional(Function({ String, results.ResultCallback(Nothing) }, { Running })))
ExtensibleProgram.update_extension = {} --: is_interface_field(ExtensibleProgram.update_extension, Optional(Function({ String, results.ResultCallback(Nothing) }, { Running })))
ExtensibleProgram.pack_extension = {} --: is_interface_field(ExtensibleProgram.pack_extension, Optional(Function({ InstalledExtension, String, results.ResultCallback(Nothing) }, { Running })))

ExtensibleProgram.find_extension_updates = {} --: is_interface_field(ExtensibleProgram.find_extension_updates, Optional(Function({ List(InstalledExtension), results.ResultCallback(results.WithDataLosses(List(AvailableExtensionUpdate))) }, { Running })))
ExtensibleProgram.update_check_unavailable_reason = {} --: is_interface_field(ExtensibleProgram.update_check_unavailable_reason, Optional(String))

local extensible_program_function_effects = {
	[ExtensibleProgram.list_extensions] = { changes_nothing_observable = true },
	[ExtensibleProgram.install_file] = { is_safe_to_repeat = true },
	[ExtensibleProgram.remove_extension] = { destroys_irrecoverably = true },
}
--: is(extensible_program_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return { ExtensibleProgram = ExtensibleProgram, extensible_program_function_effects = extensible_program_function_effects }
