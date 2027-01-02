-- The times in a crontab, as the cronie of today understands crontab(5); others understand less.
--
--   cron_times.read(line) -> a Times and what comes after them, or nil and why
--   cron_times.due(times, zone, from, to, most) -> when that is, in seconds since 1970, the earliest first; nil and why if nobody can say: cron picks some times by chance ("10~20"),
--     and "@reboot" is when the computer is started
--
-- When the clocks go forward, what would have been in the hour that never was is due just then, and when they go back, it's due once: for times that say the hour and the minute. Those with a "*" there
-- go by the clock as it is.
local days = require("times.days")
local http = require("net.http")
local local_times = require("schedules.local_times")

local M = {}

--: Fixed = { discriminator = "times", minutes = Set(Number), hours = Set(Number), days = Set(Number), months = Set(Number), weekdays = Set(Number), is_any_day = Boolean, is_any_weekday = Boolean, is_by_the_clock = Boolean }
--: Unsaid = { discriminator = "unsaid", why = String }
--: Times = OneOf(Fixed, Unsaid)

local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }
--: is(MONTHS, Map(String, Number))
local WEEKDAYS = { sun = 0, mon = 1, tue = 2, wed = 3, thu = 4, fri = 5, sat = 6 }
--: is(WEEKDAYS, Map(String, Number))
local SHORT = { ["@yearly"] = "0 0 1 1 *", ["@annually"] = "0 0 1 1 *", ["@monthly"] = "0 0 1 * *", ["@weekly"] = "0 0 * * 0", ["@daily"] = "0 0 * * *", ["@midnight"] = "0 0 * * *", ["@hourly"] = "0 * * * *" }
--: is(SHORT, Map(String, String))
local DAY = 86400
-- Some days are only there every 28 years, or 40 around 2100.
local LONGEST_DAYS = 366 * 41

-- The numbers of one of the five, whether it says "*", and whether chance has a part in it
local function read_field(text, low, high, names)
	--: is(text, String)
	--: is(low, Number)
	--: is(high, Number)
	--: is(names, Map(String, Number))
	--: returns(Optional(Set(Number)), Boolean, Boolean)
	local all, is_chance = {}, false
	--: is(all, Set(Number))
	local function number(word)
		--: is(word, String)
		--: returns(Optional(Number))
		local value = word:find("^%d+$") and tonumber(word) or names[word:lower()]
		return value and value >= low and value <= high and value or nil
	end
	for part in (text .. ","):gmatch("([^,]*),") do
		local range, step_text = part:match("^([^/]+)/(%d+)$")
		local span = range or part
		local step = tonumber(step_text or "1") or 0
		local first, last = span:match("^(%w+)%-(%w+)$")
		local from, to = number(first or span), number(last or span)
		if span == "*" then from, to = low, high
		elseif span:find("^%w*~%w*$") then from, to, is_chance = low, high, true
		-- Only a span has steps.
		elseif range and not first then return nil, false, false end
		if not from or not to or from > to or step < 1 then return nil, false, false end
		for value = from, to, step do all[value] = true end
	end
	return all, text:sub(1, 1) == "*", is_chance
end

function M.read(line)
	--: is(line, String)
	--: returns(Optional(Times), Optional(String))
	-- "-": it isn't logged.
	local text = line:gsub("^[ \t]*%-?", "")
	local short, after = text:match("^(@%a+)[ \t]+(.*)$")
	if short == "@reboot" then
		local times = { discriminator = "unsaid", why = "it runs when the computer is started" } --: is(times, Times)
		return times, after
	end
	local spelled = SHORT[short or ""]
	local minute, hour, day, month, weekday, rest = (spelled and after and spelled .. " " .. after or text):match("^(%S+)[ \t]+(%S+)[ \t]+(%S+)[ \t]+(%S+)[ \t]+(%S+)[ \t]+(.*)$")
	if not minute or not hour or not day or not month or not weekday then return nil, "there aren't five times" end
	local minutes, any_minute, chance_1 = read_field(minute, 0, 59, {})
	local hours, any_hour, chance_2 = read_field(hour, 0, 23, {})
	local days, any_day, chance_3 = read_field(day, 1, 31, {})
	local months, _, chance_4 = read_field(month, 1, 12, MONTHS)
	local weekdays, any_weekday, chance_5 = read_field(weekday, 0, 7, WEEKDAYS)
	if not minutes or not hours or not days or not months or not weekdays then return nil, "these are no times" end
	if chance_1 or chance_2 or chance_3 or chance_4 or chance_5 then
		local times = { discriminator = "unsaid", why = "cron picks its times by chance" } --: is(times, Times)
		return times, rest
	end
	-- Both are Sunday.
	if weekdays[7] then weekdays[0] = true end
	local times = { discriminator = "times", minutes = minutes, hours = hours, days = days, months = months, weekdays = weekdays, is_any_day = any_day, is_any_weekday = any_weekday, is_by_the_clock = any_minute or any_hour }
	--: is(times, Times)
	return times, rest
end

function M.list_due_times(times, zone, from, to, most)
	--: is(times, Times)
	--: is(zone, local_times.Zone)
	--: is(from, Number)
	--: is(to, Number)
	--: is(most, Number)
	--: returns(Optional(List(Number)), Optional(String))
	if times.discriminator == "unsaid" then return nil, times.why end
	local all, seen = {}, {}
	--: is(all, List(Number)); is(seen, Set(Number))
	local function add(at)
		--: is(at, Number)
		--: returns()
		if at < from or at > to or seen[at] then return end
		seen[at] = true
		all[#all + 1] = at
	end
	local first, last = zone.date(from), zone.date(to)
	local start = days.day_number_from_date(first.year, first.month, first.day)
	local count = math.min(days.day_number_from_date(last.year, last.month, last.day) - start, LONGEST_DAYS)
	for i = 0, count do
		if #all >= most then break end
		local noon = zone.date((start + i) * DAY + DAY / 2 - zone.offset_seconds((start + i) * DAY))
		local is_day, is_weekday = times.days[noon.day], times.weekdays[noon.weekday]
		-- Unless one of the two says any, one of them is enough.
		local fits = is_day and is_weekday or not times.is_any_day and not times.is_any_weekday and (is_day or is_weekday)
		if fits and times.months[noon.month] then
			for hour = 0, 23 do
				if times.hours[hour] then
					for minute = 0, 59 do
						if times.minutes[minute] then
							local at, is_there = zone.seconds({ year = noon.year, month = noon.month, day = noon.day, hour = hour, minute = minute, second = 0 })
							if is_there or not times.is_by_the_clock then add(at) end
							if is_there and times.is_by_the_clock then
								-- The same time again, once the clocks went back.
								local back = zone.offset_seconds(at) - zone.offset_seconds(at + 10800)
								if back > 0 and zone.offset_seconds(at + back) == zone.offset_seconds(at + 10800) then add(at + back) end
							end
						end
					end
				end
			end
		end
	end
	table.sort(all)
	for i = #all, most + 1, -1 do all[i] = nil end
	return all
end

return M
