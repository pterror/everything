-- The next version of picture_rating.PictureRating, with a score out of ten instead of up to five stars: another stored type, with the function from the old one.
local picture_rating = require("pdog_tests.stored_types.picture_rating")
--: local stored_value_repository = require("stored_values.stored_value_repository")
--: local stores = require("object_store.store")

--: PictureScore = { scored_picture = stored_value_repository.StoredUnderName("picture_rating.rated_picture", stores.StoredObject), score_out_of_ten = stored_value_repository.StoredUnderName("picture_score.out_of_ten", Number),
--:     score_remark = stored_value_repository.StoredUnderName("picture_rating.remark", Optional(String)) }
--: PictureScoreStoredName = stored_value_repository.TypeStoredUnderName("picture_score", PictureScore)

local M = {}

function M.convert_picture_rating_to_score(rating)
	--: is(rating, picture_rating.PictureRating)
	--: returns(PictureScore)
	return { scored_picture = rating.rated_picture, score_out_of_ten = rating.star_count * 2, score_remark = rating.rating_remark }
end

return M
