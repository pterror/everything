-- conventions_test.lua: what the conventions of repository.lua refuse in made-up files, each mistake with both of its places, and that correct code and
-- another convention pass through the same code.
local outside = ...
local checker = require("annotated_lua.names")
local conventions = require("annotated_lua.conventions")
local declared = require("annotated_lua.declared")
local repository = require("pdog.conventions")
local syntax = require("annotated_lua.syntax")

local tests, failures = 0, 0
local data = { provided = require("annotated_lua.luajit"), annotation_names = repository.annotation_names, module_roots = { { "lua/", "lua/" } }, unrestricted_files = {} }

local function report_test_case_if_lines_differ(name, found, wanted)
	local got, expected = table.concat(found, "\n"), table.concat(wanted, "\n")
	if got ~= expected then
		failures = failures + 1
		outside.print("FAIL " .. name .. "\n  expected: " .. expected .. "\n  got: " .. got)
	end
end

-- files: { path, source, is_others? }[]. lists: { types?, members? }: the text of the lists of exceptions. own?: conventions instead of the repository's
-- wanted: what is reported, each "file:text" of the mistake and, after " / ", of its other place
local function expect(name, files, lists, wanted, own)
	tests = tests + 1
	local texts, paths = { ["data/conventions/repeated_types.txt"] = lists.types or "", ["data/conventions/repeated_members.txt"] = lists.members or "" }, {}
	for index, file in ipairs(files) do texts[file[1]], paths[index] = file[2], file[1] end
	local check, all = checker(data, outside.names, paths), declared.start()
	for _, file in ipairs(files) do
		local chunk = assert(syntax.parse(file[2]))
		local result, errors = check(file[1], chunk)
		assert(not errors[1], errors[1] and errors[1].message)
		if not file[3] then all.add(file[1], chunk, result, true) end
	end
	for _, path in ipairs(all.missing()) do
		local chunk = syntax.parse(texts[path])
		all.add(path, chunk, (check(path, chunk)), false)
	end
	local found = {}
	for index, one in ipairs((conventions.check(own or repository.conventions, all.finish(), function(path) return texts[path] end))) do
		local function shown(place) return place.file .. ":" .. texts[place.file]:sub(place.from, place.to) end
		found[index] = shown(one) .. (one.places and " / " .. shown(one.places[1]) or "")
	end
	report_test_case_if_lines_differ(name, found, wanted)
end

local POINT = { "lua/a.lua", "--: Point = { x = Number, y = Number }\nreturn {}" }
local LISTED = "lua/a.lua: Point\nlua/b.lua: Point\n"

expect("two types with one name", { POINT, { "lua/b.lua", "--: Point = { z = Number }\nreturn {}" } }, {}, { "lua/a.lua:Point / lua/b.lua:Point" })
expect("a generic type and a union", { { "lua/a.lua", "--: function Box(T) return { held = T } end\nreturn {}" }, { "lua/b.lua", '--: Box = OneOf("a", "b")\nreturn {}' } }, {},
	{ "lua/a.lua:Box / lua/b.lua:Box" })
expect("a member in two records", { POINT, { "lua/b.lua", "--: Space = { x = Number, z = Number }\nreturn {}" } }, {}, { "lua/a.lua:x / lua/b.lua:x" })
expect("a member in two interfaces of one file", { { "lua/a.lua", "--: Player = { stop = Method({}, {}) }\n--: Timer = { stop = Function({}, {}) }\nreturn {}" } }, {},
	{ "lua/a.lua:stop / lua/a.lua:stop" })
expect("a member of a record without a name", { POINT, { "lua/b.lua", "--: Shown = { at = { x = Number } }\nreturn {}" } }, {}, { "lua/a.lua:x / lua/b.lua:x" })
expect("a member of a record within a function", { POINT, { "lua/b.lua", "local function f(a)\n\t--: is(a, { x = Number })\n\treturn a.x\nend\nreturn f" } }, {}, { "lua/a.lua:x / lua/b.lua:x" })
expect("three of one name are two mistakes", { POINT, { "lua/b.lua", "--: Point = { b = Number }\nreturn {}" }, { "lua/c.lua", "--: Point = { c = Number }\nreturn {}" } }, {},
	{ "lua/a.lua:Point / lua/b.lua:Point", "lua/c.lua:Point / lua/a.lua:Point" })

expect("the same type by its name", { POINT, { "lua/b.lua", 'local a = require("a")\n--: local Point = a.Point\n--: Shown = { at = Point }\nreturn a' } }, {}, {})
expect("the same field in another file", { POINT, { "lua/b.lua", 'local a = require("a")\n--: Space = { x = Number, y = Number, z = Number }\n--: extends(Space, a.Point)\nreturn a' } }, {}, {})
expect("the same field by an alias, before the type", { POINT, { "lua/b.lua", 'local a = require("a")\n--: local Point = a.Point\n--: extends(Space, Point)\n--: Space = { x = Number, y = Number }\nreturn a' } }, {}, {})
expect("one, two and three dimensions", { { "lua/a.lua", "--: Line = { x = Number }\n--: Plane = { x = Number, y = Number }\n--: Space = { x = Number, y = Number, z = Number }\n"
	.. "--: extends(Plane, Line)\n--: extends(Space, Plane)\nreturn {}" } }, {}, {})
expect("the same field in an interface", { POINT, { "lua/b.lua", 'local a = require("a")\nlocal Space = {} --: is_interface(Space)\nSpace.x = {} --: is_interface_field(Space.x, Number)\n'
	.. "--: extends(Space, a.Point)\nreturn a" } }, {}, {})
expect("the same field of generic types", { { "lua/a.lua", "--: function Signal(T) return { get = Function({}, { T }) } end\n"
	.. "--: function Setting(T) return { get = Function({}, { T }), set = Function({ T }, {}) } end\n--: extends(Setting(T), Signal(T))\nreturn {}" } }, {}, {})
local OTHERS = { "lua/a.lua", "--: Point = { x = Number }\nreturn {}", true }
expect("names of others don't count", { OTHERS, { "lua/b.lua", "--: Point = { x = Number }\nreturn {}" } }, {}, {})
expect("two with the same field of others", { OTHERS, { "lua/b.lua", 'local a = require("a")\n--: B = { x = Number }\n--: C = { x = Number }\n--: extends(B, a.Point)\n--: extends(C, a.Point)\nreturn a' } }, {}, {})
expect("a parent of the parent has it", { { "lua/a.lua", "--: A = { x = Number }\n--: B = { y = Number }\n--: C = { x = Number, y = Number }\n--: extends(B, A)\n--: extends(C, B)\nreturn {}" } }, {}, {})
expect("a parent that lacks it doesn't join two", { { "lua/a.lua", "--: A = { y = Number }\n--: B = { x = Number, y = Number }\n--: C = { x = Number, y = Number }\n"
	.. "--: extends(B, A)\n--: extends(C, A)\nreturn {}" } }, {}, { "lua/a.lua:x / lua/a.lua:x" })
expect("extends for another member only", { POINT, { "lua/b.lua", "--: Has = { z = Number }\n--: Space = { x = Number, z = Number }\n--: extends(Space, Has)\nreturn {}" } }, {}, { "lua/a.lua:x / lua/b.lua:x" })

local TWO = { POINT, { "lua/b.lua", "--: Point = { z = Number }\nreturn {}" } }
expect("both listed", TWO, { types = "# why\n" .. LISTED }, {})
expect("a new one beside listed ones", { TWO[1], TWO[2], { "lua/c.lua", "--: Point = { c = Number }\nreturn {}" } }, { types = LISTED }, { "lua/c.lua:Point / lua/a.lua:Point" })
expect("an entry for what is there once", { POINT }, { types = "lua/a.lua: Point\n" }, { "data/conventions/repeated_types.txt:Point" })
expect("an entry for what isn't there", TWO, { types = LISTED .. "lua/d.lua: Point\nlua/b.lua: Gone\n" }, { "data/conventions/repeated_types.txt:Point", "data/conventions/repeated_types.txt:Gone" })
expect("an entry that is there twice", TWO, { types = LISTED .. "lua/b.lua: Point\n" }, { "data/conventions/repeated_types.txt:Point" })
expect("a line that is no entry", TWO, { types = LISTED .. "Point\n" }, { "data/conventions/repeated_types.txt:Point" })
expect("a listed member, of one type only", { POINT, { "lua/b.lua", "--: Space = { x = Number }\n--: Other = { x = Number }\nreturn {}" } }, { members = "lua/a.lua Point: x\nlua/b.lua Space: x\n" },
	{ "lua/b.lua:x / lua/a.lua:x" })
expect("a listed member beside one of the same type that isn't", { POINT, { "lua/b.lua", "--: Space = { x = Number, y = Number }\nreturn {}" } }, { members = "lua/a.lua Point: x y\nlua/b.lua Space: x\n" },
	{ "lua/b.lua:y / lua/a.lua:y" })

-- What check.lua holds to the convention about functions. name, sources, the text of the list, and what is reported
local new_checker = require("annotated_lua.checker")
local FUNCTION_LIST, INTERFACE_LIST, LOAD_LIST = "data/conventions/undeclared_functions.txt", "data/conventions/undeclared_interfaces.txt", "data/conventions/loaded_implementations.txt"
local function expect_functions(name, sources, list, wanted, wanted_list)
	tests = tests + 1
	local paths = {}
	for path in pairs(sources) do paths[#paths + 1] = path end
	table.sort(paths)
	local function read(path) return path == FUNCTION_LIST and list or sources[path] end
	local check = new_checker(data, outside.names, paths, read)
	for _, path in ipairs(paths) do check(path) end
	local errors, lists = conventions.check(repository.conventions, { ["function"] = check.convention_declarations()["function"] }, read)
	local found = {}
	for index, one in ipairs(errors) do found[index] = one.file .. ":" .. read(one.file):sub(one.from, one.to) .. (one.file == FUNCTION_LIST and "" or " " .. (one.message:match("add %-%-: .*") or "?")) end
	local got, expected = table.concat(found, "\n"), table.concat(wanted, "\n")
	if got ~= expected or wanted_list and lists[FUNCTION_LIST] ~= wanted_list then
		failures = failures + 1
		outside.print("FAIL " .. name .. "\n  expected: " .. expected .. "\n  got: " .. got .. "\n  list: " .. lists[FUNCTION_LIST])
	end
end
local TAKE = { ["lua/a.lua"] = "local P = {}\nfunction P.take(count)\n\t--: is(count, Number)\n\treturn count\nend\nfunction P.drop()\n\t--: returns()\nend\nreturn P" }
expect_functions("a new function without declared results", TAKE, "", { "lua/a.lua:P.take add --: returns(...)" })
expect_functions("a listed function", TAKE, "# why\nlua/a.lua: P.take\n", {}, "# why\nlua/a.lua: P.take\n")
expect_functions("a listed function in another file", TAKE, "lua/b.lua: P.take\n", { "lua/a.lua:P.take add --: returns(...)", FUNCTION_LIST .. ":P.take" })
expect_functions("a listed function that is declared by now", TAKE, "lua/a.lua: P.take P.drop\n", { FUNCTION_LIST .. ":P.drop" }, "lua/a.lua: P.take\n")
expect_functions("a listed function without a name", { ["lua/a.lua"] = "return function() return 1 end" }, "lua/a.lua: return\n", {})

-- What check.lua holds to the conventions about interfaces and about loaded implementations. name, sources, the text of the lists of undeclared interfaces and of loaded implementations, and what is reported
local function expect_interfaces(name, sources, interface_list, load_list, wanted)
	tests = tests + 1
	local paths = {}
	for path in pairs(sources) do paths[#paths + 1] = path end
	table.sort(paths)
	local function read(path) return path == INTERFACE_LIST and interface_list or path == LOAD_LIST and load_list or sources[path] end
	local check = new_checker(data, outside.names, paths, read)
	for _, path in ipairs(paths) do check(path) end
	assert(not check.errors()[1], check.errors()[1] and check.errors()[1].message)
	local declarations, found = check.convention_declarations(), {}
	for index, one in ipairs((conventions.check(repository.conventions, { undeclared_interface = declarations.undeclared_interface, loaded_implementation = declarations.loaded_implementation }, read))) do found[index] = one.file .. ":" .. read(one.file):sub(one.from, one.to) end
	report_test_case_if_lines_differ(name, found, wanted)
end
local IMPLEMENTATION = "local clocks = require(\"clock\")\nlocal clock = { get_time = function() end } --: is(clock, clocks.Clock)\nreturn clock"
local UNDECLARED = { ["lua/clock.lua"] = "--: Clock = { get_time = Function({}, {}) }\nreturn {}", ["lua/system_clock.lua"] = IMPLEMENTATION }
expect_interfaces("a new type with functions", UNDECLARED, "", "", { "lua/clock.lua:{ get_time = Function({}, {}) }" })
expect_interfaces("a listed type with functions", UNDECLARED, "lua/clock.lua: Clock\n", "", {})
local DECLARED = { ["lua/clock.lua"] = "local Clock = {} --: is_interface(Clock)\nfunction Clock.get_time()\n\t--: returns()\nend\nreturn { Clock = Clock }", ["lua/system_clock.lua"] = IMPLEMENTATION,
	["lua/page.lua"] = 'return require("system_clock")', ["lua/pdog/startup/main.lua"] = 'return require("system_clock")' }
expect_interfaces("only the composition root loads an implementation", DECLARED, "", "", { 'lua/page.lua:require("system_clock")' })
expect_interfaces("a listed type that is declared as an interface by now", DECLARED, "lua/clock.lua: Clock\n", "lua/page.lua: lua/system_clock.lua\n", { INTERFACE_LIST .. ":Clock" })
expect_interfaces("a listed implementation that isn't loaded by now", DECLARED, "", "lua/page.lua: lua/system_clock.lua lua/clock.lua\n", { LOAD_LIST .. ":lua/clock.lua" })

-- One of another sort, which only looks at the name.
expect("names that say too little", { { "lua/a.lua", "--: Size = { x = Number, w = Number }\nreturn {}" } }, {}, { "lua/a.lua:w" },
	{ { id = "short", each = "member", refuse = function(member) return member.name == "w" end, instead = "width" } })

outside.print(("conventions: %d tests, %d failures"):format(tests, failures))
return failures == 0
