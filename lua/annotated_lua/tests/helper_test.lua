-- helper_test.lua [<seed> [<count>]]: does the checker as a LanguageAssistant (helper.lua) say of texts that somebody changes what it says of the same texts when it has
-- seen nothing before? count: of changes to each of two folders, one with a program of modules.lua and one with files of this repository. 1 and 40 without them
--
-- After each change: the problems have to be those of a checker without anything kept. Types, definitions and uses at random names have to be those of a new
--   LanguageAssistant with an empty store.
-- Of a text that can't be parsed: the change is made of one that can be, by adding "= =" to a line that it changes. What is said of the first then has to hold
--   in the second.
local outside = ...
local checker = require("annotated_lua.checker")
local new_helper = require("annotated_lua.helper")
local in_order = require("annotated_lua.in_order")
local next_program = require("annotated_lua.tests.modules")
local repository = require("pdog.conventions")
local syntax = require("annotated_lua.syntax")
outside.library("results")
outside.library("writing.language_assistant")

local seed, count = tonumber(outside.arguments[1]) or 1, tonumber(outside.arguments[2]) or 40
local random = outside.random(seed)
local create_memory_result_store_factory = require("annotated_lua.tests.memory_result_store_factory")
local basis = outside.cache()

-- What is asked at the same time takes turns, as the event loop of a program does it.
local waiting = {}
local tools = { now_ms = function() return 0 end, schedule = function(f) waiting[#waiting + 1] = f end }
local new_store = create_memory_result_store_factory(basis)
local function start(files)
	local own = {}
	for name, field in pairs(outside) do
		own[name] = field
	end
	own.cache = new_store
	-- Each step of a clock like this one ends a turn.
	local now = 0
	own.clock = function()
		now = now + (random(40) == 1 and 1 or 0)
		return now
	end
	return new_helper(own, { tools = tools, read = function(path) return files[path] end, list = function()
		local list = {}
		for path in pairs(files) do
			list[#list + 1] = path
		end
		table.sort(list)
		return list
	end })
end
-- begin(told): what calls it once, later -> what it was told
local function answer_of(begin)
	local answer
	begin(function(result)
		assert(not answer, "an answer came twice")
		answer = result
	end)
	assert(not answer, "an answer came at once")
	while not answer do
		table.remove(waiting, 1)()
	end
	return answer
end
local function value_of(begin)
	local answer = answer_of(begin)
	return assert(answer.value, answer.error_message)
end

local failures = 0
-- The folder that is being checked: its texts as they are now, and as they were saved at first. The files of a repository folder
-- that still are as saved aren't printed.
local current_texts_by_path, saved_texts_by_path, is_folder_of_repository_files = {}, {}, false
local function print_current_program()
	local paths = {}
	for path, text in pairs(current_texts_by_path) do
		if not is_folder_of_repository_files or text ~= saved_texts_by_path[path] then paths[#paths + 1] = path end
	end
	table.sort(paths)
	for _, path in ipairs(paths) do outside.print("=== " .. path .. "\n" .. current_texts_by_path[path]) end
end
local function fail(...)
	failures = failures + 1
	if failures < 10 then
		outside.print("FAIL seed " .. seed .. ": " .. table.concat({ ... }, "\n  "))
	end
	if failures == 1 then print_current_program() end
end

local function shown_places(places)
	local list = {}
	for index, one in ipairs(places) do
		list[index] = one.relative_path .. ":" .. one.start_byte .. "-" .. one.end_byte
	end
	return table.concat(list, " ")
end
local function shown_answer(answer)
	return answer.discriminator == "done" and shown_places(answer.value) or answer.discriminator .. ": " .. answer.error_message
end
local function shown_problems(list, is_raw, size)
	local all = {}
	for index, one in ipairs(list) do
		local from, to = one.start_byte, one.end_byte
		if is_raw then
			from = math.min(one.from, size + 1) - 1
			to = math.max(from, math.min(one.to, size))
		end
		all[index] = from .. "-" .. to .. " " .. one.message:match("^[^\n]*")
	end
	return table.concat(all, "\n  ")
end

local WORDS = { "nil", "local x = 1", "end", "do", "x", "return", "= =", "\"", "[[", "]]", "--", "--: is(x, String)", "if x then", "function f()", "a.b", "é", "{", ")", "local self", ",", "local function" }
local function lines_of(text)
	local lines = {}
	for line in (text .. "\n"):gmatch("(.-)\n") do
		lines[#lines + 1] = line
	end
	return lines
end
-- A change like those of people: a word, a line, part of a line. -> the text, and the line that it is in
local function change_of(text)
	local lines = lines_of(text)
	local at, kind = random(#lines), random(6)
	if kind == 1 then
		lines[at] = ""
	elseif kind == 2 then
		table.insert(lines, at, lines[random(#lines)])
	elseif kind == 3 then
		local words = {}
		for word in text:gmatch("[%a_][%w_]*") do
			words[#words + 1] = word
		end
		local own = {}
		for from, word in lines[at]:gmatch("()([%a_][%w_]*)") do
			own[#own + 1] = { from, word }
		end
		local one = own[1] and own[random(#own)]
		if one then
			lines[at] = lines[at]:sub(1, one[1] - 1) .. words[random(#words)] .. lines[at]:sub(one[1] + #one[2])
		end
	elseif kind == 4 then
		lines[at] = lines[at]:sub(1, random(#lines[at] + 1) - 1)
	elseif kind == 5 then
		table.insert(lines, at, WORDS[random(#WORDS)])
	else
		lines[at] = lines[at] .. " " .. WORDS[random(#WORDS)]
	end
	return table.concat(lines, "\n"), at
end

local asked, answered = 0, 0
local function check_folder(saved, paths, most_names)
	-- What the folder has, and the texts that count.
	local files, now = {}, {}
	for path, text in pairs(saved) do
		files[path], now[path] = text, text
	end
	current_texts_by_path, saved_texts_by_path = now, saved
	local helper, texts = start(files)
	local was_changed = texts.was_changed
	local opened = {}
	local function set(path, text)
		now[path] = text
		if opened[path] then
			opened[path] = value_of(function(told) opened[path].replace_content(text, told) end)
		else
			opened[path] = value_of(function(told) helper.open({ relative_path = path, content = text }, told) end)
		end
	end
	local function new_checker()
		local list = {}
		for path in pairs(now) do
			list[#list + 1] = path
		end
		table.sort(list)
		return checker(repository, outside.names, list, function(path) return now[path] end), list
	end
	local function names_in(path)
		local places = {}
		for from, word in now[path]:gmatch("()([%a_][%w_]*)") do
			places[#places + 1] = from - 1 + random(#word + 1) - 1
		end
		local chosen = {}
		for index = 1, math.min(#places, most_names) do
			chosen[index] = places[random(#places)]
		end
		return chosen
	end
	for step = 1, count do
		local path = paths[random(#paths)]
		local kind = random(12)
		local before = now[path]
		if kind == 1 and opened[path] then
			-- Closed without saving
			value_of(opened[path].close)
			opened[path], now[path] = nil, files[path]
		elseif kind == 2 and opened[path] then
			files[path] = now[path]
			was_changed({ path })
		elseif kind == 3 and not opened[path] then
			-- Another program changes it, or puts it back.
			files[path] = random(3) == 1 and saved[path] or (change_of(files[path]))
			now[path] = files[path]
			was_changed(random(2) == 1 and { path } or nil)
		elseif kind == 4 then
			local extra = "lua/extra" .. random(2) .. ".lua"
			if files[extra] then
				files[extra], now[extra] = nil, nil
			else
				files[extra] = "local M = {}\nfunction M.use() return 1 end\nreturn M\n"
				now[extra] = files[extra]
			end
			was_changed({ extra })
		elseif kind == 5 then
			set(path, saved[path])
		else
			for _ = 1, random(3) do
				set(path, (change_of(now[path])))
			end
		end
		-- Questions that are overtaken by a change, and one that is stopped
		if opened[path] and random(3) == 1 then
			local text, answers = now[path], 0
			opened[path].explain(random(#text + 1) - 1, function() answers = answers + 1 end)
			opened[path].find_references(random(#text + 1) - 1, function() answers = answers + 1 end)
			opened[path].list_problems(function() answers = answers + 1 end).cancel()
			for _ = 1, random(4) do
				table.remove(waiting, 1)()
			end
			set(path, text)
			while answers < 3 do
				table.remove(waiting, 1)()
			end
		end

		local fresh = start(now)
		for one, text in in_order(opened) do
			local check = new_checker()
			check(one)
			local expected = {}
			for _, problem in ipairs(check.errors()) do
				expected[#expected + 1] = problem.file == one and problem or nil
			end
			local wanted, found = shown_problems(expected, true, #now[one]), shown_problems(value_of(text.list_problems), false)
			if wanted ~= found then
				fail("step " .. step .. ", the problems of " .. one, found, "instead of", wanted)
			end
			assert(text.content == now[one])
		end
		if opened[path] and syntax.parse(now[path]) then
			local other = value_of(function(told) fresh.open({ relative_path = path, content = now[path] }, told) end)
			for _, at in ipairs(names_in(path)) do
				for _, name in ipairs({ "explain", "find_definitions", "find_references" }) do
					local found = answer_of(function(told) opened[path][name](at, told) end)
					local wanted = answer_of(function(told) other[name](at, told) end)
					local first, second = name == "explain" and found.value or shown_answer(found), name == "explain" and wanted.value or shown_answer(wanted)
					if first ~= second then
						fail("step " .. step .. ", " .. name .. " in " .. path .. " at " .. at, first or found.error_message, "instead of", second or wanted.error_message)
					end
				end
			end
		end

		-- A line that isn't finished
		if before and syntax.parse(before) then
			set(path, before)
			value_of(opened[path].list_problems)
			local after, at = change_of(before)
			local lines = lines_of(after)
			lines[at] = lines[at] .. " = ="
			local broken = table.concat(lines, "\n")
			-- The bytes of `after` before what is added.
			local cut = 0
			for index = 1, at do
				cut = cut + #lines[index] + 1
			end
			cut = cut - 5
			if syntax.parse(after) and not syntax.parse(broken) and broken:sub(1, cut) == after:sub(1, cut) then
				set(path, broken)
				now[path] = after
				local other = value_of(function(told) start(now).open({ relative_path = path, content = after }, told) end)
				local function there(byte) return byte <= cut and byte or byte - 4 end
				for _, one in ipairs(names_in(path)) do
					local place = one < cut and one or one + 4
					local function both(name)
						asked = asked + 1
						return answer_of(function(told) opened[path][name](place, told) end), answer_of(function(told) other[name](one, told) end)
					end
					local where = "step " .. step .. ", at " .. one .. " of " .. path .. ", of which " .. after:sub(math.max(1, cut - 60), cut) .. " isn't finished, "
					for _, name in ipairs({ "find_definitions", "find_references" }) do
						local found, wanted = both(name)
						for _, each in ipairs(found.value or {}) do
							if each.relative_path == path then
								each.start_byte, each.end_byte = there(each.start_byte), there(each.end_byte)
							end
						end
						if found.discriminator == "done" and #found.value == 0 then
							fail(where .. name, "nothing", "without saying that nobody knows")
						elseif found.discriminator == "done" then
							answered = answered + 1
							if shown_answer(found) ~= shown_answer(wanted) then
								fail(where .. name, shown_answer(found), "instead of", shown_answer(wanted))
							end
						end
					end
					local found, wanted = both("explain")
					if found.value ~= "" then
						answered = answered + 1
						-- Where the program can't get to, the checker says "?", as it knows nothing there.
						if found.value ~= wanted.value and not wanted.value:find(": %?\n```$") then
							fail(where .. "explain", found.value, "instead of", wanted.value)
						end
					end
				end
			end
			set(path, before)
		end
	end
	value_of(helper.close)
end

local own = {}
for name, text in pairs(next_program(random)) do
	own["lua/" .. name .. ".lua"] = text
end
local paths = {}
for path in pairs(own) do
	paths[#paths + 1] = path
end
table.sort(paths)
-- Also prints the program if the checker or this test raises an error.
local function check_folder_and_print_on_error(...)
	local ran, problem = pcall(check_folder, ...)
	if not ran then
		outside.print("seed " .. seed .. ": an error with these files")
		print_current_program()
		error(problem, 0)
	end
end
check_folder_and_print_on_error(own, paths, 6)

-- These, and all that they require.
local ours = { "lua/net/json_rpc_peer.lua", "lua/writing/language_assistant.lua", "lua/results.lua", "lua/net/streams.lua", "lua/net/json_schema.lua" }
local real, left = {}, { unpack(ours) }
while #left > 0 do
	local path = table.remove(left)
	if not real[path] then
		real[path] = outside.read(path)
		for name in real[path]:gmatch("require%(\"([%w_.]+)\"%)") do
			left[#left + 1] = "lua/" .. name:gsub("%.", "/") .. ".lua"
		end
	end
end
is_folder_of_repository_files = true
check_folder_and_print_on_error(real, ours, 8)

outside.print(("the checker as a helper: %d changes, %d of %d answers about unfinished lines, %d failures"):format(2 * count, answered, asked, failures))
return failures == 0
