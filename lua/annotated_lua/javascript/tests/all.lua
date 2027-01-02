-- javascript/tests/all.lua: tests lua/annotated_lua/javascript: what it makes of the files for the page has to say the same in LuaJIT, Node, Chromium and
-- Firefox, and to have no error in TypeScript; what it makes of random ones, the same in LuaJIT and Node. What isn't installed is skipped. SEED and COUNT choose the random modules, and how many; PROCESSES: how many
-- run at the same time. CHROMIUM and FIREFOX: other browsers than those that are found, or nothing for none. FAILED=255: stops at the first failure.
-- Run by hand after a change to the compiler: neither ../../all.lua nor ../../page.lua needs it, or Node or TypeScript. Only on Linux.
--
--   javascript/tests/all.lua part <folder> <part> [<argument>...]: one part, which is how this runs several at the same time. folder: what the others work in
local outside = ...
local programs = outside.programs()
local listed = require("annotated_lua.listed")
local files, read, write, make_dirs, copy, remove_all = programs.files, programs.read_file, programs.replace_file, programs.make_dirs, programs.copy_all, programs.remove_all
local root, get = programs.root, programs.find_environment_variable

local TESTS = root .. "/data/tests/annotated_lua/javascript"
-- Programs that use what runs in the page, and say as text what it did.
local PAGES = "lua/annotated_lua/javascript/tests/page"
local MADE = "annotated_lua/javascript/tests/page"
-- What runs in the page.
local FILES = {}
for name in ("bar behaviors choice elements layout_functions list markup menu scroll_position select timer type_ahead user_preferences"):gmatch("%S+") do FILES[#FILES + 1] = "lua/ui/" .. name .. ".lua" end
for name in ("arranged basics marked numbers steps"):gmatch("%S+") do FILES[#FILES + 1] = PAGES .. "/" .. name .. ".lua" end
-- Module of page/ here, first and last seed, steps for each.
local PROGRAMS = { { "basics", "1", "100", "300" }, { "steps", "1", "200", "500" }, { "arranged", "1", "50", "1000" }, { "marked", "1", "200", "1" }, { "numbers", "1", "60", "100" } }

local tmp
-- What a program says goes where this prints, unless it's asked for.
local function text_of(words, how)
	how = how or {}
	how.working_directory, how.output = how.working_directory or root, "text"
	return programs.run_or_fail(words, how)
end
local function run(words, at) programs.run_or_fail(words, { working_directory = at or root }) end
local function check(...) run(programs.create_annotated_lua_command({ ... })) end
local function checked(...) return text_of(programs.create_annotated_lua_command({ ... })) end
local function node(...) return text_of({ "node", ... }) end
local function lines_in(text) return select(2, text:gsub("\n", "")) end

-- Fails unless both texts are the same, and says where they differ first.
local function compare(first, second, first_name, second_name)
	if first == second then return end
	local at = 1
	while first:byte(at) and first:byte(at) == second:byte(at) do at = at + 1 end
	programs.fail(("%s %s differ: byte %d, line %d"):format(first_name, second_name, at, lines_in(first:sub(1, at - 1)) + 1))
end
-- What to_js.lua printed, as files
local function unpack_into(folder, text)
	local path, lines = nil, {}
	local function close()
		if not path then return end
		make_dirs(path:match("^(.*)/"))
		write(path, table.concat(lines))
	end
	for line in text:gmatch("[^\n]*\n") do
		if line:sub(1, 4) == "=== " then
			close()
			path, lines = folder .. "/" .. line:sub(5, -2), {}
		else lines[#lines + 1] = line end
	end
	close()
end
local function javascript_in(folder) return listed(files, folder, function(path) return path:find("%.js$") end) end
local function count_of(list) return select(2, list:gsub("%z", "")) end

local parts = {}
function parts.messages()
	check("javascript/tests/compiler_test.lua")
	check("javascript/tests/handed_test.lua")
end
function parts.program(name, first, last, count)
	local lua = checked("javascript/tests/run_in_lua.lua", "page." .. name, first, last, count)
	local js = node("data/tests/annotated_lua/javascript/run.mjs", tmp .. "/page", MADE .. "/" .. name .. ".js", first, last, count)
	compare(lua, js, "LuaJIT", "Node")
	outside.print(lines_in(js) .. " lines the same in LuaJIT and Node")
end
function parts.browser(kind, path)
	local all = {}
	for _, one in ipairs(PROGRAMS) do
		local name, first, last, count = unpack(one)
		local expected = tmp .. "/" .. name .. "." .. kind .. ".txt"
		write(expected, checked("javascript/tests/run_in_lua.lua", "page." .. name, first, last, count))
		all[#all + 1] = table.concat({ MADE .. "/" .. name .. ".js", first, last, count, expected }, " ") .. "\n"
	end
	programs.run_or_fail({ "node", "data/tests/annotated_lua/javascript/browser.mjs", tmp .. "/page", tmp .. "/" .. kind .. ".profile", path }, { working_directory = root, input = table.concat(all) })
end
function parts.types()
	copy(tmp .. "/page", tmp .. "/types")
	copy(TESTS .. "/tsconfig.json", tmp .. "/types/tsconfig.json")
	run({ "tsc", "-p", ".", "--pretty", "false" }, tmp .. "/types")
	outside.print(count_of(javascript_in(tmp .. "/types")) .. " files without an error")
end
function parts.maps() run({ "node", "data/tests/annotated_lua/javascript/maps.mjs", tmp .. "/page" }) end
-- All in one file does the same, and its map is right.
function parts.one()
	check("javascript/tests/one_test.lua")
	local page = tmp .. "/one_page"
	copy(tmp .. "/page", page)
	for _, one in ipairs(PROGRAMS) do
		local name, first, _, count = unpack(one)
		write(page .. "/" .. name .. ".js", ('import { run } from "./%s/%s.js";\nfor (let seed = %s; seed <= %s; seed++) run(seed, %s, (text) => console.log(text));\n'):format(MADE, name, first, first, count))
		local many = node(page .. "/" .. name .. ".js")
		local folder = tmp .. "/one." .. name
		make_dirs(folder)
		copy(TESTS .. "/package.json", folder .. "/package.json")
		unpack_into(folder, checked("javascript/one.lua", page, name .. ".js"))
		compare(node(folder .. "/" .. name .. ".js"), many, "one file", "many files")
		run({ "node", "data/tests/annotated_lua/javascript/maps.mjs", folder })
	end
end
function parts.alone()
	local list = listed(files, root, function(path) return path:find("%.lua$") or path:find("^page/.*%.js$") end)
	for _, file in ipairs(FILES) do
		local folder = tmp .. "/one"
		unpack_into(folder, text_of(programs.create_annotated_lua_command({ "to_js.lua", file }), { input = list }))
		for path in javascript_in(folder):gmatch("[^%z]+") do
			for _, name in ipairs({ path, path .. ".map" }) do compare(read(folder .. "/" .. name), read(tmp .. "/page/" .. name), folder .. "/" .. name, tmp .. "/page/" .. name) end
		end
		remove_all(folder)
	end
	outside.print("the same alone as together")
end
-- What a test makes: unpacked into the folder, and what it said on the standard error; or nil if it failed, which is printed
local function made(folder, ...)
	make_dirs(folder)
	local code, text = programs.run(programs.create_annotated_lua_command({ ... }), { working_directory = root, output = "text", stderr = { folder .. "/errors" } })
	local said = read(folder .. "/errors")
	if code ~= 0 then return nil, said end
	unpack_into(folder, text)
	return true, said
end
-- Whether Node says what LuaJIT said
local function is_expected(folder, name)
	local said, expected = node("data/tests/annotated_lua/javascript/run.mjs", folder, name), read(folder .. "/expected.txt")
	local ok = said == expected
	if not ok then
		local good, why = pcall(compare, expected, said, folder .. "/expected.txt", "what Node says")
		if not good then outside.print(tostring(why)) end
	end
	return ok
end
function parts.forms(first, second, third)
	local folder = tmp .. "/forms." .. first .. "." .. second
	local ok, said = made(folder, "javascript/tests/forms_test.lua", first, second, third)
	if not ok then return programs.fail((said:gsub("\n$", ""))) end
	copy(root .. "/page/lua.js", folder .. "/lua.js")
	copy(root .. "/page/unicode", folder .. "/unicode")
	copy(TESTS .. "/package.json", folder .. "/package.json")
	if not is_expected(folder, "forms.js") then programs.fail("to look at: bin/pdog start=annotated_lua.run javascript/tests/forms_test.lua " .. first .. " " .. second .. " " .. (third or "")) end
	if said ~= "" then outside.print((said:gsub("\n$", ""))) end
end
function parts.random(first, last)
	local same, skipped = 0, 0
	for seed = tonumber(first), tonumber(last) do
		local folder = tmp .. "/random." .. seed
		local ok, said = made(folder, "javascript/tests/random_test.lua", ("%d"):format(seed), "40")
		if not ok then programs.fail("seed " .. seed .. ":\n" .. said:gsub("\n$", "")) end
		-- What a random module imports.
		copy(root .. "/page/lua.js", folder .. "/lua.js")
		make_dirs(folder .. "/unicode")
		copy(root .. "/page/unicode/text_operations.js", folder .. "/unicode/text_operations.js")
		copy(TESTS .. "/package.json", folder .. "/package.json")
		if files.find_file_type(folder .. "/expected.txt") then
			if not is_expected(folder, "random.js") then programs.fail("seed " .. seed .. ", to look at: bin/pdog start=annotated_lua.run javascript/tests/random_test.lua " .. seed .. " 40") end
			same = same + 1
		else skipped = skipped + 1 end
		remove_all(folder)
	end
	outside.print(("%d random modules the same in LuaJIT and Node, %d take too long"):format(same, skipped))
end

if outside.arguments[1] == "part" then
	tmp = outside.arguments[2]
	local ok, why = pcall(parts[outside.arguments[3]], unpack(outside.arguments, 4))
	if not ok then outside.print(tostring(why)) end
	return ok
end
-- So that its browsers can't reach the folders and the screen of whoever runs it.
if not get("TESTS_APART") then
	return programs.run(programs.create_luajit_command({ root .. "/lua/pdog_tests/apart.lua", unpack(programs.create_annotated_lua_command({ "javascript/tests/all.lua", unpack(outside.arguments) })) })) == 0
end

return programs.with_temporary_folder(function(work)
	tmp = work
	make_dirs(tmp .. "/page")
	copy(TESTS .. "/package.json", tmp .. "/page/package.json")
	programs.run_or_fail(programs.create_annotated_lua_command({ "page.lua", tmp .. "/page", unpack(FILES) }), { working_directory = root, stderr = "output" })

	local jobs = {}
	local function add(...)
		jobs[#jobs + 1] = { name = table.concat({ ... }, " "), command = programs.create_annotated_lua_command({ "javascript/tests/all.lua", "part", tmp, ... }), options = { working_directory = root, input = "", output = "text", stderr = "output" } }
	end
	-- The one that is named, which may be none, or the first of these that is there
	local function browser(name, ...)
		local given = get(name, true)
		if given then return given ~= "" and given or nil end
		for _, one in ipairs({ ... }) do
			local path = programs.find_program(one)
			if path then return path end
		end
	end
	add("messages")
	add("alone")
	if programs.find_program("node") then
		local seed, quarter = tonumber(get("SEED")) or 1, math.floor(((tonumber(get("COUNT")) or 40) + 3) / 4)
		for part = 0, 3 do
			add("forms", part .. "", "8")
			add("forms", part + 4 .. "", "8")
			add("forms", "random", seed + part .. "", "400")
			add("random", seed + part * quarter .. "", seed + part * quarter + quarter - 1 .. "")
		end
		add("maps")
		add("one")
		for _, one in ipairs(PROGRAMS) do add("program", unpack(one)) end
		local chromium, firefox = browser("CHROMIUM", "chromium", "google-chrome"), browser("FIREFOX", "firefox")
		if chromium then add("browser", "chromium", chromium) else outside.print_error("skipped: no Chromium here") end
		if firefox then add("browser", "firefox", firefox) else outside.print_error("skipped: no Firefox here") end
	else
		outside.print_error("skipped: Node isn't installed, so nothing that is compiled is run")
	end
	if programs.find_program("tsc") then add("types") else outside.print_error("skipped: TypeScript isn't installed") end
	return programs.run_all(jobs, tonumber(get("PROCESSES")) or 4, function(job, code, text)
		outside.print((code == 0 and "" or "FAIL ") .. job.name .. ":\n" .. text:gsub("\n+$", ""))
		if code ~= 0 and get("FAILED") == "255" then return false end
	end)
end)
