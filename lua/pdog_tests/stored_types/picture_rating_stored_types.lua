-- From lua/pdog_tests/stored_types/picture_rating.lua. Made by lua/stored_values/types_from_annotations/write_stored_types.lua: don't change it here.
local stored_field_contents = require("stored_values.stored_field_contents")
local stored_value_fields = require("stored_values.stored_value_fields")
--: local stored_value_repository = require("stored_values.stored_value_repository")
--: local stores = require("object_store.store")
--: local declarations = require("pdog_tests.stored_types.picture_rating")

local M = {}

local function encode_rated_picture_region(value)
	--: is(value, declarations.RatedPictureRegion)
	--: returns(stores.StructuredData)
	local record = {}
	--: is(record, Map(OneOf(String, Number), stores.StructuredData))
	record["rated_region.left"] = value.region_left_fraction
	record["rated_region.top"] = value.region_top_fraction
	local field_3 = value.region_caption
	if field_3 ~= nil then record["rated_region.caption"] = field_3 end
	local field_4 = value.pictured_thing
	if field_4 ~= nil then record["rated_region.pictured_thing"] = field_4.structured_data_reference end
	return record
end
local function decode_rated_picture_region(data, stored_field_name)
	--: is(data, stores.StructuredData); is(stored_field_name, String)
	--: returns(Optional(declarations.RatedPictureRegion), Optional(stored_value_repository.StoredValueProblem))
	if type(data) ~= "table" then return nil, stored_field_contents.create_stored_value_problem(stored_field_name, "wrong kind of data") end
	local unknown_name = stored_field_contents.find_unknown_stored_field_name(data, { ["rated_region.left"] = true, ["rated_region.top"] = true, ["rated_region.caption"] = true, ["rated_region.pictured_thing"] = true })
	if unknown_name then return nil, stored_field_contents.create_stored_value_problem(unknown_name, "unknown field") end
	local data_1 = data["rated_region.left"]
	if data_1 == nil then return nil, stored_field_contents.create_stored_value_problem("rated_region.left", "missing field") end
	if type(data_1) ~= "number" then return nil, stored_field_contents.create_stored_value_problem("rated_region.left", "wrong kind of data") end
	local field_1 = data_1
	local data_2 = data["rated_region.top"]
	if data_2 == nil then return nil, stored_field_contents.create_stored_value_problem("rated_region.top", "missing field") end
	if type(data_2) ~= "number" then return nil, stored_field_contents.create_stored_value_problem("rated_region.top", "wrong kind of data") end
	local field_2 = data_2
	local data_3 = data["rated_region.caption"]
	local field_3 = nil
	--: is(field_3, Optional(String))
	if data_3 ~= nil then
		if type(data_3) ~= "string" then return nil, stored_field_contents.create_stored_value_problem("rated_region.caption", "wrong kind of data") end
		local present_3 = data_3
		field_3 = present_3
	end
	local data_4 = data["rated_region.pictured_thing"]
	local field_4 = nil
	--: is(field_4, Optional(stores.StoredObject))
	if data_4 ~= nil then
		if type(data_4) ~= "function" then return nil, stored_field_contents.create_stored_value_problem("rated_region.pictured_thing", "wrong kind of data") end
		local present_4 = data_4().referenced_stored_object
		if not present_4 then return nil, stored_field_contents.create_stored_value_problem("rated_region.pictured_thing", "wrong kind of data") end
		field_4 = present_4
	end
	local decoded = { region_left_fraction = field_1, region_top_fraction = field_2, region_caption = field_3, pictured_thing = field_4 }
	--: is_whole(decoded, declarations.RatedPictureRegion)
	return decoded, nil
end

local function encode_list_of_rated_picture_region(value)
	--: is(value, List(declarations.RatedPictureRegion))
	--: returns(stores.StructuredData)
	local list = {}
	--: is(list, Map(OneOf(String, Number), stores.StructuredData))
	for i, item in ipairs(value) do list[i] = encode_rated_picture_region(item) end
	return list
end
local function decode_list_of_rated_picture_region(data, stored_field_name)
	--: is(data, stores.StructuredData); is(stored_field_name, String)
	--: returns(Optional(List(declarations.RatedPictureRegion)), Optional(stored_value_repository.StoredValueProblem))
	local items = stored_field_contents.list_stored_list_items(data)
	if not items then return nil, stored_field_contents.create_stored_value_problem(stored_field_name, "wrong kind of data") end
	local list = {}
	--: is(list, List(declarations.RatedPictureRegion))
	for i, item in ipairs(items) do
		local decoded_item, decoded_item_problem = decode_rated_picture_region(item, stored_field_name)
		if decoded_item == nil then return nil, decoded_item_problem end
		list[i] = decoded_item
	end
	return list, nil
end

--: PictureRatingStoredFields = { rated_picture = stored_value_fields.StoredLinkField(declarations.PictureRating), star_count = stored_value_fields.StoredNumberField(declarations.PictureRating), rating_remark = stored_value_fields.StoredTextField(declarations.PictureRating), is_favorite_picture = stored_value_fields.StoredFlagField(declarations.PictureRating), rating_color_label = stored_value_fields.StoredChoiceField(declarations.PictureRating, declarations.RatingColorLabel), rated_picture_regions = stored_value_fields.StoredStructuredField(declarations.PictureRating) }
local picture_rating_stored_fields = { rated_picture = stored_value_fields.create_stored_link_field("picture_rating.rated_picture"), star_count = stored_value_fields.create_stored_number_field("picture_rating.star_count"), rating_remark = stored_value_fields.create_stored_text_field("picture_rating.remark"), is_favorite_picture = stored_value_fields.create_stored_flag_field("picture_rating.is_favorite"), rating_color_label = stored_value_fields.create_stored_choice_field("picture_rating.color_label"), rated_picture_regions = stored_value_fields.create_stored_structured_field("picture_rating.regions") }
--: is(picture_rating_stored_fields, PictureRatingStoredFields)
M.picture_rating_stored_fields = picture_rating_stored_fields

local function encode_stored_picture_rating(value)
	--: is(value, declarations.PictureRating)
	--: returns(Map(String, stored_value_repository.StoredFieldContent))
	local contents = {}
	--: is(contents, Map(String, stored_value_repository.StoredFieldContent))
	contents["picture_rating.rated_picture"] = stored_field_contents.create_link_field_content(value.rated_picture)
	contents["picture_rating.star_count"] = stored_field_contents.create_number_field_content(value.star_count)
	local field_3 = value.rating_remark
	if field_3 ~= nil then contents["picture_rating.remark"] = stored_field_contents.create_text_field_content(field_3) end
	contents["picture_rating.is_favorite"] = stored_field_contents.create_flag_field_content(value.is_favorite_picture)
	local field_5 = value.rating_color_label
	if field_5 ~= nil then contents["picture_rating.color_label"] = stored_field_contents.create_text_field_content(field_5) end
	contents["picture_rating.regions"] = stored_field_contents.create_structured_data_field_content(encode_list_of_rated_picture_region(value.rated_picture_regions))
	return contents
end

local function decode_stored_picture_rating(fields)
	--: is(fields, Map(String, stored_value_repository.StoredFieldContent))
	--: returns(Optional(declarations.PictureRating), Optional(stored_value_repository.StoredValueProblem))
	local content_1 = fields["picture_rating.rated_picture"]
	local data_1 = content_1 and content_1.stored_linked_object
	if data_1 == nil then return nil, stored_field_contents.create_stored_value_problem("picture_rating.rated_picture", "missing field") end
	local field_1 = data_1
	local content_2 = fields["picture_rating.star_count"]
	local data_2 = content_2 and content_2.stored_number
	if data_2 == nil then return nil, stored_field_contents.create_stored_value_problem("picture_rating.star_count", "missing field") end
	local field_2 = data_2
	local content_3 = fields["picture_rating.remark"]
	local data_3 = content_3 and content_3.stored_text
	local field_3 = nil
	--: is(field_3, Optional(String))
	if data_3 ~= nil then
		local present_3 = data_3
		field_3 = present_3
	end
	local content_4 = fields["picture_rating.is_favorite"]
	local data_4 = content_4 and content_4.stored_flag
	if data_4 == nil then return nil, stored_field_contents.create_stored_value_problem("picture_rating.is_favorite", "missing field") end
	local field_4 = data_4
	local content_5 = fields["picture_rating.color_label"]
	local data_5 = content_5 and content_5.stored_text
	local field_5 = nil
	--: is(field_5, Optional(declarations.RatingColorLabel))
	if data_5 ~= nil then
		local present_5 = nil
		--: is(present_5, Optional(declarations.RatingColorLabel))
		if data_5 == "red" then present_5 = "red"
		elseif data_5 == "green" then present_5 = "green"
		elseif data_5 == "blue" then present_5 = "blue"
		else return nil, stored_field_contents.create_stored_value_problem("picture_rating.color_label", "unknown choice") end
		field_5 = present_5
	end
	local content_6 = fields["picture_rating.regions"]
	local data_6 = content_6 and content_6.stored_structured_data
	if data_6 == nil then return nil, stored_field_contents.create_stored_value_problem("picture_rating.regions", "missing field") end
	local field_6, field_6_problem = decode_list_of_rated_picture_region(data_6, "picture_rating.regions")
	if field_6 == nil then return nil, field_6_problem end
	local decoded = { rated_picture = field_1, star_count = field_2, rating_remark = field_3, is_favorite_picture = field_4, rating_color_label = field_5, rated_picture_regions = field_6 }
	--: is_whole(decoded, declarations.PictureRating)
	return decoded, nil
end

local picture_rating_stored_type = { stored_type_name = "picture_rating", stored_field_declarations = { { declared_stored_field_name = "picture_rating.rated_picture", declared_storage_kind = "link" }, { declared_stored_field_name = "picture_rating.star_count", declared_storage_kind = "number" }, { declared_stored_field_name = "picture_rating.remark", declared_storage_kind = "text" }, { declared_stored_field_name = "picture_rating.is_favorite", declared_storage_kind = "flag" }, { declared_stored_field_name = "picture_rating.color_label", declared_storage_kind = "text" }, { declared_stored_field_name = "picture_rating.regions", declared_storage_kind = "structured data" } }, encode_stored_value = encode_stored_picture_rating,
	decode_stored_fields = decode_stored_picture_rating, earlier_stored_type_conversions = {}, conversion_source_hash = "a61727a7cce932a8" }
--: is(picture_rating_stored_type, stored_value_repository.StoredValueType(declarations.PictureRating))
M.picture_rating_stored_type = picture_rating_stored_type

return M
