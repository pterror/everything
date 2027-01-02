-- Measures how much memory the app uses, for all of its processes together, in a private headless compositor that can reach neither the person's session nor
-- their files. Linux only.
--
--   bin/luajit lua/pdog_tests/memory_usage/measure.lua SCRATCH_FOLDER SCENARIO...     (scenarios.lua lists them; "all" runs all)
--   bin/luajit lua/pdog_tests/memory_usage/show_results.lua SCRATCH_FOLDER/results/FILE...
--
-- Needs sway, swaymsg, bwrap, wtype, wl-copy, stat, taskset, systemd-run and, for the sample files, ffmpeg in PATH. Environment:
--   RENDER_NODE: the graphics card to use, such as /dev/dri/renderD129. Only this one is visible inside. Without it, the processor draws
--   PDFIUM_LIBRARY: a libpdfium.so as the app downloads it, for the PDF scenarios
--   PROCESSOR_LIST: default 0-3
--   APP_ROOT: a copy of the repository whose app is measured instead of this one, for trying out what a change would save
--
-- Each scenario is a new start of the app, with new folders. A line of JSON for each measurement goes to SCRATCH_FOLDER/results/SCENARIO.jsonl, and the heap
-- reports (heap_report.lua) next to it.
local ffi = require("ffi")
local root = arg[0]:match("^(.*)/lua/pdog_tests/memory_usage/[^/]*$") or "."
local modules = dofile(root .. "/lua/sandbox.lua").modules(root .. "/lua/")
local script_host = dofile(root .. "/lua/script_host.lua")(root, modules)
root = script_host.root
local memory_usage_folder = root .. "/lua/pdog_tests/memory_usage"
local app_root = script_host.find_environment_variable("APP_ROOT") or root
local plain_json = dofile(memory_usage_folder .. "/plain_json.lua")(modules.require("web.json"))
local INSIDE_SANDBOX_ARGUMENT = "--inside"
-- All processes of a run together, including the compositor and the files that ffmpeg makes.
local TOTAL_MEMORY_LIMIT = "4G"
-- Nothing changes anymore if memory stays within this for so long, and the processes use less than this part of a processor.
-- The app's second garbage collection is 2.4 s after a window was closed (lua/ui/window.lua).
local MAX_STABLE_VARIATION_BYTES, STABLE_DURATION_MS, MAX_STABLE_PROCESSOR_SHARE = 512 * 1024, 5000, 0.03
local MAX_STABILITY_WAIT_MS = 120000
local KERNEL_TICKS_PER_SECOND = 100

ffi.cdef("int memory_usage_poll(void *, unsigned long, int) __asm__(\"poll\");")
local function wait_ms(duration_ms) ffi.C.memory_usage_poll(nil, 0, duration_ms) end
local function wait_until(description, timeout_ms, condition)
	local deadline_ms = script_host.now_ms() + timeout_ms
	while true do
		local result = condition()
		if result then return result end
		if script_host.now_ms() > deadline_ms then script_host.fail("timed out: " .. description) end
		wait_ms(50)
	end
end

local function start_inside_sandbox(scratch_folder, scenario_names)
	local render_node = script_host.find_environment_variable("RENDER_NODE")
	local command = { "systemd-run", "--user", "--scope", "--quiet", "--collect", "-p", "MemoryMax=" .. TOTAL_MEMORY_LIMIT, "-p", "MemorySwapMax=0",
		"taskset", "-c", script_host.find_environment_variable("PROCESSOR_LIST") or "0-3", "env", "-i", "PATH=" .. os.getenv("PATH"), "TERM=dumb", "LANG=C.UTF-8" }
	for _, name in ipairs({ "RENDER_NODE", "PDFIUM_LIBRARY", "APP_ROOT" }) do
		local value = script_host.find_environment_variable(name)
		if value then command[#command + 1] = name .. "=" .. value end
	end
	local function append_command_arguments(...) for _, word in ipairs({ ... }) do command[#command + 1] = word end end
	-- No sound devices, no network, no other processes, no sockets of the session and of the system's buses, and everything else read-only.
	append_command_arguments("bwrap", "--die-with-parent", "--unshare-net", "--unshare-pid", "--unshare-ipc", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--tmpfs", "/run/user", "--tmpfs", "/run/dbus", "--tmpfs", "/tmp")
	append_command_arguments("--tmpfs", os.getenv("HOME"), "--ro-bind", root, root, "--bind", scratch_folder, scratch_folder)
	local pdfium_library = script_host.find_environment_variable("PDFIUM_LIBRARY")
	if pdfium_library then append_command_arguments("--ro-bind", pdfium_library, pdfium_library) end
	if app_root ~= root then append_command_arguments("--ro-bind", app_root, app_root) end
	if render_node then append_command_arguments("--dev-bind", render_node, render_node) end
	for _, word in ipairs(script_host.create_luajit_command({ memory_usage_folder .. "/measure.lua", INSIDE_SANDBOX_ARGUMENT, scratch_folder, unpack(scenario_names) })) do append_command_arguments(word) end
	return script_host.run(command)
end

-- What the scenarios can do with the app.
local function create_app_session(scratch_folder, scenario_name)
	local process_memory = dofile(memory_usage_folder .. "/process_memory.lua")(script_host)
	local scenario_folder = scratch_folder .. "/runs/" .. scenario_name
	script_host.remove_all(scenario_folder)
	local environment = { WLR_BACKENDS = "headless", WLR_LIBINPUT_NO_DEVICES = "1", XDG_SESSION_TYPE = "wayland", HEAP_REPORT_FOLDER = scenario_folder .. "/reports", APP_ROOT = app_root,
		WLR_RENDER_DRM_DEVICE = script_host.find_environment_variable("RENDER_NODE") or false, WLR_RENDERER = not script_host.find_environment_variable("RENDER_NODE") and "pixman" or false }
	for name, folder in pairs({ HOME = "home", XDG_STATE_HOME = "state", XDG_CONFIG_HOME = "config", XDG_CACHE_HOME = "cache", XDG_DATA_HOME = "data" }) do
		environment[name] = scenario_folder .. "/" .. folder
		script_host.make_dirs(environment[name])
	end
	-- Its path has to be short enough for the address of a socket.
	environment.XDG_RUNTIME_DIR = "/run/user/memory-usage"
	script_host.make_dirs(environment.XDG_RUNTIME_DIR)
	script_host.make_dirs(scenario_folder .. "/reports")
	script_host.make_dirs(environment.XDG_CONFIG_HOME .. "/pdog")
	script_host.make_dirs(scratch_folder .. "/results")
	local pdfium_library = script_host.find_environment_variable("PDFIUM_LIBRARY")
	if pdfium_library then
		local library_folder = environment.XDG_DATA_HOME .. "/pdog/libraries/pdfium-8230"
		script_host.make_dirs(library_folder)
		script_host.copy_all(pdfium_library, library_folder .. "/libpdfium.so")
	end
	script_host.replace_file(scenario_folder .. "/sway.conf", "xwayland disable\noutput HEADLESS-1 mode 1920x1080@60Hz\ndefault_floating_border none\ndefault_border none\nfor_window [app_id=\".*\"] floating enable\nfor_window [title=\".*\"] floating enable\n")

	local session = { sample_folder = scratch_folder .. "/samples", scenario_folder = scenario_folder, environment = environment }
	local function start_background_program(command, log_name)
		script_host.start_without_waiting(command, { environment_changes = environment, input = "", output = { scenario_folder .. "/" .. log_name }, stderr = "output", working_directory = scenario_folder })
	end
	start_background_program({ "sway", "-c", scenario_folder .. "/sway.conf" }, "sway.log")
	wait_until("the compositor starts", 15000, function()
		for _, name in ipairs(script_host.list_names(environment.XDG_RUNTIME_DIR)) do
			if name:find("^sway%-ipc") then environment.SWAYSOCK = environment.XDG_RUNTIME_DIR .. "/" .. name end
			if name:find("^wayland%-%d+$") then environment.WAYLAND_DISPLAY = name end
		end
		return environment.SWAYSOCK and environment.WAYLAND_DISPLAY
	end)

	-- The headless compositor has no keyboard. On a desktop there is one, so that a new window gets the focus, and the app only collects garbage after such an event
	-- (Windows:run in lua/ui/window.lua). This connects a virtual keyboard, and presses nothing for a day.
	start_background_program({ "wtype", "-s", "86400000" }, "keyboard.log")

	local function run_program(command, input)
		local exit_code, output = script_host.run(command, { environment_changes = environment, input = input or "", output = "text", stderr = "nothing", timeout_seconds = 30 })
		if exit_code ~= 0 then script_host.fail(table.concat(command, " ") .. " ended with " .. exit_code .. ": " .. output) end
		return output
	end
	session.run_program = run_program
	local function list_app_process_ids() return process_memory.list_process_ids("^pdog") end
	function session.list_windows()
		local windows = {}
		local function search(node)
			if node.pid and (node.app_id or node.type == "floating_con") then windows[#windows + 1] = { id = node.id, title = node.name, rect = node.rect, is_focused = node.focused } end
			for _, name in ipairs({ "nodes", "floating_nodes" }) do for _, child in ipairs(node[name] or {}) do search(child) end end
		end
		search(plain_json.parse_plain_json(run_program({ "swaymsg", "-r", "-t", "get_tree" })))
		return windows
	end
	local function read_open_window_count() return tonumber(script_host.files.read_file(scenario_folder .. "/reports/open_window_count") or "") or 0 end
	function session.start_app(arguments)
		-- has_default_settings: bin/pdog, without the heap reports and with the shipped settings.
		local command = arguments.has_default_settings and { app_root .. "/bin/pdog" } or script_host.create_luajit_command({ memory_usage_folder .. "/start_with_heap_reports.lua" })
		if not arguments.has_default_settings then script_host.replace_file(environment.XDG_CONFIG_HOME .. "/pdog/settings.toml", "[desktop]\nkeep_running_without_windows = true\n" .. (arguments.settings or "")) end
		for _, path in ipairs(arguments) do command[#command + 1] = path end
		session.can_report_heap = not arguments.has_default_settings
		start_background_program(command, "app.log")
		-- Without a path it's the search window, which Sway doesn't list. With the default settings the app only runs while it has a window.
		wait_until("the app opens a window", 60000, function()
			if session.can_report_heap then return read_open_window_count() > 0 end
			return #(arguments[1] and session.list_windows() or list_app_process_ids()) > 0
		end)
	end
	-- It opens an empty folder and closes it.
	function session.start_app_without_open_windows()
		session.start_app({ environment.HOME })
		session.close_all_windows()
	end
	-- As when the person starts the app again: this opens the search window, or closes it if it's open.
	function session.toggle_search_window()
		local count = read_open_window_count()
		run_program({ app_root .. "/bin/pdog" })
		wait_until("the search window opens or closes", 30000, function() return read_open_window_count() ~= count end)
	end
	-- arguments: of wtype, such as "-M", "ctrl", "-k", "f", "-m", "ctrl"
	function session.press_keys(...) run_program({ "wtype", ... }) end
	-- Opens paths in the running app, each in a window.
	function session.open_paths(...)
		local count = #session.list_windows()
		run_program({ app_root .. "/bin/pdog", ... })
		wait_until("windows for " .. table.concat({ ... }, ", "), 60000, function() return #session.list_windows() >= count + 1 end)

	end
	function session.close_all_windows() session.close_windows_except(nil) end
	-- kept_window_title: of the windows that stay open, or nil
	function session.close_windows_except(kept_window_title)
		wait_until("the windows close", 30000, function()
			local windows = {}
			for _, window in ipairs(session.list_windows()) do if window.title ~= kept_window_title then windows[#windows + 1] = window end end
			for _, window in ipairs(windows) do script_host.run({ "swaymsg", ("[con_id=%d] kill"):format(window.id) }, { environment_changes = environment, output = "nothing", stderr = "nothing" }) end
			return #windows == 0
		end)
	end
	session.wait_ms = wait_ms
	function session.wait_until_stable(max_wait_ms)
		local deadline_ms = script_host.now_ms() + (max_wait_ms or MAX_STABILITY_WAIT_MS)
		local start_ms, lowest, highest, first_ticks = nil, nil, nil, nil
		while script_host.now_ms() < deadline_ms do
			local now_ms, state = script_host.now_ms(), process_memory.read_quick_total(list_app_process_ids())
			lowest, highest = math.min(lowest or state.memory_bytes, state.memory_bytes), math.max(highest or state.memory_bytes, state.memory_bytes)
			if not start_ms or highest - lowest > MAX_STABLE_VARIATION_BYTES or state.cpu_ticks - first_ticks > MAX_STABLE_PROCESSOR_SHARE * KERNEL_TICKS_PER_SECOND * (now_ms - start_ms) / 1000 + 8 then
				start_ms, lowest, highest, first_ticks = now_ms, state.memory_bytes, state.memory_bytes, state.cpu_ticks
			elseif now_ms - start_ms >= STABLE_DURATION_MS then return true end
			wait_ms(250)
		end
		return false
	end
	local function read_log_tail()
		local text = script_host.files.read_file(scenario_folder .. "/app.log") or ""
		return text:sub(-2000)
	end
	local results_path = scratch_folder .. "/results/" .. scenario_name .. ".jsonl"
	script_host.replace_file(results_path, "")
	local function request_heap_report(detail)
		local request_path, report_path = scenario_folder .. "/reports/request", scenario_folder .. "/reports/report"
		script_host.remove_all(report_path)
		script_host.replace_file(request_path, detail)
		if not modules.require("linux.notify_running_instance").notify_running_instance(script_host.c, script_host.memory, "pdog " .. environment.XDG_STATE_HOME .. "/pdog") then script_host.fail("the app can't be notified") end
		wait_until("the heap report", 120000, function() return script_host.files.find_file_type(report_path) end)
		return script_host.read_file(report_path)
	end
	-- options: max_wait_ms; is_immediate: doesn't wait until nothing changes; writes_object_report: also writes a heap report of all objects, which changes what is measured
	-- after it, so only the last measurement of a scenario can have it
	function session.measure_app_memory(label, options)
		options = options or {}
		if session.has_written_object_report then script_host.fail("nothing can be measured after a report of all objects") end
		local is_stable = not options.is_immediate and session.wait_until_stable(options.max_wait_ms)
		local measurement = process_memory.measure_processes(list_app_process_ids())
		measurement.label, measurement.is_stable = label, is_stable
		measurement.processor_seconds = process_memory.read_quick_total(list_app_process_ids()).cpu_ticks / KERNEL_TICKS_PER_SECOND
		measurement.windows = session.list_windows()
		if session.can_report_heap then
			session.has_written_object_report = options.writes_object_report
			local report = request_heap_report(options.writes_object_report and "objects" or "size")
			if options.writes_object_report then script_host.replace_file(scratch_folder .. "/results/" .. scenario_name .. "." .. label:gsub("[^%w]+", "_") .. ".heap", report) end
			measurement.lua_bytes_before_collection, measurement.lua_bytes_after_collection = tonumber(report:match("before_collection\t(%S+)")), tonumber(report:match("after_collection\t(%S+)"))
			for name, bytes in report:gmatch("(allocator_[%w_]+)\t(%d+)") do measurement[name] = tonumber(bytes) end
			for name, value in report:gmatch("(work_between_waits_[%w_]+)\t(%S+)") do measurement[name] = tonumber(value) end
		end
		script_host.append_to_file(results_path, plain_json.serialize_plain_json(measurement) .. "\n")
		local names = {}
		for _, process in ipairs(measurement.processes) do names[#names + 1] = ("%s %.1f"):format(process.name, process.anonymous / 2 ^ 20) end
		print(("%-28s %-34s total %7.1f  anonymous %6.1f  shared %6.1f  graphics %6.1f  files %5.1f MiB%s  [%s]%s"):format(scenario_name, label, measurement.total / 2 ^ 20, measurement.anonymous / 2 ^ 20, measurement.shared_memory / 2 ^ 20,
			measurement.graphics / 2 ^ 20, measurement.file_backed / 2 ^ 20, is_stable and "" or " (still changing)", table.concat(names, ", "), measurement.lua_bytes_before_collection and ("  Lua %.1f%s"):format(measurement.lua_bytes_before_collection / 2 ^ 20, measurement.lua_bytes_after_collection and (", without garbage %.1f"):format(measurement.lua_bytes_after_collection / 2 ^ 20) or "") or ""))
		local processor_times = {}
		for _, process_id in ipairs(list_app_process_ids()) do
			local seconds = process_memory.read_quick_total({ process_id }).cpu_ticks / KERNEL_TICKS_PER_SECOND
			if seconds >= 0.1 then processor_times[#processor_times + 1] = ("%s %.2f"):format((script_host.files.read_file("/proc/" .. process_id .. "/comm") or ""):gsub("\n", ""), seconds) end
		end
		print(("    processor time of these processes so far %.2f s (%s)%s"):format(measurement.processor_seconds, table.concat(processor_times, ", "), measurement.work_between_waits_count and ("; since the last measurement the app worked %d times between two waits: 99%% at most %.1f ms, longest %.1f ms, %d above 16 ms, %d above 50 ms; in processor time longest %.1f ms, %d above 16 ms, %d above 50 ms"):format(
			measurement.work_between_waits_count, measurement.work_between_waits_percentile_99_ms, measurement.work_between_waits_longest_ms, measurement.work_between_waits_count_above_16_ms, measurement.work_between_waits_count_above_50_ms,
			measurement.work_between_waits_longest_processor_ms, measurement.work_between_waits_count_above_16_processor_ms, measurement.work_between_waits_count_above_50_processor_ms) or ""))
		io.stdout:flush()
		return measurement
	end
	function session.end_all_programs()
		for _, process_id in ipairs(process_memory.list_process_ids("^wtype$")) do script_host.c.kill(process_id, script_host.c.SIGTERM) end
		local process_ids = process_memory.list_process_ids("^[ps][dw][oa][gy]")
		for _, process_id in ipairs(process_ids) do script_host.c.kill(process_id, script_host.c.SIGTERM) end
		wait_until("everything ends", 30000, function() return #process_memory.list_process_ids("^[ps][dw][oa][gy]") == 0 end)
		script_host.remove_all(environment.XDG_RUNTIME_DIR)
		local log = read_log_tail()
		if log ~= "" then print("  log: " .. log:gsub("\n", "\n  ")) end
	end
	return session
end

script_host.run_main_and_exit("measure.lua", function()
	local is_inside_sandbox = arg[1] == INSIDE_SANDBOX_ARGUMENT
	if is_inside_sandbox then table.remove(arg, 1) end
	local scratch_folder = arg[1] or script_host.fail("bin/luajit lua/pdog_tests/memory_usage/measure.lua SCRATCH_FOLDER SCENARIO...")
	script_host.make_dirs(scratch_folder)
	scratch_folder = script_host.files.realpath(scratch_folder)
	local scenario_by_name, scenario_names_in_order = dofile(memory_usage_folder .. "/scenarios.lua")
	local scenario_names = { unpack(arg, 2) }
	if scenario_names[1] == "all" then scenario_names = scenario_names_in_order end
	for _, name in ipairs(scenario_names) do if not scenario_by_name[name] then script_host.fail("no scenario is called " .. name .. ". There are: " .. table.concat(scenario_names_in_order, ", ")) end end
	if not is_inside_sandbox then return start_inside_sandbox(scratch_folder, scenario_names) end
	-- Otherwise a program started here could replace the sockets of the person's session, such as that of the D-Bus session bus.
	if #script_host.list_names("/run/user") > 0 then script_host.fail("/run/user isn't empty in the sandbox, so nothing is started") end
	local wanted_sample_names = {}
	for _, name in ipairs(scenario_names) do for _, sample in ipairs(scenario_by_name[name].sample_names) do wanted_sample_names[sample] = true end end
	dofile(memory_usage_folder .. "/sample_files.lua")(script_host, scratch_folder .. "/samples", wanted_sample_names)
	local failed_count = 0
	for _, name in ipairs(scenario_names) do
		local session
		local is_ok, error_message = xpcall(function()
			session = create_app_session(scratch_folder, name)
			scenario_by_name[name].run_scenario(session)
		end, function(error_value) return debug.traceback(tostring(error_value), 2) end)
		if not is_ok then
			failed_count = failed_count + 1
			print(name .. " failed: " .. tostring(error_message))
		end
		if session then
			if not is_ok then
				for _, kind in ipairs({ "get_tree", "get_outputs" }) do script_host.replace_file(session.scenario_folder .. "/" .. kind .. ".json", session.run_program({ "swaymsg", "-r", "-t", kind })) end
			end
			session.end_all_programs()
		end
	end
	return failed_count > 0 and 1 or 0
end)
