-- Tasks made of cards (lua/icalendar_vcard/card.lua), each one iCalendar (RFC 5545) with a VTODO.
--
--   kept.task_list({ tools, cards, format, zones_of, here, name, poll_ms }) -> a task.TaskList. As calendars.icalendar_calendar's
--
-- What is part of what, a RELATED-TO says in the part. A part of something that isn't there is told as if it were none.
local card = require("icalendar_vcard.card")
local content_lines = require("net.content_lines")
local days = require("times.days")
local fields = require("icalendar_vcard.fields")
local hash = require("web.hash")
local repeats = require("times.recurrence")
local results = require("results")
local rules = require("times.recurrence_rule_format")
--: local schema = require("net.json_schema")
local tasks = require("tasks.task")
local zones = require("times.time_zones")

local M = {}

--: TaskListDependencies = { now_ms = Function({}, { Number }), now_unix_seconds = Function({}, { Number }), schedule = Function({ Function({}, {}), Optional(Number) }, {}), random_bytes = Function({ Number }, { String }) }
--: is_data_type(TaskListDependencies)
--: extends(TaskListDependencies, results.EventLoop)
--: Options = { dependencies = TaskListDependencies, cards = card.Cards, format = content_lines.ContentLineFormat, zones_of = fields.ZonesOf, local_time_zone = zones.TimeZone, name = String, poll_ms = Number }
--: is_data_type(Options)
--: local Component = schema.Fields
--: local Running = results.Operation
--: local Task = tasks.Task
--: Read = { card = card.Card, whole = Component, own = Component, uid = String, part_of = String, moments = Function({ fields.Property }, { List(fields.DateOrDateTime) }) }

local FAR = 100 * 366 * 86400

function M.task_list(options)
	--: is(options, Options)
	--: returns(tasks.TaskList)
	local tools, cards, format, here = options.dependencies, options.cards, options.format, options.local_time_zone

	local function read(own)
		--: is(own, card.Card)
		--: returns(Optional(Read))
		local whole = fields.parse_calendar_or_card_text(format, own.text)
		local todo = whole and fields.list_components(whole, "VTODO")[1]
		if not whole or not todo then return nil end
		local part_of = ""
		for _, one in ipairs(fields.list_properties(todo, "RELATED-TO")) do
			local kind = fields.parameter(one, "RELTYPE"):upper()
			if kind == "" or kind == "PARENT" then part_of = fields.plain(one.value) end
		end
		return { card = own, whole = whole, own = todo, uid = fields.text(todo, "UID"), part_of = part_of, moments = fields.moments(options.zones_of, whole) }
	end

	local function stamp(own)
		--: is(own, Component)
		--: returns()
		local now = fields.date_time_text_from_clock(math.floor(tools.now_unix_seconds()), false) .. "Z"
		fields.set_property(own, "DTSTAMP", fields.property(now, nil))
		fields.set_property(own, "LAST-MODIFIED", fields.property(now, nil))
		fields.set_property(own, "SEQUENCE", fields.property((tonumber(fields.text(own, "SEQUENCE")) or -1) + 1, nil))
	end
	local function set_due(whole, own, due)
		--: is(whole, Component)
		--: is(own, Component)
		--: is(due, tasks.DueDateOrTime)
		--: returns(Optional(String))
		local moment
		if due.discriminator == "day" then
			if not days.is_valid_day(due.day) then return "there is no such day" end
			moment = { clock = days.day_number_from_day(due.day) * 86400, is_day = true, zone = nil } --: is(moment, fields.DateOrDateTime)
		else
			local name = due.zone_name
			local zone = name and options.zones_of(name) or not name and zones.utc or nil
			if not zone then return "unknown time zone: " .. (name or "") end
			moment = { clock = zones.clock_from_unix_seconds(zone, math.floor(due.unix_seconds)), is_day = false, zone = zone }
			local all, described = fields.list_components(whole, "VTIMEZONE"), zone.name ~= "UTC" and fields.zone(zone) or nil
			for _, one in ipairs(all) do if fields.text(one, "TZID") == zone.name then described = nil end end
			if described then
				all[#all + 1] = described
				fields.put_inner(whole, "VTIMEZONE", all)
			end
		end
		fields.set_property(own, "DUE", fields.moment(moment))
		fields.set_property(own, "DURATION", nil)
		-- It has to be of the same kind as when it's due, and before it.
		fields.set_property(own, "DTSTART", nil)
		return nil
	end
	local function apply(whole, own, changes)
		--: is(whole, Component)
		--: is(own, Component)
		--: is(changes, tasks.TaskChanges)
		--: returns(Optional(String))
		local title, notes, due, priority, labels = changes.title, changes.notes, changes.due, changes.priority, changes.labels
		if title then fields.put_text(own, "SUMMARY", title) end
		if notes then fields.put_text(own, "DESCRIPTION", notes) end
		if labels then fields.set_or_remove_text_list_property(own, "CATEGORIES", labels) end
		if changes.is_without_priority then fields.set_property(own, "PRIORITY", nil) end
		-- RFC 5545, section 3.8.1.9: 1 to 4, 5, and 6 to 9.
		if priority then fields.set_property(own, "PRIORITY", fields.property(priority == "high" and 1 or priority == "normal" and 5 or 9, nil)) end
		if changes.is_without_due then
			if fields.find_property(own, "RRULE") then return "it repeats, so it needs a time" end
			fields.set_property(own, "DUE", nil)
		end
		if due then return set_due(whole, own, due) end
		return nil
	end
	local function set_done(own, is_done)
		--: is(own, Component)
		--: is(is_done, Boolean)
		--: returns()
		fields.set_property(own, "STATUS", fields.property(is_done and "COMPLETED" or "NEEDS-ACTION", nil))
		fields.set_property(own, "COMPLETED", is_done and fields.property(fields.date_time_text_from_clock(math.floor(tools.now_unix_seconds()), false) .. "Z", nil) or nil)
		fields.set_property(own, "PERCENT-COMPLETE", is_done and fields.property(100, nil) or nil)
	end
	-- On to when it comes back; false if it doesn't any more.
	local function go_on(found, own)
		--: is(found, Read)
		--: is(own, Component)
		--: returns(Boolean)
		local rule_property, due, start = fields.find_property(own, "RRULE"), fields.find_property(own, "DUE"), fields.find_property(own, "DTSTART")
		local base = start or due
		local first = base and found.moments(base)[1]
		if not rule_property or not first then return false end
		local rule = rules.rule_from_parts(fields.rule_parts_from_property(rule_property), function(text)
			local clock, _, is_utc = fields.clock_of(text)
			return clock and is_utc and not first.is_day and zones.clock_from_unix_seconds(first.zone or here, clock) or clock
		end)
		local times = rule and rule.occurrence_count
		if not rule or times and times <= 1 then return false end
		rule.occurrence_count = nil
		local at = repeats.list_occurrence_clocks(rule, first.clock, first.clock + 1, first.clock + FAR)[1]
		if not at then return false end
		for _, name in ipairs({ "DUE", "DTSTART" }) do
			local property = fields.find_property(own, name)
			local moment = property and found.moments(property)[1]
			if moment then fields.set_property(own, name, fields.moment({ clock = moment.clock + at - first.clock, is_day = moment.is_day, zone = moment.zone })) end
		end
		if times then
			local words = fields.rule_parts_from_property(rule_property)
			words.COUNT = ("%d"):format(times - 1)
			fields.set_property(own, "RRULE", fields.property_from_rule_parts(words))
		end
		return true
	end
	local function text_of(whole)
		--: is(whole, Component)
		--: returns(String)
		return fields.serialize_calendar_or_card_component(format, whole, "VCALENDAR")
	end

	local make, add
	local cards_add = cards.add_card
	-- parts: by the uid of what they are part of.
	make = function(found, parts, depth)
		--: is(found, Read)
		--: is(parts, Map(String, List(Read)))
		--: is(depth, Number)
		--: returns(Task)
		local own, whole, replace, remove = found.own, found.whole, found.card.replace, found.card.remove
		local inner = {}
		--: is(inner, List(Task))
		-- Somebody could have written a circle.
		if depth < 20 then for i, one in ipairs(parts[found.uid] or {}) do inner[i] = make(one, parts, depth + 1) end end
		local function edited(edit, told)
			--: is(edit, Function({ Component, Component }, { Optional(String) }))
			--: is(told, results.ResultCallback(Task))
			--: returns(Running)
			if not replace then return results.deliver_later(tools, told, results.failed("it's read-only")) end
			local new_whole = fields.copy(whole)
			local new = fields.list_components(new_whole, "VTODO")[1] or {}
			local why = edit(new_whole, new)
			if why then return results.deliver_later(tools, told, results.failed(why)) end
			stamp(new)
			return replace(text_of(new_whole), function(result)
				if result.discriminator ~= "done" then return told(result) end
				local now = read(result.value)
				if now then told(results.success(make(now, parts, depth))) else told({ discriminator = "unclear", error_message = "it was written, but can't be read back" }) end
			end)
		end
		local said, due = fields.find_property(own, "DUE"), nil
		--: is(due, Optional(tasks.DueDateOrTime))
		local moment = said and found.moments(said)[1]
		if moment then
			local zone = moment.zone
			if moment.is_day then due = { discriminator = "day", day = days.day_from_day_number(moment.clock / 86400) }
			else due = { discriminator = "time", unix_seconds = zones.unix_seconds_from_clock(zone or here, moment.clock), zone_name = zone and zone.name } end
		end
		local priority, done_at = tonumber(fields.text(own, "PRIORITY")) or 0, fields.find_property(own, "COMPLETED")
		local done_moment = done_at and found.moments(done_at)[1]
		return { key = found.card.key, title = fields.text(own, "SUMMARY"), notes = fields.text(own, "DESCRIPTION"), due = due, priority = priority >= 1 and priority <= 4 and "high" or priority == 5 and "normal" or priority >= 6 and priority <= 9 and "low" or nil,
			labels = fields.texts(own, "CATEGORIES"), is_done = fields.text(own, "STATUS"):upper() == "COMPLETED", done_at_unix_seconds = done_moment and fields.unix_seconds(done_moment, here) or nil,
			is_recurring = fields.find_property(own, "RRULE") ~= nil, subtasks = inner,
			finish = replace and function(told) return edited(function(_, new)
				if not go_on(found, new) then set_done(new, true) end
				return nil
			end, told) end or nil,
			reopen = replace and function(told) return edited(function(_, new)
				set_done(new, false)
				return nil
			end, told) end or nil,
			change = replace and function(changes, told) return edited(function(new_whole, new) return apply(new_whole, new, changes) end, told) end or nil,
			add_part = cards_add and function(task, told) return add(task, found.uid, told) end or nil,
			remove = remove and function(told)
				local steps, all = results.create_operation_sequence(), {}
				--: is(all, List(Task))
				for i, one in ipairs(inner) do all[i] = one end
				local function remove_next(result)
					--: is(result, results.Result(results.NoValue))
					if result.discriminator ~= "done" then return told(result) end
					local part = table.remove(all)
					local remove_part = part and part.remove
					steps.set_current_operation(remove_part and remove_part(remove_next) or remove(told))
				end
				--: is(remove_next, results.ResultCallback(results.NoValue))
				remove_next(results.success_without_value)
				return steps.operation
			end or nil }
	end

	add = function(task, part_of, told)
		--: is(task, tasks.NewTask)
		--: is(part_of, String)
		--: is(told, results.ResultCallback(Task))
		--: returns(Running)
		if not cards_add then return results.deliver_later(tools, told, results.failed("it's read-only")) end
		local own, whole, uid, comes_back = {}, {}, hash.hex_from_bytes(tools.random_bytes(16)), task.comes_back_after
		--: is(own, Component); is(whole, Component)
		fields.set_property(whole, "VERSION", fields.property("2.0", nil))
		fields.set_property(whole, "PRODID", fields.property("-//pdog//tasks//EN", nil))
		fields.set_property(own, "UID", fields.property(uid, nil))
		stamp(own)
		fields.set_property(own, "CREATED", fields.find_property(own, "DTSTAMP"))
		fields.set_property(own, "STATUS", fields.property("NEEDS-ACTION", nil))
		local why = apply(whole, own, { title = task.title, notes = task.notes, due = task.due, priority = task.priority, labels = task.labels })
		if why then return results.deliver_later(tools, told, results.failed(why)) end
		if comes_back then
			local due = fields.find_property(own, "DUE")
			if not due then return results.deliver_later(tools, told, results.failed("it repeats, so it needs a time")) end
			if comes_back.every < 1 or comes_back.every % 1 ~= 0 then return results.deliver_later(tools, told, results.failed("it can't repeat after " .. comes_back.every)) end
			fields.set_property(own, "RRULE", fields.property_from_rule_parts(rules.parts_from_rule(repeats.create_rule(comes_back.unit, comes_back.every), function() return "" end)))
			-- What repeats needs it (RFC 5545, section 3.8.2.4).
			fields.set_property(own, "DTSTART", due)
			fields.set_property(own, "DUE", due)
		end
		if part_of ~= "" then fields.set_property(own, "RELATED-TO", fields.property(part_of, nil)) end
		fields.put_inner(whole, "VTODO", { own })
		return cards_add({ uid = uid, text = text_of(whole) }, function(result)
			if result.discriminator ~= "done" then return told(result) end
			local found = read(result.value)
			if found then told(results.success(make(found, {}, 0))) else told({ discriminator = "unclear", error_message = "it was written, but can't be read back" }) end
		end)
	end

	local function look(told)
		--: is(told, results.ResultCallback(List(card.Card)))
		--: returns(Running)
		return cards.list({ component = "VTODO", from_unix_seconds = nil, before_unix_seconds = nil }, told)
	end
	-- What is part of these, and of those, by the uid of what they are part of.
	local function put_parts(parts, all)
		--: is(parts, Map(String, List(Read))); is(all, List(Read))
		--: returns()
		for _, one in ipairs(all) do
			if one.part_of == one.uid then continue end
			local list = parts[one.part_of] or {}
			list[#list + 1] = one
			parts[one.part_of] = list
		end
	end
	local function read_all(listed)
		--: is(listed, List(card.Card))
		--: returns(List(Read), List(results.DataLoss))
		local all, losses = {}, {}
		--: is(all, List(Read)); is(losses, List(results.DataLoss))
		for _, one in ipairs(listed) do
			local found = read(one)
			if found then all[#all + 1] = found else losses[#losses + 1] = { lost_item_description = one.key, reason = "it isn't a task" } end
		end
		return all, losses
	end
	local function find_one(key, told)
		--: is(key, String); is(told, results.ResultCallback(Optional(Task)))
		--: returns(Running)
		local steps, parts, list_parts = results.create_operation_sequence(), {}, cards.list_parts
		--: is(parts, Map(String, List(Read)))
		steps.set_current_operation(cards.find_one(key, function(got)
			if got.discriminator ~= "done" then return told(got) end
			local there = got.value
			if not there then return told(results.success(nil)) end
			local found = read(there)
			if not found then return told(results.failed("it isn't a task")) end
			local outer = found
			if not list_parts then
				return steps.set_current_operation(look(function(listed)
					if listed.discriminator ~= "done" then return told(listed) end
					put_parts(parts, (read_all(listed.value)))
					told(results.success(make(outer, parts, 0)))
				end))
			end
			local ask, left, seen = list_parts, { outer.uid }, { [outer.uid] = true }
			--: is(left, List(String)); is(seen, Set(String))
			local function go_on()
				--: returns()
				local uid = table.remove(left)
				if not uid then return told(results.success(make(outer, parts, 0))) end
				steps.set_current_operation(ask(uid, function(listed)
					if listed.discriminator ~= "done" then return told(listed) end
					local own = {}
					--: is(own, List(Read))
					for _, one in ipairs((read_all(listed.value))) do
						if one.part_of == uid and not seen[one.uid] then
							own[#own + 1], left[#left + 1], seen[one.uid] = one, one.uid, true
						end
					end
					put_parts(parts, own)
					go_on()
				end))
			end
			go_on()
		end))
		return steps.operation
	end
	local list = { name = options.name, find_one = find_one, list_tasks = function(told)
		return look(function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			local there, parts, outer = {}, {}, {}
			--: is(there, Set(String)); is(parts, Map(String, List(Read))); is(outer, List(Task))
			local all, losses = read_all(listed.value)
			for _, one in ipairs(all) do there[one.uid] = true end
			put_parts(parts, all)
			for _, one in ipairs(all) do if not there[one.part_of] or one.part_of == one.uid then outer[#outer + 1] = make(one, parts, 0) end end
			told(results.success_with_data_losses(outer, losses))
		end)
	end, add_task = cards_add and function(task, told) return add(task, "", told) end or nil, subscribe_to_changes = function(follower)
		return card.subscribe_by_polling(tools, options.poll_ms, cards, { on_started = follower.on_started, on_interrupted = follower.on_interrupted, on_event = function(changed)
			local found = read(changed.card)
			local task = found and make(found, {}, 0)
			if not task then return end
			if changed.discriminator == "added" then follower.on_event({ discriminator = "added", task = task }) elseif changed.discriminator == "changed" then follower.on_event({ discriminator = "changed", task = task }) else follower.on_event({ discriminator = "removed", task = task }) end
		end })
	end, remove_with_all_tasks = cards.remove_all } --: is(list, tasks.TaskList)
	-- What it's a part of or what its parts are makes no difference to whether it's found.
	tasks.sources[list] = card.source({ event_loop = tools, poll_ms = options.poll_ms, card_store = cards, item_from_card = function(own)
		local found = read(own)
		return found and make(found, {}, 0)
	end, find_one = find_one, properties_of = function(task) return tasks.properties_of(task, function(clock) return zones.unix_seconds_from_clock(options.local_time_zone, clock) end) end })
	return list
end

return M
