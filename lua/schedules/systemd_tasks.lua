-- systemd_tasks({ tools, service, analyze, place, journal }) -> the schedules.task.Tasks that are timers of systemd. service: org.freedesktop.systemd1, as for processes.systemd_units: that of the system. analyze:
-- systemd-analyze, as linux.commands opens it, and place: where to run it. It must not have a TZ of its own, or it counts in other days than systemd. journal: logs.journal's, or nil: then nobody
-- can say when something ran. list_runs fails if whoever runs this doesn't see all of the journal. known_since is its oldest entry of systemd, or the oldest that was read. A run without an end is "cut short"
-- if the computer was started anew since, and "unknown" otherwise. What was held back by a condition in the unit counts as not run
--
-- A run comes up to a minute after it was due, unless the timer says otherwise (AccuracySec, RandomizedDelaySec): slack_seconds should be more. Times that depend on something else, such as some
-- time after the computer was started, can't be listed: list_due fails then. Holding one also takes it out of what is started with the computer, which fails where that can't be changed. One that was never in it, and
-- can't be, makes up for what was due when it's let go, if it ran since the computer was started.
local days = require("times.days")
local commands = require("commands.process_runner")
local journals = require("logs.journal")
local journalctl = require("commands.made.journalctl")
local http = require("net.http")
local manager = require("dbus.made.org_freedesktop_systemd1_Manager")
local places = require("commands.path_capabilities")
local results = require("results")
local runs = require("repositories.command_queue")
local services = require("dbus.service")
local systemd_analyze = require("commands.made.systemd_analyze")
local systemd_units = require("processes.systemd_units")
local tasks = require("schedules.task")
local timer_made = require("dbus.made.org_freedesktop_systemd1_Timer")
local hash = require("web.hash")

--: Options = { tools = results.EventLoop, service = services.Service, analyze = commands.Program, place = places.PathCapability, journal = Optional(journals.Journal) }

-- systemd's catalog of messages: what a unit does. FINISHED: that it was started, which for a oneshot is that it did its work
local FINISHED, SUCCEEDED, FAILED = "39f53479d3a045ac8e11786248231fbf", "7ad2d189f7e94e70a38c781354912448", "d9b373ed55a64feb8242e02dbe79a49c"
local LINES = 5000
local OF_SYSTEMD = journalctl.itself.text("_PID=1")

local function seconds(raw)
	--: is(raw, journals.Raw)
	--: returns(Number)
	return (tonumber(raw.first_value_by_name.__REALTIME_TIMESTAMP or "") or 0) / 1e6
end

-- "    Next elapse: Thu 2023-11-16 03:00:00 CET", and then the same in UTC if that is something else
local function times_of(output)
	--: is(output, String)
	--: returns(List(Number))
	local all = {} --: is(all, List(Number))
	for line in output:gmatch("[^\n]+") do
		local label = line:match("^%s*([^:]+):")
		if label then
			local is_new, is_utc = label:find("^Next elapse") or label:find("^Iteration"), label == "(in UTC)"
			local year, month, day, hour, minute, second, zone = line:match("(%d%d%d%d)%-(%d%d)%-(%d%d) (%d%d):(%d%d):(%d%d%.?%d*) (%S+)")
			if (is_new or is_utc) and year and month and day and hour and minute and second then
				local at = days.day_number_from_date(tonumber(year) or 1970, tonumber(month) or 1, tonumber(day) or 1) * 86400 + (tonumber(hour) or 0) * 3600 + (tonumber(minute) or 0) * 60 + (tonumber(second) or 0)
				if is_utc or zone == "UTC" then all[#all + 1] = at end
			end
		end
	end
	return all
end

return function(options)
	--: is(options, Options)
	local tools, journal = options.tools, options.journal
	local units = systemd_units.new(tools, options.service)
	local runner = runs.new({ event_loop = tools, program = options.analyze, working_directory = options.place, environment = { "LC_ALL=C" }, is_busy_message = function() return false end })

	local function list_runs(unit)
		--: is(unit, String)
		--: returns(Optional(Function({ results.ResultCallback(tasks.History) }, { results.Operation })))
		return journal and function(told)
			--: is(told, results.ResultCallback(tasks.History))
			local steps = results.create_operation_sequence()
			units.look_service(steps, unit, told, function(both)
				local is_oneshot = both.service.Type == "oneshot"
				-- Its bytes there, and in the journal how they are written.
				local current = hash.hex_from_bytes((both.unit.InvocationID or ""))
				local is_active = both.unit.ActiveState ~= "inactive" and both.unit.ActiveState ~= "failed"
				-- next(what is asked for, the oldest and the newest entry of systemd). The oldest is asked for first: it may be gone in a moment.
				local function read(next_)
					--: is(next_, Function({ List(journals.Raw), Optional(journals.Raw), Optional(journals.Raw) }, {}))
					--: returns()
					journal.read(steps, { journalctl.itself.lines("+1"), OF_SYSTEMD }, told, function(oldest)
						journal.read(steps, { journalctl.itself.lines("1"), OF_SYSTEMD }, told, function(newest)
							journal.read(steps, { journalctl.itself.reverse(), journalctl.itself.lines(tostring(LINES)), OF_SYSTEMD, journalctl.itself.text("UNIT=" .. unit) }, told, function(raws)
								next_(raws, oldest[1], newest[1])
							end)
						end)
					end)
				end
				read(function(raws, oldest, newest)
					local all, by_invocation = {}, {}
					--: is(all, List(tasks.Run)); is(by_invocation, Map(String, tasks.Run))
					for _, raw in ipairs(raws) do
						local first = raw.first_value_by_name
						local invocation, message, at = first.INVOCATION_ID, first.MESSAGE_ID, seconds(raw)
						if invocation then
							-- The newest come first, so what is known at first is how it ended.
							local known = by_invocation[invocation]
							local run = known
							if not run then
								local is_now, is_of_before = is_active and invocation:lower() == current, newest and first._BOOT_ID ~= newest.first_value_by_name._BOOT_ID
								run = { began_at_unix_seconds = at, ended_at_unix_seconds = nil, became = "running", why = nil }
								--: is(run, tasks.Run)
								if is_of_before then run.became, run.why = "cut short", "the computer went off"
								elseif not is_now then run.became, run.why = "unknown", "systemd didn't say how it ended" end
							end
							run.began_at_unix_seconds = math.min(run.began_at_unix_seconds, at)
							if message == FAILED then
								run.became, run.ended_at_unix_seconds, run.why = "failed", at, first.UNIT_RESULT and "systemd says: " .. first.UNIT_RESULT
							elseif message == FINISHED and is_oneshot or message == SUCCEEDED and not is_oneshot then
								if run.became ~= "failed" then run.became, run.ended_at_unix_seconds, run.why = "went well", at, nil end
							elseif message == SUCCEEDED and run.became ~= "failed" and run.became ~= "went well" then
								-- A oneshot that ends without having finished was stopped by somebody.
								run.became, run.ended_at_unix_seconds, run.why = "cut short", at, "it was stopped"
							end
							if not known then all[#all + 1], by_invocation[invocation] = run, run end
						end
					end
					table.sort(all, function(a, b) return a.began_at_unix_seconds > b.began_at_unix_seconds end)
					local last, since = raws[LINES], oldest and seconds(oldest)
					if last then since = seconds(last) end
					local history = { runs = all, known_since_unix_seconds = since } --: is(history, tasks.History)
					told(results.success(history))
				end)
			end)
			return steps.operation
		end or nil
	end

	local function task_of(name, about, is_active, file_state, timer)
		--: is(name, String)
		--: is(about, Optional(String))
		--: is(is_active, Boolean)
		--: is(file_state, Optional(String))
		--: is(timer, timer_made.Properties)
		--: returns(tasks.Task)
		local unit = timer.Unit or name:gsub("%.timer$", ".service")
		local specs, texts = {}, {}
		--: is(specs, List(String)); is(texts, List(String))
		for _, one in ipairs(timer.TimersCalendar or {}) do specs[#specs + 1], texts[#texts + 1] = one.item2, one.item2 end
		local relative = timer.TimersMonotonic or {}
		for _, one in ipairs(relative) do texts[#texts + 1] = ("%gs after %s"):format(systemd_units.seconds(one.item2) or 0, (one.item1:gsub("USec$", ""))) end
		-- systemctl(1), is-enabled: others are started because of something else, and nothing can be changed there.
		local can_be_enabled = file_state == "enabled" or file_state == "disabled"

		local function changing(is_held)
			--: is(is_held, Boolean)
			--: returns(Function({ results.ResultCallback(results.NoValue) }, { results.Operation }))
			return function(told)
				--: is(told, results.ResultCallback(results.NoValue))
				local steps = results.create_operation_sequence()
				local function finish() units.run_job(steps, is_held and "stop" or "start", name, told, function() told(results.success_without_value) end) end
				if not can_be_enabled then
					finish()
					return steps.operation
				end
				local function reload() units.call(steps, function(to, how, done) return manager.call.Reload(to, how, done) end, told, finish) end
				if is_held then units.call(steps, function(to, how, done) return manager.call.DisableUnitFiles(to, { name }, false, how, done) end, told, reload)
				else units.call(steps, function(to, how, done) return manager.call.EnableUnitFiles(to, { name }, false, false, how, done) end, told, reload) end
				return steps.operation
			end
		end

		local task = { name = name:gsub("%.timer$", ""), about = about, times = table.concat(texts, ", "), makes_up_for_missed = timer.Persistent == true, list_due = function(span, told)
			--: is(span, tasks.Span)
			--: is(told, results.ResultCallback(List(Number)))
			local steps, all, i = results.create_operation_sequence(), {}, 0
			--: is(all, List(Number))
			if #relative > 0 then return results.deliver_later(tools, told, results.failed("some of its times depend on when something else happened")) end
			local function next_one()
				--: returns()
				i = i + 1
				local spec = specs[i]
				if not spec then
					table.sort(all)
					local due = {} --: is(due, List(Number))
					for _, at in ipairs(all) do if at ~= due[#due] and #due < tasks.MOST_DUE then due[#due + 1] = at end end
					return told(results.success(due))
				end
				local words = systemd_analyze.itself
				-- It tells those after this time, and without the time itself.
				runs.run_read_only(runner, steps, words.call({ words.iterations(tasks.MOST_DUE), words.base_time(("@%d"):format(math.ceil(span.from_unix_seconds) - 1)), words.text("calendar"), words.text(spec) }), told, function(output)
					for _, at in ipairs(times_of(output)) do if at >= span.from_unix_seconds and at <= span.to_unix_seconds then all[#all + 1] = at end end
					next_one()
				end)
			end
			if #specs == 0 then return results.deliver_later(tools, told, results.success(all)) end
			next_one()
			return steps.operation
		end, list_runs = list_runs(unit), run_now = function(told)
			--: is(told, results.ResultCallback(results.NoValue))
			local steps = results.create_operation_sequence()
			units.call(steps, function(to, how, done) return manager.call.StartUnit(to, unit, "replace", how, done) end, told, function() told(results.success_without_value) end)
			return steps.operation
		end, holding = { is_held = not is_active, hold = changing(true), let_go = changing(false) } }
		--: is(task, tasks.Task)
		return task
	end

	return { list = function(told)
		--: is(told, results.ResultCallback(List(tasks.Task)))
		local steps, all = results.create_operation_sequence(), {}
		--: is(all, List(tasks.Task))
		units.list(steps, "*.timer", told, function(listed)
			local i = 0
			local function next_one()
				--: returns()
				i = i + 1
				local one = listed[i]
				if not one then return told(results.success(all)) end
				units.look_timer(steps, one.name, told, function(timer)
					all[#all + 1] = task_of(one.name, one.description, one.is_active, one.file_state, timer)
					next_one()
				end)
			end
			next_one()
		end)
		return steps.operation
	end }
end
