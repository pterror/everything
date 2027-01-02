-- Runs one command of a program that has extensions, and gives what it wrote.
--
--   extension_command.run_extension_command({ command_program, command_working_directory, handed_environment, command_event_loop, program_called, given_words, changes_something }, told) -> whether it was started.
--     told: its standard output, once. One that takes too long is stopped: that fails, or is "unclear" for one that changes something. A failure says what the program wrote
local results = require("results")
local running = require("commands.process_runner")
local places = require("commands.path_capabilities")
local words = require("commands.argument_list")

local M = {}

-- Where and with what the commands of one program run.
--: ExtensionCommandSurroundings = { command_working_directory = places.PathCapability, handed_environment = List(String), command_event_loop = results.EventLoop }
--: is_data_type(ExtensionCommandSurroundings)
--: ExtensionCommandRequest = { given_words = List(String), changes_something = Boolean }
--: ExtensionCommand = {
--:   command_program = running.Program,
--:   program_called = String,
--:   command_working_directory = places.PathCapability,
--:   handed_environment = List(String),
--:   command_event_loop = results.EventLoop,
--:   given_words = List(String),
--:   changes_something = Boolean,
--: }
--: is_data_type(ExtensionCommand)
--: extends(ExtensionCommand, ExtensionCommandSurroundings)
--: extends(ExtensionCommand, ExtensionCommandRequest)

-- Installing can mean that others are fetched, and nothing says how far that is.
local LIST_MS, CHANGE_MS = 60000, 600000
-- What is kept of what a program says on standard error, in bytes.
local MOST_SAID = 65536

-- What went wrong, of all that a program writes on standard error.
local function reason(said, name)
	--: is(said, String); is(name, String)
	--: returns(String)
	if said:find("EACCES", 1, true) or said:find("EROFS", 1, true) or said:find("EPERM", 1, true) or said:find("NoPermissions", 1, true) then return "its extensions folder can't be written to" end
	for line in said:gmatch("[^\r\n]+") do
		if not line:find("^%s") and not line:find("Warning:", 1, true) and not line:find("^%(Use `") then
			local text = line:gsub("^Error: ", ""):gsub("%.+$", "")
			return name .. " says “" .. text .. "”"
		end
	end
	return name .. " didn't say why"
end

function M.run_extension_command(o, told)
	--: is(o, ExtensionCommand); is(told, results.ResultCallback(String))
	--: returns()
	local tools, called = o.command_event_loop, o.program_called
	local output, said, is_late, is_over, kept_bytes = {}, {}, false, false, 0 --: is(output, List(String)); is(said, List(String))
	local function late()
		--: returns()
	end
	local function finish(result)
		--: is(result, results.Result(String))
		--: returns()
		if is_over then return end
		is_over = true
		tools.schedule(late, nil)
		told(result)
	end
	local arguments = {} --: is(arguments, List(words.Argument))
	for i, one in ipairs(o.given_words) do arguments[i] = words.create_raw_argument(one) end
	local run, why = o.command_program:run(words.create_call(o.command_program.name, {}, arguments), { process_working_directory = o.command_working_directory, environment = o.handed_environment }, { on_output = function(bytes) output[#output + 1] = bytes end, on_stderr = function(bytes)
		if kept_bytes < MOST_SAID then said[#said + 1], kept_bytes = bytes, kept_bytes + #bytes end
	end, on_exit = function(ending)
		if ending.process_exit_code == 0 then return finish(results.success(table.concat(output))) end
		if is_late then
			local text = called .. " didn't answer in time"
			return finish(o.changes_something and { discriminator = "unclear", error_message = text } or results.failed(text))
		end
		finish(results.failed(reason(table.concat(said), called)))
	end })
	if not run then return finish(results.failed(called .. " can't be started: " .. (why or "unknown reason"))) end
	late = function()
		is_late = true
		run:stop()
	end
	tools.schedule(late, tools.now_ms() + (o.changes_something and CHANGE_MS or LIST_MS))
end

return M
