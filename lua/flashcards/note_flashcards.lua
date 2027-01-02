-- Cards that are written in notes, as the plugin Spaced Repetition of Obsidian reads them (https://github.com/st3v3nmw/obsidian-spaced-repetition). Any notes.notebook does, if its notes are Markdown.
--
--   in_notes.open({ markdown_parser, markdown_serializer, tools, clock, notebook, tag, rules }) -> a deck.Deck
--     tag: the notes that have it, or one below it such as "flashcards/french", have cards; "flashcards" is what the plugin looks for. New cards are written into the note that is called as it
--     rules: in_notes.RULES are those that the plugin has at first
--
--   question::answer      one card
--   question:::answer     two, one each way
--   some lines, "?" alone in one, some lines, until an empty one; "??": two, one each way
--   a text with ==something== marked: one for each of these, which asks for it
-- When they come back stands in a comment behind it, one part for each of its cards: <!--SR:!2026-12-28,3,250-->. That is a day, how many days it was since the last time, and how easy it is.
-- How long it takes is what the plugin's own rule says (its "SM-2-OSR"), but for the days that it moves a card so that not too many come at once, and how easy others in the same note are.
-- Cards that the plugin keeps by its other rule, "FSRS", and those that are put aside are told, but can't be graded. Not known: other signs than these, which one can choose there, and marks with hints.
local markdown_interfaces = require("documents.markdown_interfaces")
local day_names = require("notes.day_names")
local days = require("times.days")
local decks = require("flashcards.deck")
local documents = require("documents.document")
local markdown = require("documents.markdown")
local nested_markup = require("documents.nested_markup")
local notebooks = require("notes.notebook")
local noted = require("notes.markdown")
local obsidian = require("notes.obsidian")
local property = require("search.property")
local results = require("results")

local M = {}

--: local Running = results.Operation
--: local Card = decks.Card
--: Rules = { ease_of_new_percent = Number, easy_bonus_factor = Number, forgetting_factor = Number, longest_days = Number }
-- markdown_parser, markdown_serializer: For the syntax M.FLASHCARD_MARKDOWN_SYNTAX.
--: Options = { markdown_parser = markdown_interfaces.MarkdownParser, markdown_serializer = markdown_interfaces.MarkdownSerializer, tools = results.EventLoop, clock = day_names.Clock, notebook = notebooks.Notebook, tag = String, rules = Rules }
--: extends(Options, markdown_interfaces.MarkdownParserAndSerializer)
-- day: nil: it was never asked. why_not: why it can't be graded here
--: Schedule = { written = String, day = Optional(days.Day), length_days = Number, ease_percent = Number, why_not = Optional(String) }
--: Side = { question = String, answer = String }
-- from_source, to_source: all lines of it, with the comment. comment_from: where the comment is, or belongs
--: Asked = { sides = List(Side), schedules = List(Schedule), from_source = Number, to_source = Number, comment_from = Number, has_comment = Boolean }

M.RULES = { ease_of_new_percent = 250, easy_bonus_factor = 1.3, forgetting_factor = 0.5, longest_days = 36525 } --: is(M.RULES, Rules)

local NEW = "2000-01-01"
local LOWEST_EASE = 130
local CHANGED = "it has changed since it was loaded"
M.FLASHCARD_MARKDOWN_SYNTAX = noted.create_syntax_rules({}, { noted.wikilink, noted.highlight("==") }, obsidian.OWN, false)

local function schedules_in(comment)
	--: is(comment, String)
	--: returns(List(Schedule))
	local all = {}
	--: is(all, List(Schedule))
	for written in comment:gmatch("!([^!]+)") do
		written = written:match("^%s*(.-)%s*$") or written
		local own = { written = written, day = nil, length_days = 0, ease_percent = 0, why_not = nil } --: is(own, Schedule)
		local year, month, day, length, ease, rest = written:match("^(%d%d%d%d)%-(%d%d)%-(%d%d),([%d.]+),(%d+)(.*)$")
		if rest == "" and year and month and day then
			own.length_days, own.ease_percent = tonumber(length) or 0, tonumber(ease) or 0
			if written:sub(1, #NEW) ~= NEW then own.day = { year = tonumber(year) or 0, month = tonumber(month) or 0, day = tonumber(day) or 0 } end
		elseif rest == ",suspended" then own.why_not = "it's suspended"
		else own.why_not = "it's scheduled in a format that isn't supported" end
		all[#all + 1] = own
	end
	return all
end

-- Where the sign is, outside of `code`.
local function sign_in(line, sign)
	--: is(line, String); is(sign, String)
	--: returns(Optional(Number))
	local at = line:find(sign, 1, true)
	if not at then return nil end
	local _, before = line:sub(1, at - 1):gsub("`", "")
	local _, behind = line:sub(at + #sign):gsub("`", "")
	if before % 2 == 1 and behind % 2 == 1 then return nil end
	return at
end

local function marked_sides(text)
	--: is(text, String)
	--: returns(List(Side))
	local sides = {}
	--: is(sides, List(Side))
	local _, count = text:gsub("==[^=\n]+==", "")
	for wanted = 1, count do
		local at = 0
		local question = text:gsub("==([^=\n]+)==", function(inner)
			at = at + 1
			return at == wanted and "\\[...\\]" or tostring(inner)
		end)
		sides[wanted] = { question = question, answer = text }
	end
	return sides
end

local function asked_in(content)
	--: is(content, String)
	--: returns(List(Asked))
	local all, lines, at = {}, {}, 0
	--: is(all, List(Asked)); is(lines, List({ text = String, from_source = Number }))
	for line in (content .. "\n"):gmatch("([^\n]*)\n") do
		lines[#lines + 1] = { text = line:gsub("\r$", ""), from_source = at }
		at = at + #line + 1
	end
	local i = 1
	-- What is said about the note itself has none.
	if lines[1] and lines[1].text == "---" then
		i = 2
		while lines[i] and lines[i].text ~= "---" do i = i + 1 end
		i = i + 1
	end
	local first, sign, sign_at = nil, nil, 0
	--: is(first, Optional(Number)); is(sign, Optional(String))
	local function text_of(from, to)
		--: is(from, Number); is(to, Number)
		--: returns(String)
		local own = {}
		--: is(own, List(String))
		for k = from, to do
			local line = lines[k]
			if line then own[#own + 1] = line.text end
		end
		return table.concat(own, "\n")
	end
	-- The card is in these lines; a comment may come behind it.
	local function take(from, to, sides)
		--: is(from, Number); is(to, Number); is(sides, List(Side))
		--: returns(Number)
		local last, start, next_ = lines[to], lines[from], lines[to + 1]
		if not last or not start or #sides == 0 then return to end
		local ends = last.from_source + #last.text
		local own = { sides = sides, schedules = {}, from_source = start.from_source, to_source = ends, comment_from = ends, has_comment = false } --: is(own, Asked)
		local comment = next_ and next_.text:match("^<!%-%-SR:(.-)%-%->%s*$")
		if next_ and comment then own.schedules, own.comment_from, own.to_source, own.has_comment = schedules_in(comment), next_.from_source, next_.from_source + #next_.text, true end
		all[#all + 1] = own
		return comment and to + 1 or to
	end
	-- The lines until this one are over.
	local function finish(last)
		--: is(last, Number)
		--: returns()
		local from, own_sign = first, sign
		first, sign = nil, nil
		if not from then return end
		local comment = lines[last]
		local has_comment = comment ~= nil and comment.text:find("^<!%-%-SR:") ~= nil
		local stop = has_comment and last - 1 or last
		if own_sign then
			local question, answer = text_of(from, sign_at - 1), text_of(sign_at + 1, stop)
			if not answer:find("%S") or not question:find("%S") then return end
			local sides = { { question = question, answer = answer } }
			--: is(sides, List(Side))
			if own_sign == "??" then sides[2] = { question = answer, answer = question } end
			take(from, stop, sides)
		else take(from, stop, marked_sides(text_of(from, stop))) end
	end
	while i <= #lines do
		local line = lines[i] or { text = "", from_source = 0 }
		local trimmed = line.text:match("^%s*(.-)%s*$") or ""
		if trimmed == "" then finish(i - 1)
		elseif line.text:find("^<!%-%-") and not line.text:find("^<!%-%-SR:") then
			while i < #lines and not (lines[i] or line).text:find("-->", 1, true) do i = i + 1 end
		elseif line.text:find("^```") or line.text:find("^~~~") then
			first = first or i
			local fence = line.text:match("^`+") or line.text:match("^~+") or "```"
			i = i + 1
			while i < #lines and (lines[i] or line).text:sub(1, #fence) ~= fence do i = i + 1 end
		else
			local wide = not sign and sign_in(line.text, ":::")
			local narrow = not sign and not wide and sign_in(line.text, "::")
			local where = wide or narrow
			if where then
				local size = wide and 3 or 2
				local side = { question = line.text:sub(1, where - 1):match("^%s*(.-)%s*$") or "", answer = line.text:sub(where + size):match("^%s*(.-)%s*$") or "" } --: is(side, Side)
				local sides = { side }
				--: is(sides, List(Side))
				if wide then sides[2] = { question = side.answer, answer = side.question } end
				first = nil
				i = take(i, i, sides)
			elseif (trimmed == "?" or trimmed == "??") and not sign and first then sign, sign_at = trimmed, i
			else first = first or i end
		end
		i = i + 1
	end
	finish(#lines)
	return all
end

function M.open(options)
	--: is(options, Options)
	--: returns(decks.Deck)
	local tools, clock, notebook, rules = options.tools, options.clock, options.notebook, options.rules

	local function blocks_of(text)
		--: is(text, String)
		--: returns(List(documents.DocumentBlock))
		local document = options.markdown_parser.parse_markdown(text)
		return document and document.blocks or {}
	end

	-- The plugin's osrSchedule.
	local function graded(schedule, how)
		--: is(schedule, Optional(Schedule)); is(how, decks.Grade)
		--: returns(String)
		local today = days.day_number_from_day((clock.local_time_from_unix_seconds(clock.now_unix_seconds())))
		local ease, length, late = rules.ease_of_new_percent, 1, 0
		local day = schedule and schedule.day
		if schedule and day then ease, length, late = schedule.ease_percent, math.max(1, schedule.length_days), math.max(0, today - days.day_number_from_day(day)) end
		if how == "easy" then
			ease = ease + 20
			length = (length + late) * ease / 100 * rules.easy_bonus_factor
		elseif how == "good" then length = (length + late / 2) * ease / 100
		else
			ease = math.max(LOWEST_EASE, ease - 20)
			length = how == "hard" and math.max(1, (length + late / 4) * rules.forgetting_factor) or 0
		end
		length = math.min(math.floor(length + 0.5), rules.longest_days)
		return ("%s,%d,%d"):format(days.format_day_as_iso_8601_date(days.day_from_day_number(today + length)), length, ease)
	end

	--: Origin = { note = notebooks.Note, number = Number, side = Number }
	local origins = weak_map()
	--: is(origins, Map(Card, Origin))

	-- With another content, unless somebody has changed the note meanwhile in the same place.
	local function rewrite(steps, page, content, told, next_)
		--: is(steps, results.OperationSequence); is(page, notebooks.Page); is(content, String); is(told, results.ResultCallback(T)); is(next_, Function({ notebooks.Note }, {}))
		--: returns()
		local document, _, why = options.markdown_parser.parse_markdown(content)
		if not document then return told(results.failed(why or "it can't be read any more")) end
		steps.set_current_operation(notebook.change({ { discriminator = "new content", page = page, document = document, should_merge = true } }, function(changed)
			if changed.discriminator ~= "done" then return told(changed) end
			local note = changed.value.notes[1]
			if note then next_(note) else told({ discriminator = "unclear", error_message = "it was written, but the note no longer exists" }) end
		end))
	end

	local function make(page, asked, number, side)
		--: is(page, notebooks.Page); is(asked, Asked); is(number, Number); is(side, Number)
		--: returns(Optional(Card))
		local content, own_side, schedule = page.document.content, asked.sides[side], asked.schedules[side]
		if not own_side then return nil end
		local source = content:sub(asked.from_source + 1, asked.to_source)
		local day = schedule and schedule.day
		local all = {}
		--: is(all, List(property.Property))
		for _, one in ipairs(page.note.properties) do if one.name == property.names.tag then all[#all + 1] = one end end
		-- Looks again: next_ gets what is there now, if this card still says and is what it did.
		local function again(steps, told, next_)
			--: is(steps, results.OperationSequence); is(told, results.ResultCallback(T)); is(next_, Function({ notebooks.Page, Asked, Number }, {}))
			--: returns()
			steps.set_current_operation(page.note.read(function(result)
				if result.discriminator ~= "done" then return told(result) end
				local now = result.value.document.content
				local found, at, count = nil, 0, 0
				--: is(found, Optional(Asked))
				for i, one in ipairs(asked_in(now)) do
					if now:sub(one.from_source + 1, one.to_source) == source then
						count = count + 1
						if not found or i == number then found, at = one, i end
					end
				end
				if not found or count > 1 and at ~= number then return told(results.failed(CHANGED)) end
				next_(result.value, found, at)
			end))
		end
		local function put(steps, there, now, at, text, told)
			--: is(steps, results.OperationSequence); is(there, notebooks.Page); is(now, Asked); is(at, Number); is(text, String); is(told, results.ResultCallback(Card))
			--: returns()
			rewrite(steps, there, there.document.content:sub(1, now.from_source) .. text .. there.document.content:sub(now.to_source + 1), told, function(note)
				local function lost(trouble)
					--: is(trouble, results.ErrorResult)
					--: returns()
					told({ discriminator = "unclear", error_message = "it was written, but then an error occurred: " .. results.error_message_from_result(trouble) })
				end
				steps.set_current_operation(note.read(function(read)
					if read.discriminator ~= "done" then return lost(read) end
					local own = asked_in(read.value.document.content)[at]
					local card = own and make(read.value, own, at, side)
					if card then told(results.success(card)) else lost(results.failed("it isn't there")) end
				end))
			end)
		end
		local own = { question = blocks_of(own_side.question), answer = blocks_of(own_side.answer), properties = all, comes_back_at_unix_seconds = day and clock.unix_seconds_from_local_time(day, 0, 0) or nil,
		is_due = not (schedule and schedule.why_not) and (not day or days.day_number_from_day(day) <= days.day_number_from_day((clock.local_time_from_unix_seconds(clock.now_unix_seconds())))), is_same_as = function(other)
			local mine, theirs = { note = page.note, number = number, side = side }, origins[other]
			return theirs ~= nil and mine.number == theirs.number and mine.side == theirs.side and mine.note.key == theirs.note.key
		end, grade = function(how, told)
			local steps = results.create_operation_sequence()
			for _, one in ipairs(asked.schedules) do if one.why_not and one == schedule then return results.deliver_later(tools, told, results.failed(one.why_not)) end end
			again(steps, told, function(there, now, at)
				local parts = {}
				--: is(parts, List(String))
				for i = 1, #now.sides do
					local was = now.schedules[i]
					parts[i] = "!" .. (i == side and graded(was, how) or was and was.written or ("%s,1,%d"):format(NEW, rules.ease_of_new_percent))
				end
				put(steps, there, now, at, there.document.content:sub(now.from_source + 1, now.comment_from):gsub("\n$", "") .. "\n<!--SR:" .. table.concat(parts) .. "-->", told)
			end)
			return steps.operation
		end, change = nil, remove = function(told)
			local steps = results.create_operation_sequence()
			again(steps, told, function(there, now)
				local text = there.document.content
				rewrite(steps, there, text:sub(1, now.from_source) .. text:sub(now.to_source + 1):gsub("^\n", ""), told, function() told(results.success_without_value) end)
			end)
			return steps.operation
		end, read_note = page.note.read } --: is(own, Card)
		origins[own] = { note = page.note, number = number, side = side }
		return own
	end

	local function list(told)
		--: is(told, results.ResultCallback(List(Card)))
		--: returns(Running)
		local steps, all = results.create_operation_sequence(), {}
		--: is(all, List(Card))
		steps.set_current_operation(results.list_all_ignoring_data_losses(function(hear) return notebook.find_items({ { discriminator = "text has", name = property.names.tag, text = options.tag } }, hear) end, function(listed)
			--: is(listed, results.Result(List(notebooks.Note)))
			if listed.discriminator ~= "done" then return told(listed) end
			local at = 0
			local function go_on()
				--: returns()
				at = at + 1
				local note = listed.value[at]
				if not note then return told(results.success(all)) end
				if steps.is_canceled() then return told({ discriminator = "stopped" }) end
				local is_one = false
				for _, tag in ipairs(property.list_texts(note.properties, property.names.tag)) do is_one = is_one or (tag .. "/"):sub(1, #options.tag + 1) == options.tag .. "/" end
				if not is_one then return go_on() end
				steps.set_current_operation(note.read(function(page)
					if page.discriminator == "done" then
						if page.value.document.format.name == markdown.FORMAT.name then
							for number, asked in ipairs(asked_in(page.value.document.content)) do
								for side = 1, #asked.sides do all[#all + 1] = make(page.value, asked, number, side) end
							end
						end
						go_on()
					-- It was removed meanwhile.
					elseif page.discriminator == "failed" then go_on()
					else told(page) end
				end))
			end
			go_on()
		end))
		return steps.operation
	end

	local function written(blocks)
		--: is(blocks, List(documents.DocumentBlock))
		--: returns(String, Optional(String))
		local markdown_text, why = nested_markup.serialize_and_return_first_data_loss(function(report_data_loss) return options.markdown_serializer.serialize_blocks_as_markdown(blocks, report_data_loss, 1) end)
		local text = markdown_text:gsub("^%s+", ""):gsub("%s+$", "")
		if text == "" then why = why or "it's empty" end
		if text:find("\n%s*\n") then why = why or "a card in a note can't contain an empty line" end
		return text, why
	end

	return { name = options.tag, find_items = function(wanted, told)
		return list(function(listed)
			--: is(listed, results.Result(List(Card)))
			if listed.discriminator ~= "done" then return told(listed) end
			told(results.success_with_list_page(decks.list_flashcards_matching_conditions(listed.value, wanted), nil))
		end)
	end, list_due = function(told)
		return list(function(listed)
			--: is(listed, results.Result(List(Card)))
			if listed.discriminator ~= "done" then return told(listed) end
			local all, at = {}, {}
			--: is(all, List(Card)); is(at, Map(Card, Number))
			for i, one in ipairs(listed.value) do
				if one.is_due then all[#all + 1], at[one] = one, (one.comes_back_at_unix_seconds or 1e14) + i / 1e5 end
			end
			table.sort(all, function(a, b) return (at[a] or 0) < (at[b] or 0) end)
			told(results.success(all))
		end)
	end, add_flashcard = function(card, told)
		local steps = results.create_operation_sequence()
		for _, one in ipairs(card.properties) do return results.deliver_later(tools, told, results.failed("a card in a note only has the properties of the note, and can't have its own " .. one.name)) end
		local question, why = written(card.question)
		local answer, reason = written(card.answer)
		if why or reason then return results.deliver_later(tools, told, results.failed(why or reason or "")) end
		local text = question .. "\n?\n" .. answer
		if not (question .. answer):find("\n") and not question:find("::", 1, true) then text = question .. "::" .. answer end
		local again = asked_in(text)
		if #again ~= 1 or #(again[1] or { sides = {} }).sides ~= 1 then return results.deliver_later(tools, told, results.failed("it would be read as something else")) end
		local function into(note)
			--: is(note, notebooks.Note)
			--: returns()
			steps.set_current_operation(note.read(function(page)
				if page.discriminator ~= "done" then return told(page) end
				local content = page.value.document.content
				local before = content:gsub("%s+$", "")
				rewrite(steps, page.value, (before == "" and "" or before .. "\n\n") .. text .. "\n", told, function(now)
					steps.set_current_operation(now.read(function(read)
						local all = read.discriminator == "done" and asked_in(read.value.document.content) or {}
						local own = all[#all]
						local new = read.discriminator == "done" and own and make(read.value, own, #all, 1)
						if new then told(results.success(new)) else told({ discriminator = "unclear", error_message = "it was written, but can't be found" }) end
					end))
				end)
			end))
		end
		steps.set_current_operation(results.list_all_ignoring_data_losses(function(hear) return notebook.find_items({ { discriminator = "text is", name = property.names.tag, text = options.tag } }, hear) end, function(listed)
			--: is(listed, results.Result(List(notebooks.Note)))
			if listed.discriminator ~= "done" then return told(listed) end
			for _, note in ipairs(listed.value) do if note.title == options.tag then return into(note) end end
			steps.set_current_operation(notebook.change({ { discriminator = "new note", title = options.tag, blocks = {}, properties = { property.create_tag_property(options.tag) } } }, function(changed)
				if changed.discriminator ~= "done" then return told(changed) end
				local note = changed.value.notes[1]
				if note then into(note) else told({ discriminator = "unclear", error_message = "a note was created for it, but no longer exists" }) end
			end))
		end))
		return steps.operation
	end }
end

return M
