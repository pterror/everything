-- Cards on a server that speaks CalDAV or CardDAV (net.dav).
--
--   dav_cards.cards({ tools, connection, path, kind }) -> card.Cards. path: of one calendar or address book, with "/" at both ends, not escaped.
--     kind: "calendar" or "contacts"
--   dav_cards.collections({ connection, path, kind }, told): { path, name, components } of each that is directly in `path`. components: what can be in it, or nil if it
--     doesn't say
--   dav_cards.home({ connection, path, kind }, told): the path in which they are, as the server says. path: where to ask, such as "/"
--   dav_cards.add_collection({ connection, path, kind, component, name, folder_name }, told): the path of the new one
local card = require("icalendar_vcard.card")
local changes = require("search.change_detection")
local days = require("times.days")
local dav = require("services.dav")
local http = require("net.http")
local outcomes = require("services.results_from_responses")
local percent_encoding = require("web.percent_encoding")
local results = require("results")
local services = require("net.service")

local M = {}

--: local Card = card.Card
--: local Running = results.Operation
--: Kind = OneOf("calendar", "contacts")
--: Options = { tools = results.EventLoop, connection = services.Connection, path = String, kind = Kind }
--: Place = { connection = services.Connection, path = String, kind = Kind }
--: Collection = { path = String, name = String, components = Optional(Set(String)) }
--: NewCollection = { connection = services.Connection, path = String, kind = Kind, component = String, name = String, folder_name = String }

-- So many cards are asked for in one question.
local AT_ONCE = 100

local function href(path)
	--: is(path, String)
	--: returns(String)
	return http.percent_encode(path, "/")
end
local function path_of(own)
	--: is(own, String)
	--: returns(String)
	return percent_encoding.decode((own:gsub("^%a[%w+.-]*://[^/]*", "")))
end

local function utc(unix_seconds)
	--: is(unix_seconds, Number)
	--: returns(String)
	local day, hour, minute, second = days.date_and_time_from_clock(math.floor(unix_seconds))
	return ("%04d%02d%02dT%02d%02d%02dZ"):format(day.year, day.month, day.day, hour, minute, second)
end

function M.create_card_store(options)
	--: is(options, Options)
	--: returns(card.Cards)
	local connection, kind = options.connection, options.kind
	local ending, media = kind == "calendar" and ".ics" or ".vcf", kind == "calendar" and "text/calendar; charset=utf-8" or "text/vcard; charset=utf-8"
	local make

	-- What was put there, as it is now: a server may have changed it, and says so by leaving out the ETag (RFC 4791, section 5.3.4).
	local function put(path, text, before, told)
		--: is(path, String)
		--: is(text, String)
		--: is(before, Optional(String))
		--: is(told, results.ResultCallback(Card))
		--: returns(Running)
		local steps = results.create_operation_sequence()
		steps.set_current_operation(dav.put(connection, { href = href(path), content = text, ["content-type"] = media, ["if-match"] = before, ["if-none-match"] = not before and "*" or nil }, function(answer, outcome)
			if outcome.discriminator == "refused" and outcome.code == "412" then return told(results.failed(before and "it has changed since it was loaded" or "it already exists")) end
			if outcome.discriminator ~= "answer" then return told(outcomes.error_result_from_outcome(outcome, true)) end
			local tag = answer and answer.etag
			if tag then return told(results.success(make(path, text, tag))) end
			steps.set_current_operation(dav.get(connection, { href = href(path) }, function(got)
				local now = got and got.content
				local own = got and got.etag
				if now and own then return told(results.success(make(path, now, own))) end
				told({ discriminator = "unclear", error_message = "it was written, but can't be read" })
			end))
		end))
		return steps.operation
	end

	make = function(path, text, tag)
		--: is(path, String)
		--: is(text, String)
		--: is(tag, String)
		--: returns(Card)
		return { key = path, text = text, replace = function(new, told) return put(path, new, tag, told) end, remove = function(told)
			return dav.delete(connection, { href = href(path), ["if-match"] = tag }, function(_, outcome)
				if outcome.discriminator == "answer" then return told(results.success_without_value) end
				if outcome.discriminator == "refused" and (outcome.code == "412" or outcome.code == "404") then return told(results.failed("it has changed since it was loaded")) end
				told(outcomes.error_result_from_outcome(outcome, true))
			end)
		end }
	end

	-- next_(each card with its ETag)
	local function hearing_tags(fail, next_)
		--: is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ List(changes.ChangedItem(Card)) }, {}))
		--: returns(Function({ Optional(dav.DAV_multistatus), services.CallOutcome }, {}))
		return outcomes.create_response_callback(false, fail, function(answer)
			--: is(answer, dav.DAV_multistatus)
			local all = {}
			--: is(all, List(changes.ChangedItem(Card)))
			for _, response in ipairs(answer.response or {}) do
				local own = response.href and response.href[1]
				for _, some in ipairs(response.propstat or {}) do
					local prop = some.prop
					local calendar, contacts = prop["calendar-data"], prop["address-data"]
					local text, tag = calendar and calendar[""] or contacts and contacts[""], prop.getetag
					if own and text and tag and some.status:find(" 2%d%d") then
						local key = path_of(own)
						all[#all + 1] = { key = key, stamp = tag, item = make(key, text, tag) }
					end
				end
			end
			next_(all)
		end)
	end
	local function hearing(told)
		--: is(told, results.ResultCallback(List(Card)))
		--: returns(Function({ Optional(dav.DAV_multistatus), services.CallOutcome }, {}))
		return hearing_tags(told, function(tagged)
			local all = {}
			--: is(all, List(Card))
			for _, one in ipairs(tagged) do all[#all + 1] = one.item end
			told(results.success(all))
		end)
	end
	local function query(filter, told)
		--: is(filter, dav.Urn_ietf_params_xml_ns_caldav_comp_filter); is(told, results.ResultCallback(List(Card)))
		--: returns(Running)
		return dav.calendar_query(connection, { href = href(options.path), depth = "1", ["calendar-query"] = { prop = { "getetag", "calendar-data" },
			filter = { ["comp-filter"] = { name = "VCALENDAR", ["comp-filter"] = { filter } } } } }, hearing(told))
	end

	-- Those with these paths, as many as there still are.
	local function read_all(steps, paths, fail, next_)
		--: is(steps, results.OperationSequence); is(paths, List(String)); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ List(changes.ChangedItem(Card)) }, {}))
		--: returns()
		local all, at = {}, 0
		--: is(all, List(changes.ChangedItem(Card)))
		local function go_on()
			--: returns()
			if at >= #paths then return next_(all) end
			local some = {}
			--: is(some, List(String))
			for i = at + 1, math.min(at + AT_ONCE, #paths) do some[#some + 1] = href(paths[i] or "") end
			at = at + #some
			local hear = hearing_tags(fail, function(tagged)
				for _, one in ipairs(tagged) do all[#all + 1] = one end
				go_on()
			end)
			if kind == "contacts" then steps.set_current_operation(dav.addressbook_multiget(connection, { href = href(options.path), ["addressbook-multiget"] = { prop = { "getetag", "address-data" }, href = some } }, hear))
			else steps.set_current_operation(dav.calendar_multiget(connection, { href = href(options.path), ["calendar-multiget"] = { prop = { "getetag", "calendar-data" }, href = some } }, hear)) end
		end
		go_on()
	end

	-- Not every server has RFC 6578.
	local can_sync = true
	local function list_changes(known, told)
		--: is(known, changes.PreviousState); is(told, results.ResultCallback(changes.ChangeSet(Card)))
		--: returns(Running)
		local steps, new, listed = results.create_operation_sequence(), changes.create_empty_change_set(true), {}
		--: is(new, changes.ChangeSet(Card)); is(listed, List(changes.StampedKey))
		-- Whether that was only a part of it (RFC 6578, section 3.6).
		local function take(answer)
			--: is(answer, dav.DAV_multistatus)
			--: returns(Boolean)
			local is_part = false
			for _, response in ipairs(answer.response or {}) do
				local own = response.href and response.href[1]
				local path, status = path_of(own or ""), response.status or ""
				if path == options.path or path .. "/" == options.path then is_part = is_part or status:find(" 507") ~= nil
				elseif status:find(" 404") then new.deleted_keys[#new.deleted_keys + 1] = path
				else
					for _, some in ipairs(response.propstat or {}) do
						local tag = some.prop.getetag
						if tag and some.status:find(" 2%d%d") then
							local one = { key = path, stamp = tag } --: is(one, changes.StampedKey)
							listed[#listed + 1] = one
						end
					end
				end
			end
			return is_part
		end
		local function read()
			steps.set_current_operation(changes.compare_stamps(known, listed, told, function(same, others)
				local paths = {}
				--: is(paths, List(String))
				for i, one in ipairs(others) do paths[i] = one.key end
				new.unchanged_keys = same
				read_all(steps, paths, told, function(all)
					new.changed_items = all
					told(results.success(new))
				end)
			end))
		end
		local function compare()
			steps.set_current_operation(dav.propfind(connection, { href = href(options.path), depth = "1", propfind = { prop = { "getetag" } } }, outcomes.create_response_callback(false, told, function(answer)
				--: is(answer, dav.DAV_multistatus)
				take(answer)
				read()
			end)))
		end
		-- is_more: the rest of what the answer before had only a part of
		local function ask(token, is_more)
			--: is(token, String); is(is_more, Boolean)
			--: returns()
			steps.set_current_operation(dav.sync_collection(connection, { href = href(options.path), ["sync-collection"] = { ["sync-token"] = token, ["sync-level"] = "1", prop = { "getetag" } } }, function(answer, outcome)
				if outcome.discriminator == "refused" then
					-- A server may forget what it said long ago.
					if token ~= "" then
						new, listed = changes.create_empty_change_set(true), {}
						return ask("", false)
					end
					can_sync = false
					return compare()
				end
				if not answer then return told(outcomes.error_result_from_outcome(outcome, false)) end
				if not is_more then new.is_complete = token == "" end
				new.token = answer["sync-token"] or ""
				if take(answer) and new.token ~= "" and new.token ~= token then ask(new.token, true) else read() end
			end))
		end
		if can_sync then ask(known.token, false) else compare() end
		return steps.operation
	end

	return { list_changes = list_changes, list = function(wanted, told)
		if kind == "contacts" then
			return dav.addressbook_query(connection, { href = href(options.path), depth = "1", ["addressbook-query"] = { prop = { "getetag", "address-data" }, filter = {} } }, hearing(told))
		end
		local from, before = wanted.from_unix_seconds, wanted.before_unix_seconds
		local range = nil
		--: is(range, Optional(dav.Urn_ietf_params_xml_ns_caldav_time_range))
		if from and before then range = { start = utc(from), ["end"] = utc(before) } end
		return query({ name = wanted.component, ["time-range"] = range }, told)
	end, find_one = function(key, told)
		-- Another path would be none of these cards.
		if key:sub(1, #options.path) ~= options.path or not key:find("^[^/]+$", #options.path + 1) then return results.deliver_later(options.tools, told, results.success(nil)) end
		return dav.get(connection, { href = href(key) }, function(got, outcome)
			if outcome.discriminator == "refused" and (outcome.code == "404" or outcome.code == "410") then return told(results.success(nil)) end
			if outcome.discriminator ~= "answer" then return told(outcomes.error_result_from_outcome(outcome, false)) end
			local text, tag = got and got.content, got and got.etag
			if text and tag then told(results.success(make(key, text, tag))) else told(results.failed("the server doesn't say which version it is")) end
		end)
	end, list_parts = kind == "calendar" and function(uid, told)
		return query({ name = "VTODO", ["prop-filter"] = { { name = "RELATED-TO", ["text-match"] = { [""] = uid } } } }, told)
	end or nil, add_card = function(new, told)
		-- What others called it can have anything in it.
		return put(options.path .. new.uid:gsub("[^%w@._-]", "-"):sub(1, 200) .. ending, new.text, nil, told)
	end, remove_all = function(told)
		return dav.delete(connection, { href = href(options.path) }, function(_, outcome)
			if outcome.discriminator == "answer" then told(results.success_without_value) else told(outcomes.error_result_from_outcome(outcome, true)) end
		end)
	end }
end

function M.collections(place, told)
	--: is(place, Place)
	--: is(told, results.ResultCallback(List(Collection)))
	--: returns(Running)
	return dav.propfind(place.connection, { href = href(place.path), depth = "1", propfind = { prop = { "resourcetype", "displayname", "supported-calendar-component-set" } } }, outcomes.create_response_callback(false, told, function(answer)
		--: is(answer, dav.DAV_multistatus)
		local all = {}
		--: is(all, List(Collection))
		for _, response in ipairs(answer.response or {}) do
			local own = response.href and response.href[1]
			for _, some in ipairs(response.propstat or {}) do
				local kind = some.prop.resourcetype
				if own and kind and some.status:find(" 2%d%d") and (place.kind == "calendar" and kind.calendar or place.kind == "contacts" and kind.addressbook) then
					local path, said, components = path_of(own), some.prop["supported-calendar-component-set"], nil
					--: is(components, Optional(Set(String)))
					if said then
						local names = {}
						--: is(names, Set(String))
						for _, one in ipairs(said.comp or {}) do names[one.name] = true end
						components = names
					end
					all[#all + 1] = { path = path, name = some.prop.displayname or path:match("([^/]+)/?$") or "", components = components }
				end
			end
		end
		told(results.success(all))
	end))
end

-- Asks along the way that RFC 6764, section 6 says.
function M.find_home_set_path(place, told)
	--: is(place, Place)
	--: is(told, results.ResultCallback(String))
	--: returns(Running)
	local steps = results.create_operation_sequence()
	local function ask(path, prop, next_)
		--: is(path, String)
		--: is(prop, String)
		--: is(next_, Function({ dav.DAV_prop }, { Optional(String) }))
		--: returns(Function({ Function({ Optional(String) }, {}) }, {}))
		return function(found)
			--: is(found, Function({ Optional(String) }, {}))
			steps.set_current_operation(dav.propfind(place.connection, { href = href(path), depth = "0", propfind = { prop = { prop } } }, outcomes.create_response_callback(false, told, function(answer)
				--: is(answer, dav.DAV_multistatus)
				for _, response in ipairs(answer.response or {}) do
					for _, some in ipairs(response.propstat or {}) do
						local own = next_(some.prop)
						if own then return found(path_of(own)) end
					end
				end
				found(nil)
			end)))
		end
	end
	ask(place.path, "current-user-principal", function(prop)
		local own = prop["current-user-principal"]
		return own and own.href
	end)(function(principal)
		ask(principal or place.path, place.kind == "calendar" and "calendar-home-set" or "addressbook-home-set", function(prop)
			local own = place.kind == "calendar" and prop["calendar-home-set"] or prop["addressbook-home-set"]
			local all = own and own.href
			return all and all[1]
		end)(function(home)
			if home then told(results.success(home)) else told(results.failed("the server doesn't say where its " .. (place.kind == "calendar" and "calendars" or "address books") .. " are")) end
		end)
	end)
	return steps.operation
end

function M.add_collection(new, told)
	--: is(new, NewCollection)
	--: is(told, results.ResultCallback(String))
	--: returns(Running)
	local path = new.path .. new.folder_name .. "/"
	local function hear(_, outcome)
		--: is(outcome, services.CallOutcome)
		--: returns()
		if outcome.discriminator == "answer" then return told(results.success(path)) end
		told(outcomes.error_result_from_outcome(outcome, true))
	end
	if new.kind == "calendar" then
		return dav.mkcalendar(new.connection, { href = href(path), mkcalendar = { set = { prop = { displayname = new.name, ["supported-calendar-component-set"] = { comp = { { name = new.component } } } } } } }, hear)
	end
	local kind = { collection = {}, addressbook = {} } --: is(kind, dav.DAV_resourcetype)
	return dav.mkcol(new.connection, { href = href(path), mkcol = { set = { { prop = { resourcetype = kind, displayname = new.name } } } } }, hear)
end

return M
