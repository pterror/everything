-- Codex as a session.Agent, through its app server (https://developers.openai.com/codex/app-server): JSON-RPC over the lines of `codex app-server`.
--
--   codex(options) -> a session.Agent. options:
--     agent_sessions.persistent_sessions's AgentBasics. Each session has a program of its own, so ending it ends all that it started
--     tools. known: agent_sessions.known's. codex_path: of the program. model_name: nil: what its settings say
--     client_version: of this program, which the service of the model is told, too
--
-- It begins in Codex's own sandbox, for reading only, and asks for all that needs more. The settings of whoever runs it can still have rules that allow commands beforehand.
-- What it asks in other ways, such as for an MCP server, is refused, and a notice says so.
-- What it wrote piece by piece isn't kept once the whole is there, nor is a question once it's answered. The rest is, until there's no more room.
local codex = require("services.codex")
local items = require("agent_sessions.codex_items")
local json = require("web.json")
local kept = require("agent_sessions.persistent_sessions")
local kept_programs = require("persistent_processes.persistent_process")
local known_ones = require("agent_sessions.known")
local results = require("results")
local rpc = require("net.json_rpc_peer")
local rpc_talking = require("persistent_processes.json_rpc_client")
local running = require("agent_sessions.running_session")
local schema = require("net.json_schema")
local services = require("net.service")
local sessions = require("agent_sessions.session")
local talking = require("persistent_processes.message_client")

--: local Json = json.Json
--: local Fields = schema.Fields
--: local Running = results.Operation
--: Options = { tools = results.EventLoop, known = known_ones.Known, runs_among = kept_programs.KeptPrograms, works_in = String, random_bytes = Function({ Number }, { String }), program_environment = List(String), its_saved_sessions = Optional(sessions.SavedSessions), codex_path = String, model_name = Optional(String), client_version = String }
--: extends(Options, kept.AgentBasics); extends(From, kept.BeginsFrom)
-- The thread to go on with, or to begin another one with, up to the turn `up_to`.
--: From = { goes_on_with = Optional(kept.FromBefore), up_to = Optional(String), before_it = Optional(running.ListEntries), session_title = Optional(String) }
-- turn: which one runs. entries: what was told of it, by the id of the item. deltas: numbers of the messages with pieces of an item, by its id
--: Thread = { id = String, live = running.Live, turn = Optional(String), entries = Map(String, sessions.Entry), last = Optional(sessions.Entry), deltas = Map(String, List(Number)), turn_number = Optional(Number), usage_number = Optional(Number) }
--: local Sent = running.UnansweredSentMessage
--: Early = { name = String, given = Fields, early_message = kept_programs.KeptMessage }

local fields_of, items_of, text_of, number_of = schema.fields_from_json, schema.items_from_json, schema.text_from_json, schema.number_from_json
local NONE = {} --: is(NONE, Fields)
local KIND, MOST_JUNK, WAITS_FOR_IDLE_MS = "codex", 100, 5000
-- What begins the thread, and is answered with it.
local BEGINNINGS = { ["thread/start"] = true, ["thread/resume"] = true, ["thread/fork"] = true }
--: is(BEGINNINGS, Set(String))

local function object(fields)
	--: is(fields, Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end

-- What a function of services.codex would send: call(connection) calls it.
local function of_call(call)
	--: is(call, Function({ services.Connection }, {}))
	--: returns(String, Fields)
	local name, given = "", {} --: is(given, Fields)
	local about = { name = "codex", description = "", operations = {}, named_types = {}, gaps = {} } --: is(about, services.Service)
	call({ service_description = about, call = function(what, arguments)
		name, given = what, arguments
		return { cancel = function() end }
	end })
	return name, given
end
local function hear_nothing() end
local hear_no_answer = function() end --: is(hear_no_answer, rpc_talking.ResponseCallback)

return function(options)
	--: is(options, Options)
	local tools, known, directory = options.tools, options.known, options.works_in
	-- The entries from before those that this process goes on with, by the id of the program.
	local earlier_of = {}
	--: is(earlier_of, Map(String, running.ListEntries))

	local function attach(program, told)
		--: is(program, kept_programs.KeptProgram)
		--: is(told, results.ResultCallback(kept.RunningSession))
		local note = fields_of((json.parse(program.program_note))) or NONE
		local before, up_to, model = kept.earlier_in(note), text_of(note.up_to), text_of(note.model_name)
		local beginning = kept.beginning(tools, program, told)
		local threads, sent, used, main, lost_count = {}, {}, {}, nil, 0
		--: is(threads, Map(String, Thread)); is(sent, Map(String, Sent)); is(used, Map(String, sessions.Usage)); is(main, Optional(Thread))
		local how_it_is, is_there, was_asked_to_end = "runs", false, false --: is(how_it_is, kept.HowItIs)
		-- What was said to it so far, as each is said once.
		local has_introduced, is_known, has_noted, has_begun_thread = false, false, false, false
		local early, questions, refusals, junk = {}, {}, {}, {}
		--: is(early, List(Early)); is(questions, Map(String, Number)); is(refusals, List(String)); is(junk, List(Number))
		local rpc_talk = nil --: is(rpc_talk, Optional(rpc_talking.RpcTalk))

		local function drop(numbers)
			--: is(numbers, List(Number))
			--: returns()
			if rpc_talk and #numbers > 0 then rpc_talk.program_talk.drop_heard(numbers, nil) end
		end
		local function may_be_lost(message)
			--: is(message, kept_programs.KeptMessage)
			--: returns()
			if rpc_talk then rpc_talk.program_talk.may_be_lost(message.message_number, #message.message_text) end
		end
		local function ask(make, hear, answered)
			--: is(make, Function({}, { Optional(String), Fields, String }))
			--: is(hear, results.ResultCallback(results.NoValue))
			--: is(answered, rpc_talking.ResponseCallback)
			--: returns()
			if rpc_talk then rpc_talk.ask_program(make, hear, answered) end
		end
		local function interrupt(hear)
			--: is(hear, results.ResultCallback(results.NoValue))
			--: returns()
			ask(function()
				local thread = main
				local turn = thread and thread.turn
				if not thread or not turn then return nil, NONE, "it doesn't work" end
				local name, given = of_call(function(connection) codex.turn_interrupt(connection, { threadId = thread.id, turnId = turn }, hear_nothing) end)
				return name, given, ""
			end, hear, hear_no_answer)
		end

		local function find_usage(hear)
			--: is(hear, results.ResultCallback(sessions.Usage))
			--: returns(Running)
			local all, earlier_usage = { input_tokens = 0, cached_input_tokens = 0, output_tokens = 0 }, before and before.taken_before
			--: is(all, sessions.Usage)
			for _, one in pairs(used) do
				all.input_tokens, all.cached_input_tokens, all.output_tokens = all.input_tokens + one.input_tokens, all.cached_input_tokens + one.cached_input_tokens, all.output_tokens + one.output_tokens
			end
			-- It goes on counting, but not for what was delegated before.
			if earlier_usage and earlier_usage.input_tokens > all.input_tokens then all = earlier_usage end
			return results.deliver_later(tools, hear, results.success(all))
		end

		local talk = { hears_while_working = true, send_text = function(text, hear)
			--: is(hear, results.ResultCallback(sessions.Entry))
			local thread = main
			if not thread or thread.live.is_ended() or was_asked_to_end then return results.deliver_later(tools, hear, results.failed("the session has ended")) end
			if not json.is_utf8(text) then return results.deliver_later(tools, hear, results.failed("the text isn't valid UTF-8")) end
			local number = "message " .. talking.random_name(options.random_bytes)
			local one, is_wanted = { told = hear, is_over = false }, true --: is(one, Sent)
			sent[number] = one
			local input = { object({ type = "text", text = text }) } --: is(input, List(Json))
			local function fail(result)
				--: is(result, results.ErrorResult)
				--: returns()
				if one.is_over then return end
				one.is_over, sent[number] = true, nil
				hear(result)
			end
			local function say()
				--: returns()
				local steers = nil --: is(steers, Optional(String))
				ask(function()
					if not is_wanted then return nil, NONE, "it was stopped" end
					local turn = thread.turn
					steers = turn
					local name, given = of_call(function(connection)
						if turn then codex.turn_steer(connection, { threadId = thread.id, input = input, expectedTurnId = turn, clientUserMessageId = number }, hear_nothing)
						else codex.turn_start(connection, { threadId = thread.id, input = input, clientUserMessageId = number }, hear_nothing) end
					end)
					return name, given, ""
				end, function(result)
					if result.discriminator == "done" then return end
					if is_wanted then fail(result) else fail({ discriminator = "stopped" }) end
				end, function(_, failure)
					-- It's told once the message is there.
					if not failure then return end
					-- It ended in the meantime.
					if steers and thread.turn ~= steers then say() else fail(results.failed(failure.message)) end
				end)
			end
			say()
			-- Only until it's said, as Codex can't be told to forget it.
			return { cancel = function() is_wanted = false end }
		end, stop_working = function(hear)
			--: is(hear, results.ResultCallback(results.NoValue))
			local thread = main
			if not thread or thread.live.is_ended() then return results.deliver_later(tools, hear, results.success_without_value) end
			interrupt(function() end)
			return thread.live.wait_until_idle(hear)
		end, end_session = function(hear)
			--: is(hear, results.ResultCallback(results.NoValue))
			local thread, is_over = main, false
			local function leave()
				--: returns()
				if is_over then return end
				is_over = true
				kept.end_program(program, hear)
			end
			was_asked_to_end = true
			if thread and thread.turn and how_it_is == "runs" then
				interrupt(function() end)
				thread.live.wait_until_idle(function() leave() end)
				tools.schedule(leave, tools.now_ms() + WAITS_FOR_IDLE_MS)
			else leave() end
			return { cancel = function() end }
		end } --: is(talk, sessions.Talk)

		local function add_thread(id, about, own_talk)
			--: is(id, String)
			--: is(about, sessions.About)
			--: is(own_talk, sessions.Talk)
			--: returns(Thread)
			local is_main = own_talk == talk
			local from_before = is_main and before and (earlier_of[program.kept_id] or kept.earlier(tools, known, options.its_saved_sessions, before.began_with_session, before.last_entry_id)) or nil
			local thread = { id = id, entries = {}, deltas = {}, live = running.new({ tools = tools, known = known, id = id, about = about, earlier = from_before, find_usage = is_main and find_usage or function(hear)
				--: is(hear, results.ResultCallback(sessions.Usage))
				local none = { input_tokens = 0, cached_input_tokens = 0, output_tokens = 0 } --: is(none, sessions.Usage)
				return results.deliver_later(tools, hear, results.success(used[id] or none))
			end, talk = own_talk }) } --: is(thread, Thread)
			threads[id] = thread
			return thread
		end
		local function no_talk(hear)
			--: is(hear, results.ResultCallback(T))
			--: returns(Running)
			return results.deliver_later(tools, hear, results.failed("it only hears who delegated to it"))
		end
		-- One that isn't known yet was delegated to.
		local function thread_of(id)
			--: is(id, String)
			--: returns(Thread)
			local others = { hears_while_working = false, send_text = function(_, hear) return no_talk(hear) end, stop_working = function(hear) return no_talk(hear) end, end_session = function(hear) return no_talk(hear) end } --: is(others, sessions.Talk)
			return threads[id] or add_thread(id, { program_name = "Codex", directory = directory }, others)
		end
		local function find_session(id)
			--: is(id, String)
			--: returns(Optional(sessions.Session))
			return sessions.only_reading(thread_of(id).live.session)
		end

		local function hear_item(thread, item, is_done, message)
			--: is(thread, Thread)
			--: is(item, Fields)
			--: is(is_done, Boolean)
			--: is(message, kept_programs.KeptMessage)
			--: returns()
			local id, at = text_of(item.id) or "", number_of(item.startedAtMs)
			local place = { session = thread.id, id = id, at_unix_seconds = at and at / 1000 or message.told_at_unix_seconds } --: is(place, known_ones.Id)
			if is_done then
				drop(thread.deltas[id] or {})
				thread.deltas[id] = nil
				may_be_lost(message)
			else
				if not thread.deltas[id] then thread.deltas[id] = {} end
				local own = thread.deltas[id]
				if own then own[#own + 1] = message.message_number end
				-- Only what is done can change after it's there.
				if not items.parse_tool_item(item, find_session) then return end
			end
			local entry = items.entry(known, place, item, find_session)
			if not entry then return end
			if thread.entries[id] then thread.live.change(entry) else thread.live.add(entry) end
			thread.entries[id], thread.last = entry, entry
			local number = text_of(item.clientId)
			local mine = number and sent[number]
			if number and mine and not mine.is_over then
				mine.is_over, sent[number] = true, nil
				mine.told(results.success(entry))
			end
		end

		local function hear_end_of_turn(thread, turn, at)
			--: is(thread, Thread)
			--: is(turn, Fields)
			--: is(at, Number)
			--: returns()
			local id, status = text_of(turn.id) or "", text_of(turn.status)
			local last = thread.last
			local text = last and last.discriminator == "text" and last
			local place = { session = thread.id, id = "end " .. id, at_unix_seconds = at } --: is(place, known_ones.Id)
			if status == "failed" then
				local why = fields_of(turn.error) or NONE
				thread.live.add(known.notice(place, text_of(why.message) or "It failed", true))
			elseif status == "interrupted" then thread.live.add(known.notice(place, "It was stopped", false))
			elseif text then thread.live.change(known.with_point(text, id)) end
			for _, one in pairs(thread.deltas) do drop(one) end
			thread.turn, thread.last, thread.entries, thread.deltas = nil, nil, {}, {}
			thread.live.set_working(false)
		end

		local function hear(name, given, message)
			--: is(name, String)
			--: is(given, Fields)
			--: is(message, kept_programs.KeptMessage)
			--: returns()
			local id, number = text_of(given.threadId), message.message_number
			if not id then
				junk[#junk + 1] = number
				return
			end
			-- The session itself is only known once its beginning was answered.
			if not main then
				local one = { name = name, given = given, early_message = message } --: is(one, Early)
				early[#early + 1] = one
				return
			end
			local thread, item_id = thread_of(id), text_of(given.itemId)
			if name == "turn/started" then
				thread.turn, thread.turn_number = text_of((fields_of(given.turn) or NONE).id), number
				thread.live.set_working(true)
			elseif name == "turn/completed" then
				hear_end_of_turn(thread, fields_of(given.turn) or NONE, message.told_at_unix_seconds)
				local began = thread.turn_number
				if began then drop({ began }) end
				thread.turn_number = nil
				may_be_lost(message)
			elseif name == "item/started" or name == "item/completed" then hear_item(thread, fields_of(given.item) or NONE, name == "item/completed", message)
			elseif item_id then
				if name == "item/agentMessage/delta" or name == "item/plan/delta" then thread.live.writing(false, text_of(given.delta) or "")
				elseif name == "item/reasoning/summaryTextDelta" or name == "item/reasoning/textDelta" then thread.live.writing(true, text_of(given.delta) or "") end
				if not thread.deltas[item_id] then thread.deltas[item_id] = {} end
				local own = thread.deltas[item_id]
				if own then
					own[#own + 1] = number
					-- The whole comes later, so a long one needs no more room meanwhile. The first can be what says that the item began.
					if #own > MOST_JUNK then
						local first = table.remove(own, 1)
						drop(own)
						thread.deltas[item_id] = { first }
					end
				end
			elseif name == "serverRequest/resolved" then
				local key = json.serialize(given.requestId or "")
				local asked = questions[key]
				questions[key] = nil
				if main then main.live.settle(key) end
				if asked then drop({ asked }) end
				junk[#junk + 1] = number
			elseif name == "thread/tokenUsage/updated" then
				local all = fields_of((fields_of(given.tokenUsage) or NONE).total) or NONE
				used[id] = { input_tokens = number_of(all.inputTokens) or 0, cached_input_tokens = number_of(all.cachedInputTokens) or 0, output_tokens = number_of(all.outputTokens) or 0 }
				-- The next one says all that this one did.
				junk[#junk + 1] = thread.usage_number
				thread.usage_number = number
			elseif name == "model/rerouted" then
				thread.live.add(known.notice({ session = id, id = ("notice %d"):format(number), at_unix_seconds = message.told_at_unix_seconds }, "Another model answers: " .. (text_of(given.toModel) or "?"), false))
				may_be_lost(message)
			else junk[#junk + 1] = number end
			if #junk >= MOST_JUNK then
				drop(junk)
				junk = {}
			end
		end

		local function hear_question(question)
			--: is(question, rpc_talking.ReceivedRequest)
			--: returns()
			local name, given, thread, key = question.question_name, question.question_params, main, question.question_key
			questions[key] = question.question_message.message_number
			if not thread then
				refusals[#refusals + 1] = key
				return
			end
			-- Whoever started the session is asked, also for what it delegated.
			local asks = thread_of(text_of(given.threadId) or thread.id)
			local why, who = text_of(given.reason), asks ~= thread and "a session that was delegated to" or nil
			local function say(value, hear_it)
				--: is(value, Fields)
				--: is(hear_it, results.ResultCallback(results.NoValue))
				--: returns()
				if rpc_talk then rpc_talk.answer_question(key, function() return object(value), "" end, hear_it) end
			end
			-- covers: what is allowed until the session ends, nil where that can't be
			local function ask_permission(does, once, covers, later, refuse)
				--: is(does, sessions.Doing)
				--: is(once, Fields); is(covers, Optional(String)); is(later, Fields); is(refuse, Fields)
				--: returns()
				local ways = { { way_allows = "", way_is_once = true, say_way = function(hear_it) say(once, hear_it) end } }
				--: is(ways, List(running.WaySaid))
				if covers then ways[2] = { way_allows = covers .. ", until the session ends", way_is_once = false, say_way = function(hear_it) say(later, hear_it) end } end
				thread.live.ask_permission(key, { asks_to = does, asks_because = why, asked_by = who, reason_is_heard = true, said_ways = ways, say_refusal = function(reason, hear_it)
					say(refuse, function(result)
						hear_it(result)
						-- It has no place for a reason, so that is said to it.
						local was_said = result.discriminator == "done"
						if was_said and reason ~= "" then talk.send_text(reason, function() end) end
					end)
				end })
			end
			if name == "item/commandExecution/requestApproval" or name == "item/fileChange/requestApproval" then
				local entry, command = asks.entries[text_of(given.itemId) or ""], text_of(given.command)
				local does = { discriminator = "other", name = "something that Codex doesn't describe", given = json.serialize(object(given)) } --: is(does, sessions.Doing)
				if name == "item/fileChange/requestApproval" then
					local action = entry and entry.discriminator == "action" and entry
					if action then does = action.does end
				elseif command and given.networkApprovalContext == nil and (given.kind == nil or given.kind == "command") then does = { discriminator = "runs", command = command, directory = items.directory(text_of(given.cwd)) }
				else does = { discriminator = "other", name = given.networkApprovalContext ~= nil and "use the network" or "more for a command", given = json.serialize(object(given)) } end
				local decisions, covers = items_of(given.availableDecisions), nil
				--: is(covers, Optional(String))
				for _, one in ipairs(decisions or {}) do if one == "acceptForSession" then covers = "the same command" end end
				if name == "item/fileChange/requestApproval" then covers = "changes to the same files" end
				return ask_permission(does, { decision = "accept" }, covers, { decision = "acceptForSession" }, { decision = "decline" })
			end
			if name == "item/permissions/requestApproval" then
				local wanted = given.permissions or object({})
				return ask_permission({ discriminator = "other", name = "more permissions", given = json.serialize(wanted) }, { permissions = wanted, scope = "turn" }, "the same permissions", { permissions = wanted, scope = "session" }, { permissions = object({}), scope = "turn" })
			end
			if name == "item/tool/requestUserInput" then
				local asked, ids = {}, {}
				--: is(asked, List(sessions.Question)); is(ids, List(String))
				for i, one in ipairs(items_of(given.questions) or {}) do
					local own, choices = fields_of(one) or NONE, {}
					--: is(choices, List(sessions.Choice))
					for k, choice in ipairs(items_of(own.options) or {}) do
						local what = fields_of(choice) or NONE
						choices[k] = { text = text_of(what.label) or "", description = text_of(what.description) or "" }
					end
					asked[i], ids[i] = { text = text_of(own.question) or "", choices = choices, can_choose_several = false }, text_of(own.id) or ""
				end
				return thread.live.ask_question(key, asked, function(answers, hear_it)
					local by_id = {} --: is(by_id, Fields)
					for i, one in ipairs(answers) do
						local texts = {}
						--: is(texts, List(Json))
						for k, chosen in ipairs(one) do
							if not json.is_utf8(chosen.text) then return hear_it(results.failed("the answer isn't valid UTF-8")) end
							texts[k] = chosen.text
						end
						by_id[ids[i] or ""] = object({ answers = { discriminator = "list", items = texts } })
					end
					say({ answers = object(by_id) }, hear_it)
				end, nil)
			end
			refusals[#refusals + 1] = key
			thread.live.add(known.notice({ session = thread.id, id = "question " .. key }, "The program asked something that isn't known here, and it was refused: " .. name .. " " .. json.serialize(object(given)), true))
		end

		local function begin_if_it_can()
			--: returns()
			local thread = main
			if not thread or not is_there or beginning.was_told() then return end
			if lost_count > 0 then thread.live.lose("the beginning of what was said since the session began to run", ("there was no more room for it (%d messages)"):format(lost_count)) end
			local both = { session = thread.live.session, permissions = thread.live.permissions } --: is(both, sessions.Started)
			beginning.has_now_begun(both, function() return how_it_is end)
		end

		local function thread_began(value)
			--: is(value, Fields)
			--: returns()
			local thread = fields_of(value.thread) or NONE
			local id = text_of(thread.id)
			if not id then return beginning.fail_to_begin(results.failed("Codex didn't say which session it began")) end
			local title = text_of(thread.name) or text_of(note.title)
			main = add_thread(id, { program_name = "Codex", title = title, directory = text_of(value.cwd) or directory, model_name = text_of(value.model), started_at_unix_seconds = number_of(thread.createdAt) }, talk)
			local all = early
			early = {}
			for _, one in ipairs(all) do hear(one.name, one.given, one.early_message) end
			begin_if_it_can()
		end

		-- What is still missing until there is a thread, in this order.
		local function next_due(number)
			--: is(number, Number)
			--: returns(Optional(String))
			local refused = refusals[1]
			-- Section 5.1 of JSON-RPC: there's no such method.
			if refused then return rpc_talking.refusal(refused, -32601, "this can't be answered here") end
			if not has_introduced then return rpc_talking.request(number, "initialize", { clientInfo = object({ name = "pdog", version = options.client_version }) }) end
			if not is_known then return nil end
			if not has_noted then return rpc_talking.serialize_notification("initialized", {}) end
			if has_begun_thread then return nil end
			local resumes, policy = before and before.began_with_session, "on-request"
			local name, given = of_call(function(connection)
				if resumes and up_to then
					codex.thread_fork(connection, { threadId = resumes, lastTurnId = up_to, excludeTurns = true, cwd = directory, model = model, approvalPolicy = policy, approvalsReviewer = "user", sandbox = "read-only" }, hear_nothing)
				elseif resumes then
					codex.thread_resume(connection, { threadId = resumes, excludeTurns = true, cwd = directory, model = model, approvalPolicy = policy, approvalsReviewer = "user", sandbox = "read-only" }, hear_nothing)
				else
					codex.thread_start(connection, { cwd = directory, model = model, approvalPolicy = policy, approvalsReviewer = "user", sandbox = "read-only" }, hear_nothing)
				end
			end)
			return rpc_talking.request(number, name, given)
		end

		rpc_talk = rpc_talking.new(tools, options.random_bytes, program, { on_request_sent = function(request)
			if request.request_name == "initialize" then has_introduced = true elseif BEGINNINGS[request.request_name] then has_begun_thread = true end
		end, on_notification_sent = function(name) if name == "initialized" then has_noted = true end end, on_response_received = function(request, value, failure, message)
			--: is(failure, Optional(rpc.ErrorObject))
			local name = request.request_name
			if name == "initialize" then
				if failure then return beginning.fail_to_begin(results.failed(failure.message)) end
				is_known = true
			elseif BEGINNINGS[name] then
				if failure then return beginning.fail_to_begin(results.failed(failure.message)) end
				thread_began(fields_of(value) or NONE)
			else drop({ request.request_message.message_number, message.message_number }) end
		end, on_notification_received = hear, on_request_received = hear_question, question_answered = function(key, message)
			local asked = questions[key]
			questions[key] = nil
			for i, one in ipairs(refusals) do
				if one == key then
					table.remove(refusals, i)
					break
				end
			end
			if main then main.live.settle(key) end
			if asked then drop({ asked, message.message_number }) end
		end, on_invalid_message = function(message)
			local thread = main
			if thread then thread.live.add(known.unknown({ session = thread.id, id = ("line %d"):format(message.message_number) }, "a broken line", message.message_text)) end
		end, next_due = next_due, on_history_replayed = function(lost, is_ended)
			lost_count = lost
			if is_ended then return end
			is_there = true
			begin_if_it_can()
			beginning.wait_for_it()
		end, on_program_blocked = function()
			local thread = main
			if thread then thread.live.add(known.notice({ session = thread.id, id = "no room" }, "Codex has to wait, as there's no more room for what it says", true)) end
		end, has_ended = function(ending)
			how_it_is = ending and "ended" or "lost"
			local reason = kept.why_ended(ending)
			for _, one in pairs(threads) do one.live.end_it(reason) end
			local sent_messages = sent
			sent = {}
			running.report_sent_messages_as_unclear(sent_messages)
			is_there = ending ~= nil
			begin_if_it_can()
			beginning.ends_early(ending)
		end })
	end
	--: is(attach, kept.Attach)
	local running_ones = kept.new(tools, options.runs_among, KIND, directory, attach)

	local function start(from, told)
		--: is(from, From)
		--: is(told, results.ResultCallback(sessions.Started))
		--: returns(Running)
		local before, up_to = from.goes_on_with, from.up_to
		local note = { title = from.session_title, model_name = options.model_name, up_to = up_to } --: is(note, Fields)
		if before then kept.note_earlier(note, before) end
		-- By the id of the session where it's known, so that two that go on with the same one at once start it once.
		local id = KIND .. " " .. (before and not up_to and before.began_with_session or "new " .. talking.random_name(options.random_bytes))
		earlier_of[id] = from.before_it
		return running_ones.start_session_program({ kept_id = id, program_kind = KIND, program_note = json.serialize_surrogateescape(object(note)), runs_in_directory = directory, program_path = options.codex_path, program_words = { "app-server" }, program_variables = options.program_environment,
			message_framing = "lines", lives_on = true }, told)
	end

	return { start_session = function(told) return start({}, told) end, list_running = function(told) return running_ones.list_kept(told) end, go_on = function(session, told)
		--: is(session, sessions.Session)
		local id = known.session_id(session)
		if not id then return results.deliver_later(tools, told, results.failed("this isn't a session of Codex")) end
		local steps = results.create_operation_sequence()
		steps.set_current_operation(running_ones.end_or_find(id, function(found)
			if found.discriminator ~= "done" then return told(found) end
			local there = found.value
			if there then return told(results.success(there)) end
			steps.set_current_operation(kept.until_now(tools, known, session, id, function(before, listed)
				if before.discriminator ~= "done" then return told(before) end
				steps.set_current_operation(start({ goes_on_with = before.value, before_it = listed, session_title = session.about.title }, told))
			end))
		end))
		return steps.operation
	end, go_on_from = function(entry, told)
		--: is(entry, sessions.Entry)
		local id = known.entry_id(entry)
		local point = id and id.point
		local list_all = id and known.list_of(id.session)
		if not id or not point then return results.deliver_later(tools, told, results.failed("Codex can't go on from here")) end
		local list_before = nil --: is(list_before, Optional(running.ListEntries))
		if list_all then list_before = running.up_to(list_all, entry.is_same_as) end
		return start({ up_to = point, goes_on_with = { began_with_session = id.session, last_entry_id = id.id }, before_it = list_before }, told)
	end }
end
