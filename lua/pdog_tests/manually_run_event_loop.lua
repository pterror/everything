-- An event loop that runs what is scheduled only while a test waits for a result: for tests of what does its work in slices.
--
--   create_manually_run_event_loop(support) -> { event_loop: now_ms, schedule, wait_for_result(start) -> what start(told) tells, wait_for_value(start) -> the value of that Result, or
--     an error with its error_message }
return function(support)
	local scheduled_functions = {}
	local manually_run_event_loop = { event_loop = { now_ms = function() return support.clock() * 1000 end,
		schedule = function(run_later) scheduled_functions[#scheduled_functions + 1] = run_later end } }
	function manually_run_event_loop.wait_for_result(start)
		local result, index = nil, 1
		start(function(started_result) result = started_result end)
		while not result do
			assert(scheduled_functions[index], "the operation has no result")()
			index = index + 1
		end
		scheduled_functions = {}
		return result
	end
	function manually_run_event_loop.wait_for_value(start)
		local result = manually_run_event_loop.wait_for_result(start)
		if result.discriminator ~= "done" then error(result.error_message, 2) end
		return result.value
	end
	return manually_run_event_loop
end
