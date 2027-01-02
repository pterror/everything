-- What Org mode writes about a task, which Logseq writes the same way: timestamps and priority letters.
local days = require("times.days")
local tasks = require("tasks.task")

local M = {}

local ENGLISH_WEEKDAY_ABBREVIATIONS = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }
-- The letters of "[#A]", "[#B]" and "[#C]".
M.TASK_PRIORITY_BY_ORG_LETTER = { A = "high", B = "normal", C = "low" } --: is(M.TASK_PRIORITY_BY_ORG_LETTER, Map(String, tasks.Priority))
M.ORG_LETTER_BY_TASK_PRIORITY = { high = "A", normal = "B", low = "C" }

-- A timestamp without its brackets, such as "2026-01-02 Fri 09:30". Without both hour and minute it has no time.
function M.format_org_timestamp(day, hour, minute)
	--: is(day, days.Day); is(hour, Optional(Number)); is(minute, Optional(Number))
	--: returns(String)
	local weekday = ENGLISH_WEEKDAY_ABBREVIATIONS[days.weekday_from_day_number(days.day_number_from_day(day))] or ""
	return ("%04d-%02d-%02d %s%s"):format(day.year, day.month, day.day, weekday, hour and minute and (" %02d:%02d"):format(hour, minute) or "")
end

return M
