-- Reads timestamps of RFC 3339, such as "2026-01-03T10:00:00.5+02:00".
local days = require("times.days")
local http = require("net.http")

local M = {}

-- Returns nil if the text isn't a timestamp.
function M.unix_seconds_from_timestamp(timestamp)
	--: is(timestamp, String)
	--: returns(Optional(Number))
	local year, month, day, hour, minute, second, utc_offset = timestamp:match("^(%d%d%d%d)-(%d%d)-(%d%d)[Tt ](%d%d):(%d%d):(%d%d%.?%d*)([Zz+-].*)$")
	if not year or not month or not day or not hour or not minute or not second or not utc_offset then return nil end
	local sign, offset_hours, offset_minutes = utc_offset:match("^([+-])(%d%d):(%d%d)$")
	local offset_seconds = sign and ((tonumber(offset_hours or "") or 0) * 3600 + (tonumber(offset_minutes or "") or 0) * 60) * (sign == "-" and -1 or 1) or 0
	return days.day_number_from_date(tonumber(year) or 1970, tonumber(month) or 1, tonumber(day) or 1) * 86400 + (tonumber(hour) or 0) * 3600 + (tonumber(minute) or 0) * 60 + (tonumber(second) or 0) - offset_seconds
end

return M
