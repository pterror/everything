-- code_lookup_test.lua: what the commands of look_up_code.lua say of a made-up repository, with the checker finding the usages.
local outside = ...
local new_language_assistant = require("annotated_lua.helper")
local create_synchronous_language_assistant = require("annotated_lua.synchronous_language_assistant")
local create_code_lookup_commands = require("annotated_lua.code_lookup_commands")
local create_source_declaration_reader = require("annotated_lua.source_declaration_reader")
local create_function_type_matcher = require("annotated_lua.function_type_matching")
local create_duplicated_code_finder = require("annotated_lua.duplicated_code_finder")
local new_names = require("annotated_lua.names")
local repository = require("pdog.conventions")
local syntax = require("annotated_lua.syntax")
local visit_child_syntax_nodes = require("annotated_lua.visit_child_syntax_nodes")
local name_search_scoring = outside.library("code_lookup.name_search_scoring")
outside.library("results")
outside.library("writing.language_assistant")

local sources_by_path = {
	["lua/shapes.lua"] = [[
-- Shapes and their areas.
--: Square = { side_length = Number }
local shapes = {}

local function multiply_by_itself(length)
	--: is(length, Number)
	--: returns(Number)
	return length * length
end

-- The area of a square.
function shapes.square_area(square)
	--: is(square, Square)
	--: returns(Number)
	return multiply_by_itself(square.side_length)
end

function shapes.unused_function()
	--: returns()
end

return shapes
]],
	["lua/describe_shape.lua"] = [[
-- A text about a square.
local function describe_shape(side_length)
	--: is(side_length, Number)
	--: returns(String)
	return "area " .. require("shapes").square_area({ side_length = side_length })
end
return describe_shape
]],
	["lua/main.lua"] = [[
-- Prints one.
local describe = require("describe_shape")
local shapes = require("shapes")
return describe(shapes.square_area({ side_length = 2 }))
]],
}

local entries = {}
local result_store = {}
for name, field in pairs(assert(outside.cache(), "no place for the cache")) do result_store[name] = field end
result_store.get = function(key) return entries[key] end
result_store.has = function(key) return entries[key] ~= nil end
result_store.put = function(key, value) entries[key] = value end
result_store.finish = function() end

local function list_lua_file_paths()
	local paths = {}
	for path in pairs(sources_by_path) do paths[#paths + 1] = path end
	table.sort(paths)
	return paths
end
local function read_repository_file(path) return sources_by_path[path] end

local scheduled_steps, assistant_outside = {}, {}
for name, field in pairs(outside) do assistant_outside[name] = field end
assistant_outside.cache = function() return result_store end
local language_assistant = create_synchronous_language_assistant(new_language_assistant(assistant_outside, { tools = { now_ms = function() return 0 end,
	schedule = function(step) scheduled_steps[#scheduled_steps + 1] = step end }, read = read_repository_file, list = list_lua_file_paths }),
	function() table.remove(scheduled_steps, 1)() end, read_repository_file)

local written_lines = {}
local syntax_dependencies = { parse_lua_source = syntax.parse, syntax_node_children = syntax.children }
local check_lua_names, resolve_module_name = new_names(repository, outside.names, list_lua_file_paths())
local commands = create_code_lookup_commands({
	list_lua_file_paths = list_lua_file_paths, read_repository_file = read_repository_file,
	list_top_folder_names = function() return {} end,
	declaration_reader = create_source_declaration_reader({ parse_lua_source = syntax.parse, visit_child_syntax_nodes = visit_child_syntax_nodes }), declaration_reader_version = "test",
	duplicated_code_finder = create_duplicated_code_finder({ parse_lua_source = syntax.parse, syntax_node_children = syntax.children,
		resolve_lua_names = function(path, syntax_tree) return (check_lua_names(path, syntax_tree)) end }),
	is_generated_source = function(source) return source:find("^%-%- Generated") ~= nil end, is_third_party_path = function() return false end,
	function_type_matcher = create_function_type_matcher(syntax_dependencies),
	score_name_match = name_search_scoring.create_name_match_scorer({ { "area", "surface" } }),
	split_into_lowercase_words = name_search_scoring.split_into_lowercase_words,
	resolve_module_name = resolve_module_name,
	is_language_name = function(name) return repository.annotation_names[name] ~= nil or outside.inside.globals[name] ~= nil end,
	library_path = outside.names.library.path, result_cache = result_store,
	find_definition_places = language_assistant.find_definitions, find_reference_places = language_assistant.find_references,
	run_git = function() return 0, "" end,
	load_query = function(query_code, query_globals) return outside.load_text(query_code, "query", query_globals) end,
	write_line = function(text) written_lines[#written_lines + 1] = text end,
})

local test_count, failure_count = 0, 0
-- wanted: texts that have to be in what the command writes. unwanted: texts that must not be
local function expect(command_name, arguments, wanted, unwanted)
	test_count = test_count + 1
	written_lines = {}
	commands[command_name](arguments)
	local output = table.concat(written_lines, "\n")
	local problems = {}
	for _, text in ipairs(wanted) do
		if not output:find(text, 1, true) then problems[#problems + 1] = "missing: " .. text end
	end
	for _, text in ipairs(unwanted or {}) do
		if output:find(text, 1, true) then problems[#problems + 1] = "not wanted: " .. text end
	end
	if #problems > 0 then
		failure_count = failure_count + 1
		outside.print("FAIL " .. command_name .. " " .. table.concat(arguments, " ") .. "\n  " .. table.concat(problems, "\n  ") .. "\n" .. output)
	end
end

expect("show-project-overview", {}, { "shapes.lua: Shapes and their areas.  [required by 2]" })
expect("show-project-overview", { "lua/shapes.lua" }, { "shapes.square_area(square: Square) -> Number  -- The area of a square.", "required by 2 files" })
expect("find-code", { "surface", "square" }, { "lua/shapes.lua:12  function shapes.square_area" })
expect("find-code", { "triangle" }, { "nothing found for the words triangle", "searched: " })
expect("find-functions-by-type", { "--parameter-type", "shapes.Square", "--result-type", "Number" }, { "lua/shapes.lua:12" }, { "multiply_by_itself" })
expect("find-functions-by-type", { "Function({ Number }, { T })" }, { "lua/shapes.lua:5", "lua/describe_shape.lua:2" })
expect("list-declaration-usages", { "shapes.square_area" }, { "used in 2 places in 2 files (2 call)", "lua/describe_shape.lua:5 in describe_shape", "lua/main.lua:4" })
-- A function that a file returns is used under any name.
expect("list-declaration-usages", { "describe_shape" }, { "lua/main.lua:4", "lua/main.lua:2" })
expect("list-declaration-usages", { "Square.side_length" }, { "lua/shapes.lua:15", "lua/main.lua:4" })
expect("show-declaration", { "shapes.lua:square_area" }, { "function shapes.square_area  lua/shapes.lua:12-16", "uses 3 declarations",
	"multiply_by_itself(length: Number) -> Number", "Square.side_length: Number" })
expect("preview-declaration-removal", { "shapes.square_area" }, { "lua/main.lua:4", "nothing else needs afterwards: 2 declarations", "multiply_by_itself" })
expect("preview-declaration-removal", { "unused_function" }, { "used in 0 places", "nothing else needs afterwards: 0 declarations" })
expect("query-code", { 'for _, path in ipairs(list_transitively_requiring_files("lua/shapes.lua")) do print(path) end' }, { "lua/describe_shape.lua\nlua/main.lua" })

-- Added last, as the other commands answer from what they read first.
local size_reporting_source = "\nlocal function report_size(size)\n\tlocal width, height = size.width, size.height\n\tif width > height then width, height = height, width end\n\tlocal area = width * height\n\tprint(area, width, height, size.name)\n\tif area > 100 then print(\"large\", size.name, width + height, area / 2) end\nend\nreturn report_size\n"
sources_by_path["lua/report_one.lua"] = "-- One." .. size_reporting_source
sources_by_path["lua/report_two.lua"] = "-- Two." .. size_reporting_source
sources_by_path["lua/report_made.lua"] = "-- Generated." .. size_reporting_source
expect("find-duplicated-code", {}, { "1 group of copies", "2 copies of statements", "lua/report_one.lua:2-9", "lua/report_two.lua:2-9", "1 generated ones left out" }, { "report_made" })
expect("find-duplicated-code", { "--include-generated-files" }, { "3 copies of statements", "lua/report_made.lua:2-9" })
expect("find-duplicated-code", { "lua/shapes.lua" }, { "0 groups of copies" })
expect("find-duplicated-code", { "lua/nothing.lua" }, { "no searched Lua file at lua/nothing.lua" })

outside.print(("code_lookup_test.lua: %d tests, %d failures"):format(test_count, failure_count))
return failure_count == 0
