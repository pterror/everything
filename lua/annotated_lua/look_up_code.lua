-- look_up_code.lua COMMAND [ARGUMENT]...: answers questions about the code of this repository, so that nobody has to read whole files to find one thing.
--   bin/pdog start=annotated_lua.run look_up_code.lua COMMAND [ARGUMENT]...
--
--   show-project-overview [FOLDER or FILE] [--full-output]   the parts of a folder, what each is for and what it requires; of a file, its header and declarations
--   find-code WORD... [--full-output]                files, functions, types and fields by the words of their name or comment; synonyms rank lower
--   find-functions-by-type --parameter-type TYPE --result-type TYPE [--full-output]   or 'Function({ String }, { Boolean })'. Types as annotations write them
--   show-declaration DECLARATION [--full-output]           its comment, signature and source, what it uses, and where it is used
--   list-declaration-usages DECLARATION [--full-output]    all places that use it
--   preview-declaration-removal DECLARATION                what still needs it, and what nothing else needs once it is gone
--   query-code LUA                                   runs Lua code over the declarations and files, see below
--   list-files-changed-together PATH                 the commits that changed it, and what else they changed
--   find-duplicated-code [FOLDER or FILE]... [--include-generated-files] [--full-output]   code that is there more than once, also with other names for locals or
--                                                    other constants: whole functions and runs of statements, the most worth merging first. Before writing a
--                                                    function that others may have, and to find what to merge
-- DECLARATION: name, Type.member, module.name (files.file_system.FileSystem.read_file), path.lua:name or path.lua:line.
--
-- query-code finds these, and of Lua's library ipairs, pairs, next, select, string, table, math, tostring, tonumber, type, unpack and print:
--   source_files: { file_path, file_header_comment, declarations, required_file_paths, requiring_file_paths }[]. source_files_by_path: { [path] = one }
--   declarations: all, each as source_declaration_reader.lua says, with file_path and qualified_name
--   find_named_declarations(DECLARATION) -> those. format_declaration_signature(declaration), format_declaration_location(declaration), read_file_source(path)
--   find_declaration_usages(declaration) -> { file_path, line_number, usage_kind, source_line, usage_first_byte, enclosing_function_name? }[].
--     usage_kind: "call", "read", "write", "in an annotation", "declaration" or "require"
--   find_used_declarations(declaration) -> the declarations that it refers to
--   list_transitively_required_files(path), list_transitively_requiring_files(path) -> paths
-- Such as the files that require lua/results.lua, and then the functions of lua/path.lua that nothing uses:
--   query-code 'for _, path in ipairs(source_files_by_path["lua/results.lua"].requiring_file_paths) do print(path) end'
--   query-code 'for _, d in ipairs(source_files_by_path["lua/path.lua"].declarations) do if d.declaration_kind == "function" and #find_declaration_usages(d) == 0 then print(d.qualified_name) end end'
--
-- Who uses something is answered by the checker, as in an editor (helper.lua). It keeps what it finds in $XDG_CACHE_HOME/pdog-check, so the first such
-- question about a name that many files have can take a minute, and later ones seconds. It keeps its results apart from those of check.lua.
local outside = ...

local repository = require("pdog.conventions")
local new_language_assistant = require("annotated_lua.helper")
local create_synchronous_language_assistant = require("annotated_lua.synchronous_language_assistant")
local create_code_lookup_commands = require("annotated_lua.code_lookup_commands")
local create_source_declaration_reader = require("annotated_lua.source_declaration_reader")
local create_function_type_matcher = require("annotated_lua.function_type_matching")
local create_duplicated_code_finder = require("annotated_lua.duplicated_code_finder")
local list_files = require("annotated_lua.listed")
local new_names = require("annotated_lua.names")
local syntax = require("annotated_lua.syntax")
local visit_child_syntax_nodes = require("annotated_lua.visit_child_syntax_nodes")
local third_party_and_generated_files = require("annotated_lua.third_party_and_generated_files")
local name_search_scoring = outside.library("code_lookup.name_search_scoring")
local name_synonym_groups = outside.library("code_lookup.name_synonym_groups")
-- The language assistant loads these, and after `cache` nothing more of the checker can be loaded.
outside.library("results")
outside.library("writing.language_assistant")

-- The checker keeps its results here, and the declarations of each file are here too. Changes of these files do not change what it finds.
local results_are_independent_of = { ["look_up_code.lua"] = true, ["code_lookup_commands.lua"] = true, ["source_declaration_reader.lua"] = true,
	["function_type_matching.lua"] = true, ["synchronous_language_assistant.lua"] = true,
	["duplicated_code_finder.lua"] = true }
local result_store = outside.cache(results_are_independent_of)
if not result_store then
	outside.print_error("the checker has no cache: set XDG_CACHE_HOME to a folder that can be written")
	return false
end

local files, root = outside.files, outside.root
local function read_repository_file(path)
	return files.read_file(root .. "/" .. path)
end
local lua_file_paths = nil
local function list_lua_file_paths()
	if not lua_file_paths then
		lua_file_paths = {}
		-- A folder that can't be read has no files for this.
		local tolerant_files = { list_directory = function(path) return files.list_directory(path) or {} end }
		for path in list_files(tolerant_files, root, function(path) return path:find("%.lua$") ~= nil end):gmatch("[^%z]+") do
			-- What is made for a build or is a copy of the repository isn't its code.
			if not path:find("^%.") and not path:find("^built/") then lua_file_paths[#lua_file_paths + 1] = path end
		end
	end
	return lua_file_paths
end

local language_assistant = nil
local function get_language_assistant()
	if not language_assistant then
		local scheduled_steps = {}
		local assistant_outside = {}
		for name, value in pairs(outside) do assistant_outside[name] = value end
		-- The same store, as there can be only one.
		assistant_outside.cache = function() return result_store end
		local checker_assistant = new_language_assistant(assistant_outside, { tools = { now_ms = function() return 0 end,
			schedule = function(step) scheduled_steps[#scheduled_steps + 1] = step end }, read = read_repository_file, list = list_lua_file_paths })
		language_assistant = create_synchronous_language_assistant(checker_assistant, function() table.remove(scheduled_steps, 1)() end, read_repository_file)
	end
	return language_assistant
end

local check_lua_names, resolve_in_files = nil, nil
local function load_name_checker()
	if not check_lua_names then check_lua_names, resolve_in_files = new_names(repository, outside.names, list_lua_file_paths()) end
end
local function resolve_lua_names(path, chunk)
	load_name_checker()
	return (check_lua_names(path, chunk))
end
local commands = create_code_lookup_commands({
	list_lua_file_paths = list_lua_file_paths,
	read_repository_file = read_repository_file,
	list_top_folder_names = function()
		local folder_names = {}
		for _, entry in ipairs(files.list_directory(root) or {}) do
			if entry.file_type == "dir" and not entry.name:find("^%.") and entry.name ~= "lua" then folder_names[#folder_names + 1] = entry.name end
		end
		table.sort(folder_names)
		return folder_names
	end,
	declaration_reader = create_source_declaration_reader({ parse_lua_source = syntax.parse, visit_child_syntax_nodes = visit_child_syntax_nodes }),
	declaration_reader_version = outside.sha256(outside.read(outside.directory .. "source_declaration_reader.lua")),
	function_type_matcher = create_function_type_matcher({ parse_lua_source = syntax.parse }),
	score_name_match = name_search_scoring.create_name_match_scorer(name_synonym_groups),
	split_into_lowercase_words = name_search_scoring.split_into_lowercase_words,
	resolve_module_name = function(path, module_name)
		load_name_checker()
		return resolve_in_files(path, module_name)
	end,
	duplicated_code_finder = create_duplicated_code_finder({ parse_lua_source = syntax.parse, syntax_node_children = syntax.children, resolve_lua_names = resolve_lua_names }),
	is_generated_source = function(source) return third_party_and_generated_files.is_generated_source(repository, source) end, is_third_party_path = function(path) return third_party_and_generated_files.is_third_party_path(repository, path) end,
	is_language_name = function(name)
		return repository.annotation_names[name] ~= nil or outside.inside.globals[name] ~= nil
	end,
	library_path = outside.names.library.path,
	result_cache = result_store,
	find_definition_places = function(path, byte) return get_language_assistant().find_definitions(path, byte) end,
	find_reference_places = function(path, byte) return get_language_assistant().find_references(path, byte) end,
	run_git = function(arguments)
		return outside.programs().run({ "git", "-C", root, unpack(arguments) }, { output = "text" })
	end,
	load_query = function(query_code, query_globals)
		local is_ok, query = pcall(outside.load_text, query_code, "query", query_globals)
		if is_ok then return query end
		return nil, query
	end,
	write_line = outside.print,
})

local command = commands[outside.arguments[1]]
if not command then
	local command_names = {}
	for command_name in pairs(commands) do command_names[#command_names + 1] = command_name end
	table.sort(command_names)
	outside.print_error("say a command: " .. table.concat(command_names, ", ") .. ". The head of lua/annotated_lua/look_up_code.lua says what each takes")
	return false
end
local is_ok = command({ unpack(outside.arguments, 2) })
result_store.finish()
return is_ok
