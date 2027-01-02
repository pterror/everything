-- What happens when: a calendar, wherever it is kept.
--
--   CalendarAccount: all calendars of somebody
--     list_calendars(told), add_calendar(name, told)
--   Calendar:
--     list_events(period, told): all that has any part in it, by when they begin. What repeats is there once for each time that it happens. Lost is what can't be
--       understood, such as an event without a time
--     find_one(key, told): nil if there is no event with this key now
--     add_event(event, told): the Event as it is then; of what repeats, the first. nil where one can only read
--     subscribe_to_changes(follower): what was added, changed or removed from now on, wherever that was done. An event that repeats is told once, as its first time
--     remove_with_all_events(told): for good
--   When.discriminator:
--     "days": whole days, wherever one is. last_day: with it: the same as the first for a single one
--     "times": from one time to another. zone_name: of the IANA database: by whose clocks it was planned, which matters for what repeats. nil: nobody said
--     "wall clock": when the clocks show that, wherever one is. A Clock is times.days'
--   Event: as it was when it was told
--     key: the same after a change, but of one time of what repeats only as long as it's a time at which it would
--     is_canceled: it's still there, but won't happen. is_busy: whether whoever has it can't do anything else then
--     guests: who is invited. organizer: who does so, or nil if nobody is
--     reminders: how long before its beginning. One at a fixed time isn't told
--     link: an address with more about it, or ""
--     change(changes, told): of what repeats, only this one time. remove(told): likewise. Fails if somebody else has changed it since
--     series: of what repeats, or nil
--     answer(answer, told): whether one comes. Only there if whoever has the calendar is invited. This only writes it down, and some servers
--       tell the others then; calendars.invitations tells them by mail

--     icalendar: with all its times, as the text of a file that others can read (RFC 5545). nil if it isn't kept as one
--   Series: all times of what repeats

--     change_all(changes, told): `when` is for the first time, and moves all others as much. The times that were changed on their own keep what was different
--     change_from_here(changes, told), remove_from_here(told): this one time and all after it. The first tells the Event of this time, in a series of its own
--     repeat_differently(repeats, told): the first time stays
--     answer_all(answer, told): as an Event's, for all times but those that were changed on their own
--     repeats: nil in it stands for what can't be said (lua/times/recurrence.lua): then only the times themselves are known
--     extra_clocks, left_out_clocks: when it begins besides, and when it doesn't although it would
--   EventChanges: nil: stays as it is. A text is taken away with ""
--   A calendar that can't keep something of a NewEvent fails, and adds nothing.
--
--   calendar.source(calendar) -> a search.index_source Source of all events, for search.indexed_source, or nil if it can only be asked for a period
--   calendar.properties_of(event, unix_of), calendar.findable(calendar, period, unix_of) -> for finding what is in a period: "starts_at" and "ends_at" are times. "title",
--     "place", "note", "link". "person": whoever is invited or invites, by name and address. "tag": the labels. "is_busy", "is_canceled"
--   calendar.free_times(calendars, period, at_least_seconds, unix_of, told): when nothing is in any of them that makes busy, for at least so long. unix_of(clock): for
--     what is by the clocks of wherever one is
local days = require("times.days")
local repeats = require("times.recurrence")
local finding = require("search.searchable")
local property = require("search.property")
local results = require("results")
local sources = require("search.index_source")

local M = {}

--: local Running = results.Operation
--: local Nothing = results.NoValue
--: local Day = days.Day
--: OnDays = { discriminator = "days", first_day = Day, last_day = Day }
--: AtTimes = { discriminator = "times", from_unix_seconds = Number, to_unix_seconds = Number, zone_name = Optional(String) }
--: ByTheWall = { discriminator = "wall clock", from_clock = Number, to_clock = Number }
--: When = OneOf(OnDays, AtTimes, ByTheWall)
--: Answer = OneOf("comes", "doesn't come", "may come", "hasn't answered")
--: Guest = { name = String, address = String, answer = Answer, is_needed = Boolean, is_me = Boolean }
--: Invited = { name = String, address = String, is_needed = Boolean }
--: Reminder = { seconds_before = Number }
--: local Repeats = repeats.RecurrenceRule
--: EventChanges = { title = Optional(results.Content(String)), when = Optional(When), place = Optional(results.Content(String)), notes = Optional(results.Content(String)), link = Optional(String), labels = Optional(List(String)), is_busy = Optional(Boolean), is_canceled = Optional(Boolean), guests = Optional(List(Invited)), reminders = Optional(List(Reminder)) }
local Series = {} --: is_interface(Series)
Series.repeats = {} --: is_interface_field(Series.repeats, Optional(Repeats))
Series.extra_clocks = {} --: is_interface_field(Series.extra_clocks, List(Number))
Series.left_out_clocks = {} --: is_interface_field(Series.left_out_clocks, List(Number))
function Series.change_all(event_changes, on_series_change_all_result)
	--: is(event_changes, EventChanges)
	--: is(on_series_change_all_result, results.ResultCallback(Event))
	--: returns(Running)
end
function Series.change_from_here(event_changes, on_series_change_from_here_result)
	--: is(event_changes, EventChanges)
	--: is(on_series_change_from_here_result, results.ResultCallback(Event))
	--: returns(Running)
end
function Series.repeat_differently(new_event_repetition, on_series_repeat_differently_result)
	--: is(new_event_repetition, Repeats)
	--: is(on_series_repeat_differently_result, results.ResultCallback(Event))
	--: returns(Running)
end
function Series.remove_all(on_series_remove_all_result)
	--: is(on_series_remove_all_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
function Series.remove_from_here(on_series_remove_from_here_result)
	--: is(on_series_remove_from_here_result, results.ResultCallback(Nothing))
	--: returns(Running)
end
Series.answer_all = {} --: is_interface_field(Series.answer_all, Optional(Function({ Answer, results.ResultCallback(Event) }, { Running })))
local Event = {} --: is_interface(Event)
Event.key = {} --: is_interface_field(Event.key, results.Key(String))
Event.icalendar = {} --: is_interface_field(Event.icalendar, Optional(results.Content(String)))
Event.title = {} --: is_interface_field(Event.title, results.Content(String))
Event.when = {} --: is_interface_field(Event.when, When)
Event.place = {} --: is_interface_field(Event.place, results.Content(String))
Event.notes = {} --: is_interface_field(Event.notes, results.Content(String))
Event.link = {} --: is_interface_field(Event.link, String)
Event.labels = {} --: is_interface_field(Event.labels, List(String))
Event.is_busy = {} --: is_interface_field(Event.is_busy, Boolean)
Event.is_canceled = {} --: is_interface_field(Event.is_canceled, Boolean)
Event.guests = {} --: is_interface_field(Event.guests, List(Guest))
Event.organizer = {} --: is_interface_field(Event.organizer, Optional(Guest))
Event.reminders = {} --: is_interface_field(Event.reminders, List(Reminder))
Event.series = {} --: is_interface_field(Event.series, Optional(Series))
Event.change = {} --: is_interface_field(Event.change, Optional(Function({ EventChanges, results.ResultCallback(Event) }, { Running })))
Event.remove = {} --: is_interface_field(Event.remove, Optional(Function({ results.ResultCallback(Nothing) }, { Running })))
Event.answer = {} --: is_interface_field(Event.answer, Optional(Function({ Answer, results.ResultCallback(Event) }, { Running })))
--: NewEvent = { title = results.Content(String), when = When, place = results.Content(String), notes = results.Content(String), link = String, labels = List(String), is_busy = Boolean, guests = List(Invited), reminders = List(Reminder), repeats = Optional(Repeats) }
--: Period = { from_unix_seconds = Number, before_unix_seconds = Number }
--: EventAdded = { discriminator = "added", event = Event }
--: EventChanged = { discriminator = "changed", event = Event }
--: EventRemoved = { discriminator = "removed", event = Event }
--: EventHappening = OneOf(EventAdded, EventChanged, EventRemoved)
local Calendar = {} --: is_interface(Calendar)
Calendar.name = {} --: is_interface_field(Calendar.name, String)
function Calendar.list_events(listed_time_period, on_calendar_list_events_result)
	--: is(listed_time_period, Period)
	--: is(on_calendar_list_events_result, results.ResultCallback(results.WithDataLosses(List(Event))))
	--: returns(Running)
end
function Calendar.find_one(calendar_event_key, on_calendar_find_one_result)
	--: is(calendar_event_key, results.Key(String))
	--: is(on_calendar_find_one_result, results.ResultCallback(Optional(Event)))
	--: returns(Running)
end
Calendar.add_event = {} --: is_interface_field(Calendar.add_event, Optional(Function({ NewEvent, results.ResultCallback(Event) }, { Running })))
Calendar.subscribe_to_changes = {} --: is_interface_field(Calendar.subscribe_to_changes, Optional(Function({ results.EventListener(EventHappening) }, { Running })))
Calendar.remove_with_all_events = {} --: is_interface_field(Calendar.remove_with_all_events, Optional(Function({ results.ResultCallback(Nothing) }, { Running })))
local CalendarAccount = {} --: is_interface(CalendarAccount)
function CalendarAccount.list_calendars(on_calendar_account_list_calendars_result)
	--: is(on_calendar_account_list_calendars_result, results.ResultCallback(List(Calendar)))
	--: returns(Running)
end
CalendarAccount.add_calendar = {} --: is_interface_field(CalendarAccount.add_calendar, Optional(Function({ String, results.ResultCallback(Calendar) }, { Running })))
--: Free = { from_unix_seconds = Number, to_unix_seconds = Number }

-- What only has a title and a time.
function M.new(title, when)
	--: is(title, String)
	--: is(when, When)
	--: returns(NewEvent)
	return { title = title, when = when, place = "", notes = "", link = "", labels = {}, is_busy = true, guests = {}, reminders = {}, repeats = nil }
end

-- From when on and until when it is, for somebody whose clocks are ahead of UTC as offset_at says.
function M.times_of(when, unix_of)
	--: is(when, When)
	--: is(unix_of, Function({ Number }, { Number }))
	--: returns(Number, Number)
	if when.discriminator == "times" then return when.from_unix_seconds, when.to_unix_seconds end
	if when.discriminator == "wall clock" then return unix_of(when.from_clock), unix_of(when.to_clock) end
	return unix_of(days.day_number_from_day(when.first_day) * 86400), unix_of((days.day_number_from_day(when.last_day) + 1) * 86400)
end

function M.properties_of(event, unix_of)
	--: is(event, Event)
	--: is(unix_of, Function({ Number }, { Number }))
	--: returns(List(property.Property))
	local from, to = M.times_of(event.when, unix_of)
	local all = { property.create_title_property(event.title), { discriminator = "time", name = "starts_at", unix_seconds = from }, { discriminator = "time", name = "ends_at", unix_seconds = to }, { discriminator = "yes or no", name = "is_busy", is_true = event.is_busy },
		{ discriminator = "yes or no", name = "is_canceled", is_true = event.is_canceled } }
	--: is(all, List(property.Property))
	property.append_text_property_unless_empty(all, "place", event.place)
	property.append_text_property_unless_empty(all, "link", event.link)
	property.append_text_property_unless_empty(all, property.names.note, event.notes)
	for _, one in ipairs(event.labels) do property.append_text_property_unless_empty(all, property.names.tag, one) end
	local everybody, organizer = {}, event.organizer
	--: is(everybody, List(Guest))
	for i, one in ipairs(event.guests) do everybody[i] = one end
	if organizer then everybody[#everybody + 1] = organizer end
	for _, one in ipairs(everybody) do
		property.append_text_property_unless_empty(all, property.names.person, one.name)
		property.append_text_property_unless_empty(all, property.names.person, one.address)
	end
	return all
end

function M.findable(calendar, period, unix_of)
	--: is(calendar, Calendar)
	--: is(period, Period)
	--: is(unix_of, Function({ Number }, { Number }))
	--: returns(finding.SearchableSource(Event))
	return finding.create_searchable_from_list(function(told)
		--: is(told, results.ResultCallback(results.ListPage(Event)))
		return calendar.list_events(period, function(listed) if listed.discriminator == "done" then told(results.success_with_list_page(listed.value.value, nil, listed.value.data_losses)) else told(listed) end end)
	end, function(event)
		--: is(event, Event)
		return M.properties_of(event, unix_of)
	end)
end

-- For impls: a Source of all events, whenever they are. What repeats is there once, as its first time. A calendar without one can only be asked for a period.
M.sources = weak_map() --: is(M.sources, Map(Calendar, sources.IndexSource(Event)))

function M.source(calendar)
	--: is(calendar, Calendar)
	--: returns(Optional(sources.IndexSource(Event)))
	return M.sources[calendar]
end

-- unix_of: for whole days, and for what is by the clock on the wall.
function M.free_times(calendars, period, at_least_seconds, unix_of, told)
	--: is(calendars, List(Calendar))
	--: is(period, Period)
	--: is(at_least_seconds, Number)
	--: is(unix_of, Function({ Number }, { Number }))
	--: is(told, results.ResultCallback(List(Free)))
	--: returns(Running)
	local steps, busy, i = results.create_operation_sequence(), {}, 0
	--: is(busy, List(Free))
	local function finish()
		table.sort(busy, function(a, b) return a.from_unix_seconds < b.from_unix_seconds end)
		local free, at = {}, period.from_unix_seconds
		--: is(free, List(Free))
		local function add(to)
			--: is(to, Number)
			--: returns()
			if to - at >= at_least_seconds and to > at then free[#free + 1] = { from_unix_seconds = at, to_unix_seconds = to } end
		end
		for _, one in ipairs(busy) do
			add(math.min(one.from_unix_seconds, period.before_unix_seconds))
			at = math.max(at, one.to_unix_seconds)
		end
		add(period.before_unix_seconds)
		told(results.success(free))
	end
	local function go_on()
		--: returns()
		i = i + 1
		local calendar = calendars[i]
		if not calendar then return finish() end
		steps.set_current_operation(calendar.list_events(period, function(result)
			if result.discriminator ~= "done" then return told(result) end
			for _, event in ipairs(result.value.value) do
				if event.is_busy and not event.is_canceled then
					local from, to = M.times_of(event.when, unix_of)
					busy[#busy + 1] = { from_unix_seconds = from, to_unix_seconds = to }
				end
			end
			go_on()
		end))
	end
	if #calendars == 0 then error("no calendars", 0) end
	go_on()
	return steps.operation
end

M.Series, M.Event, M.Calendar, M.CalendarAccount = Series, Event, Calendar, CalendarAccount
M.calendar_interface_function_effects = {
	[Series.remove_all] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[Series.remove_from_here] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[Series.answer_all] = { is_safe_to_repeat = true },
	[Event.change] = { is_safe_to_repeat = true },
	[Event.remove] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[Event.answer] = { is_safe_to_repeat = true },
	[Calendar.list_events] = { changes_nothing_observable = true },
	[Calendar.find_one] = { changes_nothing_observable = true },
	[Calendar.subscribe_to_changes] = { changes_nothing_observable = true },
	[Calendar.remove_with_all_events] = { is_safe_to_repeat = true, destroys_irrecoverably = true },
	[CalendarAccount.list_calendars] = { changes_nothing_observable = true },
}
--: is(M.calendar_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
