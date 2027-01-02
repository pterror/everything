-- What can be in a file with data, for data.data_outline: a type (net.service_types) with explanations and limits, and what holds where nothing is said. A text whose format is "color" is one such as #1d2127, one with "font" or "code font" the name of a font or the path of its file.
--
--   description.plain(type, names) -> the type as it is once names are followed and "all_of" is joined: never "named", and "all_of" only where that can't be said otherwise. What the others here take is that
--   description.within(type, names, kind, look) -> what the inside of a record or list of that type is, as such a type. kind: which of the two is there. look(name) -> what is there with that name, if that is one value; of several types, those that this rules out don't count. nil: nothing is said of it
--   description.child(within, name) -> what may be there with that name, or in a list, and what is said of it; nil if there is no such name. That type isn't plain yet
--   description.missing(within, has) -> the names of what has to be there and isn't. has(name): whether it is
--   description.fields(within) -> those that it knows. choices(type): the only ones there are, as people see them; nil: there's no such list
--   description.wrong(type, kind, said) -> what is wrong with this value by itself, or nil. kind: that of an Entry. said: as people see it
local json = require("web.json")
local types = require("net.service_types")

local M = {}

--: local Type = types.DataType
--: local Names = types.NamedTypes
-- names: what types of that name are. holds(names): what a program goes by if nothing is there, as people see it; nil: that isn't known. opens: what is open to begin with. has_all: what isn't in the file is always seen. note(names, said): what else a person should know of the value there, such as that this computer can't use it. unchecked: rules that nobody checks here, by their keyword.
--: Description = { data_type = Type, names = Names, find_default_text = Function({ List(String) }, { Optional(String) }), initially_expanded_paths = List(String), has_all = Boolean, unchecked = Optional(List(String)), find_value_note = Optional(Function({ List(String), String }, { Optional(String) })) }
--: is_data_type(Description)
--: Value = { kind = String, said = String }
--: Look = Function({ String }, { Optional(Value) })

-- That of a color which is only taken as #1d2127.
M.SIX_DIGITS = "^#[0-9a-fA-F]{6}$"
local COLOR = "^#%x%x%x%x%x%x$"
-- How deep types are followed that contain themselves at once, and how many come of joining several with several.
local DEEPEST, MOST_JOINED = 24, 64

local plain
-- What fits both, as far as it can be said.
local function join(a, b, names, depth)
	--: is(a, Type); is(b, Type); is(names, Names); is(depth, Number)
	--: returns(Type)
	if a.discriminator == "any" then return b elseif b.discriminator == "any" then return a end
	if a.discriminator == "any_of" or b.discriminator == "any_of" then
		local these, those = a.discriminator == "any_of" and a.member_types or { a }, b.discriminator == "any_of" and b.member_types or { b }
		if #these * #those > MOST_JOINED then return a.discriminator == "any_of" and b or a end
		local out = {} --: is(out, List(Type))
		for _, one in ipairs(these) do for _, other in ipairs(those) do
			-- What can't be both is none.
			local are_alike = one.discriminator == other.discriminator or one.discriminator == "any" or other.discriminator == "any"
			if are_alike then out[#out + 1] = join(one, other, names, depth) end
		end end
		return #out == 0 and a or #out == 1 and out[1] or { discriminator = "any_of", member_types = out }
	end
	if a.discriminator == "record" and b.discriminator == "record" then
		local fields, places = {}, {} --: is(fields, List(types.Field)); is(places, Map(String, Number))
		for i, one in ipairs(a.fields) do fields[i], places[one.name] = one, i end
		for _, one in ipairs(b.fields) do
			local at = places[one.name]
			local before = at and fields[at]
			if at and before then
				fields[at] = { name = one.name, data_type = { discriminator = "all_of", member_types = { before.data_type, one.data_type } }, is_required = before.is_required or one.is_required, description = before.description or one.description, default_value = before.default_value == nil and one.default_value or before.default_value }
			else fields[#fields + 1] = one end
		end
		-- A part that has no others often only means its own.
		local others = a.additional_fields_type and a.additional_fields_type.discriminator ~= "any" and a.additional_fields_type or b.additional_fields_type or a.additional_fields_type
		return { discriminator = "record", fields = fields, additional_fields_type = a.additional_fields_type and b.additional_fields_type and others or nil }
	end
	if a.discriminator == "list" and b.discriminator == "list" then return { discriminator = "list", element_type = { discriminator = "all_of", member_types = { a.element_type, b.element_type } }, min_items = a.min_items or b.min_items, max_items = a.max_items or b.max_items } end
	if a.discriminator == "text" and b.discriminator == "text" then
		local choices, only, mine = a.choices or b.choices, b.choices, a.choices
		if mine and only then
			local both, is_in = {}, {} --: is(both, List(String)); is(is_in, Set(String))
			for _, one in ipairs(only) do is_in[one] = true end
			for _, one in ipairs(mine) do if is_in[one] then both[#both + 1] = one end end
			if #both > 0 then choices = both end
		end
		return { discriminator = "text", format = a.format or b.format, pattern = a.pattern or b.pattern, choices = choices, min_length = a.min_length or b.min_length, max_length = a.max_length or b.max_length }
	end
	if a.discriminator == "number" and b.discriminator == "number" then return { discriminator = "number", is_integer = a.is_integer or b.is_integer, choices = a.choices or b.choices, min_value = a.min_value or b.min_value, max_value = a.max_value or b.max_value } end
	return a
end

function plain(type_, names, depth)
	--: is(type_, Type); is(names, Names); is(depth, Number)
	--: returns(Type)
	type_ = types.resolve_named_type(type_, names)
	if type_.discriminator ~= "all_of" and type_.discriminator ~= "any_of" then return type_ end
	if depth > DEEPEST then return types.create_any_type("a type that contains itself") end
	if type_.discriminator == "all_of" then
		local out = types.create_any_type("nothing is said") --: is(out, Type)
		for _, one in ipairs(type_.member_types) do out = join(out, plain(one, names, depth + 1), names, depth + 1) end
		return out
	end
	local out = {} --: is(out, List(Type))
	for _, one in ipairs(type_.member_types) do
		local own = plain(one, names, depth + 1)
		if own.discriminator == "any_of" then for _, each in ipairs(own.member_types) do out[#out + 1] = each end else out[#out + 1] = own end
	end
	return #out == 1 and out[1] or { discriminator = "any_of", member_types = out }
end

local known, is_plain = weak_map(), weak_map() --: is(known, Map(Type, Type)); is(is_plain, Map(Type, Boolean))
function M.plain(type_, names)
	--: is(type_, Type); is(names, Names)
	--: returns(Type)
	if is_plain[type_] then return type_ end
	local there = known[type_]
	if there then return there end
	local new = plain(type_, names, 0)
	is_plain[new] = true
	-- An entry whose value is its key would never be removed.
	if new ~= type_ then known[type_] = new end
	return new
end

local wrong
-- Whether nothing that is there says that it's another record: a field that has a few choices is often what tells them apart.
local function can_be(record, names, look)
	--: is(record, types.RecordDataType); is(names, Names); is(look, Look)
	--: returns(Boolean)
	for _, one in ipairs(record.fields) do
		local there = look(one.name)
		local own = there and M.plain(one.data_type, names)
		if own and there and M.choices(own) and wrong(own, there.kind, there.said) then return false end
	end
	return true
end

function M.find_container_type(type_, names, kind, look)
	--: is(type_, Optional(Type)); is(names, Names); is(kind, String); is(look, Look)
	--: returns(Optional(Type))
	if not type_ then return nil end
	local whole = M.plain(type_, names)
	if whole.discriminator == kind or whole.discriminator == "any" then return whole end
	if whole.discriminator ~= "any_of" then return nil end
	local all, is_open = {}, false --: is(all, List(Type))
	for _, one in ipairs(whole.member_types) do
		is_open = is_open or one.discriminator == "any"
		if one.discriminator == kind then all[#all + 1] = one end
	end
	if kind == "record" and #all > 1 then
		local left = {} --: is(left, List(Type))
		for _, one in ipairs(all) do if one.discriminator == "record" and not can_be(one, names, look) then continue else left[#left + 1] = one end end
		if #left > 0 then all = left end
	end
	local first = all[1]
	if not first then return is_open and types.create_any_type("one of what it can be is open") or nil end
	if #all == 1 and not is_open then return first end
	if kind == "list" then
		local each = {} --: is(each, List(Type))
		for _, one in ipairs(all) do if one.discriminator == "list" then each[#each + 1] = one.element_type else continue end end
		if is_open then each[#each + 1] = types.create_any_type("one of what it can be is open") end
		return { discriminator = "list", element_type = { discriminator = "any_of", member_types = each } }
	end
	-- Any of them, so what one has can be there, and only what all want has to be.
	local fields, places, counts, others = {}, {}, {}, {} --: is(fields, List(types.Field)); is(places, Map(String, Number)); is(counts, Map(String, Number)); is(others, List(Type))
	for _, one in ipairs(all) do
		if one.discriminator ~= "record" then continue end
		for _, field in ipairs(one.fields) do
			local at = places[field.name]
			local before = at and fields[at]
			if field.is_required then counts[field.name] = (counts[field.name] or 0) + 1 end
			if at and before then fields[at] = { name = field.name, data_type = before.data_type == field.data_type and field.data_type or { discriminator = "any_of", member_types = { before.data_type, field.data_type } }, is_required = false, description = before.description or field.description, default_value = before.default_value }
			else
				fields[#fields + 1] = { name = field.name, data_type = field.data_type, is_required = false, description = field.description, default_value = field.default_value }
				places[field.name] = #fields
			end
		end
		if one.additional_fields_type then others[#others + 1] = one.additional_fields_type end
	end
	for _, one in ipairs(fields) do one.is_required = not is_open and counts[one.name] == #all end
	if is_open then others[#others + 1] = types.create_any_type("one of what it can be is open") end
	return { discriminator = "record", fields = fields, additional_fields_type = #others > 1 and { discriminator = "any_of", member_types = others } or others[1] }
end

function M.child(within, name)
	--: is(within, Type); is(name, Optional(String))
	--: returns(Optional(Type), Optional(String))
	if within.discriminator == "list" then return within.element_type, nil end
	if within.discriminator ~= "record" then return within, nil end
	local field = types.find_field(within, name or "")
	if field then return field.data_type, field.description end
	return within.additional_fields_type, nil
end

function M.fields(within)
	--: is(within, Optional(Type))
	--: returns(List(types.Field))
	return within and within.discriminator == "record" and within.fields or {}
end

function M.missing(within, has)
	--: is(within, Type); is(has, Function({ String }, { Boolean }))
	--: returns(List(String))
	local out = {} --: is(out, List(String))
	for _, one in ipairs(M.fields(within)) do if one.is_required and not has(one.name) then out[#out + 1] = one.name end end
	return out
end

function M.choices(type_)
	--: is(type_, Optional(Type))
	--: returns(Optional(List(String)))
	if not type_ then return nil end
	if type_.discriminator == "boolean" then return { "true", "false" } end
	if type_.discriminator == "text" then return type_.choices end
	if type_.discriminator == "null" then return { "null" } end
	local out = {} --: is(out, List(String))
	if type_.discriminator == "number" then
		local all = type_.choices
		if not all then return nil end
		for i, one in ipairs(all) do out[i] = json.serialize_number(one) end
		return out
	end
	if type_.discriminator ~= "any_of" then return nil end
	local seen = {} --: is(seen, Set(String))
	for _, one in ipairs(type_.member_types) do
		local own = M.choices(one)
		if not own then return nil end
		for _, each in ipairs(own) do if not seen[each] then seen[each], out[#out + 1] = true, each end end
	end
	return out
end

-- Whether it can be something else than what others are in.
function M.takes_value(type_)
	--: is(type_, Optional(Type))
	--: returns(Boolean)
	return type_ ~= nil and type_.discriminator ~= "record" and type_.discriminator ~= "list"
end

-- As what a person types something there, for data.language's source_of.
function M.node_type_from_data_type(type_)
	--: is(type_, Type)
	--: returns(String)
	return type_.discriminator == "text" and "text" or type_.discriminator == "number" and "number" or ""
end

function M.is_color(type_)
	--: is(type_, Optional(Type))
	--: returns(Boolean)
	return type_ ~= nil and type_.discriminator == "text" and type_.format == "color"
end

-- The name of an installed font, or the path of a font's file. "code font": for code.
function M.is_font(type_)
	--: is(type_, Optional(Type))
	--: returns(Boolean)
	return type_ ~= nil and type_.discriminator == "text" and (type_.format == "font" or type_.format == "code font")
end

-- So many choices are said; there can be thousands.
local MOST_SAID = 12
local function one_of(choices)
	--: is(choices, List(String))
	--: returns(String)
	if #choices > MOST_SAID then return "Expected one of " .. table.concat(choices, ", ", 1, MOST_SAID) .. ", …" end
	return "Expected " .. table.concat(choices, ", ", 1, #choices - 1) .. (#choices > 1 and " or " or "") .. (choices[#choices] or "") .. "."
end

function wrong(type_, kind, said)
	--: is(type_, Type); is(kind, String); is(said, String)
	--: returns(Optional(String))
	if type_.discriminator == "any_of" then
		local first, same = nil, nil --: is(first, Optional(String)); is(same, Optional(String))
		for _, one in ipairs(type_.member_types) do
			local why = wrong(one, kind, said)
			if not why then return nil end
			first = first or why
			-- What it nearly is says most.
			if one.discriminator == kind then same = same or why end
		end
		local choices = M.choices(type_)
		return choices and one_of(choices) or same or first
	elseif type_.discriminator == "record" then return kind ~= "record" and "Expected an object." or nil
	elseif type_.discriminator == "list" then return kind ~= "list" and "Expected an array." or nil
	elseif type_.discriminator == "null" then return kind ~= "nothing" and "Expected null." or nil
	elseif type_.discriminator == "boolean" then return kind ~= "yes or no" and "Expected true or false." or nil
	elseif type_.discriminator == "number" then
		local number, least, most, choices = kind == "number" and tonumber((said:gsub("_", ""))), type_.min_value, type_.max_value, M.choices(type_)
		-- Such as 0o17 in YAML and TOML, which tonumber doesn't read.
		if kind == "number" and not number then return nil end
		if choices then
			for _, one in ipairs(choices) do if number and tonumber(one) == number then return nil end end
			return one_of(choices)
		end
		if number and type_.is_integer and number % 1 ~= 0 then return "Expected an integer." end
		if number and (not least or number >= least) and (not most or number <= most) then return nil end
		return least and most and ("Expected a number from %g to %g."):format(least, most) or least and "Expected a number of at least " .. least .. "." or most and "Expected a number of at most " .. most .. "." or "Expected a number."
	elseif type_.discriminator == "text" then
		local choices = type_.choices
		if choices then
			for _, one in ipairs(choices) do if kind == "text" and one == said then return nil end end
			return one_of(choices)
		end
		if type_.pattern == M.SIX_DIGITS and not (kind == "text" and said:find(COLOR)) then return "Expected a color such as #1d2127." end
		if kind == "number" or kind == "yes or no" or kind == "nothing" or kind == "record" or kind == "list" then return "Expected a string." end
		local length = type_.min_length or type_.max_length
		if not length or kind ~= "text" then return nil end
		local _, further = said:gsub("[\128-\191]", "")
		length = #said - further
		if type_.min_length and length < type_.min_length then return type_.min_length == 1 and "Can't be empty." or "Expected at least " .. type_.min_length .. " characters." end
		if type_.max_length and length > type_.max_length then return "Expected at most " .. type_.max_length .. " characters." end
		return nil
	else return nil end
end
M.wrong = wrong

return M
