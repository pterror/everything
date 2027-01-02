-- What a Notebook is made of (notes.notebook_implementation): where the notes are, and how they're written. For impls.
--
--   Keeping: where they are. A key is a text that only one note or file there has: a path, or an id
--     list(told): all notes and files there. version: another one if the content is another. A file that nobody reads needs none, "". name: what a file is called, if its key doesn't say that
--     write(change, told): the key it has then, "" if it's gone, and the content, if that isn't kept exactly as it was given. before: nil: there is none yet; key is what it should be called, or nil if whoever keeps it finds one.
--       after: nil: it goes. new_key: it's to be there then. Fails if it isn't as `before` says, and if there is something at the new key. Never leaves half of it
--     write_all(changes, told): several in one step: all or none. nil: there is no such thing
--     find_one(key, told): what list tells of this one, nil if there is none. nil: it can only be asked for all
--     add_file(file, told): its key. follow(tell, told): tell(key) whenever that one may be another, tell(nil) if any may be; told only if that can't go on. is_heard_late: it only asks now and then
--   Notation: how they're written. It reads and writes texts, and touches nothing
--     read(key, content): what a note says, or nil and why it can't be read. A content that can't be read stays as it is, and isn't a note
--     names_of(key, read): what a link can call it, folded with M.folded
--     meaning(index, key, address): what a link in the note with that key leads to
--     find_part(read, part): the block that a link calls so. name_part(content, read, block): how links call it, and the content with that name in it, if it needed one; or nil, nil and why
--     link(index, key, meaning, text, is_embedded): as it's written, or nil and why. relink(index, key, written, meaning): the same link, leading there
--     retitle(index, head, title), set(index, head, taken, put), add(index, new): a Placed, or nil and why. new.text: what write_blocks made
--     write_blocks(blocks, lose). jot(index, text): a Placed: of a note that is there, with the text in it, or a new one
--     board_format: of the boards that can be notes there; nil: none can. The content of a new one is in new.board, and then new.text is ""
--     has_days: whether a new note can be one for a day. say(content, read, block, taken, put), do_task(content, task, doing): the content, or nil and why
--   Read: what notes.notebook_implementation needs: links and tasks with their places in the content
--   Index: all that is there. called: by name; the first is the one that is meant if nothing else decides. files_called: keys of files, by the last part of the name, folded. of_day: the first note of each day.
--       places: where a note is in heads. leading: the links to each note, once somebody has asked for them
--   keeping.index(notation, heads, files), keeping.put_in(notation, index, head), keeping.folded(name), keeping.wrote(key)
--   keeping.instead(notation, index, was, head) -> another Index with this head in the place of that one, or nil if links could lead elsewhere then, so that it has to be made anew
--   keeping.leading_to(notation, index, key) -> the links to a note, those of the first notes first. keeping.day_text(day): as of_day has it
local boards = require("boards.board")
local days = require("times.days")
local documents = require("documents.document")
local nested_markup = require("documents.nested_markup")
local notebooks = require("notes.notebook")
local property = require("search.property")
local results = require("results")
local source = require("documents.source_mapped_document")
local tasks = require("tasks.task")

local M = {}

--: local Running = results.Operation
local Listed = {} --: is_interface(Listed)
Listed.key = {} --: is_interface_field(Listed.key, String)
Listed.is_note = {} --: is_interface_field(Listed.is_note, Boolean)
Listed.version = {} --: is_interface_field(Listed.version, String)
Listed.name = {} --: is_interface_field(Listed.name, Optional(String))
function Listed.read(on_content_read)
	--: is(on_content_read, results.ResultCallback(String))
	--: returns(Running)
end
--: Write = { key = Optional(String), before = Optional(String), after = Optional(String), new_key = Optional(String) }
--: Wrote = { key = String, content = Optional(String) }
local Keeping = {} --: is_interface(Keeping)
function Keeping.list(on_notes_listed)
	--: is(on_notes_listed, results.ResultCallback(List(Listed)))
	--: returns(Running)
end
Keeping.find_one = {} --: is_interface_field(Keeping.find_one, Optional(Function({ String, results.ResultCallback(Optional(Listed)) }, { Running })))
function Keeping.write(note_write, on_note_written)
	--: is(note_write, Write)
	--: is(on_note_written, results.ResultCallback(Wrote))
	--: returns(Running)
end
Keeping.write_all = {} --: is_interface_field(Keeping.write_all, Optional(Function({ List(Write), results.ResultCallback(List(Wrote)) }, { Running })))
Keeping.is_heard_late = {} --: is_interface_field(Keeping.is_heard_late, Optional(Boolean))
Keeping.add_file = {} --: is_interface_field(Keeping.add_file, Optional(Function({ notebooks.NewFile, results.ResultCallback(String) }, { Running })))
Keeping.follow = {} --: is_interface_field(Keeping.follow, Optional(Function({ Function({ Optional(String) }, {}), Function({ results.ErrorResult }, {}) }, { Running })))
--: RawLink = { block = Optional(documents.TextBlock), from_byte = Number, to_byte = Number, property_name = Optional(String), is_embedded = Boolean, address = String, from_source = Number, to_source = Number }
-- block: nil: the note itself is the task. from_source, to_source: the line or the lines that say what it is. can_finish: nil if whoever does it has to do more than that, such as making the next one
--: RawTask = { block = Optional(documents.DocumentBlock), title = String, due = Optional(tasks.DueDateOrTime), priority = Optional(tasks.Priority), labels = List(String), is_done = Boolean, done_at_unix_seconds = Optional(Number), comes_back = Boolean, can_finish = Boolean, from_source = Number, to_source = Number }
--: Doing = OneOf({ discriminator = "finish" }, { discriminator = "reopen" }, { discriminator = "remove" }, { discriminator = "change", changes = tasks.TaskChanges })
--: Read = { title = String, properties = List(property.Property), day = Optional(days.Day), document = documents.Document, reading = source.ParsedDocument, links = List(RawLink), sayings = List(notebooks.Saying), tasks = List(RawTask), board = Optional(boards.File) }
--: Head = { key = String, content = String, read = Read }
--: Index = { heads = List(Head), by_key = Map(String, Head), called = Map(String, List(Head)), files = Map(String, Boolean), files_called = Map(String, List(String)), of_day = Map(String, Head), places = Map(String, Number), leading = Optional(Map(String, List(Leading))) }
--: Leading = { head = Head, number = Number }
--: MeansNote = { discriminator = "note", key = String, part = Optional(String) }
--: MeansFile = { discriminator = "file", key = String }
--: MeansAddress = { discriminator = "address", address = String }
--: MeansNothing = { discriminator = "nothing yet", title = String }
--: MeansUnknown = { discriminator = "unknown", why = String }
--: Meaning = OneOf(MeansNote, MeansFile, MeansAddress, MeansNothing, MeansUnknown)
--: Placed = { key = Optional(String), content = String }
--: NewText = { title = Optional(String), day = Optional(days.Day), text = String, properties = List(property.Property), board = Optional(String) }
local Notation = {} --: is_interface(Notation)
Notation.board_format = {} --: is_interface_field(Notation.board_format, Optional(String))
function Notation.read(note_key, note_content)
	--: is(note_key, String)
	--: is(note_content, String)
	--: returns(Optional(Read), Optional(String))
end
function Notation.names_of(note_key, parsed_note)
	--: is(note_key, String)
	--: is(parsed_note, Read)
	--: returns(List(String))
end
function Notation.meaning(note_index, linking_note_key, link_address)
	--: is(note_index, Index)
	--: is(linking_note_key, String)
	--: is(link_address, String)
	--: returns(Meaning)
end
function Notation.find_part(parsed_note, note_part_name)
	--: is(parsed_note, Read)
	--: is(note_part_name, String)
	--: returns(Optional(documents.DocumentBlock))
end
function Notation.name_part(note_content, parsed_note, part_block)
	--: is(note_content, String)
	--: is(parsed_note, Read)
	--: is(part_block, documents.DocumentBlock)
	--: returns(Optional(String), Optional(String), Optional(String))
end
function Notation.link(note_index, linking_note_key, link_meaning, link_text, is_embedded)
	--: is(note_index, Index)
	--: is(linking_note_key, String)
	--: is(link_meaning, Meaning)
	--: is(link_text, String)
	--: is(is_embedded, Boolean)
	--: returns(Optional(String), Optional(String))
end
function Notation.relink(note_index, linking_note_key, written_link, link_meaning)
	--: is(note_index, Index)
	--: is(linking_note_key, String)
	--: is(written_link, String)
	--: is(link_meaning, Meaning)
	--: returns(Optional(String), Optional(String))
end
function Notation.retitle(note_index, note_head, new_title)
	--: is(note_index, Index)
	--: is(note_head, Head)
	--: is(new_title, String)
	--: returns(Optional(Placed), Optional(String))
end
function Notation.set(note_index, note_head, removed_properties, added_properties)
	--: is(note_index, Index)
	--: is(note_head, Head)
	--: is(removed_properties, List(property.Property))
	--: is(added_properties, List(property.Property))
	--: returns(Optional(Placed), Optional(String))
end
function Notation.add(note_index, new_note_text)
	--: is(note_index, Index)
	--: is(new_note_text, NewText)
	--: returns(Optional(Placed), Optional(String))
end
function Notation.write_blocks(document_blocks, on_data_loss)
	--: is(document_blocks, List(documents.DocumentBlock))
	--: is(on_data_loss, nested_markup.DataLossCallback)
	--: returns(String)
end
function Notation.jot(note_index, jotted_text)
	--: is(note_index, Index)
	--: is(jotted_text, String)
	--: returns(Optional(Placed), Optional(String))
end
Notation.has_days = {} --: is_interface_field(Notation.has_days, Boolean)
function Notation.say(note_content, parsed_note, changed_block, removed_properties, added_properties)
	--: is(note_content, String)
	--: is(parsed_note, Read)
	--: is(changed_block, documents.DocumentBlock)
	--: is(removed_properties, List(property.Property))
	--: is(added_properties, List(property.Property))
	--: returns(Optional(String), Optional(String))
end
function Notation.do_task(note_content, changed_task, task_action)
	--: is(note_content, String)
	--: is(changed_task, RawTask)
	--: is(task_action, Doing)
	--: returns(Optional(String), Optional(String))
end

-- Kept as it was given.
M.NOTE_CHANGED_SINCE_LOADED_MESSAGE = "it has changed since it was loaded"
M.NOTE_NO_LONGER_EXISTS_MESSAGE = "it no longer exists"

-- The line break that a text uses: "\r\n" if it has one, otherwise "\n".
function M.detect_line_break(content)
	--: is(content, String)
	--: returns(String)
	return content:find("\r\n", 1, true) and "\r\n" or "\n"
end

-- The first of "Untitled", "Untitled 1", "Untitled 2" and so on that no note has.
function M.find_unused_untitled_note_title(is_title_taken)
	--: is(is_title_taken, Function({ String }, { Boolean }))
	--: returns(String)
	local title, number = "Untitled", 0
	while is_title_taken(title) do
		number = number + 1
		title = "Untitled " .. number
	end
	return title
end

function M.create_write_result(key)
	--: is(key, String)
	--: returns(Wrote)
	return { key = key, content = nil }
end

-- Small letters of Latin, Greek and Cyrillic, as apps compare names without regard to them. Accents count, unlike in unicode.search_folding.
local function lowered(letter)
	--: is(letter, String)
	--: returns(String)
	local first, second = letter:byte(1, 2)
	if not first or not second or #letter ~= 2 then return letter end
	local code = (first - 192) * 64 + second - 128
	if code >= 0xC0 and code <= 0xDE and code ~= 0xD7 or code >= 0x391 and code <= 0x3A9 or code >= 0x410 and code <= 0x42F then code = code + 32
	elseif code >= 0x400 and code <= 0x40F then code = code + 80
	elseif code >= 0x100 and code <= 0x137 and code ~= 0x130 and code ~= 0x131 or code >= 0x14A and code <= 0x177 or code >= 0x460 and code <= 0x481 or code >= 0x48A and code <= 0x4BF then code = code - code % 2 + 1
	elseif code >= 0x139 and code <= 0x148 or code >= 0x179 and code <= 0x17E then code = code + code % 2
	else return letter end
	return string.char(192 + math.floor(code / 64), 128 + code % 64)
end
function M.folded(name)
	--: is(name, String)
	--: returns(String)
	return (name:lower():gsub("[\194-\223][\128-\191]", lowered))
end

-- One more, behind all others.
function M.day_text(day)
	--: is(day, days.Day)
	--: returns(String)
	return ("%d-%d-%d"):format(day.year, day.month, day.day)
end

function M.put_in(notation, index, head)
	--: is(notation, Notation); is(index, Index); is(head, Head)
	--: returns()
	index.heads[#index.heads + 1], index.by_key[head.key] = head, head
	index.places[head.key], index.leading = #index.heads, nil
	local day = head.read.day
	if day then
		local text = M.day_text(day)
		index.of_day[text] = index.of_day[text] or head
	end
	for _, name in ipairs(notation.names_of(head.key, head.read)) do
		local own = index.called[name] or {}
		if own[#own] ~= head then own[#own + 1] = head end
		index.called[name] = own
	end
end
function M.index(notation, heads, files)
	--: is(notation, Notation); is(heads, List(Head)); is(files, List(String))
	--: returns(Index)
	local index = { heads = {}, by_key = {}, called = {}, files = {}, files_called = {}, of_day = {}, places = {}, leading = nil }
	--: is(index, Index)
	for _, head in ipairs(heads) do M.put_in(notation, index, head) end
	for _, key in ipairs(files) do
		index.files[key] = true
		local name = M.folded(key:match("[^/]*$") or key)
		local own = index.files_called[name] or {}
		own[#own + 1] = key
		index.files_called[name] = own
	end
	return index
end

local function put_links(notation, index, leading, head)
	--: is(notation, Notation); is(index, Index); is(leading, Map(String, List(Leading))); is(head, Head)
	--: returns()
	for i, link in ipairs(head.read.links) do
		local meaning = notation.meaning(index, head.key, link.address)
		if meaning.discriminator == "note" then
			local own = leading[meaning.key] or {}
			own[#own + 1], leading[meaning.key] = { head = head, number = i }, own
		else continue end
	end
end

function M.leading_to(notation, index, key)
	--: is(notation, Notation); is(index, Index); is(key, String)
	--: returns(List(Leading))
	local leading = index.leading
	if not leading then
		local all = {}
		--: is(all, Map(String, List(Leading)))
		for _, head in ipairs(index.heads) do put_links(notation, index, all, head) end
		leading = all
		index.leading = all
	end
	return leading[key] or {}
end

function M.instead(notation, index, was, head)
	--: is(notation, Notation); is(index, Index); is(was, Head); is(head, Head)
	--: returns(Optional(Index))
	local names, place = notation.names_of(head.key, head.read), index.places[was.key]
	local day, old_day = head.read.day, was.read.day
	if not place or was.key ~= head.key or table.concat(names, "\0") ~= table.concat(notation.names_of(was.key, was.read), "\0") then return nil end
	if (day and M.day_text(day)) ~= (old_day and M.day_text(old_day)) then return nil end
	-- Whoever has the other one goes on with it as it was.
	local new = { heads = {}, by_key = {}, called = {}, files = index.files, files_called = index.files_called, of_day = {}, places = index.places, leading = nil } --: is(new, Index)
	for i, one in ipairs(index.heads) do new.heads[i] = one end
	for key, one in pairs(index.by_key) do new.by_key[key] = one end
	for name, all in pairs(index.called) do new.called[name] = all end
	for text, one in pairs(index.of_day) do new.of_day[text] = one == was and head or one end
	new.heads[place], new.by_key[head.key] = head, head
	for _, name in ipairs(names) do
		local all = {}
		--: is(all, List(Head))
		for i, one in ipairs(index.called[name] or {}) do all[i] = one == was and head or one end
		new.called[name] = all
	end
	local known = index.leading
	if known then
		local leading, now = {}, {}
		--: is(leading, Map(String, List(Leading))); is(now, Map(String, List(Leading)))
		for key, all in pairs(known) do leading[key] = all end
		put_links(notation, new, now, head)
		for _, link in ipairs(was.read.links) do
			local meaning = notation.meaning(index, was.key, link.address)
			if meaning.discriminator == "note" then now[meaning.key] = now[meaning.key] or {} else continue end
		end
		for key, own in pairs(now) do
			for _, one in ipairs(known[key] or {}) do if one.head ~= was then own[#own + 1] = one end end
			table.sort(own, function(a, b)
				local x, y = new.places[a.head.key] or 0, new.places[b.head.key] or 0
				return x < y or x == y and a.number < b.number
			end)
			leading[key] = own
		end
		new.leading = leading
	end
	return new
end

M.Listed, M.Keeping, M.Notation = Listed, Keeping, Notation

return M
