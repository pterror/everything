-- The mailboxes on a server that speaks IMAP (net.imap).
--
--   imap.account({ tools, connect, from }) -> a mail.MailAccount, and close(), after which nothing of it can be used. connect() -> a new connection to the server, as only
--     one mailbox can be open in each: there is one for the account, and one more for each mailbox that is used. from: a mail.Person, who the drafts and
--     the copies of what was sent are from; nil: neither can be added
--   imap.mailbox({ tools, connect, name }) -> a mail.Mailbox by itself. name: of the mailbox on the server, such as "INBOX". It knows of no others, so its mails
--     can't be moved
--   Both also take close_after_ms: a connection that nobody has used for so long is closed, unless a follower hears by it, and opened again when it's needed. nil: a minute
--
-- What a mail can do depends on the server and on the mailbox: UIDPLUS (RFC 4315) to remove it, as without it a server would also remove what others
-- have marked to be; MOVE (RFC 6851); and PERMANENTFLAGS for flags and labels. All are part of RFC 9051 but the last. Labels are its keywords, but for
-- those that begin with "$", which programs use among themselves.
local days = require("times.days")
local json = require("web.json")
local finding = require("mail.client_side_search")
local mails = require("mail.mail")
local message = require("mail.message")
local http = require("net.http")
local imap = require("services.imap")
local hash = require("web.hash")
local utf8 = require("unicode.utf8")
local outcomes = require("services.results_from_responses")
local results = require("results")
local schema = require("net.json_schema")
local services = require("net.service")

--: Tools = { now_ms = Function({}, { Number }), schedule = Function({ Function({}, {}), Optional(Number) }, {}), now_unix_seconds = Function({}, { Number }), random_bytes = Function({ Number }, { String }) }
--: extends(Tools, results.EventLoop)
--: Options = { tools = results.EventLoop, connect = Function({}, { services.Connection }), name = String, close_after_ms = Optional(Number) }
--: AccountOptions = { tools = Tools, connect = Function({}, { services.Connection }), from = Optional(mails.Person), close_after_ms = Optional(Number) }
--: Purpose = OneOf("ordinary", "inbox", "drafts", "sent", "trash", "junk", "archive")
-- What the server says of a mail that was added: message_id, and with UIDPLUS also where it is.
--: Added = { message_id = String, validity = Optional(Number), number = Optional(Number) }
-- sent: nil for a draft.
--: ToAdd = { name = String, mail = mails.NewMail, sent = Optional(mails.SentMail) }
-- What a mailbox has to know of the account that it is in.
--: Surroundings = { is_for = Purpose, name_of = Function({ mails.Mailbox }, { Optional(String) }), trash = Function({}, { Optional(String) }), add = Optional(Function({ ToAdd, Function({ results.ErrorResult }, {}), Function({ Added }, {}) }, { results.Operation })), remove = Optional(Function({ results.ResultCallback(results.NoValue) }, { results.Operation })), rename = Optional(Function({ String, results.ResultCallback(mails.Mailbox) }, { results.Operation })) }
-- close(why): for good. hold(is_held): while it's held, it isn't closed by itself.
--: Resting = { connection = services.Connection, hold = Function({ Boolean }, {}), close = Function({ String }, {}) }
--: local Running = results.Operation
--: local Nothing = results.NoValue
--: local Mail = mails.Mail
--: local Mailbox = mails.Mailbox
--: local Json = json.Json

-- How many mails are told at a time, and when to look again if the server refused to show the mailbox.
local PART, AGAIN_MS = 50, 60000
-- When a follower looks by itself: after something was new, and after nothing was.
local SOON_MS, RARELY_MS = 1000, 300000
local CLOSE_AFTER_MS = 60000

local MONTHS = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10, nov = 11, dec = 12 }
--: is(MONTHS, Map(String, Number))

local function object(fields)
	--: is(fields, Map(String, Json))
	--: returns(Json)
	local value = { discriminator = "object", fields = fields } --: is(value, Json)
	return value
end
local function items(list)
	--: is(list, List(Json))
	--: returns(Json)
	local value = { discriminator = "list", items = list } --: is(value, Json)
	return value
end
local function field(value, name)
	--: is(value, Optional(Json))
	--: is(name, String)
	--: returns(Optional(Json))
	local fields = schema.fields_from_json(value)
	return fields and fields[name]
end
local function each(value)
	--: is(value, Optional(Json))
	--: returns(List(Json))
	return schema.items_from_json(value) or {}
end
local function text(value)
	--: is(value, Optional(Json))
	--: returns(String)
	return schema.text_from_json(value) or ""
end

-- RFC 9051: date-time
local function seconds(date)
	--: is(date, String)
	--: returns(Number)
	local day, month, year, hour, minute, second, sign, hours, minutes = date:match("(%d+)%-(%a+)%-(%d+) (%d+):(%d+):(%d+) ([+-])(%d%d)(%d%d)")
	if not day or not month or not year or not hour or not minute or not second or not hours or not minutes then return 0 end
	local off = ((tonumber(hours) or 0) * 3600 + (tonumber(minutes) or 0) * 60) * (sign == "-" and -1 or 1)
	return days.day_number_from_date(tonumber(year) or 1970, MONTHS[month:lower()] or 1, tonumber(day) or 1) * 86400 + (tonumber(hour) or 0) * 3600 + (tonumber(minute) or 0) * 60 + (tonumber(second) or 0) - off
end

local function persons(value)
	--: is(value, Optional(Json))
	--: returns(List(mails.Person))
	local all = {}
	--: is(all, List(mails.Person))
	for _, one in ipairs(each(value)) do
		local mailbox, host = text(field(one, "addr-mailbox")), text(field(one, "addr-host"))
		-- Without a host it's the name of a group, or its end.
		if host ~= "" then all[#all + 1] = { name = message.decode_header_value(text(field(one, "addr-name"))), address = mailbox .. "@" .. host } end
	end
	return all
end

-- What the server told about mails, by their numbers.
local function fetched(data)
	--: is(data, List(Json))
	--: returns(Map(Number, Map(String, Json)))
	local found = {}
	--: is(found, Map(Number, Map(String, Json)))
	for _, one in ipairs(data) do
		local fetch, all, number = field(field(one, "word"), "FETCH"), {}, nil
		--: is(all, Map(String, Json))
		for _, list in ipairs({ "msg-att-dynamic", "msg-att-static" }) do
			for _, about in ipairs(each(field(fetch, list))) do
				for name, value in pairs(schema.fields_from_json(about) or {}) do all[name] = value end
			end
		end
		number = schema.number_from_json(all.UID)
		if number then found[number] = all end
	end
	return found
end

-- RFC 6154. "\\All", "\\Flagged" and "\\Important" show mails that are in others.
local PURPOSES = { ["\\drafts"] = "drafts", ["\\sent"] = "sent", ["\\trash"] = "trash", ["\\junk"] = "junk", ["\\archive"] = "archive" }
--: is(PURPOSES, Map(String, Purpose))

-- The names of mailboxes are in a UTF-7 of their own (RFC 3501, section 5.1.3), as long as nobody has enabled IMAP4rev2.
local function name_for_people(name)
	--: is(name, String)
	--: returns(String)
	return (name:gsub("&([^%-]*)%-", function(inside)
		--: is(inside, String)
		if inside == "" then return "&" end
		local coded = inside:gsub(",", "/")
		local bytes, out, at = hash.bytes_from_base64(coded .. ("="):rep(-#coded % 4)), {}, 1
		--: is(out, List(String))
		while at < #bytes do
			local unit = (bytes:byte(at) or 0) * 256 + (bytes:byte(at + 1) or 0)
			at = at + 2
			if unit >= 0xD800 and unit < 0xDC00 then
				unit = 0x10000 + (unit - 0xD800) * 1024 + (bytes:byte(at) or 0) * 256 + (bytes:byte(at + 1) or 0) - 0xDC00
				at = at + 2
			end
			out[#out + 1] = utf8.encode_code_point(unit)
		end
		return table.concat(out)
	end))
end
local function name_for_server(name)
	--: is(name, String)
	--: returns(String)
	return (name:gsub("&", "&-"):gsub("[\128-\255]+", function(some)
		--: is(some, String)
		local out = {}
		--: is(out, List(String))
		local function put(unit)
			--: is(unit, Number)
			--: returns()
			out[#out + 1] = string.char(math.floor(unit / 256) % 256, unit % 256)
		end
		for one in some:gmatch("[\192-\255][\128-\191]*") do
			--: is(one, String)
			local first, code = one:byte(1) or 0, 0
			code = first >= 240 and first % 8 or first >= 224 and first % 16 or first % 32
			for i = 2, #one do code = code * 64 + (one:byte(i) or 0) % 64 end
			if code >= 0x10000 then
				put(0xD800 + math.floor((code - 0x10000) / 1024))
				put(0xDC00 + (code - 0x10000) % 1024)
			else put(code) end
		end
		return "&" .. hash.base64_from_bytes(table.concat(out)):gsub("=", ""):gsub("/", ",") .. "-"
	end))
end

local function add_all(set, list)
	--: is(set, Set(String))
	--: is(list, Optional(Json))
	--: returns()
	for _, one in ipairs(each(list)) do set[text(one):lower()] = true end
end

-- A connection that is open only as long as somebody needs it. happened: nil if nobody wants to hear of anything; "away", too, when it closes by itself.
local function resting(tools, connect, close_after_ms, happened)
	--: is(tools, results.EventLoop)
	--: is(connect, Function({}, { services.Connection }))
	--: is(close_after_ms, Number)
	--: is(happened, Optional(Function({ services.ServiceEvent }, {})))
	--: returns(Resting)
	-- Opens nothing as long as nothing is called.
	local first, current = connect(), nil
	--: is(first, Optional(services.Connection)); is(current, Optional(services.Connection))
	local about = first and first.service_description or connect().service_description
	local count, is_held, closed_why = 0, false, nil
	--: is(closed_why, Optional(String))
	local function let_go(why)
		--: is(why, String)
		--: returns()
		local own = current
		current = nil
		local close = own and own.close
		if close then close() end
		if own and happened then happened({ discriminator = "disconnected", error_message = why, reconnect_after_ms = nil }) end
	end
	local function rest() if count == 0 and not is_held then let_go("nobody needed the connection") end end
	local function rest_later() if count == 0 and not is_held then tools.schedule(rest, tools.now_ms() + close_after_ms) end end
	local function opened()
		--: returns(services.Connection)
		local own = current
		if own then return own end
		local new = first or connect()
		first, current = nil, new
		local follow = new.subscribe_to_events
		if happened and follow then follow(function(happening) if current == new then happened(happening) end end) end
		return new
	end
	return { connection = { service_description = about, call = function(name, arguments, hearing)
		local why = closed_why
		if why then
			local is_over = false
			local function ended(outcome)
				--: is(outcome, services.CallOutcome)
				--: returns()
				if not is_over then is_over = true hearing.on_ended(outcome) end
			end
			tools.schedule(function() ended({ discriminator = "refused", code = "CLOSED", error_message = why, value = { discriminator = "null" } }) end, tools.now_ms())
			return { cancel = function() ended({ discriminator = "stopped", was_sent = false }) end }
		end
		count = count + 1
		tools.schedule(rest, nil)
		return opened().call(name, arguments, { on_partial_result = hearing.on_partial_result, on_progress = hearing.on_progress, on_ended = function(outcome)
			count = count - 1
			rest_later()
			hearing.on_ended(outcome)
		end })
	end }, hold = function(is_wanted)
		is_held = is_wanted
		if is_wanted then tools.schedule(rest, nil) else rest_later() end
	end, close = function(why)
		closed_why = why
		tools.schedule(rest, nil)
		let_go(why)
	end }
end

-- surroundings: nil for one by itself.
local function mailbox_of(options, surroundings)
	--: is(options, Options)
	--: is(surroundings, Optional(Surroundings))
	--: returns(Mailbox, Function({ String }, {}))
	local tools, name = options.tools, options.name
	local M = {}
	-- What the server can do, and which flags stay in the mailbox, in lower case: nil if it didn't say, which means that all do.
	local can, stays = {}, nil
	--: is(can, Set(String)); is(stays, Optional(Set(String)))
	-- Of the mailbox that is open now: what its numbers are worth (UIDVALIDITY), nil if none is; and the number that the next mail gets.
	local validity, next_number = nil, nil
	--: is(validity, Optional(Number)); is(next_number, Optional(Number))
	local followers = {}
	--: is(followers, Set(Function({ services.ServiceEvent }, {})))
	local function tell(happening)
		--: is(happening, services.ServiceEvent)
		--: returns()
		local all = {}
		--: is(all, List(Function({ services.ServiceEvent }, {})))
		for hear in pairs(followers) do all[#all + 1] = hear end
		for _, hear in ipairs(all) do if followers[hear] then hear(happening) end end
	end
	local kept = resting(tools, options.connect, options.close_after_ms or CLOSE_AFTER_MS, function(happening)
		local is_same_session = happening.discriminator == "changed"
		if not is_same_session then validity = nil end
		tell(happening)
	end)
	local connection = kept.connection
	-- What a server tells of new mails while it answers something else comes with that answer, and nobody else hears it.
	local function notice(data)
		--: is(data, List(Json))
		--: returns()
		for _, one in ipairs(data) do
			if field(one, "EXISTS") then return tools.schedule(function() tell({ discriminator = "changed", event_name = "EXISTS", value = one }) end, tools.now_ms()) end
		end
	end

	local function trouble(outcome, is_change)
		--: is(outcome, services.CallOutcome)
		--: is(is_change, Boolean)
		--: returns(results.ErrorResult)
		-- The session was a new one, in which no mailbox was open yet.
		if outcome.discriminator == "refused" and not validity then return { discriminator = "not now", error_message = "the connection was interrupted", retry_after_ms = 0 } end
		return outcomes.error_result_from_outcome(outcome, is_change)
	end

	-- Opens the mailbox unless it is.
	local function open(steps, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ Number }, {}))
		--: returns()
		local own = validity
		if own then return next_(own) end
		steps.set_current_operation(imap.capability(connection, {}, function(about, asked)
			if not about then return fail(outcomes.error_result_from_outcome(asked, false)) end
			for _, one in ipairs(about.data) do add_all(can, field(one, "CAPABILITY")) end
			steps.set_current_operation(imap.select(connection, { mailbox = name }, function(answer, outcome)
				if not answer then return fail(outcomes.error_result_from_outcome(outcome, false)) end
				local now, following = 0, nil
				stays = nil
				for _, one in ipairs(answer.data) do
					local code = field(field(one, "resp-text"), "resp-text-code")
					now = schema.number_from_json(field(code, "UIDVALIDITY")) or now
					following = schema.number_from_json(field(code, "UIDNEXT")) or following
					local flags = field(code, "PERMANENTFLAGS")
					if flags then
						local all = {}
						--: is(all, Set(String))
						add_all(all, flags)
						stays = all
					end
				end
				validity, next_number = now, following
				next_(now)
			end))
		end))
	end

	-- As open, for something that is done to a mail that was told before.
	local function open_again(steps, before, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(before, Number)
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({}, {}))
		--: returns()
		open(steps, fail, function(now)
			if now ~= before then return tools.schedule(function() fail(results.failed("the server has assigned new IDs, so this mail can't be identified anymore")) end, tools.now_ms()) end
			next_()
		end)
	end

	-- wanted: what of each mail. next_ gets the mails that are there.
	local function fetch(steps, numbers, wanted, fail, next_, progress)
		--: is(steps, results.OperationSequence)
		--: is(numbers, List(Number))
		--: is(wanted, List(Json))
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ Map(Number, Map(String, Json)) }, {}))
		--: is(progress, Optional(Function({ Number, Optional(Number) }, {})))
		--: returns()
		if #numbers == 0 then return next_({}) end
		steps.set_current_operation(imap.uid_fetch(connection, { ["sequence-set"] = table.concat(numbers, ","), word = items(wanted) }, function(answer, outcome)
			if not answer then return fail(trouble(outcome, false)) end
			notice(answer.data)
			next_(fetched(answer.data))
		end, { on_partial_result = nil, on_progress = progress }))
	end

	local function mails_of(steps, own, numbers, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(own, Number)
		--: is(numbers, List(Number))
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ List(Mail) }, {}))
		--: returns()
		fetch(steps, numbers, { "UID", "FLAGS", "INTERNALDATE", "ENVELOPE" }, fail, function(found)
			local all = {}
			--: is(all, List(Mail))
			for _, number in ipairs(numbers) do
				local about = found[number]
				-- nil: it was removed since.
				if about and about.ENVELOPE then all[#all + 1] = M.mail(own, number, about) end
			end
			next_(all)
		end)
	end

	local function search(steps, keys, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(keys, List(Json))
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ List(Number) }, {}))
		--: returns()
		-- What came since isn't found until the server has told of it, which it may put off until it's asked (RFC 9051, section 7).
		steps.set_current_operation(imap.noop(connection, {}, function(news, noticed)
			if not news then return fail(trouble(noticed, false)) end
			notice(news.data)
			steps.set_current_operation(imap.uid_search(connection, { ["search-return-opts"] = nil, ["search-program"] = { CHARSET = "UTF-8", ["search-key"] = keys } }, function(answer, outcome)
				if not answer then return fail(trouble(outcome, false)) end
				notice(answer.data)
				local numbers, is_told = {}, false
				--: is(numbers, List(Number))
				for _, one in ipairs(answer.data) do
					local list = field(one, "SEARCH")
					is_told = is_told or list ~= nil
					for _, number in ipairs(each(list)) do numbers[#numbers + 1] = schema.number_from_json(number) or 0 end
				end
				if not is_told then return fail(outcomes.error_result_for_invalid_response(false)) end
				table.sort(numbers, function(a, b) return a > b end)
				next_(numbers)
			end))
		end))
	end

	local function mark(own, number, sign, flags, steps, fail, next_)
		--: is(own, Number)
		--: is(number, Number)
		--: is(sign, String)
		--: is(flags, List(Json))
		--: is(steps, results.OperationSequence)
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({}, {}))
		--: returns()
		open_again(steps, own, fail, function()
			steps.set_current_operation(imap.uid_store(connection, { ["sequence-set"] = ("%d"):format(number), ["store-att-flags"] = { word = sign, FLAGS = { [".SILENT"] = nil, word = items(flags) } } }, function(answer, outcome)
				if not answer then return fail(trouble(outcome, true)) end
				notice(answer.data)
				next_()
			end))
		end)
	end

	-- Puts a mail here, and tells it as it's here then. fail: also with what is "unclear" as it was added, but can't be found.
	local function add(steps, mail, sent, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(mail, mails.NewMail)
		--: is(sent, Optional(mails.SentMail))
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ Mail }, {}))
		--: returns()
		local put = surroundings and surroundings.add
		if not put then return end
		steps.set_current_operation(put({ name = name, mail = mail, sent = sent }, fail, function(added)
			local function unclear(why)
				--: is(why, results.ErrorResult)
				--: returns()
				fail({ discriminator = "unclear", error_message = "it was added, but can't be found: " .. results.error_message_from_result(why) })
			end
			open(steps, unclear, function(own)
				local number, key = added.number, object({ HEADER = object({ ["header-fld-name"] = "Message-ID", astring = added.message_id }) })
				if number and added.validity == own then key = object({ UID = ("%d"):format(number) }) end
				search(steps, { key }, unclear, function(numbers)
					mails_of(steps, own, numbers, unclear, function(all)
						for _, one in ipairs(all) do
							local reference = one.reference
							if reference and reference.message_id == added.message_id then return next_(one) end
						end
						unclear(results.failed("the server doesn't show it"))
					end)
				end)
			end)
		end))
	end

	function M.mail(own, number, about)
		--: is(own, Number)
		--: is(number, Number)
		--: is(about, Map(String, Json))
		--: returns(Mail)
		local envelope, is_read, is_flagged, labels = about.ENVELOPE, false, false, {}
		--: is(labels, List(String))
		for _, one in ipairs(each(about.FLAGS)) do
			local flag = text(one)
			is_read, is_flagged = is_read or flag:lower() == "\\seen", is_flagged or flag:lower() == "\\flagged"
			if flag:find("^[^\\$]") then labels[#labels + 1] = flag end
		end
		table.sort(labels)
		local permanent = stays
		local can_flag, can_label = not permanent or permanent["\\flagged"] == true, permanent ~= nil and permanent["\\*"] == true
		local function now(steps, told)
			--: is(steps, results.OperationSequence)
			--: is(told, results.ResultCallback(Mail))
			--: returns()
			mails_of(steps, own, { number }, function() told({ discriminator = "unclear", error_message = "the server didn't confirm whether it was marked" }) end, function(all)
				--: is(all, List(Mail))
				local mail = all[1]
				if mail then told(results.success(mail)) else told(results.failed("the mail no longer exists")) end
			end)
		end
		local function marked(sign, flag)
			--: is(sign, String)
			--: is(flag, String)
			--: returns(Function({ results.ResultCallback(Mail) }, { Running }))
			return function(told)
				--: is(told, results.ResultCallback(Mail))
				local steps = results.create_operation_sequence()
				mark(own, number, sign, { flag }, steps, told, function() now(steps, told) end)
				return steps.operation
			end
		end
		local function set_labels(wanted, told)
			--: is(wanted, List(String))
			--: is(told, results.ResultCallback(Mail))
			--: returns(Running)
			local had, wants, more, less = {}, {}, {}, {}
			--: is(had, Set(String)); is(wants, Set(String)); is(more, List(Json)); is(less, List(Json))
			for _, one in ipairs(labels) do had[one:lower()] = true end
			for _, one in ipairs(wanted) do
				-- RFC 9051: atom
				if one == "" or one:find("^%$") or one:find('[%c%s(){}%%*"\\%]\128-\255]') then return results.deliver_later(tools, told, results.failed(("the server doesn't support %q as a label"):format(one))) end
				if not had[one:lower()] and not wants[one:lower()] then more[#more + 1] = one end
				wants[one:lower()] = true
			end
			for _, one in ipairs(labels) do if not wants[one:lower()] then less[#less + 1] = one end end
			local steps = results.create_operation_sequence()
			local function take_away()
				if #less == 0 then return now(steps, told) end
				mark(own, number, "-", less, steps, function(why)
					--: is(why, results.ErrorResult)
					told(#more > 0 and { discriminator = "unclear", error_message = "it has the new labels, but may still have the old ones: " .. results.error_message_from_result(why) } or why)
				end, function() now(steps, told) end)
			end
			if #more > 0 then mark(own, number, "+", more, steps, told, take_away) else take_away() end
			return steps.operation
		end
		local function move(to, told)
			--: is(to, String)
			--: is(told, results.ResultCallback(Nothing))
			--: returns(Running)
			local steps = results.create_operation_sequence()
			open_again(steps, own, told, function()
				steps.set_current_operation(imap.uid_move(connection, { ["sequence-set"] = ("%d"):format(number), mailbox = to }, function(answer, outcome)
					if not answer then return told(trouble(outcome, true)) end
					notice(answer.data)
					-- It says OK for a mail that isn't there, too, but then moves nothing.
					local is_moved = field(answer.said["resp-text-code"], "COPYUID") ~= nil
					for _, one in ipairs(answer.data) do
						is_moved = is_moved or field(one, "EXPUNGE") ~= nil or field(one, "word") == "EXPUNGE" or field(field(field(one, "resp-text"), "resp-text-code"), "COPYUID") ~= nil
					end
					if is_moved then told(results.success_without_value) else told(results.failed("the mail no longer exists")) end
				end))
			end)
			return steps.operation
		end
		local around, move_to, move_to_trash = surroundings, nil, nil
		--: is(move_to, Optional(Function({ Mailbox, results.ResultCallback(Nothing) }, { Running }))); is(move_to_trash, Optional(Function({ results.ResultCallback(Nothing) }, { Running })))
		if around and can.move then
			move_to = function(to, told)
				local where = around.name_of(to)
				if not where then return results.deliver_later(tools, told, results.failed("this mailbox is on another account")) end
				if where == name then return results.deliver_later(tools, told, results.failed("it's already in this mailbox")) end
				return move(where, told)
			end
			local trash = around.trash()
			if trash and trash ~= name then move_to_trash = function(told) return move(trash, told) end end
		end
		local function raw(steps, fail, next_)
			--: is(steps, results.OperationSequenceWithProgress)
			--: is(fail, Function({ results.ErrorResult }, {}))
			--: is(next_, Function({ String }, {}))
			--: returns()
			open_again(steps, own, fail, function()
				fetch(steps, { number }, { object({ ["BODY.PEEK"] = object({ section = object({}) }) }) }, fail, function(found)
					local bytes = schema.text_from_json(field(found[number] and found[number].BODY, "nstring"))
					if bytes then next_(bytes) else fail(results.failed("the mail no longer exists")) end
				end, function(done, all) steps.report_progress({ completed_count = done, total_count = all, unit = "bytes" }) end)
			end)
		end
		local flagged = nil
		--: is(flagged, Optional(Boolean))
		if can_flag then flagged = is_flagged end
		local place, id, answers = own .. "/" .. number, text(field(envelope, "env-message-id")), text(field(envelope, "env-in-reply-to")):match("<[^<>%s]+>") or ""
		local made = { key = place, sender = persons(field(envelope, "env-from"))[1], recipients = persons(field(envelope, "env-to")), copy_recipients = persons(field(envelope, "env-cc")), hidden_recipients = persons(field(envelope, "env-bcc")),
			subject = message.decode_header_value(text(field(envelope, "env-subject"))), reference = id ~= "" and { message_id = id, earlier_message_ids = answers ~= "" and { answers } or {} } or nil, arrived_at_unix_seconds = seconds(text(about.INTERNALDATE)), is_read = is_read,
			is_flagged = flagged, labels = labels,
			set_labels = can_label and set_labels or nil, move_to = move_to, move_to_trash = move_to_trash,
			read = function(told)
				local steps = results.create_operation_sequence_with_progress()
				raw(steps, told, function(bytes) told(results.success(message.read(tools, bytes))) end)
				return steps.operation
			end,
			mark_as_read = marked("+", "\\Seen"), mark_as_unread = marked("-", "\\Seen"),
			mark_as_flagged = can_flag and marked("+", "\\Flagged") or nil, mark_as_unflagged = can_flag and marked("-", "\\Flagged") or nil,
			remove_for_good = can.uidplus and function(told)
				local steps = results.create_operation_sequence()
				mark(own, number, "+", { "\\Deleted" }, steps, told, function()
					steps.set_current_operation(imap.uid_expunge(connection, { ["sequence-set"] = ("%d"):format(number) }, function(answer, outcome)
						if answer then
							notice(answer.data)
							return told(results.success_without_value)
						end
						local why = trouble(outcome, true)
						-- Else it would go as soon as anybody clears up.
						mark(own, number, "-", { "\\Deleted" }, results.create_operation_sequence(), function() end, function() end)
						told(why)
					end))
				end)
				return steps.operation
			end or nil } --: is(made, Mail)
		if around and around.is_for == "drafts" and around.add then
			local remove = made.remove_for_good
			local draft = { read = function(told)
				local steps = results.create_operation_sequence_with_progress()
				raw(steps, told, function(bytes)
					local new, losses = message.draft(bytes, made)
					told(results.success_with_data_losses(new, losses))
				end)
				return steps.operation
			end, replace = remove and function(mail, told)
				--: is(mail, mails.NewMail)
				--: is(told, results.ResultCallback(results.WithDataLosses(Mail)))
				local steps = results.create_operation_sequence()
				open_again(steps, own, told, function()
					mails_of(steps, own, { number }, told, function(all)
						if #all == 0 then return told(results.failed("the draft no longer exists")) end
						if steps.is_canceled() then return told({ discriminator = "stopped" }) end
						add(steps, mail, nil, told, function(new)
							-- Stopping it now would only leave both.
							remove(function(removed)
								told(results.success_with_data_losses(new, removed.discriminator ~= "done" and { { lost_item_description = "that the draft before is gone", reason = results.error_message_from_result(removed) } } or {}))
							end)
						end)
					end)
				end)
				return steps.operation
			end or nil } --: is(draft, mails.Draft)
			made.draft = draft
		end
		return made
	end

	-- The mails with these numbers, from `at` on.
	local function part(steps, own, numbers, at, told)
		--: is(steps, results.OperationSequence)
		--: is(own, Number)
		--: is(numbers, List(Number))
		--: is(at, Number)
		--: is(told, results.ResultCallback(results.ListPage(Mail)))
		--: returns()
		local now = {}
		--: is(now, List(Number))
		for i = at, math.min(at + PART - 1, #numbers) do now[#now + 1] = numbers[i] end
		mails_of(steps, own, now, told, function(found)
			told(results.success_with_list_page(found, at + PART <= #numbers and function(more)
				local others = results.create_operation_sequence()
				open_again(others, own, more, function() part(others, own, numbers, at + PART, more) end)
				return others.operation
			end or nil))
		end)
	end

	local function list_by(keys, told)
		--: is(keys, List(Json))
		--: is(told, results.ResultCallback(results.ListPage(Mail)))
		--: returns(Running)
		local steps = results.create_operation_sequence()
		open(steps, told, function(own)
			search(steps, keys, told, function(numbers) part(steps, own, numbers, 1, told) end)
		end)
		return steps.operation
	end

	-- The one of these that is the one, or nil.
	local function one_of(steps, own, numbers, is_it, told)
		--: is(steps, results.OperationSequence); is(own, Number); is(numbers, List(Number)); is(is_it, Function({ Mail }, { Boolean })); is(told, results.ResultCallback(Optional(Mail)))
		--: returns()
		mails_of(steps, own, numbers, told, function(all)
			for _, one in ipairs(all) do if is_it(one) then return told(results.success(one)) end end
			told(results.success(nil))
		end)
	end
	local around = surroundings
	local is_for = around and around.is_for or name:upper() == "INBOX" and "inbox" or "ordinary"
	local can_add = around ~= nil and around.add ~= nil
	return {
		name = name_for_people(name), is_for = is_for,
		list_mails = function(told) return list_by({ "ALL" }, told) end,
		find_one = function(key, told)
			local steps, validity, number = results.create_operation_sequence(), key:match("^(%d+)/(%d+)$")
			open(steps, told, function(own)
				-- With another validity, all numbers are others.
				if tonumber(validity or "") ~= own then return steps.set_current_operation(results.deliver_later(tools, told, results.success(nil))) end
				one_of(steps, own, { tonumber(number or "") or 0 }, function() return true end, told)
			end)
			return steps.operation
		end,
		find_one_by_message_id = function(message_id, told)
			local steps = results.create_operation_sequence()
			local function is_it(one)
				--: is(one, Mail)
				--: returns(Boolean)
				return one.reference ~= nil and one.reference.message_id == message_id
			end
			local function having(text, next_)
				--: is(text, String); is(next_, Function({ List(Number) }, {}))
				--: returns()
				search(steps, { object({ HEADER = object({ ["header-fld-name"] = "Message-ID", astring = text }) }) }, told, next_)
			end
			-- For a server that can't look for it.
			local function go_through(part)
				--: is(part, results.Result(results.ListPage(Mail)))
				if part.discriminator ~= "done" then return told(part) end
				for _, one in ipairs(part.value.items) do if is_it(one) then return told(results.success(one)) end end
				local more = part.value.list_more
				if more then steps.set_current_operation(more(go_through)) else told(results.success(nil)) end
			end
			--: is(go_through, results.ResultCallback(results.ListPage(Mail)))
			open(steps, told, function(own)
				having(message_id, function(numbers)
					if #numbers > 0 then return one_of(steps, own, numbers, is_it, told) end
					-- Nothing in it is in all that have one (RFC 9051, section 6.4.4). Stalwart finds none of these either.
					having("", function(any)
						if #any > 0 then return told(results.success(nil)) end
						steps.set_current_operation(list_by({ "ALL" }, go_through))
					end)
				end)
			end)
			return steps.operation
		end,
		find_items = function(conditions, told) return finding.search_mails(true, function(narrowed, hear)
			--: is(narrowed, finding.Narrowed)
			--: is(hear, results.ResultCallback(results.ListPage(Mail)))
			local keys = { "ALL" }
			--: is(keys, List(Json))
			local function add(key, value)
				--: is(key, String); is(value, Optional(Json))
				--: returns()
				if value then keys[#keys + 1] = object({ [key] = value }) end
			end
			for _, one in ipairs(narrowed.texts) do
				if one.where == "anywhere" then add("TEXT", one.text) elseif one.where == "text" then add("BODY", one.text) elseif one.where == "title" then add("SUBJECT", one.text)
				elseif one.where == "sender" then add("FROM", one.text)
				else add("OR", items({ object({ TO = one.text }), object({ OR = items({ object({ CC = one.text }), object({ BCC = one.text }) }) }) })) end
			end
			add("KEYWORD", narrowed.label)
			local since, before = narrowed.arrived_since_unix_seconds, narrowed.arrived_before_unix_seconds
			-- It knows only days, in the server's own time zone. Those of the days that are too many are left out later.
			if since then add("SINCE", message.day(since - 86400)) end
			if before then add("BEFORE", message.day(before + 2 * 86400)) end
			if narrowed.is_read ~= nil then keys[#keys + 1] = narrowed.is_read and "SEEN" or "UNSEEN" end
			return list_by(keys, hear)
		end, conditions, told) end,
		add_draft = can_add and is_for == "drafts" and function(mail, told)
			--: is(mail, mails.NewMail)
			--: is(told, results.ResultCallback(Mail))
			local steps = results.create_operation_sequence()
			add(steps, mail, nil, told, function(one) told(results.success(one)) end)
			return steps.operation
		end or nil,
		add_sent_mail = can_add and is_for == "sent" and function(copy, told)
			--: is(copy, mails.SentCopy)
			--: is(told, results.ResultCallback(Mail))
			local steps = results.create_operation_sequence()
			add(steps, copy.mail, copy.sent, told, function(one) told(results.success(one)) end)
			return steps.operation
		end or nil,
		rename = around and around.rename,
		remove_with_all_mails = around and around.remove,
		follow_new_mails = function(given)
			--: is(given, results.EventListener(Mail))
			local steps, is_over, follower = results.create_operation_sequence(), false, results.create_order_enforcing_listener(given)
			-- from: the number from which on mails are new, among those of `own`.
			local own, from, is_looking, is_again = nil, 0, false, false
			--: is(own, Optional(Number))
			local look
			-- Stalwart 0.15.5 never tells of a mail that came after the last command, but before it began with IDLE. So it's asked again: soon, and then rarely.
			local is_check = false
			local function check()
				if is_over then return end
				is_check = not is_looking
				look()
			end
			local function looked(has_new)
				--: is(has_new, Boolean)
				--: returns()
				tools.schedule(check, tools.now_ms() + (is_check and not has_new and RARELY_MS or SOON_MS))
				is_looking, is_check = false, false
				if is_again and not is_over then look() end
			end
			local function fail(result)
				--: is(result, results.ErrorResult)
				--: returns()
				if is_over then return end
				follower.on_interrupted(results.error_message_from_result(result))
				is_looking, is_check = false, false
				tools.schedule(function() if not is_over then look() end end, tools.now_ms() + AGAIN_MS)
			end
			look = function()
				--: returns()
				is_again = is_looking
				if is_looking then return end
				is_looking = true
				open(steps, fail, function(now)
					-- At first, and after the server has numbered all anew, nobody can say which ones are new: those from then on.
					local is_known, is_first = own == now, own == nil
					if not is_known then own, from = now, next_number or 1 end
					search(steps, { object({ UID = ("%d:*"):format(math.max(from, 1)) }) }, fail, function(numbers)
						--: is(numbers, List(Number))
						local fresh = {}
						--: is(fresh, List(Number))
						-- "n:*" gives the last mail, too, if it's before n.
						for i = #numbers, 1, -1 do if (numbers[i] or 0) >= from then fresh[#fresh + 1] = numbers[i] end end
						mails_of(steps, now, is_known and fresh or {}, fail, function(all)
							--: is(all, List(Mail))
							if is_over then return end
							from = math.max(from, (fresh[#fresh] or 0) + 1)
							follower.on_started({ can_have_missed_events = not is_known and not is_first })
							for _, one in ipairs(all) do if not is_over then follower.on_event(one) end end
							if not is_over then looked(#all > 0) end
						end)
					end)
				end)
			end
			local function hear(happening)
				--: is(happening, services.ServiceEvent)
				--: returns()
				if happening.discriminator == "disconnected" then follower.on_interrupted(happening.error_message)
				else look() end
			end
			followers[hear] = true
			kept.hold(true)
			look()
			return { cancel = function()
				is_over = true
				followers[hear] = nil
				tools.schedule(check, nil)
				steps.operation.cancel()
				if next(followers) == nil then kept.hold(false) end
			end }
		end,
	}, kept.close
end

local function account(options)
	--: is(options, AccountOptions)
	--: returns(mails.MailAccount, Function({}, {}))
	local tools = options.tools
	local kept = resting(tools, options.connect, options.close_after_ms or CLOSE_AFTER_MS, nil)
	local own = kept.connection
	--: Known = { mailbox = Mailbox, close = Function({ String }, {}), is_for = Purpose }
	local names, known, trash = weak_map(), {}, nil
	--: is(names, Map(Mailbox, String)); is(known, Map(String, Known)); is(trash, Optional(String))
	local M = {}

	local function known_names()
		--: returns(List(String))
		local all = {}
		--: is(all, List(String))
		for name in pairs(known) do all[#all + 1] = name end
		return all
	end
	local function forget(name, why)
		--: is(name, String)
		--: is(why, String)
		--: returns()
		local one = known[name]
		known[name] = nil
		if one then
			names[one.mailbox] = nil
			one.close(why)
		end
	end
	local GONE = "the mailbox no longer exists"
	local function add(from, given, fail, next_)
		--: is(from, mails.Person)
		--: is(given, ToAdd)
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ Added }, {}))
		--: returns(Running)
		local sent = given.sent
		local reference = sent and sent.reference
		local id = reference and reference.message_id or message.new_id(from, hash.hex_from_bytes(tools.random_bytes(16)))
		local bytes = message.write(given.mail, from, { unix_time = sent and sent.sent_at_unix_seconds or tools.now_unix_seconds(), message_id = id, shows_hidden = true })
		return imap.append(own, { mailbox = given.name, ["flag-list"] = sent and { "\\Seen" } or { "\\Draft", "\\Seen" }, ["date-time"] = nil, literal = bytes }, outcomes.create_response_callback(true, fail, function(answer)
			--: is(answer, imap.Append_result)
			local at = field(answer.said["resp-text-code"], "APPENDUID")
			next_({ message_id = id, validity = schema.number_from_json(field(at, "nz-number")), number = schema.number_from_json(field(at, "append-uid")) })
		end))
	end

	-- The name on the server, or nil if there can't be one.
	local function new_name(name)
		--: is(name, String)
		--: returns(Optional(String))
		if not name:find("%S") or name:find("%c") then return nil end
		return name_for_server(name)
	end
	local NO_NAME = results.failed("a mailbox can't have this name")

	-- The same as long as nothing is different, so that its connection stays.
	function M.mailbox(name, is_for)
		--: is(name, String)
		--: is(is_for, Purpose)
		--: returns(Mailbox)
		local before = known[name]
		if before and before.is_for == is_for then return before.mailbox end
		forget(name, GONE)
		local function remove(told)
			--: is(told, results.ResultCallback(Nothing))
			--: returns(Running)
			return imap.delete(own, { mailbox = name }, outcomes.create_response_callback(true, told, function()
				forget(name, GONE)
				told(results.success_without_value)
			end))
		end
		local function rename(to, told)
			--: is(to, String)
			--: is(told, results.ResultCallback(Mailbox))
			--: returns(Running)
			local encoded = new_name(to)
			if not encoded then return results.deliver_later(tools, told, NO_NAME) end
			local steps = results.create_operation_sequence()
			steps.set_current_operation(imap.rename(own, { mailbox = { name, encoded } }, outcomes.create_response_callback(true, told, function()
				forget(name, "the mailbox is now called " .. to)
				-- Those inside of it have other names now, too.
				M.list(steps, function(why) told({ discriminator = "unclear", error_message = "it was renamed, but can't be found: " .. results.error_message_from_result(why) }) end, function()
					local new = known[encoded]
					if new then told(results.success(new.mailbox)) else told({ discriminator = "unclear", error_message = "it was renamed, but the server doesn't show it" }) end
				end)
			end)))
			return steps.operation
		end
		local from = options.from
		local mailbox, close = mailbox_of({ tools = tools, connect = options.connect, name = name, close_after_ms = options.close_after_ms }, { is_for = is_for, name_of = function(other) return names[other] end, trash = function() return trash end,
			add = from and function(given, fail, next_) return add(from, given, fail, next_) end or nil, remove = is_for == "ordinary" and remove or nil, rename = is_for ~= "inbox" and rename or nil })
		names[mailbox], known[name] = name, { mailbox = mailbox, close = close, is_for = is_for }
		return mailbox
	end

	function M.list(steps, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ List(Mailbox) }, {}))
		--: returns()
		local function ask(returns, refused)
			--: is(returns, Optional(List(Json)))
			--: is(refused, Function({ services.CallOutcome }, {}))
			--: returns()
			steps.set_current_operation(imap.list(own, { ["list-select-opts"] = nil, mailbox = "", ["mbox-or-pat"] = "*", ["list-return-opts"] = returns and { RETURN = returns } or nil }, function(answer, outcome)
				if not answer then return refused(outcome) end
				local all, found, is_there = {}, {}, {}
				--: Found = { name = String, is_for = Purpose }
				--: is(all, List(Mailbox)); is(found, List(Found)); is(is_there, Set(String))
				trash = nil
				for _, one in ipairs(answer.data) do
					local about, flags = field(one, "LIST"), {}
					--: is(flags, Set(String))
					add_all(flags, field(about, "mbx-list-flags"))
					local name, is_for = text(field(about, "mailbox")), "ordinary"
					--: is(is_for, Purpose)
					for flag, purpose in pairs(PURPOSES) do if flags[flag] then is_for = purpose end end
					if name:upper() == "INBOX" then is_for = "inbox" end
					if is_for == "trash" then trash = name end
					if about and not flags["\\noselect"] and not flags["\\nonexistent"] then
						found[#found + 1], is_there[name] = { name = name, is_for = is_for }, true
					end
				end
				for _, name in ipairs(known_names()) do if not is_there[name] then forget(name, GONE) end end
				for i, one in ipairs(found) do all[i] = M.mailbox(one.name, one.is_for) end
				next_(all)
			end))
		end
		-- A server without RFC 6154 refuses that; others say what each is for only if they are asked.
		ask({ "SPECIAL-USE" }, function(first)
			if first.discriminator ~= "refused" then return fail(outcomes.error_result_from_outcome(first, false)) end
			ask(nil, function(outcome) fail(outcomes.error_result_from_outcome(outcome, false)) end)
		end)
	end

	return { list_mailboxes = function(told)
		--: is(told, results.ResultCallback(List(Mailbox)))
		local steps = results.create_operation_sequence()
		M.list(steps, told, function(all) told(results.success(all)) end)
		return steps.operation
	end, add_mailbox = function(name, told)
		--: is(name, String)
		--: is(told, results.ResultCallback(Mailbox))
		local encoded = new_name(name)
		if not encoded then return results.deliver_later(tools, told, NO_NAME) end
		return imap.create(own, { mailbox = encoded }, outcomes.create_response_callback(true, told, function() told(results.success(M.mailbox(encoded, "ordinary"))) end))
	end }, function()
		for _, name in ipairs(known_names()) do forget(name, "it was closed") end
		kept.close("it was closed")
	end
end

return { mailbox = function(options) return (mailbox_of(options, nil)) end, account = account }
