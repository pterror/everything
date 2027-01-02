-- Running a program that says with its exit code what became of it, and more on its output than one can throw away because of that.
--
--   whole_run.run(runner, steps, call, how, fail, next): next(ending) with what it said, whatever its code is. fail(Trouble) if it couldn't be started or was ended from
--     outside: unclear if it changes something. runner: a repositories.command_queue Runner. How: { is_change, network }. Whole: { code, output, said }
--   whole_run.expect(runner, steps, call, how, fail, next): the same, but anything else than 0 is a failure, with all that it said
--   whole_run.plain(text): without colors, which are for a terminal, and without lines at the end
local ended_program_results = require("programs.ended_program_results")
local results = require("results")
local running = require("repositories.command_queue")
local words = require("commands.argument_list")

local M = {}

--: How = { has_side_effects = Boolean, network = Optional(Boolean) }
--: Whole = { code = Number, output = String, stderr_text = String }

function M.plain(text)
	--: is(text, String)
	--: returns(String)
	return (text:gsub("\27%[[%d;]*m", ""):gsub("%s+$", ""))
end

function M.run(runner, steps, call, how, fail, next_)
	--: is(runner, running.Runner)
	--: is(steps, results.OperationSequence)
	--: is(call, words.Call)
	--: is(how, How)
	--: is(fail, Function({ results.ErrorResult }, {}))
	--: is(next_, Function({ Whole }, {}))
	--: returns()
	local output, said = {}, {}
	--: is(output, List(String)); is(said, List(String))
	local own, why, refusal = runner.program:run(call, { process_working_directory = runner.working_directory, environment = runner.environment, accepts_input = nil, allows_network = how.network, records_file_changes = nil }, {
		on_output = function(bytes) output[#output + 1] = bytes end, on_stderr = function(bytes) said[#said + 1] = bytes end, on_exit = function(ending)
			local code = ending.process_exit_code
			if code then return next_({ code = code, output = table.concat(output), stderr_text = table.concat(said) }) end
			ended_program_results.fail_for_program_ended_without_exit_code(runner.program.name, ending.was_stopped, how.has_side_effects, fail)
		end })
	if own then
		local run = own
		return steps.set_current_operation({ cancel = function() run:stop() end })
	end
	ended_program_results.fail_later_for_program_that_did_not_start(runner.event_loop, why, refusal, fail)
end

function M.expect(runner, steps, call, how, fail, next_)
	--: is(runner, running.Runner)
	--: is(steps, results.OperationSequence)
	--: is(call, words.Call)
	--: is(how, How)
	--: is(fail, Function({ results.ErrorResult }, {}))
	--: is(next_, Function({ Whole }, {}))
	--: returns()
	M.run(runner, steps, call, how, fail, function(whole)
		if whole.code == 0 then return next_(whole) end
		local text = M.plain(whole.stderr_text:find("%S") and whole.stderr_text or whole.output)
		if runner.is_busy_message(text) then return fail({ discriminator = "not now", error_message = text, retry_after_ms = nil }) end
		fail(results.failed(text ~= "" and text or ("%s ended with %d"):format(runner.program.name, whole.code)))
	end)
end

return M
