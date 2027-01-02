-- The first part of every start: reads the arguments and, if the program runs already, passes them on to it and ends. Only the C library is loaded for that, so nothing that a window needs is required here.
--
--   passing(outside) -> what this start is to do, as nobody else did it. Where it's done, or was called wrongly, the process has ended by then (nil is only for the checker, which can't say that). outside:
--     root: the folder with lua/, native/ and data/. arguments: those of the command line, without the program. is_linux: whether this is Linux
--     processor_architecture_name: as the folders of native/ name it, such as "x86_64"
--     few(process_name) -> what is there with the C library alone. process_name: nil: the process keeps the one it has
--     getenv(name). exit(status): doesn't return. execute(line) -> the status of a command of the system's shell, 0: it went well. read_file(path) -> the content, or nil and why
--     read_input(): all of the standard input. write(text), write_error(text): at once, to the standard output and the standard error
local asks = require("pdog.open_requests")
local libc = require("c.libc")
local files_on_disk
 = require("files.file_system")
--: local libraries = require("library_process.libraries")
--: local sqlite = require("tables.sqlite")
--: local worker_processes = require("worker_process")
local memories = require("bind.memory")

--: extends(files_on_disk.FileSystem, asks.Tools)

--: Few = { c = libc.Library, memory = memories.Memory }
--: Outside = {
--:   root = String,
--:   arguments = List(String),
--:   is_linux = Boolean,
--:   processor_architecture_name = String,
--:   few = Function({ Optional(String) }, { Few }),
--:   getenv = Function({ String }, { Optional(String) }),
--:   exit = Function({ Number }, {}),
--:   execute = Function({ String }, { Number }),
--:   read_file = Function({ String }, { Optional(String), Optional(String) }),
--:   read_input = Function({}, { Optional(String) }),
--:   write = Function({ String }, {}),
--:   write_error = Function({ String }, {}),
--:   open_worker_context = Optional(Function({ String, String, Function({ libraries.LibraryStarterOptions }, { Function({ String }, { sqlite.DatabaseClient }) }) }, { Optional(worker_processes.WorkerContext) })),
--: }
-- open_worker_context(parent_process_id, process_name, create_database_opener): for a module that start.lua started by name as a worker process: its context
--   (worker_process.lua), or nil if the process that started it has already ended
-- log(message): to the standard error. source: where this version was copied from (bin/pdog), or where it is: the command that people know, and the one that is updated
-- state: the folder that `state=` named. web: what `web=` or `change=` named; can_change: with the latter. dropped: what was dropped on another program; is_handed: it came through the input
-- named: the paths, as they were written. action, arguments: of `do`. is_passed: the program that runs has been given it already, but didn't answer
--: Start = {
--:   log = Function({ String }, {}),
--:   source = String,
--:   state = Optional(String),
--:   web = Optional(String),
--:   can_change = Boolean,
--:   dropped = Optional(String),
--:   is_handed = Boolean,
--:   named = List(String),
--:   action = Optional(String),
--:   arguments = String,
--:   is_passed = Boolean,
--: }

-- What LuaJIT raises at Ctrl+C ends with this.
local INTERRUPTED = "interrupted!"

local function passing(outside)
	--: is(outside, Outside)
	--: returns(Optional(Start))
	local root = outside.root
	local function log(message)
		--: is(message, String)
		--: returns()
		if message:sub(-#INTERRUPTED) == INTERRUPTED then error(INTERRUPTED, 0) end
		outside.write_error(message .. "\n")
	end
	-- Where this version was copied from (bin/pdog), or where it is: the command that people know, and the one that is updated.
	local source = outside.read_file(root .. "/source") or root
	local state, on_web, can_change = nil, nil, false --: is(state, Optional(String)); is(on_web, Optional(String))
	local dropped, is_handed = nil, false --: is(dropped, Optional(String))
	local named, is_path = {}, false
	-- `do ID [ARGUMENTS]` is an action for the running program, or for this one.
	local action, action_args, arguments = asks.action_in(outside.arguments)
	for _, one in ipairs(arguments) do
		local where = not is_path and one:match("^state=(.+)$") or nil
		local shares = not is_path and one:match("^web=(.+)$") or nil
		local changes = not is_path and one:match("^change=(.+)$") or nil
		local from = not is_path and one:match("^drop=(.+)$") or nil
		if where then state = where
		elseif from then
			is_handed = from == "-"
			local given, trouble = nil, nil
			if is_handed then given = outside.read_input() else given, trouble = outside.read_file(from) end
			if not given then
				log("Can't read what was dropped: " .. tostring(trouble))
				outside.exit(1)
				return nil
			end
			dropped = given
		elseif shares or changes then on_web, can_change = shares or changes, changes ~= nil
		elseif one == "--" and not is_path then is_path = true
		elseif one:sub(1, 1) == "-" and not is_path then
			log("Unknown option " .. one .. "\nUsage: pdog [drop=FILE] [state=DIR] [web=PATH] [change=PATH] [--] [PATH...]\n       pdog do ACTION [JSON-OBJECT]\n       pdog serve=FOLDER [port=NUMBER] [listen=ADDRESS]... [host=NAME]... [prefix=PATH]")
			outside.exit(1)
			return nil
		else named[#named + 1] = one end
	end
	if action and not action:find("^[%w_.]+$") then
		log("Usage: pdog do ACTION [JSON-OBJECT]\nTo open a file named “do”: pdog -- do\nExit status: 0 done or accepted, 1 canceled, 2 window closed without an answer, 3 the app ended first or couldn't be started, 4 invalid command")
		outside.exit(asks.EXIT.wrong)
		return nil
	end
	-- If the program runs already, a start only passes on what to open, or calls up finding. That is done with the C library alone: loading all that a program with windows needs
	-- takes about six times as long. In the same order as below: what to open is written before the other is told. The folder is the one that the system has for the state.
	local is_passed = false
	-- An action is handed over with a ticket, and the start waits for its result at the program's socket (pdog.startup.run_action).
	if outside.is_linux and action and not on_web then
		local few = outside.few(require("pdog.startup.process_names").name("pdog/start"))
		require("pdog.startup.run_action")({ c = few.c, memory = few.memory, source = source, log = log, exit = outside.exit, environment = outside.getenv, execute = outside.execute, read_input = outside.read_input, write = outside.write })(action, action_args, state, arguments)
	end
	if outside.is_linux and not state and not on_web then
		local few = outside.few(nil)
		local files = require("linux.files")(few.c, few.memory)
		local on_disk, join = files.get_file_system(), require("path").join
		local state_home, token = outside.getenv("XDG_STATE_HOME") or "", require("linux.launch_token").find_launch_token(outside.getenv)
		if state_home == "" then state_home = join(outside.getenv("HOME") or "/", ".local/state") end
		local directory = join(state_home, "pdog")
		local wanted, not_there = asks.files_in(named, on_disk)
		if (#named == 0 or #wanted > 0) and on_disk.find_file_type(directory) == "dir" then
			local asking = asks.new({ files = on_disk, directory = directory .. "/asked", now_unix_seconds = require("linux.processes").create_process_functions(few.c).now_unix_seconds, random_bytes = files.random })
			if #wanted > 0 or token and not dropped then is_passed = asking.put(wanted, token) == true end
			if dropped and asking.put_given(dropped, token) then dropped, is_passed = nil, true end
			if (is_passed or #wanted == 0 and not token and not dropped) and require("linux.notify_running_instance").notify_running_instance(few.c, few.memory, "pdog " .. directory) then
				for _, one in ipairs(not_there) do log(one) end
				outside.exit(#not_there == 0 and 0 or 1)
				return nil
			end
		end
	end
	local start = { log = log, source = source, state = state, web = on_web, can_change = can_change, dropped = dropped, is_handed = is_handed, named = named, action = action, arguments = action_args, is_passed = is_passed } --: is(start, Start)
	return start
end

return passing
