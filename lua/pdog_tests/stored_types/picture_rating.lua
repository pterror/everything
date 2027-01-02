-- How somebody rates a picture: the stored type that lua/pdog_tests/stored_values_test.lua uses (docs/stored_values.md).
local stored_value_repository = require("stored_values.stored_value_repository")
--: local stores = require("object_store.store")

--: RatingColorLabel = OneOf("red", "green", "blue")
-- A marked part of the picture, and who or what is in it.
--: RatedPictureRegion = { region_left_fraction = stored_value_repository.StoredUnderName("rated_region.left", Number), region_top_fraction = stored_value_repository.StoredUnderName("rated_region.top", Number),
--:     region_caption = stored_value_repository.StoredUnderName("rated_region.caption", Optional(String)), pictured_thing = stored_value_repository.StoredUnderName("rated_region.pictured_thing", Optional(stores.StoredObject)) }
--: PictureRating = { rated_picture = stored_value_repository.StoredUnderName("picture_rating.rated_picture", stores.StoredObject), star_count = stored_value_repository.StoredUnderName("picture_rating.star_count", Number),
--:     rating_remark = stored_value_repository.StoredUnderName("picture_rating.remark", Optional(String)), is_favorite_picture = stored_value_repository.StoredUnderName("picture_rating.is_favorite", Boolean),
--:     rating_color_label = stored_value_repository.StoredUnderName("picture_rating.color_label", Optional(RatingColorLabel)), rated_picture_regions = stored_value_repository.StoredUnderName("picture_rating.regions", List(RatedPictureRegion)) }
--: PictureRatingStoredName = stored_value_repository.TypeStoredUnderName("picture_rating", PictureRating)

return { stored_value_repository = stored_value_repository }
