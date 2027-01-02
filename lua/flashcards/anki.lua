-- One deck of a running Anki (https://apps.ankiweb.net), by its add-on AnkiConnect (https://git.sr.ht/~foosoft/anki-connect), which has to be installed. With all decks that are inside of it, as Anki does.
-- Without it running, everything is "not now". When a card comes back is what Anki decides, with whatever rules are chosen there.
--
--   anki.open({ tools, connection, secret, name, note_type }) -> a deck.Deck
--     connection: of lua/services/anki_connect. secret: "apiKey" of the add-on, or nil if it has none. note_type: how Anki calls what new cards are made of; it has "Front" and "Back"
--
-- When it comes back is told to about a day, as Anki counts whole days from a certain hour. Cards of notes with other fields than "Front" and "Back" can be learned and removed, but not changed.
-- Anki can't be told to change something only if nobody else did: it's looked at right before.
local html_serializers = require("documents.html_serializer")
local anki_connect = require("services.anki_connect")
local decks = require("flashcards.deck")
local documents = require("documents.document")
local html = require("documents.html")
local nested_markup = require("documents.nested_markup")
local json = require("web.json")
local outcomes = require("services.results_from_responses")
local property = require("search.property")
local results = require("results")
local schema = require("net.json_schema")
local services = require("net.service")
local source = require("documents.source_mapped_document")

local M = {}

--: local Running = results.Operation
--: local Json = json.Json
--: local Card = decks.Card
--: Options = { html_serializer = html_serializers.HtmlSerializer, tools = results.EventLoop, connection = services.Connection, secret = Optional(String), name = String, note_type = String }
--: Entry = { info = Json, tags = List(String), is_due = Boolean, back = Optional(Number) }

local VERSION = 6
local FRONT, BACK = "Front", "Back"
local GRADES = { forgotten = 1, hard = 2, good = 3, easy = 4 } --: is(GRADES, Map(String, Number))
local DAY = 86400

local field = schema.get_field_from_json_object
local function numbers(all)
	--: is(all, List(Number))
	--: returns(Json)
	local items = {}
	--: is(items, List(Json))
	for i, one in ipairs(all) do items[i] = one end
	return { discriminator = "list", items = items }
end
local function object(fields)
	--: is(fields, schema.Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end
local function numbers_in(value)
	--: is(value, Optional(Json))
	--: returns(List(Number))
	local all = {}
	--: is(all, List(Number))
	for _, one in ipairs(schema.items_from_json(value) or {}) do all[#all + 1] = schema.number_from_json(one) end
	return all
end

local function blocks_of(text)
	--: is(text, String)
	--: returns(List(documents.DocumentBlock))
	local reading = source.create_parsed_document()
	html.add_page(reading, 1, text, false)
	return reading.blocks
end
-- The two fields of a note in Anki as HTML, or nil and why something of them would be lost.
local function serialize_flashcard_sides_as_html(html_serializer, question_blocks, answer_blocks)
	--: is(html_serializer, html_serializers.HtmlSerializer); is(question_blocks, List(documents.DocumentBlock)); is(answer_blocks, List(documents.DocumentBlock))
	--: returns(Optional(String), Optional(String), Optional(String))
	local function serialize_side_as_html(blocks)
		--: is(blocks, List(documents.DocumentBlock))
		--: returns(String, Optional(String))
		local html_text, data_loss_message = nested_markup.serialize_and_return_first_data_loss(function(report_data_loss) return html_serializer.serialize_document_blocks_as_html(blocks, report_data_loss, 1) end)
		return (html_text:gsub("%s+$", "")), data_loss_message
	end
	local front, front_data_loss = serialize_side_as_html(question_blocks)
	local back, back_data_loss = serialize_side_as_html(answer_blocks)
	local data_loss_message = front_data_loss or back_data_loss
	if data_loss_message then return nil, nil, data_loss_message end
	return front, back, nil
end
local function in_quotes(text)
	--: is(text, String)
	--: returns(String)
	return '"' .. text:gsub('[\\"*_]', "\\%0") .. '"'
end

function M.open(options)
	--: is(options, Options)
	--: returns(decks.Deck)
	local tools, connection = options.tools, options.connection

	local function ask(steps, action, params, is_change, fail, next_)
		--: is(steps, results.OperationSequence); is(action, String); is(params, schema.Fields); is(is_change, Boolean); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ Optional(Json) }, {}))
		--: returns()
		if steps.is_canceled() then return fail({ discriminator = "stopped" }) end
		steps.set_current_operation(anki_connect.ask(connection, { body = { action = action, version = VERSION, key = options.secret, params = params } }, outcomes.create_response_callback(is_change, fail, function(answer)
			if answer.error then return fail(results.failed(answer.error)) end
			next_(answer.result)
		end)))
	end

	-- What there is to say about these, in this order. Those that are gone meanwhile aren't in it.
	local function look_at(steps, ids, fail, next_)
		--: is(steps, results.OperationSequence); is(ids, List(Number)); is(fail, Function({ results.ErrorResult }, {})); is(next_, Function({ List(Entry) }, {}))
		--: returns()
		if #ids == 0 then return next_({}) end
		ask(steps, "cardsInfo", { cards = numbers(ids) }, false, fail, function(infos)
			local all, notes = {}, {}
			--: is(all, List(Entry)); is(notes, List(Number))
			for _, one in ipairs(schema.items_from_json(infos) or {}) do
				local note = schema.number_from_json(field(one, "note"))
				if note then all[#all + 1], notes[#notes + 1] = { info = one, tags = {}, is_due = false, back = nil }, note end
			end
			ask(steps, "notesInfo", { notes = numbers(notes) }, false, fail, function(found)
				local tags = {}
				--: is(tags, Map(Number, List(String)))
				for _, one in ipairs(schema.items_from_json(found) or {}) do
					local id, own = schema.number_from_json(field(one, "noteId")), {}
					--: is(own, List(String))
					for i, tag in ipairs(schema.items_from_json(field(one, "tags")) or {}) do own[i] = schema.text_from_json(tag) or "" end
					if id then tags[id] = own end
				end
				ask(steps, "findCards", { query = "deck:" .. in_quotes(options.name) .. " (is:due OR is:new) -is:suspended -is:buried" }, false, fail, function(waiting)
					local due = {}
					--: is(due, Set(Number))
					for _, id in ipairs(numbers_in(waiting)) do due[id] = true end
					ask(steps, "getReviewsOfCards", { cards = numbers(ids) }, false, fail, function(reviews)
						for i, one in ipairs(all) do
							local id = schema.number_from_json(field(one.info, "cardId")) or 0
							one.tags, one.is_due = tags[notes[i] or 0] or {}, due[id] or false
							local list = schema.items_from_json(field(reviews, ("%d"):format(id))) or {}
							local last = list[#list]
							local at, length = schema.number_from_json(field(last, "id")), schema.number_from_json(field(last, "ivl"))
							-- Days, or seconds as a negative number.
							if at and length then one.back = math.floor(at / 1000) + (length < 0 and -length or length * DAY) end
						end
						next_(all)
					end)
				end)
			end)
		end)
	end

	-- Another one if anybody has done something to it.
	local function state_of(entry)
		--: is(entry, Entry)
		--: returns(String)
		local all = {}
		--: is(all, List(String))
		for i, name in ipairs({ "fields", "due", "reps", "queue", "mod" }) do
			local own = field(entry.info, name)
			all[i] = own ~= nil and json.serialize(own) or ""
		end
		return table.concat(all, "\n") .. "\n" .. table.concat(entry.tags, " ")
	end

	local ids = weak_map()
	--: is(ids, Map(Card, Number))
	local function make(entry)
		--: is(entry, Entry)
		--: returns(Card)
		local info, state = entry.info, state_of(entry)
		local id, note = schema.number_from_json(field(info, "cardId")) or 0, schema.number_from_json(field(info, "note")) or 0
		local own_properties = {}
		--: is(own_properties, List(property.Property))
		for i, tag in ipairs(entry.tags) do own_properties[i] = property.create_tag_property(tag) end
		local answer = schema.text_from_json(field(info, "answer")) or ""
		-- Anki shows the question once more above it.
		answer = answer:match("<hr id=[\"']?answer[\"']?>(.*)$") or answer
		-- next_: once it's sure that it's still as it was told.
		local function unless_changed(steps, told, next_)
			--: is(steps, results.OperationSequence); is(told, results.ResultCallback(T)); is(next_, Function({}, {}))
			--: returns()
			look_at(steps, { id }, told, function(now)
				local there = now[1]
				if not there then return told(results.failed("it no longer exists")) end
				if state_of(there) ~= state then return told(results.failed("it has changed since it was loaded")) end
				next_()
			end)
		end
		local function tell_now(steps, told)
			--: is(steps, results.OperationSequence); is(told, results.ResultCallback(Card))
			--: returns()
			look_at(steps, { id }, function(trouble) told({ discriminator = "unclear", error_message = "it was done, but then an error occurred: " .. results.error_message_from_result(trouble) }) end, function(now)
				local there = now[1]
				if there then told(results.success(make(there))) else told({ discriminator = "unclear", error_message = "it was done, but it no longer exists" }) end
			end)
		end
		local own = { question = blocks_of(schema.text_from_json(field(info, "question")) or ""), answer = blocks_of(answer), properties = own_properties, comes_back_at_unix_seconds = entry.back, is_due = entry.is_due, is_same_as = function(other) return ids[other] == id end, read_note = nil, change = nil,
		grade = function(how, told)
			local steps = results.create_operation_sequence()
			unless_changed(steps, told, function()
				ask(steps, "answerCards", { answers = { discriminator = "list", items = { object({ cardId = id, ease = GRADES[how] or 1 }) } } }, true, told, function(done)
					if (schema.items_from_json(done) or {})[1] ~= true then return told(results.failed("it no longer exists")) end
					tell_now(steps, told)
				end)
			end)
			return steps.operation
		end, remove = function(told)
			local steps = results.create_operation_sequence()
			unless_changed(steps, told, function() ask(steps, "deleteNotes", { notes = numbers({ note }) }, true, told, function() told(results.success_without_value) end) end)
			return steps.operation
		end } --: is(own, Card)
		local fields = field(info, "fields")
		if field(fields, FRONT) and field(fields, BACK) then
			own.change = function(text, told)
				local steps = results.create_operation_sequence()
				local front, back, data_loss_message = serialize_flashcard_sides_as_html(options.html_serializer, text.question, text.answer)
				if not front or not back then return results.deliver_later(tools, told, results.failed(data_loss_message or "")) end
				-- The second card of a note asks for the front.
				if schema.number_from_json(field(info, "ord")) == 1 then front, back = back, front end
				unless_changed(steps, told, function()
					ask(steps, "updateNoteFields", { note = object({ id = note, fields = object({ [FRONT] = front, [BACK] = back }) }) }, true, told, function() tell_now(steps, told) end)
				end)
				return steps.operation
			end
		end
		ids[own] = id
		return own
	end

	local function list(query, told)
		--: is(query, String); is(told, results.ResultCallback(List(Card)))
		--: returns(Running)
		local steps = results.create_operation_sequence()
		ask(steps, "findCards", { query = "deck:" .. in_quotes(options.name) .. query }, false, told, function(found)
			look_at(steps, numbers_in(found), told, function(entries)
				local all = {}
				--: is(all, List(Card))
				for i, one in ipairs(entries) do all[i] = make(one) end
				told(results.success(all))
			end)
		end)
		return steps.operation
	end

	return { name = options.name, find_items = function(wanted, told)
		return list("", function(listed)
			--: is(listed, results.Result(List(Card)))
			if listed.discriminator ~= "done" then return told(listed) end
			told(results.success_with_list_page(decks.list_flashcards_matching_conditions(listed.value, wanted), nil))
		end)
	end, list_due = function(told)
		return list(" (is:due OR is:new) -is:suspended -is:buried", function(listed)
			--: is(listed, results.Result(List(Card)))
			if listed.discriminator ~= "done" then return told(listed) end
			-- Those that wait come before new ones, the longest first.
			local all = listed.value
			local at = {}
			--: is(at, Map(Card, Number))
			for i, one in ipairs(all) do at[one] = (one.comes_back_at_unix_seconds or math.huge) == math.huge and 1e15 + i or one.comes_back_at_unix_seconds end
			table.sort(all, function(a, b) return (at[a] or 0) < (at[b] or 0) end)
			told(results.success(all))
		end)
	end, add_flashcard = function(card, told)
		local steps, tags = results.create_operation_sequence(), {}
		--: is(tags, List(Json))
		for _, one in ipairs(card.properties) do
			if one.name ~= property.names.tag or one.discriminator ~= "text" then return results.deliver_later(tools, told, results.failed("cards in Anki can only have tags, not the property " .. one.name)) end
			if one.text:find("%s") or one.text == "" then return results.deliver_later(tools, told, results.failed(("%q can't be a tag in Anki: it has a space"):format(one.text))) end
			tags[#tags + 1] = one.text
		end
		local front, back, data_loss_message = serialize_flashcard_sides_as_html(options.html_serializer, card.question, card.answer)
		if not front or not back then return results.deliver_later(tools, told, results.failed(data_loss_message or "")) end
		local wanted = object({ deckName = options.name, modelName = options.note_type, fields = object({ [FRONT] = front, [BACK] = back }), tags = { discriminator = "list", items = tags } })
		ask(steps, "createDeck", { deck = options.name }, true, told, function()
			ask(steps, "addNote", { note = wanted }, true, told, function(added)
				local note = schema.number_from_json(added)
				if not note then return told({ discriminator = "unclear", error_message = "Anki didn't confirm the change" }) end
				local function lost(trouble)
					--: is(trouble, results.ErrorResult)
					--: returns()
					told({ discriminator = "unclear", error_message = "it was added, but then an error occurred: " .. results.error_message_from_result(trouble) })
				end
				ask(steps, "findCards", { query = ("nid:%d"):format(note) }, false, lost, function(found)
					look_at(steps, { numbers_in(found)[1] }, lost, function(entries)
						local first = entries[1]
						if first then told(results.success(make(first))) else told({ discriminator = "unclear", error_message = "it was added, but no longer exists" }) end
					end)
				end)
			end)
		end)
		return steps.operation
	end }
end

return M
