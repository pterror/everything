-- Converts between points in time (Unix seconds) and local times in a time zone (clock values, see times.days).
local binary_search = require("binary_search")
local days = require("times.days")

local M = {}

-- name: The name in the IANA database, such as "Europe/Berlin", or one chosen by whoever created the zone.
-- get_offset_seconds(unix_seconds): Returns how far local time is ahead of UTC at this time.
-- posix_tz_string: The rule for future changes as a POSIX TZ string, such as "CET-1CEST,M3.5.0,M10.5.0/3"; nil if unknown.
--: TimeZone = { name = String, get_offset_seconds = Function({ Number }, { Number }), posix_tz_string = Optional(String) }
-- The nth weekday of a month. nth: From 1; -1 is the last. weekday: 1 for Monday to 7 for Sunday. clock_seconds: Seconds since midnight, in
-- the local time before the change.
--: TransitionRule = { month = Number, nth = Number, weekday = Number, clock_seconds = Number }
-- start_rule: When it starts each year; nil if the zone has no daylight saving time.
--: Observance = { offset_seconds = Number, start_rule = Optional(TransitionRule) }
--: PosixTimeZoneRule = { standard_time = Observance, daylight_time = Optional(Observance) }

M.utc = { name = "UTC", get_offset_seconds = function() return 0 end, posix_tz_string = "UTC0" } --: is(M.utc, TimeZone)

-- Returns a zone with the offsets of find_offset_seconds(unix_seconds). Where that returns nil, before the first change,
-- initial_offset_seconds applies.
function M.create_changing_zone(name, initial_offset_seconds, find_offset_seconds)
	--: is(name, String)
	--: is(initial_offset_seconds, Number)
	--: is(find_offset_seconds, Function({ Number }, { Optional(Number) }))
	--: returns(TimeZone)
	return { name = name, get_offset_seconds = function(unix_seconds) return find_offset_seconds(unix_seconds) or initial_offset_seconds end, posix_tz_string = nil }
end

function M.clock_from_unix_seconds(zone, unix_seconds)
	--: is(zone, TimeZone)
	--: is(unix_seconds, Number)
	--: returns(Number)
	return unix_seconds + zone.get_offset_seconds(unix_seconds)
end

-- If the local time occurs twice, returns the first time. If it's skipped, uses the offset before the change (RFC 5545, section 3.3.5).
function M.unix_seconds_from_clock(zone, clock)
	--: is(zone, TimeZone)
	--: is(clock, Number)
	--: returns(Number)
	local offset_before, offset_after = zone.get_offset_seconds(clock - 86400), zone.get_offset_seconds(clock + 86400)
	if zone.get_offset_seconds(clock - offset_before) == offset_before then return clock - offset_before end
	if zone.get_offset_seconds(clock - offset_after) == offset_after then return clock - offset_after end
	return clock - offset_before
end

-- Parses hours, and optionally minutes and seconds, such as "-1" or "3:30".
local function parse_duration(text)
	--: is(text, String)
	--: returns(Optional(Number))
	local sign, hours, minutes, seconds = text:match("^([+-]?)(%d+):?(%d*):?(%d*)$")
	if not hours then return nil end
	local total_seconds = (tonumber(hours) or 0) * 3600 + (tonumber(minutes or "") or 0) * 60 + (tonumber(seconds or "") or 0)
	return sign == "-" and -total_seconds or total_seconds
end

local function parse_transition_rule(text)
	--: is(text, String)
	--: returns(Optional(TransitionRule))
	local month, nth, weekday, time_text = text:match("^M(%d+)%.(%d)%.(%d)(.*)$")
	if not month or not nth or not weekday or not time_text then return nil end
	local clock_seconds = 7200
	if time_text ~= "" then clock_seconds = parse_duration(time_text:sub(2)) or 7200 end
	local week_number, weekday_number = tonumber(nth) or 1, tonumber(weekday) or 0
	return { month = tonumber(month) or 1, nth = week_number == 5 and -1 or week_number, weekday = weekday_number == 0 and 7 or weekday_number, clock_seconds = clock_seconds }
end

-- Returns nil if the text isn't a POSIX TZ string, or if it has a rule in a form other than "Mm.n.d".
function M.parse_posix_tz(text)
	--: is(text, String)
	--: returns(Optional(PosixTimeZoneRule))
	local remaining_text = text:match("^<[^>]+>(.*)$") or text:match("^%a+(.*)$")
	local standard_text, daylight_part = (remaining_text or ""):match("^([+-]?[%d:]+)(.*)$")
	local offset_seconds = parse_duration(standard_text or "")
	if not offset_seconds or not daylight_part then return nil end
	if daylight_part == "" then return { standard_time = { offset_seconds = -offset_seconds, start_rule = nil }, daylight_time = nil } end
	local daylight_text = daylight_part:match("^<[^>]+>(.*)$") or daylight_part:match("^%a+(.*)$")
	local daylight_offset_text, start_text, end_text = (daylight_text or ""):match("^([^,]*),([^,]+),([^,]+)$")
	local start_rule, end_rule = parse_transition_rule(start_text or ""), parse_transition_rule(end_text or "")
	if not daylight_offset_text or not start_rule or not end_rule then return nil end
	local daylight_offset_seconds = daylight_offset_text ~= "" and parse_duration(daylight_offset_text) or offset_seconds - 3600
	return { standard_time = { offset_seconds = -offset_seconds, start_rule = end_rule }, daylight_time = { offset_seconds = -(daylight_offset_seconds or 0), start_rule = start_rule } }
end

-- Returns when the change happens in this year, in the local time before it.
local function get_transition_clock(transition_rule, year)
	--: is(transition_rule, TransitionRule)
	--: is(year, Number)
	--: returns(Number)
	local month_length = days.get_days_in_month(year, transition_rule.month)
	local first_day_number = days.day_number_from_day({ year = year, month = transition_rule.month, day = 1 })
	local day = 1 + (transition_rule.weekday - days.weekday_from_day_number(first_day_number)) % 7
	if transition_rule.nth == -1 then day = day + 28 <= month_length and day + 28 or day + 21 else day = day + 7 * (transition_rule.nth - 1) end
	return (first_day_number + day - 1) * 86400 + transition_rule.clock_seconds
end

local function create_offset_function(rule)
	--: is(rule, PosixTimeZoneRule)
	--: returns(Function({ Number }, { Number }))
	local daylight_time, standard_time = rule.daylight_time, rule.standard_time
	local start_rule, end_rule = daylight_time and daylight_time.start_rule, standard_time.start_rule
	if not daylight_time or not start_rule or not end_rule then return function() return standard_time.offset_seconds end end
	return function(unix_seconds)
		--: is(unix_seconds, Number)
		local year = days.date_and_time_from_clock(unix_seconds + standard_time.offset_seconds).year
		local start_unix_seconds, end_unix_seconds = get_transition_clock(start_rule, year) - standard_time.offset_seconds, get_transition_clock(end_rule, year) - daylight_time.offset_seconds
		local is_daylight_time
		if start_unix_seconds < end_unix_seconds then is_daylight_time = unix_seconds >= start_unix_seconds and unix_seconds < end_unix_seconds else is_daylight_time = unix_seconds >= start_unix_seconds or unix_seconds < end_unix_seconds end
		return is_daylight_time and daylight_time.offset_seconds or standard_time.offset_seconds
	end
end

local function read_signed_integer(bytes, position, byte_count)
	--: is(bytes, String)
	--: is(position, Number)
	--: is(byte_count, Number)
	--: returns(Number)
	local value = bytes:byte(position) or 0
	if value >= 128 then value = value - 256 end
	for i = position + 1, position + byte_count - 1 do value = value * 256 + (bytes:byte(i) or 0) end
	return value
end

-- Returns the zone of a compiled file of the IANA database (TZif, RFC 9636), or nil and the error.
function M.parse_tzif(name, bytes)
	--: is(name, String)
	--: is(bytes, String)
	--: returns(Optional(TimeZone), Optional(String))
	-- Version 1 data has 32-bit times. Files of later versions repeat it with 64-bit times after it.
	local function read_header_counts(header_position)
		--: is(header_position, Number)
		--: returns(Number, Number, Number, Number, Number, Number)
		local header_counts = {}
		--: is(header_counts, List(Number))
		for i = 1, 6 do header_counts[i] = read_signed_integer(bytes, header_position + 16 + i * 4, 4) end
		return header_counts[1] or 0, header_counts[2] or 0, header_counts[3] or 0, header_counts[4] or 0, header_counts[5] or 0, header_counts[6] or 0
	end
	if bytes:sub(1, 4) ~= "TZif" then return nil, "not a TZif file" end
	local header_position, time_size = 1, 4
	local utc_indicator_count, standard_indicator_count, leap_second_count, transition_count, type_count, abbreviation_byte_count = read_header_counts(header_position)
	if (bytes:byte(5) or 0) >= 0x32 then
		header_position, time_size = header_position + 44 + transition_count * 5 + type_count * 6 + abbreviation_byte_count + leap_second_count * 8 + standard_indicator_count + utc_indicator_count, 8
		utc_indicator_count, standard_indicator_count, leap_second_count, transition_count, type_count, abbreviation_byte_count = read_header_counts(header_position)
	end
	if #bytes < header_position + 43 + transition_count * (time_size + 1) + type_count * 6 or type_count == 0 then return nil, "the file is incomplete" end
	local transition_unix_seconds, offsets = {}, {}
	--: is(transition_unix_seconds, List(Number)); is(offsets, List(Number))
	local transitions_position = header_position + 44
	local types_position = transitions_position + transition_count * (time_size + 1)
	for i = 1, transition_count do
		transition_unix_seconds[i] = read_signed_integer(bytes, transitions_position + (i - 1) * time_size, time_size)
		offsets[i] = read_signed_integer(bytes, types_position + (bytes:byte(transitions_position + transition_count * time_size + i - 1) or 0) * 6, 4)
	end
	local initial_offset_seconds = read_signed_integer(bytes, types_position, 4)
	local footer = time_size == 8 and bytes:sub(types_position + type_count * 6 + abbreviation_byte_count + leap_second_count * 12 + standard_indicator_count + utc_indicator_count):match("^\n([^\n]*)\n") or nil
	local rule = footer and M.parse_posix_tz(footer)
	local get_later_offset_seconds = rule and create_offset_function(rule)
	local last_transition_unix_seconds = transition_unix_seconds[#transition_unix_seconds]
	return { name = name, posix_tz_string = footer, get_offset_seconds = function(unix_seconds)
		if get_later_offset_seconds and (not last_transition_unix_seconds or unix_seconds >= last_transition_unix_seconds) then return get_later_offset_seconds(unix_seconds) end
		return offsets[binary_search.find_index_of_last_number_not_greater_than(transition_unix_seconds, unix_seconds)] or initial_offset_seconds
	end }
end

-- Returns a function that finds a zone by its name in the IANA database, or returns nil. It caches the zones.
-- read_zone_file(name): Returns the content of the zone's TZif file, or nil.
function M.create_zone_finder(read_zone_file)
	--: is(read_zone_file, Function({ String }, { Optional(String) }))
	--: returns(Function({ String }, { Optional(TimeZone) }))
	local zone_cache = {}
	--: is(zone_cache, Map(String, TimeZone))
	return function(name)
		--: is(name, String)
		if name == "UTC" or name == "Etc/UTC" then return M.utc end
		local cached_zone = zone_cache[name]
		if cached_zone then return cached_zone end
		-- The name can come from an untrusted calendar, and read_zone_file may use it as a path.
		if not name:find("^%a[%w+_/-]*$") or name:find("//", 1, true) then return nil end
		local bytes = read_zone_file(name)
		local zone = bytes and M.parse_tzif(name, bytes) or nil
		zone_cache[name] = zone
		return zone
	end
end

return M
