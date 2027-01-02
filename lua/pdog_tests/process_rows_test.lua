-- The rows of running programs (processes.process_rows) from a made-up /proc.
local process_rows = require("processes.process_rows")
local support = ...
local eq = support.eq
local T = {}

local TICKS_PER_SECOND = 100

-- processes: by number: began_seconds (since the computer started), used_seconds, read_bytes (nil: /proc/PID/io can't be read), has_memory; name and
--   parent_process_number: optional
local function create_computer(processes, find_process_application)
	local computer = { now_ms = 0, uptime_seconds = 1000, processes = processes, due_functions = {}, find_process_application = find_process_application or function() end }
	local function read_file(path)
		if path == "/proc/uptime" then return ("%.2f 1.00\n"):format(computer.uptime_seconds) elseif path == "/proc/stat" then return "cpu 1\nbtime 1700000000\n" end
		local process_number, file_name = path:match("^/proc/(%d+)/(%w+)$")
		local process = computer.processes[tonumber(process_number)]
		if not process then return nil end
		if file_name == "stat" then
			return ("%d (%s) S %d 1 1 0 -1 0 0 0 0 0 %d 0 0 0 20 0 1 0 %d 1 1"):format(process_number, process.name or "program", process.parent_process_number or 1, process.used_seconds * TICKS_PER_SECOND, process.began_seconds * TICKS_PER_SECOND)
		elseif file_name == "status" then return "Name:\tprogram\nUid:\t7\t7\t7\t7\n" .. (process.has_memory and "VmRSS:\t 12 kB\nRssAnon:\t 8 kB\nRssFile:\t 4 kB\nRssShmem:\t 0 kB\n" or "")
		elseif file_name == "io" then return process.read_bytes and ("rchar: 1\nread_bytes: %d\nwrite_bytes: 0\n"):format(process.read_bytes) or nil end
		return ""
	end
	local listing = process_rows({ event_loop = { now_ms = function() return computer.now_ms end, schedule = function(run, due_ms) if due_ms then computer.due_functions[#computer.due_functions + 1] = run end end },
		numbers = function()
			local process_numbers = {}
			for process_number in pairs(computer.processes) do process_numbers[#process_numbers + 1] = process_number end
			return process_numbers
		end, read_file = read_file, program = function() end, user_name = function() return "somebody" end, find_process_application = computer.find_process_application, interval_ms = function() return 2000 end })
	function computer.list_rows()
		local row_by_process_number, result = {}, nil
		listing.list(function(listed) result = listed end)
		while not result do table.remove(computer.due_functions, 1)() end
		for _, row in ipairs(result.value.items) do
			local value_by_property_name = {}
			for _, row_property in ipairs(row.properties) do value_by_property_name[row_property.name] = row_property.number or row_property.text or row_property.unix_seconds end
			row_by_process_number[value_by_property_name.process_number] = value_by_property_name
		end
		return row_by_process_number
	end
	function computer.pass_seconds(seconds) computer.now_ms, computer.uptime_seconds = computer.now_ms + seconds * 1000, computer.uptime_seconds + seconds end
	return computer
end

function T.what_ran_before_the_first_look_has_the_average_since_it_began()
	local row = create_computer({ [5] = { began_seconds = 900, used_seconds = 50, read_bytes = 2000, has_memory = true } }).list_rows()[5]
	eq(row.processor_share, 0.5)
	eq(row.read_bytes_per_second, 20)
	eq(row.memory_bytes, 8192)
end

function T.shares_are_of_the_time_since_the_last_look()
	local computer = create_computer({ [5] = { began_seconds = 900, used_seconds = 50, read_bytes = 2000, has_memory = true } })
	computer.list_rows()
	computer.pass_seconds(4)
	computer.processes[5].used_seconds = 51
	-- It began a tenth of a second ago and used all of it: that isn't a whole processor since the last look.
	computer.processes[6] = { began_seconds = computer.uptime_seconds - 0.1, used_seconds = 0.1, read_bytes = 400, has_memory = true }
	local row_by_process_number = computer.list_rows()
	eq(row_by_process_number[5].processor_share, 0.25)
	eq(row_by_process_number[5].read_bytes_per_second, 0)
	eq(row_by_process_number[6].processor_share, 0.025)
	eq(row_by_process_number[6].read_bytes_per_second, 100)
end

function T.only_what_the_kernel_does_not_say_is_left_out()
	local row = create_computer({ [2] = { began_seconds = 0, used_seconds = 0, read_bytes = nil, has_memory = false } }).list_rows()[2]
	eq(row.read_bytes, nil)
	eq(row.read_bytes_per_second, nil)
	eq(row.processor_share, 0)
	-- A thread of the kernel has no memory of its own.
	eq(row.memory_bytes, 0)
end

function T.the_application_is_found_with_the_parents_and_again_for_another_program()
	local computer = create_computer({
		[5] = { began_seconds = 1, used_seconds = 0, name = "helper", parent_process_number = 9 },
		[9] = { began_seconds = 1, used_seconds = 0, name = "editor" },
	}, function(process_identity, parent)
		local name = process_identity.process_kernel_name
		return name == "editor" and "org.foo.Editor" or name == "helper" and parent and parent.parent_desktop_file_id or nil
	end)
	local row_by_process_number = computer.list_rows()
	eq(row_by_process_number[5].desktop_file_id, "org.foo.Editor")
	eq(row_by_process_number[9].desktop_file_id, "org.foo.Editor")
	computer.pass_seconds(4)
	computer.processes[9].name = "shell"
	eq(computer.list_rows()[9].desktop_file_id, nil)
end

return T
