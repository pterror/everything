-- process_rows(options) -> the processes.program_rows.Listing of this computer's kernel: every process that /proc shows, with what it uses. options:
--   tools; numbers() -> the numbers of all processes (linux.proc_and_sys's list_process_ids); read_file(path) -> text or nil, for /proc alone
--   program(pid, began) -> the processes.running_program.RunningProgram of this process (processes.processes' `one`); nil: it has ended. Its functions become the row's
--   find_process_application(identity, parent): see processes.process_application. Asked once per process, and again when it runs another program
--   user_name(id) -> whose a user id is; nil: nobody knows, and the number is said. interval_ms(): between two times of looking, asked each time
--
-- Linux tells nobody without CAP_NET_ADMIN that a process began or ended, so each time is one pass over all of them: O(processes). Per process it reads `stat`. `status` and `io`
-- are read when the process has used the processor since the time before, as one that didn't run has neither read nor written nor taken memory, the second time, and for one in EVERY passes
-- anyway, so that nothing stays wrong for long. `cmdline` and `cgroup` are read once, and again when the name in `stat` is another. Measured in docs/lists.md.
--
-- It looks only while somebody follows it, or once for a `list`. Shares and rates are of the time since it looked before. For a process that began since then they are of the same time, and for
-- what ran already the first time it looked they are of the time since the process began, so it looks again soon.
-- What is counted: read_bytes and write_bytes of /proc/PID/io are what the process made the storage read and write, not what came from the cache; writes count when
-- the page is made dirty, not when it reaches the disk. They are readable for one's own processes only. Memory is RssAnon + RssShmem.
local listing = require("search.item_list")
local process_applications = require("processes.process_application")
local property = require("search.property")
local results = require("results")
local rows = require("processes.program_rows")
local running = require("processes.running_program")

--: Options = {
--:   event_loop = results.EventLoop,
--:   numbers = Function({}, { List(Number) }),
--:   read_file = Function({ String }, { Optional(String) }),
--:   program = Function({ Number, Number }, { Optional(running.RunningProgram) }),
--:   find_process_application = process_applications.FindProcessApplication,
--:   user_name = Function({ Number }, { Optional(String) }),
--:   interval_ms = Function({}, { Number }),
--: }
--: is_data_type(Options); extends(Options, process_applications.ProcessApplicationFinderHolder)
-- desktop_file_id: of its application; nil if there is none or is_application_searched is false.
-- began, ticks: as /proc/PID/stat has starttime and utime + stime. kernel_name: as it has the name, from which `name` and `command` were made. at_ms: when it was looked at. share, read_rate, written_rate: nil: there was no time before
--: Known = {
--:   pid = Number,
--:   began = Number,
--:   key = String,
--:   kernel_name = String,
--:   name = String,
--:   command = Optional(String),
--:   process_identity = process_applications.ProcessIdentity,
--:   is_application_searched = Boolean,
--:   desktop_file_id = Optional(String),
--:   parent = Number,
--:   state = String,
--:   ticks = Number,
--:   at_ms = Number,
--:   user = Optional(String),
--:   memory = Optional(Number),
--:   read = Optional(Number),
--:   written = Optional(Number),
--:   share = Optional(Number),
--:   read_rate = Optional(Number),
--:   written_rate = Optional(Number),
--:   row = Optional(rows.Row),
--:   pass = Number,
--:   is_measured = Boolean,
--:   started = Number,
--:   counted = Number,
--: }

-- include/asm-generic/param.h: USER_HZ, in which /proc counts time on every architecture that this runs on.
local TICKS = 100
-- How many are read before others have their turn.
local AT_ONCE = 64
local EVERY = 8
local MAX_FIRST_ARGUMENTS = 3
-- Between the first two looks.
local SECOND_PROCESS_LISTING_DELAY_MS = 500
-- A process that is younger when it's first looked at has used too little for a share of its time to say something.
local MIN_PROCESS_AGE_SECONDS_FOR_AVERAGES = 1
-- How many rows are told or listed at once.
local PART = 32
local STATES = { R = "running", S = "waiting", D = "waiting", I = "waiting", T = "paused", t = "paused" } --: is(STATES, Map(String, String))
-- proc_pid_stat(5): the state, the parent, utime and stime, and starttime, after the name, which can have anything in it.
local STAT = "^.*%) (%a) (%-?%d+) %-?%d+ %-?%d+ %-?%d+ %-?%d+ %d+ %d+ %d+ %d+ %d+ (%d+) (%d+) %-?%d+ %-?%d+ %-?%d+ %-?%d+ %-?%d+ %-?%d+ (%d+)"
local ENDED = "it has ended"

-- The loader's options that take a value (ld.so(8), and musl's ldso/dynlink.c).
local TAKES = { ["--library-path"] = true, ["--preload"] = true, ["--argv0"] = true, ["--audit"] = true, ["--inhibit-rpath"] = true, ["--glibc-hwcaps-prepend"] = true, ["--glibc-hwcaps-mask"] = true }
--: is(TAKES, Set(String))

-- The name of a program that was started through its dynamic loader ("ld-linux-x86-64.so.2 PROGRAM", as programs that bring their own libc are), where the kernel's name and the
-- first argument are the loader's. arguments: as /proc has them, each ended by a zero byte. nil: it wasn't started so
local DEEPEST = 64

local function loaded(arguments)
	--: is(arguments, String)
	--: returns(Optional(String))
	local parts = {} --: is(parts, List(String))
	for one in arguments:gmatch("[^%z]+") do parts[#parts + 1] = one end
	local loader = (parts[1] or ""):match("[^/]*$") or ""
	if not loader:find("^ld%-.*%.so") and not loader:find("^ld%d*%.so") then return nil end
	local at, called = 2, nil --: is(called, Optional(String))
	while (parts[at] or ""):sub(1, 2) == "--" do
		local option = parts[at]
		if option == "--argv0" then called = parts[at + 1] end
		at = at + (option and TAKES[option] and 2 or 1)
		if option == "--" then break end
	end
	local program = ((called or parts[at] or ""):match("[^/]*$"))
	return program ~= "" and program or nil
end

local function number(name, value)
	--: is(name, String); is(value, Number)
	--: returns(property.NumberProperty)
	local own = { discriminator = "number", name = name, number = value } --: is(own, property.NumberProperty)
	return own
end
local function text(name, value)
	--: is(name, String); is(value, String)
	--: returns(property.TextProperty)
	local own = { discriminator = "text", name = name, text = value } --: is(own, property.TextProperty)
	return own
end

return function(options)
	--: is(options, Options)
	local tools, read_file = options.event_loop, options.read_file
	local known, count = {}, 0 --: is(known, Map(Number, Known)); is(count, Number)
	local by_key = {} --: is(by_key, Map(String, Known))
	local began_at = nil --: is(began_at, Optional(Number))
	local followers = {} --: is(followers, List(results.EventListener(rows.Changes)))
	local waiting = {} --: is(waiting, List(Function({}, {})))
	local is_looking, passes, last_ms = false, 0, nil --: is(passes, Number); is(last_ms, Optional(Number))
	-- Since the computer started, suspended time included, as the kernel counts when a process began; nil: unknown.
	local uptime_seconds = nil --: is(uptime_seconds, Optional(Number))
	local users = {} --: is(users, Map(Number, String))

	local function user_of(id)
		--: is(id, Number)
		--: returns(String)
		local name = users[id]
		if not name then
			name = options.user_name(id) or tostring(id)
			users[id] = name
		end
		return name
	end

	-- Reads that process and tells its row, if something of it is another than before.
	local look_again = function(_) end --: is(look_again, Function({ Known }, {}))
	local function acts(own, act)
		--: is(own, Known)
		--: is(act, Function({ running.RunningProgram, results.ResultCallback(results.NoValue) }, { Optional(results.Operation) }))
		--: returns(Function({ results.ResultCallback(results.NoValue) }, { results.Operation }))
		return function(told)
			--: is(told, results.ResultCallback(results.NoValue))
			local program = options.program(own.pid, own.began)
			local running_now = program and act(program, function(result)
				look_again(own)
				told(result)
			end)
			return running_now or results.deliver_later(tools, told, results.failed(ENDED))
		end
	end

	-- After all processes of a pass are known, as it can depend on those above.
	local function find_desktop_file_id(own)
		--: is(own, Known)
		--: returns(Optional(String))
		if own.is_application_searched then return own.desktop_file_id end
		-- Before it asks for the parent's, should /proc name parents in a circle.
		own.is_application_searched = true
		local parent = known[own.parent]
		own.desktop_file_id = options.find_process_application(own.process_identity, parent and { parent_process_identity = parent.process_identity, parent_desktop_file_id = find_desktop_file_id(parent) } or nil)
		return own.desktop_file_id
	end
	local function row_of(own)
		--: is(own, Known)
		--: returns(rows.Row)
		local all = { text(property.names.title, own.name), number("process_number", own.pid), text("state", own.state) } --: is(all, List(property.Property))
		if own.command then all[#all + 1] = text("command", own.command) end
		local desktop_file_id = find_desktop_file_id(own)
		if desktop_file_id then all[#all + 1] = text("desktop_file_id", desktop_file_id) end
		if own.parent > 0 then
			local parent = known[own.parent]
			if parent then all[#all + 1] = text(listing.PARENT_KEY_PROPERTY_NAME, parent.key) end
		end
		if own.user then all[#all + 1] = text("user_name", own.user) end
		if began_at then all[#all + 1] = { discriminator = "time", name = "started_at", unix_seconds = began_at + own.began / TICKS } end
		if own.share then all[#all + 1] = number("processor_share", own.share) end
		if own.memory then all[#all + 1] = number("memory_bytes", own.memory) end
		if own.read_rate then all[#all + 1] = number("read_bytes_per_second", own.read_rate) end
		if own.written_rate then all[#all + 1] = number("written_bytes_per_second", own.written_rate) end
		if own.read then all[#all + 1] = number("read_bytes", own.read) end
		if own.written then all[#all + 1] = number("written_bytes", own.written) end
		if own.started > 0 then all[#all + 1] = number("started_count", own.started) end
		local before = own.row
		local row = { key = own.key, name = own.name, properties = all,
			pause = own.state ~= "paused" and acts(own, function(program, told) return program.pausing and program.pausing.pause(told) end) or nil,
			go_on = own.state == "paused" and acts(own, function(program, told) return program.pausing and program.pausing.go_on(told) end) or nil,
			ask_to_end = before and before.ask_to_end or acts(own, function(program, told) return program.ask_to_end(told) end),
			end_now = before and before.end_now or acts(own, function(program, told) return program.end_now(told) end) }
		--: is(row, rows.Row)
		own.row = row
		return row
	end

	-- What a process is called, its command or nil, and what its application is found by, from the name that the kernel has for it.
	local function name_process(pid, kernel_name)
		--: is(pid, Number); is(kernel_name, String)
		--: returns(String, Optional(String), process_applications.ProcessIdentity)
		local arguments = read_file(("/proc/%d/cmdline"):format(pid)) or ""
		-- The kernel keeps 15 bytes of the name of the file that was executed, which the first argument usually has whole. A name that is no beginning of that one is
		-- what the process called itself (prctl(2), PR_SET_NAME), and says more than its arguments do.
		local whole = (arguments:match("^[^%z]*") or ""):match("[^/]*$") or ""
		local name = kernel_name
		if whole:sub(1, #name) == name then name = loaded(arguments) or whole end
		local command = arguments:gsub("%z$", ""):gsub("%z", " ")
		local first_arguments = {} --: is(first_arguments, List(String))
		for argument in arguments:gmatch("[^%z]+") do
			if #first_arguments == MAX_FIRST_ARGUMENTS then break end
			first_arguments[#first_arguments + 1] = argument
		end
		return name, command ~= "" and command or nil, { process_display_name = name, process_kernel_name = kernel_name, first_process_arguments = first_arguments, process_control_groups = first_arguments[1] and read_file(("/proc/%d/cgroup"):format(pid)) or "" }
	end

	-- Whether it's there, and whether something of it is another than the time before.
	local function look(pid, now_ms)
		--: is(pid, Number); is(now_ms, Number)
		--: returns(Boolean, Boolean)
		local stat = read_file(("/proc/%d/stat"):format(pid))
		local state, parent, user_ticks, system_ticks, began = (stat or ""):match(STAT)
		local says = type(state) == "string" and STATES[state] or nil
		if not stat or not says or not began then return false, false end
		local ticks, start = (tonumber(user_ticks) or 0) + (tonumber(system_ticks) or 0), tonumber(began) or 0
		local own, is_new = known[pid], false
		if own and own.began ~= start then
			by_key[own.key] = nil
			own = nil
		end
		local kernel_name = stat:match("^%d+ %((.*)%) %a ") or ""
		-- A process that executes another program, or names itself, stays the same process.
		local is_renamed = own ~= nil and own.kernel_name ~= kernel_name
		if own and is_renamed then
			own.kernel_name = kernel_name
			own.name, own.command, own.process_identity = name_process(pid, kernel_name)
			own.is_application_searched = false
		end
		if not own then
			local name, command, identity = name_process(pid, kernel_name)
			own = { pid = pid, began = start, key = pid .. "-" .. start, kernel_name = kernel_name, name = name, command = command, process_identity = identity, is_application_searched = false, desktop_file_id = nil, parent = tonumber(parent) or 0, state = says, ticks = ticks, at_ms = now_ms,
				user = nil, memory = nil, read = nil, written = nil, share = nil, read_rate = nil, written_rate = nil, row = nil, started = 0, counted = 0, pass = passes, is_measured = false }
			--: is(own, Known)
			if not known[pid] then count = count + 1 end
			is_new = true
		end
		own.pass = passes
		local seconds = (now_ms - own.at_ms) / 1000
		local used = ticks - own.ticks
		if is_new then
			local last_look_ms, age_seconds = last_ms, uptime_seconds and uptime_seconds - start / TICKS
			local seconds_since_last_look = last_look_ms and (now_ms - last_look_ms) / 1000
			used = ticks
			seconds = seconds_since_last_look and age_seconds and age_seconds <= seconds_since_last_look and seconds_since_last_look or age_seconds and math.max(MIN_PROCESS_AGE_SECONDS_FOR_AVERAGES, age_seconds) or 0
		end
		local share = seconds > 0 and used / TICKS / seconds or own.share
		local is_other = is_new or is_renamed or says ~= own.state or share ~= own.share or (tonumber(parent) or 0) ~= own.parent
		own.state, own.parent = says, tonumber(parent) or 0
		if is_new or used > 0 or not own.is_measured or (pid + passes) % EVERY == 0 then
			own.is_measured = not is_new
			local status = read_file(("/proc/%d/status"):format(pid)) or ""
			local anonymous, shared, user = tonumber(status:match("\nRssAnon:%s*(%d+)") or ""), tonumber(status:match("\nRssShmem:%s*(%d+)") or ""), tonumber(status:match("\nUid:%s*(%d+)") or "")
			-- A thread of the kernel has no memory of its own, and no line about any.
			local memory = anonymous and (anonymous + (shared or 0)) * 1024 or status ~= "" and not status:find("\nVmRSS:", 1, true) and 0 or nil
			local whose = user and user_of(user) or nil
			local io = read_file(("/proc/%d/io"):format(pid)) or ""
			local read, written = tonumber(io:match("\nread_bytes: (%d+)") or ""), tonumber(io:match("\nwrite_bytes: (%d+)") or "")
			local read_rate, written_rate = own.read_rate, own.written_rate
			if seconds > 0 then
				local read_before, written_before = is_new and 0 or own.read, is_new and 0 or own.written
				read_rate = read and read_before and math.max(0, read - read_before) / seconds or nil
				written_rate = written and written_before and math.max(0, written - written_before) / seconds or nil
			end
			is_other = is_other or memory ~= own.memory or whose ~= own.user or read ~= own.read or written ~= own.written or read_rate ~= own.read_rate or written_rate ~= own.written_rate
			own.memory, own.user, own.read, own.written, own.read_rate, own.written_rate = memory, whose, read, written, read_rate, written_rate
		elseif not is_new and seconds > 0 and (own.read_rate or 0) + (own.written_rate or 0) > 0 then
			own.read_rate, own.written_rate, is_other = own.read_rate and 0, own.written_rate and 0, true
		end
		if seconds > 0 then own.share, own.ticks, own.at_ms = share, ticks, now_ms end
		if is_new then known[pid], by_key[own.key] = own, own end
		return true, is_other
	end

	-- In parts, as each row is written for who follows from afar.
	local function tell(changes)
		--: is(changes, rows.Changes)
		--: returns()
		if #changes.changed_rows == 0 and #changes.removed_keys == 0 then return end
		local at = 1
		local go_on = function() end
		go_on = function()
			local part = { changed_rows = {}, removed_keys = at == 1 and changes.removed_keys or {} } --: is(part, rows.Changes)
			for i = at, math.min(at + PART - 1, #changes.changed_rows) do part.changed_rows[#part.changed_rows + 1] = changes.changed_rows[i] end
			at = at + PART
			for _, follower in ipairs({ unpack(followers) }) do follower.on_event(part) end
			if at <= #changes.changed_rows then tools.schedule(go_on, tools.now_ms()) end
		end
		go_on()
	end
	look_again = function(own)
		if known[own.pid] ~= own or #followers == 0 then return end
		local is_there, is_other = look(own.pid, tools.now_ms())
		-- One that has ended is told by the next pass, which knows what it had started, too.
		if is_there and is_other and known[own.pid] == own then tell({ changed_rows = { row_of(own) }, removed_keys = {} }) end
	end

	local again = function() end
	-- One pass, others having their turn between its parts.
	local function pass()
		--: returns()
		if is_looking then return end
		is_looking = true
		passes = passes + 1
		if not began_at then began_at = tonumber((read_file("/proc/stat") or ""):match("\nbtime (%d+)") or "") end
		uptime_seconds = tonumber((read_file("/proc/uptime") or ""):match("^[%d.]+") or "")
		local numbers, at = options.numbers(), 1
		local changes = { changed_rows = {}, removed_keys = {} } --: is(changes, rows.Changes)
		local others = {} --: is(others, List(Known))
		local go_on = function() end
		go_on = function()
			local now_ms = tools.now_ms()
			for _ = 1, AT_ONCE do
				local pid = numbers[at]
				if not pid then
					for number_, own in pairs(known) do
						if own.pass ~= passes then
							known[number_], count = nil, count - 1
							if by_key[own.key] == own then
								by_key[own.key] = nil
								changes.removed_keys[#changes.removed_keys + 1] = own.key
							end
						end
					end
					-- How many each has started that still run, with what those started: what ends with it. DEEPEST bounds the way up, should /proc name parents in a circle.
					for _, own in pairs(known) do own.counted = 0 end
					for _, own in pairs(known) do
						local above = known[own.parent]
						for _ = 1, DEEPEST do
							if not above then break end
							above.counted = above.counted + 1
							above = known[above.parent]
						end
					end
					local is_listed = {} --: is(is_listed, Set(Known))
					for _, own in ipairs(others) do is_listed[own] = true end
					for _, own in pairs(known) do
						if own.counted ~= own.started then
							own.started = own.counted
							if not is_listed[own] then others[#others + 1] = own end
						end
					end
					-- After all are known, as a row names its parent by its key.
					for _, own in ipairs(others) do changes.changed_rows[#changes.changed_rows + 1] = row_of(own) end
					is_looking, last_ms = false, now_ms
					local heard = waiting
					waiting = {}
					for _, hear in ipairs(heard) do hear() end
					tell(changes)
					return again()
				end
				at = at + 1
				local before = known[pid]
				local is_there, is_other = look(pid, now_ms)
				local own = known[pid]
				if is_there and own then
					if before and before ~= own then changes.removed_keys[#changes.removed_keys + 1] = before.key end
					if is_other or not own.row then others[#others + 1] = own end
				end
			end
			tools.schedule(go_on, tools.now_ms())
		end
		tools.schedule(go_on, tools.now_ms())
	end
	again = function()
		tools.schedule(pass, nil)
		if #followers > 0 then tools.schedule(pass, tools.now_ms() + math.max(100, passes == 1 and math.min(SECOND_PROCESS_LISTING_DELAY_MS, options.interval_ms()) or options.interval_ms())) end
	end

	-- done() once what is known is no older than a time of looking.
	local function fresh(done)
		--: is(done, Function({}, {}))
		--: returns()
		local last = last_ms
		if not is_looking and last and tools.now_ms() - last <= math.max(100, options.interval_ms()) then return tools.schedule(done, tools.now_ms()) end
		waiting[#waiting + 1] = done
		pass()
	end

	local listed = { list = function(told)
		--: is(told, results.ResultCallback(results.ListPage(rows.Row)))
		local is_over = false
		fresh(function()
			if is_over then return end
			is_over = true
			local all = {} --: is(all, List(rows.Row))
			for _, own in pairs(known) do all[#all + 1] = own.row or row_of(own) end
			told(results.success_with_first_page_of_list(tools, all, PART, {}))
		end)
		return { cancel = function()
			if is_over then return end
			is_over = true
			told({ discriminator = "stopped" })
		end }
	end, find_row_by_key = function(key, told)
		--: is(key, String)
		--: is(told, results.ResultCallback(Optional(rows.Row)))
		local is_over = false
		fresh(function()
			if is_over then return end
			is_over = true
			local own = by_key[key]
			told(results.success(own and (own.row or row_of(own)) or nil))
		end)
		return { cancel = function()
			if is_over then return end
			is_over = true
			told({ discriminator = "stopped" })
		end }
	end, subscribe_to_changes = function(follower)
		--: is(follower, results.EventListener(rows.Changes))
		followers[#followers + 1] = follower
		follower.on_started({ can_have_missed_events = false })
		if #followers == 1 and not is_looking then again() end
		return { cancel = function()
			for i, one in ipairs(followers) do
				if one == follower then
					table.remove(followers, i)
					break
				end
			end
			if #followers == 0 then tools.schedule(pass, nil) end
		end }
	end }
	--: is(listed, rows.Listing)
	return listed
end
