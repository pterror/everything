-- A calendar made of cards (lua/icalendar_vcard/card.lua), each one iCalendar (RFC 5545) with one event and all its repetitions.
--
--   kept.calendar({ tools, cards, format, zones_of, here, name, poll_ms, my_addresses }) -> a calendar.Calendar. format: net.content_lines', of
--     data/net/icalendar.abnf. zones_of(name) -> a times.time_zones' TimeZone, or nil. here: the Zone where one is, which says which times whole days are.
--     my_addresses: for which guest is me. poll_ms: how often to look for changes while somebody follows
--
-- A change of one time of what repeats is kept beside the whole, as its RECURRENCE-ID says. A split into two series is two cards: the new one is added first,
-- and taken back if the old one can't be shortened. RANGE=THISANDFUTURE, which few programs write, is read as if it were for that one time.
local calendars = require("calendars.calendar")
local card = require("icalendar_vcard.card")
local content_lines = require("net.content_lines")
local days = require("times.days")
local fields = require("icalendar_vcard.fields")
local hash = require("web.hash")
local repeats = require("times.recurrence")
local results = require("results")
local rules = require("times.recurrence_rule_format")
--: local schema = require("net.json_schema")
local zones = require("times.time_zones")

local M = {}

--: CalendarDependencies = { now_ms = Function({}, { Number }), now_unix_seconds = Function({}, { Number }), schedule = Function({ Function({}, {}), Optional(Number) }, {}), random_bytes = Function({ Number }, { String }) }
--: extends(CalendarDependencies, results.EventLoop)
--: Options = { dependencies = CalendarDependencies, card_store = card.Cards, format = content_lines.ContentLineFormat, zones_of = fields.ZonesOf, local_time_zone = zones.TimeZone, name = String, poll_ms = Number, my_addresses = List(String) }
--: is_data_type(Options)
--: local Component = schema.Fields
--: local Event = calendars.Event
--: local EventChanges = calendars.EventChanges
--: local Running = results.Operation
--: TellEvent = Function({ results.Result(Event) }, {})
-- Of one card. master: what says how it repeats, or nil if only single times are there. others: by the clock that each takes the place of. clocks: the times that
-- are there at all, from <= clock < before, by the master's clocks
--: Read = { card = card.Card, whole = Component, uid = String, master = Optional(Component), start = Optional(fields.DateOrDateTime), length = Number, rule = Optional(repeats.RecurrenceRule), extra = List(Number), left_out = List(Number), others = Map(Number, Component), moments = Function({ fields.Property }, { List(fields.DateOrDateTime) }), problem = Optional(String) }

local ANSWERS = { ACCEPTED = "comes", DECLINED = "doesn't come", TENTATIVE = "may come" }
--: is(ANSWERS, Map(String, calendars.Answer))
local WAY_BACK = 400 * 366 * 86400

local function sorted_set(set)
	--: is(set, Set(Number))
	--: returns(List(Number))
	local all = {}
	--: is(all, List(Number))
	for one in pairs(set) do all[#all + 1] = one end
	table.sort(all)
	return all
end

-- How long it is, by the clock.
local function length_of(component, start, moments)
	--: is(component, Component)
	--: is(start, fields.DateOrDateTime)
	--: is(moments, Function({ fields.Property }, { List(fields.DateOrDateTime) }))
	--: returns(Number)
	local ends = fields.find_property(component, "DTEND")
	local finish = ends and moments(ends)[1]
	if finish then
		-- It can end in another zone, as a flight does.
		local own, other = start.zone, finish.zone
		if own and other and own.name ~= other.name then return math.max(0, zones.unix_seconds_from_clock(other, finish.clock) - zones.unix_seconds_from_clock(own, start.clock)) end
		return math.max(0, finish.clock - start.clock)
	end
	return fields.seconds(fields.text(component, "DURATION")) or start.is_day and 86400 or 0
end

-- Whoever has one of these addresses answers so. whose: in small letters.
local function set_answer(component, answer, whose)
	--: is(component, Component)
	--: is(answer, calendars.Answer)
	--: is(whose, Set(String))
	--: returns()
	local all = fields.list_properties(component, "ATTENDEE")
	for i, one in ipairs(all) do
		if whose[fields.plain(one.value):lower():gsub("^mailto:", "")] then
			local parameters = {}
			--: is(parameters, schema.Fields)
			for name, value in pairs(one.parameters) do parameters[name] = value end
			parameters.PARTSTAT = answer == "comes" and "ACCEPTED" or answer == "doesn't come" and "DECLINED" or answer == "may come" and "TENTATIVE" or "NEEDS-ACTION"
			parameters.RSVP = nil
			all[i] = { value = one.value, parameters = parameters }
		end
	end
	fields.put_all(component, "ATTENDEE", all)
end
M.set_answer = set_answer

-- event_of(card, clock): the Event of this one of its times; nil: of the first.
--: Kept = { calendar = calendars.Calendar, event_of = Function({ card.Card, Optional(Number) }, { Optional(Event) }) }
function M.create_with_event_lookup(options)
	--: is(options, Options)
	--: returns(Kept)
	local tools, cards, format, here = options.dependencies, options.card_store, options.format, options.local_time_zone
	local mine = {}
	--: is(mine, Set(String))
	for _, one in ipairs(options.my_addresses) do mine[one:lower()] = true end

	local function read(own)
		--: is(own, card.Card)
		--: returns(Optional(Read))
		local whole = fields.parse_calendar_or_card_text(format, own.text)
		if not whole then return nil end
		local moments = fields.moments(options.zones_of, whole)
		local found = { card = own, whole = whole, uid = "", master = nil, start = nil, length = 0, rule = nil, extra = {}, left_out = {}, others = {}, moments = moments, problem = nil }
		--: is(found, Read)
		local events = fields.list_components(whole, "VEVENT")
		for _, one in ipairs(events) do if not fields.find_property(one, "RECURRENCE-ID") then found.master = one end end
		local master = found.master
		if master then
			local begins = fields.find_property(master, "DTSTART")
			local start = begins and moments(begins)[1]
			if not start then
				found.problem = "it has no time that can be understood"
				return found
			end
			found.start, found.length = start, length_of(master, start, moments)
			local rule = fields.find_property(master, "RRULE")
			if rule then
				local read_rule, why = rules.rule_from_parts(fields.rule_parts_from_property(rule), function(text)
					local clock, _, is_utc = fields.clock_of(text)
					if clock and is_utc and not start.is_day then return zones.clock_from_unix_seconds(start.zone or here, clock) end
					return clock
				end)
				found.rule = read_rule
				if not read_rule then found.problem = "how it repeats can't be understood: " .. (why or "") end
			end
		end
		-- By the clocks of the master, whatever zone it's said in.
		local start = found.start
		local function clock(moment)
			--: is(moment, fields.DateOrDateTime)
			--: returns(Number)
			if start and start.is_day then return moment.clock - moment.clock % 86400 end
			local zone, other = start and start.zone, moment.zone
			if zone and other and zone.name ~= other.name then return zones.clock_from_unix_seconds(zone, zones.unix_seconds_from_clock(other, moment.clock)) end
			return moment.clock
		end
		if master then
			for _, one in ipairs(fields.list_properties(master, "RDATE")) do for _, moment in ipairs(moments(one)) do found.extra[#found.extra + 1] = clock(moment) end end
			for _, one in ipairs(fields.list_properties(master, "EXDATE")) do for _, moment in ipairs(moments(one)) do found.left_out[#found.left_out + 1] = clock(moment) end end
		end
		for _, one in ipairs(events) do
			local id = fields.find_property(one, "RECURRENCE-ID")
			local moment = id and moments(id)[1]
			if moment then found.others[clock(moment)] = one end
		end
		local first = events[1]
		found.uid = first and fields.text(first, "UID") or ""
		return found
	end

	-- By the rule and what is besides, without those that are left out.
	local function clocks_of(found, from, before)
		--: is(found, Read)
		--: is(from, Number)
		--: is(before, Number)
		--: returns(List(Number))
		local all, start, rule = {}, found.start, found.rule
		--: is(all, Set(Number))
		if not start then return {} end
		if rule then for _, clock in ipairs(repeats.list_occurrence_clocks(rule, start.clock, from, before)) do all[clock] = true end
		elseif start.clock >= from and start.clock < before then all[start.clock] = true end
		for _, clock in ipairs(found.extra) do if clock >= from and clock < before then all[clock] = true end end
		for _, clock in ipairs(found.left_out) do all[clock] = nil end
		return sorted_set(all)
	end

	local function when_of(start, length)
		--: is(start, fields.DateOrDateTime)
		--: is(length, Number)
		--: returns(calendars.When)
		local zone = start.zone
		if start.is_day then
			local first = start.clock / 86400
			return { discriminator = "days", first_day = days.day_from_day_number(first), last_day = days.day_from_day_number(first + math.max(1, math.floor(length / 86400)) - 1) }
		elseif not zone then return { discriminator = "wall clock", from_clock = start.clock, to_clock = start.clock + length } end
		local from = zones.unix_seconds_from_clock(zone, start.clock)
		return { discriminator = "times", from_unix_seconds = from, to_unix_seconds = math.max(from, zones.unix_seconds_from_clock(zone, start.clock + length)), zone_name = zone.name }
	end

	local function guest(property)
		--: is(property, fields.Property)
		--: returns(calendars.Guest)
		local address = fields.plain(property.value):gsub("^[Mm][Aa][Ii][Ll][Tt][Oo]:", "")
		return { name = fields.parameter(property, "CN"), address = address, answer = ANSWERS[fields.parameter(property, "PARTSTAT"):upper()] or "hasn't answered",
			is_needed = fields.parameter(property, "ROLE"):upper() ~= "OPT-PARTICIPANT" and fields.parameter(property, "ROLE"):upper() ~= "NON-PARTICIPANT", is_me = mine[address:lower()] == true }
	end

	-- What a When is for the file; nil and why: it can't be.
	local function start_of(when)
		--: is(when, calendars.When)
		--: returns(Optional(fields.DateOrDateTime), Number, Optional(String))
		if when.discriminator == "days" then
			if not days.is_valid_day(when.first_day) or not days.is_valid_day(when.last_day) then return nil, 0, "there is no such day" end
			local first, last = days.day_number_from_day(when.first_day), days.day_number_from_day(when.last_day)
			if last < first then return nil, 0, "it ends before it begins" end
			return { clock = first * 86400, is_day = true, zone = nil }, (last - first + 1) * 86400, nil
		elseif when.discriminator == "wall clock" then
			if when.to_clock < when.from_clock then return nil, 0, "it ends before it begins" end
			return { clock = math.floor(when.from_clock), is_day = false, zone = nil }, math.floor(when.to_clock) - math.floor(when.from_clock), nil
		end
		local name, from, to = when.zone_name, math.floor(when.from_unix_seconds), math.floor(when.to_unix_seconds)
		local zone = name and options.zones_of(name) or not name and zones.utc or nil
		if not zone then return nil, 0, "unknown time zone: " .. (name or "") end
		if to < from then return nil, 0, "it ends before it begins" end
		local clock = zones.clock_from_unix_seconds(zone, from)
		return { clock = clock
, is_day = false, zone = zone }, zones.clock_from_unix_seconds(zone, to) - clock, nil
	end

	local function set_time(component, start, length)
		--: is(component, Component)
		--: is(start, fields.DateOrDateTime)
		--: is(length, Number)
		--: returns()
		fields.set_property(component, "DTSTART", fields.moment(start))
		fields.set_property(component, "DURATION", nil)
		fields.set_property(component, "DTEND", fields.moment({ clock = start.clock + length, is_day = start.is_day, zone = start.zone }))
	end
	-- Whoever reads it has to be told the rules of a zone (RFC 5545, section 3.2.19).
	local function add_zone(whole, start)
		--: is(whole, Component)
		--: is(start, fields.DateOrDateTime)
		--: returns()
		local zone = start.zone
		if not zone or zone.name == "UTC" then return end
		local all = fields.list_components(whole, "VTIMEZONE")
		for _, one in ipairs(all) do if fields.text(one, "TZID") == zone.name then return end end
		local own = fields.zone(zone)
		if own then
			all[#all + 1] = own
			fields.put_inner(whole, "VTIMEZONE", all)
		end
	end

	-- sequence: which version of the plan it is. Whoever only answers leaves it as it is (RFC 5546, section 2.1.4).
	local function stamp(component, is_new, is_answer)
		--: is(component, Component)
		--: is(is_new, Boolean)
		--: is(is_answer, Boolean)
		--: returns()
		local now = fields.date_time_text_from_clock(math.floor(tools.now_unix_seconds()), false) .. "Z"
		fields.set_property(component, "DTSTAMP", fields.property(now, nil))
		if is_new then return fields.set_property(component, "CREATED", fields.property(now, nil)) end
		fields.set_property(component, "LAST-MODIFIED", fields.property(now, nil))
		if not is_answer then fields.set_property(component, "SEQUENCE", fields.property((tonumber(fields.text(component, "SEQUENCE")) or 0) + 1, nil)) end
	end
	local function set_guests(component, invited)
		--: is(component, Component)
		--: is(invited, List(calendars.Invited))
		--: returns()
		local before, all = {}, {}
		--: is(before, Map(String, fields.Property)); is(all, List(fields.Property))
		for _, one in ipairs(fields.list_properties(component, "ATTENDEE")) do before[guest(one).address:lower()] = one end
		for i, one in ipairs(invited) do
			local known = before[one.address:lower()]
			all[i] = fields.property("mailto:" .. one.address, { CN = one.name, ROLE = one.is_needed and "REQ-PARTICIPANT" or "OPT-PARTICIPANT",
				PARTSTAT = known and fields.parameter(known, "PARTSTAT") or "NEEDS-ACTION", RSVP = "TRUE" })
		end
		fields.put_all(component, "ATTENDEE", all)
		local me = options.my_addresses[1]
		if #all == 0 then fields.set_property(component, "ORGANIZER", nil)
		elseif me and not fields.find_property(component, "ORGANIZER") then fields.set_property(component, "ORGANIZER", fields.property("mailto:" .. me, nil)) end
	end
	-- Those that remind so long before the beginning, and all others.
	local function seconds_before(alarm)
		--: is(alarm, Component)
		--: returns(Optional(Number))
		local trigger = fields.find_property(alarm, "TRIGGER")
		local seconds = trigger and fields.parameter(trigger, "RELATED"):upper() ~= "END" and fields.seconds(fields.plain(trigger.value))
		return seconds and -seconds or nil
	end
	local function set_reminders(component, reminders, title)
		--: is(component, Component)
		--: is(reminders, List(calendars.Reminder))
		--: is(title, String)
		--: returns()
		local all = {}
		--: is(all, List(Component))
		for _, one in ipairs(fields.list_components(component, "VALARM")) do if not seconds_before(one) then all[#all + 1] = one end end
		for _, one in ipairs(reminders) do
			local alarm = {}
			--: is(alarm, Component)
			fields.set_property(alarm, "ACTION", fields.property("DISPLAY", nil))
			fields.set_property(alarm, "DESCRIPTION", fields.property(title, nil))
			fields.set_property(alarm, "TRIGGER", fields.property(fields.duration(-one.seconds_before), nil))
			all[#all + 1] = alarm
		end
		fields.put_inner(component, "VALARM", all)
	end
	local function set_labels(component, labels)
		--: is(component, Component)
		--: is(labels, List(String))
		--: returns()
		fields.set_or_remove_text_list_property(component, "CATEGORIES", labels)
	end
	-- All but the time.
	local function apply(component, changes)
		--: is(component, Component)
		--: is(changes, EventChanges)
		--: returns()
		local title, place, notes, link, labels, is_busy, is_canceled, guests, reminders = changes.title, changes.place, changes.notes, changes.link, changes.labels, changes.is_busy, changes.is_canceled, changes.guests, changes.reminders
		if title then fields.put_text(component, "SUMMARY", title) end
		if place then fields.put_text(component, "LOCATION", place) end
		if notes then fields.put_text(component, "DESCRIPTION", notes) end
		if link then fields.put_text(component, "URL", link) end
		if labels then set_labels(component, labels) end
		if is_busy ~= nil then fields.set_property(component, "TRANSP", fields.property(is_busy and "OPAQUE" or "TRANSPARENT", nil)) end
		if is_canceled ~= nil then fields.set_property(component, "STATUS", fields.property(is_canceled and "CANCELLED" or "CONFIRMED", nil)) end
		if guests then set_guests(component, guests) end
		if reminders then set_reminders(component, reminders, fields.text(component, "SUMMARY")) end
	end
	local function set_rule(component, rule, start)
		--: is(component, Component)
		--: is(rule, repeats.RecurrenceRule)
		--: is(start, fields.DateOrDateTime)
		--: returns(Optional(String))
		local words = rules.parts_from_rule(rule, function(clock)
			if start.is_day then return fields.date_time_text_from_clock(clock, true) end
			local zone = start.zone
			return fields.date_time_text_from_clock(zone and zones.unix_seconds_from_clock(zone, clock) or clock, false) .. (zone and "Z" or "")
		end)
		-- What nobody could read again isn't written.
		local again, why = rules.rule_from_parts(words, function() return 0 end)
		if not again then return why or "it can't repeat like that" end
		fields.set_property(component, "RRULE", fields.property_from_rule_parts(words))
		return nil
	end
	-- The events in it, the whole first and the others by their time.
	local function put_events(found, master, others)
		--: is(found, Read)
		--: is(master, Optional(Component))
		--: is(others, Map(Number, Component))
		--: returns(Component)
		local whole, all, keys = fields.copy(found.whole), {}, {}
		--: is(all, List(Component)); is(keys, Set(Number))
		if master then all[1] = master end
		for clock in pairs(others) do keys[clock] = true end
		for _, clock in ipairs(sorted_set(keys)) do all[#all + 1] = others[clock] end
		fields.put_inner(whole, "VEVENT", all)
		return whole
	end
	local function put_moments(component, name, clocks, start)
		--: is(component, Component)
		--: is(name, String)
		--: is(clocks, List(Number))
		--: is(start, fields.DateOrDateTime)
		--: returns()
		local all = {}
		--: is(all, List(fields.Property))
		for i, clock in ipairs(clocks) do all[i] = fields.moment({ clock = clock, is_day = start.is_day, zone = start.zone }) end
		fields.put_all(component, name, all)
	end
	local function text_of(whole)
		--: is(whole, Component)
		--: returns(String)
		return fields.serialize_calendar_or_card_component(format, whole, "VCALENDAR")
	end

	-- A key is that of the card, and in front which time it is, or this for what doesn't repeat, so that it can be moved.
	local ONCE = "once"
	local make
	-- Tells the event of this clock in a card as it is after a change; nil: the first there is.
	local function tell(clock, told)
		--: is(clock, Optional(Number))
		--: is(told, results.ResultCallback(Event))
		--: returns(results.ResultCallback(card.Card))
		return function(result)
			--: is(result, results.Result(card.Card))
			if result.discriminator ~= "done" then return told(result) end
			local found = read(result.value)
			local event = found and make(found, clock)
			if event then told(results.success(event)) else told({ discriminator = "unclear", error_message = "it was written, but can't be read back" }) end
		end
	end

	-- With all its times moved by so much, and beginning like this.
	local function moved(found, start, length)
		--: is(found, Read)
		--: is(start, fields.DateOrDateTime)
		--: is(length, Number)
		--: returns(Optional(Component), Map(Number, Component), Optional(String))
		local master, before = found.master, found.start
		if not master or not before then return nil, {}, "it doesn't repeat" end
		local own, by = fields.copy(master), start.clock - before.clock
		local rule, others = found.rule, {}
		--: is(others, Map(Number, Component))
		if rule then
			local by_days = math.floor(start.clock / 86400) - math.floor(before.clock / 86400)
			local has_days = #rule.days_of_month + #rule.days_of_year + #rule.weeks_of_year + #rule.months + #rule.set_positions > 0
			local weekdays = {}
			--: is(weekdays, List(repeats.RecurrenceWeekday))
			for i, one in ipairs(rule.weekdays) do
				has_days = has_days or one.nth ~= nil
				weekdays[i] = { weekday = (one.weekday - 1 + by_days) % 7 + 1, nth = nil }
			end
			if by_days ~= 0 and has_days then return nil, {}, "it repeats on certain days, so it has to be said how it repeats then" end
			if start.clock % 86400 ~= before.clock % 86400 and #rule.hours + #rule.minutes + #rule.seconds > 0 then return nil, {}, "it repeats at certain times, so it has to be said how it repeats then" end
			local last = rule.last_clock
			local new = { unit = rule.unit, interval = rule.interval, occurrence_count = rule.occurrence_count, last_clock = last and last + by, months = rule.months, weeks_of_year = rule.weeks_of_year, days_of_year = rule.days_of_year, days_of_month = rule.days_of_month,
				weekdays = by_days == 0 and rule.weekdays or weekdays, hours = rule.hours, minutes = rule.minutes, seconds = rule.seconds, set_positions = rule.set_positions, week_starts_on = rule.week_starts_on } --: is(new, repeats.RecurrenceRule)
			local why = set_rule(own, new, start)
			if why then return nil, {}, why end
		end
		set_time(own, start, length)
		local function shifted(clocks)
			--: is(clocks, List(Number))
			--: returns(List(Number))
			local all = {}
			--: is(all, List(Number))
			for i, clock in ipairs(clocks) do all[i] = clock + by end
			return all
		end
		put_moments(own, "RDATE", shifted(found.extra), start)
		put_moments(own, "EXDATE", shifted(found.left_out), start)
		for clock, one in pairs(found.others) do
			local other = fields.copy(one)
			fields.set_property(other, "RECURRENCE-ID", fields.moment({ clock = clock + by, is_day = start.is_day, zone = start.zone }))
			local begins = fields.find_property(one, "DTSTART")
			local moment = begins and found.moments(begins)[1]
			-- One that was only changed otherwise moves along.
			if moment and moment.clock == clock and moment.is_day == before.is_day then set_time(other, { clock = clock + by, is_day = start.is_day, zone = start.zone }, length) end
			others[clock + by] = other
		end
		return own, others, nil
	end

	-- Only what is before this clock, or only what is from it on. How often it repeated before that counts.
	local function part_of(found, master, clock, is_before)
		--: is(found, Read)
		--: is(master, Component)
		--: is(clock, Number)
		--: is(is_before, Boolean)
		--: returns(Optional(Component))
		local own, start, rule, others = fields.copy(master), found.start, found.rule, {}
		--: is(others, Map(Number, Component))
		if not start then return nil end
		if rule then
			local times = rule.occurrence_count
			local count = times and repeats.count_occurrences(rule, start.clock, clock) or 0
			local last = rule.last_clock
			local new = { unit = rule.unit, interval = rule.interval, occurrence_count = times and not is_before and times - count or nil, last_clock = last, months = rule.months, weeks_of_year = rule.weeks_of_year, days_of_year = rule.days_of_year,
				days_of_month = rule.days_of_month, weekdays = rule.weekdays, hours = rule.hours, minutes = rule.minutes, seconds = rule.seconds, set_positions = rule.set_positions, week_starts_on = rule.week_starts_on } --: is(new, repeats.RecurrenceRule)
			if is_before then new.last_clock = clock - (start.is_day and 86400 or 1) end
			set_rule(own, new, start)
		end
		local function some(clocks)
			--: is(clocks, List(Number))
			--: returns(List(Number))
			local all = {}
			--: is(all, List(Number))
			for _, one in ipairs(clocks) do if (one < clock) == is_before then all[#all + 1] = one end end
			return all
		end
		put_moments(own, "RDATE", some(found.extra), start)
		put_moments(own, "EXDATE", some(found.left_out), start)
		for at, one in pairs(found.others) do if (at < clock) == is_before then others[at] = one end end
		local whole = put_events(found, own, others)
		if not is_before then
			set_time(own, { clock = clock, is_day = start.is_day, zone = start.zone }, found.length)
			whole = put_events(found, own, others)
		end
		return whole
	end

	local function with_uid(whole, uid)
		--: is(whole, Component)
		--: is(uid, String)
		--: returns()
		for _, one in ipairs(fields.list_components(whole, "VEVENT")) do fields.set_property(one, "UID", fields.property(uid, nil)) end
	end
	local function new_uid() return hash.hex_from_bytes(tools.random_bytes(16)) end

	local function is_invited(component)
		--: is(component, Component)
		--: returns(Boolean)
		for _, one in ipairs(fields.list_properties(component, "ATTENDEE")) do if guest(one).is_me then return true end end
		return false
	end
	local function series_of(found, clock)
		--: is(found, Read)
		--: is(clock, Number)
		--: returns(Optional(calendars.Series))
		local master, start, own = found.master, found.start, found.card
		local replace, remove, add = own.replace, own.remove, cards.add_card
		if not master or not start or not replace or not remove or not add then return nil end
		if not found.rule and not fields.find_property(master, "RRULE") and #found.extra == 0 then return nil end
		local first = start.clock
		local function change_all(which, changes, told, next_)
			--: is(which, Read)
			--: is(changes, EventChanges)
			--: is(told, results.ResultCallback(calendars.Event))
			--: is(next_, Function({ Component, Number }, { Running }))
			--: returns(Running)
			local whole_master, begins = which.master, which.start
			if not whole_master or not begins then return results.deliver_later(tools, told, results.failed("it doesn't repeat")) end
			local others, at, when = which.others, begins.clock, changes.when
			local new = fields.copy(whole_master)
			local moment = begins
			if when then
				local to, length, why = start_of(when)
				if not to then return results.deliver_later(tools, told, results.failed(why or "")) end
				local all, shifted, problem = moved(which, to, length)
				if not all then return results.deliver_later(tools, told, results.failed(problem or "")) end
				new, others, at, moment = all, shifted, to.clock, to
			end
			apply(new, changes)
			stamp(new, false, false)
			local whole = put_events(which, new, others)
			add_zone(whole, moment)
			return next_(whole, at)
		end
		local function remove_from_here(told)
			--: is(told, results.ResultCallback(card.Card))
			--: returns(Running)
			local whole = part_of(found, master, clock, true)
			if not whole then return results.deliver_later(tools, told, results.failed("it doesn't repeat")) end
			return replace(text_of(whole), told)
		end
		return { repeats = found.rule, extra_clocks = found.extra, left_out_clocks = found.left_out, change_all = function(changes, told)
			return change_all(found, changes, told, function(whole, at) return replace(text_of(whole), tell(at, told)) end)
		end, change_from_here = function(changes, told)
			if clock == first then return change_all(found, changes, told, function(whole, at) return replace(text_of(whole), tell(at, told)) end) end
			local after = part_of(found, master, clock, false)
			local later = after and read({ key = "", text = text_of(after) })
			if not later then return results.deliver_later(tools, told, results.failed("it can't be split")) end
			return change_all(later, changes, told, function(whole, at)
				local uid, steps = new_uid(), results.create_operation_sequence()
				with_uid(whole, uid)
				steps.set_current_operation(add({ uid = uid, text = text_of(whole) }, function(added)
					if added.discriminator ~= "done" then return told(added) end
					steps.set_current_operation(remove_from_here(function(shortened)
						if shortened.discriminator == "done" then return tell(at, told)(added) end
						local take_back = added.value.remove
						local function both() told({ discriminator = "unclear", error_message = "the times from there on may be there twice: " .. results.error_message_from_result(shortened) }) end
						if not take_back then return both() end
						take_back(function(taken) if taken.discriminator == "done" then told(shortened) else both() end end)
					end))
				end))
				return steps.operation
			end)
		end, repeat_differently = function(rule, told)
			local new, others = fields.copy(master), {}
			--: is(others, Map(Number, Component))
			local why = set_rule(new, rule, start)
			if why then return results.deliver_later(tools, told, results.failed(why)) end
			stamp(new, false, false)
			-- Of those that were changed on their own, the ones that still come up.
			for at, one in pairs(found.others) do if repeats.list_occurrence_clocks(rule, first, at, at + 1)[1] then others[at] = one end end
			return replace(text_of(put_events(found, new, others)), tell(first, told))
		end, remove_all = remove, remove_from_here = function(told)
			if clock == first then return remove(told) end
			return remove_from_here(function(result) if result.discriminator == "done" then told(results.success_without_value) else told(result) end end)
		end, answer_all = is_invited(master) and function(said, told)
			local new = fields.copy(master)
			set_answer(new, said, mine)
			stamp(new, false, true)
			return replace(text_of(put_events(found, new, found.others)), tell(clock, told))
		end or nil }
	end

	-- clock: which of its times; nil: the first there is.
	make = function(found, wanted)
		--: is(found, Read)
		--: is(wanted, Optional(Number))
		--: returns(Optional(Event))
		local clock, master, start = wanted, found.master, found.start
		if not clock then
			local at = {}
			--: is(at, Set(Number))
			if start then
				local own = clocks_of(found, start.clock, start.clock + WAY_BACK / 40)[1]
				if own then at[own] = true end
			end
			for one in pairs(found.others) do at[one] = true end
			clock = sorted_set(at)[1] or start and start.clock
		end
		if not clock then return nil end
		local at = clock
		local other = found.others[at]
		local component = other or master
		if not component then return nil end
		local begins, length = start and { clock = at, is_day = start.is_day, zone = start.zone } or nil, found.length
		--: is(begins, Optional(fields.DateOrDateTime))
		if other then
			local said = fields.find_property(other, "DTSTART")
			begins = said and found.moments(said)[1] or begins
			if begins then length = length_of(other, begins, found.moments) end
		end
		if not begins then return nil end
		local moment, long = begins, length
		local guests, reminders, i_am = {}, {}, nil
		--: is(guests, List(calendars.Guest)); is(reminders, List(calendars.Reminder)); is(i_am, Optional(calendars.Guest))
		for i, one in ipairs(fields.list_properties(component, "ATTENDEE")) do
			local own = guest(one)
			guests[i] = own
			if own.is_me then i_am = own end
		end
		for _, one in ipairs(fields.list_components(component, "VALARM")) do
			local seconds = seconds_before(one)
			if seconds then reminders[#reminders + 1] = { seconds_before = seconds } end
		end
		local organizer = fields.find_property(component, "ORGANIZER")
		local replace, remove = found.card.replace, found.card.remove
		local is_single = not found.rule and #found.extra == 0

		-- This one time with something else in it: itself, or beside the whole.
		local function change_this(edit, is_answer, told)
			--: is(edit, Function({ Component }, {}))
			--: is(is_answer, Boolean)
			--: is(told, results.ResultCallback(Event))
			--: returns(Running)
			if not replace then return results.deliver_later(tools, told, results.failed("it's read-only")) end
			local own = fields.copy(component)
			local whole
			if other or not is_single then
				if not other then
					for _, name in ipairs({ "RRULE", "RDATE", "EXDATE" }) do own[name] = nil end
					set_time(own, moment, long)
					fields.set_property(own, "RECURRENCE-ID", fields.moment(moment))
				end
				edit(own)
				local others = {}
				--: is(others, Map(Number, Component))
				for key, one in pairs(found.others) do others[key] = one end
				others[at] = own
				whole = put_events(found, master, others)
			else
				edit(own)
				whole = put_events(found, own, found.others)
			end
			stamp(own, false, is_answer)
			local begins_now = fields.find_property(own, "DTSTART")
			local now = begins_now and found.moments(begins_now)[1]
			add_zone(whole, now or moment)
			return replace(text_of(whole), tell(not other and is_single and now and now.clock or at, told))
		end

		local change = replace and function(changes, told)
			--: is(changes, EventChanges)
			--: is(told, results.ResultCallback(Event))
			local when = changes.when
			local to, new_length, why = moment, long, nil
			if when then
				local new, own_length, own_why = start_of(when)
				if not new then return results.deliver_later(tools, told, results.failed(own_why or "")) end
				to, new_length, why = new, own_length, own_why
			end
			if why then return results.deliver_later(tools, told, results.failed(why)) end
			return change_this(function(own)
				if when then set_time(own, to, new_length) end
				apply(own, changes)
			end, false, told)
		end or nil
		local remove_this = replace and remove and function(told)
			--: is(told, results.ResultCallback(results.NoValue))
			local whole_start = start
			if is_single and not other or not master or not whole_start then return remove(told) end
			local own, others, left_out = fields.copy(master), {}, {}
			--: is(others, Map(Number, Component)); is(left_out, List(Number))
			for i, one in ipairs(found.left_out) do left_out[i] = one end
			left_out[#left_out + 1] = at
			put_moments(own, "EXDATE", left_out, whole_start)
			stamp(own, false, false)
			for key, one in pairs(found.others) do if key ~= at then others[key] = one end end
			return replace(text_of(put_events(found, own, others)), function(result) if result.discriminator == "done" then told(results.success_without_value) else told(result) end end)
		end or nil
		local answer = replace and i_am and function(said, told)
			--: is(said, calendars.Answer)
			--: is(told, results.ResultCallback(Event))
			return change_this(function(own) set_answer(own, said, mine) end, true, told)
		end or nil
		return { key = (is_single and next(found.others) == nil and ONCE or ("%.0f"):format(at)) .. " " .. found.card.key, icalendar = found.card.text, title = fields.text(component, "SUMMARY"),
 when = when_of(moment, long), place = fields.text(component, "LOCATION"), notes = fields.text(component, "DESCRIPTION"), link = fields.text(component, "URL"),
			labels = fields.texts(component, "CATEGORIES"), is_busy = fields.text(component, "TRANSP"):upper() ~= "TRANSPARENT", is_canceled = fields.text(component, "STATUS"):upper() == "CANCELLED", guests = guests,
			organizer = organizer and guest(organizer) or nil, reminders = reminders, series = series_of(found, at), change = change, remove = remove_this, answer = answer }
	end

	local add = cards.add_card
	local function look(told)
		--: is(told, results.ResultCallback(List(card.Card)))
		--: returns(Running)
		return cards.list({ component = "VEVENT", from_unix_seconds = nil, before_unix_seconds = nil }, told)
	end
	local calendar = { name = options.name, list_events = function(period, told)
		local function unix_of(clock) return zones.unix_seconds_from_clock(here, clock) end
		return cards.list({ component = "VEVENT", from_unix_seconds = period.from_unix_seconds, before_unix_seconds = period.before_unix_seconds }, function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			local all, losses, starts = {}, {}, {}
			--: is(all, List(Event)); is(losses, List(results.DataLoss)); is(starts, Map(Event, Number))
			for _, one in ipairs(listed.value) do
				local found = read(one)
				if not found or #fields.list_components(found.whole, "VEVENT") == 0 then
					if not found then losses[#losses + 1] = { lost_item_description = one.key, reason = "it isn't a calendar" } end
					continue
				end
				local problem, master = found.problem, found.master
				if problem then losses[#losses + 1] = { lost_item_description = one.key, identifying_content = master and fields.text(master, "SUMMARY") or nil, reason = problem } end
				local wanted = {}
				--: is(wanted, Set(Number))
				-- A day more on both sides, as it's by the clocks of its zone.
				for _, clock in ipairs(clocks_of(found, period.from_unix_seconds - found.length - 2 * 86400, period.before_unix_seconds + 2 * 86400)) do wanted[clock] = true end
				for clock in pairs(found.others) do wanted[clock] = true end
				for _, clock in ipairs(sorted_set(wanted)) do
					local event = make(found, clock)
					if event then
						local from, to = calendars.times_of(event.when, unix_of)
						if from < period.before_unix_seconds and (to > period.from_unix_seconds or from == to and from >= period.from_unix_seconds) then
							all[#all + 1] = event
							starts[event] = from
						end
					end
				end
			end
			table.sort(all, function(a, b)
				local x, y = starts[a] or 0, starts[b] or 0
				if x ~= y then return x < y end
				return a.title < b.title
			end)
			told(results.success_with_data_losses(all, losses))
		end)
	end, find_one = function(key, told)
		local which, own = key:match("^(%S+) (.*)$")
		return cards.find_one(own or "", function(got)
			if got.discriminator ~= "done" then return told(got) end
			local there = got.value
			if not there then return told(results.success(nil)) end
			local found, clock = read(there), tonumber(which or "")
			if not found then return told(results.failed("it isn't a calendar")) end
			-- One that has begun to repeat since is told as its first time.
			if clock and not found.others[clock] and not clocks_of(found, clock, clock + 1)[1] then return told(results.success(nil)) end
			told(results.success(make(found, clock)))
		end)
	end, add_event = add and function(event, told)
		--: is(event, calendars.NewEvent)
		--: is(told, results.ResultCallback(Event))
		local start, length, why = start_of(event.when)
		if not start then return results.deliver_later(tools, told, results.failed(why or "")) end
		local own, whole, uid = {}, {}, new_uid()
		--: is(own, Component); is(whole, Component)
		fields.set_property(own, "UID", fields.property(uid, nil))
		stamp(own, true, false)
		set_time(own, start, length)
		apply(own, { title = event.title, place = event.place, notes = event.notes, link = event.link, labels = event.labels, is_busy = event.is_busy, guests = event.guests, reminders = event.reminders })
		local rule = event.repeats
		local problem = rule and set_rule(own, rule, start)
		if problem then return results.deliver_later(tools, told, results.failed(problem)) end
		fields.set_property(whole, "VERSION", fields.property("2.0", nil))
		fields.set_property(whole, "PRODID", fields.property("-//pdog//calendars//EN", nil))
		fields.put_inner(whole, "VEVENT", { own })
		add_zone(whole, start)
		return add({ uid = uid, text = text_of(whole) }, tell(start.clock, told))
	end or nil, subscribe_to_changes = function(follower)
		return card.subscribe_by_polling(tools, options.poll_ms, cards, { on_started = follower.on_started, on_interrupted = follower.on_interrupted, on_event = function(changed)
			local found = read(changed.card)
			local event = found and make(found, nil)
			if not event then return end
			if changed.discriminator == "added" then follower.on_event({ discriminator = "added", event = event }) elseif changed.discriminator == "changed" then follower.on_event({ discriminator = "changed", event = event }) else follower.on_event({ discriminator = "removed", event = event }) end
		end })
	end, remove_with_all_events = cards.remove_all } --: is(calendar, calendars.Calendar)
	local function first_of(own)
		--: is(own, card.Card)
		--: returns(Optional(Event))
		local found = read(own)
		return found and make(found, nil)
	end
	calendars.sources[calendar] = card.source({ event_loop = tools, poll_ms = options.poll_ms, card_store = cards, item_from_card = first_of, find_one = function(key, told)
		return cards.find_one(key, function(got)
			if got.discriminator ~= "done" then return told(got) end
			told(results.success(got.value and first_of(got.value)))
		end)
	end, properties_of = function(event) return calendars.properties_of(event, function(clock) return zones.unix_seconds_from_clock(options.local_time_zone, clock) end) end })
	return { calendar = calendar, event_of
 = function(own, clock)
		local found = read(own)
		return found and make(found, clock)
	end }
end
function M.calendar(options)
	--: is(options, Options)
	--: returns(calendars.Calendar)
	return M.create_with_event_lookup(options).calendar
end

return M
