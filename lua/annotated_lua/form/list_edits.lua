-- Edits that put something before the items of a list and take others out of it, and leave the layout of the rest. For what carry.lua hands from function to function.
--
-- list: of handing.lua. goes: { [index] = true }: the items that go. Each gives edits of rewrite.lua, without their place
-- M.separator(source, list): what stands between two items: a list that has each on a line of its own keeps that
-- M.change_list(source, list, text, goes): arguments or parameters. text: what comes, or ""
-- M.change_table(source, list, text, goes): the items of a table, whose "{" is at list.brace
-- M.change_signature(source, info, text, goes): what the top of a function says of its parameters. info: of handing.lua. goes: by the index of a statement
-- M.change_local(source, statement, goes): `local one, other = first, second`. statement: of handing.lua
-- M.can_go(source, list, index) -> whether no comment would go with this item
local M = {}

-- As wide as an annotation gets before another line begins
local WIDTH = 120

local function line_start(source, at)
	while at > 1 and source:byte(at - 1) ~= 10 do at = at - 1 end
	return at
end
M.line_start = line_start
-- The last byte of the line that has this byte, with its line end
function M.line_end(source, at) return source:find("\n", at, true) or #source end
local function width_of(text) return #text:gsub("\t", "    ") end

-- The bytes that go with items first to last, so that the separators still fit
local function range_of(items, first, last)
	if items[last + 1] then return items[first].from, items[last + 1].from - 1 end
	if first > 1 then return items[first - 1].to + 1, items[last].to end
	return items[first].from, items[last].to
end
function M.can_go(source, list, index)
	local from, to = range_of(list.items, index, index)
	return not source:sub(from, to):gsub("%-%-:", ""):find("--", 1, true)
end
local function count_kept(list, goes)
	local count = 0
	for index in ipairs(list.items) do count = count + (goes[index] and 0 or 1) end
	return count
end
local function without(list, goes)
	local edits, first = {}, nil
	for index in ipairs(list.items) do
		if goes[index] then
			first = first or index
			if not goes[index + 1] then
				local from, to = range_of(list.items, first, index)
				edits[#edits + 1], first = { from = from, to = to, parts = {} }, nil
			end
		end
	end
	return edits
end
local function insert(edits, at, text)
	if text ~= "" then table.insert(edits, 1, { from = at, to = at - 1, parts = { text } }) end
	return edits
end

local function change(list, text, goes, separator)
	local items = list.items
	if not items[1] then return insert({}, list.open, text) end
	if count_kept(list, goes) == 0 then return { { from = items[1].from, to = items[#items].to, parts = { text } } } end
	return insert(without(list, goes), list.open, text ~= "" and text .. separator or "")
end
function M.separator(source, list)
	local items = list.items
	if not items[1] then return ", " end
	local line = source:sub(line_start(source, list.open), list.open - 1)
	if not (line:find("^[ \t]*$") or line:find("^[ \t]*%-%-:[ \t]*$")) then return ", " end
	if items[2] and not source:sub(items[1].to, items[2].from):find("\n", 1, true) and not list.brace then return ", " end
	return ",\n" .. line
end
function M.change_list(source, list, text, goes)
	local edits = change(list, text, goes, M.separator(source, list))
	if list.needs_parentheses then
		-- From `f "text"` to `f(other, "text")`
		edits[1].parts[1], edits[1].from = "(" .. edits[1].parts[1], edits[1].from - #source:sub(1, list.open - 1):match("[ \t]*$")
		edits[#edits + 1] = { from = list.items[#list.items].to + 1, to = list.items[#list.items].to, parts = { ")" } }
	end
	return edits
end
function M.change_table(source, list, text, goes)
	if not list.items[1] then return insert({}, list.brace + 1, " " .. text .. (source:find("^%s", list.brace + 1) and "" or " ")) end
	return change(list, text, goes, M.separator(source, list))
end

function M.change_signature(source, info, text, goes)
	local signature = info.signature
	local start = line_start(source, signature and signature.from or info.from)
	local indentation = source:match("^[ \t]*", start)
	if signature then
		local list = { open = signature.from, items = signature.statements }
		local is_alone = source:sub(start, signature.from):find("^[ \t]*%-%-:") ~= nil
		if text == "" and count_kept(list, goes) == 0 then
			local to = signature.statements[#signature.statements].to
			local line_end = source:match("^[ \t]*\n()", to + 1)
			if is_alone and line_end then return { { from = start, to = line_end - 1, parts = {} } } end
			return { { from = start + #source:sub(start, signature.from - 1):gsub("[ \t]*%-%-:[ \t]*$", ""), to = to, parts = {} } }
		end
		local line = source:match("[^\n]*", start)
		local fits = signature.statements[1].name and width_of(line) + #text + 2 <= WIDTH
		return change(list, text, goes, fits and "; " or "\n" .. indentation .. (is_alone and "" or "\t") .. "--: ")
	end
	local after, last, edits = info.header_to + 1, info.to - 2, {}
	if text == "" then return edits end
	local function break_before(at, more)
		local from = at
		while source:find("^[ \t]", from - 1) do from = from - 1 end
		if source:sub(from - 1, from - 1) ~= "\n" then edits[#edits + 1] = { from = math.max(from, after), to = at - 1, parts = { "\n" .. indentation .. more } } end
	end
	if info.body_from and not source:sub(after, info.body_from - 1):find("\n", 1, true) then break_before(info.body_from, "\t") end
	if not source:sub(after, last - 1):find("\n", 1, true) or not info.body_from then break_before(last, "") end
	return insert(edits, after, "\n" .. indentation .. "\t--: " .. text)
end

function M.change_local(source, statement, goes)
	if count_kept(statement.names, goes) > 0 then
		local edits = without(statement.names, goes)
		for _, edit in ipairs(without(statement.values, goes)) do edits[#edits + 1] = edit end
		return edits
	end
	local start, line_end = line_start(source, statement.from), source:match("^[ \t]*\n()", statement.to + 1)
	if line_end and source:sub(start, statement.from - 1):find("^[ \t]*$") then return { { from = start, to = line_end - 1, parts = {} } } end
	return { { from = statement.from, to = statement.to, parts = {} } }
end

return M
