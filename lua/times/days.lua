-- Dates in the Gregorian calendar, and local times without a time zone.
-- A clock value is the number of seconds from 1970-01-01 00:00 to a local date and time, as if there were no time zones. It isn't a point
-- in time: times.time_zones converts it.
-- A day number is the number of days since 1970-01-01.
local M = {}

-- month: 1 to 12.
--: Day = { year = Number, month = Number, day = Number }

local floor = math.floor

-- The day number of a date. A day of the month outside of the month counts on into the months around it.
function M.day_number_from_date(year, month, day)
	--: is(year, Number); is(month, Number); is(day, Number)
	--: returns(Number)
	if month <= 2 then year = year - 1 month = month + 12 end
	return floor(365.25 * year) - floor(year / 100) + floor(year / 400) + floor(30.6001 * (month + 1)) + day - 719591
end

function M.day_number_from_day(day)
	--: is(day, Day)
	--: returns(Number)
	return M.day_number_from_date(day.year, day.month, day.day)
end

-- Returns the year, month and day of a day number.
-- Howard Hinnant, "chrono-Compatible Low-Level Date Algorithms", civil_from_days.
function M.date_from_day_number(day_number)
	--: is(day_number, Number)
	--: returns(Number, Number, Number)
	local shifted_day_number = day_number + 719468
	local era = floor(shifted_day_number / 146097)
	local day_of_era = shifted_day_number - era * 146097
	local year_of_era = floor((day_of_era - floor(day_of_era / 1460) + floor(day_of_era / 36524) - floor(day_of_era / 146096)) / 365)
	local day_of_year = day_of_era - (365 * year_of_era + floor(year_of_era / 4) - floor(year_of_era / 100))
	local shifted_month = floor((5 * day_of_year + 2) / 153)
	local month = shifted_month < 10 and shifted_month + 3 or shifted_month - 9
	return year_of_era + era * 400 + (month <= 2 and 1 or 0), month, day_of_year - floor((153 * shifted_month + 2) / 5) + 1
end

function M.day_from_day_number(day_number)
	--: is(day_number, Number)
	--: returns(Day)
	local year, month, day = M.date_from_day_number(day_number)
	return { year = year, month = month, day = day }
end

function M.clock_from_date_and_time(day, hour, minute, second)
	--: is(day, Day)
	--: is(hour, Number); is(minute, Number); is(second, Number)
	--: returns(Number)
	return M.day_number_from_day(day) * 86400 + hour * 3600 + minute * 60 + second
end

-- Returns the day, hour, minute and second.
function M.date_and_time_from_clock(clock)
	--: is(clock, Number)
	--: returns(Day, Number, Number, Number)
	local day_number = floor(clock / 86400)
	local remaining_seconds = clock - day_number * 86400
	return M.day_from_day_number(day_number), floor(remaining_seconds / 3600), floor(remaining_seconds / 60) % 60, remaining_seconds % 60
end

-- Returns 1 for Monday to 7 for Sunday. 1970-01-01 was a Thursday.
function M.weekday_from_day_number(day_number)
	--: is(day_number, Number)
	--: returns(Number)
	return (day_number + 3) % 7 + 1
end

function M.get_days_in_month(year, month)
	--: is(year, Number)
	--: is(month, Number)
	--: returns(Number)
	if month == 2 then return year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0) and 29 or 28 end
	return (month == 4 or month == 6 or month == 9 or month == 11) and 30 or 31
end

-- Returns whether this day exists.
function M.is_valid_day(day)
	--: is(day, Day)
	--: returns(Boolean)
	return day.month >= 1 and day.month <= 12 and day.month % 1 == 0 and day.day >= 1 and day.day % 1 == 0 and day.day <= M.get_days_in_month(day.year, day.month)
end

function M.format_day_as_iso_8601_date(day)
	--: is(day, Day)
	--: returns(String)
	return ("%04d-%02d-%02d"):format(day.year, day.month, day.day)
end

-- Takes the digits of a date, as a pattern captures them. Returns nil if one is missing or there is no such day.
function M.create_day_if_date_exists(year_digits, month_digits, day_digits)
	--: is(year_digits, Optional(String)); is(month_digits, Optional(String)); is(day_digits, Optional(String))
	--: returns(Optional(Day))
	local day = { year = tonumber(year_digits or "") or 0, month = tonumber(month_digits or "") or 0, day = tonumber(day_digits or "") or 0 } --: is(day, Day)
	return M.is_valid_day(day) and day or nil
end

return M
