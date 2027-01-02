-- A start with `do`: hands its action to the program that runs, or to one that it starts and that doesn't end with it, waits for the result and ends with it (docs/asking.md).
-- Only the C library is loaded for it, as for a start that passes on what to open.
--
--   calling({ c, memory, source, log, exit, environment, execute, read_input })(action, given, state, more): doesn't return. given: what came after the action's name: a JSON object, a path, or "". more: the other arguments; after a JSON object, the first that isn't an option is the path
--     state: the folder that `state=` named, or nil: where the system has such things
--     source: where the program's files are, for starting it. exit(status), environment(name), execute(line): os.exit, os.getenv and os.execute. read_input(): all of the standard input. write(text): to the standard output
local libc = require("c.libc")
local memories = require("bind.memory")
local asks = require("pdog.open_requests")
local launch_tokens = require("linux.launch_token")
local request_socket = require("linux.request_socket")
local json = require("web.json")

-- How long an instance may take until it listens, and how long one that is ending may take to be gone; between two looks at it (ms).
local STARTS_WITHIN_MS, ENDS_WITHIN_MS, AGAIN_MS = 20000, 1000, 50

-- Whether what a link in /proc/self/fd leads to is something that a person types into.
local function is_terminal(target)
	--: is(target, String)
	--: returns(Boolean)
	return target:find("^/dev/pts/") ~= nil or target:find("^/dev/tty") ~= nil or target == "/dev/console"
end

--: local Json = json.Json
--: Options = {
--:   c = libc.Library,
--:   memory = memories.Memory,
--:   source = String,
--:   log = Function({ String }, {}),
--:   exit = Function({ Number }, {}),
--:   environment = Function({ String }, { Optional(String) }),
--:   execute = Function({ String }, { Number }),
--:   read_input = Function({}, { Optional(String) }),
--:   write = Function({ String }, {}),
--: }
--: is_data_type(Options)

return function(o)
	--: is(o, Options)
	local c, memory, log = o.c, o.memory, o.log
	local files = require("linux.files")(c, memory)
	local on_disk, join = files.get_file_system(), require("path").join
	local function refuse(why)
		log(why)
		o.exit(asks.EXIT.wrong)
	end
	return function(action, given, state, more)
		local directory = state and on_disk.path_from_native_path(state)
		if state and not directory then refuse("Not a valid folder path for state=: " .. state .. ".") end
		if not directory then
			local state_home = o.environment("XDG_STATE_HOME") or ""
			if state_home == "" then state_home = join(o.environment("HOME") or "/", ".local/state") end
			directory = join(state_home, "pdog")
		end
		-- The one that runs is known by the folder that it was to use, also where that can't be written to and another stands in for it.
		local known_as = directory
		local place = require("linux.app_folders")(c, memory, files, o.environment, nil).choose_state_folder(known_as)
		local folder = place.path
		-- Where the one that runs listens: it can have chosen its folder when that could be written to, or when it couldn't. turn: after a socket at which nobody is, the next one is tried.
		local function sockets_there()
			--: returns(List(String))
			local there = {} --: is(there, List(String))
			for _, one in ipairs({ folder, unpack(place.list_other_existing_paths()) }) do
				local path = one .. "/asked/answer.socket"
				if on_disk.find_file_type(path) then there[#there + 1] = path end
			end
			return there
		end
		local function socket_at(turn)
			--: is(turn, Number)
			--: returns(String)
			local there = sockets_there()
			return there[turn % math.max(#there, 1) + 1] or folder .. "/asked/answer.socket"
		end
		local token = launch_tokens.find_launch_token(o.environment)
		-- An argument that isn't a JSON object is a path, so that the command can stand for an editor. Paths are seen from here, not from where the program was started.
		local fields = {} --: is(fields, Map(String, Json))
		if given:find("^%s*{") then
			local read = json.parse_surrogateescape(given)
			if type(read) ~= "table" or read.discriminator ~= "object" then return refuse("The arguments of “" .. action .. "” must be a JSON object, or a path.") end
			for name, value in pairs(read.fields) do fields[name] = value end
		elseif given ~= "" then fields.thing = given end
		-- A path after the needs, as a program adds one to its editor's command: EDITOR='pdog do ask {"closing":"accepts"}' in sh's quoting.
		if asks.TAKES_INPUT[action] and fields.thing == nil then
			for _, one in ipairs(more or {}) do if not one:find("^%l+=") then fields.thing = one break end end
		end
		local thing = fields.thing
		if type(thing) == "string" then fields.thing = on_disk.path_from_native_path(thing) or thing end
		local ticket = (files.random(8):gsub(".", function(one) return ("%02x"):format(one:byte() or 0) end))
		local ok, trouble = on_disk.create_private_directories(folder)
		if ok then ok, trouble = on_disk.create_private_directories(folder .. "/asked") end
		local input_path = asks.input_path(folder .. "/asked", ticket)
		local has_input = false
		if ok and asks.TAKES_INPUT[action] and fields.thing == nil and fields.new == nil then
			local from = on_disk.read_link("/proc/self/fd/0")
			if from and not is_terminal(from) and from ~= "/dev/null" then
				local input = o.read_input()
				if input and input ~= "" then
					has_input = true
					ok, trouble = on_disk.replace_file_without_sync(input_path, input)
				end
			end
		end
		local carried
		if ok then ok, trouble, carried = asks.new({ files = on_disk, directory = folder .. "/asked", now_unix_seconds = require("linux.processes").create_process_functions(c).now_unix_seconds, random_bytes = files.random }).put_action(action, next(fields) and json.serialize_surrogateescape({ discriminator = "object", fields = fields }) or "", token, ticket) end
		local socket = require("pdog.startup.socket_event_loop_implementation").create_socket_event_loop(c, memory, log)
		local await, answer, is_started, left = request_socket.create_request_sender(socket), nil, false, STARTS_WITHIN_MS
		local error_code = nil --: is(error_code, Optional(request_socket.RequestErrorCode))
		local function quoted(text)
			--: is(text, String)
			--: returns(String)
			return "'" .. text:gsub("'", "'\\''") .. "'"
		end
		-- The result that the app left before it ended (pdog.startup.action_results).
		local function left_result()
			--: returns(Optional(String))
			for _, one in ipairs({ folder, unpack(place.list_other_existing_paths()) }) do
				local path = asks.result_path(one .. "/asked", ticket)
				local result = on_disk.read_file(path)
				if result then
					on_disk.remove_file_or_link(path)
					return result
				end
			end
			return nil
		end
		-- For an action that was taken: whoever has it either listens or has left the result, and nobody else will do it. It isn't called again, as a call without a file is for the search window.
		local function result_of_taken()
			--: returns(Optional(String))
			for _, path in ipairs(sockets_there()) do
				local result = await(path, ticket, 0)
				if result then return result end
			end
			return left_result()
		end
		local turn = 0
		while ok and carried do
			local runs = require("linux.notify_running_instance").notify_running_instance(c, memory, "pdog " .. known_as)
			if not runs and not is_started then
				is_started = true
				if o.execute(("setsid -f %s %s </dev/null >/dev/null 2>&1"):format(quoted(o.source .. "/bin/pdog"), state and quoted("state=" .. known_as) or "")) ~= 0 then
					trouble = "the app can't be started"
					break
				end
			end
			-- One that runs listens already, unless it is ending: then it has taken nothing, and the next one is to.
			local within = runs and not is_started and math.min(left, ENDS_WITHIN_MS) or left
			repeat
				answer, trouble, error_code = await(socket_at(turn), ticket, 0)
				turn = turn + 1
				local is_waiting = not answer and on_disk.find_file_type(carried) ~= nil
				if is_waiting then
					socket.wait_for_events(AGAIN_MS)
					left, within = left - AGAIN_MS, within - AGAIN_MS
				end
			until not is_waiting or error_code ~= "nobody_listens" or within <= 0
			if not answer and not on_disk.find_file_type(carried) then answer, trouble = result_of_taken(), "the app ended first" end
			if answer or not on_disk.find_file_type(carried) or left <= 0 then break end
		end
		local said, text = (answer or ""):match("^(%d+)\n(.*)$")
		local status = said and tonumber(said)
		if not status or not text then
			-- If nobody took it, the next start isn't to do what this one gave up on.
			if carried then on_disk.remove_file_or_link(carried) end
			if has_input then on_disk.remove_file_or_link(input_path) end
			log("No answer: " .. tostring(trouble or "malformed reply"))
			return o.exit(asks.EXIT.unreachable)
		end
		-- What went wrong is for people; a result is for whoever called.
		if status == asks.EXIT.wrong then log(text) elseif status == asks.EXIT.unreachable then log("No answer: the app ended first") else o.write(text) end
		o.exit(status)
	end
end
