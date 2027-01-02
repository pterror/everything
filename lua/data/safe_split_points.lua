-- Where a large text can be cut so that each part says by itself what it says in the whole: in front of entries whose line can't belong to anything above. Then a change is read again only in the part that it's in.
--
--   cuts.yaml(text, pause), cuts.toml(text, names_of, pause), cuts.ini(comments)(text, names_of, pause) -> Held, or nil if the text can't be cut, which always means that it has to be read as a whole. names_of(text): the names at the top of a text. pause: as in data.language
--     Held: what a list or record is cut into. kind: "record", "list", or "file" where the parts are documents
--     Cut: from, to: its bytes, from 0. path: the key that what it's cut from has in it when it's read alone. count: how many entries are in it, and nothing else; nil: that's only known once it's read
--       inner: it's one entry, which is cut itself. Its parts are the bytes of this one
--
--   cuts.yaml_is_odd(text): whether it has what can depend on what is far away
--   cuts.yaml_form(text, path), toml_form, ini_form(comments)(text, path) -> how a part is built, and how many entries are in it, as in Cut. As long as that text is the same after a change in it, all other parts are what they were; nil: that has to be looked at. Then the names in it, if they may change to others that are nowhere else
--
-- What isn't cut: YAML with an alias, as that can mean what stands anywhere above, or with directives; TOML with the lines of one table in several places; what has the same name twice, or lines that begin less far in than others of the same.
local M = {}

--: Cut = { from = Number, to = Number, path = String, count = Optional(Number), inner = Optional(Held) }
--: Held = { kind = String, cuts = List(Cut) }
--: Line = { from = Number, name = String }

local language = require("data.language")

local byte, find, match, sub = string.byte, string.find, string.match, string.sub
-- What one is to have at least, and what an entry has to have so that it's cut itself.
local LEAST, LONG = 8192, 16384
local NEWLINE = 10

-- The line with the last thing before the byte p (from 1), with the spaces it begins with; "" if there's none.
local function line_before(text, p)
	--: is(text, String); is(p, Number)
	--: returns(String)
	local last = p - 1
	while last > 0 and find(text, "^%s", last) do last = last - 1 end
	local first = last
	while first > 0 and byte(text, first) ~= NEWLINE do first = first - 1 end
	return sub(text, first + 1, last)
end

-- Those from `lines` that follow one another, as cuts of at least LEAST bytes. is_free(p): whether the line that begins at p can be the first of one. inner(i): what the entry i is cut into.
local function joined(text, lines, stop, path, is_free, inner)
	--: is(text, String); is(lines, List(Line)); is(stop, Number); is(path, String); is(is_free, Function({ Number }, { Boolean })); is(inner, Function({ Number }, { Optional(Held) }))
	--: returns(List(Cut))
	local out = {} --: is(out, List(Cut))
	local first = 1
	local function close(i, to)
		--: is(i, Number); is(to, Number)
		--: returns()
		local one = lines[first]
		if not one or i < first then return end
		local from = one.from
		out[#out + 1] = { from = from - 1, to = to - 1, path = path, count = not find(sub(text, from, to - 1), "[#;!]") and i - first + 1 or nil, inner = nil }
		first = i + 1
	end
	for i, one in ipairs(lines) do
		local next_ = lines[i + 1]
		local to = next_ and next_.from or stop + 1
		local ends_free = not next_ or is_free(to)
		if to - one.from >= LONG and ends_free and is_free(one.from) then
			local held = inner(i)
			if held then
				close(i - 1, one.from)
				out[#out + 1] = { from = one.from - 1, to = to - 1, path = path, count = 1, inner = held }
				first = i + 1
				continue
			end
		end
		local begin = lines[first]
		if begin and ends_free and (to - begin.from >= LEAST or not next_) then close(i, to) end
	end
	return out
end

local function are_different(lines, others)
	--: is(lines, List(Line)); is(others, List(String))
	--: returns(Boolean)
	local seen = {} --: is(seen, Set(String))
	for _, name in ipairs(others) do
		if seen[name] then return false end
		seen[name] = true
	end
	for _, one in ipairs(lines) do
		if seen[one.name] then return false end
		seen[one.name] = true
	end
	return true
end
local function no_inner(_)
	--: is(_, Number)
	--: returns(Optional(Held))
	return nil
end

-- YAML ---------------------------------------------------------------------------------------------

local function yaml_free(text, pause)
	--: is(text, String); is(pause, Optional(Function({}, {})))
	--: returns(Function({ Number }, { Boolean }))
	return function(p)
		if pause then pause() end
		return not find(line_before(text, p), "^[ \t]*#")
	end
end

-- The entries that begin in the line at `from` and `col` further in, up to `stop`, and whether they are those of a list.
local function yaml_lines(text, from, stop, col, pause)
	--: is(text, String); is(from, Number); is(stop, Number); is(col, Number); is(pause, Optional(Function({}, {})))
	--: returns(Optional(List(Line)), Boolean)
	local spaces = (" "):rep(col)
	for less = 0, col - 1 do
		local at = find(text, "\n" .. (" "):rep(less) .. "[^ \r\n#]", from)
		if at and at < stop then return nil, false end
	end
	local is_list = find(text, "^%-[ \r\n]", from + col) ~= nil
	local lines, at = {}, from --: is(lines, List(Line)); is(at, Number)
	while at <= stop do
		if pause then pause() end
		local p = at + col
		local is_dash = find(text, "^%-[ \r\n]", p) ~= nil
		if is_list then
			if not is_dash then return nil, false end
			lines[#lines + 1] = { from = at, name = "" }
		elseif not is_dash then
			local name = match(text, "^([%w_./$][^%c:#\"'{}%[%],&*!|>%%`]*):[ \r\n]", p) or match(text, "^'([^'\n]*)':[ \r\n]", p) or match(text, '^"([^"\\\n]*)":[ \r\n]', p)
			if not name or find(name, "%s$") then return nil, false end
			lines[#lines + 1] = { from = at, name = name }
		elseif #lines == 0 then return nil, false end
		local next_ = find(text, "\n" .. spaces .. "[^ \r\n#]", at)
		if not next_ then break end
		at = next_ + 1
	end
	return lines, is_list
end
-- What begins in the line at `from` and is `col` further in, up to `stop`. begin: where the first cut begins, at or before that line.
local function yaml_held(text, begin, from, stop, col, first_path, is_free, pause)
	--: is(pause, Optional(Function({}, {}))); is(text, String); is(begin, Number); is(from, Number); is(stop, Number); is(col, Number); is(first_path, String); is(is_free, Function({ Number }, { Boolean }))
	--: returns(Optional(Held))
	local lines, is_list = yaml_lines(text, from, stop, col, pause)
	if not lines or not is_list and not are_different(lines, {}) then return nil end
	local first = lines[1]
	if not first then return nil end
	first.from = begin
	local cuts = joined(text, lines, stop, "/0", is_free, function(i)
		local one, next_ = lines[i], lines[i + 1]
		if not one or is_list or i == 1 and begin ~= from then return nil end
		local to = next_ and next_.from - 1 or stop
		local head = match(text, "^[^\n]-:[ \r]*\n()", one.from)
		local inner = head and find(text, "[^ \r\n]", head)
		if not head or not inner or inner > to then return nil end
		-- The body begins with the line that its first word is in.
		local start = inner
		while byte(text, start - 1) == 32 do start = start - 1 end
		local further = inner - start
		if byte(text, inner) == 35 or further <= col and not (further == col and find(text, "^%-[ \r\n]", inner)) or find(line_before(text, to + 1), "^[ \t]*#") then return nil end
		return yaml_held(text, one.from, start, to, further, "/0/" .. language.escape_name_for_document_entry_key(one.name), is_free, pause)
	end)
	local top = cuts[1]
	if not top or #cuts < 2 then return nil end
	if not top.inner then top.path = first_path end
	return { kind = is_list and "list" or "record", cuts = cuts }
end

-- What is in the line of a byte before it.
local function line_begin(text, p)
	--: is(text, String); is(p, Number)
	--: returns(String)
	local first = p - 1
	while first > 0 and byte(text, first) ~= NEWLINE do first = first - 1 end
	return sub(text, first + 1, p - 1)
end

-- Whether something in it can depend on what is far away.
local function yaml_is_odd(text)
	--: is(text, String)
	--: returns(Boolean)
	if byte(text) == 239 or byte(text) == 37 or find(text, "\n%", 1, true) or find(text, "\n...", 1, true) or find(text, "^ *\t") then return true end
	-- Looking for one letter is many times quicker than for a pattern.
	for _, one in ipairs({ { letter = "*", around = "^[%s%[,{]%*[^%s*]" }, { letter = "\t", around = nil } }) do
		local at = find(text, one.letter, 2, true)
		while at do
			local around = one.around
			if around and find(text, around, at - 1) or not around and find(line_begin(text, at), "^ *$") then return true end
			at = find(text, one.letter, at + 1, true)
		end
	end
	return false
end
M.yaml_is_odd = yaml_is_odd
-- Where the first line that says something begins, after comments and `---`, and how far in; nil if none does, or something is odd.
local function yaml_first(text)
	--: is(text, String)
	--: returns(Optional(Number), Number)
	local at = 1
	while true do
		local p = find(text, "[^ \r\n]", at)
		if not p then return nil, 0 end
		local line = p
		while line > at and byte(text, line - 1) == 32 do line = line - 1 end
		if line == p and find(text, "^%-%-%-%f[%s]", p) then
			local after = match(text, "^%-%-%-[ \r]*\n()", p)
			if not after then return nil, 0 end
			at = after
		elseif byte(text, p) ~= 35 then return line, p - line
		else at = find(text, "\n", p, true) or #text + 1 end
	end
end

function M.yaml_form(text, path)
	--: is(text, String); is(path, String)
	--: returns(Optional(String), Optional(Number), Optional(List(String)))
	if yaml_is_odd(text) or find(line_before(text, #text + 1), "^[ \t]*#") or byte(text, #text) ~= NEWLINE then return nil, nil, nil end
	local has_comment, count = find(text, "[#;!]") ~= nil, 0
	if path == "" then
		if not find(text, "^%-%-%-%f[%s]") then return nil, nil, nil end
		for _ in ("\n" .. text):gmatch("\n%-%-%-%f[%s]") do count = count + 1 end
		return "file", not has_comment and count or nil, nil
	end
	if find(text, "\n---", 1, true) and find(text, "\n%-%-%-%f[%s]") then return nil, nil, nil end
	local line, col = yaml_first(text)
	if not line then return nil, nil, nil end
	local head = sub(text, 1, line - 1)
	if path ~= "/0" then
		-- The line with its own name is above.
		local body = match(text, "^[^\n]-:[ \r]*\n()", line)
		local inner = body and find(text, "[^ \r\n]", body)
		if not body or not inner or byte(text, inner) == 35 then return nil, nil, nil end
		local own = inner
		while byte(text, own - 1) == 32 do own = own - 1 end
		head, line, col, has_comment = head .. sub(text, line, body - 1), own, inner - own, true
	end
	local lines, is_list = yaml_lines(text, line, #text, col, nil)
	if not lines or not is_list and not are_different(lines, {}) then return nil, nil, nil end
	local names = {} --: is(names, List(String))
	if not is_list then for i, one in ipairs(lines) do names[i] = one.name end end
	return head .. "\n" .. col .. (is_list and "list" or "record"), not has_comment and #lines or nil, names
end

function M.yaml(text, pause)
	--: is(text, String); is(pause, Optional(Function({}, {})))
	--: returns(Optional(Held))
	if yaml_is_odd(text) then return nil end
	local is_free = yaml_free(text, pause)
	local begins = find(text, "%-%-%-%f[%s]", 1)
	if begins and begins > 1 and byte(text, begins - 1) ~= NEWLINE then begins = nil end
	local second = find(text, "\n---", begins or 1, true) and find(text, "\n%-%-%-%f[%s]", begins or 1) or nil
	if second then
		local lines, at = {}, second + 1 --: is(lines, List(Line)); is(at, Number)
		if begins and begins < second then
			if begins > 1 then return nil end
			lines[1] = { from = 1, name = "" }
		else return nil end
		while true do
			lines[#lines + 1] = { from = at, name = "" }
			local next_ = find(text, "\n%-%-%-%f[%s]", at)
			if not next_ then break end
			at = next_ + 1
		end
		local cuts = joined(text, lines, #text, "", is_free, no_inner)
		return #cuts > 1 and { kind = "file", cuts = cuts } or nil
	end
	local line, col = yaml_first(text)
	return line and yaml_held(text, 1, line, #text, col, "/0", is_free, pause)
end

-- TOML ---------------------------------------------------------------------------------------------

--: Section = { from = Number, name = String, is_many = Boolean }
function M.toml(text, names_of, pause)
	--: is(pause, Optional(Function({}, {}))); is(text, String); is(names_of, Function({ String }, { List(String) }))
	--: returns(Optional(Held))
	if byte(text) == 239 or find(text, "\n[ \t]+%[%[?[%w_\"'. -]+%]%]?[ \t]*\r?\n") then return nil end
	local function is_free(p)
		--: is(p, Number)
		--: returns(Boolean)
		if pause then pause() end
		local line = line_before(text, p)
		return not find(line, "^[ \t]*#")
	end
	local sections, at = {}, find(text, "^%[") and 0 or find(text, "\n[", 1, true) --: is(sections, List(Section)); is(at, Optional(Number))
	local from = 1
	while at do
		if pause then pause() end
		local p = at + 1
		local open, name = match(text, "^(%[%[?)[ \t]*([%w_-]+)[ \t]*[%].]", p)
		if not open then open, name = match(text, '^(%[%[?)[ \t]*"([^"\\\n]*)"[ \t]*[%].]', p) end
		if not open then open, name = match(text, "^(%[%[?)[ \t]*'([^'\n]*)'[ \t]*[%].]", p) end
		-- In a list or a text over several lines, a line can look like this, too.
		local before = line_before(text, p)
		if not open or not name or find(before, "[,%[]$") then
			if match(text, "^%[%[?[^%],\n]+%]%]?[ \t]*\r?\n", p) then return nil end
		else
			local _, double = sub(text, from, p - 1):gsub('"""', "")
			local _, single = sub(text, from, p - 1):gsub("'''", "")
			if double % 2 == 1 or single % 2 == 1 then return nil end
			sections[#sections + 1], from = { from = p, name = name, is_many = open == "[[" and match(text, "^%][ \t]*%][ \t]*\r?\n", (find(text, "]", p, true) or p)) ~= nil and not find(sub(text, p, find(text, "]", p, true) or p), ".", 1, true) }, p
		end
		at = find(text, "\n[", p, true)
	end
	local first = sections[1]
	if not first then return nil end
	-- Tables after one another whose name begins with the same.
	local lines, begins = {}, {} --: is(lines, List(Line)); is(begins, List(Number))
	for i, one in ipairs(sections) do
		local last = lines[#lines]
		if not last or last.name ~= one.name then lines[#lines + 1], begins[#begins + 1] = { from = one.from, name = one.name }, i end
	end
	local head = sub(text, 1, first.from - 1)
	local head_names = names_of(head)
	if not are_different(lines, head_names) then return nil end
	local cuts = joined(text, lines, #text, "/0", is_free, function(i)
		local low, high = begins[i] or 1, (begins[i + 1] or #sections + 1) - 1
		local line, own = lines[i], {} --: is(own, List(Line))
		if not line or not (sections[low] and sections[low].is_many) then return nil end
		for k = low, high do
			local one = sections[k]
			if one and one.is_many then own[#own + 1] = { from = one.from, name = "" } end
		end
		local next_ = lines[i + 1]
		local stop = next_ and next_.from - 1 or #text
		if find(line_before(text, stop + 1), "^[ \t]*#") then return nil end
		local inner = joined(text, own, stop, "/0/" .. language.escape_name_for_document_entry_key(line.name), is_free, no_inner)
		return #inner > 1 and { kind = "list", cuts = inner } or nil
	end)
	if first.from > 1 then table.insert(cuts, 1, { from = 0, to = first.from - 1, path = "/0", count = nil, inner = nil }) end
	if not is_free(first.from) or #cuts < 2 and not (cuts[1] and cuts[1].inner) then return nil end
	return { kind = "record", cuts = cuts }
end

function M.toml_form(text, path)
	--: is(text, String); is(path, String)
	--: returns(Optional(String), Optional(Number), Optional(List(String)))
	local last = line_before(text, #text + 1)
	if byte(text, 1) ~= 91 or byte(text, #text) ~= NEWLINE or find(last, "^[ \t]*#") or find(last, "[,%[]$") or find(text, "\n[ \t]+%[%[?[%w_\"'. -]+%]%]?[ \t]*\r?\n") or find(text, '"""', 1, true) or find(text, "'''", 1, true) then return nil, nil, nil end
	local out, count, name = { path }, 0, path:sub(4) --: is(out, List(String))
	for line in ("\n" .. text):gmatch("\n(%[[^\n]*)") do
		if path == "/0" then out[#out + 1] = line
		-- Items may come and go, each with what is below it.
		elseif match(line, "^%[%[([%w_-]+)%]%][ \t\r]*$") == name then count = count + 1
		elseif match(line, "^%[%[?([%w_-]+)%.") ~= name then return nil, nil, nil end
	end
	if path ~= "/0" and not find(text, "^%[%[[%w_-]+%]%]") then return nil, nil, nil end
	return table.concat(out, "\n"), path ~= "/0" and not find(text, "[#;!]") and count or nil, nil
end

-- INI ------------------------------------------------------------------------------------------------

function M.ini(comments)
	--: is(comments, String)
	--: returns(Function({ String, Function({ String }, { List(String) }), Optional(Function({}, {})) }, { Optional(Held) }))
	return function(text, names_of, pause)
		--: is(pause, Optional(Function({}, {}))); is(text, String); is(names_of, Function({ String }, { List(String) }))
		if byte(text) == 239 or find(text, "\n[ \t]+%[") or find(text, "\\\r?\n") then return nil end
		local function is_free(p)
			--: is(p, Number)
			--: returns(Boolean)
			local first = match(line_before(text, p), "^[ \t]*(.)")
			return first == nil or not find(comments, first, 1, true)
		end
		local lines, at = {}, find(text, "^%[") and 0 or find(text, "\n[", 1, true) --: is(lines, List(Line)); is(at, Optional(Number))
		while at do
			if pause then pause() end
			local name = match(text, "^%[([^%]\n]*)%][ \t]*\r?\n", at + 1)
			if not name then return nil end
			lines[#lines + 1] = { from = at + 1, name = name }
			at = find(text, "\n[", at + 1, true)
		end
		local first = lines[1]
		if not first or not is_free(first.from) or not are_different(lines, names_of(sub(text, 1, first.from - 1))) then return nil end
		local cuts = joined(text, lines, #text, "/0", is_free, no_inner)
		if first.from > 1 then table.insert(cuts, 1, { from = 0, to = first.from - 1, path = "/0", count = nil, inner = nil }) end
		return #cuts > 1 and { kind = "record", cuts = cuts } or nil
	end
end

function M.ini_form(comments)
	--: is(comments, String)
	--: returns(Function({ String, String }, { Optional(String), Optional(Number), Optional(List(String)) }))
	return function(text, _)
		--: is(text, String)
		local first = match(line_before(text, #text + 1), "^[ \t]*(.)")
		if byte(text, 1) ~= 91 or byte(text, #text) ~= NEWLINE or first and find(comments, first, 1, true) or find(text, "\n[ \t]+%[") or find(text, "\\\r?\n") then return nil, nil, nil end
		local out = {} --: is(out, List(String))
		for line in ("\n" .. text):gmatch("\n(%[[^\n]*)") do out[#out + 1] = line end
		return table.concat(out, "\n"), not find(text, "[#;!]") and #out or nil, nil
	end
end

return M
