-- The store (object_store.store): what it keeps, who can do what with what they were handed, history and undo.
local support = ...
local packed = require("object_store.record_encoding")
local stores = require("object_store.store")

local opened = support.load("store/opened.lua")
local options, open, finish, with_file, with_store, refused, list_of, text_has, words, manga, standing_still, OCR = opened.options, opened.open, opened.finish, opened.with_file, opened.with_store, opened.refused, opened.list_of, opened.text_has, opened.words, opened.manga, opened.standing_still, opened.OCR
local eq, memory = support.eq, support.memory

local T = {}

-- What is kept --------------------------------------------------------------------------------------------------------------

function T.what_is_said_is_there_after_opening_again()
	with_file(function(path)
		local keeper = open(path)
		local store = keeper.user_store
		local one, other = store.create_object(), store.create_object()
		local long = ("Ünï 時間 "):rep(5000)
		store.change({ "begin" }, function()
			one.set("title", "One") one.set("size", 0.1) one.set("is_new", false) one.set("text", long) one.set("empty", "") one.set("none", nil)
			one.set_link("next", other)
			one.add_object_link("tags", other, "b")
		end)
		keeper.sync(function() end)
		keeper.close()
		keeper = open(path)
		one = assert(keeper.user_store.find_object(one.id))
		eq(one.text("title"), "One") eq(one.number("size"), 0.1) eq(one.flag("is_new"), false) eq(one.text("text"), long) eq(one.text("empty"), "")
		eq(one.text("none"), nil) eq(#one.list_field_statements("none"), 1) eq(#one.list_field_statements("nothing"), 0)
		eq(one.link("next").id, other.id) eq(one.links("tags")[1].id, other.id)
		-- Another type than expected is nothing, not an error.
		eq(one.number("title"), nil) eq(one.text("size"), nil) eq(one.link("title"), nil) eq(one.flag("next"), nil)
		eq(keeper.user_store.find_object(other.id), nil, "nothing was said about it")
		eq(keeper.user_store.get_named_object("song/1").id, keeper.user_store.get_named_object("song/1").id)
		assert(keeper.user_store.get_named_object("song/1").id ~= keeper.user_store.get_named_object("song/2").id)
		keeper.close()
	end)
end

function T.after_an_error_nothing_of_a_change_is_there()
	with_store(function(store)
		local one = store.create_object()
		store.change({ "begin" }, function() one.set("title", "Before") end)
		local songs = store.find_objects({ object_type = "song" })
		eq(songs.count_items(), 0)
		refused("no more", store.change, { "x" }, function()
			one.set("title", "After") one.set("kind", "song") one.set("new field", 1)
			store.create_object().set("title", "Another")
			eq(songs.count_items(), 1, "in the middle of it")
			error("no more", 0)
		end)
		eq(one.text("title"), "Before") eq(songs.count_items(), 0) eq(#store.log(), 1) eq(#one.list_past_values("new field"), 0)
		refused("outside of a change", one.set, "title", "x")
		refused("a change inside of a change", store.change, { "x" }, function() store.change({ "y" }, function() end) end)
		refused("isn't UTF-8", store.change, { "x" }, function() one.set("title", "\255") end)
		refused("not a number", store.change, { "x" }, function() one.set("title", 0 / 0) end)
		-- Nothing was written, so there is nothing to look up or to take back.
		store.change({ "x" }, function() one.set("title", "Before") end)
		eq(#store.log(), 1)
	end)
end

function T.a_program_never_writes_over_a_person()
	with_store(function(store, keeper)
		local page = manga(keeper)
		local ocr = keeper.create_program_store(OCR, page)
		local bubble = ocr.create_object()
		ocr.change({ "read" }, function() bubble.set("text", "the m00n is red") end)
		local mine = store.find_object(bubble.id)
		eq(mine.text("text"), "the m00n is red") eq(mine.link("of").id, page.id)
		store.change({ "correct" }, function() mine.set("text", "The moon is red") end)
		local newer = keeper.create_program_store({ program = "ocr", version = "1.3" }, page)
		newer.change({ "again" }, function() newer.find_object(bubble.id).set("text", "the moon is re0") end)
		eq(mine.text("text"), "The moon is red")
		local said = mine.list_field_statements("text")
		eq(#said, 2) eq(said[1].author.program, "") eq(said[2].value, "the moon is re0") eq(said[2].author.version, "1.3")
		store.change({ "never mind" }, function() mine.remove_own_statement("text") end)
		eq(mine.text("text"), "the moon is re0")
		store.change({ "there's no bubble" }, function() mine.set("text", nil) end)
		eq(mine.text("text"), nil)
	end)
end

-- Who can do what -------------------------------------------------------------------------------------------------------------

-- Everything that can be reached from what is handed out, by fields and by calling what only reads.
function T.what_is_handed_out_leads_no_further()
	with_store(function(store, keeper)
		local page, sword, mark, diary = manga(keeper)
		local ocr = keeper.create_program_store(OCR, page)
		local function only_functions(record, what)
			for key, value in pairs(record) do
				if type(value) ~= "function" and not (key == "id" and type(value) == "string") then error(what .. " has " .. key, 0) end
			end
			eq(getmetatable(record), nil)
		end
		only_functions(ocr, "a store") only_functions(ocr.find_object(page.id), "a thing") only_functions(ocr.find_object(page.id).create_snapshot(), "a look")
		only_functions(ocr.get_undo_history("x"), "undo") only_functions(ocr.at(1), "the past") only_functions(store, "the person's store")
		-- By the names that there are, so that renaming one doesn't turn this into a check of nothing.
		for name in pairs(keeper) do eq(ocr[name], nil, name) end
		local snapshot = ocr.find_object(page.id).create_snapshot()
		for _, name in ipairs({ "set", "delete", "list_past_values" }) do
			assert(page[name], "a stored object has no " .. name)
			eq(snapshot[name], nil, name)
		end
		-- Knowing an id or a name is not enough.
		eq(ocr.find_object(diary.id), nil) eq(ocr.find_object(sword.id), nil) eq(ocr.at(1).find_object(diary.id), nil)
		local song = store.get_named_object("song/1")
		store.change({ "x" }, function() song.set("title", "Song") end)
		assert(ocr.get_named_object("song/1").id ~= song.id)
		eq(ocr.get_named_object("song/1").text("title"), nil)
		-- What is found, listed and looked up is only from in here.
		eq(ocr.find_objects({}).count_items(), 2) eq(ocr.at(1).find_objects({}).count_items(), 2) eq(ocr.find_objects({ conditions = text_has("secret") }).count_items(), 0)
		for _, entry in ipairs(ocr.log()) do
			eq(entry.description, nil, "words of others")
			for _, id in ipairs(entry.list_changed_object_ids()) do assert(id == page.id or id == mark.id) end
		end
		eq(#page.log(), 1) eq(page.log()[1].description, "begin")
	end)
end

function T.a_smaller_store_shows_only_the_titles_of_what_it_links_to()
	with_store(function(store, keeper)
		local page, sword, mark, diary = manga(keeper)
		local ocr = keeper.create_program_store(OCR, page)
		local shown = ocr.find_object(mark.id).links("shows")[1]
		eq(shown.id, sword.id) eq(shown.text("title"), "Sword")
		for _, read in ipairs({ function() return shown.text("text") end, function() return shown.list_field_statements("text") end, function() return shown.list_past_values("text") end,
			function() return shown.create_snapshot().text("text") end, function() return shown.at(1).text("text") end, function() return shown.list_child_objects() end,
			function() return shown.log() end, function() return shown.links("tags") end, function() return shown.describe_value_before("text") end }) do
			refused("only the title of this can be read here", read)
		end
		refused("this isn't in here", ocr.create_limited_store, shown)
		for _, change in ipairs({ function() shown.set("title", "mine") end, function() shown.delete() end, function() shown.remove_own_statement("title") end,
			function() shown.restore_state(0) end, function() shown.set_link("of", ocr.find_object(page.id)) end, function() shown.add_object_link("tags", shown, "a") end }) do
			pcall(ocr.change, { "x" }, change)
		end
		refused("this can't be changed here", ocr.change, { "x" }, function() shown.restore_state(0) end)
		eq(#sword.log(), 1, "nobody changed it")
		-- The page itself leads to its entries.
		eq(page.list_child_objects()[1].links("shows")[1].text("text"), "about the sword")
		eq(diary.text("text"), "secret")
	end)
end

function T.nobody_speaks_as_somebody_else()
	with_store(function(store, keeper)
		local page, _, mark = manga(keeper)
		refused("a program needs a name", keeper.create_program_store, { program = "", version = "" }, page)
		local author = { program = "ocr", version = "1" }
		local ocr = keeper.create_program_store(author, page)
		-- Neither afterwards, nor in what is made from it.
		author.program = ""
		local inner = ocr.create_limited_store(ocr.find_object(mark.id))
		inner.change({ "x" }, function() inner.find_object(mark.id).set("title", "mine") end)
		eq(mark.list_field_statements("title")[1].author.program, "ocr")
		refused("this change belongs to a different author", store.change, { "x" }, function() ocr.find_object(page.id).set("title", "forged") end)
		refused("this change belongs to a different author", ocr.change, { "x" }, function() page.set("title", "forged") end)
		eq(page.text("title"), "Chapter 3")
		-- Its undo is its own, whatever it calls it.
		store.get_undo_history("page").change({ "rename" }, function() page.set("title", "Chapter 4") end)
		eq(ocr.get_undo_history("page").describe_next_steps(), nil) eq(#ocr.get_undo_history("page").undo_last_change().changed_object_ids, 0) eq(#ocr.find_object(page.id).get_undo_history("page").undo_last_change().changed_object_ids, 0)
		eq(page.text("title"), "Chapter 4")
	end)
end

-- Anybody can make a table that looks like a thing or a word, or change one.
function T.what_was_not_handed_out_opens_nothing()
	with_store(function(store, keeper)
		local page, sword, _, diary = manga(keeper)
		local ocr = keeper.create_program_store(OCR, page)
		local here = ocr.find_object(page.id)
		local copy = {}
		for key, value in pairs(here) do copy[key] = value end
		copy.id = diary.id
		local everything = keeper.create_program_store({ program = "reader", version = "1" })
		-- A program that is handed one thing, not the store.
		local only = everything.find_object(page.id)
		local forged = {}
		for key, value in pairs(only) do forged[key] = value end
		forged.id = diary.id
		refused("this is no thing of this store", ocr.change, { "x" }, function() here.set_link("next", copy) end)
		refused("this is no thing of this store", ocr.create_limited_store, copy)
		refused("this is no thing of this store", keeper.create_program_store, OCR, copy)
		refused("this is no thing of this store", only.change, { "x" }, function() only.set_link("next", forged) end)
		refused("this is no thing of this store", only.change, { "x" }, function() only.add_object_link("next", { id = diary.id }, "a") end)
		-- Changing the id of a real one doesn't make it another.
		only.id = diary.id
		only.change({ "x" }, function() only.set_link("next", only) end)
		eq(only.link("next").id, page.id)
		-- One that shows only its title doesn't become more by linking to it from a thing that shows all.
		local title_only = keeper.create_program_store({ program = "reader", version = "1" }, page).parts and nil or ocr.find_object(page.id).list_child_objects()[1].links("shows")[1]
		eq(title_only.id, sword.id)
		refused("of another store", only.change, { "x" }, function() only.set_link("next", title_only) end)
		-- Words.
		refused("words come from", only.change, { { object_id = diary.id, referenced_field = "text", is_after_change = true } }, function() only.set("a", 1) end)
		local word = only.describe_value_after("a")
		word.thing, word.field = diary.id, "text"
		only.change({ "this: ", word }, function() only.set("a", 2) end)
		eq(only.log()[1].description, "this: 2")
	end)
end

function T.lists_and_words_say_nothing_about_what_is_outside()
	with_store(function(store, keeper)
		local page, sword, mark = manga(keeper)
		local ocr = keeper.create_program_store(OCR, page)
		-- What a link leads to is known by its id.
		local by_text = ocr.find_objects({ order = "text" })
		eq(by_text.get_name(sword.id), "") eq(select(2, by_text.find_index_of(sword.id)), false)
		-- Where it would be in the list would tell what it says.
		ocr.change({ "x" }, function() for _, text in ipairs({ "a", "b" }) do ocr.create_object().set("text", text) end end)
		local place = by_text.find_index_of(sword.id)
		store.change({ "x" }, function() sword.set("text", "zzz") end)
		eq(by_text.find_index_of(sword.id), place)
		eq(ocr.find_objects({ links = { shows = sword.id } }).count_items(), 1, "its own mark")
		-- A word from before there was anything to hide.
		local later = store.create_object()
		store.change({ "x" }, function() mark.set_link("next", later) end)
		local word = ocr.find_object(mark.id).link("next").describe_value_after("text")
		store.change({ "x" }, function() later.set("text", "hidden") end)
		pcall(ocr.change, { "it says ", word }, function() ocr.find_object(page.id).set("a", 1) end)
		for _, entry in ipairs(ocr.log()) do assert(not (entry.description or ""):find("hidden", 1, true), entry.description) end
	end)
end

function T.nothing_leaves_or_enters_a_smaller_store()
	with_store(function(store, keeper)
		local page, sword, mark, diary = manga(keeper)
		local ocr = keeper.create_program_store(OCR, page)
		local mine, here = ocr.create_object(), ocr.find_object(mark.id)
		ocr.change({ "x" }, function() mine.set("text", "x") end)
		local shown = here.links("shows")[1]
		for _, change in ipairs({ function() mine.set_link("of", shown) end, function() mine.set_link("of", nil) end, function() mine.remove_own_statement("of") end,
			function() here.set_link("of", shown) end, function() ocr.find_object(page.id).set_link("of", mine) end, function() mine.set("of", "x") end,
			function() mine.add_object_link("of", here, "a") end }) do
			refused("can't be moved out of here", ocr.change, { "x" }, change)
		end
		ocr.change({ "from one part to another" }, function() mine.set_link("of", here) end)
		eq(store.find_object(mine.id).link("of").id, mark.id)
		-- Something that is only linked to until now isn't free for whoever comes first.
		local later = store.create_object()
		store.change({ "x" }, function() mark.set_link("next", later) end)
		refused("this can't be changed here", ocr.change, { "x" }, function() here.link("next").set("text", "mine") end)
		-- Moved away by the person, it can't be reached any more, not by undo either.
		local doing = ocr.get_undo_history("x")
		doing.change({ "y" }, function() mine.set("text", "y") end)
		store.change({ "move" }, function() store.find_object(mine.id).set_link("of", diary) end)
		eq(ocr.find_object(mine.id), nil)
		refused("only the title", mine.text, "text")
		local back = doing.undo_last_change()
		eq(#back.changed_object_ids, 0) eq(back.unreverted_fields[1].id, mine.id) eq(back.unreverted_fields[1].unreverted_reason, "moved_out") eq(store.find_object(mine.id).text("text"), "y")
		eq(sword.text("text"), "about the sword")
	end)
end

function T.things_on_each_other_in_a_circle_end_nowhere()
	with_store(function(store, keeper)
		local page = manga(keeper)
		local ocr = keeper.create_program_store(OCR, page)
		local one, other = ocr.create_object(), ocr.create_object()
		ocr.change({ "x" }, function() one.set("text", "one") other.set("text", "other") other.set_link("of", one) end)
		ocr.change({ "x" }, function() one.set_link("of", other) end)
		-- They are on no page any more, and nothing waits for an end.
		eq(ocr.find_object(one.id), nil) eq(ocr.find_objects({}).count_items(), 2) eq(#page.list_child_objects(), 1) eq(#ocr.log(), 1)
		eq(store.find_object(one.id).list_child_objects()[1].id, other.id) eq(store.find_objects({}).count_items(), 6)
		store.change({ "x" }, function() store.find_object(one.id).set_link("of", page) end)
		eq(ocr.find_object(other.id).text("text"), "other") eq(ocr.find_objects({}).count_items(), 4)
		-- The page itself in a circle with its part.
		store.change({ "x" }, function() page.set_link("of", store.find_object(other.id)) end)
		eq(ocr.find_objects({}).count_items(), 4) eq(ocr.find_object(page.id).text("title"), "Chapter 3")
	end)
end

-- Undo and history --------------------------------------------------------------------------------------------------------------

function T.undo_leaves_what_others_wrote_since()
	with_store(function(store, keeper)
		local page = manga(keeper)
		local doing = store.get_undo_history("page")
		doing.change({ "rename “", page.describe_value_before("title"), "” to “", page.describe_value_after("title"), "”" }, function() page.set("title", "Mine") page.set("number", 8) end)
		eq(doing.describe_next_steps(), "rename “Chapter 3” to “Mine”")
		local ocr = keeper.create_program_store(OCR, page)
		ocr.change({ "x" }, function() ocr.find_object(page.id).set("title", "Its own") end)
		store.change({ "elsewhere" }, function() page.set("title", "Theirs") end)
		local back = doing.undo_last_change()
		eq(words(back.changed_object_ids), page.id) eq(#back.unreverted_fields, 1) eq(back.unreverted_fields[1].id, page.id) eq(back.unreverted_fields[1].field, "title") eq(back.unreverted_fields[1].unreverted_reason, "changed")
		eq(page.text("title"), "Theirs") eq(page.number("number"), 7) eq(#page.list_field_statements("title"), 2)
		eq(doing.describe_next_steps(), nil) eq(select(2, doing.describe_next_steps()), "rename “Chapter 3” to “Mine”")
		eq(page.log()[1].description, "take back: rename “Chapter 3” to “Mine”")
		doing.redo_last_change()
		eq(page.number("number"), 8) eq(page.text("title"), "Theirs")
		doing.undo_last_change()
		-- Something else done after going back: there's no way forth any more.
		doing.change({ "number" }, function() page.set("number", 9) end)
		eq(doing.describe_next_steps(), "number") eq(select(2, doing.describe_next_steps()), nil)
		eq(#doing.redo_last_change().changed_object_ids, 0) eq(page.number("number"), 9)
	end)
end

-- Two windows delete the same song: whoever takes theirs back doesn't speak for the other.
function T.undo_takes_back_only_ones_own_word()
	with_store(function(store)
		local song, part = store.create_object(), store.create_object()
		store.change({ "x" }, function() song.set("title", "One") part.set("title", "Line") part.set_link("of", song) end)
		local one, other = store.get_undo_history("one"), store.get_undo_history("other")
		local function delete() song.delete() end
		one.change({ "delete" }, delete) other.change({ "delete" }, delete)
		local back = one.undo_last_change()
		eq(#back.changed_object_ids, 0) eq(#back.unreverted_fields, 2) eq(back.unreverted_fields[1].unreverted_reason, "deleted") eq(back.unreverted_fields[1].field, "gone") eq(back.undo_change_number, nil)
		eq(song.is_deleted(), true)
		-- Nobody else stands behind it now.
		back = other.undo_last_change()
		eq(#store.log(), 4) eq(back.undo_change_number, 4)
		eq(#back.changed_object_ids, 0) eq(back.unreverted_fields[1].unreverted_reason, "same_value_by_others") eq(song.is_deleted(), true)

		-- The other way round: whoever comes back to what somebody else said leaves it to them.
		song.change({ "x" }, function() song.restore() end)
		eq(song.is_deleted(), false) eq(part.is_deleted(), false)
		one.change({ "delete" }, delete) other.change({ "delete" }, delete)
		eq(other.undo_last_change().unreverted_fields[1].unreverted_reason, "same_value_by_others") eq(#one.undo_last_change().changed_object_ids, 2) eq(song.is_deleted(), false) eq(part.is_deleted(), false)
		-- And again, in the order in which it was done.
		eq(#one.redo_last_change().changed_object_ids, 2) eq(song.is_deleted(), true)
		eq(#other.redo_last_change().changed_object_ids, 0) eq(#one.undo_last_change().changed_object_ids, 0) eq(song.is_deleted(), true)
		-- What went at once comes back at once, however often it was said.
		song.change({ "x" }, function() song.restore() end)
		eq(song.is_deleted(), false) eq(part.is_deleted(), false)
	end)
end

function T.undo_that_takes_back_nothing_is_no_change()
	with_store(function(store)
		local song, doing = store.create_object(), store.get_undo_history("a window")
		doing.change({ "bring in" }, function() song.set("title", "One") song.set("kind", "song") end)
		doing.change({ "rename" }, function() song.set("title", "Two") end)
		store.change({ "delete" }, function() song.delete() end)
		local before = #store.log()
		local back = doing.undo_last_change()
		eq(#back.changed_object_ids, 0) eq(#back.unreverted_fields, 1) eq(back.unreverted_fields[1].id, song.id) eq(back.unreverted_fields[1].field, "title") eq(back.unreverted_fields[1].unreverted_reason, "deleted") eq(back.undo_change_number, nil)
		eq(#store.log(), before) eq(song.text("title"), "Two")
		-- There's nothing to do again, and the next step is about what was done before that.
		local says, again = doing.describe_next_steps()
		eq(says, "bring in") eq(again, nil)
		eq(#doing.redo_last_change().changed_object_ids, 0) eq(#store.log(), before)
		store.change({ "x" }, function() song.restore() end)
		eq(song.text("title"), "Two") eq(song.is_deleted(), false)

		-- Somebody else did the same already.
		doing.change({ "rename" }, function() song.set("title", "Three") end)
		store.change({ "x" }, function() song.set("title", "Two") end)
		back = doing.undo_last_change()
		eq(back.unreverted_fields[1].unreverted_reason, "already_reverted") eq(back.undo_change_number, nil)
		-- Nothing at all was done.
		back = store.get_undo_history("nobody").undo_last_change()
		eq(#back.changed_object_ids + #back.unreverted_fields, 0) eq(back.undo_change_number, nil)
	end)
end

-- Undoing what made a page: nothing may be left on something that isn't there.
function T.undo_of_a_page_takes_what_programs_put_on_it_along()
	with_store(function(store, keeper)
		local page, mark, doing = store.create_object(), store.create_object(), store.get_undo_history("a window")
		doing.change({ "new page" }, function() page.set("kind", "page") page.set("title", "One") mark.set("kind", "part") mark.set_link("of", page) end)
		local ocr = keeper.create_program_store(OCR, page)
		local line, note = ocr.create_object(), ocr.create_object()
		ocr.change({ "read" }, function() line.set("text", "a line") note.set("text", "on the mark") note.set_link("of", ocr.find_object(mark.id)) end)
		local all = store.find_objects({})
		eq(all.count_items(), 4)
		local back = doing.undo_last_change()
		eq(#back.changed_object_ids, 4) eq(#back.unreverted_fields, 0) eq(all.count_items(), 0) eq(page.is_deleted(), true) eq(store.find_object(note.id).is_deleted(), true)
		refused("is deleted", ocr.change, { "x" }, function() ocr.create_object().set("text", "late") end)
		eq(#doing.redo_last_change().changed_object_ids, 4) eq(all.count_items(), 4) eq(#page.list_child_objects(), 2) eq(page.text("title"), "One")

		-- A person has written on it since: then it's no longer only this change that it's there for.
		store.change({ "correct" }, function() store.find_object(line.id).set("text", "a better line") end)
		back = doing.undo_last_change()
		eq(#back.changed_object_ids, 0) eq(back.unreverted_fields[1].unreverted_reason, "changed") eq(back.undo_change_number, nil) eq(all.count_items(), 4)

		-- With nothing else on it, nothing of it stays, and nothing can be put there from then on.
		local other = store.create_object()
		doing.change({ "new page" }, function() other.set("title", "Two") end)
		local late = keeper.create_program_store(OCR, other)
		eq(#doing.undo_last_change().changed_object_ids, 1) eq(other.is_deleted(), false) eq(all.count_items(), 4)
		refused("is deleted", late.change, { "x" }, function() late.create_object().set("text", "late") end)
		refused("is deleted", store.change, { "x" }, function() mark.set_link("of", other) end)
		eq(#doing.redo_last_change().changed_object_ids, 1) eq(other.text("title"), "Two")
	end)
end

-- What was on something comes back only with it.
function T.undo_puts_nothing_on_what_is_deleted()
	with_store(function(store)
		local page, line, doing = store.create_object(), store.create_object(), store.get_undo_history("a window")
		store.change({ "x" }, function() page.set("title", "One") line.set("text", "a line") line.set_link("of", page) end)
		doing.change({ "delete" }, function() line.delete() end)
		store.change({ "x" }, function() page.delete() end)
		eq(doing.undo_last_change().unreverted_fields[1].unreverted_reason, "deleted") eq(line.is_deleted(), true)
		store.change({ "x" }, function() page.restore() line.restore() end)
		eq(line.is_deleted(), false)
		local other = store.create_object()
		doing.change({ "move" }, function() other.set("title", "Two") line.set_link("of", other) end)
		store.change({ "x" }, function() page.delete() end)
		local back = doing.undo_last_change()
		eq(line.link("of").id, other.id) eq(#back.changed_object_ids, 0) eq(other.is_deleted(), false)
		-- The line can't go back, so what it's on can't go either.
		eq(back.unreverted_fields[1].field .. " " .. back.unreverted_fields[1].unreverted_reason, "title changed") eq(back.unreverted_fields[2].field .. " " .. back.unreverted_fields[2].unreverted_reason, "of deleted")
	end)
end

function T.a_list_gives_all_its_ids_at_once()
	with_store(function(store, keeper)
		store.change({ "x" }, function()
			for i = 1, 200 do
				local new = store.create_object()
				new.set("kind", i % 50 == 0 and "rare" or "song") new.set("title", "Song " .. i * 7919 % 211)
			end
		end)
		finish(keeper)
		for _, query in ipairs({ { object_type = "song" }, { object_type = "rare" }, { conditions = text_has("song 1") }, { conditions = text_has("nothing") }, {} }) do
			local list = store.find_objects(query)
			local ids = list.ids()
			eq(#ids, list.count_items())
			for i, id in ipairs(ids) do eq(id, list.find_key_at(i)) end
		end
	end)
end

-- Changes that take long ----------------------------------------------------------------------------------------------------------

function T.a_change_that_takes_long_is_seen_as_a_whole()
	with_store(function(store, keeper, path)
		local second = open(path)
		local songs = {}
		store.change({ "x" }, function() for i = 1, 40 do songs[i] = store.create_object() songs[i].set("kind", "song") songs[i].set("title", "Song") end end)
		finish(keeper)
		local list, theirs, doing = store.find_objects({ object_type = "song" }), second.user_store.find_objects({ object_type = "song" }), store.get_undo_history("a window")
		second.detect_external_changes()
		eq(list.count_items(), 40) eq(theirs.count_items(), 40)
		standing_still(function()
			local order, count = {}, nil
			local function ended(name) return function(why) order[#order + 1] = why or name end end
			eq(doing.change({ "delete all" }, function()
				-- Whoever writes sees what they wrote, in a list that others look at as well.
				for i, song in ipairs(songs) do
					song.delete()
					if i == 2 then eq(list.count_items(), 38) end
				end
				count = list.count_items()
			end, ended("all")), false)
			-- What is done meanwhile comes after it, and finds what it left.
			eq(store.change({ "rename" }, function() songs[1].set("title", songs[1].is_deleted() and "deleted" or "there") end, ended("rename")), false)
			eq(doing.undo_last_change(function(why, back) order[#order + 1] = why or "back " .. #back.changed_object_ids end), nil)
			local last = 0
			for _ = 1, 20 do
				keeper.process_pending_work(0)
				local waiting, wrote = keeper.get_pending_change_count()
				eq(waiting, 3) assert(wrote and wrote >= last, "it doesn't say how far it is")
				last = wrote
				eq(list.count_items(), 40) eq(songs[1].is_deleted(), false) eq(#store.log(), 1) eq(doing.describe_next_steps(), nil)
				second.detect_external_changes() eq(theirs.count_items(), 40)
				eq(keeper.sync(function() end), false)
			end
			assert(last > 5)
			-- Others have to wait with what they write.
			eq(second.user_store.change({ "x" }, function() second.user_store.find_object(songs[2].id).set("title", "Theirs") end, ended("theirs")), false)
			local is_seen, of = false, nil
			while keeper.get_pending_change_count() > 0 do
				keeper.process_pending_work(0)
				if order[1] and not order[2] then is_seen = is_seen or list.count_items() == 0 end
				if order[2] then of = select(3, keeper.get_pending_change_count()) or of end
			end
			eq(count, 0) eq(is_seen, true) eq(of, 40)
			while second.get_pending_change_count() > 0 do second.process_pending_work(0) end
			eq(words(order), "all rename back 40 theirs")
		end)
		keeper.detect_external_changes()
		eq(list.count_items(), 40) eq(songs[1].text("title"), "deleted") eq(songs[2].text("title"), "Theirs")
		eq(#store.log(), 5) eq(store.log()[4].description, "delete all") eq(select(2, doing.describe_next_steps()), "delete all")
		second.close()
	end)
end

function T.a_change_finds_the_parts_that_it_has_just_put_on_something()
	with_store(function(store)
		local page, part, other = store.create_object(), store.create_object(), store.create_object()
		store.change({ "x" }, function()
			page.set("kind", "page") part.set("title", "Part") other.set("title", "Other")
			part.set_link("of", page)
			eq(#page.list_child_objects(), 1)
			other.set_link("of", page)
			page.delete()
		end)
		eq(part.is_deleted(), true) eq(other.is_deleted(), true)
	end)
end

function T.nothing_of_a_long_change_stays_if_it_fails_or_the_program_ends()
	with_store(function(store, keeper, path)
		local song = store.create_object()
		store.change({ "x" }, function() song.set("title", "One") end)
		standing_still(function()
			local why
			eq(store.change({ "wrong" }, function()
				for i = 1, 20 do store.create_object().set("title", "New " .. i) end
				song.set("title", "Two")
				error("no more", 0)
			end, function(reason) why = reason end), false)
			while keeper.get_pending_change_count() > 0 do
				eq(store.find_objects({}).count_items(), 1)
				keeper.process_pending_work(0)
			end
			eq(why, "no more") eq(song.text("title"), "One") eq(store.find_objects({}).count_items(), 1) eq(#store.log(), 1)
			-- Somebody opens it while it's under way, as if this program had ended there.
			store.change({ "later" }, function() for i = 1, 20 do store.create_object().set("title", "New " .. i) end end)
			for _ = 1, 10 do keeper.process_pending_work(0) end
			assert(select(2, keeper.get_pending_change_count()) > 5)
			local other = open(path)
			eq(other.user_store.find_objects({}).count_items(), 1) eq(#other.user_store.log(), 1)
			other.close()
			eq(keeper.close(), 0)
		end)
		local again = open(path)
		eq(again.user_store.find_objects({}).count_items(), 21) eq(#again.user_store.log(), 2)
		again.close()
		keeper.close = function() end
	end)
end

-- What a change calls may be something that can't stand still, or something that stands still itself.
function T.a_long_change_can_do_what_any_change_can()
	with_store(function(store, keeper)
		standing_still(function()
			local count, trouble = 0, nil
			local words_of_it = {}
			store.change({ "x" }, function()
				local text = ("a b c d "):gsub("%a", function(letter)
					local new = store.create_object()
					new.set("title", letter)
					words_of_it[#words_of_it + 1] = new
				end)
				eq(text, "a b c d ")
				table.sort(words_of_it, function(a, b)
					a.set("asked", true)
					return a.text("title") > b.text("title")
				end)
				local list = coroutine.wrap(function() for i = 1, 5 do store.create_object().set("title", "n" .. i) coroutine.yield(i) end end)
				for _ = 1, 5 do count = count + list() end
				refused("a change inside of a change", store.change, { "y" }, function() end)
			end, function(why) trouble = why end)
			while keeper.get_pending_change_count() > 0 do keeper.process_pending_work(0) end
			eq(trouble, nil) eq(count, 15) eq(words_of_it[1].text("title"), "d") eq(store.find_objects({}).count_items(), 9)
		end)
	end)
end

function T.undo_is_there_after_opening_again()
	with_file(function(path)
		local keeper = open(path)
		local page = manga(keeper)
		for n = 1, 3 do keeper.user_store.get_undo_history("page").change({ "change " .. n }, function() page.set("number", n) end) end
		keeper.user_store.get_undo_history("page").undo_last_change()
		keeper.close()
		keeper = open(path)
		local doing = keeper.user_store.get_undo_history("page")
		eq(doing.describe_next_steps(), "change 2") eq(select(2, doing.describe_next_steps()), "change 3")
		page = assert(keeper.user_store.find_object(page.id))
		doing.undo_last_change() eq(page.number("number"), 1) doing.undo_last_change() eq(page.number("number"), 7)
		for _ = 1, 3 do doing.redo_last_change() end
		eq(page.number("number"), 3)
		keeper.close()
	end)
end

function T.any_earlier_state_can_be_seen_and_brought_back()
	with_store(function(store, keeper)
		local page, sword, mark = manga(keeper)
		local ocr = keeper.create_program_store(OCR, page)
		ocr.change({ "read" }, function() ocr.find_object(page.id).set("language", "ja") end)
		store.change({ "change all" }, function() page.set("title", "Other") mark.remove_link("shows", sword) sword.delete() end)
		ocr.change({ "read again" }, function() ocr.find_object(page.id).set("language", "en") end)
		local later = store.create_object()
		store.change({ "something new" }, function() later.set("kind", "page") later.set("title", "Later") end)
		-- A field: what it was, who said so and when.
		local was = page.list_past_values("title")
		eq(#was, 2) eq(was[1].read_value(), "Other") eq(was[2].read_value(), "Chapter 3") eq(was[2].superseded_by_change, was[1].change_number) eq(was[1].superseded_by_change, nil)
		eq(was[1].description, "change all") eq(was[2].author.program, "") assert(was[1].changed_at_unix_seconds > was[2].changed_at_unix_seconds)
		eq(#page.list_past_values("title", 3), 1) eq(#page.list_past_values("title", nil, 1), 1) eq(page.list_past_values("language")[2].author.program, "ocr")
		-- A thing.
		eq(page.at(2).text("title"), "Chapter 3") eq(page.at(2).text("language"), "ja") eq(page.at(1).text("language"), nil) eq(page.at(0).text("title"), nil)
		eq(#mark.at(2).links("shows"), 1) eq(#mark.at(3).links("shows"), 0) eq(sword.at(2).is_deleted(), false) eq(sword.at(3).is_deleted(), true)
		-- Everything.
		eq(store.at(2).find_objects({ object_type = "page" }).count_items(), 1) eq(store.at(2).find_object(store.at(2).find_objects({ object_type = "page" }).find_key_at(1)).text("title"), "Chapter 3")
		eq(store.at(2).find_objects({ object_type = "entry" }).count_items(), 1) eq(store.at(3).find_objects({ object_type = "entry" }).count_items(), 0) eq(store.at(0).find_objects({}).count_items(), 0)
		eq(store.find_last_change_until(was[2].changed_at_unix_seconds), 1) eq(store.find_last_change_until(0), 0) eq(store.find_last_change_until(math.huge), 5)
		eq(#store.log(), 5) eq(store.log(4, 2)[1].change_number, 3) eq(#store.log(4, 2), 2) eq(words(store.log()[1].list_changed_object_ids()), later.id)
		-- Back: one field, all of it, and that taken back again.
		local doing = store.get_undo_history("back")
		doing.change({ "the title as it was" }, function() page.restore_state(2, "title") end)
		eq(page.text("title"), "Chapter 3") eq(page.text("language"), "en")
		doing.change({ "as it was" }, function() store.restore_objects(2) end)
		eq(page.text("language"), "ja", "what a program said is said by the person now") eq(page.list_field_statements("language")[1].author.program, "")
		eq(page.list_field_statements("language")[2].value, "en") eq(sword.is_deleted(), false) eq(#mark.links("shows"), 1) eq(later.is_deleted(), true)
		eq(store.find_objects({ object_type = "page" }).count_items(), 1)
		doing.undo_last_change()
		eq(later.is_deleted(), false) eq(sword.is_deleted(), true) eq(page.text("language"), "en")
	end)
end

-- The first of its kind, looked for in the same change, which then comes to nothing: what it had begun to sort is gone, too.
function T.a_kind_that_a_failed_change_was_the_first_to_use_is_sorted_later()
	with_file(function(path)
		local keeper = open(path)
		local store = keeper.user_store
		refused("no more", store.change, { "x" }, function()
			store.create_object().set("kind", "song")
			eq(store.find_objects({ object_type = "song" }).count_items(), 1)
			error("no more", 0)
		end)
		eq(store.find_objects({ object_type = "song", order = "size" }).count_items(), 0)
		finish(keeper)
		local thing = store.create_object()
		store.change({ "x" }, function() thing.set("kind", "song") thing.set("title", "One") end)
		finish(keeper)
		-- Another one has only what is in the file.
		local other = open(path)
		for _, one in ipairs({ keeper, other }) do
			eq(words(list_of(one.user_store.find_objects({ object_type = "song" }))), thing.id)
			eq(words(list_of(one.user_store.find_objects({ conditions = text_has("one") }))), thing.id)
		end
		other.close()
		keeper.close()
	end)
end

-- Only what was replaced is kept, with a whole one now and then.
function T.a_long_text_costs_little_and_every_state_of_it_is_there()
	with_store(function(store, _, path)
		local lines = {}
		for i = 1, 4000 do lines[i] = "Line " .. i .. " of a long text." end
		local text, all = table.concat(lines, "\n"), {}
		local book = store.create_object()
		store.change({ "begin" }, function() book.set("title", "Book") book.set("text", text) end)
		all[1] = text
		local seed = 1
		for n = 2, 2300 do
			seed = seed * 16807 % 2147483647
			local at = seed % #text
			text = text:sub(1, at) .. " typed " .. n .. text:sub(at + (n % 3 == 0 and 9 or 1))
			if n % 500 == 0 then text = text:gsub("Line", "Row " .. n) end
			store.change({ "write" }, function()
				-- What is written twice in one change counts once.
				if n % 7 == 0 then book.set("text", "in between") end
				book.set("text", text)
			end)
			all[n] = text
		end
		for n = 1, 2300, 77 do assert(book.at(n).text("text") == all[n], n) end
		local was = book.list_past_values("text", nil, 5000)
		eq(#was, 2300)
		for _, one in ipairs({ 1, 2, 1000, 2300 }) do assert(was[one].read_value() == all[2301 - one], one) end
		local size = support.files.stat(path).size + support.files.stat(path .. "-wal").size
		-- Whole, it would be 250 MB. The log alone may have 4 MB.
		assert(size < 12e6, "it takes " .. size)
	end)
end

function T.differences_give_back_what_they_were_made_from()
	local seed = 7
	local function random(most)
		seed = seed * 16807 % 2147483647
		return seed % most + 1
	end
	for _ = 1, 3000 do
		local parts = {}
		for i = 1, random(400) do parts[i] = string.char(96 + random(3)) end
		local old = "s" .. table.concat(parts):rep(random(40))
		local from, to = random(#old), random(#old)
		local new = "s" .. (old:sub(2, from) .. ("b"):rep(random(9) - 1) .. old:sub(to + 1)):sub(1, random(20000))
		local difference = packed.encode_difference(old, new)
		if difference then
			eq(packed.apply_differences({ difference }, new), old)
			assert(#difference < #old)
		end
	end
	eq(packed.encode_difference("s" .. ("x"):rep(100), "s"), nil)
	for _, n in ipairs({ 0, 1, 127, 128, 300, 2 ^ 31, 2 ^ 53 }) do eq(packed.decode_leb128(packed.encode_leb128(n), 1), n) end
end

-- While another process writes -----------------------------------------------------------------------------------------------------------

function T.a_change_waits_its_turn_while_another_process_writes()
	with_store(function(store, keeper, path)
		local page = store.create_object()
		store.change({ "begin" }, function() page.set("title", "One") page.set("size", 1) end)
		local other = assert(require("object_store.sqlite_database").open_database(support.sqlite, path))
		local ended, back = {}, nil
		other:run_transaction(function()
			eq(store.change({ "two" }, function() page.set("title", "Two") end, function(why) ended[#ended + 1] = why or "two" end), false)
			eq(page.text("title"), "One") eq(keeper.get_pending_change_count(), 1)
			-- Later ones come after it, and each reads what the one before wrote.
			eq(store.get_undo_history("d").change({ "size" }, function() page.set("size", #page.text("title") + 10) end, function(why) ended[#ended + 1] = why or "size" end), false)
			eq(store.change({ "wrong" }, function() page.set("title", "Never") error("no", 0) end, function(why) ended[#ended + 1] = why or "wrong" end), false)
			eq(store.change({ "wrong" }, function() error("nobody waits for this", 0) end), false)
			eq(keeper.process_pending_work(1), 20) eq(keeper.get_pending_change_count(), 4)
			eq(keeper.sync(function() end), false)
		end)
		opened.logged = {}
		while keeper.get_pending_change_count() > 0 do keeper.process_pending_work(1) end
		eq(table.concat(ended, " "), "two size no") eq(page.text("title"), "Two") eq(page.number("size"), 13)
		eq(#opened.logged, 1) assert(opened.logged[1]:find("nobody waits for this", 1, true))
		eq(store.log()[1].description, "size") eq(#store.log(), 3)
		other:run_transaction(function() eq(store.get_undo_history("d").undo_last_change(function(why, what) back = why or what end), nil) end)
		-- What is done next goes after it, though nobody is in the way any more.
		eq(store.change({ "three" }, function() page.set("title", "Three") end), true)
		eq(back.changed_object_ids[1], page.id) eq(page.number("size"), 1) eq(page.text("title"), "Three")
		other:run_transaction(function() store.change({ "last" }, function() page.set("title", "Last") end) end)
		eq(keeper.close(), 0)
		other:close()
		local again = open(path)
		eq(again.user_store.find_object(page.id).text("title"), "Last")
		again.close()
		-- with_store closes it once more otherwise.
		keeper.close = function() end
	end)
end

function T.settling_goes_on_after_another_process_wrote()
	with_store(function(store, keeper, path)
		local other = assert(require("object_store.sqlite_database").open_database(support.sqlite, path))
		store.change({ "x" }, function() store.create_object().set("a", 1) end)
		finish(keeper)
		local settled = 0
		other:run_transaction(function()
			eq(keeper.sync(function() settled = settled + 1 end), false)
			eq(keeper.process_pending_work(1), 20) eq(settled, 0)
		end)
		finish(keeper)
		eq(settled, 1)
		other:close()
	end)
end

function T.closing_says_what_it_could_not_store()
	with_store(function(store, keeper, path)
		local other = assert(require("object_store.sqlite_database").open_database(support.sqlite, path))
		store.change({ "x" }, function() store.create_object().set("a", 1) end)
		opened.logged, opened.tick = {}, 1000
		local ok, why = pcall(other.run_transaction, other, function()
			for _ = 1, 2 do store.change({ "x" }, function() store.create_object().set("a", 2) end) end
			eq(keeper.close(), 2)
		end)
		opened.tick = 0.1
		other:close()
		keeper.close = function() end
		if not ok then error(why, 0) end
		eq(#opened.logged, 1) assert(opened.logged[1]:find("2 changes are lost", 1, true))
	end)
end

function T.what_is_no_text_is_refused_wherever_it_comes_in()
	with_store(function(store, keeper)
		local one, bad = store.create_object(), "a\255"
		for _, f in ipairs({ function() one.set(bad, "e") end, function() one.set("a", bad) end, function() one.set_link(bad, one) end, function() one.add_object_link(bad, one, "a") end,
			function() one.add_object_link("a", one, bad) end, function() one.set("kind", bad) end }) do refused("UTF-8", store.change, { "x" }, f) end
		refused("UTF-8", store.change, { bad }, function() one.set("a", 1) end)
		refused("UTF-8", store.change, { one.describe_value_before(bad) }, function() one.set("a", 1) end)
		refused("UTF-8", store.get_undo_history, bad)
		refused("UTF-8", one.get_undo_history, bad)
		refused("UTF-8", keeper.create_program_store, { program = bad, version = "1" })
		refused("UTF-8", keeper.create_program_store, { program = "a", version = bad })
		eq(#store.log(), 0) eq(store.find_object(one.id), nil)
		-- Looking for it finds nothing.
		eq(one.text(bad), nil) eq(store.find_objects({ object_type = bad }).count_items(), 0) eq(store.find_objects({ conditions = text_has(bad) }).count_items(), 0)
	end)
end

function T.a_store_of_another_version_is_refused_and_not_changed()
	local rows = require("object_store.sqlite_database")
	for version, said in pairs({ [1] = "older", [2] = "older", [5] = "older", [7] = "newer", [99] = "newer" }) do
		with_file(function(path)
			-- The version and the last change are only in the write-ahead log, as after `kill -9`: these are copies of the files of an open store.
			local keeper = open(path)
			local store = keeper.user_store
			store.change({ "one" }, function() store.create_object().set("title", "One") end)
			local database = assert(rows.open_database(support.sqlite, path))
			database:execute("pragma user_version = " .. version)
			local copy, before = path .. " copy", {}
			for _, ending in ipairs({ "", "-wal" }) do
				before[ending] = assert(support.files.read_file(path .. ending))
				assert(support.files.replace_file(copy .. ending, before[ending]))
			end
			database:close()
			keeper.close()
			-- A copy without a log has another journal mode, which opening it for writing would change.
			local other = assert(rows.open_database(support.sqlite, path))
			other:execute("pragma journal_mode = delete")
			other:close()
			local without_log = assert(support.files.read_file(path))
			for _ = 1, 2 do
				for _, at in ipairs({ copy, path }) do
					local opened_store, why = stores.open(options(at))
					eq(opened_store, nil) assert(why:find("made by an? " .. said .. " version") and why:find("its format is " .. version, 1, true), why)
				end
			end
			for ending, bytes in pairs(before) do assert(support.files.read_file(copy .. ending) == bytes, version .. ": the copy's file " .. ending .. " was changed") end
			assert(support.files.read_file(path) == without_log, version .. ": the file without a log was changed")
		end)
	end
end

return T
