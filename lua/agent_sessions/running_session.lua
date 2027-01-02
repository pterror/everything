-- What all impls of a session that runs here have in common: who follows it, what was heard of it so far, and what it waits for.
--
--   running.new(options) -> a Live. options:
--     tools, known, id: agent_sessions.known's. about
--     earlier: list_entries of what was before it ran here, or nil. find_usage. talk
--   Live: session, permissions: for whoever started it
--     add(entry), change(entry): the same one as it is now. writing(is_thought, piece)
--     set_working(whether)
--     ask_permission(key, asking), ask_question(key, questions, answer, decline): key: what no other open one has. It's open until settle(key), which is for when the program has the
--       answer, whoever gave it. AskedPermission: say_refusal(why, told). WaySaid: say_way(told). answer(answers, told), decline(told): nil: it can't be said
--     is_waiting_for(key)
--     lose(what, why): something from before isn't in list_entries, which says so
--     end_it(why): the program is gone
--     is_ended()
--     wait_until_idle(told): done once it doesn't work any more
--   running.up_to(list, is_it) -> what lists the entry that is_it(entry) says yes to, and those before it. list: a list_entries that has it. If it hasn't, that's a loss
local known_ones = require("agent_sessions.known")
local results = require("results")
local sessions = require("agent_sessions.session")

local M = {}

--: local Running = results.Operation
--: local Told = results.ResultCallback(results.NoValue)
--: ListEntries = Function({ results.ResultCallback(results.ListPage(sessions.Entry)) }, { results.Operation })
--: Options = { tools = results.EventLoop, known = known_ones.Known, id = String, about = sessions.About, earlier = Optional(Function({ results.ResultCallback(results.ListPage(sessions.Entry)) }, { results.Operation })), find_usage = Optional(Function({ results.ResultCallback(sessions.Usage) }, { Running })), talk = sessions.Talk }
--: is_data_type(Options)
--: SayIt = Function({ Told }, {})
--: WaySaid = { way_allows = String, way_is_once = Boolean, say_way = SayIt }
--: is_data_type(WaySaid)
--: AskedPermission = { asks_to = sessions.Doing, asks_because = Optional(String), asked_by = Optional(String), reason_is_heard = Boolean, said_ways = List(WaySaid), say_refusal = Function({ String, Told }, {}) }
--: is_data_type(AskedPermission)
--: Reply = Function({ List(List(sessions.Chosen)), Told }, {})
--: Open = { key = String, wait = sessions.Wait, request = Optional(sessions.Request) }
--: Live = { session = sessions.Session, permissions = sessions.Permissions, add = Function({ sessions.Entry }, {}), change = Function({ sessions.Entry }, {}), writing = Function({ Boolean, String }, {}), set_working = Function({ Boolean }, {}), ask_permission = Function({ String, AskedPermission }, {}), ask_question = Function({ String, List(sessions.Question), Reply, Optional(SayIt) }, {}), is_waiting_for = Function({ String }, { Boolean }), lose = Function({ String, String }, {}), settle = Function({ String }, {}), end_it = Function({ String }, {}), is_ended = Function({}, { Boolean }), wait_until_idle = Function({ Told }, { Running }) }

-- A message that was sent to the program and that it hasn't said it got.
--: UnansweredSentMessage = { told = results.ResultCallback(sessions.Entry), is_over = Boolean }
--: is_data_type(UnansweredSentMessage)

-- Answers all messages that the program, which has ended, never said it got.
function M.report_sent_messages_as_unclear(sent_messages)
	--: is(sent_messages, Map(String, UnansweredSentMessage))
	--: returns()
	for _, message in pairs(sent_messages) do
		if not message.is_over then
			message.is_over = true
			message.told({ discriminator = "unclear", error_message = "the program ended before it said whether it got that" })
		end
	end
end

local AT_ONCE = 50
local NOT_OPEN = "it isn't open any more"

function M.up_to(list, is_it)
	--: is(list, Function({ results.ResultCallback(results.ListPage(sessions.Entry)) }, { results.Operation }))
	--: is(is_it, Function({ sessions.Entry }, { Boolean }))
	--: returns(ListEntries)
	return function(told)
		--: is(told, results.ResultCallback(results.ListPage(sessions.Entry)))
		local steps = results.create_operation_sequence()
		local function look(result)
			--: is(result, results.Result(results.ListPage(sessions.Entry)))
			if result.discriminator ~= "done" then return told(result) end
			local left, is_there = {}, false
			--: is(left, List(sessions.Entry))
			for _, one in ipairs(result.value.items) do
				if is_it(one) then is_there = true end
				if is_there then left[#left + 1] = one end
			end
			local more = result.value.list_more
			local missing = { lost_item_description = "what was said before the session was gone on with", reason = "the entry that it was gone on from isn't there any more" } --: is(missing, results.DataLoss)
			if is_there then return told(results.success_with_list_page(left, more, result.value.data_losses)) end
			if not more then return told(results.success_with_list_page(left, nil, { missing })) end
			steps.set_current_operation(more(look))
		end
		--: is(look, results.ResultCallback(results.ListPage(sessions.Entry)))
		steps.set_current_operation(list(look))
		return steps.operation
	end
end

function M.new(options)
	--: is(options, Options)
	--: returns(Live)
	local tools, known = options.tools, options.known
	local entries, places, followers, watchers, open, idle = {}, {}, {}, {}, {}, {}
	--: is(entries, List(sessions.Entry)); is(places, Map(String, Number)); is(open, List(Open))
	--: is(followers, List(results.EventListener(sessions.Happening))); is(watchers, List(results.EventListener(sessions.Asking))); is(idle, List(Told))
	local losses = {} --: is(losses, List(results.DataLoss))
	local is_working, ended = false, nil
	--: is(ended, Optional(String))

	local function tell(happening)
		--: is(happening, sessions.Happening)
		--: returns()
		-- Whoever hears can stop to follow, or begin.
		local all = { unpack(followers) }
		for _, one in ipairs(all) do one.on_event(happening) end
	end
	local function tell_watchers(asking)
		--: is(asking, sessions.Asking)
		--: returns()
		local all = { unpack(watchers) }
		for _, one in ipairs(all) do one.on_event(asking) end
	end
	local function state()
		--: returns(sessions.State)
		local why = ended
		if why then return { discriminator = "ended", why = why } end
		if #open > 0 then
			local all = {}
			--: is(all, List(sessions.Wait))
			for i, one in ipairs(open) do all[i] = one.wait end
			return { discriminator = "waiting", waits_for = all }
		end
		if is_working then return { discriminator = "working" } end
		return { discriminator = "idle" }
	end
	local function tell_state()
		local now = state()
		tell({ discriminator = "state", state = now })
		if now.discriminator ~= "idle" and now.discriminator ~= "ended" then return end
		local all = idle
		idle = {}
		for _, one in ipairs(all) do one(results.success_without_value) end
	end

	-- Added to the end of `list`, and told at first what `begin` says.
	local function follow(list, follower, begin)
		--: is(list, List(results.EventListener(T)))
		--: is(follower, results.EventListener(T))
		--: is(begin, Function({ results.EventListener(T) }, {}))
		--: returns(Running)
		local is_over = false
		tools.schedule(function()
			if is_over then return end
			list[#list + 1] = follower
			follower.on_started({ can_have_missed_events = false })
			begin(follower)
		end, tools.now_ms())
		return { cancel = function()
			is_over = true
			for i, one in ipairs(list) do if one == follower then return table.remove(list, i) end end
		end }
	end

	-- from: how many are left, the newest first. New ones only come after them.
	local function list(from, told)
		--: is(from, Number)
		--: is(told, results.ResultCallback(results.ListPage(sessions.Entry)))
		--: returns(Running)
		local part, last = {}, math.max(0, from - AT_ONCE)
		--: is(part, List(sessions.Entry))
		for i = from, last + 1, -1 do part[#part + 1] = entries[i] end
		local more = options.earlier
		if last > 0 then more = function(hear) return list(last, hear) end end
		return results.deliver_later(tools, told, results.success_with_list_page(part, more, last == 0 and { unpack(losses) } or nil))
	end

	local function settle(key)
		--: is(key, String)
		--: returns()
		for i, one in ipairs(open) do
			if one.key == key then
				table.remove(open, i)
				local request = one.request
				if request then tell_watchers({ discriminator = "settled", request = request }) end
				return tell_state()
			end
		end
	end
	local function is_open(key)
		--: is(key, String)
		--: returns(Boolean)
		for _, one in ipairs(open) do if one.key == key then return true end end
		return false
	end
	local function answered(key, told, say)
		--: is(key, String)
		--: is(told, Told)
		--: is(say, SayIt)
		--: returns(Running)
		if not is_open(key) then return results.deliver_later(tools, told, results.failed(NOT_OPEN)) end
		say(told)
		-- It can be said already, so it can't be stopped.
		return { cancel = function() end }
	end

	local session = { key = options.id, about = options.about, list_entries = function(told) return list(#entries, told) end, find_usage = options.find_usage, follow = function(follower) return follow(followers, follower, function(own) own.on_event({ discriminator = "state", state = state() }) end) end, talk = options.talk } --: is(session, sessions.Session)
	known.session(options.id, session)

	local requests = weak_map() --: is(requests, Map(sessions.Request, String))
	return { session = session, permissions = { follow_requests = function(follower)
		return follow(watchers, follower, function(own)
			for _, one in ipairs({ unpack(open) }) do
				local request = one.request
				if request then own.on_event({ discriminator = "asked", request = request }) end
			end
		end)
	end }, add = function(entry)
		--: is(entry, sessions.Entry)
		entries[#entries + 1] = entry
		local id = known.entry_id(entry)
		if id then places[id.id] = #entries end
		tell({ discriminator = "added", entry = entry })
	end, change = function(entry)
		--: is(entry, sessions.Entry)
		local id = known.entry_id(entry)
		local place = id and places[id.id]
		if place then entries[place] = entry end
		tell({ discriminator = "changed", entry = entry })
	end, writing = function(is_thought, piece) tell({ discriminator = "writing", is_thought = is_thought, piece = piece }) end, set_working = function(whether)
		if whether == is_working then return end
		is_working = whether
		if #open == 0 and not ended then tell_state() end
	end, ask_permission = function(key, asking)
		--: is(asking, AskedPermission)
		local ways = {}
		--: is(ways, List(sessions.WayToAllow))
		for i, one in ipairs(asking.said_ways) do ways[i] = { allows_what = one.way_allows, is_only_once = one.way_is_once, allow_it = function(told) return answered(key, told, one.say_way) end } end
		local request = { does = asking.asks_to, why = asking.asks_because, who_asks = asking.asked_by, is_same_as = function(other) return requests[other] == key end, hears_reason = asking.reason_is_heard,
			ways_to_allow = ways, refuse = function(reason, told) return answered(key, told, function(said) asking.say_refusal(reason, said) end) end } --: is(request, sessions.Request)
		requests[request] = key
		open[#open + 1] = { key = key, wait = { discriminator = "permission", does = asking.asks_to }, request = request }
		tell_watchers({ discriminator = "asked", request = request })
		tell_state()
	end, ask_question = function(key, questions, answer, decline)
		open[#open + 1] = { key = key, wait = { discriminator = "question", questions = questions, answer = function(answers, told)
			if #answers ~= #questions then return results.deliver_later(tools, told, results.failed("there are " .. #questions .. " questions, and " .. #answers .. " answers")) end
			return answered(key, told, function(said) answer(answers, said) end)
		end, decline_to_answer = decline and function(told) return answered(key, told, decline) end } }
		tell_state()
	end, is_waiting_for = is_open, lose = function(what, why) losses[#losses + 1] = { lost_item_description = what, reason = why } end, settle = settle, end_it = function(why)
		if ended then return end
		ended, is_working = why, false
		local all = open
		open = {}
		for _, one in ipairs(all) do
			local request = one.request
			if request then tell_watchers({ discriminator = "settled", request = request }) end
		end
		tell_state()
	end, is_ended = function() return ended ~= nil end, wait_until_idle = function(told)
		local now = state().discriminator
		if now == "idle" or now == "ended" then return results.deliver_later(tools, told, results.success_without_value) end
		idle[#idle + 1] = told
		return { cancel = function() end }
	end }
end

return M
