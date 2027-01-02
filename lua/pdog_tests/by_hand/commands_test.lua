-- commands/ and linux.commands with real programs: git, and what is shut in by bwrap. GIT and BWRAP say where these are.
local git = require("commands.made.git")
local manuals = require("linux.manuals")
local output = require("commands.output_reader")
local description = require("commands.command_description")
local words = require("commands.argument_list")
local support = ...
local eq = support.eq
local programs, open, each, check_program_pipes_at_file_descriptors_3_and_4 = require("pdog_tests.running_programs")(support)

local T = {}

function T.pipes_at_3_and_4_in_a_wall() check_program_pipes_at_file_descriptors_3_and_4(true) end

function T.a_repository_of_git()
	local commands, place, done, _, directory = programs()
	local program = open(commands, "git", "GIT")
	local how = { process_working_directory = place, records_file_changes = true }
	local _, said, ending = done(program, git.init.call({ git.init.quiet() }), how)
	eq(ending.process_exit_code, 0, said)
	directory.write("-a file", "one\n")
	how.records_file_changes = nil
	_, said, ending = done(program, git.add.call({ git.add.path(assert(place.create_child("-a file"))) }), how)
	eq(ending.process_exit_code, 0, said)
	local who = { "GIT_AUTHOR_NAME=A", "GIT_AUTHOR_EMAIL=a@example.invalid", "GIT_COMMITTER_NAME=A", "GIT_COMMITTER_EMAIL=a@example.invalid" }
	_, said, ending = done(program, git.commit.call({ git.commit.message("First; $(rm) 'it'\n\nmore") }), { process_working_directory = place, environment = who })
	eq(ending.process_exit_code, 0, said)
	-- %x00 is what git writes a zero byte for.
	local format = output.create_record_format({ { name = "%s", text = "" }, { name = "%an", text = "" }, { name = "%b", text = "" } }, "%x00")
	local text = done(program, git.log.call({ git.log.z(), git.log.format(format.format_text) }), how)
	local records = {}
	local reader = output.create_delimited_reader("\0", function(piece) records[#records + 1] = piece end)
	reader.push(text)
	reader.finish()
	eq(records[1], "First; $(rm) 'it'")
	eq(records[2], "A")
	_, said, ending = done(program, git.log.call({ git.log.text("no-such-branch") }), how)
	eq(ending.process_exit_code, 128)
	eq(output.parse_output_line(said, false).line_severity, "error")
end

function T.shut_in_it_sees_only_what_it_was_given()
	local commands, place, done, _, directory = programs(true)
	directory.write("given", "inside\n")
	local program = open(commands, "cat", "CAT")
	local given = assert(place.create_child("given"))
	eq(done(program, words.create_call("cat", {}, { { words = { given.path }, required_path_capabilities = { given } } }), { process_working_directory = place }), "inside\n")
	local _, said, ending = done(program, words.create_call("cat", {}, { words.create_raw_argument(support.root .. "/lua/pdog_tests/run.lua") }), { process_working_directory = place })
	eq(ending.process_exit_code, 1)
	eq(said:find("No such file", 1, true) ~= nil, true, said)
end

function T.given_one_thing_it_does_not_see_what_is_beside_it()
	local commands, place, done, _, directory = programs(true)
	directory.write("given", "inside\n")
	directory.write("beside", "secret\n")
	support.run(5, "mkdir", directory.path .. "/work")
	local program = open(commands, "sh", "SH")
	local given, work = assert(place.create_restricted_child("given", "read")), assert(place.create_restricted_child("work", "write"))
	local function run(script) return done(program, words.create_call("sh", {}, { words.create_raw_argument("-c"), words.create_raw_argument(script), words.create_raw_argument("sh"), { words = { given.path }, required_path_capabilities = { given } } }), { process_working_directory = work }) end
	local got, said = run('read x < "$1"; echo "$x"')
	eq(got, "inside\n", said)
	eq(select(3, run('read x < "${1%given}beside"')).process_exit_code ~= 0, true)
	assert(select(3, run('echo x > "$1"')).process_exit_code ~= 0)
	eq(directory.read("given"), "inside\n")
	eq(select(3, run("echo x > made")).process_exit_code, 0)
	eq(directory.read("work/made"), "x\n")
	eq(given.create_restricted_child("x", "write"), nil)
	eq(place.create_restricted_child("../up", "read"), nil)
end

function T.limits_of_memory_and_time()
	for _, walled in ipairs({ false, true }) do
		local commands, place, done = programs(walled)
		local program = open(commands, "sh", "SH")
		local function run(script, limits) return select(3, done(program, words.create_call("sh", {}, { words.create_raw_argument("-c"), words.create_raw_argument(script) }), { process_working_directory = place, resource_limits = limits })) end
		-- A variable of 2^24 letters
		local grow = "a=x; i=0; while [ $i -lt 24 ]; do a=$a$a; i=$((i+1)); done; exit 0"
		eq(run(grow, { max_memory_bytes = 2 ^ 30 }).process_exit_code, 0)
		eq(run(grow, { max_memory_bytes = 2 ^ 24 }).process_exit_code ~= 0, true)
		local ending = run("while :; do :; done", { max_memory_bytes = 2 ^ 30, max_duration_seconds = 0.3 })
		eq(ending.has_exceeded_time_limit, true)
		eq(ending.was_stopped, false)
		eq(ending.duration_ms >= 300 and ending.duration_ms < 5000, true, ending.duration_ms)
		eq(run("exit 3", { max_memory_bytes = 2 ^ 30, max_duration_seconds = 60 }).process_exit_code, 3)
	end
end

function T.the_pages_that_are_installed()
	local git_path = assert(support.files.realpath(support.program("GIT", "git")))
	local directory = git_path:gsub("/bin/[^/]*$", "") .. "/share/man"
	local pages = manuals.create_manual_pages({ manual_files = support.files, decompress = support.zlib.decompress, manual_folder_paths = { directory } })
	local commands, problems = pages.read_commands("git")
	eq(#problems, 0)
	eq(#commands > 100, true)
	for _, command in ipairs(commands) do
		if table.concat(command.command_path, " ") == "git log" then
			local _, found = description.find_option(command, "--max-count")
			eq(found.value_placement .. " " .. found.values[1].name .. ":" .. found.values[1].command_value_type, "equals number:number")
		end
	end
end

return each(T)
