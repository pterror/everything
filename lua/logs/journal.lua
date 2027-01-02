-- The journal of systemd, read by its journalctl.
--
--   journal.new({ tools, program, place, environment, directory }) -> a Journal. program: journalctl, as linux.commands opens it. place: where to run it. directory: with the journal, or nil for
--     that of the computer: whoever runs this sees of it what they may, and the rest is missing without a word
--   Journal: log: a logs.log.Log. Names of programs are those that they gave themselves; what each entry has in fields is in systemd.journal-fields(7). Times are when the journal took it.
--       Whoever may read nothing of the journal is told that. What the journal has sorted is found fast: times, programs, how bad it is. A text in "text" is looked for by journalctl, for which
--       capitals don't matter, but accents do. All else is looked for here, in every entry that is left
--     read(steps, arguments, fail, next): next(list of Raw): for impls that look for certain fields: arguments besides those that say how it's printed. It fails if whoever
--       runs this doesn't see all entries, as what is missing would look as if it never was
--   Raw: first: each field's first content, by name. fields: all of them, as one can be there several times
local output_splitting = require("programs.output_splitting")
local commands = require("commands.process_runner")
local journalctl = require("commands.made.journalctl")
local finding = require("search.searchable")
local json = require("web.json")
local logs = require("logs.log")
local places = require("commands.path_capabilities")
local property = require("search.property")
local results = require("results")
local schema = require("net.json_schema")

local M = {}

--: Options = { tools = results.EventLoop, program = commands.Program, place = places.PathCapability, environment = List(String), directory = Optional(places.PathCapability) }
--: Raw = { first_value_by_name = Map(String, String), fields = List(logs.Field) }
--: Journal = { log = logs.Log, read = Function({ results.OperationSequence, List(journalctl.OfJournalctl), Function({ results.ErrorResult }, {}), Function({ List(Raw) }, {}) }, {}) }

local own_words = journalctl.itself
local PAGE, AGAIN_MS = 200, 1000
-- syslog(3)
local SEVERITIES = { ["0"] = "critical", ["1"] = "critical", ["2"] = "critical", ["3"] = "error", ["4"] = "warning", ["5"] = "notice", ["6"] = "information", ["7"] = "debug" }
--: is(SEVERITIES, Map(String, logs.Severity))
-- As the journal calls it, by how bad it is at least.
local LEAST = { critical = "2", error = "3", warning = "4", notice = "5", information = "6", debug = "7" }
--: is(LEAST, Map(String, String))
local TOLD_ELSEWHERE = { MESSAGE = true, PRIORITY = true, SYSLOG_IDENTIFIER = true, __REALTIME_TIMESTAMP = true }
--: is(TOLD_ELSEWHERE, Set(String))

-- What isn't text comes as the numbers of its bytes.
local function content_of(value)
	--: is(value, Optional(json.Json))
	--: returns(Optional(String))
	local text, items = schema.text_from_json(value), schema.items_from_json(value)
	if text or not items then return text end
	local bytes = {} --: is(bytes, List(String))
	for i, one in ipairs(items) do
		local number = schema.number_from_json(one)
		if not number then return nil end
		bytes[i] = string.char(number)
	end
	return table.concat(bytes)
end

local function raw_of(line)
	--: is(line, String)
	--: returns(Optional(Raw))
	local fields = schema.fields_from_json((json.parse(line)))
	if not fields then return nil end
	local raw = { first_value_by_name = {}, fields = {} } --: is(raw, Raw)
	local names = {} --: is(names, List(String))
	for name in pairs(fields) do names[#names + 1] = name end
	table.sort(names)
	for _, name in ipairs(names) do
		local value = fields[name]
		local content = content_of(value)
		if content then
			raw.first_value_by_name[name] = content
			raw.fields[#raw.fields + 1] = { name = name, content = content }
		else
			for _, one in ipairs(schema.items_from_json(value) or {}) do
				local part = content_of(one)
				if part then
					raw.first_value_by_name[name] = raw.first_value_by_name[name] or part
					raw.fields[#raw.fields + 1] = { name = name, content = part }
				end
			end
		end
	end
	return raw
end

-- The severity that is the least bad of those that the condition allows, or nil if it's about something else, too.
local function least_of(condition)
	--: is(condition, property.Condition)
	--: returns(Optional(Number))
	if condition.discriminator == "text is" then
		if condition.name ~= "severity" then return nil end
		for i, one in ipairs(logs.SEVERITIES) do if one == condition.text then return i end end
		return nil
	elseif condition.discriminator == "any of" then
		local least = nil
		--: is(least, Optional(Number))
		for _, one in ipairs(condition.conditions) do
			local own = least_of(one)
			if not own then return nil end
			least = math.max(least or own, own)
		end
		return least
	else return nil end
end

local function entry_of(raw)
	--: is(raw, Raw)
	--: returns(logs.Entry)
	local first, fields = raw.first_value_by_name, {}
	--: is(fields, List(logs.Field))
	for _, one in ipairs(raw.fields) do if not TOLD_ELSEWHERE[one.name] then fields[#fields + 1] = one end end
	return { at_unix_seconds = (tonumber(first.__REALTIME_TIMESTAMP or "") or 0) / 1e6, text = first.MESSAGE or "", severity = SEVERITIES[first.PRIORITY or ""], program_name = first.SYSLOG_IDENTIFIER,
		process_number = tonumber(first._PID or first.SYSLOG_PID or ""), fields = fields }
end

function M.new(options)
	--: is(options, Options)
	--: returns(Journal)
	local tools = options.tools

	-- hear(line). ended(why, hidden): why: nil if it went well. hidden: what journalctl says if there is more than this user sees
	local function run_lines(arguments, hear, ended)
		--: is(arguments, List(journalctl.OfJournalctl))
		--: is(hear, Function({ String }, {}))
		--: is(ended, Function({ Optional(results.ErrorResult), Optional(String) }, {}))
		--: returns(results.Operation)
		local all = { own_words.all(), own_words.no_pager(), own_words.output("json") }
		local directory = options.directory
		if directory then all[#all + 1] = own_words.directory(directory) end
		for _, one in ipairs(arguments) do all[#all + 1] = one end
		local said = {} --: is(said, List(String))
		local own, why = options.program:run(own_words.call(all), { process_working_directory = options.place, environment = options.environment, accepts_input = nil, allows_network = nil, records_file_changes = nil }, { on_output = output_splitting.create_program_output_splitter("\n", hear), on_stderr = function(bytes) said[#said + 1] = bytes end, on_exit = function(ending)
			local text = table.concat(said):gsub("%s+$", "")
			-- It says that and goes on, or returns 0 with nothing at all.
			if text:find("insufficient permissions", 1, true) then return ended(results.failed(text)) end
			local hidden = text:find("not seeing messages", 1, true) and text or nil
			-- It returns 1 also if nothing has the words that it looks for, but then it has nothing else to say.
			if ending.process_exit_code == 0 or ending.process_exit_code == 1 and (text == "" or hidden) then return ended(nil, hidden) end
			if ending.was_stopped then return ended({ discriminator = "stopped" }) end
			if not ending.process_exit_code then return ended({ discriminator = "not now", error_message = "journalctl was ended", retry_after_ms = nil }) end
			ended(results.failed(text ~= "" and text or ("journalctl ended with %d"):format(ending.process_exit_code or 0)))
		end })
		if own then
			local running = own
			return { cancel = function() running:stop() end }
		end
		local trouble = results.failed(why or "journalctl can't be started")
		return results.deliver_later(tools, function() ended(trouble) end, results.success_without_value)
	end
	local function run(arguments, hear, ended)
		--: is(hear, Function({ Raw }, {}))
		--: is(arguments, List(journalctl.OfJournalctl))
		--: is(ended, Function({ Optional(results.ErrorResult), Optional(String) }, {}))
		--: returns(results.Operation)
		return run_lines(arguments, function(line)
			local raw = raw_of(line)
			if raw then hear(raw) end
		end, ended)
	end

	local function read_visible(steps, arguments, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(arguments, List(journalctl.OfJournalctl))
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ List(Raw), Optional(String) }, {}))
		--: returns()
		local all = {} --: is(all, List(Raw))
		steps.set_current_operation(run(arguments, function(raw) all[#all + 1] = raw end, function(trouble, hidden) if trouble then fail(trouble) else next_(all, hidden) end end))
	end
	local function read(steps, arguments, fail, next_)
		--: is(steps, results.OperationSequence); is(arguments, List(journalctl.OfJournalctl))
		--: is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ List(Raw) }, {}))
		--: returns()
		read_visible(steps, arguments, fail, function(all, hidden) if hidden then fail(results.failed(hidden)) else next_(all) end end)
	end

	local function find(conditions, told)
		--: is(conditions, List(property.Condition))
		--: is(told, results.ResultCallback(results.ListPage(logs.Entry)))
		--: returns(results.Operation)
		local wanted, of_program, least, has_text, from, before_seconds = { own_words.reverse(), own_words.lines(tostring(PAGE)) }, {}, nil, false, logs.span(conditions)
		--: is(wanted, List(journalctl.OfJournalctl)); is(of_program, List(property.Condition)); is(least, Optional(Number))
		for _, one in ipairs(conditions) do
			local own = least_of(one)
			if own then least = math.min(least or own, own) end
			if one.discriminator == "text is" then
				if one.name == "program_name" then of_program[#of_program + 1] = one end
			elseif one.discriminator == "text has" then
				if one.name == "program_name" then of_program[#of_program + 1] = one end
				-- It takes only one, and nothing that goes over lines.
				if one.name == "text" and not has_text and one.text ~= "" and not one.text:find("%c") then
					has_text = true
					wanted[#wanted + 1] = own_words.grep("\\Q" .. one.text:gsub("\\E", "\\E\\\\E\\Q") .. "\\E")
					wanted[#wanted + 1] = own_words.case_sensitive("false")
				end
			else continue end
		end
		if least then wanted[#wanted + 1] = own_words.priority("0.." .. (LEAST[logs.SEVERITIES[least] or ""] or "7")) end
		-- A next part begins at an entry instead of a time: journalctl takes only one of the two.
		local function part(before, hear)
			--: is(before, Optional(String))
			--: is(hear, results.ResultCallback(results.ListPage(logs.Entry)))
			--: returns(results.Operation)
			local arguments, steps = {}, results.create_operation_sequence()
			--: is(arguments, List(journalctl.OfJournalctl))
			for i, one in ipairs(wanted) do arguments[i] = one end
			if before then arguments[#arguments + 1] = own_words.after_cursor(before)
			else
				if from then arguments[#arguments + 1] = own_words.since(("@%.6f"):format(from)) end
				if before_seconds then arguments[#arguments + 1] = own_words.until_(("@%.6f"):format(before_seconds)) end
			end
			read_visible(steps, arguments, hear, function(raws)
				local entries = {} --: is(entries, List(logs.Entry))
				for _, raw in ipairs(raws) do
					local entry = entry_of(raw)
					if from and entry.at_unix_seconds < from then return hear(results.success_with_list_page(entries, nil)) end
					entries[#entries + 1] = entry
				end
				local last = raws[PAGE]
				local cursor = last and last.first_value_by_name.__CURSOR
				hear(results.success_with_list_page(entries, cursor and function(more) return part(cursor, more) end or nil))
			end)
			return steps.operation
		end
		local function list(hear)
			--: is(hear, results.ResultCallback(results.ListPage(logs.Entry)))
			--: returns(results.Operation)
			if #of_program == 0 then return part(nil, hear) end
			-- It only finds a program by its whole name, as it's written. The names that it has are listed at once, however many entries there are.
			local steps, has_one = results.create_operation_sequence(), false
			steps.set_current_operation(run_lines({ own_words.field("SYSLOG_IDENTIFIER") }, function(name)
				if property.matches_conditions({ { discriminator = "text", name = "program_name", text = name } }, of_program) then wanted[#wanted + 1], has_one = own_words.identifier(name), true end
			end, function(trouble)
				if trouble then return hear(trouble) end
				if not has_one then return hear(results.success_with_list_page({}, nil)) end
				steps.set_current_operation(part(nil, hear))
			end))
			return steps.operation
		end
		return finding.create_searchable_from_list(list, logs.properties_of).find_items(conditions, told)
	end

	local function follow(follower)
		--: is(follower, results.EventListener(logs.Entry))
		--: returns(results.Operation)
		local steady, is_stopped, is_begun, last, current = results.create_order_enforcing_listener(follower), false, false, nil, nil
		--: is(last, Optional(String)); is(current, Optional(results.Operation))
		local begin = function() end
		local function fail(trouble)
			--: is(trouble, Optional(results.ErrorResult))
			--: returns()
			if is_stopped then return end
			steady.on_interrupted(trouble and results.error_message_from_result(trouble) or "journalctl ended")
			tools.schedule(begin, tools.now_ms() + AGAIN_MS)
		end
		local function go_on()
			if is_stopped then return end
			is_begun = true
			-- From an entry on that is known, or else from the very first, nothing can be missed.
			steady.on_started({ can_have_missed_events = false })
			local arguments = { own_words.follow(), own_words.no_tail() }
			local cursor = last
			if cursor then arguments[#arguments + 1] = own_words.after_cursor(cursor) end
			current = run(arguments, function(raw)
				if is_stopped then return end
				last = raw.first_value_by_name.__CURSOR or last
				steady.on_event(entry_of(raw))
			end, fail)
		end
		begin = function()
			if is_begun then return go_on() end
			current = run({ own_words.lines("1") }, function(raw) last = raw.first_value_by_name.__CURSOR end, function(trouble) if trouble then fail(trouble) else go_on() end end)
		end
		begin()
		return { cancel = function()
			is_stopped = true
			tools.schedule(begin, nil)
			local own = current
			if own then own.cancel() end
		end }
	end

	return { log = { find_entries = find, follow = follow }, read = read }
end

return M
