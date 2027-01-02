-- commands/ and linux.commands: reading what describes a command, writing what it's called with, and running it.
local blocks = require("commands.text_blocks")
local description = require("commands.command_description")
local output = require("commands.output_reader")
local sources = require("commands.description_reader")
local words = require("commands.argument_list")
local support = ...
local eq = support.eq
local programs, open, each, check_program_pipes_at_file_descriptors_3_and_4 = require("pdog_tests.running_programs")(support)

local T = {}

local function read(name, text)
	local commands = sources.read_descriptions(name, text, function() return nil end)
	return commands[1] or error("nothing was read"), commands
end
-- An option as one text: names, how the value follows, its kind and choices.
local function shown(command, name)
	local _, found = description.find_option(command, name)
	if not found then return "none" end
	local parts = { name, found.value_placement }
	for _, value in ipairs(found.values) do
		parts[#parts + 1] = (value.is_optional and "?" or "") .. value.name .. ":" .. value.command_value_type .. (value.has_only_listed_choices and "=" .. table.concat(value.choices, "/") or "")
	end
	return table.concat(parts, " ")
end

function T.a_manual_page_for_man()
	local command = read("ls.1", [[
.TH LS 1
.SH NAME
ls \- list directory contents
.SH SYNOPSIS
.B ls
[\fI\,OPTION\/\fR]... [\fI\,FILE\/\fR]...
.SH DESCRIPTION
.TP
\fB\-a\fR, \fB\-\-all\fR
do not ignore entries starting with .
.TP
\fB\-\-color\fR[=\fI\,WHEN\/\fR]
color the output WHEN
.TP
\fB\-w\fR, \fB\-\-width\fR=\fI\,COLS\/\fR
set output width
.SS "Exit status:"
.TP
0
if OK,
.TP
2
if serious trouble
]])
	eq(command.summary, "list directory contents")
	eq(shown(command, "-a"), "-a next")
	eq(shown(command, "--color"), "--color equals ?WHEN:text")
	eq(shown(command, "-w"), "-w next COLS:text")
	eq(shown(command, "--width"), "--width equals COLS:text")
	eq(#command.synopsis_forms, 1)
	eq(command.synopsis_forms[1].operands[1].command_value_type, "path")
	eq(command.synopsis_forms[1].operands[1].is_repeatable, true)
	eq(#command.exit_statuses, 2)
	eq(command.exit_statuses[2].text, "if serious trouble")
end

function T.a_manual_page_of_bsd()
	local command, all = read("got.1", [[
.Dd $Mdocdate$
.Dt GOT 1
.Os
.Sh NAME
.Nm got
.Nd Game of Trees
.Sh SYNOPSIS
.Nm
.Op Fl hV
.Ar command
.Op Ar arg ...
.Sh DESCRIPTION
The commands are as follows:
.Bl -tag -width checkout
.It Xo
.Cm init
.Op Fl b Ar branch
.Ar repository-path
.Xc
Create a new repository.
.Bl -tag -width Ds
.It Fl b Ar branch
Make HEAD point there.
.El
.El
]])
	eq(shown(command, "-h"), "-h next")
	eq(shown(command, "-V"), "-V next")
	eq(command.subcommands[1].name, "init")
	eq(table.concat(all[2].command_path, " "), "got init")
	eq(shown(all[2], "-b"), "-b next branch:text")
	eq(all[2].synopsis_forms[1].operands[1].name, "repository-path")
end

function T.macros_and_conditions_of_a_page_are_carried_out()
	local command = read("x.1", [[
.de OPT
.TP
\fB\-\\$1\fR \fI\\$2\fR
..
.ie n .ds Aq \(aq
.el .ds Aq '
.TH X 1
.SH NAME
x \- y
.SH OPTIONS
.OPT size number
Of it.
.if t \{\
.OPT never seen
\}
.if !t .OPT seen
.OPT format type
]])
	eq(shown(command, "-size"), "-size next number:number")
	eq(shown(command, "-never"), "none")
	eq(shown(command, "-seen"), "-seen next")
end

function T.what_programs_print_for_help()
	local command = read("pijul record.help", [[
Creates a new change

Usage: pijul record [OPTIONS] [PREFIXES]...

Options:
  -m, --message <MESSAGE>      Set the change message
      --amend [<AMEND>]        Amend this change
      --algorithm <ALGORITHM>  Which to use
                               [possible values: patience, histogram]
]])
	eq(shown(command, "-m"), "-m next MESSAGE:text")
	eq(shown(command, "--amend"), "--amend next ?AMEND:text")
	eq(shown(command, "--algorithm"), "--algorithm next ALGORITHM:text=patience/histogram")
	command = read("svn commit.help", "commit (ci): Send changes.\nusage: commit [PATH...]\n\nValid options:\n  -q [--quiet]             : print nothing\n  -m [--message] ARG       : the message\n")
	eq(shown(command, "--quiet"), "--quiet next")
	eq(shown(command, "--message"), "--message next ARG:text")
	eq(command.options[2].text, "the message")
	command = read("magick.help", "Usage: magick [ {option} | {image} ... ] {output_image}\n\nImage Settings:\n  -blur geometry       reduce noise\n  -negate              the other colors\n")
	eq(shown(command, "-blur"), "-blur next geometry:text")
	eq(shown(command, "-negate"), "-negate next")
end

function T.commands_with_options_of_their_own_on_one_page()
	local first, all = read("x.8", ".TH X 8\n.SH NAME\nx \\- y\n.SH SYNOPSIS\n\\fBx\\fR stop\n.SH OPTIONS\n.SS \"x stop [\\fIoptions\\fR]\"\n.PP\n\\fB\\-s\\fR, \\fB\\-\\-soon\\fR\n.RS 4\nSoon.\n.RE\n"
		.. ".SS \"x go [\\fIoptions\\fR]\"\n.PP\n\\fB\\-s\\fR, \\fB\\-\\-slow\\=N\\fR\n.RS 4\nSlowly.\n.RE\n")
	eq(first.command_path[1], "x")
	local by_name = {}
	for _, command in ipairs(all) do by_name[table.concat(command.command_path, " ")] = command end
	eq(shown(by_name["x stop"], "--slow"), "none")
	eq(shown(by_name["x stop"], "--soon"), "--soon next")
	eq(shown(by_name["x go"], "--slow"), "--slow equals N:number")
end

function T.names_in_columns_and_after_commas()
	local command = read("x.help", "Usage: x [options]\n\nOptions:\n -v,  --verbose     Print more\n      --quiet       Print less\n -D   --dry         Print only\n")
	eq(shown(command, "--verbose"), "--verbose next")
	eq(shown(command, "--quiet"), "--quiet next")
	eq(shown(command, "--dry"), "--dry next")
	command = read("x.1", ".Dd x\n.Dt X 1\n.Os\n.Sh NAME\n.Nm x\n.Nd y\n.Sh OPTIONS\n.Bl -tag\n.It Fl A , -askpass\nAsks.\n.El\n")
	eq(shown(command, "--askpass"), "--askpass next")
end

function T.completions_for_fish()
	local command, all = read("x.fish", [[
complete -c x -s q -l quiet -d 'Say nothing'
complete -c x -l file -r -d "Read this"
complete -c x -l when -x -a 'always never'
complete -c x -n '__fish_seen_subcommand_from add' -l force
]])
	eq(shown(command, "--quiet"), "--quiet equals")
	eq(shown(command, "--file"), "--file equals value:path")
	eq(command.options[3].names[1].values[1].choices[2], "never")
	eq(table.concat(all[2].command_path, " "), "x add")
end

function T.a_call_is_refused_if_it_does_not_fit()
	local command = read("x.help", "Usage: x [OPTIONS] FILE\n\nOptions:\n  -n, --count=NUM  how many\n  --color=(always|never)  when\n  -v  more\n")
	local function why(name, values)
		local argument, reason = words.create_option(command, name, values)
		return argument and table.concat(argument.words, " ") or reason
	end
	eq(why("--count", { 3 }), "--count=3")
	eq(why("-n", { 3 }), "-n 3")
	eq(why("--count", { "three" }), "--count takes a number, not three")
	eq(why("--color", { "maybe" }), "--color takes one of always, never, not maybe")
	eq(why("--count", {}), "--count takes 1 values, not 0")
	eq(why("--missing", {}), "x has no option --missing")
	local _, reason = words.create_operand("-rf")
	eq(reason, "'-rf' would be taken for an option")
	eq((pcall(words.create_raw_argument, "a\0b")), false)
end

function T.what_is_written_while_it_works()
	local all = {}
	local reader = output.create_line_reader(function(said) all[#all + 1] = said end)
	reader.push("Receiving objects:  45% (9/20)\rReceiving ob")
	reader.push("jects: 100% (20/20), done.\nfatal: it broke\nframe=  10 fps=2.5 time=00:00:01\r")
	reader.finish()
	eq(#all, 4)
	eq(all[1].percent, 45)
	eq(all[1].completed_item_count, 9)
	eq(all[1].total_item_count, 20)
	eq(all[1].is_transient, true)
	eq(all[2].is_transient, false)
	eq(all[3].line_severity, "error")
	eq(all[4].key_value_pairs.time, "00:00:01")
end

-- What runs programs, and a directory for them, which `apart` takes away again.
local directories = {}

function T.pipes_at_3_and_4() check_program_pipes_at_file_descriptors_3_and_4(false) end

function T.a_program_that_is_missing_or_not_given()
	local commands, place, done, _, directory = programs()
	local _, _, refusal = commands.open("/nonexistent/program")
	eq(refusal, "missing")
	directory.write("plain", "text")
	local program = assert(commands.open(place.path .. "/plain"))
	local run, _, second = done(program, words.create_call("plain", {}, {}), { process_working_directory = place })
	eq(run, nil)
	eq(second, "not_allowed")
	-- Another one's place.
	local stranger = require("commands.path_capabilities")().issue_capability("/etc", "read")
	_, _, second = done(program, words.create_call("plain", {}, { { words = { "x" }, required_path_capabilities = { stranger } } }), { process_working_directory = place })
	eq(second, "not_allowed")
	-- One that was changed or made up by whoever holds another. cat really starts, so only the capability can be what is refused.
	local cat = open(commands, "cat", "CAT")
	local function refusal_of(given)
		local _, _, reason = done(cat, words.create_call("cat", {}, { { words = { "/dev/null" }, required_path_capabilities = { given } } }), { process_working_directory = place })
		return reason
	end
	eq(refusal_of(place) ~= "not_allowed", true)
	local made_up = { path = "/etc", root_path = "/etc", access = "write" }
	local reachable = rawget(place, "issued_capabilities")
	if reachable then reachable[made_up] = true end
	eq(refusal_of(made_up), "not_allowed", "made up")
	local changed = assert(place.create_child("plain"))
	changed.root_path = "/etc"
	eq(refusal_of(changed), "not_allowed", "changed")
	eq(assert(changed.create_child("x")).root_path, place.root_path)
	eq(getmetatable(place), nil)
	_, _, second = done(program, words.create_call("other", {}, {}), { process_working_directory = place })
	eq(second, "wrong")
	eq(place.create_child("../up"), nil)
	eq(place.create_child("/etc"), nil)
end

function T.much_in_both_directions_and_nothing_waits()
	local commands, place, done = programs()
	local program = open(commands, "cat", "CAT")
	local much = ("0123456789abcdef"):rep(65536 * 3)
	local text, _, ending = done(program, words.create_call("cat", {}, {}), { process_working_directory = place }, much)
	eq(ending.process_exit_code, 0)
	eq(#text, #much)
	eq(text == much, true)
end

function T.it_can_be_stopped()
	local commands, place, _, finish = programs()
	local program = open(commands, "sleep", "SLEEP")
	local ending
	local run = assert(program:run(words.create_call("sleep", {}, { words.create_raw_argument("1000") }), { process_working_directory = place }, { on_exit = function(e) ending = e end }))
	run:stop()
	finish(function() return ending end)
	eq(ending.was_stopped, true)
	eq(ending.termination_signal, support.libc.SIGTERM)
	eq(ending.process_exit_code, nil)
end

function T.holding_makes_the_program_wait()
	local commands, place, _, finish = programs()
	local program = open(commands, "yes", "YES")
	local got, ending = 0, nil
	local run = assert(program:run(words.create_call("yes", {}, {}), { process_working_directory = place }, { on_output = function(bytes) got = got + #bytes end, on_exit = function(e) ending = e end }))
	finish(function() return got > 0 end)
	run:pause_reading()
	local before, from = got, support.now_ms()
	finish(function() return support.now_ms() - from > 100 end)
	eq(got, before)
	run:resume_reading()
	finish(function() return got > before end)
	run:stop()
	finish(function() return ending end)
	eq(ending.was_stopped, true)
end

function T.blocks_keep_text_and_fonts_together()
	local text, fonts = blocks.collapse_spaces("  a  bc ", "RRBRRIIR")
	eq(text, "a bc")
	eq(#fonts, #text)
end

return each(T)
