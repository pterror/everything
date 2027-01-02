-- What stands before a text in Markdown between two lines of "---": properties, in YAML. Only the lines of a property change that is changed; comments, their order, how
-- the others are written, and what isn't understood stay. Only a comment behind a value that is changed goes with it.
--
--   front.read(content) -> properties, body_from: how many bytes come before the text. A list is several properties with one name; what is in something else isn't told
--   front.change(content, taken, put, rules) -> the content, or nil and why. rules.lists: names that are always lists there. In YAML a property is called as `rules.written` says, if it does
--   front.links(content) -> each "[[Note]]" in a value: { name, address: with the brackets, from_source, to_source }
--   front.property(name, value) -> what a value of JSON is as properties
local json = require("web.json")
local property = require("search.property")
local schema = require("net.json_schema")
local tree = require("data.syntax_tree")
local reader = require("data.yaml_read")
local values = require("net.yaml")
local yaml = require("data.yaml")

local M = {}

--: Rules = { lists = Set(String), written = Map(String, String) }
-- from_byte: 1 is the first. to_byte: with the end of its last line. value: nil if something is wrong with it
--: Entry = { name = String, from_byte = Number, to_byte = Number, value = Optional(json.Json) }
--: Front = { entries = List(Entry), inner_from = Number, inner_to = Number, body_from = Number, ends = String }

local function is_sound(node)
	--: is(node, tree.Node)
	--: returns(Boolean)
	if node.entry.error_message and node.entry.error_message ~= reader.TWICE then return false end
	for _, one in ipairs(node.items) do if not is_sound(one) then return false end end
	return true
end

-- nil: there is none.
local function find(content)
	--: is(content, String)
	--: returns(Optional(Front))
	local start, ends = content:match("^%-%-%-[ \t]*()(\r?\n)")
	if not start or not ends then return nil end
	local inner_from = start + #ends
	local at = inner_from
	while true do
		local line, next_at = content:match("^([^\n]*)\n()", at)
		if not line or not next_at then
			line, next_at = content:sub(at), #content + 1
			if line == "" then return nil end
		end
		if line:find("^%-%-%-[ \t\r]*$") or line:find("^%.%.%.[ \t\r]*$") then
			local entries, inner = {}, content:sub(inner_from, at - 1)
			--: is(entries, List(Entry))
			local top = reader.read(inner).root.items[1]
			for _, one in ipairs(top and top.node_type == "record" and top.style == "block" and top.items or {}) do
				local entry = one.entry
				local name = entry.name
				if not name then continue end
				local _, last = inner:find("\n", math.max(entry.full_end_byte, 1), true)
				if inner:sub(entry.full_end_byte, entry.full_end_byte) == "\n" then last = entry.full_end_byte end
				local value = nil --: is(value, Optional(json.Json))
				if is_sound(one) then value = values.json_from_node(one) end
				entries[#entries + 1] = { name = name, from_byte = inner_from + entry.start_byte, to_byte = inner_from - 1 + (last or #inner), value = value }
			end
			return { entries = entries, inner_from = inner_from, inner_to = at, body_from = next_at - 1, ends = ends }
		end
		if next_at > #content then return nil end
		at = next_at
	end
end

function M.property(name, value)
	--: is(name, String); is(value, json.Json)
	--: returns(List(property.Property))
	local all = {}
	--: is(all, List(property.Property))
	local function add(one)
		--: is(one, json.Json)
		--: returns()
		if type(one) == "string" then all[#all + 1] = { discriminator = "text", name = name, text = one }
		elseif type(one) == "number" then all[#all + 1] = { discriminator = "number", name = name, number = one }
		elseif type(one) == "boolean" then all[#all + 1] = { discriminator = "yes or no", name = name, is_true = one } end
	end
	local items = schema.items_from_json(value)
	if items then for _, one in ipairs(items) do add(one) end else add(value) end
	return all
end

local function is_understood(value)
	--: is(value, Optional(json.Json))
	--: returns(Boolean)
	for _, one in ipairs(value ~= nil and schema.items_from_json(value) or {}) do if type(one) == "table" and one.discriminator ~= "null" then return false end end
	return value ~= nil and schema.fields_from_json(value) == nil
end

-- Those for whom others have another name.
local TOLD = { tags = property.names.tag, aliases = "alias" }
--: is(TOLD, Map(String, String))
-- Obsidian also takes several in one text.
local function several(name, value)
	--: is(name, String); is(value, json.Json)
	--: returns(json.Json)
	if (name ~= "tags" and name ~= "tag") or type(value) ~= "string" then return value end
	local items = {}
	--: is(items, List(json.Json))
	for one in value:gmatch("[^%s,]+") do items[#items + 1] = one end
	return { discriminator = "list", items = items }
end
local function properties_of(entry)
	--: is(entry, Entry)
	--: returns(List(property.Property))
	local value = entry.value
	if value == nil then return {} end
	local all = M.property(TOLD[entry.name] or entry.name, several(entry.name, value))
	if all[1] and all[1].name == property.names.tag then for _, one in ipairs(all) do if one.discriminator == "text" then one.text = one.text:gsub("^#", "") else continue end end end
	return all
end

function M.read(content)
	--: is(content, String)
	--: returns(List(property.Property), Number)
	local front, all = find(content), {}
	--: is(all, List(property.Property))
	if not front then return all, 0 end
	for _, entry in ipairs(front.entries) do for _, one in ipairs(properties_of(entry)) do all[#all + 1] = one end end
	return all, front.body_from
end

--: LinkThere = { name = String, address = String, from_source = Number, to_source = Number }
function M.links(content)
	--: is(content, String)
	--: returns(List(LinkThere))
	local front, all = find(content), {}
	--: is(all, List(LinkThere))
	for _, entry in ipairs(front and front.entries or {}) do
		for from, target, to in content:sub(entry.from_byte, entry.to_byte):gmatch("()%[%[([^%[%]\n|]+)[^%[%]\n]*%]%]()") do
			all[#all + 1] = { name = TOLD[entry.name] or entry.name, address = "[[" .. target .. "]]", from_source = entry.from_byte + from - 2, to_source = entry.from_byte + to - 2 }
		end
	end
	return all
end

M.same = property.have_same_property_value

-- As short as it can be and still be read as the same.
local function scalar(one, is_in_brackets)
	--: is(one, property.Property); is(is_in_brackets, Boolean)
	--: returns(Optional(String), Optional(String))
	if one.discriminator == "number" then return json.serialize_number(one.number), nil elseif one.discriminator == "yes or no" then return one.is_true and "true" or "false", nil
	elseif one.discriminator == "time" then return nil, "dates and times there are texts without a time zone" end
	-- Obsidian takes it for a day only without quotes.
	if reader.is_date(one.text) then return one.text, nil end
	return yaml.text_source(one.text, "plain", is_in_brackets)
end

function M.change(content, taken, put, rules)
	--: is(content, String); is(taken, List(property.Property)); is(put, List(property.Property)); is(rules, Rules)
	--: returns(Optional(String), Optional(String))
	local front, order, wanted = find(content), {}, {}
	--: is(order, List(String)); is(wanted, Map(String, List(property.Property)))
	local entry_of = {}
	--: is(entry_of, Map(String, Entry))
	if front then for _, entry in ipairs(front.entries) do
		local name = TOLD[entry.name] or (entry.name == "tag" and property.names.tag) or entry.name
		if not entry_of[name] then entry_of[name] = entry end
	end end
	local function now(name)
		--: is(name, String)
		--: returns(List(property.Property))
		local known = wanted[name]
		if known then return known end
		local entry, all = entry_of[name], {}
		--: is(all, List(property.Property))
		if entry then all = properties_of(entry) end
		order[#order + 1], wanted[name] = name, all
		return all
	end
	for _, one in ipairs(taken) do
		local all, found = now(one.name), nil
		--: is(found, Optional(Number))
		for i, own in ipairs(all) do if not found and property.have_same_property_value(own, one) then found = i end end
		if not found then return nil, "it has no such " .. one.name end
		table.remove(all, found)
	end
	for _, one in ipairs(put) do
		if one.name == "" then return nil, "a property needs a name" end
		local all = now(one.name)
		all[#all + 1] = one
	end

	local ends = front and front.ends or content:match("\r?\n") or "\n"
	-- From the last to the first, so that the places of the others stay.
	table.sort(order, function(a, b)
		local first, second = entry_of[a], entry_of[b]
		if first and second then return first.from_byte > second.from_byte end
		if first or second then return second ~= nil end
		return a < b
	end)
	local added = {}
	--: is(added, List(String))
	for _, name in ipairs(order) do
		local all, entry = wanted[name] or {}, entry_of[name]
		local before = entry and content:sub(entry.from_byte, entry.to_byte) or ""
		local key = entry and before:match("^(\"[^\"]*\"%s*:)") or entry and before:match("^('[^']*'%s*:)") or entry and before:match("^([^:]*:)") or yaml.name_source(rules.written[name] or name) .. ":"
		local text = ""
		local in_brackets = before:find("^[^\n]*:%s*%[") ~= nil
		local was_list = in_brackets or before:find("\n%s*%-") ~= nil
		if entry and not is_understood(entry.value) then return nil, name .. " has a value there that can't be read" end
		if #all == 1 and not was_list and not rules.lists[name] then
			local first = all[1]
			if first then
				local value, why = scalar(first, false)
				if not value then return nil, why end
				text = key .. " " .. value .. ends
			end
		elseif #all > 0 then
			local values, indent = {}, before:match("\n([ \t]*)%-") or "  "
			--: is(values, List(String))
			for i, one in ipairs(all) do
				local value, why = scalar(one, in_brackets)
				if not value then return nil, why end
				values[i] = value
			end
			if in_brackets then text = key .. " [" .. table.concat(values, ", ") .. "]" .. ends
			else text = key .. ends .. indent .. "- " .. table.concat(values, ends .. indent .. "- ") .. ends end
		end
		if entry then content = content:sub(1, entry.from_byte - 1) .. text .. content:sub(entry.to_byte + 1)
		else table.insert(added, 1, text) end
	end
	table.sort(added)
	local new = table.concat(added)
	local there = find(content)
	if there then
		content = content:sub(1, there.inner_to - 1) .. new .. content:sub(there.inner_to)
		-- Nothing is left between the lines.
		if new == "" and content:sub(there.inner_from, there.inner_to - 1) == "" and front and front.inner_from < front.inner_to then content = content:sub(there.body_from + 1) end
	elseif new ~= "" then content = "---" .. ends .. new .. "---" .. ends .. content end
	return content, nil
end

return M
