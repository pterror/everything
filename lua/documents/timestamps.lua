-- Reads and writes the times in documents: RFC 3339, also without a time or a time zone, which then is UTC.
local days = require("times.days")
local rfc3339 = require("services.rfc3339")

local M = {}

local floor = math.floor

function M.parse(text)
	--: is(text, String)
	--: returns(Optional(Number))
	if text:find("^%d%d%d%d%-%d%d%-%d%d$") then text = text .. "T00:00:00Z" elseif text:find("^%d%d%d%d%-%d%d%-%d%d[T ]%d%d:%d%d:%d%d%.?%d*$") then text = text .. "Z" end
	return rfc3339.unix_seconds_from_timestamp(text)
end

function M.serialize(unix_seconds)
	--: is(unix_seconds, Number)
	--: returns(String)
	local day_number = floor(unix_seconds / 86400)
	local seconds_of_day = floor(unix_seconds - day_number * 86400)
	local year, month, day = days.date_from_day_number(day_number)
	return ("%04d-%02d-%02dT%02d:%02d:%02dZ"):format(year, month, day, floor(seconds_of_day / 3600), floor(seconds_of_day / 60) % 60, seconds_of_day % 60)
end

return M
