-- move_files.lua [--write] --list <file>: moves files and folders, and rewrites `require` calls, paths and module names in all text files that name them. The list is as in file_moves.lua.
--   Without --write, nothing is written: it prints how much would change. "look at" lines are places that it can't decide
--   After the moves, every `require` is resolved again. If one leads elsewhere, nothing is written either.
-- The standard input lists all files of the repository, each followed by a zero byte. All paths are from its root, which is the current directory.
local outside = ...
local write_changes_over_unchanged_files = require("annotated_lua.saving_over_unchanged_files").write_changes_over_unchanged_files
local new_file_moves = require("annotated_lua.file_moves")
local new_names_checker = require("annotated_lua.names")
local repository = require("pdog.conventions")
local source_file = require("annotated_lua.source_file")
local syntax = require("annotated_lua.syntax")
local source_edits = outside.library("text.source_edits")

local paths, lua_paths, list_path, is_writing = {}, {}, nil, false
for path in outside.input():gmatch("[^%z]+") do
	paths[#paths + 1] = path
	if path:find("%.lua$") then lua_paths[#lua_paths + 1] = path end
end
local arguments = outside.arguments
for index, argument in ipairs(arguments) do
	if argument == "--write" then is_writing = true
	elseif argument == "--list" then list_path = arguments[index + 1] end
end
if not list_path then
	outside.print_error("move_files.lua needs --list <file>")
	return false
end

local moves = new_file_moves(repository, outside.names, paths)
local new_path_by_path, error_messages = moves.plan_moves(outside.read(list_path))
local changed, new_paths, move_count, reference_count, unclear_count = {}, {}, 0, 0, 0
for _, path in ipairs(lua_paths) do new_paths[#new_paths + 1] = new_path_by_path[path] or path end
for _ in pairs(new_path_by_path) do move_count = move_count + 1 end
local find_names, find_new_names = new_names_checker(repository, outside.names, paths), nil
do
	-- The entries of `outside` are paths too.
	local moved_repository = setmetatable({ unrestricted_files = {} }, { __index = repository })
	for path in pairs(repository.unrestricted_files) do moved_repository.unrestricted_files[new_path_by_path[path] or path] = true end
	find_new_names = new_names_checker(moved_repository, outside.names, new_paths)
end
if #error_messages == 0 then
	for _, path in ipairs(paths) do
		-- The list itself names the old paths.
		local before = path ~= list_path and outside.read(path) or ""
		-- Binary files name none of our files.
		if not before:find("%z") then
			local after, count, unclear = moves.update_source(path, before, new_path_by_path)
			for _, place in ipairs(unclear) do
				unclear_count = unclear_count + 1
				outside.print(("%s:%s: look at '%s': %s"):format(path, tostring(source_file.place(before, place.from)):match("^%d+"), place.text, place.reason))
			end
			if count > 0 then
				reference_count = reference_count + count
				changed[#changed + 1] = { path = path, before = before, after = after }
			end
			if path:find("%.lua$") and (count > 0 or new_path_by_path[path]) then
				local chunk, new_chunk = syntax.parse(before), syntax.parse(after)
				if chunk and new_chunk then
					local requires, new_requires = find_names(path, chunk).requires, find_new_names(new_path_by_path[path] or path, new_chunk).requires
					for index, required in ipairs(requires) do
						local expected, found = new_path_by_path[required.file] or required.file, new_requires[index] and new_requires[index].file
						if expected ~= found then error_messages[#error_messages + 1] = ("%s: require(%q) would find %s instead of %s"):format(path, required.name, found or "nothing", expected) end
					end
				elseif chunk then
					error_messages[#error_messages + 1] = path .. ": can't be parsed after the change"
				end
			end
		end
	end
end
for _, message in ipairs(error_messages) do outside.print_error(message) end

if is_writing and #error_messages == 0 then
	local disk = outside.programs().files
	local function report(message) error_messages[#error_messages + 1] = message; outside.print_error(message) end
	write_changes_over_unchanged_files(source_edits, disk, outside.sha256, changed, report)
	-- First to a free name, as files can exchange their names.
	for _, suffix in ipairs({ ".moving", "" }) do
		for _, path in ipairs(paths) do
			local new_path = new_path_by_path[path]
			if new_path and #error_messages == 0 then
				local folder = ""
				for part in new_path:gmatch("([^/]+)/") do
					folder = folder .. part
					if disk.find_file_type(folder) ~= "dir" then disk.create_directory(folder) end
					folder = folder .. "/"
				end
				local from = suffix == "" and new_path .. ".moving" or path
				local is_moved, error_message = disk.rename_without_replacing(from, new_path .. suffix)
				if not is_moved then report(from .. ": not moved: " .. (error_message or "")) end
			end
		end
	end
end
outside.print(("move_files: %d files moved, %d references in %d files, %d places to look at, %d errors%s"):format(move_count, reference_count, #changed, unclear_count, #error_messages, is_writing and #error_messages == 0 and "" or ", nothing written"))
return #error_messages == 0
