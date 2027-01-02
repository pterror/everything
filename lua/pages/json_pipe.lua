-- Communicates with a browser engine in its own process through JSON messages, as Chromium's DevTools protocol and WebKit's inspector
-- protocol do. The engine reads from file descriptor 3 and writes to 4. Each message ends with a zero byte.
local output_splitting = require("programs.output_splitting")
local commands = require("commands.process_runner")
local json = require("web.json")
local path_capabilities = require("commands.path_capabilities")
local argument_list = require("commands.argument_list")

local M = {}

--: local Json = json.Json
-- The fields of a JSON object.
--: Fields = Map(String, Json)
-- Gets the result, or nil and an error message.
--: EngineResponseCallback = Function({ Optional(Json), Optional(String) }, {})
-- data_folder: a folder that the engine can write to. Each engine needs its own, never the profile of a user.
-- environment: additional environment variables.
--: PipeOptions = { program = commands.Program, data_folder = path_capabilities.PathCapability, environment = List(String) }
-- on_engine_message(message): called for each message that isn't a response.
-- on_ended(error_message): called when the process has exited, also after stop().
--: PipeCallbacks = { on_engine_message = Function({ Json }, {}), on_ended = Function({ String }, {}) }
--: is_data_type(PipeCallbacks)
-- send_engine_request(method, params, other_fields, callback): other_fields are added to the message beside `params`. The callback isn't called if
-- the process exits before it responds.
--: JsonPipe = { send_engine_request = Function({ String, Fields, Fields, EngineResponseCallback }, {}), stop = Function({}, {}) }

-- Large, because the accessibility tree of a page is as deep as the page itself.
local MAX_NESTING_DEPTH = 600
-- How much of the standard error is kept to describe why the process exited (bytes).
local MAX_STDERR_BYTES = 2000

function M.create_object(fields)
	--: is(fields, Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end
function M.create_list(items)
	--: is(items, List(Json))
	--: returns(Json)
	return { discriminator = "list", items = items }
end

-- Returns the value at a path of field names, or nil.
function M.find_nested_value(value, ...)
	--: is(value, Optional(Json))
	--: is(..., String)
	--: returns(Optional(Json))
	local current_value = value
	for _, name in ipairs({ ... }) do
		if type(current_value) ~= "table" or current_value.discriminator ~= "object" then return nil end
		current_value = current_value.fields[name]
	end
	return current_value
end
function M.find_nested_text(value, ...)
	--: is(value, Optional(Json)); is(..., String)
	--: returns(Optional(String))
	local nested_value = M.find_nested_value(value, ...)
	return type(nested_value) == "string" and nested_value or nil
end
function M.find_nested_number(value, ...)
	--: is(value, Optional(Json)); is(..., String)
	--: returns(Optional(Number))
	local nested_value = M.find_nested_value(value, ...)
	return type(nested_value) == "number" and nested_value or nil
end
-- Returns the items of the list at a path of field names, or an empty list if there is none.
function M.list_nested_items(value, ...)
	--: is(value, Optional(Json)); is(..., String)
	--: returns(List(Json))
	local nested_value = M.find_nested_value(value, ...)
	if type(nested_value) == "table" and nested_value.discriminator == "list" then return nested_value.items end
	return {}
end

-- Returns nil and an error message if the program can't be started.
function M.start_engine_process(options, arguments, callbacks)
	--: is(options, PipeOptions)
	--: is(arguments, List(String))
	--: is(callbacks, PipeCallbacks)
	--: returns(Optional(JsonPipe), Optional(String))
	local pending_callbacks, request_count, stderr_text = {}, 0, ""
	--: is(pending_callbacks, Map(Number, EngineResponseCallback))
	local raw_arguments = {} --: is(raw_arguments, List(argument_list.Argument))
	for _, argument in ipairs(arguments) do raw_arguments[#raw_arguments + 1] = argument_list.create_raw_argument(argument) end

	local function handle_message(text)
		--: is(text, String)
		--: returns()
		local message = json.parse(text, MAX_NESTING_DEPTH)
		if not message then return end
		local request_id = M.find_nested_number(message, "id")
		local callback = request_id and pending_callbacks[request_id]
		if not request_id or not callback then return callbacks.on_engine_message(message) end
		pending_callbacks[request_id] = nil
		local error_message = M.find_nested_text(message, "error", "message")
		if error_message then callback(nil, error_message) else callback(M.find_nested_value(message, "result") or M.create_object({})) end
	end
	local process, error_message = options.program:run(argument_list.create_call(options.program.name, {}, raw_arguments), { process_working_directory = options.data_folder, environment = options.environment, accepts_input = true, uses_separate_pipes = true, allows_network = nil, records_file_changes = nil }, {
		on_output = output_splitting.create_program_output_splitter("\0", handle_message),
		on_stderr = function(bytes) stderr_text = (stderr_text .. bytes):sub(-MAX_STDERR_BYTES) end,
		on_exit = function(exit_result)
			pending_callbacks = {}
			local last_stderr_line = stderr_text:match("([^\n]+)%s*$")
			callbacks.on_ended((exit_result.termination_signal and "ended by signal " .. exit_result.termination_signal or "ended with " .. (exit_result.process_exit_code or 0)) .. (last_stderr_line and ": " .. last_stderr_line or ""))
		end })
	if not process then return nil, error_message end
	local started_process = process
	local function send_engine_request(method, params, other_fields, callback)
		--: is(method, String); is(params, Fields); is(other_fields, Fields); is(callback, EngineResponseCallback)
		--: returns()
		request_count = request_count + 1
		pending_callbacks[request_count] = callback
		local message = { id = request_count, method = method, params = M.create_object(params) } --: is(message, Fields)
		for name, value in pairs(other_fields) do message[name] = value end
		started_process:write(json.serialize(M.create_object(message)) .. "\0")
	end
	return { send_engine_request = send_engine_request, stop = function() started_process:stop() end }
end

return M
