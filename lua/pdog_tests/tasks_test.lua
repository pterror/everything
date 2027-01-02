-- Tasks: the same tests for each place where cards can be kept (lua/pdog_tests/exchanged.lua), and for a todo.txt.
local exchanged = require("pdog_tests.exchanged")
local kept = require("tasks.vtodo_task_list")
local neighbors = require("pdog_tests.neighbors")
local property = require("search.property")
local tasks = require("tasks.task")
local todo_txt = require("tasks.todo_txt")
local support = ...
local check_that_search_reports_unreadable_entry = require("pdog_tests.unreadable_entry_search_check")(support)
local eq = support.eq

local IMPLS, CHECKS = {}, {}
local format
for name, make in pairs(exchanged.places) do
	IMPLS[name] = function(world)
		local place = make(world, support, "calendar")
		format = format or exchanged.format(support, "calendar")
		local zones_of = exchanged.zones_of(support)
		place.tasks = kept.task_list({ dependencies = world.tools, cards = place.cards, format = format, zones_of = zones_of, local_time_zone = zones_of("Europe/Berlin"), name = "Mine", poll_ms = 50 })
		return place
	end
end
function IMPLS.in_a_todo_txt(world)
	local own = world.directory()
	return { is_plain = true, own = own, tasks = todo_txt({ tools = world.tools, folder = world.folder(own.path), name = "todo.txt" }) }
end

local function list(world, own)
	local all = world.value(own.tasks.list_tasks)
	eq(#all.data_losses, 0)
	return all.value
end
local function add(world, own, task) return world.value(function(told) return own.tasks.add_task(task, told) end) end
local DAY = { discriminator = "day", day = { year = 2026, month = 3, day = 5 } }

function CHECKS.one_task(world, own)
	eq(#list(world, own), 0)
	local new = tasks.new("Buy milk & ä")
	new.due, new.priority, new.labels = DAY, "high", { "home", "shop" }
	add(world, own, tasks.new("Another"))
	add(world, own, new)
	local all, task = list(world, own), nil
	eq(#all, 2)
	for _, one in ipairs(all) do if one.title == new.title then task = one end end
	eq(task.due.discriminator, "day")
	eq(task.due.day.day, 5)
	eq(task.priority, "high")
	eq(table.concat(task.labels, "|"), "home|shop")
	eq(task.is_done, false)
	eq(task.is_recurring, false)
	local changed = world.value(function(told) return task.change({ title = "Buy oat milk", priority = "low", is_without_due = true, labels = { "shop" } }, told) end)
	eq(changed.title, "Buy oat milk")
	eq(changed.priority, "low")
	eq(changed.due, nil)
	eq(table.concat(changed.labels), "shop")
	eq(world.ask(function(told) return task.change({ title = "Lost" }, told) end).discriminator, "failed")
	local done = world.value(changed.finish)
	eq(done.is_done, true)
	assert(math.abs(done.done_at_unix_seconds - world.tools.now_unix_seconds()) < 86400 + 60, done.done_at_unix_seconds)
	local again = world.value(done.reopen)
	eq(again.is_done, false)
	eq(again.done_at_unix_seconds, nil)
	eq(again.priority, "low")
	world.value(again.remove)
	eq(world.ask(again.remove).discriminator, "failed")
	all = list(world, own)
	eq(#all, 1)
	eq(all[1].title, "Another")
end

-- What a place has no room for, it says, and keeps nothing.
function CHECKS.all_that_a_task_can_have(world, own)
	local notes, at, back = tasks.new("With notes"), tasks.new("At a time"), tasks.new("Water the plants")
	notes.notes = "one\ntwo"
	at.due = { discriminator = "time", unix_seconds = 1772442000, zone_name = "Europe/Berlin" }
	back.due, back.comes_back_after = DAY, { every = 3, unit = "day" }
	if own.is_plain then
		for _, one in ipairs({ notes, at, back, tasks.new("two\nlines"), tasks.new("mail @bob"), tasks.new("") }) do eq(world.ask(function(told) return own.tasks.add_task(one, told) end).discriminator, "failed") end
		eq(#list(world, own), 0)
		eq(add(world, own, tasks.new("Plain")).add_part, nil)
		return
	end
	eq(add(world, own, notes).notes, "one\ntwo")
	local time = add(world, own, at)
	eq(time.due.unix_seconds, 1772442000)
	eq(time.due.zone_name, "Europe/Berlin")
	local plants = add(world, own, back)
	eq(plants.is_recurring, true)
	local later = world.value(plants.finish)
	eq(later.is_done, false)
	eq(later.due.day.day, 8)
	eq(world.ask(function(told) return later.change({ is_without_due = true }, told) end).discriminator, "failed")
	back.due = nil
	eq(world.ask(function(told) return own.tasks.add_task(back, told) end).discriminator, "failed")
	-- Parts of parts, which go with it.
	local part = world.value(function(told) return time.add_part(tasks.new("First"), told) end)
	world.value(function(told) return part.add_part(tasks.new("Inside"), told) end)
	local all, whole = list(world, own), nil
	eq(#all, 3)
	for _, one in ipairs(all) do if one.title == "At a time" then whole = one end end
	eq(whole.subtasks[1].title, "First")
	eq(whole.subtasks[1].subtasks[1].title, "Inside")
	world.value(whole.remove)
	eq(#list(world, own), 2)
end

function CHECKS.following(world, own)
	if not own.tasks.subscribe_to_changes then return end
	local heard, is_started = {}, false
	local running = own.tasks.subscribe_to_changes({ on_started = function() is_started = true end, on_interrupted = function() end, on_event = function(happening) heard[#heard + 1] = happening.discriminator .. " " .. happening.task.title end })
	world.run(function() return is_started end)
	local task = add(world, own, tasks.new("A"))
	world.run(function() return heard[1] end)
	world.value(task.remove)
	world.run(function() return heard[2] end)
	eq(table.concat(heard, ", "), "added A, removed A")
	running.cancel()
end

function CHECKS.removing_all(world, own)
	add(world, own, tasks.new("A"))
	local remove = own.tasks.remove_with_all_tasks
	if not remove then return end
	world.value(remove)
end

local tests = neighbors.each(support, IMPLS, CHECKS)

-- Whoever looks for something has to know what couldn't be looked at.
function tests.what_cannot_be_read_is_told()
	local world = neighbors.new(support)
	local own = IMPLS.in_a_folder(world)
	add(world, own, tasks.new("Whole"))
	own.put("broken", "nonsense\r\n")
	local findable = tasks.findable(own.tasks, function(clock) return clock end)
	check_that_search_reports_unreadable_entry(world, findable, "broken")
	-- In one file it can't be known what is missing, and to write it anew would take that away for good.
	own = IMPLS.in_a_file(world)
	add(world, own, tasks.new("Whole"))
	own.own.write(own.file_name, own.own.read(own.file_name) .. "BEGIN:VCALENDAR\r\n")
	eq(world.ask(own.tasks.list_tasks).discriminator, "failed")
	eq(world.ask(function(told) return own.tasks.add_task(tasks.new("B"), told) end).discriminator, "failed")
	world.close()
end

-- The examples of its description, and that nobody else's lines change.
function tests.a_todo_txt_of_others()
	local world = neighbors.new(support)
	local own = IMPLS.in_a_todo_txt(world)
	local text = "(A) Thank Mom for the meatballs @phone\r\n(B) 2011-03-01 Schedule pickup +GarageSale @phone due:2011-03-09\r\n\r\nx 2011-03-03 2011-03-01 Review pull request +todo @github\r\nxylophone lesson\r\n(b) not a priority\r\nemail SoAndSo at soandso@example.com key:value"
	own.own.write("todo.txt", text)
	local all = list(world, own)
	eq(#all, 6)
	eq(all[1].priority, "high")
	eq(all[2].title, "Schedule pickup")
	eq(table.concat(all[2].labels, " "), "GarageSale phone")
	eq(all[2].due.day.day, 9)
	eq(all[3].is_done, true)
	eq(all[3].done_at_unix_seconds, 1299110400)
	eq(all[4].is_done, false)
	eq(all[5].title, "(b) not a priority")
	eq(all[5].priority, nil)
	eq(#all[6].labels, 0)
	world.value(function(told) return all[2].change({ title = "Schedule 100% pickup" }, told) end)
	eq(own.own.read("todo.txt"), (text:gsub("Schedule pickup", "Schedule 100%% pickup")))
	world.value(all[4].remove)
	world.value(all[6].remove)
	eq(#list(world, own), 4)
	assert(own.own.read("todo.txt"):find("^%(A%) Thank Mom for the meatballs @phone\r\n"))
	world.close()
end

return tests
