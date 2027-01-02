-- A configuration file as a target of declared state (declared_state.configuration_file_target), with real files.
local configuration_file_target = require("declared_state.configuration_file_target")
local coroutine_tasks = require("coroutine_tasks")
local data_file_entries = require("declared_state.data_file_entries")
local file_system_replaceable_text_file = require("files.file_system_replaceable_text_file")
local hyprland_configuration = require("data.hyprland_configuration")
local languages = require("data.languages")
local syntax_tree = require("data.syntax_tree")
local support = ...
local eq = support.eq
local T = {}

local files = support.files.get_file_system()
local progress_reporter, never_canceled = { report_task_progress = function() end }, { is_cancellation_requested = function() return false end, await_cancellation_request = function() end }

-- file_functions: replace those of the real file system.
local function find_format(path)
	if path:find("%.conf$") then
		local language = hyprland_configuration.create_hyprland_configuration_language({ create_syntax_node = syntax_tree.new, finish_syntax_tree = syntax_tree.finish, create_language_from_specification = syntax_tree.language })
		return assert(data_file_entries.find_data_file_format("hyprland", language))
	end
	return require("pdog_tests.data_file_format_lookup")(path)
end
local function open_target(path, program, file_functions)
	return configuration_file_target.create_configuration_file_target({
		configuration_file = file_system_replaceable_text_file.create_file_system_replaceable_text_file({ replaceable_text_file_system = setmetatable(file_functions or {}, { __index = files }), replaceable_text_file_path = path }),
		configuration_file_format = find_format(path),
		hash_file_content = function(content) return "hash of " .. content end, configured_program = program, delay_timer = { wait_for_duration = function() return true end },
	})
end
local function plan(target, name, value)
	return target.plan_target_entry_changes(assert(target.read_target_snapshot()).target_state_id, { { changed_entry_path = name, requested_entry_value = value } }, progress_reporter, never_canceled)
end
local function apply(target, name, value) return assert(plan(target, name, value)).apply_target_change({}, progress_reporter, never_canceled) end
local function in_directory(body)
	return function()
		local directory = support.directory()
		local is_ok, error_message = xpcall(body, support.traceback, directory.path)
		directory.remove()
		if not is_ok then error(error_message, 0) end
	end
end
local function list_names(directory_path)
	local names = {}
	for _, entry in ipairs(assert(files.list_directory(directory_path))) do names[#names + 1] = entry.name end
	return table.concat(names, " ")
end

T.only_the_entry_changes = in_directory(function(directory)
	local path, text = directory .. "/a.toml", "# top\nb = 1 # why\n\n[t]\n  a   = 'x'\n"
	assert(files.replace_file(path, text))
	assert(files.set_permissions(path, 416))
	local can_have_attributes = files.set_extended_attribute(path, "origin", "me")
	local target = open_target(path)
	local change = assert(plan(target, { "t", "a" }, "y"))
	local edit = change.target_change_preview.previewed_file_edits[1]
	eq(edit.file_text_before_edit, text)
	eq(assert(change.apply_target_change({}, progress_reporter, never_canceled)).entry_application_results[1].entry_application_status, "in effect")
	eq(files.read_file(path), edit.file_text_after_edit)
	eq(edit.file_text_after_edit, (text:gsub("'x'", "'y'")))
	eq(assert(files.status(path)).permission_bits, 416)
	if can_have_attributes then eq(assert(files.list_extended_attributes(path))[1].text, "me") end
	eq(list_names(directory), "a.toml")
end)

T.a_link_stays_a_link = in_directory(function(directory)
	assert(files.replace_file(directory .. "/real/a.toml", "a = 'x'\n"))
	assert(files.create_link("real/a.toml", directory .. "/a.toml"))
	assert(apply(open_target(directory .. "/a.toml"), { "a" }, "y"))
	eq(files.read_link(directory .. "/a.toml"), "real/a.toml")
	eq(files.read_file(directory .. "/real/a.toml"), "a = 'y'\n")
	assert(files.create_link("nothing", directory .. "/b.toml"))
	local _, read_error = open_target(directory .. "/b.toml").read_target_snapshot()
	eq(read_error.discriminator, "request rejected")
end)

T.a_file_is_created = in_directory(function(directory)
	local target = open_target(directory .. "/new/a.toml")
	eq(#assert(target.read_target_snapshot()).snapshot_entries, 0)
	local change = assert(plan(target, { "a" }, "y"))
	eq(change.target_change_preview.previewed_file_edits[1].file_text_before_edit, nil)
	assert(change.apply_target_change({}, progress_reporter, never_canceled))
	eq(files.read_file(directory .. "/new/a.toml"), 'a = "y"\n')
	eq(assert(files.status(directory .. "/new/a.toml")).permission_bits, 384)
	eq(list_names(directory .. "/new"), "a.toml")
end)

T.protected_files_stay = in_directory(function(directory)
	local path = directory .. "/a.toml"
	assert(files.replace_file(path, "a = 'x'\n"))
	assert(files.create_hard_link(path, directory .. "/other name"))
	local _, planning_error = plan(open_target(path), { "a" }, "y")
	eq(planning_error.discriminator, "request rejected")
	assert(files.remove_file_or_link(directory .. "/other name"))
	assert(files.set_permissions(path, 256))
	_, planning_error = plan(open_target(path, nil, { can_write = function() return false end }), { "a" }, "y")
	eq(planning_error.discriminator, "permission denied")
end)

T.broken_files_are_unknown = in_directory(function(directory)
	assert(files.replace_file(directory .. "/a.toml", "a = \n"))
	local snapshot = assert(open_target(directory .. "/a.toml").read_target_snapshot())
	eq(#snapshot.snapshot_entries, 0)
	eq(#snapshot.unreadable_snapshot_entries[1].unreadable_entry_path, 0)
	local _, planning_error = plan(open_target(directory .. "/a.toml"), { "a" }, "y")
	eq(planning_error.discriminator, "target change impossible")
end)

local function plan_changes(target, changes) return target.plan_target_entry_changes(assert(target.read_target_snapshot()).target_state_id, changes, progress_reporter, never_canceled) end
local function list(...) return { discriminator = "declared list", declared_list_items = { ... } } end

T.repeated_names_are_lists = in_directory(function(directory)
	local path = directory .. "/hyprland.conf"
	assert(files.replace_file(path, "# mine\nbind = SUPER, Q, killactive\nbind = SUPER, T, exec, kitty # terminal\n\ngeneral {\n    gaps_in = 5\n}\n"))
	local target = open_target(path)
	eq(assert(target.read_target_snapshot()).writes_lists_as_repeated_names, true)
	local change = assert(plan(target, { "bind" }, list("SUPER, Q, killactive", "SUPER, F, fullscreen", "SUPER, T, exec, kitty")))
	eq(change.target_change_preview.previewed_target_effects[1].effect_value_before, "[SUPER, Q, killactive; SUPER, T, exec, kitty]")
	assert(change.apply_target_change({}, progress_reporter, never_canceled))
	eq(files.read_file(path), "# mine\nbind = SUPER, Q, killactive\nbind = SUPER, F, fullscreen\nbind = SUPER, T, exec, kitty # terminal\n\ngeneral {\n    gaps_in = 5\n}\n")
	path = directory .. "/a.service"
	assert(files.replace_file(path, "[Service]\nExecStart=/bin/a\n"))
	assert(apply(open_target(path), { "Service", "ExecStart" }, list("", "/bin/b", "/bin/c")))
	eq(files.read_file(path), "[Service]\nExecStart=\nExecStart=/bin/b\nExecStart=/bin/c\n")
end)

T.what_is_impossible_is_named = in_directory(function(directory)
	local path = directory .. "/a.toml"
	assert(files.replace_file(path, "a = 'x'\nb = 'x'\n"))
	local target = open_target(path)
	local _, planning_error = plan_changes(target, { { changed_entry_path = { "a" }, requested_entry_value = "y" }, { changed_entry_path = { "b" }, requested_entry_value = { discriminator = "null" } } })
	eq(planning_error.discriminator, "target change impossible") eq(#planning_error.impossible_entry_changes, 1) eq(planning_error.impossible_entry_changes[1].impossible_entry_path[1], "b")
	path = directory .. "/a.json"
	assert(files.replace_file(path, '{ "a": 1, "b": 2 }\n'))
	assert(apply(open_target(path), { "b" }, { discriminator = "null" }))
	eq(files.read_file(path), '{ "a": 1, "b": null }\n')
end)

T.a_running_program_would_overwrite_it = in_directory(function(directory)
	local path, is_running = directory .. "/a.toml", true
	assert(files.replace_file(path, "a = 'x'\n"))
	local target = open_target(path, { is_configured_program_running = function() return is_running end, overwrites_configuration_while_running = true, applies_configuration_changes_while_running = false })
	local old_state_id = assert(target.read_target_snapshot()).target_state_id
	for _, state in ipairs({ true, "unknown" }) do
		is_running = state == true and true or nil
		local change = assert(plan(target, { "a" }, "y"))
		eq(change.target_change_preview.is_change_postponed_until_program_ends, true)
		eq(assert(change.apply_target_change({}, progress_reporter, never_canceled)).entry_application_results[1].entry_application_status, "waiting for program to end")
		eq(files.read_file(path), "a = 'x'\n")
	end
	is_running = true
	local change = assert(plan(target, { "a" }, "y"))
	is_running = false
	local _, application_error = change.apply_target_change({}, progress_reporter, never_canceled)
	eq(application_error.discriminator, "target state outdated")
	local new_state_id = nil
	coroutine_tasks.start_task(function() new_state_id = target.await_target_state_change(old_state_id) end)
	assert(new_state_id and new_state_id ~= old_state_id)
	eq(assert(apply(target, { "a" }, "y")).entry_application_results[1].entry_application_status, "in effect")
	target = open_target(path, { is_configured_program_running = function() return true end, overwrites_configuration_while_running = false, applies_configuration_changes_while_running = false })
	eq(assert(apply(target, { "a" }, "z")).entry_application_results[1].entry_application_status, "in effect after restart")
end)

T.what_another_program_writes_meanwhile_stays = in_directory(function(directory)
	local path = directory .. "/a.toml"
	assert(files.replace_file(path, "a = 'x'\n"))
	-- Directly before and directly after the two files exchange their names.
	for _, is_written_before in ipairs({ true, false }) do
		assert(files.replace_file(path, "a = 'x'\n"))
		local exchange_count = 0
		local target = open_target(path, nil, { exchange_names = function(first, second)
			exchange_count = exchange_count + 1
			if is_written_before and exchange_count == 1 then assert(files.replace_file(path, "a = 'program'\n")) end
			local is_exchanged, error_message = files.exchange_names(first, second)
			if not is_written_before and exchange_count == 1 then assert(files.replace_file(path, "a = 'program'\n")) end
			return is_exchanged, error_message
		end })
		local _, application_error = apply(target, { "a" }, "y")
		eq(application_error and application_error.discriminator, is_written_before and "target state outdated" or nil)
		eq(files.read_file(path), "a = 'program'\n")
		eq(list_names(directory), "a.toml")
	end
	-- Written before and after: both are kept.
	assert(files.replace_file(path, "a = 'x'\n"))
	local exchange_count = 0
	local target = open_target(path, nil, { exchange_names = function(first, second)
		exchange_count = exchange_count + 1
		assert(files.replace_file(path, ("a = 'program %d'\n"):format(exchange_count)))
		return files.exchange_names(first, second)
	end })
	local _, application_error = apply(target, { "a" }, "y")
	eq(application_error.discriminator, "target change incomplete")
	eq(files.read_file(path), "a = 'program 1'\n")
	eq(files.read_file(directory .. "/.a.toml.1.pdog-new"), "a = 'program 2'\n")
end)

-- Every function that changes files fails in one run, and is the last one that happens in another.
T.failures_and_crashes_leave_a_whole_file = in_directory(function(directory)
	local path, old_text, new_text = directory .. "/a.toml", "# mine\na = 'x'\n", "# mine\na = 'y'\n"
	local changing_functions = { "create_private_file", "replace_file", "set_permissions", "exchange_names", "rename_and_replace", "sync_directory", "remove_file_or_link" }
	local stopped_count = 0
	for _, name in ipairs(changing_functions) do
		for _, way in ipairs({ "fails", "crash before", "crash after" }) do
			assert(files.replace_file(path, old_text))
			local functions = {}
			functions[name] = function(...)
				if way == "fails" then return nil, "disk full" end
				if way == "crash after" then files[name](...) end
				stopped_count = stopped_count + 1
				error("crash")
			end
			local target = open_target(path, nil, functions)
			local is_ok, applied = pcall(apply, target, { "a" }, "y")
			local text = files.read_file(path)
			assert(text == old_text or text == new_text, name .. ", " .. way)
			if is_ok then eq(text, applied and new_text or old_text, name .. ", " .. way) end
			-- What is left doesn't stop the next change.
			assert(apply(open_target(path), { "a" }, "z"))
			eq(files.read_file(path), "# mine\na = 'z'\n")
		end
	end
	eq(stopped_count, 12)
end)

T.without_exchanging_names = in_directory(function(directory)
	local path = directory .. "/a.toml"
	assert(files.replace_file(path, "a = 'x'\n"))
	assert(apply(open_target(path, nil, { exchange_names = function() return nil, "not supported" end }), { "a" }, "y"))
	eq(files.read_file(path), "a = 'y'\n")
	eq(list_names(directory), "a.toml")
end)

return T
