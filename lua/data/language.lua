-- How a file with data in it is written, whichever language that is: what is in it is read from its text, and what is done with that becomes an edit of the text. All that isn't meant stays byte by byte.
-- A value is its source, never a Number: 1.0, 1e3 and 12345678901234567890 are what is written there.
--
-- Places are in bytes from 0, up to and without `to`.
--   Language: read(content, before, pause) -> Doc; before: the Doc of what the text was, and where it was changed since, so that what is known of the rest stays known. pause: as in mistakes. pieces(text, needs_names) -> what was pasted, as New, or nil and why not. copied(doc, entries) -> what `pieces` reads again. source_of(typed, kind) -> what is written for something that a person has typed as that kind ("" for any), and what it is then; or nil and why not. typed_of(entry) -> what they see and
--     type instead of its source, and whether that is a source, as no line of text could say it; then also the text that it means, if it has several lines. glimpse(doc, entry) -> how a list or record looks in one line, or how that begins
--   Doc: content: the text it was read from. between(from, to), whole(): of it. inside(at, key) -> what is in the list or record whose value begins there; WHOLE: of the file itself. around(byte) -> the entries that this byte is in, from the outside in
--     mistakes(pause) -> all that can't be read as it should, in the order of the text; where that takes long, pause() is called after each bit, if there is one. apart() -> the same text for somebody who goes through all of it: what this reads isn't kept by the other. nil: all is read already
--     tell_parts(): only for data.incremental_tree
--     found() -> the same if they are known and can be carried on to the next Doc, or nil
--   Inside: so many entries are in it (count), and so many items (size), which are entries and the comments that have lines of their own; entry(i), item(i): the i-th. They are read when somebody asks, as there can be a million.
--     item_at(byte) -> the last item that begins there or before, or 0. item_of(key) -> the one with this key, or that one with it is in. listed: all of it, where it was read at once
--   These give an Edit, or nil and why not. An Edit says what it does only if the text, read again, has just what was meant:
--     set(entry, source), rename(entry, name), move(entry, by) with by 1 or -1
--     remove(entries), also of several lists and records
--     add(at, key, after, new): into what begins at `at` and is called `key`, behind that many entries
--     set_all(sets), add_all(adds): the same for several, each add into another list or record; quicker than one by one, as the text is read again once
--
--   language.holds_others(entry): whether it's a list or record
--   language.inside(listed) -> the Inside of what was read at once. language.entries(inside) -> all of them. language.read_text(spoken, text) -> the Doc of a String
local edits = require("text.edit")
local pieces = require("text.piece_tree")

local M = {}

-- For Doc.inside: the file.
M.WHOLE = -1

-- kind: "record", "list", "text", "number", "yes or no", "nothing", "comment", or "mistake" if nothing can be read there.
-- key: what tells it from all others in the file: the names and numbers on the way to it, as in JSON Pointer (RFC 6901), and more where a name is there twice.
-- from, to: with its name. first, last: with the comments that belong to it, and what parts it from the next. count: how many are in it. index: which one it is of those beside it, 0 for a comment.
-- above, behind: comments. why: what is wrong with it. note: what one should know of it, though nothing is wrong. uses: how many other places mean this very one, so that they change with it; nil: none.
--: Entry = { key = String, node_type = String, name = Optional(String), name_from = Number, name_to = Number, value_from = Number, value_to = Number, start_byte = Number, end_byte = Number, first = Number, full_end_byte = Number, index = Number, count = Number, comma = Optional(Number), has_above = Boolean, trailing_comment = Optional(String), error_message = Optional(String), info_message = Optional(String), uses = Optional(Number) }
-- ends: where it's closed, or the end of the text.
local ContainerContent = {} --: is_interface(ContainerContent)
ContainerContent.at = {} --: is_interface_field(ContainerContent.at, Number)
ContainerContent.key = {} --: is_interface_field(ContainerContent.key, String)
ContainerContent.node_type = {} --: is_interface_field(ContainerContent.node_type, String)
ContainerContent.count = {} --: is_interface_field(ContainerContent.count, Number)
ContainerContent.size = {} --: is_interface_field(ContainerContent.size, Number)
function ContainerContent.entry(entry_index)
	--: is(entry_index, Number)
	--: returns(Optional(Entry))
end
function ContainerContent.item(item_index)
	--: is(item_index, Number)
	--: returns(Optional(Entry))
end
function ContainerContent.item_at(byte_offset)
	--: is(byte_offset, Number)
	--: returns(Number)
end
function ContainerContent.item_of(item_key)
	--: is(item_key, String)
	--: returns(Optional(Number))
end
ContainerContent.ends = {} --: is_interface_field(ContainerContent.ends, Number)
ContainerContent.is_closed = {} --: is_interface_field(ContainerContent.is_closed, Boolean)
ContainerContent.listed = {} --: is_interface_field(ContainerContent.listed, Optional(Listed))
--: Listed = { at = Number, key = String, kind = String, items = List(Entry), entries = List(Entry), ends = Number, is_closed = Boolean }
-- key: of the entry that it was about, as it is then, or nil if there is none. after: where that is. lost: how many comments go with it.
--: Edit = { parts = List(edits.TextReplacement), key = Optional(String), after = Number, lost = Number }
-- allows_repeated_name: whether it gets the name also if another entry there has it, in a format in which names can occur several times. Otherwise, it gets another name then.
--: New = { name = Optional(String), source = String, allows_repeated_name = Optional(True) }
--: Value = { entry = Entry, source = String }
--: Place = { at = Number, key = String, after = Number, new = List(New) }
--: Mistake = { byte_offset = Number, error_message = String }
-- doc: as it was. from, to: what of it is another text now, by: how much longer that is.
--: Before = { doc = Doc, from = Number, to = Number, by = Number }
local Doc = {} --: is_interface(Doc)
Doc.content = {} --: is_interface_field(Doc.content, pieces.PieceTree)
function Doc.get_text_range(start_byte, end_byte)
	--: is(start_byte, Number); is(end_byte, Number)
	--: returns(String)
end
function Doc.whole()
	--: returns(String)
end
function Doc.found()
	--: returns(Optional(List(Mistake)))
end
function Doc.get_container_content(value_start_byte, container_key)
	--: is(value_start_byte, Number); is(container_key, String)
	--: returns(ContainerContent)
end
function Doc.around(byte_offset)
	--: is(byte_offset, Number)
	--: returns(List(Entry))
end
function Doc.mistakes(pause)
	--: is(pause, Optional(Function({}, {})))
	--: returns(List(Mistake))
end
Doc.apart = {} --: is_interface_field(Doc.apart, Optional(Function({}, { Doc })))
Doc.tell_parts = {} --: is_interface_field(Doc.tell_parts, Optional(Function({}, {})))
function Doc.set(entry, value_source)
	--: is(entry, Entry); is(value_source, String)
	--: returns(Optional(Edit), Optional(String))
end
function Doc.set_all(value_changes)
	--: is(value_changes, List(Value))
	--: returns(Optional(Edit), Optional(String))
end
function Doc.add_all(insertions)
	--: is(insertions, List(Place))
	--: returns(Optional(Edit), Optional(String))
end
function Doc.rename(entry, new_name)
	--: is(entry, Entry); is(new_name, String)
	--: returns(Optional(Edit), Optional(String))
end
function Doc.move(entry, direction)
	--: is(entry, Entry); is(direction, Number)
	--: returns(Optional(Edit), Optional(String))
end
function Doc.remove(removed_entries)
	--: is(removed_entries, List(Entry))
	--: returns(Optional(Edit), Optional(String))
end
function Doc.add(container_start_byte, container_key, preceding_entry_count, new_entries)
	--: is(container_start_byte, Number); is(container_key, String); is(preceding_entry_count, Number); is(new_entries, List(New))
	--: returns(Optional(Edit), Optional(String))
end
--: Pause = Optional(Function({}, {}))
local Language = {} --: is_interface(Language)
function Language.read(content, text_before, pause)
	--: is(content, pieces.PieceTree); is(text_before, Optional(Before)); is(pause, Pause)
	--: returns(Doc)
end
function Language.source_of(typed_text, value_kind)
	--: is(typed_text, String); is(value_kind, String)
	--: returns(Optional(String), Optional(String))
end
function Language.typed_of(doc, entry)
	--: is(doc, Doc); is(entry, Entry)
	--: returns(String, Boolean, Optional(String))
end
function Language.glimpse(doc, entry)
	--: is(doc, Doc); is(entry, Entry)
	--: returns(String)
end
function Language.copied(doc, copied_entries)
	--: is(doc, Doc); is(copied_entries, List(Entry))
	--: returns(String)
end
function Language.pieces(pasted_text, needs_names)
	--: is(pasted_text, String); is(needs_names, Boolean)
	--: returns(Optional(List(New)), Optional(String))
end

function M.holds_others(entry)
	--: is(entry, Entry)
	--: returns(Boolean)
	return entry.node_type == "record" or entry.node_type == "list"
end

-- A name as a step of a key, which is a path of names with "/" between them, escaped as in JSON Pointer (RFC 6901).
function M.escape_name_for_document_entry_key(name)
	--: is(name, String)
	--: returns(String)
	return (name:gsub("~", "~0"):gsub("/", "~1"))
end

-- The entry with this key in a document whose containers are read as they are asked for, or nil.
function M.find_document_entry_by_key(doc, key)
	--: is(doc, Doc); is(key, String)
	--: returns(Optional(Entry))
	local inside = doc.get_container_content(M.WHOLE, "")
	while true do
		local one = inside.item(inside.item_of(key) or 0)
		if not one or one.key == key then return one end
		if not M.holds_others(one) then return nil end
		inside = doc.get_container_content(one.value_from, one.key)
	end
end

-- The same entry with all its byte positions that many bytes further on; byte_count can be negative.
function M.copy_document_entry_with_shifted_byte_positions(entry, byte_count)
	--: is(entry, Entry); is(byte_count, Number)
	--: returns(Entry)
	local comma = entry.comma
	return { key = entry.key, node_type = entry.node_type, name = entry.name, name_from = entry.name_from + byte_count, name_to = entry.name_to + byte_count, value_from = entry.value_from + byte_count, value_to = entry.value_to + byte_count,
		start_byte = entry.start_byte + byte_count, end_byte = entry.end_byte + byte_count, first = entry.first + byte_count, full_end_byte = entry.full_end_byte + byte_count, index = entry.index, count = entry.count, comma = comma and comma + byte_count,
		has_above = entry.has_above, trailing_comment = entry.trailing_comment, error_message = entry.error_message, info_message = entry.info_message }
end

-- entries: ascending by start_byte. Returns the index of the last one that starts at this byte or before it, or 0 if none does.
function M.find_index_of_last_document_entry_starting_at_or_before(entries, byte_position)
	--: is(entries, List(Entry)); is(byte_position, Number)
	--: returns(Number)
	local low, high = 0, #entries
	while low < high do
		local middle = math.floor((low + high + 1) / 2)
		local entry = entries[middle]
		if entry and entry.start_byte <= byte_position then low = middle else high = middle - 1 end
	end
	return low
end

function M.create_container_content(listed)
	--: is(listed, Listed)
	--: returns(ContainerContent)
	local items, entries = listed.items, listed.entries
	return { at = listed.at, key = listed.key, node_type = listed.kind, count = #entries, size = #items, entry = function(i) return entries[i] end, item = function(i) return items[i] end, item_at = function(place)
		--: is(place, Number)
		return M.find_index_of_last_document_entry_starting_at_or_before(items, place)
	end, item_of = function(key)
		--: is(key, String)
		for i, one in ipairs(items) do
			local own = one.key
			if key:sub(1, #own) == own and (#key == #own or key:sub(#own + 1, #own + 1) == "/") then return i end
		end
		return nil
	end, ends = listed.ends, is_closed = listed.is_closed, listed = listed }
end

function M.entries(inside)
	--: is(inside, ContainerContent)
	--: returns(List(Entry))
	local listed, out = inside.listed, {} --: is(out, List(Entry))
	if listed then return listed.entries end
	for i = 1, inside.count do out[i] = inside.entry(i) end
	return out
end

function M.read_text(spoken, text)
	--: is(spoken, Language); is(text, String)
	--: returns(Doc)
	return spoken.read(pieces.from_text(text), nil, nil)
end

M.ContainerContent = ContainerContent
M.Doc = Doc
M.Language = Language
return M
