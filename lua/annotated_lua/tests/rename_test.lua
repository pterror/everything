-- rename_test.lua: what rename.lua changes and refuses in files in memory.
local outside = ...
local tests, failures = 0, 0

-- No module can be loaded after `cache` was called.
local program = outside.load(outside.directory .. "rename.lua")
require("annotated_lua.declared")
require("annotated_lua.derived_names")
require("annotated_lua.named_symbols")
require("annotated_lua.names")
require("annotated_lua.renaming")
require("annotated_lua.saving_over_unchanged_files")
local add_changed_file_differences = require("annotated_lua.tests.changed_file_differences")
require("annotated_lua.source_file")
require("annotated_lua.symbol_facts")
require("annotated_lua.syntax")
require("pdog.naming_rules")
local cache = outside.cache()

-- Runs rename.lua. sources: { [path] = source }. list: the content of the file for --list. rule_paths: folders and files for --rules
-- Returns the changed sources by path, everything that was printed, and whether rename.lua succeeded.
local function rename(sources, list, rule_paths)
	local paths, printed, changed = {}, {}, {}
	for path in pairs(sources) do paths[#paths + 1] = path:find("%.lua$") and path or nil end
	table.sort(paths)
	local arguments = { "--write", "--to-read", "--list", "list" }
	if rule_paths then arguments[#arguments + 1] = "--rules" end
	for _, path in ipairs(rule_paths or {}) do arguments[#arguments + 1] = path end
	local function print_line(text) printed[#printed + 1] = text end
	local fake = setmetatable({
		arguments = arguments,
		input = function() return table.concat(paths, "\0") .. "\0" end,
		read = function(path) return path == "list" and list or sources[path] or "" end,
		print = print_line,
		print_error = print_line,
		cache = function() return cache end,
		programs = function() return { files = {} } end,
		library = function(name)
			if name ~= "text.source_edits" then return outside.library(name) end
			return { write_if_unchanged = function(_, _, path, _, source)
				changed[path] = source
				return true
			end }
		end,
	}, { __index = outside })
	local is_successful = program(fake)
	return changed, table.concat(printed, "\n"), is_successful
end

-- expected: { [path] = the new source }: every file that is changed. message: a part of what is printed
local function expect(name, sources, list, rule_paths, expected, message)
	tests = tests + 1
	local changed, printed = rename(sources, list, rule_paths)
	local problems = {}
	add_changed_file_differences(problems, sources, changed, expected)
	if message and not printed:find(message, 1, true) then problems[#problems + 1] = "not printed: " .. message end
	if problems[1] then
		failures = failures + 1
		outside.print("FAIL " .. name .. "\n" .. table.concat(problems, "\n") .. "\n  printed:\n" .. printed)
	end
end

expect("a local with its annotation, but not a field or string of the same name", { ["lua/a.lua"] = 'local function f(told)\n\t--: is(told, Function({}, {}))\n\ttold()\n\treturn { told = "told" }\nend\nreturn f\n' }, "lua/a.lua:1 told callback", nil,
	{ ["lua/a.lua"] = 'local function f(callback)\n\t--: is(callback, Function({}, {}))\n\tcallback()\n\treturn { told = "told" }\nend\nreturn f\n' })
expect("a parameter that is called like the word of an annotation", { ["lua/a.lua"] = "local function f(is, returns)\n\t--: is(is, Boolean); is(returns, Number)\n\t--: returns(Number)\n\treturn is and returns or 0\nend\nreturn f\n" }, "lua/a.lua:1 is is_sorted\nlua/a.lua:1 returns count", nil,
	{ ["lua/a.lua"] = "local function f(is_sorted, count)\n\t--: is(is_sorted, Boolean); is(count, Number)\n\t--: returns(Number)\n\treturn is_sorted and count or 0\nend\nreturn f\n" })
expect("the word of an annotation in the scope of such a local", { ["lua/a.lua"] = "local is = {}\nlocal told = 1 --: is(told, Number)\nreturn { is, told }\n" }, "lua/a.lua:1 is is_seen", nil,
	{ ["lua/a.lua"] = "local is_seen = {}\nlocal told = 1 --: is(told, Number)\nreturn { is_seen, told }\n" })
expect("the second declaration of a name in a line", { ["lua/a.lua"] = "return { function(at) return at end, function(at) return at end }\n" }, "lua/a.lua:1 at#2 index", nil,
	{ ["lua/a.lua"] = "return { function(at) return at end, function(index) return index end }\n" })

local HIDDEN = "local callback = 1\nlocal function f(told) return told, callback end\nreturn f\n"
expect("shadowing an outer local", { ["lua/a.lua"] = HIDDEN }, "lua/a.lua:2 told callback", nil, {}, "'callback' is another name in the same scope")
expect("being shadowed by an inner local", { ["lua/a.lua"] = "local at = 1\nreturn function(index) return at + index end\n" }, "lua/a.lua:1 at index", nil, {}, "'index' is another name in the same scope")
expect("the same name in a separate scope", { ["lua/a.lua"] = "local function f(callback) return callback end\nlocal function g(told) return told end\nreturn { f, g }\n" }, "lua/a.lua:2 told callback", nil,
	{ ["lua/a.lua"] = "local function f(callback) return callback end\nlocal function g(callback) return callback end\nreturn { f, g }\n" })
expect("a global", { ["lua/a.lua"] = "local out = 1\nreturn out\n" }, "lua/a.lua:1 out string", nil, {}, "it would shadow the global 'string'")
expect("a keyword", { ["lua/a.lua"] = "local go_on = 1\nreturn go_on\n" }, "lua/a.lua:1 go_on continue", nil, {}, "it's a keyword")
expect("a line of the list that matches nothing", { ["lua/a.lua"] = "local out = 1\nreturn out\n" }, "lua/a.lua:2 out result", nil, {}, "no such declaration: lua/a.lua:2 out result")

local DECLARING = "local M = {}\n--: Span = { begins = Number }\nfunction M.new(begins)\n\t--: is(begins, Number)\n\t--: returns(Span)\n\treturn { begins = begins }\nend\nreturn M\n"
local USING = 'local spans = require("a")\nlocal function f(span)\n\t--: is(span, spans.Span)\n\t--: returns(Number)\n\treturn span.begins\nend\nreturn f\n'
expect("a type and its field in all files", { ["lua/a.lua"] = DECLARING, ["lua/b.lua"] = USING }, "lua/a.lua:2 Span Segment\nlua/a.lua:2 begins start_ms", nil, {
	["lua/a.lua"] = "local M = {}\n--: Segment = { start_ms = Number }\nfunction M.new(begins)\n\t--: is(begins, Number)\n\t--: returns(Segment)\n\treturn { start_ms = begins }\nend\nreturn M\n",
	["lua/b.lua"] = 'local spans = require("a")\nlocal function f(span)\n\t--: is(span, spans.Segment)\n\t--: returns(Number)\n\treturn span.start_ms\nend\nreturn f\n',
})
-- What uses the field `begins` of lua/a.lua, below a first line that says what made the file
local function made_by(program, field)
	return "-- From lua/a.lua. Made by " .. program .. ": don't change it here.\nlocal a = require(\"a\")\nlocal function f(span)\n\t--: is(span, a.Span)\n\t--: returns(Number)\n\treturn span." .. field .. "\nend\nreturn { f, a }\n"
end
local SPAN = "local M = {}\n--: Span = { begins = Number }\nreturn M\n"
local ANNOTATION_WRITER, HEADER_WRITER = "lua/web/codecs_from_annotations/write_codecs.lua", "lua/bind/from_headers/write_bindings.lua"
expect("a file made from our annotations", { ["lua/a.lua"] = SPAN, ["lua/b.lua"] = made_by(ANNOTATION_WRITER, "begins") }, "lua/a.lua:2 begins start_ms", nil,
	{ ["lua/a.lua"] = SPAN:gsub("begins", "start_ms"), ["lua/b.lua"] = made_by(ANNOTATION_WRITER, "start_ms") })
expect("a file that another program of ours makes", { ["lua/a.lua"] = SPAN, ["lua/b.lua"] = made_by(HEADER_WRITER, "begins") }, "lua/a.lua:2 begins start_ms", nil,
	{ ["lua/a.lua"] = SPAN:gsub("begins", "start_ms"), ["lua/b.lua"] = made_by(HEADER_WRITER, "start_ms") }, HEADER_WRITER .. " has to write: begins start_ms")
-- A made file with its own copy of the type, and a use that can mean either
local COPY_HEAD = "-- From lua/a.lua. Made by " .. ANNOTATION_WRITER .. ": don't change it here.\nlocal M = {}\n"
local EITHER = "local a = require(\"a\")\nlocal b = require(\"b\")\nlocal function f(one)\n\t--: is(one, OneOf(a.Span, b.Other))\n\t--: returns(Number)\n\treturn one.%s\nend\nreturn { f, a, b }\n"
local TAGGED = "local M = {}\n--: Span = { is = \"span\", begins = Number }\n--: Other = { is = \"other\", begins = Number }\nreturn M\n"
expect("the copy of a type in a made file", { ["lua/a.lua"] = TAGGED, ["lua/b.lua"] = COPY_HEAD .. TAGGED:sub(14), ["lua/c.lua"] = EITHER:format("begins") }, "lua/a.lua:2 begins start_ms\nlua/a.lua:3 begins start_ms", nil,
	{ ["lua/a.lua"] = TAGGED:gsub("begins", "start_ms"), ["lua/b.lua"] = COPY_HEAD .. TAGGED:sub(14):gsub("begins", "start_ms"), ["lua/c.lua"] = EITHER:format("start_ms") })
-- LuaJIT uses other instructions for constants after the first 256 of a function.
local many = { "--: Span = { begins = Number }\nlocal function f(span, other)\n\t--: is(span, Span); is(other, Map(String, Number))\n\t--: returns(Number)\n\tlocal sum = span.begins\n" }
for index = 1, 300 do many[#many + 1] = ("\tsum = sum + (other[\"k%d\"] or 0)\n"):format(index) end
many[#many + 1] = "\treturn sum + (other[\"start_ms\"] or 0)\nend\nreturn f\n"
local MANY = table.concat(many)
expect("a function with more than 256 constants", { ["lua/a.lua"] = MANY }, "lua/a.lua:1 begins start_ms", nil, { ["lua/a.lua"] = MANY:gsub("begins", "start_ms") })
expect("a field of the same name in another type", { ["lua/a.lua"] = "--: Span = { begins = Number }\n--: Line = { begins = Number }\nlocal function f(span, line)\n\t--: is(span, Span); is(line, Line)\n\t--: returns(Number)\n\treturn span.begins + line.begins\nend\nreturn f\n" },
	"lua/a.lua:1 begins start_ms", nil, { ["lua/a.lua"] = "--: Span = { start_ms = Number }\n--: Line = { begins = Number }\nlocal function f(span, line)\n\t--: is(span, Span); is(line, Line)\n\t--: returns(Number)\n\treturn span.start_ms + line.begins\nend\nreturn f\n" })
expect("the field in the way is named", { ["lua/a.lua"] = "--: Span = { is = \"span\", begins = Number }\n--: Line = { is = \"line\", begins = Number }\nlocal function f(one)\n\t--: is(one, OneOf(Span, Line))\n\t--: returns(Number)\n\treturn one.begins\nend\nreturn f\n" },
	"lua/a.lua:1 begins start_ms", nil, {}, "isn't renamed: lua/a.lua:2")
expect("a table without a declared type is reported, not changed", { ["lua/a.lua"] = "--: Span = { begins = Number }\nlocal span = { begins = 1 } --: is(span, Span)\nlocal other = { begins = 1 }\nreturn { span, other.begins }\n" }, "lua/a.lua:1 begins start_ms", nil,
	{ ["lua/a.lua"] = "--: Span = { start_ms = Number }\nlocal span = { start_ms = 1 } --: is(span, Span)\nlocal other = { begins = 1 }\nreturn { span, other.begins }\n" }, "lua/a.lua:3: look at 'begins'")

local FUNCTION_LIST = "data/conventions/undeclared_functions.txt"
local GATE = "local Gate = {}\nGate.__index = Gate\nfunction Gate.new() return setmetatable({ n = 1 }, Gate) end\nfunction Gate:close() return self.n end\nlocal function f(close)\n\t--: is(close, Number)\n\t--: returns(Number)\n\treturn close\nend\nreturn { Gate = Gate, f = f }\n"
expect("a function in the list of those without declared types", { ["lua/a.lua"] = GATE, [FUNCTION_LIST] = "# why\nlua/a.lua: Gate.new Gate.close\nlua/b.lua: Gate.close\n" }, "lua/a.lua:1 Gate Door", nil,
	{ ["lua/a.lua"] = GATE:gsub("Gate", "Door"):gsub("{ Door =", "{ Gate ="), [FUNCTION_LIST] = "# why\nlua/a.lua: Door.new Door.close\nlua/b.lua: Gate.close\n" })
expect("a parameter with the name of such a function", { ["lua/a.lua"] = GATE, [FUNCTION_LIST] = "lua/a.lua: Gate.new Gate.close\n" }, "lua/a.lua:5 close count", nil,
	{ ["lua/a.lua"] = GATE:gsub("f%(close%)", "f(count)"):gsub("is%(close", "is(count"):gsub("return close", "return count") })

local CLOCK = "local Clock = {} --: is_interface(Clock)\nfunction Clock.get_time(zone)\n\t--: is(zone, Number)\n\t--: returns(Number)\nend\nlocal Alarm = {} --: is_interface(Alarm)\nAlarm.get_time = Clock.get_time\nreturn { Clock = Clock, Alarm = Alarm, effects = { [Clock.get_time] = true } }\n"
local CLOCK_USER = "local clocks = require(\"clock\")\nlocal function f(clock)\n\t--: is(clock, clocks.Clock)\n\t--: returns(Number)\n\treturn clock.get_time(1)\nend\nreturn f\n"
expect("a member of an interface", { ["lua/clock.lua"] = CLOCK, ["lua/user.lua"] = CLOCK_USER }, "lua/clock.lua:2 get_time read_time", nil,
	{ ["lua/clock.lua"] = CLOCK:gsub("get_time", "read_time"), ["lua/user.lua"] = CLOCK_USER:gsub("get_time", "read_time") })

expect("an interface", { ["lua/clock.lua"] = CLOCK, ["lua/user.lua"] = CLOCK_USER }, "lua/clock.lua:1 Clock Timer\nlua/clock.lua:8 Clock Timer", nil,
	{ ["lua/clock.lua"] = CLOCK:gsub("Clock", "Timer"), ["lua/user.lua"] = CLOCK_USER:gsub("Clock", "Timer") })

-- An interface with a type parameter, extended with a type of this file, and a member that the extending one shares
local STORE = "--: Song = { title = String }\nlocal Store = {} --: is_interface(Store(T))\nfunction Store.take()\n\t--: returns(Optional(T))\nend\nlocal Songs = {} --: is_interface(Songs); extends(Songs, Store(Song))\nSongs.take = Store.take\nreturn { Store = Store, Songs = Songs }\n"
local STORE_USER = "local stores = require(\"store\")\nlocal function f(songs, any)\n\t--: is(songs, stores.Songs); is(any, stores.Store(stores.Song))\n\t--: returns()\n\tlocal song = songs.take() or any.take()\n\tlocal _ = song and song.title\nend\nreturn f\n"
expect("a member of an interface with a type parameter", { ["lua/store.lua"] = STORE, ["lua/user.lua"] = STORE_USER }, "lua/store.lua:3 take take_next", nil,
	{ ["lua/store.lua"] = STORE:gsub("take", "take_next"), ["lua/user.lua"] = STORE_USER:gsub("take", "take_next") })
expect("an interface with a type parameter", { ["lua/store.lua"] = STORE, ["lua/user.lua"] = STORE_USER }, "lua/store.lua:2 Store Shelf\nlua/store.lua:8 Store Shelf", nil,
	{ ["lua/store.lua"] = STORE:gsub("Store", "Shelf"), ["lua/user.lua"] = STORE_USER:gsub("Store", "Shelf") })
expect("the type that an interface is extended with", { ["lua/store.lua"] = STORE, ["lua/user.lua"] = STORE_USER }, "lua/store.lua:1 Song Track", nil,
	{ ["lua/store.lua"] = STORE:gsub("Song%f[%A]", "Track"), ["lua/user.lua"] = STORE_USER:gsub("Song%f[%A]", "Track") })

expect("rules", { ["lua/a.lua"] = "local function f(told, items)\n\t--: is(told, Function({ Number }, {})); is(items, List(Number))\n\t--: returns()\n\tfor _, one in ipairs(items) do told(one) end\nend\nreturn f\n" }, "", { "lua" },
	{ ["lua/a.lua"] = "local function f(callback, items)\n\t--: is(callback, Function({ Number }, {})); is(items, List(Number))\n\t--: returns()\n\tfor _, item in ipairs(items) do callback(item) end\nend\nreturn f\n" })
expect("a line of the list overrides a rule", { ["lua/a.lua"] = "local function f(told)\n\t--: is(told, Function({}, {}))\n\t--: returns()\n\ttold()\nend\nreturn f\n" }, "lua/a.lua:1 told on_close", { "lua" },
	{ ["lua/a.lua"] = "local function f(on_close)\n\t--: is(on_close, Function({}, {}))\n\t--: returns()\n\ton_close()\nend\nreturn f\n" })
expect("a function whose result is used isn't a callback", { ["lua/a.lua"] = "local function f(told)\n\t--: is(told, Function({}, { Number }))\n\t--: returns(Number)\n\treturn told() + 1\nend\nreturn f\n" }, "", { "lua" }, {}, "lua/a.lua:1 told ?")

expect("only a union named Trouble is an error result", { ["lua/a.lua"] = "--: Trouble = { text = String }\nlocal function f(trouble)\n\t--: is(trouble, Trouble)\n\t--: returns(String)\n\treturn trouble.text\nend\nreturn f\n" }, "", { "lua" }, {}, "lua/a.lua:2 trouble ?")

outside.print(("rename: %d tests, %d failures"):format(tests, failures))
return failures == 0
