-- Declared state from the configuration file to git and back: the engine with the real git, real files and two computers that exchange their versions. GIT says where git is.
local configuration_file_target = require("declared_state.configuration_file_target")
local coroutine_condition_variable = require("coroutine_condition_variable")
local coroutine_tasks = require("coroutine_tasks")
local data_file_entries = require("declared_state.data_file_entries")
local entry_states = require("declared_state.declared_entry_state")
local file_system_replaceable_text_file = require("files.file_system_replaceable_text_file")
local hyprland_configuration = require("data.hyprland_configuration")
local languages = require("data.languages")
local merging_declared_state_engine = require("declared_state.merging_declared_state_engine")
local neighbors = require("pdog_tests.neighbors")
local syntax_tree = require("data.syntax_tree")
local support = ...
local eq = support.eq
local T = {}

local files = support.files.get_file_system()
local value = entry_states.create_value_state
local progress_reporter, never_canceled = { report_task_progress = function() end }, { is_cancellation_requested = function() return false end, await_cancellation_request = function() end }
local EVERYWHERE = { { declaration_layer_name = "everywhere", declaration_layer_priority = 0 } }
local unique_number = 0

local function find_format(file_name)
	if file_name == "hyprland.conf" then
		local language = hyprland_configuration.create_hyprland_configuration_language({ create_syntax_node = syntax_tree.new, finish_syntax_tree = syntax_tree.finish, create_language_from_specification = syntax_tree.language })
		return assert(data_file_entries.find_data_file_format("hyprland", language))
	end
	return require("pdog_tests.data_file_format_lookup")(file_name)
end

-- git_program: nil for the real one.
local open_repository = require("pdog_tests.git_text_file_repository_opener")
local function create_repository(world)
	local directory_path = world.directory().path
	assert(support.run(5, support.program("GIT", "git"), "init", "--quiet", "--bare", directory_path))
	return directory_path
end

local function create_computer(world, name, shared_path)
	local computer = { directory = world.directory().path, declarations_path = create_repository(world), records_path = create_repository(world) }
	assert(support.run(5, support.program("GIT", "git"), "-C", computer.declarations_path, "remote", "add", "shared", shared_path))
	function computer.open(git_program)
		local declarations, records, engine_targets = open_repository(world, computer.declarations_path, git_program), open_repository(world, computer.records_path, git_program), {}
		for i, file_name in ipairs({ "app.toml", "tool.ini", "hyprland.conf", "tool.service" }) do
			engine_targets[i] = { engine_target_key = file_name, state_of_engine_target = configuration_file_target.create_configuration_file_target({
				configuration_file = file_system_replaceable_text_file.create_file_system_replaceable_text_file({ replaceable_text_file_system = files, replaceable_text_file_path = computer.directory .. "/" .. file_name }),
				configuration_file_format = find_format(file_name), hash_file_content = function(content) return content end,
				delay_timer = { wait_for_duration = function() return true end },
			}) }
		end
		computer.exchange = declarations.text_file_version_exchange
		return merging_declared_state_engine.create_merging_declared_state_engine({
			engine_targets = engine_targets, declaration_files = declarations.local_versioned_text_files, declaration_version_exchange = declarations.text_file_version_exchange,
			this_computer_files = records.local_versioned_text_files, this_computer_id = name, declaration_document_formats = { toml_document_format = find_format("a.toml"), json_document_format = find_format("a.json") },
			create_condition_variable = coroutine_condition_variable.create_condition_variable,
			create_unique_change_id_suffix = function()
				unique_number = unique_number + 1
				return ("%032x"):format(unique_number)
			end,
		})
	end
	computer.engine = computer.open()
	function computer.context(description) return { planned_change_description = description, planned_change_progress_reporter = progress_reporter, planned_change_cancellation_signal = never_canceled } end
	-- Takes what a planning function returns.
	function computer.apply(plan, planning_error)
		if not plan then error("planning: " .. planning_error.declared_state_error_cause .. ": " .. planning_error.declared_state_error_description) end
		local applied, apply_error = plan.apply_declared_state_change({}, progress_reporter, never_canceled)
		if not applied then error("applying: " .. apply_error.declared_state_error_cause .. ": " .. apply_error.declared_state_error_description) end
		for _, outcome in ipairs(applied.target_application_outcomes) do assert(outcome.applied_target_change, outcome.applied_target_key) end
		return applied.applied_declared_state_change_id, plan.declared_state_change_preview
	end
	function computer.declare(target_key, entry_path, state, new_layers)
		return computer.apply(computer.engine.plan_entry_declarations({ { requested_target_key = target_key, requested_declared_entry_path = entry_path, requested_entry_state = state, requested_declaration_layer_name = "everywhere" } }, new_layers or {}, computer.context("declare")))
	end
	function computer.synchronize() return computer.apply(computer.engine.plan_synchronization(computer.context("synchronize"))) end
	function computer.exchange_with_shared_copy()
		local newest = assert(computer.exchange.fetch_newest_version_of_copy("shared"))
		if newest ~= "" then computer.apply(computer.engine.plan_declaration_merge(newest, computer.context("merge"))) end
		eq(assert(computer.exchange.send_newest_version_to_copy("shared")), "newest version replaced")
	end
	function computer.read(file_name) return files.read_file(computer.directory .. "/" .. file_name) end
	function computer.write(file_name, text) assert(files.replace_file(computer.directory .. "/" .. file_name, text)) end
	return computer
end

local function in_world(body)
	return function()
		local world, is_finished = neighbors.new(support), nil
		local is_ok, error_message = xpcall(function()
			coroutine_tasks.start_task(function()
				body(world)
				is_finished = true
			end)
			world.run(function() return is_finished end)
		end, support.traceback)
		world.close()
		if not is_ok then error(error_message, 0) end
	end
end

local APP_TEXT = "# My settings\ntitle = 'mine' # short\n\n[window]\n  width  = 800\n  theme = 'light'\n"
local TOOL_TEXT = "; tool\n[main]\ncolor = red\nsize = 3\n"

T.two_computers = in_world(function(world)
	local shared_path = create_repository(world)
	local a, b = create_computer(world, "a", shared_path), create_computer(world, "b", shared_path)
	a.write("app.toml", APP_TEXT) a.write("tool.ini", TOOL_TEXT) b.write("app.toml", "title = 'other'\n")
	local theme_change = a.declare("app.toml", { "window", "theme" }, value("dark"), EVERYWHERE)
	a.declare("tool.ini", { "main", "color" }, value("blue"))
	eq(a.read("app.toml"), (APP_TEXT:gsub("light", "dark")))
	eq(a.read("tool.ini"), (TOOL_TEXT:gsub("red", "blue")))
	a.exchange_with_shared_copy()
	b.exchange_with_shared_copy()
	b.synchronize()
	eq(b.read("app.toml"), "title = 'other'\n\n[window]\ntheme = \"dark\"\n")
	assert(b.read("tool.ini"):find("color%s*=%s*blue"))
	-- A program on the other computer changes one declared and one undeclared entry.
	b.write("tool.ini", (b.read("tool.ini"):gsub("blue", "green")) .. "extra = 1\n")
	local _, preview = b.synchronize()
	eq(#preview.undeclared_target_entries, 2)
	b.exchange_with_shared_copy()
	a.declare("app.toml", { "title" }, value("new"))
	a.exchange_with_shared_copy()
	a.synchronize()
	eq(a.read("tool.ini"), (TOOL_TEXT:gsub("red", "green")))
	-- The first change is undone on all computers, and the later ones stay.
	a.apply(a.engine.plan_change_reversal(theme_change, a.context("undo")))
	eq(a.read("app.toml"), (APP_TEXT:gsub("mine'", "new'")))
	a.exchange_with_shared_copy()
	b.exchange_with_shared_copy()
	_, preview = b.synchronize()
	eq(#preview.target_entry_conflicts, 1)
	eq(preview.target_entry_conflicts[1].conflicting_target_entry_path[1], "title")
	assert(b.read("app.toml"):find("title = 'other'", 1, true))
	eq(b.read("app.toml"):find("dark"), nil)
	assert(b.read("tool.ini"):find("extra = 1", 1, true))
	-- Three declarations, what the program changed on the other computer, the merge, the synchronization of this computer, and the undo.
	eq(#assert(a.engine.list_declared_state_changes(100)), 7)
end)

local function list(...) return value({ discriminator = "declared list", declared_list_items = { ... } }) end

-- Key bindings of Hyprland and commands of a service are changed on both computers, in the files and as declarations.
T.names_that_occur_several_times = in_world(function(world)
	local shared_path = create_repository(world)
	local a, b = create_computer(world, "a", shared_path), create_computer(world, "b", shared_path)
	a.write("hyprland.conf", "# Mine\nmonitor = , preferred, auto, 1\n\nbind = SUPER, Q, killactive # close\nbind = SUPER, T, exec, kitty\n\ngeneral {\n    gaps_in = 5\n}\n")
	a.write("tool.service", "[Service]\nExecStart=/bin/first\nExecStart=/bin/second\nRestart=no\n")
	a.declare("hyprland.conf", { "bind" }, list("SUPER, Q, killactive", "SUPER, T, exec, kitty"), EVERYWHERE)
	a.declare("hyprland.conf", { "general", "gaps_in" }, value("5"))
	a.declare("tool.service", { "Service", "ExecStart" }, list("/bin/first", "/bin/second"))
	a.declare("tool.service", { "Service", "Restart" }, value("no"))
	a.exchange_with_shared_copy()
	b.exchange_with_shared_copy()
	b.synchronize()
	eq(b.read("hyprland.conf"):gsub("%s*=%s*", "="):match("bind=.-kitty\n"), "bind=SUPER, Q, killactive\nbind=SUPER, T, exec, kitty\n")
	-- A person edits the file on one computer, and declares something on the other one.
	a.write("hyprland.conf", (a.read("hyprland.conf"):gsub("bind = SUPER, Q", "bind = SUPER, F, fullscreen\nbind = SUPER, Q")))
	a.synchronize()
	b.declare("hyprland.conf", { "bind" }, list("SUPER, Q, killactive", "SUPER, T, exec, foot", "SUPER, M, exit"))
	-- The same command is replaced differently on both, and something else changes on each.
	a.declare("tool.service", { "Service", "ExecStart" }, list("/bin/a", "/bin/second"))
	b.declare("tool.service", { "Service", "ExecStart" }, list("/bin/b", "/bin/second"))
	b.declare("tool.service", { "Service", "Restart" }, value("always"))
	a.exchange_with_shared_copy()
	b.exchange_with_shared_copy()
	a.exchange_with_shared_copy()
	local _, preview = a.synchronize()
	b.synchronize()
	eq(a.read("hyprland.conf"), "# Mine\nmonitor = , preferred, auto, 1\n\nbind = SUPER, F, fullscreen\nbind = SUPER, Q, killactive # close\nbind = SUPER, T, exec, foot\nbind = SUPER, M, exit\n\ngeneral {\n    gaps_in = 5\n}\n")
	assert(b.read("hyprland.conf"):gsub("%s*=%s*", "="):find("bind=SUPER, F, fullscreen\nbind=SUPER, Q, killactive\nbind=SUPER, T, exec, foot\nbind=SUPER, M, exit\n", 1, true), b.read("hyprland.conf"))
	eq(#preview.blocked_declared_entries, 1)
	eq(preview.blocked_declared_entries[1].entry_block_cause, "declaration undecided")
	eq(a.read("tool.service"), "[Service]\nExecStart=/bin/a\nExecStart=/bin/second\nRestart=always\n")
	assert(b.read("tool.service"):find("/bin/b", 1, true))
	b.declare("tool.service", { "Service", "ExecStart" }, list("/bin/a", "/bin/b", "/bin/second"))
	b.exchange_with_shared_copy()
	a.exchange_with_shared_copy()
	_, preview = a.synchronize()
	eq(#preview.blocked_declared_entries, 0)
	eq(#preview.target_entry_conflicts, 0)
	eq(a.read("tool.service"), "[Service]\nExecStart=/bin/a\nExecStart=/bin/b\nExecStart=/bin/second\nRestart=always\n")
end)

-- A process is killed while the git command with this number runs, and the app ends there. What was declared is then there completely or not at all, and the next synchronization completes the rest.
T.an_app_that_ends_at_any_git_command = in_world(function(world)
	local a = create_computer(world, "a", create_repository(world))
	a.write("app.toml", APP_TEXT) a.write("tool.ini", TOOL_TEXT)
	a.declare("app.toml", { "title" }, value("text 0"), EVERYWHERE)
	local real_program = assert(world.commands.open(world.need("git", "GIT")))
	local killed_count, is_complete = 0, false
	for killed_index = 1, 100 do
		local command_count, is_over = 0, nil
		local killing_program = { path = real_program.path, name = real_program.name, is_sandboxed = false }
		function killing_program:run(call, options, listener)
			command_count = command_count + 1
			if command_count < killed_index then return real_program:run(call, options, listener) end
			-- Nobody hears of the result any more.
			local process, error_message, error_code = real_program:run(call, options, { on_output = function() end, on_stderr = function() end, on_exit = function() is_over = true end })
			if process then process:stop() end
			return process, error_message, error_code
		end
		local engine, old_text, new_text = a.open(killing_program), "text " .. killed_index - 1, "text " .. killed_index
		coroutine_tasks.start_task(function()
			a.apply(engine.plan_entry_declarations({ { requested_target_key = "app.toml", requested_declared_entry_path = { "title" }, requested_entry_state = value(new_text), requested_declaration_layer_name = "everywhere" } }, {}, a.context("declare")))
			is_over, is_complete = true, true
		end)
		coroutine_tasks.await(function(continue)
			local function look() if is_over then continue(true) else world.tools.schedule(look, world.tools.now_ms() + 5) end end
			look()
		end)
		local text = a.read("app.toml")
		assert(text == APP_TEXT:gsub("mine", old_text) or text == APP_TEXT:gsub("mine", new_text), text)
		if is_complete then break end
		killed_count = killed_count + 1
		a.engine = a.open()
		local _, preview = a.synchronize()
		-- The declaration was saved, but not that the person had seen the target.
		eq(#preview.target_entry_conflicts, 0)
		a.declare("app.toml", { "title" }, value(new_text))
		eq(a.read("app.toml"), (APP_TEXT:gsub("mine", new_text)))
		eq(a.read("tool.ini"), TOOL_TEXT)
	end
	assert(is_complete and killed_count > 20, killed_count)
	for _, path in ipairs({ a.declarations_path, a.records_path }) do assert(support.run(20, support.program("GIT", "git"), "-C", path, "fsck", "--strict")) end
end)

return T
