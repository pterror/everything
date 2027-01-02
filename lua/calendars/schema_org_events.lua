-- What a page on the web says for programs about when something happens (schema.org's Event), such as a concert, for a calendar.
--
--   on_pages(page) -> a list of calendar.NewEvents, to be added to any Calendar. What has no time that can be understood isn't among them. Without an end, it ends when it begins
local calendars = require("calendars.calendar")
local days = require("times.days")
local facts = require("pages.structured_data")
local pages = require("pages.page")
local rfc3339 = require("services.rfc3339")

local function day_of(text)
	--: is(text, String)
	--: returns(Optional(days.Day))
	local year, month, day = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)")
	return days.create_day_if_date_exists(year, month, day)
end

-- ISO 8601: a time says how far its clock is from UTC, or nothing, and then it's by the clocks there.
local function when_of(from_text, to_text)
	--: is(from_text, String)
	--: is(to_text, String)
	--: returns(Optional(calendars.When))
	local first, last = day_of(from_text), day_of(to_text)
	if not first or not last then return nil end
	if not from_text:find("T") then
		if days.day_number_from_day(last) < days.day_number_from_day(first) then last = first end
		return { discriminator = "days", first_day = first, last_day = last }
	end
	local function clock_of(text, day)
		--: is(text, String); is(day, days.Day)
		--: returns(Number)
		local hour, minute = text:match("T(%d%d):?(%d%d)")
		return days.clock_from_date_and_time(day, tonumber(hour or "") or 0, tonumber(minute or "") or 0, 0)
	end
	-- With seconds and a colon, as RFC 3339 wants it.
	local function seconds_of(text)
		--: is(text, String)
		--: returns(Optional(Number))
		local head, zone = text:match("^(.-T%d%d:%d%d[%d:.]*)([Z+-].*)$")
		if not head or not zone then return nil end
		if not head:find("T%d%d:%d%d:%d%d") then head = head .. ":00" end
		return rfc3339.unix_seconds_from_timestamp(head .. zone:gsub("^([+-]%d%d):?(%d%d)$", "%1:%2"))
	end
	local from, to = seconds_of(from_text), seconds_of(to_text)
	if from then return { discriminator = "times", from_unix_seconds = from, to_unix_seconds = math.max(from, to or from), zone_name = nil } end
	local clock = clock_of(from_text, first)
	return { discriminator = "wall clock", from_clock = clock, to_clock = to_text:find("T") and math.max(clock, clock_of(to_text, last)) or clock }
end

local function on_pages(page)
	--: is(page, pages.Page)
	--: returns(List(calendars.NewEvent))
	local all = {}
	--: is(all, List(calendars.NewEvent))
	local function look(fact)
		--: is(fact, facts.StructuredDataItem)
		--: returns()
		local is_event = false
		for _, one in ipairs(fact.item_types) do if one:find("Event$") or one == "Festival" then is_event = true end end
		local from, title = facts.find_property_text(fact, "startDate"), facts.find_property_text(fact, "name")
		local when = is_event and from and when_of(from, facts.find_property_text(fact, "endDate") or from)
		if when and title then
			local event, place = calendars.new(title, when), facts.find_nested_item(fact, "location")
			local names = {}
			--: is(names, List(String))
			if place then
				local address = facts.find_nested_item(place, "address")
				names[1] = facts.find_property_text(place, "name")
				names[#names + 1] = facts.find_property_text(place, "address") or address and facts.find_property_text(address, "streetAddress")
				names[#names + 1] = address and facts.find_property_text(address, "addressLocality")
			else names[1] = facts.find_property_text(fact, "location") end
			event.place, event.notes, event.link = table.concat(names, ", "), facts.find_property_text(fact, "description") or "", facts.find_property_text(fact, "url") or page.url
			all[#all + 1] = event
		end
		for _, one in ipairs(fact.properties) do if one.discriminator == "item" then look(one.nested_item) else continue end end
	end
	for _, one in ipairs(page.structured_data_items) do look(one) end
	return all
end

return on_pages
