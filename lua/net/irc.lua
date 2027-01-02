-- A client for Internet Relay Chat (RFC 2812). The commands with their parameters and the replies are extracted from the RFC to
-- data/net/irc.txt; data/net/irc.added.txt has what can't be extracted.
--
-- The result of an operation is the list of its replies: { reply, parameters } and the parameters that the RFC names. subscribe_to_events()
-- reports what other users do. event_name is the command, such as "PRIVMSG" for a message, and the value is { from, parameters }.
--
-- The RFC doesn't define when the reply to a command is complete. Therefore the client sends a PING after each command, whose PONG can only
-- follow the replies. A PING also shows whether a silent server is still there.
--
-- Not supported: extensions that are newer than the RFC (CAP, SASL, message tags).
local json = require("web.json")
local reconnecting_session = require("net.reconnecting_session")
local results = require("results")
local schema = require("net.json_schema")
local services = require("net.service")
local streams = require("net.streams")
local types = require("net.service_types")
local utf8 = require("unicode.utf8")

local M = {}

--: local Json = json.Json
--: local Fields = schema.Fields
--: Parameter = { name = String, is_required = Boolean, separator = String }
--: Reply = { name = String, parameter_names = List(String) }
--: IrcProtocol = { service_description = services.Service, parameters_by_command = Map(String, List(Parameter)), reply_by_number = Map(String, Reply) }
--: IrcUser = { initial_nickname = String, user_name = String, real_name = String, password = Optional(String) }
--: IrcMessage = { from = String, command = String, parameters = List(String) }
--: IrcCommand = { command_text = String, on_ended = Function({ services.CallOutcome }, {}) }
-- remove_unsent_command(command): Returns false if the command has already been sent.
--: IrcSession = { send_command = Function({ IrcCommand }, {}), remove_unsent_command = Function({ IrcCommand }, { Boolean }), close = Function({}, {}) }

-- RESPONSE_TIMEOUT_MS: Without a response for this long, the connection counts as lost. PING_INTERVAL_MS: The server is asked after this
-- long without a message.
local RESPONSE_TIMEOUT_MS, PING_INTERVAL_MS = 60000, 120000
-- Includes "\r\n" (RFC 2812, section 2.3).
local MAX_MESSAGE_BYTES = 512

local EFFECT_BY_COMMAND = { MODE = "idempotent", TOPIC = "idempotent", NICK = "idempotent", JOIN = "idempotent", PART = "idempotent", AWAY = "idempotent", INVITE = "idempotent", OPER = "idempotent", PRIVMSG = "non_idempotent", NOTICE = "non_idempotent", SQUERY = "non_idempotent", WALLOPS = "non_idempotent", KICK = "idempotent", KILL = "idempotent" }
--: is(EFFECT_BY_COMMAND, Map(String, OneOf("read_only", "idempotent", "non_idempotent", "unknown")))
local READ_ONLY_COMMANDS = { NAMES = true, LIST = true, MOTD = true, LUSERS = true, VERSION = true, STATS = true, LINKS = true, TIME = true, TRACE = true, ADMIN = true, INFO = true, SERVLIST = true, WHO = true, WHOIS = true, WHOWAS = true, USERS = true, USERHOST = true, ISON = true, PING = true }
--: is(READ_ONLY_COMMANDS, Set(String))
-- Commands that the client sends itself or that only servers and services use.
local RESERVED_COMMANDS = { PASS = true, USER = true, QUIT = true, SERVICE = true, PONG = true, ERROR = true, PING = true }
--: is(RESERVED_COMMANDS, Set(String))

local function parse_parameters(text)
	--: is(text, String)
	--: returns(List(Parameter))
	local parameters, depth, position, count_by_name = {}, 0, 1, {}
	--: is(parameters, List(Parameter)); is(count_by_name, Map(String, Number))
	while position <= #text do
		local separator, repeated_name, end_position = text:match("^%*%(%s*(%S+)%s*<([^>]+)>%s*%)()", position)
		if separator and repeated_name and end_position then
			-- "<a> *( "," <a> )": The previous parameter, repeated.
			local last_parameter = parameters[#parameters]
			separator = separator == "SPACE" and " " or separator:gsub('"', "")
			if last_parameter and last_parameter.name == repeated_name then last_parameter.separator = separator else parameters[#parameters + 1] = { name = repeated_name, is_required = false, separator = separator } end
			position = end_position
			continue
		end
		local name, name_end = text:match("^<([^>]+)>()", position)
		if name and name_end then
			local count = (count_by_name[name] or 0) + 1
			count_by_name[name] = count
			parameters[#parameters + 1] = { name = count > 1 and name .. " " .. count or name, is_required = depth == 0, separator = "" }
			position = name_end
			continue
		end
		local character = text:sub(position, position)
		if character == "[" then depth = depth + 1 elseif character == "]" then depth = depth - 1 end
		position = position + 1
	end
	return parameters
end

-- rfc_text: data/net/irc.txt followed by data/net/irc.added.txt.
function M.protocol_from_text(text)
	--: is(text, String)
	--: returns(IrcProtocol)
	local parameters_by_command, reply_by_number, documentation_by_command = {}, {}, {}
	--: is(parameters_by_command, Map(String, List(Parameter))); is(reply_by_number, Map(String, Reply)); is(documentation_by_command, Map(String, String))
	for line in text:gmatch("[^\n]+") do
		local entry_kind, column_2, column_3, column_4 = line:match("^(%l+)\t([^\t]*)\t([^\t]*)\t?(.*)$")
		if entry_kind == "command" and column_2 and column_3 then parameters_by_command[column_2], documentation_by_command[column_2] = parse_parameters(column_3), column_4 or ""
		elseif entry_kind == "reply" and column_2 and column_3 then
			local parameter_names = {}
			--: is(parameter_names, List(String))
			-- In "<nick> <user> <host> * :<real name>", each name is one word, and the one after ":" is the rest of the line.
			local leading_words, last_parameter = (column_4 or ""):match("^(.-) ?:(.*)$")
			local word_pattern = (leading_words or column_4 or ""):gsub("<([^>]*)>", function(parameter_name)
				--: is(parameter_name, String)
				return "<" .. parameter_name:gsub(" ", "\1") .. ">"
			end)
			for word in word_pattern:gmatch("%S+") do parameter_names[#parameter_names + 1] = (word:match("^<([^>]*)>$") or ""):gsub("\1", " ") end
			if last_parameter then parameter_names[#parameter_names + 1] = last_parameter:match("^%-? ?<([^>]*)>$") or "text" end
			reply_by_number[column_2] = { name = column_3, parameter_names = parameter_names }
		end
	end
	local operations = {}
	--: is(operations, List(services.Operation))
	local reply_type = { discriminator = "record", fields = { { name = "reply", data_type = { discriminator = "text" }, is_required = true }, { name = "parameters", data_type = { discriminator = "list", element_type = { discriminator = "text" } }, is_required = true } }, additional_fields_type = { discriminator = "text" } }
	--: is(reply_type, types.DataType)
	for name, parameters in pairs(parameters_by_command) do
		if not RESERVED_COMMANDS[name] then
			local fields = {}
			--: is(fields, List(types.Field))
			for _, parameter in ipairs(parameters) do
				local data_type = { discriminator = "text" }
				--: is(data_type, types.DataType)
				if parameter.separator ~= "" then data_type = { discriminator = "list", element_type = { discriminator = "text" } } end
				fields[#fields + 1] = { name = parameter.name, data_type = data_type, is_required = parameter.is_required }
			end
			operations[#operations + 1] = { name = name, documentation = documentation_by_command[name] or "", argument_data_type = { discriminator = "record", fields = fields, additional_fields_type = nil }, result_data_type = { discriminator = "list", element_type = reply_type }, effect = READ_ONLY_COMMANDS[name] and "read_only" or EFFECT_BY_COMMAND[name] or "unknown", has_partial_results = false, is_deprecated = false }
		end
	end
	table.sort(operations, function(a, b) return a.name < b.name end)
	return { service_description = { name = "IRC", description = "", operations = operations, named_types = {}, gaps = {} }, parameters_by_command = parameters_by_command, reply_by_number = reply_by_number }
end

function M.format_command(protocol, name, arguments)
	--: is(protocol, IrcProtocol)
	--: is(name, String)
	--: is(arguments, services.Arguments)
	--: returns(String)
	local parts, parameters = { name }, protocol.parameters_by_command[name] or {}
	--: is(parts, List(String))
	local last = 0
	for i, parameter in ipairs(parameters) do if arguments[parameter.name] ~= nil then last = i end end
	for i, parameter in ipairs(parameters) do
		local value = arguments[parameter.name]
		if value ~= nil then
			local words = {}
			--: is(words, List(String))
			for _, item in ipairs(schema.items_from_json(value) or { value }) do words[#words + 1] = type(item) == "string" and item or "" end
			for _, word in ipairs(words) do
				if word:find("[%z\r\n]") then error(parameter.name .. ": a line can't go on", 0) end
				-- Only the last parameter can be empty or contain spaces (section 2.3.1).
				if (word:find(" ", 1, true) or word == "" or word:sub(1, 1) == ":" or parameter.separator == "," and word:find(",", 1, true)) and (i < last or parameter.separator ~= "") then error(parameter.name .. ": can't be " .. json.serialize(word), 0) end
			end
			local text = table.concat(words, parameter.separator)
			parts[#parts + 1] = (text == "" or text:find(" ", 1, true) and parameter.separator ~= " " or text:sub(1, 1) == ":") and ":" .. text or text
		end
	end
	local text = table.concat(parts, " ")
	if #text + 2 > MAX_MESSAGE_BYTES then error("longer than " .. MAX_MESSAGE_BYTES - 2 .. " bytes", 0) end
	return text
end

local function parse_message(line)
	--: is(line, String)
	--: returns(IrcMessage)
	-- "@tags" are newer than the RFC and are ignored.
	local sender, content = line:gsub("^@%S+ +", ""):match("^:(%S+) +(.*)$")
	local unprefixed = content or line:gsub("^@%S+ +", "")
	local leading_words, last_parameter = unprefixed:match("^(.-) +:(.*)$")
	local parameters, command = {}, nil
	--: is(parameters, List(String)); is(command, Optional(String))
	for word in (leading_words or unprefixed):gmatch("%S+") do if command then parameters[#parameters + 1] = word else command = word end end
	if last_parameter then parameters[#parameters + 1] = last_parameter end
	return { from = sender or "", command = command or "", parameters = parameters }
end

local function json_from_texts(texts)
	--: is(texts, List(String))
	--: returns(Json)
	local items = {}
	--: is(items, List(Json))
	-- Some clients still write Latin-1.
	for i, text in ipairs(texts) do items[i] = json.is_utf8(text) and text or text:gsub("[\128-\255]", function(byte_text)
		--: is(byte_text, String)
		return utf8.encode_code_point(byte_text:byte() or 0)
	end) end
	return { discriminator = "list", items = items }
end

local function create_session_opener(event_loop, connector, protocol, user, on_event)
	--: is(event_loop, results.EventLoop)
	--: is(connector, streams.Connector)
	--: is(protocol, IrcProtocol)
	--: is(user, IrcUser)
	--: is(on_event, Function({ services.ServiceEvent }, {}))
	--: returns(reconnecting_session.SessionOpener(IrcSession))
	return function(on_opened, on_lost)
		--: is(on_opened, reconnecting_session.SessionOpenedCallback(IrcSession))
		--: is(on_lost, Function({ String }, {}))
		local link = nil
		--: is(link, Optional(streams.Link))
		local received, last_ping_number, nickname, is_open, is_over = "", 0, user.initial_nickname, false, false
		local queued_commands, current_command, replies, error_reply, closing_message = {}, nil, {}, nil, nil
		--: is(queued_commands, List(IrcCommand)); is(current_command, Optional(IrcCommand)); is(replies, List(Json)); is(error_reply, Optional(Reply)); is(closing_message, Optional(String))
		local error_message = ""
		local on_timeout
		local function finish(finish_reason, outcome)
			--: is(finish_reason, String)
			--: is(outcome, Optional(services.CallOutcome))
			--: returns()
			if is_over then return end
			is_over = true
			event_loop.schedule(on_timeout, nil)
			local open_link = link
			if open_link then open_link:close() end
			local end_reason, current = closing_message or finish_reason, current_command
			current_command = nil
			if current then current.on_ended({ discriminator = "unclear", error_message = end_reason }) end
			for _, queued_command in ipairs(queued_commands) do queued_command.on_ended({ discriminator = "not now", error_message = end_reason, retry_after_ms = nil }) end
			queued_commands = {}
			if is_open then on_lost(end_reason) else on_opened(nil, end_reason, outcome) end
		end
		local is_ping_pending = false
		local function send_line(text)
			--: is(text, String)
			--: returns()
			local open_link = link
			if open_link then open_link:send(text .. "\r\n") end
		end
		function on_timeout()
			if is_ping_pending or current_command or not is_open then return finish("no answer for " .. RESPONSE_TIMEOUT_MS / 1000 .. " s") end
			is_ping_pending = true
			send_line("PING :still")
			event_loop.schedule(on_timeout, event_loop.now_ms() + RESPONSE_TIMEOUT_MS)
		end
		local function start_next_command()
			if current_command or is_over or not is_open then return end
			local next_command = table.remove(queued_commands, 1)
			if not next_command then return end
			last_ping_number = last_ping_number + 1
			current_command, replies, error_reply = next_command, {}, nil
			send_line(next_command.command_text .. "\r\nPING :" .. last_ping_number)
			event_loop.schedule(on_timeout, event_loop.now_ms() + RESPONSE_TIMEOUT_MS)
		end

		local function handle_line(line)
			--: is(line, String)
			--: returns()
			local message = parse_message(line)
			local command, parameters = message.command, message.parameters
			if command == "PING" then return send_line("PONG :" .. (parameters[1] or "")) end
			local last = parameters[#parameters] or ""
			if command == "ERROR" then
				closing_message = last
				return
			end
			if command == "PONG" and not is_open then
				if last ~= "open" then return end
				is_open = true
				on_opened({ send_command = function(new_command)
					--: is(new_command, IrcCommand)
					queued_commands[#queued_commands + 1] = new_command
					start_next_command()
				end, remove_unsent_command = function(unwanted_command)
					--: is(unwanted_command, IrcCommand)
					for i, queued_command in ipairs(queued_commands) do if queued_command == unwanted_command then table.remove(queued_commands, i) return true end end
					return false
				end, close = function() finish("closed") end }, nil)
				return start_next_command()
			end
			if command == "PONG" then
				local current = current_command
				if current and last == tostring(last_ping_number) then
					current_command = nil
					local first_error, value = error_reply, { discriminator = "list", items = replies }
					--: is(value, Json)
					if first_error then
						-- RFC 2812, section 5: "Please wait a while and try again."
						if first_error.name == "RPL_TRYAGAIN" or first_error.name == "ERR_UNAVAILRESOURCE" then current.on_ended({ discriminator = "not now", error_message = error_message, retry_after_ms = nil })
						else current.on_ended({ discriminator = "refused", code = first_error.name, error_message = error_message, value = value }) end
					else current.on_ended({ discriminator = "answer", value = value, deviations = {} }) end
					start_next_command()
				end
				return
			end
			if command:find("^%d%d%d$") then
				local unknown = { name = command, parameter_names = {} }
				--: is(unknown, Reply)
				local reply = protocol.reply_by_number[command] or unknown
				-- The first parameter is the recipient.
				local reply_parameters, fields = {}, {}
				--: is(reply_parameters, List(String)); is(fields, Fields)
				for i = 2, #parameters do reply_parameters[i - 1] = parameters[i] end
				local texts = json_from_texts(reply_parameters)
				for i, name in ipairs(reply.parameter_names) do
					local parameter = (schema.items_from_json(texts) or {})[i]
					if name ~= "" and parameter ~= nil and #reply.parameter_names == #reply_parameters then fields[name] = parameter end
				end
				fields.reply, fields.parameters = reply.name, texts
				local value = { discriminator = "object", fields = fields }
				--: is(value, Json)
				local is_error = command >= "400" and command < "600" or reply.name == "RPL_TRYAGAIN"
				if not is_open then
					if command == "001" then
						nickname = parameters[1] or nickname
						-- The replies to the login come before the response to this PING.
						return send_line("PING :open")
					end
					if is_error and command ~= "422" then
						local reason = last
						-- A nickname that is taken now can be free later.
						if command == "433" or command == "436" or command == "437" then return finish(reason, { discriminator = "not now", error_message = reason, retry_after_ms = nil }) end
						return finish(reason, { discriminator = "refused", code = reply.name, error_message = reason, value = value })
					end
					return
				end
				if not current_command then return on_event({ discriminator = "changed", event_name = reply.name, value = value }) end
				replies[#replies + 1] = value
				if is_error and not error_reply then error_reply, error_message = reply, last end
				return
			end
			local sender_nickname = message.from:match("^[^!]*") or ""
			if command == "NICK" and sender_nickname == nickname then nickname = parameters[1] or nickname end
			on_event({ discriminator = "changed", event_name = command, value = { discriminator = "object", fields = { from = message.from, parameters = json_from_texts(parameters) } } })
		end
		local function on_bytes(bytes)
			--: is(bytes, String)
			--: returns()
			received, is_ping_pending = received .. bytes, false
			event_loop.schedule(on_timeout, event_loop.now_ms() + (current_command and RESPONSE_TIMEOUT_MS or is_open and PING_INTERVAL_MS or RESPONSE_TIMEOUT_MS))
			while not is_over do
				local line, next_position = received:match("^([^\n]*)\n()")
				if not line or not next_position then
					if #received > 65536 then finish("a line without an end") end
					return
				end
				received = received:sub(next_position)
				line = line:gsub("\r$", "")
				if line ~= "" then handle_line(line) end
			end
		end
		local cancel = connector.open(function(stream, connect_error)
			if not stream then return finish(connect_error or "it can't be reached") end
			link = streams.create_link(stream, { on_data = on_bytes, on_ended = function(reason) finish(reason == "closed" and "the server ended the connection" or reason) end })
			if user.password then send_line(M.format_command(protocol, "PASS", { password = user.password })) end
			send_line(M.format_command(protocol, "NICK", { nickname = user.initial_nickname }))
			send_line(M.format_command(protocol, "USER", { user = user.user_name, mode = "0", unused = "*", realname = user.real_name }))
			event_loop.schedule(on_timeout, event_loop.now_ms() + RESPONSE_TIMEOUT_MS)
		end)
		return function()
			is_over = true
			event_loop.schedule(on_timeout, nil)
			cancel()
			local open_link = link
			if open_link then open_link:close() end
		end
	end
end

function M.connect(event_loop, connector, protocol, user)
	--: is(event_loop, results.EventLoop)
	--: is(connector, streams.Connector)
	--: is(protocol, IrcProtocol)
	--: is(user, IrcUser)
	--: returns(services.Connection)
	local notify_subscribers = function() end
	--: is(notify_subscribers, Function({ services.ServiceEvent }, {}))
	local function on_event(event)
		--: is(event, services.ServiceEvent)
		--: returns()
		notify_subscribers(event)
	end
	local session_keeper = reconnecting_session.create_reconnecting_session(event_loop, create_session_opener(event_loop, connector, protocol, user, on_event))
	notify_subscribers = session_keeper.notify_subscribers
	return { service_description = protocol.service_description, call = function(name, arguments, handlers)
		--: is(name, String)
		--: is(arguments, services.Arguments)
		--: is(handlers, services.CallHandlers)
		local has_ended = false
		local remove_unsent = function() return true end
		--: is(remove_unsent, Function({}, { Boolean }))
		local function finish(outcome)
			--: is(outcome, services.CallOutcome)
			--: returns()
			if not has_ended then has_ended = true handlers.on_ended(outcome) end
		end
		local problems = services.check_arguments(protocol.service_description, name, arguments)
		local command_text, error_message = nil, nil
		--: is(command_text, Optional(String)); is(error_message, Optional(String))
		if not problems then
			local is_valid, text_or_why = pcall(function() return M.format_command(protocol, name, arguments) end)
			if is_valid then command_text = text_or_why else error_message = text_or_why end
		end
		local own_text = command_text
		if problems or not own_text then
			event_loop.schedule(function() finish({ discriminator = "wrong", problems = problems or { error_message or "" } }) end, event_loop.now_ms())
		else
			session_keeper.with_session(function(session)
				if has_ended then return end
				local command = { command_text = own_text, on_ended = finish }
				--: is(command, IrcCommand)
				remove_unsent = function() return session.remove_unsent_command(command) end
				session.send_command(command)
			end, function(failure_message, retry_after_ms, outcome)
				--: is(failure_message, String)
				--: is(retry_after_ms, Number)
				--: is(outcome, Optional(services.CallOutcome))
				finish(outcome or { discriminator = "not now", error_message = failure_message, retry_after_ms = retry_after_ms })
			end)
		end
		return { cancel = function() finish({ discriminator = "stopped", was_sent = not remove_unsent() }) end }
	end, subscribe_to_events = session_keeper.subscribe_to_session, close = function() session_keeper.close_session(function(session) session.close() end) end }
end

return M
