-- Properties of items of any type, and conditions for searching by them. See docs/finding.md for the design.
--
-- An item can have several properties with the same name. Names are free-form and case-sensitive. The name of a number includes its unit,
-- as in "size_bytes".
local search_folding = require("unicode.search_folding")
local results = require("results")

local M = {}

--: TextProperty = { discriminator = "text", name = String, text = results.Content(String) }
-- A text that hasn't been loaded, because it's large or remote.
-- read(callback): Calls back with the text, or nil if it turns out that the item has none.
local UnreadText = {} --: is_interface(UnreadText)
UnreadText.name = {} --: is_interface_field(UnreadText.name, String)
function UnreadText.read(on_unread_text_read_result)
	--: is(on_unread_text_read_result, results.ResultCallback(Optional(results.Content(String))))
	--: returns(results.Operation)
end
--: NumberProperty = { discriminator = "number", name = String, number = Number }
--: TimeProperty = { discriminator = "time", name = String, unix_seconds = Number }
--: BooleanProperty = { discriminator = "yes or no", name = String, is_true = Boolean }
--: Property = OneOf(TextProperty, NumberProperty, TimeProperty, BooleanProperty)
-- A condition matches if any property with its name matches. If name is nil, any property counts.
-- Texts are compared ignoring case, as unicode.search_folding does.
--: PropertyExists = { discriminator = "has", name = String }
--: TextContains = { discriminator = "text has", name = Optional(String), text = results.Content(String) }
--: TextEquals = { discriminator = "text is", name = Optional(String), text = results.Content(String) }
-- Both ends are inclusive. nil: no limit.
--: NumberInRange = { discriminator = "number from to", name = Optional(String), min_number = Optional(Number), max_number = Optional(Number) }
-- from_unix_seconds is inclusive, before_unix_seconds is exclusive. nil: no limit.
--: TimeInRange = { discriminator = "time from before", name = Optional(String), from_unix_seconds = Optional(Number), before_unix_seconds = Optional(Number) }
--: BooleanEquals = { discriminator = "is so", name = Optional(String), is_true = Boolean }
--: Not = { discriminator = "not", condition = Condition }
-- Matches if at least one of the conditions matches.
--: AnyOf = { discriminator = "any of", conditions = List(Condition) }
-- In a list of conditions, all of them have to match. An empty list matches everything.
--: Condition = OneOf(PropertyExists, TextContains, TextEquals, NumberInRange, TimeInRange, BooleanEquals, Not, AnyOf)

-- The names of common properties.
M.names = { tag = "tag", title = "title", note = "note", person = "person", text = "text" }

function M.create_tag_property(text)
	--: is(text, String)
	--: returns(TextProperty)
	return { discriminator = "text", name = M.names.tag, text = text }
end
function M.create_title_property(text)
	--: is(text, String)
	--: returns(TextProperty)
	return { discriminator = "text", name = M.names.title, text = text }
end
function M.create_note_property(text)
	--: is(text, String)
	--: returns(TextProperty)
	return { discriminator = "text", name = M.names.note, text = text }
end
function M.create_person_property(name)
	--: is(name, String)
	--: returns(TextProperty)
	return { discriminator = "text", name = M.names.person, text = name }
end

-- Whether both are of the same kind and have the same value. Names aren't compared. A text that hasn't been loaded is equal to nothing.
function M.have_same_property_value(first, second)
	--: is(first, Property); is(second, Property)
	--: returns(Boolean)
	if first.discriminator == "text" and second.discriminator == "text" then return first.text == second.text
	elseif first.discriminator == "number" and second.discriminator == "number" then return first.number == second.number
	elseif first.discriminator == "time" and second.discriminator == "time" then return first.unix_seconds == second.unix_seconds
	elseif first.discriminator == "yes or no" and second.discriminator == "yes or no" then return first.is_true == second.is_true
	else return false end
end

function M.append_text_property_unless_empty(properties, name, text)
	--: is(properties, List(Property)); is(name, String); is(text, String)
	--: returns()
	if text ~= "" then properties[#properties + 1] = { discriminator = "text", name = name, text = text } end
end

-- Returns the conditions for a search text that the user typed: each word has to occur in some text property.
function M.conditions_from_search_text(text)
	--: is(text, String)
	--: returns(List(Condition))
	local conditions = {}
	--: is(conditions, List(Condition))
	for word in text:gmatch("%S+") do conditions[#conditions + 1] = { discriminator = "text has", name = nil, text = word } end
	return conditions
end

local function identity(text) return text end

-- Like matches_conditions, for one condition. fold_text(text): Converts a text for the comparison.
local function matches_condition(properties, condition, unread, fold_text)
	--: is(properties, List(Property))
	--: is(condition, Condition)
	--: is(unread, List(UnreadText)); is(fold_text, Function({ String }, { String }))
	--: returns(Optional(Boolean), Optional(UnreadText))
	if condition.discriminator == "not" then
		local is_match, undecided_text = matches_condition(properties, condition.condition, unread, fold_text)
		if undecided_text then return nil, undecided_text end
		return not is_match, nil
	end
	if condition.discriminator == "any of" then
		local first_undecided_text = nil
		--: is(first_undecided_text, Optional(UnreadText))
		for _, inner_condition in ipairs(condition.conditions) do
			local is_match, undecided_text = matches_condition(properties, inner_condition, unread, fold_text)
			if is_match then return true, nil end
			first_undecided_text = first_undecided_text or undecided_text
		end
		if first_undecided_text then return nil, first_undecided_text end
		return false, nil
	end
	local name = condition.name
	for _, property in ipairs(properties) do
		if name and property.name ~= name then continue end
		if condition.discriminator == "has" then return true, nil end
		if property.discriminator == "text" then
			if condition.discriminator == "text is" and fold_text(property.text) == fold_text(condition.text) then return true, nil end
			if condition.discriminator == "text has" and fold_text(property.text):find(fold_text(condition.text), 1, true) then return true, nil end
		elseif property.discriminator == "number" then
			if condition.discriminator == "number from to" and property.number >= (condition.min_number or -math.huge) and property.number <= (condition.max_number or math.huge) then return true, nil end
		elseif property.discriminator == "time" then
			if condition.discriminator == "time from before" and property.unix_seconds >= (condition.from_unix_seconds or -math.huge) and property.unix_seconds < (condition.before_unix_seconds or math.huge) then return true, nil end
		else
			if condition.discriminator == "is so" and property.is_true == condition.is_true then return true, nil end
		end
	end
	for _, unread_text in ipairs(unread) do
		if name and unread_text.name ~= name then continue end
		if condition.discriminator == "has" then return nil, unread_text
		elseif condition.discriminator == "text has" then return nil, unread_text
		elseif condition.discriminator == "text is" then return nil, unread_text
		else continue end
	end
	return false, nil
end

local function matches_all(properties, conditions, unread, fold_text)
	--: is(properties, List(Property))
	--: is(conditions, List(Condition))
	--: is(unread, Optional(List(UnreadText))); is(fold_text, Function({ String }, { String }))
	--: returns(Optional(Boolean), Optional(UnreadText))
	local first_undecided_text = nil
	--: is(first_undecided_text, Optional(UnreadText))
	for _, condition in ipairs(conditions) do
		local is_match, undecided_text = matches_condition(properties, condition, unread or {}, fold_text)
		if is_match == false then return false, nil end
		first_undecided_text = first_undecided_text or undecided_text
	end
	if first_undecided_text then return nil, first_undecided_text end
	return true, nil
end
-- matches_conditions(properties, conditions, unread): Returns whether the properties match all conditions. If that depends on a text in
--   `unread`, returns nil and the UnreadText to read next. search.searchable reads them as needed.
function M.matches_conditions(properties, conditions, unread)
	--: is(properties, List(Property)); is(conditions, List(Condition)); is(unread, Optional(List(UnreadText)))
	--: returns(Optional(Boolean), Optional(UnreadText))
	return matches_all(properties, conditions, unread, search_folding.fold_for_search)
end
-- Like matches_conditions, but the properties have to come from case_fold_properties and the conditions from case_fold_conditions. This is
-- faster if the same ones are compared repeatedly.
function M.matches_case_folded_conditions(properties, conditions, unread)
	--: is(properties, List(Property)); is(conditions, List(Condition)); is(unread, Optional(List(UnreadText)))
	--: returns(Optional(Boolean), Optional(UnreadText))
	return matches_all(properties, conditions, unread, identity)
end

function M.case_fold_properties(properties)
	--: is(properties, List(Property))
	--: returns(List(Property))
	local folded_properties = {}
	--: is(folded_properties, List(Property))
	for _, property in ipairs(properties) do
		if property.discriminator == "text" then folded_properties[#folded_properties + 1] = { discriminator = "text", name = property.name, text = search_folding.fold_for_search(property.text) } else folded_properties[#folded_properties + 1] = property end
	end
	return folded_properties
end
function M.case_fold_conditions(conditions)
	--: is(conditions, List(Condition))
	--: returns(List(Condition))
	local folded_conditions = {}
	--: is(folded_conditions, List(Condition))
	for _, condition in ipairs(conditions) do
		if condition.discriminator == "text has" then folded_conditions[#folded_conditions + 1] = { discriminator = "text has", name = condition.name, text = search_folding.fold_for_search(condition.text) }
		elseif condition.discriminator == "text is" then folded_conditions[#folded_conditions + 1] = { discriminator = "text is", name = condition.name, text = search_folding.fold_for_search(condition.text) }
		elseif condition.discriminator == "not" then
			local single_condition = {} --: is(single_condition, List(Condition))
			local inner_condition = condition.condition --: is(inner_condition, Optional(Condition))
			if inner_condition then single_condition[1] = inner_condition end
			local folded_inner_condition = M.case_fold_conditions(single_condition)[1]
			if folded_inner_condition then folded_conditions[#folded_conditions + 1] = { discriminator = "not", condition = folded_inner_condition } end
		elseif condition.discriminator == "any of" then folded_conditions[#folded_conditions + 1] = { discriminator = "any of", conditions = M.case_fold_conditions(condition.conditions) }
		else folded_conditions[#folded_conditions + 1] = condition end
	end
	return folded_conditions
end

-- Returns whether the text property with this name can affect the result of the condition.
function M.condition_depends_on_text(condition, name)
	--: is(condition, Condition); is(name, String)
	--: returns(Boolean)
	if condition.discriminator == "not" then return M.condition_depends_on_text(condition.condition, name) end
	if condition.discriminator == "any of" then
		for _, inner_condition in ipairs(condition.conditions) do if M.condition_depends_on_text(inner_condition, name) then return true end end
		return false
	end
	if condition.discriminator == "text has" then return condition.name == nil or condition.name == name end
	if condition.discriminator == "text is" then return condition.name == nil or condition.name == name end
	return condition.name == name
end

-- Returns the values of all text properties with this name.
function M.list_texts(properties, name)
	--: is(properties, List(Property))
	--: is(name, String)
	--: returns(List(String))
	local texts = {}
	--: is(texts, List(String))
	for _, property in ipairs(properties) do if property.discriminator == "text" then if property.name == name then texts[#texts + 1] = property.text end else continue end end
	return texts
end

M.UnreadText = UnreadText
M.property_interface_function_effects = {
	[UnreadText.read] = { changes_nothing_observable = true },
}
--: is(M.property_interface_function_effects, Map(InterfaceMember, results.InterfaceFunctionEffects))

-- Whether two properties have the same name, kind and value.
function M.is_same_property(this_property, other_property)
	--: is(this_property, Property); is(other_property, Property)
	--: returns(Boolean)
	return this_property.name == other_property.name and M.have_same_property_value(this_property, other_property)
end

return M
