-- forms_test.lua <part> <parts> | random <seed> <count>: prints one part of the pieces of forms.lua, or random ones, as two
-- modules in JavaScript, in the form of to_js.lua, and as "expected.txt" what they say in LuaJIT. Those that are refused are
-- left out; how many is told at the end, and why with "why" as last argument.
local outside = ...
local checker = require("annotated_lua.checker")
local compile = require("annotated_lua.javascript.compile")
local in_lua = require("annotated_lua.javascript.tests.in_lua")
local forms = require("annotated_lua.javascript.tests.forms")
local show_all = require("annotated_lua.errors").show_all
local repository = require("pdog.conventions")

local HERE, OTHER, TEXTS, UTF8 = "lua/forms.lua", "lua/two.lua", "lua/unicode/text_operations.lua", "lua/unicode/utf8.lua"
local part, parts, found = tonumber(outside.arguments[1]), tonumber(outside.arguments[2]), nil
if part then
	found = forms()
else
	local random = outside.random(parts)
	found = forms(function(...) return random(...) end, tonumber(outside.arguments[3]))
	part, parts = 0, 1
end
local tells_why = outside.arguments[#outside.arguments] == "why"
-- What a page has in the place of TEXTS, which the compiler holds to it.
local TEXTS_BY_HAND = "page/unicode/text_operations.js"
local kept = { [TEXTS] = outside.read(TEXTS), [TEXTS_BY_HAND] = outside.read(TEXTS_BY_HAND), [UTF8] = outside.read(UTF8) }
local pieces = {}
for index, one in ipairs(found) do
	if index % parts == part % parts then
		-- With a number behind each name of the other file, and behind types, which hold for a whole file.
		local function numbered(text)
			return text and (text:gsub("(%a_)%f[^%w_]", "%1" .. index))
		end
		pieces[#pieces + 1] = { index = index, here = numbered(one.here), other = numbered(one.other), is_good = one.is_good }
	end
end

-- Two files with those of the pieces that aren't left out, and { from, index } for where each begins in them.
local function files_of(left_out)
	local files, starts = {}, {}
	local function file(path, head, tail, text_of)
		local list, at = { head }, #head + 1
		starts[path] = {}
		for _, one in ipairs(pieces) do
			local text = not left_out[one.index] and text_of(one)
			if text then
				starts[path][#starts[path] + 1] = { from = at, index = one.index }
				list[#list + 1] = text
				at = at + #text
			end
		end
		list[#list + 1] = tail
		files[path] = table.concat(list)
	end
	local calls = {}
	file(HERE, 'local two = require("two")\nlocal M = {}\n', "", function(one)
		calls[#calls + 1] = ("\tsay(\"%d\")\n\tif not pcall(function() M.p%d(say) end) then say(\"error\") end\n"):format(one.index, one.index)
		return ("function M.p%d(call)\n--: is(call, Function({ String }, {}))\n%s\nend\n"):format(one.index, one.here)
	end)
	files[HERE] = files[HERE] .. "function M.run(say)\n--: is(say, Function({ String }, {}))\n\tsay(two.name)\n" .. table.concat(calls) .. "end\nreturn M\n"
	file(OTHER, 'local M = {}\nM.name = "two"\nlocal on, k = #{ 1 } == 1, "k"\n', "return M\n", function(one) return one.other and one.other .. "\n" end)
	return files, starts
end

local left_out, refused, is_good = {}, 0, true
local must = {}
for _, one in ipairs(pieces) do
	must[one.index] = one.is_good
end
local files, starts, outputs, problems
local function read(path)
	return files[path] or kept[path]
end
repeat
	files, starts = files_of(left_out)
	local known = { HERE, OTHER, TEXTS, UTF8 }
	outputs, problems = compile({ paths = { HERE, OTHER }, known = known, replaced = { [TEXTS] = TEXTS_BY_HAND }, repository = repository,
		read = read, new_check = function() return checker(repository, outside.names, known, read, true) end })
	local was = refused
	for _, problem in ipairs(problems) do
		local list = starts[problem.file] or {}
		for place = #list, 1, -1 do
			local index = list[place].index
			if list[place].from <= problem.from then
				if not left_out[index] then
					left_out[index], refused = true, refused + 1
					is_good = is_good and not must[index]
					if tells_why or must[index] then
						outside.print_error(index .. ": " .. show_all({ problem }, read))
					end
				end
				break
			end
		end
	end
until #problems == 0 or refused == was
if not require("annotated_lua.javascript.tests.compiled_output_printing")(outside, problems, outputs, read, show_all) then return false end
outside.print("=== source.lua\n" .. files[HERE] .. files[OTHER])
local lines = {}
in_lua(outside, read)("forms").run(function(line) lines[#lines + 1] = line end)
outside.print("=== expected.txt\n" .. table.concat(lines, "\n"))
outside.print_error(("%d pieces compiled, %d refused"):format(#pieces - refused, refused))
-- So few are taken only if something is wrong.
return is_good and #pieces - refused > #pieces / 20
