-- stored_value_types_test.lua: what the checker refuses of the conditions and orders of a stored type (docs/stored_values.md), checked against the generated
-- fields and StoredValueRepository(T) of this repository. The standard input lists its Lua files, each followed by a zero byte.
local outside = ...
local checker = require("annotated_lua.checker")
local repository = require("pdog.conventions")

local PROGRAM_PATH = "lua/stored_value_misuse.lua"
local PROGRAM_START = [[
local stored_value_fields = require("stored_values.stored_value_fields")
local rating_types = require("pdog_tests.stored_types.picture_rating_stored_types")
local score_types = require("pdog_tests.stored_types.picture_score_stored_types")
--: local stored_value_repository = require("stored_values.stored_value_repository")
--: local picture_rating = require("pdog_tests.stored_types.picture_rating")

local function use_ratings(ratings)
	--: is(ratings, stored_value_repository.StoredValueRepository(picture_rating.PictureRating))
	--: returns()
	local fields, score_fields = rating_types.picture_rating_stored_fields, score_types.picture_score_stored_fields
]]
local PROGRAM_END = [[

end
return { use_ratings = use_ratings, score_fields = score_types, negate = stored_value_fields.negate_stored_value_condition }
]]

-- { what it is about, the line, what the error says, or nil if the line is right }
local CASES = {
	{ "a condition and an order of the type", "ratings.find_stored_values({ required_value_conditions = { fields.star_count.number_field_is_at_least(3), stored_value_fields.negate_stored_value_condition(fields.rating_color_label.choice_field_equals(\"red\")) }, requested_value_order = fields.rating_remark.ascending_text_order })", nil },
	{ "a field that the type doesn't have", "ratings.find_stored_values({ required_value_conditions = { fields.score_out_of_ten.number_field_equals(1) } })", "no field 'score_out_of_ten'" },
	{ "an order on a field that the type doesn't have", "ratings.find_stored_values({ requested_value_order = fields.picture_height.ascending_number_order })", "no field 'picture_height'" },
	{ "a text for a number", "ratings.find_stored_values({ required_value_conditions = { fields.star_count.number_field_equals(\"three\") } })", "needs a Number" },
	{ "a number for a text", "ratings.find_stored_values({ required_value_conditions = { fields.rating_remark.text_field_contains(3) } })", "needs a String" },
	{ "a number for a flag", "ratings.find_stored_values({ required_value_conditions = { fields.is_favorite_picture.flag_field_equals(1) } })", "needs a Boolean" },
	{ "a choice that there isn't", "ratings.find_stored_values({ required_value_conditions = { fields.rating_color_label.choice_field_equals(\"pink\") } })", "\"pink\"" },
	{ "an id for a linked thing", "ratings.find_stored_values({ required_reference_conditions = { fields.rated_picture.link_field_refers_to(\"sea\") } })", "StoredObject" },
	{ "a text condition of a number field", "ratings.find_stored_values({ required_value_conditions = { fields.star_count.text_field_contains(\"3\") } })", "no field 'text_field_contains'" },
	{ "an order by a flag", "ratings.find_stored_values({ requested_value_order = fields.is_favorite_picture.ascending_number_order })", "no field 'ascending_number_order'" },
	{ "a condition of another type", "ratings.find_stored_values({ required_value_conditions = { score_fields.score_out_of_ten.number_field_equals(1) } })", "PictureScore" },
	{ "an order of another type", "ratings.find_stored_values({ requested_value_order = score_fields.score_out_of_ten.ascending_number_order })", "PictureScore" },
	{ "a negated condition of another type", "ratings.find_stored_values({ required_value_conditions = { stored_value_fields.negate_stored_value_condition(score_fields.score_remark.text_field_is_present()) } })", "PictureScore" },
	{ "a value of another type", "ratings.add_stored_value({ rated_picture = nil, score_out_of_ten = 1 }, \"\")", "" },
}

local known_paths = { PROGRAM_PATH }
for path in outside.input():gmatch("[^%z]+") do
	if path:find("%.lua$") then known_paths[#known_paths + 1] = path end
end
local failure_count = 0
for _, case in ipairs(CASES) do
	local name, line, wanted = case[1], case[2], case[3]
	local source = PROGRAM_START .. "\t" .. line .. PROGRAM_END
	local check = checker(repository, outside.names, known_paths, function(path)
		local text = path == PROGRAM_PATH and source or outside.read(path)
		return text, outside.sha256(text)
	end, false)
	check(PROGRAM_PATH)
	local found = {}
	for _, one in ipairs(check.errors()) do found[#found + 1] = one.file .. ": " .. one.message end
	local is_right = wanted == nil and #found == 0
	if wanted then
		is_right = #found > 0
		for _, one in ipairs(found) do is_right = is_right and one:sub(1, #PROGRAM_PATH) == PROGRAM_PATH end
		is_right = is_right and (found[1] or ""):find(wanted, 1, true) ~= nil
	end
	if not is_right then
		failure_count = failure_count + 1
		outside.print(("FAIL %s\n  expected: %s\n  got: %s"):format(name, wanted or "no error", table.concat(found, "; ")))
	end
end
outside.print(("stored value types: %d programs, %d failures"):format(#CASES, failure_count))
return failure_count == 0
