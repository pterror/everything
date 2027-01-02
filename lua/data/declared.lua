-- Settings that are declared once, in functions that read them (pdog.settings_schema): the checker knows the type of each from there, and so does everything else that needs to know what there is.
--
--   A table of settings is a function read(at) -> a record with a Setting for each line, made with these:
--     setting(at, name, kind, usual, about, more) -> Setting. optional(at, name, kind, about, more) -> the same, whose value is nil if it isn't set
--     entries(at, name, kind, known, about, more) -> Entries: a table whose names aren't settings. known: the names that people are offered
--     section(at, name, about) -> the `at` for a table inside: colors = Colors.read(section(at, "colors", "Colors."))
--     cascade(...): as section, for one whose lines are all of one kind. A line that isn't there is as the line `default` of the same table, if that is there
--     named(at, name, read, known, about) -> Named: a table with any number of tables, by the names that people give them
--     has_mistake(at, so) -> whether the table isn't one or has names that aren't declared; for a declaration that has to be careful then, after its last line. so: what follows from that, for the person
--   Setting: own: what is set; nil: nothing is. value: that, or what is usual. to(value) -> a Change that sets it; nil: it isn't set any more
--   Entries: value: what is set, by name. to(name, value) -> a Change
--   Named: names: those there are. at(name) -> the record, also if it isn't there. add(name), drop(name) -> a Change
--   more: follows: other lines of the same table that a line is taken from if it isn't there, the first one that is; they come before `default`. adjusted(value, name): what it is when it comes from that line
--     gone_with: a line of the same table; one that is set in a higher layer hides this line of the lower ones. unset: what people are told that counts if it isn't set
--   Kinds of values: SWITCH, TEXT, COLOR (0xaarrggbb), number(least, most), whole(least, most), choice(choices), text(type, fits, must), list(kind, least, most), without the parts that aren't valid
--
--   declared.read(read, layers, names, wrong, said, value_origins) -> the record. layers: tables of the file; what is in a later one counts more. names: where they are in the file
--     wrong(why): told of what isn't valid, which doesn't count, and of names that aren't known; or nil. said: gets each value as people see it, by declared.path(names); or nil
--     value_origins: gets where each value that is set comes from, by declared.path(names); or nil
--   declared.type(read, known) -> the net.service_types Type with what can be there. known: lists of names that a declaration takes from at.known
--   declared.rules(read), declared.over(under, over, rules) -> one table that reads like both as layers
--   declared.applied(fields, changes) -> new fields. declared.at(fields, names) -> what is there, or nil. declared.fields_at(fields, names) -> the same for a table; {} if there is none
--   declared.differences(before, after) -> the Changes from one to the other, each for one line
local json = require("web.json")
local looks = require("ui.style_sheets")
local types = require("net.service_types")

local M = {}

--: local Json = json.Json
--: Fields = Map(String, Json)
--: Change = { names = List(String), value = Optional(Json) }
--: NameSuggestion = { name = String, description = Optional(String) }
-- is_one: it doesn't mix with the same table of a lower layer. gone_with: by line, the lines that hide it if a higher layer has them
--: Rule = { is_one = Boolean, gone_with = Map(String, List(String)) }
--: Rules = Map(String, Rule)
-- is_wrong: it should be a table in some layer, and isn't. inner: the sections in it. layer_indexes: of each of `layers`, which one it is in the list that was read
--: TableContext = { names = List(String), layers = List(Fields), is_wrong = Boolean, falls_back = Boolean, name_suggestions_by_list_name = Map(String, List(NameSuggestion)), declared = Set(String), inner = List(TableContext), fields = Optional(List(types.Field)), wrong = Optional(Function({ String }, {})), said = Optional(Map(String, String)), rules = Optional(Rules), layer_indexes = List(Number), value_origins = Optional(Map(String, ValueOrigin)) }
-- layer_index: in the list of layers that was read. line_names: the line of that layer that has the value, which can be another than that of the setting, such as `default`.
--: ValueOrigin = { layer_index = Number, line_names = List(String) }
--: function Setting(T) return { explicit_value = Optional(T), value = T, create_change = Function({ Optional(T) }, { Change }) } end
--: function Entries(T) return { value = Map(String, T), create_change = Function({ String, Optional(T) }, { Change }) } end
--: function NamedTables(T) return { names = List(String), get_table = Function({ String }, { T }), create_add_change = Function({ String }, { Change }), create_remove_change = Function({ String }, { Change }) } end
-- read: nil if it isn't valid; the function is told why.
--: function ValueType(T) return { data_type = types.DataType, read = Function({ Json, Function({ String }, {}) }, { Optional(T) }), write = Function({ T }, { Json }) } end
--: function More(T) return { fallback_names = Optional(List(String)), adjusted = Optional(Function({ T, String }, { T })), hidden_by_name = Optional(String), unset = Optional(String) } end

local DEFAULT = "default"
local function quiet(_)
	--: is(_, String)
	--: returns()
end

function M.path(names)
	--: is(names, List(String))
	--: returns(String)
	return table.concat(names, "\0")
end

local function shown(names)
	--: is(names, List(String))
	--: returns(String)
	local out = {} --: is(out, List(String))
	for i, one in ipairs(names) do out[i] = one:find("^[%w_-]+$") and one or "\"" .. one .. "\"" end
	return table.concat(out, ".")
end

local function inner_names(at, name)
	--: is(at, TableContext); is(name, String)
	--: returns(List(String))
	local out = {} --: is(out, List(String))
	for i, one in ipairs(at.names) do out[i] = one end
	out[#out + 1] = name
	return out
end

local function object(fields)
	--: is(fields, Fields)
	--: returns(Json)
	return { discriminator = "object", fields = fields }
end

local function fields_of(value)
	--: is(value, Optional(Json))
	--: returns(Optional(Fields))
	if type(value) == "table" and value.discriminator == "object" then return value.fields end
	return nil
end

-- Kinds of values ------------------------------------------------------------------------------------------------

local function switch_of(value, wrong)
	--: is(value, Json); is(wrong, Function({ String }, {}))
	--: returns(Optional(Boolean))
	if type(value) == "boolean" then return value end
	wrong("must be true or false")
	return nil
end
local function same_switch(value)
	--: is(value, Boolean)
	--: returns(Json)
	return value
end
M.SWITCH = { data_type = { discriminator = "boolean" }, read = switch_of, write = same_switch } --: is(M.SWITCH, ValueType(Boolean))

function M.text(type_, fits, must)
	--: is(type_, types.DataType); is(fits, Function({ String }, { Boolean })); is(must, String)
	--: returns(ValueType(String))
	return { data_type = type_, read = function(value, wrong)
		if type(value) == "string" and fits(value) then return value end
		wrong("must be " .. must)
		return nil
	end, write = function(value) return value end }
end
local function any_text(_)
	--: is(_, String)
	--: returns(Boolean)
	return true
end
M.TEXT = M.text({ discriminator = "text" }, any_text, "a string")

function M.choice(choices)
	--: is(choices, List(String))
	--: returns(ValueType(String))
	return M.text({ discriminator = "text", choices = choices }, function(value)
		for _, one in ipairs(choices) do if one == value then return true end end
		return false
	end, "one of: " .. table.concat(choices, ", "))
end

local function amount(least, most, is_whole)
	--: is(least, Number); is(most, Number); is(is_whole, Boolean)
	--: returns(ValueType(Number))
	return { data_type = { discriminator = "number", is_integer = is_whole, min_value = least, max_value = most }, read = function(value, wrong)
		if type(value) == "number" and value >= least and value <= most and (not is_whole or value % 1 == 0) then return value end
		wrong(("must be %s from %s to %s"):format(is_whole and "an integer" or "a number", least, most))
		return nil
	end, write = function(value) return value end }
end
function M.number(least, most)
	--: is(least, Number); is(most, Number)
	--: returns(ValueType(Number))
	return amount(least, most, false)
end
function M.integer(least, most)
	--: is(least, Number); is(most, Number)
	--: returns(ValueType(Number))
	return amount(least, most, true)
end

local function color_of(value, wrong)
	--: is(value, Json); is(wrong, Function({ String }, {}))
	--: returns(Optional(Number))
	local digits = type(value) == "string" and value:match("^#(%x%x%x%x%x%x)$")
	if digits then return looks.parse_hex_digits(digits) end
	wrong("must be a color such as #1d2127")
	return nil
end
local function color_text(value)
	--: is(value, Number)
	--: returns(Json)
	return looks.format_hex_color(value % 2 ^ 24 + 0xff000000)
end
-- The pattern is data.description's SIX_DIGITS.
M.COLOR = { data_type = { discriminator = "text", format = "color", pattern = "^#[0-9a-fA-F]{6}$" }, read = color_of, write = color_text } --: is(M.COLOR, ValueType(Number))

function M.list(kind, least, most)
	--: is(kind, ValueType(T)); is(least, Optional(Number)); is(most, Optional(Number))
	--: returns(ValueType(List(T)))
	return { data_type = { discriminator = "list", element_type = kind.data_type, min_items = least, max_items = most }, read = function(value, wrong)
		if type(value) ~= "table" or value.discriminator ~= "list" then
			wrong("must be an array")
			return nil
		end
		local out = {} --: is(out, List(T))
		for i, one in ipairs(value.items) do
			local own = kind.read(one, function(why) wrong(("item %d %s"):format(i, why)) end)
			if own ~= nil then out[#out + 1] = own end
		end
		if least and #out < least or most and #out > most then
			wrong(least and ("must have length %d"):format(least) or most == 1 and "must have at most 1 item" or ("must have at most %d items"):format(most or 0))
			return nil
		end
		return out
	end, write = function(all)
		local items = {} --: is(items, List(Json))
		for i, one in ipairs(all) do items[i] = kind.write(one) end
		return { discriminator = "list", items = items }
	end }
end

-- Lines ----------------------------------------------------------------------------------------------------------

local function described(at, name, type_, about)
	--: is(at, TableContext); is(name, String); is(type_, types.DataType); is(about, String)
	--: returns()
	at.declared[name] = true
	local fields = at.fields
	if fields then fields[#fields + 1] = { name = name, data_type = type_, is_required = false, description = about ~= "" and about or nil } end
end

local function line(layer, name, kind)
	--: is(layer, Fields); is(name, String); is(kind, ValueType(T))
	--: returns(Optional(T))
	local value = layer[name]
	if value == nil then return nil end
	return kind.read(value, quiet)
end

local function text_of(value)
	--: is(value, Json)
	--: returns(String)
	if type(value) == "string" then return value elseif type(value) == "number" then return "" .. value end
	return json.serialize(value)
end

-- layer_position: in at.layers.
local function note_value_origin(at, name, layer_position, line_name)
	--: is(at, TableContext); is(name, String); is(layer_position, Number); is(line_name, String)
	--: returns()
	local value_origins, layer_index = at.value_origins, at.layer_indexes[layer_position]
	if value_origins and layer_index then value_origins[M.path(inner_names(at, name))] = { layer_index = layer_index, line_names = inner_names(at, line_name) } end
end

-- The value that is set, from the highest layer that has one.
local function found(at, name, kind, more)
	--: is(at, TableContext); is(name, String); is(kind, ValueType(T)); is(more, Optional(More(T)))
	--: returns(Optional(T))
	local follows = {} --: is(follows, List(String))
	for i, one in ipairs(more and more.fallback_names or {}) do follows[i] = one end
	if at.falls_back and name ~= DEFAULT then follows[#follows + 1] = DEFAULT end
	local adjusted, gone_with = more and more.adjusted, more and more.hidden_by_name
	local wrong, rules = at.wrong, at.rules
	if wrong then for _, layer in ipairs(at.layers) do
		local value = layer[name]
		if value ~= nil then kind.read(value, function(why) wrong(shown(inner_names(at, name)) .. " " .. why) end) end
	end end
	local rule = rules and rules[M.path(at.names)]
	if rule then rule.gone_with[name] = gone_with and { gone_with } or follows end
	for i = #at.layers, 1, -1 do
		local layer = at.layers[i]
		if not layer then break end
		local own = line(layer, name, kind)
		if own ~= nil then
			note_value_origin(at, name, i, name)
			return own
		end
		for _, other in ipairs(follows) do
			local value = line(layer, other, kind)
			if value ~= nil then
				note_value_origin(at, name, i, other)
				if adjusted then return adjusted(value, other) end
				return value
			end
		end
		if gone_with and layer[gone_with] ~= nil then break end
	end
	return nil
end

local function say(at, name, value, unset)
	--: is(at, TableContext); is(name, String); is(value, Optional(Json)); is(unset, Optional(String))
	--: returns()
	local said = at.said
	if not said then return end
	local text = unset
	if value ~= nil then text = text_of(value) end
	if text then said[M.path(inner_names(at, name))] = text end
end

function M.setting(at, name, kind, usual, about, more)
	--: is(at, TableContext); is(name, String); is(kind, ValueType(T)); is(usual, T); is(about, String); is(more, Optional(More(T)))
	--: returns(Setting(T))
	described(at, name, kind.data_type, about)
	local own, value = found(at, name, kind, more), usual --: is(value, T)
	if own ~= nil then value = own end
	if at.said then say(at, name, kind.write(value), nil) end
	return { explicit_value = own, value = value, create_change = function(new)
		if new == nil then return { names = inner_names(at, name), value = nil } end
		return { names = inner_names(at, name), value = kind.write(new) }
	end }
end

function M.optional(at, name, kind, about, more)
	--: is(at, TableContext); is(name, String); is(kind, ValueType(T)); is(about, String); is(more, Optional(More(T)))
	--: returns(Setting(Optional(T)))
	described(at, name, kind.data_type, about)
	local own = found(at, name, kind, more)
	if at.said then
		local value = nil --: is(value, Optional(Json))
		if own ~= nil then value = kind.write(own) end
		say(at, name, value, more and more.unset)
	end
	return { explicit_value = own, value = own, create_change = function(new)
		if new == nil then return { names = inner_names(at, name), value = nil } end
		return { names = inner_names(at, name), value = kind.write(new) }
	end }
end

-- Tables ---------------------------------------------------------------------------------------------------------

local function inside(at, name, is_one, falls_back)
	--: is(at, TableContext); is(name, String); is(is_one, Boolean); is(falls_back, Boolean)
	--: returns(TableContext)
	local names, layers, layer_indexes, wrong, rules = inner_names(at, name), {}, {}, at.wrong, at.rules --: is(layers, List(Fields)); is(layer_indexes, List(Number))
	local is_wrong = false
	for i, layer in ipairs(at.layers) do
		local value = layer[name]
		local fields = fields_of(value)
		if fields then
			if is_one then layers, layer_indexes = {}, {} end
			layers[#layers + 1] = fields
			layer_indexes[#layer_indexes + 1] = at.layer_indexes[i]
		elseif value ~= nil then
			is_wrong = true
			if wrong then wrong(shown(names) .. " must be a table") end
		end
	end
	if rules then rules[M.path(names)] = { is_one = is_one, gone_with = {} } end
	return { names = names, layers = layers, is_wrong = is_wrong, falls_back = falls_back, name_suggestions_by_list_name = at.name_suggestions_by_list_name, declared = {}, inner = {}, fields = at.fields and {} or nil, wrong = wrong, said = at.said, rules = rules, layer_indexes = layer_indexes, value_origins = at.value_origins }
end

local function tell_unknown(at)
	--: is(at, TableContext)
	--: returns()
	local wrong = at.wrong
	if not wrong then return end
	for _, layer in ipairs(at.layers) do for name in pairs(layer) do if not at.declared[name] then wrong(shown(inner_names(at, name)) .. " is unknown") end end end
	for _, one in ipairs(at.inner) do tell_unknown(one) end
end

function M.has_mistake(at, so)
	--: is(at, TableContext); is(so, String)
	--: returns(Boolean)
	local is_one = at.is_wrong
	for _, layer in ipairs(at.layers) do for name in pairs(layer) do is_one = is_one or not at.declared[name] end end
	local wrong = at.wrong
	if is_one and wrong then wrong(shown(at.names) .. ": " .. so) end
	return is_one
end

-- These give the `at` and not what is read from it, as only that lets the compiler for pages prove what each field of a declaration is.
local function within(at, name, about, is_one, falls_back)
	--: is(at, TableContext); is(name, String); is(about, String); is(is_one, Boolean); is(falls_back, Boolean)
	--: returns(TableContext)
	local inner = inside(at, name, is_one, falls_back)
	at.inner[#at.inner + 1] = inner
	described(at, name, { discriminator = "record", fields = inner.fields or {} }, about)
	return inner
end
function M.section(at, name, about)
	--: is(at, TableContext); is(name, String); is(about, String)
	--: returns(TableContext)
	return within(at, name, about, false, false)
end
function M.cascade(at, name, about)
	--: is(at, TableContext); is(name, String); is(about, String)
	--: returns(TableContext)
	return within(at, name, about, false, true)
end

function M.entries(at, name, kind, known, about, more)
	--: is(at, TableContext); is(name, String); is(kind, ValueType(T)); is(known, List(NameSuggestion)); is(about, String); is(more, Optional(More(T)))
	--: returns(Entries(T))
	local inner = inside(at, name, false, false)
	local value, wrong, gone_with, rules = {}, at.wrong, more and more.hidden_by_name, at.rules --: is(value, Map(String, T))
	local rule = rules and rules[M.path(at.names)]
	if rule and gone_with then rule.gone_with[name] = { gone_with } end
	for i, layer in ipairs(at.layers) do
		if gone_with and layer[gone_with] ~= nil then value = {} end
		for key, one in pairs(fields_of(layer[name]) or {}) do
			local own = kind.read(one, function(why) if wrong then wrong(shown(inner_names(inner, key)) .. " " .. why) end end)
			if own ~= nil then
				value[key] = own
				local value_origins, layer_index = at.value_origins, at.layer_indexes[i]
				if value_origins and layer_index then value_origins[M.path(inner_names(inner, key))] = { layer_index = layer_index, line_names = inner_names(inner, key) } end
			end
		end
	end
	if at.said then for key, one in pairs(value) do say(inner, key, kind.write(one), nil) end end
	local fields = {} --: is(fields, List(types.Field))
	for i, one in ipairs(known) do fields[i] = { name = one.name, data_type = kind.data_type, is_required = false, description = one.description } end
	described(at, name, { discriminator = "record", fields = fields, additional_fields_type = kind.data_type }, about)
	return { value = value, create_change = function(key, new)
		if new == nil then return { names = inner_names(inner, key), value = nil } end
		return { names = inner_names(inner, key), value = kind.write(new) }
	end }
end

function M.named(at, name, read, known, about)
	--: is(at, TableContext); is(name, String); is(read, Function({ TableContext }, { T })); is(known, List(NameSuggestion)); is(about, String)
	--: returns(NamedTables(T))
	local inner = inside(at, name, false, false)
	local names, is_in = {}, {} --: is(names, List(String)); is(is_in, Set(String))
	for _, layer in ipairs(inner.layers) do for key in pairs(layer) do
		if not is_in[key] then names[#names + 1] = key end
		is_in[key] = true
	end end
	table.sort(names)
	local function of(key)
		--: is(key, String)
		--: returns(T)
		local one = inside(inner, key, false, false)
		local out = read(one)
		tell_unknown(one)
		return out
	end
	if at.wrong or at.said then for _, key in ipairs(names) do of(key) end end
	if at.fields then
		local one, fields = inside(inner, "", false, false), {} --: is(fields, List(types.Field))
		read(one)
		local type_ = { discriminator = "record", fields = one.fields or {} } --: is(type_, types.DataType)
		for i, each in ipairs(known) do fields[i] = { name = each.name, data_type = type_, is_required = false, description = each.description } end
		described(at, name, { discriminator = "record", fields = fields, additional_fields_type = type_ }, about)
	else at.declared[name] = true end
	return { names = names, get_table = of, create_add_change = function(key) return { names = inner_names(inner, key), value = object({}) } end, create_remove_change = function(key) return { names = inner_names(inner, key), value = nil } end }
end

-- Whole declarations ---------------------------------------------------------------------------------------------

function M.read(read, layers, names, wrong, said, value_origins)
	--: is(read, Function({ TableContext }, { T })); is(layers, List(Fields)); is(names, List(String)); is(wrong, Optional(Function({ String }, {}))); is(said, Optional(Map(String, String))); is(value_origins, Optional(Map(String, ValueOrigin)))
	--: returns(T)
	local layer_indexes = {} --: is(layer_indexes, List(Number))
	for i in ipairs(layers) do layer_indexes[i] = i end
	local at = { names = names, layers = layers, is_wrong = false, falls_back = false, name_suggestions_by_list_name = {}, declared = {}, inner = {}, fields = nil, wrong = wrong, said = said, rules = nil, layer_indexes = layer_indexes, value_origins = value_origins } --: is(at, TableContext)
	local out = read(at)
	tell_unknown(at)
	return out
end

function M.data_type_from_declaration(read, known)
	--: is(read, Function({ TableContext }, { T })); is(known, Map(String, List(NameSuggestion)))
	--: returns(types.DataType)
	local fields = {} --: is(fields, List(types.Field))
	read({ names = {}, layers = {}, is_wrong = false, falls_back = false, name_suggestions_by_list_name = known, declared = {}, inner = {}, fields = fields, wrong = nil, said = nil, rules = nil, layer_indexes = {}, value_origins = nil })
	return { discriminator = "record", fields = fields }
end

function M.rules(read)
	--: is(read, Function({ TableContext }, { T }))
	--: returns(Rules)
	local rules = { [""] = { is_one = false, gone_with = {} } } --: is(rules, Rules)
	read({ names = {}, layers = {}, is_wrong = false, falls_back = false, name_suggestions_by_list_name = {}, declared = {}, inner = {}, fields = nil, wrong = nil, said = nil, rules = rules, layer_indexes = {}, value_origins = nil })
	return rules
end

local function over_in(under, over, rules, names)
	--: is(under, Fields); is(over, Fields); is(rules, Rules); is(names, List(String))
	--: returns(Fields)
	local out, rule = {}, rules[M.path(names)] --: is(out, Fields)
	for name, value in pairs(under) do
		local is_hidden = false
		for _, other in ipairs(rule and over[name] == nil and rule.gone_with[name] or {}) do is_hidden = is_hidden or over[other] ~= nil end
		if not is_hidden then out[name] = value end
	end
	for name, value in pairs(over) do
		local own = { unpack(names) } --: is(own, List(String))
		own[#own + 1] = name
		local inner, below, above = rules[M.path(own)], fields_of(out[name]), fields_of(value)
		local line_rule = rule and rule.gone_with[name]
		local is_other = false
		for _, other in ipairs(line_rule or {}) do is_other = is_other or over[other] ~= nil end
		if below and above and inner and not inner.is_one and not is_other then out[name] = object(over_in(below, above, rules, own)) else out[name] = value end
	end
	return out
end
function M.merge_layers(under, over, rules)
	--: is(under, Fields); is(over, Fields); is(rules, Rules)
	--: returns(Fields)
	return over_in(under, over, rules, {})
end

function M.find_value(fields, names)
	--: is(fields, Fields); is(names, List(String))
	--: returns(Optional(Json))
	local value = object(fields) --: is(value, Optional(Json))
	for _, name in ipairs(names) do
		local inner = fields_of(value)
		value = inner and inner[name]
	end
	return value
end
function M.fields_at(fields, names)
	--: is(fields, Fields); is(names, List(String))
	--: returns(Fields)
	return fields_of(M.find_value(fields, names)) or {}
end

local function between(before, after, names, out)
	--: is(before, Fields); is(after, Fields); is(names, List(String)); is(out, List(Change))
	--: returns()
	local all = {} --: is(all, List(String))
	for name in pairs(before) do all[#all + 1] = name end
	for name in pairs(after) do if before[name] == nil then all[#all + 1] = name end end
	table.sort(all)
	for _, name in ipairs(all) do
		local own, one, other = { unpack(names) }, before[name], after[name] --: is(own, List(String))
		own[#own + 1] = name
		local from, to = fields_of(one), fields_of(other)
		if from and to and next(from) ~= nil and next(to) ~= nil then between(from, to, own, out)
		elseif one ~= other and (one == nil or other == nil or json.serialize_surrogateescape(one) ~= json.serialize_surrogateescape(other)) then out[#out + 1] = { names = own, value = other } end
	end
end
function M.differences(before, after)
	--: is(before, Fields); is(after, Fields)
	--: returns(List(Change))
	local out = {} --: is(out, List(Change))
	between(before, after, {}, out)
	return out
end

function M.apply_changes(fields, changes)
	--: is(fields, Fields); is(changes, List(Change))
	--: returns(Fields)
	local function with(from, names, i, value)
		--: is(from, Fields); is(names, List(String)); is(i, Number); is(value, Optional(Json))
		--: returns(Fields)
		local out, name = {}, names[i] or "" --: is(out, Fields)
		for key, one in pairs(from) do out[key] = one end
		if i >= #names then out[name] = value
		elseif value ~= nil or fields_of(from[name]) then out[name] = object(with(fields_of(from[name]) or {}, names, i + 1, value)) end
		return out
	end
	for _, one in ipairs(changes) do fields = with(fields, one.names, 1, one.value) end
	return fields
end

return M
