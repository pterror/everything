-- Logs that are made up: files as syslog daemons write them.
local local_times = require("schedules.local_times")
local logs = require("logs.log")
local neighbors = require("pdog_tests.neighbors")
local property = require("search.property")
local results = require("results")
local support = ...
local IMPLS, CHECKS = {}, {}

-- Melbourne, whose clocks change: only the rule, without any times
local ZONE = assert(local_times("TZif2" .. ("\0"):rep(15 + 16) .. "\0\0\0\1\0\0\0\1" .. ("\0"):rep(7) .. "TZif2" .. ("\0"):rep(15 + 16) .. "\0\0\0\1\0\0\0\1" .. ("\0"):rep(7) .. "\nAEST-10AEDT,M10.1.0,M4.1.0/3\n"))

-- spread: whether the first half goes into older files
local function file(world, line_of, has_severity, spread)
	local own, content = world.directory(), ""
	own.write("made.log", "")
	own.write("made.logger", "not one of them\n")
	return { own = own, has_severity = has_severity, log = require("logs.syslog_files")({ tools = world.tools, folder = world.folder(own.path), name = "made.log", zone = ZONE, decompress = require("inflate")(support.memory).decompress }), write = function(entries)
		local lines = {}
		for i, one in ipairs(entries) do lines[i] = line_of(one) .. "\n" end
		if spread and content == "" and #lines > 8 then
			local half, quarter = math.floor(#lines / 2), math.floor(#lines / 4)
			own.write("made.log.2", table.concat(lines, "", 1, quarter))
			assert(support.run(60, "gzip", own.path .. "/made.log.2"))
			own.write("made.log.1", table.concat(lines, "", quarter + 1, half))
			content = table.concat(lines, "", half + 1)
		else content = content .. table.concat(lines) end
		own.write("made.log", content)
	end }
end
local function shown(at, format)
	local date = ZONE.date(at)
	return format:format(date.year, date.month, date.day, date.hour, date.minute, date.second)
end
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local function plain(one)
	local date = ZONE.date(one.at)
	return ("%s %2d %02d:%02d:%02d made-up %s[%d]: %s"):format(MONTHS[date.month], date.day, date.hour, date.minute, date.second, one.name, one.process, one.text)
end
function IMPLS.syslog_lines(world) return file(world, plain, false, false) end
function IMPLS.syslog_lines_in_several_files(world) return file(world, plain, false, true) end
function IMPLS.syslog_lines_with_whole_times(world)
	return file(world, function(one)
		local ahead = ZONE.offset_seconds(one.at) / 3600
		return shown(one.at, "%04d-%02d-%02dT%02d:%02d:%02d") .. (".000000+%02d:00 made-up %s[%d]: %s"):format(ahead, one.name, one.process, one.text)
	end, false, true)
end
function IMPLS.syslog_lines_of_rfc_5424(world)
	return file(world, function(one) return ("<%d>1 %s made-up %s %d - [made@1 up=\"y\\\"e\\]s\"][b] %s"):format(8 + one.priority, shown(one.at - ZONE.offset_seconds(one.at), "%04d-%02d-%02dT%02d:%02d:%02dZ"), one.name, one.process, one.text) end, true, false)
end

local NAMES = { "one", "two", "three" }
local function make(world, own, count)
	local entries, last = {}, math.floor(world.tools.now_unix_seconds()) - 5000
	for i = 1, count do entries[i] = { at = last - (count - i) * 7, name = NAMES[i % 3 + 1], process = 100 + i, priority = i % 8, text = "Entry " .. i .. (i % 50 == 0 and " Has It \\E [all] 100%" or "") } end
	own.write(entries)
	return entries
end
local function find(world, own, conditions) return world.value(function(told) return results.list_all_ignoring_data_losses(function(part) return own.log.find_entries(conditions, part) end, told) end) end
local function of_program(name) return { discriminator = "text is", name = "program_name", text = name } end
local function has(text) return { discriminator = "text has", name = property.names.text, text = text } end
local function newest_first(entries, fits)
	local wanted = {}
	for i = #entries, 1, -1 do if fits(entries[i]) then wanted[#wanted + 1] = entries[i].text end end
	return wanted
end
local function same(eq, found, wanted)
	eq(#found, #wanted)
	for i, one in ipairs(wanted) do eq(found[i].text, one) end
end

function CHECKS.finding_all(world, own, eq)
	local entries = make(world, own, 450)
	local found = find(world, own, {})
	same(eq, found, newest_first(entries, function() return true end))
	for i, one in ipairs(found) do
		local wanted = entries[#entries + 1 - i]
		eq(one.at_unix_seconds, wanted.at)
		eq(one.program_name, wanted.name)
		eq(one.process_number, wanted.process)
	end
	local part = world.value(function(told) return own.log.find_entries({}, told) end)
	assert(#part.items < 450 and part.list_more)
end

function CHECKS.finding_some(world, own, eq)
	local entries = make(world, own, 450)
	same(eq, find(world, own, { of_program("two") }), newest_first(entries, function(one) return one.name == "two" end))
	same(eq, find(world, own, { has("has it \\e [ALL] 100%") }), newest_first(entries, function(one) return one.text:find("Has It", 1, true) end))
	same(eq, find(world, own, { has("nobody wrote this") }), {})
	local from, to = entries[100].at, entries[430].at
	local between = { discriminator = "time from before", name = "written_at", from_unix_seconds = from, before_unix_seconds = to }
	same(eq, find(world, own, { between }), newest_first(entries, function(one) return one.at >= from and one.at < to end))
	same(eq, find(world, own, { between, of_program("one"), has("entry 2") }), newest_first(entries, function(one) return one.at >= from and one.at < to and one.name == "one" and one.text:find("Entry 2", 1, true) end))
	same(eq, find(world, own, { logs.at_least("warning") }), newest_first(entries, function(one) return own.has_severity and one.priority <= 4 end))
	same(eq, find(world, own, { logs.at_least("critical") }), newest_first(entries, function(one) return own.has_severity and one.priority <= 2 end))
end

function CHECKS.following_a_log(world, own, eq)
	make(world, own, 9)
	local heard = {}
	local running = own.log.follow({ on_started = function(gap) heard[#heard + 1] = "started " .. tostring(gap.can_have_missed_events) end, on_event = function(one) heard[#heard + 1] = one.text end, on_interrupted = function(why) heard[#heard + 1] = "interrupted " .. why end })
	world.run(function() return heard[1] end)
	local now = math.floor(world.tools.now_unix_seconds())
	local function entry(text) return { at = now, name = "one", process = 5, priority = 3, text = text } end
	own.write({ entry("the first") })
	world.run(function() return #heard >= 2 end)
	own.write({ entry("the second"), entry("the third") })
	world.run(function() return #heard >= 4 end)
	running.cancel()
	eq(table.concat(heard, ", "), "started false, the first, the second, the third")
end

local tests = neighbors.each(support, IMPLS, CHECKS)

tests.years_that_no_line_says = neighbors.create_test_in_new_neighbors_world(support, function(world)
	local own = file(world, plain, false, false)
	-- Writes made.log as if that had last happened at this time in ZONE.
	local function write_at(year, month, day, hour, content)
		own.own.write("made.log", content)
		local at = ZONE.seconds({ year = year, month = month, day = day, hour = hour, minute = 0, second = 0 })
		assert(support.run(60, "touch", "-d", "@" .. at, own.own.path .. "/made.log"))
	end
	write_at(2023, 1, 1, 1, "Mar  3 00:00:01 made-up a: older\nFeb 29 10:00:00 made-up a: leap\nDec 31 23:59:59 made-up a: old\nJan  1 00:00:00 made-up a: new\n and more of it\n\nkernel line\n")
	local found = find(world, own, {})
	support.eq(#found, 4)
	support.eq(found[1].text, "new\n and more of it\n\nkernel line")
	support.eq(shown(found[1].at_unix_seconds, "%d-%d-%d"), "2023-1-1")
	support.eq(shown(found[2].at_unix_seconds, "%d-%d-%d"), "2022-12-31")
	support.eq(shown(found[3].at_unix_seconds, "%d-%d-%d"), "2020-2-29")
	support.eq(shown(found[4].at_unix_seconds, "%d-%d-%d"), "2019-3-3")
	-- From a computer whose time zone is ahead
	write_at(2022, 12, 31, 19, "Dec 31 18:59:59 made-up a: here\nJan  1 05:00:00 elsewhere a: ahead\n")
	found = find(world, own, {})
	support.eq(shown(found[1].at_unix_seconds, "%d-%d-%d"), "2023-1-1")
	support.eq(shown(found[2].at_unix_seconds, "%d-%d-%d"), "2022-12-31")
end)

tests.what_rfc_5424_says_besides = neighbors.create_test_in_new_neighbors_world(support, function(world)
	local own = file(world, plain, false, false)
	own.own.write("made.log", '<165>1 2003-10-11T22:14:15.5Z host.example evntslog - ID47 [a@1 iut="3" q="a \\"b\\" \\] c"][b@2] \239\187\191An event [1]\n<11>1 2003-10-11T22:14:16Z - - - - -\n')
	local found = find(world, own, {})
	support.eq(found[1].text, "")
	support.eq(found[1].severity, "error")
	support.eq(found[1].program_name, nil)
	support.eq(found[2].text, "An event [1]")
	support.eq(found[2].at_unix_seconds, 1065910455.5)
	support.eq(found[2].severity, "notice")
	local fields = {}
	for i, one in ipairs(found[2].fields) do fields[i] = one.name .. "=" .. one.content end
	support.eq(table.concat(fields, "; "), 'facility=20; host=host.example; message id=ID47; a@1 iut=3; a@1 q=a "b" ] c')
end)

tests.a_file_that_becomes_an_older_one = neighbors.create_test_in_new_neighbors_world(support, function(world)
	local own = file(world, plain, false, false)
	local entries = make(world, own, 450)
	local first = world.value(function(told) return own.log.find_entries({}, told) end)
	local heard = {}
	local running = own.log.follow({ on_started = function() heard[#heard + 1] = "started" end, on_event = function(one) heard[#heard + 1] = one.text end, on_interrupted = function(why) heard[#heard + 1] = why end })
	world.run(function() return heard[1] end)
	local now = math.floor(world.tools.now_unix_seconds())
	local function line(text) return plain({ at = now, name = "one", process = 5, text = text }) .. "\n" end
	-- Written just before it's moved, without a moment between.
	assert(support.run(60, "sh", "-c", 'printf "%s" "$2" >> "$1/made.log" && mv "$1/made.log" "$1/made.log.1" && printf "%s" "$3" > "$1/made.log"', "sh", own.own.path, line("last"), line("next")))
	world.run(function() return #heard >= 3 end, function() return table.concat(heard, ", ") end)
	support.eq(table.concat(heard, ", "), "started, last, next")
	running.cancel()
	-- What was begun before goes on where it was.
	local all = first.items
	local more = first.list_more
	while more do
		local part = world.value(more)
		for _, one in ipairs(part.items) do all[#all + 1] = one end
		more = part.list_more
	end
	same(support.eq, all, newest_first(entries, function() return true end))
end)

return tests
