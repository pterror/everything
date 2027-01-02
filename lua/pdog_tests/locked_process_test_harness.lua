-- For tests of what runs in locked processes, which answers only while sockets are heard.
--
--   create_locked_process_test_harness(support) -> {
--     raise_error(why): raises it, for what is to be told only when something goes wrong
--     idle_socket: one end of a pair, on which nothing arrives: receive(byte_count, timeout_ms) on it hears sockets for that long
--     socket_event_loop: the socket event loop. signal_process(process, number): support.locked's
--     started_processes: those that start_process started, the oldest first
--     forget_started_processes(): empties `started_processes`, which stays the same table
--     start_process(work): as support.locked's start, and notes the process in `started_processes`
--     replaceable_start_process: what start_process starts with, by default support.locked's start
--     wait_until(is_done, what): hears sockets until that is true, an error after a minute
--     wait_for_answer(ask) -> what ask(done) gives to done, which mustn't happen before ask returns
--   }
return function(support)
	local function fail(why) error(why, 0) end
	local sockets, _, pair = support.connections(fail)
	local idle, other_end = pair()
	local start, signal = support.locked(sockets, fail)
	local locked_process_harness = { raise_error = fail, idle_socket = idle, socket_event_loop = sockets, signal_process = signal, started_processes = {}, replaceable_start_process = start }
	function locked_process_harness.forget_started_processes()
		local processes = locked_process_harness.started_processes
		for index = #processes, 1, -1 do processes[index] = nil end
	end
	function locked_process_harness.start_process(work)
		local process, why = locked_process_harness.replaceable_start_process(work)
		locked_process_harness.started_processes[#locked_process_harness.started_processes + 1] = process
		return process, why
	end
	function locked_process_harness.wait_until(is_done, what)
		local give_up = support.now_ms() + 60000
		while not is_done() do
			assert(other_end.fd and support.now_ms() < give_up, "nothing happens" .. (what and ": " .. what or ""))
			idle:receive(16, 5)
		end
	end
	function locked_process_harness.wait_for_answer(ask)
		local value, why, is_done
		ask(function(...)
			value, why = ...
			is_done = true
		end)
		assert(not is_done, "it was there before the request")
		locked_process_harness.wait_until(function() return is_done end)
		return value, why
	end
	return locked_process_harness
end
