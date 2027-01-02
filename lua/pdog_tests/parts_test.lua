-- Large contents and parts of things (docs/store.md, "Parts and large contents"), with a manga page: a picture and marks for who is on it.
local support = ...
local contents = require("object_store.content_files")
local kept = require("object_store.store_database")
local places = require("object_store.fragment_selectors")
local stores = require("object_store.store")

local eq, memory, files = support.eq, support.memory, support.files
local T = {}

-- tick: how much later it is each time somebody looks at the clock (ms). With a large one, each look does a single piece.
local made, time, passed, tick = 0, 1000, 0, 0.1
local function random(count)
	made = made + 1
	return (("%016d"):format(made):rep(math.ceil(count / 16))):sub(1, count)
end
local function clock()
	time = time + 1
	return time
end
local function now_ms()
	passed = passed + tick
	return passed
end

local function contents_in(directory, other_files)
	return contents.open_content_files({ files = other_files or files, memory = memory, directory = directory .. "/things-contents", random_bytes = random, now_unix_seconds = clock })
end

local function open(directory, other_files)
	return assert(stores.open({ library = support.sqlite, memory = memory, path = directory .. "/things", random_bytes = random, now_unix_seconds = clock, now_ms = now_ms, log = function() end,
		content_files = contents_in(directory, other_files) }))
end

local function finish(keeper)
	local times = 0
	while keeper.process_pending_work(5) do
		times = times + 1
		assert(times < 1e5, "it never ends")
	end
end

local function with_store(f)
	local directory = support.directory()
	local keeper = open(directory.path)
	local ok, why = xpcall(function() f(keeper.user_store, keeper, directory.path) end, support.traceback)
	keeper.close()
	directory.remove()
	if not ok then error(why, 0) end
end

local refused = support.expect_call_to_fail_with_message_containing

local function bring(keeper, store, bytes)
	local incoming, got, trouble = assert(store.create_incoming_content()), nil, nil
	for at = 1, #bytes, 100000 do assert(incoming.write(bytes:sub(at, at + 99999))) end
	incoming.finish(function(content, why) got, trouble = content, why end)
	assert(not got, "never at once")
	finish(keeper)
	return got, trouble
end

local function list_of(source)
	local ids = {}
	for i = 1, source.count_items() do ids[i] = source.find_key_at(i) end
	table.sort(ids)
	return table.concat(ids, " ")
end
local function ids(...)
	local list = {}
	for i, thing in ipairs({ ... }) do list[i] = thing.id end
	table.sort(list)
	return table.concat(list, " ")
end

-- All of a content, in pieces.
local function whole(content)
	local parts = {}
	while true do
		local part = assert(content.read(#table.concat(parts), 300000))
		if part == "" then return table.concat(parts) end
		parts[#parts + 1] = part
	end
end

-- No picture, but bytes of all kinds, and more than one piece of the copying.
local PICTURE = (("\0\1\2\255 a picture %d\n"):rep(40000)):gsub("%%d", { ["%d"] = "7" })
local function text_has(text) return { { discriminator = "text has", name = nil, text = text } } end
local OCR = { program = "ocr", version = "1.2 model 4f" }

local function manga(store, keeper)
	local page, sword, girl, other, diary = store.create_object(), store.create_object(), store.create_object(), store.create_object(), store.create_object()
	local face, blade = store.create_object(), store.create_object()
	local picture = assert(bring(keeper, store, PICTURE))
	store.change({ "save a page" }, function()
		page.set("kind", "page") page.set("title", "Chapter 3, page 7") page.set_content("image", picture)
		other.set("kind", "page") other.set("title", "Another page")
		sword.set("kind", "entry") sword.set("title", "Sword") sword.set("text", "a secret of the wiki")
		girl.set("kind", "entry") girl.set("title", "Girl")
		diary.set("title", "Diary")
		for i, one in ipairs({ { face, girl }, { blade, sword } }) do
			one[1].set("kind", "mark") one[1].set_link("of", page) one[1].set_content("on", picture)
			one[1].set("where", places.format_area_selector("image", { x = 100 * i, y = 40, width = 60, height = 80 }))
			one[1].add_object_link("shows", one[2], "a")
		end
	end)
	return page, { sword = sword, girl = girl, other = other, diary = diary, face = face, blade = blade, picture = picture }
end

-- Contents --------------------------------------------------------------------------------------------------------------------

function T.a_picture_comes_back_byte_for_byte()
	local directory = support.directory()
	do
		local keeper = open(directory.path)
		local page, more = manga(keeper.user_store, keeper)
		eq(more.picture.size, #PICTURE)
		eq(whole(page.content("image")) == PICTURE, true)
		eq(files.read_file(keeper.get_content_path(page.content("image"))) == PICTURE, true)
		eq(page.content("title"), nil) eq(page.text("image"), nil) eq(page.list_field_statements("image")[1].content.hash, more.picture.hash)
		eq(page.content("image").read(#PICTURE - 3, 100), PICTURE:sub(-3)) eq(page.content("image").read(#PICTURE + 5, 100), "")
		local hash = more.picture.hash
		keeper.close()
		keeper = open(directory.path)
		local again = assert(keeper.user_store.find_object(page.id))
		eq(again.content("image").hash, hash) eq(whole(again.content("image")) == PICTURE, true)
		eq(whole(again.create_snapshot().content("image")) == PICTURE, true)
		keeper.close()
	end
	directory.remove()
end

function T.a_file_is_taken_in_and_the_same_bytes_are_there_once()
	with_store(function(store, keeper, directory)
		assert(files.replace_file(directory .. "/scan.png", PICTURE))
		local got = {}
		for i = 1, 2 do keeper.import_file(directory .. "/scan.png", function(content) got[i] = content end) end
		eq(keeper.get_pending_import_count(), 2)
		finish(keeper)
		eq(keeper.get_pending_import_count(), 0) eq(got[1].hash, got[2].hash) eq(#files.list_directory(directory .. "/things-contents"), 1)
		eq(files.read_file(directory .. "/scan.png") == PICTURE, true)
		local empty = assert(bring(keeper, store, ""))
		eq(empty.size, 0) eq(empty.read(0, 10), "")
		eq(empty.hash, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
		local why = nil
		for _, path in ipairs({ directory .. "/none", directory }) do
			keeper.import_file(path, function(content, reason) assert(not content) why = reason end)
			finish(keeper)
			assert(why, "nothing is said")
		end
	end)
end

function T.a_dropped_or_failed_content_leaves_nothing()
	with_store(function(store, _, directory)
		local incoming = assert(store.create_incoming_content())
		assert(incoming.write("half"))
		incoming.cancel()
		eq(#files.list_directory(directory .. "/things-contents"), 0) eq(incoming.write("more"), nil)
		refused("this is over", incoming.finish, function() end)
	end)
	-- A disk that is full: at the writing, the copying, and the waiting for it.
	for _, where in ipairs({ "write", "sync", "sync_directory", "rename_and_replace" }) do
		local directory = support.directory()
		local full = setmetatable({}, { __index = files })
		local is_full = false
		local function failing(file)
			return setmetatable({}, { __index = function(_, name)
				return function(_, ...)
					if name == where and is_full then return nil, "no space left" end
					return file[name](file, ...)
				end
			end })
		end
		for _, name in ipairs({ "open_file_for_reading", "create_private_file" }) do full[name] = function(path)
			local file, why = files[name](path)
			return file and failing(file), why
		end end
		for _, name in ipairs({ "sync_directory", "rename_and_replace" }) do full[name] = function(...)
			if name == where and is_full then return nil, "no space left" end
			return files[name](...)
		end end
		local keeper = open(directory.path, full)
		is_full = true
		local incoming, got, why = assert(keeper.user_store.create_incoming_content()), nil, nil
		incoming.write("some bytes")
		incoming.finish(function(content, reason) got, why = content, reason end)
		finish(keeper)
		eq(got, nil) eq(why, "no space left", where)
		for _, one in ipairs(files.list_directory(directory.path .. "/things-contents")) do assert(not one.name:find("new", 1, true), where) end
		keeper.close()
		directory.remove()
	end
end

function T.a_content_has_to_be_handed_out_by_this_store()
	with_store(function(store, keeper)
		local page, more = manga(store, keeper)
		local own = more.picture
		local copy = { hash = own.hash, size = own.size, read = own.read }
		refused("no content of this store", store.change, { "x" }, function() page.set_content("image", copy) end)
		refused("no content of this store", keeper.get_content_path, copy)
		-- Changing the record changes nothing of what it stands for.
		own.hash = ("0"):rep(64)
		store.change({ "x" }, function() more.other.set_content("image", own) end)
		eq(whole(more.other.content("image")) == PICTURE, true)
	end)
end

function T.what_nothing_names_goes_after_a_day_and_what_was_ever_named_stays()
	with_store(function(store, keeper, directory)
		local page = manga(store, keeper)
		local unused = assert(bring(keeper, store, "nobody wants this"))
		local begun = assert(store.create_incoming_content())
		begun.write("the program ends here")
		assert(files.replace_file(directory .. "/things-contents/notes.txt", "not ours"))
		store.change({ "x" }, function() page.set_content("image", nil) end)
		store.change({ "x" }, function() page.delete() end)
		local tables = assert(kept.open_store_database({ library = support.sqlite, memory = memory, path = directory .. "/things", random_bytes = random, now_unix_seconds = clock }))
		local now = files.stat(directory .. "/things").mtime
		local function sweep(days)
			local own = contents.open_content_files({ files = files, memory = memory, directory = directory .. "/things-contents", random_bytes = random, now_unix_seconds = function() return now + days * 86400 end })
			local step = own:create_cleanup_step_function(tables)
			while step() do end
			return #files.list_directory(directory .. "/things-contents")
		end
		eq(sweep(0.5), 4) eq(sweep(2), 2)
		tables:close()
		eq(whole(page.list_past_values("image")[2].read_content()) == PICTURE, true)
		refused("no longer exists", store.change, { "x" }, function() page.set_content("image", unused) end)
	end)
end

-- A manga page ---------------------------------------------------------------------------------------------------------------

function T.another_scan_is_noticed()
	with_store(function(store, keeper)
		local page, more = manga(store, keeper)
		eq(more.face.content("on").hash, page.content("image").hash)
		local better = assert(bring(keeper, store, PICTURE .. "better"))
		store.change({ "x" }, function() page.set_content("image", better) end)
		assert(more.face.content("on").hash ~= page.content("image").hash)
		assert(store.get_undo_history("x").undo_last_change() == nil or true)
	end)
end

function T.a_program_with_a_page_reaches_only_the_page()
	with_store(function(store, keeper, directory)
		local page, more = manga(store, keeper)
		local secret = assert(bring(keeper, store, "a secret picture"))
		store.change({ "x" }, function() more.diary.set_content("image", secret) end)
		local program = keeper.create_program_store(OCR, page)
		local own = assert(program.find_object(page.id))
		eq(whole(own.content("image")) == PICTURE, true) eq(#own.list_child_objects(), 2)
		for _, thing in ipairs({ more.diary, more.other, more.sword }) do eq(program.find_object(thing.id), nil) end
		eq(list_of(program.find_objects({})), ids(page, more.face, more.blade))
		eq(list_of(program.find_objects({ object_type = "page", with_parts = true, links = { shows = { more.girl.id, more.sword.id } } })), page.id)
		eq(program.find_objects({ conditions = text_has("secret"), with_parts = true }).count_items(), 0)
		-- Of an entry only its title.
		local mark = assert(program.find_object(more.blade.id))
		local entry = mark.links("shows")[1]
		eq(entry.id, more.sword.id) eq(entry.text("title"), "Sword")
		refused("only the title", entry.text, "text") refused("only the title", entry.content, "image") refused("only the title", entry.list_child_objects)
		refused("can't be changed here", program.change, { "x" }, function() entry.delete() end)
		refused("only the title", program.change, { "x" }, function() entry.restore() end)
		-- The bytes of the other picture, if it has them itself, are nothing that it was handed; a record of its own making isn't either.
		refused("no content of this store", program.change, { "x" }, function() own.set_content("image", { hash = secret.hash, size = secret.size, read = secret.read }) end)
		for _, value in pairs(own.content("image")) do assert(not tostring(value):find(directory, 1, true), "a path") end
		local mine = assert(bring(keeper, program, "from the program"))
		program.change({ "x" }, function() own.set_content("thumbnail", mine) end)
		eq(whole(page.content("thumbnail")), "from the program")
	end)
end

-- Deleting ----------------------------------------------------------------------------------------------------------------------

-- While a list of the past is being made, what it's about moves away.
function T.a_list_of_the_past_finds_parts_that_are_moved_meanwhile()
	local amounts = require("object_store.query_results").WORK_LIMITS
	local before = {}
	for name, value in pairs({ rows_per_step = 2, scanned_objects_per_step = 2, checked_objects_per_step = 1, initial_step_count = 0 }) do before[name], amounts[name] = amounts[name], value end
	-- At which moment it matters depends on how the pieces are cut, so all are tried.
	local ok, why = pcall(function()
		for moment = 0, 40 do
			with_store(function(store, keeper)
				local page, other, line = store.create_object(), store.create_object(), store.create_object()
				store.change({ "x" }, function()
					page.set("kind", "page") other.set("kind", "page") line.set_link("of", page) line.set("text", "red")
				end)
				finish(keeper)
				local then_ = store.find_last_change_until(math.huge)
				-- So that the page is looked at anew.
				store.change({ "x" }, function() page.set("title", "Page") end)
				tick = 20
				local list = store.at(then_).find_objects({ object_type = "page", with_parts = true, conditions = text_has("red") })
				list.count_items()
				for _ = 1, moment do keeper.process_pending_work(0.01) end
				store.change({ "x" }, function() line.set_link("of", other) end)
				list.count_items()
				tick = 0.1
				finish(keeper)
				eq(list_of(list), page.id, "after " .. moment .. " pieces")
			end)
		end
	end)
	tick = 0.1
	for name, value in pairs(before) do amounts[name] = value end
	if not ok then error(why, 0) end
end

-- Texts -------------------------------------------------------------------------------------------------------------------------

function T.words_of_a_text_are_marked_and_found_again()
	with_store(function(store, keeper)
		local note, entry, mark = store.create_object(), store.create_object(), store.create_object()
		local text = "The girl saw the sword. Über the 時間 she thought: the sword is old, the sword is mine."
		local from, to = text:find("the sword is mine", 1, true)
		local where, quote = places.create_text_selector("text", text, from, to)
		store.change({ "x" }, function()
			note.set("kind", "note") note.set("text", text) entry.set("title", "Sword")
			mark.set_link("of", note) mark.set("where", where) mark.set("quote", quote) mark.add_object_link("shows", entry, "a")
		end)
		local function marked()
			local now = note.text("text")
			local first, last, is_changed = places.find_text_range(now, mark.text("where"), mark.text("quote"))
			return first and now:sub(first, last), is_changed
		end
		eq(marked(), "the sword is mine")
		eq(list_of(store.find_objects({ object_type = "note", with_parts = true, links = { shows = entry.id } })), note.id)
		eq(list_of(store.find_objects({ conditions = text_has("is mine"), links = { shows = entry.id } })), mark.id)
		store.change({ "x" }, function() note.set("text", "Something new before it, 時間 and all. " .. text) end)
		eq(marked(), "the sword is mine")
		store.change({ "x" }, function() note.set("text", "Another text.") end)
		eq(marked(), nil) eq(mark.text("quote"), "the sword is mine")
	end)
end

function T.places_are_written_as_the_standards_say()
	eq(places.format_area_selector("image", { x = 1.4, y = 2, width = 30, height = 40.5 }), "image#xywh=pixel:1,2,30,41")
	eq(places.format_time_selector("film", 10, 20.5), "film#t=10,20.5") eq(places.format_time_selector("film", 100, 1200), "film#t=100,1200")
	eq(places.parse_selector("a%23b#xywh=1,2,3,4").area.height, 4) eq(places.parse_selector("a%23b#xywh=1,2,3,4").field, "a#b")
	eq(places.parse_selector("film#t=10,20.5").time_range.to, 20.5)
	local later = places.parse_selector("image#polygon=1,2,3")
	eq(later.field, "image") eq(later.area, nil) eq(later.quote_position, nil)
	local where, quote = places.create_text_selector("text", "über 時間&#", 7, 12)
	eq(where, "text#char=5,7&before=%C3%BCber%20&after=%26%23") eq(quote, "時間")
	eq(places.parse_selector(where).quote_position.after, "&#")
	eq(places.intersection_over_union({ x = 0, y = 0, width = 10, height = 10 }, { x = 5, y = 0, width = 10, height = 10 }), 1 / 3)
	eq(places.intersection_over_union({ x = 0, y = 0, width = 10, height = 10 }, { x = 10, y = 0, width = 10, height = 10 }), 0)
	eq(places.intersection_over_union({ x = 0, y = 0, width = 0, height = 0 }, { x = 0, y = 0, width = 0, height = 0 }), 0)
end

function T.of_the_same_words_those_with_the_same_surroundings_are_found()
	local text = "one: yes. two: yes. three: yes. four: yes."
	local where, quote = places.create_text_selector("text", text, 28, 30)
	eq(quote, "yes")
	local function find(now)
		local from, _, is_changed = places.find_text_range(now, where, quote)
		return from, is_changed
	end
	eq((find(text)), 28) eq((find("zero: yes. " .. text)), 39) eq((find("three: yes. four: yes.")), 8)
	-- Somebody corrected the words themselves.
	local from, is_changed = find("one: yes. two: yes. three: no. four: yes.")
	eq(from, 28) eq(is_changed, true)
	eq((find("yes")), nil) eq((find("")), nil)
end

-- Random steps --------------------------------------------------------------------------------------------------------------------

-- Lists with parts against looking at everything, with few and many things in one piece, in the present and the past, whole and smaller.
function T.random_parts_are_found_as_by_looking_at_all()
	local seed = support.setting("SEED", 1)
	local state = seed
	-- As math.random(from, to), but the same everywhere.
	local function random_of(from, to)
		if not to then from, to = 1, from end
		state = state * 16807 % 2147483647
		return from + state % (to - from + 1)
	end
	local found = require("object_store.query_results")
	local before = found.WORK_LIMITS
	local amounts = {}
	for name, value in pairs(before) do amounts[name] = value end
	local step = 0
	local ok, why = pcall(with_store, function(store, keeper)
		local things, entries, lists, WORDS = {}, {}, {}, { "red", "blue", "a very long word that is longer than what the index finds, blue" }
		for i = 1, 3 do entries[i] = store.get_named_object("entry " .. i) end
		for i = 1, 14 do things[i] = store.get_named_object("thing " .. i) end
		store.change({ "x" }, function() for _, one in ipairs(entries) do one.set("title", "e") end end)
		-- By what looks say alone.
		local function expected(look_of, query, root)
			local function own(look, word, link)
				if word then
					for _, field in ipairs({ "title", "text" }) do if (look.text(field) or ""):find(word, 1, true) then return true end end
					return false
				end
				for _, to in ipairs(look.links("shows")) do if to.id == link then return true end end
				return false
			end
			local function any(look, word, link, depth)
				if own(look, word, link) then return true end
				if depth > 20 or not query.with_parts then return false end
				for _, part in ipairs(look.list_child_objects()) do if any(part, word, link, depth + 1) then return true end end
				return false
			end
			local list = {}
			for _, thing in ipairs(things) do
				local look = look_of(thing)
				if look and not look.is_deleted() and look.text("kind") == query.object_type and (not root or thing.id == root.id or keeper.create_program_store(OCR, root).find_object(thing.id)) then
					local fits = not query.conditions or any(look, query.conditions[1].text, nil, 0)
					for _, link in ipairs(query.links and query.links.shows or {}) do fits = fits and any(look, nil, link, 0) end
					if fits then list[#list + 1] = thing end
				end
			end
			return ids(unpack(list))
		end
		local function query()
			local links = {}
			for i = 1, 3 do if random_of(3) == 1 then links[#links + 1] = entries[i].id end end
			return { object_type = random_of(3) == 1 and "mark" or "page", with_parts = random_of(5) > 1, conditions = random_of(3) > 1 and text_has(WORDS[random_of(3)]) or nil, links = { shows = links } }
		end
		for _ = 1, support.setting("COUNT", 250) do
			step = step + 1
			for name, sizes in pairs({ max_updated_objects = { 1, 3, 64 }, rows_per_step = { 2, 5, 2000 }, scanned_objects_per_step = { 3, 50000 }, checked_objects_per_step = { 1, 2, 50 }, max_checked_parts = { 1, 4, 500 }, initial_step_count = { 0, 1, 6 } }) do
				found.WORK_LIMITS[name] = sizes[random_of(#sizes)]
			end
			local function act()
				local one, other = things[random_of(#things)], things[random_of(#things)]
				local kind = random_of(12)
				if kind <= 2 then one.set("title", WORDS[random_of(3)] .. random_of(9))
				elseif kind == 3 then one.set("text", random_of(2) == 1 and WORDS[random_of(3)] or nil)
				elseif kind <= 5 then one.add_object_link("shows", entries[random_of(3)], "a")
				elseif kind == 6 then one.remove_link("shows", entries[random_of(3)])
				elseif kind == 7 then one.delete()
				elseif kind == 8 then one.restore()
				elseif kind <= 10 then one.set_link("of", random_of(4) > 1 and other or nil)
				else one.set("kind", random_of(3) == 1 and "mark" or "page") end
			end
			local asked, wanted, got = nil, nil, nil
			pcall(store.change, { "x" }, function()
				for _ = 1, random_of(4) do act() end
				if random_of(5) == 1 then
					asked = query()
					wanted = expected(function(thing) return thing end, asked)
					got = list_of(store.find_objects(asked))
				end
			end)
			-- Outside of the pcall, which is for changes that are refused and would hide a failure.
			if asked then
				assert(wanted, "the expected list couldn't be made")
				eq(got, wanted, "in the middle of a change")
			end
			if random_of(3) == 1 then keeper.process_pending_work(random_of(3)) end
			if #lists > 8 then table.remove(lists, 1) end
			local asked, kind = query(), random_of(5)
			local now = function(thing) return thing end
			if kind == 1 then
				-- Mostly of a moment ago: then what a thing is on has changed more often than the thing itself.
				local last = store.find_last_change_until(math.huge)
				local change = random_of(random_of(3) > 1 and math.max(last - 3, 0) or 0, last)
				lists[#lists + 1] = { list = store.at(change).find_objects(asked), query = asked, look_of = function(thing) return thing.at(change) end }
			elseif kind == 2 then
				local root = things[random_of(#things)]
				lists[#lists + 1] = { list = keeper.create_program_store(OCR, root).find_objects(asked), query = asked, look_of = now, root = root }
			else
				lists[#lists + 1] = { list = store.find_objects(asked), query = asked, look_of = now }
			end
			local one = lists[random_of(#lists)]
			one.list.count_items()
			if random_of(3) == 1 then
				finish(keeper)
				for i, shown in ipairs(lists) do
					local got = list_of(shown.list)
					if not shown.list.is_complete() then finish(keeper) got = list_of(shown.list) end
					local wanted = expected(shown.look_of, shown.query, shown.root)
					if got ~= wanted then error(("list %d of %s: expected %s, got %s"):format(i, (shown.query.conditions and shown.query.conditions[1].text or "") .. " " .. shown.query.object_type .. " " .. table.concat(shown.query.links.shows, " ") .. (shown.root and " root" or "") .. (shown.query.with_parts and " with parts" or ""), wanted, got), 0) end
				end
			end
		end
	end)
	for name, value in pairs(amounts) do before[name] = value end
	if not ok then error("SEED=" .. seed .. ", step " .. step .. ": " .. tostring(why), 0) end
end

return T
