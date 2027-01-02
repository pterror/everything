-- What the tests of the store have in common: a store in a directory of its own, on a clock that nothing moves but whoever asks for the time.
local support = ...
local stores = require("object_store.store")

local M = {}

local memory = support.memory
-- A change is done at once here, unless a test is about those that take longer: the clock is no real one.
local change_ms = math.huge

local made = 0
-- As good as random here: no two are the same.
local function bytes(count)
	made = made + 1
	return ("%016d"):format(made):sub(1, count)
end

M.time = 1000
local function clock()
	M.time = M.time + 10
	return M.time
end

-- In no time, so that nothing depends on how fast this machine is.
local passed = 0
M.tick = 0.1
local function now_ms()
	passed = passed + M.tick
	return passed
end

-- What a store wrote to its log.
M.logged = {}
local function options(path)
	return { library = support.sqlite, memory = memory, path = path, random_bytes = bytes, now_unix_seconds = clock, now_ms = now_ms, log = function(message) M.logged[#M.logged + 1] = message end }
end
local function open(path) return assert(stores.open(options(path))) end

-- Until nothing is left to do.
local function finish(keeper)
	local times = 0
	while keeper.process_pending_work(5) do
		times = times + 1
		assert(times < 1e5, "it never ends")
	end
end

local function with_file(f)
	local directory, usual = support.directory(), stores.WORK_LIMITS.max_change_run_ms
	stores.WORK_LIMITS.max_change_run_ms = change_ms
	local ok, why = xpcall(function() f(directory.path .. "/things", directory) end, function(e) return type(e) == "table" and e or support.traceback(e) end)
	stores.WORK_LIMITS.max_change_run_ms = usual
	directory.remove()
	if not ok then error(why, 0) end
end

local function with_store(f)
	with_file(function(path)
		local keeper = open(path)
		f(keeper.user_store, keeper, path)
		keeper.close()
	end)
end

local refused = support.expect_call_to_fail_with_message_containing

local function list_of(source)
	local ids = {}
	for i = 1, source.count_items() do ids[i] = source.find_key_at(i) end
	return ids
end

-- What a search for these words asks for, in any field.
local function text_has(text) return { { discriminator = "text has", name = nil, text = text } } end
local function words(ids) return table.concat(ids, " ") end

local OCR = { program = "ocr", version = "1.2 model 4f" }

-- A page with a mark by the person, and what this links to; and something that nobody else should see.
local function manga(keeper)
	local store = keeper.user_store
	local page, sword, mark, diary = store.create_object(), store.create_object(), store.create_object(), store.create_object()
	store.change({ "begin" }, function()
		page.set("kind", "page") page.set("title", "Chapter 3") page.set("number", 7)
		sword.set("kind", "entry") sword.set("title", "Sword") sword.set("text", "about the sword")
		mark.set("kind", "part") mark.set_link("of", page) mark.add_object_link("shows", sword, "a")
		diary.set("title", "Diary") diary.set("text", "secret")
	end)
	return page, sword, mark, diary
end

-- Inside of f, each change stands still at every value that it writes.
local function standing_still(f)
	local usual = stores.WORK_LIMITS.max_change_run_ms
	change_ms, stores.WORK_LIMITS.max_change_run_ms = 0, 0
	local ok, why = pcall(f)
	change_ms, stores.WORK_LIMITS.max_change_run_ms = math.huge, usual
	if not ok then error(why, 0) end
end

-- Runs f with everything in pieces as small as these.
local function in_small_pieces(f)
	local before = {}
	for amounts, small in pairs({ [require("object_store.query_results").WORK_LIMITS] = { max_updated_objects = 2, rows_per_step = 4, scanned_objects_per_step = 3, checked_objects_per_step = 2, initial_step_count = 1 },
		[require("object_store.store_database").WORK_LIMITS] = { objects_per_step = 2 } }) do
		local usual = {}
		for name, value in pairs(small) do usual[name], amounts[name] = amounts[name], value end
		before[amounts] = usual
	end
	M.tick = 10
	local ok, why = pcall(f)
	M.tick = 0.1
	for amounts, usual in pairs(before) do for name, value in pairs(usual) do amounts[name] = value end end
	if not ok then error(why, 0) end
end

-- 60 songs, "Song 01" to "Song 60", in a store that does everything in small pieces.
local function with_songs(f)
	in_small_pieces(function()
		with_store(function(store, keeper)
			local songs = {}
			store.change({ "begin" }, function()
				for i = 1, 60 do
					songs[i] = store.create_object()
					songs[i].set("kind", "song") songs[i].set("title", ("Song %02d"):format(i)) songs[i].set("size", 100 - i)
				end
			end)
			f(store, keeper, songs)
		end)
	end)
end

local function titles(store, list)
	local all, seen = {}, {}
	for i = 1, list.count_items() do
		local id = list.find_key_at(i)
		assert(not seen[id], "twice")
		seen[id] = true
		all[i] = store.find_object(id).text("title")
	end
	return table.concat(all, ","), #all
end

for name, value in pairs({ options = options, open = open, finish = finish, with_file = with_file, with_store = with_store, refused = refused, list_of = list_of, text_has = text_has, words = words, manga = manga, standing_still = standing_still, in_small_pieces = in_small_pieces, with_songs = with_songs, titles = titles, OCR = OCR }) do M[name] = value end
return M
