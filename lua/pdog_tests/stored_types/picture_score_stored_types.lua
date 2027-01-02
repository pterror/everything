-- From lua/pdog_tests/stored_types/picture_score.lua. Made by lua/stored_values/types_from_annotations/write_stored_types.lua: don't change it here.
local stored_field_contents = require("stored_values.stored_field_contents")
local stored_value_fields = require("stored_values.stored_value_fields")
--: local stored_value_repository = require("stored_values.stored_value_repository")
--: local stores = require("object_store.store")
--: local declarations = require("pdog_tests.stored_types.picture_score")

local M = {}

--: PictureScoreStoredFields = { rated_picture = stored_value_fields.StoredLinkField(declarations.PictureScore), score_out_of_ten = stored_value_fields.StoredNumberField(declarations.PictureScore), rating_remark = stored_value_fields.StoredTextField(declarations.PictureScore) }
local picture_score_stored_fields = { rated_picture = stored_value_fields.create_stored_link_field("picture_rating.rated_picture"), score_out_of_ten = stored_value_fields.create_stored_number_field("picture_score.out_of_ten"), rating_remark = stored_value_fields.create_stored_text_field("picture_rating.remark") }
--: is(picture_score_stored_fields, PictureScoreStoredFields)
M.picture_score_stored_fields = picture_score_stored_fields

local function encode_stored_picture_score(value)
	--: is(value, declarations.PictureScore)
	--: returns(Map(String, stored_value_repository.StoredFieldContent))
	local contents = {}
	--: is(contents, Map(String, stored_value_repository.StoredFieldContent))
	contents["picture_rating.rated_picture"] = stored_field_contents.create_link_field_content(value.rated_picture)
	contents["picture_score.out_of_ten"] = stored_field_contents.create_number_field_content(value.score_out_of_ten)
	local field_3 = value.rating_remark
	if field_3 ~= nil then contents["picture_rating.remark"] = stored_field_contents.create_text_field_content(field_3) end
	return contents
end

local function decode_stored_picture_score(fields)
	--: is(fields, Map(String, stored_value_repository.StoredFieldContent))
	--: returns(Optional(declarations.PictureScore), Optional(stored_value_repository.StoredValueProblem))
	local content_1 = fields["picture_rating.rated_picture"]
	local data_1 = content_1 and content_1.stored_linked_object
	if data_1 == nil then return nil, stored_field_contents.create_stored_value_problem("picture_rating.rated_picture", "missing field") end
	local field_1 = data_1
	local content_2 = fields["picture_score.out_of_ten"]
	local data_2 = content_2 and content_2.stored_number
	if data_2 == nil then return nil, stored_field_contents.create_stored_value_problem("picture_score.out_of_ten", "missing field") end
	local field_2 = data_2
	local content_3 = fields["picture_rating.remark"]
	local data_3 = content_3 and content_3.stored_text
	local field_3 = nil
	--: is(field_3, Optional(String))
	if data_3 ~= nil then
		local present_3 = data_3
		field_3 = present_3
	end
	local decoded = { rated_picture = field_1, score_out_of_ten = field_2, rating_remark = field_3 }
	--: is_whole(decoded, declarations.PictureScore)
	return decoded, nil
end

local picture_score_stored_type = { stored_type_name = "picture_score", stored_field_declarations = { { declared_stored_field_name = "picture_rating.rated_picture", declared_storage_kind = "link" }, { declared_stored_field_name = "picture_score.out_of_ten", declared_storage_kind = "number" }, { declared_stored_field_name = "picture_rating.remark", declared_storage_kind = "text" } }, encode_stored_value = encode_stored_picture_score,
	decode_stored_fields = decode_stored_picture_score, earlier_stored_type_conversions = {}, conversion_source_hash = "f38b7c9f5b790e5e" }
--: is(picture_score_stored_type, stored_value_repository.StoredValueType(declarations.PictureScore))
M.picture_score_stored_type = picture_score_stored_type

return M
