-- duplicated_code_finder_test.lua: which code duplicated_code_finder.lua takes for copies, and that its work grows like the size of repetitive source.
local outside = ...
local create_duplicated_code_finder = require("annotated_lua.duplicated_code_finder")
local new_names = require("annotated_lua.names")
local repository = require("pdog.conventions")
local syntax = require("annotated_lua.syntax")

local test_count, failure_count = 0, 0
local function expect(test_name, is_expected, explanation)
	test_count = test_count + 1
	if not is_expected then
		failure_count = failure_count + 1
		outside.print("FAIL " .. test_name .. (explanation and ": " .. explanation or ""))
	end
end

local function prepare_duplicate_search(source_by_file_path)
	local file_paths = {}
	for file_path in pairs(source_by_file_path) do file_paths[#file_paths + 1] = file_path end
	table.sort(file_paths)
	local check_lua_names = new_names(repository, outside.names, file_paths)
	local finder = create_duplicated_code_finder({ parse_lua_source = syntax.parse, syntax_node_children = syntax.children,
		resolve_lua_names = function(file_path, syntax_tree) return (check_lua_names(file_path, syntax_tree)) end })
	local source_files = {}
	for position, file_path in ipairs(file_paths) do source_files[position] = { file_path = file_path, source = source_by_file_path[file_path] } end
	return function() return (finder.find_duplicated_code(source_files)) end
end

-- One line for each group: its copies as file:first-last, then the number of differing values.
local function describe_duplicated_code_groups(source_by_file_path)
	local group_descriptions = {}
	for group_position, duplicated_code_group in ipairs(prepare_duplicate_search(source_by_file_path)()) do
		local copy_places = {}
		for copy_position, code_copy in ipairs(duplicated_code_group.code_copies) do
			copy_places[copy_position] = code_copy.file_path .. ":" .. code_copy.first_line_number .. "-" .. code_copy.last_line_number
		end
		group_descriptions[group_position] = table.concat(copy_places, " ") .. " values=" .. duplicated_code_group.differing_value_count
	end
	return table.concat(group_descriptions, "\n")
end
local function expect_duplicated_code_groups(test_name, source_by_file_path, expected_description)
	local description = describe_duplicated_code_groups(source_by_file_path)
	expect(test_name, description == expected_description, "found:\n" .. description .. "\nexpected:\n" .. expected_description)
end

local SUMMING_FUNCTION_SOURCE = [[
local function sum_of_large(numbers)
	local total = 0
	for _, number in ipairs(numbers) do
		if number > 10 then total = total + number * 2 end
	end
	if total == 0 then print("nothing is large", #numbers, numbers[1], numbers[2]) end
	return total, #numbers
end
return sum_of_large
]]
local function apply_text_replacements(text, replacements)
	for old_text, new_text in pairs(replacements) do text = text:gsub(old_text, new_text) end
	return text
end
local function make_summing_function_and_altered_copy(replacements)
	return { ["first.lua"] = SUMMING_FUNCTION_SOURCE, ["second.lua"] = apply_text_replacements(SUMMING_FUNCTION_SOURCE, replacements) }
end

expect_duplicated_code_groups("renamed locals and another constant", make_summing_function_and_altered_copy({ total = "result", numbers = "list", ["number"] = "entry", ["10"] = "500" }),
	"first.lua:1-9 second.lua:1-9 values=1")
expect_duplicated_code_groups("another global", make_summing_function_and_altered_copy({ ipairs = "pairs" }), "")
expect_duplicated_code_groups("another operator", make_summing_function_and_altered_copy({ ["number %* 2"] = "number / 2" }), "")
expect_duplicated_code_groups("two locals that are one local in the copy", make_summing_function_and_altered_copy({ ["total, #numbers"] = "total, #total" }), "")

local function read_field_source(field_name, module_name)
	return "local helpers = require(\"" .. module_name .. "\")\nlocal function read(record)\n\tlocal found = record." .. field_name
		.. "\n\tif found then helpers.note(found, record." .. field_name .. ", record) end\n\tif not found then helpers.note(record, record, record) end\n\treturn found, found\nend\nreturn read\n"
end
expect_duplicated_code_groups("another field", { ["first.lua"] = read_field_source("name", "helpers"), ["second.lua"] = read_field_source("size", "helpers") }, "")
expect_duplicated_code_groups("another module under the same local name", { ["first.lua"] = read_field_source("name", "helpers"), ["second.lua"] = read_field_source("name", "others") }, "")

local function constant_table_source(first_number)
	local entries = {}
	for index = 1, 30 do entries[index] = "{ " .. first_number + index .. ", \"text " .. first_number + index .. "\" }" end
	return "local entries = { " .. table.concat(entries, ", ") .. " }\nreturn entries\n"
end
expect_duplicated_code_groups("tables with other constants", { ["first.lua"] = constant_table_source(0), ["second.lua"] = constant_table_source(100) }, "")

-- Statements in the middle of functions that are otherwise different
local SHARED_STATEMENTS_SOURCE = "\tlocal width, height = size.width, size.height\n\tif width > height then width, height = height, width end\n\tlocal area = width * height\n\tprint(area, width, height, size.name)\n\tif area > 100 then print(\"large\", size.name, width + height, area / 2) end\n"
expect_duplicated_code_groups("statements inside different functions", {
	["first.lua"] = "local function show(size)\n\tprint(\"first\")\n" .. SHARED_STATEMENTS_SOURCE .. "end\nreturn show\n",
	["second.lua"] = "local function describe(size)\n" .. SHARED_STATEMENTS_SOURCE .. "\treturn nil\nend\nreturn describe\n",
}, "first.lua:3-7 second.lua:2-6 values=0")

-- Four times the size may take this many times the work: 4 if it grows like the size, 16 if like its square.
local MAXIMUM_INSTRUCTION_GROWTH_FACTOR = 8
local function expect_linear_work(test_name, make_source)
	local instruction_counts = {}
	for run_position, repetition_count in ipairs({ 2000, 8000 }) do
		local search = prepare_duplicate_search({ ["repetitive.lua"] = make_source(repetition_count) })
		instruction_counts[run_position] = outside.steps(search)
	end
	expect(test_name, instruction_counts[2] <= MAXIMUM_INSTRUCTION_GROWTH_FACTOR * instruction_counts[1], instruction_counts[1] .. " thousand instructions, and " .. instruction_counts[2] .. " for four times the size")
end
expect_linear_work("one statement, repeated", function(repetition_count)
	return "local list = {}\n" .. ("list[#list + 1] = { name = \"a\", size = 1, is_there = true, parts = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20 } }\n"):rep(repetition_count)
end)
expect_linear_work("functions that are alike", function(repetition_count)
	local functions = {}
	for index = 1, repetition_count do
		functions[index] = "function command.run_" .. index .. "(options)\n\tlocal words = { \"run\", \"" .. index .. "\" }\n\tif options.is_quiet then words[#words + 1] = \"--quiet\" end\n\treturn words\nend"
	end
	return "local command = {}\n" .. table.concat(functions, "\n") .. "\nreturn command\n"
end)

outside.print(("duplicated_code_finder: %d tests, %d failures"):format(test_count, failure_count))
return failure_count == 0
