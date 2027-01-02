-- Structured data as the value of a field (docs/store.md, "Structured data").
local support = ...
local contents = require("object_store.content_files")
local encoding = require("object_store.record_encoding")
local sqlite_database = require("object_store.sqlite_database")
local stores = require("object_store.store")

local eq, memory, files = support.eq, support.memory, support.files
local T = {}

local made_random_byte_strings, passed_ms = 0, 0
-- After the times of files, as erasing keeps a content file that is newer than the erasing.
local unix_seconds = 4e9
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

-- f(store, manager, directory, reopen)
local function with_store(f)
	local directory = support.directory()
	local manager = open(directory.path)
	local function reopen()
		manager = open(directory.path)
		return manager.user_store, manager
	end
	local ok, why = xpcall(function() f(manager.user_store, manager, directory.path, reopen) end, support.traceback)
	manager.close()
	directory.remove()
	if not ok then error(why, 0) end
end

local function refused(what, f, ...)
	local ok, why = pcall(f, ...)
	if ok or not tostring(why):find(what, 1, true) then error("expected to be refused with “" .. what .. "”, got " .. tostring(ok) .. " " .. tostring(why), 2) end
end

local function add_content(manager, store, bytes)
	local incoming, content = assert(store.create_incoming_content()), nil
	assert(incoming.write(bytes))
	incoming.finish(function(finished_content, why) content = assert(finished_content, why) end)
	finish(manager)
	return content
end

local function query_rows(directory, sql)
	local database = assert(sqlite_database.open_database(support.sqlite, directory .. "/things"))
	local statement, numbers = database:prepare(sql), {}
	statement:for_each_row({}, function()
		numbers[#numbers + 1] = statement:get_number(1)
		return false
	end)
	database:close()
	return numbers
end

local function execute(directory, sql)
	local database = assert(sqlite_database.open_database(support.sqlite, directory .. "/things"))
	database:execute(sql)
	database:close()
end

local function count_matches(manager, store, query)
	local list = store.find_objects(query)
	list.count_items()
	finish(manager)
	return list.count_items()
end

local function text_has(text) return { conditions = { { discriminator = "text has", name = nil, text = text } } } end

local function paragraph(text) return { discriminator = "paragraph", text = text, marks = {} } end

local function long_document(paragraph_count)
	local blocks = {}
	for i = 1, paragraph_count do
		blocks[i] = { discriminator = "paragraph", text = ("Paragraph %d says something about the weather and the sea."):format(i), marks = { { discriminator = "style", start_byte = 0, end_byte = 9, text_style = "strong" } } }
	end
	return { blocks = blocks }
end

function T.structured_data_is_there_after_opening_again()
	with_store(function(store, manager, _, reopen)
		local note, other = store.create_object(), store.create_object()
		local picture = add_content(manager, store, "not really a picture")
		store.change({ "x" }, function()
			other.set("title", "Other")
			note.set_structured_data("body", { text = "Ünï 時間 \0 \"", numbers = { 1, -2.5, 1e300 }, yes = true, no = false, empty = {}, empty_text = "",
				nested = { { { "deep" } } }, object = other.structured_data_reference, picture = picture.structured_data_reference })
			other.set_structured_data("plain_text", "a single text")
		end)
		store, manager = reopen()
		local body = store.find_object(note.id).structured_data("body")
		eq(body.text, "Ünï 時間 \0 \"") eq(body.numbers[2], -2.5) eq(body.numbers[3], 1e300) eq(body.yes, true) eq(body.no, false) eq(next(body.empty), nil) eq(body.empty_text, "")
		eq(body.nested[1][1][1], "deep")
		eq(body.object().referenced_stored_object.id, other.id)
		eq(body.picture().referenced_content.read(0, 100), "not really a picture")
		local snapshot = store.find_object(note.id).create_snapshot()
		eq(snapshot.structured_data("body").object().referenced_object_snapshot.id, other.id)
		eq(store.find_object(other.id).structured_data("plain_text"), "a single text")
		-- Another type than expected is nothing, not an error.
		local object = store.find_object(note.id)
		eq(object.text("body"), nil) eq(object.number("body"), nil) eq(object.link("body"), nil) eq(object.content("body"), nil) eq(object.structured_data("title"), nil)
		store.change({ "x" }, function() object.set_structured_data("body", nil) end)
		eq(object.structured_data("body"), nil)
	end)
end

function T.only_data_and_references_of_this_store_are_written()
	with_store(function(store, manager)
		local note, other = store.create_object(), store.create_object()
		local function write(data) store.change({ "x" }, function() note.set_structured_data("body", data) end) end
		local circle = {}
		circle.circle = circle
		refused("contains itself", write, circle)
		refused("not a number", write, { 0 / 0 })
		refused("isn't UTF-8", write, { "\255" })
		refused("isn't UTF-8", write, { ["\254"] = 1 })
		refused("both text keys and number keys", write, { "a", b = 2 })
		refused("a list with gaps", write, { [1] = "a", [3] = "c" })
		refused("no thing of this store", write, { function() end })
		refused("no thing of this store", write, { other.create_snapshot().structured_data_reference })
		refused("not data", write, { coroutine.create(function() end) })
		refused("outside of a change", note.set_structured_data, "body", {})
		refused("holds no structured data", store.change, { "x" }, function() note.set_structured_data("title", {}) end)
		with_store(function(another_store)
			refused("no thing of this store", write, { another_store.create_object().structured_data_reference })
		end)
		eq(#store.log(), 0, "nothing was written")
		write({ a = 1, b = { "c" }, d = other.structured_data_reference })
		write({ d = other.structured_data_reference, b = { "c" }, a = 1 })
		eq(#store.log(), 1, "equal data is no change")
		local program = manager.create_program_store({ program = "program", version = "1" }, note)
		eq(program.find_object(other.id), nil)
	end)
end

function T.a_small_edit_to_long_data_adds_little_to_the_history()
	with_store(function(store, _, directory)
		local note = store.create_object()
		local document = long_document(3000)
		local history = store.get_undo_history("editor")
		history.change({ "write" }, function() note.set_structured_data("body", document) end)
		local first_text = document.blocks[1500].text
		for i = 1, 20 do
			document.blocks[1500].text = document.blocks[1500].text .. "x"
			history.change({ "type" }, function() note.set_structured_data("body", document) end)
		end
		local past_value_bytes = query_rows(directory, "select sum(length(value)) from past")[1]
		assert(past_value_bytes < 20 * 100, past_value_bytes .. " bytes of past values")
		local past_values = note.list_past_values("body")
		eq(#past_values, 21)
		eq(past_values[21].read_structured_data().blocks[1500].text, first_text)
		eq(past_values[2].read_structured_data().blocks[1500].text, first_text .. ("x"):rep(19))
		history.undo_last_change()
		eq(note.structured_data("body").blocks[1500].text, first_text .. ("x"):rep(19))
		history.redo_last_change()
		eq(note.structured_data("body").blocks[1500].text, first_text .. ("x"):rep(20))
		eq(note.at(1).structured_data("body").blocks[1500].text, first_text)
	end)
end

-- Against applying one difference after the other, with edits that overlap, grow, shrink and move.
function T.differences_combined_give_the_same_as_one_after_another()
	local state = 1
	local function random_below(limit)
		state = (state * 48271) % 2147483647
		return state % limit
	end
	for _ = 1, 200 do
		local values = { "s" .. ("abcdefghij"):rep(20 + random_below(20)) }
		for version = 2, 12 do
			local value = values[version - 1]
			local first = 1 + random_below(#value - 1)
			local removed = random_below(random_below(5) == 0 and 100 or 6)
			values[version] = value:sub(1, first) .. ("XYZW"):rep(random_below(4)):sub(1, random_below(12)) .. value:sub(first + removed + 1)
		end
		local differences = {}
		for version = 1, #values - 1 do
			local difference = encoding.encode_difference(values[version], values[version + 1])
			if not difference then differences = {} else differences[#differences + 1] = difference end
			if difference then eq(encoding.apply_differences({ difference }, values[version + 1]), values[version]) end
		end
		eq(encoding.apply_differences(differences, values[#values]), values[#values - #differences])
	end
end

function T.queries_find_what_structured_data_refers_to()
	with_store(function(store, manager, _, reopen)
		local note, target, part = store.create_object(), store.create_object(), store.create_object()
		local history = store.get_undo_history("editor")
		store.change({ "x" }, function()
			target.set("title", "Target") note.set("title", "Note") note.set("kind", "note")
			part.set_link("of", note)
		end)
		local linking = { links = { body = target.id } }
		eq(count_matches(manager, store, linking), 0)
		history.change({ "link" }, function() note.set_structured_data("body", { { to = target.structured_data_reference }, { again = target.structured_data_reference } }) end)
		eq(count_matches(manager, store, linking), 1)
		eq(count_matches(manager, store, { links = { other_field = target.id } }), 0)
		history.undo_last_change()
		eq(count_matches(manager, store, linking), 0)
		history.redo_last_change()
		eq(count_matches(manager, store, linking), 1)
		local linked_change_number = store.log()[1].change_number
		history.change({ "unlink" }, function() note.set_structured_data("body", {}) end)
		eq(count_matches(manager, store, linking), 0)
		eq(count_matches(manager, store.at(linked_change_number), linking), 1)
		-- A part's data counts for what it's a part of, if asked to.
		history.change({ "move" }, function()
			note.set_structured_data("body", {})
			part.set_structured_data("body", { target.structured_data_reference })
		end)
		eq(count_matches(manager, store, { links = { body = target.id }, object_type = "note" }), 0)
		eq(count_matches(manager, store, { links = { body = target.id }, object_type = "note", with_parts = true }), 1)
		store, manager = reopen()
		eq(count_matches(manager, store, linking), 1, "the part itself")
	end)
end

function T.references_follow_the_value_that_counts_when_authors_differ()
	with_store(function(store, manager, directory)
		local note, by_program, by_user = store.create_object(), store.create_object(), store.create_object()
		store.change({ "x" }, function() note.set("title", "Note") by_program.set("title", "A") by_user.set("title", "B") end)
		local program = manager.create_program_store({ program = "program", version = "1" }, nil)
		local function count_reference_rows() return query_rows(directory, "select count(*) from structured_data_references")[1] end
		program.change({ "x" }, function() program.find_object(note.id).set_structured_data("body", { program.find_object(by_program.id).structured_data_reference }) end)
		eq(count_reference_rows(), 1) eq(count_matches(manager, store, { links = { body = by_program.id } }), 1)
		store.change({ "x" }, function() note.set("body", "plain") end)
		eq(count_reference_rows(), 0)
		store.change({ "x" }, function() note.remove_own_statement("body") end)
		eq(count_reference_rows(), 1)
		store.change({ "x" }, function() note.set_structured_data("body", { by_user.structured_data_reference }) end)
		eq(count_matches(manager, store, { links = { body = by_program.id } }), 0) eq(count_matches(manager, store, { links = { body = by_user.id } }), 1)
		local statements = note.list_field_statements("body")
		eq(#statements, 2) eq(statements[2].read_structured_data()[1]().referenced_stored_object.id, by_program.id) eq(statements[2].value, nil)
	end)
end

function T.search_finds_the_texts_and_not_field_names_or_discriminators()
	with_store(function(store, manager)
		local note = store.create_object()
		store.change({ "x" }, function() note.set_structured_data("body", { blocks = { paragraph("an Ünusual word"), paragraph("another") } }) end)
		finish(manager)
		eq(count_matches(manager, store, text_has("unusual")), 1)
		eq(count_matches(manager, store, text_has("paragraph")), 0)
		eq(count_matches(manager, store, text_has("blocks")), 0)
		store.change({ "x" }, function() note.set_structured_data("body", { blocks = { paragraph("something else") } }) end)
		eq(count_matches(manager, store, text_has("unusual")), 0)
		finish(manager)
		eq(count_matches(manager, store, text_has("unusual")), 0)
		eq(count_matches(manager, store, text_has("else")), 1)
	end)
end

function T.a_limited_store_learns_only_the_title_of_what_data_refers_to()
	with_store(function(store, manager)
		local page, diary = store.create_object(), store.create_object()
		store.change({ "x" }, function()
			diary.set("title", "Diary") diary.set("text", "secret")
			page.set_structured_data("body", { diary.structured_data_reference })
		end)
		local program = manager.create_program_store({ program = "program", version = "1" }, page)
		local own_page = program.find_object(page.id)
		local data = own_page.structured_data("body")
		local linked = data[1]().referenced_stored_object
		eq(linked.text("title"), "Diary")
		refused("only the title", linked.text, "text")
		-- What it read, it can write again, but nothing of the store around it.
		program.change({ "x" }, function() own_page.set_structured_data("copy", data) end)
		refused("another store", program.change, { "x" }, function() own_page.set_structured_data("copy", { diary.structured_data_reference }) end)
		eq(program.find_objects(text_has("secret")).count_items(), 0)
	end)
end

function T.erasing_removes_structured_data_and_the_contents_that_only_it_had()
	with_store(function(store, manager, directory)
		local note, target = store.create_object(), store.create_object()
		local picture = add_content(manager, store, "a zyzzyva picture")
		store.change({ "x" }, function()
			target.set("title", "Target")
			note.set_structured_data("body", { text = ("zyzzyva "):rep(500), picture = picture.structured_data_reference, to = target.structured_data_reference })
		end)
		store.change({ "x" }, function() note.set_structured_data("body", { text = ("zyzzyva "):rep(500) .. "more" }) end)
		finish(manager)
		local path = manager.get_content_path(picture)
		manager.erase_objects({ note }, { "erase" })
		finish(manager)
		eq(files.stat(path), nil)
		eq(query_rows(directory, "select count(*) from structured_data_references")[1], 0)
		eq(query_rows(directory, "select count(*) from objects_with_structured_data")[1], 0)
		for _, name in ipairs({ "/things", "/things-wal" }) do eq((files.read_file(directory .. name) or ""):find("zyzzyva", 1, true), nil, name) end
	end)
end

-- A version without structured data writes the object's row in `things`, but neither of the tables of structured data, and indexes the
-- object without the texts in it.
function T.what_another_version_wrote_is_made_up_for()
	with_store(function(store, manager, directory, reopen)
		local note, target = store.create_object(), store.create_object()
		store.change({ "x" }, function()
			target.set("title", "Target")
			note.set_structured_data("body", { text = "unusual", to = target.structured_data_reference })
		end)
		finish(manager)
		execute(directory, "delete from structured_data_references; update objects_with_structured_data set change_number_of_last_known_write = 0")
		store, manager = reopen()
		finish(manager)
		eq(query_rows(directory, "select count(*) from structured_data_references")[1], 1)
		eq(count_matches(manager, store, { links = { body = target.id } }), 1)
		eq(count_matches(manager, store, text_has("unusual")), 1)
	end)
end

return T
