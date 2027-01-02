-- What the clocks on the wall say in a place, for what is written in such times.
--
--   local_times(bytes) -> a Zone, or nil and why. bytes: what a file of /usr/share/zoneinfo or /etc/localtime has in it (RFC 9636)
--   Zone:
--     offset_seconds(at) -> how much its clocks are ahead of UTC. at: seconds since 1970
--     date(at) -> a Date
--     seconds(date) -> when that is, and whether there is such a time. When the clocks went back and it was twice, the first one. When they went forward and it never was,
--       that moment. A date may be out of its month, such as a day 32
--   Date: weekday: 0 is Sunday
local days = require("times.days")
local http = require("net.http")

--: Date = { year = Number, month = Number, day = Number, hour = Number, minute = Number, second = Number, weekday = Number }
--: Moment = { year = Number, month = Number, day = Number, hour = Number, minute = Number, second = Number }
--: extends(Date, Moment)
--: Zone = { offset_seconds = Function({ Number }, { Number }), date = Function({ Number }, { Date }), seconds = Function({ Moment }, { Number, Boolean }) }
--: Change = { at = Number, offset = Number }

local DAY = 86400

local function whole(bytes, at, size)
	--: is(bytes, String)
	--: is(at, Number)
	--: is(size, Number)
	--: returns(Number)
	local value = 0
	for i = at, at + size - 1 do value = value * 256 + (bytes:byte(i) or 0) end
	if (bytes:byte(at) or 0) >= 128 then value = value - 256 ^ size end
	return value
end

local function civil(day_number)
	--: is(day_number, Number)
	--: returns(Number, Number, Number)
	-- The first guess is at most one off.
	local year = math.floor(day_number / 365.2425) + 1970
	while days.day_number_from_date(year, 1, 1) > day_number do year = year - 1 end
	while days.day_number_from_date(year + 1, 1, 1) <= day_number do year = year + 1 end
	local month = 12
	while days.day_number_from_date(year, month, 1) > day_number do month = month - 1 end
	return year, month, day_number - days.day_number_from_date(year, month, 1) + 1
end

-- "[+-]hh[:mm[:ss]]", from there on
local function clock(text, at)
	--: is(text, String)
	--: is(at, Number)
	--: returns(Optional(Number), Number)
	local sign, hours, rest = text:match("^([+-]?)(%d+)()", at)
	if not hours or not rest then return nil, at end
	local seconds, unit, following = (tonumber(hours) or 0) * 3600, 60, tonumber(rest) or at
	for _ = 1, 2 do
		local part, after = text:match("^:(%d+)()", following)
		if not part or not after then break end
		seconds, unit, following = seconds + (tonumber(part) or 0) * unit, 1, tonumber(after) or following
	end
	return sign == "-" and -seconds or seconds, following
end

-- When in a year it changes, in seconds since 1970 by the clocks before the change.
local function rule_of(text)
	--: is(text, String)
	--: returns(Optional(Function({ Number }, { Number })))
	local date, time = text:match("^([^/]*)/?(.*)$")
	if not date or not time then return nil end
	local seconds = time == "" and 7200 or clock(time, 1)
	if not seconds then return nil end
	local after = seconds
	local month, week, weekday = date:match("^M(%d+)%.(%d)%.(%d)$")
	local m, w, d = tonumber(month or ""), tonumber(week or ""), tonumber(weekday or "")
	if m and w and d then
		return function(year)
			local first = days.day_number_from_date(year, m, 1)
			local day = first + (d - (first + 4) % 7) % 7 + (w - 1) * 7
			local following = m == 12 and days.day_number_from_date(year + 1, 1, 1) or days.day_number_from_date(year, m + 1, 1)
			while day >= following do day = day - 7 end
			return day * DAY + after
		end
	end
	local julian, day = date:match("^(J?)(%d+)$")
	local number = tonumber(day or "")
	if not number then return nil end
	local count = number
	return function(year)
		local first = days.day_number_from_date(year, 1, 1)
		-- With J, the 29th of February isn't counted.
		if julian == "J" then return (first + count - 1 + ((count >= 60 and days.day_number_from_date(year, 3, 1) - first == 60) and 1 or 0)) * DAY + after end
		return (first + count) * DAY + after
	end
end

-- For all times after the last that is listed: a TZ as POSIX has it, "CET-1CEST,M3.5.0,M10.5.0/3"
local function forever(text)
	--: is(text, String)
	--: returns(Optional(Function({ Number }, { Number })))
	local function name(at)
		--: is(at, Number)
		--: returns(Optional(Number))
		local after = text:match("^<[^>]*>()", at) or text:match("^%a+()", at)
		return after and tonumber(after)
	end
	local first = name(1)
	if not first then return nil end
	local west, at = clock(text, first)
	if not west then return nil end
	local standard = -west
	local second = name(at)
	if not second then return function() return standard end end
	local west_in_summer, following = clock(text, second)
	local summer = west_in_summer and -west_in_summer or standard + 3600
	local from, to = text:match("^,([^,]*),([^,]*)$", following)
	local begins, ends = rule_of(from or ""), rule_of(to or "")
	if not begins or not ends then return nil end
	local starts, stops = begins, ends
	return function(now)
		--: is(now, Number)
		local year = civil(math.floor((now + standard) / DAY))
		local start, stop = starts(year) - standard, stops(year) - summer
		local is_summer = start < stop and now >= start and now < stop or start > stop and (now >= start or now < stop)
		return is_summer and summer or standard
	end
end

return function(bytes)
	--: is(bytes, String)
	if bytes:sub(1, 4) ~= "TZif" then return nil, "that is no time zone" end
	-- The first part has times of 32 bits, and since version 2 all of it comes again with 64.
	local at, size = 1, 4
	local function count(i)
		--: is(i, Number)
		--: returns(Number)
		return whole(bytes, at + 20 + 4 * (i - 1), 4)
	end
	local function length() return 44 + count(4) * (size + 1) + count(5) * 6 + count(6) + count(3) * (size + 4) + count(2) + count(1) end
	if (bytes:byte(5) or 0) >= 50 then at, size = at + length(), 8 end
	local changes, times, kinds = {}, count(4), count(5)
	--: is(changes, List(Change))
	local which = at + 44 + times * size
	local types = which + times
	if #bytes < at + length() - 1 or kinds < 1 then return nil, "that is only a part of a time zone" end
	local earliest = whole(bytes, types, 4)
	for i = 1, times do
		changes[i] = { at = whole(bytes, at + 44 + (i - 1) * size, size), offset = whole(bytes, types + (bytes:byte(which + i - 1) or 0) * 6, 4) }
	end
	local after = size == 8 and forever(bytes:sub(at + length()):match("^\n([^\n]*)\n") or "") or nil

	local function offset_seconds(now)
		--: is(now, Number)
		--: returns(Number)
		local last = changes[#changes]
		if after and (not last or now >= last.at) then return after(now) end
		local low, high = 0, #changes
		while low < high do
			local middle = math.ceil((low + high) / 2)
			local one = changes[middle]
			if one and one.at <= now then low = middle else high = middle - 1 end
		end
		local found = changes[low]
		return found and found.offset or earliest
	end
	local zone = { offset_seconds = offset_seconds, date = function(now)
		local shown = math.floor(now) + offset_seconds(now)
		local day_number = math.floor(shown / DAY)
		local year, month, day = civil(day_number)
		local rest = shown - day_number * DAY
		return { year = year, month = month, day = day, hour = math.floor(rest / 3600), minute = math.floor(rest / 60) % 60, second = rest % 60, weekday = (day_number + 4) % 7 }
	end, seconds = function(date)
		local shown = days.day_number_from_date(date.year, date.month, 1) * DAY + (date.day - 1) * DAY + date.hour * 3600 + date.minute * 60 + date.second
		-- No clock changes twice within two days.
		local before, later = offset_seconds(shown - DAY), offset_seconds(shown + DAY)
		if offset_seconds(shown - before) == before then return shown - before, true end
		if offset_seconds(shown - later) == later then return shown - later, true end
		local low, high = shown - DAY, shown + DAY
		while high - low > 1 do
			local middle = math.floor((low + high) / 2)
			if offset_seconds(middle) == before then low = middle else high = middle end
		end
		return high, false
	end }
	--: is(zone, Zone)
	return zone
end
