-- Starts the program: gives pdog.startup.program_selection and pdog.startup.main what only LuaJIT's outside can do (sandbox.lua). Only names are checked in this file, so there is nothing else in it, and each function here has to give
-- exactly what the Outside of those two says. That `computer` gives a Computer is proven where the table is made (platform.lua).
--
--   bin/pdog           opens finding, if it runs already: something for a key of the desktop
--   bin/pdog PATH...   opens files and folders, in the instance that runs already if there is one. Also file:// addresses; what comes after "--" is always a path
--   bin/pdog drop=FILE opens what was dropped on another program, such as the shell that draws the desktop, as pdog.external_drop describes it; drop=- reads it from the input. If the program doesn't run yet, that
--                            starts it as a program of its own and ends at once, so that it doesn't end with whoever called it
--   bin/pdog do ACTION [ARGUMENTS]  does an action that needs no window, such as shelf or capture_screen: something for a key of the desktop. ARGUMENTS: a JSON object
--                            It waits for the action and prints its result (docs/asking.md). It ends with 0: done, or the person accepted; 1: they gave up;
--                            2: they closed the window without answering; 3: the program ended first or couldn't be started; 4: the command was wrong
--   bin/pdog state=DIR where it keeps what is open, instead of where the system has such things
--   bin/pdog web=PATH  also shares that file or folder with a browser on this computer, only to be read and until the program ends, and prints the link
--   bin/pdog change=PATH  the same, and it can be changed there
--   bin/pdog serve=FOLDER [port=8080] [listen=ADDRESS]... [host=NAME]... [prefix=PATH]  serves a folder as a static website, without windows and until Ctrl+C. FOLDER can also be an archive, a
--                            folder in one, or an sftp:// address (pdog.startup.folder_server)
--   bin/pdog start=MODULE [ARGUMENT]...  starts another program than the app, from where it is and not from a copy: a module of lua/ that returns a function. That is handed `outside` as it is
--                            below, with `extended`, and returns whether all went well. Elsewhere: bin/luajit lua/pdog/start.lua start=MODULE [ARGUMENT]...
local root = (arg[0]:match("^(.*)/[^/]*$") or ".") .. "/../.."
-- sandbox.lua takes it away.
local dump = string.dump
local sandbox = dofile(root .. "/lua/sandbox.lua")
local modules = sandbox.modules(root .. "/lua/")
modules.install()

-- LuaJIT's own error at Ctrl+C.
local INTERRUPTED = "interrupted!"
local function computer(opts) return dofile(root .. "/lua/platform.lua")(opts) end

local function guarded(f)
	local ok, trouble = xpcall(f, function(e)
		e = tostring(e)
		return e:sub(-#INTERRUPTED) == INTERRUPTED and INTERRUPTED or debug.traceback(e, 2)
	end)
	return not ok and trouble or nil
end

local outside = {
	root = root,
	arguments = { unpack(arg) },
	is_linux = jit.os == "Linux",
	processor_architecture_name = jit.arch == "arm64" and "aarch64" or "x86_64",
	few = function(process_name) return computer({ root = root, only_c = true, process_name = process_name }) end,
	getenv = os.getenv,
	exit = os.exit,
	execute = os.execute,
	read_file = function(path)
		local file, why = io.open(path, "rb")
		if not file then return nil, why end
		local bytes, trouble = file:read("*a")
		file:close()
		return bytes, trouble
	end,
	read_input = function() return (io.stdin:read("*a")) end,
	write = function(text)
		io.stdout:write(text)
		io.stdout:flush()
	end,
	write_error = function(text) io.stderr:write(text) end,
}
-- A table's names: true, or for a table among its values, down to `depth` of them, a table of its names
local function names_of(value, depth)
	if type(value) ~= "table" or depth == 0 then return true end
	local names = {}
	for name, field in pairs(value) do names[name] = names_of(field, depth - 1) end
	return names
end
-- What a program gets that is started by its name, besides what the app does:
--   modules: of sandbox.lua, and names. programs() -> lua/script_host.lua, for what starts other programs and changes files. runner: the file of LuaJIT that runs this
--   clock(): processor time, in seconds. unix_time(). random(seed) -> math.random, started from the seed. collectgarbage
--   luajit: version, os, arch, and what loads and looks at code: load(text, name, globals), globals_of(function), dump(function): its bytecode without debug information, util: jit.util,
--     buffer: string.buffer
--     tune(pause, step, option...): of the collector, and for jit.opt.start. counted(most, body) -> as pcall(body) says, and how many thousand instructions it took: there may be no more than `most`
--     has() -> { globals, modules }: the names that this LuaJIT has
local function extended()
	-- Programs that are started by name can open a worker process, which needs this constructor. The app passes it in pdog.startup.main.
	outside.computer = function(computer_options)
		local computer_options_with_event_loop_constructor = { create_socket_event_loop = require("pdog.startup.socket_event_loop_implementation").create_socket_event_loop, create_image_encoder = require("pdog.startup.image_encoders").create_image_encoder }
		for option_name, option_value in pairs(computer_options) do computer_options_with_event_loop_constructor[option_name] = option_value end
		return computer(computer_options_with_event_loop_constructor)
	end
	-- For a worker process that a module started by name is: its WorkerContext (worker_process.lua), or nil.
	outside.open_worker_context = function(parent_process_id, process_name, create_database_opener)
		return outside.computer({ root = root, companion_of = parent_process_id, process_name = process_name, create_database_opener = create_database_opener })
	end
	outside.guarded = guarded
	outside.modules, outside.names, outside.runner = sandbox.modules, sandbox.list_provided_names, arg[-1]
	outside.clock, outside.unix_time, outside.collectgarbage = os.clock, os.time, collectgarbage
	outside.random = function(seed)
		math.randomseed(seed)
		return math.random
	end
	local programs
	outside.programs = function()
		programs = programs or dofile(root .. "/lua/script_host.lua")(root, modules, true)
		return programs
	end
	outside.luajit = {
		version = jit.version, os = jit.os, arch = jit.arch,
		load = function(text, name, globals) return load(text, "=" .. name, "t", globals) end,
		globals_of = getfenv,
		dump = function(code) return dump(code, "sd") end,
		util = require("jit.util"), buffer = require("string.buffer"),
		tune = function(pause, step, ...)
			collectgarbage("setpause", pause)
			collectgarbage("setstepmul", step)
			require("jit.opt").start(...)
		end,
		counted = function(most, body)
			jit.off()
			local count = 0
			debug.sethook(function()
				count = count + 1
				if count > most then error("endless", 0) end
			end, "", 1000)
			local good, message = pcall(body)
			debug.sethook()
			jit.on()
			return good, message, count
		end,
		has = function()
			local globals, own = {}, {}
			for name in pairs(package.preload) do own[name] = true end
			for name, module in pairs({ ffi = require("ffi"), ["jit.opt"] = require("jit.opt"), ["jit.profile"] = require("jit.profile"), ["jit.util"] = require("jit.util"),
				["string.buffer"] = require("string.buffer") }) do own[name] = names_of(module, 1) end
			for name, value in pairs(_G) do
				globals[name] = name == "_G" or name == "arg" or names_of(value, 2)
				if type(value) == "table" and name ~= "arg" then own[name] = globals[name] end
			end
			globals.string.dump = true
			return { globals = globals, modules = own }
		end,
	}
	return outside
end
local named = (arg[1] or ""):match("^start=(.*)$")
if named then
	table.remove(outside.arguments, 1)
	os.exit(modules.require(named)(extended()) == true)
end
local app_outside = { root = outside.root, is_linux = outside.is_linux, computer = computer, exit = outside.exit, execute = outside.execute, write = outside.write, guarded = guarded }
local start = require("pdog.startup.program_selection")(outside, app_outside)
if start then
	-- With LuaJIT's defaults of 1000 traces and 2 MB, all compiled code is thrown away after about every eleventh step of the wheel in a text, and compiled again.
	-- That takes a third of the time (docs/screens.md, "From the input to the picture").
	require("jit.opt").start("maxmcode=65536", "maxtrace=8000")
	require("pdog.startup.main")(app_outside, start)
end
