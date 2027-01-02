-- check_names.lua: checks syntax and names of the codebase whose files are read from the standard input: paths from the root of the repository,
-- which is the current directory, each with a zero byte after it. Prints the errors.
-- Also holds them to the conventions of repository.lua, all files together, so only once each of them can be read.
-- The files that data/conventions/paths_following_vocabulary.txt lists are also held to the vocabulary of lua/pdog/vocabulary.lua (docs/vocabulary.md).
-- check_names.lua --list-files-not-following-vocabulary: prints instead the paths of the other files of ours, one a line.
-- check_names.lua --shorten <list>: prints instead what is left of that list of exceptions without what no longer belongs there.
local outside = ...
local checker = require("annotated_lua.names")
local conventions = require("annotated_lua.conventions")
local declared = require("annotated_lua.declared")
local repository = require("pdog.conventions")
local show_all = require("annotated_lua.errors").show_all
local signatures_below = require("annotated_lua.signatures_below")
local source_file = require("annotated_lua.source_file")
local syntax = require("annotated_lua.syntax")
local third_party_and_generated_files = require("annotated_lua.third_party_and_generated_files")
local vocabulary_check = require("annotated_lua.vocabulary_check")
local vocabulary_entries = require("pdog.vocabulary")

local VOCABULARY_FILE_PATH = "lua/pdog/vocabulary.lua"
local FOLLOWING_LIST_FILE_PATH = "data/conventions/paths_following_vocabulary.txt"
local LIST_NOT_FOLLOWING_OPTION = "--list-files-not-following-vocabulary"

local files = {}
for path in outside.input():gmatch("[^%z]+") do
	if path:find("%.lua$") then files[#files + 1] = path end
end
local check = checker(repository, outside.names, files)

local shortened = outside.arguments[1] == "--shorten" and outside.arguments[2]
local function is_ours(path, source)
	return not third_party_and_generated_files.is_generated_source(repository, source) and not repository.named_by_others[path]
end

local following_list_text = outside.read(FOLLOWING_LIST_FILE_PATH)
local path_entries, invalid_list_lines = vocabulary_check.parse_path_list(following_list_text)
local path_entries_by_path = {}
for _, path_entry in ipairs(path_entries) do path_entries_by_path[path_entry.listed_path] = path_entry end

if outside.arguments[1] == LIST_NOT_FOLLOWING_OPTION then
	for _, path in ipairs(files) do
		if not vocabulary_check.find_path_entry_for_file(path_entries_by_path, path) and is_ours(path, outside.read(path)) then outside.print(path) end
	end
	return true
end

local name_check = vocabulary_check.create_name_check(vocabulary_entries, VOCABULARY_FILE_PATH)
local following_file_count, not_following_file_count = 0, 0
local is_used_path_entry = {}
-- Names of fields that types declare in files which don't follow the vocabulary, and names in files that others named. Code that writes
-- such a field takes the name over.
local is_name_from_elsewhere = {}
-- Fields that code in a following file writes under a name that the vocabulary refuses, until all files are read.
local refused_field_writes = {}

local all = declared.start()
local is_readable = true
local failures = 0
-- For change.lua, which has another use for what this finds than printing it
local taken = outside.take_result and {}
for _, path in ipairs(files) do
	local source = outside.read(path)
	local chunk, problem = syntax.parse(source)
	local errors = { problem }
	if chunk then
		local result
		result, errors = check(path, chunk)
		local is_our_file = is_ours(path, source)
		if is_our_file then all.add(path, chunk, result, true) end
		for _, one in ipairs(signatures_below(source, chunk)) do
			errors[#errors + 1] = one
		end
		local path_entry = vocabulary_check.find_path_entry_for_file(path_entries_by_path, path)
		if path_entry then is_used_path_entry[path_entry] = true end
		if path_entry and is_our_file then
			following_file_count = following_file_count + 1
			for path_part in path:gsub("%.lua$", ""):gmatch("[^/]+") do
				local error_message = name_check.find_name_problem(path_part)
				if error_message then errors[#errors + 1] = { from = 1, to = 1, message = "the file's path: " .. error_message } end
			end
			for _, declaration in ipairs(vocabulary_check.list_declared_names(chunk, result.declarations)) do
				local error_message = name_check.find_name_problem(declaration.declared_name)
				if error_message then
					local name_error = { from = declaration.from, to = declaration.to, message = error_message }
					if declaration.declaration_form == "field" then
						refused_field_writes[#refused_field_writes + 1] = { file_path = path, source_text = source, field_name = declaration.declared_name, name_error = name_error }
					else
						errors[#errors + 1] = name_error
					end
				end
			end
		else
			if is_our_file then not_following_file_count = not_following_file_count + 1 end
			-- Only annotations declare types, so a file of ours without them needn't be walked.
			if not is_our_file or source:find("--:", 1, true) then
				for _, declaration in ipairs(vocabulary_check.list_declared_names(chunk, result.declarations)) do
					if declaration.declaration_form == "type_member" or not is_our_file then is_name_from_elsewhere[declaration.declared_name] = true end
				end
			end
		end
	else
		is_readable = false
	end
	for _, found in ipairs(errors) do
		failures = failures + 1
		found.file = path
		if taken then
			taken[#taken + 1] = found
		else
			outside.print_error(show_all({ found }, function()
				return source
			end))
		end
	end
end
local function report_vocabulary_error(vocabulary_error, source_text)
	failures = failures + 1
	if taken then
		taken[#taken + 1] = vocabulary_error
	else
		outside.print_error(show_all({ vocabulary_error }, function()
			return source_text
		end))
	end
end
for _, refused_write in ipairs(refused_field_writes) do
	if not is_name_from_elsewhere[refused_write.field_name] then
		refused_write.name_error.file = refused_write.file_path
		report_vocabulary_error(refused_write.name_error, refused_write.source_text)
	end
end
for _, invalid_line in ipairs(invalid_list_lines) do
	report_vocabulary_error({ file = FOLLOWING_LIST_FILE_PATH, from = invalid_line.from, to = invalid_line.to, message = invalid_line.error_message }, following_list_text)
end
for _, path_entry in ipairs(path_entries) do
	if not is_used_path_entry[path_entry] then
		report_vocabulary_error({ file = FOLLOWING_LIST_FILE_PATH, from = path_entry.from, to = path_entry.to,
			message = "'" .. path_entry.listed_path .. "' covers no Lua file that another entry doesn't: remove it, or correct the path (a folder ends in '/')" }, following_list_text)
	end
end
if is_readable then
	local missing = all.missing()
	while missing[1] do
		for _, path in ipairs(missing) do
			local chunk = syntax.parse(outside.read(path))
			all.add(path, chunk, (check(path, chunk)), false)
		end
		missing = all.missing()
	end
	if taken then
		return outside.take_result(taken, all.finish())
	end
	local errors, lists = conventions.check(repository.conventions, all.finish(), outside.read)
	if shortened then
		outside.print((assert(lists[shortened], "no convention has this list"):gsub("\n$", "")))
		return true
	end
	for _, found in ipairs(errors) do
		failures = failures + 1
		outside.print_error(source_file.show(found, outside.read))
	end
end
if taken then
	return outside.take_result(taken, {})
end
outside.print(("names: %d files, %d errors"):format(#files, failures))
outside.print(("vocabulary: %d of our %d Lua files follow it (%s). To list the others: git ls-files -z '*.lua' | bin/pdog start=annotated_lua.run check_names.lua %s"):format(
	following_file_count, following_file_count + not_following_file_count, FOLLOWING_LIST_FILE_PATH, LIST_NOT_FOLLOWING_OPTION))
return failures == 0 and #files > 0
