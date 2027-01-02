-- all.lua: checks the repository: the syntax and names of all Lua files, and at the same time the types of those that repository.lua lists for it. Also
-- compiles the modules that a web page uses to JavaScript, as lua/annotated_lua/page.lua does. Prints what each part found once it is done, and fails if there is any error.
-- all.lua [--check]: before that, it formats all Lua files, if repository.lua says that formatting is on. --check: it changes none, and fails if one isn't formatted.
local outside = ...
local programs = outside.programs()
local listed = require("annotated_lua.listed")
local repository = require("pdog.conventions")

-- A run takes up to 2 GB of memory and three cores, so at most two run at a time on a computer, whichever checkouts they are in. The others wait.
-- CHECK_WORKERS: so many more processes check types at the same time, each on a core of its own with up to 0.6 GB. Without it there are none.
programs.acquire_user_semaphore("pdog-check", 2)

local files = listed(programs.files, programs.root, function(path) return path:find("%.lua$") or path:find("^page/.*%.js$") end)
-- Alone, as the others read what it writes.
local is_formatted = programs.run(programs.create_annotated_lua_command({ "format.lua", "--all", unpack(outside.arguments) }), { working_directory = programs.root, input = files }) == 0

local jobs = {}
local function add_check_job(words)
	jobs[#jobs + 1] = { name = words[1], command = programs.create_annotated_lua_command(words), options = { working_directory = programs.root, input = files, output = "text", stderr = "output" } }
end
add_check_job({ "check.lua", "--workers", ("%d"):format(tonumber(programs.find_environment_variable("CHECK_WORKERS")) or 1), "--all" })
add_check_job({ "check_names.lua" })
-- The reading and writing of stored types have to be what their declarations give now, also where only a hash differs, which the checker doesn't see.
jobs[#jobs + 1] = { name = "write_stored_types.lua", command = programs.create_luajit_command({ programs.root .. "/lua/stored_values/types_from_annotations/write_stored_types.lua", "--check" }),
	options = { working_directory = programs.root, input = "", output = "text", stderr = "output" } }
add_check_job({ "to_js.lua", "--page", "--check", "entry=lua/vscode_extension/extension.lua:activate" })
-- The written test cases. Where a test also generates random programs, "1", "0" asks for none: those run only on GitHub (tests/all.lua).
for name in ("runner facts rename change vocabulary_check file_moves code_lookup duplicated_code_finder attack filled known signatures patterns messages document hostile growth syntax conventions undeclared_functions interfaces readonly readonly_growth stored_value_types"):gmatch("%S+") do
	add_check_job({ "tests/" .. name .. "_test.lua" })
end
for name in ("kept readonly_kept library language_server formatting"):gmatch("%S+") do add_check_job({ "tests/" .. name .. "_test.lua", "1", "0" }) end
add_check_job({ "tests/cache_test.lua" })
add_check_job({ "tests/names_test.lua", programs.native_path_from_path(programs.root) })
-- lua/pdog_tests/run.lua runs only those that a change can have affected. lua/pdog_tests/all.lua has those that are slow or need the development shell. They run on Linux only.
if programs.os == "Linux" then
	for _, name in ipairs(programs.list_names(programs.root .. "/lua/pdog_tests", "_test%.lua$")) do
		local own = name:gsub("_test%.lua$", "")
		jobs[#jobs + 1] = { name = own, command = programs.create_luajit_command({ programs.root .. "/lua/pdog_tests/run.lua", own }), options = { working_directory = programs.root, input = "", output = "text", stderr = "output" } }
	end
end
-- How many files check.lua and check_names.lua have to say that they checked, counted without listed.lua and without their own way of choosing them.
local wanted = { ["check.lua"] = 0, ["check_names.lua"] = 0 }
local is_foreign = {}
for _, folder in ipairs(repository.foreign) do is_foreign[folder .. "/"] = true end
local function count(folder)
	for _, name in ipairs(programs.list_names(programs.root .. "/" .. folder)) do
		local path = folder .. name
		if programs.files.find_file_type(programs.root .. "/" .. path) == "dir" and not programs.files.is_link(programs.root .. "/" .. path) then
			if name ~= ".git" and not is_foreign[path .. "/"] then count(path .. "/") end
		elseif path:sub(-4) == ".lua" then
			wanted["check_names.lua"] = wanted["check_names.lua"] + 1
			local typed, later = 0, 0
			for _, directory in ipairs(repository.typed_places) do typed = path:find(directory, 1, true) == 1 and math.max(typed, #directory) or typed end
			for _, directory in ipairs(repository.not_yet_typed) do later = path:find(directory, 1, true) == 1 and math.max(later, #directory) or later end
			if typed > later and not repository.untyped[path] then wanted["check.lua"] = wanted["check.lua"] + 1 end
		end
	end
end
count("")
local is_complete = true
local all_good = programs.run_all(jobs, 3, function(job, code, text)
	text = text:gsub("\n+$", "")
	outside.print(text)
	local counted = tonumber(text:match("%f[^\n%z]%a+: (%d+) files, "))
	if wanted[job.name] and counted ~= wanted[job.name] then
		is_complete = false
		outside.print(("%s checked %s files, but there are %d"):format(job.name, counted or "no", wanted[job.name]))
	end
	if code > 128 then outside.print(("%s was killed by signal %d, perhaps for want of memory: nothing is known about its part"):format(job.name, code - 128)) end
end)
-- Afterwards, as it takes what check.lua has kept.
local has_noticed = programs.run(programs.create_annotated_lua_command({ "tests/planted_test.lua" }), { working_directory = programs.root, input = files }) == 0
return all_good and is_formatted and is_complete and has_noticed
