-- What calendars, tasks and people have in common in how it's written (net.content_lines): properties with their parameters, and times.
--
--   A Component is what content_lines reads one as. Nothing here changes one but put, put_all and copy's result.
--   fields.first(component, name), fields.all(component, name) -> Property: { value, parameters }, one or all of them
--   fields.text(component, name) -> its text, or "". fields.texts(component, name) -> all, also those that share a line
--   fields.parameter(property, name) -> its text, or ""
--   fields.property(value, parameters), fields.put(component, name, property or nil), fields.put_all(component, name, properties)
--   fields.inner(component, name) -> the components of this name in it. fields.copy(component)
--
--   Moment: what a time in a calendar is: clock (times.days), is_day, and the Zone: nil: by the clock on the wall
--   fields.moments(zones_of, calendar) -> read(property) -> all Moments in it, or {} if it has none that can be read. calendar: for zones that it brings along
--   fields.moment(moment) -> the Property
--   fields.unix_seconds(moment, here): here: the Zone where one is, for days and for the clock on the wall
--   fields.seconds(text) -> of a duration such as "-PT15M", or nil. fields.duration(seconds) -> the text
--   fields.zone(zone) -> the component VTIMEZONE of a Zone, or nil if nobody knows its rule
local content_lines = require("net.content_lines")
local days = require("times.days")
local json = require("web.json")
local repeats = require("times.recurrence")
local rules = require("times.recurrence_rule_format")
local schema = require("net.json_schema")
local zones = require("times.time_zones")

local M = {}

--: local Json = json.Json
--: local Component = schema.Fields
--: Property = { value = Json, parameters = schema.Fields }
--: DateOrDateTime = { clock = Number, is_day = Boolean, zone = Optional(zones.TimeZone) }
--: ZonesOf = Function({ String }, { Optional(zones.TimeZone) })

local NONE = {}
--: is(NONE, schema.Fields)

local function object(fields)
	--: is(fields, schema.Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end

function M.list_properties(component, name)
	--: is(component, Component)
	--: is(name, String)
	--: returns(List(Property))
	local all, own = {}, component[name]
	--: is(all, List(Property))
	for _, one in ipairs(schema.items_from_json(own) or (own ~= nil and { own } or {})) do
		local given = schema.fields_from_json(one)
		local value = given and given.value
		if given and value ~= nil then all[#all + 1] = { value = value, parameters = schema.fields_from_json(given.parameters) or NONE } end
	end
	return all
end
function M.find_property(component, name)
	--: is(component, Component); is(name, String)
	--: returns(Optional(Property))
	return M.list_properties(component, name)[1]
end

local function plain(value)
	--: is(value, Json)
	--: returns(String)
	if type(value) == "string" then return value end
	if type(value) == "number" then return json.serialize_number(value) end
	local items, parts = schema.items_from_json(value), {}
	--: is(parts, List(String))
	for _, one in ipairs(items or {}) do parts[#parts + 1] = plain(one) end
	return table.concat(parts, ",")
end
M.plain = plain

function M.text(component, name)
	--: is(component, Component)
	--: is(name, String)
	--: returns(String)
	local own = M.find_property(component, name)
	return own and plain(own.value) or ""
end
function M.texts(component, name)
	--: is(component, Component)
	--: is(name, String)
	--: returns(List(String))
	local all = {}
	--: is(all, List(String))
	for _, one in ipairs(M.list_properties(component, name)) do
		for _, each in ipairs(schema.items_from_json(one.value) or { one.value }) do
			local text = plain(each)
			if text ~= "" then all[#all + 1] = text end
		end
	end
	return all
end
function M.parameter(property, name)
	--: is(property, Property)
	--: is(name, String)
	--: returns(String)
	local own = property.parameters[name]
	return own ~= nil and plain(own) or ""
end
function M.list(texts)
	--: is(texts, List(String))
	--: returns(Json)
	local items = {}
	--: is(items, List(Json))
	for i, one in ipairs(texts) do items[i] = one end
	return { discriminator = "list", items = items }
end

function M.property(value, parameters)
	--: is(value, Json)
	--: is(parameters, Optional(Map(String, String)))
	--: returns(Property)
	local own = {}
	--: is(own, schema.Fields)
	for name, text in pairs(parameters or {}) do if text ~= "" then own[name] = text end end
	return { value = value, parameters = own }
end
function M.put_all(component, name, properties)
	--: is(component, Component)
	--: is(name, String)
	--: is(properties, List(Property))
	--: returns()
	local items = {}
	--: is(items, List(Json))
	for i, one in ipairs(properties) do
		local own = { value = one.value } --: is(own, schema.Fields)
		if next(one.parameters) then own.parameters = object(one.parameters) end
		items[i] = object(own)
	end
	if #items == 0 then component[name] = nil else component[name] = { discriminator = "list", items = items } end
end
function M.set_property(component, name, property)
	--: is(component, Component)
	--: is(name, String)
	--: is(property, Optional(Property))
	--: returns()
	M.put_all(component, name, property and { property } or {})
end
-- With the parameters that it had, such as its language.
function M.put_text(component, name, text)
	--: is(component, Component)
	--: is(name, String)
	--: is(text, String)
	--: returns()
	local before = M.find_property(component, name)
	M.set_property(component, name, text ~= "" and { value = text, parameters = before and before.parameters or NONE } or nil)
end

function M.list_components(component, name)
	--: is(component, Component)
	--: is(name, String)
	--: returns(List(Component))
	local all = {}
	--: is(all, List(Component))
	for _, one in ipairs(schema.items_from_json(component[name]) or {}) do
		local own = schema.fields_from_json(one)
		if own then all[#all + 1] = own end
	end
	return all
end
function M.put_inner(component, name, inner)
	--: is(component, Component)
	--: is(name, String)
	--: is(inner, List(Component))
	--: returns()
	local items = {}
	--: is(items, List(Json))
	for i, one in ipairs(inner) do items[i] = object(one) end
	if #items == 0 then component[name] = nil else component[name] = { discriminator = "list", items = items } end
end

local function copied(value)
	--: is(value, Json)
	--: returns(Json)
	local fields, items = schema.fields_from_json(value), schema.items_from_json(value)
	if fields then return object(M.copy(fields)) end
	if not items then return value end
	local own = {}
	--: is(own, List(Json))
	for i, one in ipairs(items) do own[i] = copied(one) end
	return { discriminator = "list", items = own }
end
-- format: net.content_lines', for all of the following.
-- The component that a calendar or card text begins with, or nil if the text has none.
function M.parse_calendar_or_card_text(format, text)
	--: is(format, content_lines.ContentLineFormat); is(text, String)
	--: returns(Optional(Component))
	return schema.fields_from_json(content_lines.parse_components(format, text)[1])
end

-- component_type: "VCALENDAR" or "VCARD".
function M.serialize_calendar_or_card_component(format, component, component_type)
	--: is(format, content_lines.ContentLineFormat); is(component, Component); is(component_type, String)
	--: returns(String)
	return content_lines.format_component(format, { discriminator = "object", fields = component }, component_type)
end

-- A property whose value is a list of texts, such as CATEGORIES. Without texts the component has no such property.
function M.set_or_remove_text_list_property(component, property_name, texts)
	--: is(component, Component); is(property_name, String); is(texts, List(String))
	--: returns()
	M.set_property(component, property_name, #texts > 0 and M.property(M.list(texts), nil) or nil)
end

function M.copy(component)
	--: is(component, Component)
	--: returns(Component)
	local own = {}
	--: is(own, Component)
	for name, value in pairs(component) do own[name] = copied(value) end
	return own
end

-- "20260102T100000", "20260102", and of vCards also "2026-01-02". The clock, whether it's only a day, and whether it's UTC.
local function clock_of(text)
	--: is(text, String)
	--: returns(Optional(Number), Boolean, Boolean)
	local year, month, day, rest = text:match("^(%d%d%d%d)%-?(%d%d)%-?(%d%d)(.*)$")
	if not year or not month or not day or not rest then return nil, false, false end
	local own = { year = tonumber(year) or 0, month = tonumber(month) or 0, day = tonumber(day) or 0 } --: is(own, days.Day)
	if not days.is_valid_day(own) then return nil, false, false end
	if rest == "" then return days.clock_from_date_and_time(own, 0, 0, 0), true, false end
	local hour, minute, second, zone = rest:match("^T(%d%d):?(%d%d):?(%d%d)(Z?)$")
	if not hour or not minute or not second then return nil, false, false end
	return days.clock_from_date_and_time(own, tonumber(hour) or 0, tonumber(minute) or 0, math.min(tonumber(second) or 0, 59)), false, zone == "Z"
end
M.clock_of = clock_of

function M.date_time_text_from_clock(clock, is_day)
	--: is(clock, Number)
	--: is(is_day, Boolean)
	--: returns(String)
	local day, hour, minute, second = days.date_and_time_from_clock(clock)
	local text = ("%04d%02d%02d"):format(day.year, day.month, day.day)
	return is_day and text or text .. ("T%02d%02d%02d"):format(hour, minute, second)
end

function M.moment(moment)
	--: is(moment, DateOrDateTime)
	--: returns(Property)
	local text, zone = M.date_time_text_from_clock(moment.clock, moment.is_day), moment.zone
	if moment.is_day then return M.property(text, { VALUE = "DATE" }) end
	if not zone then return M.property(text, nil) end
	if zone.name == "UTC" then return M.property(text .. "Z", nil) end
	return M.property(text, { TZID = zone.name })
end

function M.unix_seconds(moment, here)
	--: is(moment, DateOrDateTime)
	--: is(here, zones.TimeZone)
	--: returns(Number)
	return zones.unix_seconds_from_clock(moment.zone or here, moment.clock)
end

local function offset_of(text)
	--: is(text, String)
	--: returns(Optional(Number))
	local sign, hours, minutes, seconds = text:match("^([+-])(%d%d)(%d%d)(%d*)$")
	if not hours or not minutes then return nil end
	return ((tonumber(hours) or 0) * 3600 + (tonumber(minutes) or 0) * 60 + (tonumber(seconds or "") or 0)) * (sign == "-" and -1 or 1)
end

-- The words of an RRULE.
function M.rule_parts_from_property(property)
	--: is(property, Property)
	--: returns(rules.RecurrenceRuleParts)
	local words = {}
	--: is(words, rules.RecurrenceRuleParts)
	for name, value in pairs(schema.fields_from_json(property.value) or NONE) do words[name] = plain(value) end
	return words
end

-- A zone that a calendar describes itself, as Outlook's are called "W. Europe Standard Time" (RFC 5545, section 3.6.5).
--: Onset = { at = Number, offset = Number }
local function described(name, component)
	--: is(name, String)
	--: is(component, Component)
	--: returns(Optional(zones.TimeZone))
	local parts, first_offset = {}, nil
	--: is(parts, List(Component)); is(first_offset, Optional(Number))
	for _, kind in ipairs({ "STANDARD", "DAYLIGHT" }) do for _, one in ipairs(M.list_components(component, kind)) do parts[#parts + 1] = one end end
	local onsets, until_, earliest = {}, nil, nil
	--: is(onsets, List(Onset)); is(until_, Optional(Number)); is(earliest, Optional(Number))
	for _, one in ipairs(parts) do
		local start, from = clock_of(M.text(one, "DTSTART")), offset_of(M.text(one, "TZOFFSETFROM"))
		if start and from and (not earliest or start < earliest) then earliest, first_offset = start, from end
	end
	if not first_offset then return nil end
	local function fill(last)
		--: is(last, Number)
		--: returns()
		onsets, until_ = {}, last
		for _, one in ipairs(parts) do
			local start, from, to = clock_of(M.text(one, "DTSTART")), offset_of(M.text(one, "TZOFFSETFROM")), offset_of(M.text(one, "TZOFFSETTO"))
			if start and from and to then
				local rule = M.find_property(one, "RRULE")
				local own = rule and rules.rule_from_parts(M.rule_parts_from_property(rule), function(text)
					local clock, _, is_utc = clock_of(text)
					return clock and is_utc and clock + from or clock
				end)
				local clocks = own and repeats.list_occurrence_clocks(own, start, start, last) or { start }
				for _, extra in ipairs(M.texts(one, "RDATE")) do
					local clock = clock_of(extra)
					if clock then clocks[#clocks + 1] = clock end
				end
				for _, clock in ipairs(clocks) do
					local onset = { at = clock - from, offset = to } --: is(onset, Onset)
					onsets[#onsets + 1] = onset
				end
			end
		end
		table.sort(onsets, function(a, b)
			--: is(a, Onset); is(b, Onset)
			return a.at < b.at
		end)
	end
	return zones.create_changing_zone(name, first_offset, function(at)
		--: is(at, Number)
		if not until_ or at + 86400 >= until_ then fill(at + 5 * 366 * 86400) end
		local found = nil
		--: is(found, Optional(Number))
		for _, one in ipairs(onsets) do if one.at <= at then found = one.offset else break end end
		return found
	end)
end

function M.moments(zones_of, calendar)
	--: is(zones_of, ZonesOf)
	--: is(calendar, Component)
	--: returns(Function({ Property }, { List(DateOrDateTime) }))
	local known = {}
	--: is(known, Map(String, zones.TimeZone))
	local function zone(name)
		--: is(name, String)
		--: returns(Optional(zones.TimeZone))
		local own = known[name]
		-- Some put something before it: "/freeassociation.sourceforge.net/Europe/Berlin".
		own = own or zones_of(name) or zones_of(name:match("^/.*/([^/]+/[^/]+)$") or "")
		if not own then
			for _, one in ipairs(M.list_components(calendar, "VTIMEZONE")) do if M.text(one, "TZID") == name then own = own or described(name, one) end end
		end
		if own then known[name] = own end
		return own
	end
	return function(property)
		--: is(property, Property)
		local all, id = {}, M.parameter(property, "TZID")
		--: is(all, List(DateOrDateTime))
		for _, one in ipairs(schema.items_from_json(property.value) or { property.value }) do
			-- A period, as an RDATE can be: only when it begins.
			local clock, is_day, is_utc = clock_of(plain(one):match("^[^/]*") or "")
			if clock then all[#all + 1] = { clock = clock, is_day = is_day, zone = is_utc and zones.utc or not is_day and id ~= "" and zone(id) or nil } end
		end
		return all
	end
end

function M.seconds(text)
	--: is(text, String)
	--: returns(Optional(Number))
	local sign, rest = text:match("^([+-]?)P(.*)$")
	if not rest then return nil end
	local all = 0
	for count, unit in rest:gmatch("(%d+)([WDHMS])") do
		--: is(unit, String)
		all = all + (tonumber(count) or 0) * (unit == "W" and 604800 or unit == "D" and 86400 or unit == "H" and 3600 or unit == "M" and 60 or 1)
	end
	return sign == "-" and -all or all
end
function M.duration(seconds)
	--: is(seconds, Number)
	--: returns(String)
	local size = math.floor(math.abs(seconds) + 0.5)
	local day, hour, minute, second = math.floor(size / 86400), math.floor(size / 3600) % 24, math.floor(size / 60) % 60, size % 60
	local time = (hour > 0 and hour .. "H" or "") .. (minute > 0 and minute .. "M" or "") .. (second > 0 and second .. "S" or "")
	if day == 0 and time == "" then return "PT0S" end
	return (seconds < 0 and "-" or "") .. "P" .. (day > 0 and day .. "D" or "") .. (time ~= "" and "T" .. time or "")
end

local WEEKDAYS = { "MO", "TU", "WE", "TH", "FR", "SA", "SU" }
local function offset_text(seconds)
	--: is(seconds, Number)
	--: returns(String)
	local size = math.abs(seconds)
	return ("%s%02d%02d"):format(seconds < 0 and "-" or "+", math.floor(size / 3600), math.floor(size / 60) % 60)
end
function M.zone(zone)
	--: is(zone, zones.TimeZone)
	--: returns(Optional(Component))
	local rule = zone.posix_tz_string and zones.parse_posix_tz(zone.posix_tz_string)
	if not rule then return nil end
	local own = {}
	--: is(own, Component)
	M.set_property(own, "TZID", M.property(zone.name, nil))
	local function half(to, from)
		--: is(to, zones.Observance)
		--: is(from, zones.Observance)
		--: returns(Component)
		local part, begins = {}, to.start_rule
		--: is(part, Component)
		M.set_property(part, "TZOFFSETFROM", M.property(offset_text(from.offset_seconds), nil))
		M.set_property(part, "TZOFFSETTO", M.property(offset_text(to.offset_seconds), nil))
		if not begins then
			M.set_property(part, "DTSTART", M.property("19700101T000000", nil))
			return part
		end
		local clock = begins.clock_seconds
		-- A rule can say 24:00 or later, or a time on the day before: that is another day, which can't be written as an nth weekday any more.
		if clock < 0 or clock >= 86400 then clock = math.max(0, math.min(86399, clock)) end
		local weekday = { weekday = begins.weekday, nth = begins.nth } --: is(weekday, repeats.RecurrenceWeekday)
		local simple = repeats.create_rule("year", 1)
		simple.months, simple.weekdays = { begins.month }, { weekday }
		-- The first that fits, from 1970 on.
		local first = repeats.list_occurrence_clocks(simple, clock, 86400, 800 * 86400)[1] or clock
		M.set_property(part, "DTSTART", M.property(M.date_time_text_from_clock(first, false), nil))
		local words = { FREQ = "YEARLY", BYMONTH = ("%d"):format(begins.month), BYDAY = begins.nth .. (WEEKDAYS[begins.weekday] or "SU") }
		M.set_property(part, "RRULE", M.property_from_rule_parts(words))
		return part
	end
	local summer = rule.daylight_time
	if summer then M.put_inner(own, "DAYLIGHT", { half(summer, rule.standard_time) }) end
	M.put_inner(own, "STANDARD", { half(rule.standard_time, summer or rule.standard_time) })
	return own
end
function M.property_from_rule_parts(words)
	--: is(words, rules.RecurrenceRuleParts)
	--: returns(Property)
	local own = {}
	--: is(own, schema.Fields)
	for name, text in pairs(words) do own[name] = text end
	return { value = object(own), parameters = NONE }
end

return M
