-- The collections: the same tests for each impl of lua/files/collection.lua that needs no other program.
local neighbors = require("pdog_tests.neighbors")
local property = require("search.property")
local results = require("results")
local support = ...

-- make(world) -> { collection, again() -> another Collection of the same, by a program that knows nothing of this one, keeps: which it can have besides texts, leave(): what it needs is gone,
--   place: the folder that it's in, others(names): what the other program that this is made for says about a file: its properties as "NAME=VALUE" or "NAME" }
local IMPLS, CHECKS = {}, {}

local ODD, ODD_VALUE = "odd name (é)=<1>", "a \"b\" 'c' \\ and not (d) / é 100% #x"
local function text(name, value) return { discriminator = "text", name = name, text = value } end
local function namer()
	local count = 0
	return function()
		count = count + 1
		return "new " .. count
	end
end

function IMPLS.in_our_store(world)
	local path = world.directory().path .. "/things"
	local open = support.create_object_store_opener_for_world(world)
	local function start()
		local keeper, tools = support.open_store_shared_with_other_programs(world, open, path)
		return require("collections.store_collection")({ tools = tools, store = keeper.user_store, kind = "file", content_field = "content",
			tag_field = "tagged", tag_kind = "tag", fields = { artist = "text", [ODD] = "text", year = "number", at = "time", good = "yes or no", mood = "text", blue = "text" } })
	end
	return { collection = start(), again = start, keeps = { number = true, time = true, ["yes or no"] = true } }
end
local function disk(world)
	local own = world.directory()
	own.folder = world.folder(own.path)
	-- Not all of them are at the top.
	support.run(5, "mkdir", "-p", own.path .. "/below/further")
	return own
end
function IMPLS.of_a_disk(world)
	local own = disk(world)
	local function start() return require("collections.folder_collection")({ tools = world.tools, folder = world.folder(own.path), name_new_file = namer() }) end
	return { collection = start(), again = start, keeps = {}, place = own, leave = function() assert(support.run(5, "mv", own.path, own.path .. "-gone")) world.finally(function() support.run(5, "mv", own.path .. "-gone", own.path) end) end,
		others = function(name)
			local all = {}
			for i, one in ipairs(assert(support.files.list_extended_attributes(own.path .. "/" .. name))) do all[i] = one.name .. (one.text ~= "" and "=" .. one.text or "") end
			return all
		end }
end

local function add(world, own, content, properties) return world.value(function(told) return own.collection.add_file({ content = content, properties = properties }, told) end) end
local function find(world, collection, conditions) return world.value(function(told) return results.list_all_ignoring_data_losses(function(listed) return collection.find_items(conditions, listed) end, told) end) end
-- The contents of what is found, in the order of the alphabet.
local function contents(world, collection, query)
	local all = {}
	for i, one in ipairs(find(world, collection, query)) do all[i] = world.value(one.read) end
	table.sort(all)
	return table.concat(all, " ")
end
local function shown(properties)
	local all = {}
	for _, one in ipairs(properties) do
		all[#all + 1] = one.name .. "=" .. one.discriminator .. ":" .. tostring(one.text or one.number or one.unix_seconds or one.is_true)
	end
	table.sort(all)
	return table.concat(all, ", ")
end
local function properties(world, file) return shown(world.value(file.list_properties)) end
local function is(name, value) return { discriminator = "text is", name = name, text = value } end
local function tagged(value) return is("tag", value) end
local function has(name) return { discriminator = "has", name = name } end
local function no(condition) return { discriminator = "not", condition = condition } end
local function any(...) return { discriminator = "any of", conditions = { ... } } end
local function from_to(name, from, to) return { discriminator = "number from to", name = name, min_number = from, max_number = to } end
local RED, ANN = property.create_tag_property("red"), text("artist", "Ann")
local ALL = {}

function CHECKS.each_kind_of_query_finds_the_same(world, own, eq)
	local collection = own.collection
	eq(contents(world, collection, ALL), "")
	add(world, own, "one", { RED, ANN, property.create_tag_property("Blue sky") })
	add(world, own, "two", { RED, text("artist", "Bob Ann"), text("mood", "2014") })
	add(world, own, "three", { text(ODD, ODD_VALUE), text("artist", "ANN") })
	add(world, own, "four", {})
	local EXPECTED = {
		{ ALL, "four one three two" }, { { any() }, "" },
		{ { tagged("red") }, "one two" }, { { tagged("RED") }, "one two" }, { { has("tag") }, "one two" }, { { tagged("blue SKY") }, "one" }, { { tagged("blue") }, "" }, { { tagged("artist") }, "" },
		{ { has("artist") }, "one three two" }, { { has("nothing has this") }, "" }, { { has("Artist") }, "" },
		-- As whoever looks for it means it.
		{ { is("artist", "ann") }, "one three" }, { { is("artist", "Bob") }, "" }, { { is("nothing has this", "x") }, "" },
		{ { { discriminator = "text has", name = "artist", text = "B ANN" } }, "two" }, { { { discriminator = "text has", name = "tag", text = "sky" } }, "one" }, { property.conditions_from_search_text("ann"), "one three two" }, { property.conditions_from_search_text("ann sky"), "one" },
		{ { { discriminator = "text has", text = "ann" }, tagged("red"), no(has("mood")) }, "one" },
		{ { has(ODD) }, "three" }, { { is(ODD, ODD_VALUE) }, "three" }, { { is(ODD, "a") }, "" },
		{ { no(tagged("red")) }, "four three" }, { { no(is("artist", "ann")) }, "four two" }, { { no(has("nothing has this")) }, "four one three two" }, { { no(no(is("artist", "ann"))) }, "one three" },
		{ { tagged("red"), is("artist", "ann") }, "one" }, { { tagged("red"), tagged("blue sky") }, "one" }, { { tagged("red"), has(ODD) }, "" }, { { no(has("tag")), no(is("artist", "ann")) }, "four" },
		{ { any(tagged("blue sky"), is("artist", "bob ann")) }, "one two" }, { { any(no(has("tag")), is("artist", "bob ann")) }, "four three two" }, { { any(tagged("red")) }, "one two" },
		{ { any(tagged("red"), has(ODD)), no(is("artist", "bob ann")) }, "one three" },
		-- A text is no number, whatever it looks like. But a disk keeps nothing else, so there it can be meant as one.
		{ { from_to("mood", 1, 9999) }, own.place and "two" or "" }, { { is("mood", "2014") }, "two" }, { { from_to("artist") }, "" },
	}
	for i, one in ipairs(EXPECTED) do
		local found = contents(world, collection, one[1])
		if found ~= one[2] then error(("%d: “%s” instead of “%s”"):format(i, found, one[2])) end
	end
	-- A program that knows nothing of this one finds the same.
	local again = own.again()
	for i = 1, #EXPECTED, 4 do eq(contents(world, again, EXPECTED[i][1]), EXPECTED[i][2]) end
	local names = "," .. table.concat(world.value(collection.list_property_names), ",") .. ","
	for _, name in ipairs({ "tag", "artist", ODD, "mood" }) do assert(names:find("," .. name .. ",", 1, true), names) end
	assert(not names:find(",red,", 1, true), names)
end

function CHECKS.a_file_found_for_several_reasons_is_told_once(world, own, eq)
	local collection = own.collection
	local file = add(world, own, "one", { RED, ANN })
	local other = add(world, own, "two", { RED })
	local found = find(world, collection, { any(has("tag"), tagged("red"), has("artist"), no(has("mood"))) })
	eq(#found, 2)
	local by_tag, by_artist = find(world, collection, { tagged("red") }), find(world, collection, { has("artist") })
	eq(#by_tag, 2)
	eq(#by_artist, 1)
	eq(by_artist[1].is_same_as(file), true)
	eq(file.is_same_as(by_artist[1]), true)
	eq(by_artist[1].is_same_as(other), false)
	eq((by_tag[1].is_same_as(file) and 1 or 0) + (by_tag[2].is_same_as(file) and 1 or 0), 1)
	if own.place then
		-- One file at two places.
		support.run(5, "ln", own.place.path .. "/new 1", own.place.path .. "/below/further/same")
		eq(contents(world, collection, { tagged("red") }), "one two")
		eq(contents(world, own.again(), ALL), "one two")
	end
end

function CHECKS.taking_a_tag_away_leaves_the_file_and_deleting_it_does_not(world, own, eq)
	local collection = own.collection
	local file = add(world, own, "one", { RED })
	add(world, own, "two", { RED })
	world.value(function(told) return file.remove_property(RED, told) end)
	eq(contents(world, collection, { tagged("red") }), "two")
	eq(contents(world, collection, ALL), "one two")
	eq(contents(world, own.again(), { no(tagged("red")) }), "one")
	eq(world.value(file.read), "one")
	eq(properties(world, file), "")
	-- There's nothing to do, which isn't a failure.
	world.value(function(told) return file.remove_property(RED, told) end)
	world.value(function(told) return file.remove_property(text("nothing has this", "x"), told) end)
	world.value(function(told) return file.set_property(RED, told) end)
	eq(contents(world, collection, { tagged("red") }), "one two")
	world.value(file.delete_everywhere)
	eq(contents(world, collection, ALL), "two")
	eq(contents(world, own.again(), { tagged("red") }), "two")
	eq(world.ask(file.read).discriminator, "failed")
	eq(world.ask(function(told) return file.set_property(RED, told) end).discriminator, "failed")
	eq(world.ask(file.list_properties).discriminator, "failed")
	-- What comes to its place has nothing of it.
	eq(properties(world, add(world, own, "again", {})), "")
	if own.place then
		own.place.write("new 1", "somebody else's")
		eq(contents(world, collection, { tagged("red") }), "two")
	end
end

function CHECKS.values_are_kept_or_refused(world, own, eq)
	local collection = own.collection
	local VALUES = { { { discriminator = "number", name = "year", number = 2014.5 }, from_to("year", 2014.5, 2014.5), from_to("year", 2015) },
		{ { discriminator = "time", name = "at", unix_seconds = 1700000000 }, { discriminator = "time from before", name = "at", from_unix_seconds = 1700000000, before_unix_seconds = 1700000001 },
			{ discriminator = "time from before", name = "at", before_unix_seconds = 1700000000 } },
		{ { discriminator = "yes or no", name = "good", is_true = false }, { discriminator = "is so", name = "good", is_true = false }, { discriminator = "is so", name = "good", is_true = true } } }
	local file = add(world, own, "one", {})
	for _, one in ipairs(VALUES) do
		local this_property = one[1]
		local set = world.ask(function(told) return file.set_property(this_property, told) end)
		local added = world.ask(function(told) return collection.add_file({ content = this_property.name, properties = { this_property } }, told) end)
		if own.keeps[this_property.discriminator] then
			eq(set.discriminator, "done")
			eq(added.discriminator, "done")
			eq(#find(world, collection, { one[2] }), 2)
			eq(#find(world, collection, { has(this_property.name) }), 2)
			eq(#find(world, collection, { one[3] }), 0)
			eq(shown(world.value(added.value.list_properties)), shown({ this_property }))
		else
			for _, result in ipairs({ set, added }) do
				eq(result.discriminator, "failed")
				assert(result.error_message:find(this_property.discriminator, 1, true), result.error_message)
			end
			-- Nothing is half there.
			eq(contents(world, collection, ALL), "one")
		end
	end
	-- The only one with this name.
	world.value(function(told) return file.set_property(ANN, told) end)
	world.value(function(told) return file.set_property(text("artist", ODD_VALUE), told) end)
	eq(contents(world, collection, { is("artist", "Ann") }), "")
	eq(contents(world, collection, { is("artist", ODD_VALUE) }), "one")
	-- With another value it's another one.
	world.value(function(told) return file.remove_property(ANN, told) end)
	eq(contents(world, collection, { has("artist") }), "one")
	local twice = world.ask(function(told) return collection.add_file({ content = "twice", properties = { text("mood", "calm"), text("mood", "old") } }, told) end)
	eq(twice.discriminator, "failed")
	eq(contents(world, collection, { is("mood", "old") }), "")
	eq(contents(world, collection, { is("mood", "calm") }), "")
	world.value(function(told) return file.set_property(text("mood", "calm"), told) end)
	-- What is there already.
	world.value(function(told) return file.add_another_property(text("mood", "calm"), told) end)
	local another = world.ask(function(told) return file.add_another_property(text("mood", "new"), told) end)
	eq(another.discriminator, "failed")
	world.value(function(told) return file.set_property(text("mood", "newer"), told) end)
	world.value(function(told) return file.remove_property(text("artist", ODD_VALUE), told) end)
	eq(contents(world, collection, { is("mood", "newer"), no(is("mood", "calm")), no(is("mood", "new")), no(has("artist")) }), "one")
end

function CHECKS.a_file_can_have_several_tags(world, own, eq)
	local file = add(world, own, "one", { RED, property.create_tag_property("blue") })
	world.value(function(told) return file.add_another_property(property.create_tag_property("green"), told) end)
	world.value(function(told) return file.add_another_property(RED, told) end)
	world.value(function(told) return file.set_property(ANN, told) end)
	eq(properties(world, file), "artist=text:Ann, tag=text:blue, tag=text:green, tag=text:red")
	world.value(function(told) return file.remove_property(property.create_tag_property("blue"), told) end)
	eq(contents(world, own.collection, { tagged("green"), tagged("red") }), "one")
	eq(contents(world, own.collection, { tagged("blue") }), "")
	world.value(function(told) return file.set_property(property.create_tag_property("only"), told) end)
	eq(properties(world, file), "artist=text:Ann, tag=text:only")
end

function CHECKS.somebody_else_changes_it_in_between(world, own, eq)
	local collection, other = own.collection, own.again()
	local file = add(world, own, "one", { RED })
	local theirs = find(world, other, { tagged("red") })[1]
	world.value(function(told) return theirs.set_property(ANN, told) end)
	world.value(function(told) return theirs.remove_property(RED, told) end)
	eq(contents(world, collection, { tagged("red") }), "")
	eq(properties(world, file), "artist=text:Ann")
	-- Both are kept.
	world.value(function(told) return file.set_property(text("mood", "calm"), told) end)
	eq(properties(world, theirs), "artist=text:Ann, mood=text:calm")
	-- A File is of the content that it was told with, and one that somebody else replaced can't be replaced unseen. What was said about it stays.
	local now = world.value(function(told) return theirs.replace("somebody else's words", told) end)
	eq(theirs.is_same_as(now), true)
	eq(world.ask(function(told) return file.replace("mine", told) end).discriminator, "failed")
	eq(world.ask(function(told) return file.read_part({ from_byte = 0, byte_count = 3 }, told) end).discriminator, "failed")
	eq(contents(world, collection, { has("mood") }), "somebody else's words")
	eq(properties(world, now), "artist=text:Ann, mood=text:calm")
	-- And one that they deleted.
	world.value(now.delete_everywhere)
	eq(contents(world, collection, ALL), "")
	eq(world.ask(function(told) return file.set_property(RED, told) end).discriminator, "failed")
	eq(world.ask(function(told) return file.replace("mine", told) end).discriminator, "failed")
	eq(contents(world, collection, ALL), "")
end

function CHECKS.several_changes_at_once_are_all_kept(world, own, eq)
	local file = add(world, own, "one", {})
	local count, problem = 0, nil
	for _, one in ipairs({ RED, ANN, text("mood", "calm"), property.create_tag_property("blue") }) do
		file.add_another_property(one, function(result)
			count = count + 1
			if result.discriminator ~= "done" then problem = result.error_message or result.discriminator end
		end)
	end
	world.run(function() return count == 4 end)
	eq(problem, nil)
	eq(properties(world, file), "artist=text:Ann, mood=text:calm, tag=text:blue, tag=text:red")
end

function CHECKS.large_files_come_in_pieces(world, own, eq)
	local collection = own.collection
	local piece, count = ("0123456789abcdef"):rep(2 ^ 16), 11
	local writing = world.value(function(told) return collection.add_file_in_chunks({ RED }, told) end)
	for _ = 1, count do world.value(function(told) return writing.write(piece, told) end) end
	eq(contents(world, collection, { tagged("red") }), "")
	local file = world.value(writing.finish)
	eq(file.size_bytes, #piece * count)
	eq(properties(world, file), "tag=text:red")
	local found = find(world, collection, { tagged("red") })[1]
	eq(found.is_same_as(file), true)
	eq(found.size_bytes, #piece * count)
	eq(world.value(function(told) return found.read_part({ from_byte = #piece * 9 + 3, byte_count = 5 }, told) end), "34567")
	eq(world.value(function(told) return found.read_part({ from_byte = #piece * count - 2, byte_count = 5 }, told) end), "ef")
	eq(world.value(function(told) return found.read_part({ from_byte = #piece * count, byte_count = 5 }, told) end), "")
	local again = world.value(function(told) return found.replace_in_chunks({ size_bytes = nil }, told) end)
	for _ = 1, count - 1 do world.value(function(told) return again.write(piece, told) end) end
	local now = world.value(again.finish)
	eq(now.size_bytes, #piece * (count - 1))
	eq(properties(world, now), "tag=text:red")
	-- Given up, nothing has happened.
	local left = world.value(function(told) return collection.add_file_in_chunks({}, told) end)
	world.value(function(told) return left.write("half", told) end)
	world.value(left.cancel)
	eq(#find(world, collection, ALL), 1)
end

function CHECKS.what_is_gone_is_not_an_empty_answer(world, own, eq)
	local collection = own.collection
	local file = add(world, own, "one", { RED })
	-- Stopped at once, it's told all the same, and only once.
	local told, times = nil, 0
	collection.find_items({ tagged("red") }, function(result) told, times = result, times + 1 end).cancel()
	world.run(function() return told end)
	eq(contents(world, collection, { tagged("red") }), "one")
	eq(times, 1)
	if not own.leave then return end
	own.leave()
	for _, start in ipairs({ function(done) return collection.find_items({ tagged("red") }, done) end, function(done) return collection.find_items({}, done) end, function(done) return file.set_property(property.create_tag_property("blue"), done) end,
		file.list_properties, function(done) return collection.add_file({ content = "two", properties = {} }, done) end }) do
		local result = world.ask(start)
		assert(result.discriminator == "failed" or result.discriminator == "not now", result.discriminator)
	end
end

local tests = neighbors.each(support, IMPLS, CHECKS)

-- What other programs see of it, and what they say is seen here.
function CHECKS.others(world, own, eq)
	local file = add(world, own, "one", { RED, text("artist", ODD_VALUE), text(ODD, "x=y") })
	local seen = own.others("new 1")
	table.sort(seen)
	eq(table.concat(seen, "\n"), "artist=" .. ODD_VALUE .. "\n" .. ODD .. "=x=y\nxdg.tags=red")
	return file
end
local function only(name, of, check)
	tests[name] = neighbors.each(support, { [of] = IMPLS[of] }, { it = check })["it_" .. of]
end
only("on_a_disk_properties_are_extended_attributes", "of_a_disk", function(world, own, eq)
	local file = CHECKS.others(world, own, eq)
	own.place.write("below/further/deep", "deep")
	assert(support.files.set_extended_attribute(own.place.path .. "/below/further/deep", "xdg.tags", "a,b"))
	-- As Dolphin writes them.
	eq(contents(world, own.collection, { tagged("a"), tagged("b") }), "deep")
	eq(world.ask(function(told) return file.set_property(text("artist", ""), told) end).discriminator, "failed")
	-- More than a disk takes, which it says itself.
	eq(world.ask(function(told) return file.set_property(text("artist", ("x"):rep(70000)), told) end).discriminator, "failed")
	eq(properties(world, file):find("artist=text:a", 1, true) ~= nil, true)
end)
only("our_store_has_only_the_fields_that_it_was_told_of", "in_our_store", function(world, own, eq)
	local file = add(world, own, "one", {})
	for _, one in ipairs({ text("unknown", "x"), text("year", "2014"), { discriminator = "number", name = "artist", number = 1 }, property.create_tag_property("") }) do
		eq(world.ask(function(told) return file.set_property(one, told) end).discriminator, "failed")
		eq(world.ask(function(told) return own.collection.add_file({ content = "two", properties = { one } }, told) end).discriminator, "failed")
	end
	eq(contents(world, own.collection, ALL), "one")
end)

return tests
