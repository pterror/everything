-- Checks that the names which a file declares are made of words of a vocabulary (docs/vocabulary.md, "The name check"). It knows no word itself: check_names.lua
-- hands it the vocabulary of this repository.
--
--   create_name_check(vocabulary_entries, vocabulary_file_path) -> name_check. The entries are as in lua/pdog/vocabulary.lua
--   name_check.find_name_problem(checked_name) -> nil, or what is wrong with the name and what to write
--   list_declared_names(syntax_chunk, declarations_by_node) -> { declared_name, declaration_form, from, to }[]. declarations_by_node: those of names.lua.
--     declaration_form: "variable": a local, parameter or loop variable; "type": one that an annotation declares; "type_member": a field of such a type,
--     or a function of an interface; "field": a field that code writes, as a table key, by assigning to it or as `function module.field`
--   parse_path_list(list_text) -> { listed_path, from, to }[], and { from, to, error_message }[] for the lines that aren't valid
--   find_path_entry_for_file(path_entries_by_path, file_path) -> the entry of the file or of a folder that it is in, or nil
local children = require("annotated_lua.syntax").children
local read_interfaces = require("annotated_lua.declared_interfaces")

local vocabulary_check = {}

-- Where the words of a name are in it: snake_case, camelCase and UPPER_CASE, where digits belong to the letters before them.
local function find_name_words(checked_name)
	local name_words = {}
	local search_position = 1
	while search_position <= #checked_name do
		local first_position, last_position = checked_name:find("^%u%u+%d*", search_position)
		-- In "URLSource" the "S" begins the next word.
		if first_position and last_position < #checked_name and checked_name:find("^%l", last_position + 1) then last_position = last_position - 1 end
		if not first_position then first_position, last_position = checked_name:find("^%u?%l+%d*", search_position) end
		if not first_position then first_position, last_position = checked_name:find("^%u%d*", search_position) end
		if first_position then
			name_words[#name_words + 1] = { start_position = first_position, end_position = last_position }
			search_position = last_position + 1
		else
			search_position = search_position + 1
		end
	end
	return name_words
end

local function copy_letter_case(replacement_spelling, written_word)
	if #written_word > 1 and not written_word:find("%l") then return replacement_spelling:upper() end
	if written_word:find("^%u") then return (replacement_spelling:gsub("^%l", string.upper):gsub("_(%l)", string.upper)) end
	return replacement_spelling
end

function vocabulary_check.create_name_check(vocabulary_entries, vocabulary_file_path)
	local is_defined_spelling, replacements_by_alias = {}, {}
	local function assert_spelling_is_new(spelling)
		assert(not is_defined_spelling[spelling] and not replacements_by_alias[spelling], "the vocabulary has '" .. spelling .. "' twice")
	end
	for _, vocabulary_entry in ipairs(vocabulary_entries) do
		assert_spelling_is_new(vocabulary_entry.defined_word)
		is_defined_spelling[vocabulary_entry.defined_word] = true
		for _, word_form in ipairs(vocabulary_entry.word_forms or {}) do
			assert_spelling_is_new(word_form)
			is_defined_spelling[word_form] = true
		end
		for _, word_alias in ipairs(vocabulary_entry.word_aliases or {}) do
			assert_spelling_is_new(word_alias.alias_spelling)
			replacements_by_alias[word_alias.alias_spelling] = word_alias.replacement_spelling
		end
	end
	for alias_spelling, replacement_spelling in pairs(replacements_by_alias) do
		for replacement_word in replacement_spelling:gmatch("[^_]+") do
			assert(is_defined_spelling[replacement_word], "the alias '" .. alias_spelling .. "' stands for '" .. replacement_word .. "', which the vocabulary doesn't define")
		end
	end

	local name_check = {}
	function name_check.find_name_problem(checked_name)
		-- Lua's metamethods, and type parameters such as `T` and `T2`.
		if checked_name:find("^__") or checked_name:find("^%u%d?$") then return nil end
		local alias_descriptions, undefined_words, replaced_name_parts, copied_until_position = {}, {}, {}, 0
		for _, name_word in ipairs(find_name_words(checked_name)) do
			local written_word = checked_name:sub(name_word.start_position, name_word.end_position)
			local lowercase_word = written_word:lower()
			local replacement_spelling = replacements_by_alias[lowercase_word]
			if replacement_spelling then
				alias_descriptions[#alias_descriptions + 1] = "'" .. lowercase_word .. "', an alias of '" .. replacement_spelling .. "'"
				replaced_name_parts[#replaced_name_parts + 1] = checked_name:sub(copied_until_position + 1, name_word.start_position - 1)
					.. copy_letter_case(replacement_spelling, written_word)
				copied_until_position = name_word.end_position
			elseif not is_defined_spelling[lowercase_word] then
				undefined_words[#undefined_words + 1] = "'" .. lowercase_word .. "'"
			end
		end
		local problem_descriptions = {}
		if alias_descriptions[1] then
			problem_descriptions[#problem_descriptions + 1] = "uses " .. table.concat(alias_descriptions, " and ") .. ": write '"
				.. table.concat(replaced_name_parts) .. checked_name:sub(copied_until_position + 1) .. "'"
		end
		if undefined_words[1] then
			problem_descriptions[#problem_descriptions + 1] = "uses " .. table.concat(undefined_words, " and ")
				.. ", which the vocabulary doesn't define: write words that it defines, or first define "
				.. (undefined_words[2] and "these" or "this one") .. " with a meaning in " .. vocabulary_file_path
		end
		if not problem_descriptions[1] then return nil end
		return "'" .. checked_name .. "' " .. table.concat(problem_descriptions, "; it also ")
	end
	return name_check
end

function vocabulary_check.list_declared_names(syntax_chunk, declarations_by_node)
	local declared_names = {}
	local function add_declared_name(syntax_node, declared_name, declaration_form)
		declared_names[#declared_names + 1] = { declared_name = declared_name, declaration_form = declaration_form, from = syntax_node.from, to = syntax_node.to }
	end
	local interface_member_statements = read_interfaces(syntax_chunk, declarations_by_node).member_statements
	-- `local concat = table.concat` imports a name that is declared elsewhere.
	local is_imported_name = {}
	-- Nodes and whether they are in an annotation, without recursion, as code can be nested deeper than the stack.
	local node_stack, annotation_flag_stack, stack_size = { syntax_chunk }, { false }, 1
	while stack_size > 0 do
		local syntax_node, is_in_annotation = node_stack[stack_size], annotation_flag_stack[stack_size]
		stack_size = stack_size - 1
		local node_type = syntax_node.type
		if node_type == "Annotation" then
			is_in_annotation = true
		elseif node_type == "Local" then
			for name_index, name_node in ipairs(syntax_node.names) do
				local value_node = syntax_node.values[name_index]
				if value_node and value_node.type == "Index" and value_node.key.type == "String" and value_node.key.value == name_node.name then
					is_imported_name[name_node] = true
				end
			end
		elseif node_type == "Id" then
			if not is_imported_name[syntax_node] then add_declared_name(syntax_node, syntax_node.name, "variable") end
		elseif node_type == "Table" then
			for _, table_item in ipairs(syntax_node.items) do
				-- A key in brackets is data, not a name.
				if table_item.named then add_declared_name(table_item.key, table_item.key.value, is_in_annotation and "type_member" or "field") end
			end
		elseif node_type == "FunctionDecl" or node_type == "Assign" then
			for _, target_node in ipairs(syntax_node.targets or { syntax_node.target }) do
				if target_node.type == "Index" and target_node.key.type == "String" and target_node.named then
					add_declared_name(target_node.key, target_node.key.value, interface_member_statements[syntax_node] and "type_member" or "field")
				elseif target_node.type == "Name" and is_in_annotation and declarations_by_node[target_node] == target_node then
					add_declared_name(target_node, target_node.name, "type")
				end
			end
		end
		local child_field_names = children[node_type]
		for field_index = #child_field_names, 1, -1 do
			local child_value = syntax_node[child_field_names[field_index]]
			if child_value and child_value.type then
				stack_size = stack_size + 1
				node_stack[stack_size], annotation_flag_stack[stack_size] = child_value, is_in_annotation
			elseif child_value then
				for child_index = #child_value, 1, -1 do
					stack_size = stack_size + 1
					node_stack[stack_size], annotation_flag_stack[stack_size] = child_value[child_index], is_in_annotation
				end
			end
		end
	end
	return declared_names
end

function vocabulary_check.parse_path_list(list_text)
	local path_entries, invalid_list_lines = {}, {}
	local is_listed_path = {}
	for start_position, list_line in list_text:gmatch("()([^\n]*)") do
		if list_line ~= "" and not list_line:find("^#") then
			local end_position = start_position + #list_line - 1
			local error_message = is_listed_path[list_line] and "'" .. list_line .. "' is in this list twice"
				or list_line:find("%s") and "a line of this list is one path, or a comment that begins with '#'"
			if error_message then
				invalid_list_lines[#invalid_list_lines + 1] = { from = start_position, to = end_position, error_message = error_message }
			else
				is_listed_path[list_line] = true
				path_entries[#path_entries + 1] = { listed_path = list_line, from = start_position, to = end_position }
			end
		end
	end
	return path_entries, invalid_list_lines
end

function vocabulary_check.find_path_entry_for_file(path_entries_by_path, file_path)
	if path_entries_by_path[file_path] then return path_entries_by_path[file_path] end
	-- A folder's path ends in "/".
	for slash_position in file_path:gmatch("()/") do
		local path_entry = path_entries_by_path[file_path:sub(1, slash_position)]
		if path_entry then return path_entry end
	end
	return nil
end

return vocabulary_check
