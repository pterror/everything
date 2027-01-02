-- vocabulary_check_test.lua: what the name check refuses and what it says to write instead, which names of a file it takes, and how it reads its list of files.
local host = ...
local vocabulary_check = require("annotated_lua.vocabulary_check")
local create_name_resolver = require("annotated_lua.names")
local provided = require("annotated_lua.luajit")
local syntax = require("annotated_lua.syntax")

local test_count, failure_count = 0, 0
local function expect_equal(test_name, actual_value, expected_value)
	test_count = test_count + 1
	if actual_value ~= expected_value then
		failure_count = failure_count + 1
		host.print("FAIL " .. test_name .. "\n  expected: " .. tostring(expected_value) .. "\n  actual: " .. tostring(actual_value))
	end
end

local name_check = vocabulary_check.create_name_check({
	{ defined_word = "file", word_meaning = "-", word_forms = { "files" } },
	{ defined_word = "remove", word_meaning = "-", word_aliases = { { alias_spelling = "delete", replacement_spelling = "remove" } } },
	{ defined_word = "url", word_meaning = "-" },
	{ defined_word = "data", word_meaning = "-" },
	{ defined_word = "loss", word_meaning = "-", word_aliases = { { alias_spelling = "damage", replacement_spelling = "data_loss" } } },
}, "words.lua")
local UNDEFINED_WORD_ADVICE = ", which the vocabulary doesn't define: write words that it defines, or first define this one with a meaning in words.lua"
for _, checked_name in ipairs({ "remove_file", "removeFile", "RemoveFile", "REMOVE_FILE", "files", "URLFile", "__index", "T", "_", "_file" }) do
	expect_equal(checked_name, name_check.find_name_problem(checked_name), nil)
end
for _, test_case in ipairs({
	{ "delete_file", "'delete_file' uses 'delete', an alias of 'remove': write 'remove_file'" },
	{ "DeleteFile", "'DeleteFile' uses 'delete', an alias of 'remove': write 'RemoveFile'" },
	{ "DELETE_FILE", "'DELETE_FILE' uses 'delete', an alias of 'remove': write 'REMOVE_FILE'" },
	{ "_delete", "'_delete' uses 'delete', an alias of 'remove': write '_remove'" },
	{ "FileDamage", "'FileDamage' uses 'damage', an alias of 'data_loss': write 'FileDataLoss'" },
	{ "erase_file", "'erase_file' uses 'erase'" .. UNDEFINED_WORD_ADVICE },
	{ "removes_file", "'removes_file' uses 'removes'" .. UNDEFINED_WORD_ADVICE },
	{ "file2", "'file2' uses 'file2'" .. UNDEFINED_WORD_ADVICE },
	{ "delete_thing", "'delete_thing' uses 'delete', an alias of 'remove': write 'remove_thing'; it also uses 'thing'" .. UNDEFINED_WORD_ADVICE },
}) do
	expect_equal(test_case[1], name_check.find_name_problem(test_case[1]), test_case[2])
end

local function describe_declared_names(source_text)
	local syntax_chunk = assert(syntax.parse(source_text))
	local resolve_names = create_name_resolver({ provided = provided, annotation_names = { is = true, Number = true, returns = true, is_interface = true },
		module_roots = {}, unrestricted_files = {} }, host.names, { "made_up.lua" })
	local resolved_names, error_list = resolve_names("made_up.lua", syntax_chunk)
	assert(not error_list[1], error_list[1] and error_list[1].message)
	local descriptions = {}
	for _, declaration in ipairs(vocabulary_check.list_declared_names(syntax_chunk, resolved_names.declarations)) do
		descriptions[#descriptions + 1] = declaration.declaration_form .. " " .. declaration.declared_name
	end
	return table.concat(descriptions, ", ")
end
for _, test_case in ipairs({
	{ "local first = 1 local function second(third) return third end return second, first", "variable first, variable second, variable third" },
	{ "for first = 1, 2 do end for second in next, {} do end", "variable first, variable second" },
	{ "local concat = table.concat return concat", "" },
	{ "local first = {} first.second = { third = 1, [\"fourth\"] = 2 } function first.fifth() end function first:sixth() end",
		"variable first, field second, field third, field fifth, field sixth" },
	{ "--: First = { second = Number }\nreturn 1", "type First, type_member second" },
	{ "local First = {} --: is_interface(First)\nfunction First.second()\n\t--: returns()\nend\nreturn First", "variable First, type_member second" },
}) do
	expect_equal(test_case[1], describe_declared_names(test_case[1]), test_case[2])
end

local path_entries, invalid_list_lines = vocabulary_check.parse_path_list("# a comment\nlua/first.lua\n\nlua/second/\nlua/first.lua\nlua/third .lua\n")
local path_entries_by_path, listed_paths = {}, {}
for entry_index, path_entry in ipairs(path_entries) do
	path_entries_by_path[path_entry.listed_path] = path_entry
	listed_paths[entry_index] = path_entry.listed_path
end
expect_equal("listed paths", table.concat(listed_paths, " "), "lua/first.lua lua/second/")
expect_equal("invalid lines", #invalid_list_lines, 2)
for _, test_case in ipairs({ { "lua/first.lua", true }, { "lua/second/deeper/file.lua", true }, { "lua/second.lua", false }, { "lua/first.lua.lua", false } }) do
	expect_equal(test_case[1], vocabulary_check.find_path_entry_for_file(path_entries_by_path, test_case[1]) ~= nil, test_case[2])
end

host.print(("vocabulary_check: %d tests, %d failures"):format(test_count, failure_count))
return failure_count == 0
