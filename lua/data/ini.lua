-- Files with a name and a value in each line, perhaps in sections: INI, .env, .desktop, units of systemd, git's settings, Java's properties. No standard says it for all, so a language here is what one kind of them has.
--
--   ini(options) -> a Language (data.language)
--     comments: what a comment begins with, at the beginning of a line. sections: whether there are lines `[name]`. equals: what stands between a name and its value where nothing beside says it
--     separators: what ends a name. is_shell: as .env has it: values can be in quotes, " #" begins a comment, and `export` can stand before a name
--     continues: a \ at the end of a line goes on in the next. is_indented: a line further in than the name goes on with its value
--
-- All values are texts, as the files don't say more. A name can be there several times, as in systemd's ExecStart.
local cuts = require("data.safe_split_points")
local edits = require("text.edit")
local language = require("data.language")
local parts = require("data.edit_parts")
local split = require("data.incremental_tree")
local tree = require("data.syntax_tree")

--: local Entry = language.Entry
--: local New = language.New
--: local Node = tree.Node
--: local Part = edits.TextReplacement
--: local Span = tree.Span
--: Options = { comments = String, sections = Boolean, equals = String, separators = String, is_shell = Boolean, continues = Boolean, is_indented = Boolean }

local find, max, sub = string.find, math.max, string.sub
local part, FAILED = parts.create_part, parts.FAILED
-- What a section is as the source of a value: this, and then its lines.
local SECTION = "\n[ ]\n"
-- The source of a name without a separator and a value, such as skip-networking in MySQL's my.cnf.
local NAME_ONLY = "\n"

local function line_end(text, p)
	--: is(text, String); is(p, Number)
	--: returns(Number)
	return (find(text, "\n", p, true) or #text + 1) - 1
end

local function trimmed_end(text, from, to)
	--: is(text, String); is(from, Number); is(to, Number)
	--: returns(Number)
	while to >= from and find(sub(text, to, to), "%s") do to = to - 1 end
	return to
end

return function(o)
	--: is(o, Options)

	-- In .env: where the value at p ends in its line, what it says, and how it's written.
	local function shell_value(text, p, last)
		--: is(text, String); is(p, Number); is(last, Number)
		--: returns(Number, String, String, Optional(String))
		local mark = sub(text, p, p)
		if mark == '"' or mark == "'" then
			local at = p + 1
			while true do
				local q = find(text, mark == '"' and '["\\]' or "'", at)
				if not q then return last, "", mark, "Missing closing quote." end
				if sub(text, q, q) ~= "\\" then
					local inner = sub(text, p + 1, q - 1)
					if mark == '"' then inner = inner:gsub("\\(.)", function(c)
						--: is(c, String)
						return c == "n" and "\n" or c == "r" and "\r" or c == "t" and "\t" or (c == '"' or c == "\\" or c == "$" or c == "`") and c or "\\" .. c
					end) end
					return q, inner, mark, nil
				end
				at = q + 2
			end
		end
		local comment = find(text, "[ \t]#", p)
		local ends = trimmed_end(text, p, comment and comment <= last and comment - 1 or last)
		return ends, sub(text, p, ends), "plain", nil
	end

	local function read(text, pause)
		--: is(text, String); is(pause, Optional(Function({}, {})))
		--: returns(tree.Read)
		local root, top, comments = tree.new("file", 0, #text), tree.new("record", 0, #text), {}
		--: is(comments, List(Span))
		top.style = "root"
		root.items[1] = top
		local now, waiting, said_to = top, {}, 0 --: is(waiting, List(Span)); is(said_to, Number)
		local function end_section()
			local entry = now.entry
			if now ~= top then
				entry.value_to = max(entry.value_to, said_to)
				tree.add_span(now, { from = entry.first, to = entry.value_to })
			end
		end
		local begins = find(text, "%S") or 0
		local function first_of(from)
			--: is(from, Number)
			--: returns(Number)
			local first, moved_end = tree.move_detached_comments_to_syntax_tree_node(text, waiting, from, begins, now)
			said_to = max(said_to, moved_end)
			return first
		end
		local at = sub(text, 1, 3) == "\239\187\191" and 4 or 1
		while at <= #text do
			if pause then pause() end
			local last = line_end(text, at)
			local p = find(text, "[^ \t\r\n]", at) or #text + 1
			if p > last then
				at = last + 2
				continue
			end
			local first_char, ends = sub(text, p, p), trimmed_end(text, p, last)
			if find(o.comments, first_char, 1, true) then
				local comment = { from = p - 1, to = ends } --: is(comment, Span)
				comments[#comments + 1], waiting[#waiting + 1] = comment, comment
				at = last + 2
				continue
			end
			if o.sections and first_char == "[" then
				local first = first_of(p - 1)
				end_section()
				tree.move_comments_to_syntax_tree_node(top, waiting)
				-- The last one in the line.
				local closed = find(text, "%][^%]\n]*", p)
				local node = tree.new("record", ends, ends)
				local entry = node.entry
				if closed and closed <= ends then
					entry.name, entry.name_from, entry.name_to = sub(text, p + 1, closed - 1), p, closed - 1
					entry.value_from = closed - 1
				else entry.name, entry.name_from, entry.name_to, entry.error_message = sub(text, p + 1, ends), p, ends, "Missing closing ]." end
				node.style, entry.start_byte, entry.first, entry.end_byte, entry.full_end_byte = "header", p - 1, first, ends, ends
				node.over = top
				top.items[#top.items + 1] = node
				now, said_to, at = node, ends, last + 2
				continue
			end
			-- A name and its value -----------------------------------------------------------------------
			local first = first_of(p - 1)
			tree.move_comments_to_syntax_tree_node(now, waiting)
			local name_from = p
			if o.is_shell then name_from = text:match("^export[ \t]+()", p) or p end
			local equals = find(text, "[" .. o.separators .. "]", name_from)
			if equals and equals > last then equals = nil end
			local name_to = trimmed_end(text, name_from, equals and equals - 1 or ends)
			local value_from = equals and (find(text, "[^ \t]", equals + 1) or #text + 1) or name_to + 1
			if value_from > last then value_from = max(name_to, equals or 0) + 1 end
			local node = tree.new(equals and "text" or "nothing", value_from - 1, max(value_from - 1, ends))
			local entry, col = node.entry, p - at
			local style, why = "plain", nil --: is(style, String); is(why, Optional(String))
			local stop, value = ends, equals and sub(text, value_from, ends) or ""
			if o.is_shell and equals then stop, value, style, why = shell_value(text, value_from, last) else
				-- What goes on in the next lines.
				while o.continues and sub(text, stop, stop) == "\\" or o.is_indented and equals do
					local next_ = line_end(text, stop + 1) + 2
					local begins = find(text, "[^ \t\r]", next_)
					local goes_on = o.continues and sub(text, stop, stop) == "\\"
					if next_ > #text or not begins or not goes_on and (sub(text, begins, begins) == "\n" or begins - next_ <= col or find(o.comments, sub(text, begins, begins), 1, true)) then break end
					stop, style = max(stop + 1, trimmed_end(text, next_, line_end(text, next_))), "lines"
				end
				if style == "lines" then value = sub(text, value_from, stop) end
			end
			last = line_end(text, max(stop, p))
			node.value, node.style = value, style
			entry.name, entry.name_from, entry.name_to, entry.start_byte, entry.first = sub(text, name_from, name_to), name_from - 1, name_to, p - 1, first
			entry.value_to = max(value_from - 1, stop)
			entry.end_byte = max(entry.value_to, name_to)
			entry.full_end_byte = entry.end_byte
			if name_to < name_from then why = "Missing key." elseif not equals and o.is_shell and p == name_from then why = "Missing = and value." end
			local rest = find(text, "[^ \t\r]", stop + 1)
			if o.is_shell and rest and rest <= last then
				if sub(text, rest, rest) == "#" then
					local comment = { from = rest - 1, to = trimmed_end(text, rest, last) } --: is(comment, Span)
					comments[#comments + 1], now.comments[#now.comments + 1] = comment, comment
				else why = why or "Only one value is allowed here." end
			end
			entry.error_message = why
			node.over = now
			now.items[#now.items + 1] = node
			said_to, at = trimmed_end(text, p, last), last + 2
			tree.add_span(node, { from = first, to = said_to })
		end
		for _, one in ipairs(waiting) do now.comments[#now.comments + 1], said_to = one, max(said_to, one.to) end
		end_section()
		return tree.finish(text, root, comments, nil, pause)
	end

	local function shell_source(text, style)
		--: is(text, String); is(style, String)
		--: returns(String)
		if style == "'" and not find(text, "'", 1, true) then return "'" .. text .. "'" end
		if style == "plain" and not find(text, "[%s#'\"\\$`]") then return text end
		if style == "plain" and not find(text, "['\n\r]") then return "'" .. text .. "'" end
		return '"' .. text:gsub('["\\$`]', "\\%0"):gsub("\n", "\\n"):gsub("\r", "\\r") .. '"'
	end
	-- Why a value can't be written so that it's read again as it was.
	local function trouble(text)
		--: is(text, String)
		--: returns(Optional(String))
		if o.is_shell then return nil end
		if find(text, "[\r\n]") then return "Multiline values aren't supported here." end
		if find(text, "^%s") or find(text, "%s$") then return "Leading and trailing spaces aren't kept in this format." end
		if o.continues and find(text, "\\$") then return "A value here can't end with \\." end
		return nil
	end

	-- A source is what is typed: only when it goes into a file does it get its quotes. A section is SECTION with its lines.
	local function value(source)
		--: is(source, String)
		--: returns(Optional(Node), Optional(String), Number)
		if source:sub(1, #SECTION) == SECTION then
			local inner = read(source:sub(#SECTION + 1))
			local top = inner.root.items[1]
			if top then return top, nil, #inner.comments end
		end
		if source == NAME_ONLY and not o.is_shell then return tree.new("nothing", 0, 0), nil, 0 end
		local why = trouble(source)
		if why then return nil, why, 0 end
		local node = tree.new("text", 0, #source)
		node.value = source
		return node, nil, 0
	end

	-- What stands between a name and its value: as beside it, or as first in the file.
	local function gap_in(text, holder)
		--: is(text, String); is(holder, Node)
		--: returns(String)
		local top = holder.style == "root" and holder or holder.over or holder
		for _, over in ipairs({ holder, top, unpack(top.items) }) do
			for _, one in ipairs(over.items) do
				local gap = one.node_type == "text" and one.value ~= "" and sub(text, one.entry.name_to + 1, one.entry.value_from)
				if gap and not find(gap, "\n", 1, true) then return gap end
			end
		end
		return o.equals
	end

	local spec = { read = read, value = value, set = function(text, node, source)
		--: is(text, String); is(node, Node); is(source, String)
		local entry = node.entry
		if node.node_type == "record" then return nil, FAILED end
		if node.style == "lines" then return nil, "Multiline value. Edit the file as text." end
		if source == NAME_ONLY and not o.is_shell then return { part(text, entry.name_to, entry.value_to, "") }, nil end
		local why = trouble(source)
		if why then return nil, why end
		local own = o.is_shell and shell_source(source, node.style == "" and "plain" or node.style) or source
		if node.node_type == "nothing" then return { part(text, entry.name_to, entry.name_to, gap_in(text, node.over or node) .. own) }, nil end
		return { part(text, entry.value_from, entry.value_to, own) }, nil
	end, rename = function(text, node, name)
		--: is(text, String); is(node, Node); is(name, String)
		local is_wrong = name == "" or find(name, "[\r\n]") or find(name, "^%s") or find(name, "%s$")
		if node.node_type == "record" then is_wrong = is_wrong or find(name, "]", 1, true)
		else is_wrong = is_wrong or find(name, "^[%[" .. o.comments .. "]") or find(name, "[" .. o.separators .. "]") or o.is_shell and not find(name, "^[%w_.%-]+$") end
		if is_wrong then return nil, "“" .. name .. "” isn't a valid key in this format." end
		return { part(text, node.entry.name_from, node.entry.name_to, name) }, nil
	end, move = function(text, a, b)
		--: is(text, String); is(a, Node); is(b, Node)
		if (a.node_type == "record") ~= (b.node_type == "record") then return nil, "Keys without a section must come before the first section." end
		local x, y = a.spans[1], b.spans[1]
		if not x or not y or x.to > y.from then return nil, FAILED end
		return { part(text, x.from, x.to, sub(text, y.from + 1, y.to)), part(text, y.from, y.to, sub(text, x.from + 1, x.to)) }, nil
	end, remove = function(text, holder, gone)
		--: is(text, String); is(holder, Node); is(gone, Set(String))
		local inside = holder.inside
		if not inside then return nil, FAILED end
		local out = parts.comments_gone(text, inside, gone)
		for _, one in ipairs(holder.items) do
			local span = one.spans[1]
			if not gone[one.entry.key] or not span then continue end
			local cut = parts.gone_from(text, span.from, span.to)
			local after = one.node_type == "record" and text:match("^%s*\n()", cut.pos + #cut.removed + 1)
			if after then cut = part(text, cut.pos, after - 1, "") end
			-- The last section goes with the empty lines before it.
			if one.node_type == "record" and not find(text, "%S", cut.pos + #cut.removed + 1) then
				local from = cut.pos
				while from > 1 and find(sub(text, from - 1, from), "^[\r\n]\n$") do from = from - 1 end
				cut = part(text, from, #text, "")
			end
			out[#out + 1] = cut
		end
		return out, nil
	end, add = function(text, holder, after, new)
		--: is(text, String); is(holder, Node); is(after, Number); is(new, List(New))
		if holder.node_type ~= "record" then return nil, after, FAILED end
		local only_sections, gap = #holder.items > 0 and holder.style == "root", gap_in(text, holder)
		for _, one in ipairs(holder.items) do only_sections = only_sections and one.node_type == "record" end
		local lines, sections = {}, {}
		--: is(lines, List(String)); is(sections, List(String))
		local near, margin = nil, "" --: is(near, Optional(Node))
		for i, one in ipairs(holder.items) do if one.node_type ~= "record" and (i <= after or not near and after > 0) then near = one end end
		local like = near or holder.items[1]
		if like and like.node_type ~= "record" then margin = parts.margin(text, like.entry.start_byte) end
		for _, one in ipairs(new) do
			local name = one.name or ""
			if one.source:sub(1, #SECTION) == SECTION or only_sections then
				if holder.style ~= "root" or not o.sections then return nil, after, "Sections can't be nested." end
				if one.source == "" then one.source = SECTION elseif one.source:sub(1, #SECTION) ~= SECTION then return nil, after, "Only sections are allowed here. Leave the value empty to add one." end
				sections[#sections + 1] = "[" .. name .. "]\n" .. one.source:sub(#SECTION + 1)
			else
				local is_name_only = one.source == NAME_ONLY and not o.is_shell
				local why = not is_name_only and trouble(one.source) or nil
				if why then return nil, after, why end
				lines[#lines + 1] = is_name_only and margin .. name or margin .. name .. gap .. (o.is_shell and shell_source(one.source, "plain") or one.source)
			end
		end
		if #lines > 0 and #sections > 0 then return nil, after, "Paste keys and sections separately here." end
		if #sections > 0 then
			local all, next_ = table.concat(sections, "\n"):gsub("\n+$", ""), holder.items[after + 1]
			local span = next_ and next_.node_type == "record" and next_.spans[1]
			if span then return { part(text, span.from, span.from, all .. "\n\n") }, after, nil end
			local last = trimmed_end(text, 1, #text)
			return { part(text, last, last, (last > 0 and "\n\n" or "") .. all .. (last == #text and "\n" or "")) }, #holder.items, nil
		end
		local all = table.concat(lines, "\n")
		if near then
			local span = near.spans[1]
			local last = span and span.to or near.entry.full_end_byte
			return { part(text, last, last, "\n" .. all) }, near.entry.index, nil
		end
		local first = holder.items[1]
		local span = first and first.spans[1]
		if first and span and first.node_type ~= "record" then
			local from = span.from - #margin
			return { part(text, from, from, all .. "\n") }, 0, nil
		elseif holder.style == "header" then
			local last = line_end(text, holder.entry.name_to + 1)
			return { part(text, last, last, "\n" .. all) }, 0, nil
		elseif span then return { part(text, span.from, span.from, all .. "\n\n") }, 0, nil end
		return { part(text, #text, #text, (find(text, "[^\n]$") and "\n" or "") .. all .. "\n") }, 0, nil
	end, goes_with = function(node) return node end, source_of = function(typed, kind)
		--: is(typed, String); is(kind, String)
		if kind == "number" then return nil, "All values are strings in this format." end
		local why = trouble(typed)
		if why then return nil, why end
		return typed, "text"
	end, typed_of = function(text, entry)
		--: is(text, String); is(entry, Entry)
		local source = sub(text, entry.value_from + 1, entry.value_to)
		if entry.node_type ~= "text" or not o.is_shell then return source, false, nil end
		local _, said, _, why = shell_value(source, 1, #source)
		if why then return source, false, nil end
		return said, false, nil
	end, copied = function(text, nodes)
		--: is(text, String); is(nodes, List(Node))
		local out = {} --: is(out, List(String))
		for i, one in ipairs(nodes) do out[i] = sub(text, one.entry.start_byte + 1, one.node_type == "record" and one.entry.value_to or one.entry.end_byte) end
		return table.concat(out, "\n") .. "\n"
	end, pieces = function(given, _)
		--: is(given, String)
		local pasted = given:gsub("\r\n", "\n")
		local now = read(pasted)
		local top, out = now.root.items[1], {} --: is(out, List(New))
		if #now.mistakes > 0 then return nil, "Can't paste: " .. (now.mistakes[1] and now.mistakes[1].error_message or "") end
		for i, one in ipairs(top and top.items or {}) do
			local entry = one.entry
			if one.node_type == "nothing" then return nil, "Can't paste here: items need a key and a value." end
			if one.node_type == "record" then
				local first = line_end(pasted, entry.name_to + 1)
				out[i] = { name = entry.name, source = SECTION .. sub(pasted, first + 2, entry.value_to) .. "\n" }
			else out[i] = { name = entry.name, source = one.value } end
		end
		if #out == 0 then return nil, "Nothing to paste." end
		return out, nil
	end } --: is(spec, tree.Spec)
	if not o.sections then return tree.language(spec) end
	local function names_of(text)
		--: is(text, String)
		--: returns(List(String))
		local out, top = {}, read(text).root.items[1] --: is(out, List(String))
		for i, one in ipairs(top and top.items or {}) do out[i] = one.entry.name or "" end
		return out
	end
	local cut = cuts.ini(o.comments)
	return split.language(tree.language(spec), { cut = function(text, pause) return cut(text, names_of, pause) end, form = cuts.ini_form(o.comments), has_sections = true, is_alone = function(_) return true end })
end
