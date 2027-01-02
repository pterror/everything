-- Notes in Markdown that have an id each, whatever they're called, as a Notation. A link has the id, so nothing else changes when a note is renamed. What is said about a note stands in a notes.header.
--
--   by_id({ markdown_parser, markdown_serializer, clock, scheme, take_tag, headings, has_parts, can_have, only_one, always, shows_notes, has_days, to_dos }) -> a Notation
--     scheme: how a link has an id: written(key, is_file) -> an address, without its part. read(address) -> the key, or nil if it isn't one of these.
--       nothing(title) -> an address for a note that isn't there yet, and title_in(address) -> its title; nil: there is no such link
--     take_tag: for tags in the text; nil: there are none
--     headings: what a link calls a heading, of its text: the name counts up if there are several. nil: a heading or a paragraph gets a name of its own at its end, " ^name", which stays when its text changes
--     has_parts: whether a link can lead to a heading or paragraph at all
--     can_have(property): why a note can't have it, or nil. only_one: names that a note has once at most
--     always: what each note has, with the value that a new one gets if nothing else is said. shows_notes: whether a note can be seen in another one
--     has_days: whether a note can be one for a day; then what is typed goes into today's, or else into a note of its own that is called as its first line
--     to_dos: a note can be a task as a whole, with `is_to_do`, "due" and "done at"; nil: only what has a box in the text is one. Names are those of M.names
local markdown_interfaces = require("documents.markdown_interfaces")
local boxes = require("notes.checkbox_tasks")
local day_names = require("notes.day_names")
local days = require("times.days")
local documents = require("documents.document")
local header = require("notes.header")
local keepings = require("notes.notebook_backend")
local noted = require("notes.markdown")
local property = require("search.property")
local results = require("results")
local tasks = require("tasks.task")

local M = {}

--: local Head = keepings.Head
--: local Index = keepings.Index
--: local Placed = keepings.Placed
local Scheme = {} --: is_interface(Scheme)
function Scheme.written(note_or_file_key, is_file)
	--: is(note_or_file_key, String)
	--: is(is_file, Boolean)
	--: returns(String)
end
function Scheme.read(link_address)
	--: is(link_address, String)
	--: returns(Optional(String))
end
Scheme.nothing = {} --: is_interface_field(Scheme.nothing, Optional(Function({ String }, { String })))
Scheme.title_in = {} --: is_interface_field(Scheme.title_in, Optional(Function({ String }, { Optional(String) })))
--: Options = { markdown_parser = markdown_interfaces.MarkdownParser, markdown_serializer = markdown_interfaces.MarkdownSerializer, clock = day_names.Clock, scheme = Scheme, take_tag = Optional(boxes.Take), headings = Optional(Function({ String }, { String })), has_parts = Boolean, can_have = Function({ property.Property }, { Optional(String) }), only_one = Set(String), always = List(property.Property), shows_notes = Boolean, has_days = Boolean, to_dos = Boolean }
--: extends(Options, markdown_interfaces.MarkdownParserAndSerializer)
--: is_data_type(Options)

--: Called = { name = String, block = documents.DocumentBlock }

M.names = { day = "day", is_to_do = "to do", due = "due", done_at = "done at" }

local folded = keepings.folded
-- How much of a first line is a title.
local LONGEST = 80

local function without(properties, name)
	--: is(properties, List(property.Property)); is(name, String)
	--: returns(List(property.Property))
	local all = {}
	--: is(all, List(property.Property))
	for _, one in ipairs(properties) do if one.name ~= name then all[#all + 1] = one end end
	return all
end
local function same(a, b)
	--: is(a, property.Property); is(b, property.Property)
	--: returns(Boolean)
	return a.name == b.name and property.have_same_property_value(a, b)
end
local function time_in(properties, name)
	--: is(properties, List(property.Property)); is(name, String)
	--: returns(Optional(Number))
	for _, one in ipairs(properties) do if one.name == name and one.discriminator == "time" then return one.unix_seconds end end
	return nil
end
local function is_so(properties, name)
	--: is(properties, List(property.Property)); is(name, String)
	--: returns(Boolean)
	for _, one in ipairs(properties) do if one.name == name and one.discriminator == "yes or no" then return one.is_true end end
	return false
end

function M.notation(options)
	--: is(options, Options)
	--: returns(keepings.Notation)
	local clock, scheme, headings = options.clock, options.scheme, options.headings
	local take_tag = options.take_tag or function() return nil, nil end
	--: is(take_tag, boxes.Take)

	local function read(_, content)
		--: is(content, String)
		--: is(_, String)
		--: returns(Optional(keepings.Read), Optional(String))
		local document, reading, why = options.markdown_parser.parse_markdown(content)
		if not document or not reading then return nil, why end
		local said, body_from = header.read(content)
		local own = { title = header.title(said), properties = {}, day = nil, document = document, reading = reading, links = noted.links(document, reading), sayings = {}, tasks = {} } --: is(own, keepings.Read)
		local day_text = options.has_days and property.list_texts(said, M.names.day)[1]
		if day_text then
			local year, month, day = day_text:match("^(%d+)%-(%d+)%-(%d+)$")
			own.day = { year = tonumber(year or "") or 0, month = tonumber(month or "") or 1, day = tonumber(day or "") or 1 }
		end
		for _, one in ipairs(said) do if one.name ~= header.name and not (day_text and one.name == M.names.day) then own.properties[#own.properties + 1] = one end end
		if options.to_dos and is_so(said, M.names.is_to_do) then
			local due, done = time_in(said, M.names.due), time_in(said, M.names.done_at)
			own.tasks[1] = { block = nil, title = own.title, due = due and { discriminator = "time", unix_seconds = due, zone_name = nil } or nil, priority = nil, labels = property.list_texts(said, property.names.tag), is_done = done ~= nil, done_at_unix_seconds = done, comes_back = false, can_finish = true, from_source = 0, to_source = body_from }
		end
		own.properties = noted.with_tags(own.properties, document)
		for _, box in ipairs(noted.tasks(document, reading, content)) do own.tasks[#own.tasks + 1] = boxes.read(options.markdown_parser, box, take_tag) end
		return own, nil
	end

	local function meaning(index, key, address)
		--: is(index, Index); is(key, String); is(address, String)
		--: returns(keepings.Meaning)
		local target, part = address:match("^([^#]*)#?(.*)$")
		target = target or ""
		local own_part = part and part ~= "" and noted.decoded(part) or nil
		if target == "" and own_part then return { discriminator = "note", key = key, part = own_part } end
		local title_in = scheme.title_in
		local title = title_in and title_in(address)
		if title then
			local head = (index.called[folded(title)] or {})[1]
			if head then return { discriminator = "note", key = head.key, part = nil } end
			return { discriminator = "nothing yet", title = title }
		end
		local own = scheme.read(target)
		if own then
			if index.by_key[own] then return { discriminator = "note", key = own, part = own_part } end
			if index.files[own] then return { discriminator = "file", key = own } end
			return { discriminator = "unknown", why = "nothing has this ID" }
		end
		return { discriminator = "address", address = address }
	end

	local function target_of(key, meant)
		--: is(key, String); is(meant, keepings.Meaning)
		--: returns(Optional(String), Optional(String))
		local nothing = scheme.nothing
		if meant.discriminator == "note" then
			local part = meant.part and noted.encoded(meant.part):gsub("%%5E", "^")
			if part and meant.key == key then return "", part end
			return scheme.written(meant.key, false), part
		elseif meant.discriminator == "file" then return scheme.written(meant.key, true), nil
		elseif meant.discriminator == "address" then return noted.percent_encode_external_url(meant.address), nil
		elseif meant.discriminator == "nothing yet" and nothing then return nothing(meant.title), nil
		else return nil, nil end
	end

	-- All headings, with what links call them. The second "Part" is "part-2".
	local function headings_of(read_, name_of)
		--: is(read_, keepings.Read); is(name_of, Function({ String }, { String }))
		--: returns(List(Called))
		local all, known = {}, {}
		--: is(all, List(Called)); is(known, Set(String))
		for _, block in ipairs(documents.list_text_blocks(read_.document.blocks)) do
			if block.discriminator ~= "heading" then continue end
			local first = name_of(block.text)
			local name, number = first, 2
			while known[name] do name, number = first .. "-" .. number, number + 1 end
			known[name] = true
			all[#all + 1] = { name = name, block = block }
		end
		return all
	end

	local function problem_of_title(title)
		--: is(title, String)
		--: returns(Optional(String))
		if not title:find("%S") or title:find("[\r\n]") or title:find("^%s") or title:find("%s$") then return "a title has to be a single line, without spaces at the start or end" end
		return nil
	end
	local function problem_of(one)
		--: is(one, property.Property)
		--: returns(Optional(String))
		if one.name == header.name or one.name == M.names.day and options.has_days then return "this property is determined by the name of the note" end
		if one.name == property.names.tag then
			if one.discriminator ~= "text" or one.text == "" then return "a tag has to be a non-empty text" end
		end
		if one.name == "" then return "a property needs a name" end
		return options.can_have(one)
	end
	-- An empty line is between what is said about it and the text, but isn't a part of either.
	local function changed(content, taken, put)
		--: is(content, String); is(taken, List(property.Property)); is(put, List(property.Property))
		--: returns(Optional(String), Optional(String))
		local said, body_from = header.read(content)
		local all = {}
		--: is(all, List(property.Property))
		for _, one in ipairs(said) do all[#all + 1] = one end
		for _, one in ipairs(taken) do
			local found = nil
			--: is(found, Optional(Number))
			for i, own in ipairs(all) do if not found and same(own, one) then found = i end end
			if not found then return nil, one.name == property.names.tag and "this tag is in the text of the note, so it can only be removed there" or "it has no such " .. one.name end
			table.remove(all, found)
		end
		for _, one in ipairs(put) do
			local problem = problem_of(one)
			if problem then return nil, problem end
			local is_there = false
			for _, own in ipairs(all) do
				if options.only_one[one.name] and own.name == one.name then return nil, "it can only have one " .. one.name end
				is_there = is_there or same(own, one)
			end
			if not is_there then all[#all + 1] = one end
		end
		for _, one in ipairs(options.always) do
			local has_one = false
			for _, own in ipairs(all) do has_one = has_one or own.name == one.name end
			if not has_one then return nil, "a note there always has a " .. one.name end
		end
		return header.serialize_note(all, content:sub(body_from + 1)), nil
	end

	local function add(new)
		--: is(new, keepings.NewText)
		--: returns(Optional(Placed), Optional(String))
		local title, day = new.title, new.day
		if day then title = days.format_day_as_iso_8601_date(day) end
		title = title or "Untitled"
		local problem = problem_of_title(title)
		if problem then return nil, problem end
		local said = { property.create_title_property(title) }
		--: is(said, List(property.Property))
		if day then said[2] = { discriminator = "text", name = M.names.day, text = title } end
		for _, one in ipairs(options.always) do
			local has_one = false
			for _, own in ipairs(new.properties) do has_one = has_one or own.name == one.name end
			if not has_one then said[#said + 1] = one end
		end
		local content, why = changed(header.serialize_note(said, new.text == "" and "" or new.text .. "\n"), {}, new.properties)
		if not content then return nil, why end
		return { key = day and M.names.day .. " " .. title or nil, content = content }, nil
	end

	local own = { read = read, names_of = function(_, read_) return { folded(read_.title) } end, meaning = meaning, find_part = function(read_, part)
		if not options.has_parts then return nil end
		if headings then for _, one in ipairs(headings_of(read_, headings)) do if one.name == part then return one.block end end return nil end
		return noted.block_names(read_.document.content, read_.document, read_.reading)[part:match("^%^(.*)$") or ""]
	end, name_part = function(content, read_, block)
		if not options.has_parts then return nil, nil, "links there can only point to whole notes" end
		if headings then
			for _, one in ipairs(headings_of(read_, headings)) do if one.block == block and one.name ~= "" then return one.name, content, nil end end
			return nil, nil, "links there can only point to headings"
		end
		local name, said, why = noted.name_block(content, read_, block)
		return name and "^" .. name, said, why
	end, link = function(_, key, meant, text, is_embedded)
		if text:find("\n", 1, true) then return nil, "this text can't be in a link" end
		if is_embedded and meant.discriminator == "note" and not options.shows_notes then return nil, "notes can't be embedded in other notes there" end
		local target, part = target_of(key, meant)
		if not target then return nil, meant.discriminator == "nothing yet" and "a link can only point to an existing note" or "links can't point there" end
		return noted.serialize_link({ is_embedded = is_embedded, is_wiki = false, target = target, part = part, text = text:gsub("[%[%]\\*_`]", "\\%0"), tail = "" }), nil
	end, relink = function(_, key, written, meant)
		local form = noted.parse(written)
		local target, part = target_of(key, meant)
		if not form or form.is_wiki or not target then return nil, "a link has a form that can't be changed here: " .. written:sub(1, 80) end
		form.target, form.part = target, part
		return noted.serialize_link(form), nil
	end, retitle = function(_, head, title)
		local problem = problem_of_title(title)
		if problem then return nil, problem end
		if head.read.day then return nil, "daily notes are named after their day" end
		local said, body_from = header.read(head.content)
		local all = without(said, header.name)
		all[#all + 1] = property.create_title_property(title)
		return { key = head.key, content = header.serialize_note(all, head.content:sub(body_from + 1)) }, nil
	end, set = function(_, head, taken, put)
		local content, why = changed(head.content, taken, put)
		if not content then return nil, why end
		return { key = head.key, content = content }, nil
	end, add = function(_, new) return add(new) end, write_blocks = function(blocks, lose) return options.markdown_serializer.serialize_blocks_as_markdown(blocks, lose, 1) end, jot = function(index, text)
		local written = noted.markdown_from_plain_text(options.markdown_serializer, text)
		if not options.has_days then
			local line = text:match("^%s*([^\r\n]*)") or ""
			-- Not in the middle of a letter.
			if #line > LONGEST then line = line:sub(1, LONGEST):gsub("[\192-\255][\128-\191]*$", ""):gsub("%s+%S*$", "") end
			line = line:match("^(.-)%s*$") or ""
			return add({ title = line ~= "" and line or nil, day = nil, text = written, properties = {} })
		end
		local today = (clock.local_time_from_unix_seconds(clock.now_unix_seconds()))
		for _, head in ipairs(index.heads) do
			local day = head.read.day
			if day and days.day_number_from_day(day) == days.day_number_from_day(today) then
				local _, body_from = header.read(head.content)
				return { key = head.key, content = head.content:sub(1, body_from) .. noted.appended(head.content:sub(body_from + 1), written) }, nil
			end
		end
		return add({ title = nil, day = today, text = written, properties = {} })
	end, has_days = options.has_days, say = function() return nil, "parts of notes can't have properties there" end, do_task = function(content, task, doing)
		if task.block then return boxes.apply_task_change(options.markdown_serializer, content, task, doing, take_tag, clock) end
		local said, body_from = header.read(content)
		if doing.discriminator == "finish" then
			said = without(said, M.names.done_at)
			said[#said + 1] = { discriminator = "time", name = M.names.done_at, unix_seconds = task.done_at_unix_seconds or clock.now_unix_seconds() }
		elseif doing.discriminator == "reopen" then said = without(said, M.names.done_at)
		-- The note stays, and isn't a task any more.
		elseif doing.discriminator == "remove" then said = without(without(without(said, M.names.done_at), M.names.due), M.names.is_to_do)
		else
			local changes = doing.changes
			local title, due, labels = changes.title, changes.due, changes.labels
			if changes.notes and changes.notes ~= "" then return nil, "the text of the note serves as the notes of this task" end
			if changes.priority then return nil, "notes there can't have a priority" end
			if title then
				local problem = problem_of_title(title)
				if problem then return nil, problem end
				said = without(said, header.name)
				said[#said + 1] = property.create_title_property(title)
			end
			if due or changes.is_without_due then said = without(said, M.names.due) end
			-- A day is until its end.
			if due then said[#said + 1] = { discriminator = "time", name = M.names.due, unix_seconds = due.discriminator == "time" and due.unix_seconds or due.discriminator == "day" and clock.unix_seconds_from_local_time(due.day, 23, 59) or 0 } end
			if labels then
				said = without(said, property.names.tag)
				for _, one in ipairs(labels) do
					local problem = problem_of(property.create_tag_property(one))
					if problem then return nil, problem end
					said[#said + 1] = property.create_tag_property(one)
				end
			end
		end
		return header.serialize_note(said, content:sub(body_from + 1)), nil
	end } --: is(own, keepings.Notation)
	return own
end

M.Scheme = Scheme

return M
