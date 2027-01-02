-- Typed values in the object store (docs/stored_values.md).
local support = ...
local contents = require("object_store.content_files")
local stores = require("object_store.store")
local earlier_stored_types = require("stored_values.earlier_stored_types")
local stored_value_fields = require("stored_values.stored_value_fields")
local object_store_repositories = require("stored_values.object_store_repository")
local picture_score = require("pdog_tests.stored_types.picture_score")
local rating_types = require("pdog_tests.stored_types.picture_rating_stored_types")
local score_types = require("pdog_tests.stored_types.picture_score_stored_types")

local memory, files = support.memory, support.files
local T = {}

-- support.eq compares tables by identity.
local function is_same_data(first, second)
	if type(first) ~= "table" or type(second) ~= "table" then return first == second end
	for key, one in pairs(first) do if not is_same_data(one, second[key]) then return false end end
	for key in pairs(second) do if first[key] == nil then return false end end
	return true
end
local function show(value)
	if type(value) ~= "table" then return tostring(value) end
	local parts = {}
	for key, one in pairs(value) do parts[#parts + 1] = tostring(key) .. "=" .. show(one) end
	table.sort(parts)
	return "{" .. table.concat(parts, ", ") .. "}"
end
local function eq(got, want)
	if not is_same_data(got, want) then error("expected " .. show(want) .. ", got " .. show(got), 2) end
end

local fields, score_fields = rating_types.picture_rating_stored_fields, score_types.picture_score_stored_fields
local made_random_byte_strings, passed_ms, unix_seconds = 0, 0, 4e9
local function random_bytes(count)
	made_random_byte_strings = made_random_byte_strings + 1
	return (("%016d"):format(made_random_byte_strings):rep(math.ceil(count / 16))):sub(1, count)
end
local function now_unix_seconds()
	unix_seconds = unix_seconds + 1
	return unix_seconds
end
local function now_ms()
	passed_ms = passed_ms + 0.1
	return passed_ms
end

local function open(directory)
	return assert(stores.open({ library = support.sqlite, memory = memory, path = directory .. "/things", random_bytes = random_bytes, now_unix_seconds = now_unix_seconds, now_ms = now_ms, log = function() end,
		content_files = contents.open_content_files({ files = files, memory = memory, directory = directory .. "/things-contents", random_bytes = random_bytes, now_unix_seconds = now_unix_seconds }) }))
end

local function finish(manager)
	local calls = 0
	while manager.process_pending_work(5) do
		calls = calls + 1
		assert(calls < 1e5, "it never ends")
	end
end

local function with_store(f)
	local directory = support.directory()
	local manager = open(directory.path)
	local function reopen()
		manager.close()
		manager = open(directory.path)
		return manager
	end
	local ok, why = xpcall(function() f(manager, reopen) end, support.traceback)
	manager.close()
	directory.remove()
	if not ok then error(why, 0) end
end

local function repository_of(manager, stored_type)
	local history = manager.user_store.get_combined_undo_history("test")
	local conversion_store = manager.create_program_store({ program = object_store_repositories.STORED_TYPE_CONVERSION_PROGRAM_NAME, version = "" })
	local value_history = manager.user_store.get_undo_history("test")
	return object_store_repositories.create_object_store_repository(manager.user_store, value_history.change, conversion_store, stored_type), value_history, history
end

local function picture(manager, title)
	local store = manager.user_store
	local object = store.create_object()
	store.change({}, function() object.set("title", title) end)
	return object
end

local function rating(rated_picture, star_count, more)
	local value = { rated_picture = rated_picture, star_count = star_count, is_favorite_picture = false, rated_picture_regions = {} }
	for name, one in pairs(more or {}) do value[name] = one end
	return value
end

local function found(manager, repository, query)
	local result = repository.find_stored_values(query)
	for _ = 1, 1000 do
		if result.is_complete() then break end
		finish(manager)
	end
	assert(result.is_complete(), "the list is never complete")
	return result.ids()
end

local function score_type()
	return earlier_stored_types.with_earlier_stored_type(score_types.picture_score_stored_type, rating_types.picture_rating_stored_type, picture_score.convert_picture_rating_to_score)
end

local function index_converted(manager, repository)
	local calls = 0
	while repository.index_converted_stored_values(2) do
		finish(manager)
		calls = calls + 1
		assert(calls < 1e4, "the conversion never ends")
	end
	finish(manager)
end

function T.saves_and_reads_every_kind_of_field()
	with_store(function(manager, reopen)
		local ratings = repository_of(manager, rating_types.picture_rating_stored_type)
		local rated, person = picture(manager, "sea"), picture(manager, "Anna")
		local id, is_complete = ratings.add_stored_value(rating(rated, 4, { rating_remark = "", is_favorite_picture = false, rating_color_label = "green",
			rated_picture_regions = { { region_left_fraction = 0.5, region_top_fraction = 0, region_caption = "waves", pictured_thing = person }, { region_left_fraction = 1, region_top_fraction = 2 } } }), "Rate picture")
		eq(is_complete, true)
		finish(manager)
		manager = reopen()
		ratings = repository_of(manager, rating_types.picture_rating_stored_type)
		local value, problem = ratings.read_stored_value(id)
		eq(problem, nil)
		eq(value.rated_picture.id, rated.id)
		eq({ value.star_count, value.rating_remark, value.is_favorite_picture, value.rating_color_label }, { 4, "", false, "green" })
		eq({ #value.rated_picture_regions, value.rated_picture_regions[1].region_caption, value.rated_picture_regions[1].pictured_thing.id, value.rated_picture_regions[2].region_top_fraction }, { 2, "waves", person.id, 2 })
		eq(ratings.read_stored_value(rated.id), nil)
		eq(ratings.read_stored_value("no such id"), nil)
	end)
end

function T.finds_and_sorts_by_fields()
	with_store(function(manager)
		local ratings = repository_of(manager, rating_types.picture_rating_stored_type)
		local sea, hill, person = picture(manager, "sea"), picture(manager, "hill"), picture(manager, "Anna")
		local low = ratings.add_stored_value(rating(sea, 1, { rating_remark = "Blurry" }), "")
		local high = ratings.add_stored_value(rating(hill, 5, { is_favorite_picture = true, rating_color_label = "red", rated_picture_regions = { { region_left_fraction = 0, region_top_fraction = 0, region_caption = "summit", pictured_thing = person } } }), "")
		local middle = ratings.add_stored_value(rating(sea, 3, { rating_remark = "sharp" }), "")
		local ascending, descending = fields.star_count.ascending_number_order, fields.star_count.descending_number_order
		local function search(condition, order)
			return found(manager, ratings, { required_value_conditions = { condition }, requested_value_order = order or ascending })
		end
		eq(found(manager, ratings, { requested_value_order = ascending }), { low, middle, high })
		eq(found(manager, ratings, { requested_value_order = descending }), { high, middle, low })
		eq(search(fields.star_count.number_field_is_at_least(3)), { middle, high })
		eq(search(fields.star_count.number_field_is_at_most(3)), { low, middle })
		eq(search(fields.star_count.number_field_is_between(2, 4)), { middle })
		eq(search(fields.star_count.number_field_equals(5)), { high })
		eq(search(fields.rating_remark.text_field_equals("BLURRY")), { low })
		eq(search(fields.rating_remark.text_field_contains("har")), { middle })
		eq(search(fields.rating_remark.text_field_is_present()), { low, middle })
		eq(search(stored_value_fields.negate_stored_value_condition(fields.rating_remark.text_field_is_present())), { high })
		eq(search(fields.is_favorite_picture.flag_field_equals(true)), { high })
		eq(search(fields.rating_color_label.choice_field_equals("red")), { high })
		eq(search(fields.rated_picture_regions.structured_field_contains_text("summ")), { high })
		eq(search(stored_value_fields.match_any_stored_value_condition({ fields.star_count.number_field_equals(1), fields.star_count.number_field_equals(5) })), { low, high })
		eq(found(manager, ratings, { required_reference_conditions = { fields.rated_picture.link_field_refers_to(sea) }, requested_value_order = ascending }), { low, middle })
		eq(found(manager, ratings, { required_reference_conditions = { fields.rated_picture_regions.structured_field_refers_to(person) } }), { high })
		eq(found(manager, ratings, { requested_value_order = fields.rating_remark.ascending_text_order }), { low, middle, high })

		local result = ratings.find_stored_values({ requested_value_order = descending })
		eq({ result.count_items(), result.find_key_at(1), result.find_key_at(3), result.find_key_at(4), (result.find_index_of(low)) }, { 3, high, low, nil, 3 })
		-- The list follows later changes.
		local highest = ratings.add_stored_value(rating(hill, 9), "")
		finish(manager)
		eq({ result.count_items(), result.find_key_at(1) }, { 4, highest })
		ratings.delete_stored_value(highest, "")
		finish(manager)
		eq(result.count_items(), 3)
	end)
end

function T.replaces_deletes_and_undoes()
	with_store(function(manager)
		local ratings, history = repository_of(manager, rating_types.picture_rating_stored_type)
		local sea = picture(manager, "sea")
		local id = ratings.add_stored_value(rating(sea, 2, { rating_remark = "dull" }), "Rate picture")
		local object = manager.user_store.find_object(id)
		local function change_count() return #object.log() end
		local before = change_count()
		eq({ ratings.replace_stored_value(id, rating(sea, 2, { rating_remark = "dull" }), "Nothing new") }, { true })
		eq(change_count(), before)
		ratings.replace_stored_value(id, rating(sea, 4), "Change rating")
		local value = ratings.read_stored_value(id)
		eq({ value.star_count, value.rating_remark }, { 4, nil })
		history.undo_last_change()
		value = ratings.read_stored_value(id)
		eq({ value.star_count, value.rating_remark }, { 2, "dull" })
		eq({ ratings.delete_stored_value(id, "Delete rating") }, { true })
		eq(ratings.read_stored_value(id), nil)
		local is_complete, problem = ratings.replace_stored_value(id, rating(sea, 1), "")
		eq({ is_complete, problem.stored_value_problem_kind }, { true, "no such value" })
		local _, delete_problem = ratings.delete_stored_value(sea.id, "")
		eq(delete_problem.stored_value_problem_kind, "no such value")
		eq(sea.is_deleted(), false)
	end)
end

function T.data_that_does_not_fit_is_a_problem_and_stays()
	with_store(function(manager)
		local ratings = repository_of(manager, rating_types.picture_rating_stored_type)
		local store, sea = manager.user_store, picture(manager, "sea")
		local function broken(field, write)
			local id = ratings.add_stored_value(rating(sea, 2), "")
			local object = store.find_object(id)
			store.change({}, function() write(object, field) end)
			local value, problem = ratings.read_stored_value(id)
			eq(value, nil)
			return { problem.unreadable_stored_field_name, problem.stored_value_problem_kind }, object
		end
		local problem, object = broken("picture_rating.star_count", function(object, field) object.set(field, "many") end)
		eq(problem, { "picture_rating.star_count", "wrong kind of data" })
		eq(object.text("picture_rating.star_count"), "many")
		eq(broken("picture_rating.star_count", function(object, field) object.set(field, nil) end), { "picture_rating.star_count", "missing field" })
		eq(broken("picture_rating.remark", function(object, field) object.set(field, 5) end), { "picture_rating.remark", "wrong kind of data" })
		eq(broken("picture_rating.rated_picture", function(object, field) object.set(field, "sea") end), { "picture_rating.rated_picture", "wrong kind of data" })
		eq(broken("picture_rating.color_label", function(object, field) object.set(field, "pink") end), { "picture_rating.color_label", "unknown choice" })
		eq(broken("picture_rating.regions", function(object, field) object.set_structured_data(field, "none") end), { "picture_rating.regions", "wrong kind of data" })
		-- Written by a newer version with one more field: writing it again would lose that.
		eq(broken("picture_rating.regions", function(object, field) object.set_structured_data(field, { { ["rated_region.left"] = 1, ["rated_region.top"] = 1, ["rated_region.depth"] = 1 } }) end), { "rated_region.depth", "unknown field" })
	end)
end

function T.converts_values_of_an_earlier_type()
	with_store(function(manager, reopen)
		local ratings = repository_of(manager, rating_types.picture_rating_stored_type)
		local sea, hill = picture(manager, "sea"), picture(manager, "hill")
		local ids = {}
		for star_count = 1, 5 do ids[star_count] = ratings.add_stored_value(rating(star_count > 3 and hill or sea, star_count, { rating_remark = "n" .. star_count }), "") end
		finish(manager)
		local scores = repository_of(manager, score_type())
		-- Read converted before anything is indexed.
		eq(scores.read_stored_value(ids[2]).score_out_of_ten, 4)
		index_converted(manager, scores)
		local order = score_fields.score_out_of_ten.descending_number_order
		local own = scores.add_stored_value({ scored_picture = sea, score_out_of_ten = 7 }, "")
		eq(found(manager, scores, { required_value_conditions = { score_fields.score_out_of_ten.number_field_is_at_least(6) }, requested_value_order = order }), { ids[5], ids[4], own, ids[3] })
		eq(found(manager, scores, { required_reference_conditions = { score_fields.scored_picture.link_field_refers_to(hill) }, requested_value_order = order }), { ids[5], ids[4] })
		-- The earlier values stay as they were.
		local old = manager.user_store.find_object(ids[5])
		eq({ old.text("kind"), old.number("picture_rating.star_count"), #old.list_field_statements("picture_score.out_of_ten") }, { "picture_rating", 5, 1 })
		eq(old.list_field_statements("picture_score.out_of_ten")[1].author.program, "stored type conversion")

		-- An earlier version of the app writes: indexed again, also after a restart.
		ratings.replace_stored_value(ids[1], rating(sea, 5), "")
		index_converted(manager, scores)
		eq(found(manager, scores, { required_value_conditions = { score_fields.score_out_of_ten.number_field_equals(10) } }), { ids[1], ids[5] })
		ratings.replace_stored_value(ids[2], rating(sea, 5), "")
		local added_later = ratings.add_stored_value(rating(sea, 5), "")
		manager = reopen()
		ratings, scores = repository_of(manager, rating_types.picture_rating_stored_type), repository_of(manager, score_type())
		index_converted(manager, scores)
		eq(#found(manager, scores, { required_value_conditions = { score_fields.score_out_of_ten.number_field_equals(10) } }), 4)
		eq(scores.read_stored_value(added_later).score_out_of_ten, 10)

		-- The function changes: everything is indexed again.
		local changed_type = score_type()
		changed_type.conversion_source_hash = "changed"
		local conversion = changed_type.earlier_stored_type_conversions[1]
		local convert = conversion.decode_and_convert_stored_fields
		conversion.decode_and_convert_stored_fields = function(earlier_fields)
			local value, problem = convert(earlier_fields)
			if value then value.score_out_of_ten = value.score_out_of_ten - 1 end
			return value, problem
		end
		manager = reopen()
		local changed = repository_of(manager, changed_type)
		index_converted(manager, changed)
		eq(#found(manager, changed, { required_value_conditions = { score_fields.score_out_of_ten.number_field_equals(9) } }), 4)
		eq(#found(manager, changed, { required_value_conditions = { score_fields.score_out_of_ten.number_field_equals(10) } }), 0)
	end)
end

function T.writing_a_converted_value_stores_the_new_type()
	with_store(function(manager)
		local ratings, history = repository_of(manager, rating_types.picture_rating_stored_type)
		local sea = picture(manager, "sea")
		local id = ratings.add_stored_value(rating(sea, 4, { rating_remark = "good", rating_color_label = "blue" }), "")
		local scores, score_history = repository_of(manager, score_type())
		index_converted(manager, scores)
		eq({ scores.replace_stored_value(id, { scored_picture = sea, score_out_of_ten = 3 }, "Change score") }, { true })
		index_converted(manager, scores)
		local object = manager.user_store.find_object(id)
		eq({ object.text("kind"), object.number("picture_score.out_of_ten"), object.number("picture_rating.star_count"), object.text("picture_rating.remark"), object.text("picture_rating.color_label") }, { "picture_score", 3, nil, nil, nil })
		eq(scores.read_stored_value(id).score_out_of_ten, 3)
		-- The earlier type has no such value any more.
		eq(ratings.read_stored_value(id), nil)
	end)
end

return T
