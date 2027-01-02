-- Reads an extension for GNOME Shell from the folder that it's in, which is the root of its ZIP file, as the same ExtensionPackage that the page of an extension for VS Code shows.
--
--   gnome_extension_package.read(folder, told) -> a Running. told: a GnomeExtensionPackage; it fails if the folder has no metadata.json that can be read
--   GnomeExtensionPackage: gnome_page_package: extensions.vscode_package's ExtensionPackage. gnome_page_metadata: extensions.gnome_extension_metadata's
--   gnome_extension_package.FILE_ENDING: of the ZIP files that extensions.gnome.org and `gnome-extensions pack` make
--: local folders = require("folders.folder")
local metadata = require("extensions.gnome_extension_metadata")
--: local manifests = require("extensions.vscode_manifest")
local packages = require("extensions.vscode_package")
local results = require("results")
local texts = require("unicode.text_operations")

local M = {}

--: GnomeExtensionPackage = { gnome_page_package = packages.ExtensionPackage, gnome_page_metadata = metadata.GnomeExtensionMetadata }

M.FILE_ENDING = "shell-extension.zip"
local MOST_METADATA_BYTES, MOST_README_BYTES = 2 ^ 20, 2 ^ 19

function M.read_gnome_extension_package(folder, told)
	--: is(folder, folders.Folder); is(told, results.ResultCallback(GnomeExtensionPackage))
	--: returns(results.Operation)
	local steps = results.create_operation_sequence()
	steps.set_current_operation(results.list_all_ignoring_data_losses(folder.list, function(listed)
		if listed.discriminator ~= "done" then return told(listed) end
		local metadata_file, readme = nil, nil --: is(metadata_file, Optional(folders.FileEntry)); is(readme, Optional(folders.FileEntry))
		for _, entry in ipairs(listed.value) do
			if entry.discriminator ~= "file" then continue end
			local name = texts.lowercase_ascii(entry.name)
			if entry.name == "metadata.json" then metadata_file = entry
			elseif name == "readme.md" or name == "readme.txt" or name == "readme" then readme = entry end
		end
		if not metadata_file then return told(results.failed("it has no metadata.json")) end
		steps.set_current_operation(metadata_file.file.read_part({ from_byte = 0, byte_count = MOST_METADATA_BYTES }, function(read)
			if read.discriminator ~= "done" then return told(read) end
			local own, why = metadata.parse_gnome_extension_metadata(read.value)
			if not own then return told(results.failed(why or "its metadata.json can't be read")) end
			local homepage = own.gnome_extension_homepage
			local manifest = { claimed_id = own.extension_uuid, claimed_name = own.gnome_extension_name, claimed_publisher = nil, claimed_version = own.gnome_extension_version or "unknown", claimed_about = own.gnome_extension_about,
				made_for_program_name = "GNOME Shell", made_for = table.concat(own.supported_shell_versions, ", "), claimed_license = nil, claimed_homepage = homepage, claimed_repository = nil, has_code = true,
				capability_descriptions = { "Runs its own code inside GNOME Shell with all your rights: it can see what you type, read, change and delete your files, start programs and use the network. Nothing confines it." },
				activation_descriptions = {}, contributions = {}, needed_ids = {}, brought_ids = {} } --: is(manifest, manifests.ExtensionManifest)
			local function assemble(readme_text)
				--: is(readme_text, Optional(String))
				--: returns()
				steps.set_current_operation(packages.assemble_extension_package(folder, manifest, readme_text, function(assembled)
					if assembled.discriminator ~= "done" then return told(assembled) end
					local package = { gnome_page_package = assembled.value, gnome_page_metadata = own } --: is(package, GnomeExtensionPackage)
					told(results.success(package))
				end))
			end
			local file = readme
			if not file then return assemble(nil) end
			steps.set_current_operation(file.file.read_part({ from_byte = 0, byte_count = MOST_README_BYTES }, function(readme_read)
				assemble(readme_read.discriminator == "done" and readme_read.value or nil)
			end))
		end))
	end))
	return steps.operation
end

return M
