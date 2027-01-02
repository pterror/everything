-- TOML (https://toml.io/en/v1.0.0, and what 1.1 allows besides: lines and a last comma in `{ }`, times without seconds) as it's written: what is in it, with the place of everything, also if something is wrong with it.
--
--   toml_read.read(text) -> tree.Read. Its root has one node, the record that a file is
--   toml_read.is_number(source), toml_read.is_date(source)
-- Node.style of texts: '"', "'", '"""', "'''". Of lists and records: "flow" in brackets; "root"; "header" for one with a line `[a]`; "implied" for one that only the lines of others speak of, as a in `[a.b]`; "dotted" for a in
-- `a.b = 1`; "tables" for the list that lines `[[a]]` make, and "table" for each of these.
-- Node.spots: all places of its key. Node.spans: the lines that say something of it, with the comments right above and behind them; for one that has a line in brackets, all up to the next such line.
-- What begins in a line in brackets has its value from behind its name on, so that each of them has another place.
local language = require("data.language")
local tree = require("data.syntax_tree")
local utf8 = require("unicode.utf8")

local M = {}

--: local Entry = language.Entry
--: local Node = tree.Node
--: local Span = tree.Span
-- names: of the entries of each record. at: from 1.
--: Reading = { text = String, comments = List(Span), names = Map(Node, Map(String, Node)) }
--: Key = { name = String, from = Number, to = Number }

local byte, find, max, sub = string.byte, string.find, math.max, string.sub
M.TWICE = "Duplicate key."

function M.is_number(source)
	--: is(source, String)
	--: returns(Boolean)
	local rest = source:gsub("^[-+]", "")
	if rest == "inf" or rest == "nan" then return true end
	if find(source, "__", 1, true) or find(source, "_$") or find(source, "^[-+]?_") then return false end
	if find(source, "^0x%x[%x_]*$") or find(source, "^0o[0-7][0-7_]*$") or find(source, "^0b[01][01_]*$") then return true end
	local whole, more = rest:match("^(%d[%d_]*)(.*)$")
	if not whole or not more or #whole > 1 and byte(whole) == 48 then return false end
	return more:gsub("^%.%d[%d_]*", ""):gsub("^[eE][-+]?%d[%d_]*", "") == ""
end

local function is_time(source)
	--: is(source, String)
	--: returns(Boolean)
	return find(source, "^%d%d:%d%d$") ~= nil or find(source, "^%d%d:%d%d:%d%d$") ~= nil or find(source, "^%d%d:%d%d:%d%d%.%d+$") ~= nil
end
function M.is_date(source)
	--: is(source, String)
	--: returns(Boolean)
	if is_time(source) or find(source, "^%d%d%d%d%-%d%d%-%d%d$") then return true end
	local rest = source:match("^%d%d%d%d%-%d%d%-%d%d[Tt ](.+)$")
	return rest ~= nil and is_time((rest:gsub("[Zz]$", ""):gsub("[-+]%d%d:%d%d$", "")))
end

local function line_end(text, p)
	--: is(text, String); is(p, Number)
	--: returns(Number)
	local last = (find(text, "\n", p, true) or #text + 1) - 1
	return byte(text, last) == 13 and last >= p and last - 1 or last
end

local function broken(text, from, to, why)
	--: is(text, String); is(from, Number); is(to, Number); is(why, String)
	--: returns(Node)
	while to >= from and find(sub(text, to, to), "%s") do to = to - 1 end
	local node = tree.new("mistake", from - 1, to)
	node.value, node.entry.error_message = sub(text, from, to), why
	return node
end

local ESCAPES = { b = "\b", t = "\t", n = "\n", f = "\f", r = "\r", e = "\27", ['"'] = '"', ["\\"] = "\\" } --: is(ESCAPES, Map(String, String))
local HEX = { x = 2, u = 4, U = 8 } --: is(HEX, Map(String, Number))
local function unescaped(text)
	--: is(text, String)
	--: returns(Optional(String))
	local out, from = {}, 1
	--: is(out, List(String))
	while true do
		local stop = find(text, "\\", from, true)
		out[#out + 1] = sub(text, from, (stop or 0) - 1)
		if not stop then return table.concat(out) end
		local letter = sub(text, stop + 1, stop + 1)
		local hex, known = HEX[letter], ESCAPES[letter]
		if known then out[#out + 1], from = known, stop + 2
		elseif hex then
			local digits = sub(text, stop + 2, stop + 1 + hex)
			local code = #digits == hex and not find(digits, "%X") and tonumber(digits, 16)
			if not code or code > 0x10FFFF or code >= 0xD800 and code < 0xE000 then return nil end
			out[#out + 1], from = utf8.encode_code_point(code), stop + 2 + hex
		else
			-- At the end of a line, it takes all space away up to what comes next.
			local after = text:match("^[ \t]*\r?\n%s*()", stop + 1)
			if not after then return nil end
			from = after
		end
	end
end

-- The text in quotes at p, and what comes after it.
local function quoted(text, p)
	--: is(text, String); is(p, Number)
	--: returns(Node, Number)
	local mark = sub(text, p, p)
	local is_long = sub(text, p, p + 2) == mark:rep(3)
	local at, closed = p + (is_long and 3 or 1), nil
	--: is(closed, Optional(Number))
	local limit = is_long and #text or line_end(text, p)
	while true do
		local q = find(text, mark == '"' and '["\\]' or "'", at)
		if not q or q > limit then break end
		if byte(text, q) == 92 then at = q + 2
		elseif not is_long then
			closed = q
			break
		elseif sub(text, q, q + 2) == mark:rep(3) then
			-- One or two before the end belong to it.
			closed = q + 2
			while closed < q + 4 and sub(text, closed + 1, closed + 1) == mark do closed = closed + 1 end
			break
		else at = q + 1 end
	end
	if not closed then
		local last = line_end(text, p)
		return broken(text, p, last, "Missing closing quote."), last + 1
	end
	local inner = is_long and sub(text, p + 3, closed - 3):gsub("^\r?\n", "") or sub(text, p + 1, closed - 1)
	local value = mark == '"' and unescaped(inner) or mark == "'" and inner or nil
	if not value then return broken(text, p, closed, "Invalid escape after a \\."), closed + 1 end
	local node = tree.new("text", p - 1, closed)
	node.value, node.style = value, is_long and mark:rep(3) or mark
	return node, closed + 1
end

-- `a."b c".d` at p, and what comes after it. nil and why.
local function key_at(text, p)
	--: is(text, String); is(p, Number)
	--: returns(Optional(List(Key)), Number, Optional(String))
	local out, at = {}, p
	--: is(out, List(Key))
	while true do
		local c = sub(text, at, at)
		if c == '"' or c == "'" then
			local node, after = quoted(text, at)
			if node.node_type ~= "text" or #node.style > 1 then return nil, at, node.entry.error_message or "A key can't span lines." end
			out[#out + 1], at = { name = node.value, from = at - 1, to = after - 1 }, after
		else
			local name, after = text:match("^([%w_%-]+)()", at)
			if not name or not after then return nil, at, #out > 0 and "Missing key after the dot." or "Missing key." end
			out[#out + 1], at = { name = name, from = at - 1, to = after - 1 }, after
		end
		local dot = text:match("^[ \t]*%.[ \t]*()", at)
		if not dot then return out, at, nil end
		at = dot
	end
end

local function put(r, over, key, node)
	--: is(r, Reading); is(over, Node); is(key, Key); is(node, Node)
	--: returns()
	local names = r.names[over] or {}
	if not names[key.name] then names[key.name] = node end
	r.names[over] = names
	local entry = node.entry
	entry.name, entry.name_from, entry.name_to, entry.start_byte, entry.first = key.name, key.from, key.to, key.from, key.from
	tree.add_spot(node, { from = key.from, to = key.to })
	node.over = over
	-- Something may be put into what has a value already.
	if not tree.is_holder(over) then over.items = { unpack(over.items) } end
	over.items[#over.items + 1] = node
end

-- A record that is there because of a name in the way to another.
local function between(key, style)
	--: is(key, Key); is(style, String)
	--: returns(Node)
	local node = tree.new("record", key.to, key.to)
	node.style = style
	return node
end

local assign
local function value_at(r, p)
	--: is(r, Reading); is(p, Number)
	--: returns(Node, Number)
	local text = r.text
	local c = byte(text, p) or 0
	if c == 34 or c == 39 then return quoted(text, p) end
	if c == 91 or c == 123 then
		local is_list = c == 91
		local closer = is_list and "]" or "}"
		local node, at, before = tree.new(is_list and "list" or "record", p - 1, p), p + 1, nil
		--: is(before, Optional(Entry))
		node.style = "flow"
		local function ended(last, why)
			--: is(last, Number); is(why, Optional(String))
			--: returns(Node, Number)
			return tree.finish_bracketed_syntax_tree_node(node, last, why, r.comments)
		end
		while true do
			at = find(text, "[^ \t\r\n]", at) or #text + 1
			local mark = sub(text, at, at)
			-- A bracket that is never closed doesn't take the lines after it that are clearly something else.
			local is_next = find(sub(text, max(1, at - 1), at - 1), "\n") and (find(text, "^%[+[%w_%-%.\"' ]+%]+[ \t]*[\r\n#]", at) and not is_list or is_list and find(text, "^[%w_%-%.]+[ \t]*=", at) or find(text, "^%[%[?[%a_][%w_%-%.]*%]%]?[ \t]*\r?\n[%w_%-]+[ \t]*=", at))
			if mark == "" or is_next then
				local last = at - 1
				while find(sub(text, last, last), "%s") do last = last - 1 end
				return ended(last, "Missing closing " .. closer .. ".")
			end
			if mark == closer then return ended(at, nil) end
			if mark == "#" then
				local last = line_end(text, at)
				node.comments[#node.comments + 1] = { from = at - 1, to = last }
				at = last + 1
			elseif mark == "," then
				if before and not before.comma then before.comma, before.full_end_byte = at - 1, at
				else
					local extra = broken(text, at, at, "Extra comma.")
					extra.entry.comma, before = at - 1, extra.entry
					node.items[#node.items + 1] = extra
				end
				at = at + 1
			elseif mark == "]" or mark == "}" then return ended(at, "Wrong closing bracket: expected " .. closer .. ".")
			else
				if before and not before.comma then before.error_message = before.error_message or "Missing comma." end
				local item, after
				if is_list then
					item, after = value_at(r, at)
					node.items[#node.items + 1] = item
				else item, after = assign(r, node, at, "[,}\n]") end
				if after <= at then after = at + 1 end
				before, at = item.entry, after
				-- The first of a dotted name is what is in this record.
				local own = node.items[#node.items]
				if own and own ~= item then own.entry.end_byte, own.entry.full_end_byte, before = item.entry.end_byte, item.entry.full_end_byte, own.entry end
			end
		end
	end
	local last = (find(text, "[%s,%]}#=]", p) or #text + 1) - 1
	local source = sub(text, p, last)
	if find(source, "^%d%d%d%d%-%d%d%-%d%d$") and find(text, "^ %d%d:", last + 1) then
		last = (find(text, "[%s,%]}#=]", last + 2) or #text + 1) - 1
		source = sub(text, p, last)
	end
	local kind = (source == "true" or source == "false") and "yes or no" or M.is_date(source) and "date" or M.is_number(source) and "number" or nil
	if not kind then
		if last < p then last = p end
		return broken(text, p, last, (source == "null" or source == "nil") and "TOML has no null. Omit the key." or "“" .. sub(text, p, last) .. "” isn't a valid value. Strings need quotes."), last + 1
	end
	local node = tree.new(kind, p - 1, last)
	node.value = source
	return node, last + 1
end

-- `a.b = 1` at p, into `over`. until: what ends it if it's broken.
assign = function(r, over, p, until_)
	--: is(r, Reading); is(over, Node); is(p, Number); is(until_, String)
	--: returns(Node, Number)
	local text = r.text
	local function rest() return (find(text, until_, p) or #text + 1) - 1 end
	local keys, after, why = key_at(text, p)
	if not keys then
		local last = rest()
		local node = broken(text, p, last, why or "Missing key.")
		node.over = over
		over.items[#over.items + 1] = node
		return node, last + 1
	end
	local equals = text:match("^[ \t]*=[ \t]*()", after)
	local node, stop
	if equals and find(text, "^[^\r\n]", equals) then node, stop = value_at(r, equals)
	elseif equals then node, stop = broken(text, after, equals - 1, "Missing value."), equals
	else
		local last = rest()
		node, stop = broken(text, after, last, "Missing = and value."), last + 1
	end
	for i, key in ipairs(keys) do
		if i == #keys then
			put(r, over, key, node)
			local entry = node.entry
			entry.end_byte = max(entry.value_to, key.to)
			entry.full_end_byte = entry.end_byte
			break
		end
		local names = r.names[over]
		local known = names and names[key.name]
		if not known then
			known = between(key, "dotted")
			put(r, over, key, known)
		else
			tree.add_spot(known, { from = key.from, to = key.to })
			if known.node_type ~= "record" or known.style == "flow" then node.entry.error_message = node.entry.error_message or "“" .. key.name .. "” already has a value and can't be extended." end
		end
		over = known
	end
	return node, stop
end

function M.read(text, pause)
	--: is(text, String); is(pause, Optional(Function({}, {})))
	--: returns(tree.Read)
	local root, top, r = tree.new("file", 0, #text), tree.new("record", 0, #text), { text = text, comments = {}, names = {} }
	--: is(r, Reading)
	top.style = "root"
	root.items[1] = top
	local now, now_on = top, {} --: is(now_on, List(Node))
	-- The comments since the last line that says something, and where the lines of what is in brackets begin and last said something.
	local waiting, section_from, said_to = {}, 0, 0
	--: is(waiting, List(Span))
	local function end_section()
		for _, one in ipairs(now_on) do tree.add_span(one, { from = section_from, to = said_to }) end
		now.entry.value_to = max(now.entry.value_to, said_to)
	end
	local begins = find(text, "%S") or 0
	local function first_of(from)
		--: is(from, Number)
		--: returns(Number)
		local first, moved_end = tree.move_detached_comments_to_syntax_tree_node(text, waiting, from, begins, now)
		said_to = max(said_to, moved_end)
		return first
	end

	-- From behind something to the end of its line: the comment there, or why something else is.
	local function finish_line(p, over)
		--: is(p, Number); is(over, Node)
		--: returns(Number, Optional(String), Number)
		local q = find(text, "[^ \t]", p) or #text + 1
		local last = line_end(text, p)
		if q > last then return last, nil, p - 1 end
		if byte(text, q) == 35 then
			local comment = { from = q - 1, to = last } --: is(comment, Span)
			over.comments[#over.comments + 1], r.comments[#r.comments + 1] = comment, comment
			return last, nil, last
		end
		return last, "Only one value is allowed here.", last
	end

	local at = sub(text, 1, 3) == "\239\187\191" and 4 or 1
	while true do
		if pause then pause() end
		at = find(text, "[^ \t\r\n]", at) or #text + 1
		if at > #text then break end
		local c = byte(text, at)
		if c == 35 then
			local comment = { from = at - 1, to = line_end(text, at) } --: is(comment, Span)
			waiting[#waiting + 1], r.comments[#r.comments + 1] = comment, comment
			at = comment.to + 1
			continue
		end
		if c ~= 91 then
			local before = #now.items
			local node, after = assign(r, now, at, "\n")
			local over = node.over or now
			local first = first_of(at - 1)
			tree.move_comments_to_syntax_tree_node(now, waiting)
			local last, why, said = finish_line(after, over)
			if why then
				node.node_type, node.value, node.items, node.entry.value_to, node.entry.end_byte, node.entry.full_end_byte = "mistake", sub(text, node.entry.value_from + 1, last), {}, last, last, last
				node.entry.error_message = node.entry.error_message or why
			end
			local one = node --: is(one, Optional(Node))
			while one and one ~= now do
				tree.add_span(one, { from = first, to = said })
				one = one.over
			end
			-- What belongs to a dotted name is behind it, in the same line.
			local own = now.items[#now.items]
			if own and own ~= node and #now.items > before then own.entry.end_byte, own.entry.full_end_byte = node.entry.end_byte, node.entry.full_end_byte end
			said_to, at = said, last + 1
			continue
		end
		-- A line in brackets --------------------------------------------------------------------------
		local is_many = byte(text, at + 1) == 91
		local inner = find(text, "[^ \t]", at + (is_many and 2 or 1)) or #text + 1
		local keys, after, why = key_at(text, inner)
		local closed = text:match("^[ \t]*%]()", after)
		if closed and is_many then closed = text:match("^%]()", closed) end
		if not keys or not closed then
			local last = line_end(text, at)
			local node = broken(text, at, last, why or "Missing closing " .. (is_many and "]]" or "]") .. ".")
			first_of(at - 1)
			tree.move_comments_to_syntax_tree_node(now, waiting)
			now.items[#now.items + 1] = node
			node.over, said_to, at = now, last, last + 1
			continue
		end
		local first = first_of(at - 1)
		end_section()
		local over, on, wrong = top, {}, nil
		--: is(on, List(Node)); is(wrong, Optional(String))
		for i, key in ipairs(keys) do
			local names = r.names[over]
			local known = names and names[key.name]
			local is_last = i == #keys
			if is_last and is_many then
				if known and known.style ~= "tables" then known, wrong = nil, "“" .. key.name .. "” isn't an array of tables above." end
				local list = known or tree.new("list", key.to, key.to)
				if known then tree.add_spot(list, { from = key.from, to = key.to }) else
					list.style = "tables"
					put(r, over, key, list)
				end
				tree.move_comments_to_syntax_tree_node(list, waiting)
				local item = tree.new("record", key.to + 1, key.to + 1)
				item.style, item.over = "table", list
				item.entry.start_byte, item.entry.first, item.entry.name_from, item.entry.name_to, item.entry.end_byte, item.entry.full_end_byte = at - 1, at - 1, at - 1, at - 1, closed - 1, closed - 1
				list.items[#list.items + 1] = item
				list.entry.end_byte, list.entry.full_end_byte = closed - 1, closed - 1
				on[#on + 1], on[#on + 2] = list, item
				over = item
				break
			end
			if known and known.style == "tables" then
				tree.add_spot(known, { from = key.from, to = key.to })
				on[#on + 1] = known
				local last = known.items[#known.items]
				if is_last then wrong = "“" .. key.name .. "” is an array of tables above: use [[ ]]." end
				if last then
					on[#on + 1], over = last, last
				end
				continue
			end
			if known and known.node_type == "record" and known.style ~= "flow" then
				tree.add_spot(known, { from = key.from, to = key.to })
				if is_last then
					if known.style ~= "implied" then wrong = "Duplicate table." end
					known.style = known.style == "implied" and "header" or known.style
					tree.move_comments_to_syntax_tree_node(over, waiting)
				end
			else
				if known then wrong = "“" .. key.name .. "” already has a value and can't be extended." end
				known = between(key, is_last and "header" or "implied")
				if is_last then tree.move_comments_to_syntax_tree_node(over, waiting) end
				put(r, over, key, known)
				known.entry.end_byte, known.entry.full_end_byte = closed - 1, closed - 1
			end
			on[#on + 1], over = known, known
		end
		tree.move_comments_to_syntax_tree_node(over, waiting)
		if wrong then over.entry.error_message = over.entry.error_message or wrong end
		now, now_on, section_from = over, on, first
		local last, more, said = finish_line(closed, over.over or top)
		if more then over.entry.error_message = over.entry.error_message or "Nothing is allowed after ]." end
		said_to, at = said, last + 1
	end
	for _, one in ipairs(waiting) do
		now.comments[#now.comments + 1] = one
		said_to = max(said_to, one.to)
	end
	end_section()
	top.entry.value_to = #text
	table.sort(r.comments, function(a, b) return a.from < b.from end)
	return tree.finish(text, root, r.comments, M.TWICE, pause)
end

return M
