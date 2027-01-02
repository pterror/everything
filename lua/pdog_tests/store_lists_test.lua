-- The lists of a store (object_store.store): what is searched and sorted in small pieces is right in the end, whatever is changed in between.
local support = ...
local stores = require("object_store.store")

local opened = support.load("store/opened.lua")
local options, open, finish, with_file, with_store, list_of, text_has, words, manga, standing_still, with_songs, titles, OCR = opened.options, opened.open, opened.finish, opened.with_file, opened.with_store, opened.list_of, opened.text_has, opened.words, opened.manga, opened.standing_still, opened.with_songs, opened.titles, opened.OCR
local eq, memory = support.eq, support.memory

local T = {}

-- Finding -----------------------------------------------------------------------------------------------------------------------

function T.a_list_stays_right_while_things_change()
	with_store(function(store, keeper)
		local songs = {}
		store.change({ "begin" }, function()
			for i = 1, 200 do
				songs[i] = store.get_named_object("song/" .. i)
				songs[i].set("kind", "song") songs[i].set("title", ("Song %03d"):format(i)) songs[i].set("seconds", 1000 - i)
			end
		end)
		local by_title, by_length = store.find_objects({ object_type = "song" }), store.find_objects({ object_type = "song", order = "seconds" })
		-- Never sorted by that, so by title until it is.
		eq(by_length.count_items(), 200) eq(by_length.find_key_at(1), songs[1].id) eq(by_length.is_complete(), false)
		finish(keeper)
		eq(by_length.is_complete(), true)
		eq(by_title.count_items(), 200) eq(by_title.find_key_at(1), songs[1].id) eq(by_length.find_key_at(1), songs[200].id) eq(by_title.find_key_at(201), nil) eq(by_title.find_key_at(0), nil)
		eq(by_title.find_index_of(songs[7].id), 7)
		store.change({ "x" }, function() songs[7].set("title", "a first one") songs[8].delete() songs[9].set("seconds", 1) end)
		eq(by_title.find_key_at(1), songs[7].id) eq(by_title.count_items(), 199) eq(by_length.find_key_at(1), songs[9].id)
		-- Where something was that is gone now, with the one that took its place.
		local at, there = by_title.find_index_of(songs[8].id)
		eq(there, false) eq(by_title.find_key_at(at), songs[9].id)
		store.change({ "x" }, function() for i = 1, 100 do songs[i].set("title", "z" .. i) end end)
		eq(by_title.find_key_at(1), songs[101].id) eq(by_title.count_items(), 199)
		eq(store.find_objects({ object_type = "song", conditions = text_has("Z10") }).count_items(), 2) eq(store.find_objects({ object_type = "none" }).count_items(), 0)
		eq(by_title.get_name(songs[101].id), "song 101")
	end)
end

function T.a_kind_first_sorted_by_another_field_is_in_every_list()
	with_store(function(store, keeper)
		-- The kind has a name, but nothing is of it.
		local one = store.create_object()
		store.change({ "x" }, function() one.set("kind", "page") one.set("size", 1) end)
		store.change({ "x" }, function() one.set("kind", "other") one.set("a", "song") end)
		store.change({ "x" }, function() one.set("kind", "song") one.set("kind", "other") end)
		eq(store.find_objects({ object_type = "song", order = "size" }).count_items(), 0)
		finish(keeper)
		store.change({ "x" }, function() one.set("kind", "song") end)
		eq(store.find_objects({ object_type = "song", order = "size" }).count_items(), 1) eq(store.find_objects({ object_type = "song" }).count_items(), 1) eq(store.find_objects({}).count_items(), 1)
	end)
end

-- What isn't done at once -----------------------------------------------------------------------------------------------------------

function T.a_list_grows_only_at_its_end()
	with_songs(function(store, keeper, songs)
		local list, before, growing = store.find_objects({ object_type = "song" }), "", 0
		while not list.is_complete() do
			local now = titles(store, list)
			eq(now:sub(1, #before), before)
			if now ~= before then growing = growing + 1 end
			before = now
			-- The last one isn't in it yet, and whether it will be isn't known.
			if list.count_items() < 60 then
				local index, is_there = list.find_index_of(songs[60].id)
				eq(index, nil) eq(is_there, false) eq(list.find_index_of("nothing"), nil)
			end
			keeper.process_pending_work(0)
		end
		eq(list.find_index_of(songs[60].id), 60) eq(list.find_index_of("nothing"), 1)
		assert(growing > 5)
		eq(select(2, titles(store, list)), 60)
	end)
end

-- Things of each kind are read ahead, so one that changes its kind can have been read as both.
function T.what_changes_its_kind_while_a_list_of_all_is_made_is_in_it_once()
	for ahead = 1, 6 do
		with_songs(function(store, keeper, songs)
			store.change({ "kinds" }, function() for i = 2, 60, 2 do songs[i].set("kind", "other") end end)
			local list, moved = store.find_objects({}), 0
			while not list.is_complete() do
				keeper.process_pending_work(0)
				local song = songs[list.count_items() + ahead]
				if song and not list.is_complete() then
					moved = moved + 1
					store.change({ "move" }, function() song.set("kind", song.text("kind") == "song" and "other" or "song") end)
				end
				titles(store, list)
			end
			assert(moved > 5)
			eq(select(2, titles(store, list)), 60)
		end)
	end
end

-- What a change asks a list isn't for the window that shows it, which has no reason to begin anew.
function T.a_list_that_a_long_change_asks_stays_as_it_is_for_others()
	with_songs(function(store, keeper)
		local list = store.find_objects({ object_type = "song" })
		while not list.is_complete() do keeper.process_pending_work(0) end
		local before = titles(store, list)
		standing_still(function()
			local first = store.find_object(list.find_key_at(1))
			eq(store.change({ "delete" }, function()
				first.delete()
				eq(list.count_items(), 59)
				for i = 1, 10 do store.create_object().set("title", "Other " .. i) end
			end), false)
			for _ = 1, 8 do
				keeper.process_pending_work(0)
				eq(list.is_complete(), true) eq(titles(store, list), before)
			end
			while keeper.get_pending_change_count() > 0 do keeper.process_pending_work(0) end
			while not list.is_complete() do keeper.process_pending_work(0) end
			eq(list.count_items(), 59)
		end)
	end)
end

-- Reads the list between the keeper's steps, as a window does that shows it.
local function run_store_work_until_list_is_complete(store, keeper, list)
	while not list.is_complete() do
		titles(store, list)
		keeper.process_pending_work(0)
	end
end

-- What was found already moves behind the place that was reached, and the other way around.
function T.what_changes_while_a_list_is_made_is_in_it_once()
	for reached = 1, 20 do
		with_songs(function(store, keeper, songs)
			local list = store.find_objects({ object_type = "song" })
			for _ = 1, reached do keeper.process_pending_work(0) end
			list.count_items()
			store.change({ "x" }, function() songs[1].set("title", "Song 99") songs[59].set("title", "Song 00") end)
			run_store_work_until_list_is_complete(store, keeper, list)
			local all, count = titles(store, list)
			eq(count, 60) eq(all:sub(1, 15), "Song 00,Song 02") eq(all:sub(-15), "Song 60,Song 99")
		end)
	end
end

function T.very_many_changes_while_a_list_is_made_leave_nothing_twice()
	for reached = 1, 20 do
		with_songs(function(store, keeper, songs)
			local list = store.find_objects({ object_type = "song" })
			list.count_items()
			finish(keeper)
			eq(list.count_items(), 60)
			-- So many that it's made anew, and the old one stays until then.
			store.change({ "x" }, function() for i = 1, 10 do songs[i].set("size", 1) end end)
			for _ = 1, reached do titles(store, list) keeper.process_pending_work(0) end
			store.change({ "x" }, function() for i = 1, 10 do songs[i].set("title", "Song 9" .. i % 10) songs[60 - i].set("title", "Song 0" .. i % 10) end end)
			run_store_work_until_list_is_complete(store, keeper, list)
			local all, count = titles(store, list)
			eq(count, 60) eq(all:sub(1, 15), "Song 00,Song 01") eq(all:sub(-15), "Song 98,Song 99")
		end)
	end
end

function T.the_past_is_right_whatever_changes_while_it_is_looked_up()
	for reached = 1, 60, 3 do
		with_songs(function(store, keeper, songs)
			store.change({ "x" }, function() for i = 1, 60, 5 do songs[i].set("title", "Other " .. i) end end)
			local list = store.at(1).find_objects({ object_type = "song" })
			for _ = 1, reached do list.count_items() keeper.process_pending_work(0) end
			store.change({ "x" }, function() for i = 2, 60, 3 do songs[i].set("title", "A " .. i) end end)
			finish(keeper)
			eq(list.is_complete(), true) eq(list.count_items(), 60)
			for i = 1, 60 do eq(list.find_key_at(i), songs[i].id) end
		end)
	end
end

function T.what_changes_while_things_are_sorted_is_sorted_as_well()
	for reached = 1, 40, 2 do
		with_songs(function(store, keeper, songs)
			local list = store.find_objects({ object_type = "song", order = "size" })
			eq(list.find_key_at(1), songs[1].id, "by title until then") eq(list.is_complete(), false)
			for _ = 1, reached do keeper.process_pending_work(0) end
			-- From behind the place that sorting has reached to before it, by its title.
			store.change({ "x" }, function() songs[60].set("title", "A") songs[1].set("title", "Z") songs[30].set("size", 0) end)
			finish(keeper)
			eq(list.is_complete(), true) eq(list.count_items(), 60) eq(list.find_key_at(1), songs[30].id) eq(list.find_key_at(2), songs[60].id) eq(list.find_key_at(60), songs[1].id)
		end)
	end
end

-- The first thing of a kind that was never sorted by this comes while a list is there, or is being made.
function T.a_new_kind_leaves_lists_sorted()
	for reached = 0, 30 do
		with_songs(function(store, keeper, songs)
			finish(keeper)
			local all = store.find_objects({ order = "size" })
			all.count_items()
			finish(keeper)
			eq(all.is_complete(), true) eq(all.find_key_at(1), songs[60].id)
			local some = store.find_objects({ order = "size", conditions = text_has("song") })
			some.count_items()
			for _ = 1, reached do keeper.process_pending_work(0) end
			local new = store.create_object()
			store.change({ "x" }, function() new.set("kind", "other") new.set("title", "A song") new.set("size", 70) end)
			-- 40 is the size of the last one, 99 that of the first.
			eq(all.is_complete(), true) eq(all.find_key_at(1), songs[60].id) eq(all.find_index_of(new.id), 32)
			while not some.is_complete() do keeper.process_pending_work(0) end
			eq(some.count_items(), 61) eq(some.find_key_at(1), songs[60].id) eq(some.find_index_of(new.id), 32) eq(some.find_key_at(61), songs[1].id)
		end)
	end
end

-- So many of them that the lists are made anew, which are by title until the new ones are sorted.
function T.a_list_by_a_field_that_nothing_has_yet_is_sorted_once_something_has()
	with_store(function(store, keeper)
		local first, second = store.create_object(), store.create_object()
		store.change({ "make" }, function()
			first.set("title", "a") second.set("title", "b")
		end)
		local list, told = store.find_objects({ order = "size" }), 0
		finish(keeper)
		eq(words(list_of(list)), words({ first.id, second.id })) eq(list.is_complete(), true)
		local changes = require("object_store.change_tracking")
		local reader = changes.create_change_reader(function() told = told + 1 end)
		changes.track_reads(reader, function() list_of(list) return true end)
		store.change({ "sizes" }, function()
			first.set("size", 2) second.set("size", 1)
		end)
		changes.track_reads(reader, function() list_of(list) return true end)
		told = 0
		finish(keeper)
		eq(list.is_complete(), true) eq(words(list_of(list)), words({ second.id, first.id }))
		assert(told > 0, "nobody was told that it's sorted now")
	end)
end

-- Both at once: it's sorted now, and something else was changed.
function T.a_list_of_the_past_is_sorted_though_things_changed_meanwhile()
	with_file(function(path)
		local keeper, other = open(path), open(path)
		local store = keeper.user_store
		local first, second = store.create_object(), store.create_object()
		store.change({ "make" }, function()
			first.set("title", "a") first.set("size", 2) second.set("title", "b") second.set("size", 1)
		end)
		local list = store.at(store.find_last_change_until(math.huge)).find_objects({ order = "size" })
		eq(list.count_items(), 2) eq(list.is_complete(), false)
		other.detect_external_changes()
		finish(other)
		other.user_store.change({ "more" }, function() other.user_store.create_object().set("title", "c") end)
		keeper.detect_external_changes()
		list.count_items()
		finish(keeper)
		eq(list.is_complete(), true) eq(words(list_of(list)), words({ second.id, first.id }))
		other.close()
		keeper.close()
	end)
end

function T.many_of_a_new_kind_are_sorted_before_a_list_is_done()
	for reached = 0, 40 do
		with_songs(function(store, keeper, songs)
			local all, some = store.find_objects({ order = "size" }), store.find_objects({ order = "size", conditions = text_has("song") })
			all.count_items()
			finish(keeper)
			all.count_items() some.count_items()
			for _ = 1, reached do keeper.process_pending_work(0) end
			store.change({ "x" }, function()
				for i = 1, 6 do
					local new = store.create_object()
					new.set("kind", "other") new.set("title", "Song " .. i) new.set("size", i)
				end
			end)
			for _, list in ipairs({ some, all, some }) do
				while not list.is_complete() do keeper.process_pending_work(0) end
				eq(list.count_items(), 66)
				for i = 1, 6 do eq(store.find_object(list.find_key_at(i)).number("size"), i) end
				eq(list.find_key_at(7), songs[60].id) eq(list.find_key_at(66), songs[1].id)
			end
		end)
	end
end

-- A search begins with the list of all, which is made anew by title in between, as much has changed since anybody looked at it.
function T.a_search_is_sorted_though_the_list_it_begins_with_is_not()
	for reached = 0, 40 do
		with_songs(function(store, keeper, songs)
			local all = store.find_objects({ order = "size" })
			all.count_items()
			finish(keeper)
			all.count_items()
			store.change({ "x" }, function() for i = 1, 6 do songs[i].set("size", i) end end)
			local some = store.find_objects({ order = "size", conditions = text_has("song") })
			some.count_items()
			for _ = 1, reached do keeper.process_pending_work(0) end
			store.change({ "x" }, function()
				local new = store.create_object()
				new.set("kind", "other") new.set("title", "Song") new.set("size", 0)
			end)
			while not some.is_complete() do keeper.process_pending_work(0) end
			local last = -1
			eq(some.count_items(), 61)
			for i = 1, 61 do
				local size = store.find_object(some.find_key_at(i)).number("size")
				assert(size >= last, "not sorted")
				last = size
			end
		end)
	end
end

-- Words ------------------------------------------------------------------------------------------------------------------------------

function T.words_are_found_in_any_language_and_in_the_middle()
	with_store(function(store, keeper)
		local things = {}
		local texts = { garden = "The Garden of Words", ecole = "L'École", sword = "剣の道", ringo = "リンゴ", street = "Hauptstraße", moscow = "Йошкар-Ола", one = "x" }
		store.change({ "begin" }, function() for name, text in pairs(texts) do things[name] = store.create_object() things[name].set("text", text) things[name].set("kind", "note") end end)
		local function found(words)
			local names = {}
			local list = store.find_objects({ conditions = text_has(words) })
			for i = 1, list.count_items() do for name, thing in pairs(things) do if thing.id == list.find_key_at(i) then names[#names + 1] = name end end end
			table.sort(names)
			return table.concat(names, " ")
		end
		-- At once, and as well after they are in the index.
		for _ = 1, 2 do
			for words, names in pairs({ arden = "garden", ["GARDEN of"] = "garden", ecole = "ecole", ["ÉCOLE"] = "ecole", ["剣"] = "sword", ["の道"] = "sword", ["剣道"] = "",
				["りんご"] = "ringo", ["ﾘﾝｺﾞ"] = "ringo", ["リンコ"] = "", strasse = "street", ["ошк"] = "moscow", ["ИОШ"] = "", o = "ecole garden", x = "one", ['"'] = "", [" garden "] = "garden", note = "",
				["*"] = "", ["\0"] = "ecole garden moscow one ringo street sword", ["a\0rden"] = "garden" }) do eq(found(words), names, words) end
			finish(keeper)
		end
		store.change({ "x" }, function() things.garden.set("text", "The Sea") things.sword.delete() end)
		for _ = 1, 2 do
			eq(found("garden"), "") eq(found("sea"), "garden") eq(found("剣"), "")
			finish(keeper)
		end
	end)
end

-- Over the ends of the pieces that a long text is cut into, and for more than two pieces share.
function T.words_are_found_anywhere_in_a_long_text()
	with_store(function(store, keeper)
		local parts = {}
		for i = 1, 9000 do parts[i] = (i % 3 == 0 and "時間" or "w") .. i end
		local text = table.concat(parts, " ")
		local book, other = store.create_object(), store.create_object()
		store.change({ "begin" }, function() book.set("text", text) other.set("text", table.concat(parts, " ", 1, 3000)) end)
		finish(keeper)
		local function count(words) return store.find_objects({ conditions = text_has(words) }).count_items() end
		for i = 1, 9000, 37 do eq(count(parts[i] .. " " .. (parts[i + 1] or "")) >= 1, true, i) end
		for at = 30000, 34000, 91 do
			local from = at
			while (text:byte(from) or 0) >= 128 and (text:byte(from) or 0) < 192 do from = from + 1 end
			local long = text:sub(from, from + 600):gsub("[\194-\244][\128-\191]*$", "")
			eq(count(long), 1, at) eq(count(long .. "?"), 0)
		end
		-- Shorter now: nothing of the old pieces is left.
		store.change({ "x" }, function() book.set("text", "short") end)
		finish(keeper)
		eq(count("w8000"), 0) eq(count("w1000"), 1) eq(count("short"), 1)
	end)
end

-- Not even the index of words is asked, so neither the answer nor the time it takes says anything about the rest.
function T.a_smaller_store_looks_for_words_only_in_itself()
	with_store(function(store, keeper)
		local page, _, mark, diary = manga(keeper)
		local ocr = keeper.create_program_store(OCR, page)
		finish(keeper)
		local StoreDatabase = require("object_store.store_database").StoreDatabase
		local PropertyIndex = getmetatable(require("search.property_index").create_property_index({}))
		local call_counts, originals = {}, {}
		for name, class in pairs({ create_condition_cursors = PropertyIndex, for_each_sorted_object = StoreDatabase, list_unindexed_objects = StoreDatabase }) do
			local original = assert(class[name], name)
			call_counts[name], originals[name] = 0, { class = class, method = original }
			class[name] = function(...) call_counts[name] = call_counts[name] + 1 return original(...) end
		end
		local ok, why = pcall(function()
			eq(ocr.find_objects({ conditions = text_has("chapter") }).count_items(), 1) eq(ocr.find_objects({ conditions = text_has("secret") }).count_items(), 0) eq(ocr.find_objects({ conditions = text_has("sword") }).count_items(), 0)
			eq(ocr.find_objects({ object_type = "part", order = "size" }).find_key_at(1), mark.id)
			for name, count in pairs(call_counts) do eq(count, 0, name) end
			eq(store.find_objects({ conditions = text_has("secret") }).find_key_at(1), diary.id)
			assert(call_counts.create_condition_cursors > 0)
		end)
		for name, one in pairs(originals) do one.class[name] = one.method end
		if not ok then error(why, 0) end
	end)
end

-- The wish for an order is written as well, and nobody is told of it by a change.
function T.a_list_is_sorted_though_another_process_wrote_when_it_was_asked_for()
	-- With a helper that never says anything, too: then another one has to sort, or this process once it's gone.
	for _, is_helped in ipairs({ false, true }) do
		with_file(function(path)
			local given, is_there = options(path), true
			if is_helped then
				given.store_worker = { notify_pending_work = function() end, sync = function() end, is_running = function() return is_there end, close = function() end }
			end
			local keeper, second = assert(stores.open(given)), open(path)
			local other = assert(require("object_store.sqlite_database").open_database(support.sqlite, path))
			local store, last = keeper.user_store, nil
			store.change({ "x" }, function()
				for i = 1, 5 do last = store.create_object() last.set("kind", "song") last.set("title", "Song " .. i) last.set("size", -i) end
			end)
			finish(second)
			local list = store.find_objects({ object_type = "song", order = "size" })
			other:run_transaction(function()
				eq(list.count_items(), 5)
				for _ = 1, 3 do eq(keeper.process_pending_work(1), 20) end
				eq(list.is_complete(), false)
			end)
			for _ = 1, 20 do
				keeper.process_pending_work(1)
				finish(second)
			end
			eq(list.is_complete(), true) eq(list.find_key_at(1), last.id) eq(keeper.process_pending_work(1), nil)
			-- And if who should sort is gone before it did.
			local again = store.find_objects({ object_type = "song", order = "title 2" })
			store.change({ "x" }, function() last.set("title 2", "a") end)
			eq(again.is_complete(), false)
			is_there = false
			finish(keeper)
			eq(again.is_complete(), true) eq(again.find_key_at(1), last.id)
			other:close() second.close() keeper.close()
		end)
	end
end

return T
