-- Invitations as they go by mail (iTIP and iMIP, RFC 5546 and RFC 6047): out of a calendar, and from a mail into one.
--
--   invitations.of(options) -> Invitations. options: calendars.icalendar_calendar's, and sender: a mail.MailSender
--     read(content, told): what is in a mail.MailContent. Lost is what is there as an invitation, but can't be understood. Each:
--       is: "invited": answer(answer, told): it's put into the calendar with this answer, and the organizer gets it by mail. Series: for all times
--         "canceled": accept(told): it's marked as canceled in the calendar
--         "answered": guest says so. accept(told): it's put down in the calendar
--       event: what the mail says, which isn't in the calendar yet
--     invite(event, told): sends it to all its guests, also once it was changed or canceled. Told is who couldn't be reached. Of what repeats, it sends all times
-- They fail if the calendar has a newer version, or if it's not there. Nobody checks that a mail is from whom it says.
-- The mail is sent once the calendar has it. If that fails, it's "unclear" and says so: the calendar isn't changed back.
local calendars = require("calendars.calendar")
local card = require("icalendar_vcard.card")
local content_lines = require("net.content_lines")
local fields = require("icalendar_vcard.fields")
local kept = require("calendars.icalendar_calendar")
local mails = require("mail.mail")
local results = require("results")
--: local schema = require("net.json_schema")

local M = {}

--: local Running = results.Operation
--: local Event = calendars.Event
--: local Component = schema.Fields
local Invited = {} --: is_interface(Invited)
Invited.discriminator = {} --: is_interface_field(Invited.discriminator, "invited")
Invited.event = {} --: is_interface_field(Invited.event, Event)
function Invited.answer(invitation_answer, on_invited_answer_result)
	--: is(invitation_answer, calendars.Answer)
	--: is(on_invited_answer_result, results.ResultCallback(Event))
	--: returns(Running)
end
local EventCancellation = {} --: is_interface(EventCancellation)
EventCancellation.discriminator = {} --: is_interface_field(EventCancellation.discriminator, "canceled")
EventCancellation.event = {} --: is_interface_field(EventCancellation.event, Event)
function EventCancellation.accept(on_event_cancellation_accept_result)
	--: is(on_event_cancellation_accept_result, results.ResultCallback(Event))
	--: returns(Running)
end
local Answered = {} --: is_interface(Answered)
Answered.discriminator = {} --: is_interface_field(Answered.discriminator, "answered")
Answered.event = {} --: is_interface_field(Answered.event, Event)
Answered.guest = {} --: is_interface_field(Answered.guest, calendars.Guest)
function Answered.accept(on_answered_accept_result)
	--: is(on_answered_accept_result, results.ResultCallback(Event))
	--: returns(Running)
end
--: Invitation = OneOf(Invited, EventCancellation, Answered)
local Invitations = {} --: is_interface(Invitations)
function Invitations.read(received_mail_content, on_invitations_read_result)
	--: is(received_mail_content, mails.MailContent)
	--: is(on_invitations_read_result, results.ResultCallback(results.WithDataLosses(List(Invitation))))
	--: returns(Running)
end
function Invitations.invite(invited_calendar_event, on_invitations_invite_result)
	--: is(invited_calendar_event, Event)
	--: is(on_invitations_invite_result, results.ResultCallback(List(mails.FailedRecipient)))
	--: returns(Running)
end

local VERBS = { comes = "Accepted", ["doesn't come"] = "Declined", ["may come"] = "Tentative", ["hasn't answered"] = "Not decided" }
--: is(VERBS, Map(String, String))

local function whole_of(format, text)
	--: is(format, content_lines.ContentLineFormat)
	--: is(text, String)
	--: returns(Optional(Component))
	return fields.parse_calendar_or_card_text(format, text)
end
local function id_of(event)
	--: is(event, Component)
	--: returns(String)
	return fields.text(event, "RECURRENCE-ID")
end

function M.of(options, sender)
	--: is(options, kept.Options)
	--: is(sender, mails.MailSender)
	--: returns(Invitations)
	local cards, format, own = options.card_store, options.format, kept.create_with_event_lookup(options)
	local mine = {}
	--: is(mine, Set(String))
	for _, one in ipairs(options.my_addresses) do mine[one:lower()] = true end

	local function text_of(whole)
		--: is(whole, Component)
		--: returns(String)
		return fields.serialize_calendar_or_card_component(format, whole, "VCALENDAR")
	end
	-- The card with this event, and what is in it; nil: there is none.
	local function find(steps, uid, fail, next_)
		--: is(steps, results.OperationSequence)
		--: is(uid, String)
		--: is(fail, Function({ results.ErrorResult }, {}))
		--: is(next_, Function({ Optional(card.Card), Component }, {}))
		--: returns()
		steps.set_current_operation(cards.list({ component = "VEVENT", from_unix_seconds = nil, before_unix_seconds = nil }, function(listed)
			if listed.discriminator ~= "done" then return fail(listed) end
			for _, one in ipairs(listed.value) do
				local whole = whole_of(format, one.text)
				local event = whole and fields.list_components(whole, "VEVENT")[1]
				if whole and event and fields.text(event, "UID") == uid then return next_(one, whole) end
			end
			next_(nil, {})
		end))
	end

	local function send(method, whole, to, subject, text, told)
		--: is(method, String)
		--: is(whole, Component)
		--: is(to, List(mails.Person))
		--: is(subject, String)
		--: is(text, String)
		--: is(told, results.ResultCallback(mails.SentMail))
		--: returns(Running)
		local message = fields.copy(whole)
		fields.set_property(message, "METHOD", fields.property(method, nil))
		local events = fields.list_components(message, "VEVENT")
		-- When somebody wants to be reminded is nobody else's business.
		for _, one in ipairs(events) do fields.put_inner(one, "VALARM", {}) end
		fields.put_inner(message, "VEVENT", events)
		return sender.send_mail({ recipients = to, copy_recipients = {}, hidden_recipients = {}, subject = subject, text = text, replies_to = nil,
			attachments = { { name = "invite.ics", content_type = "text/calendar; method=" .. method .. "; charset=utf-8", content = text_of(message) } } }, told)
	end

	-- What came, put into what is there: whole times over each other, unless what is there is newer.
	local function merged(there, came)
		--: is(there, Component)
		--: is(came, Component)
		--: returns(Optional(Component))
		local whole, events = fields.copy(there), {}
		--: is(events, List(Component))
		local new = fields.list_components(came, "VEVENT")
		for i, one in ipairs(fields.list_components(there, "VEVENT")) do
			events[i] = one
			for _, other in ipairs(new) do
				if id_of(one) == id_of(other) and (tonumber(fields.text(one, "SEQUENCE")) or 0) > (tonumber(fields.text(other, "SEQUENCE")) or 0) then return nil end
			end
		end
		local first = new[1]
		-- All of it anew.
		if first and id_of(first) == "" then events = {} end
		for _, other in ipairs(new) do
			local at = #events + 1
			for i, one in ipairs(events) do if id_of(one) == id_of(other) then at = i end end
			events[at] = other
		end
		fields.put_inner(whole, "VEVENT", events)
		if #fields.list_components(came, "VTIMEZONE") > 0 then fields.put_inner(whole, "VTIMEZONE", fields.list_components(came, "VTIMEZONE")) end
		return whole
	end

	local function invited(came, uid, event)
		--: is(came, Component)
		--: is(uid, String)
		--: is(event, Event)
		--: returns(Function({ calendars.Answer, results.ResultCallback(Event) }, { Running }))
		return function(answer, told)
			--: is(answer, calendars.Answer)
			--: is(told, results.ResultCallback(Event))
			local steps, new = results.create_operation_sequence(), fields.copy(came)
			fields.set_property(new, "METHOD", nil)
			local events = fields.list_components(new, "VEVENT")
			for _, one in ipairs(events) do kept.set_answer(one, answer, mine) end
			fields.put_inner(new, "VEVENT", events)
			local organizer = event.organizer
			local function written(result)
				--: is(result, results.Result(card.Card))
				if result.discriminator ~= "done" then return told(result) end
				local there = own.event_of(result.value, nil)
				if not there then return told({ discriminator = "unclear", error_message = "it was written, but can't be read back" }) end
				if not organizer then return told(results.success(there)) end
				-- Only what one says oneself (RFC 5546, section 3.2.3).
				local reply = fields.copy(new)
				local said = fields.list_components(reply, "VEVENT")
				for _, one in ipairs(said) do
					local me = {}
					--: is(me, List(fields.Property))
					for _, guest in ipairs(fields.list_properties(one, "ATTENDEE")) do if mine[fields.plain(guest.value):lower():gsub("^mailto:", "")] then me[#me + 1] = guest end end
					fields.put_all(one, "ATTENDEE", me)
				end
				fields.put_inner(reply, "VEVENT", said)
				local subject = (VERBS[answer] or "") .. ": " .. event.title
				steps.set_current_operation(send("REPLY", reply, { { name = organizer.name, address = organizer.address } }, subject, subject, function(sent)
					local why = sent.discriminator == "done" and (sent.value.not_sent_to[1] or { error_message = "" }).error_message or sent.discriminator ~= "done" and results.error_message_from_result(sent) or ""
					if why ~= "" then told({ discriminator = "unclear", error_message = "it's in the calendar, but the answer may not have been sent: " .. why }) else told(results.success(there)) end
				end))
			end
			--: is(written, results.ResultCallback(card.Card))
			find(steps, uid, told, function(there, before)
				if not there then
					local add = cards.add_card
					if not add then return told(results.failed("the calendar can only be read")) end
					return steps.set_current_operation(add({ uid = uid, text = text_of(new) }, written))
				end
				local replace, whole = there.replace, merged(before, new)
				if not whole then return told(results.failed("the calendar has a newer version")) end
				if not replace then return told(results.failed("the calendar can only be read")) end
				steps.set_current_operation(replace(text_of(whole), written))
			end)
			return steps.operation
		end
	end

	-- Changes each event in the calendar that one in the mail is about.
	local function accepting(came, uid, edit)
		--: is(came, Component)
		--: is(uid, String)
		--: is(edit, Function({ Component, Component }, {}))
		--: returns(Function({ results.ResultCallback(Event) }, { Running }))
		return function(told)
			--: is(told, results.ResultCallback(Event))
			local steps = results.create_operation_sequence()
			find(steps, uid, told, function(there, whole)
				local replace = there and there.replace
				if not there then return told(results.failed("it isn't in the calendar")) end
				if not replace then return told(results.failed("the calendar can only be read")) end
				local events = fields.list_components(whole, "VEVENT")
				for _, other in ipairs(fields.list_components(came, "VEVENT")) do
					local target
					for _, one in ipairs(events) do if id_of(one) == id_of(other) then target = one end end
					if not target then
						-- One time that so far is only one of all.
						local master = events[1]
						if not master or id_of(master) ~= "" or not fields.find_property(other, "DTSTART") then return told(results.failed("the calendar has no such time")) end
						target = fields.copy(master)
						for _, name in ipairs({ "RRULE", "RDATE", "EXDATE" }) do fields.set_property(target, name, nil) end
						for _, name in ipairs({ "RECURRENCE-ID", "DTSTART", "DTEND", "DURATION" }) do fields.set_property(target, name, fields.find_property(other, name)) end
						events[#events + 1] = target
					end
					if (tonumber(fields.text(target, "SEQUENCE")) or 0) > (tonumber(fields.text(other, "SEQUENCE")) or 0) then return told(results.failed("the calendar has a newer version")) end
					edit(target, other)
				end
				fields.put_inner(whole, "VEVENT", events)
				steps.set_current_operation(replace(text_of(whole), function(result)
					if result.discriminator ~= "done" then return told(result) end
					local event = own.event_of(result.value, nil)
					if event then told(results.success(event)) else told({ discriminator = "unclear", error_message = "it was written, but can't be read back" }) end
				end))
			end)
			return steps.operation
		end
	end

	return { read = function(content, told)
		local all, losses, known = {}, {}, {}
		--: is(all, List(Invitation)); is(losses, List(results.DataLoss)); is(known, Set(String))
		local function take(one, text)
			--: is(one, mails.Attachment)
			--: is(text, String)
			--: returns()
			local whole = whole_of(format, text)
			local first = whole and fields.list_components(whole, "VEVENT")[1]
			local event = own.event_of({ key = "", text = text }, nil)
			if whole and first and event then
				local method, uid = fields.text(whole, "METHOD"):upper(), fields.text(first, "UID")
				-- Many mails have it twice, as a part and as a file.
				local key = method .. uid .. id_of(first)
				if known[key] or uid == "" then return end
				known[key] = true
				if method == "REQUEST" then all[#all + 1] = { discriminator = "invited", event = event, answer = invited(whole, uid, event) }
				elseif method == "CANCEL" then
					all[#all + 1] = { discriminator = "canceled", event = event, accept = accepting(whole, uid, function(target, other)
						fields.set_property(target, "STATUS", fields.property("CANCELLED", nil))
						fields.set_property(target, "SEQUENCE", fields.find_property(other, "SEQUENCE"))
					end) }
				elseif method == "REPLY" then
					local guest = event.guests[1]
					if guest then
						all[#all + 1] = { discriminator = "answered", event = event, guest = guest, accept = accepting(whole, uid, function(target) kept.set_answer(target, guest.answer, { [guest.address:lower()] = true }) end) }
					end
				end
			else losses[#losses + 1] = { lost_item_description = one.name ~= "" and one.name or "an invitation", reason = "there is no event in it" } end
		end
		local wanted = {}
		--: is(wanted, List(mails.Attachment))
		for _, one in ipairs(content.attachments) do if one.content_type == "text/calendar" or one.content_type == "application/ics" then wanted[#wanted + 1] = one end end
		if #wanted == 0 then return results.deliver_later(options.dependencies, told, results.success_with_data_losses(all, losses)) end
		local steps = results.create_operation_sequence()
		local function read_from(i)
			--: is(i, Number)
			--: returns()
			local one = wanted[i]
			if not one then return told(results.success_with_data_losses(all, losses)) end
			steps.set_current_operation(one.read(function(got)
				if got.discriminator ~= "done" then return told(got) end
				take(one, got.value)
				read_from(i + 1)
			end))
		end
		read_from(1)
		return steps.operation
	end, invite = function(event, told)
		local to = {}
		--: is(to, List(mails.Person))

		for _, one in ipairs(event.guests) do if not one.is_me then to[#to + 1] = { name = one.name, address = one.address } end end
		local whole = whole_of(format, event.icalendar or "")
		if #to == 0 or not whole then
			local trouble = results.failed(#to == 0 and "nobody is invited" or "it isn't kept as something that can be sent")
			return results.deliver_later(options.dependencies, told, trouble)
		end
		if event.is_canceled then
			-- Of what repeats, maybe only some times.
			local events = {}
			--: is(events, List(Component))
			for _, one in ipairs(fields.list_components(whole, "VEVENT")) do if fields.text(one, "STATUS"):upper() == "CANCELLED" then events[#events + 1] = one end end
			fields.put_inner(whole, "VEVENT", events)
		end
		return send(event.is_canceled and "CANCEL"
 or "REQUEST", whole, to, (event.is_canceled and "Canceled: " or "Invitation: ") .. event.title, event.title .. "\n" .. event.place .. "\n" .. event.notes, function(sent)
			if sent.discriminator == "done" then told(results.success(sent.value.not_sent_to)) else told(sent) end
		end)
	end }
end

M.Invited, M.EventCancellation, M.Answered, M.Invitations = Invited, EventCancellation, Answered, Invitations
M.invitations_interface_function_effects = {
	[EventCancellation.accept] = { is_safe_to_repeat = true },
	[Answered.accept] = { is_safe_to_repeat = true },
	[Invitations.read] = { changes_nothing_observable = true },
}
--: is(M.invitations_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

return M
