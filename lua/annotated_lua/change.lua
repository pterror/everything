-- change.lua <change file> [--write] [--list changed|handed|open|uses|text|similar|others|errors] [--no-check] [--in <folder or file>]...: changes every place of the repository that a change is about.
-- docs/changing_code.md says how a change is written. Shows briefly what it would change, what it can't decide, and what the checker finds in the result.
--   --write: saves all files, unless the checker finds new errors. Without it, nothing is written. Refuses if the standard input misses a Lua file, as the checker would
--     remove that file's exceptions in data/conventions
--   --list: prints all of one part, a line for each place, instead of a summary of everything
--   --no-check: only shows the places, for trying out a pattern
--   --in: only changes these files
-- A change can instead move files, folders or declarations (docs/changing_code.md).
-- The standard input lists the files of the repository, each followed by a zero byte: all Lua files, and all others in which an old name could be left. All paths are from its
--   root, which is the current directory.
-- It succeeds only if nothing is left to do: no new error, no old name, nothing to look at. With --write, the last line says whether it was saved.
-- change.lua --found <key> and change.lua --overlay <key> --worker: the processes that it starts
local outside = ...

-- What check.lua loads comes first: only that decides about the results of the checker, which are shared with it.
local check_program = outside.load(outside.directory .. "check.lua")
local new_checker = require("annotated_lua.checker")
local conventions = require("annotated_lua.conventions")
require("annotated_lua.workers")
require("annotated_lua.in_order")
local repository = require("pdog.conventions")
require("annotated_lua.errors")
-- check_names.lua loads these, and after `cache` nothing more of the checker can be loaded.
require("annotated_lua.vocabulary_check")
require("pdog.vocabulary")
local typed = require("annotated_lua.typed")
local list_files_on_disk = require("annotated_lua.listed")
local loaded_by_check = {}
for _, path in ipairs(outside.program_files()) do loaded_by_check[path] = true end

local names_program = outside.load(outside.directory .. "check_names.lua")
local declared = require("annotated_lua.declared")
require("annotated_lua.signatures_below")
require("annotated_lua.vocabulary_check")
require("pdog.vocabulary")
local find_names_of = require("annotated_lua.names")
require("annotated_lua.form.carry")
require("annotated_lua.form.handing")
require("annotated_lua.form.list_edits")
require("annotated_lua.form.unneeded")
local new_declaration_mover = require("annotated_lua.form.move_declarations")
local new_function_declaration_mover = require("annotated_lua.form.move_declarations_out_of_function")
local new_file_moves = require("annotated_lua.file_moves")
local new_changes = require("annotated_lua.form.changes")
local new_meaning = require("annotated_lua.form.meaning")
local old_names = require("annotated_lua.form.old_names")
local rewrite = require("annotated_lua.form.rewrite")
local same_of = require("annotated_lua.form.same")
local new_saving = require("annotated_lua.form.saving")
local source_file = require("annotated_lua.source_file")
local syntax = require("annotated_lua.syntax")
local third_party_and_generated_files = require("annotated_lua.third_party_and_generated_files")

local not_of_check, own_parts = { ["change.lua"] = true }, {}
for _, path in ipairs(outside.program_files()) do
	local own = path:sub(1, #outside.directory) == outside.directory and path:sub(#outside.directory + 1)
	if own and not loaded_by_check[path] then not_of_check[own] = true end
	own_parts[#own_parts + 1] = own and outside.sha256(outside.read(path)) or nil
end
local store = outside.cache(not_of_check, "check.lua")
if not store then
	outside.print_error("the checker has no cache: set XDG_CACHE_HOME to a folder that can be written")
	return false
end
local own_version = outside.sha256(table.concat(own_parts))

-- The checker keeps the types of all files that it has read, so it's replaced after this many files to limit its memory.
local FILES_PER_CHECKER = 150
-- Starting other processes takes longer than checking fewer files than this here.
local FEW_FILES, SHORT_SECONDS = 12, 1
local worker_count = 4

local arguments, change_path, listed, is_writing, has_check, folders, found_key, overlay_key = outside.arguments, nil, nil, false, true, {}, nil, nil
do
	local index = 1
	while arguments[index] do
		local argument = arguments[index]
		if argument == "--write" then is_writing = true
		elseif argument == "--no-check" then has_check = false
		elseif argument == "--list" or argument == "--in" or argument == "--found" or argument == "--overlay" then
			index = index + 1
			local value = arguments[index]
			if argument == "--list" then listed = value elseif argument == "--in" then folders[#folders + 1] = value:gsub("/$", "") elseif argument == "--found" then found_key = value else overlay_key = value end
		elseif argument == "--worker" then break
		elseif argument ~= "-" and not found_key then change_path = argument end
		index = index + 1
	end
	-- Only the errors, and the exceptions that go on under a new name, come from the checker, which takes longest.
	if listed and listed ~= "errors" and listed ~= "text" and not is_writing then has_check = false end
end
local function hex(bytes) return (bytes:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end)) end
local function shared_key(name) return store.entry_key("change.lua " .. name, own_version, outside.directory) end

if overlay_key then
	local overlay = store.get(shared_key("overlay")) or {}
	return check_program(setmetatable({
		arguments = { "--worker", "-", arguments[#arguments] }, cache = function() return store end,
		read = function(path) return overlay.key == overlay_key and overlay.sources[path] or outside.read(path) end,
	}, { __index = outside }))
end

---------------------------------------------------------------------------------------------------------------------
-- Saving

-- outside.programs is only there in the process that starts the others.
local saving = not found_key and new_saving(outside.programs().files) or nil
if saving then
	local count, why = saving.finish_saving()
	if why then
		outside.print_error(why)
		return false
	end
	if count then outside.print(("an earlier change was stopped while it was saved: its %d files are saved now"):format(count)) end
end

---------------------------------------------------------------------------------------------------------------------
-- The files and what is known of them

local all_paths, files, other_texts, change_text, change_label = {}, {}, {}, nil, nil
if found_key then
	for index = 1, tonumber(outside.line()) do all_paths[index] = outside.line() end
	local given = store.get(shared_key("change"))
	if not given or given.key ~= found_key then return false end
	change_text, change_label = given.text, given.label
else
	if not change_path or listed and not ({ changed = true, handed = true, open = true, uses = true, errors = true, text = true, similar = true, others = true })[listed] then
		outside.print_error("change.lua <change file> [--write] [--list changed|handed|open|uses|text|similar|others|errors] [--no-check] [--in <folder or file>]... < files")
		return false
	end
	for path in outside.input():gmatch("[^%z]+") do all_paths[#all_paths + 1] = path end
	change_text, change_label = outside.read(change_path), change_path
end
-- Nested repositories and worktrees don't count, as git doesn't list their files. Neither does the change file.
if is_writing and not found_key then
	local file_system, is_path_given = outside.programs().files, { [change_path:gsub("^%./", "")] = true }
	for _, path in ipairs(all_paths) do is_path_given[path] = true end
	local function is_in_nested_repository(path)
		for separator_position in path:gmatch("()/") do
			if file_system.status("./" .. path:sub(1, separator_position - 1) .. "/.git") then return true end
		end
		return false
	end
	local missing_lua_file_paths = {}
	for path in list_files_on_disk(file_system, ".", function(path) return path:find("%.lua$") end):gmatch("[^%z]+") do
		path = path:gsub("^%./", "")
		if not is_path_given[path] and not is_in_nested_repository(path) then missing_lua_file_paths[#missing_lua_file_paths + 1] = path end
	end
	if missing_lua_file_paths[1] then
		outside.print_error(("nothing written: --write needs every Lua file on the standard input, or the exceptions of the others would be removed. Missing: %d, such as %s. --in changes only some files.")
			:format(#missing_lua_file_paths, table.concat(missing_lua_file_paths, ", ", 1, math.min(3, #missing_lua_file_paths))))
		return false
	end
end
for _, path in ipairs(all_paths) do
	if not third_party_and_generated_files.is_third_party_path(repository, path) then
		local list = path:find("%.lua$") and files or other_texts
		list[#list + 1] = path
	end
end

local sources, hashes = {}, {}
local function read(path)
	sources[path] = sources[path] or outside.read(path)
	hashes[path] = hashes[path] or outside.sha256(sources[path])
	return sources[path], hashes[path]
end

local check, checked_count, target, target_facts, target_at = nil, 0, nil, nil, nil
local known_failures = {}
local find_names = find_names_of(repository, outside.names, files)
local world = {
	read = function(path) return (read(path)) end,
	hash_of = function(path) return hex((select(2, read(path)))) end,
	is_typed = function(path) return typed(repository, path) == true end,
	find_names = find_names, globals = repository.provided.globals, check = function() return check end,
	outside = outside, compare = same_of(outside.compile).compare,
}
do
	local _, resolve = find_names_of(repository, outside.names, files)
	world.resolve = function(path, name)
		local good, found = pcall(resolve, path, name)
		return good and found or nil
	end
end
-- Which file a module's name stands for depends on which files there are.
local paths_id = outside.sha256(table.concat(files, "\0"))
-- What all files say about which type extends which. The checker only counts what a file and those that it requires say, and here it counts everywhere.
do
	local above, parts = {}, {}
	for _, path in ipairs(files) do
		local source, hash = read(path)
		if source:find("extends(", 1, true) and world.is_typed(path) then
			local key = store.entry_key("change.lua extends " .. path, own_version, paths_id, hash)
			local list = store.get(key)
			if not list then
				local all, chunk = declared.start(), syntax.parse(source)
				if chunk then all.add(path, chunk, (find_names(path, chunk)), false) end
				list = {}
				for index, one in ipairs(all.extensions()) do list[index] = { one[1] .. ":" .. one[2], one[3] .. ":" .. one[4] } end
				store.put(key, list)
			end
			for _, one in ipairs(list) do
				above[one[1]] = above[one[1]] or {}
				table.insert(above[one[1]], one[2])
				parts[#parts + 1] = one[1] .. " " .. one[2]
			end
		end
	end
	world.above, world.extensions_id = above, hex(outside.sha256(table.concat(parts, "\0")))
end
local meaning = new_meaning(world)
local changes = new_changes(meaning, world)

-- What a file and all that its types depend on is called in the store, or nil if a file without errors isn't known there
local kept_at = {}
local function find_kept(paths)
	local probe = new_checker(repository, outside.names, files, read, false, store, { wants_facts = function(path, at)
		kept_at[path] = at
		return false
	end, take_facts = function() end, find_failed = function() end, keep_failed = function() end, pause = function() end })
	probe.find_kept(paths)
end
local required = {}
local function requires_of(path)
	if not required[path] then
		local source, hash = read(path)
		local key = store.entry_key("change.lua requires " .. path, own_version, paths_id, hash)
		local list = store.get(key)
		if not list then
			list = {}
			local chunk = syntax.parse(source)
			for index, one in ipairs(chunk and find_names(path, chunk).requires or {}) do list[index] = one.file end
			store.put(key, list)
		end
		required[path] = list
	end
	return required[path]
end
-- How many files each file requires, also over others, and which files require one so
local depths, dependents = {}, nil
local function depth_of(path)
	if not depths[path] then
		local has, waiting, count = { [path] = true }, { path }, 0
		while waiting[1] do
			for _, other in ipairs(requires_of(table.remove(waiting))) do
				if not has[other] then has[other], waiting[#waiting + 1], count = true, other, count + 1 end
			end
		end
		depths[path] = count
	end
	return depths[path]
end
local function dependents_of(path)
	if not dependents then
		dependents = {}
		for _, other in ipairs(files) do
			for _, one in ipairs(requires_of(other)) do
				dependents[one] = dependents[one] or {}
				table.insert(dependents[one], other)
			end
		end
	end
	local has, waiting = { [path] = true }, { path }
	while waiting[1] do
		for _, other in ipairs(dependents[table.remove(waiting)] or {}) do
			if not has[other] then has[other], waiting[#waiting + 1] = true, other end
		end
	end
	return has
end
-- What stands for a file and all that its types depend on. The checker keeps nothing of a file with errors, and most files without types have some.
local function at_of(path)
	if not kept_at[path] then
		local has, waiting = { [path] = true }, { path }
		while waiting[1] do
			for _, other in ipairs(requires_of(table.remove(waiting))) do
				if not has[other] then has[other], waiting[#waiting + 1] = true, other end
			end
		end
		local parts = { paths_id, path }
		for _, one in ipairs(files) do
			if has[one] then parts[#parts + 1] = select(2, read(one)) end
		end
		kept_at[path] = outside.sha256(table.concat(parts))
	end
	return kept_at[path]
end
local function answers_key(path) return store.entry_key("change.lua answers " .. path, own_version, at_of(path)) end
-- The files that were opened last, as meaning.lua has them. opened_count: the bytes of their sources
local opened, opened_count = {}, 0
local function facts_of(path)
	if not check or checked_count >= FILES_PER_CHECKER or check.is_done(path) then
		-- They can have types of the checker that goes, and so all of its memory.
		opened, opened_count = {}, 0
		check, checked_count = new_checker(repository, outside.names, files, read, false, store, {
			wants_facts = function(checked_path) return checked_path == target end,
			take_facts = function(checked_path, facts, at)
				if checked_path == target then target_facts, target_at = facts, at end
			end,
			find_failed = function(checked_path) return known_failures[checked_path] end,
			keep_failed = function(checked_path, failure) known_failures[checked_path] = failure end,
			pause = function() end,
		}), 0
	end
	target, target_facts, target_at, checked_count = path, nil, nil, checked_count + 1
	check(path)
	target = nil
	kept_at[path] = kept_at[path] or target_at
	return target_facts or false
end

local function line_of(source, from) return tostring(source_file.place(source, from)):match("^%d+") end
local function one_line(text, most)
	text = text:gsub("%s+", " ")
	if #text <= most then return text end
	local last = most - 3
	-- No part of a character
	while last > 0 and text:find("^[\128-\191]", last + 1) do last = last - 1 end
	return text:sub(1, last) .. "..."
end
-- Two texts in a line, without most of what is the same at their start
local function before_and_after(old, new)
	old, new = old:gsub("%s+", " "), new:gsub("%s+", " ")
	local same = 0
	while same < #old and old:byte(same + 1) == new:byte(same + 1) do same = same + 1 end
	-- The start of a word or of a character is a place to begin.
	local from = same > 60 and old:find("%f[%w_]", same - 30) or 1
	local start = from > 1 and from <= same and "..." or ""
	if start == "" then from = 1 end
	return one_line(start .. old:sub(from), 100) .. " -> " .. one_line(start .. new:sub(from), 120)
end
local function line_at(source, from)
	while from > 1 and source:byte(from - 1) ~= 10 do from = from - 1 end
	return one_line(source:match("[^\n]*", from), 80)
end
-- The same, but with what stands at `from` in it
local function line_around(source, from)
	local start = from
	while start > 1 and source:byte(start - 1) ~= 10 do start = start - 1 end
	if from - start < 50 then return line_at(source, from) end
	local near = from - 30
	-- No part of a character
	while source:find("^[\128-\191]", near) do near = near + 1 end
	return "..." .. one_line(source:match("[^\n]*", near), 77)
end

-- What the change finds in a file, as data that another process can hand over:
--   { places = { step, line, text, shape }[], open = { reason, line, text, from, to, step? }[], uses = { title, line, text, from, to }[], source?, pieces?, others, renamed }. source, pieces: the new one, if
--   there is one, as in changes.lua. others: as there. renamed: { [name] = true }: of old_names.lua
local change
-- Stands for the change and for the modules that it names
local change_id
-- Gives what ask(file) gives. Only if that needs facts is the file checked.
local function look(path, ask)
	local file = opened[path]
	if not file then
		local source = world.read(path)
		-- Their trees take much more memory than their sources.
		if opened_count + #source > 8000000 then opened, opened_count = {}, 0 end
		file = { path = path, source = source, is_typed = world.is_typed(path), answers = store.get(answers_key(path)) or {}, chunk = (syntax.parse(source)) }
		opened[path], opened_count = file, opened_count + #source
	end
	-- Types of an earlier checker can't be compared with those of this one.
	if rawget(file, "checker") ~= check then file.facts, file.checker = nil, nil end
	local function run()
		if file.chunk then meaning.open(file) end
		return ask(file)
	end
	local good, found = pcall(run)
	if not good then
		if found ~= meaning.NEEDS_FACTS then error(found, 0) end
		file.facts = facts_of(path)
		file.checker = check
		if file.facts then file.chunk = file.facts.chunk end
		found = run()
	end
	if rawget(file, "has_new_answers") then
		store.put(answers_key(path), file.answers, true)
		file.has_new_answers = nil
	end
	return found
end
-- carried?: { edits, text_of } of carry.lua for this file. Without it, a file with places that need something handed isn't written yet, and the result only has needs_handing = true
local function look_at(path, carried)
	local key = store.entry_key("change.lua found " .. path, own_version, change_id, at_of(path))
	local known = not carried and store.get(key)
	if known then return known end
	local source = world.read(path)
	local result = { places = {}, open = {}, uses = {}, others = {}, renamed = {}, renamed_locals = {} }
	local function leave(reason, from, to) table.insert(result.open, { reason = reason, line = source_file.line(source, from), text = one_line(source:sub(from, to), 80), from = from, to = to }) end
	local is_lua = true
	local found, new_source, pieces, refused, written = unpack(look(path, function(file)
		is_lua = file.chunk ~= nil
		if not is_lua then return {} end
		local found = changes.scan(change, file)
		local to_write = {}
		for _, place in ipairs(found.places) do
			if place.step.plan then
				to_write[#to_write + 1] = place
				result.needs_handing = result.needs_handing or not carried and place.step.plan.has_handed or nil
			end
		end
		for _, edit in ipairs(carried and carried.edits or {}) do to_write[#to_write + 1] = edit end
		if to_write[1] and not repository.named_by_others[path] and not result.needs_handing then return { found, changes.write(change, file, to_write, carried) } end
		return { found, nil, nil, {}, {} }
	end), 1, 5)
	if not is_lua then
		leave("the file can't be read as Lua", 1, 1)
		return result
	end
	if result.needs_handing then
		store.put(key, result)
		return result
	end
	if carried then result.refused = refused end

	-- A name that a step can't decide about, or that no step has in this form, is settled if another one has replaced it.
	local move = written[1] and changes.new_mover(pieces) or function(at) return at end
	for _, one in ipairs(found.open) do
		if not one.step.find.root.hole or move(one.from) then leave(one.reason, one.from, one.to) end
	end
	for _, one in ipairs(refused) do
		if one.step then
			leave(one.reason, one.from, one.to)
			result.open[#result.open].step = one.step.index
		end
	end
	for _, one in ipairs(found.uses) do
		if move(one.from) then
			result.uses[#result.uses + 1] = { title = one.reason and "perhaps " .. one.symbol.key .. ": " .. one.reason or one.symbol.key, line = source_file.line(source, one.from), text = line_at(source, one.from), from = one.from, to = one.to }
		end
	end
	result.others, result.renamed = found.others, found.renamed
	for _, place in ipairs(found.places) do
		if place.step.finds_only then
			result.places[#result.places + 1] = { step = place.step.index, line = source_file.line(source, place.from), text = one_line(source:sub(place.from, place.to), 100), shape = path }
		elseif repository.named_by_others[path] then
			leave("the file " .. repository.named_by_others[path], place.from, place.to)
		end
	end
	for _, place in ipairs(written) do
		if place.step then
		local shape = { tostring(place.node and place.node.type) }
		for _, edit in ipairs(place.edits) do
			for _, part in ipairs(edit.parts) do shape[#shape + 1] = type(part) == "string" and part or "$" end
		end
		local scope_from, scope_to = nil, nil
		look(path, function(file)
			local declaration = changes.local_renamed_by_place(file, place)
			if declaration then scope_from, scope_to = changes.scope_of_local(file, declaration) end
		end)
		old_names.renamed(source, place.edits, place.module_locals, function(name)
			if scope_from then
				result.renamed_locals[#result.renamed_locals + 1] = { name = name, from = scope_from, to = scope_to }
			else
				result.renamed[name] = true
			end
		end)
		result.places[#result.places + 1] = { step = place.step.index, line = source_file.line(source, place.from), shape = table.concat(shape, "|"),
			text = before_and_after(source:sub(place.from, place.to), (rewrite.apply(source, place.edits, place.from, place.to))) }
		end
	end
	if written[1] and new_source ~= source then result.source, result.pieces = new_source, pieces end
	if not carried then store.put(key, result) end
	return result
end

local problems
change, problems = changes.load(change_text, change_label)
if not change then
	for _, problem in ipairs(problems) do
		outside.print_error(problem.source and source_file.show(problem, function() return problem.source end) or problem.file .. ": error: " .. problem.message)
	end
	return false
end

do
	local parts = { change_text }
	for name, module in require("annotated_lua.in_order")(change.modules) do
		local path = world.resolve(change_label, module) or world.resolve("lua/", module)
		parts[#parts + 1] = name .. " " .. path .. " " .. world.hash_of(path)
	end
	parts[#parts + 1] = world.extensions_id
	change_id = outside.sha256(table.concat(parts, "\0"))
end

-- A file is told as its path, after what stands for it in the store.
if found_key then
	local answer, number = outside.writer(), arguments[#arguments]
	for text in outside.line do
		local at, path = text:match("^(%x*) (.*)$")
		kept_at[path] = at ~= "" and at:gsub("%x%x", function(digits) return string.char(tonumber(digits, 16)) end) or nil
		-- What goes wrong here goes wrong again where it's reported.
		pcall(look_at, path)
		answer(number .. " " .. path)
	end
	return true
end

---------------------------------------------------------------------------------------------------------------------
-- All files that the change can be about

local function is_chosen(path)
	for _, folder in ipairs(folders) do if path == folder or path:sub(1, #folder + 1) == folder .. "/" then return true end end
	return not folders[1]
end
local concerned, results, carried = {}, {}, nil
-- For carry.lua. The types of a file only come from those that it requires. One without types can get anything.
local knowing = {}
local function files_knowing(path)
	if not knowing[path] then
		local has, list = dependents_of(path), {}
		for _, other in ipairs(files) do
			if has[other] or not world.is_typed(other) then list[#list + 1] = other end
		end
		knowing[path] = list
	end
	return knowing[path]
end
-- A file that was read for another one has to be checked again for its facts, so those that others require come first.
local function in_checking_order(paths)
	table.sort(paths, function(one, other)
		if depth_of(one) ~= depth_of(other) then return depth_of(one) < depth_of(other) end
		return one < other
	end)
	return paths
end
-- What moving does besides changing texts. new_path_of[path]: where a file goes. created[path]: a new module
local new_path_of, created, moved_declarations = {}, {}, {}
if not (change.moved_files_and_folders or change.moved_declarations) then
for _, path in ipairs(files) do
	if is_chosen(path) and changes.may_concern(change, world.read(path)) then concerned[#concerned + 1] = path end
end
find_kept(concerned)
local first_left = nil
-- Whether the change can go on there. What fails is a mistake in it, such as in a condition.
local function find_in(path)
	local is_good, result = pcall(look_at, path)
	if is_good then results[path] = result else outside.print_error(tostring(result)) end
	return is_good
end
do
	-- Other processes only pay where there is much to do.
	local start = outside.clock()
	for index, path in ipairs(concerned) do
		if worker_count > 1 and #concerned - index >= FEW_FILES and outside.clock() - start > SHORT_SECONDS then
			first_left = index
			break
		end
		if not find_in(path) then return false end
	end
end
if first_left then
	local key = hex(outside.sha256(change_text .. "\0" .. outside.unix_time()))
	store.put(shared_key("change"), { key = key, text = change_text, label = change_label }, true)
	local started = outside.start_workers(worker_count, { "--found", key })
	if started then
		for index = 1, worker_count do
			started.send(index, tostring(#all_paths))
			for _, path in ipairs(all_paths) do started.send(index, path) end
		end
		local next_index, busy = first_left, 0
		local function tell(index)
			local path = concerned[next_index]
			if path then
				started.send(index, hex(kept_at[path] or "") .. " " .. path)
				next_index, busy = next_index + 1, busy + 1
			end
		end
		for index = 1, worker_count do tell(index) end
		while busy > 0 do
			local index, text = started.receive()
			if not index then break end
			busy = busy - 1
			if text ~= "" then tell(index) end
		end
		started.stop()
	end
	for index = first_left, #concerned do
		if not find_in(concerned[index]) then return false end
	end
end

---------------------------------------------------------------------------------------------------------------------
-- What is handed down to the places that need it

do
	local seeds, planned = {}, {}
	-- What the steps do in a file, as carry.lua asks for it
	local function places_of(path)
		if not planned[path] then
			local result = results[path]
			planned[path] = result and (result.places[1] or result.needs_handing) and look(path, function(file)
				local places = {}
				for _, place in ipairs(changes.scan(change, file).places) do
					if place.step.plan then places[#places + 1] = place end
				end
				return changes.plan_places(file, places)
			end) or {}
		end
		return planned[path]
	end
	local has_result = {}
	for _, path in ipairs(concerned) do
		has_result[path] = true
		for _, one in ipairs(results[path].needs_handing and places_of(path) or {}) do
			if one.needs[1] then seeds[#seeds + 1] = { key = one.key, path = path, from = one.from, to = one.to, needs = one.needs, gone = one.gone } end
		end
	end
	if seeds[1] then
		local function write(path, edits, text_of)
			local function refuse_all(reason)
				local all = {}
				for _, edit in ipairs(edits) do all[#all + 1] = { key = edit.key, reason = reason } end
				return all
			end
			if edits[1] and not is_chosen(path) then return refuse_all("the file isn't one of those that --in names") end
			if edits[1] and repository.named_by_others[path] then return refuse_all("the file " .. repository.named_by_others[path]) end
			results[path] = look_at(path, { edits = edits, text_of = text_of })
			if not has_result[path] then has_result[path], concerned[#concerned + 1] = true, path end
			return results[path].refused
		end
		carried = changes.carry(change.handed, seeds, { files_knowing = files_knowing, in_checking_order = in_checking_order, look = look, requires_of = requires_of, files = files, other_files = other_texts, places = places_of, write = write })
		table.sort(concerned)
	end
end

else

---------------------------------------------------------------------------------------------------------------------
-- Moving files, folders and declarations

if folders[1] then
	outside.print_error("--in only limits 'steps': what is moved is moved everywhere")
	return false
end
-- Each move is shown as a step.
local function add_move(find, write)
	change.steps[#change.steps + 1] = { index = #change.steps + 1, find = { text = find }, write = { text = write } }
end
local function result_of(path)
	if not results[path] then
		results[path], concerned[#concerned + 1] = { places = {}, open = {}, uses = {}, others = {}, renamed = {} }, path
	end
	return results[path]
end
-- The source of a move out of a function gets the constructor from the composition root: each function on the way is handed it by those that call it (form/carry.lua). Writes the
-- new sources of all these files into planned.results. What can't be handed on is in `carried`, and nothing is saved then.
local function hand_constructor_down(planned)
	local constructor = planned.constructor
	local source_file_path, call_position = constructor.source_file_path, constructor.constructor_call_position
	local composition_root_condition = nil
	for _, convention in ipairs(repository.conventions) do composition_root_condition = composition_root_condition or convention.composition_root_condition end
	local constructor_to_carry, why = changes.constructor_to_hand_down(constructor, composition_root_condition)
	if not constructor_to_carry then return why end
	local modules_by_local_name = { [constructor.implementation_local_name] = constructor.implementation_module }
	for local_name, module in pairs(constructor.modules_of_constructor_type) do modules_by_local_name[local_name] = module end
	local handing_change = { modules = modules_by_local_name, steps = {}, created_module_names = { [constructor.implementation_local_name] = true, [constructor.interface_local_name] = true } }
	-- Only the implementation is used while the program runs.
	handing_change.annotation_module_names = {}
	for local_name in pairs(constructor.modules_of_constructor_type) do handing_change.annotation_module_names[local_name] = true end
	local need_key = source_file_path .. ":constructor"
	local constructor_parts, handed_sources_by_path = nil, {}
	local function constructor_places_in_file(path)
		if path ~= source_file_path then return {} end
		return { { key = need_key, from = call_position, to = call_position, names = {}, keeps = function() return true end, is_in_hole = function() return false end } }
	end
	local function write_handed_file(path, edits, text_of)
		if path == source_file_path then constructor_parts = text_of(need_key, constructor.constructor_name, call_position) end
		if not edits[1] then handed_sources_by_path[path] = nil return {} end
		if repository.named_by_others[path] then
			local refused = {}
			for _, edit in ipairs(edits) do refused[#refused + 1] = { key = edit.key, reason = "the file " .. repository.named_by_others[path] } end
			return refused
		end
		local places = {}
		for index, edit in ipairs(edits) do places[index] = edit end
		local new_source, pieces, refused = unpack(look(path, function(file) return { changes.write(handing_change, file, places, { edits = edits, text_of = text_of }) } end), 1, 4)
		handed_sources_by_path[path] = { source = new_source, pieces = pieces }
		return refused
	end
	carried = changes.carry(constructor_to_carry, { { key = need_key, path = source_file_path, from = call_position, to = call_position, needs = { { name = constructor.constructor_name, at = call_position } }, gone = {} } },
		{ files_knowing = files_knowing, in_checking_order = in_checking_order, look = look, requires_of = requires_of, files = files, other_files = other_texts, places = constructor_places_in_file, write = write_handed_file })

	for path, one in pairs(handed_sources_by_path) do
		planned.results[path] = planned.results[path] or { places = {}, uses = {} }
		local result = planned.results[path]
		result.source, result.pieces = one.source, one.pieces
		if path ~= source_file_path then result.places[#result.places + 1] = { move = 1, line = "1", text = "hands on " .. constructor.constructor_name } end
	end
	if not constructor_parts then return nil end

	-- The call, and the other edits of the source, on top of what was handed down to it
	local original = world.read(source_file_path)
	local handed_result = handed_sources_by_path[source_file_path] or { source = original, pieces = { { old_from = 1, old_to = #original, new_from = 1 } } }
	local new_position = changes.new_mover(handed_result.pieces)
	local constructor_expression_parts, added_requires = {}, {}
	for index, part in ipairs(constructor_parts) do
		if type(part) == "table" then
			added_requires[part.module] = true
			constructor_expression_parts[index] = part.module
		else
			constructor_expression_parts[index] = part
		end
	end
	local edits = { { from = call_position, to = call_position - 1, parts = { constructor.call_text_before_constructor .. table.concat(constructor_expression_parts) .. constructor.call_text_after_constructor } } }
	for name in pairs(added_requires) do
		edits[#edits + 1] = { from = constructor.added_require_position, to = constructor.added_require_position - 1, parts = { ("local %s = require(\"%s\")\n"):format(name, modules_by_local_name[name]) } }
	end
	for _, edit in ipairs(planned.source_file_edits) do edits[#edits + 1] = edit end
	for index, edit in ipairs(edits) do
		local from = new_position(edit.from)
		local to = edit.to < edit.from and from and from - 1 or new_position(edit.to)
		if not from or not to then return "what is handed down to " .. source_file_path .. " changes text that also moves" end
		edits[index] = { from = from, to = to, parts = edit.parts, place = "move", order = index }
	end
	table.sort(edits, function(one, other)
		if one.from ~= other.from then return one.from < other.from end
		if one.to ~= other.to then return one.to < other.to end
		return one.order < other.order
	end)
	local new_source, pieces = rewrite.apply(handed_result.source, edits)
	local code, compile_failure = outside.compile(new_source)
	local result = planned.results[source_file_path]
	result.source, result.pieces = new_source, changes.join_rewrite_pieces(handed_result.pieces, pieces)
	if not code then result.reasons_to_stay = { "LuaJIT can't compile the new " .. source_file_path .. ": " .. tostring(compile_failure) } end
	return nil
end

if change.moved_files_and_folders then
	local moves = new_file_moves(repository, outside.names, all_paths)
	local lines = {}
	for old, new in require("annotated_lua.in_order")(change.moved_files_and_folders) do
		lines[#lines + 1] = tostring(old) .. " " .. tostring(new)
		add_move(tostring(old), tostring(new))
	end
	local new_path_by_path, mistakes = moves.plan_moves(table.concat(lines, "\n"))
	if mistakes[1] then
		for _, message in ipairs(mistakes) do outside.print_error(message) end
		return false
	end
	-- The files of others stay where they came to: what loads them, such as LuaJIT its "jit." modules, finds them by path, and their module names aren't rewritten.
	local refused = {}
	for old, new in require("annotated_lua.in_order")(new_path_by_path) do
		if third_party_and_generated_files.is_third_party_path(repository, old) or third_party_and_generated_files.is_third_party_path(repository, new) then
			refused[#refused + 1] = ("%s can't be moved to %s: %s has files of others, which stay as they came"):format(old, new, table.concat(repository.foreign, ", "))
		end
	end
	if refused[1] then
		for _, message in ipairs(refused) do outside.print_error(message) end
		return false
	end
	-- The step that a moved file is listed under: its own, or that of the innermost folder
	local function step_of(path)
		local best, length = 1, 0
		for index, step in ipairs(change.steps) do
			local old = step.find.text
			if old == path then return index end
			if old:sub(-1) == "/" and path:sub(1, #old) == old and #old > length then best, length = index, #old end
		end
		return best
	end
	for _, path in ipairs(all_paths) do
		if not third_party_and_generated_files.is_third_party_path(repository, path) then
			local before = read(path)
			local new_path = new_path_by_path[path]
			if new_path then
				new_path_of[path] = new_path
				table.insert(result_of(path).places, { step = step_of(path), line = "1", text = path .. " -> " .. new_path, shape = path })
			end
			-- Binary files name none of our files.
			if not before:find("%z") then
				local after, count, unclear, pieces = moves.update_source(path, before, new_path_by_path)
				if count > 0 then
					local result = result_of(path)
					result.source, result.pieces = after, pieces
					if not new_path then
						table.insert(result.places, { step = 1, line = source_file.line(before, pieces[1] and pieces[1].old_to or 1), text = ("%d references to what moved"):format(count), shape = "reference" })
					end
				end
				for _, one in ipairs(unclear) do
					table.insert(result_of(path).open, { reason = one.reason, line = source_file.line(before, one.from), text = one.text })
				end
			end
		end
	end
	-- What the conventions say about a file holds for it under its new name. The worker processes read them from the disk, so none are started then.
	for old, new in pairs(new_path_of) do
		for _, set in ipairs({ repository.untyped, repository.unrestricted_files, repository.named_by_others }) do
			if set[old] then set[new], worker_count = set[old], 1 end
		end
	end
else
	local reader = { files = files, read = world.read, find_names = find_names, resolve = world.resolve, facts = facts_of, compile = outside.compile,
		types = function() return check.types end,
		type_named = function(path, name)
			local file = check.file(path)
			if not name then return file and file.type_names and file.type_names() or {} end
			return file and file.type_named(name)
		end }
	local out_of_function = nil
	for _, move in ipairs(change.moved_declarations) do out_of_function = out_of_function or type(move) == "table" and move.source_function and move end
	local planned, why
	if not out_of_function then
		planned, why = new_declaration_mover(reader)(change.moved_declarations)
	elseif #change.moved_declarations > 1 then
		why = "a move out of a function is the only move of its change"
	else
		planned, why = new_function_declaration_mover(reader)(out_of_function)
	end
	if not planned then
		outside.print_error(why)
		return false
	end
	for _, move in ipairs(change.moved_declarations) do
		add_move(move.source_module .. (move.source_function and " " .. move.source_function or "") .. ": " .. table.concat(move.declaration_names, ", "), move.destination_module)
	end
	local handed_down_failure = nil
	if planned.constructor and not planned.problems[1] then handed_down_failure = hand_constructor_down(planned) end
	if handed_down_failure then
		outside.print_error(handed_down_failure)
		return false
	end
	for path, one in require("annotated_lua.in_order")(planned.results) do
		local result = result_of(path)
		if one.source then result.source, result.pieces = one.source, one.pieces end
		for _, reason in ipairs(one.reasons_to_stay or {}) do table.insert(result.open, { reason = reason, line = "1", text = path, from = 0, to = 0 }) end
		for _, place in ipairs(one.places) do result.places[#result.places + 1] = { step = place.move, line = place.line, text = one_line(place.text, 100), shape = path } end
		for _, use in ipairs(one.uses) do result.uses[#result.uses + 1] = { title = use.reason, line = use.line, text = one_line(use.text, 80), from = 0, to = 0 } end
	end
	for _, one in ipairs(planned.problems) do
		table.insert(result_of(one.path).open, { reason = one.reason, line = one.line, text = one_line(one.text, 80), from = 0, to = 0 })
	end
	created = planned.created
	for path in pairs(created) do result_of(path) end
	if not planned.problems[1] then
		for _, one in ipairs(planned.renamed) do
			change.old_names[one.source_module:match("[^.]*$") .. "." .. one.name] = "name"
			moved_declarations[#moved_declarations + 1] = one
		end
	end
end
table.sort(concerned)
end

---------------------------------------------------------------------------------------------------------------------
-- What to show

local changed, moves, place_count, place_files = {}, {}, 0, 0
-- groups[part] = { order, by_key = { [key] = { title, places = { text }[], count, files } } }
local function new_groups() return { order = {}, by_key = {}, count = 0 } end
local parts = { handed = new_groups(), changed = new_groups(), open = new_groups(), uses = new_groups(), errors = new_groups(), text = new_groups(), similar = new_groups(), others = new_groups() }
-- shape?: what is like in several places. The examples are of different shapes as far as there are any.
local function add(part, title, path, line, detail, shape)
	local groups = parts[part]
	local group = groups.by_key[title]
	if not group then
		group = { title = title, places = {}, count = 0, files = 0, shapes = {} }
		groups.by_key[title], groups.order[#groups.order + 1] = group, group
	end
	if group.last_path ~= path then group.files, group.last_path = group.files + 1, path end
	group.count, groups.count = group.count + 1, groups.count + 1
	shape = shape or path
	if listed == part or not group.shapes[shape] and #group.places < 3 then group.places[#group.places + 1] = { path = path, line = line, detail = detail } end
	group.shapes[shape] = true
end
local generators, generated_count = {}, 0
for _, path in ipairs(concerned) do
	local result = results[path]
	for _, one in ipairs(result.open) do add("open", one.reason, path, one.line, one.text) end
	for _, one in ipairs(result.uses) do add("uses", one.title, path, one.line, one.text) end
	for _, one in ipairs(result.places) do
		local step = change.steps[one.step]
		add("changed", ("step %d: %s"):format(one.step, one_line(step.find.text, 80)) .. (step.write and " -> " .. one_line(step.write.text, 80) or ""), path, one.line, one.text, one.shape)
	end
	place_count, place_files = place_count + #result.places, place_files + (result.places[1] and 1 or 0)
	if result.source then
		changed[path], moves[path] = result.source, changes.new_mover(result.pieces)
		local source = world.read(path)
		if third_party_and_generated_files.is_generated_source(repository, source) then
			local program = source:match("^[^\n]*by (lua/[%w_/]+%.lua)") or "a program"
			generators[program], generated_count = (generators[program] or 0) + 1, generated_count + 1
		end
	end
end
-- Where files are moved or new, from here on `changed` has each under the path that it has afterwards.
local removed_paths = {}
do
	local function identity(at) return at end
	local moved_texts = {}
	for old, new in pairs(new_path_of) do
		moved_texts[new] = { text = changed[old] or world.read(old), mover = moves[old] or identity }
	end
	for old in pairs(new_path_of) do changed[old], moves[old], removed_paths[old] = nil, nil, true end
	for new, one in pairs(moved_texts) do changed[new], moves[new], removed_paths[new] = one.text, one.mover, nil end
	for path, text in pairs(created) do changed[path], moves[path] = text, function() return nil end end
end
-- The Lua files afterwards
local files_after = {}
for _, path in ipairs(files) do
	if not new_path_of[path] then files_after[#files_after + 1] = path end
end
for _, new in pairs(new_path_of) do
	if new:find("%.lua$") then files_after[#files_after + 1] = new end
end
for path in pairs(created) do files_after[#files_after + 1] = path end
table.sort(files_after)
for _, one in ipairs(carried and carried.takers or {}) do
	local record = one.is_field and one.info.record
	add("handed", "'" .. one.thing.name .. "'", one.path, source_file.line(world.read(one.path), one.from), one.info.name .. (record and ", in " .. record.type_name or "") .. (one.name ~= one.thing.name and ", as " .. one.name or ""))
end
for _, one in ipairs(carried and carried.goes or {}) do add("handed", "goes, as nothing needs it any more", one.path, source_file.line(world.read(one.path), one.from), one.what) end
for _, one in ipairs(carried and carried.kept or {}) do add("open", one.reason, one.path, source_file.line(world.read(one.path), one.from), line_around(world.read(one.path), one.from)) end
for _, one in ipairs(carried and carried.causes or {}) do
	add("open", one.reason, one.path, source_file.line(world.read(one.path), one.from), ("%s  (%d places wait for this)"):format(line_around(world.read(one.path), one.from), one.count))
end
for _, one in ipairs(carried and carried.perhaps or {}) do add("uses", one.reason, one.path, source_file.line(world.read(one.path), one.from), line_around(world.read(one.path), one.from)) end

---------------------------------------------------------------------------------------------------------------------
-- The checker over the result

-- The errors with these sources in place of the files, and what is declared there
local function check_all(new_sources, paths)
	local errors, declared = {}, {}
	local function read_new(path) return new_sources[path] or outside.read(path) end
	local overlay_id
	local function run(program, program_arguments)
		program(setmetatable({
			arguments = program_arguments, input = function() return table.concat(paths, "\0") .. "\0" end, read = read_new, cache = function() return store end,
			print = function() end, print_error = function() end,
			start_workers = function(count, worker_arguments)
				if not overlay_id then
					overlay_id = outside.sha256(change_text .. "\0" .. outside.unix_time() .. "\0" .. tostring(next(new_sources)))
					overlay_id = hex(overlay_id)
					store.put(shared_key("overlay"), { key = overlay_id, sources = new_sources }, true)
				end
				return outside.start_workers(count, { "--overlay", overlay_id, unpack(worker_arguments) })
			end,
			take_result = function(found, all)
				for _, one in ipairs(found) do errors[#errors + 1] = one end
				for each, list in pairs(all) do declared[each] = list end
				return true
			end,
		}, { __index = outside }))
	end
	run(check_program, { "--workers", tostring(worker_count), "--all" })
	local has_type_errors = errors[1] ~= nil
	run(names_program, {})
	-- What check.lua finds for the conventions is only all there without errors.
	if has_type_errors then declared["function"], declared.undeclared_interface, declared.loaded_implementation = nil, nil, nil end
	return errors, declared
end

-- An exception for a declaration that moves to another module goes along.
local function move_exceptions()
	local lists = {}
	local destination_of = {}
	for _, one in ipairs(moved_declarations) do
		destination_of[one.source_path] = destination_of[one.source_path] or {}
		destination_of[one.source_path][one.name] = one.destination_path
	end
	for _, convention in ipairs(moved_declarations[1] and repository.conventions or {}) do
		if convention.except then
			local text = outside.read(convention.except)
			local after_text = text:gsub("[^\n]+", function(line)
				local place, names = line:match("^([^#:][^:]*):%s*(.*)$")
				if not place then return nil end
				local path, type_name = place:match("^(%S+) (%S+)$")
				local own = destination_of[path or place]
				if not own then return nil end
				if type_name then return own[type_name] and own[type_name] .. " " .. type_name .. ": " .. names or nil end
				local order, by_place = {}, {}
				for name in names:gmatch("%S+") do
					local plain = name:gsub("%%(%x%x)", function(digits) return string.char(tonumber(digits, 16)) end)
					local now = own[plain] or own[plain:match("([%w_]+)$") or ""] or place
					if not by_place[now] then by_place[now], order[#order + 1] = {}, now end
					table.insert(by_place[now], name)
				end
				for index, now in ipairs(order) do order[index] = now .. ": " .. table.concat(by_place[now], " ") end
				return table.concat(order, "\n")
			end)
			if after_text ~= text then lists[convention.except] = after_text end
		end
	end
	return lists
end

-- The lists of exceptions name files, types, members and functions. An exception goes on to hold for the same declaration under its new name.
local function carry_exceptions(before, after, updated_exception_list_texts)
	local lists = {}
	for _, convention in ipairs(repository.conventions) do
		local old, new = before[convention.each], after[convention.each]
		if convention.except and old and new then
			local old_by_file, new_by_file, new_name = {}, {}, {}
			for _, pair in ipairs({ { old, old_by_file }, { new, new_by_file } }) do
				for _, one in ipairs(pair[1]) do
					if changed[one.file] then
						pair[2][one.file] = pair[2][one.file] or {}
						table.insert(pair[2][one.file], one)
					end
				end
			end
			for path, list in pairs(old_by_file) do
				local now = new_by_file[path] or {}
				local at = {}
				for _, one in ipairs(now) do at[one.from] = one end
				for index, one in ipairs(list) do
					local moved_to = moves[path](one.from)
					local same = moved_to and at[moved_to] or #list == #now and now[index] or nil
					if same then new_name[conventions.place_of(one) .. "\0" .. one.name] = { conventions.place_of(same), same.name } end
				end
			end
			-- A move has already rewritten paths in the list, and that has to stay.
			local text = updated_exception_list_texts[convention.except] or changed[convention.except] or outside.read(convention.except)
			local after_text = text:gsub("[^\n]+", function(line)
				local place, names = line:match("^([^#:][^:]*):%s*(.*)$")
				if not place then return nil end
				local order, by_place, is_other = {}, {}, false
				for escaped in names:gmatch("%S+") do
					local name = escaped:gsub("%%(%x%x)", function(digits) return string.char(tonumber(digits, 16)) end)
					local now = new_name[place .. "\0" .. name] or { place, name }
					is_other = is_other or now[1] ~= place or now[2] ~= name
					if not by_place[now[1]] then by_place[now[1]], order[#order + 1] = {}, now[1] end
					table.insert(by_place[now[1]], conventions.escape(now[2]))
				end
				if not is_other then return nil end
				for index, own in ipairs(order) do order[index] = own .. ": " .. table.concat(by_place[own], " ") end
				return table.concat(order, "\n")
			end)
			if after_text ~= text then lists[convention.except] = after_text end
		end
	end
	return lists
end

local new_error_count, old_error_count = 0, 0
local exception_lists = move_exceptions()
if has_check and next(changed) then
	local errors, declared = check_all(changed, files_after)
	local function read_after(path) return exception_lists[path] or changed[path] or outside.read(path) end
	local broken = conventions.check(repository.conventions, declared, read_after)
	if errors[1] or broken[1] then
		local old_errors, old_declared = check_all({}, files)
		for path, text in pairs(carry_exceptions(old_declared, declared, exception_lists)) do exception_lists[path] = text end
		-- What no longer needs its exception loses it.
		local broken_now, shorter = conventions.check(repository.conventions, declared, read_after)
		for _, one in ipairs(broken_now) do exception_lists[one.file] = shorter[one.file] or exception_lists[one.file] end
		for _, one in ipairs((conventions.check(repository.conventions, declared, read_after))) do errors[#errors + 1] = one end
		for _, one in ipairs((conventions.check(repository.conventions, old_declared, outside.read))) do old_errors[#old_errors + 1] = one end
		local had = {}
		for _, one in ipairs(old_errors) do
			local key = one.file .. "\0" .. one.message
			had[key], old_error_count = (had[key] or 0) + 1, old_error_count + 1
		end
		-- An error that moved with its file isn't new.
		local old_path_of = {}
		for old, new in pairs(new_path_of) do old_path_of[new] = old end
		for _, one in ipairs(errors) do
			local key = (old_path_of[one.file] or one.file) .. "\0" .. one.message
			if (had[key] or 0) > 0 then had[key] = had[key] - 1 else
				new_error_count = new_error_count + 1
				local source = read_after(one.file)
				add("errors", one_line(one.message, 200), one.file, source_file.line(source, one.from), one_line(source:match("[^\n]*", (source:sub(1, one.from):match(".*\n()") or 1)), 80))
			end
		end
	end
end

---------------------------------------------------------------------------------------------------------------------
-- What still has an old name: looked for in the result, in every file that was given, whatever the change or the checker knows about it

do
	local goes, order = {}, {}
	for name, status in pairs(change.old_names) do goes[name] = status end
	for _, path in ipairs(concerned) do
		-- A symbol can also be called what the change says, and another name only comes from here.
		for name in pairs(results[path].renamed) do goes[name] = goes[name] == "symbol" and "symbol" or "name" end
	end
	for name in pairs(goes) do order[#order + 1] = name end
	table.sort(order)
	local new_words = {}
	for _, step in ipairs(change.steps) do
		for word in (step.write and step.write.text or ""):gmatch("[%w_]+") do new_words[word] = true end
	end
	local function look_through(path)
		local is_there, text = pcall(function() return changed[path] or exception_lists[path] or world.read(path) end)
		if not is_there or not text then return add("text", "files that can't be read, so an old name can be in them", path, 1) end
		local chunk, old_of, is_read = nil, nil, false
		local is_binary = text:find("%z") ~= nil
		local result = results[path]
		local listed_at = {}
		for _, list in ipairs(result and { result.uses, result.open } or {}) do
			for _, one in ipairs(list) do
				if one.to - one.from < 80 then listed_at[#listed_at + 1] = one end
			end
		end
		local function read_it()
			if is_read then return end
			is_read = true
			chunk = path:find("%.lua$") and syntax.parse(text) or nil
			old_of = changed[path] and result and result.pieces and old_names.old_of(result.pieces) or function(at) return at end
		end
		for _, name in ipairs(order) do
			local status, said = goes[name], "'" .. one_line(name, 40) .. "' "
			do
				old_names.each(name, text, function(from, to)
					read_it()
					local old, place = old_of(from), nil
					for _, one in ipairs(listed_at) do
						if old and one.from <= old and old <= one.to then return end
					end
					local part, is_something_else = "text", (status == "value" or status == "language") and not (text:find("^[\"']", from - 1) and text:sub(from - 1, from - 1) == text:sub(to + 1, to + 1))
					if is_binary then place = "in files that aren't text"
					elseif not path:find("%.lua$") then place = "in files that aren't Lua"
					elseif not chunk then place = "in files that can't be read as Lua"
					else
						local token = old_names.token_at(chunk.ends, from)
						local kind = syntax.kind_names[chunk.kinds[token]]
						local start = chunk.ends[token - 1] + 1
						-- Of a field in quotes as well
						local is_whole = (kind == "string" or kind == "long_string") and text:sub(start, from - 1):find("^[%[=\"']+$") and text:sub(to + 1, chunk.ends[token]):find("^[%]=\"']+$")
						is_something_else = is_something_else and not is_whole or status == "symbol" and old and result and result.others[old_of(start) or 0] or false
						if kind == "comment" or kind == "long_comment" then place = "in comments"
						elseif kind == "string" or kind == "long_string" then place = is_whole and "as a whole string" or "within strings"
						else
							place = "in code"
							if status == "language" then is_something_else = text:find("^[.:]", from - 1) ~= nil or text:find("^%s*=[^=]", to + 1) ~= nil end
						end
					end
					if not old then place = place .. ", which the change writes" end
					if is_something_else then part, place = "others", status == "symbol" and "for something else, as its type or its declaration says" or "as a word, " .. place end
					add(part, said .. place, path, is_binary and "1" or source_file.line(text, from), not is_binary and line_around(text, from) or nil)
				end)
			end
			if not is_binary and (status == "name" or status == "symbol") then
				old_names.each_similar(name, text, function(from, to)
					read_it()
					local first, last = from, to
					while first > 1 and text:find("^[%w_]", first - 1) do first = first - 1 end
					while text:find("^[%w_]", last + 1) do last = last + 1 end
					if old_of(from) and not new_words[text:sub(first, last)] then add("similar", said .. "in a longer name or written differently", path, source_file.line(text, from), one_line(text:sub(first, last), 80)) end
				end)
			end
		end
	end
	-- A renamed local's old name can only be left in comments and strings where it was in scope. In code it is another variable.
	for _, path in ipairs(concerned) do
		local result = results[path]
		local old_of, chunk, is_listed = nil, nil, {}
		for _, one in ipairs(result.renamed_locals or {}) do
			if not goes[one.name] then
				local text = changed[path] or world.read(path)
				chunk = chunk or syntax.parse(text)
				old_of = old_of or changed[path] and old_names.old_of(result.pieces) or function(at) return at end
				old_names.each(one.name, text, function(from)
					local old = old_of(from)
					if is_listed[from] or not old or old < one.from or old > one.to then return end
					local kind = syntax.kind_names[chunk.kinds[old_names.token_at(chunk.ends, from)]]
					if kind == "comment" or kind == "long_comment" or kind == "string" or kind == "long_string" then
						is_listed[from] = true
						add("text", "'" .. one.name .. "' " .. ((kind == "comment" or kind == "long_comment") and "in comments" or "within strings") .. " where the renamed local was in scope", path, source_file.line(text, from), line_around(text, from))
					end
				end)
			end
		end
	end
	if order[1] then
		local paths_after = {}
		for _, path in ipairs(all_paths) do paths_after[#paths_after + 1] = new_path_of[path] or path end
		for path in pairs(created) do paths_after[#paths_after + 1] = path end
		for _, path in ipairs(paths_after) do
			look_through(path)
			for _, name in ipairs(order) do
				if goes[name] == "name" or goes[name] == "symbol" then old_names.each(name, path, function() add("similar", "'" .. one_line(name, 40) .. "' in the name of a file", path, 1) end) end
			end
		end
		for path in pairs(exception_lists) do
			local is_given = false
			for _, one in ipairs(other_texts) do is_given = is_given or one == path end
			if not is_given then look_through(path) end
		end
	end
end

---------------------------------------------------------------------------------------------------------------------
-- Showing and saving

if listed then
	for _, group in ipairs(parts[listed].order) do
		outside.print(group.title)
		for _, place in ipairs(group.places) do outside.print("  " .. place.path .. ":" .. place.line .. (place.detail and "  " .. place.detail or "")) end
	end
else
	local function show(part, title, most)
		local groups = parts[part]
		if groups.count == 0 then return end
		table.sort(groups.order, function(one, other)
			if one.count ~= other.count then return one.count > other.count end
			return one.title < other.title
		end)
		outside.print(title:format(groups.count))
		local rest = 0
		for index, group in ipairs(groups.order) do
			if index > most then rest = rest + group.count else
				outside.print(("  %d in %d files: %s"):format(group.count, group.files, group.title))
				for place_index = 1, math.min(part == "changed" and 3 or 2, #group.places) do
					local place = group.places[place_index]
					outside.print("      " .. place.path .. ":" .. place.line .. (place.detail and "  " .. place.detail or ""))
				end
			end
		end
		if rest > 0 then outside.print(("  %d more of %d other kinds: --list %s"):format(rest, #groups.order - most, part)) end
	end
	if change.asked then outside.print(change.asked) end
	show("changed", "%d places:", 8)
	show("handed", "%d changes of what functions are handed:", 4)
	show("open", "%d places that are left as they are, and have to be looked at:", 8)
	show("uses", "%d other uses of what the change names, in a form that no step has:", 8)
	show("text", "%d times an old name is left:", 10)
	show("similar", "%d times an old name is a part of another name, or written differently:", 4)
	show("others", "%d times the same word is left, but as something else:", 3)
	if generated_count > 0 then
		local programs = {}
		for program, count in pairs(generators) do programs[#programs + 1] = ("%s (%d)"):format(program, count) end
		table.sort(programs)
		outside.print(("%d of the files are made by programs, which have to write this from now on: %s"):format(generated_count, table.concat(programs, ", ", 1, math.min(#programs, 6)) .. (#programs > 6 and ", ..." or "")))
	end
	show("errors", "%d new errors:", 10)
end

-- A step without any place is a mistake, or has nothing left to do.
local idle_steps = 0
do
	local has_place = {}
	for _, path in ipairs(concerned) do
		for _, one in ipairs(results[path].places) do has_place[one.step] = true end
		for _, one in ipairs(results[path].open) do
			if one.step then has_place[one.step] = true end
		end
	end
	for _, step in ipairs(change.steps) do
		if not has_place[step.index] then
			idle_steps = idle_steps + 1
			outside.print(("step %d has no place: %s"):format(step.index, one_line(step.find.text, 100)))
		end
	end
end

local function save()
	local all, new_texts, paths, origin, exists = {}, {}, {}, {}, {}
	for _, list in ipairs({ changed, exception_lists }) do
		for path, text in pairs(list) do new_texts[path], paths[path] = text, true end
	end
	for path in pairs(removed_paths) do paths[path] = true end
	for old, new in pairs(new_path_of) do origin[new] = old end
	for _, path in ipairs(all_paths) do exists[path] = true end
	local disk = outside.programs().files
	for path in pairs(paths) do
		local old = exists[path] and outside.read(path) or nil
		if not exists[path] and disk.status(path) then
			outside.print_error(path .. " is there already, and wasn't among the files")
			return false
		end
		if sources[path] and old ~= sources[path] then
			outside.print_error(path .. " was changed by somebody else meanwhile")
			return false
		end
		local from = origin[path] or new_path_of[path] and path
		local status = from and disk.status(from)
		if status and status.file_type == "link" then
			outside.print_error(from .. " is a link, which can't be moved")
			return false
		end
		all[#all + 1] = { saved_path = path, content_before = old, content_after = new_texts[path], new_permission_bits = origin[path] and status and status.permission_bits or nil }
	end
	table.sort(all, function(one, other) return one.saved_path < other.saved_path end)
	local is_good, why = saving.save_all(all)
	if not is_good then outside.print_error(tostring(why)) end
	return is_good
end
local is_saved = false
-- A declaration that can't be moved leaves all as it is.
if is_writing and next(changed) and has_check and new_error_count == 0 and not (change.moved_declarations and parts.open.count > 0) then is_saved = save() end
local checked_text = not has_check and "not checked" or not next(changed) and "nothing to check" or ("%d new errors%s"):format(new_error_count, old_error_count > 0 and (", %d from before"):format(old_error_count) or "")
local has_write = false
for _, step in ipairs(change.steps) do has_write = has_write or step.write ~= nil end
-- A change that only finds has nothing to finish.
local is_finished = new_error_count == 0 and (not has_write or parts.open.count + parts.uses.count + parts.text.count == 0)
local more = {}
if parts.similar.count > 0 then more[#more + 1] = ("%d similar names"):format(parts.similar.count) end
if parts.others.count > 0 then more[#more + 1] = ("%d as something else"):format(parts.others.count) end
if idle_steps > 0 then more[#more + 1] = ("%d steps without a place"):format(idle_steps) end
more[#more + 1] = checked_text
if carried then table.insert(more, 1, ("%d functions are handed more by %d calls, %d things go that nothing needs"):format(#carried.takers, carried.calls, #carried.goes)) end
outside.print(("%s: %d places in %d files, %d left to look at, %d other uses, %d old names left, %s, %s"):format(is_finished and "change" or "change, not finished", place_count, place_files, parts.open.count,
	parts.uses.count, parts.text.count, table.concat(more, ", "), is_saved and "saved" or "nothing written"))
store.finish()
return is_finished and (is_saved or not is_writing or not next(changed))
