-- JSON (RFC 8259) as a person has it in a file, for looking and changing: also with comments and a comma after the last, as in the files that editors call JSON with Comments, also one value on each line, and also with
-- mistakes. For JSON from strangers, there is web.json.
--
--   json(options) -> a Language (data.language). has_lines: a value on each line. is_loose: a comma after the last one is fine, as it is wherever there are comments
--
-- A long array is read where it's looked at: where its items are is known from data.brackets. What is in brackets is passed over in the same way, so reading an array or object takes as long as it has items, whatever is in these.
-- What is broken goes on at the next comma, line or bracket, so that a syntax error takes only the item that it's in: no text reaches beyond its line, and a bracket that is never closed is known as that.
local brackets = require("data.brackets")
local edits = require("text.edit")
local json = require("web.json")
local language = require("data.language")
local parts = require("data.edit_parts")
local pieces = require("text.piece_tree")

--: local Entry = language.Entry
--: local Inside = language.ContainerContent
--: local Listed = language.Listed
--: local Doc = language.Doc
--: local Before = language.Before
--: local Pieces = pieces.PieceTree
--: local Edit = language.Edit
--: local New = language.New
--: local Part = edits.TextReplacement
--: Options = { has_lines = Boolean, is_loose = Boolean, pause = Optional(Function({}, {})) }
--: is_data_type(Options)
--: Span = { from = Number, to = Number }
-- Those of one list or record that go, by key, and between which places they are.
--: Group = { now = Inside, gone = Set(String), from = Number, to = Number }

local byte, find, max, min, sub = string.byte, string.find, math.max, math.min, string.sub

local QUOTE, SLASH, STAR, COMMA, COLON, NEWLINE = 34, 47, 42, 44, 58, 10
local OPENS = { [123] = "record", [91] = "list" } --: is(OPENS, Map(Number, String))
local CLOSES = { [125] = "record", [93] = "list" } --: is(CLOSES, Map(Number, String))
local CLOSER = { record = "}", list = "]" } --: is(CLOSER, Map(String, String))
local WORDS = { ["true"] = "yes or no", ["false"] = "yes or no", null = "nothing" } --: is(WORDS, Map(String, String))
local WHOLE, FAILED = language.WHOLE, parts.FAILED
local part, lines_between, margin, step_in, put_at, in_order, with = parts.create_part, parts.lines_between, parts.margin, parts.step_in, parts.put_at, parts.in_order, parts.apply_parts

-- Reading --------------------------------------------------------------------------------------
-- In here, places are those of Lua: from 1, and the last byte is one of it.

local function is_number(source)
	--: is(source, String)
	--: returns(Boolean)
	local whole, rest = source:match("^%-?(%d+)(.*)$")
	if not whole or not rest or #whole > 1 and byte(whole) == 48 then return false end
	return rest:gsub("^%.%d+", ""):gsub("^[eE][+-]?%d+", "") == ""
end

-- What is read of a text, which is one string only as far as somebody looks: `text` begins behind `lo` bytes.
--: Reader = { content = Pieces, length = Number, lo = Number, text = String }
local AT_ONCE = 16384

local function reader(content)
	--: is(content, Pieces)
	--: returns(Reader)
	return { content = content, length = content.byte_count, lo = 0, text = pieces.get_text_range(content, 0, AT_ONCE) }
end
local function load(r, p)
	--: is(r, Reader); is(p, Number)
	--: returns()
	local lo = p - 1 - (p - 1) % AT_ONCE
	if lo ~= r.lo then r.lo, r.text = lo, pieces.get_text_range(r.content, lo, lo + AT_ONCE) end
end
local function byte_at(r, p)
	--: is(r, Reader); is(p, Number)
	--: returns(Optional(Number))
	if p < 1 or p > r.length then return nil end
	if p <= r.lo or p > r.lo + AT_ONCE then load(r, p) end
	return byte(r.text, p - r.lo) or nil
end
-- The first of these bytes at or after p.
local function find_in(r, set, p)
	--: is(r, Reader); is(set, String); is(p, Number)
	--: returns(Optional(Number))
	while p <= r.length do
		load(r, p)
		local found = find(r.text, set, p - r.lo)
		if found then return r.lo + found end
		p = r.lo + AT_ONCE + 1
	end
	return nil
end
local function cut(r, from, to)
	--: is(r, Reader); is(from, Number); is(to, Number)
	--: returns(String)
	if from > r.lo and to <= r.lo + AT_ONCE then return sub(r.text, from - r.lo, to - r.lo) end
	return pieces.get_text_range(r.content, from - 1, to)
end
local function lines_in(r, from, to)
	--: is(r, Reader); is(from, Number); is(to, Number)
	--: returns(Number)
	return to < from and 0 or lines_between(cut(r, from, to), 1, to - from + 1)
end

-- Where a comment that begins at p ends, or nil if none does.
local function comment_end(r, p)
	--: is(r, Reader); is(p, Number)
	--: returns(Optional(Number))
	if byte_at(r, p) ~= SLASH then return nil end
	local next_ = byte_at(r, p + 1)
	if next_ == SLASH then return (find_in(r, "\n", p) or r.length + 1) - 1 end
	if next_ ~= STAR then return nil end
	local at = p + 1
	while true do
		local star = find_in(r, "%*", at + 1)
		if not star then return r.length end
		if byte_at(r, star + 1) == SLASH then return star + 1 end
		at = star
	end
end

-- The next that is neither space nor a comment; the comments on the way go into found.
local function skip(r, p, found)
	--: is(r, Reader); is(p, Number); is(found, Optional(List(Span)))
	--: returns(Number)
	while true do
		p = find_in(r, "[^ \t\r\n]", p) or r.length + 1
		local last = comment_end(r, p)
		if not last then return p end
		if found then found[#found + 1] = { from = p, to = last } end
		p = last + 1
	end
end

-- The quote that closes the text at p; or nil and the end of the line.
local function text_end(r, p)
	--: is(r, Reader); is(p, Number)
	--: returns(Optional(Number), Number)
	local at = p
	while true do
		local q = find_in(r, '["\\\n]', at + 1)
		if not q then return nil, r.length end
		local c = byte_at(r, q)
		if c == QUOTE then return q, q end
		if c == NEWLINE or byte_at(r, q + 1) == NEWLINE then return nil, c == NEWLINE and q - 1 or q end
		at = q + 1
	end
end

-- What is at p: its kind, its last byte, how many are in it, and what is wrong with it.
local function value_at(r, p)
	--: is(r, Reader); is(p, Number)
	--: returns(String, Number, Number, Optional(String))
	local c = byte_at(r, p) or 0
	if c == QUOTE then
		local closed, last = text_end(r, p)
		if not closed then return "mistake", last, 0, "Missing closing quote." end
		if type((json.parse(cut(r, p, closed)))) ~= "string" then
			-- Half of a pair is a text to most programs, though nobody can show it.
			local source = cut(r, p, closed)
			if not source:find("[%z\1-\31]") and not source:gsub("\\u%x%x%x%x", ""):gsub('\\["\\/bfnrt]', ""):find("\\", 1, true) then return "text", closed, 0, nil end
			return "mistake", closed, 0, "Invalid escape or control character."
		end
		return "text", closed, 0, nil
	end
	local kind = OPENS[c]
	if kind then
		local close = brackets.close(r.content, p, false)
		local closed, count = close.at and close.at + 1, close.count
		if not closed then return kind, r.length, count, "Missing closing " .. (CLOSER[kind] or "") end
		if CLOSES[byte_at(r, closed) or 0] ~= kind then return kind, closed, count, "Wrong closing bracket: expected " .. (CLOSER[kind] or "") end
		return kind, closed, count, nil
	end
	local last = (find_in(r, '[%s,{}%[%]":]', p) or r.length + 1) - 1
	if last < p then last = p end
	local source = cut(r, p, last)
	local word = WORDS[source]
	if word then return word, last, 0, nil end
	if is_number(source) then return "number", last, 0, nil end
	return "mistake", last, 0, "“" .. (#source > 40 and sub(source, 1, 40):gsub("[\192-\255][\128-\191]*$", "") .. "…" or source) .. "” isn't a valid value. Strings need quotes."
end

local function step_of(name)
	--: is(name, String)
	--: returns(String)
	return "/" .. language.escape_name_for_document_entry_key(name)
end


-- some: only so many entries of a list, from that place on, where the one with that index begins or the space before it.
--: Some = { p = Number, index = Number, most = Number }
local function read_inside(r, at, key, o, some)
	--: is(r, Reader); is(at, Number); is(key, String); is(o, Options); is(some, Optional(Some))
	--: returns(Listed)
	local pause = o.pause
	local kind = at == WHOLE and "file" or OPENS[byte_at(r, at + 1) or 0] or "file"
	local items, entries, names, p, comments_seen = {}, {}, {}, at + 2, false
	--: is(items, List(Entry)); is(entries, List(Entry)); is(names, Map(String, Number))
	if some then p = some.p elseif kind == "file" then p = 1 end
	local before = nil --: is(before, Optional(Entry))
	-- What comes after the last one, from where a comment behind it could stand.
	while true do
		if pause then pause() end
		local found = {} --: is(found, List(Span))
		local start = skip(r, p, found)
		local c = byte_at(r, start)
		local closes = c and CLOSES[c]
		comments_seen = comments_seen or #found > 0
		-- Those that belong to what comes next: right above it, or before it in its line.
		local attached, next_from = #found + 1, start
		if c and not (closes and kind ~= "file") then
			for i = #found, 1, -1 do
				local one = found[i]
				if not one or lines_in(r, one.to + 1, next_from) > 1 then break end
				attached, next_from = i, one.from
			end
		end
		local first = start
		for i, one in ipairs(found) do
			local is_line, before_now = byte_at(r, one.from + 1) == SLASH, before
			if i == 1 and before_now and lines_in(r, before_now.full_end_byte + 1, one.from) == 0 and (is_line or lines_in(r, one.to + 1, start) > 0 or closes) then
				before_now.trailing_comment, before_now.full_end_byte = cut(r, one.from, one.to), one.to
				if attached == 1 then attached = 2 end
			else
				if i >= attached then first = min(first, one.from) end
				items[#items + 1] = { key = key .. "/~c" .. (#items + 1), node_type = "comment", name = nil, name_from = one.from - 1, name_to = one.from - 1, value_from = one.from - 1, value_to = one.to, start_byte = one.from - 1, end_byte = one.to, first = one.from - 1, full_end_byte = one.to, index = 0, count = 0, comma = nil, has_above = false, trailing_comment = nil, error_message = nil, info_message = nil }
			end
		end
		if not c or closes and kind ~= "file" then
			if before and before.comma and not o.is_loose and not comments_seen and kind ~= "file" then before.error_message = before.error_message or "Trailing comma." end
			return { at = at, key = key, kind = kind, items = items, entries = entries, ends = c and start - 1 or r.length, is_closed = c ~= nil }
		end
		-- An entry -----------------------------------------------------------------------------------
		local index = #entries + (some and some.index or 1)
		local name, name_to, value_from, value_to, is, count, why = nil, start - 1, start, start - 1, "mistake", 0, nil
		--: is(name, Optional(String)); is(why, Optional(String)); is(is, String); is(count, Number); is(value_from, Number); is(value_to, Number); is(name_to, Number)
		if c == COMMA then
			value_to, why = start, "Extra comma."
		elseif kind == "file" and closes then
			value_to, why = start, "Unexpected closing bracket."
		elseif kind == "record" then
			local named = false
			if c == QUOTE then
				local closed, last = text_end(r, start)
				name_to = last
				local said = json.parse(cut(r, start, last))
				if type(said) == "string" then name = said else name = cut(r, start + 1, closed and last - 1 or last) end
				named = true
				if not closed then why = "Missing closing quote." end
			else
				local last = (find_in(r, '[%s:,{}%[%]"]', start) or r.length + 1) - 1
				if last >= start then name, name_to, named, why = cut(r, start, last), last, true, "Keys need quotes." end
			end
			if named then
				local colon = skip(r, name_to + 1, nil)
				if byte_at(r, colon) == COLON then
					value_from = skip(r, colon + 1, nil)
					local next_ = byte_at(r, value_from)
					if not next_ or next_ == COMMA or CLOSES[next_] then
						value_from, value_to = colon + 1, colon
						why = why or "Missing value."
					else
						local own = nil --: is(own, Optional(String))
						is, value_to, count, own = value_at(r, value_from)
						why = why or own
					end
				else
					value_from, value_to = name_to + 1, name_to
					why = why or "Missing colon and value."
				end
			else
				local _, last = value_at(r, start)
				value_to, why = last, "Missing key."
			end
		else
			is, value_to, count, why = value_at(r, start)
			if kind == "file" and index > 1 and not o.has_lines then why = why or "Only one top-level value is allowed." end
		end
		local step = kind == "record" and (name or "~n" .. index) or tostring(index - 1)
		local times = (names[step] or 0) + 1
		names[step] = times
		if times > 1 and name then why = why or "Duplicate key. Most parsers use the last one." end
		local own_key = key .. step_of(step) .. (times > 1 and "~d" .. times or "")
		local to, comma = value_to, nil
		--: is(comma, Optional(Number))
		if c ~= COMMA then
			local inner = {} --: is(inner, List(Span))
			local after = skip(r, value_to + 1, inner)
			local next_ = byte_at(r, after)
			local last_inner = inner[#inner]
			if next_ == COMMA then
				if kind == "file" then why = why or "Unexpected comma."
				-- What stands before the comma goes with the value.
				elseif last_inner then to, comments_seen = last_inner.to, true end
				comma = after - 1
			elseif next_ and not (CLOSES[next_] and kind ~= "file") then
				if lines_in(r, value_to + 1, after) > 0 then
					if kind ~= "file" then why = why or "Missing comma." end
				elseif not last_inner then
					value_to = max((find_in(r, "[,\n}%]]", after) or r.length + 1) - 1, after)
					while find(cut(r, value_to, value_to), "%s") do value_to = value_to - 1 end
					to, is, why = value_to, "mistake", why or "Only one value is allowed here."
					local then_ = skip(r, value_to + 1, nil)
					if byte_at(r, then_) == COMMA then comma = then_ - 1 end
				end
			end
		end
		local entry = { key = own_key, node_type = is, name = name, name_from = start - 1, name_to = name_to, value_from = value_from - 1, value_to = value_to, start_byte = start - 1, end_byte = to, first = first - 1, full_end_byte = comma and comma + 1 or to, index = index, count = count, comma = comma, has_above = first < start, trailing_comment = nil, error_message = why, info_message = nil }
		--: is(entry, Entry)
		entries[#entries + 1], items[#items + 1] = entry, entry
		before = entries[#entries]
		if some and #entries >= some.most then return { at = at, key = key, kind = kind, items = items, entries = entries, ends = 0, is_closed = true } end
		p = entry.full_end_byte + 1
	end
end

local function is_open_kind(kind)
	--: is(kind, String)
	--: returns(Boolean)
	return kind == "record" or kind == "list"
end

-- A list of so many bytes is only read where somebody looks, if it's plain, and so is a file with a value on each line.
local LONG = 32768

local function inside_of(r, at, key, o)
	--: is(r, Reader); is(at, Number); is(key, String); is(o, Options)
	--: returns(Inside)
	local has_lines = at == WHOLE
	local close = (has_lines and o.has_lines or not has_lines and OPENS[byte_at(r, at + 1) or 0] == "list") and r.length - at >= LONG and brackets.close(r.content, at + 1, has_lines) or nil
	local ends = has_lines and r.length or close and close.at
	if not close or not ends or not close.is_plain or ends - at < LONG then return language.create_container_content(read_inside(r, at, key, o, nil)) end
	local known, count = {}, close.count --: is(known, Map(Number, Entry))
	local function entry(i)
		--: is(i, Number)
		--: returns(Optional(Entry))
		if i < 1 or i > count then return nil end
		local there = known[i]
		if there then return there end
		local from = i == 1 and at or brackets.comma(r.content, at + 1, i - 1, has_lines)
		there = from and read_inside(r, at, key, o, { p = from + 2, index = i, most = 1 }).entries[1]
		if there then known[i] = there end
		return there
	end
	return { at = at, key = key, node_type = has_lines and "file" or "list", count = count, size = count, entry = entry, item = entry, item_at = function(place)
		--: is(place, Number)
		if place <= at then return 0 end
		local i = min(count, brackets.commas(r.content, at + 1, place, has_lines) + 1)
		local one = entry(i)
		return one and one.start_byte > place and i - 1 or i
	end, item_of = function(wanted)
		--: is(wanted, String)
		local i = sub(wanted, 1, #key + 1) == key .. "/" and tonumber(wanted:match("^%d+", #key + 2) or "") or nil
		return i and i < count and i + 1 or nil
	end, ends = ends, is_closed = not has_lines, listed = nil }
end

-- All that is wrong in what begins at `at` and is over at `to`, into found. known: what of it has been read already. Tells whether all that is in brackets ends where these do: with a text that isn't closed, it may not.
local function look(r, at, to, key, o, known, found)
	--: is(r, Reader); is(at, Number); is(to, Number); is(key, String); is(o, Options); is(known, Map(Number, Inside)); is(found, List(language.Mistake))
	--: returns(Boolean)
	local there = known[at]
	local listed = there and there.listed or read_inside(r, at, key, o, nil)
	local is_straight = at == WHOLE or listed.is_closed and listed.ends == to - 1 or not listed.is_closed and brackets.close(r.content, at + 1, false).at == nil
	for _, one in ipairs(listed.entries) do
		local why = one.error_message
		if why then found[#found + 1] = { byte_offset = one.value_from, error_message = why } end
		if is_open_kind(one.node_type) and one.count > 0 then is_straight = look(r, one.value_from, one.value_to, one.key, o, known, found) and is_straight end
	end
	return is_straight
end

-- Writing --------------------------------------------------------------------------------------
-- In here, places are those of data.language: from 0, and `to` isn't one of it any more.

local quoted = parts.quoted

-- text: what `inside` was read from; head: how the file begins.
local function colon_of(text, inside, head)
	--: is(text, String); is(inside, Listed); is(head, String)
	--: returns(String)
	for _, one in ipairs(inside.entries) do
		local between = one.name and sub(text, one.name_to + 1, one.value_from) or ""
		if between:find("^[ \t]*:[ \t]*$") then return between end
	end
	return head:match('^[^\n]-"([ \t]*:[ \t]*)["%d{%[tfn-]') or head:match('\n[ \t]*"[^"\n]*"([ \t]*:[ \t]*)["%d{%[tfn-]') or ": "
end

-- A part of the text with some neighbors in one list or record, whose places are counted from where it begins, at `lo`. first: the index of the first of them.
--: Window = { text = String, lo = Number, now = Listed, first = Number }
-- So far a line is looked through for its beginning and its end; what is longer isn't in lines.
local LINE = 65536

local function line_from(r, at)
	--: is(r, Reader); is(at, Number)
	--: returns(Number)
	at = max(0, at)
	for from = at, max(0, at - LINE), -1 do if from == 0 or byte_at(r, from) == NEWLINE then return from end end
	-- With something before it, so that it isn't taken for the first in its line.
	local from = at - 1
	while from > 0 and find(cut(r, from + 1, from + 1), "%s") do from = from - 1 end
	return from
end
local function line_to(r, at)
	--: is(r, Reader); is(at, Number)
	--: returns(Number)
	local newline = find(cut(r, at + 1, min(r.length, at + LINE)), "\n", 1, true)
	return newline and at + newline or min(r.length, at + LINE)
end

-- The entries from i to j, or all, if what they are in was read at once.
local function window(r, inside, i, j, o)
	--: is(r, Reader); is(inside, Inside); is(i, Number); is(j, Number); is(o, Options)
	--: returns(Window)
	local listed, lo, hi, first = inside.listed, 0, r.length, 1
	if listed then
		if inside.at ~= WHOLE then lo, hi = line_from(r, inside.at), line_to(r, inside.ends) end
	else
		i, j = max(1, i), min(inside.count, j)
		local from = inside.entry(i)
		first = i
		listed = read_inside(r, inside.at, inside.key, o, { p = (from and from.start_byte or 0) + 1, index = i, most = j - i + 1 })
		local last = listed.entries[#listed.entries]
		lo = line_from(r, i == 1 and inside.at or from and from.start_byte or 0)
		hi = line_to(r, j == inside.count and inside.ends or last and last.full_end_byte or 0)
	end
	local items, entries = {}, {}
	--: is(items, List(Entry)); is(entries, List(Entry))
	for k, one in ipairs(listed.items) do
		local own = lo == 0 and one or language.copy_document_entry_with_shifted_byte_positions(one, -lo)
		items[k] = own
		if own.node_type ~= "comment" then entries[#entries + 1] = own end
	end
	return { text = cut(r, lo + 1, hi), lo = lo, now = { at = inside.at - lo, key = inside.key, kind = inside.node_type, items = items, entries = entries, ends = inside.ends - lo, is_closed = inside.is_closed }, first = first }
end

return function(o)
	--: is(o, Options)
	-- What was read last to see whether an edit is right, as that is asked for right after it's done.
	local checked = nil --: is(checked, Optional({ r = Reader, inside = Inside }))

	-- What an entry is, without where it is: its name and its value as they are written.
	--: Meant = { name = String, value = String }
	local function meant_by(text, one)
		--: is(text, String); is(one, Entry)
		--: returns(Meant)
		return { name = sub(text, one.name_from + 1, one.name_to), value = sub(text, one.value_from + 1, one.value_to) }
	end
	local function wanted_of(w)
		--: is(w, Window)
		--: returns(List(Meant))
		local wanted = {} --: is(wanted, List(Meant))
		for i, one in ipairs(w.now.entries) do wanted[i] = meant_by(w.text, one) end
		return wanted
	end
	-- The text with these parts, whose places are counted from lo.
	local function changed(content, lo, made)
		--: is(content, Pieces); is(lo, Number); is(made, List(Part))
		--: returns(Pieces)
		for i = #made, 1, -1 do
			local one = made[i]
			if one then content = pieces.replace_text_range(content, lo + one.pos, lo + one.pos + #one.removed, one.inserted) end
		end
		return content
	end
	local function comments_of(inside)
		--: is(inside, Inside)
		--: returns(Number)
		local listed = inside.listed
		return listed and parts.comments_in(listed) or 0
	end
	-- The edit, if the text then says just that in this part of the list or record, which is as long as it has to be and closes where it did. All else is the same text, and so it says the same. about: which of `wanted` it was about.
	local function done(r, inside, w, made, wanted, lost, about)
		--: is(r, Reader); is(inside, Inside); is(w, Window); is(made, List(Part)); is(wanted, List(Meant)); is(lost, Number); is(about, Number)
		--: returns(Optional(Edit), Optional(String))
		made = in_order(made)
		local first, last, by = made[1], made[#made], 0
		if not first or not last then return nil, parts.NO_CHANGE end
		local at = 0
		for _, one in ipairs(made) do
			if one.pos < at then return nil, FAILED end
			by, at = by + #one.inserted - #one.removed, one.pos + #one.removed
		end
		if w.lo + first.pos <= inside.at or w.lo + last.pos + #last.removed > inside.ends then return nil, FAILED end
		local new = reader(changed(r.content, w.lo, made))
		local now = inside_of(new, inside.at, inside.key, o)
		checked = { r = new, inside = now }
		if now.node_type ~= inside.node_type or now.is_closed ~= inside.is_closed or now.ends ~= inside.ends + by or now.count ~= inside.count - #w.now.entries + #wanted or comments_of(now) ~= comments_of(inside) - lost then return nil, FAILED end
		for i, want in ipairs(wanted) do
			local one = now.entry(w.first - 1 + i)
			if not one or cut(new, one.name_from + 1, one.name_to) ~= want.name or cut(new, one.value_from + 1, one.value_to) ~= want.value then return nil, FAILED end
		end
		local one = now.entry(w.first - 1 + about)
		local out = {} --: is(out, List(Part))
		for i, each in ipairs(made) do out[i] = { pos = w.lo + each.pos, removed = each.removed, inserted = each.inserted } end
		return { parts = out, key = one and one.key or nil, after = one and one.value_from or inside.at, lost = lost }, nil
	end

	-- What is wrong now, by what was wrong before: only what is around the change is looked at.
	local function carried(r, inside, known, before)
		--: is(r, Reader); is(inside, Function({ Number, String }, { Inside })); is(known, Map(Number, Inside)); is(before, Before)
		--: returns(Optional(List(language.Mistake)))
		local all, from, to, by = before.doc.found(), before.from, before.to, before.by
		if not all then return nil end
		-- The innermost that has the change in it, and closes where it did.
		local a, b = before.doc.get_container_content(WHOLE, ""), inside(WHOLE, "")
		while true do
			local x, y = a.item(a.item_at(from)), b.item(b.item_at(from))
			if not x or not y or x.node_type ~= y.node_type or not is_open_kind(x.node_type) or x.error_message or y.error_message or x.value_from ~= y.value_from or x.value_from >= from or to >= x.value_to or y.value_to ~= x.value_to + by then break end
			a, b = before.doc.get_container_content(x.value_from, x.key), inside(y.value_from, y.key)
			if b.ends ~= y.value_to - 1 then return nil end
		end
		-- What is looked at again in it, and in that text as it was.
		local i, lo, hi = 1, a.at + 1, a.at == WHOLE and math.huge or a.ends + 1
		if not a.listed and not b.listed then
			i = max(1, a.item_at(from) - 1)
			local first, last = a.entry(i), a.entry(a.item_at(to) + 1)
			if i > 1 and first then lo = first.start_byte end
			if last then hi = last.full_end_byte end
		end
		-- The first that was at or after this place.
		local function first_at(place)
			--: is(place, Number)
			--: returns(Number)
			local low, high = 1, #all + 1
			while low < high do
				local middle = math.floor((low + high) / 2)
				local one = all[middle]
				if one and one.byte_offset < place then low = middle + 1 else high = middle end
			end
			return low
		end
		local out = {} --: is(out, List(language.Mistake))
		-- Those that were between two places, further on by `off`.
		local function take(from_, to_, off)
			--: is(from_, Number); is(to_, Number); is(off, Number)
			--: returns()
			for k = first_at(from_), #all do
				local one = all[k]
				if not one or one.byte_offset >= to_ then break end
				out[#out + 1] = off == 0 and one or { byte_offset = one.byte_offset + off, error_message = one.error_message }
			end
		end
		take(0, lo, 0)
		while true do
			local one = b.entry(i)
			if not one or one.start_byte >= hi + by then break end
			local why = one.error_message
			if why then out[#out + 1] = { byte_offset = one.value_from, error_message = why } end
			if is_open_kind(one.node_type) and one.count > 0 then
				local off = one.value_from >= to + by and by or 0
				local was = (off ~= 0 or one.value_to <= from or by == 0 and one.value_from >= to) and a.item(a.item_at(one.value_from - off)) or nil
				if was and was.node_type == one.node_type and was.value_from == one.value_from - off and was.value_to == one.value_to - off then
					-- What isn't closed can miss something behind its last byte.
					take(was.value_from + 1, was.value_to == before.doc.content.byte_count and math.huge or was.value_to, off)
				
				elseif not look(r, one.value_from, one.value_to, one.key, o, known, out) then return nil end
			end
			i = i + 1
		end
		take(hi, math.huge, by)
		return out
	end

	local function read(content, before)
		--: is(content, Pieces); is(before, Optional(Before))
		--: returns(Doc)
		local r, known, was = reader(content), {}, checked --: is(known, Map(Number, Inside))
		if was and pieces.is_equal(was.r.content, content) then
			r, known[was.inside.at] = was.r, was.inside
		end
		local function inside(at, key)
			--: is(at, Number); is(key, String)
			--: returns(Inside)
			local there = known[at]
			if not there or there.key ~= key then
				there = inside_of(r, at, key, o)
				known[at] = there
			end
			return there
		end
		local function around(place)
			--: is(place, Number)
			--: returns(List(Entry))
			local out, now = {}, inside(WHOLE, "")
			--: is(out, List(Entry))
			while true do
				local one = now.item(max(1, now.item_at(place)))
				if not one then return out end
				out[#out + 1] = one
				if not is_open_kind(one.node_type) or place <= one.value_from or place >= one.value_to then return out end
				now = inside(one.value_from, one.key)
			end
		end
		-- The list or record that an entry is in.
		local function above(entry)
			--: is(entry, Entry)
			--: returns(Optional(Inside))
			local path = around(entry.start_byte)
			for i, one in ipairs(path) do
				if one.key == entry.key then
					local over = path[i - 1]
					return over and inside(over.value_from, over.key) or inside(WHOLE, "")
				end
			end
			return nil
		end
		-- How the file begins, for what it's written like.
		local function head()
			--: returns(String)
			return cut(r, 1, min(r.length, LINE))
		end
		local mistakes, is_straight = nil, true --: is(mistakes, Optional(List(language.Mistake)))
		local function find_mistakes(pause)
			--: is(pause, Optional(Function({}, {})))
			--: returns(List(language.Mistake))
			local there = mistakes
			if there then return there end
			local found = {} --: is(found, List(language.Mistake))
			-- Others read in between, so it has its own place in the text.
			local own = pause and { has_lines = o.has_lines, is_loose = o.is_loose, pause = pause } or o --: is(own, Options)
			local so = look(pause and reader(content) or r, WHOLE, r.length, "", own, known, found)
			mistakes, is_straight = found, so
			return found
		end
		if before then mistakes = carried(r, inside, known, before) end
		local doc = nil --: is(doc, Optional(Doc))
		local own = { content = content, get_text_range = function(from, to) return cut(r, from + 1, to) end, whole = function() return pieces.get_text(content) end, get_container_content = inside, around = around, mistakes = find_mistakes, apart = function() return read(content, nil) end, found = function() return is_straight and mistakes or nil end, set = function(entry, source)
			--: is(entry, Entry); is(source, String)
			local now = above(entry)
			if not now then return nil, FAILED end
			local w = window(r, now, entry.index - 1, entry.index + 1, o)
			local text, i = w.text, entry.index - w.first + 1
			local one = w.now.entries[i]
			if not one then return nil, FAILED end
			source = put_at(source, (margin(text, one.start_byte)), step_in(head()))
			local wanted, made = wanted_of(w), { part(text, one.value_from, one.value_to, source) }
			local want = wanted[i]
			if want then want.value = source end
			-- Where a colon or the space after it was missing, too.
			if one.name and not sub(text, one.name_to + 1, one.value_from):find(":", 1, true) then made[1] = part(text, one.name_to, one.value_to, colon_of(text, w.now, head()) .. source)
			elseif one.name and one.value_from == one.value_to and sub(text, one.value_from, one.value_from) == ":" then made[1] = part(text, one.value_from, one.value_to, (colon_of(text, w.now, head()):match(":(.*)$") or "") .. source) end
			local edit, why = done(r, now, w, made, wanted, 0, i)
			local first, was = made[1], doc
			if edit or entry.node_type ~= "mistake" or not first or not was then return edit, why end
			-- What is broken may become several, or something that is less broken, as long as it's that alone.
			local by, at = #first.inserted - #first.removed, w.lo + first.pos
			if first.inserted == first.removed then return nil, why end
			find_mistakes(nil)
			local then_ = read(changed(content, w.lo, made), { doc = was, from = at, to = at + #first.removed, by = by })
			local there = then_.get_container_content(now.at, now.key)
			if there.is_closed ~= now.is_closed or there.ends ~= now.ends + by or #then_.mistakes(nil) > #find_mistakes(nil) then return nil, why end
			local new = there.entry(entry.index)
			return { parts = { { pos = at, removed = first.removed, inserted = first.inserted } }, key = new and new.key, after = new and new.value_from or now.at, lost = 0 }, nil
		end, set_all = function(all)
			--: is(all, List(language.Value))
			local made, groups, order = {}, {}, {}
			--: is(made, List(Part)); is(groups, Map(String, List(language.Value))); is(order, List(Inside))
			for _, one in ipairs(all) do
				local now = above(one.entry)
				if not now then return nil, FAILED end
				local group = groups[now.key] or {} --: is(group, List(language.Value))
				group[#group + 1] = one
				if #group == 1 then groups[now.key], order[#order + 1] = group, now end
			end
			local key, after, step = nil, 0, step_in(head()) --: is(key, Optional(String)); is(after, Number)
			for _, now in ipairs(order) do
				local group, from, to = groups[now.key] or {}, math.huge, 0 --: is(group, List(language.Value)); is(from, Number)
				for _, one in ipairs(group) do from, to = min(from, one.entry.index), max(to, one.entry.index) end
				local w = window(r, now, from - 1, to + 1, o)
				local wanted, own = wanted_of(w), {} --: is(own, List(Part))
				for _, one in ipairs(group) do
					local i = one.entry.index - w.first + 1
					local entry, want = w.now.entries[i], wanted[i]
					if not entry or not want then return nil, FAILED end
					want.value = put_at(one.source, (margin(w.text, entry.start_byte)), step)
					own[#own + 1] = part(w.text, entry.value_from, entry.value_to, want.value)
				end
				local edit, why = done(r, now, w, own, wanted, 0, from - w.first + 1)
				if not edit and why ~= parts.NO_CHANGE then return nil, why end
				for _, one in ipairs(edit and edit.parts or {}) do made[#made + 1] = one end
				if edit and not key then key, after = edit.key, edit.after end
			end
			if #made == 0 then return nil, parts.NO_CHANGE end
			return { parts = in_order(made), key = key, after = after, lost = 0 }, nil
		end, rename = function(entry, name)
			--: is(entry, Entry); is(name, String)
			local now = above(entry)
			if not now or now.node_type ~= "record" then return nil, "Array items have no key." end
			for _, one in ipairs(language.entries(now)) do if one.name == name and one.index ~= entry.index then return nil, "“" .. name .. "” already exists." end end
			local w, source = window(r, now, entry.index, entry.index, o), quoted(name)
			local wanted, one = wanted_of(w), w.now.entries[entry.index]
			local want = wanted[entry.index]
			if not one or not want then return nil, FAILED end
			want.name = source
			return done(r, now, w, { part(w.text, one.name_from, one.name_to, source .. (one.name and "" or ": ")) }, wanted, 0, entry.index)
		end, move = function(entry, by)
			--: is(entry, Entry); is(by, Number)
			local now = above(entry)
			if not now or not now.entry(entry.index + by) then return nil, "Can't move further." end
			local from = min(entry.index, entry.index + by)
			local w = window(r, now, from - 1, max(entry.index, entry.index + by) + 1, o)
			local i, j = entry.index - w.first + 1, entry.index + by - w.first + 1
			local a, b = w.now.entries[min(i, j)], w.now.entries[max(i, j)]
			if not a or not b then return nil, FAILED end
			local wanted = wanted_of(w)
			wanted[min(i, j)], wanted[max(i, j)] = meant_by(w.text, b), meant_by(w.text, a)
			return done(r, now, w, parts.move(w.text, a, b), wanted, 0, j)
		end, remove = function(all)
			--: is(all, List(Entry))
			local made, lost, groups, of = {}, 0, {}, {}
			--: is(made, List(Part)); is(groups, List(Group)); is(of, Map(String, Number))
			local sorted = {} --: is(sorted, List(Entry))
			for i, one in ipairs(all) do sorted[i] = one end
			table.sort(sorted, function(a, b)
				if a.start_byte ~= b.start_byte then return a.start_byte < b.start_byte end
				return a.end_byte > b.end_byte
			end)
			local ends = -1
			for _, entry in ipairs(sorted) do
				-- It goes with another that it's in.
				if entry.end_byte <= ends then continue end
				ends = entry.end_byte
				local now = above(entry)
				if now then
					local i = of[now.key] or #groups + 1
					local group = groups[i]
					if not group then
						group = { now = now, gone = {}, from = entry.index, to = entry.index } --: is(group, Group)
					end
					group.gone[entry.key], group.from, group.to = true, min(group.from, entry.index), max(group.to, entry.index)
					groups[i], of[now.key] = group, i
				end
			end
			local key, after = nil, 0 --: is(key, Optional(String)); is(after, Number)
			for _, group in ipairs(groups) do
				local gone, w = group.gone, window(r, group.now, group.from - 1, group.to + 1, o)
				local now, wanted, first_gone = w.now, {}, #w.now.entries + 1
				--: is(wanted, List(Meant))
				for i, one in ipairs(now.entries) do if gone[one.key] then first_gone = min(first_gone, i) else wanted[#wanted + 1] = meant_by(w.text, one) end end
				-- Where only comments go, it's about what came after the first of them.
				for i, one in ipairs(now.items) do
					local next_ = gone[one.key] and one.node_type == "comment" and now.items[i + 1]
					if next_ and next_.index > 0 then first_gone = min(first_gone, next_.index) end
				end
				local own, own_lost = parts.remove(w.text, now, gone)
				local edit, why = done(r, group.now, w, own, wanted, own_lost, min(first_gone, #wanted))
				if not edit then return nil, why end
				for _, one in ipairs(edit.parts) do made[#made + 1] = one end
				lost = lost + own_lost
				if not key then key, after = edit.key or now.key ~= "" and now.key or nil, edit.after end
			end
			return { parts = in_order(made), key = key, after = after, lost = lost }, nil
		end, add = function(at, key, after, new)
			--: is(at, Number); is(key, String); is(after, Number); is(new, List(New))
			local now = inside(at, key)
			local w, begin = window(r, now, after, after + 1, o), window(r, now, 1, 20, o)
			local text, i = w.text, after - w.first + 1
			local wanted, names, step, colon = wanted_of(w), {}, step_in(head()), colon_of(text, w.now, head())
			--: is(names, Set(String))
			if now.node_type == "file" and now.count + #new > 1 and not o.has_lines then return nil, "Only one top-level value is allowed." end
			if now.node_type == "record" then for _, one in ipairs(w.now.entries) do names[one.name or ""] = true end end
			local before, next_, sources = w.now.entries[i], w.now.entries[i + 1], {}
			--: is(sources, List(String))
			local first, in_lines = begin.now.entries[1], now.node_type == "file"
			if first then in_lines = in_lines or parts.are_in_lines(begin.text, begin.now)
			-- As others in this file, or if it's all there is.
			else in_lines = in_lines or head():find("[{%[,][ \t]*\r?\n") ~= nil or not find_in(r, "%S", now.ends + 2) end
			local space = ""
			if now.node_type ~= "file" then space = before and margin(text, before.first) or first and margin(begin.text, first.first) or margin(text, w.now.at) .. step end
			for k, one in ipairs(new) do
				local name = one.name
				if now.node_type == "record" then
					if not name then return nil, "Items here need a key." end
					local own, n = name, 2
					while names[own] do own, n = name .. " " .. n, n + 1 end
					names[own] = true
					name = quoted(own)
				else name = nil end
				local value = put_at(one.source, space, step)
				table.insert(wanted, i + k, { name = name or "", value = value })
				sources[k] = name and name .. colon .. value or value
			end
			local made = {} --: is(made, List(Part))
			if now.node_type == "file" then
				local place = before and before.full_end_byte or next_ and next_.first or #text
				made[1] = part(text, place, place, (before and "\n" or "") .. table.concat(sources, "\n") .. (next_ and not before and "\n" or ""))
			else made = parts.add_entries(text, w.now, i, sources, space, in_lines) end
			return done(r, now, w, made, wanted, 0, i + #new)
		end, add_all = function(places)
			--: is(places, List(language.Place))
			local made, first, now = {}, nil, doc --: is(made, List(Part)); is(first, Optional(Edit))
			for _, one in ipairs(places) do
				local edit, why = nil, FAILED --: is(edit, Optional(Edit)); is(why, Optional(String))
				if now then edit, why = now.add(one.at, one.key, one.after, one.new) end
				if not edit then return nil, why end
				for _, each in ipairs(edit.parts) do made[#made + 1] = each end
				first = first or edit
			end
			if not first then return nil, parts.NO_CHANGE end
			return { parts = in_order(made), key = first.key, after = first.after, lost = 0 }, nil
		end }
		--: is(own, Doc)
		doc = own
		return own
	end

	local function whole_of(source)
		--: is(source, String)
		--: returns(Listed, Number)
		local options, found = { has_lines = true, is_loose = true }, {} --: is(options, Options); is(found, List(language.Mistake))
		local r = reader(pieces.from_text(source))
		look(r, WHOLE, r.length, "", options, {}, found)
		return read_inside(r, WHOLE, "", options, nil), #found
	end
	local own = { read = read, typed_of = function(doc, entry)
		--: is(doc, Doc); is(entry, Entry)
		local source = doc.get_text_range(entry.value_from, entry.value_to)
		if entry.node_type ~= "text" then return source, true end
		local said = json.parse(source)
		if type(said) ~= "string" or said:find("[%z\1-\31]") then return source, true, type(said) == "string" and said or nil end
		return said, false
	end, glimpse = function(doc, entry)
		--: is(doc, Doc); is(entry, Entry)
		return (doc.get_text_range(entry.value_from, min(entry.value_to, entry.value_from + 400)):gsub("%s+", " "))
	end, source_of = function(typed, kind)
		--: is(typed, String); is(kind, String)
		if kind == "text" then return quoted(typed), "text" end
		local bare = typed:match("^%s*(.-)%s*$") or typed
		if kind == "number" then
			if is_number(bare) then return bare, "number" end
			return nil, "“" .. typed .. "” isn't a valid JSON number."
		end
		local found, wrong = whole_of(bare)
		local one = found.entries[1]
		if one and #found.entries == 1 and wrong == 0 and #found.items == 1 and one.error_message == nil then return bare, one.node_type end
		if kind == "mistake" and bare:find('[%[%]{}",:]') then return bare, "mistake" end
		-- What looks like more than a word was meant as more.
		if OPENS[byte(bare) or 0] or byte(bare) == QUOTE then return nil, one and one.error_message or "Invalid JSON." end
		return quoted(typed), "text"
	end, copied = function(doc, all)
		--: is(doc, Doc); is(all, List(Entry))
		local step, lines, have_names = step_in(doc.get_text_range(0, LINE)), {}, #all > 0
		--: is(lines, List(String))
		for _, one in ipairs(all) do have_names = have_names and one.name ~= nil end
		for i, one in ipairs(all) do
			local name, value = one.name, put_at(doc.get_text_range(one.value_from, one.value_to), have_names and step or "", step)
			lines[i] = have_names and name and quoted(name) .. ": " .. value or value
		end
		if not have_names then return table.concat(lines, "\n") end
		local only = lines[1]
		if only and #lines == 1 and not only:find("\n", 1, true) then return "{ " .. only .. " }" end
		return "{\n" .. step .. table.concat(lines, ",\n" .. step) .. "\n}"
	end, pieces = function(pasted, needs_names)
		--: is(pasted, String); is(needs_names, Boolean)
		pasted = pasted:gsub("\r\n", "\n")
		local found, wrong = whole_of(pasted)
		if wrong > 0 or #found.entries == 0 then
			pasted = "{" .. pasted .. "\n}"
			found, wrong = whole_of(pasted)
			if wrong > 0 then return nil, "Can't paste: this isn't JSON." end
		end
		local out = {} --: is(out, List(New))
		for _, one in ipairs(found.entries) do
			if needs_names then
				if one.node_type ~= "record" then return nil, "Can't paste here: items need a key." end
				for _, inner in ipairs(read_inside(reader(pieces.from_text(pasted)), one.value_from, "", o, nil).entries) do out[#out + 1] = { name = inner.name, source = sub(pasted, inner.value_from + 1, inner.value_to) } end
			else out[#out + 1] = { name = nil, source = sub(pasted, one.value_from + 1, one.value_to) } end
		end
		if #out == 0 then return nil, "Nothing to paste." end
		return out, nil
	end } --: is(own, language.Language)
	return own
end
