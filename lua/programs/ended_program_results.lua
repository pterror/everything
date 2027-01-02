-- The results for a program that was run to do something and gave no exit code, because it was ended or didn't start.
local results = require("results")

local M = {}

-- has_side_effects: whether it can have changed something, so that what happened is unknown.
function M.fail_for_program_ended_without_exit_code(program_name, was_stopped, has_side_effects, fail)
	--: is(program_name, String); is(was_stopped, Boolean); is(has_side_effects, Boolean); is(fail, Function({ results.ErrorResult }, {}))
	--: returns()
	if has_side_effects then return fail({ discriminator = "unclear", error_message = program_name .. " was ended while it changed something" }) end
	if was_stopped then return fail({ discriminator = "stopped" }) end
	fail({ discriminator = "not now", error_message = program_name .. " was ended", retry_after_ms = nil })
end

-- why, refusal: as the start of the program returned them. Calls fail later, as a result always comes later.
function M.fail_later_for_program_that_did_not_start(event_loop, why, refusal, fail)
	--: is(event_loop, results.EventLoop); is(why, Optional(String)); is(refusal, Optional(String)); is(fail, Function({ results.ErrorResult }, {}))
	--: returns()
	local reason = why or "it can't be started"
	event_loop.schedule(function()
		if refusal == "not_now" then fail({ discriminator = "not now", error_message = reason, retry_after_ms = nil }) else fail(results.failed(reason)) end
	end, event_loop.now_ms())
end

return M
