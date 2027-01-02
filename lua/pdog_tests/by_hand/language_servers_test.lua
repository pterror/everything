-- Help with code (lua/pdog/startup/code_help.lua) by servers that are shut in by bwrap: from a field as the app has it to what the server says, and back.
--
-- The type checker of this repository, and one that misbehaves (lua/pdog_tests/late_language_server.lua). Those of others are only tried if the environment says where they are, so that nobody needs them: CLANGD, TSC, NIXD, each with the path of the program.
local support = ...
local neighbors = require("pdog_tests.neighbors")
local fields = require("ui.text_field")
local languages = require("writing.languages")
local code_help = require("pdog.startup.code_help")
local text_help = require("pdog.text_help")
local words = require("commands.argument_list")
local ROOT = assert(support.files.realpath(support.root))

local tests = {}
-- The app around a text, as far as this needs it. programs: the paths of what is installed, by name
local function app(world, programs)
	local own = { said = {}, opened = {}, settings = { enabled = true, clangd = true, typescript = true, nixd = true, pdog_lua = true, max_server_memory_mebibytes = 4096 } }
	local shut_in, hear = world.shut_in_commands(), nil
	local sys = { files = support.files, now_ms = world.tools.now_ms, now_unix_seconds = world.tools.now_unix_seconds, schedule = world.tools.schedule, home_folder_path = world.home, cpu_architecture = support.architecture, get_max_watched_folders = function() return 8192 end,
		create_command_runner = function() return shut_in end, installed_programs = { get_program_state = function(path) return support.files.find_file_type(path) and "runs" or "missing" end, list_search_path_folders = function() return { own.programs } end } }
	local folder = world.directory()
	own.programs = folder.path
	for name, path in pairs(programs) do assert(support.run(10, "ln", "-s", path, folder.path .. "/" .. name)) end
	local settings = { now = function()
		local all = {}
		for key, value in pairs(own.settings) do all[key] = { value = value } end
		return { code_help = all }
	end, follow = function(f) hear = f end }
	function own.set(key, value)
		own.settings[key] = value
		hear()
	end
	local help = code_help(settings, languages.list_built_in_languages(ROOT .. "/data/languages", ROOT .. "/native/linux-" .. support.architecture .. "/languages", ".so.gz"), function(at) return at end, world.folder,
		sys.files, { now_ms = sys.now_ms, schedule = sys.schedule }, sys.now_unix_seconds, sys.installed_programs, sys.create_command_runner, sys.cpu_architecture, sys.home_folder_path, sys.get_max_watched_folders)
	function own.open(path, content)
		local field = fields.new({ text = content or assert(support.files.read_file(path)), is_multiline = true, is_editable = false, now_ms = world.tools.now_ms }, nil)
		local around = { is_derived = false, is_draft = false, get_address = function() return path end, resource = { name = path:match("[^/]*$") }, show_message = function(text) own.said[#own.said + 1] = text end,
			get_theme = function() return { help = { problems = true, completion = true, explanations = true } } end, choose_among = function(title, items) own.list = { title = title, items = items } end,
			files = { path = path, open = function(where, place) own.opened[#own.opened + 1] = { path = where, place = place } end } }
		help(around, field)
		return field
	end
	return own
end
local function wait(world, is_done, what) world.run(function() return is_done() end, function() return what end) end
local function pause(world, ms)
	local is_over = false
	world.tools.schedule(function() is_over = true end, world.tools.now_ms() + ms)
	world.run(function() return is_over end)
end
local function put_caret(field, before, word)
	local content = field:get_text()
	local at = select(2, assert(content:find(before .. word, 1, true))) - #word
	field.edited_text:select(at + 1, at + 1)
end
local function messages(field)
	local all = {}
	for i, one in ipairs(field.help:list_problems_in_range(0, #field:get_text())) do all[i] = one.problem.message end
	return all
end
-- How many programs of this test run in bwrap.
local function count_running(world, folder)
	local ok, printed = support.run(10, "sh", "-c", "for f in /proc/[0-9]*/cmdline; do tr '\\0' ' ' < $f 2>/dev/null; echo; done")
	assert(ok, printed)
	local count = 0
	for line in printed:gmatch("[^\n]+") do if line:find("^bwrap ") and line:find(folder, 1, true) then count = count + 1 end end
	return count
end

tests.the_type_checker_of_this_repository = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local own = app(world, { bwrap = world.need("bwrap", "BWRAP") })
	-- Others of this checkout can run, too, such as in the person's editor.
	local before = count_running(world, ROOT)
	local field = own.open(ROOT .. "/lua/pdog/text_navigation.lua")
	pause(world, 600)
	eq(count_running(world, ROOT), before, "opening starts nothing")
	put_caret(field, "local function ", "trail_of")
	field.help:list_uses()
	wait(world, function() return own.list end, "uses: " .. table.concat(own.said, "; "))
	eq(own.said[1] or "Searching…", "Searching…", "said")
	local lines = {}
	for i, one in ipairs(own.list.items) do lines[i] = one.label end
	eq(own.list.title .. ": " .. lines[1] .. " | " .. #lines, "Uses: local function trail_of(field) | 4", "uses")
	eq(count_running(world, ROOT) > before, true, "it runs")
	-- Into another file, which opens in a window of its own.
	put_caret(field, "fields.", "Field")
	own.said = {}
	field.help:go_to_definition()
	wait(world, function() return #own.opened > 0 or #own.said > 0 end, "definition")
	eq(own.opened[1] and own.opened[1].path, ROOT .. "/lua/ui/text_field.lua", table.concat(own.said, "; "))
	-- A mistake that is typed.
	field:set_editable(true)
	field.edited_text:select(#field:get_text(), #field:get_text())
	field.edited_text:type_text("\nlocal n = 1 .. nil .. {}\n")
	wait(world, function() return #messages(field) > 0 end, "a problem")
	-- With the last text, it ends.
	field:set_help(nil)
	wait(world, function() return count_running(world, ROOT) == before end, "it ends")
end)

-- What is said when a definition is looked up. nil: any. A server that disturbs may not change what is typed, and it ends.
local LUAJIT = support.architecture == "aarch64" and { "/bin/ld-musl-aarch64.so.1", "/bin/luajit-aarch64-bin" } or { "/bin/ld-musl-x86_64.so.1", "/bin/luajit-bin" }
local BAD = { ends = "Bad ended unexpectedly", ["ends later"] = "Bad ended", silent = "Bad doesn't respond", mute = "Bad doesn't respond", deaf = "Bad doesn't respond", garbage = "Bad sent something invalid", invalid = "Bad", endless = "Bad", refuses = "Bad reported error -32603", odd = "" }
for how, said in pairs(BAD) do
	tests["one_that_misbehaves_disturbs_nothing: " .. how] = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
		local own, commands = world.directory(), world.shut_in_commands()
		own.write("a.txt", "one two\n")
		local program = assert(commands.open(ROOT .. LUAJIT[1]))
		local helper = require("writing.language_client").create_assistant({ event_loop = world.tools, server_name = "Bad", program = program, server_command = words.create_call(program.name, {}, { words.create_raw_argument(ROOT .. LUAJIT[2]), words.create_raw_argument(ROOT .. "/lua/pdog_tests/late_language_server.lua"), words.create_raw_argument(how),
			{ words = {}, required_path_capabilities = { commands.create_path_capability(ROOT, "read") } } }), folder = world.folder(own.path), folder_capability = commands.create_path_capability(own.path, "read"), home_folder_capability = nil, language_id_by_extension = {}, response_timeout_ms = 1000, max_memory_bytes = 2 ^ 30 })
		local heard = {}
		local field = fields.new({ text = "one two\n", is_multiline = true, now_ms = world.tools.now_ms }, nil)
		local help = text_help({ resource = { name = "a.txt" }, show_message = function(text) if text ~= "" and text ~= "Searching…" then heard[#heard + 1] = text end end, get_theme = function() return { help = { problems = true, completion = true, explanations = true } } end }, world.tools, field, "text")
		help:add_assistant(helper, "a.txt", own.path, true)
		field.edited_text:select(0, 0)
		local longest, last = 0, world.tools.now_ms()
		for i = 1, 30 do
			field.edited_text:type_text("x")
			pause(world, 30)
			local now = world.tools.now_ms()
			longest, last = math.max(longest, now - last), now
		end
		eq(field:get_text(), ("x"):rep(30) .. "one two\n", "what was typed")
		eq(longest < 250, true, "typing waited " .. longest .. " ms")
		for _, command in ipairs({ "go_to_definition", "list_uses", "go_to_definition", "show_explanation", "show_completions", "go_to_definition", "list_uses", "go_to_definition" }) do
			local count = #heard
			help[command](help)
			if said ~= "" then
				wait(world, function() return #heard > count end, command .. " says why not")
				eq(heard[#heard]:sub(1, #said) == said or heard[#heard] == "Bad keeps ending unexpectedly", true, command .. " said: " .. heard[#heard])
			else pause(world, 100) end
		end
		eq(field:get_text(), ("x"):rep(30) .. "one two\n", "still")
		field:set_help(nil)
		wait(world, function() return count_running(world, own.path) == 0 end, "it ends")
	end)
end

-- Servers of others ----------------------------------------------------------------------------

-- word: what is asked about, after `before`. definition: its file; declaration: what it may say instead while it hasn't read that one yet. uses: how many. problem: a part of what it says is wrong; later: a file that is changed by another program, and what is wrong then.
local OTHERS = {
	CLANGD = { program = "clangd", open = "a.c", files = { [".git"] = "", ["a.c"] = "#include \"b.h\"\nint main(void) { missing; return twice(2); }\n", ["b.h"] = "int twice(int n);\n", ["b.c"] = "#include \"b.h\"\nint twice(int n) { return n * 2; }\nint more(void) { return twice(4); }\n",
		["compile_commands.json"] = '[{"directory":"FOLDER","file":"a.c","arguments":["cc","-c","a.c"]},{"directory":"FOLDER","file":"b.c","arguments":["cc","-c","b.c"]}]' }, before = "return ", word = "twice", definition = "b.c", declaration = "b.h", uses = 4, problem = "missing", typed = "\nint other(void) { return twi", complete = "twice",
		later = { "b.h", "int thrice(int n);\n", "twice" } },
	TSC = { program = "tsc", open = "a.ts", files = { ["tsconfig.json"] = "{\"compilerOptions\":{\"strict\":true}}\n", ["a.ts"] = "import { twice } from \"./b\";\nconst x: string = twice(2);\n", ["b.ts"] = "export function twice(n: number): number { return n * 2; }\n", ["c.ts"] = "import { twice } from \"./b\";\ntwice(3);\n" },
		before = "string = ", word = "twice", definition = "b.ts", uses = 5, problem = "not assignable", typed = "\ntwi", complete = "twice", later = { "b.ts", "export function thrice(n: number): number { return n * 3; }\n", "no exported member" } },
	NIXD = { program = "nixd", open = "a.nix", files = { ["flake.nix"] = "{ outputs = _: { }; }\n", ["a.nix"] = "let\n  twice = n: n * 2;\n  unused = 3;\nin { x = twice 2; y = missing; z = twice 3; }\n" }, before = "x = ", word = "twice", definition = "a.nix", uses = 2, problem = "missing" },
}
for variable, case in pairs(OTHERS) do
	tests["one_of_others: " .. case.program] = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
		local is_there, path = pcall(support.program, variable)
		if not is_there then return end
		local own, folder = app(world, { bwrap = world.need("bwrap", "BWRAP"), [case.program] = path }), world.directory()
		for name, text in pairs(case.files) do folder.write(name, (text:gsub("FOLDER", function() return folder.path end))) end
		local field = own.open(folder.path .. "/" .. case.open)
		put_caret(field, case.before, case.word)
		local function heard() return table.concat(own.said, "; ") end
		field.help:go_to_definition()
		wait(world, function() return #own.opened > 0 or own.list or field:get_selection() ~= field.edited_text.caret or #own.said > 0 and own.said[#own.said] ~= "Searching…" end, "definition")
		local there = own.opened[1] and own.opened[1].path:match("[^/]*$") or field:get_selection() ~= select(2, field:get_selection()) and case.open
		eq(there == case.definition or there == case.declaration, true, "definition: " .. tostring(there) .. " " .. heard())
		-- One that reads the other files in the background knows more a little later.
		local count = 0
		for _ = 1, 20 do
			put_caret(field, case.before, case.word)
			own.said, own.opened, own.list = {}, {}, nil
			field.help:list_uses()
			wait(world, function() return own.list or #own.opened > 0 or #own.said > 0 and own.said[#own.said] ~= "Searching…" or select(2, field:get_selection()) ~= field:get_selection() end, "uses")
			count = own.list and #own.list.items or 1
			if count == case.uses then break end
			pause(world, 200)
		end
		eq(count, case.uses, "uses: " .. heard())
		field:set_editable(true)
		local function has(part) for _, one in ipairs(messages(field)) do if one:find(part, 1, true) then return true end end return false end
		wait(world, function() return has(case.problem) end, "the problem: " .. table.concat(messages(field), "; "))
		if case.later then
			folder.write(case.later[1], case.later[2])
			wait(world, function() return has(case.later[3]) end, "the changed file: " .. table.concat(messages(field), "; "))
			folder.write(case.later[1], case.files[case.later[1]])
		end
		if case.typed then
			field.edited_text:select(#field:get_text(), #field:get_text())
			field.edited_text:type_text(case.typed)
			pause(world, 1500)
			field.help:show_completions()
			wait(world, function() return field.help.popup or #own.said > 0 and own.said[#own.said]:find("^No") end, "completion")
			local all = {}
			for i, one in ipairs(field.help.popup and field.help.popup.popup_items or {}) do all[i] = one.label end
			eq(table.concat(all, "|"):find(case.complete, 1, true) ~= nil, true, "completion: " .. table.concat(all, "|") .. heard())
		end
		-- Switched off, it ends, and its problems go.
		own.set(case.program == "tsc" and "typescript" or case.program, false)
		wait(world, function() return count_running(world, folder.path) == 0 end, "it ends")
		eq(#messages(field), 0, "no problems without it")
	end)
end

tests.why_there_is_no_help = neighbors.create_test_in_new_neighbors_world(support, function(world, eq)
	local folder = world.directory()
	folder.write("a.c", "int a;\n")
	local function said(programs)
		local own = app(world, programs)
		local field = own.open(folder.path .. "/a.c")
		field.help:go_to_definition()
		wait(world, function() return #own.said > 0 end, "why")
		return own.said[1]
	end
	eq(said({}), "clangd isn't installed", "nothing is there")
	eq(said({ clangd = ROOT .. "/bin/luajit" }), "clangd needs bubblewrap, which isn't installed", "no bwrap")
end)

return tests
