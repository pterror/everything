-- YAML 1.2.2 as it's written: what is in it, with the place of everything, also if something is wrong with it. The types are those of the core schema (section 10.3), so `no` is a string; what readers of 1.1 take for
-- something else is told by `doubt`.
--
--   yaml_read.read(text) -> tree.Read. Its root has a node for each document
--   yaml_read.alone(source) -> the Node of a value that stands alone, or nil and why it isn't one
--   yaml_read.kind_of(source) -> what a text without quotes is: "text", "number", "yes or no" or "nothing"
--   yaml_read.doubt(source) -> what others take a text without quotes for, in words, or nil
-- Node.style: "plain", '"', "'", "|", ">", "block", "flow", "pair" (`[a: b]`), or "" where nothing is written. Node.value of an alias (kind "same"): the anchor's name; Node.same is the anchored node, always above it.
--
-- A syntax error takes the item that it's in, with all lines that are further in than this one.
local tree = require("data.syntax_tree")
local utf8 = require("unicode.utf8")

local M = {}

--: local Node = tree.Node
--: local Span = tree.Span
-- stop: the last byte of the document. nl: where the line of the last gap begins.
--: Reading = { text = String, stop = Number, comments = List(Span), named = Map(String, Node), depth = Number, pause = Optional(Function({}, {})) }

local byte, find, max, sub = string.byte, string.find, math.max, string.sub
local TAB, NEWLINE, RETURN, SPACE, QUOTE, HASH, SINGLE, COMMA, DASH, COLON, QUESTION, OPEN_LIST, CLOSE_LIST, OPEN_RECORD, CLOSE_RECORD = 9, 10, 13, 32, 34, 35, 39, 44, 45, 58, 63, 91, 93, 123, 125
local MOST_DEPTH = 200
M.TWICE = "Duplicate key."

-- What a plain text is -------------------------------------------------------------------------

local KINDS = { [""] = "nothing", ["~"] = "nothing", null = "nothing", Null = "nothing", NULL = "nothing", ["true"] = "yes or no", True = "yes or no", TRUE = "yes or no", ["false"] = "yes or no", False = "yes or no", FALSE = "yes or no" }
--: is(KINDS, Map(String, String))
local function is_float(source)
	--: is(source, String)
	--: returns(Boolean)
	local rest = source:gsub("^[-+]", "")
	local low = rest:lower()
	if low == ".inf" and (rest == ".inf" or rest == ".Inf" or rest == ".INF") then return true end
	local digits = rest:match("^%.%d+(.*)$") or rest:match("^%d+%.%d*(.*)$") or rest:match("^%d+(.*)$")
	return digits ~= nil and (digits == "" or digits:find("^[eE][-+]?%d+$") ~= nil)
end
function M.node_type_from_plain_scalar(source)
	--: is(source, String)
	--: returns(String)
	local known = KINDS[source]
	if known then return known end
	if not find(source, "^[-+.%d]") then return "text" end
	if is_float(source) or source == ".nan" or source == ".NaN" or source == ".NAN" or find(source, "^0o[0-7]+$") or find(source, "^0x%x+$") then return "number" end
	return "text"
end
local kind_of = M.node_type_from_plain_scalar

local OLD_WORDS = { yes = "true", on = "true", no = "false", off = "false" } --: is(OLD_WORDS, Map(String, String))
-- https://yaml.org/type/ has the types of 1.1. It also has y and n, which PyYAML and others leave as texts.
function M.doubt(source)
	--: is(source, String)
	--: returns(Optional(String))
	local first = byte(source)
	if not first then return nil end
	local word = #source <= 3 and OLD_WORDS[source:lower()]
	if word and (source == source:lower() or source == source:upper() or source == source:sub(1, 1):upper() .. source:sub(2):lower()) then return word end
	if not find(source, "^[-+.%d]") then return nil end
	if find(source, "^[-+]?%d[%d_]*:[0-5]?%d") and find(source, "^[-+]?%d[%d_:]*%.?[%d_]*$") then return "a sexagesimal number" end
	if find(source, "^[-+]?0[0-7_]+$") then return "an octal number" end
	if find(source, "^[-+]?0b[01_]+$") or kind_of(source) == "text" and find(source, "^[-+]?[%d.][%d_.]*$") and find(source, "_", 1, true) then return "a number" end
	return nil
end
-- Not marked where it is, as nearly everything reads it so and means it; but a new text gets quotes.
function M.is_date(source)
	--: is(source, String)
	--: returns(Boolean)
	return find(source, "^%d%d%d%d%-%d%d?%-%d%d?$") ~= nil or find(source, "^%d%d%d%d%-%d%d?%-%d%d?[Tt ]") ~= nil
end

-- Places ----------------------------------------------------------------------------------------
-- In here, places are those of Lua: from 1, and the last byte is one of it.

local function is_space(c)
	--: is(c, Optional(Number))
	--: returns(Boolean)
	return c == nil or c == SPACE or c == NEWLINE or c == TAB or c == RETURN
end

-- From behind something to the next that says something: where that is, how far in its line begins, or nil if it's still the same line; found: the comments on the way.
local function gap(r, p, found)
	--: is(r, Reading); is(p, Number); is(found, List(Span))
	--: returns(Number, Optional(Number))
	local text, stop, line = r.text, r.stop, nil
	--: is(line, Optional(Number))
	while true do
		local q = find(text, "[^ \t\r]", p) or stop + 1
		if q > stop then return stop + 1, line and q - line - 1 or nil end
		local c = byte(text, q)
		if c == NEWLINE then
			line = q
			p = q + 1
		elseif c == HASH and (q == 1 or is_space(byte(text, q - 1))) then
			local last = (find(text, "[\r\n]", q) or #text + 1) - 1
			if last > stop then last = stop end
			found[#found + 1] = { from = q - 1, to = last }
			p = last + 1
		else return q, line and q - line - 1 or nil end
	end
end

local function column(text, p)
	--: is(text, String); is(p, Number)
	--: returns(Number)
	local at = p - 1
	while at > 0 and byte(text, at) ~= NEWLINE do at = at - 1 end
	return p - at - 1
end

local function line_end(r, p)
	--: is(r, Reading); is(p, Number)
	--: returns(Number)
	local last = (find(r.text, "\n", p, true) or #r.text + 1) - 1
	if byte(r.text, last) == RETURN and last >= p then last = last - 1 end
	return last < r.stop and last or r.stop
end

-- The end of the last line that says something and begins further in than `col`, from the line of p on, that one always.
local function region_end(r, p, col)
	--: is(r, Reading); is(p, Number); is(col, Number)
	--: returns(Number)
	local text, last, at = r.text, line_end(r, p), p
	while true do
		local nl = find(text, "\n", at, true)
		if not nl or nl >= r.stop then break end
		at = nl + 1
		local q = find(text, "[^ ]", at) or #text + 1
		local c = byte(text, q)
		if c and c ~= NEWLINE and c ~= RETURN then
			if q - at <= col then break end
			last = line_end(r, q)
		end
	end
	while last > p and is_space(byte(text, last)) do last = last - 1 end
	return max(last, p - 1)
end

local function is_dash(text, p)
	--: is(text, String); is(p, Number)
	--: returns(Boolean)
	return byte(text, p) == DASH and is_space(byte(text, p + 1))
end

-- Texts --------------------------------------------------------------------------------------------

local ESCAPES = { ["0"] = "\0", a = "\7", b = "\b", t = "\t", ["\t"] = "\t", n = "\n", v = "\11", f = "\f", r = "\r", e = "\27", [" "] = " ", ['"'] = '"', ["/"] = "/", ["\\"] = "\\", N = "\194\133", _ = "\194\160", L = "\226\128\168", P = "\226\128\169" }
--: is(ESCAPES, Map(String, String))
local HEX = { x = 2, u = 4, U = 8 } --: is(HEX, Map(String, Number))

-- Lines of a text that is plain or in quotes, as one (section 7.3): one end of a line is a space, more are one less.
local function folded(text)
	--: is(text, String)
	--: returns(String)
	if not find(text, "\n", 1, true) then return text end
	return (text:gsub("[ \t\r]*\n[ \t\r\n]*", function(breaks)
		--: is(breaks, String)
		local _, count = breaks:gsub("\n", "")
		return count == 1 and " " or ("\n"):rep(count - 1)
	end))
end

-- What is between two double quotes; nil if something behind a \ isn't known.
local function unescaped(text)
	--: is(text, String)
	--: returns(Optional(String))
	if not find(text, "\\", 1, true) then return folded(text) end
	local out, from = {}, 1
	--: is(out, List(String))
	while true do
		local stop = find(text, "\\", from, true)
		if not stop then
			out[#out + 1] = folded(sub(text, from))
			return table.concat(out)
		end
		out[#out + 1] = folded(sub(text, from, stop - 1))
		local letter = sub(text, stop + 1, stop + 1)
		local hex, known = HEX[letter], ESCAPES[letter]
		if letter == "\n" or letter == "\r" then from = find(text, "[^ \t\r\n]", stop + 1) or #text + 1
		elseif hex then
			local digits = sub(text, stop + 2, stop + 1 + hex)
			local code = #digits == hex and not find(digits, "%X") and tonumber(digits, 16)
			if not code or code > 0x10FFFF then return nil end
			from = stop + 2 + hex
			if code >= 0xD800 and code < 0xDC00 then
				local low = sub(text, from):match("^\\u([dD][c-fC-F]%x%x)")
				if not low then return nil end
				code, from = 0x10000 + (code - 0xD800) * 0x400 + ((tonumber(low, 16) or 0xDC00) - 0xDC00), from + 6
			elseif code >= 0xDC00 and code < 0xE000 then return nil end
			out[#out + 1] = utf8.encode_code_point(code)
		elseif known then out[#out + 1], from = known, stop + 2
		else return nil end
	end
end

-- The quote that closes the one at p, or nil if none does before a line that isn't further in than `col`.
local function quote_end(r, p, col)
	--: is(r, Reading); is(p, Number); is(col, Number)
	--: returns(Optional(Number))
	local text, at = r.text, p + 1
	local what = byte(text, p) == QUOTE and '["\\\n]' or "['\n]"
	while true do
		local q = find(text, what, at)
		if not q or q > r.stop then return nil end
		local c = byte(text, q)
		if c == NEWLINE then
			local next_ = find(text, "[^ \t\r]", q + 1)
			if next_ and byte(text, next_) ~= NEWLINE and next_ - q - 1 <= col then return nil end
			at = q + 1
		elseif c == SINGLE and byte(text, q + 1) == SINGLE then at = q + 2
		elseif c == QUOTE or c == SINGLE then return q
		elseif byte(text, q + 1) == NEWLINE then at = q + 1
		else at = q + 2 end
	end
end

local function broken(from, to, text, why)
	--: is(from, Number); is(to, Number); is(text, String); is(why, String)
	--: returns(Node)
	local node = tree.new("mistake", from - 1, to)
	node.value, node.entry.error_message = sub(text, from, to), why
	return node
end

local function quoted(r, p, col)
	--: is(r, Reading); is(p, Number); is(col, Number)
	--: returns(Node, Number)
	local text, closed = r.text, quote_end(r, p, col)
	if not closed then
		local last = line_end(r, p)
		return broken(p, last, text, "Missing closing quote."), last + 1
	end
	local style = sub(text, p, p)
	local inner = sub(text, p + 1, closed - 1)
	local value = style == "'" and folded(inner):gsub("''", "'") or style == '"' and unescaped(inner) or nil
	if not value then return broken(p, closed, text, "Invalid escape after a \\."), closed + 1 end
	local node = tree.new("text", p - 1, closed)
	node.value, node.style = value, style
	return node, closed + 1
end

-- Where a plain text ends in its line: before ": ", " #", or in brackets before these.
local function plain_end(r, p, in_brackets)
	--: is(r, Reading); is(p, Number); is(in_brackets, Boolean)
	--: returns(Number)
	local text, at = r.text, p
	while true do
		local q = find(text, in_brackets and "[:#\n,%[%]{}]" or "[:#\n]", at) or #text + 1
		if q > r.stop then
			at = r.stop
			break
		end
		local c, next_ = byte(text, q), byte(text, q + 1)
		if c == COLON then
			if is_space(next_) or in_brackets and (next_ == COMMA or next_ == OPEN_LIST or next_ == CLOSE_LIST or next_ == OPEN_RECORD or next_ == CLOSE_RECORD) then
				at = q - 1
				break
			end
		elseif c ~= HASH or q > 1 and is_space(byte(text, q - 1)) then
			at = q - 1
			break
		end
		at = q + 1
	end
	while at >= p and is_space(byte(text, at)) do at = at - 1 end
	return at
end

-- With the lines that go on with it.
local function plain(r, p, col, in_brackets)
	--: is(r, Reading); is(p, Number); is(col, Number); is(in_brackets, Boolean)
	--: returns(Node, Number)
	local text, last = r.text, plain_end(r, p, in_brackets)
	if last < p then last = p end
	local is_long = false
	while true do
		local nl = find(text, "[^ \t\r]", last + 1)
		if not nl or byte(text, nl) ~= NEWLINE or nl >= r.stop then break end
		local line = nl
		local q = nl --: is(q, Optional(Number))
		while q and byte(text, q) == NEWLINE do
			line = q
			q = find(text, "[^ \t\r]", q + 1)
		end
		if not q or q > r.stop or byte(text, q) == HASH or q - line - 1 <= col then break end
		local c = byte(text, q)
		if in_brackets and (c == COMMA or c == CLOSE_LIST or c == CLOSE_RECORD or c == OPEN_LIST or c == OPEN_RECORD or c == COLON) then break end
		local next_ = plain_end(r, q, in_brackets)
		if next_ < q then break end
		last, is_long = next_, true
	end
	local source = folded(sub(text, p, last))
	local node = tree.new(is_long and "text" or kind_of(source), p - 1, last)
	node.value, node.style = source, "plain"
	return node, last + 1
end

-- A text after | or > (section 8.1).
local function lines_text(r, p, col)
	--: is(r, Reading); is(p, Number); is(col, Number)
	--: returns(Node, Number)
	local text = r.text
	local first_last = line_end(r, p)
	local head = sub(text, p, first_last)
	local style, marks, rest = head:match("^([|>])([%d+-]*)(.*)$")
	local digit, sign = (marks or ""):match("%d"), (marks or ""):match("[+-]")
	if not style or not rest or #(marks or "") > 2 or digit == "0" or rest:find("[^ \t]") and not rest:find("^[ \t]+#") then return broken(p, region_end(r, p, col), text, "Only a comment is allowed after " .. (style or "|") .. "."), region_end(r, p, col) + 1 end
	local comment = rest:find("#", 1, true)
	if comment then r.comments[#r.comments + 1] = { from = p + #head - #rest + comment - 2, to = first_last } end
	local own, indent, last, at = {}, digit and max(col, 0) + (tonumber(digit) or 0), first_last, find(text, "\n", first_last + 1, true)
	--: is(own, List(String)); is(indent, Optional(Number)); is(at, Optional(Number))
	local said, last_line = 0, first_last
	while at and at < r.stop do
		local q = find(text, "[^ ]", at + 1) or #text + 1
		local ends = line_end(r, at + 1)
		if q > ends then own[#own + 1] = indent and sub(text, at + 1 + indent, ends) or "" else
			local far = q - at - 1
			if not indent then
				if far <= col then break end
				indent = far
			end
			if far < indent then break end
			own[#own + 1] = sub(text, at + 1 + indent, ends)
			said, last = #own, ends
		end
		last_line = ends
		at = find(text, "\n", ends + 1, true)
	end
	local value = ""
	if style == "|" then value = table.concat(own, "\n", 1, said)
	else
		local pieces, breaks, was_more = {}, 0, true
		--: is(pieces, List(String))
		for i = 1, said do
			local line = own[i] or ""
			if line == "" then breaks = breaks + 1
			else
				local is_more = find(line, "^[ \t]") ~= nil
				if i > 1 then
					if is_more or was_more then pieces[#pieces + 1] = ("\n"):rep(#pieces == 0 and breaks or breaks + 1)
					else pieces[#pieces + 1] = breaks == 0 and " " or ("\n"):rep(breaks) end
				end
				pieces[#pieces + 1], breaks, was_more = line, 0, is_more
			end
		end
		value = table.concat(pieces)
	end
	if sign == "+" then
		value = value .. ("\n"):rep(#own - said + (said > 0 and 1 or 0))
		last = max(last, last_line)
	elseif sign ~= "-" and said > 0 then value = value .. "\n" end
	local node = tree.new("text", p - 1, last)
	node.value, node.style = value, style
	return node, last + 1
end

-- Values -------------------------------------------------------------------------------------------

-- What stands before a value: `&name` and `!tag`. Where that ends, and the place behind the space after it.
local function marks_at(r, p)
	--: is(r, Reading); is(p, Number)
	--: returns(String, String, Number)
	local text, anchor, tag, at = r.text, "", "", p
	while true do
		local mark, word, after = text:match("^([&!])([^ \t\r\n,%[%]{}]*)()", at)
		if not mark or not word or not after or mark == "&" and word == "" then return anchor, tag, at end
		if mark == "&" then anchor = word else tag = "!" .. word end
		at = find(text, "[^ \t]", after) or #text + 1
		if at > r.stop then at = r.stop + 1 end
		if after == at then return anchor, tag, at end
	end
end

local PLAIN_TAGS = { ["!!int"] = true, ["!!float"] = true, ["!!bool"] = true, ["!!null"] = true } --: is(PLAIN_TAGS, Set(String))
local function mark(r, node, anchor, tag, from)
	--: is(r, Reading); is(node, Node); is(anchor, String); is(tag, String); is(from, Number)
	--: returns()
	if tag ~= "" then
		node.tag = tag
		if not tree.is_holder(node) and node.node_type ~= "mistake" and not PLAIN_TAGS[tag] then node.node_type = "text" end
		if not tree.is_holder(node) then node.entry.value_from = from - 1 end
	end
	if anchor ~= "" then node.anchor, r.named[anchor] = anchor, node end
end

local flow
-- What is written in one place, for a value that isn't lists or records in lines.
local function value(r, p, col, in_brackets)
	--: is(r, Reading); is(p, Number); is(col, Number); is(in_brackets, Boolean)
	--: returns(Node, Number)
	local text = r.text
	local c = byte(text, p) or 0
	if c == QUOTE or c == SINGLE then return quoted(r, p, col) end
	if c == OPEN_LIST or c == OPEN_RECORD then return flow(r, p, col) end
	if not in_brackets and (c == 124 or c == 62) then return lines_text(r, p, col) end
	if c == 42 then
		local name, after = text:match("^%*([^ \t\r\n,%[%]{}]+)()", p)
		if name and after then
			local node = tree.new("same", p - 1, after - 1)
			node.value, node.alias_target = name, r.named[name]
			if not node.alias_target then node.entry.error_message = "*" .. name .. " has no anchor &" .. name .. " above it." end
			return node, after
		end
	end
	if find(text, "^[%%@`|>*]", p) then
		local last = in_brackets and max(p, plain_end(r, p, true)) or line_end(r, p)
		return broken(p, last, text, "A string that begins with " .. sub(text, p, p) .. " needs quotes."), last + 1
	end
	return plain(r, p, col, in_brackets)
end

-- `[a, b]` or `{a: b}`.
flow = function(r, p, col)
	--: is(r, Reading); is(p, Number); is(col, Number)
	--: returns(Node, Number)
	local text, is_list = r.text, byte(r.text, p) == OPEN_LIST
	local node, closer = tree.new(is_list and "list" or "record", p - 1, p), is_list and CLOSE_LIST or CLOSE_RECORD
	node.style = "flow"
	r.depth = r.depth + 1
	local before = nil --: is(before, Optional(Node))
	local at = p + 1
	local function ended(last, why)
		--: is(last, Number); is(why, Optional(String))
		--: returns(Node, Number)
		r.depth = r.depth - 1
		return tree.finish_bracketed_syntax_tree_node(node, last, why, r.comments)
	end
	local missing = "Missing closing " .. (is_list and "]" or "}") .. "."
	if r.depth > MOST_DEPTH then return ended(region_end(r, p, col), "Nested too deep.") end
	local last = p
	while true do
		local q, far = gap(r, at, node.comments)
		local c = byte(text, q)
		-- What closes it may stand as far in as the name does; most programs take that.
		if q > r.stop or far and far <= col and not (c == closer and far == col) then return ended(last, missing) end
		if c == closer then return ended(q, nil) end
		if c == CLOSE_LIST or c == CLOSE_RECORD then return ended(q, "Wrong closing bracket: expected " .. (is_list and "]" or "}") .. ".") end
		if c == COMMA then
			if before and not before.entry.comma then
				before.entry.comma, before.entry.full_end_byte = q - 1, q
			else
				local extra = broken(q, q, text, "Extra comma.")
				node.items[#node.items + 1], before = extra, extra
				extra.entry.comma = q - 1
			end
			at, last = q + 1, q
			continue
		end
		if before and not before.entry.comma then before.entry.error_message = before.entry.error_message or "Missing comma." end
		local anchor, tag, from = marks_at(r, q)
		if from > r.stop then return ended(last, missing) end
		local item, after
		local first = byte(text, from)
		if first == COMMA or first == closer then item, after = tree.new("nothing", from - 1, from - 1), from
		else item, after = value(r, from, col, true) end
		mark(r, item, anchor, tag, q)
		item.entry.start_byte, item.entry.first = q - 1, q - 1
		-- A name, if a colon follows.
		local found = {} --: is(found, List(Span))
		local colon = gap(r, after, found)
		local is_named = byte(text, colon) == COLON and (is_space(byte(text, colon + 1)) or item.style == '"' or item.style == "'" or find(text, "^[,%[%]{}]", colon + 1) ~= nil)
		if is_named or not is_list then
			local named, over = item, node
			for _, one in ipairs(found) do if is_named then node.comments[#node.comments + 1] = one end end
			if is_list then
				-- A record with one entry.
				over = tree.new("record", q - 1, after - 1)
				over.style = "pair"
			end
			if is_named then
				local own = {} --: is(own, List(Span))
				local next_, line = gap(r, colon + 1, own)
				local c2 = byte(text, next_)
				if next_ > r.stop or line and line <= col or c2 == COMMA or c2 == CLOSE_LIST or c2 == CLOSE_RECORD then
					item, after = tree.new("nothing", colon, colon), colon + 1
					item.entry.full_end_byte = colon
				else
					for _, one in ipairs(own) do node.comments[#node.comments + 1] = one end
					local own_anchor, own_tag, own_from = marks_at(r, next_)
					item, after = value(r, own_from, col, true)
					mark(r, item, own_anchor, own_tag, next_)
				end
			else item = tree.new("nothing", after - 1, after - 1) end
			local entry = item.entry
			entry.name, entry.name_from, entry.name_to, entry.start_byte, entry.first = named.value, named.entry.value_from, named.entry.value_to, q - 1, q - 1
			if tree.is_holder(named) then entry.name, entry.error_message = sub(text, named.entry.value_from + 1, named.entry.value_to), "A key that is a list or a mapping can only be edited as text." end
			if named.entry.error_message and not entry.error_message then entry.error_message = named.entry.error_message end
			entry.end_byte = max(after - 1, entry.name_to)
			entry.full_end_byte = entry.end_byte
			if is_list then
				over.items[1] = item
				over.entry.value_to, over.entry.end_byte, over.entry.full_end_byte = after - 1, after - 1, after - 1
				item = over
			end
		end
		item.entry.end_byte = max(item.entry.end_byte, after - 1)
		item.entry.full_end_byte = item.entry.end_byte
		node.items[#node.items + 1], before = item, item
		if after <= q then after = q + 1 end
		at, last = after, after - 1
	end
end

--: Key = { from = Number, to = Number, name = String, after = Number, why = Optional(String) }
-- The name that a line begins with at p, and the place behind its colon; nil if it has none.
local function key_at(r, p)
	--: is(r, Reading); is(p, Number)
	--: returns(Optional(Key))
	local text = r.text
	local _, _, from = marks_at(r, p)
	local c = byte(text, from) or 0
	if c == QUESTION and is_space(byte(text, from + 1)) then return { from = from, to = from, name = "?", after = from + 1, why = "A key after ? can only be edited as text." } end
	if c == QUOTE or c == SINGLE then
		local closed, last = quote_end(r, from, 0), line_end(r, from)
		if not closed or closed > last then return nil end
		local colon = find(text, "[^ \t]", closed + 1)
		if not colon or byte(text, colon) ~= COLON or not is_space(byte(text, colon + 1)) then return nil end
		local node = quoted(r, from, 0)
		return { from = from, to = closed, name = node.value, after = colon + 1, why = node.entry.error_message }
	end
	if c == HASH or c == COMMA or c == OPEN_LIST or c == CLOSE_LIST or c == OPEN_RECORD or c == CLOSE_RECORD or c == 124 or c == 62 or c == 37 or c == 64 or c == 96 or is_space(c) then return nil end
	if c == DASH and is_space(byte(text, from + 1)) then return nil end
	local last = plain_end(r, from, false)
	local colon = find(text, "[^ \t]", last + 1)
	if not colon or colon > r.stop or byte(text, colon) ~= COLON or not is_space(byte(text, colon + 1)) then return nil end
	if last < from then return { from = from, to = from - 1, name = "", after = colon + 1, why = nil } end
	return { from = from, to = last, name = sub(text, from, last), after = colon + 1, why = nil }
end

local block

-- What comes behind "name:" or "-", whose line begins at col. entry is that of what it returns, and begins at from.
local function after_mark(r, p, col, is_named, from)
	--: is(r, Reading); is(p, Number); is(col, Number); is(is_named, Boolean); is(from, Number)
	--: returns(Node, Number)
	local text = r.text
	local s = find(text, "[^ \t]", p) or #text + 1
	if s > r.stop then s = r.stop + 1 end
	local node, after = nil, p --: is(node, Optional(Node))
	if not is_named and s <= r.stop and (is_dash(text, s) or key_at(r, s)) then
		-- A list or record that begins in the same line.
		node, after = block(r, s, col + s - p + 1, col)
	else
		local anchor, tag, first = marks_at(r, s)
		local c = byte(text, first)
		if first > r.stop or c == NEWLINE or c == RETURN or c == HASH and (first == 1 or is_space(byte(text, first - 1))) then
			local found = {} --: is(found, List(Span))
			local q, far = gap(r, first, found)
			if q <= r.stop and far and (far > col or is_named and far == col and is_dash(text, q)) then
				local head, behind = found[1], nil --: is(behind, Optional(Span))
				if head and c == HASH then
					behind = head
					table.remove(found, 1)
				end
				node, after = block(r, q, far, is_named and far == col and col - 1 or col)
				if find(sub(text, q - far, q - 1), "\t", 1, true) then node.entry.error_message = node.entry.error_message or "YAML doesn't allow tabs for indentation." end
				if tree.is_holder(node) and node.style == "block" then for i, one in ipairs(found) do table.insert(node.comments, i, one) end end
				for _, one in ipairs(found) do r.comments[#r.comments + 1] = one end
				if behind then
					r.comments[#r.comments + 1] = behind
					node.entry.trailing_comment = sub(text, behind.from + 1, behind.to)
				end
				mark(r, node, anchor, tag, tree.is_holder(node) and s or node.entry.value_from + 1)
			else
				local place = first > s and max(s, first) or p
				while place > p and is_space(byte(text, place - 1)) do place = place - 1 end
				node, after = tree.new("nothing", place - 1, place - 1), place
				mark(r, node, anchor, tag, s)
			end
		else
			node, after = value(r, first, col, false)
			mark(r, node, anchor, tag, s)
			local rest = find(text, "[^ \t\r]", after) or #text + 1
			local c2 = byte(text, rest)
			if rest <= r.stop and c2 ~= NEWLINE and not (c2 == HASH and is_space(byte(text, rest - 1))) then
				local last = region_end(r, first, col)
				local why = node.entry.error_message
				if not why then why = c2 == COLON and "A string with “: ” needs quotes." or "Only one value is allowed here." end
				node, after = broken(first, last, text, why), last + 1
			end
		end
	end
	local entry = node.entry
	entry.start_byte, entry.first, entry.name_from, entry.name_to = from - 1, from - 1, from - 1, from - 1
	entry.end_byte = max(entry.value_to, after - 1)
	entry.full_end_byte = entry.end_byte
	return node, after
end

-- What begins at p, which is `col` bytes into its line. Lines that aren't further in than `parent` don't belong to it.
block = function(r, p, col, parent)
	--: is(r, Reading); is(p, Number); is(col, Number); is(parent, Number)
	--: returns(Node, Number)
	local text = r.text
	r.depth = r.depth + 1
	if r.depth > MOST_DEPTH then
		r.depth = r.depth - 1
		local last = region_end(r, p, parent)
		return broken(p, last, text, "Nested too deep."), last + 1
	end
	local is_list = is_dash(text, p)
	if not is_list and not key_at(r, p) then
		r.depth = r.depth - 1
		return after_mark(r, p, parent, true, p)
	end
	local node = tree.new(is_list and "list" or "record", p - 1, p)
	node.style = "block"
	local at, last = p, p
	local pause = r.pause
	while true do
		if pause then pause() end
		local item, after
		local key = not is_list and key_at(r, at) or nil
		if is_list and is_dash(text, at) then item, after = after_mark(r, at + 1, col, false, at)
		elseif key then
			if key.name == "?" and key.why then
				after = region_end(r, at, col) + 1
				item = broken(at, after - 1, text, key.why or "")
			else
				item, after = after_mark(r, key.after, col, true, at)
				item.entry.error_message = item.entry.error_message or key.why
			end
			local entry = item.entry
			entry.name, entry.name_from, entry.name_to = key.name, key.from - 1, key.to
		else
			after = region_end(r, at, col) + 1
			item = broken(at, after - 1, text, is_list and "Items of this list must begin with -." or is_dash(text, at) and "A list item can't be between keys." or "Missing colon and value.")
		end
		node.items[#node.items + 1] = item
		last = max(after - 1, item.entry.end_byte)
		local found = {} --: is(found, List(Span))
		local q, far = gap(r, after, found)
		if q <= r.stop and far and far > col then
			local end_ = region_end(r, q, col)
			local extra = broken(q, end_, text, "Unexpected indentation.")
			for _, one in ipairs(found) do node.comments[#node.comments + 1], r.comments[#r.comments + 1] = one, one end
			node.items[#node.items + 1], last, found = extra, end_, {}
			q, far = gap(r, end_ + 1, found)
		end
		local goes_on = q <= r.stop and far == col and (is_dash(text, q) or not is_list or parent ~= col - 1 and parent < col - 1)
		-- Those that stand as far in as this, or right behind the last one, belong to it.
		for i, one in ipairs(found) do
			local is_ours = goes_on or i == 1 and not find(sub(text, last + 1, one.from), "\n", 1, true) or col > 0 and column(text, one.from + 1) >= col
			if not is_ours then break end
			node.comments[#node.comments + 1], r.comments[#r.comments + 1] = one, one
			last = max(last, one.to)
		end
		if not goes_on then break end
		at = q
	end
	r.depth = r.depth - 1
	local entry = node.entry
	local own = node.items[#node.items]
	entry.value_to = own and own.entry.end_byte or last
	entry.end_byte, entry.full_end_byte = entry.value_to, entry.value_to
	return node, last + 1
end

-- Documents ---------------------------------------------------------------------------------------

local function doubts_in(node, uses)
	--: is(node, Node); is(uses, Map(String, Number))
	--: returns()
	local entry = node.entry
	if node.node_type == "text" and node.style == "plain" and node.tag == "" or node.node_type == "number" then
		local other = M.doubt(node.value)
		if other then entry.info_message = "Some parsers read this as " .. other .. "." end
	end
	local many = node.anchor ~= "" and uses[node.anchor] or 0
	if many > 0 then entry.uses, entry.info_message = many, "Also used in " .. many .. (many == 1 and " other place." or " other places.") end
	for _, one in ipairs(node.items) do doubts_in(one, uses) end
end
local function uses_in(node, uses)
	--: is(node, Node); is(uses, Map(String, Number))
	--: returns()
	if node.node_type == "same" then uses[node.value] = (uses[node.value] or 0) + 1 end
	for _, one in ipairs(node.items) do uses_in(one, uses) end
end

function M.read(text, pause)
	--: is(text, String); is(pause, Optional(Function({}, {})))
	--: returns(tree.Read)
	local root, comments = tree.new("file", 0, #text), {}
	--: is(comments, List(Span))
	-- Where documents begin and end, by lines.
	local at, from, is_begun, is_named = 1, 1, false, false
	if sub(text, 1, 3) == "\239\187\191" then from, at = 4, 4 end
	local function document(first, stop, is_said)
		--: is(first, Number); is(stop, Number); is(is_said, Boolean)
		--: returns()
		local r = { text = text, stop = stop, comments = {}, named = {}, depth = 0, pause = pause } --: is(r, Reading)
		local found = {} --: is(found, List(Span))
		local q, far = gap(r, first, found)
		if q > stop then
			for _, one in ipairs(found) do root.comments[#root.comments + 1], comments[#comments + 1] = one, one end
			if is_said then root.items[#root.items + 1] = tree.new("nothing", max(first - 1, 0), max(first - 1, 0)) end
			return
		end
		local node, after
		if far == nil and is_said then node, after = after_mark(r, q, -1, true, q)
		else node, after = block(r, q, far or q - from, -1) end
		local holds = tree.is_holder(node) and node.style == "block"
		for i, one in ipairs(found) do
			if holds then table.insert(node.comments, i, one) else root.comments[#root.comments + 1] = one end
			comments[#comments + 1] = one
		end
		root.items[#root.items + 1] = node
		while true do
			local more = {} --: is(more, List(Span))
			local next_ = gap(r, after, more)
			for _, one in ipairs(more) do root.comments[#root.comments + 1], comments[#comments + 1] = one, one end
			if next_ > stop then break end
			local last = region_end(r, next_, stop)
			if last < next_ then last = next_ end
			root.items[#root.items + 1], after = broken(next_, last, text, "Only one top-level value is allowed."), last + 1
		end
		for _, one in ipairs(r.comments) do comments[#comments + 1] = one end
		local uses = {} --: is(uses, Map(String, Number))
		uses_in(node, uses)
		doubts_in(node, uses)
	end
	while at <= #text do
		local nl = find(text, "\n", at, true)
		local next_ = nl and nl + 1 or #text + 1
		local c = byte(text, at)
		if c == DASH and sub(text, at, at + 2) == "---" and is_space(byte(text, at + 3)) then
			if is_begun or find(sub(text, from, at - 1), "[^%s]") then
				if is_begun or not find("\n" .. sub(text, from, at - 1):gsub("\n%%[^\n]*", "\n"), "\n[ \t]*[^%s#]") then
					if is_begun then document(from, at - 1, true)
					else for one_from, one_to in sub(text, from, at - 1):gmatch("()#[^\r\n]*()") do root.comments[#root.comments + 1] = { from = from + one_from - 2, to = from + one_to - 2 } comments[#comments + 1] = { from = from + one_from - 2, to = from + one_to - 2 } end end
				else document(from, at - 1, false) end
			end
			is_begun, is_named, from = true, true, at + 3
		elseif c == 46 and sub(text, at, at + 2) == "..." and is_space(byte(text, at + 3)) then
			document(from, at - 1, is_begun)
			is_begun, from = false, at + 3
		end
		at = next_
	end
	if is_begun or find(text, "%S", from) then document(from, #text, is_begun) end
	if #root.items == 0 and not is_named then
		-- What is empty can have names in it.
		local empty = tree.new("record", #text, #text)
		empty.style = "block"
		root.items[1] = empty
	end
	table.sort(comments, function(a, b) return a.from < b.from end)
	return tree.finish(text, root, comments, M.TWICE, pause)
end

function M.alone(source)
	--: is(source, String)
	--: returns(Optional(Node), Optional(String))
	local read = M.read(source, nil)
	local one, first = read.root.items[1], read.mistakes[1]
	if first then return nil, first.error_message end
	if not one or #read.root.items ~= 1 then return nil, "Only one value is allowed here." end
	return one, nil
end

return M
