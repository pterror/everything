-- Claude Code as a session.Agent: runs `claude -p` with lines of JSON in both directions, as its SDK does (agent_sessions.claude_jsonl).
--
--   claude_code(options) -> a session.Agent. options:
--     agent_sessions.persistent_sessions's AgentBasics. program_environment: it needs HOME, and a PATH with a shell
--     tools. known: agent_sessions.known's. claude_path: of the program
--     setting_sources: whose settings it reads. "project" and "local" come with the directory, can allow things beforehand and run programs, and nobody is asked whether the
--       directory is trusted. Without any, none of its MCP servers is started either
--     model_name: nil: what its settings say
--
-- What Claude Code allows itself without asking, such as reading files in its directory, isn't told as a request.
-- Its questions of other kinds, such as those of an MCP server, are refused, and a notice says so.
-- What it wrote piece by piece isn't kept once the whole is there, nor is a question once it's answered. The rest is, until there's no more room.
local claude = require("commands.made.claude")
local claude_lines = require("agent_sessions.claude_jsonl")
local json = require("web.json")
local kept = require("agent_sessions.persistent_sessions")
local kept_programs = require("persistent_processes.persistent_process")
local known_ones = require("agent_sessions.known")
local results = require("results")
local running = require("agent_sessions.running_session")
local schema = require("net.json_schema")
local sessions = require("agent_sessions.session")
local talking = require("persistent_processes.message_client")

--: local Json = json.Json
--: local Fields = schema.Fields
--: local Running = results.Operation
--: SettingSource = OneOf("user", "project", "local")
--: Options = { tools = results.EventLoop, known = known_ones.Known, runs_among = kept_programs.KeptPrograms, works_in = String, random_bytes = Function({ Number }, { String }), program_environment = List(String), its_saved_sessions = Optional(sessions.SavedSessions), claude_path = String, setting_sources = List(SettingSource), model_name = Optional(String) }
-- id: of the session that runs then. up_to: the message until which it begins with the other one, nil: all of it. earlier: its entries, which only who starts it has at hand
--: From = { id = String, up_to = Optional(String), goes_on_with = Optional(kept.FromBefore), before_it = Optional(running.ListEntries) }
--: extends(Options, kept.AgentBasics); extends(From, kept.BeginsFrom)
--: local Sent = running.UnansweredSentMessage
-- What a client asked the program, by the id of the question
--: SaidControl = { control_kind = String, of_message = Optional(String), control_number = Number }

local fields_of, items_of, text_of, number_of = schema.fields_from_json, schema.items_from_json, schema.text_from_json, schema.number_from_json
local NONE = {} --: is(NONE, Fields)
local KIND, NOT_OPEN = "claude code", "it isn't open any more"
-- So many messages that say nothing are dropped at once.
local MOST_JUNK = 100
-- What it says for programs that show more than this, or that is told in another way, too.
local QUIET = {}
--: is(QUIET, Set(String))
for name in ("system command_lifecycle rate_limit_event tool_progress auth_status tool_use_summary prompt_suggestion keep_alive active_goal"):gmatch("%S+") do QUIET[name] = true end

local function object(fields)
	--: is(fields, Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end
local function list(items)
	--: is(items, List(Json))
	--: returns(Json)
	return { discriminator = "list", items = items }
end

-- RFC 9562, version 4.
local function new_uuid(random)
	--: is(random, Function({ Number }, { String }))
	--: returns(String)
	local hex = random(16):gsub(".", function(one)
		--: is(one, String)
		return ("%02x"):format(one:byte() or 0)
	end)
	local variant = (tonumber(hex:sub(17, 17), 16) or 0) % 4 + 1
	return ("%s-%s-4%s-%s%s-%s"):format(hex:sub(1, 8), hex:sub(9, 12), hex:sub(14, 16), ("89ab"):sub(variant, variant), hex:sub(18, 20), hex:sub(21, 32))
end

-- What the program proposes to allow besides, but only until the session ends: it would write some of it into the settings. nil if there's something in it that isn't known.
local function alike(suggestions)
	--: is(suggestions, List(Json))
	--: returns(Optional(Json), String)
	local all, covers = {}, {}
	--: is(all, List(Json)); is(covers, List(String))
	for _, one in ipairs(suggestions) do
		local own = fields_of(one) or NONE
		local kind = own.type
		local copy = { destination = "session" } --: is(copy, Fields)
		for name, value in pairs(own) do if name ~= "destination" then copy[name] = value end end
		if kind == "addRules" and own.behavior == "allow" then
			for _, rule in ipairs(items_of(own.rules) or {}) do
				local what = fields_of(rule) or NONE
				local name, content = text_of(what.toolName), text_of(what.ruleContent)
				if not name then return nil, "" end
				covers[#covers + 1] = content and name .. ": " .. content or "all of " .. name
			end
		elseif kind == "setMode" and own.mode == "acceptEdits" then covers[#covers + 1] = "all changes to files in its directories"
		elseif kind == "addDirectories" then
			for _, directory in ipairs(items_of(own.directories) or {}) do covers[#covers + 1] = "files in " .. (text_of(directory) or "?") end
		else return nil, "" end
		all[#all + 1] = object(copy)
	end
	if #all == 0 then return nil, "" end
	return list(all), table.concat(covers, ", ")
end

local function questions_in(input)
	--: is(input, Json)
	--: returns(List(sessions.Question))
	local all = {}
	--: is(all, List(sessions.Question))
	for i, one in ipairs(items_of((fields_of(input) or NONE).questions) or {}) do
		local own, choices = fields_of(one) or NONE, {}
		--: is(choices, List(sessions.Choice))
		for k, choice in ipairs(items_of(own.options) or {}) do
			local what = fields_of(choice) or NONE
			choices[k] = { text = text_of(what.label) or "", description = text_of(what.description) or "" }
		end
		all[i] = { text = text_of(own.question) or "", choices = choices, can_choose_several = own.multiSelect == true }
	end
	return all
end

return function(options)
	--: is(options, Options)
	local tools, known = options.tools, options.known
	-- The entries from before those that this process goes on with, by the id of the session.
	local earlier_of = {}
	--: is(earlier_of, Map(String, running.ListEntries))

	local function attach(program, told)
		--: is(program, kept_programs.KeptProgram)
		--: is(told, results.ResultCallback(kept.RunningSession))
		local note = fields_of((json.parse(program.program_note))) or NONE
		local id, before = text_of(note.session) or program.kept_id, kept.earlier_in(note)
		local beginning = kept.beginning(tools, program, told)
		local is_stopping, was_asked_to_end, was_begun, is_there, how_it_is = false, false, false, false, "runs" --: is(how_it_is, kept.HowItIs)
		local sent, actions, usage = {}, {}, nil
		--: is(sent, Map(String, Sent)); is(actions, Map(String, { entry = sessions.Entry, live = running.Live })); is(usage, Optional(sessions.Usage))
		-- Sessions that this one delegated to, by the id of the action.
		local delegated = {}
		--: is(delegated, Map(String, running.Live))
		-- What was said to it, by the id of the question or message; and which of its questions have to be refused.
		local controls, own_messages, questions, refusals, begins_with = {}, {}, {}, {}, nil
		--: is(controls, Map(String, SaidControl)); is(own_messages, Map(String, Number)); is(questions, Map(String, Number)); is(refusals, List(String)); is(begins_with, Optional(String))
		-- The numbers of messages that nobody needs any more: pieces, by who writes, once the whole is there; the others at the end of a turn, or now.
		local pieces, until_result, junk = {}, {}, {}
		--: is(pieces, Map(String, List(Number))); is(until_result, List(Number)); is(junk, List(Number))
		local talk = nil --: is(talk, Optional(talking.MessageClient))

		local function say(make, hear)
			--: is(make, talking.MakeMessage)
			--: is(hear, results.ResultCallback(results.NoValue))
			--: returns()
			local to = talk
			if to then to.say_message(make, hear) end
		end
		local function drop(numbers)
			--: is(numbers, List(Number))
			--: returns()
			local to = talk
			if to and #numbers > 0 then to.drop_heard(numbers, nil) end
		end
		local function control(number, request)
			--: is(number, Number)
			--: is(request, Fields)
			--: returns(String)
			return json.serialize(object({ type = "control_request", request_id = ("%d"):format(number), request = object(request) }))
		end
		local own = nil --: is(own, Optional(running.Live))
		local function reply(request_id, response, hear)
			--: is(request_id, String)
			--: is(response, Fields)
			--: is(hear, results.ResultCallback(results.NoValue))
			--: returns()
			say(function()
				if not questions[request_id] then return nil, NOT_OPEN end
				return json.serialize(object({ type = "control_response", response = object({ subtype = "success", request_id = request_id, response = object(response) }) })), nil
			end, hear)
		end

		local function find_usage(hear)
			--: is(hear, results.ResultCallback(sessions.Usage))
			--: returns(Running)
			local now, old = usage, before and before.taken_before
			local none = { input_tokens = 0, cached_input_tokens = 0, output_tokens = 0 } --: is(none, sessions.Usage)
			-- It goes on counting where it left off, unless it was ended before it could save that.
			if now and old and now.input_tokens < old.input_tokens then
				local cost, older = now.estimated_us_dollars, old.estimated_us_dollars
				local both = { input_tokens = now.input_tokens + old.input_tokens, cached_input_tokens = now.cached_input_tokens + old.cached_input_tokens, output_tokens = now.output_tokens + old.output_tokens } --: is(both, sessions.Usage)
				if cost or older then both.estimated_us_dollars = (cost or 0) + (older or 0) end
				return results.deliver_later(tools, hear, results.success(both))
			end
			return results.deliver_later(tools, hear, results.success(now or old or none))
		end

		local own_talk = { hears_while_working = true, send_text = function(text, hear)
			--: is(hear, results.ResultCallback(sessions.Entry))
			local live = own
			if not live or live.is_ended() or was_asked_to_end then return results.deliver_later(tools, hear, results.failed("the session has ended")) end
			if not json.is_utf8(text) then return results.deliver_later(tools, hear, results.failed("the text isn't valid UTF-8")) end
			local uuid, one = new_uuid(options.random_bytes), { told = hear, is_over = false } --: is(one, Sent)
			sent[uuid] = one
			local is_wanted = true
			say(function()
				if not is_wanted then return nil, "it was stopped" end
				return json.serialize(object({ type = "user", message = object({ role = "user", content = text }), parent_tool_use_id = { discriminator = "null" }, uuid = uuid })), nil
			end, function(result)
				if result.discriminator == "done" or one.is_over then return end
				one.is_over, sent[uuid] = true, nil
				if is_wanted then hear(result) else hear({ discriminator = "stopped" }) end
			end)
			return { cancel = function()
				if one.is_over or not is_wanted then return end
				is_wanted = false
				say(function(number)
					if one.is_over or not own_messages[uuid] then return nil, "it isn't there" end
					return control(number, { subtype = "cancel_async_message", message_uuid = uuid }), nil
				end, function() end)
			end }
		end, stop_working = function(hear)
			--: is(hear, results.ResultCallback(results.NoValue))
			local live = own
			if not live or live.is_ended() then return results.deliver_later(tools, hear, results.success_without_value) end
			say(function(number) return control(number, { subtype = "interrupt" }), nil end, function() end)
			return live.wait_until_idle(hear)
		end, end_session = function(hear)
			--: is(hear, results.ResultCallback(results.NoValue))
			was_asked_to_end = true
			if how_it_is == "runs" then say(function(number) return control(number, { subtype = "interrupt" }), nil end, function() kept.end_program(program, hear) end)
			else kept.end_program(program, hear) end
			return { cancel = function() end }
		end } --: is(own_talk, sessions.Talk)

		local about = { program_name = "Claude Code", title = text_of(note.title), directory = options.works_in, model_name = text_of(note.model_name) } --: is(about, sessions.About)
		local from_before = before and (earlier_of[id] or kept.earlier(tools, known, options.its_saved_sessions, before.began_with_session, before.last_entry_id)) or nil
		local main = running.new({ tools = tools, known = known, id = id, about = about, earlier = from_before, find_usage = find_usage, talk = own_talk })
		own = main
		local read = claude_lines.new(known, id)
		local readers = {}
		--: is(readers, Map(String, Function({ Fields, Function({ String }, { Optional(sessions.Session) }) }, { List(claude_lines.Piece) })))
		local function find_session(tool_id)
			--: is(tool_id, String)
			--: returns(Optional(sessions.Session))
			local one = delegated[tool_id]
			return one and sessions.only_reading(one.session)
		end
		local function delegate(tool_id, title)
			--: is(tool_id, String)
			--: is(title, Optional(String))
			--: returns(running.Live)
			local side = id .. "/" .. tool_id
			readers[tool_id] = claude_lines.new(known, side)
			local talk_not = { hears_while_working = false, send_text = function(_, hear) return results.deliver_later(tools, hear, results.failed("it only hears who delegated to it")) end, stop_working = function(hear) return results.deliver_later(tools, hear, results.failed("it only hears who delegated to it")) end,
				end_session = function(hear) return results.deliver_later(tools, hear, results.failed("it only hears who delegated to it")) end } --: is(talk_not, sessions.Talk)
			local one = running.new({ tools = tools, known = known, id = side, about = { program_name = "Claude Code", title = title, directory = options.works_in }, find_usage = function(hear)
				--: is(hear, results.ResultCallback(sessions.Usage))
				return results.deliver_later(tools, hear, { discriminator = "not now", error_message = "it's only known together with that of the whole session" })
			end, talk = talk_not })
			delegated[tool_id] = one
			return one
		end
		-- The entry that began it can be lost, and what it says comes all the same.
		local function live_of(message)
			--: is(message, Fields)
			--: returns(running.Live, String)
			local parent = text_of(message.parent_tool_use_id)
			if not parent then return main, "" end
			return delegated[parent] or delegate(parent, nil), parent
		end

		local function hear_message(message, number, count_bytes)
			--: is(message, Fields)
			--: is(number, Number)
			--: is(count_bytes, Number)
			--: returns()
			local into, parent = live_of(message)
			local reader = readers[parent] or read
			if message.type == "assistant" then
				-- What is delegated can be read before the first of it is there.
				for _, block in ipairs(items_of((fields_of(message.message) or NONE).content) or {}) do
					local what = fields_of(block) or NONE
					local tool_id, input = text_of(what.id), fields_of(what.input)
					if what.type == "tool_use" and tool_id and (what.name == "Agent" or what.name == "Task") then delegate(tool_id, input and text_of(input.description)) end
				end
				if parent == "" then main.set_working(true) end
				drop(pieces[parent] or {})
				pieces[parent] = nil
			end
			local uuid = text_of(message.uuid) or ""
			local mine, said_as, is_any = sent[uuid], own_messages[uuid], false
			if said_as then
				own_messages[uuid] = nil
				drop({ said_as })
			end
			for _, piece in ipairs(reader(message, find_session)) do
				is_any = true
				if piece.discriminator == "entry" then
					into.add(piece.entry)
					if said_as then main.set_working(true) end
					if mine and not mine.is_over then
						mine.is_over, sent[uuid] = true, nil
						mine.told(results.success(piece.entry))
					end
				elseif piece.discriminator == "begins" then
					actions[piece.tool_id] = { entry = piece.entry, live = into }
					into.add(piece.entry)
				else
					local action, side = actions[piece.tool_id], delegated[piece.tool_id]
					actions[piece.tool_id] = nil
					if side then side.end_it("it's done") end
					if action then action.live.change(claude_lines.finished(known, action.entry, piece)) end
				end
			end
			local to = talk
			if not is_any then junk[#junk + 1] = number elseif to then to.may_be_lost(number, count_bytes) end
		end

		local function hear_question(request_id, request)
			--: is(request_id, String)
			--: is(request, Fields)
			--: returns()
			local what, name, input = text_of(request.subtype) or "", text_of(request.tool_name) or "", request.input or object({})
			if what ~= "can_use_tool" then
				refusals[#refusals + 1] = request_id
				return main.add(known.notice({ session = id, id = "question " .. request_id }, "The program asked something that isn't known here, and it was refused: " .. json.serialize(object(request)), true))
			end
			local tool_id = text_of(request.tool_use_id) or ""
			if name == "AskUserQuestion" then
				local asked = questions_in(input)
				return main.ask_question(request_id, asked, function(answers, hear)
					local given = {} --: is(given, Fields)
					for i, one in ipairs(answers) do
						local texts, question = {}, asked[i]
						--: is(texts, List(String))
						for k, chosen in ipairs(one) do
							if not json.is_utf8(chosen.text) then return hear(results.failed("the answer isn't valid UTF-8")) end
							texts[k] = chosen.text
						end
						-- Several are given as one text, as its own window does it.
						if question then given[question.text] = table.concat(texts, ", ") end
					end
					local with = {} --: is(with, Fields)
					for key, value in pairs(fields_of(input) or NONE) do with[key] = value end
					with.answers = object(given)
					reply(request_id, { behavior = "allow", updatedInput = object(with) }, hear)
				end, nil)
			end
			local more, covers = alike(items_of(request.permission_suggestions) or {})
			local who = nil --: is(who, Optional(String))
			if text_of(request.agent_id) then
				who = "a session that was delegated to"
				local action = actions[tool_id]
				if action and action.live ~= main then who = action.live.session.about.title or who end
			end
			local ways = { { way_allows = "", way_is_once = true, say_way = function(hear) reply(request_id, { behavior = "allow", updatedInput = input }, hear) end } }
			--: is(ways, List(running.WaySaid))
			if more then ways[2] = { way_allows = covers .. ", until the session ends", way_is_once = false, say_way = function(hear) reply(request_id, { behavior = "allow", updatedInput = input, updatedPermissions = more }, hear) end } end
			main.ask_permission(request_id, { asks_to = claude_lines.parse_tool_call(name, input, options.works_in, find_session(tool_id)), asks_because = text_of(request.decision_reason) or text_of(request.description), asked_by = who, reason_is_heard = true, said_ways = ways, say_refusal = function(why, hear)
				if not json.is_utf8(why) then return hear(results.failed("the reason isn't valid UTF-8")) end
				reply(request_id, { behavior = "deny", message = why ~= "" and why or "The user refused this." }, hear)
			end })
		end

		local function hear_end_of_turn(message, number)
			--: is(message, Fields)
			--: is(number, Number)
			--: returns()
			local all = { input_tokens = 0, cached_input_tokens = 0, output_tokens = 0, estimated_us_dollars = number_of(message.total_cost_usd) } --: is(all, sessions.Usage)
			for _, one in pairs(fields_of(message.modelUsage) or {}) do
				local of = fields_of(one) or NONE
				local cached = number_of(of.cacheReadInputTokens) or 0
				all.input_tokens = all.input_tokens + (number_of(of.inputTokens) or 0) + (number_of(of.cacheCreationInputTokens) or 0) + cached
				all.cached_input_tokens, all.output_tokens = all.cached_input_tokens + cached, all.output_tokens + (number_of(of.outputTokens) or 0)
			end
			usage = all
			local how, went_wrong = text_of(message.subtype) or "", false
			-- A service that failed has said so before.
			if how ~= "success" and not is_stopping then
				went_wrong = true
				main.add(known.notice({ session = id, id = "end " .. (text_of(message.uuid) or "") }, "It ended with: " .. how, true))
			end
			is_stopping = false
			for _, one in pairs(pieces) do for _, each in ipairs(one) do until_result[#until_result + 1] = each end end
			drop(until_result)
			-- The next one says all that this one did, but for what is a notice.
			pieces, until_result = {}, went_wrong and {} or { number }
			main.set_working(false)
		end

		-- What was said to the program, by this client or another.
		local function hear_own(message, number)
			--: is(message, Fields)
			--: is(number, Number)
			--: returns()
			local request, response = fields_of(message.request), fields_of(message.response)
			if message.type == "user" then own_messages[text_of(message.uuid) or ""] = number
			elseif request then
				local what, key = text_of(request.subtype) or "", text_of(message.request_id) or ""
				controls[key] = { control_kind = what, of_message = text_of(request.message_uuid), control_number = number }
				if what == "initialize" then begins_with = key end
				if what == "interrupt" then is_stopping = true end
			elseif response then
				local key = text_of(response.request_id) or ""
				local asked = questions[key]
				questions[key] = nil
				for i, one in ipairs(refusals) do
					if one == key then
						table.remove(refusals, i)
						break
					end
				end
				main.settle(key)
				if asked then drop({ asked, number }) end
			end
		end

		local function hear_response(message, number)
			--: is(message, Fields)
			--: is(number, Number)
			--: returns()
			local response = fields_of(message.response) or NONE
			local key = text_of(response.request_id) or ""
			local control_said = controls[key]
			controls[key] = nil
			if not control_said then return end
			local trouble = response.subtype == "error" and (text_of(response.error) or "it failed") or nil
			if key == begins_with then
				if trouble then return beginning.fail_to_begin(results.failed(trouble)) end
				was_begun = true
				return
			end
			local uuid = control_said.of_message
			if control_said.control_kind == "interrupt" then
				until_result[#until_result + 1] = control_said.control_number
				until_result[#until_result + 1] = number
				return
			end
			local done = { control_said.control_number, number }
			if uuid and (fields_of(response.response) or NONE).cancelled == true then
				done[#done + 1] = own_messages[uuid]
				own_messages[uuid] = nil
				local one = sent[uuid]
				sent[uuid] = nil
				if one and not one.is_over then
					one.is_over = true
					one.told({ discriminator = "stopped" })
				end
			end
			drop(done)
		end

		local function begin_if_it_can()
			if not was_begun or not is_there or beginning.was_told() then return end
			local both = { session = main.session, permissions = main.permissions } --: is(both, sessions.Started)
			beginning.has_now_begun(both, function() return how_it_is end)
		end

		local function hear_program(message, kind, number, line)
			--: is(message, Fields)
			--: is(kind, String)
			--: is(number, Number)
			--: is(line, String)
			--: returns()
			if kind == "control_response" then hear_response(message, number)
			elseif kind == "control_request" then
				local key = text_of(message.request_id) or ""
				questions[key] = number
				hear_question(key, fields_of(message.request) or NONE)
			elseif kind == "control_cancel_request" then
				local key = text_of(message.request_id) or ""
				local asked = questions[key]
				questions[key] = nil
				main.settle(key)
				drop({ number })
				if asked then drop({ asked }) end
			elseif kind == "result" then hear_end_of_turn(message, number)
			elseif kind == "stream_event" then
				local into, parent = live_of(message)
				local event = fields_of(message.event) or NONE
				local delta = fields_of(event.delta) or NONE
				if not pieces[parent] then pieces[parent] = {} end
				local own_pieces = pieces[parent]
				if own_pieces then
					own_pieces[#own_pieces + 1] = number
					-- The whole comes later, so a long one needs no more room meanwhile. The first says that it works.
					if #own_pieces > MOST_JUNK then
						local first = table.remove(own_pieces, 1)
						drop(own_pieces)
						pieces[parent] = { first }
					end
				end
				if event.type == "message_start" and parent == "" then main.set_working(true) end
				local text, thought = text_of(delta.text), text_of(delta.thinking)
				if text then into.writing(false, text) elseif thought and thought ~= "" then into.writing(true, thought) end
			elseif kind == "assistant" or kind == "user" or kind == "system" then hear_message(message, number, #line)
			elseif QUIET[kind] then junk[#junk + 1] = number
			else main.add(known.unknown({ session = id, id = ("line %d"):format(number) }, kind, line)) end
		end

		local own_talk_there = talking.new(tools, options.random_bytes, program, { on_kept_message = function(heard)
			local message, number = fields_of((json.parse(heard.message_text, 200))), heard.message_number
			local kind = message and text_of(message.type)
			if message and heard.written_by == "us" then return hear_own(message, number) end
			if not message or not kind then return main.add(known.unknown({ session = id, id = ("line %d"):format(number) }, "a broken line", heard.message_text)) end
			hear_program(message, kind, number, heard.message_text)
			if #junk >= MOST_JUNK then
				drop(junk)
				junk = {}
			end
			begin_if_it_can()
		end, next_due = function(number)
			if not begins_with then return control(number, { subtype = "initialize" }) end
			local refused = refusals[1]
			return refused and json.serialize(object({ type = "control_response", response = object({ subtype = "error", request_id = refused, error = "This can't be answered here" }) })) or nil
		end, on_history_replayed = function(lost, is_ended)
			if lost > 0 then main.lose("the beginning of what was said since the session began to run", ("there was no more room for it (%d messages)"):format(lost)) end
			if is_ended then return end
			is_there = true
			begin_if_it_can()
			beginning.wait_for_it()
		end, on_program_blocked = function()
			main.add(known.notice({ session = id, id = "no room" }, "Claude Code has to wait, as there's no more room for what it says", true))
		end, has_ended = function(ending)
			how_it_is = ending and "ended" or "lost"
			local reason = kept.why_ended(ending)
			for _, side in pairs(delegated) do side.end_it(reason) end
			main.end_it(reason)
			local sent_messages = sent
			sent = {}
			running.report_sent_messages_as_unclear(sent_messages)
			is_there = ending ~= nil
			begin_if_it_can()
			beginning.ends_early(ending)
		end })
		talk = own_talk_there
	end
	--: is(attach, kept.Attach)
	local running_ones = kept.new(tools, options.runs_among, KIND, options.works_in, attach)

	local function start(from, title, told)
		--: is(from, From)
		--: is(title, Optional(String))
		--: is(told, results.ResultCallback(sessions.Started))
		--: returns(Running)
		local id, before, model_name = from.id, from.goes_on_with, options.model_name
		local given = { claude.itself.print(), claude.itself.input_format("stream-json"), claude.itself.output_format("stream-json"), claude.itself.verbose(), claude.itself.permission_prompt_tool("stdio"), claude.itself.permission_mode("manual"),
			claude.itself.replay_user_messages(), claude.itself.include_partial_messages(), claude.itself.forward_subagent_text(), claude.itself.setting_sources(table.concat(options.setting_sources, ",")) }
		--: is(given, List(claude.OfClaude))
		if #options.setting_sources == 0 then given[#given + 1] = claude.itself.strict_mcp_config() end
		local resumes, up_to = before and before.began_with_session, from.up_to
		if model_name then given[#given + 1] = claude.itself.model(model_name) end
		if resumes then given[#given + 1] = claude.itself.resume(resumes) end
		if resumes and resumes ~= id then given[#given + 1] = claude.itself.fork_session() end
		if up_to then given[#given + 1] = claude.itself.resume_session_at(up_to) end
		if resumes ~= id then given[#given + 1] = claude.itself.session_id(id) end
		local note = { session = id, title = title, model_name = model_name } --: is(note, Fields)
		if before then kept.note_earlier(note, before) end
		earlier_of[id] = from.before_it
		-- By the id of the session, so that two that start the same one at once start it once.
		return running_ones.start_session_program({ kept_id = KIND .. " " .. id, program_kind = KIND, program_note = json.serialize_surrogateescape(object(note)), runs_in_directory = options.works_in, program_path = options.claude_path, program_words = claude.itself.call(given).arguments, program_variables = options.program_environment,
			message_framing = "lines", lives_on = true }, told)
	end

	-- One that was delegated has a "/" in it.
	local function is_own(id)
		--: is(id, String)
		--: returns(Boolean)
		return id:find("^[%x%-]+$") ~= nil
	end
	return { start_session = function(told) return start({ id = new_uuid(options.random_bytes) }, nil, told) end, list_running = function(told) return running_ones.list_kept(told) end, go_on = function(session, told)
		--: is(session, sessions.Session)
		local id = known.session_id(session)
		if not id or not is_own(id) then return results.deliver_later(tools, told, results.failed("this isn't a session that Claude Code can go on with")) end
		local steps = results.create_operation_sequence()
		steps.set_current_operation(running_ones.end_or_find(id, function(found)
			if found.discriminator ~= "done" then return told(found) end
			local there = found.value
			if there then return told(results.success(there)) end
			-- Both now, as the file goes on growing once it runs.
			steps.set_current_operation(kept.until_now(tools, known, session, id, function(before, listed)
				if before.discriminator ~= "done" then return told(before) end
				steps.set_current_operation(start({ id = id, goes_on_with = before.value, before_it = listed }, session.about.title, told))
			end))
		end))
		return steps.operation
	end, go_on_from = function(entry, told)
		--: is(entry, sessions.Entry)
		local id = known.entry_id(entry)
		local point = id and id.point
		local list_all = id and known.list_of(id.session)
		if not id or not point or not is_own(id.session) then return results.deliver_later(tools, told, results.failed("Claude Code can't go on from here")) end
		local list_before = nil --: is(list_before, Optional(running.ListEntries))
		if list_all then list_before = running.up_to(list_all, entry.is_same_as) end
		return start({ id = new_uuid(options.random_bytes), up_to = point, goes_on_with = { began_with_session = id.session, last_entry_id = id.id }, before_it = list_before }, nil, told)
	end }
end
