-- extensions/ and pdog.changing_extensions: what a manifest says, undoing what was changed in another program, and looking for and installing updates, against made-up programs and marketplaces.
local archive_readers = require("pdog.startup.archive_readers")
local archive_writers = require("pdog.startup.archive_writers")
local changing = require("pdog.changing_extensions")
local composition = require("pdog.startup.extensions")
local local_opener = require("pdog.local_opener")
local neighbors = require("pdog_tests.neighbors")
local listed = require("extensions.listed_extensions")
local gnome_packages = require("extensions.gnome_extension_package")
local gnome_shell = require("extensions.gnome_shell_extensions")
local gnome_website = require("extensions.gnome_website_marketplace")
local manifests = require("extensions.vscode_manifest")
local urls = require("net.urls")
local vscode_gallery = require("extensions.vscode_gallery_marketplace")
local vscode_installation = require("extensions.vscode_installation")
local vscode_versions = require("extensions.vscode_extension_versions")
local results = require("results")
local support = ...
local eq = support.eq

local T = {}

function T.a_manifest_with_translations()
	local own = assert(manifests.read([[{"name":"harbor","displayName":"%title%","publisher":"made-up","version":"1.2.0","engines":{"vscode":"^1.60.0"},"main":"a.js",
		"contributes":{"commands":[{"command":"harbor.open","title":"Open"}]},"extensionPack":["made-up.other"]}]], [[{"title":"Harbor tools"}]]))
	eq(own.claimed_id, "made-up.harbor")
	eq(own.claimed_name, "Harbor tools")
	eq(own.has_code, true)
	eq(own.contributions[1].point_count, 1)
	eq(own.brought_ids[1], "made-up.other")
end

function T.a_manifest_that_is_none()
	local own, why = manifests.read("{ this is not json", nil)
	eq(own, nil)
	eq(type(why), "string")
	eq(manifests.read([[{"name":"harbor"}]], nil), nil)
end

-- A program whose extensions are a table, and whose packages are files with "id version" in them.
local function made_up(files, fixed)
	local own, there = { said = nil }, {}
	local tools = { now_ms = function() return 0 end, schedule = function() end }
	local running = { cancel = function() end }
	local function finish(told)
		told(own.said and results.failed(own.said) or results.success_without_value)
		return running
	end
	own.there = there
	own.program = { program_id = "made-up", app_name = "Made-up", file_ending = "pkg", activation_notice = nil, file_notice = nil, list_extensions = function(told)
		local all = {}
		for id, version in pairs(there) do all[#all + 1] = { extension_id = id, extension_name = id, extension_version = version, extension_about = nil, extension_folder = nil, also_removed_extension_ids = {}, extension_fixed = fixed } end
		told(results.success_with_data_losses({ extensions = all, program_fixed = nil }, {}))
		return running
	end, install_file = function(path, told)
		local id, version = files.read_file(path):match("^(%S+) (%S+)$")
		if not own.said then there[id] = version end
		return finish(told)
	end, remove_extension = function(id, told)
		if not own.said then there[id] = nil end
		return finish(told)
	end, update_extension = nil, pack_extension = function(extension, path, told)
		assert(files.replace_file_without_sync(path, extension.extension_id .. " " .. extension.extension_version))
		told(results.success_without_value)
		return running
	end }
	own.listed = listed(tools, { own.program })
	return own
end

local function trial(fixed, run)
	local directory, files = support.directory(), support.files.get_file_system()
	local own = made_up(files, fixed)
	local function changes()
		return changing.new({ listed_extensions = own.listed, extensible_programs = { own.program }, packages_folder = directory.path .. "/kept", package_files = files, copy_package = function(file, path, told)
			assert(files.replace_file_without_sync(path, file))
			told(results.success_without_value)
		end })
	end
	local function install(version)
		local change, why
		changes().install_from(own.program, "a.b " .. version, { claimed_id = "a.b", claimed_name = "B", claimed_version = version }, function(...) change, why = ... end)
		return change, why
	end
	-- Undoes or redoes it as after a restart: from what was kept.
	local function again(change, how)
		local why = "it wasn't called"
		assert(changes().change_again(change.kept()))[how](function(said) why = said end)
		return why
	end
	local ok, trouble = xpcall(function() run(own, install, again, changes) end, support.traceback)
	directory.remove()
	if not ok then error(trouble, 0) end
end

function T.a_newer_version_is_undone()
	trial(nil, function(own, install, again)
		assert(install("1"))
		local change = assert(install("2"))
		eq(own.there["a.b"], "2")
		eq(again(change, "back"), nil)
		eq(own.there["a.b"], "1")
	end)
end

function T.uninstalling_is_undone_and_redone()
	trial(nil, function(own, install, _, changes)
		install("1")
		local change
		changes().uninstall_from(own.program, { extension_id = "a.b", extension_name = "B", also_removed_extension_ids = {} }, function(done) change = done end)
		eq(own.there["a.b"], nil)
		local why
		change.back(function(said) why = said end)
		eq(why, nil)
		eq(own.there["a.b"], "1")
		change.forth(function(said) why = said end)
		eq(why, nil)
		eq(own.there["a.b"], nil)
	end)
end

function T.what_somebody_changed_since_stays()
	trial(nil, function(own, install, again)
		local change = assert(install("1"))
		own.there["a.b"] = "3"
		eq(again(change, "back"), "Version 3 is installed there now.")
		eq(own.there["a.b"], "3")
	end)
end

function T.a_program_that_refuses()
	trial(nil, function(own, install)
		own.said = "no"
		local change, why = install("1")
		eq(change, nil)
		eq(why, "Can't install “B” in Made-up: no.")
	end)
end

function T.one_that_is_managed_elsewhere()
	trial("it's managed by Nix", function(own, install)
		own.there["a.b"] = "1"
		local change, why = install("2")
		eq(change, nil)
		eq(why, "Can't install “B” in Made-up: it's managed by Nix.")
		eq(own.there["a.b"], "1")
	end)
end

-- Updates --------------------------------------------------------------------------------------------------------------------

function T.which_versions_of_vs_code_run_an_extension()
	local runs = vscode_versions.can_program_run_engine_range
	eq(runs("^1.60.0", "1.60.0"), true)
	eq(runs("^1.60.0", "1.59.9"), false)
	eq(runs("^1.60.0", "2.0.0"), false)
	eq(runs("1.60.0", "1.60.1"), false)
	eq(runs(">=1.60.0", "2.0.0"), true)
	eq(runs("*", "1.0.0"), true)
	eq(runs("^x.x.0", "1.60.0"), false)
	eq(vscode_versions.compare_extension_versions("1.10.0", "1.9.0"), 1)
	eq(vscode_versions.compare_extension_versions("1.0.0-beta", "1.0.0"), -1)
	eq(vscode_versions.compare_extension_versions("7", "1.0.0"), nil)
end

-- What a marketplace's server answers, in place of net.url_fetcher. answer(request) -> status, body
local function made_up_url_fetcher(answer)
	return { request_url = function(request, handlers)
		local status, body = answer(request)
		handlers.on_response_head(request.url, { status = status })
		handlers.on_response_bytes(body)
		handlers.on_ended(nil)
		return { cancel = function() end }
	end }
end
local function installed(id, version) return { extension_id = id, extension_name = id, extension_version = version, also_removed_extension_ids = {} } end

function T.a_vs_code_gallery_only_offers_what_the_program_can_run()
	local function version(number, engine, is_prerelease, platform)
		return ('{"version":"%s",%s"properties":[{"key":"Microsoft.VisualStudio.Code.Engine","value":"%s"},{"key":"Microsoft.VisualStudio.Code.PreRelease","value":"%s"}]}')
			:format(number, platform and '"targetPlatform":"' .. platform .. '",' or "", engine, tostring(is_prerelease))
	end
	local all = table.concat({ version("3.0.0", "^1.90.0", false), version("2.5.0", "^1.60.0", true), version("2.1.0", "^1.60.0", false, "win32-x64"), version("2.0.0", "^1.60.0", false) }, ",")
	local marketplace = vscode_gallery.create_vscode_gallery_marketplace({ gallery_display_name = "Made-up gallery", queried_gallery_url = assert(urls.parse_url("https://gallery.invalid/api")),
		program_target_platform = "linux-x64", gallery_url_fetcher = made_up_url_fetcher(function()
			return 200, '{"results":[{"extensions":[{"publisher":{"publisherName":"a"},"extensionName":"b","versions":[' .. all .. ']}]}]}'
		end) })
	local found
	marketplace.find_newer_fitting_versions({ installed("a.b", "1.0.0"), installed("a.gone", "1.0.0") }, "1.70.0", function(result) found = result end)
	eq(found.value.value[1].available_version, "2.0.0")
	eq(#found.value.value, 1)
	eq(found.value.data_losses[1].lost_item_description, "a.gone")
end

function T.a_vs_code_gallery_that_breaks_off_can_be_asked_again()
	local marketplace = vscode_gallery.create_vscode_gallery_marketplace({ gallery_display_name = "Made-up gallery", queried_gallery_url = assert(urls.parse_url("https://gallery.invalid/api")),
		program_target_platform = "linux-x64", gallery_url_fetcher = { request_url = function(_, handlers)
			-- As net.url_fetcher ends a POST whose connection broke.
			handlers.on_ended({ discriminator = "unclear", error_message = "the connection broke" })
			return { cancel = function() end }
		end } })
	local found
	marketplace.find_newer_fitting_versions({ installed("a.b", "1.0.0") }, "1.70.0", function(result) found = result end)
	eq(found.discriminator, "not now")
end

function T.the_gnome_website_only_offers_uploads_for_this_shell()
	local marketplace = gnome_website.create_gnome_website_marketplace({ website_url = assert(urls.parse_url("https://site.invalid")), website_url_fetcher = made_up_url_fetcher(function(request)
		if request.url.query:find("uuid=gone", 1, true) then return 404, "" end
		return 200, '{"shell_version_map":{"47":{"pk":900,"version":5},"48":{"pk":901,"version":6}}}'
	end) })
	local function find(shell_version)
		local found
		marketplace.find_newer_fitting_versions({ installed("one@made-up", "4"), installed("gone@made-up", "4") }, shell_version, function(result) found = result end)
		return found.value.value, found.value.data_losses
	end
	local updates, losses = find("47.2")
	eq(updates[1].available_version, "5")
	eq(updates[1].extension_package_url, "https://site.invalid/download-extension/one@made-up.shell-extension.zip?version_tag=900")
	eq(losses[1].lost_item_description, "gone@made-up")
	eq(#find("46.0"), 0)
end

function T.microsofts_marketplace_is_never_asked()
	local directory, files = support.directory(), support.files.get_file_system()
	local function read(command_name, gallery, environment)
		local root = directory.path .. "/" .. command_name
		assert(files.create_private_directories(root .. "/resources/app"))
		assert(files.replace_file_without_sync(root .. "/resources/app/product.json", ('{"applicationName":"%s","extensionsGallery":{"serviceUrl":"%s"}}'):format(command_name, gallery)))
		return vscode_installation.read_vscode_installation(root .. "/bin/" .. command_name, command_name, files, function(name) return (environment or {})[name] end)
	end
	local ok, trouble = xpcall(function()
		for _, host in ipairs({ "marketplace.visualstudio.com", "Marketplace.VisualStudio.com", "x.gallery.vsassets.io", "marketplace.visualstudio.com." }) do
			local of_microsoft = read("code", "https://" .. host .. "/_apis/public/gallery")
			eq(of_microsoft.installation_gallery_url, nil, host)
			eq(of_microsoft.update_check_obstacle, "Microsoft's terms forbid asking its marketplace", host)
		end
		eq(read("codium", "https://open-vsx.org/vscode/gallery").installation_gallery_url.host, "open-vsx.org")
		eq(read("codium", "https://open-vsx.org/vscode/gallery", { VSCODE_GALLERY_SERVICE_URL = "https://marketplace.visualstudio.com/_apis/public/gallery" }).installation_gallery_url, nil)
		eq(read("codium", "http://open-vsx.org/vscode/gallery").installation_gallery_url, nil)
	end, support.traceback)
	directory.remove()
	if not ok then error(trouble, 0) end
end

-- GNOME Shell's extensions in a made-up home folder, with a made-up shell and website. A package is a file with the name of one of `packages`, each the files in it.
local function gnome_trial(run)
	local directory, files = support.directory(), support.files.get_file_system()
	local user_folder = directory.path .. "/data/gnome-shell/extensions"
	local waiting = {}
	local tools = { now_ms = function() return 0 end, schedule = function(task, at) waiting[task] = at end }
	local function go()
		while true do
			local due
			for task, at in pairs(waiting) do if at <= 0 then due = task end end
			if not due then return end
			waiting[due] = nil
			due()
		end
	end
	local function metadata(version, shells, uuid)
		return ('{"uuid":"%s","name":"Made up","version":%d,"shell-version":["%s"]}'):format(uuid or "one@made-up", version, shells or "47")
	end
	local own = { offered = nil, files = files, user_folder = user_folder, directory = directory.path }
	own.packages = {
		first = { ["metadata.json"] = metadata(1), ["extension.js"] = "// 1" },
		second = { ["metadata.json"] = metadata(2), ["extension.js"] = "// 2" },
		["for another shell"] = { ["metadata.json"] = metadata(2, "99"), ["extension.js"] = "// 2" },
		["of another extension"] = { ["metadata.json"] = metadata(2, "47", "two@made-up"), ["extension.js"] = "// 2" },
		["without code"] = { ["metadata.json"] = metadata(2) },
		["with no metadata"] = { ["extension.js"] = "// 2" },
	}
	local function write(path, bytes, told)
		assert(files.replace_file_without_sync(path, bytes))
		told(results.success_without_value)
		return { cancel = function() end }
	end
	local shell = { name = "gnome-shell", run = function(_, _, _, listener)
		listener.on_output("GNOME Shell 47.2\n")
		listener.on_exit({ process_exit_code = 0 })
		return { stop = function() end }
	end }
	local function remove_all(path)
		for _, entry in ipairs(files.list_directory(path) or {}) do
			local inside = path .. "/" .. entry.name
			if files.find_file_type(inside) == "dir" then remove_all(inside) else assert(files.remove_file_or_link(inside)) end
		end
		assert(files.remove_empty_directory(path))
	end
	local program = gnome_shell.create_gnome_shell_extensions({ gnome_shell_command = shell, command_working_directory = {}, handed_environment = {}, command_event_loop = tools, disk_files = files,
		user_extensions_folder = user_folder, staged_updates_folder = directory.path .. "/data/gnome-shell/extension-updates", system_extensions_folders = {},
		unpack_extension_package = function(path, destination, told)
			local package = own.packages[files.read_file(path)]
			assert(files.create_private_directories(destination))
			if not package then return write(destination .. "/half", "", function() told(results.failed("the file is damaged")) end) end
			for name, content in pairs(package) do assert(files.replace_file_without_sync(destination .. "/" .. name, content)) end
			told(results.success_without_value)
			return { cancel = function() end }
		end,
		remove_folder_with_contents = function(path, told)
			remove_all(path)
			told(results.success_without_value)
			return { cancel = function() end }
		end,
		pack_folder = function() end, write_new_file = write,
		gnome_marketplace = { marketplace_name = "made-up website", find_newer_fitting_versions = function(all, _, told)
			local updates = {}
			for _, one in ipairs(all) do
				if own.offered and one.extension_version == "1" then updates[#updates + 1] = { updatable_extension_id = one.extension_id, available_version = "2", is_from_prerelease_channel = false } end
			end
			told(results.success_with_data_losses(updates, {}))
			return { cancel = function() end }
		end, download_extension_package = function(_, told)
			told(results.success(own.offered))
			return { cancel = function() end }
		end } })
	own.program = program
	-- Runs an operation of the program, and gives its result.
	function own.result(start)
		local result
		start(function(given) result = given end)
		go()
		return assert(result, "no result")
	end
	function own.version()
		local all = own.result(program.list_extensions).value.value.extensions
		return all[1] and all[1].extension_version, #all
	end
	function own.install(name)
		local path = directory.path .. "/package"
		assert(files.replace_file_without_sync(path, name))
		return own.result(function(told) return program.install_file(path, told) end)
	end
	-- No folder of a new or an old version is left beside the extensions folder.
	function own.expect_no_leftovers()
		for _, entry in ipairs(files.list_directory(directory.path .. "/data/gnome-shell") or {}) do
			assert(entry.name == "extensions" or entry.name == "extension-updates", "left behind: " .. entry.name)
		end
	end
	local ok, trouble = xpcall(function() run(own, go) end, support.traceback)
	directory.remove()
	if not ok then error(trouble, 0) end
end

function T.a_gnome_shell_extension_is_updated_and_removed()
	gnome_trial(function(own)
		local installed_first = own.install("first")
		eq(installed_first.discriminator, "done", installed_first.error_message)
		eq(own.version(), "1")
		-- What the shell had waiting for the next login is dropped, so that it doesn't replace what was just installed.
		local staged = own.directory .. "/data/gnome-shell/extension-updates/one@made-up"
		assert(own.files.create_private_directories(staged))
		own.offered = "second"
		eq(own.result(function(told) return own.program.update_extension("one@made-up", told) end).discriminator, "done")
		eq(own.version(), "2")
		eq(own.files.is_path_free(staged), true)
		own.expect_no_leftovers()
		eq(own.result(function(told) return own.program.remove_extension("one@made-up", told) end).discriminator, "done")
		eq(own.version(), nil)
		own.expect_no_leftovers()
	end)
end

function T.a_gnome_shell_update_that_can_not_be_used_leaves_the_installed_version()
	gnome_trial(function(own)
		own.install("first")
		for _, name in ipairs({ "for another shell", "of another extension", "without code", "with no metadata", "not a package" }) do
			own.offered = name
			eq(own.result(function(told) return own.program.update_extension("one@made-up", told) end).discriminator, "failed", name)
			local version, count = own.version()
			eq(version, "1", name)
			eq(count, 1, name)
			eq(own.files.read_file(own.user_folder .. "/one@made-up/extension.js"), "// 1", name)
			own.expect_no_leftovers()
		end
	end)
end

function T.a_check_for_updates_marks_the_list_and_is_kept()
	gnome_trial(function(own, go)
		own.install("first")
		own.offered = "second"
		local record
		local storage = { read_update_record = function() return record end, write_update_record = function(text) record = text end }
		local tools = { now_ms = function() return 0 end, schedule = function(task) task() end }
		local known = listed(tools, { own.program }, storage, function() return 1000 end)
		eq(known.last_extension_update_check_unix_seconds(), nil)
		local count
		known.check_for_extension_updates(function(result) count = result.value.value.available_update_count end)
		go()
		eq(count, 1)
		local again = listed(tools, { own.program }, storage, function() return 2000 end)
		eq(again.last_extension_update_check_unix_seconds(), 1000)
		local function marked_version(of)
			local marked
			of.rows_of_all.list(function(result)
				for _, row in ipairs(result.value.items) do
					for _, one in ipairs(row.properties) do if one.name == "available_update" then marked = one.text end end
				end
			end)
			go()
			return marked
		end
		eq(marked_version(again), "2")
		eq(own.result(function(told) return own.program.update_extension("one@made-up", told) end).discriminator, "done")
		eq(marked_version(again), "Up to date")
		-- A check that finds nothing newer says so, and one that was never made says that.
		again.check_for_extension_updates(function() end)
		go()
		eq(marked_version(again), "Up to date")
		record = nil
		eq(marked_version(listed(tools, { own.program }, storage, function() return 3000 end)), "Not checked")
	end)
end

-- The composition root, with made-up programs and no network: what it builds itself, such as packing and unpacking, and what it says.
function T.the_composition_root_puts_gnome_shell_extensions_together()
	local world = neighbors.new(support)
	local home, files = world.directory().path, support.files.get_file_system()
	local extensions_folder = home .. "/data/gnome-shell/extensions"
	local function put(path, content)
		assert(files.create_private_directories(path:match("^(.*)/")))
		assert(files.replace_file_without_sync(path, content))
	end
	put(home .. "/source/metadata.json", '{"uuid":"one@made-up","name":"Made up","version":1,"shell-version":["47"]}')
	put(home .. "/source/extension.js", "// made up")
	put(home .. "/source/icons/one.svg", "<svg/>")
	local shell = { name = "gnome-shell", run = function(_, _, _, listener)
		world.tools.schedule(function()
			listener.on_output("GNOME Shell 47.2\n")
			listener.on_exit({ process_exit_code = 0 })
		end, world.tools.now_ms())
		return { stop = function() end }
	end }
	local environment = { XDG_DATA_HOME = home .. "/data", XDG_DATA_DIRS = home .. "/nothing" }
	local said = {}
	local memory, now_unix_seconds = world.memory, world.tools.now_unix_seconds
	local opener = local_opener({ at = world.folder, home = home, tools = world.tools, formats = archive_readers(world.tools, now_unix_seconds, memory, nil), kind = files.find_file_type, place = function() end })
	local started = composition.start({}, { open_archive = opener.open_inside, folder_on_disk = world.folder, new_archives = archive_writers(world.tools, now_unix_seconds, memory, nil), person_home = home,
		shows_at = function() end, address_on_disk = function(path) return path end, asks_person = function() end, tells_person = function(text) said[#said + 1] = text end, is_daily_update_check_on = function() return false end },
		files, world.tools, function() return home .. "/state" end, function(name) return environment[name] end,
		{ list_search_path_folders = function() return { "/made-up" } end, get_program_state = function(path) return path == "/made-up/gnome-shell" and "runs" or "missing" end },
		function() return { create_path_capability = function() return {} end, open = function() return shell end } end,
		{ dependencies = world.tools, create_tls_connector = function() return nil, "there is none in this test" end }, now_unix_seconds, "x86_64", true)
	local program = started.extensions_here.found_programs[1]
	eq(program.program_id, "gnome-shell")
	local function result_of(start)
		local result
		start(function(given) result = given end)
		world.run(function() return result ~= nil end)
		return result
	end
	local function succeeds(start)
		local result = result_of(start)
		eq(result.discriminator, "done", result.error_message)
		return result.value
	end
	local function installed_there() return succeeds(program.list_extensions).value.extensions end

	-- What the page of a package shows is read from it.
	local shown = succeeds(function(told) return gnome_packages.read_gnome_extension_package(world.folder(home .. "/source"), told) end)
	eq(shown.gnome_page_package.package_manifest.claimed_name, "Made up")
	eq(shown.gnome_page_metadata.supported_shell_versions[1], "47")

	local package = home .. "/made-up.shell-extension.zip"
	succeeds(function(told) return program.pack_extension({ extension_id = "one@made-up", extension_folder = home .. "/source" }, package, told) end)
	succeeds(function(told) return program.install_file(package, told) end)
	eq(installed_there()[1].extension_id, "one@made-up")
	eq(files.read_file(extensions_folder .. "/one@made-up/icons/one.svg"), "<svg/>")
	-- Over an installed one, the two folders change places, and the old one goes.
	succeeds(function(told) return program.install_file(package, told) end)
	eq(#installed_there(), 1)

	local action = started.extension_list_actions(composition.AT)[1]
	eq(action.id, "check_extension_updates")
	eq(#started.extension_list_actions("elsewhere"), 0)
	action.run()
	world.run(function() return #said >= 2 end)
	eq(said[2]:match("^Can't check ") ~= nil, true, said[2])

	succeeds(function(told) return program.remove_extension("one@made-up", told) end)
	eq(#installed_there(), 0)
	eq(files.is_path_free(extensions_folder .. "/one@made-up"), true)
	for _, entry in ipairs(files.list_directory(home .. "/data/gnome-shell")) do eq(entry.name, "extensions") end
	world.close()
end

return T
