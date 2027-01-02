-- What holds for every impl of lua/folders/folder.lua: for lua/pdog_tests/folders_test.lua and lua/pdog_tests/by_hand/folders_test.lua.
--
-- An impl gives { folder, put(name, content): puts a file there past the interface, as somebody else would, put_all(names): the same for many empty ones, or nil }. An archive that
-- somebody else has changed has to be looked into again, so `folder` is another one after `put`.
-- What is what: a placed one is in a folder and has a name, and its `file` is what is there.
local folders = require("folders.folder")
local results = require("results")

local CHECKS = {}

local folder_entry_helpers = require("pdog_tests.folder_entry_helpers")
local list, names = folder_entry_helpers.list_folder_entries_by_name, folder_entry_helpers.describe_folder_entries
local add, read = folder_entry_helpers.add_file_to_folder, folder_entry_helpers.read_file_content

function CHECKS.what_was_added_is_there(world, own, eq)
	local folder = own.folder
	eq(names(world, folder), "")
	-- What paths, addresses and XML have other uses for, and bytes that aren't text.
	local name, content = "a b?#%41&<é>+;=.txt", "one\r\n\0\255 two\n"
	local file = add(world, folder, name, content)
	eq(file.discriminator, "file")
	eq(file.name, name)
	eq(file.file.size_bytes, #content)
	eq(read(world, file), content)
	local found = list(world, folder)[name]
	eq(found.file.size_bytes, #content)
	eq(read(world, found), content)
	local changed_at = found.file.changed_at_unix_seconds
	local ago = world.tools.now_unix_seconds() - changed_at
	assert(ago > -5 and ago < 60, "changed " .. ago .. " s ago")
	eq(read(world, add(world, folder, "empty", "")), "")
	eq(names(world, folder), "file " .. name .. ", file empty")
	local empty = list(world, folder).empty
	for _, one in ipairs({ { found, empty, "has_same_path" }, { found.file, empty.file, "is_same_as" } }) do
		eq(one[1][one[3]](one[1] == found and file or file.file), true)
		eq(one[1][one[3]](one[2]), false)
	end
end

function CHECKS.nothing_is_overwritten(world, own, eq)
	local folder = own.folder
	add(world, folder, "a", "first")
	local result = world.ask(function(told) return folder.add_file({ name = "a", content = "second" }, told) end)
	eq(result.discriminator, "failed")
	assert(result.error_message:find("already", 1, true), result.error_message)
	eq(world.ask(function(told) return folder.add_folder("a", told) end).discriminator, "failed")
	eq(read(world, list(world, folder).a), "first")
	world.value(function(told) return folder.add_folder("b", told) end)
	eq(world.ask(function(told) return folder.add_folder("b", told) end).discriminator, "failed")
	eq(world.ask(function(told) return folder.add_file({ name = "b", content = "" }, told) end).discriminator, "failed")
	eq(names(world, folder), "file a, folder b")
end

function CHECKS.only_what_was_seen_is_replaced(world, own, eq)
	local placed = add(world, own.folder, "a", "first")
	local first = placed.file
	local second = world.value(function(told) return first.replace("the second", told) end)
	eq(second.size_bytes, 10)
	eq(first.size_bytes, 5)
	eq(read(world, second), "the second")
	-- It's the same file at the same place, with something else in it.
	eq(second.is_same_as(first), true)
	eq(list(world, own.folder).a.has_same_path(placed), true)
	eq(world.ask(function(told) return first.replace("x", told) end).discriminator, "failed")
	placed = list(world, own.folder).a
	own.put("a", "by somebody else")
	eq(world.ask(function(told) return second.replace("x", told) end).discriminator, "failed")
	eq(world.ask(placed.remove).discriminator, "failed")
	local third = list(world, own.folder).a
	eq(read(world, third), "by somebody else")
	world.value(third.remove)
	eq(names(world, own.folder), "")
	eq(world.ask(third.file.read).discriminator, "failed")
	eq(world.ask(third.remove).discriminator, "failed")
	eq(world.ask(function(told) return third.file.replace("x", told) end).discriminator, "failed")
	eq(names(world, own.folder), "")
end

-- Whoever changes a file and then its place knows both, and nobody else's change is lost.
function CHECKS.changing_a_file_and_then_its_place(world, own, eq)
	local function add(name) return world.value(function(told) return own.folder.add_file({ name = name, content = "one" }, told) end) end
	local function find(name) return world.value(function(told) return folders.get_entry_by_name(own.folder, name, told) end) end
	local function replace(file, content) return world.value(function(told) return file.replace(content, told) end) end
	local placed = add("a")
	replace(replace(placed.file, "second"), "and third")
	if placed.rename then
		local renamed = world.value(function(told) return placed.rename("b", told) end)
		eq(world.value(renamed.file.read), "and third")
		if renamed.file.set_is_program then world.value(function(told) return renamed.file.set_is_program(true, told) end) end
		replace(find("b").file, "of somebody else")
		eq(world.ask(function(told) return renamed.rename("c", told) end).discriminator, "failed")
		eq(world.ask(renamed.remove).discriminator, "failed")
		placed = find("b")
		replace(placed.file, "the last")
	end
	world.value(placed.remove)
	eq(#world.value(function(told) return results.list_all_ignoring_data_losses(own.folder.list, told) end), 0)
	-- One's own first, and then somebody else's.
	placed = add("d")
	replace(placed.file, "second")
	replace(find("d").file, "of somebody else")
	eq(world.ask(placed.remove).discriminator, "failed")
	eq(world.value(find("d").file.read), "of somebody else")
	-- What somebody else did is not one's own, whoever is told of it.
	local other = find("d")
	replace(other.file, "once more, longer")
	eq(world.ask(placed.remove).discriminator, "failed")
	world.value(other.remove)
end

-- A place and what is there are two things: a renamed file is the same one at another place, and another one can come to the old place.
function CHECKS.the_same_file_and_the_same_place(world, own, eq)
	local placed = add(world, own.folder, "a", "1")
	local inner = world.value(function(told) return own.folder.add_folder("inner", told) end)
	local deep = add(world, inner, "a", "1")
	eq(deep.has_same_path(placed), false)
	eq(deep.file.is_same_as(placed.file), false)
	if placed.rename then
		local renamed = world.value(function(told) return placed.rename("b", told) end)
		eq(renamed.file.is_same_as(placed.file), true)
		eq(renamed.has_same_path(placed), false)
		eq(list(world, own.folder).b.file.is_same_as(placed.file), true)
		local moved = world.value(function(told) return inner.rename("another", told) end)
		eq(moved.is_same_as(inner), true)
		eq(moved.has_same_path(inner), false)
		eq(list(world, moved).a.file.is_same_as(deep.file), true)
	else world.value(placed.remove) end
	local new = add(world, own.folder, "a", "1")
	eq(new.has_same_path(placed), true)
	eq(new.file.is_same_as(placed.file), false)
end

function CHECKS.one_file_at_two_places(world, own, eq)
	local folder = own.folder
	local add_hard_link, first = folder.add_hard_link, add(world, folder, "a", "1")
	if not add_hard_link then return end
	local inner = world.value(function(told) return folder.add_folder("inner", told) end)
	local second = world.value(function(told) return inner.add_hard_link({ file = first.file, name = "b" }, told) end)
	eq(second.known_hard_link_count, 2)
	eq(second.file.is_same_as(first.file), true)
	eq(second.has_same_path(first), false)
	first = list(world, folder).a
	eq(first.known_hard_link_count, 2)
	eq(first.file.is_same_as(second.file), true)
	eq(world.ask(function(told) return add_hard_link({ file = first.file, name = "inner" }, told) end).discriminator, "failed")
	-- It could only be replaced at one of them.
	eq(first.file.replace, nil)
	eq(first.file.replace_in_chunks, nil)
	local separate = world.value(first.break_hard_link)
	eq(separate.known_hard_link_count, 1)
	eq(separate.file.is_same_as(second.file), false)
	eq(read(world, world.value(function(told) return separate.file.replace("another", told) end)), "another")
	second = list(world, inner).b
	eq(second.known_hard_link_count, 1)
	eq(read(world, second), "1")
	-- Taken out of one folder, it's still in the other.
	local third = world.value(function(told) return folder.add_hard_link({ file = second.file, name = "c" }, told) end)
	world.value(list(world, inner).b.remove)
	eq(names(world, inner), "")
	eq(read(world, list(world, folder).c), "1")
	eq(list(world, folder).c.has_same_path(third), true)
end

function CHECKS.folders_in_folders(world, own, eq)
	local folder = own.folder
	local inner = world.value(function(told) return folder.add_folder("in ner", told) end)
	eq(inner.name, "in ner")
	eq(names(world, folder), "folder in ner")
	add(world, inner, "a", "1")
	local deep = world.value(function(told) return inner.add_folder("deep", told) end)
	add(world, deep, "b", "2")
	add(world, folder, "in ner 2", "beside it")
	eq(names(world, folder), "file in ner 2, folder in ner")
	eq(list(world, folder)["in ner"].is_same_as(inner), true)
	eq(list(world, folder)["in ner"].has_same_path(inner), true)
	eq(deep.is_same_as(inner), false)
	inner = list(world, folder)["in ner"]
	eq(names(world, inner), "file a, folder deep")
	eq(read(world, list(world, list(world, inner).deep).b), "2")
	eq(world.ask(inner.remove_if_empty).discriminator, "failed")
	eq(names(world, inner), "file a, folder deep")
	world.value(function(told) return folders.remove_with_contents(inner, told) end)
	eq(names(world, folder), "file in ner 2")
end

function CHECKS.names_that_lead_elsewhere(world, own, eq)
	for _, name in ipairs({ "", ".", "..", "a/b", "../a", "/a", "a\0b" }) do
		eq(world.ask(function(told) return own.folder.add_file({ name = name, content = "" }, told) end).discriminator, "failed", name)
		eq(world.ask(function(told) return own.folder.add_folder(name, told) end).discriminator, "failed", name)
	end
	eq(names(world, own.folder), "")
end

function CHECKS.much(world, own, eq)
	local content = world.tools.random_bytes(65536):rep(48) .. "the end"
	local file = add(world, own.folder, "much", content)
	eq(file.file.size_bytes, #content)
	eq(read(world, file) == content, true)
	local all_names = {}
	for i = 1, 1100 do all_names[i] = ("%04d"):format(i) end
	if own.put_all then own.put_all(all_names) else for _, name in ipairs(all_names) do own.put(name, "") end end
	local all, count = list(world, own.folder), 0
	for _ in pairs(all) do count = count + 1 end
	eq(count, 1101)
	eq(all["1100"].discriminator, "file")
end

function CHECKS.stopping(world, own, eq)
	local folder = own.folder
	local content = ("x"):rep(3000000)
	local file = add(world, folder, "a", content)
	local function stopped_at_once(start) return world.ask(function(told)
		local running = start(told)
		world.tools.schedule(function() running.cancel() running.cancel() end, 0)
		return running
	end) end
	local result = stopped_at_once(file.file.read)
	assert(result.discriminator == "stopped" or result.discriminator == "done", result.discriminator)
	result = stopped_at_once(function(told) return folder.add_file({ name = "b", content = content }, told) end)
	assert(result.discriminator == "stopped" or result.discriminator == "done" or result.discriminator == "unclear", result.discriminator)
	-- All of it or nothing.
	local found = list(world, folder).b
	if result.discriminator ~= "unclear" then eq(found ~= nil, result.discriminator == "done") end
	if found then eq(found.file.size_bytes, #content) end
end

local function part(world, one, from, count)
	local file = one.file or one
	return world.ask(function(told) return file.read_part({ from_byte = from, byte_count = count }, told) end)
end

function CHECKS.a_part_of_a_file(world, own, eq)
	local content = world.tools.random_bytes(1000):rep(200)
	local file = add(world, own.folder, "a", content)
	for _, one in ipairs({ { 0, 1 }, { 0, 200000 }, { 70001, 100000 }, { 199999, 1 }, { 199990, 100 }, { 200000, 5 }, { 300000, 5 }, { 5, 0 } }) do
		local got = part(world, file, one[1], one[2])
		eq(got.discriminator, "done", got.error_message)
		eq(got.value == content:sub(one[1] + 1, one[1] + one[2]), true, one[1] .. ", " .. one[2])
	end
	local changed = world.value(function(told) return file.file.replace("another", told) end)
	eq(part(world, file, 0, 5).discriminator, "failed")
	eq(part(world, changed, 1, 3).value, "not")
	eq(part(world, add(world, own.folder, "empty", ""), 0, 5).value, "")
end

local function begin(world, start) return world.value(start) end
local function write(world, writing, piece) return world.value(function(told) return writing.write(piece, told) end) end

-- writing: of the file with this name, which somebody else then gives other_content.
local function expect_chunked_write_to_fail_after_outside_change(world, own, writing, name, other_content, eq)
	own.put(name, other_content)
	eq(world.ask(writing.finish).discriminator, "failed")
	world.value(writing.cancel)
	eq(read(world, list(world, own.folder)[name]), other_content)
end

function CHECKS.writing_in_pieces(world, own, eq)
	if not own.folder.add_file_in_chunks then return end
	-- Said or not, but where it has to be.
	local function new(name, size) return begin(world, function(told) return own.folder.add_file_in_chunks({ name = name, size_bytes = size }, told) end) end
	local function again(name, size)
		local file = list(world, own.folder)[name].file
		return begin(world, function(told) return file.replace_in_chunks({ size_bytes = size }, told) end)
	end
	local piece = world.tools.random_bytes(65536):rep(48)
	local writing = new("a", 6 * #piece + 7)
	for _ = 1, 6 do write(world, writing, piece) end
	write(world, writing, "the end")
	eq(list(world, own.folder).a, nil)
	local file = world.value(writing.finish)
	eq(file.file.size_bytes, 6 * #piece + 7)
	eq(names(world, own.folder), "file a")
	eq(read(world, file) == piece:rep(6) .. "the end", true)
	eq(part(world, file, 6 * #piece - 1, 8).value, piece:sub(-1) .. "the end")
	-- What is there already, at the beginning and at the end.
	eq(world.ask(function(told) return own.folder.add_file_in_chunks({ name = "a", size_bytes = 1 }, told) end).discriminator, "failed")
	for _, size in ipairs({ 3, 9 * 2 ^ 20 }) do
		local name = "b" .. size
		local late = new(name, size)
		write(world, late, ("x"):rep(size))
		expect_chunked_write_to_fail_after_outside_change(world, own, late, name, "by somebody else", eq)
		local other = again(name, size + 1)
		write(world, other, ("y"):rep(size))
		write(world, other, "z")
		local replaced = world.value(other.finish)
		eq(replaced.size_bytes, size + 1)
		eq(part(world, replaced, size - 1, 5).value, "yz")
		other = again(name, size)
		write(world, other, ("w"):rep(size))
		expect_chunked_write_to_fail_after_outside_change(world, own, other, name, "by somebody else again", eq)
	end
	-- Without the size, or with a wrong one.
	local any = own.folder.add_file_in_chunks
	local begun = world.ask(function(told) return any({ name = "c", size_bytes = nil }, told) end)
	eq(begun.discriminator, list(world, own.folder).a.file.is_size_needed_first and "failed" or "done")
	if begun.discriminator == "done" then world.value(begun.value.cancel) end
	local given_up = new("c", #piece)
	write(world, given_up, piece)
	world.value(given_up.cancel)
	eq(world.value(new("empty", 0).finish).file.size_bytes, 0)
	eq(names(world, own.folder), "file a, file b3, file b9437184, file empty")
	for _, name in ipairs({ "", "..", "a/b" }) do eq(world.ask(function(told) return own.folder.add_file_in_chunks({ name = name, size_bytes = 1 }, told) end).discriminator, "failed", name) end
end

function CHECKS.renaming_and_moving(world, own, eq)
	local folder = own.folder
	local file = add(world, folder, "a", "1")
	if not file.rename then return end
	local other = add(world, folder, "b", "2")
	local renamed = world.value(function(told) return file.rename("c d#", told) end)
	eq(renamed.name, "c d#")
	eq(read(world, renamed), "1")
	eq(names(world, folder), "file b, file c d#")
	eq(world.ask(function(told) return file.rename("e", told) end).discriminator, "failed")
	eq(world.ask(function(told) return renamed.rename("b", told) end).discriminator, "failed")
	for _, name in ipairs({ "", "..", "a/b" }) do eq(world.ask(function(told) return renamed.rename(name, told) end).discriminator, "failed", name) end
	eq(read(world, list(world, folder).b), "2")
	local inner = world.value(function(told) return folder.add_folder("inner", told) end)
	local second = world.value(function(told) return folder.add_folder("second", told) end)
	local moved = world.value(function(told) return renamed.move_to({ folder = inner, name = "a" }, told) end)
	eq(moved.name, "a")
	eq(names(world, inner), "file a")
	eq(world.ask(function(told) return other.move_to({ folder = inner, name = "a" }, told) end).discriminator, "failed")
	-- As one of another place would be.
	local foreign = {}
	for key, value in pairs(inner) do foreign[key] = value end
	eq(world.ask(function(told) return other.move_to({ folder = foreign, name = "x" }, told) end).discriminator, "failed")
	eq(names(world, folder), "file b, folder inner, folder second")
	-- Folders, with what is in them. Not even an empty one is replaced.
	eq(world.ask(function(told) return inner.rename("second", told) end).discriminator, "failed")
	eq(world.ask(function(told) return inner.rename("b", told) end).discriminator, "failed")
	inner = world.value(function(told) return inner.rename("third", told) end)
	eq(read(world, list(world, inner).a), "1")
	inner = world.value(function(told) return inner.move_to({ folder = second, name = "in ner" }, told) end)
	eq(inner.name, "in ner")
	eq(names(world, folder), "file b, folder second")
	eq(names(world, second), "folder in ner")
	eq(names(world, inner), "file a")
	world.value(function(told) return list(world, inner).a.move_to({ folder = folder, name = "back" }, told) end)
	eq(read(world, list(world, folder).back), "1")
	eq(names(world, inner), "")
end

function CHECKS.a_folder_is_not_moved_into_itself(world, own, eq)
	local folder = own.folder
	local box = world.value(function(told) return folder.add_folder("box", told) end)
	local inner = world.value(function(told) return box.add_folder("inner", told) end)
	-- Its name only begins like the one of the folder.
	local neighbor = world.value(function(told) return folder.add_folder("box 2", told) end)
	add(world, box, "a", "1")
	if not box.move_to then return end
	for _, destination_folder in ipairs({ box, inner }) do
		local result = world.ask(function(told) return box.move_to({ folder = destination_folder, name = "box" }, told) end)
		eq(result.discriminator, "failed")
		eq(result.error_message, "a folder can't be moved into itself or into a folder inside it")
	end
	eq(names(world, folder), "folder box, folder box 2")
	eq(names(world, box), "file a, folder inner")
	eq(names(world, inner), "")
	local moved = world.value(function(told) return box.move_to({ folder = neighbor, name = "box" }, told) end)
	eq(names(world, moved), "file a, folder inner")
end

-- Also where the storage can't tell that both are the same folder.
function CHECKS.a_folder_is_copied_into_itself_once(world, own, eq)
	local folder = own.folder
	local box = world.value(function(told) return folder.add_folder("box", told) end)
	local inner = world.value(function(told) return box.add_folder("inner", told) end)
	add(world, inner, "a", "1")
	local found_count = 0
	local copy = world.value(function(told)
		return folders.copy_folder(box, { folder = inner, name = "copy" }, nil, told, function() found_count = found_count + 1 end)
	end).value
	eq(found_count, 1)
	eq(names(world, copy), "folder inner")
	eq(names(world, list(world, copy).inner), "file a")
	eq(names(world, inner), "file a, folder copy")
end

function CHECKS.links(world, own, eq)
	local folder = own.folder
	local add_link = folder.add_link
	if not add_link then return end
	local function new(name, leads_to) return world.ask(function(told) return add_link({ name = name, link_target = leads_to }, told) end) end
	add(world, folder, "a", "1")
	local inner = world.value(function(told) return folder.add_folder("inner", told) end)
	add(world, inner, "b", "2")
	for name, leads_to in pairs({ to_a = "a", to_inner = "inner", nowhere = "../no such <thing>/é", absolute = "/nonexistent" }) do
		local made = new(name, leads_to)
		eq(made.discriminator, "done", made.error_message)
		eq(made.value.link_target, leads_to)
		eq(list(world, folder)[name].link_target, leads_to)
	end
	eq(names(world, folder), "file a, folder inner, link absolute, link nowhere, link to_a, link to_inner")
	eq(new("a", "inner").discriminator, "failed")
	eq(new("to_a", "inner").discriminator, "failed")
	eq(new("x", "").discriminator, "failed")
	eq(new("a/b", "a").discriminator, "failed")
	world.value(list(world, folder).to_a.remove)
	world.value(list(world, folder).to_inner.remove)
	eq(names(world, folder), "file a, folder inner, link absolute, link nowhere")
	eq(names(world, inner), "file b")
end

function CHECKS.programs(world, own, eq)
	local file = add(world, own.folder, "a", "1").file
	if not file.set_is_program then return end
	eq(file.is_program, false)
	file = world.value(function(told) return file.set_is_program(true, told) end)
	eq(file.is_program, true)
	eq(list(world, own.folder).a.file.is_program, true)
	file = world.value(function(told) return file.replace("22", told) end)
	eq(file.is_program, true)
	if list(world, own.folder).a.rename then file = world.value(function(told) return list(world, own.folder).a.rename("b", told) end).file end
	eq(file.is_program, true)
	file = world.value(function(told) return file.set_is_program(false, told) end)
	eq(file.is_program, false)
	eq(read(world, file), "22")
	eq(world.ask(function(told) return (list(world, own.folder).b or list(world, own.folder).a).file.replace("333", told) end).discriminator, "done")
	eq(world.ask(function(told) return file.set_is_program(true, told) end).discriminator, "failed")
end

function CHECKS.hearing_of_changes(world, own, eq)
	local folder = own.folder
	local follow = folder.subscribe_to_changes
	if not follow then return end
	local heard, is_started = {}, false
	local running = follow({ on_started = function() is_started = true end, on_event = function(name) heard[name] = true end, on_interrupted = function() end, ended = function(trouble) heard["ended: " .. trouble.discriminator] = true end })
	world.run(function() return is_started end)
	local file = add(world, folder, "a", "1")
	world.run(function() return heard.a end)
	eq(next(heard, "a"), nil)
	eq(next(heard), "a")
	heard = {}
	own.put("b", "1")
	world.run(function() return heard.b end)
	heard = {}
	world.value(function(told) return file.rename("c", told) end)
	world.run(function() return heard.a and heard.c end)
	heard = {}
	world.value(list(world, folder).c.remove)
	world.run(function() return heard.c end)
	running.cancel()
	heard = {}
	add(world, folder, "d", "1")
	eq(next(heard), nil)
end

function CHECKS.copying(world, own, eq)
	local folder = own.folder
	local source = world.folder(world.directory().path)
	local content = world.tools.random_bytes(65536):rep(280) .. "the end"
	local large = add(world, source, "large", content)
	large = world.value(function(told) return large.file.set_is_program(true, told) end)
	local progress = nil
	local function copy(name) return world.ask(function(told)
		local running = folders.copy_file(large, { folder = folder, name = name }, told)
		running.subscribe_to_progress(function(now) progress = now end)
		return running
	end) end
	local copied = copy("copy")
	eq(copied.discriminator, "done", copied.error_message)
	eq(copied.value.value.file.size_bytes, #content)
	eq(copied.value.value.file.is_program, copied.value.value.file.set_is_program and true or nil)
	eq(#copied.value.data_losses, copied.value.value.file.set_is_program and 0 or 1)
	eq(read(world, copied.value.value) == content, true)
	if folder.add_file_in_chunks then eq(progress.completed_count, #content) eq(progress.total_count, #content) end
	eq(copy("copy").discriminator, "failed")
	local inner = world.value(function(told) return source.add_folder("inner", told) end)
	local deep = world.value(function(told) return inner.add_folder("deep", told) end)
	add(world, deep, "b", "2")
	world.value(function(told) return inner.add_link({ name = "to b", link_target = "deep/b" }, told) end)
	world.value(function(told) return deep.add_link({ name = "back", link_target = "../deep/b" }, told) end)
	for name, leads_to in pairs({ out = "../large", ["far out"] = "/etc" }) do world.value(function(told) return inner.add_link({ name = name, link_target = leads_to }, told) end) end
	local incomplete = { find_entry_by_name = inner.find_entry_by_name, list = function(told)
		return inner.list(function(listed)
			if listed.discriminator ~= "done" then return told(listed) end
			told(results.success_with_list_page(listed.value.items, listed.value.list_more, { { lost_item_description = "an entry", reason = "it can't be read" } }))
		end)
	end } --: is(incomplete, folders.Folder)
	local partial, is_reported = world.value(function(told) return folders.copy_folder(incomplete, { folder = folder, name = "partial" }, nil, told) end), false
	for _, loss in ipairs(partial.data_losses) do is_reported = is_reported or loss.lost_item_description == "an entry" end
	eq(is_reported, true, "what couldn't be listed is reported")
	world.value(function(told) return folders.remove_with_contents(partial.value, told) end)
	local whole = world.value(function(told) return folders.copy_folder(inner, { folder = folder, name = "whole" }, nil, told) end)
	if folder.add_link then
		eq(#whole.data_losses, 2)
		for _, loss in ipairs(whole.data_losses) do eq(loss.lost_item_description:match("out$") and loss.reason, "it points outside of the copied folder") end
		eq(names(world, whole.value), "folder deep, link to b")
	else
		eq(#whole.data_losses, 4)
		eq(names(world, whole.value), "folder deep")
	end
	eq(read(world, list(world, list(world, whole.value).deep).b), "2")
	-- What can't be renamed can still be moved by who knows that it's a copy.
	-- Not more than was allowed.
	eq(world.ask(function(told) return folders.copy_folder(source, { folder = folder, name = "limited" }, 2000000, told) end).discriminator, "failed")
	world.value(function(told) return folders.remove_with_contents(list(world, folder).limited, told) end)
	local moved = world.value(function(told) return folders.move_file_by_copying(list(world, folder).copy, { folder = whole.value, name = "moved" }, told) end)
	eq(moved.value.file.size_bytes, #content)
	eq(names(world, folder), "folder whole")
	world.value(function(told) return folders.remove_with_contents(whole.value, told) end)
	eq(names(world, folder), "")
end

return CHECKS
