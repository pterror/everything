-- Tasks that are items with a box in Markdown, "- [ ] water it #garden ⏫ 📅 2026-12-26", with signs for dates and the like as the plugin Tasks of Obsidian has them (https://publish.obsidian.md/tasks/Reference/Task+Formats/Tasks+Emoji+Format).
-- Whoever doesn't know the signs sees them in the text.
--
--   boxes.read(markdown_parser, box, take_tag) -> a RawTask of notes.notebook_backend. box: of notes.markdown's tasks. take_tag(text, at) -> the tag that begins there, and what comes after it
--   boxes.apply_task_change(markdown_serializer, content, task, doing, take_tag, clock) -> the content, or nil and why
-- One that comes back can't be finished here: the plugin then makes the next one, by rules of its own.
local day_names = require("notes.day_names")
local days = require("times.days")
local keepings = require("notes.notebook_backend")
local markdown_interfaces = require("documents.markdown_interfaces")
local noted = require("notes.markdown")
local tasks = require("tasks.task")

local M = {}

--: Take = Function({ String, Number }, { Optional(String), Optional(Number) })

local DATES = { { "due", "📅" }, { "due", "📆" }, { "due", "🗓️" }, { "due", "🗓" }, { "done", "✅" }, { "scheduled", "⏳" }, { "starts", "🛫" }, { "made", "➕" }, { "given up", "❌" } }
local PRIORITIES = { { "high", "🔺" }, { "high", "⏫" }, { "normal", "🔼" }, { "low", "🔽" }, { "low", "⏬" } }
local AGAIN = "🔁"
local DATE = "%s*(%d%d%d%d)%-(%d%d)%-(%d%d)"

-- The date behind such a sign, and the text without both.
local function take_date(text, name)
	--: is(text, String); is(name, String)
	--: returns(Optional(days.Day), String)
	local found = nil
	--: is(found, Optional(days.Day))
	for _, one in ipairs(DATES) do
		if one[1] == name then
			text = text:gsub("%s*" .. (one[2] or "") .. "\239?\184?\143?" .. DATE, function(year, month, day)
				found = found or days.create_day_if_date_exists(tostring(year), tostring(month), tostring(day))
				return ""
			end)
		end
	end
	return found, text
end

-- Why this can't be the title of a task in a text, or nil.
function M.find_task_title_problem(title)
	--: is(title, String)
	--: returns(Optional(String))
	if title:find("[\r\n]") or not title:find("%S") then return "a task has to be a single line of text" end
	return nil
end

function M.read(markdown_parser, box, take_tag)
	--: is(markdown_parser, markdown_interfaces.MarkdownParser); is(box, noted.Box); is(take_tag, Take)
	--: returns(keepings.RawTask)
	local due, rest = take_date(box.text, "due")
	local done, again = nil, rest:find(AGAIN, 1, true) ~= nil
	--: is(done, Optional(days.Day))
	done, rest = take_date(rest, "done")
	for _, one in ipairs(DATES) do local _, without = take_date(rest, one[1] or "") rest = without end
	local priority = nil
	--: is(priority, Optional(tasks.Priority))
	for _, one in ipairs(PRIORITIES) do
		local from, to = rest:find("%s*" .. (one[2] or "") .. "\239?\184?\143?")
		if from and to then
			local name = one[1]
			priority = name == "high" and "high" or name == "normal" and "normal" or "low"
			rest = rest:sub(1, from - 1) .. rest:sub(to + 1)
		end
	end
	rest = rest:gsub("%s*" .. AGAIN .. "[^\128-\255]*", ""):gsub("%s+%^[%w%-]+%s*$", "")
	local labels = {}
	--: is(labels, List(String))
	rest = (" " .. rest):gsub("(%s)#(%S+)", function(gap, name)
		local taken, ends = take_tag(tostring(name), 1)
		if not taken or not ends then return nil end
		labels[#labels + 1] = taken
		return tostring(name):sub(ends) == "" and "" or gap .. tostring(name):sub(ends)
	end)
	return { block = box.block, title = noted.plain_text_from_line(markdown_parser, rest:gsub("%s+", " "):match("^ ?(.-) ?$") or ""), due = due and { discriminator = "day", day = due } or nil, priority = priority, labels = labels, is_done = box.is_done,
		done_at_unix_seconds = done and days.day_number_from_day(done) * 86400 or nil, comes_back = again, can_finish = not again, from_source = box.from_source, to_source = box.to_source }
end

function M.apply_task_change(markdown_serializer, content, task, doing, take_tag, clock)
	--: is(markdown_serializer, markdown_interfaces.MarkdownSerializer)
	--: is(content, String); is(task, keepings.RawTask); is(doing, keepings.Doing); is(take_tag, Take); is(clock, day_names.Clock)
	--: returns(Optional(String), Optional(String))
	local line = content:sub(task.from_source + 1, task.to_source)
	local before, text = line:match("^(.-%[)[ xX]%][ \t]+(.*)$")
	if not before or not text then return nil, "this isn't a task" end
	local box, uses_dates = task.is_done and "x" or " ", text:find("📅", 1, true) ~= nil or text:find("➕", 1, true) ~= nil or text:find("⏳", 1, true) ~= nil or text:find("🛫", 1, true) ~= nil
	local name = text:match("%s+%^[%w%-]+%s*$") or ""
	text = text:sub(1, #text - #name)
	local function finished(new) return content:sub(1, task.from_source) .. new .. content:sub(task.to_source + 1) end
	if doing.discriminator == "remove" then
		local from, to = task.from_source, task.to_source + #(content:match("^\r?\n", task.to_source + 1) or "")
		return content:sub(1, from) .. content:sub(to + 1), nil
	elseif doing.discriminator == "finish" then
		if not task.is_done then
			box = "x"
			if uses_dates then text = text .. " ✅ " .. days.format_day_as_iso_8601_date((clock.local_time_from_unix_seconds(clock.now_unix_seconds()))) end
		end
	elseif doing.discriminator == "reopen" then
		box = " "
		local _, without = take_date(text, "done")
		text = without
	else
		local changes = doing.changes
		local title, notes, due, priority, labels = changes.title, changes.notes, changes.due, changes.priority, changes.labels
		if notes and notes ~= "" then return nil, "tasks there can't have notes" end
		if due and due.discriminator == "time" then return nil, "tasks there can only be due on a day, not at a time" end
		-- What stands behind the text, in its order.
		local signs = {}
		--: is(signs, List(String))
		for _, one in ipairs(DATES) do signs[#signs + 1] = one[2] end
		for _, one in ipairs(PRIORITIES) do signs[#signs + 1] = one[2] end
		signs[#signs + 1] = AGAIN
		local at = #text + 1
		for _, sign in ipairs(signs) do at = math.min(at, text:find("%s*" .. sign) or at) end
		local head, tail = text:sub(1, at - 1), text:sub(at)
		if labels then
			for _, one in ipairs(labels) do
				local tag, ends = take_tag(one, 1)
				if not tag or ends ~= #one + 1 then return nil, ("%q can't be a tag there"):format(one) end
			end
		end
		local title_problem = title and M.find_task_title_problem(title)
		if title_problem then return nil, title_problem end
		if title or labels then
			head = noted.markdown_from_plain_text(markdown_serializer, title or task.title)
			for _, one in ipairs(labels or task.labels) do head = head .. " #" .. one end
		end
		if priority or changes.is_without_priority then
			for _, one in ipairs(PRIORITIES) do tail = tail:gsub("%s*" .. (one[2] or "") .. "\239?\184?\143?", "") end
			if priority then tail = " " .. (priority == "high" and "⏫" or priority == "normal" and "🔼" or "🔽") .. tail end
		end
		if due or changes.is_without_due then
			local _, without = take_date(tail, "due")
			tail = without
			if due and due.discriminator == "day" then tail = tail .. " 📅 " .. days.format_day_as_iso_8601_date(due.day) end
		end
		text = head .. tail
	end
	return finished(before .. box .. "] " .. text .. name), nil
end

return M
