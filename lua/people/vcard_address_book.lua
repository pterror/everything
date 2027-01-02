-- People made of cards (lua/icalendar_vcard/card.lua), each one vCard: 4.0 (RFC 6350), 3.0 (RFC 2426) or 2.1, as others wrote it.
--
--   kept.address_book({ tools, cards, format, name, poll_ms }) -> a people.AddressBook. format: net.content_lines', of data/net/vcard.abnf
--
-- New ones are 3.0, which each server has to take (RFC 6352, section 3), with a birthday without a year as Apple's programs write it, since only 4.0 has a way.
-- Pictures that are only an address somewhere else aren't fetched, and count as none.
local card = require("icalendar_vcard.card")
local content_lines = require("net.content_lines")
local days = require("times.days")
local fields = require("icalendar_vcard.fields")
local hash = require("web.hash")
local json = require("web.json")
local people = require("people.people")
local results = require("results")
local schema = require("net.json_schema")

local M = {}

--: AddressBookDependencies = { now_ms = Function({}, { Number }), schedule = Function({ Function({}, {}), Optional(Number) }, {}), random_bytes = Function({ Number }, { String }) }
--: extends(AddressBookDependencies, results.EventLoop)
--: Options = { dependencies = AddressBookDependencies, card_store = card.Cards, format = content_lines.ContentLineFormat, name = String, poll_ms = Number }
--: local Component = schema.Fields
--: local Person = people.Person
--: local Property = fields.Property
--: local Running = results.Operation

local NO_YEAR = 1604
-- Which don't say what it's for.
local WITHOUT_MEANING = { pref = true, internet = true, voice = true, ["x-internet"] = true }
--: is(WITHOUT_MEANING, Set(String))

-- Of "a;b;c", where each part can be a list.
local function parts_of(property)
	--: is(property, Optional(Property))
	--: returns(List(String))
	local all = {}
	--: is(all, List(String))
	if property then for i, one in ipairs(schema.items_from_json(property.value) or { property.value }) do all[i] = fields.plain(one) end end
	return all
end
local function structured(parts)
	--: is(parts, List(String))
	--: returns(json.Json)
	local items = {}
	--: is(items, List(json.Json))
	for i, one in ipairs(parts) do items[i] = fields.list({ one }) end
	return { discriminator = "list", items = items }
end

function M.address_book(options)
	--: is(options, Options)
	--: returns(people.AddressBook)
	local tools, cards, format = options.dependencies, options.card_store, options.format

	local function label_of(own, property)
		--: is(own, Component)
		--: is(property, Property)
		--: returns(String)
		local group = fields.parameter(property, "group")
		if group ~= "" then
			for _, one in ipairs(fields.list_properties(own, "X-ABLABEL")) do
				-- Apple's own are "_$!<Home>!$_".
				if fields.parameter(one, "group") == group then
					local label = fields.plain(one.value)
					local inner = label:match("^_%$!<(.*)>!%$_$")
					return inner and inner:lower() or label
				end
			end
		end
		local all = {}
		--: is(all, List(String))
		for one in fields.parameter(property, "TYPE"):lower():gmatch("[^,]+") do if not WITHOUT_MEANING[one] then all[#all + 1] = one end end
		return table.concat(all, " ")
	end
	local function birthday_of(own)
		--: is(own, Component)
		--: returns(Optional(people.Birthday))
		local property = fields.find_property(own, "BDAY")
		if not property then return nil end
		local text = fields.plain(property.value):gsub("T.*$", "")
		local month, day = text:match("^%-%-(%d%d)%-?(%d%d)$")
		if month and day then return { year = nil, month = tonumber(month) or 0, day = tonumber(day) or 0 } end
		local y, m, d = text:match("^(%d%d%d%d)%-?(%d%d)%-?(%d%d)$")
		local year, own_month, own_day = tonumber(y or ""), tonumber(m or ""), tonumber(d or "")
		if not year or not own_month or not own_day then return nil end
		local left_out = tonumber(fields.parameter(property, "X-APPLE-OMIT-YEAR"))
		return { year = year ~= left_out and year or nil, month = own_month, day = own_day }
	end
	local function picture_of(own)
		--: is(own, Component)
		--: returns(Optional(people.Picture))
		for _, property in ipairs(fields.list_properties(own, "PHOTO")) do
			local text = fields.plain(property.value)
			local kind, content = text:match("^data:([%w/+.-]+);base64,(.*)$")
			if not kind and fields.parameter(property, "ENCODING"):lower():find("^b") then
				kind, content = fields.parameter(property, "TYPE"):lower(), text
				if not kind:find("/", 1, true) then kind = kind == "" and "application/octet-stream" or "image/" .. kind end
			end
			local bytes = content and hash.bytes_from_base64((content:gsub("%s", "")))
			if kind and bytes then return { content_type = kind, content = bytes } end
		end
		return nil
	end

	-- A list whose entries stay as they are, with all that isn't known here, if they are the same; which ones: by what is said of them.
	local function put_list(own, name, texts, labels, make)
		--: is(own, Component)
		--: is(name, String)
		--: is(texts, List(String))
		--: is(labels, List(String))
		--: is(make, Function({ Number, Map(String, String) }, { Property }))
		--: returns()
		local before, all, gone = {}, {}, {}
		--: is(before, Map(String, Property)); is(all, List(Property)); is(gone, Set(String))
		for _, one in ipairs(fields.list_properties(own, name)) do
			before[table.concat(parts_of(one), "\0"):gsub("^tel:", "") .. "\0" .. label_of(own, one)] = one

			gone[fields.parameter(one, "group")] = true
		end
		for i, text in ipairs(texts) do
			local label = labels[i] or ""
			local known = before[text .. "\0" .. label]
			if known then
				all[i] = known
				gone[fields.parameter(known, "group")] = nil
			else
				-- What a type can't be is a label of its own, as Apple's programs do it.
				local parameters = {}
				--: is(parameters, Map(String, String))
				if label:find("^[%w-]+$") then parameters.TYPE = label:upper()
				elseif label ~= "" then
					local group = "item" .. hash.hex_from_bytes(tools.random_bytes(3))
					parameters.group = group
					local labeled = fields.list_properties(own, "X-ABLABEL")
					labeled[#labeled + 1] = fields.property(label, { group = group })
					fields.put_all(own, "X-ABLABEL", labeled)
				end
				all[i] = make(i, parameters)
			end
		end
		fields.put_all(own, name, all)
		local kept = {}
		--: is(kept, List(Property))
		for _, one in ipairs(fields.list_properties(own, "X-ABLABEL")) do if not gone[fields.parameter(one, "group")] then kept[#kept + 1] = one end end
		fields.put_all(own, "X-ABLABEL", kept)
	end

	local function apply(own, changes)
		--: is(own, Component)
		--: is(changes, people.PersonChanges)
		--: returns(Optional(String))
		local is_new = fields.text(own, "VERSION"):find("^4") ~= nil
		local name, nicknames, organization, position, notes, labels, links = changes.name, changes.nicknames, changes.organization, changes.position, changes.notes, changes.labels, changes.links
		local mail_addresses, phone_numbers, postal_addresses, birthday, picture = changes.mail_addresses, changes.phone_numbers, changes.postal_addresses, changes.birthday, changes.picture
		if name then
			if not name:find("%S") then return "somebody without a name" end
			fields.put_text(own, "FN", name)
			-- Which part is which nobody said; the last word being the family's is only a guess that most programs make.
			local first, last = name:match("^(.-)%s+(%S+)$")
			fields.set_property(own, "N", fields.property(structured({ first and last or "", first or name, "", "", "" }), nil))
		end
		if nicknames then
			-- A line for each, as Radicale only keeps the first of a line.
			local all = {}
			--: is(all, List(Property))
			for i, one in ipairs(nicknames) do all[i] = fields.property(fields.list({ one }), nil) end
			fields.put_all(own, "NICKNAME", all)
		end
		if organization then
			local parts = parts_of(fields.find_property(own, "ORG"))
			parts[1] = organization
			local list = {}
			--: is(list, List(json.Json))
			for i, one in ipairs(parts) do list[i] = one end
			fields.set_property(own, "ORG", organization ~= "" and fields.property({ discriminator = "list", items = list }, nil) or nil)
		end
		if position then fields.put_text(own, "TITLE", position) end
		if notes then fields.put_text(own, "NOTE", notes) end
		if labels then fields.set_or_remove_text_list_property(own, "CATEGORIES", labels) end
		if links then
			local all = {}
			--: is(all, List(Property))
			for i, one in ipairs(links) do all[i] = fields.property(one, nil) end
			fields.put_all(own, "URL", all)
		end
		if mail_addresses then
			local texts, for_what = {}, {}
			--: is(texts, List(String)); is(for_what, List(String))
			for i, one in ipairs(mail_addresses) do texts[i], for_what[i] = one.address, one.label end
			put_list(own, "EMAIL", texts, for_what, function(i, parameters) return fields.property(texts[i] or "", parameters) end)
		end
		if phone_numbers then
			local texts, for_what = {}, {}
			--: is(texts, List(String)); is(for_what, List(String))
			for i, one in ipairs(phone_numbers) do texts[i], for_what[i] = one.number, one.label end
			put_list(own, "TEL", texts, for_what, function(i, parameters) return fields.property(texts[i] or "", parameters) end)
		end
		if postal_addresses then
			local texts, for_what, parts = {}, {}, {}
			--: is(texts, List(String)); is(for_what, List(String)); is(parts, List(List(String)))
			for i, one in ipairs(postal_addresses) do
				parts[i] = { "", "", one.street, one.city, one.region, one.postal_code, one.country }
				texts[i], for_what[i] = table.concat(parts[i], "\0"), one.label
			end
			put_list(own, "ADR", texts, for_what, function(i, parameters) return fields.property(structured(parts[i] or {}), parameters) end)
		end
		if changes.is_without_birthday then fields.set_property(own, "BDAY", nil) end
		if birthday then
			local year = birthday.year
			if not days.is_valid_day({ year = year or 2000, month = birthday.month, day = birthday.day }) then return "there is no such day" end
			if year then fields.set_property(own, "BDAY", fields.property(("%04d-%02d-%02d"):format(year, birthday.month, birthday.day):gsub("%-", is_new and "" or "-"), nil))
			elseif is_new then fields.set_property(own, "BDAY", fields.property(("--%02d%02d"):format(birthday.month, birthday.day), nil))
			else fields.set_property(own, "BDAY", fields.property(("%04d-%02d-%02d"):format(NO_YEAR, birthday.month, birthday.day), { ["X-APPLE-OMIT-YEAR"] = tostring(NO_YEAR) })) end
		end
		if changes.is_without_picture then fields.set_property(own, "PHOTO", nil) end
		if picture then
			if is_new then fields.set_property(own, "PHOTO", fields.property("data:" .. picture.content_type .. ";base64," .. hash.base64_from_bytes(picture.content), nil))
			else fields.set_property(own, "PHOTO", fields.property(hash.base64_from_bytes(picture.content), { ENCODING = "b", TYPE = picture.content_type:gsub("^image/", ""):upper() })) end
		end
		return nil
	end
	local function text_of(own)
		--: is(own, Component)
		--: returns(String)
		return fields.serialize_calendar_or_card_component(format, own, "VCARD")
	end

	local make
	local function tell(told)
		--: is(told, results.ResultCallback(Person))
		--: returns(results.ResultCallback(card.Card))
		return function(result)
			--: is(result, results.Result(card.Card))
			if result.discriminator ~= "done" then return told(result) end
			local person = make(result.value)
			if person then told(results.success(person)) else told({ discriminator = "unclear", error_message = "it was written, but can't be read back" }) end
		end
	end
	make = function(kept)
		--: is(kept, card.Card)
		--: returns(Optional(Person))
		local own, replace = fields.parse_calendar_or_card_text(format, kept.text), kept.replace
		if not own then return nil end
		local component = own
		local mail_addresses, phone_numbers, postal_addresses, links = {}, {}, {}, {}
		--: is(mail_addresses, List(people.MailAddress)); is(phone_numbers, List(people.PhoneNumber)); is(postal_addresses, List(people.PostalAddress)); is(links, List(String))
		for i, one in ipairs(fields.list_properties(component, "EMAIL")) do mail_addresses[i] = { address = fields.plain(one.value), label = label_of(component, one) } end
		for i, one in ipairs(fields.list_properties(component, "TEL")) do phone_numbers[i] = { number = fields.plain(one.value):gsub("^tel:", ""), label = label_of(component, one) } end
		for i, one in ipairs(fields.list_properties(component, "ADR")) do
			local parts = parts_of(one)
			local street = {}
			--: is(street, List(String))
			for _, at in ipairs({ 1, 2, 3 }) do if (parts[at] or "") ~= "" then street[#street + 1] = parts[at] or "" end end
			postal_addresses[i] = { street = table.concat(street, "\n"), city = parts[4] or "", region = parts[5] or "", postal_code = parts[6] or "", country = parts[7] or "", label = label_of(component, one) }
		end
		for i, one in ipairs(fields.list_properties(component, "URL")) do links[i] = fields.plain(one.value) end
		local name, organization = fields.text(component, "FN"), parts_of(fields.find_property(component, "ORG"))[1] or ""
		if name == "" then
			local parts = parts_of(fields.find_property(component, "N"))
			name = ((parts[2] or "") .. " " .. (parts[1] or "")):gsub("^%s+", ""):gsub("%s+$", "")
		end
		local first_mail, picture = mail_addresses[1], picture_of(component)

		if name == "" then name = organization ~= "" and organization or first_mail and first_mail.address or "" end
		return { key = kept.key, name = name, nicknames = fields.texts(component, "NICKNAME"), organization = organization, position = fields.text(component, "TITLE"), mail_addresses = mail_addresses, phone_numbers = phone_numbers,
			postal_addresses = postal_addresses, links = links, birthday = birthday_of(component), notes = fields.text(component, "NOTE"), labels = fields.texts(component, "CATEGORIES"), read_picture = picture and function(told)
				return results.deliver_later(tools, told, results.success(picture))
			end or nil, change = replace and function(changes, told)
				local new = fields.copy(component)
				local why = apply(new, changes)
				if why then return results.deliver_later(tools, told, results.failed(why)) end
				return replace(text_of(new), tell(told))
			end or nil, remove = kept.remove }
	end

	local function look(told)
		--: is(told, results.ResultCallback(List(card.Card)))
		--: returns(Running)
		return cards.list({ component = "VCARD",
 from_unix_seconds = nil, before_unix_seconds = nil }, told) end
	local function list(told)
		--: is(told, results.ResultCallback(results.ListPage(Person)))
		--: returns(Running)
		return look(function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			local all, losses = {}, {}
			--: is(all, List(Person)); is(losses, List(results.DataLoss))
			for _, one in ipairs(listed.value) do
				local person = make(one)
				if person then all[#all + 1] = person else losses[#losses + 1] = { lost_item_description = one.key, reason = "it isn't a contact" } end
			end
			table.sort(all, function(a, b) return a.name:lower() < b.name:lower() end)
			told(results.success_with_list_page(all, nil, losses))
		end)
	end
	local add = cards.add_card
	local function find_one(key, told)
		--: is(key, String); is(told, results.ResultCallback(Optional(Person)))
		--: returns(Running)
		return cards.find_one(key, function(found)
			if found.discriminator ~= "done" then return told(found) end
			local own = found.value
			local person = own and make(own)
			if own and not person then return told(results.failed("it isn't a contact")) end
			told(results.success(person))
		end)
	end
	local book = { name = options.name, list_people = list, find_one = find_one, add_person = add and function(person, told)
		local uid, own = hash.hex_from_bytes(tools.random_bytes(16)), {}
		--: is(own, Component)
		fields.set_property(own, "VERSION", fields.property("3.0", nil))
		fields.set_property(own, "UID", fields.property(uid, nil))
		local why = apply(own, { name = person.name, nicknames = person.nicknames, organization = person.organization, position = person.position, mail_addresses = person.mail_addresses, phone_numbers = person.phone_numbers,
			postal_addresses = person.postal_addresses, links = person.links, birthday = person.birthday, notes = person.notes, labels = person.labels, picture = person.picture })
		if why then return results.deliver_later(tools, told, results.failed(why)) end
		return add({ uid = uid, text = text_of(own) }, tell(told))
	end or nil, subscribe_to_changes = function(follower)
		return card.subscribe_by_polling(tools, options.poll_ms, cards, { on_started = follower.on_started, on_interrupted = follower.on_interrupted, on_event = function(changed)
			local person = make(changed.card)
			if not person then return end
			if changed.discriminator == "added" then follower.on_event({ discriminator = "added", person = person }) elseif changed.discriminator == "changed" then follower.on_event({ discriminator = "changed", person = person }) else follower.on_event({ discriminator = "removed", person = person }) end
		end })
	end, remove_with_all_people = cards.remove_all } --: is(book, people.AddressBook)
	people.sources[book] = card.source({ event_loop = tools, poll_ms = options.poll_ms, card_store = cards, item_from_card = make, find_one = find_one, properties_of = people.properties_of })
	return book
end

return M
