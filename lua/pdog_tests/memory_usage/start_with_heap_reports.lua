-- A composition root that starts the app as lua/pdog/start.lua does, except that it wraps the constructor of the computer, so that the app can describe its own Lua memory.
--
--   bin/luajit lua/pdog_tests/memory_usage/start_with_heap_reports.lua [ARGUMENT OF bin/pdog]...
--
-- HEAP_REPORT_FOLDER: when the running app is notified (linux.notify_running_instance) and this folder has a file `request`, the app removes that file, writes
--   `report` and does nothing else. What is in the request: a detail of heap_report.lua. Nothing runs in between, so the app's idle work stays as it is.
-- APP_ROOT: the repository, or a copy of it, whose app is started. Default: this one
--: local platform_interface = require("computer.platform_interface")
local test_root = arg[0]:match("^(.*)/lua/pdog_tests/memory_usage/[^/]*$")
local app_root = os.getenv("APP_ROOT") or test_root
local report_folder = assert(os.getenv("HEAP_REPORT_FOLDER"), "HEAP_REPORT_FOLDER isn't set")
-- Loaded first, because lua/sandbox.lua restricts what later files can use.
local write_heap_report = dofile(test_root .. "/lua/pdog_tests/memory_usage/heap_report.lua")
dofile(app_root .. "/lua/sandbox.lua").modules(app_root .. "/lua/").install()

-- Returns whether a report was requested.
local function write_requested_heap_report()
	local request_path, unfinished_report_path = report_folder .. "/request", report_folder .. "/unfinished_report"
	local request_file = io.open(request_path, "rb")
	if not request_file then return false end
	local detail = request_file:read("*a")
	request_file:close()
	os.remove(request_path)
	local is_successful, error_message = xpcall(write_heap_report, debug.traceback, unfinished_report_path, detail)
	if not is_successful then
		local error_file = assert(io.open(unfinished_report_path, "wb"))
		error_file:write("error\t", tostring(error_message), "\n")
		error_file:close()
	end
	os.rename(unfinished_report_path, report_folder .. "/report")
	return true
end

local function create_computer(computer_options) return dofile(app_root .. "/lua/platform.lua")(computer_options) end
local function create_computer_with_heap_reports(computer_options)
	local computer = create_computer(computer_options) --: is(computer, platform_interface.Computer)
	local acquire_single_instance = computer.acquire_single_instance
	computer.acquire_single_instance = function(program_name, on_started_again)
		return acquire_single_instance(program_name, function()
			if not write_requested_heap_report() then on_started_again() end
		end)
	end
	return computer
end

-- From here on as in lua/pdog/start.lua.
local function read_whole_file(path)
	local file, error_message = io.open(path, "rb")
	if not file then return nil, error_message end
	local bytes = file:read("*a")
	file:close()
	return bytes
end
local function write_output(text)
	io.stdout:write(text)
	io.stdout:flush()
end
local start = require("pdog.startup.single_instance")({
	root = app_root, arguments = { unpack(arg) }, is_linux = true, getenv = os.getenv, exit = os.exit, execute = os.execute, read_file = read_whole_file,
	few = function(process_name) return create_computer({ root = app_root, only_c = true, process_name = process_name }) end,
	read_input = function() return (io.stdin:read("*a")) end, write = write_output, write_error = function(text) io.stderr:write(text) end,
})
if start then
	require("jit.opt").start("maxmcode=65536", "maxtrace=8000")
	require("pdog.startup.main")({ root = app_root, is_linux = true, computer = create_computer_with_heap_reports, exit = os.exit, execute = os.execute, write = write_output,
		guarded = function(guarded_function)
			local is_successful, error_message = xpcall(guarded_function, function(error_value) return debug.traceback(tostring(error_value), 2) end)
			return not is_successful and error_message or nil
		end }, start)
end
