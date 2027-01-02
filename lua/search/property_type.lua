-- The types that users can declare for the names of properties (search.editable_properties), and conversion between property values and
-- text. A name without a declared type has texts.
local days = require("times.days")
local search_folding = require("unicode.search_folding")
local property = require("search.property")

local M = {}

-- choices: The allowed texts if the type is "one of", otherwise empty.
--: PropertyType = {
--:   discriminator = OneOf("text", "number", "yes or no", "date", "one of", "thing"),
--:   choices = List(String),
--:   is_list = Boolean,
--: }
--: local Property = property.Property
-- The limits of a comparison, each nil if there is none.
--: ComparisonBounds = {
--:   inclusive_min = Optional(Number),
--:   inclusive_max = Optional(Number),
--:   exclusive_min = Optional(Number),
--:   exclusive_max = Optional(Number),
--: }

local SECONDS_PER_DAY = 86400
local DISCRIMINATORS_BY_TYPE_NAME = { String = "text", Number = "number", Boolean = "yes or no", ["times.days.Day"] = "date", ["pdog.resource.Thing"] = "thing" } --: is(DISCRIMINATORS_BY_TYPE_NAME, Map(String, String))
local TRUE_WORDS = { yes = true, y = true, ["true"] = true, on = true } --: is(TRUE_WORDS, Set(String))
local FALSE_WORDS = { no = true, n = true, ["false"] = true, off = true } --: is(FALSE_WORDS, Set(String))

local function trim(text)
	--: is(text, String)
	--: returns(String)
	return text:match("^%s*(.-)%s*$") or ""
end

local function create_property_type(discriminator, choices, is_list)
	--: is(discriminator, String); is(choices, List(String)); is(is_list, Boolean)
	--: returns(Optional(PropertyType))
	local property_type = nil --: is(property_type, Optional(PropertyType))
	if discriminator == "text" then property_type = { discriminator = "text", choices = choices, is_list = is_list }
	elseif discriminator == "number" then property_type = { discriminator = "number", choices = choices, is_list = is_list }
	elseif discriminator == "yes or no" then property_type = { discriminator = "yes or no", choices = choices, is_list = is_list }
	elseif discriminator == "date" then property_type = { discriminator = "date", choices = choices, is_list = is_list }
	elseif discriminator == "one of" then property_type = { discriminator = "one of", choices = choices, is_list = is_list }
	elseif discriminator == "thing" then property_type = { discriminator = "thing", choices = choices, is_list = is_list } end
	return property_type
end

-- Parses the arguments of OneOf("a", "b"): Lua string literals in double quotes, with \\ and \" as the only escapes.
local function parse_string_literals(text)
	--: is(text, String)
	--: returns(Optional(List(String)))
	local string_literals, position = {}, 1 --: is(string_literals, List(String))
	while true do
		local quote_position = text:find("%S", position)
		if not quote_position or text:sub(quote_position, quote_position) ~= '"' then return nil end
		local parts, character_position = {}, quote_position + 1 --: is(parts, List(String))
		while true do
			local character = text:sub(character_position, character_position)
			if character == "" then return nil end
			if character == '"' then break end
			if character == "\\" then
				character_position = character_position + 1
				character = text:sub(character_position, character_position)
				if character ~= "\\" and character ~= '"' then return nil end
			end
			parts[#parts + 1], character_position = character, character_position + 1
		end
		string_literals[#string_literals + 1] = table.concat(parts)
		local next_position = text:find("%S", character_position + 1)
		if not next_position then return string_literals end
		if text:sub(next_position, next_position) ~= "," then return nil end
		position = next_position + 1
	end
end

local function parse_type(text, may_be_list)
	--: is(text, String); is(may_be_list, Boolean)
	--: returns(Optional(PropertyType), Optional(String))
	text = trim(text)
	local element_type_text = text:match("^List%s*%((.*)%)$")
	if element_type_text then
		if not may_be_list then return nil, "a list of lists can't be typed as a value" end
		local element_type, error_message = parse_type(element_type_text, false)
		if not element_type then return nil, error_message end
		return create_property_type(element_type.discriminator, element_type.choices, true), nil
	end
	local choices_text = text:match("^OneOf%s*%((.*)%)$")
	if choices_text then
		local choices = parse_string_literals(choices_text)
		if not choices or #choices == 0 then return nil, "OneOf takes texts in double quotes with commas between them" end
		return create_property_type("one of", choices, false), nil
	end
	local discriminator = DISCRIMINATORS_BY_TYPE_NAME[text]
	if not discriminator then return nil, "“" .. text .. "” is none of String, Number, Boolean, times.days.Day, pdog.resource.Thing, OneOf(…) and List(…)" end
	return create_property_type(discriminator, {}, false), nil
end

-- Parses a type in the syntax of `--:` annotations (docs/types.md). Returns nil and an error message if it isn't one of these:
--   String, Number, Boolean
--   times.days.Day          a date
--   OneOf("low", "high")    one of these texts
--   pdog.resource.Thing     another item, by its address or path
--   List(…)                 several values of one of the types above
function M.parse(text)
	--: is(text, String)
	--: returns(Optional(PropertyType), Optional(String))
	return parse_type(text, true)
end

-- Returns the type as text that parse accepts.
function M.serialize(property_type)
	--: is(property_type, PropertyType)
	--: returns(String)
	local type_text = "String"
	for name, discriminator in pairs(DISCRIMINATORS_BY_TYPE_NAME) do if discriminator == property_type.discriminator then type_text = name end end
	if property_type.discriminator == "one of" then
		local quoted = {} --: is(quoted, List(String))
		for i, choice in ipairs(property_type.choices) do quoted[i] = '"' .. choice:gsub('[\\"]', "\\%0") .. '"' end
		type_text = "OneOf(" .. table.concat(quoted, ", ") .. ")"
	end
	return property_type.is_list and "List(" .. type_text .. ")" or type_text
end

local LABELS = { text = "Text", number = "Number", ["yes or no"] = "Yes or no", date = "Date", thing = "Item" } --: is(LABELS, Map(String, String))
local PLURAL_LABELS = { text = "texts", number = "numbers", ["yes or no"] = "yes or no", date = "dates", thing = "items" } --: is(PLURAL_LABELS, Map(String, String))
-- Returns a label for the user interface, such as "Number", "One of: low, high" or "List of dates".
function M.get_label(property_type)
	--: is(property_type, PropertyType)
	--: returns(String)
	if property_type.discriminator == "one of" then return (property_type.is_list and "Several of: " or "One of: ") .. table.concat(property_type.choices, ", ") end
	return property_type.is_list and "List of " .. (PLURAL_LABELS[property_type.discriminator] or "") or LABELS[property_type.discriminator] or ""
end

-- Returns the start of the day in UTC, so that a date is the same day everywhere.
local function unix_seconds_from_date(text)
	--: is(text, String)
	--: returns(Optional(Number))
	local year, month, day_text = text:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)$")
	local parsed_day = { year = tonumber(year or "") or 0, month = tonumber(month or "") or 0, day = tonumber(day_text or "") or 0 } --: is(parsed_day, days.Day)
	if not year or not days.is_valid_day(parsed_day) then return nil end
	return days.day_number_from_day(parsed_day) * SECONDS_PER_DAY
end

local function text_from_number(number)
	--: is(number, Number)
	--: returns(String)
	return ("%.14g"):format(number)
end

local function text_from_time(unix_seconds)
	--: is(unix_seconds, Number)
	--: returns(String)
	local day = days.day_from_day_number(math.floor(unix_seconds / SECONDS_PER_DAY))
	local date_text = days.format_day_as_iso_8601_date(day)
	local remaining_seconds = unix_seconds % SECONDS_PER_DAY
	if remaining_seconds == 0 then return date_text end
	return date_text .. (" %02d:%02d"):format(math.floor(remaining_seconds / 3600), math.floor(remaining_seconds / 60) % 60)
end

local function parse_value(property_type, name, input)
	--: is(property_type, PropertyType); is(name, String); is(input, String)
	--: returns(Optional(Property), Optional(String))
	local parsed_property = nil --: is(parsed_property, Optional(Property))
	if input == "" then return nil, "it has no value" end
	if property_type.discriminator == "number" then
		local number = tonumber(input)
		if not number or number ~= number then return nil, "“" .. input .. "” isn't a number" end
		parsed_property = { discriminator = "number", name = name, number = number }
	elseif property_type.discriminator == "yes or no" then
		local folded_input = search_folding.fold_for_search(input)
		if not TRUE_WORDS[folded_input] and not FALSE_WORDS[folded_input] then return nil, "“" .. input .. "” is neither yes nor no" end
		parsed_property = { discriminator = "yes or no", name = name, is_true = TRUE_WORDS[folded_input] == true }
	elseif property_type.discriminator == "date" then
		local unix_seconds = unix_seconds_from_date(input)
		if not unix_seconds then return nil, "“" .. input .. "” isn't a date such as 2026-12-27" end
		parsed_property = { discriminator = "time", name = name, unix_seconds = unix_seconds }
	elseif property_type.discriminator == "one of" then
		for _, choice in ipairs(property_type.choices) do if search_folding.fold_for_search(choice) == search_folding.fold_for_search(input) then parsed_property = { discriminator = "text", name = name, text = choice } end end
		if not parsed_property then return nil, "“" .. input .. "” is none of " .. table.concat(property_type.choices, ", ") end
	else parsed_property = { discriminator = "text", name = name, text = input } end
	return parsed_property, nil
end

-- properties_from_input(property_type, name, input): Parses what the user typed as the value of a property. Returns one property, or
--   several without duplicates if the type is a list, whose values are separated by commas. Returns nil and an error message if the
--   input doesn't have this type.
function M.properties_from_input(property_type, name, input)
	--: is(property_type, PropertyType); is(name, String); is(input, String)
	--: returns(Optional(List(Property)), Optional(String))
	local properties = {} --: is(properties, List(Property))
	if not property_type.is_list then
		local parsed_property, error_message = parse_value(property_type, name, trim(input))
		if not parsed_property then return nil, error_message end
		return { parsed_property }, nil
	end
	for part in input:gmatch("[^,]+") do
		local text = trim(part)
		if text == "" then continue end
		local parsed_property, error_message = parse_value(property_type, name, text)
		if not parsed_property then return nil, error_message end
		local is_present = false
		for _, present_property in ipairs(properties) do is_present = is_present or M.stored_text_from_property(present_property) == M.stored_text_from_property(parsed_property) end
		if not is_present then properties[#properties + 1] = parsed_property end
	end
	if #properties == 0 then return nil, "it has no value" end
	return properties, nil
end

-- Returns the value as text for storage that only holds text, such as "4.5", "2026-12-27" or "yes".
function M.stored_text_from_property(this_property)
	--: is(this_property, Property)
	--: returns(String)
	if this_property.discriminator == "text" then return this_property.text
	elseif this_property.discriminator == "number" then return text_from_number(this_property.number)
	elseif this_property.discriminator == "time" then return text_from_time(this_property.unix_seconds)
	else return this_property.is_true and "yes" or "no" end
end

-- Returns the value as text for the user interface.
function M.display_text_from_property(this_property)
	--: is(this_property, Property)
	--: returns(String)
	if this_property.discriminator == "yes or no" then return this_property.is_true and "Yes" or "No" end
	return M.stored_text_from_property(this_property)
end

-- Parses a text written by stored_text_from_property. If the text doesn't have this type, returns it unchanged as a text property, so that nothing
-- is lost.
function M.properties_from_stored_text(property_type, name, text)
	--: is(property_type, PropertyType); is(name, String); is(text, String)
	--: returns(List(Property))
	local unparsed_properties = { { discriminator = "text", name = name, text = text } } --: is(unparsed_properties, List(Property))
	return M.properties_from_input(property_type, name, text) or unparsed_properties
end

-- All are lists, because a single value is also a list with one element.
local PARSED_TYPES = { { discriminator = "number", choices = {}, is_list = true }, { discriminator = "date", choices = {}, is_list = true }, { discriminator = "yes or no", choices = {}, is_list = true } } --: is(PARSED_TYPES, List(PropertyType))
-- Returns the properties, followed by the values that their texts have when parsed as a list of numbers, dates or booleans. Code that reads
-- text storage without knowing the declared types, such as an index, uses this, so that search results don't depend on which code read the
-- properties.
function M.with_values_parsed_from_texts(properties)
	--: is(properties, List(Property))
	--: returns(List(Property))
	local all_properties = {} --: is(all_properties, List(Property))
	for i, given_property in ipairs(properties) do all_properties[i] = given_property end
	for _, text_property in ipairs(properties) do
		if text_property.discriminator ~= "text" then continue end
		for _, property_type in ipairs(PARSED_TYPES) do
			local parsed_properties = M.properties_from_input(property_type, text_property.name, text_property.text)
			if parsed_properties then
				for _, parsed_property in ipairs(parsed_properties) do all_properties[#all_properties + 1] = parsed_property end
				break
			end
		end
	end
	return all_properties
end

-- Returns the value to sort an item by, given its properties of one name: a number or a case-folded text. Returns nil if there are none.
function M.get_sort_key(properties)
	--: is(properties, List(Property))
	--: returns(Optional(OneOf(String, Number)))
	local first_property, texts = properties[1], {} --: is(texts, List(String))
	if not first_property then return nil end
	if first_property.discriminator == "number" then return first_property.number elseif first_property.discriminator == "time" then return first_property.unix_seconds elseif first_property.discriminator == "yes or no" then return first_property.is_true and 1 or 0 end
	for i, listed_property in ipairs(properties) do texts[i] = search_folding.fold_for_search(M.stored_text_from_property(listed_property)) end
	return table.concat(texts, ", ")
end

-- Parses a year, a month or a day ("2026", "2026-12", "2026-12-27"). Returns its first second and the first second after it, in UTC, or
-- nil.
function M.parse_utc_date_range(text)
	--: is(text, String)
	--: returns(Optional(Number), Optional(Number))
	local year, month, day_text = text:match("^(%d%d%d%d)$"), nil, nil --: is(month, Optional(String)); is(day_text, Optional(String))
	if not year then year, month = text:match("^(%d%d%d%d)%-(%d%d?)$") end
	if not year then year, month, day_text = text:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)$") end
	local year_number, month_number = tonumber(year or "") or 0, tonumber(month or "") or 1
	local first_day = { year = year_number, month = month_number, day = tonumber(day_text or "") or 1 } --: is(first_day, days.Day)
	if not year or not days.is_valid_day(first_day) then return nil, nil end
	local start_unix_seconds = days.day_number_from_day(first_day) * SECONDS_PER_DAY
	if day_text then return start_unix_seconds, start_unix_seconds + SECONDS_PER_DAY end
	local next_day = month and month_number < 12 and { year = year_number, month = month_number + 1, day = 1 } or { year = year_number + 1, month = 1, day = 1 } --: is(next_day, days.Day)
	return start_unix_seconds, days.day_number_from_day(next_day) * SECONDS_PER_DAY
end

-- parse_comparison(comparison, parse_range): Parses what the user typed after the name of a property whose values are ordered. Returns nil
--   if it isn't a comparison.
-- parse_range(text): Returns the first and the last value that a text stands for, or nil. These are equal for a number, but "2026-12" is a
--   whole month, and "90s" can be the range 89.5 to 90.5.
-- Syntax:
--   a       within the range of a
--   a..b    from the start of a to the end of b; one of them can be omitted
--   >=a     from the start of a        <=a    to the end of a
--   >a      after the end of a         <a     before the start of a
-- The bounds of ">" and "<" are exclusive, and those of ">=" and "<=" are inclusive, so that every comparison can be expressed.
function M.parse_comparison(comparison, parse_range)
	--: is(comparison, String); is(parse_range, Function({ String }, { Optional(Number), Optional(Number) }))
	--: returns(Optional(ComparisonBounds))
	local bounds = { inclusive_min = nil, inclusive_max = nil, exclusive_min = nil, exclusive_max = nil } --: is(bounds, ComparisonBounds)
	local start_text, end_text = comparison:match("^(.-)%.%.(.*)$")
	if start_text and end_text then
		local start_number, _ = parse_range(start_text)
		local _, end_number = parse_range(end_text)
		if start_text ~= "" and not start_number or end_text ~= "" and not end_number or not start_number and not end_number then return nil end
		bounds.inclusive_min, bounds.inclusive_max = start_number, end_number
		return bounds
	end
	local operator, operand_text = comparison:match("^([<>]=?)(.+)$")
	local range_start, range_end = parse_range(operand_text or comparison)
	if not range_start or not range_end then return nil end
	if operator == ">=" then bounds.inclusive_min = range_start elseif operator == "<=" then bounds.inclusive_max = range_end elseif operator == ">" then bounds.exclusive_min = range_end elseif operator == "<" then bounds.exclusive_max = range_start else bounds.inclusive_min, bounds.inclusive_max = range_start, range_end end
	return bounds
end

-- "number from to" includes both of its ends, so a second condition excludes an exclusive end.
function M.number_conditions_from_bounds(name, bounds)
	--: is(name, String); is(bounds, ComparisonBounds)
	--: returns(List(property.Condition))
	local exclusive_min, exclusive_max = bounds.exclusive_min, bounds.exclusive_max
	local conditions = { { discriminator = "number from to", name = name, min_number = bounds.inclusive_min or exclusive_min, max_number = bounds.inclusive_max or exclusive_max } } --: is(conditions, List(property.Condition))
	if exclusive_min then conditions[#conditions + 1] = { discriminator = "not", condition = { discriminator = "number from to", name = name, min_number = exclusive_min, max_number = exclusive_min } } end
	if exclusive_max then conditions[#conditions + 1] = { discriminator = "not", condition = { discriminator = "number from to", name = name, min_number = exclusive_max, max_number = exclusive_max } } end
	return conditions
end

-- Returns the conditions for a comparison (see parse_comparison) with dates (see parse_utc_date_range), or nil if it isn't one.
function M.time_conditions_from_comparison(name, comparison)
	--: is(name, String); is(comparison, String)
	--: returns(Optional(List(property.Condition)))
	local bounds = M.parse_comparison(comparison, M.parse_utc_date_range)
	if not bounds then return nil end
	-- The ranges of parse_utc_date_range end with the first second after them, and "time from before" excludes that second. So inclusive_max
	-- is an exclusive end here, and a range after exclusive_min starts there.
	local conditions = { { discriminator = "time from before", name = name, from_unix_seconds = bounds.inclusive_min or bounds.exclusive_min, before_unix_seconds = bounds.inclusive_max or bounds.exclusive_max } } --: is(conditions, List(property.Condition))
	return conditions
end

local function parse_number_range(text)
	--: is(text, String)
	--: returns(Optional(Number), Optional(Number))
	local number = tonumber(text)
	return number, number
end

-- Returns the conditions for `name:input` in a search (pdog.search_query), or nil if the input doesn't have this type. For numbers and
-- dates, the input can be a comparison (see parse_comparison).
function M.conditions_from_search_value(property_type, name, input)
	--: is(property_type, PropertyType); is(name, String); is(input, String)
	--: returns(Optional(List(property.Condition)))
	local conditions = {} --: is(conditions, List(property.Condition))
	if property_type.discriminator == "number" then
		local bounds = M.parse_comparison(input, parse_number_range)
		return bounds and M.number_conditions_from_bounds(name, bounds) or nil
	elseif property_type.discriminator == "date" then
		return M.time_conditions_from_comparison(name, input)
	elseif property_type.discriminator == "yes or no" then
		local folded_input = search_folding.fold_for_search(input)
		if not TRUE_WORDS[folded_input] and not FALSE_WORDS[folded_input] then return nil end
		conditions[1] = { discriminator = "is so", name = name, is_true = TRUE_WORDS[folded_input] == true }
	elseif property_type.discriminator == "one of" then conditions[1] = { discriminator = "text is", name = name, text = input }
	else conditions[1] = { discriminator = "text has", name = name, text = input } end
	return conditions
end

return M
