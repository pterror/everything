-- random_test.lua <seed> <functions>: prints a random module as JavaScript, in the form of to_js.lua, and as
-- "expected.txt" what it says in LuaJIT. Functions that the compiler refuses, and those that take too long or too much
-- memory, as a list or a text can double again and again, are left out; how many is told at the end.
local outside = ...
local checker = require("annotated_lua.checker")
local compile = require("annotated_lua.javascript.compile")
local in_lua = require("annotated_lua.javascript.tests.in_lua")
local new_random = require("annotated_lua.javascript.tests.random")
local show_all = require("annotated_lua.errors").show_all

local PATH = "lua/random.lua"
local seed, count = tonumber(outside.arguments[1]), tonumber(outside.arguments[2])
local random = outside.random(seed)
local made = new_random(function(n) return random(n) end, count)
local repository = require("pdog.conventions")

local TEXTS, UTF8 = "lua/unicode/text_operations.lua", "lua/unicode/utf8.lua"
-- What a page has in the place of TEXTS, which the compiler holds to it.
local TEXTS_BY_HAND = "page/unicode/text_operations.js"
local kept = { [TEXTS] = outside.read(TEXTS), [TEXTS_BY_HAND] = outside.read(TEXTS_BY_HAND), [UTF8] = outside.read(UTF8) }
local left_out, refused, slow, source = {}, 0, 0, nil
local function read(path)
	return path == PATH and source or kept[path]
end
local function is_too_long(why)
	return why == "endless" or why:find("too many results to unpack", 1, true) or why:find("not enough memory", 1, true)
end
-- In thousands of instructions, for all the calls of one function
local MOST = 400
local function leave_out_slow()
	local module = in_lua(outside, read)("random")
	for index in ipairs(made.functions) do
		local good, why = outside.limited(MOST, function()
			for x = -1, 1 do
				for y = 0, left_out[index] and -1 or 2 do module["f" .. index](function() end, x, y) end
			end
		end)
		if not good and is_too_long(why) then
			left_out[index], slow = true, slow + 1
		end
	end
end
local outputs, problems
for round = 1, 8 do
	local parts, starts, at = { made.head }, {}, #made.head + 1
	for index, text in ipairs(made.functions) do
		if not left_out[index] then
			starts[#starts + 1] = { from = at, index = index }
			parts[#parts + 1] = text .. "\n"
			at = at + #text + 1
		end
	end
	parts[#parts + 1] = made.tail(left_out)
	source = table.concat(parts)
	local known = { PATH, TEXTS, UTF8 }
	outputs, problems = compile({ paths = { PATH }, known = known, replaced = { [TEXTS] = TEXTS_BY_HAND }, repository = repository,
		read = read, new_check = function() return checker(repository, outside.names, known, read, true) end })
	if #problems == 0 then
		local before = slow
		leave_out_slow()
		if slow == before or round == 8 then
			break
		end
	end
	local was = refused
	for _, problem in ipairs(problems) do
		for place = #starts, 1, -1 do
			if starts[place].from <= problem.from then
				local index = starts[place].index
				refused = refused + (left_out[index] and 0 or 1)
				if not left_out[index] then
					outside.print_error("refused: " .. problem.message .. (outside.arguments[3] and "\n" .. show_all({ problem }, read) or ""))
				end
				left_out[index] = true
				break
			end
		end
	end
	if refused == was and #problems > 0 then
		break
	end
end
if not require("annotated_lua.javascript.tests.compiled_output_printing")(outside, problems, outputs, read, show_all) then return false end
outside.print("=== source.lua\n" .. source)
local lines = {}
-- Together they can still take too long, which is told, as nothing is compared then.
local good, why = outside.limited(count * MOST, function()
	in_lua(outside, read)("random").run(function(line) lines[#lines + 1] = line end)
end)
if not good and is_too_long(why) then
	outside.print_error(seed .. ": takes too long in Lua, so it isn't compared")
	return true
elseif not good then
	error(why, 0)
end
outside.print("=== expected.txt\n" .. table.concat(lines, "\n"))
outside.print_error(("%d functions, %d refused, %d too slow"):format(count, refused, slow))
return true
