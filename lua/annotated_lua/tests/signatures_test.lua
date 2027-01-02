-- signatures_test.lua: signatures that stand below their functions: what top_signatures.lua makes of them, that the checker says so, and that the fix of the editor writes the same
local outside = ...
local checker = require("annotated_lua.checker")
local new_helper = require("annotated_lua.helper")
local repository = require("pdog.conventions")
local syntax = require("annotated_lua.syntax")
local source_edits = outside.library("text.source_edits")
local top_signatures = require("annotated_lua.top_signatures")
outside.library("results")
outside.library("writing.language_assistant")

-- { what it is about, before, after }; without `after` nothing is wrong with it
local MOVED = {
	{ "below the end", "local function add(a, b)\n\treturn a + b\nend\n--: is_function(add, { Number, Number }, { Number })\nreturn add\n",
		"local function add(a, b)\n\t--: is(a, Number); is(b, Number)\n\t--: returns(Number)\n\treturn a + b\nend\nreturn add\n" },
	{ "on one line, at the end of the file", "local function none() end --: is_function(none, {}, {})", "local function none()\n\t--: returns()\nend" },
	{ "as an is", "local M = {}\nM.go = function(a)\n\treturn a\nend\n--: is(M.go, Function({ Number }, { Number }))\nreturn M\n",
		"local M = {}\nM.go = function(a)\n\t--: is(a, Number)\n\t--: returns(Number)\n\treturn a\nend\nreturn M\n" },
	{ "at the top already", "local function id(a)\n\t--: is_function(id, { T }, { T })\n\treturn a\nend\nreturn id\n", "local function id(a)\n\t--: is(a, T)\n\t--: returns(T)\n\treturn a\nend\nreturn id\n" },
	{ "with something else in the annotation", "local n = 1\nlocal function f(a) return a end\n--: is_function(f, { Number }, { Number }); is(n, Number)\nreturn f(n)\n",
		"local n = 1\nlocal function f(a)\n\t--: is(a, Number)\n\t--: returns(Number)\n\treturn a\nend\n--: is(n, Number)\nreturn f(n)\n" },
	{ "said twice", "local M = {}\nfunction M.f() return 1 end\n--: is_function(M.f, {}, { Number })\n--: is(M.f, Function({}, { Number }))\nreturn M\n",
		"local M = {}\nfunction M.f()\n\t--: returns(Number)\n\treturn 1\nend\nreturn M\n" },
	{ "several ways to return", "local function f(a)\n\tif a then return a, nil end\n\treturn nil, 1\nend\n--: is_function(f, { Optional(String) }, { String, Nil }, { Nil, Number })\nreturn f\n",
		"local function f(a)\n\t--: is(a, Optional(String))\n\t--: returns(String, Nil)\n\t--: returns(Nil, Number)\n\tif a then return a, nil end\n\treturn nil, 1\nend\nreturn f\n" },
	{ "a method", "local C = {}\nC.__index = C\nfunction C.new() return setmetatable({ n = 1 }, C) end\nfunction C:up(by) return self.n + by end\n--: is_function(C.up, { C, Number }, { Number })\nreturn C\n",
		"local C = {}\nC.__index = C\nfunction C.new() return setmetatable({ n = 1 }, C) end\nfunction C:up(by)\n\t--: is(by, Number)\n\t--: returns(Number)\n\treturn self.n + by\nend\nreturn C\n" },
	{ "further values, and parameters without a name", "local function f(_, _, ...) return ... end\n--: is_function(f, { Number, String, Rest(Number) }, { Rest(Number) })\nreturn f\n",
		"local function f(_, _, ...)\n\t--: is(_, Number); is(_, String); is(..., Number)\n\t--: returns(Rest(Number))\n\treturn ...\nend\nreturn f\n" },
	{ "a function without a body here", "local repeated = string.rep --: is_function(repeated, { String, Number, Optional(String) }, { String })\nreturn repeated(\"a\", 2)\n" },
	{ "a local that gets another function", "local go = function() end --: is_function(go, {}, {})\nlocal function set(f)\n\t--: is(f, Function({}, {}))\n\tgo = f\nend\nreturn { set = set, go = function() go() end }\n" },
	{ "an arrow", "local twice = |n| -> n * 2\n--: is_function(twice, { Number }, { Number })\nreturn twice(2)\n" },
	{ "a named type", "--: Count = Function({ String }, { Number })\nlocal function f(s) return #s end\n--: is(f, Count)\nreturn f\n" },
}
-- { what it is about, source, why it isn't moved }
local LEFT = {
	{ "the top says another type", "local function f(a)\n\t--: is(a, String)\n\treturn a\nend\n--: is_function(f, { Number }, { Number })\n", "says String of 'a'" },
	{ "said twice, each time something else", "local function f() return 1 end\n--: is_function(f, {}, { Number })\n--: is(f, Function({}, { String }))\n", "says something else of the function" },
	{ "a parameter hides the type", "local function f(files)\n\treturn files\nend\n--: is_function(f, { files.File }, { files.File })\n", "'files' hides" },
	{ "less than the parameters", "local function f(a, b) return a, b end\n--: is_function(f, { Number }, { Number, Number })\n", "says nothing of 'b'" },
}

-- What a LanguageAssistant keeps between starts: nothing here
local create_memory_result_store_factory = require("annotated_lua.tests.memory_result_store_factory")
local basis = outside.cache()
local new_store = create_memory_result_store_factory(basis)
local own = {}
for name, field in pairs(outside) do
	own[name] = field
end
own.cache = new_store

local failures = 0
local function fail(what, ...)
	failures = failures + 1
	outside.print("FAIL " .. what .. ": " .. table.concat({ ... }, "\n"))
end
local function errors_of(source)
	local check = checker(repository, outside.names, { "main.lua" }, function() return source end)
	check("main.lua")
	return check.errors()
end
-- The text after the fix that the editor gets with the first problem which has one
local function fixed(source)
	local waiting = {}
	local tools = { now_ms = function() return 0 end, schedule = function(f) waiting[#waiting + 1] = f end }
	local function wait_for(begin)
		local answer
		begin(function(result) answer = result end)
		while not answer do table.remove(waiting, 1)() end
		return assert(answer.value, answer.error_message)
	end
	local helper = new_helper(own, { tools = tools, read = function(path) return path == "main.lua" and source or nil end, list = function() return { "main.lua" } end })
	local open = wait_for(function(told) helper.open({ relative_path = "main.lua", content = source }, told) end)
	for _, problem in ipairs(wait_for(open.list_problems)) do
		local fix = wait_for(problem.list_fixes)[1]
		if fix then
			local edits = {}
			for index, change in ipairs(fix.file_edits) do
				edits[index] = { from_byte = change.start_byte, to_byte = change.end_byte, replacement = change.new_text }
			end
			return source_edits.apply(source, edits)
		end
	end
	return source
end

for _, one in ipairs(MOVED) do
	local what, before, after = one[1], one[2], one[3]
	local wanted = after or before
	local found = top_signatures(before, assert(syntax.parse(before)))
	local made = source_edits.apply(before, found.edits)
	if made ~= wanted then
		fail(what, "it becomes", tostring(made))
	elseif #top_signatures(wanted, assert(syntax.parse(wanted))).edits > 0 then
		fail(what, "a second time changes it again")
	elseif outside.compile(before) and outside.compile(before) ~= outside.compile(wanted) then
		fail(what, "its bytecode is another")
	elseif #errors_of(wanted) > 0 then
		fail(what, "afterwards: " .. errors_of(wanted)[1].message)
	elseif #errors_of(before) ~= #found.moved then
		fail(what, #errors_of(before) .. " errors for " .. #found.moved .. " signatures")
	elseif fixed(before) ~= wanted then
		fail(what, "the fix of the editor makes", tostring(fixed(before)))
	end
end
for _, one in ipairs(LEFT) do
	local source = one[2]
	local why = top_signatures(source, assert(syntax.parse(source))).left[1]
	local is_told = false
	for _, found in ipairs(errors_of(source)) do
		is_told = is_told or found.help ~= nil and found.help:find(one[3], 1, true) ~= nil
	end
	if not why or not why.why:find(one[3], 1, true) then
		fail(one[1], "it says: " .. (why and why.why or "nothing"))
	elseif not is_told then
		fail(one[1], "the checker doesn't say it")
	end
end
outside.print(("%d signatures below their functions, %d failures"):format(#MOVED + #LEFT, failures))
return failures == 0
