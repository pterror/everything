-- listed_services({ tools, sources, none }) -> the schedules.service_rows Listing of the services of several init systems in one list.
--   sources: each { scope, source }: scope: "system" or "user", which the rows say; source: a schedules.service_sources Source. Two with the same scope are one init system each, and a name is taken once
--   none: what listing fails with where there is no source, for people
--
-- A source that can't be listed is a loss of the list, and the others are shown; if none can, listing fails with the reason of the first.
-- It follows the sources only while it's followed itself.
local property = require("search.property")
local results = require("results")
local rows = require("schedules.service_rows")
local schedules = require("schedules.service")
local sources = require("schedules.service_sources")

--: ScopedServiceSource = {
--:   scope = String,
--:   source = sources.Source,
--: }
--: Options = {
--:   event_loop = results.EventLoop,
--:   sources = List(ScopedServiceSource),
--:   none = String,
--: }
-- from: which of the sources has it
--: Known = {
--:   from = Number,
--:   row = rows.Row,
--: }

-- How many rows are told or listed at once, as each is written for who follows from afar.
local PART = 32
-- What a row says for each phase of schedules.service.
local STATES = { running = "running", starting = "starting", ending = "stopping", stopped = "stopped", failed = "failed", ["waits to try again"] = "restarting" }
--: is(STATES, Map(schedules.Phase, String))
local STARTS = { stopped = true, failed = true } --: is(STARTS, Set(String))
local STOPS = { running = true, starting = true, ["waits to try again"] = true } --: is(STOPS, Set(String))

-- A key is part of an address, so it has letters, digits, "." and "-" as they are, and every other byte as "_" and two digits.
local function key_of(scope, name)
	--: is(scope, String); is(name, String)
	--: returns(String)
	return scope .. "." .. name:gsub("[^%w.-]", function(one) return ("_%02x"):format(one:byte() or 0) end)
end

local function text(name, value)
	--: is(name, String); is(value, String)
	--: returns(property.TextProperty)
	local own = { discriminator = "text", name = name, text = value } --: is(own, property.TextProperty)
	return own
end

local function row_of(scope, seen)
	--: is(scope, String); is(seen, sources.Seen)
	--: returns(rows.Row)
	local service, phase, starts = seen.service, seen.phase, seen.starts
	local all = { text(property.names.title, service.name), text("scope", scope) } --: is(all, List(property.Property))
	local about, since = service.about, seen.since_unix_seconds
	if about then all[#all + 1] = text(property.names.note, about) end
	if phase then all[#all + 1] = text("state", STATES[phase] or phase) end
	if starts ~= nil then all[#all + 1] = { discriminator = "yes or no", name = "starts_with_computer", is_true = starts } end
	if since and phase == "running" then all[#all + 1] = { discriminator = "time", name = "running_since", unix_seconds = since } end
	local at_start = service.at_start
	local function choose(whether)
		--: is(whether, Boolean)
		--: returns(Optional(Function({ results.ResultCallback(results.NoValue) }, { results.Operation })))
		if not at_start or starts ~= not whether then return nil end
		return function(told)
			--: is(told, results.ResultCallback(results.NoValue))
			return at_start.change(whether, told)
		end
	end
	-- What the init system or its tool refuses is said in its words, after what was tried on which service.
	local function say(verb, act)
		--: is(verb, String); is(act, Optional(Function({ results.ResultCallback(results.NoValue) }, { results.Operation })))
		--: returns(Optional(Function({ results.ResultCallback(results.NoValue) }, { results.Operation })))
		if not act then return nil end
		return function(told)
			--: is(told, results.ResultCallback(results.NoValue))
			return act(function(result)
				if result.discriminator == "failed" then return told(results.failed("Can't " .. verb .. " “" .. service.name .. "”: " .. result.error_message)) end
				told(result)
			end)
		end
	end
	-- Of one whose state nobody says, nothing is known that would rule anything out.
	local row = { key = key_of(scope, service.name), name = service.name, properties = all,
		start_service = say("start", (not phase or STARTS[phase]) and service.start or nil),
		stop_service = say("stop", (not phase or STOPS[phase]) and service.stop or nil),
		restart_service = say("restart", (not phase or phase == "running") and service.restart or nil),
		enable_service = say("enable", choose(true)), disable_service = say("disable", choose(false)) }
	--: is(row, rows.Row)
	return row
end

return function(options)
	--: is(options, Options)
	local tools, all = options.event_loop, options.sources
	local known = {} --: is(known, Map(String, Known))
	local is_listed = false
	local followers = {} --: is(followers, List(results.EventListener(rows.Changes)))
	local stops = {} --: is(stops, List(Function({}, {})))

	-- Every source's services, as rows; and of the sources that couldn't be listed, why.
	local function look(done)
		--: is(done, Function({ List(rows.Row), List(results.DataLoss) }, { }))
		--: returns(results.Operation)
		local found, losses, left = {}, {}, #all --: is(found, List(rows.Row)); is(losses, List(results.DataLoss))
		local runs = {} --: is(runs, List(results.Operation))
		local new = {} --: is(new, Map(String, Known))
		local function finish()
			--: returns()
			known, is_listed = new, true
			done(found, losses)
		end
		if left == 0 then tools.schedule(finish, tools.now_ms()) end
		for i, one in ipairs(all) do
			runs[i] = one.source.list(function(listed)
				if listed.discriminator == "done" then
					for _, seen in ipairs(listed.value) do
						local row = row_of(one.scope, seen)
						if not new[row.key] then
							local now = { from = i, row = row } --: is(now, Known)
							new[row.key] = now
							found[#found + 1] = row
						end
					end
				else losses[#losses + 1] = { lost_item_description = one.scope .. " services", identifying_content = nil, reason = results.error_message_from_result(listed), changes_missing_since_unix_seconds = nil } end
				left = left - 1
				if left == 0 then finish() end
			end)
		end
		return { cancel = function() for _, run in ipairs(runs) do run.cancel() end end }
	end

	local function tell(changes)
		--: is(changes, rows.Changes)
		--: returns()
		for _, follower in ipairs({ unpack(followers) }) do follower.on_event(changes) end
	end

	local function begin()
		--: returns()
		for i, one in ipairs(all) do
			local follow = one.source.follow
			if follow then
				stops[#stops + 1] = follow({ on_started = function(gap)
					if not gap.can_have_missed_events then return end
					for _, follower in ipairs({ unpack(followers) }) do
						follower.on_interrupted("the " .. one.scope .. " services changed as a whole")
						follower.on_started({ can_have_missed_events = true })
					end
				end, on_interrupted = function() end, on_event = function(seens)
					local changes = { changed_rows = {}, removed_keys = {} } --: is(changes, rows.Changes)
					for _, seen in ipairs(seens.seen) do
						local row = row_of(one.scope, seen)
						local before = known[row.key]
						if not before or before.from == i then
							local now = { from = i, row = row } --: is(now, Known)
							known[row.key] = now
							changes.changed_rows[#changes.changed_rows + 1] = row
						end
					end
					for _, name in ipairs(seens.gone) do
						local key = key_of(one.scope, name)
						local before = known[key]
						if before and before.from == i then
							known[key] = nil
							changes.removed_keys[#changes.removed_keys + 1] = key
						end
					end
					if #changes.changed_rows > 0 or #changes.removed_keys > 0 then tell(changes) end
				end }).cancel
			end
		end
	end

	local own = { list = function(told)
		--: is(told, results.ResultCallback(results.ListPage(rows.Row)))
		local is_over = false
		local running = look(function(found, losses)
			if is_over then return end
			is_over = true
			if #all == 0 then return told(results.failed(options.none)) end
			local first = losses[1]
			if first and #losses == #all then return told(results.failed("Can't list services: " .. first.reason .. ".")) end
			told(results.success_with_first_page_of_list(tools, found, PART, losses))
		end)
		return { cancel = function()
			if is_over then return end
			is_over = true
			running.cancel()
			told({ discriminator = "stopped" })
		end }
	end, find_row_by_key = function(key, told)
		--: is(key, String)
		--: is(told, results.ResultCallback(Optional(rows.Row)))
		local function answer()
			--: returns(results.Success(Optional(rows.Row)))
			local one = known[key]
			return results.success(one and one.row or nil)
		end
		if is_listed then return results.deliver_later(tools, told, answer()) end
		local is_over = false
		local running = look(function()
			if is_over then return end
			is_over = true
			told(answer())
		end)
		return { cancel = function()
			if is_over then return end
			is_over = true
			running.cancel()
			told({ discriminator = "stopped" })
		end }
	end, subscribe_to_changes = function(follower)
		--: is(follower, results.EventListener(rows.Changes))
		followers[#followers + 1] = follower
		follower.on_started({ can_have_missed_events = false })
		if #followers == 1 then begin() end
		return { cancel = function()
			for i, one in ipairs(followers) do
				if one == follower then
					table.remove(followers, i)
					break
				end
			end
			if #followers > 0 then return end
			for _, stop in ipairs(stops) do stop() end
			stops = {}
		end }
	end }
	--: is(own, rows.Listing)
	return own
end
