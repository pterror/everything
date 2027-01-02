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
	local ok, why = xpcall(function() f(manager, reopen, directory.path) end, support.traceback)
	manager.close()
	directory.remove()
	if not ok then error(why, 0) end
end

local logged_indexing_failures = {}
--: is(logged_indexing_failures, List(String))

local function indexer_of(manager, stored_type)
	local conversion_store = manager.create_program_store_that_never_waits_to_write({ program = object_store_repositories.STORED_TYPE_CONVERSION_PROGRAM_NAME, version = "" })
	return object_store_repositories.create_object_store_converted_stored_value_indexer(conversion_store, manager, stored_type, function(message) logged_indexing_failures[#logged_indexing_failures + 1] = message end)
end

-- -> the repository, its indexer, and the undo history that it writes in
local function repository_of(manager, stored_type, store)
	local indexer, value_history = indexer_of(manager, stored_type), (store or manager.user_store).get_undo_history("test")
	return object_store_repositories.create_object_store_repository(store or manager.user_store, value_history.change, indexer, stored_type), indexer, value_history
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

local function index_converted(manager, indexer)
	local calls = 0
	while indexer.index_converted_stored_values() do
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
		local ratings, _, history = repository_of(manager, rating_types.picture_rating_stored_type)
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
			return { problem.affected_stored_field_name, problem.stored_value_problem_kind }, object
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
		local scores, indexer = repository_of(manager, score_type())
		-- Read converted before anything is indexed.
		eq(scores.read_stored_value(ids[2]).score_out_of_ten, 4)
		local by_score = { requested_value_order = score_fields.score_out_of_ten.ascending_number_order }
		local list = scores.find_stored_values(by_score)
		finish(manager)
		eq({ list.count_items(), list.is_complete() }, { 5, false })
		index_converted(manager, indexer)
		local order = score_fields.score_out_of_ten.descending_number_order
		local own = scores.add_stored_value({ scored_picture = sea, score_out_of_ten = 7 }, "")
		index_converted(manager, indexer)
		eq(found(manager, scores, { required_value_conditions = { score_fields.score_out_of_ten.number_field_is_at_least(6) }, requested_value_order = order }), { ids[5], ids[4], own, ids[3] })
		eq(found(manager, scores, { required_reference_conditions = { score_fields.scored_picture.link_field_refers_to(hill) }, requested_value_order = order }), { ids[5], ids[4] })
		-- The earlier values stay as they were.
		local old = manager.user_store.find_object(ids[5])
		eq({ old.text("kind"), old.number("picture_rating.star_count"), #old.list_field_statements("picture_score.out_of_ten") }, { "picture_rating", 5, 1 })
		eq(old.list_field_statements("picture_score.out_of_ten")[1].author.program, "stored type conversion")

		-- An earlier version of the app writes: indexed again, also after a restart.
		eq(list.is_complete(), true)
		ratings.replace_stored_value(ids[1], rating(sea, 5), "")
		-- The list says so until the change has been looked at.
		eq(list.is_complete(), false)
		index_converted(manager, indexer)
		eq(found(manager, scores, { required_value_conditions = { score_fields.score_out_of_ten.number_field_equals(10) } }), { ids[1], ids[5] })
		ratings.replace_stored_value(ids[2], rating(sea, 5), "")
		local added_later = ratings.add_stored_value(rating(sea, 5), "")
		manager = reopen()
		ratings = repository_of(manager, rating_types.picture_rating_stored_type)
		scores, indexer = repository_of(manager, score_type())
		index_converted(manager, indexer)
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
		local changed, changed_indexer = repository_of(manager, changed_type)
		index_converted(manager, changed_indexer)
		eq(#found(manager, changed, { required_value_conditions = { score_fields.score_out_of_ten.number_field_equals(9) } }), 4)
		eq(#found(manager, changed, { required_value_conditions = { score_fields.score_out_of_ten.number_field_equals(10) } }), 0)
	end)
end

function T.writing_a_converted_value_stores_the_new_type()
	with_store(function(manager)
		local ratings = repository_of(manager, rating_types.picture_rating_stored_type)
		local sea = picture(manager, "sea")
		local id = ratings.add_stored_value(rating(sea, 4, { rating_remark = "good", rating_color_label = "blue" }), "")
		local scores, indexer = repository_of(manager, score_type())
		index_converted(manager, indexer)
		eq({ scores.replace_stored_value(id, { scored_picture = sea, score_out_of_ten = 3 }, "Change score") }, { true })
		index_converted(manager, indexer)
		local object = manager.user_store.find_object(id)
		eq({ object.text("kind"), object.number("picture_score.out_of_ten"), object.number("picture_rating.star_count"), object.text("picture_rating.remark"), object.text("picture_rating.color_label") }, { "picture_score", 3, nil, nil, nil })
		eq(scores.read_stored_value(id).score_out_of_ten, 3)
		-- The earlier type has no such value any more.
		eq(ratings.read_stored_value(id), nil)
	end)
end

function T.a_program_is_told_when_the_user_wrote_what_it_would_change()
	with_store(function(manager)
		local ratings = repository_of(manager, rating_types.picture_rating_stored_type)
		local program_store = manager.create_program_store({ program = "rater", version = "1" })
		local program_ratings = repository_of(manager, rating_types.picture_rating_stored_type, program_store)
		local sea = picture(manager, "sea")
		local program_sea = program_store.find_object(sea.id)
		local function refused(is_complete, problem)
			return { is_complete, problem and problem.stored_value_problem_kind, problem and problem.affected_stored_field_name }
		end

		local by_user = ratings.add_stored_value(rating(sea, 2), "")
		local object = manager.user_store.find_object(by_user)
		local before = #object.log()
		eq(refused(program_ratings.replace_stored_value(by_user, rating(program_sea, 5), "")), { true, "field written by the user", "picture_rating.star_count" })
		eq(refused(program_ratings.replace_stored_value(by_user, rating(program_sea, 2), "")), { true })
		eq(ratings.read_stored_value(by_user).star_count, 2)

		local by_program = program_ratings.add_stored_value(rating(program_sea, 1, { rating_remark = "first" }), "")
		eq(refused(program_ratings.replace_stored_value(by_program, rating(program_sea, 3, { rating_remark = "second" }), "")), { true })
		ratings.replace_stored_value(by_program, rating(sea, 4, { rating_remark = "second" }), "")
		-- Nothing is written, also not the field that the program could change.
		eq(refused(program_ratings.replace_stored_value(by_program, rating(program_sea, 5, { rating_remark = "third" }), "")), { true, "field written by the user", "picture_rating.star_count" })
		eq({ ratings.read_stored_value(by_program).star_count, ratings.read_stored_value(by_program).rating_remark }, { 4, "second" })
		eq(refused(program_ratings.replace_stored_value(by_program, rating(program_sea, 4, { rating_remark = "third" }), "")), { true })
		eq(ratings.read_stored_value(by_program).rating_remark, "third")
		eq(before <= #object.log(), true)

		-- An earlier value that the user wrote can't get the new type from a program.
		local program_scores = repository_of(manager, score_type(), program_store)
		eq(refused(program_scores.replace_stored_value(by_user, { scored_picture = program_sea, score_out_of_ten = 9 }, "")), { true, "field written by the user", "kind" })
		eq({ object.text("kind"), object.number("picture_score.out_of_ten") }, { "picture_rating" })

		-- The store lets a program delete what the user made, unless the user has said that it isn't deleted.
		eq(refused(program_ratings.delete_stored_value(by_user, "")), { true })
		eq(object.is_deleted(), true)
		manager.user_store.change({}, object.restore)
		local _, problem = program_ratings.delete_stored_value(by_user, "")
		eq(problem == nil, object.is_deleted())
		eq({ problem and problem.stored_value_problem_kind, object.is_deleted() }, { "field written by the user", false })
	end)
end

function T.indexing_converted_values_goes_on_after_writing_fails()
	with_store(function(manager, _, store_directory_path)
		local sea = picture(manager, "sea")
		repository_of(manager, rating_types.picture_rating_stored_type).add_stored_value(rating(sea, 2), "")
		finish(manager)
		-- The conversion runs inside the change that writes, so an error in it fails that change.
		local is_writing_failing = true
		local stored_type = earlier_stored_types.with_earlier_stored_type(score_types.picture_score_stored_type, rating_types.picture_rating_stored_type, function(old_value)
			if is_writing_failing then error("the disk is full", 0) end
			return picture_score.convert_picture_rating_to_score(old_value)
		end)
		local scores, indexer = repository_of(manager, stored_type)
		local list = scores.find_stored_values({ required_value_conditions = { score_fields.score_out_of_ten.number_field_is_at_least(1) } })
		logged_indexing_failures = {}
		-- Until something is left to do later than at once, or nothing.
		local function take_indexing_steps()
			for _ = 1, 100 do
				local delay_ms = indexer.index_converted_stored_values()
				if delay_ms ~= 0 then return delay_ms end
			end
			error("the conversion never ends")
		end
		-- A change that fails at once.
		eq({ take_indexing_steps(), take_indexing_steps() }, { 1000, 1000 })
		eq(#logged_indexing_failures, 1)
		assert(logged_indexing_failures[1]:find("the disk is full", 1, true), logged_indexing_failures[1])
		eq(list.is_complete(), false)
		-- A change that fails after it has waited for another process.
		local other = open(store_directory_path)
		other.user_store.change({}, function()
			other.user_store.create_object().set("title", "meanwhile")
			eq(indexer.index_converted_stored_values(), 20)
		end)
		other.close()
		finish(manager)
		eq(indexer.index_converted_stored_values(), 1000)
		is_writing_failing = false
		eq(take_indexing_steps(), nil)
		finish(manager)
		eq({ list.count_items(), list.is_complete() }, { 1, true })
		eq(#logged_indexing_failures, 1)
	end)
end

function T.lists_are_incomplete_until_values_of_an_earlier_type_are_indexed()
	with_store(function(manager, reopen)
		local ratings = repository_of(manager, rating_types.picture_rating_stored_type)
		local store, sea = manager.user_store, picture(manager, "sea")
		local count = 1500
		-- In one change, which is more than is read at once.
		local function write_ratings()
			local first = ratings.add_stored_value(rating(sea, 1), "")
			local fields_of_rating = rating_types.picture_rating_stored_type.encode_stored_value(rating(sea, 2))
			local is_complete = store.change({ "many" }, function()
				for _ = 2, count do
					local object = store.create_object()
					object.set("kind", "picture_rating")
					object.set_link("picture_rating.rated_picture", fields_of_rating["picture_rating.rated_picture"].stored_linked_object)
					object.set("picture_rating.star_count", 2)
					object.set("picture_rating.is_favorite", false)
					object.set_structured_data("picture_rating.regions", {})
				end
			end)
			if not is_complete then finish(manager) end
			return first
		end
		write_ratings()
		local query = { required_value_conditions = { score_fields.score_out_of_ten.number_field_is_at_least(1) } }
		local scores, indexer = repository_of(manager, score_type())
		local list = scores.find_stored_values(query)
		finish(manager)
		eq({ list.count_items(), list.is_complete() }, { 0, false })
		for _ = 1, 5 do indexer.index_converted_stored_values() end
		finish(manager)
		eq(list.is_complete(), false)
		-- Continues after a restart.
		manager = reopen()
		store = manager.user_store
		scores, indexer = repository_of(manager, score_type())
		list = scores.find_stored_values(query)
		eq(list.is_complete(), false)
		index_converted(manager, indexer)
		finish(manager)
		eq({ list.count_items(), list.is_complete() }, { count, true })
	end)
end

return T
