-- Calendars: the same tests for each place where one can be kept (lua/pdog_tests/exchanged.lua), and what is made of these.
local calendars = require("calendars.calendar")
local exchanged = require("pdog_tests.exchanged")
local kept = require("calendars.icalendar_calendar")
local neighbors = require("pdog_tests.neighbors")
local property = require("search.property")
local repeats = require("times.recurrence")
local results = require("results")
local rules = require("times.recurrence_rule_format")
local zones = require("times.time_zones")
local support = ...
local check_that_search_reports_unreadable_entry = require("pdog_tests.unreadable_entry_search_check")(support)
local eq = support.eq

local format
local function calendar_on(world, place)
	format = format or exchanged.format(support, "calendar")
	local zones_of = exchanged.zones_of(support)
	return kept.calendar({ dependencies = world.tools, card_store = place.cards, format = format, zones_of = zones_of, local_time_zone = zones_of("Europe/Berlin"), name = "Mine ä", poll_ms = 50, my_addresses = { "ann@example.org" } })
end

local IMPLS, CHECKS = {}, {}
for name, make in pairs(exchanged.places) do
	IMPLS[name] = function(world)
		local place = make(world, support, "calendar")
		place.calendar = calendar_on(world, place)
		return place
	end
end

local DAY = 86400
-- 2026-03-02 09:00 UTC, a Monday; the clocks in Berlin change on 2026-03-29.
local MONDAY = 1772442000
local function at(from, hours) return { discriminator = "times", from_unix_seconds = from, to_unix_seconds = from + (hours or 1) * 3600, zone_name = "Europe/Berlin" } end
local function days_from(day, last) return { discriminator = "days", first_day = { year = 2026, month = 3, day = day }, last_day = { year = 2026, month = 3, day = last or day } } end
local function weekly(times)
	local rule = repeats.create_rule("week", 1)
	rule.occurrence_count = times
	return rule
end
local MARCH = { from_unix_seconds = MONDAY - 2 * DAY, before_unix_seconds = MONDAY + 60 * DAY }
local function list(world, own, period)
	local all = world.value(function(told) return own.calendar.list_events(period or MARCH, told) end)
	eq(#all.data_losses, 0)
	return all.value
end
local function add(world, own, event) return world.value(function(told) return own.calendar.add_event(event, told) end) end
-- "Title 0 7 14": in days from MONDAY on.
local function shown(events)
	local all = {}
	for _, one in ipairs(events) do all[#all + 1] = ("%s %g"):format(one.title, ((one.when.from_unix_seconds or 0) - MONDAY) / DAY) end
	return table.concat(all, ", ")
end

function CHECKS.one_event(world, own)
	eq(#list(world, own), 0)
	local new = calendars.new("Lunch, with; \\Bob\\ ä 日本", at(MONDAY))
	new.place, new.notes, new.link, new.labels, new.is_busy, new.reminders = "Café \"X\"", "one\ntwo, three", "https://example.org/a,b;c", { "food", "a, b" }, false, { { seconds_before = 900 }, { seconds_before = 90000 } }
	local event = add(world, own, new)
	for _, one in ipairs({ event, list(world, own)[1] }) do
		eq(one.title, new.title)
		eq(one.place, new.place)
		eq(one.notes, new.notes)
		eq(one.link, new.link)
		eq(table.concat(one.labels, "|"), "food|a, b")
		eq(one.is_busy, false)
		eq(one.is_canceled, false)
		eq(one.when.from_unix_seconds, MONDAY)
		eq(one.when.to_unix_seconds, MONDAY + 3600)
		eq(one.when.zone_name, "Europe/Berlin")
		eq(#one.reminders, 2)
		eq(one.reminders[2].seconds_before, 90000)
		eq(one.series, nil)
		eq(one.answer, nil)
	end
	local changed = world.value(function(told) return event.change({ title = "Dinner", notes = "", when = at(MONDAY + 9 * 3600, 2) }, told) end)
	eq(changed.title, "Dinner")
	eq(changed.notes, "")
	eq(changed.place, new.place)
	eq(changed.when.from_unix_seconds, MONDAY + 9 * 3600)
	eq(shown(list(world, own)), "Dinner 0.375")
	-- What somebody has seen before that is no longer what it is.
	eq(world.ask(function(told) return event.change({ title = "Lost" }, told) end).discriminator, "failed")
	eq(world.ask(event.remove).discriminator, "failed")
	eq(shown(list(world, own)), "Dinner 0.375")
	world.value(changed.remove)
	eq(#list(world, own), 0)
	eq(world.ask(changed.remove).discriminator, "failed")
end

function CHECKS.whole_days_and_clocks_on_the_wall(world, own)
	add(world, own, calendars.new("Trip", days_from(3, 5)))
	add(world, own, calendars.new("Breakfast", { discriminator = "wall clock", from_clock = MONDAY, to_clock = MONDAY + 1800 }))
	local all = list(world, own)
	eq(#all, 2)
	eq(all[1].title, "Breakfast")
	eq(all[1].when.discriminator, "wall clock")
	eq(all[1].when.to_clock, MONDAY + 1800)
	eq(all[2].when.discriminator, "days")
	eq(all[2].when.last_day.day, 5)
	-- March 6 in Berlin begins at 23:00 UTC.
	local function from(unix) return #list(world, own, { from_unix_seconds = unix, before_unix_seconds = unix + 60 }) end
	eq(from(1772751600 - 60), 1)
	eq(from(1772751600), 0)
	eq(world.ask(function(told) return own.calendar.add_event(calendars.new("Never", days_from(5, 3)), told) end).discriminator, "failed")
	eq(world.ask(function(told) return own.calendar.add_event(calendars.new("Never", { discriminator = "days", first_day = { year = 2026, month = 2, day = 30 }, last_day = { year = 2026, month = 2, day = 30 } }), told) end).discriminator, "failed")
	eq(world.ask(function(told) return own.calendar.add_event(calendars.new("Nowhere", { discriminator = "times", from_unix_seconds = 0, to_unix_seconds = 1, zone_name = "Nowhere/There" }), told) end).discriminator, "failed")
	eq(#list(world, own), 2)
end

function CHECKS.what_repeats(world, own)
	local new = calendars.new("Class", at(MONDAY))
	new.repeats = weekly(6)
	add(world, own, new)
	-- By the clocks of Berlin it's always 10:00, so an hour earlier once they have changed.
	local early = 28 - 1 / 24
	eq(shown(list(world, own)), ("Class 0, Class 7, Class 14, Class 21, Class %g, Class %g"):format(early, early + 7))
	local all = list(world, own)
	eq(all[3].series.repeats.occurrence_count, 6)
	eq(all[3].series.repeats.unit, "week")
	-- One time is another.
	local moved = world.value(function(told) return all[3].change({ when = at(MONDAY + 15 * DAY), title = "Late class" }, told) end)
	eq(moved.when.from_unix_seconds, MONDAY + 15 * DAY)
	eq(shown(list(world, own)), ("Class 0, Class 7, Late class 15, Class 21, Class %g, Class %g"):format(early, early + 7))
	world.value(list(world, own)[2].remove)
	eq(shown(list(world, own)), ("Class 0, Late class 15, Class 21, Class %g, Class %g"):format(early, early + 7))
	eq(#list(world, own)[1].series.left_out_clocks, 1)
	-- Changing it once more changes the same one.
	world.value(function(told) return list(world, own)[2].change({ place = "Room 2" }, told) end)
	eq(list(world, own)[2].place, "Room 2")
	eq(#list(world, own), 5)
	-- All of them: what one has of its own stays, and all others move.
	local first = world.value(function(told) return list(world, own)[1].series.change_all({ when = at(MONDAY + DAY + 3600), notes = "bring paper" }, told) end)
	eq(first.when.from_unix_seconds, MONDAY + DAY + 3600)
	local hour = 1 / 24
	eq(shown(list(world, own)), ("Class %g, Late class 15, Class %g, Class %g, Class %g"):format(1 + hour, 22 + hour, 29, 36))
	-- From here on.
	local later = world.value(function(told) return list(world, own)[3].series.change_from_here({ title = "Other class" }, told) end)
	eq(later.title, "Other class")
	eq(later.series.repeats.occurrence_count, 3)
	eq(shown(list(world, own)), ("Class %g, Late class 15, Other class %g, Other class %g, Other class %g"):format(1 + hour, 22 + hour, 29, 36))
	world.value(list(world, own)[4].series.remove_from_here)
	eq(shown(list(world, own)), ("Class %g, Late class 15, Other class %g"):format(1 + hour, 22 + hour))
	local rule = repeats.create_rule("day", 2)
	rule.occurrence_count = 3
	world.value(function(told) return list(world, own)[3].series.repeat_differently(rule, told) end)
	eq(shown(list(world, own)), ("Class %g, Late class 15, Other class %g, Other class %g, Other class %g"):format(1 + hour, 22 + hour, 24 + hour, 26 + hour))
	world.value(list(world, own)[1].series.remove_all)
	eq(#list(world, own), 3)
	world.value(list(world, own)[1].series.remove_from_here)
	eq(#list(world, own), 0)
end

function CHECKS.on_certain_days(world, own)
	local new = calendars.new("Pay", days_from(31))
	new.repeats = repeats.create_rule("month", 1)
	new.repeats.days_of_month = { -1 }
	add(world, own, new)
	local all = list(world, own, { from_unix_seconds = MONDAY, before_unix_seconds = MONDAY + 125 * DAY })
	local shown_days = {}
	for i, one in ipairs(all) do shown_days[i] = one.when.first_day.month .. "-" .. one.when.first_day.day end
	eq(table.concat(shown_days, " "), "3-31 4-30 5-31 6-30")
	-- Which days it would be then, nobody can say.
	eq(world.ask(function(told) return all[1].series.change_all({ when = days_from(30) }, told) end).discriminator, "failed")
	new.repeats = repeats.create_rule("month", 1)
	new.repeats.months = { 13 }
	eq(world.ask(function(told) return own.calendar.add_event(new, told) end).discriminator, "failed")
end

-- As others write it: a zone that they describe themselves, folded lines, properties that nobody knows.
local OUTLOOK = table.concat({ "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//made up//EN", "BEGIN:VTIMEZONE", "TZID:Made Up Time", "BEGIN:STANDARD", "DTSTART:16010101T030000", "TZOFFSETFROM:+0200", "TZOFFSETTO:+0100",
	"RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=10", "END:STANDARD", "BEGIN:DAYLIGHT", "DTSTART:16010101T020000", "TZOFFSETFROM:+0100", "TZOFFSETTO:+0200", "RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=3", "END:DAYLIGHT", "END:VTIMEZONE",
	"BEGIN:VEVENT", "UID:040000008200E00074C5B7101A82E008", "DTSTAMP:20260101T000000Z", "SUMMARY;LANGUAGE=de:Bespre", " chung", "DTSTART;TZID=Made Up Time:20260326T100000", "DTEND;TZID=Made Up Time:20260326T113000",
	"RRULE:FREQ=WEEKLY;UNTIL=20260410T080000Z;BYDAY=TH", "ORGANIZER;CN=Bob:mailto:bob@example.org", "ATTENDEE;CN=\"Ann, A.\";PARTSTAT=NEEDS-ACTION;ROLE=REQ-PARTICIPANT:mailto:Ann@example.org",
	"ATTENDEE;ROLE=OPT-PARTICIPANT;PARTSTAT=ACCEPTED:mailto:cid@example.org", "X-MADE-UP;X-A=b:kept", "END:VEVENT", "END:VCALENDAR", "" }, "\r\n")
function CHECKS.what_others_write(world, own)
	own.put("from-outlook", OUTLOOK)
	local all = list(world, own)
	eq(#all, 3)
	eq(all[1].title, "Besprechung")
	eq(all[1].when.from_unix_seconds, 1774515600)
	eq(all[2].when.from_unix_seconds, 1774515600 + 7 * DAY - 3600)
	eq(all[1].when.to_unix_seconds - all[1].when.from_unix_seconds, 5400)
	eq(all[1].organizer.name, "Bob")
	eq(all[1].guests[1].name, "Ann, A.")
	eq(all[1].guests[1].is_me, true)
	eq(all[1].guests[1].answer, "hasn't answered")
	eq(all[1].guests[2].is_needed, false)
	eq(all[1].guests[2].answer, "comes")
	local answered = world.value(function(told) return all[2].answer("may come", told) end)
	eq(answered.guests[1].answer, "may come")
	all = list(world, own)
	eq(#all, 3)
	eq(all[1].guests[1].answer .. ", " .. all[2].guests[1].answer, "hasn't answered, may come")
	local text = world.value(function(told) return own.cards.list({ component = "VEVENT" }, told) end)[1].text
	assert(text:find("X-MADE-UP;X-A=b:kept", 1, true) and text:find("LANGUAGE=de", 1, true) and text:find("TZID:Made Up Time", 1, true), text)
end

function CHECKS.following(world, own)
	local heard, is_started = {}, false
	local running = own.calendar.subscribe_to_changes({ on_started = function() is_started = true end, on_interrupted = function(why) heard[#heard + 1] = "interrupted" end,
		on_event = function(happening) heard[#heard + 1] = happening.discriminator .. " " .. happening.event.title end })
	world.run(function() return is_started end)
	local event = add(world, own, calendars.new("A", at(MONDAY)))
	world.run(function() return heard[1] end)
	event = world.value(function(told) return event.change({ title = "B" }, told) end)
	world.run(function() return heard[2] end)
	world.value(event.remove)
	world.run(function() return heard[3] end)
	eq(table.concat(heard, ", "), "added A, changed B, removed B")
	running.cancel()
end

function CHECKS.searching_and_free_times(world, own)
	add(world, own, calendars.new("Dentist", at(MONDAY)))
	add(world, own, calendars.new("Lunch", at(MONDAY + 3 * 3600, 2)))
	local idle = calendars.new("Somebody's birthday", days_from(2))
	idle.is_busy = false
	add(world, own, idle)
	local findable = calendars.findable(own.calendar, MARCH, function(clock) return clock end)
	local function found(conditions) return #world.value(function(told) return findable.find_items(conditions, told) end).items end
	eq(found(property.conditions_from_search_text("LUN ch")), 1)
	eq(found({ { discriminator = "time from before", name = "starts_at", from_unix_seconds = MONDAY + 1 }, { discriminator = "is so", name = "is_busy", is_true = true } }), 1)
	local free = world.value(function(told) return calendars.free_times({ own.calendar }, { from_unix_seconds = MONDAY - 1800, before_unix_seconds = MONDAY + 8 * 3600 }, 3600, function(clock) return clock end, told) end)
	local all = {}
	for i, one in ipairs(free) do all[i] = (one.from_unix_seconds - MONDAY) / 3600 .. "-" .. (one.to_unix_seconds - MONDAY) / 3600 end
	eq(table.concat(all, " "), "1-3 5-8")
end

local tests = neighbors.each(support, IMPLS, CHECKS)

-- Whoever looks for something has to know what couldn't be looked at.
function tests.what_cannot_be_read_is_told()
	local world = neighbors.new(support)
	local own = IMPLS.in_a_folder(world)
	add(world, own, calendars.new("Whole", at(MONDAY)))
	own.put("broken", "nonsense\r\n")
	local findable = calendars.findable(own.calendar, MARCH, function(clock) return clock end)
	check_that_search_reports_unreadable_entry(world, findable, "broken")
	-- In one file it can't be known what is missing, and to write it anew would take that away for good.
	own = IMPLS.in_a_file(world)
	add(world, own, calendars.new("Whole", at(MONDAY)))
	own.own.write(own.file_name, own.own.read(own.file_name) .. "BEGIN:VCALENDAR\r\n")
	eq(world.ask(function(told) return own.calendar.list_events(MARCH, told) end).discriminator, "failed")
	eq(world.ask(function(told) return own.calendar.add_event(calendars.new("B", at(MONDAY)), told) end).discriminator, "failed")
	world.close()
end

function tests.what_a_page_announces()
	local world = neighbors.new(support)
	local html, xml_names = require("pages.html"), support.read(support.root .. "/data/net/html-entities.txt")
	local root = html.create_xml_tree_parser(xml_names)([[<script type="application/ld+json">[{"@type":"MusicEvent","name":"Concert","startDate":"2026-03-02T20:00+01:00","endDate":"2026-03-02T22:30:00+0100","url":"https://hall.example/1",
		"location":{"@type":"Place","name":"Hall","address":{"@type":"PostalAddress","streetAddress":"Way 1","addressLocality":"Smalltown"}}},{"@type":"Festival","name":"Fair","startDate":"2026-03-05","endDate":"2026-03-07"},
		{"@type":"Event","name":"Tea","startDate":"2026-03-04T16:00"},{"@type":"Event","name":"Some day","startDate":"soon"},{"@type":"Product","name":"Cup"}]</script>]])
	local found = require("calendars.schema_org_events")({ url = "https://hall.example/", structured_data_items = require("pages.structured_data").extract_items(root) })
	eq(#found, 3)
	eq(found[1].place, "Hall, Way 1, Smalltown")
	eq(found[1].link, "https://hall.example/1")
	eq(found[2].when.last_day.day, 7)
	eq(found[3].when.discriminator, "wall clock")
	local own = IMPLS.in_a_folder(world)
	for _, one in ipairs(found) do add(world, own, one) end
	local all = world.value(function(told) return own.calendar.list_events(MARCH, told) end).value
	eq(#all, 3)
	eq(all[1].title, "Concert")
	eq(all[1].when.from_unix_seconds, 1772478000)
	eq(all[1].when.to_unix_seconds, 1772478000 + 9000)
	world.close()
end

-- Ann, whose calendar is a file, invites Bob, whose is a folder. What is sent is written as a mail and read as one, but goes through no server.
local function inviting_by_mail(watch)
	local message = require("mail.message")
	local world = neighbors.new(support)
	format = format or exchanged.format(support, "calendar")
	local zones_of = exchanged.zones_of(support)
	local function person(address, place)
		local own, last = { calendar = nil }, nil
		local options = { dependencies = world.tools, card_store = place(world, support, "calendar").cards, format = format, zones_of = zones_of, local_time_zone = zones_of("Europe/Berlin"), name = address, poll_ms = 50, my_addresses = { address } }
		own.calendar = kept.calendar(options)
		own.invitations = watch(require("calendars.invitations").of(options, { send_mail = function(mail, told)
			local bytes = message.write(mail, { name = "", address = address }, { unix_time = MONDAY, message_id = "<x@example.org>", shows_hidden = false })
			assert(bytes:find("Content%-Type: text/calendar; method=%u+; charset=utf%-8"))
			last = { to = mail.recipients[1].address, content = message.read(world.tools, bytes) }
			world.tools.schedule(function() told({ discriminator = "done", value = { not_sent_to = {} } }) end, world.tools.now_ms())
			return { cancel = function() end }
		end }), world)
		own.sent = function(to)
			eq(last.to, to)
			return last.content
		end
		return own
	end
	local ann, bob = person("ann@example.org", exchanged.places.in_a_file), person("bob@example.org", exchanged.places.in_a_folder)
	local new = calendars.new("Meeting", at(MONDAY))
	new.repeats, new.guests, new.reminders = weekly(3), { { name = "Bob", address = "bob@example.org", is_needed = true }, { name = "Ann", address = "ann@example.org", is_needed = true } }, { { seconds_before = 60 } }
	local event = add(world, ann, new)
	eq(event.organizer.is_me, true)
	eq(#world.value(function(told) return ann.invitations.invite(event, told) end), 0)
	local function received(own, content)
		local all = world.value(function(told) return own.invitations.read(content, told) end).value
		eq(#all, 1)
		return all[1]
	end
	local asked = received(bob, ann.sent("bob@example.org"))
	eq(asked.discriminator, "invited")
	eq(asked.event.organizer.address, "ann@example.org")
	eq(#asked.event.reminders, 0)
	eq(asked.event.change, nil)
	eq(#list(world, bob), 0)
	world.value(function(told) return asked.answer("comes", told) end)
	eq(shown(list(world, bob)), "Meeting 0, Meeting 7, Meeting 14")
	eq(list(world, bob)[3].guests[1].answer, "comes")
	local reply = received(ann, bob.sent("ann@example.org"))
	eq(reply.discriminator, "answered")
	eq(reply.guest.answer, "comes")
	event = world.value(reply.accept)
	eq(event.guests[1].answer, "comes")
	eq(#event.guests, 2)
	-- A new plan, and an old mail that comes after it.
	event = world.value(function(told) return event.series.change_all({ when = at(MONDAY + DAY) }, told) end)
	world.value(function(told) return ann.invitations.invite(event, told) end)
	world.value(function(told) return received(bob, ann.sent("bob@example.org")).answer("may come", told) end)
	eq(shown(list(world, bob)), "Meeting 1, Meeting 8, Meeting 15")
	eq(world.ask(function(told) return asked.answer("comes", told) end).discriminator, "failed")
	-- One time of it is off.
	local second = world.value(function(told) return list(world, ann)[2].change({ is_canceled = true }, told) end)
	world.value(function(told) return ann.invitations.invite(second, told) end)
	local off = received(bob, ann.sent("bob@example.org"))
	eq(off.discriminator, "canceled")
	world.value(off.accept)
	local states = {}
	for i, one in ipairs(list(world, bob)) do states[i] = tostring(one.is_canceled) end
	eq(table.concat(states, " "), "false true false")
	local nothing = world.value(function(told) return bob.invitations.read({ attachments = { { name = "a.ics", content_type = "text/calendar", read = function(told) return results.deliver_later(world.tools, told, results.success("nothing")) end }, { name = "b", content_type = "text/plain", read = function() error("nobody has to read this") end } } }, told) end)
	eq(#nothing.value, 0)
	eq(#nothing.data_losses, 1)
	eq(nothing.data_losses[1].lost_item_description, "a.ics")
	world.close()
end
function tests.inviting_by_mail() inviting_by_mail(function(invitations) return invitations end) end

-- What python-dateutil 2.9 makes of random rules: START|RULE|FROM|BEFORE|all times
function tests.repeats_as_others_understand_them()
	local count = 0
	for line in support.read(support.root .. "/data/tests/times/repeats.txt"):gmatch("[^\n]+") do
		local start, rule, from, before, all = line:match("^(.-)|(.-)|(.-)|(.-)|(.*)$")
		local words = {}
		for name, value in rule:gmatch("(%w+)=([^;]+)") do words[name] = value end
		local read = assert(rules.rule_from_parts(words, function() end))
		eq(table.concat(repeats.list_occurrence_clocks(read, tonumber(start), tonumber(from), tonumber(before)), " "), all, rule)
		local again = assert(rules.rule_from_parts(rules.parts_from_rule(read, function() return "" end), function() end))
		eq(table.concat(repeats.list_occurrence_clocks(again, tonumber(start), tonumber(from), tonumber(before)), " "), all, rule)
		count = count + 1
	end
	eq(count, 400)
	eq(rules.rule_from_parts({ FREQ = "DAILY", BYMONTH = "13" }, function() end), nil)
	eq(rules.rule_from_parts({ FREQ = "DAILY", BYDAY = "XX" }, function() end), nil)
	eq(rules.rule_from_parts({}, function() end), nil)
	-- What never comes up again ends.
	local never = repeats.create_rule("year", 1)
	never.months, never.days_of_month = { 2 }, { 30 }
	local found, has_more = repeats.list_occurrence_clocks(never, 0, 1, 1e15)
	eq(#found, 0)
	eq(has_more, false)
	-- A list has a limit and says so. A count has none.
	local daily = repeats.create_rule("day", 1)
	local limit = repeats.MAX_OCCURRENCES
	found, has_more = repeats.list_occurrence_clocks(daily, 0, 0, limit * 86400)
	eq(#found, limit)
	eq(has_more, false)
	found, has_more = repeats.list_occurrence_clocks(daily, 0, 0, (limit + 5) * 86400)
	eq(#found, limit)
	eq(has_more, true)
	eq(repeats.count_occurrences(daily, 0, (limit + 5) * 86400), limit + 5)
end

-- What Python's zoneinfo makes of random times and of those around changes: ZONE TIME OFFSET CLOCK TIME-OF-CLOCK
function tests.zones_as_others_understand_them()
	local zones_of = exchanged.zones_of(support)
	for line in support.read(support.root .. "/data/tests/times/zones.txt"):gmatch("[^\n]+") do
		local name, unix, offset, clock, back = line:match("(%S+) (%S+) (%S+) (%S+) (%S+)")
		local zone = assert(zones_of(name), name)
		eq(zone.get_offset_seconds(tonumber(unix)), tonumber(offset), line)
		eq(zones.unix_seconds_from_clock(zone, tonumber(clock)), tonumber(back), line)
	end
	eq(zones_of("../../etc/passwd"), nil)
	eq(zones_of("Nowhere/There"), nil)
	-- As a calendar describes it for others.
	local fields = require("icalendar_vcard.fields")
	for _, name in ipairs({ "Europe/Berlin", "America/New_York", "Asia/Kolkata", "Australia/Lord_Howe" }) do
		local zone = zones_of(name)
		local component = assert(fields.zone(zone))
		local read = fields.moments(function() end, { VTIMEZONE = { discriminator = "list", items = { { discriminator = "object", fields = component } } } })
		for day = 0, 700, 5 do
			local clock = MONDAY + day * DAY
			local moment = read(fields.property(fields.date_time_text_from_clock(clock, false), { TZID = name }))[1]
			eq(zones.unix_seconds_from_clock(moment.zone, clock), zones.unix_seconds_from_clock(zone, clock), name .. " " .. day)
		end
	end
end

return tests
