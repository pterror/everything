-- syslog_files({ tools, folder, name, zone, decompress }) -> a logs.log.Log of a file of lines as syslog daemons write them, and of the older ones beside it that it was before: NAME.1, NAME.2.gz
-- or NAME-20260103. folder: with them. zone: where the computer is, as schedules.local_times has it. decompress: inflate's; without it, the log ends before the first .gz
--
-- What lines are understood: "Jan  3 10:00:00 HOST PROGRAM[5]: TEXT" (RFC 3164), the same with a time as RFC 3339 has it, and RFC 5424. Few files say how bad something is ("<11>" at the
-- beginning): then severity is nil. Where there is no year, it's the last one in which that isn't later than what follows, or than the last change of the file. What doesn't begin like an entry belongs to the entry before.
local days = require("times.days")
local files = require("files.file")
local folders = require("folders.folder")
local http = require("net.http")
local local_times = require("schedules.local_times")
local logs = require("logs.log")
local property = require("search.property")
local results = require("results")
local rfc3339 = require("services.rfc3339")

--: Tools = { now_ms = Function({}, { Number }), schedule = Function({ Function({}, {}), Optional(Number) }, {}), now_unix_seconds = Function({}, { Number }) }
--: extends(Tools, results.EventLoop)
--: Options = { tools = Tools, folder = folders.Folder, name = String, zone = local_times.Zone, decompress = Optional(Function({ String, Number }, { Optional(String), Optional(String) })) }
-- One of the files. read(steps, from, to, fail, next): the bytes after `from` up to `to`. last_written_at_unix_seconds: when it was last written to; nil if unknown
--: Source = { size = Number, last_written_at_unix_seconds = Optional(Number), read = Function({ results.OperationSequence, Number, Number, Function({ results.ErrorResult }, {}), Function({ String }, {}) }, {}) }
-- Where in it: `at` bytes after its beginning. head: how it begins, by which it's found again under another name
--: Position = { head = String, at = Number }

-- In bytes, of a compressed file once it is decompressed, as all of it is kept in memory.
local MAX_FILE_SIZE = 2 ^ 28
local PAGE, CHUNK, HEAD, AGAIN_MS = 200, 65536, 256, 1000
local DAY = 86400
-- How often a file that somebody writes to is asked for again.
local TRIES = 20
local MONTHS = { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }
--: is(MONTHS, Map(String, Number))
-- By the rest of the number at the beginning, divided by 8.
local SEVERITIES = { "critical", "critical", "critical", "error", "warning", "notice", "information", "debug" }
--: is(SEVERITIES, List(logs.Severity))

return function(options)
	--: is(options, Options)
	local tools, folder, name, zone, decompress = options.tools, options.folder, options.name, options.zone, options.decompress

	-- following: when the next one was, or the latest that this one can be
	local function entry_of(line, following)
		--: is(line, String)
		--: is(following, Number)
		--: returns(Optional(logs.Entry))
		local number, rest = line:match("^<(%d%d?%d?)>(.*)$")
		local priority = tonumber(number or "")
		local severity = priority and SEVERITIES[priority % 8 + 1]
		rest = rest or line
		local fields = {} --: is(fields, List(logs.Field))
		local function add(field, content)
			--: is(field, String)
			--: is(content, Optional(String))
			--: returns()
			if content and content ~= "-" and content ~= "" then fields[#fields + 1] = { name = field, content = content } end
		end
		if priority then add("facility", tostring(math.floor(priority / 8))) end
		local at_text, host, program, process, id, data = rest:match("^1 (%S+) (%S+) (%S+) (%S+) (%S+) (.*)$")
		if at_text and host and program and process and id and data then
			local at = rfc3339.unix_seconds_from_timestamp(at_text)
			if not at then return nil end
			add("host", host)
			add("message id", id)
			if data:sub(1, 1) == "-" then data = data:sub(2)
			else
				while data:sub(1, 1) == "[" do
					local element, after = data:match("^%[([^ %]]+)()")
					local from = tonumber(after or "")
					if not element or not from then return nil end
					while data:sub(from, from) == " " do
						local parameter, begins = data:match('^ +([^=%s"%]]+)="()', from)
						local value_at = tonumber(begins or "")
						if not parameter or not value_at then return nil end
						local ends = value_at
						while data:sub(ends, ends) ~= '"' do
							if ends > #data then return nil end
							ends = ends + (data:sub(ends, ends) == "\\" and 2 or 1)
						end
						add(element .. " " .. parameter, (data:sub(value_at, ends - 1):gsub('\\(["\\%]])', "%1")))
						from = ends + 1
					end
					if data:sub(from, from) ~= "]" then return nil end
					data = data:sub(from + 1)
				end
			end
			local text = data:gsub("^ ", ""):gsub("^\239\187\191", "")
			local entry = { at_unix_seconds = at, text = text, severity = severity, program_name = program ~= "-" and program or nil, process_number = tonumber(process), fields = fields }
			--: is(entry, logs.Entry)
			return entry
		end
		local month, day, hour, minute, second, own = rest:match("^(%a%a%a) +(%d+) (%d%d):(%d%d):(%d%d) (.*)$")
		local at, m = nil, MONTHS[month or ""]
		--: is(at, Optional(Number))
		if m and day and hour and minute and second then
			local year = zone.date(following).year + 1
			local d = tonumber(day) or 1
			-- The 29th of February was up to eight years ago.
			for _ = 1, 10 do
				local moment = zone.seconds({ year = year, month = m, day = d, hour = tonumber(hour) or 0, minute = tonumber(minute) or 0, second = tonumber(second) or 0 })
				-- Clocks are set, and lines from computers in other time zones can be hours ahead, so a little later is still before.
				if moment <= following + DAY and not (m == 2 and d == 29 and days.day_number_from_date(year, 3, 1) - days.day_number_from_date(year, 2, 1) == 28) then
					at = moment
					break
				end
				year = year - 1
			end
		else
			local stamp, after = rest:match("^(%d%d%d%d%-%d%d%-%d%d[T ]%S+) (.*)$")
			at, own = stamp and rfc3339.unix_seconds_from_timestamp(stamp), after
		end
		if not at or not own then return nil end
		local where, what = own:match("^(%S+) (.*)$")
		-- The kernel's own have no host in some files, and some lines have no program.
		if where and what and not where:find(":$") then
			add("host", where)
			own = what
		end
		local tag, text = own:match("^([^%s:]+): ?(.*)$")
		local before, inside = (tag or ""):match("^(.-)%[(%d+)%]$")
		return { at_unix_seconds = at, text = text or own, severity = severity, program_name = before or tag, process_number = tonumber(inside or ""), fields = fields }
	end

	-- The current one first, then the older ones.
	local function open_all(steps, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ List(Function({ results.OperationSequence, Function({ results.ErrorResult }, {}), Function({ Source }, {}) }, {})) }, {}))
		--: returns()
		steps.set_current_operation(results.list_all_ignoring_data_losses(folder.list, function(listed)
			--: is(listed, results.Result(List(folders.Entry)))
			if listed.discriminator ~= "done" then return fail(listed) end
			local found = {} --: is(found, List({ age = Number, file = folders.FileEntry, is_gz = Boolean }))
			for _, one in ipairs(listed.value) do
				if one.discriminator == "file" then
					if one.name == name then found[#found + 1] = { age = -math.huge, file = one, is_gz = false }
					elseif one.name:sub(1, #name) == name then
						local plain, zipped = one.name:sub(#name + 1):gsub("%.gz$", "")
						local count, date = plain:match("^%.(%d+)$"), plain:gsub("%-", ""):match("^%d%d%d%d%d%d%d%d+$")
						local age = tonumber(count or "") or date and plain:sub(1, 1) == "-" and -(tonumber(date) or 0) or nil
						if age then found[#found + 1] = { age = age, file = one, is_gz = zipped > 0 } end
					end
				else end
			end
			table.sort(found, function(a, b) return a.age < b.age end)
			local all = {} --: is(all, List(Function({ results.OperationSequence, Function({ results.ErrorResult }, {}), Function({ Source }, {}) }, {})))
			for _, one in ipairs(found) do
				local file, own_name = one.file.file, one.file.name
				if one.is_gz then
					local unzip = decompress
					if not unzip then break end
					all[#all + 1] = function(own_steps, failed, hear)
						own_steps.set_current_operation(file.read(function(read)
							if read.discriminator ~= "done" then return failed(read) end
							local content, why = unzip(read.value, MAX_FILE_SIZE)
							if not content then return failed(results.failed(own_name .. ": " .. (why or "it can't be read"))) end
							local whole = content
							hear({ size = #whole, last_written_at_unix_seconds = file.changed_at_unix_seconds, read = function(_, from, to, _, done) done(whole:sub(from + 1, to)) end })
						end))
					end
				else
					all[#all + 1] = function(size_steps, size_failed, hear)
						size_steps.set_current_operation(files.find_file_size(file, function(size)
							if size.discriminator ~= "done" then return size_failed(size) end
							hear({ size = size.value, last_written_at_unix_seconds = file.changed_at_unix_seconds, read = function(own_steps, from, to, failed, done)
								if to <= from then return done("") end
								own_steps.set_current_operation(file.read_part({ from_byte = from, byte_count = to - from }, function(read) if read.discriminator == "done" then done(read.value) else failed(read) end end))
							end })
						end))
					end
				end
			end
			next_(all)
		end))
	end

	-- next(which of all, the Source, the head). Without a position the current one. next(nil) if it's gone
	local function locate(steps, all, position, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(all, List(Function({ results.OperationSequence, Function({ results.ErrorResult }, {}), Function({ Source }, {}) }, {})))
		--: is(position, Optional(Position))
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ Optional(Number), Optional(Source), String }, {}))
		--: returns()
		local function try(i)
			--: is(i, Number)
			--: returns()
			local open = all[i]
			if not open then return next_(nil, nil, "") end
			open(steps, fail, function(source)
				source.read(steps, 0, math.min(HEAD, source.size), fail, function(head)
					if not position or source.size >= position.at and head:sub(1, #position.head) == position.head then return next_(i, source, head) end
					try(i + 1)
				end)
			end)
		end
		try(1)
	end

	-- Files that are written to all the time change between two steps.
	local function persistent(steps, attempt, fail)
		--: is(steps, results.OperationSequence)
		--: is(attempt, Function({ Function({ results.ErrorResult }, {}) }, {}))
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: returns()
		local tries = 0
		local function again()
			--: returns()
			tries = tries + 1
			attempt(function(trouble)
				--: is(trouble, results.ErrorResult)
				if trouble.discriminator ~= "failed" or tries >= TRIES or steps.is_canceled() then return fail(trouble) end
				again()
			end)
		end
		again()
	end

	local function find(conditions, told)
		--: is(conditions, List(property.Condition))
		--: is(told, results.ResultCallback(results.ListPage(logs.Entry)))
		--: returns(results.Operation)
		local oldest = logs.span(conditions)
		-- following: when the entry after this position was.
		local function part(position, following, hear)
			--: is(position, Optional(Position))
			--: is(following, Number)
			--: is(hear, results.ResultCallback(results.ListPage(logs.Entry)))
			--: returns(results.Operation)
			local steps = results.create_operation_sequence()
			persistent(steps, function(fail)
				local entries, after, lines = {}, following, {}
				--: is(entries, List(logs.Entry)); is(lines, List(String))
				open_all(steps, fail, function(all)
					local function read_file(i, source, head, at)
						--: is(i, Number)
						--: is(source, Source)
						--: is(head, String)
						--: is(at, Number)
						--: returns()
						-- Nothing in a file was written after its last change. For a log that is no longer written to, that is long before now.
						after = math.min(after, source.last_written_at_unix_seconds or after)
						local function older()
							local open = all[i + 1]
							if not open then return hear(results.success_with_list_page(entries, nil)) end
							open(steps, fail, function(following_source)
								following_source.read(steps, 0, math.min(HEAD, following_source.size), fail, function(its_head) read_file(i + 1, following_source, its_head, following_source.size) end)
							end)
						end
						local function chunk(unread, tail)
							--: is(unread, Number)
							--: is(tail, String)
							--: returns()
							if unread == 0 and tail == "" then return older() end
							local from = math.max(0, unread - CHUNK)
							source.read(steps, from, unread, fail, function(bytes)
								local text = bytes .. tail
								local first = 1
								if from > 0 then
									local newline = text:find("\n", 1, true)
									if not newline then return chunk(from, text) end
									first = newline + 1
								end
								local ends = #text
								if text:sub(ends, ends) == "\n" then ends = ends - 1 end
								while ends >= first do
									local begins = ends
									while begins > first and text:byte(begins - 1) ~= 10 do begins = begins - 1 end
									local line = text:sub(begins, ends)
									if text:byte(ends) == 10 then line, begins = "", ends + 1 end
									local entry = entry_of(line, after)
									if not entry then lines[#lines + 1] = line
									else
										after = entry.at_unix_seconds
										local whole = { entry.text } --: is(whole, List(String))
										for k = #lines, 1, -1 do whole[#whole + 1] = lines[k] end
										entry.text, lines = table.concat(whole, "\n"), {}
										if oldest and after < oldest - DAY then return hear(results.success_with_list_page(entries, nil)) end
										if property.matches_conditions(logs.properties_of(entry), conditions) then entries[#entries + 1] = entry end
										if #entries >= PAGE then
											local next_position, before = { head = head, at = from + begins - 1 }, after
											--: is(next_position, Position)
											return hear(results.success_with_list_page(entries, function(more) return part(next_position, before, more) end))
										end
									end
									ends = begins - 2
								end
								if from > 0 then chunk(from, text:sub(1, first - 1)) else older() end
							end)
						end
						chunk(at, "")
					end
					locate(steps, all, position, fail, function(i, source, head)
						if not i or not source then
							-- Without a first part there is nothing at all.
							if position then return hear(results.failed("the file is gone since")) end
							return hear(results.failed("there is no " .. name))
						end
						read_file(i, source, head, position and position.at or source.size)
					end)
				end)
			end, hear)
			return steps.operation
		end
		return part(nil, tools.now_unix_seconds(), told)
	end

	local function follow(follower)
		--: is(follower, results.EventListener(logs.Entry))
		--: returns(results.Operation)
		local steady, steps, is_stopped, is_looking, is_wanted, is_gap = results.create_order_enforcing_listener(follower), results.create_operation_sequence(), false, false, false, false
		local position = nil --: is(position, Optional(Position))
		local look = function() end
		local function rest()
			is_looking = false
			if is_stopped then return end
			tools.schedule(look, tools.now_ms() + (is_wanted and 0 or AGAIN_MS))
			is_wanted = false
		end
		local function fail(trouble)
			--: is(trouble, results.ErrorResult)
			--: returns()
			if is_stopped then return end
			steady.on_interrupted(results.error_message_from_result(trouble))
			rest()
		end
		-- Only whole lines: the rest is still being written.
		local function tell(bytes)
			--: is(bytes, String)
			--: returns()
			local current = nil --: is(current, Optional(logs.Entry))
			for line in bytes:gmatch("([^\n]*)\n") do
				local entry, before = entry_of(line, tools.now_unix_seconds()), current
				if entry then
					if before then steady.on_event(before) end
					current = entry
				elseif before then before.text = before.text .. "\n" .. line end
			end
			if current then steady.on_event(current) end
		end
		look = function()
			if is_stopped or is_looking then
				is_wanted = true
				return
			end
			is_looking = true
			persistent(steps, function(failed)
				open_all(steps, failed, function(all)
					locate(steps, all, position, failed, function(i, source, head)
						if is_stopped then return end
						local known = position
						if not i or not source then
							if not known then
								-- What is written once it's there is all new.
								position = { head = "", at = 0 }
								steady.on_started({ can_have_missed_events = is_gap })
								is_gap = false
								return rest()
							end
							if #all > 0 then
								steady.on_interrupted("the file was replaced")
								position, is_gap = nil, true
							end
							return rest()
						end
						if not known then
							position = { head = head, at = source.size }
							steady.on_started({ can_have_missed_events = is_gap })
							is_gap = false
							return rest()
						end
						steady.on_started({ can_have_missed_events = is_gap })
						is_gap = false
						source.read(steps, known.at, source.size, failed, function(bytes)
							if is_stopped then return end
							local whole = bytes:match("^.*\n") or ""
							position = { head = head, at = known.at + #whole }
							tell(whole)
							if i == 1 then return rest() end
							-- That one is an older one by now, and nobody writes to it any more.
							local newer = all[i - 1]
							if not newer then return rest() end
							newer(steps, failed, function(following)
								following.read(steps, 0, math.min(HEAD, following.size), failed, function(its_head)
									position, is_wanted = { head = its_head, at = 0 }, true
									rest()
								end)
							end)
						end)
					end)
				end)
			end, fail)
		end
		local subscribe_to_changes = folder.subscribe_to_changes
		local changes = subscribe_to_changes and subscribe_to_changes({ on_started = function() end, on_interrupted = function() end, on_event = function(changed)
			if changed ~= name or is_stopped then return end
			if is_looking then is_wanted = true else tools.schedule(look, tools.now_ms()) end
		end })
		tools.schedule(look, tools.now_ms())
		return { cancel = function()
			is_stopped = true
			tools.schedule(look, nil)
			steps.operation.cancel()
			if changes then changes.cancel() end
		end }
	end

	local log = { find_entries = find, follow = follow }
	--: is(log, logs.Log)
	return log
end
