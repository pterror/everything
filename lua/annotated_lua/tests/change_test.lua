-- change_test.lua: what change.lua changes, leaves and says in files in memory.
local outside = ...
local tests, failures = 0, 0

-- No module can be loaded after `cache` was called.
local program = outside.load(outside.directory .. "change.lua")
local loaded = {}
for _, name in ipairs({ "check.lua", "check_names.lua" }) do loaded[outside.directory .. name] = outside.load(outside.directory .. name) end
require("annotated_lua.checker")
require("annotated_lua.conventions")
require("annotated_lua.workers")
require("annotated_lua.in_order")
require("annotated_lua.errors")
require("annotated_lua.typed")
require("annotated_lua.listed")
require("annotated_lua.declared")
require("annotated_lua.signatures_below")
require("annotated_lua.names")
require("annotated_lua.form.carry")
require("annotated_lua.form.changes")
require("annotated_lua.form.handing")
require("annotated_lua.form.list_edits")
require("annotated_lua.form.unneeded")
require("annotated_lua.form.meaning")
require("annotated_lua.form.old_names")
require("annotated_lua.form.rewrite")
require("annotated_lua.form.same")
require("annotated_lua.form.saving")
require("annotated_lua.form.move_declarations")
require("annotated_lua.form.move_declarations_out_of_function")
require("annotated_lua.file_moves")
require("annotated_lua.source_file")
require("annotated_lua.syntax")
require("pdog.conventions")
require("annotated_lua.vocabulary_check")
require("pdog.vocabulary")
local add_changed_file_differences = require("annotated_lua.tests.changed_file_differences")
local cache = outside.cache()

local LISTS = { ["data/conventions/repeated_types.txt"] = "", ["data/conventions/repeated_members.txt"] = "", ["data/conventions/undeclared_functions.txt"] = "", ["data/conventions/undeclared_interfaces.txt"] = "", ["data/conventions/loaded_implementations.txt"] = "", ["data/conventions/paths_following_vocabulary.txt"] = "" }

-- Runs change.lua on these sources. how: { arguments, fails_at?, stops_at?, path_left_out_of_input? }: the file that can't be written, at which the program is stopped, or that
-- is on the disk but not on the standard input. Gives the sources afterwards, what was printed and whether it succeeded.
local function run(sources, change, how)
	local paths, printed, disk_files = {}, {}, {}
	for path, source in pairs(sources) do
		disk_files[path] = source
		if path ~= ".change-unfinished" and path ~= (how and how.path_left_out_of_input) then paths[#paths + 1] = path end
	end
	for path, text in pairs(LISTS) do disk_files[path] = disk_files[path] or text end
	table.sort(paths)
	local arguments = { "change" }
	for _, argument in ipairs(how and how.arguments or { "--write" }) do arguments[#arguments + 1] = argument end
	local function print_line(text) printed[#printed + 1] = text end
	local function replace(path, text)
		if how and how.fails_at == path and text ~= sources[path] then return nil, "no space" end
		if how and how.stops_at == path then error("stopped") end
		disk_files[path] = text
		return true
	end
	local disk = {
		read_file = function(path) return disk_files[path] end,
		status = function(path) return disk_files[path] and { permission_bits = 420 } or nil end,
		replace_file = replace, replace_file_without_sync = replace, set_permissions = function() return true end,
		remove_file_or_link = function(path) disk_files[path] = nil end,
		-- Folders are only there as far as files are in them.
		create_directory = function() return true end, remove_empty_directory = function() return false end,
		list_directory = function(folder_path)
			local folder_prefix, entries, is_added = (folder_path .. "/"):gsub("^%./", ""), {}, {}
			for path in pairs(disk_files) do
				if path:sub(1, #folder_prefix) == folder_prefix then
					local name, separator = path:sub(#folder_prefix + 1):match("^([^/]+)(/?)")
					if name and not is_added[name] then
						is_added[name] = true
						entries[#entries + 1] = { name = name, file_type = separator == "/" and "dir" or "file" }
					end
				end
			end
			return entries
		end,
	}
	-- A made-up disk that isn't like the real one would hide that nothing can be saved.
	local real = outside.programs().files
	for name in pairs(disk) do assert(real[name], "no disk has " .. name) end
	assert(real.status(outside.programs().root).permission_bits, "no status has permission_bits")
	local has_ended, is_good = pcall(program, setmetatable({
		arguments = arguments, input = function() return table.concat(paths, "\0") .. "\0" end,
		read = function(path) return path == "change" and change or disk_files[path] or outside.read(path) end,
		print = print_line, print_error = print_line, cache = function() return cache end,
		load = function(path) return loaded[path] end,
		programs = function() return { files = disk } end,
	}, { __index = outside }))
	if not has_ended then print_line(tostring(is_good)) end
	local after = {}
	for path, text in pairs(disk_files) do
		if text ~= (sources[path] or LISTS[path]) then after[path] = text end
	end
	return after, table.concat(printed, "\n"), is_good, disk_files
end

-- expected: { [path] = new source }: each file that is changed. says: parts of what is printed
local function expect(name, sources, change, expected, says, how)
	tests = tests + 1
	local after, printed, _, after_files = run(sources, change, how)
	if outside.arguments[1] and name:find(outside.arguments[1], 1, true) then
		outside.print("== " .. name); outside.print(printed)
		for path, text in pairs(after) do outside.print("-- " .. path); outside.print(text) end
	end
	local problems = {}
	local all = {}
	-- how.removed: the files that are to be gone
	local is_gone = {}
	for _, path in ipairs(how and how.removed or {}) do
		is_gone[path] = true
		if after_files[path] then problems[#problems + 1] = path .. " is still there" end
	end
	for path in pairs(sources) do
		if not after_files[path] and not is_gone[path] and path ~= ".change-unfinished" then problems[#problems + 1] = path .. " is gone" end
	end
	for path in pairs(after) do all[path] = true end
	for path in pairs(expected) do all[path] = true end
	add_changed_file_differences(problems, all, after, expected)
	for _, one in ipairs(says or {}) do
		if not printed:find(one, 1, true) then problems[#problems + 1] = "not printed: " .. one end
	end
	if problems[1] then
		failures = failures + 1
		outside.print("FAIL " .. name .. "\n" .. table.concat(problems, "\n") .. "\n  printed:\n" .. printed)
	end
end
-- One step, one untyped file without modules
local function one(name, source, step, expected, says)
	expect(name, { ["lua/a.lua"] = source }, "return { steps = { { " .. step .. " } } }", expected and { ["lua/a.lua"] = expected } or {}, says)
end

local function body(text) return "local function run(f, g, h, a, b)\n\t--: is(f, Function({ Rest(Number) }, { Number })); is(g, Function({ Rest(Number) }, { Number })); is(h, Function({}, { Number, Number })); is(a, Number); is(b, Number)\n" .. text .. "\nend\nreturn { run = run }\n" end

one("nested places change together", body("\treturn f(f(a, 1), 2)"), 'find = "f($x, $y)", write = "g($y, $x)"', body("\treturn g(2, g(1, a))"))
one("what stays keeps its layout and comments", body("\treturn f(\n\t\ta, -- first\n\t\tb\n\t)"), 'find = "f($$all)", write = "g($$all)"', body("\treturn g(\n\t\ta, -- first\n\t\tb\n\t)"))
one("a comment isn't lost", body("\treturn f(a, -- first\n\t\tb)"), 'find = "f($x, $y)", write = "g($y, $x)"', nil, { "a comment in it would be gone" })
one("an empty sequence takes its comma along", body("\treturn f(a)"), 'find = "f($x, $$rest)", write = "g($$rest, $x, 1, $$rest)"', body("\treturn g(a, 1)"))
one("parentheses where they are needed", body("\treturn f(a + 1, b) ^ 2"), 'find = "f($x, $y)", write = "$x * $y"', body("\treturn ((a + 1) * b) ^ 2"))
one("no parentheses where they aren't", body("\treturn f(a * 2, b) + 1"), 'find = "f($x, $y)", write = "$x + $y"', body("\treturn a * 2 + b + 1"))
one("a call that gives several values goes on to give one", body("\treturn f(h(), a)"), 'find = "f($x, $y)", write = "g($y, $x)"', body("\treturn g(a, (h()))"))
one("no call runs twice", body("\treturn f(h(), a)"), 'find = "f($x, $y)", write = "$x + $x + $y"', nil, { "a call in $x would run more than once" })
one("no call goes silently", body("\treturn f(a, h())"), 'find = "f($x, $y)", write = "g($x)"', nil, { "a call in $y would be gone" })
one("a name doesn't become another variable", body("\tlocal c = a\n\tlocal d = b\n\treturn c + d"), 'find = "local c = $x local d = $y", write = "local b = $x local d = $y"', nil, { "would be another variable there" })
one("statements in any block", body("\tif a > b then\n\t\tlocal c = nil\n\t\tc = a\n\t\treturn c\n\tend\n\treturn b"), 'find = "local $v = nil $v = $x", write = "local $v = $x"', body("\tif a > b then\n\t\tlocal c = a\n\t\treturn c\n\tend\n\treturn b"))
one("a statement is removed with its line", body("\tf(a)\n\treturn b"), 'find = "f($$_)", write = ""', body("\treturn b"))
one("several lines get the indentation", body("\tif a > b then\n\t\tf(a, b)\n\tend\n\treturn b"), 'find = "f($x, $y)", write = "local c = $x\\nf(c, $y)"', body("\tif a > b then\n\t\tlocal c = a\n\t\tf(c, b)\n\tend\n\treturn b"))
one("the same program", body("\tlocal c, d = 1, 2\n\treturn c + d"), 'find = "local $v, $w = $x, $y", write = "local $v = $x\\nlocal $w = $y", same_program = true', body("\tlocal c = 1\n\tlocal d = 2\n\treturn c + d"))
one("another program", body("\tlocal c, d = 1, 2\n\treturn c + d"), 'find = "$x + $y", write = "$y + $x", same_program = true', nil, { "it would be another program" })
one("the value of a declaration can have places in it", body("\tlocal c, d = f(function()\n\t\tlocal e, i = 1, 2\n\t\treturn e + i\n\tend), 2\n\treturn c + d"):gsub("Function%({ Rest%(Number%) }, { Number }%)%); is%(g", "Function({ Function({}, { Number }) }, { Number })); is(g"),
	'find = "local $v, $w = $x, $y", write = "local $v = $x\\nlocal $w = $y"', (body("\tlocal c = f(function()\n\t\tlocal e = 1\n\t\tlocal i = 2\n\t\treturn e + i\n\tend)\n\tlocal d = 2\n\treturn c + d"):gsub("Function%({ Rest%(Number%) }, { Number }%)%); is%(g", "Function({ Function({}, { Number }) }, { Number })); is(g")))
one("a global is that and no local of its name", "local function run(tostring, a)\n\t--: is(tostring, Function({ Number }, { String })); is(a, Number)\n\t--: returns(String)\n\treturn tostring(a)\nend\nlocal function other(a)\n\t--: is(a, Number)\n\t--: returns(String)\n\treturn tostring(a)\nend\nreturn { run = run, other = other }\n",
	'find = "tostring($x)", write = "(\\"\\" .. $x)"', "local function run(tostring, a)\n\t--: is(tostring, Function({ Number }, { String })); is(a, Number)\n\t--: returns(String)\n\treturn tostring(a)\nend\nlocal function other(a)\n\t--: is(a, Number)\n\t--: returns(String)\n\treturn (\"\" .. a)\nend\nreturn { run = run, other = other }\n")
one("nothing is found without a condition", body("\treturn a"), 'find = "$x", write = "b"', nil, { "'where' has to say which" })
one("a name that no fact has", body("\treturn a"), 'find = "f($x)", where = "knd($x) == Call", write = "$x"', nil, { "is called 'knd'" })
one("an open question that decides nothing", body("\treturn a"), 'find = "$x", where = [[text($x) == "a" and (wants($x, Number) or not wants($x, Number)) and kind($x) == String]], write = "b"', nil, { "0 places in 0 files, 0 left to look at" })
expect("nothing is written if a Lua file isn't on the standard input", { ["lua/a.lua"] = "local M = {}\nreturn M\n", ["lua/b.lua"] = "local M = {}\nreturn M\n" },
	'return { steps = { { find = "local M = {}", write = "local Module = {}" } } }', {}, { "Missing: 1, such as lua/b.lua" }, { arguments = { "--write" }, path_left_out_of_input = "lua/b.lua" })
-- What still has an old name. left: the texts of the places that are to be listed, each once
local function leaves(name, sources, change, listed, left, how_many, more_arguments)
	local printed = select(2, run(sources, change, { arguments = { "--list", listed, unpack(more_arguments or {}) } }))
	tests = tests + 1
	local problems, count = {}, 0
	for line in printed:gmatch("[^\n]+") do count = count + (line:find("^  ") and 1 or 0) end
	for _, one in ipairs(left) do if not printed:find(one, 1, true) then problems[#problems + 1] = "not listed: " .. one end end
	if count ~= (how_many or #left) then problems[#problems + 1] = ("%d listed, and not %d"):format(count, how_many or #left) end
	if (listed == "text") ~= (printed:find("not finished", 1, true) ~= nil) and #left > 0 and listed == "text" then problems[#problems + 1] = "it looks finished" end
	if problems[1] then
		failures = failures + 1
		outside.print("FAIL " .. name .. "\n" .. table.concat(problems, "\n") .. "\n  printed:\n" .. printed)
	end
end
local rows = {
	["lua/a.lua"] = "-- rows_now: what is shown\nlocal M = {}\nfunction M.show(list)\n\tlocal rows_now = list.rows_now\n\treturn { rows_now = rows_now, [\"rows_now\"] = 1 }\nend\nfunction M:rows_now() return self:rows_now() end\nreturn M\n",
	["lua/types.lua"] = "return { { name = \"rows_now\" }, \"say\\nrows_now\", [[x.rows_now.y]], 'a rows_now, b' }\n",
	["lua/broken.lua"] = "local = rows_now\n", ["bin/lua/foreign.lua"] = "return rows_now\n",
	["docs/a.md"] = "It has `rows_now`.\n", ["data/a.json"] = "{\"rows_now\": 1}\n", ["page/a.js"] = "value.rows_now = row['rows_now']\n", ["data/b.bin"] = "\0rows_now\0",
	["docs/longer.md"] = "rowsNow, set_rows_now, rows-now, ROWS_NOW, arrows_nowhere\n",
}
local literal = 'return { steps = { { find = "$list.rows_now", write = "$list.rows_shown" } } }'
leaves("a name that is written out is looked for everywhere", rows, literal, "text",
	{ "lua/a.lua:1", "lua/a.lua:4", "lua/a.lua:5", "lua/a.lua:7", "lua/types.lua:1", "lua/broken.lua:1", "bin/lua/foreign.lua:1", "docs/a.md:1", "data/a.json:1", "page/a.js:1", "data/b.bin:1" }, 17)
leaves("and what only is like it", rows, literal, "similar", { "rowsNow", "set_rows_now", "rows-now", "ROWS_NOW" })
leaves("a name that a condition says", rows, [[return { steps = { { find = "$list.$name", where = "text($name) == 'rows_now'", write = "$list.rows_shown" } } }]], "text", { "data/a.json:1", "lua/types.lua:1" }, 17)
leaves("a name that only the places tell", rows, [[return { steps = { { find = "$list.$name", where = "text($name):find('_now$') ~= nil", with = { ["$New"] = "text($name):gsub('_now$', '_shown')" }, write = "$list.$New" } } }]],
	"text", { "data/a.json:1", "lua/types.lua:1" }, 17)
leaves("also outside of the folders that are changed", rows, literal, "text", { "data/a.json:1", "lua/a.lua:4", "lua/types.lua:1" }, 19, { "--in", "docs" })
leaves("a string that becomes another one", { ["lua/a.lua"] = "return { is = \"was_read\", 1 }\n", ["lua/b.lua"] = "return function(a) return a.is == \"was_read\", { was_read = 1 } end\n", ["page/a.js"] = "a.is === 'was_read'\n" },
	[[return { steps = { { find = "{ $$a, is = 'was_read', $$b }", write = "{ $$a, is = 'was_seen', $$b }" } } }]], "text", { "lua/b.lua:1", "page/a.js:1" }, 3)
leaves("a string that becomes something else", { ["lua/a.lua"] = "return { side = \"left\" }\n", ["lua/b.lua"] = "-- what is left\nreturn function(a) return a.side == [[left]] end\n", ["data/a.json"] = "{\"side\": \"left\"}\n" },
	[[return { steps = { { find = "{ side = 'left' }", write = "{ side = 1 }" } } }]], "text", { "lua/b.lua:2", "data/a.json:1" })
leaves("a function of the language that is passed on", { ["lua/a.lua"] = "-- type\nlocal M = {}\nfunction M.b(a, map) return type(a), map(a, type), a.type, { type = 1 } end\nreturn M\n" },
	[[return { steps = { { find = "type($x)", write = "$x" } } }]], "text", { "lua/a.lua:3" })
leaves("two names that change at once", { ["lua/a.lua"] = "return function(a) return a.rows_now.keys_now end\n", ["docs/a.md"] = "rows_now and keys_now\n" },
	[[return { steps = { { find = "$a.$one.$two", where = "text($one):find('_now$') ~= nil", with = { ["$New"] = "text($one) .. text($two)" }, write = "$a.$New" } } }]], "text", { "docs/a.md:1" }, 2)
leaves("a name beside signs that aren't ASCII", { ["lua/a.lua"] = "return function(a) return a.rows_now end\n", ["docs/a.md"] = "“rows_now”—rows_now…\n", ["data/b.bin"] = "\0\141rows_now\200" }, literal, "text", { "docs/a.md:1", "data/b.bin:1" }, 3)
leaves("a string with signs that are escaped", { ["lua/a.lua"] = "return function(a) return a('it\\'s \"x\"') end\n", ["lua/b.lua"] = "return \"it's \\\"x\\\"\"\n" },
	"return { steps = { { find = [[$a('it\\'s \"x\"')]], write = \"$a('other')\" } } }", "text", { "lua/b.lua:1" })
leaves("a field that goes while a local stays", { ["lua/a.lua"] = "return function(rows_now) return { rows_now = rows_now } end\n" }, 'return { steps = { { find = "{ rows_now = rows_now }", write = "{ rows_shown = rows_now }" } } }',
	"text", { "lua/a.lua:1" }, 2)
leaves("a name that another step writes", { ["lua/a.lua"] = "return function(a) return a.rows_now, a.other end\n" },
	'return { steps = { { find = "$a.rows_now", write = "$a.rows_shown" }, { find = "$a.other", write = "$a.rows_now" } } }', "text", { "which the change writes", "lua/a.lua:1" }, 1)
expect("two steps that change the same text alike", { ["lua/a.lua"] = "--: Rows = { rows_now = Number }\nlocal M = {}\nreturn M\n" },
	'return { steps = { { find = "{ rows_now = $type }", write = "{ rows_shown = $type }" }, { find = "--: $Name = { rows_now = $type }", write = "--: $Name = { rows_shown = $type }" } } }',
	{ ["lua/a.lua"] = "--: Rows = { rows_shown = Number }\nlocal M = {}\nreturn M\n" }, { "change: 2 places in 1 files, 0 left to look at, 0 other uses, 0 old names left" })
expect("two steps that change it differently", { ["lua/a.lua"] = "--: Rows = { rows_now = Number }\nlocal M = {}\nreturn M\n" },
	'return { steps = { { find = "{ rows_now = $type }", write = "{ rows_shown = $type }" }, { find = "--: $Name = { rows_now = $type }", write = "--: $Name = { rows_then = $type }" } } }',
	{ ["lua/a.lua"] = "--: Rows = { rows_then = Number }\nlocal M = {}\nreturn M\n" }, { "not finished", "another place of the change replaces the same text" })
expect("a method stays one", { ["lua/a.lua"] = "local M = {}\nfunction M:rows_now()\n\t--: returns(Number)\n\treturn 1\nend\nreturn M\n" }, 'return { steps = { { find = "$list.rows_now", write = "$list.rows_shown" } } }',
	{ ["lua/a.lua"] = "local M = {}\nfunction M:rows_shown()\n\t--: returns(Number)\n\treturn 1\nend\nreturn M\n" })
local stated = "--: Small = { size = Number }\n--: Large = { size = String }; Other = { size = Boolean }\nlocal one = { size = 1 } --: is(one, Small)\nreturn { one = one }\n"
one("one of several things that are stated", stated, 'find = "--: Large = $type", write = "--: Large = $type\\n--: Huge = { bytes = Number }"', (stated:gsub("String };", "String }\n--: Huge = { bytes = Number };")))
one("something stated goes", stated, 'find = "--: Large = $type", write = ""', (stated:gsub("Large = { size = String }; ", "")))
one("the last thing stated goes", stated, 'find = "--: Other = $type", write = ""', (stated:gsub("; Other = { size = Boolean }", "")))
one("what is stated and still needed stays", stated, 'find = "--: Small = $type", write = ""', nil, { "'Small' would be another variable there" })
one("the line goes with it", "--: Small = { size = Number }\n\treturn {}\n", 'find = "--: Small = $type", write = ""', "\treturn {}\n")
one("what is declared keeps its name", "--: Side = OneOf(\"left\")\nlocal M = {}\nfunction M.run() return 1 end\nreturn M\n", 'find = "local $module = {}", write = [[local $module = { Left = "left" } --: is($module.Left, Side)]]',
	"--: Side = OneOf(\"left\")\nlocal M = { Left = \"left\" } --: is(M.Left, Side)\nfunction M.run() return 1 end\nreturn M\n")
one("each copy is the same variable", body("\tf(b)\n\treturn a"), 'find = "f($x)", write = "f($x)\\ndo\\n\\tlocal b = 1\\n\\tf(b, $x)\\nend"', nil, { "'b' would be another variable there" })
one("a global that is written is that", body("\tlocal tostring = a\n\treturn f(tostring, b)"), 'find = "f($x, $y)", write = "#tostring($x)"', nil, { "'tostring' would be another variable there" })
one("a step that finds nothing", body("\treturn a"), 'find = "f($x)", write = "$x"', nil, { "step 1 has no place" })
one("steps don't get in each other's way silently", body("\treturn f(a, 1)"), 'find = "f($x, 1)", write = "g($x)" }, { find = "$n", where = [[value($n) == 1 and kind($n) == Number]], write = "2"', body("\treturn g(a)"), { "another place of the change replaces the same text" })

-- The layout of what a change doesn't touch
local listed = "--: Changes = {\n--:   changed_rows = List(Number),\n--:   -- by name\n--:   removed_keys = List(String),\n--: }\nreturn {\n\tone = 1, two = 2,\n\n\tthree = {\n\t\t3, -- of them\n\t\t4,\n\t},\n}\n"
local function in_listed(name, step, old, new) one(name, listed, step, (listed:gsub(old:gsub("%p", "%%%0"), (new:gsub("%%", "%%%%")), 1))) end
in_listed("the first field of a type over several lines", 'find = "{ $$before, changed_rows = $type, $$after }", write = "{ $$before, altered_rows = $type, $$after }"', "changed_rows", "altered_rows")
in_listed("its last field", 'find = "{ $$before, removed_keys = $type, $$after }", write = "{ $$before, removed_names = $type, $$after }"', "removed_keys", "removed_names")
in_listed("a field that is added to it", 'find = "--: Changes = { $$fields }", write = "--: Changes = { $$fields, count = Number }"', "List(String),", "List(String),\n--:   count = Number,")
in_listed("a field that is added first", 'find = "--: Changes = { $$fields }", write = "--: Changes = { count = Number, $$fields }"', "changed_rows", "count = Number,\n--:   changed_rows")
in_listed("a field that goes", 'find = "{ $$before, changed_rows = $type, $$after }", write = "{ $$before, $$after }"', "changed_rows = List(Number),\n--:   ", "")
in_listed("an item in a line that goes", 'find = "{ $$before, two = $_, $$after }", write = "{ $$before, $$after }"', " two = 2,", "")
in_listed("an item at the start that goes", 'find = "{ $$before, one = $_, $$after }", write = "{ $$before, $$after }"', "one = 1, ", "")
one("an item before the end that goes", "return {\n\t1, -- one\n\t2,\n\t3,\n}\n", 'find = "{ $$before, 3 }", write = "{ $$before }"', "return {\n\t1, -- one\n\t2,\n}\n")
one("a comment beside an item that goes", "return {\n\t1,\n\t2, -- two\n\t3,\n}\n", 'find = "{ $$before, 2, $$after }", write = "{ $$before, $$after }"', nil, { "a comment in it would be gone" })
in_listed("an item whose value is another one", 'find = "{ $$before, two = $_, $$after }", write = "{ $$before, two = 3, $$after }"', "two = 2", "two = 3")
one("all items of a table that go", "return {\n\tone = 1,\n}\n", 'find = "{ one = 1 }", write = "{}"', "return {}\n")
one("a table that goes around its items", "return {\n\tone,\n}\n", 'find = "{ $x }", write = "$x"', "return one\n")
one("words don't grow together", body("\treturn { not(a), -(-b) }"), 'find = "not ($x)", write = "not $x" }, { find = "-(-$x)", write = "- -$x"', body("\treturn { not a, - -b }"))
one("an operator that becomes a comma", body("\treturn a + b"), 'find = "$x + $y", write = "f($x, $y)"', body("\treturn f(a, b)"))
one("a call around a value", body("\tlocal c = a\n\treturn c"), 'find = "local $c = $x", write = "local $c = f($x)"', body("\tlocal c = f(a)\n\treturn c"))
one("an argument more", body("\treturn f(\n\t\ta\n\t)"), 'find = "f($x)", write = "f($x, b)"', body("\treturn f(\n\t\ta, b\n\t)"))

-- What names and types mean
local shapes = "--: Circle = { size = Number, name = String }\n--: Square = { size = Number, sides = Number }\nlocal M = {}\nfunction M.area(shape, factor)\n\t--: is(shape, Circle); is(factor, Number)\n\t--: returns(Number)\n\treturn shape.size * factor\nend\nreturn M\n"
local user = "local other = require(\"shapes\")\nlocal function sum(circle, square)\n\t--: is(circle, other.Circle); is(square, other.Square)\n\t--: returns(Number)\n\treturn circle.size + square.size\nend\nlocal made = { size = 1, name = \"size\" } --: is(made, other.Circle)\nreturn { total = sum(made, { size = 2, sides = 4 }) }\n"
expect("a field of one type and not of another", { ["lua/shapes.lua"] = shapes, ["lua/user.lua"] = user },
	'return { modules = { shapes = "shapes" }, steps = { { find = "$name", where = "refers_to($name, shapes.Circle.size)", write = "radius" } } }',
	{ ["lua/shapes.lua"] = shapes:gsub("Circle = { size", "Circle = { radius"):gsub("shape%.size", "shape.radius"), ["lua/user.lua"] = user:gsub("circle%.size", "circle.radius"):gsub("made = { size", "made = { radius") },
	{ "'size' as a whole string", "not finished: 4 places in 2 files, 0 left to look at, 0 other uses, 1 old names left, 3 as something else, 0 new errors, saved", "for something else" })
expect("an error keeps all files as they were", { ["lua/shapes.lua"] = shapes, ["lua/user.lua"] = user },
	'return { modules = { shapes = "shapes" }, steps = { { find = "$o.$name", where = "refers_to($name, shapes.Circle.size)", write = "$o.radius" } } }', {},
	{ "no field 'radius' on type Circle", "nothing written", "2 other uses" })
expect("all files or none", { ["lua/shapes.lua"] = shapes, ["lua/user.lua"] = user },
	'return { modules = { shapes = "shapes" }, steps = { { find = "$name", where = "refers_to($name, shapes.Circle.size)", write = "radius" } } }', {}, { "no space", "nothing written" }, { arguments = { "--write" }, fails_at = "lua/user.lua" })
do
	local sources = { ["lua/shapes.lua"] = shapes, ["lua/user.lua"] = user }
	local change = 'return { modules = { shapes = "shapes" }, steps = { { find = "$name", where = "refers_to($name, shapes.Circle.size)", write = "radius" } } }'
	local stopped = run(sources, change, { arguments = { "--write" }, stops_at = "lua/user.lua" })
	local left, whole = { ["lua/shapes.lua"] = stopped["lua/shapes.lua"], ["lua/user.lua"] = user, [".change-unfinished"] = stopped[".change-unfinished"] }, run(sources, change)
	expect("what was stopped while it was saved is finished", left, change, { ["lua/user.lua"] = whole["lua/user.lua"] }, { "its 2 files are saved now", "0 places" }, { arguments = {} })
	left["lua/user.lua"] = user .. "-- more\n"
	expect("but not over what somebody wrote since", left, change, {}, { "lua/user.lua was changed since" }, { arguments = {} })
end
expect("a module that is called as a condition", { ["lua/path.lua"] = "return {}\n" }, 'return { modules = { path = "path" }, steps = { { find = "path.a", write = "path.b" } } }', {}, { "'path' is a condition" })
one("several items of one table", body("\treturn #{ one = f(a), two = b, three = f(b) }"), 'find = "{ $$before, $name = f($x), $$after }", write = "{ $$before, $name = g($x), $$after }"', body("\treturn #{ one = g(a), two = b, three = g(b) }"))
one("several arguments of one call", body("\treturn f(1, a, 1)"), 'find = "f($$before, 1, $$after)", write = "f($$before, 2, $$after)"', body("\treturn f(2, a, 2)"))
one("one place, however it fits", body("\treturn f(1, a, 1)"), 'find = "f($$before, 1, $$after)", write = "g($$before, 1, $$after)"', body("\treturn g(1, a, 1)"), { "1 places in 1 files" })
one("only the items that the condition takes", body("\treturn #{ one = f(a), two = f(b), three = f(1) }"), 'find = "{ $$before, $name = f($x), $$after }", where = "kind($x) == Name", write = "{ $$before, $name = g($x), $$after }"', body("\treturn #{ one = g(a), two = g(b), three = f(1) }"), { "2 places in 1 files, 0 left" })
one("items that go", body("\treturn #{ one = f(a), two = b, three = f(b) }"), 'find = "{ $$before, $name = f($x), $$after }", write = "{ $$before, $$after }"', body("\treturn #{ two = b }"))
one("a function that takes more", "return { run = function(...) return ... end, other = function() return 1 end }\n", 'find = "function($$given) $$body end", write = "function($$given) $$body end"', nil, { "takes `...`", "1 left to look at" })
one("a condition that fails", body("\treturn a"), 'find = "return $x", where = "value($x).a.b", write = "$x"', nil, { "step 1 fails in lua/a.lua" })
expect("nothing is written unless asked", { ["lua/shapes.lua"] = shapes, ["lua/user.lua"] = user },
	'return { modules = { shapes = "shapes" }, steps = { { find = "$name", where = "refers_to($name, shapes.Circle.size)", write = "radius" } } }', {}, { "0 new errors, nothing written" }, { arguments = {} })
expect("a type under condition", { ["lua/shapes.lua"] = shapes, ["lua/user.lua"] = user },
	'return { modules = { shapes = "shapes" }, steps = { { find = "$o.size", where = "is($o, shapes.Square)", write = "$o.sides" } } }', { ["lua/user.lua"] = user:gsub("square%.size", "square.sides") })

local circles, holders = "--: Circle = { size = Number }\nlocal M = {}\nreturn M\n", "--: Shape = { size = Number }\nlocal M = {}\nreturn M\n"
expect("extends that only a third file says", { ["lua/circles.lua"] = circles, ["lua/holders.lua"] = holders,
	["lua/all.lua"] = "local circles = require(\"circles\")\nlocal holders = require(\"holders\")\n--: extends(circles.Circle, holders.Shape)\nreturn {}\n",
	["lua/a.lua"] = "local circles = require(\"circles\")\nreturn { size_of = function(circle)\n\t--: is(circle, circles.Circle)\n\t--: returns(Number)\n\treturn circle.size\nend }\n" },
	'return { modules = { holders = "holders" }, steps = { { find = "$o.size", where = "is($o, holders.Shape)", write = "($o.size + 0)" } } }',
	{}, { "1 places in 1 files" }, { arguments = {} })
expect("extends inside of another type", { ["lua/circles.lua"] = circles, ["lua/holders.lua"] = holders,
	["lua/all.lua"] = "local circles = require(\"circles\")\nlocal holders = require(\"holders\")\n--: extends(circles.Circle, holders.Shape)\nreturn {}\n",
	["lua/a.lua"] = "local circles = require(\"circles\")\nreturn { first = function(list)\n\t--: is(list, Optional(circles.Circle))\n\t--: returns(Optional(circles.Circle))\n\treturn list\nend, run = function(give)\n\t--: is(give, Function({}, { circles.Circle }))\n\t--: returns(circles.Circle)\n\treturn give()\nend }\n" },
	'return { modules = { holders = "holders" }, steps = { { find = "return $o", where = "is($o, Optional(holders.Shape))", write = "return ($o)" }, { find = "$give()", where = "is($give, Function({}, { holders.Shape }))", write = "($give)()" } } }',
	{}, { "2 places in 1 files", "give()" }, { arguments = {} })
local raw = "local json = require(\"json\")\nlocal function read(value)\n\t--: is(value, json.Json)\n\treturn type(value) == \"table\" and value.size or nil\nend\nreturn { read = read }\n"
local json = "--: Json = OneOf(String, Number, Map(String, Json))\nreturn {}\n"
expect("raw data and files without types are listed", { ["lua/shapes.lua"] = shapes, ["lua/json.lua"] = json, ["lua/raw.lua"] = raw, ["lua/pdog_tests/untyped.lua"] = "return function(thing) return thing.size end\n" },
	'return { modules = { shapes = "shapes" }, steps = { { find = "$name", where = "refers_to($name, shapes.Circle.size)", write = "size" } } }', {}, { "a key of", "lua/raw.lua:4", "lua/pdog_tests/untyped.lua:1", "2 left to look at" })

local areas = "--: local shapes = require(\"shapes\")\nlocal M = {}\nfunction M.of(circle)\n\t--: is(circle, shapes.Circle)\n\t--: returns(Number)\n\treturn circle.size\nend\nreturn M\n"
local calls = "local shape_list = require(\"shapes\")\nlocal area = shape_list.area\nlocal circle = { size = 1, name = \"one\" } --: is(circle, shape_list.Circle)\nreturn { first = shape_list.area(circle, 1), second = area(circle, 1), third = area }\n"
expect("a function under any name, and its module", { ["lua/shapes.lua"] = shapes, ["lua/areas.lua"] = areas, ["lua/calls.lua"] = calls },
	'return { modules = { shapes = "shapes", areas = "areas" }, steps = { { find = "shapes.area($shape, 1)", write = "areas.of($shape)" } } }',
	{ ["lua/calls.lua"] = calls:gsub("\n", "\nlocal areas = require(\"areas\")\n", 1):gsub("shape_list%.area%(circle, 1%)", "areas.of(circle)"):gsub("= area%(circle, 1%)", "= areas.of(circle)") }, { "3 other uses" })
expect("functions that use something", { ["lua/shapes.lua"] = shapes, ["lua/calls.lua"] = "local shapes = require(\"shapes\")\nlocal area = shapes.area\nlocal M = {}\nfunction M.one(circle)\n\t--: is(circle, shapes.Circle)\n\t--: returns(Number)\n\treturn area(circle, 1)\nend\nfunction M.area(number)\n\t--: is(number, Number)\n\t--: returns(Number)\n\treturn number\nend\nfunction M.other(number)\n\t--: is(number, Number)\n\t--: returns(Number)\n\treturn M.area(number)\nend\nreturn M\n" },
	'return { modules = { shapes = "shapes" }, steps = { { find = "function $name($$given) $$body end", where = "uses($$body, shapes.area)" } } }', {}, { "1 places in 1 files, 0 left", "function M.one" }, { arguments = {} })
expect("a symbol in the pattern that may be meant", { ["lua/shapes.lua"] = shapes, ["lua/pdog_tests/untyped.lua"] = "return function(given) return given.area({ size = 1 }, 1) end\n" },
	'return { modules = { shapes = "shapes" }, steps = { { find = "shapes.area($shape, 1)", write = "shapes.area($shape, 2)" } } }', {}, { "1 left to look at", "lua/pdog_tests/untyped.lua:1" })
expect("a module that isn't used any more", { ["lua/shapes.lua"] = shapes, ["lua/areas.lua"] = areas, ["lua/calls.lua"] = "local shapes = require(\"shapes\")\nreturn { area = function(circle) return shapes.area(circle, 1) end }\n" },
	'return { modules = { shapes = "shapes", areas = "areas" }, steps = { { find = "shapes.area($shape, 1)", write = "areas.of($shape)" } } }',
	{ ["lua/calls.lua"] = "local areas = require(\"areas\")\nreturn { area = function(circle) return areas.of(circle) end }\n" })
expect("a module whose name is taken", { ["lua/shapes.lua"] = shapes, ["lua/areas.lua"] = areas, ["lua/calls.lua"] = "local shapes = require(\"shapes\")\nreturn { area = function(circle, areas) return shapes.area(circle, 1) + areas end }\n" },
	'return { modules = { shapes = "shapes", areas = "areas" }, steps = { { find = "shapes.area($shape, 1)", write = "areas.of($shape)" } } }', {}, { "'areas' is something else there" })

local sides = "--: Side = OneOf(\"left\", \"right\")\nlocal M = { Left = \"left\", Right = \"right\" } --: is(M.Left, Side); is(M.Right, Side)\nreturn M\n"
local placing = "local sides = require(\"sides\")\nlocal function place(side, text)\n\t--: is(side, sides.Side); is(text, String)\n\t--: returns(Boolean)\n\treturn side == \"left\" and text == \"left\"\nend\nreturn { all = { place(\"right\", \"right\") } }\n"
expect("a text where a type is wanted", { ["lua/sides.lua"] = sides, ["lua/placing.lua"] = placing },
	'return { modules = { sides = "sides" }, steps = { { find = "$text", where = "kind($text) == String and path() ~= \'lua/sides.lua\' and wants($text, sides.Side)", with = { ["$Name"] = [[value($text):gsub("^%l", ("").upper)]] }, write = "sides.$Name" } } }',
	{ ["lua/placing.lua"] = placing:gsub('side == "left"', "side == sides.Left"):gsub('place%("right"', "place(sides.Right") }, { "2 places in 1 files, 0 left to look at" })

expect("an exception follows its declaration", { ["lua/shapes.lua"] = shapes, ["data/conventions/repeated_members.txt"] = "# those from the start\nlua/shapes.lua Circle: size\nlua/shapes.lua Square: size\n" },
	'return { modules = { shapes = "shapes" }, steps = { { find = "$name", where = "refers_to($name, shapes.Circle.size, shapes.Square.size)", write = "width" } } }',
	{ ["lua/shapes.lua"] = shapes:gsub("size", "width"), ["data/conventions/repeated_members.txt"] = "# those from the start\nlua/shapes.lua Circle: width\nlua/shapes.lua Square: width\n" })
-- What is handed down through those that call
local CLOCKS = "--: Clock = { now = Function({}, { Number }) }\nlocal M = {}\nfunction M.new(read_time)\n\t--: is(read_time, Function({}, { Number }))\n\t--: returns(Clock)\n\treturn { now = read_time }\nend\nreturn M\n"
local function handed(more) return 'return { modules = { clocks = "clocks" }, handed = { clock = { type = "clocks.Clock"' .. (more or "") .. ' } }, steps = { { find = "os.time()", write = "clock.now()" } } }' end
expect("through several functions and files, up to where it is", {
	["lua/clocks.lua"] = CLOCKS,
	["lua/deep.lua"] = "-- age(born): how old it is\nlocal M = {}\nlocal function age(born)\n\t--: is(born, Number)\n\t--: returns(Number)\n\treturn os.time() - born\nend\nfunction M.is_old(born, most)\n\t--: is(born, Number); is(most, Number)\n\t--: returns(Boolean)\n\treturn age(born) > most\nend\nreturn M\n",
	["lua/middle.lua"] = "local deep = require(\"deep\")\nreturn function()\n\t--: returns(Boolean)\n\treturn deep.is_old(1, 2)\nend\n",
	["lua/top.lua"] = "local clocks = require(\"clocks\")\nlocal middle = require(\"middle\")\nlocal M = {}\nfunction M.run(read_time)\n\t--: is(read_time, Function({}, { Number }))\n\t--: returns(Boolean)\n\tlocal one = clocks.new(read_time)\n\treturn middle()\nend\nreturn M\n",
}, handed(), {
	["lua/deep.lua"] = "-- age(clock, born): how old it is\nlocal clocks = require(\"clocks\")\nlocal M = {}\nlocal function age(clock, born)\n\t--: is(clock, clocks.Clock); is(born, Number)\n\t--: returns(Number)\n\treturn clock.now() - born\nend\nfunction M.is_old(clock, born, most)\n\t--: is(clock, clocks.Clock); is(born, Number); is(most, Number)\n\t--: returns(Boolean)\n\treturn age(clock, born) > most\nend\nreturn M\n",
	["lua/middle.lua"] = "local deep = require(\"deep\")\nlocal clocks = require(\"clocks\")\nreturn function(clock)\n\t--: is(clock, clocks.Clock)\n\t--: returns(Boolean)\n\treturn deep.is_old(clock, 1, 2)\nend\n",
	["lua/top.lua"] = "local clocks = require(\"clocks\")\nlocal middle = require(\"middle\")\nlocal M = {}\nfunction M.run(read_time)\n\t--: is(read_time, Function({}, { Number }))\n\t--: returns(Boolean)\n\tlocal one = clocks.new(read_time)\n\treturn middle(one)\nend\nreturn M\n",
}, { "saved" })
-- Most of these: lua/top.lua has a clock and a wide thing, and calls `a.run`. body, expected: lua/a.lua without what all have. call, expected_call: in lua/top.lua
local function carries(name, body, expected, call, expected_call, says, more)
	-- A module that nothing uses any more goes.
	local function a(text, has_clocks)
		local own, added = text:find("wide.", 1, true) and 'local wide = require("wide")\n' or "", has_clocks and 'local clocks = require("clocks")\n' or ""
		-- What is added comes after what is there, by name.
		return (body:find("wide.", 1, true) and own .. added or added .. own) .. "local M = {}\n" .. text:gsub("^\n", "") .. "return M\n"
	end
	local function top(text) return 'local clocks = require("clocks")\nlocal wide = require("wide")\nlocal a = require("a")\nlocal M = {}\nfunction M.main(sys, one)\n\t--: is(sys, wide.Wide); is(one, clocks.Clock); returns(Number)\n\treturn ' .. text .. " + sys.other\nend\nreturn M\n" end
	local sources, after = { ["lua/clocks.lua"] = CLOCKS, ["lua/wide.lua"] = "--: Wide = { ticks = Function({}, { Number }), other = Number }\nreturn {}\n", ["lua/a.lua"] = a(body), ["lua/top.lua"] = top(call) }, {}
	for path, text in pairs(more and more.sources or {}) do sources[path] = text end
	if expected then after["lua/a.lua"] = a(expected, true) end
	if expected_call then after["lua/top.lua"] = top(expected_call) end
	expect(name, sources, more and more.change or 'return { modules = { clocks = "clocks", wide = "wide" }, handed = { clock = { type = "clocks.Clock"' .. (more and more.handed or "") .. ' } }, steps = { { find = "$sys.ticks()", where = "is($sys, wide.Wide)", write = "clock.now()" }, { find = "os.time()", write = "clock.now()" } } }', after, says, more and more.how)
end
carries("functions that call each other, and what none of them needs any more", [[
local odd
local function even(sys, n)
	--: is(sys, wide.Wide); is(n, Number); returns(Number)
	return odd(n - 1, sys)
end
function odd(n, sys)
	--: is(sys, wide.Wide); is(n, Number); returns(Number)
	return n == 1 and sys.ticks() or even(sys, n - 1)
end
function M.run(sys)
	--: is(sys, wide.Wide); returns(Number)
	return even(sys, 2)
end
]], [[
local odd
local function even(clock, n)
	--: is(clock, clocks.Clock); is(n, Number); returns(Number)
	return odd(clock, n - 1)
end
function odd(clock, n)
	--: is(clock, clocks.Clock); is(n, Number); returns(Number)
	return n == 1 and clock.now() or even(clock, n - 1)
end
function M.run(clock)
	--: is(clock, clocks.Clock); returns(Number)
	return even(clock, 2)
end
]], "a.run(sys)", "a.run(one)", { "saved" })
carries("what is still needed stays, with its layout", [[
function M.run(
	sys,
	n
)
	--: is(sys, wide.Wide)
	--: is(n, Number)
	--: returns(Number)
	return sys.ticks() - n + sys.other
end
]], [[
function M.run(
	clock,
	sys,
	n
)
	--: is(clock, clocks.Clock); is(sys, wide.Wide)
	--: is(n, Number)
	--: returns(Number)
	return clock.now() - n + sys.other
end
]], "a.run(\n\t\tsys,\n\t\t1\n\t)", "a.run(\n\t\tone,\n\t\tsys,\n\t\t1\n\t)", { "saved" })
carries("a closure takes it from around it, and a place that is given for a function doesn't change", [[
local function twice(fn, sys)
	--: is(fn, Function({ wide.Wide }, { Number })); is(sys, wide.Wide); returns(Number)
	return fn(sys) + fn(sys)
end
function M.run(sys)
	--: is(sys, wide.Wide); returns(Number)
	return twice(function(s) return s.ticks() end, sys)
end
]], [[
local function twice(fn, sys)
	--: is(fn, Function({ wide.Wide }, { Number })); is(sys, wide.Wide); returns(Number)
	return fn(sys) + fn(sys)
end
function M.run(clock, sys)
	--: is(clock, clocks.Clock); is(sys, wide.Wide); returns(Number)
	return twice(function(s) return clock.now() end, sys)
end
]], "a.run(sys)", "a.run(one, sys)", { "saved" })
carries("a method, calls without parentheses and any number of arguments", [[
--: Box = { n = Number }
local Box = {}
Box.__index = Box
function Box:age()
	--: is(self, Box); returns(Number)
	return os.time() - self.n
end
local function log(text, ...)
	--: is(text, String)
	return text .. os.time(), ...
end
local function all(...) return os.time(), ... end
function M.run(n)
	--: is(n, Number); returns(Number)
	local one = setmetatable({ n = n }, Box) --: is(one, Box)
	log "x"
	all()
	all(n, 2)
	return one:age()
end
]], [[
--: Box = { n = Number }
local Box = {}
Box.__index = Box
function Box:age(clock)
	--: is(clock, clocks.Clock); is(self, Box); returns(Number)
	return clock.now() - self.n
end
local function log(clock, text, ...)
	--: is(clock, clocks.Clock); is(text, String)
	return text .. clock.now(), ...
end
local function all(clock, ...)
	--: is(clock, clocks.Clock)
	return clock.now(), ...
end
function M.run(clock, n)
	--: is(clock, clocks.Clock); is(n, Number); returns(Number)
	local one = setmetatable({ n = n }, Box) --: is(one, Box)
	log(clock, "x")
	all(clock)
	all(clock, n, 2)
	return one:age(clock)
end
]], "a.run(1)", "a.run(one, 1)", { "saved" })
carries("a field of the record that several functions take, and the local that brought what it replaces", [[
--: Options = { sys = wide.Wide, n = Number }
local function inner(o)
	--: is(o, Options); returns(Number)
	local sys, n = o.sys, o.n
	return sys.ticks() - n
end
function M.run(o)
	--: is(o, Options); returns(Number)
	return inner(o) + M.run({ sys = o.sys, n = o.n - 1 })
end
]], [[
--: Options = { clock = clocks.Clock, n = Number }
local function inner(o)
	--: is(o, Options); returns(Number)
	local n = o.n
	return o.clock.now() - n
end
function M.run(o)
	--: is(o, Options); returns(Number)
	return inner(o) + M.run({ clock = o.clock, n = o.n - 1 })
end
]], "a.run({ sys = sys, n = 1 })", "a.run({ clock = one, n = 1 })", { "saved" })
carries("a parameter where a field is asked not to be", "\n--: Options = { n = Number }\nfunction M.run(o)\n\t--: is(o, Options); returns(Number)\n\treturn os.time() - o.n\nend\n",
	"\n--: Options = { n = Number }\nfunction M.run(clock, o)\n\t--: is(clock, clocks.Clock); is(o, Options); returns(Number)\n\treturn clock.now() - o.n\nend\n", "a.run({ n = 1 })", "a.run(one, { n = 1 })", { "saved" }, { handed = ', as = "parameter"' })
local now = "function M.run(clock)\n\t--: is(clock, Number); returns(Number)\n\treturn os.time() + clock\nend\n"
carries("a name that is taken", now, nil, "a.run(1)", nil, { "'run' needs 'clock', but the name is taken there", "not finished", "nothing written" })
carries("another name, where it is", now, (now:gsub("is%(clock", "is(time_source, clocks.Clock); is(clock"):gsub("run%(clock", "run(time_source, clock"):gsub("os%.time", "time_source.now")), "a.run(1)", "a.run(one, 1)", { "saved" }, { handed = ', other_names = { "time_source" }' })
local value = "local function twice(fn)\n\t--: is(fn, Function({ Number }, { Number })); returns(Number)\n\treturn fn(1) + fn(2)\nend\nlocal function age(n)\n\t--: is(n, Number); returns(Number)\n\treturn n + os.time()\nend\nfunction M.run()\n\t--: returns(Number)\n\treturn twice(age)\nend\n"
carries("a function that is handed on as a value", value, nil, "a.run()", nil, { "'age' needs 'clock', but it is handed on as a value to 'twice'", "1 places wait for this", "not finished", "nothing written" })
carries("unless a step says how", value, (value:gsub("age%(n%)\n\t%-%-: ", "age(clock, n)\n\t--: is(clock, clocks.Clock); "):gsub("os%.time", "clock.now"):gsub("run%(%)\n", "run(clock)\n\t--: is(clock, clocks.Clock)\n"):gsub("twice%(age%)", "twice(function(n) return age(clock, n) end)")), "a.run()", "a.run(one)", { "saved" },
	{ change = 'return { modules = { clocks = "clocks" }, handed = { clock = { type = "clocks.Clock" } }, steps = { { find = "os.time()", write = "clock.now()" }, { find = "twice(age)", write = "twice(function(n) return age(clock, n) end)" } } }' })
carries("where several have it and where nothing can be handed anything", "local clocks = require(\"clocks\")\nlocal began = os.time()\nfunction M.run(first, second)\n\t--: is(first, clocks.Clock); is(second, clocks.Clock); returns(Number)\n\treturn first.now() - second.now() + os.time()\nend\n", nil, "a.run(one, one)", nil,
	{ "it's needed while the file is loaded, outside of any function", "both 'first' and 'second' are one there", "nothing written" }, { sources = { ["lua/wide.lua"] = "--: Wide = { other = Number }\nreturn {}\n" }, change = handed() })
carries("one caller that has none keeps all from being changed", "function M.run(n)\n\t--: is(n, Number); returns(Number)\n\treturn os.time() + n\nend\n", nil, "a.run(1)", nil, { "nobody is found who calls 'lonely'", "nothing written" },
	{ sources = { ["lua/other.lua"] = 'local a = require("a")\nlocal M = {}\nfunction M.lonely()\n\t--: returns(Number)\n\treturn a.run(1)\nend\nreturn M\n' } })
carries("and a file that isn't to be changed as well", "function M.run(n)\n\t--: is(n, Number); returns(Number)\n\treturn os.time() + n\nend\n", nil, "a.run(1)", nil, { "it can't be written in lua/top.lua: the file isn't one of those that --in names", "nothing written" }, { how = { arguments = { "--write", "--in", "lua/a.lua" } } })
carries("where it's in reach in a form that the change says", "local function age(n)\n\t--: is(n, Number); returns(Number)\n\treturn n + os.time()\nend\nfunction M.run(sys)\n\t--: is(sys, wide.Wide); returns(Number)\n\treturn age(sys.other)\nend\n",
	"local function age(clock, n)\n\t--: is(clock, clocks.Clock); is(n, Number); returns(Number)\n\treturn n + clock.now()\nend\nfunction M.run(sys)\n\t--: is(sys, wide.Wide); returns(Number)\n\treturn age(clocks.new(sys.ticks), sys.other)\nend\n", "a.run(sys)", nil, { "saved" },
	{ change = handed(', available = { { write = "clocks.new($sys.ticks)", where = "is($sys, wide.Wide)" } }'):gsub("modules = { ", 'modules = { wide = "wide", ') })
carries("two things at once", "function M.run(n)\n\t--: is(n, Number); returns(Number)\n\tprint(n)\n\treturn os.time()\nend\n", "function M.run(clock, sys, n)\n\t--: is(clock, clocks.Clock); is(sys, wide.Wide); is(n, Number); returns(Number)\n\tprint(n + sys.other)\n\treturn clock.now()\nend\n", "a.run(1)", "a.run(one, sys, 1)", { "saved" },
	{ change = 'return { modules = { clocks = "clocks", wide = "wide" }, handed = { clock = { type = "clocks.Clock" }, sys = { type = "wide.Wide" } }, steps = { { find = "os.time()", write = "clock.now()" }, { find = "print($x)", write = "print($x + sys.other)" } } }' })
carries("what isn't needed any more, but can't go", [[
local function age(sys)
	--: is(sys, wide.Wide); returns(Number)
	return sys.ticks()
end
local function pick(sys)
	--: is(sys, wide.Wide); returns(wide.Wide)
	return sys
end
function M.run(
	sys, -- the computer
	other
)
	--: is(sys, wide.Wide); is(other, wide.Wide); returns(Number)
	return sys.ticks() + age(pick(other))
end
]], [[
local function age(clock, sys)
	--: is(clock, clocks.Clock); is(sys, wide.Wide); returns(Number)
	return clock.now()
end
local function pick(sys)
	--: is(sys, wide.Wide); returns(wide.Wide)
	return sys
end
function M.run(
	clock,
	sys, -- the computer
	other
)
	--: is(clock, clocks.Clock); is(sys, wide.Wide); is(other, wide.Wide); returns(Number)
	return clock.now() + age(clock, pick(other))
end
]], "a.run(sys, sys)", "a.run(one, sys, sys)", { "'sys' of 'age' isn't needed any more, but can't go: something runs where it's handed over", "'sys' of 'run' isn't needed any more, but can't go: a comment beside it would be gone", "not finished" })
expect("nothing goes from a function without a known caller", { ["lua/clocks.lua"] = CLOCKS, ["lua/a.lua"] = 'local clocks = require("clocks")\nlocal M = {}\nfunction M.run(read_time, clock)\n\t--: is(read_time, Function({}, { Number })); is(clock, clocks.Clock); returns(Number)\n\treturn read_time()\nend\nreturn M\n' },
	'return { modules = { clocks = "clocks" }, handed = { clock = { type = "clocks.Clock" } }, steps = { { find = "read_time()", write = "clock.now()" } } }',
	{ ["lua/a.lua"] = 'local clocks = require("clocks")\nlocal M = {}\nfunction M.run(read_time, clock)\n\t--: is(read_time, Function({}, { Number })); is(clock, clocks.Clock); returns(Number)\n\treturn clock.now()\nend\nreturn M\n' },
	{ "'read_time' of 'run' isn't needed any more, but can't go: nobody is found who calls 'run'", "not finished" })
do
	local run = "local M = {}\nfunction M.run(n)\n\t--: is(n, Number); returns(Number)\n\treturn os.time() + n\nend\nreturn M\n"
	local top = 'local clocks = require("clocks")\nlocal one = require("parts.a")\nlocal M = {}\nfunction M.main(clock)\n\t--: is(clock, clocks.Clock); returns(Number)\n\treturn one.run(1)\nend\nreturn M\n'
	local after = { ["lua/parts/a.lua"] = 'local clocks = require("clocks")\n' .. run:gsub("run%(n", "run(clock, n"):gsub("is%(n", "is(clock, clocks.Clock); is(n"):gsub("os%.time", "clock.now"), ["lua/top.lua"] = (top:gsub("run%(1", "run(clock, 1")) }
	expect("a module that is started by its name", { ["lua/clocks.lua"] = CLOCKS, ["lua/parts/a.lua"] = run, ["lua/top.lua"] = top, ["bin/start"] = "exec lua start=parts.a\n" }, handed(), after, { "perhaps 'run', which takes 'clock' now: a text names its module", "bin/start:1", "not finished" })
	expect("modules that would require each other", { ["lua/clocks.lua"] = 'local one = require("parts.a")\n' .. CLOCKS, ["lua/parts/a.lua"] = run, ["lua/top.lua"] = top }, handed(), {}, { "these files require each other", "nothing written" })
	expect("all files are saved or none", { ["lua/clocks.lua"] = CLOCKS, ["lua/parts/a.lua"] = run, ["lua/top.lua"] = top }, handed(), {}, { "no space" }, { arguments = { "--write" }, fails_at = "lua/top.lua" })
end
expect("what an interface promises stays as it is", { ["lua/clocks.lua"] = CLOCKS, ["lua/shapes.lua"] = "--: Shape = { age = Function({ Number }, { Number }) }\nreturn {}\n",
	["lua/a.lua"] = 'local shapes = require("shapes")\nlocal young = {} --: is(young, shapes.Shape)\nfunction young.age(n) return os.time() + n end\nreturn young\n' }, handed(), {},
	{ "'age' needs 'clock', but it is what lua/shapes.lua Shape.age promises, which others can have as well", "nothing written" })
-- Renaming locals
local counting = "local function run(a)\n\t--: is(a, Number)\n\t--: returns(Number)\n\t-- c is the count\n\tlocal c = a\n\tlocal d = 1\n\tlocal e = 2\n\treturn c + e + d\nend\nlocal function other()\n\t--: returns(String)\n\treturn \"c\" -- c stays here\nend\nreturn { run = run, other = other }\n"
expect("a local is renamed with all its uses or not at all, whatever happens to others", { ["lua/a.lua"] = counting },
	[==[return { steps = { { find = "$x", where = "role($x) == 'local' and text($x) == 'c'", write = "z" }, { find = "$x", where = "role($x) == 'local' and text($x) == 'e'", write = "d" } } }]==],
	{ ["lua/a.lua"] = (counting:gsub("local c = a", "local z = a"):gsub("return c %+ e", "return z + e")) }, { "would be another variable there", "'c' in comments", "lua/a.lua:4" })
local two = "local function one(a)\n\t--: is(a, Number)\n\tlocal c = a\n\treturn c\nend\nlocal function two(a)\n\t--: is(a, Number)\n\tlocal c = a\n\treturn c\nend\nreturn { one = one, two = two }\n"
expect("one of two locals of a name", { ["lua/a.lua"] = two }, [==[return { steps = { { find = "$x", where = "role($x) == 'local' and text($x) == 'c' and local_declaration_line($x) == 8", write = "z" } } }]==],
	{ ["lua/a.lua"] = (two:gsub("local c = a\n\treturn c\nend\nreturn", "local z = a\n\treturn z\nend\nreturn")) }, { "0 old names left" })
-- Moving declarations and files
local function module(...) return table.concat({ ... }, "\n\n") .. "\n" end
local shared_require = "local shared = require(\"shared\")\n"
local size_type = "--: Size = { width = Number }"
local twice = "local function twice(n)\n\t--: is(n, Number)\n\t--: returns(Number)\n\treturn shared.double(n)\nend"
local function area_body(name, call) return "-- The area\nfunction M." .. name .. "(size)\n\t--: is(size, " .. "Size)\n\t--: returns(Number)\n\treturn " .. call .. "(size.width)\nend" end
local function other(call) return "function M.other()\n\t--: returns(Number)\n\treturn " .. call .. "(1)\nend" end
local function runs(alias, path) return module("local " .. alias .. " = require(\"" .. path .. "\")", "local M = {}", "function M.run()\n\t--: returns(Number)\n\treturn " .. alias .. ".area({ width = 1 })\nend", "return M") end
local shared = module("local M = {}", "function M.double(n)\n\t--: is(n, Number)\n\t--: returns(Number)\n\treturn n * 2\nend", "return M")
local modules = {
	["lua/shapes.lua"] = module(shared_require .. "\nlocal M = {}", size_type, twice, area_body("area", "twice"), other("twice"), "return M"),
	["lua/shared.lua"] = shared,
	["lua/user.lua"] = runs("shapes", "shapes"),
}
local function moving(names) return 'return { moved_declarations = { { source_module = "shapes", declaration_names = { ' .. names .. ' }, destination_module = "measures" } } }' end
expect("declarations move to a new module", modules, moving('"Size", "area", "twice"'), {
	["lua/measures.lua"] = module(shared_require .. "\nlocal M = {}", size_type, (twice:gsub("local function ", "function M.")), area_body("area", "M.twice"), "return M"),
	["lua/shapes.lua"] = module("local measures = require(\"measures\")\n\nlocal M = {}", other("measures.twice"), "return M"),
	["lua/user.lua"] = runs("measures", "measures"),
})
expect("declarations that need a local that stays aren't moved", modules, moving('"Size", "area"'), {}, { "'twice' stays a local" })
expect("modules that would require each other aren't saved", modules, moving('"area", "twice"'), {}, { "these files require each other" })
local inside = { ["lua/inside.lua"] = "local M = {}\n\nfunction M.run()\n\tlocal shapes = require(\"shapes\")\n\treturn shapes.area({ width = 1 }), require(\"shapes\")\nend\n\nreturn M\n" }
for path, source in pairs(modules) do inside[path] = source end
expect("a function that requires the module itself", inside, moving('"Size", "area", "twice"'), {
	["lua/measures.lua"] = module(shared_require .. "\nlocal M = {}", size_type, (twice:gsub("local function ", "function M.")), area_body("area", "M.twice"), "return M"),
	["lua/shapes.lua"] = module("local measures = require(\"measures\")\n\nlocal M = {}", other("measures.twice"), "return M"),
	["lua/user.lua"] = runs("measures", "measures"),
	["lua/inside.lua"] = "local measures = require(\"measures\")\nlocal M = {}\n\nfunction M.run()\n\treturn measures.area({ width = 1 }), require(\"shapes\")\nend\n\nreturn M\n",
}, { "used as a whole" })
local loads = { ["lua/loads.lua"] = "local outside = ...\nlocal shapes = outside.library(\"shapes\")\nreturn shapes.area({ width = 1 })\n" }
for path, source in pairs(modules) do loads[path] = source end
expect("a file that loads the module without require", loads, moving('"Size", "area", "twice"'), {}, { "without `require`" })
expect("a name that isn't declared", modules, moving('"volume"'), {}, { "there is no top-level declaration of 'volume'" })
local existing = { ["lua/measures.lua"] = module("local M = {}", "function M.none()\n\t--: returns(Number)\n\treturn 0\nend", "return M") }
for path, source in pairs(modules) do existing[path] = source end
expect("declarations move into a module that is there", existing, moving('"Size", "area", "twice"'), {
	["lua/measures.lua"] = module(shared_require .. "local M = {}", "function M.none()\n\t--: returns(Number)\n\treturn 0\nend", size_type, (twice:gsub("local function ", "function M.")), area_body("area", "M.twice"), "return M"),
	["lua/shapes.lua"] = module("local measures = require(\"measures\")\n\nlocal M = {}", other("measures.twice"), "return M"),
	["lua/user.lua"] = runs("measures", "measures"),
})
expect("files and folders move", modules, 'return { moved_files_and_folders = { ["lua/shared.lua"] = "lua/math/doubled.lua" } }', {
	["lua/math/doubled.lua"] = shared,
	["lua/shared.lua"] = nil,
	["lua/shapes.lua"] = (modules["lua/shapes.lua"]:gsub("require%(\"shared\"%)", "require(\"math.doubled\")")),
}, { "saved" }, { removed = { "lua/shared.lua" } })
do
	local move = 'return { moved_files_and_folders = { ["lua/shared.lua"] = "lua/math/doubled.lua" } }'
	local stopped = select(4, run(modules, move, { stops_at = "lua/shapes.lua" }))
	local after = select(4, run(stopped, move))
	tests = tests + 1
	if after["lua/shared.lua"] or after["lua/math/doubled.lua"] ~= shared or not after["lua/shapes.lua"]:find("math.doubled", 1, true) or after[".change-unfinished"] then
		failures = failures + 1
		outside.print("FAIL a move that was stopped while it was saved is finished")
	end
end
do
	local with_foreign = { ["bin/lua/jit/other.lua"] = "return 1\n" }
	for path, source in pairs(modules) do with_foreign[path] = source end
	expect("a file of others isn't moved", with_foreign, 'return { moved_files_and_folders = { ["bin/lua/jit/other.lua"] = "lua/other.lua" } }', {}, { "has files of others" }, { removed = {} })
	expect("nothing moves among the files of others", with_foreign, 'return { moved_files_and_folders = { ["lua/shared.lua"] = "bin/lua/shared.lua" } }', {}, { "has files of others" }, { removed = {} })
end
expect("a move that can't be saved leaves all files", modules, 'return { moved_files_and_folders = { ["lua/shared.lua"] = "lua/math/doubled.lua" } }', {}, { "no space" }, { fails_at = "lua/shapes.lua", removed = {} })
do
	local sources = {
		["lua/sizes.lua"] = "--: Size = { width = Number }\nlocal M = {}\nreturn M\n",
		["lua/shapes.lua"] = "--: local sizes = require(\"sizes\")\nlocal M = {}\n--: local Size = sizes.Size\n--: Shape = { size = Size, name = Function({}, { String }) }\n--: is_data_type(Shape)\nlocal Naming = {} --: is_interface(Naming)\nfunction Naming.name_of(shape)\n\t--: is(shape, Shape)\n\t--: returns(String)\nend\nfunction M.width(shape)\n\t--: is(shape, Shape)\n\t--: returns(Number)\n\treturn shape.size.width\nend\nM.Naming, M.unit = Naming, \"m\"\nreturn M\n",
	}
	local after, printed, good = run(sources, 'return { moved_declarations = { { source_module = "shapes", declaration_names = { "Shape", "Naming" }, destination_module = "shape_types" } } }')
	local moved, kept = after["lua/shape_types.lua"] or "", after["lua/shapes.lua"] or ""
	tests = tests + 1
	if not good or not moved:find("--: local Size = sizes.Size", 1, true) or not moved:find("is_data_type(Shape)", 1, true) or not moved:find("M.Naming = Naming\n", 1, true)
		or not kept:find("\nM.unit = \"m\"\n", 1, true) then
		failures = failures + 1
		outside.print("FAIL types move with their aliases, and an interface stays a local that its module exports\n" .. printed .. moved .. kept)
	end
end
-- Moving declarations out of a function
local STARTUP_PATH = "lua/pdog/startup/start_app.lua"
local startup = "local app = require(\"app\")\n\nlocal M = {}\nfunction M.main()\n\t--: returns(Number)\n\treturn app.open(\"ab\", 3)\nend\nreturn M\n"
-- Runs `M.main` of the composition root, with what the other files of `sources` return as modules.
local function run_app(sources)
	local loaded = {}
	local function load_module(name)
		local path = name == "start" and STARTUP_PATH or "lua/" .. name:gsub("%.", "/") .. ".lua"
		loaded[path] = loaded[path] or assert(outside.load_text(assert(sources[path], path), path, { require = load_module, ipairs = ipairs }))()
		return loaded[path]
	end
	return load_module("start").main()
end
local function moves(names, members)
	return 'return { moved_declarations = { { source_module = "app", source_function = "M.open", declaration_names = { ' .. names .. ' }, destination_module = "counting", interface_module = "counter_interface", interface_name = "Counter", member_names_by_declaration = { ' .. members .. ' } } } }'
end
local function app(body) return "local M = {}\n\nfunction M.open(name, count)\n\t--: is(name, String); is(count, Number)\n\t--: returns(Number)\n" .. body .. "end\n\nreturn M\n" end
local function app_sources(body) return { ["lua/app.lua"] = app(body), [STARTUP_PATH] = startup } end
-- The move is saved without errors, and the program then gives what it gave before.
local function behaves(test_name, sources, names, members, expected_texts)
	tests = tests + 1
	local after, printed, good = run(sources, moves(names, members))
	local why = not good and printed or not after["lua/counting.lua"] and "nothing moved\n" .. printed
	local function all_after()
		local all = {}
		for path, source in pairs(sources) do all[path] = after[path] or source end
		for path, source in pairs(after) do all[path] = source end
		return all
	end
	if not why then
		local had_run, before_value = pcall(run_app, sources)
		local now_run, after_value = pcall(run_app, all_after())
		if not had_run or not now_run or before_value ~= after_value then why = tostring(before_value) .. " before, " .. tostring(after_value) .. " after" end
	end
	for path, texts in pairs(not why and expected_texts or {}) do
		for _, text in ipairs(texts) do
			if not (all_after()[path] or ""):find(text, 1, true) then why = (why or "") .. "\nnot in " .. path .. ": " .. text end
		end
	end
	if why then
		failures = failures + 1
		local texts = {}
		for path, source in pairs(after) do texts[#texts + 1] = "-- " .. path .. "\n" .. source end
		outside.print("FAIL " .. test_name .. ": " .. why .. "\n" .. printed .. "\n" .. table.concat(texts))
	end
end
behaves("a variable that moves with everything that uses it", app_sources("\tlocal total = 0 --: is(total, Number)\n\t-- Counts up\n\tlocal function add(more)\n\t\t--: is(more, Number)\n\t\t--: returns()\n\t\ttotal = total + more + #name + count\n\tend\n\tlocal function get_sum()\n\t\t--: returns(Number)\n\t\tlocal result = total --: is(result, Number)\n\t\treturn result\n\tend\n\tadd(1)\n\tadd(2)\n\treturn get_sum()\n"),
	'"total", "add", "get_sum"', 'add = "add_to_sum", get_sum = "compute_sum"', {
		["lua/counting.lua"] = { "function counting.create_counter(name, count)", "--: returns(counter_interface.Counter)", "return { add_to_sum = add, compute_sum = get_sum }" },
		["lua/counter_interface.lua"] = { "local Counter = {} --: is_interface(Counter)", "-- Counts up\nfunction Counter.add_to_sum(more)\n\t--: is(more, Number)\n\t--: returns()\nend\n", "--: CounterConstructorDependency = { create_counter = Function({ String, Number }, { Counter }) }" },
		["lua/app.lua"] = { "function M.open(create_counter, name, count)", "--: local counter_interface = require(\"counter_interface\")", "--: is(create_counter, Function({ String, Number }, { counter_interface.Counter }))", "local counter = create_counter(name, count)", "counter.add_to_sum(1)", "return counter.compute_sum()" },
		[STARTUP_PATH] = { "local counting = require(\"counting\")", "app.open(counting.create_counter, \"ab\", 3)" },
	})
behaves("a value that stays the same is a member", app_sources("\tlocal size = #name + count --: is(size, Number)\n\treturn size\n"), '"size"', 'size = "combined_size"', {
	["lua/counter_interface.lua"] = { "Counter.combined_size = {} --: is_interface_field(Counter.combined_size, Number)" },
	["lua/app.lua"] = { "return counter.combined_size" },
})
behaves("a function that is declared before it is written", app_sources("\tlocal sum\n\tfunction sum(n)\n\t\t--: is(n, Number)\n\t\t--: returns(Number)\n\t\tif n == 0 then return count end\n\t\treturn n + sum(n - 1)\n\tend\n\treturn sum(4)\n"), '"sum"', 'sum = "sum_down_from"')
do
	-- Through the functions that call the source, up to the composition root
	local sources = app_sources("\tlocal function twice()\n\t\t--: returns(Number)\n\t\treturn count * 2\n\tend\n\treturn twice()\n")
	sources["lua/middle.lua"] = "local app = require(\"app\")\nlocal M = {}\nfunction M.start()\n\t--: returns(Number)\n\treturn app.open(\"ab\", 3)\nend\nreturn M\n"
	sources[STARTUP_PATH] = "local middle = require(\"middle\")\n\nlocal M = {}\nfunction M.main()\n\t--: returns(Number)\n\treturn middle.start()\nend\nreturn M\n"
	behaves("the constructor is handed down through the callers", sources, '"twice"', 'twice = "double_count"', {
		["lua/middle.lua"] = { "function M.start(create_counter)", "app.open(create_counter, \"ab\", 3)" },
		[STARTUP_PATH] = { "middle.start(counting.create_counter)" },
	})
end
local function refused(test_name, body, names, members, says)
	leaves(test_name, app_sources(body), moves(names, members), "open", says)
end
local shared = "\tlocal total = 0 --: is(total, Number)\n\tlocal function add()\n\t\t--: returns()\n\t\ttotal = total + count\n\tend\n\tlocal function reset()\n\t\t--: returns()\n\t\ttotal = 0\n\tend\n\tadd()\n\treset()\n\tadd()\n\treturn total\n"
refused("a changing variable that the code that stays reads", shared, '"add"', 'add = "add_count"', { "these would have to move too: total, reset. these lines use what would move and aren't declarations, so they can't move: 18" })
refused("a changing variable that doesn't move", shared, '"add", "reset"', 'add = "add_count", reset = "reset_total"', { "these would have to move too: total. these lines" })
refused("a parameter that changes", "\tlocal function add()\n\t\t--: returns()\n\t\tcount = count + 1\n\tend\n\tadd()\n\treturn count\n", '"add"', 'add = "add_one"', { "it is a parameter of the function" })
refused("a member without a name", "\tlocal size = count --: is(size, Number)\n\treturn size\n", '"size"', '', { "give its member a name" })
refused("two members with one name", "\tlocal width = count --: is(width, Number)\n\tlocal height = count --: is(height, Number)\n\treturn width + height\n", '"width", "height"', 'width = "size", height = "size"', { "would both be the member 'size'" })
refused("a function without types for its parameters", "\tlocal function twice(n)\n\t\t--: returns(Number)\n\t\treturn count * 2\n\tend\n\treturn twice(1)\n", '"twice"', 'twice = "double"', { "needs types for all its parameters and results" })
refused("a variable that is declared after what moves is used", "\tlocal function first()\n\t\t--: returns(Number)\n\t\treturn 1\n\tend\n\tlocal early = first()\n\tlocal base = early + count\n\tlocal function second()\n\t\t--: returns(Number)\n\t\treturn base\n\tend\n\treturn second() + early\n", '"first", "second"', 'first = "compute_first", second = "compute_second"', { "'first' is used here, before 'base' is declared" })
refused("a declaration that would run before other code", "\tlocal total = 0 --: is(total, Number)\n\ttotal = total + count\n\tlocal half = total / 2\n\ttotal = total * 3\n\tlocal other = total / 2\n\treturn half + other\n", '"half", "other"', 'half = "first_half", other = "second_half"', { "this runs code where it is declared" })
refused("a variable without a type that can be written", "\tlocal box = { size = count }\n\tlocal function size()\n\t\t--: returns(Number)\n\t\treturn box.size\n\tend\n\treturn size()\n", '"size"', 'size = "box_size"', { "no type can be written for 'box'" })
refused("a type that only the source module declares", "\t--: Box = { size = Number }\n\tlocal box = { size = count } --: is(box, Box)\n\tlocal function size()\n\t\t--: returns(Number)\n\t\treturn box.size\n\tend\n\treturn size()\n", '"size"', 'size = "box_size"', { "the type 'Box' is declared in lua/app.lua" })
refused("a statement about something that stays as well", "\tlocal a, b = count, count\n\treturn a + b\n", '"a"', 'a = "first_count"', { "about several things" })
refused("a name that would mean the moved function in code that stays", "\tlocal function first()\n\t\t--: returns(Number)\n\t\treturn count\n\tend\n\tlocal got = first() + tonumber(name)\n\tlocal function tonumber(text)\n\t\t--: is(text, String)\n\t\t--: returns(Number)\n\t\treturn #text\n\tend\n\treturn got + tonumber(name)\n", '"first", "tonumber"', 'first = "compute_first", tonumber = "text_length"', { "'tonumber' means something else here" })
refused("a name that isn't declared in the function", "\treturn count\n", '"nothing"', '', { "there is no local 'nothing'" })
do
	-- A module that implements an interface can only be loaded where it is already, so what is used of it is passed on.
	local function with_clock(clock_module)
		local sources = app_sources("\tlocal function now()\n\t\t--: returns(Number)\n\t\treturn clock.now() + count\n\tend\n\treturn now()\n")
		sources["lua/app.lua"] = sources["lua/app.lua"]:gsub("local M = {}", "local clock = require(\"system_clock\")\nlocal M = {}")
		sources["lua/clocks.lua"] = "local M = {}\n--: Clock = is_interface({ now = Function({}, { Number }) })\nreturn M\n"
		sources["lua/system_clock.lua"] = clock_module
		sources["data/conventions/loaded_implementations.txt"] = "lua/app.lua: lua/system_clock.lua\n"
		return sources
	end
	behaves("what is used of an implementation is passed on", with_clock("local M = {}\nfunction M.now()\n\t--: returns(Number)\n\treturn 1\nend\nreturn M\n"), '"now"', 'now = "read_time"', {
		["lua/app.lua"] = { "create_counter(count, clock.now)" }, ["lua/counting.lua"] = { "return clock_now() + count" },
	})
	behaves("an implementation is passed on as its interface", with_clock("local clocks = require(\"clocks\")\nlocal M = {} --: is(M, clocks.Clock)\nfunction M.now()\n\t--: returns(Number)\n\treturn 1\nend\nreturn M\n"), '"now"', 'now = "read_time"', {
		["lua/app.lua"] = { "create_counter(clock, count)" }, ["lua/counting.lua"] = { "--: is(clock, clocks.Clock)" },
	})
end
do
	-- The change rewrites the paths in a list of exceptions, and then asks the checker about the result, as one entry is no longer needed.
	local clock_module_source = "local clocks = require(\"clocks\")\nlocal function now()\n\t--: returns(Number)\n\treturn 1\nend\nlocal clock = { now = now } --: is(clock, clocks.Clock)\nreturn clock\n"
	local function clock_reader_source(clock_module_name)
		return "local clock = require(\"" .. clock_module_name .. "\")\nlocal M = {}\nfunction M.read()\n\t--: returns(Number)\n\treturn clock.now()\nend\nreturn M\n"
	end
	expect("a rewritten exception stays when another one goes", {
		["lua/clocks.lua"] = "local M = {}\nlocal Clock = {} --: is_interface(Clock)\nfunction Clock.now()\n\t--: returns(Number)\nend\nM.Clock = Clock\nreturn M\n",
		["lua/system_clock.lua"] = clock_module_source, ["lua/app.lua"] = clock_reader_source("system_clock"), ["lua/other.lua"] = clock_reader_source("system_clock"), ["lua/staying.lua"] = clock_reader_source("system_clock"),
		["data/conventions/loaded_implementations.txt"] = "lua/app.lua: lua/system_clock.lua\nlua/other.lua: lua/system_clock.lua\nlua/staying.lua: lua/system_clock.lua\n",
	}, [[return { moved_files_and_folders = { ["lua/system_clock.lua"] = "lua/wall_clock.lua", ["lua/app.lua"] = "lua/application.lua",
		["lua/other.lua"] = "lua/pdog/startup/other.lua" } }]], {
		["lua/wall_clock.lua"] = clock_module_source, ["lua/application.lua"] = clock_reader_source("wall_clock"), ["lua/pdog/startup/other.lua"] = clock_reader_source("wall_clock"), ["lua/staying.lua"] = clock_reader_source("wall_clock"),
		["data/conventions/loaded_implementations.txt"] = "lua/application.lua: lua/wall_clock.lua\nlua/staying.lua: lua/wall_clock.lua\n",
	}, { "0 new errors, saved" }, { removed = { "lua/system_clock.lua", "lua/app.lua", "lua/other.lua" } })
end
outside.print(("change: %d tests, %d failures"):format(tests, failures))
return failures == 0
