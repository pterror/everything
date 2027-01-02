-- What the repositories have in common: running one program in one place, one thing after the other.
--
--   running.new({ tools, program, place, environment, is_busy }) -> a Runner. environment: what the program gets besides what all get. is_busy(said): whether what
--     it said means that somebody else is using the repository now
--   running.run(runner, steps, call, fail, next): next(output) if it returned 0, or else fail(Trouble)
--   running.look(...): the same, for a command that changes nothing: if it was ended from outside, that isn't unclear
--   running.ask(runner, steps, call, how, fail, next): the same as both, next(output, said): said: what it told people. how:
--     { is_change, input, environment, network }: input: what the program reads. environment: besides that of the runner. network: whether it needs that
--   running.queued(runner, start, told) -> a Running: start(steps, told) once all before it have told what became of them
--   running.clash(folder, tracked, wanted, steps, fail, next): next(path) with one of the paths `wanted` that would take the place of something that
--     isn't one of the paths `tracked`, or next(nil)
local commands = require("commands.process_runner")
local folders = require("folders.folder")
local places = require("commands.path_capabilities")
local ended_program_results = require("programs.ended_program_results")
local results = require("results")
local words = require("commands.argument_list")

local M = {}

--: Runner = { event_loop = results.EventLoop, program = commands.Program, working_directory = places.PathCapability, environment = List(String), is_busy_message = Function({ String }, { Boolean }), waiting = List(Function({}, {})), is_running = Boolean }
--: Options = { event_loop = results.EventLoop, program = commands.Program, working_directory = places.PathCapability, environment = List(String), is_busy_message = Function({ String }, { Boolean }) }
--: is_data_type(Options)

function M.new(options)
	--: is(options, Options)
	--: returns(Runner)
	return { event_loop = options.event_loop, program = options.program, working_directory = options.working_directory, environment = options.environment, is_busy_message = options.is_busy_message, waiting = {}, is_running = false }
end

--: How = { has_side_effects = Boolean, input = Optional(String), environment = Optional(List(String)), network = Optional(Boolean) }
function M.ask(runner, steps, call, how, fail, next_)
	--: is(runner, Runner)
	--: is(steps, results.OperationSequence)
	--: is(call, words.Call)
	--: is(how, How)
	--: is(fail, Function({ results.ErrorResult }, {}))
	--: is(next_, Function({ String, String }, {}))
	--: returns()
	local output, said, input, environment = {}, {}, how.input, {}
	--: is(output, List(String)); is(said, List(String)); is(environment, List(String))
	for _, one in ipairs(runner.environment) do environment[#environment + 1] = one end
	for _, one in ipairs(how.environment or {}) do environment[#environment + 1] = one end
	local own, why, refusal = runner.program:run(call, { process_working_directory = runner.working_directory, environment = environment, accepts_input = input ~= nil, allows_network = how.network, records_file_changes = nil }, {
		on_output = function(bytes) output[#output + 1] = bytes end, on_stderr = function(bytes) said[#said + 1] = bytes end, on_exit = function(ending)
			if ending.process_exit_code == 0 then return next_(table.concat(output), table.concat(said)) end
			local words_said = table.concat(said):gsub("%s+$", "")
			local code = ending.process_exit_code
			if code then
				if runner.is_busy_message(words_said) then return fail({ discriminator = "not now", error_message = words_said, retry_after_ms = nil }) end
				return fail(results.failed(words_said ~= "" and words_said or ("%s ended with %d"):format(runner.program.name, code)))
			end
			ended_program_results.fail_for_program_ended_without_exit_code(runner.program.name, ending.was_stopped, how.has_side_effects, fail)
		end })
	if own then
		local running = own
		if input then
			running:write(input)
			running:finish_input()
		end
		return steps.set_current_operation({ cancel = function() running:stop() end })
	end
	ended_program_results.fail_later_for_program_that_did_not_start(runner.event_loop, why, refusal, fail)
end

function M.run(runner, steps, call, fail, next_)
	--: is(runner, Runner); is(steps, results.OperationSequence); is(call, words.Call); is(fail, Function({ results.ErrorResult }, {}))
	--: is(next_, Function({ String }, {}))
	--: returns()
	M.ask(runner, steps, call, { has_side_effects = true }, fail, function(output) next_(output) end)
end
function M.run_read_only(runner, steps, call, fail, next_)
	--: is(runner, Runner); is(steps, results.OperationSequence); is(call, words.Call); is(fail, Function({ results.ErrorResult }, {}))
	--: is(next_, Function({ String }, {}))
	--: returns()
	M.ask(runner, steps, call, { has_side_effects = false }, fail, function(output) next_(output) end)
end

function M.queued(runner, start, told)
	--: is(runner, Runner)
	--: is(start, Function({ results.OperationSequence, results.ResultCallback(T) }, {})); is(told, results.ResultCallback(T))
	--: returns(results.Operation)
	local steps, has_begun, is_over = results.create_operation_sequence(), false, false
	local function go_on()
		local following = table.remove(runner.waiting, 1)
		runner.is_running = following ~= nil
		if following then following() end
	end
	local function begin()
		has_begun = true
		if is_over then return go_on() end
		start(steps, function(result)
			-- Before the next: whoever hears it can ask for something else first.
			told(result)
			go_on()
		end)
	end
	runner.waiting[#runner.waiting + 1] = begin
	if not runner.is_running then
		runner.is_running = true
		runner.event_loop.schedule(go_on, runner.event_loop.now_ms())
	end
	return { cancel = function()
		if has_begun then return steps.operation.cancel() end
		if is_over then return end
		is_over = true
		runner.event_loop.schedule(function() told({ discriminator = "stopped" }) end, runner.event_loop.now_ms())
	end }
end

function M.clash(folder, tracked, wanted, steps, fail, next_)
	--: is(folder, folders.Folder)
	--: is(tracked, Set(String))
	--: is(wanted, List(String))
	--: is(steps, results.OperationSequence)
	--: is(fail, Function({ results.ErrorResult }, {}))
	--: is(next_, Function({ Optional(String) }, {}))
	--: returns()
	-- Only the folders on the way to a path that isn't tracked yet are looked into, and what is where a file is to be.
	local places_to_be, on_the_way, is_any = {}, {}, false
	--: is(places_to_be, Set(String)); is(on_the_way, Set(String))
	for _, path in ipairs(wanted) do
		if not tracked[path] then
			places_to_be[path], is_any = true, true
			local up = path:match("^(.*)/")
			while up do
				on_the_way[up] = true
				up = up:match("^(.*)/")
			end
		end
	end
	local function look(at, prefix, is_inside, done)
		--: is(at, folders.Folder)
		--: is(prefix, String)
		--: is(is_inside, Boolean)
		--: is(done, Function({ Optional(String) }, {}))
		--: returns()
		steps.set_current_operation(results.list_all_ignoring_data_losses(at.list, function(listed)
			--: is(listed, results.Result(List(folders.Entry)))
			if listed.discriminator ~= "done" then return fail(listed) end
			local left = listed.value
			local function go()
				--: returns()
				local entry = table.remove(left)
				if not entry then return done(nil) end
				local path = prefix .. entry.name
				local matters = is_inside or places_to_be[path] or on_the_way[path]
				if not matters then return go() end
				if entry.discriminator == "folder" then
					return look(entry, path .. "/", is_inside or places_to_be[path] == true, function(found)
						if found then done(found) else go() end
					end)
				end
				if tracked[path] then return go() end
				return done(path)
			end
			go()
		end))
	end
	if not is_any then return next_(nil) end
	look(folder, "", false, next_)
end

return M
