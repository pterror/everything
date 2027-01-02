-- People: the same tests for each place where cards can be kept (lua/pdog_tests/exchanged.lua), and what else has people in it.
local exchanged = require("pdog_tests.exchanged")
local kept = require("people.vcard_address_book")
local neighbors = require("pdog_tests.neighbors")
local people = require("people.people")
local property = require("search.property")
local support = ...
local check_that_search_reports_unreadable_entry = require("pdog_tests.unreadable_entry_search_check")(support)
local eq = support.eq

local IMPLS, CHECKS = {}, {}
local format
for name, make in pairs(exchanged.places) do
	IMPLS[name] = function(world)
		local place = make(world, support, "contacts", "")
		format = format or exchanged.format(support, "contacts")
		place.book = kept.address_book({ dependencies = world.tools, card_store = place.cards, format = format, name = "Mine", poll_ms = 50 })
		return place
	end
end
local function list(world, own, words)
	local part = world.value(function(told) if words then return people.findable(own.book).find_items(property.conditions_from_search_text(words), told) end return own.book.list_people(told) end)
	eq(part.list_more, nil)
	return part.items
end
local function add(world, own, person) return world.value(function(told) return own.book.add_person(person, told) end) end

function CHECKS.one_person(world, own)
	eq(#list(world, own), 0)
	local new = people.new("Bob von Ä")
	new.nicknames, new.organization, new.position, new.notes, new.labels, new.links = { "Bobby", "b, c" }, "ABC; Inc.", "Cook", "one\ntwo", { "friends" }, { "https://example.org/bob" }
	new.mail_addresses = { { address = "bob@example.org", label = "work" }, { address = "b@example.com", label = "Büro 2" } }
	new.phone_numbers = { { number = "+49 30 1234-567", label = "home" }, { number = "110", label = "" } }
	new.postal_addresses = { { street = "Weg 1; hinten", city = "Berlin", region = "", postal_code = "10115", country = "Germany", label = "home" } }
	new.birthday, new.picture = { year = 1990, month = 5, day = 4 }, { content_type = "image/png", content = "\137PNG\0\1" }
	add(world, own, people.new("ann"))
	add(world, own, new)
	local all = list(world, own)
	eq(#all, 2)
	eq(all[1].name, "ann")
	eq(all[1].read_picture, nil)
	local bob = all[2]
	eq(bob.name, new.name)
	eq(table.concat(bob.nicknames, "|"), "Bobby|b, c")
	eq(bob.organization, new.organization)
	eq(bob.position, "Cook")
	eq(bob.notes, "one\ntwo")
	eq(bob.labels[1], "friends")
	eq(bob.links[1], "https://example.org/bob")
	eq(bob.mail_addresses[1].address .. " " .. bob.mail_addresses[1].label, "bob@example.org work")
	eq(bob.mail_addresses[2].label, "Büro 2")
	eq(bob.phone_numbers[2].label, "")
	eq(bob.postal_addresses[1].street, "Weg 1; hinten")
	eq(bob.postal_addresses[1].postal_code, "10115")
	eq(bob.birthday.year, 1990)
	local picture = world.value(bob.read_picture)
	eq(picture.content_type, "image/png")
	eq(picture.content, new.picture.content)
	for words, count in pairs({ ["bob ä"] = 1, ["4930"] = 1, ["berlin"] = 1, ["example.org"] = 1, ["n"] = 2, ["bob ann"] = 0 }) do eq(#list(world, own, words), count, words) end

	local changed = world.value(function(told) return bob.change({ mail_addresses = { bob.mail_addresses[2], { address = "new@example.org", label = "" } }, birthday = { month = 2, day = 29 }, is_without_picture = true, nicknames = {} }, told) end)
	eq(changed.mail_addresses[1].label, "Büro 2")
	eq(changed.mail_addresses[2].address, "new@example.org")
	eq(changed.birthday.year, nil)
	eq(changed.birthday.month, 2)
	eq(#changed.nicknames, 0)
	eq(changed.read_picture, nil)
	eq(changed.organization, "ABC; Inc.")
	eq(world.ask(function(told) return bob.change({ name = "Lost" }, told) end).discriminator, "failed")
	eq(world.ask(function(told) return changed.change({ name = " " }, told) end).discriminator, "failed")
	eq(world.ask(function(told) return changed.change({ birthday = { year = 2001, month = 2, day = 29 } }, told) end).discriminator, "failed")
	world.value(changed.remove)
	eq(#list(world, own), 1)
	eq(world.ask(changed.remove).discriminator, "failed")
end

local OTHERS = "BEGIN:VCARD\r\nVERSION:4.0\r\nUID:urn:uuid:4fbe8971-0bc3-424c-9c26-36c3e1eff6b1\r\nFN;PID=1.1:J. Doe\r\nN:Doe;J.;;;\r\nBDAY:--0203\r\nEMAIL;PID=1.1;TYPE=work:jdoe@example.com\r\nitem1.TEL;VALUE=uri;TYPE=\"voice,home\";PREF=1:tel:+33-01-23-45-67\r\nitem1.X-ABLabel:_$!<Mobile>!$_\r\nPHOTO:data:image/gif;base64,R0lG\r\nCLIENTPIDMAP:1;urn:uuid:53e374d9-337e-4727-8803-a1e9c14e0556\r\nX-SOMETHING;X-A=b:kept\r\nEND:VCARD\r\n"
function CHECKS.what_others_write(world, own)
	own.put("4fbe8971", OTHERS)
	local doe = list(world, own)[1]
	eq(doe.name, "J. Doe")
	eq(doe.birthday.month, 2)
	eq(doe.birthday.year, nil)
	eq(doe.phone_numbers[1].number, "+33-01-23-45-67")
	eq(doe.phone_numbers[1].label, "mobile")
	eq(world.value(doe.read_picture).content, "GIF")
	local numbers = doe.phone_numbers
	numbers[2] = { number = "1", label = "work" }
	doe = world.value(function(told) return doe.change({ notes = "new", phone_numbers = numbers }, told) end)
	eq(#doe.phone_numbers, 2)
	local text = world.value(function(told) return own.cards.list({ component = "VCARD" }, told) end)[1].text
	for _, one in ipairs({ "X-SOMETHING;X-A=b:kept", "VERSION:4.0", "PREF=1", "CLIENTPIDMAP", "Mobile" }) do assert(text:find(one, 1, true), one .. " isn't in " .. text) end
end

function CHECKS.following(world, own)
	local heard, is_started = {}, false
	local running = own.book.subscribe_to_changes({ on_started = function() is_started = true end, on_interrupted = function() end, on_event = function(happening) heard[#heard + 1] = happening.discriminator .. " " .. happening.person.name end })
	world.run(function() return is_started end)
	local person = add(world, own, people.new("A"))
	world.run(function() return heard[1] end)
	world.value(function(told) return person.change({ name = "B" }, told) end)
	world.run(function() return heard[2] end)
	eq(table.concat(heard, ", "), "added A, changed B")
	running.cancel()
end

local tests = neighbors.each(support, IMPLS, CHECKS)

-- Whoever looks for something has to know what couldn't be looked at.
function tests.what_cannot_be_read_is_told()
	local world = neighbors.new(support)
	local own = IMPLS.in_a_folder(world)
	add(world, own, people.new("Whole"))
	own.put("broken", "nonsense\r\n")
	local findable = people.findable(own.book)
	check_that_search_reports_unreadable_entry(world, findable, "broken")
	-- In one file it can't be known what is missing, and to write it anew would take that away for good.
	own = IMPLS.in_a_file(world)
	add(world, own, people.new("Whole"))
	own.own.write(own.file_name, own.own.read(own.file_name) .. "BEGIN:VCARD\r\n")
	eq(world.ask(own.book.list_people).discriminator, "failed")
	eq(world.ask(function(told) return own.book.add_person(people.new("B"), told) end).discriminator, "failed")
	world.close()
end

function tests.birthdays_are_a_calendar()
	local world = neighbors.new(support)
	local own = IMPLS.in_a_file(world)
	local ann, bob = people.new("Ann"), people.new("Bob")
	ann.birthday, bob.birthday = { year = 1990, month = 1, day = 1 }, { month = 2, day = 29 }
	add(world, own, ann)
	add(world, own, bob)
	add(world, own, people.new("Cid"))
	local calendar = require("calendars.birthdays")(own.book, exchanged.zones_of(support)("Europe/Berlin"))
	-- 2026-12-31 23:00 UTC is January 1 in Berlin.
	local function shown(from, before)
		local all = {}
		for i, one in ipairs(world.value(function(told) return calendar.list_events({ from_unix_seconds = from, before_unix_seconds = before }, told) end).value) do all[i] = one.title .. " " .. one.when.first_day.year .. " " .. one.notes end
		return table.concat(all, ", ")
	end
	eq(shown(1798758000 - 10, 1798758000), "")
	eq(shown(1798758000 - 10, 1798758000 + 1), "Ann 2027 37")
	eq(shown(1798758000, 1798758000 + 730 * 86400), "Ann 2027 37, Ann 2028 38, Bob 2028 ")
	world.close()
end

function tests.whom_one_has_had_mails_with()
	local world = neighbors.new(support)
	local function mail(sender, ...) return { sender = sender, recipients = { ... }, copy_recipients = {} } end
	local ann, bob, me = { name = "Ann", address = "Ann@example.org" }, { name = "", address = "bob@example.org" }, { name = "Me", address = "me@example.org" }
	local function later(value) return function(told)
		world.tools.schedule(function() told({ discriminator = "done", value = value }) end, world.tools.now_ms())
		return { cancel = function() end }
	end end
	local mailbox = { list_mails = later({ data_losses = {}, items = { mail(ann, me), mail(bob, me) }, list_more = later({ data_losses = {}, items = { mail(me, { name = "Bob B.", address = "BOB@example.org" }), mail(nil, { name = "x", address = "undisclosed" }) } }) }) }
	local book = require("people.mail_contacts")({ mailboxes = { mailbox }, name = "Mails", my_addresses = { "ME@example.org" }, most_mails = 100 })
	local all = list(world, { book = book })
	eq(#all, 2)
	eq(all[1].name .. " " .. all[1].mail_addresses[1].address, "Ann ann@example.org")
	eq(all[2].name, "Bob B.")
	eq(#list(world, { book = book }, "bob"), 1)
	eq(book.add_person, nil)
	world.close()
end

return tests
