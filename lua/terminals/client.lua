-- Terminals that another process has: the other side of terminals.server, over any way that leads there.
--
--   reaching({ tools, reach, environment }) -> terminal.Terminals, close(). reach: opened when something is wanted, and again whenever it breaks while somebody follows.
--     environment: what each program that is started from here gets, before what NewTerminal says
-- If the way breaks, what was typed or done and isn't answered is "unclear", as it can have arrived, and who follows hears again once it's mended. If then other terminals are
-- there than before, as that process was started anew, the earlier ones have an end of which nobody knows more.
local message_streams = require("net.reconnecting_message_stream")
local messages = require("object_store.length_prefixed_messages")
local results = require("results")
local streams = require("net.streams")
local terminal = require("terminals.terminal")
local wire = require("terminals.protocol")

--: local Nothing = results.NoValue
--: local Running = results.Operation
--: local Terminal = terminal.Terminal
--: Options = { tools = results.EventLoop, reach = streams.Connector, environment = List(terminal.Variable) }
-- take(nil, trouble) if the way broke or there was none
--: Take = Function({ Optional(wire.From), Optional(results.ErrorResult) }, {})
-- changes: whether it can have done something without an answer. goes_on: it's asked again after a break. is_sent: over the way that is there now
--: Question = { put = Function({ wire.Out }, {}), take = Take, changes = Boolean, is_sent = Boolean, follows = Boolean }
--: Own = { number = Number, instance = String }
--: OwnTerminal = { identity_of_own_terminal = Own, own_terminal = Terminal }
--: Listener = { follower = results.EventListener(List(Terminal)), has_begun = Boolean }

return function(options)
	--: is(options, Options)
	local tools = options.tools
	local instance, list, last = nil, nil, 0
	--: is(instance, Optional(String)); is(list, Optional(List(Terminal)))
	local questions, owns, listening, waiting = {}, {}, {}, {}
	--: is(questions, Map(Number, Question)); is(owns, List(OwnTerminal)); is(listening, List(Listener)); is(waiting, List(Function({ results.Result(List(Terminal)) }, {})))
	-- An Own doesn't have its terminal, as its entry would then never be removed.
	local own_of = weak_map() --: is(own_of, Map(Terminal, Own))
	local way = nil --: is(way, Optional(message_streams.ReconnectingMessageStream))
	local function say(out)
		--: is(out, wire.Out)
		--: returns()
		if way then way.send_encoded_message(messages.encode_message(out:bytes())) end
	end

	local function send(id, one)
		--: is(id, Number)
		--: is(one, Question)
		--: returns()
		if not instance then return end
		local out = wire.create_writer()
		out:number(id)
		one.put(out)
		one.is_sent = true
		say(out)
	end
	local function stop_there(id)
		--: is(id, Number)
		--: returns()
		local out = wire.create_writer()
		out:number(id)
		out:text("stop")
		say(out)
	end
	local function is_wanted()
		for _, one in pairs(questions) do if one.follows or not one.is_sent then return true end end
		return #listening > 0 or #waiting > 0
	end
	local function in_order()
		--: returns(List(Number))
		local ids = {}
		--: is(ids, List(Number))
		for id in pairs(questions) do ids[#ids + 1] = id end
		table.sort(ids)
		return ids
	end

	local function broke(why)
		--: is(why, String)
		--: returns()
		local was_open = instance ~= nil
		instance, list = nil, nil
		for _, id in ipairs(in_order()) do
			local one = questions[id]
			if one and one.follows then
				one.is_sent = false
				one.take(nil, results.failed(why))
			elseif one and (one.is_sent or not was_open) then
				questions[id] = nil
				if one.is_sent and one.changes then one.take(nil, { discriminator = "unclear", error_message = why }) else one.take(nil, { discriminator = "not now", error_message = why, retry_after_ms = nil }) end
			end
		end
		local asked = waiting
		waiting = {}
		for _, told in ipairs(asked) do told({ discriminator = "not now", error_message = why, retry_after_ms = nil }) end
		for _, one in ipairs(listening) do one.follower.on_interrupted(why) end
	end
	local function open() if way then way.open_if_needed() end end

	local function ask(question)
		--: is(question, Question)
		--: returns(Running, Number)
		last = last + 1
		local id = last
		questions[id] = question
		if way and way.is_stream_open() then send(id, question) else open() end
		return { cancel = function()
			if questions[id] ~= question then return end
			if question.is_sent and not question.follows then
				return stop_there(id)
			end
			questions[id] = nil
			if question.follows then
				if question.is_sent then stop_there(id) end
				return
			end
			tools.schedule(function() question.take(nil, { discriminator = "stopped" }) end, tools.now_ms())
		end }, id
	end

	-- One without a value.
	local function change(own, what, put, told)
		--: is(own, Own)
		--: is(what, String)
		--: is(put, Function({ wire.Out }, {}))
		--: is(told, results.ResultCallback(Nothing))
		--: returns(Running)
		if instance and own.instance ~= instance then return results.deliver_later(tools, told, results.failed("what kept this terminal has ended, and with it the program")) end
		return (ask({ put = function(out)
			out:text(what)
			out:number(own.instance == instance and own.number or -1)
			put(out)
		end, changes = true, is_sent = false, follows = false, take = function(from, trouble)
			local why = trouble or from and wire.take_trouble(from)
			if why then told(why) else told(results.success_without_value) end
		end }))
	end

	local function take_lines(told)
		--: is(told, results.ResultCallback(results.ListPage(terminal.Line)))
		--: returns(Take, Function({ Number }, {}))
		local from_instance, id = nil, 0
		--: is(from_instance, Optional(String)); is(id, Number)
		local function take(from, trouble)
			--: is(from, Optional(wire.From))
			--: is(trouble, Optional(results.ErrorResult))
			local why = trouble or from and wire.take_trouble(from)
			if why or not from then
				if why then told(why) end
				return
			end
			local items, has_more = wire.take_list(from, wire.take_line), from:flag()
			from_instance = instance
			local more = nil --: is(more, Optional(Function({ results.ResultCallback(results.ListPage(terminal.Line)) }, { Running })))
			if has_more then more = function(own_told)
				if from_instance ~= instance then return results.deliver_later(tools, own_told, { discriminator = "not now", error_message = "the way there broke, so the list has to begin again", retry_after_ms = nil }) end
				local next_take, set_next = take_lines(own_told)
				local running, own_id = ask({ put = function(out)
					out:text("more")
					out:number(id)
				end, changes = false, is_sent = false, follows = false, take = next_take })
				set_next(own_id)
				return running
			end end
			told(results.success_with_list_page(items, more))
		end
		--: is(take, Take)
		return take, function(own_id) id = own_id end
	end

	local function none()
		--: returns()
	end

	local function made(from, now)
		--: is(from, wire.From)
		--: is(now, String)
		--: returns(Terminal)
		local number, name = from:number(), from:text()
		local can_point, can_focus, can_resize, can_rename, has_history, can_forget = from:flag(), from:flag(), from:flag(), from:flag(), from:flag(), from:flag()
		for _, one in ipairs(owns) do
			if one.identity_of_own_terminal.number == number and one.identity_of_own_terminal.instance == now then
				one.own_terminal.name = name
				return one.own_terminal
			end
		end
		local own = nil --: is(own, Optional(Own))
		local function with(what, put, told)
			--: is(what, String)
			--: is(put, Function({ wire.Out }, {}))
			--: is(told, results.ResultCallback(Nothing))
			--: returns(Running)
			local it = own
			if not it then error("this isn't made yet") end
			return change(it, what, put, told)
		end
		local function put_number(what)
			--: is(what, String)
			--: returns(Function({ wire.Out }, {}))
			return function(out)
				out:text(what)
				-- One of an earlier process isn't there.
				out:number(now == instance and number or -1)
			end
		end

		local new_one = {
			name = name,
			is_same_as = function(other)
				local it = own_of[other]
				return it ~= nil and it.number == number and it.instance == now
			end,
			follow = function(follower)
				local got, has_begun, is_over, last_screen = wire.create_received_state(), false, false, nil
				--: is(last_screen, Optional(terminal.Screen))
				local steady = results.create_order_enforcing_listener(follower)
				return (ask({ put = put_number("follow"), changes = false, is_sent = false, follows = true, take = function(from_there, trouble)
					if is_over then return end
					if trouble then
						got = wire.create_received_state()
						return steady.on_interrupted(results.error_message_from_result(trouble))
					end
					if not from_there then return end
					local kind = from_there:text()
					if kind == "heard" then
						local one = wire.take_happening(from_there, got)
						if one.discriminator == "seen" then last_screen = one.screen else has_begun = true end
						steady.on_event(one)
					elseif kind == "started" then
						local gap = from_there:flag()
						steady.on_started({ can_have_missed_events = gap or has_begun })
						has_begun = true
					elseif kind == "interrupted" then steady.on_interrupted(from_there:text())
					else
						-- The terminal isn't there any more.
						is_over = true
						local before = last_screen
						if not before then return steady.on_interrupted("what kept this terminal has ended, and with it the program") end
						if before.ending then return end
						steady.on_started({ can_have_missed_events = true })
						steady.on_event({ discriminator = "seen", screen = { columns = before.columns, rows = before.rows, cursor = nil, title = before.title, directory = before.directory, is_whole_page = before.is_whole_page,
							takes_pointer = false, takes_wheel = false, knows_pasting = false, colors = before.colors, waits_for = nil, progress = nil,
							ending = { discriminator = "unclear", error_message = "what kept this terminal has ended" } } })
					end
				end }))
			end,
			read_screen = function(told)
				return (ask({ put = put_number("read"), changes = false, is_sent = false, follows = false, take = function(from_there, trouble)
					local why = trouble or from_there and wire.take_trouble(from_there)
					if why then told(why) elseif from_there then told(results.success(wire.take_screen(from_there, wire.create_received_state()))) end
				end }))
			end,
			type_text = function(typed, told) return with("type", function(out) out:text(typed.text) end, told) end,
			press = function(press, told) return with("press", function(out) wire.put_press(out, press) end, told) end,
			paste = function(paste, told) return with("paste", function(out)
				out:text(paste.text)
				out:flag(paste.may_run_lines)
			end, told) end,
			point = can_point and function(point, told) return with("point", function(out) wire.put_point(out, point) end, told) end or nil,
			tell_focus = can_focus and function(focus, told) return with("focus", function(out) out:flag(focus.is_in_front) end, told) end or nil,
			resize = can_resize and function(size, told) return with("resize", function(out) wire.put_size(out, size) end, told) end or nil,
			rename = can_rename and function(new_name, told) return with("rename", function(out) out:text(new_name) end, told) end or nil,
			ask_to_end = function(told) return with("ask to end", none, told) end,
			kill_process = function(told) return with("end now", none, told) end,
			remove = function(told) return with("remove", none, told) end,
			history = has_history and {
				list_lines = function(told)
					local take, set = take_lines(told)
					local running, id = ask({ put = put_number("lines"), changes = false, is_sent = false, follows = false, take = take })
					set(id)
					return running
				end,
				forget = can_forget and function(told) return with("forget", none, told) end or nil,
			} or nil,
		}
		--: is(new_one, Terminal)
		local entry = { number = number, instance = now } --: is(entry, Own)
		own = entry
		local new_own_terminal = { identity_of_own_terminal = entry, own_terminal = new_one } --: is(new_own_terminal, OwnTerminal)
		owns[#owns + 1], own_of[new_one] = new_own_terminal, entry
		return new_one
	end

	local function heard(message)
		--: is(message, String)
		--: returns()
		local from = wire.create_reader(message)
		if not instance then
			local version = from:text()
			if version ~= wire.VERSION then error("what keeps the terminals is another version of this program: " .. version:sub(1, 100), 0) end
			instance = from:text()
			if way then way.reset_retry_delay() end
			for _, id in ipairs(in_order()) do
				local one = questions[id]
				if one then send(id, one) end
			end
			return
		end
		local now, id = instance, from:number()
		if id == 0 then
			if from:text() == "interrupted" then
				local why = from:text()
				for _, one in ipairs(listening) do one.follower.on_interrupted(why) end
				return
			end
			local all = wire.take_list(from, function() return made(from, now) end)
			-- Those that are gone needn't be known any more.
			local still = {}
			--: is(still, List(OwnTerminal))
			for _, one in ipairs(owns) do for _, own in ipairs(all) do if own == one.own_terminal then still[#still + 1] = one end end end
			owns, list = still, all
			local asked = waiting
			waiting = {}
			for _, told in ipairs(asked) do told(results.success(all)) end
			for _, one in ipairs(listening) do
				one.follower.on_started({ can_have_missed_events = one.has_begun })
				one.has_begun = true
				one.follower.on_event(all)
			end
			return
		end
		local one = questions[id]
		if not one then return end
		if not one.follows then questions[id] = nil end
		one.take(from, nil)
	end

	way = message_streams.create_message_stream(tools, options.reach, { is_connection_needed = is_wanted, on_message = heard, on_connection_failed = broke }, "what keeps the terminals has gone")

	local terminals = {
		list = function(told)
			local is_over = false
			local function tell(result)
				--: is(result, results.Result(List(Terminal)))
				--: returns()
				if is_over then return end
				is_over = true
				told(result)
			end
			local now = list
			if now then tools.schedule(function() tell(results.success(now)) end, tools.now_ms()) else
				waiting[#waiting + 1] = tell
				open()
			end
			return { cancel = function() tools.schedule(function() tell({ discriminator = "stopped" }) end, tools.now_ms()) end }
		end,
		start = function(new, told)
			return (ask({ put = function(out)
				out:text("start")
				local environment = {}
				--: is(environment, List(terminal.Variable))
				for _, one in ipairs(options.environment) do environment[#environment + 1] = one end
				for _, one in ipairs(new.environment) do environment[#environment + 1] = one end
				wire.put_new(out, { name = new.name, program_and_arguments = new.program_and_arguments, directory = new.directory, environment = environment, size = new.size, unclear_codes = new.unclear_codes })
			end, changes = true, is_sent = false, follows = false, take = function(from, trouble)
				local why = trouble or from and wire.take_trouble(from)
				if why then told(why) elseif from and instance then told(results.success(made(from, instance))) end
			end }))
		end,
		follow_list = function(follower)
			local entry = { follower = results.create_order_enforcing_listener(follower), has_begun = false } --: is(entry, Listener)
			listening[#listening + 1] = entry
			local now = list
			if now then
				tools.schedule(function()
					if entry.has_begun then return end
					for _, one in ipairs(listening) do
						if one == entry then
							entry.has_begun = true
							entry.follower.on_started({ can_have_missed_events = false })
							entry.follower.on_event(list or now)
						end
					end
				end, tools.now_ms())
			else open() end
			return { cancel = function() for i, one in ipairs(listening) do if one == entry then table.remove(listening, i) return end end end }
		end,
	}
	--: is(terminals, terminal.Terminals)
	return terminals, function()
		if way then way.close_stream() end
		questions, listening, waiting = {}, {}, {}
	end
end
