-- All that somebody has on a server that speaks CalDAV and CardDAV: calendars, lists of tasks and address books.
--
--   accounts.calendars(options) -> a calendar.CalendarAccount. accounts.tasks(options) -> a task.TaskAccount
--     options: { tools, connection, path, format, zones_of, here, poll_ms, my_addresses }: calendars.icalendar_calendar's. path: where to ask, such as "/"
--   accounts.address_books({ tools, connection, path, format, poll_ms }) -> a people.AddressBookAccount
-- A collection that has events and tasks is a calendar and a list of tasks, too.
local calendars = require("calendars.calendar")
local content_lines = require("net.content_lines")
local fields = require("icalendar_vcard.fields")
local dav_cards = require("icalendar_vcard.dav")
local hash = require("web.hash")
local kept_books = require("people.vcard_address_book")
local kept_calendars = require("calendars.icalendar_calendar")
local kept_tasks = require("tasks.vtodo_task_list")
local people = require("people.people")
local results = require("results")
local services = require("net.service")
local tasks = require("tasks.task")
local zones = require("times.time_zones")

local M = {}

--: local Running = results.Operation
--: extends(kept_calendars.CalendarDependencies, kept_tasks.TaskListDependencies)
--: Options = { tools = kept_calendars.CalendarDependencies, connection = services.Connection, path = String, format = content_lines.ContentLineFormat, zones_of = fields.ZonesOf, here = zones.TimeZone, poll_ms = Number, my_addresses = List(String) }
--: BookOptions = { tools = kept_books.AddressBookDependencies, connection = services.Connection, path = String, format = content_lines.ContentLineFormat, poll_ms = Number }

local function list(place, component, told)
	--: is(place, dav_cards.Place)
	--: is(component, String)
	--: is(told, results.ResultCallback(List(dav_cards.Collection)))
	--: returns(Running)
	local steps = results.create_operation_sequence()
	steps.set_current_operation(dav_cards.find_home_set_path(place, function(home)
		if home.discriminator ~= "done" then return told(home) end
		steps.set_current_operation(dav_cards.collections({ connection = place.connection, path = home.value, kind = place.kind }, function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			local some = {}
			--: is(some, List(dav_cards.Collection))
			for _, one in ipairs(listed.value) do
				local components = one.components
				-- A server that says nothing takes all (RFC 4791, section 5.2.3).
				if not components or not next(components) or components[component] then some[#some + 1] = one end
			end
			told(results.success(some))
		end))
	end))
	return steps.operation
end
local function add(place, random, component, name, told)
	--: is(place, dav_cards.Place)
	--: is(random, Function({ Number }, { String }))
	--: is(component, String)
	--: is(name, String)
	--: is(told, results.ResultCallback(String))
	--: returns(Running)
	local steps = results.create_operation_sequence()
	steps.set_current_operation(dav_cards.find_home_set_path(place, function(home)
		if home.discriminator ~= "done" then return told(home) end
		steps.set_current_operation(dav_cards.add_collection({ connection = place.connection, path = home.value, kind = place.kind, component = component, name = name, folder_name = hash.hex_from_bytes(random(8)) }, told))
	end))
	return steps.operation
end

-- make(path, name): the object for one collection. Tells one for each collection that takes this component.
local function list_dav_collections_as_objects(place, component, make, told)
	--: is(place, dav_cards.Place); is(component, String); is(make, Function({ String, String }, { T })); is(told, results.ResultCallback(List(T)))
	--: returns(Running)
	return list(place, component, function(listed)
		if listed.discriminator ~= "done" then return told(listed) end
		local all = {}
		--: is(all, List(T))
		for i, collection in ipairs(listed.value) do all[i] = make(collection.path, collection.name) end
		told(results.success(all))
	end)
end
local function add_dav_collection_as_object(place, random_bytes, component, name, make, told)
	--: is(place, dav_cards.Place); is(random_bytes, Function({ Number }, { String })); is(component, String); is(name, String); is(make, Function({ String, String }, { T })); is(told, results.ResultCallback(T))
	--: returns(Running)
	return add(place, random_bytes, component, name, function(added)
		if added.discriminator == "done" then told(results.success(make(added.value, name))) else told(added) end
	end)
end

function M.calendars(options)
	--: is(options, Options)
	--: returns(calendars.CalendarAccount)
	local place = { connection = options.connection, path = options.path, kind = "calendar" } --: is(place, dav_cards.Place)
	local function make(path, name)
		--: is(path, String)
		--: is(name, String)
		--: returns(calendars.Calendar)
		return kept_calendars.calendar({ dependencies = options.tools, card_store = dav_cards.create_card_store({ tools = options.tools, connection = options.connection, path = path, kind = "calendar" }), format = options.format, zones_of = options.zones_of,
			local_time_zone = options.here, name = name, poll_ms = options.poll_ms, my_addresses = options.my_addresses })
	end
	return { list_calendars = function(told)
		return list_dav_collections_as_objects(place, "VEVENT", make, told)
	end, add_calendar = function(name, told)
		return add_dav_collection_as_object(place, options.tools.random_bytes, "VEVENT", name, make, told)
	end }
end

function M.tasks(options)
	--: is(options, Options)
	--: returns(tasks.TaskAccount)
	local place = { connection = options.connection, path = options.path, kind = "calendar" } --: is(place, dav_cards.Place)
	local function make(path, name)
		--: is(path, String)
		--: is(name, String)
		--: returns(tasks.TaskList)
		return kept_tasks.task_list({ dependencies = options.tools, cards = dav_cards.create_card_store({ tools = options.tools, connection = options.connection, path = path, kind = "calendar" }), format = options.format, zones_of = options.zones_of,
			local_time_zone = options.here, name = name, poll_ms = options.poll_ms })
	end
	return { list_task_lists = function(told)
		return list_dav_collections_as_objects(place, "VTODO", make, told)
	end, add_task_list = function(name, told)
		return add_dav_collection_as_object(place, options.tools.random_bytes, "VTODO", name, make, told)
	end }
end

function M.address_books(options)
	--: is(options, BookOptions)
	--: returns(people.AddressBookAccount)
	local place = { connection = options.connection, path = options.path, kind = "contacts" } --: is(place, dav_cards.Place)
	local function make(path, name)
		--: is(path, String)
		--: is(name, String)
		--: returns(people.AddressBook)
		return kept_books.address_book({ dependencies = options.tools, card_store = dav_cards.create_card_store({ tools = options.tools, connection = options.connection, path = path, kind = "contacts" }), format = options.format, name = name, poll_ms = options.poll_ms })
	end
	return { list_address_books = function(told)
		return list_dav_collections_as_objects(place, "", make, told)
	end, add_address_book = function(name, told)
		return add_dav_collection_as_object(place, options.tools.random_bytes, "", name, make, told)
	end }
end

return M
