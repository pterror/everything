-- Shows an extension of another program as a page: a .vsix file, a .shell-extension.zip file of GNOME Shell, or a row of the list of installed extensions (extensions.listed_extensions). The page is made as Markdown, which the Way for
-- documents displays, as for installed software. What is in an extension comes from a stranger: only its readme can have a form of its own, and it comes last, below a heading that says so.
--
--   extension.new(disk_addresses, here, document, list_at) -> { of_files, of_rows }: two Ways. document: pdog.viewers.document's. list_at: the address of the list
--     here: ExtensionsHere:
--       found_programs: the programs on this computer, of extensions.extensible. known_extensions: what is installed in them. changes_extensions: installs and uninstalls
--       open_package(at, told): the file at this address, and what is in it as a folder. open_installed(path) -> the folder of an installed extension
--       show_address(at, name): opens what is there. address_of_path(path)
--     of_files: with "Install…" and "Uninstall…" for the apps that take the file's format, which name the app and ask first. "Install…" isn't offered for a GNOME Shell extension that the
--       installed shell wouldn't load. What each app has is asked when the file is opened, by running its command
--
-- A link of the page is "?files", or "?path=" and a path: neither is a file seen from the page. Other links without a scheme are the readme's, and lead to a file of the extension.
local changing = require("pdog.changing_extensions")
local changes = require("object_store.change_tracking")
local doing = require("pdog.undoable_actions")
local extensible = require("extensions.extensible")
local files = require("files.file")
local folders = require("folders.folder")
local invoking = require("actions.action")
local kinds = require("files.file_categories")
local links = require("pdog.link_targets")
local listed = require("extensions.listed_extensions")
local packages = require("extensions.vscode_package")
local gnome_packages = require("extensions.gnome_extension_package")
local gnome_metadata = require("extensions.gnome_extension_metadata")
local percent = require("web.percent_encoding")
local results = require("results")
local thing = require("pdog.resource")
local things = require("ui.page_description")
local way = require("pdog.viewer")
--: local disk = require("pdog.disk")

--: local Extensible = extensible.ExtensibleProgram
--: OpenedPackage = { package_file = files.File, package_inside = folders.Folder }
--: ExtensionsHere = {
--:   found_programs = List(Extensible),
--:   known_extensions = listed.ExtensionsOfAll,
--:   changes_extensions = changing.ChangingExtensions,
--:   open_package = Function({ String, results.ResultCallback(OpenedPackage) }, { results.Operation }),
--:   open_installed = Function({ String }, { folders.Folder }),
--:   show_address = Function({ String, String }, {}),
--:   address_of_path = Function({ String }, { String }),
--: }
--: is_data_type(ExtensionsHere)
--: ExtensionWays = { of_files = way.Viewer, of_rows = way.Viewer }
-- What a page is about. contents_at: the address of the folder with the extension's files.
-- package_file_ending: of the files that the programs for this extension install. shell_versions_it_loads_in: of one for GNOME Shell.
--: ShownExtension = { shown_package = packages.ExtensionPackage, contents_at = Optional(String), from_file = Optional(files.File), package_file_ending = String, shell_versions_it_loads_in = Optional(List(String)) }

local M = {}

local PATH, FILES = "?path=", "?files"
local ROW = "search.item_list.Row"
local ENDING = "vsix"
local MOST_COMPILED = 20

-- Markdown's own signs in a text that is none, on one line.
local function plain(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("[\\`*_{}%[%]<>#|~&!]", "\\%0"):gsub("%s+", " "))
end
-- A web address as it is, but only one that a browser opens.
local function linked(address)
	--: is(address, String)
	--: returns(String)
	local short = address:match("^git%+(https://.*)$") or address
	if not short:find("^https?://[^%s<>()\"\\]+$") then return plain(address) end
	return "[" .. plain(short) .. "](" .. short .. ")"
end

local function write(own, written, folder)
	--: is(own, packages.ExtensionPackage); is(written, Function({ String, OneOf(String, Number) }, { String })); is(folder, Optional(String))
	--: returns(String)
	local manifest = own.package_manifest
	local out = { "# " .. plain(manifest.claimed_name), "" } --: is(out, List(String))
	local about = manifest.claimed_about
	if about then out[#out + 1], out[#out + 2] = plain(about), "" end
	out[#out + 1], out[#out + 2] = "| | |", "|---|---|"
	local function fact(label, value)
		--: is(label, String); is(value, Optional(String))
		--: returns()
		if value then out[#out + 1] = "| " .. label .. " | " .. value .. " |" end
	end
	local engine, license, homepage, repository = manifest.made_for, manifest.claimed_license, manifest.claimed_homepage, manifest.claimed_repository
	fact("Version", plain(manifest.claimed_version))
	local publisher = manifest.claimed_publisher
	fact("Publisher", publisher and plain(publisher) .. " (as the extension says, not verified)")
	fact("ID", plain(manifest.claimed_id))
	fact("For " .. manifest.made_for_program_name, engine and plain(engine))
	fact("License", license and plain(license))
	fact("Website", homepage and linked(homepage))
	fact("Source code", repository and linked(repository))
	fact("Folder", folder and "[" .. plain(folder) .. "](" .. PATH .. folder:gsub("[^%w/._~-]", function(one) return ("%%%02X"):format(one:byte() or 0) end) .. ")")
	local function section(title, lines)
		--: is(title, String); is(lines, List(String))
		--: returns()
		if #lines == 0 then return end
		out[#out + 1], out[#out + 2], out[#out + 3] = "", title, ""
		for _, line in ipairs(lines) do out[#out + 1] = "- " .. line end
	end
	local function all_plain(lines)
		--: is(lines, List(String))
		--: returns(List(String))
		local all = {} --: is(all, List(String))
		for i, line in ipairs(lines) do all[i] = plain(line) end
		return all
	end
	section("## What it can do", all_plain(manifest.capability_descriptions))
	section("## When its code starts", all_plain(manifest.activation_descriptions))
	if #manifest.contributions > 0 then out[#out + 1], out[#out + 2] = "", "## What it adds" end
	for _, one in ipairs(manifest.contributions) do
		local items = all_plain(one.point_items)
		if one.point_count > #items then items[#items + 1] = written("count", one.point_count - #items) .. " more" end
		section("### " .. plain(one.point_label) .. " (" .. one.point_count .. ")", items)
	end
	local inside = { "[Show files](" .. FILES .. "): " .. (own.is_all_counted and "" or "more than ") .. own.file_count .. (own.file_count == 1 and " file, " or " files, ") .. written("size_bytes", own.content_bytes) } --: is(inside, List(String))
	for i, path in ipairs(own.compiled_files) do
		if i > MOST_COMPILED then
			inside[#inside + 1] = "And " .. #own.compiled_files - MOST_COMPILED .. " more compiled programs or libraries"
			break
		end
		inside[#inside + 1] = "Compiled program or library: " .. plain(path)
	end
	section("## Files", inside)
	local readme = own.readme_text
	if readme then out[#out + 1], out[#out + 2], out[#out + 3], out[#out + 4] = "", "## Readme of the extension", "", readme end
	return table.concat(out, "\n") .. "\n"
end

function M.new(disk_addresses, here, document, list_at)
	--: is(disk_addresses, disk.DiskAddresses); is(here, ExtensionsHere); is(document, way.Viewer); is(list_at, String)
	--: returns(ExtensionWays)
	local known, programs = here.known_extensions, here.found_programs

	local function installed_in(program, id)
		--: is(program, Extensible); is(id, String)
		--: returns(Optional(extensible.InstalledExtension))
		local there = known.known_in(program)
		for _, one in ipairs(there and there.extensions or {}) do if one.extension_id:lower() == id:lower() then return one end end
		return nil
	end

	-- look(told): reads what is shown, again each time. gone: what is said when it's no longer there.
	local function show(around, look, gone, told)
		--: is(around, way.ViewerContext); is(look, Function({ results.ResultCallback(ShownExtension) }, {})); is(gone, String); is(told, Function({ Optional(way.View), String }, {}))
		--: returns()
		local shown, text, is_gone, is_closed = nil, "", false, false --: is(shown, Optional(ShownExtension)); is(text, String)
		local noted, is_changing = changes.create_change_log(), false
		local troubles = {} --: is(troubles, Map(String, String))
		local written = around.written
		local function value_of(name, value)
			--: is(name, String); is(value, OneOf(String, Number))
			--: returns(String)
			return written and written(name, value) or tostring(value)
		end
		local function read(done)
			--: is(done, Function({ Optional(String) }, {}))
			--: returns()
			look(function(found)
				if is_closed then return end
				if found.discriminator == "done" then
					local own = found.value
					local folder = not own.from_file and own.contents_at and disk_addresses.path_from_address(own.contents_at) or nil
					shown, text, is_gone = own, write(own.shown_package, value_of, folder), false
					noted:record_change("installed")
					return done(nil)
				end
				is_gone = true
				done(results.error_message_from_result(found))
			end)
		end

		local function follow_link(address)
			--: is(address, String)
			--: returns()
			local path, inside_at = address:match("^%?path=(.*)$"), shown and shown.contents_at
			if path then
				local decoded = percent.decode(path)
				return here.show_address(here.address_of_path(decoded), decoded:match("[^/]+$") or decoded)
			end
			if address == FILES then
				if inside_at then here.show_address(inside_at, around.resource.name) end
				return
			end
			if links.is_web(address) then
				local follow = around.follow_link
				if follow then follow(address) end
				return
			end
			local names = links.names(address)
			if not names or not inside_at or #names == 0 then return end
			local at = inside_at
			for _, name in ipairs(names) do
				if name == ".." then return around.show_message("The link's target isn't in the extension.") end
				at = thing.in_folder(around.resource_client, at, name)
			end
			around.resource_client.find_resource(at, function(found)
				if is_closed then return end
				if found.discriminator ~= "done" then return around.show_message("The link's target isn't in the extension.") end
				here.show_address(at, names[#names] or "")
			end)
		end

		-- Installing and uninstalling -----------------------------------------------------------------------

		local function done(change, why)
			is_changing = false
			noted:record_change("installed")
			if change then around.did(change) end
			around.show_message(why ~= "" and why or changing.said_after(change))
		end
		--: is(done, doing.Done)
		-- Why the installed program wouldn't load what is shown, as far as that is checked here: VS Code refuses such a file itself.
		local function reason_program_cannot_load(program)
			--: is(program, Extensible)
			--: returns(Optional(String))
			local own, there = shown, known.known_in(program)
			local supported, version = own and own.shell_versions_it_loads_in, there and there.installed_program_version
			if not supported then return nil end
			if not version then return "the version of " .. program.app_name .. " can't be told" end
			if not gnome_metadata.can_shell_load_extension(supported, version) then return "not made for " .. program.app_name .. " " .. version end
			return nil
		end
		local function can_install(program)
			--: is(program, Extensible)
			--: returns(Boolean)
			local own, there = shown, known.known_in(program)
			local installed = own and installed_in(program, own.shown_package.package_manifest.claimed_id)
			return own ~= nil and there ~= nil and not there.program_fixed and program.install_file ~= nil and program.file_ending == own.package_file_ending and not (installed and installed.extension_fixed) and not reason_program_cannot_load(program)
		end
		local function can_uninstall(program)
			--: is(program, Extensible)
			--: returns(Boolean)
			local own, there = shown, known.known_in(program)
			local installed = own and installed_in(program, own.shown_package.package_manifest.claimed_id)
			return there ~= nil and not there.program_fixed and program.remove_extension ~= nil and installed ~= nil and not installed.extension_fixed
		end
		local function install(program)
			--: is(program, Extensible)
			--: returns()
			local own, confirm = shown, around.confirm
			local file = own and own.from_file
			if not own or not file or not confirm then return end
			local manifest = own.shown_package.package_manifest
			local name, installed = "“" .. manifest.claimed_name .. "”", installed_in(program, manifest.claimed_id)
			local about = {} --: is(about, List(String))
			if installed then about[#about + 1] = "It replaces version " .. (installed.extension_version or "unknown") .. "." end
			about[#about + 1] = manifest.capability_descriptions[1]
			local others = {} --: is(others, List(String))
			for _, id in ipairs(manifest.brought_ids) do others[#others + 1] = id end
			for _, id in ipairs(manifest.needed_ids) do others[#others + 1] = id end
			if #others > 0 then about[#about + 1] = program.app_name .. " also installs what is missing of these, from its marketplace: " .. table.concat(others, ", ") .. "." end
			about[#about + 1] = program.file_notice
			about[#about + 1] = program.activation_notice
			confirm({ question = "Install " .. name .. " " .. manifest.claimed_version .. " in " .. program.app_name .. "?", description = table.concat(about, " "), yes = "Install", run = function()
				if is_changing then return end
				is_changing = true
				around.show_message("Installing " .. name .. " in " .. program.app_name .. "…")
				here.changes_extensions.install_from(program, file, manifest, done)
			end })
		end
		local function uninstall(program)
			--: is(program, Extensible)
			--: returns()
			local own, confirm = shown, around.confirm
			local installed = own and installed_in(program, own.shown_package.package_manifest.claimed_id)
			if not installed or not confirm then return end
			confirm(changing.ask_to_uninstall(program, { installed }, function()
				if is_changing then return end
				is_changing = true
				around.show_message("Uninstalling “" .. installed.extension_name .. "” from " .. program.app_name .. "…")
				here.changes_extensions.uninstall_from(program, installed, done)
			end))
		end
		-- With several apps, which one it is about is asked first.
		local function action(id, label, can, run)
			--: is(id, String); is(label, String); is(can, Function({ Extensible }, { Boolean })); is(run, Function({ Extensible }, {}))
			--: returns(Optional(invoking.Action))
			local fitting, choices, own = {}, {}, shown --: is(fitting, List(Extensible)); is(choices, List(invoking.ParameterChoice))
			if not own or not own.from_file or is_changing or not around.confirm then return nil end
			for _, program in ipairs(programs) do
				if can(program) then
					local installed = installed_in(program, own.shown_package.package_manifest.claimed_id)
					fitting[#fitting + 1] = program
					choices[#choices + 1] = { value = program.program_id, label = program.app_name, secondary_text = installed and "Version " .. (installed.extension_version or "unknown") .. " installed" or "Not installed" }
				end
			end
			local only = fitting[1]
			if not only then return nil end
			local needs = #fitting > 1 and { { name = "app", value_type = "choice", label = label, choices = choices } } or {} --: is(needs, List(invoking.ActionParameter))
			local made = { id = id, required_parameters = needs, run = function(given, context)
				context.finish()
				for _, program in ipairs(fitting) do if #fitting == 1 or given.app == program.program_id then return run(program) end end
			end } --: is(made, invoking.Action)
			return made
		end
		local function own_actions()
			--: returns(List(invoking.Action))
			noted:record_read("installed")
			local out = {} --: is(out, List(invoking.Action))
			out[#out + 1] = action("install_extension", "Install in", can_install, install)
			out[#out + 1] = action("uninstall_extension", "Uninstall from", can_uninstall, uninstall)
			return out
		end
		local function said_of(program)
			--: is(program, Extensible)
			--: returns(String)
			local own, there, trouble = shown, known.known_in(program), troubles[program.program_id]
			if trouble then return program.app_name .. ": " .. trouble end
			if not own or not there then return program.app_name .. ": Looking…" end
			local installed = installed_in(program, own.shown_package.package_manifest.claimed_id)
			local fixed = there.program_fixed or installed and installed.extension_fixed
			local unfit = own.from_file and reason_program_cannot_load(program)
			return program.app_name .. ": " .. (installed and "Version " .. (installed.extension_version or "unknown") .. " installed" or "Not installed") .. (fixed and ". Can't be changed here: " .. fixed .. "." or unfit and ". Can't be installed: " .. unfit .. "." or "")
		end

		read(function(why)
			if why then return told(nil, why) end
			local function part_of(one)
				--: is(one, thing.Resource)
				--: returns(thing.Resource)
				return { address = one.address, versioned_address = one.versioned_address, type_name = one.type_name, name = one.name .. ".md", value = {}, can = {} }
			end
			local function hear_text(hear)
				--: is(hear, results.ResultCallback(String))
				--: returns()
				hear(results.success(text))
			end
			-- Not the address of the file: a path in the readme is one inside the extension, and would lead to what lies beside the .vsix file.
			local at = shown and shown.contents_at or around.get_address()
			local derived = { is_draft = false, is_derived = true, tried_background = around.tried_background, timers = around.timers, click = around.click, drag_of = around.drag_of, refuse = around.refuse, clock = around.clock, opens = around.opens,
				link_to = around.link_to, frame = around.frame, applied = nil, resource = part_of(around.resource), viewed_part = part_of(around.viewed_part), saved_state = around.saved_state, resource_client = around.resource_client, types = around.types, person = around.person, kept = around.kept,
				now_ms = around.now_ms, log = around.log, show_message = around.show_message, begins = function(hear) hear(results.success(text:sub(1, way.BEGINS))) end, read = hear_text, read_again = function(hear) read(function() hear_text(hear) end) end,
				replace = function(_, hear) hear(results.failed("An extension can't be edited here.")) end, note = around.note, label = around.label, key = around.key, sign = around.sign, get_address = function() return at end,
				follow = around.follow, follow_link = follow_link, add = around.add, put_in_trash = around.put_in_trash, get_theme = around.get_theme, small = around.small, small_again = around.small_again, did = around.did, on_state_changed = around.on_state_changed, copy = around.copy,
				copied = around.copied, edited = around.edited, run = around.run } --: is(derived, way.ViewerContext)
			document.open(derived, function(view)
				if not view then return told(nil, "") end
				local stop_following = nil --: is(stop_following, Optional(results.Operation))
				local is_file = shown ~= nil and shown.from_file ~= nil
				local programs_for_this_format = {} --: is(programs_for_this_format, List(Extensible))
				for _, program in ipairs(programs) do if shown and program.file_ending == shown.package_file_ending then programs_for_this_format[#programs_for_this_format + 1] = program end end
				if is_file then
					for _, program in ipairs(programs_for_this_format) do
						known.look_at(program, function(found)
							troubles[program.program_id] = found.discriminator ~= "done" and results.error_message_from_result(found) or nil
							if not is_closed then noted:record_change("installed") end
						end)
					end
				end
				local follow = known.rows_of_all.subscribe_to_changes
				if follow then stop_following = follow({ on_event = function() noted:record_change("installed") end, on_interrupted = function() end, on_started = function() end }) end
				local page, close, actions = view.page, view.close, view.actions
				view.page = function()
					noted:record_read("installed")
					local own = page()
					local top, buttons, sheet = {}, {}, own.style_sheet --: is(top, List(things.PageElement)); is(buttons, List(things.PageElement))
					if is_file then
						for _, program in ipairs(programs_for_this_format) do top[#top + 1] = { discriminator = "text", key = "in " .. program.program_id, style_rule = sheet.path, text = said_of(program) } end
						if #programs_for_this_format == 0 then top[#top + 1] = { discriminator = "text", key = "no app", style_rule = sheet.path, text = "No app found that this can be installed in." } end
						for _, one in ipairs(own_actions()) do
							buttons[#buttons + 1] = { discriminator = "button", key = one.id, style_rule = sheet.choice, text = around.label(one.id), press = function() around.run(one.id, { around.resource }) end }
						end
						if #buttons > 0 then top[#top + 1] = { discriminator = "group", key = "extension buttons", style_rule = sheet.both, children = buttons } end
					end
					for _, one in ipairs(own.header_elements) do top[#top + 1] = one end
					return { title = own.title, style_sheet = own.style_sheet, header_elements = top, main_element = own.main_element }
				end
				view.actions = function()
					local out = own_actions()
					for _, one in ipairs(actions()) do out[#out + 1] = one end
					return out
				end
				view.get_status_message = function() return is_gone and gone or nil end
				view.close = function(closed)
					is_closed = true
					if stop_following then stop_following.cancel() end
					close(closed)
				end
				told(view, "")
			end)
		end)
	end

	local function open_file(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		local is_for_shell = around.resource.name:lower():sub(-#gnome_packages.FILE_ENDING - 1) == "." .. gnome_packages.FILE_ENDING
		if not is_for_shell and kinds.file_extension_from_name(around.resource.name) ~= ENDING then return told(nil) end
		show(around, function(hear)
			local at = around.get_address()
			here.open_package(at, function(opened)
				if opened.discriminator ~= "done" then return hear(opened) end
				local whole_at = disk_addresses.inside_at_of(around.resource_client, thing.strip_version(at))
				if is_for_shell then
					return gnome_packages.read_gnome_extension_package(opened.value.package_inside, function(read)
						if read.discriminator ~= "done" then return hear(read) end
						local own = { shown_package = read.value.gnome_page_package, contents_at = whole_at, from_file = opened.value.package_file, package_file_ending = gnome_packages.FILE_ENDING, shell_versions_it_loads_in = read.value.gnome_page_metadata.supported_shell_versions } --: is(own, ShownExtension)
						hear(results.success(own))
					end)
				end
				packages.find_inside(opened.value.package_inside, function(found)
					if found.discriminator ~= "done" then return hear(found) end
					packages.read(found.value, function(read)
						if read.discriminator ~= "done" then return hear(read) end
						local own = { shown_package = read.value, contents_at = whole_at and thing.in_folder(around.resource_client, whole_at, "extension"), from_file = opened.value.package_file, package_file_ending = ENDING, shell_versions_it_loads_in = nil } --: is(own, ShownExtension)
						hear(results.success(own))
					end)
				end)
			end)
		end, "The file can't be read any more", function(view, why)
			-- It can still be opened as the archive that it is.
			if not view and why ~= "" then around.refuse("Can't show this as an extension: " .. why .. ".") end
			told(view)
		end)
	end

	local function open_row(around, told)
		--: is(around, way.ViewerContext); is(told, Function({ Optional(way.View) }, {}))
		--: returns()
		local place, key = thing.split_entry_address(around.get_address())
		if place ~= list_at or not key then return told(nil) end
		show(around, function(hear)
			known.list_known_rows(function(rows)
				if rows.discriminator ~= "done" then return hear(rows) end
				local found = known.extension_at(key)
				local folder = found and found.there_extension.extension_folder
				if not found then return hear(results.failed("it's no longer installed")) end
				if not folder then return hear(results.failed("its folder can't be read")) end
				if found and found.in_program.file_ending == gnome_packages.FILE_ENDING then
					return gnome_packages.read_gnome_extension_package(here.open_installed(folder), function(read)
						if read.discriminator ~= "done" then return hear(read) end
						local own = { shown_package = read.value.gnome_page_package, contents_at = here.address_of_path(folder), from_file = nil, package_file_ending = gnome_packages.FILE_ENDING, shell_versions_it_loads_in = read.value.gnome_page_metadata.supported_shell_versions } --: is(own, ShownExtension)
						hear(results.success(own))
					end)
				end
				packages.read(here.open_installed(folder), function(read)
					if read.discriminator ~= "done" then return hear(read) end
					local own = { shown_package = read.value, contents_at = here.address_of_path(folder), from_file = nil, package_file_ending = ENDING, shell_versions_it_loads_in = nil } --: is(own, ShownExtension)
					hear(results.success(own))
				end)
			end)
		end, "No longer installed", function(view, why)
			if not view and why ~= "" then around.refuse("Can't open “" .. around.resource.name .. "”: " .. why .. ".") end
			told(view)
		end)
	end

	local of_files = { id = "extension", supported_type_name = "files.file.File", open = open_file } --: is(of_files, way.Viewer)
	local of_rows = { id = "installed_extension", supported_type_name = ROW, open = open_row } --: is(of_rows, way.Viewer)
	return { of_files = of_files, of_rows = of_rows }
end

return M
