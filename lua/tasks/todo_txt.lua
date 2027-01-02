-- Tasks in a file with a line for each, as todo.txt has them (https://github.com/todotxt/todo.txt).
--
--   todo_txt({ tools, folder, name }) -> a task.TaskList
--
-- A key is of the whole line, so that it's another one once that changes, and the second of two that are the same is known by being that.
-- It has no notes, no times of a day, no parts, and nothing that comes back. "+project" and "@context" are both labels; a new one is written with "@".
-- Priorities are letters there: A is high, B is normal, and those after it are low. A letter stays as long as it means the same.
local days = require("times.days")
local folders = require("folders.folder")
local keys = require("search.item_keys")
local results = require("results")
local tasks = require("tasks.task")
local text_file = require("folders.shared_text_file")

--: Tools = { now_ms = Function({}, { Number }), now_unix_seconds = Function({}, { Number }), schedule = Function({ Function({}, {}), Optional(Number) }, {}) }
--: extends(Tools, results.EventLoop)
--: Options = { tools = Tools, folder = folders.Folder, name = String }
--: local Task = tasks.Task
--: local Running = results.Operation
-- words: with the labels where they stand. more: such as "due:2026-01-02", but for that one
--: Line = { is_done = Boolean, done_on = Optional(String), letter = Optional(String), made_on = Optional(String), text = String, due = Optional(String) }

local function day_of(text)
	--: is(text, Optional(String))
	--: returns(Optional(days.Day))
	local year, month, day = (text or ""):match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
	return days.create_day_if_date_exists(year, month, day)
end

local DATE = "(%d%d%d%d%-%d%d%-%d%d) (.*)$"
local function read(line)
	--: is(line, String)
	--: returns(Line)
	local own = { is_done = false, done_on = nil, letter = nil, made_on = nil, text = line, due = nil } --: is(own, Line)
	local rest = line:match("^x (.*)$")
	if rest then
		own.is_done = true
		local date, after = rest:match("^" .. DATE)
		if type(date) == "string" and type(after) == "string" then own.done_on, rest = date, after end
	end
	local text = rest or line
	local letter, after = text:match("^%((%u)%) (.*)$")
	if letter and after then own.letter, text = letter, after end
	local made, last = text:match("^" .. DATE)
	if type(made) == "string" and type(last) == "string" then own.made_on, text = made, last end
	text = (" " .. text .. " "):gsub(" due:(%d%d%d%d%-%d%d%-%d%d) ", function(due)
		--: is(due, String)
		own.due = due
		return " "
	end)
	own.text = text:sub(2, -2)
	return own
end
local function write(own)
	--: is(own, Line)
	--: returns(String)
	local parts = {}
	--: is(parts, List(String))
	if own.is_done then
		parts[1] = "x"
		parts[#parts + 1] = own.done_on
	end
	local letter = own.letter
	if letter then parts[#parts + 1] = "(" .. letter .. ")" end
	parts[#parts + 1] = own.made_on
	parts[#parts + 1] = own.text
	local due = own.due
	if due then parts[#parts + 1] = "due:" .. due end
	return table.concat(parts, " ")
end
local function labels_in(text)
	--: is(text, String)
	--: returns(List(String), String)
	local all, words = {}, {}
	--: is(all, List(String)); is(words, List(String))
	for word in text:gmatch("%S+") do
		local label = word:match("^[@+](%S+)$")
		if label then all[#all + 1] = label else words[#words + 1] = word end
	end
	return all, table.concat(words, " ")
end
local function priority_of(letter)
	--: is(letter, Optional(String))
	--: returns(Optional(tasks.Priority))
	return letter == "A" and "high" or letter == "B" and "normal" or letter and "low" or nil
end

-- Puts the changes into it, or says why that can't be.
local function apply(own, changes)
	--: is(own, Line)
	--: is(changes, tasks.TaskChanges)
	--: returns(Optional(String))
	local title, notes, due, priority, labels = changes.title, changes.notes, changes.due, changes.priority, changes.labels
	if notes and notes ~= "" then return "tasks in a todo.txt can't have notes" end
	local before, words = labels_in(own.text)
	if title then
		if title:find("[\r\n]") then return "a task in a todo.txt has to be a single line" end
		if title:find("^%s*$") then return "a task in a todo.txt needs a title" end
		local text = " " .. title .. " "
		if text:find(" [@+]%S") or text:find(" due:%d") or title:find("^x ") or title:find("^%(%u%) ") or title:find("^%d%d%d%d%-%d%d%-%d%d ") then return "in a todo.txt, this would mean something else" end
	end
	if title or labels then
		local all, known = {}, {}
		--: is(all, List(String)); is(known, Map(String, String))
		for word in own.text:gmatch("%S+") do
			local sign, label = word:match("^([@+])(%S+)$")
			if sign and label then known[label] = sign end
		end
		for i, one in ipairs(labels or before) do
			if one == "" or one:find("%s") then return "labels in a todo.txt can't contain spaces" end
			all[i] = (known[one] or "@") .. one
		end
		own.text = (title or words) .. (#all > 0 and " " .. table.concat(all, " ") or "")
	end
	if changes.is_without_priority then own.letter = nil end
	if priority and priority ~= priority_of(own.letter) then own.letter = priority == "high" and "A" or priority == "normal" and "B" or "C" end
	if changes.is_without_due then own.due = nil end
	if due then
		if due.discriminator ~= "day" then return "a todo.txt only supports days, not times" end
		if not days.is_valid_day(due.day) then return "there is no such day" end
		own.due = days.format_day_as_iso_8601_date(due.day)
	end
	return nil
end

local function todo_txt(options)
	--: is(options, Options)
	--: returns(tasks.TaskList)
	local tools, file = options.tools, text_file.open(options.folder, options.name)
	local function today()
		--: returns(String)
		return days.format_day_as_iso_8601_date((days.date_and_time_from_clock(math.floor(tools.now_unix_seconds()))))
	end
	-- This line, and no other: new: nil: it goes.
	local function put(line, new, told)
		--: is(line, String)
		--: is(new, Optional(String))
		--: is(told, results.ResultCallback(String))
		--: returns(Running)
		return file.edit_text(function(text)
			local before, after = ("\n" .. text .. "\n"):find("\n" .. line:gsub("%p", "%%%0") .. "\r?\n")
			if not before or not after then return nil, "it has changed since it was loaded" end
			-- In the text itself, which has no line break in front.
			local head, tail = text:sub(1, before - 1), text:sub(after)
			return head .. (new and new .. text:sub(before + #line, after - 1) or "") .. tail, nil
		end, told)
	end
	local make
	local function edited(line, edit, told)
		--: is(line, String)
		--: is(edit, Function({ Line }, { Optional(String) }))
		--: is(told, results.ResultCallback(Task))
		--: returns(Running)
		local own = read(line)
		local why = edit(own)
		if why then return results.deliver_later(tools, told, results.failed(why)) end
		local new = write(own)
		return put(line, new, function(result) if result.discriminator == "done" then told(results.success(make(new))) else told(result) end end)
	end
	make = function(line)
		--: is(line, String)
		--: returns(Task)
		local own = read(line)
		local labels, title = labels_in(own.text)
		local due, done = day_of(own.due), day_of(own.done_on)
		return { key = keys.key_from_content({ line }), title = title, notes = "", due = due and { discriminator = "day", day = due } or nil, priority = priority_of(own.letter), labels = labels, is_done = own.is_done,
			done_at_unix_seconds = done and days.day_number_from_day(done) * 86400 or nil, is_recurring = false, subtasks = {}, finish = function(told)
				return edited(line, function(new)
					if not new.is_done then
						new.is_done = true
						-- A date alone would be the one on which it was made.
						new.done_on = today()
					end
					return nil
				end, told)
			end, reopen = function(told)
				return edited(line, function(new)
					new.is_done, new.done_on = false, nil
					return nil
				end, told)
			end, change = function(changes, told) return edited(line, function(new) return apply(new, changes) end, told) end,
			remove = function(told) return put(line, nil, function(result) if result.discriminator == "done" then told(results.success_without_value) else told(result) end end) end }
	end
	local function list(told)
		--: is(told, results.ResultCallback(results.WithDataLosses(List(Task))))
		--: returns(Running)
		return file.read(function(result)
			if result.discriminator ~= "done" then return told(result) end
			local all = {}
			--: is(all, List(Task))
			local distinct = keys.create_deduplicator()
			for line in result.value:gmatch("[^\r\n]+") do
				if not line:find("%S") then continue end
				local task = make(line)
				task.key = distinct(task.key)
				all[#all + 1] = task
			end
			told(results.success_with_data_losses(all, {}))
		end)
	end
	return { name = options.name, list_tasks = list, find_one = function(key, told)
		return list(function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			for _, one in ipairs(listed.value.value) do if one.key == key then return told(results.success(one)) end end
			told(results.success(nil))
		end)
	end, add_task = function(task, told)
		local own = { is_done = false, done_on = nil, letter = nil, made_on = today(), text = "", due = nil } --: is(own, Line)
		if task.comes_back_after then return results.deliver_later(tools, told, results.failed("tasks in a todo.txt can't repeat")) end
		local why = apply(own, { title = task.title, notes = task.notes, due = task.due, priority = task.priority, labels = task.labels })
		if why then return results.deliver_later(tools, told, results.failed(why)) end
		local line = write(own)
		return file.edit_text(function(text) return text .. ((text == "" or text:find("\n$")) and "" or "\n") .. line .. "\n", nil end, function(result) if result.discriminator == "done" then told(results.success(make(line))) else told(result) end end)
	end, remove_with_all_tasks = file.remove }
end

return todo_txt
