-- What one Lua source declares, as far as the source alone says it: for code_lookup_commands.lua.
--
-- create_source_declaration_reader({ parse_lua_source, visit_child_syntax_nodes }) -> reader. Both: `parse` and `visit_child_syntax_nodes` of syntax.lua.
-- reader.read_file_declarations(source) -> { file_header_comment, required_module_names, declarations, is_unparsable? }
--   file_header_comment: the comment at the top of the file, or "". required_module_names: the texts that `require` is called with
--   declarations: in source order, each { declared_name, declaration_kind, enclosing_name, line_number, name_first_byte, table_key_first_bytes,
--     declaration_first_byte, declaration_last_byte, documentation_comment, parameter_list, result_type_texts, declared_type_text, is_visible_to_other_files }
--     declaration_kind: "function", "type", "type field", "interface", "interface member" or "value" (an exported field that is none of these)
--     enclosing_name: the name of the function, type or interface around it, or "". Bytes are counted from 1
--     is_in_returned_table: a function `M.name` where the file returns M. owner_table_name: `M` of another function `M.name`
--     table_key_first_bytes: of the keys under which a function is put into a table, as in `{ read = read_file }`
--     parameter_list: { parameter_name, parameter_type_text }[] of a function, the text "" if the type isn't written
--     result_type_texts: those of the first `returns` line
-- reader.list_referenced_names(source, first_byte, last_byte) -> { referenced_name, name_first_byte }[]: the names of variables, fields and methods that
--   stand between these bytes, in source order
local function join_annotation_lines(text)
	return (text:gsub("\n%s*%-%-:", " "):gsub("%s+", " "))
end

local function create_source_declaration_reader(dependencies)
	local parse_lua_source, visit_child_syntax_nodes = dependencies.parse_lua_source, dependencies.visit_child_syntax_nodes

	local function read_file_declarations(source)
		local chunk = parse_lua_source(source)
		local source_lines, line_first_bytes = {}, {}
		local line_first_byte = 1
		for source_line in (source .. "\n"):gmatch("([^\n]*)\n") do
			source_lines[#source_lines + 1], line_first_bytes[#line_first_bytes + 1] = source_line, line_first_byte
			line_first_byte = line_first_byte + #source_line + 1
		end
		local function line_number_of_byte(byte)
			local low, high = 1, #line_first_bytes
			while low < high do
				local middle = math.ceil((low + high) / 2)
				if line_first_bytes[middle] <= byte then low = middle else high = middle - 1 end
			end
			return low
		end
		local header_lines = {}
		for _, source_line in ipairs(source_lines) do
			local comment_text = not source_line:find("^%-%-:") and source_line:match("^%-%-%s?(.*)$")
			if comment_text then
				header_lines[#header_lines + 1] = comment_text
			elseif not (#header_lines == 0 and source_line:find("^#!")) then
				break
			end
		end
		local file_outline = { file_header_comment = table.concat(header_lines, "\n"), required_module_names = {}, declarations = {} }
		if not chunk then
			file_outline.is_unparsable = true
			return file_outline
		end

		-- The comment directly above a line. One that stands above other `--:` lines is not of this declaration for certain.
		local function read_comment_above(line_number)
			local comment_lines = {}
			for number = line_number - 1, 1, -1 do
				local comment_text = source_lines[number]:match("^%s*%-%-(.*)$")
				if not comment_text or comment_text:sub(1, 1) == ":" then break end
				table.insert(comment_lines, 1, (comment_text:gsub("^%s", "")))
			end
			return table.concat(comment_lines, "\n")
		end
		local function source_text_of_node(node)
			return join_annotation_lines(source:sub(node.from, node.to))
		end
		local declarations = file_outline.declarations
		local function add_declaration(declaration_kind, declared_name, enclosing_name, name_node, whole_node, documentation_comment)
			local declaration = { declaration_kind = declaration_kind, declared_name = declared_name, enclosing_name = enclosing_name,
				line_number = line_number_of_byte(name_node.from), name_first_byte = name_node.from, declaration_first_byte = whole_node.from,
				declaration_last_byte = whole_node.to,
				documentation_comment = documentation_comment or read_comment_above(line_number_of_byte(whole_node.from)),
				parameter_list = {}, result_type_texts = {}, declared_type_text = "", is_visible_to_other_files = false, table_key_first_bytes = {} }
			declarations[#declarations + 1] = declaration
			return declaration
		end

		local function visit_annotation_statements(statements, visit_statement)
			for _, statement in ipairs(statements) do
				if statement.type == "Annotation" then
					for _, annotation_statement in ipairs(statement.statements) do visit_statement(annotation_statement) end
					visit_annotation_statements(statement.statements, visit_statement)
				end
			end
		end
		local function read_annotation_call(statement)
			local call = statement.type == "CallStatement" and statement.call
			if call and call.callee and call.callee.type == "Name" then return call.callee.name, call.args end
			return nil
		end

		local function read_signature(declaration, function_node)
			local parameter_type_texts, has_results = {}, false
			visit_annotation_statements(function_node.body, function(statement)
				local called_name, arguments = read_annotation_call(statement)
				if (called_name == "is" or called_name == "is_whole") and #arguments == 2 and arguments[1].type == "Name" then
					parameter_type_texts[arguments[1].name] = parameter_type_texts[arguments[1].name] or source_text_of_node(arguments[2])
				elseif called_name == "returns" and not has_results then
					has_results = true
					for position, argument in ipairs(arguments) do declaration.result_type_texts[position] = source_text_of_node(argument) end
				end
			end)
			local parameter_list = declaration.parameter_list
			for _, parameter in ipairs(function_node.params) do
				parameter_list[#parameter_list + 1] = { parameter_name = parameter.name, parameter_type_text = parameter_type_texts[parameter.name] or "" }
			end
			if function_node.vararg then parameter_list[#parameter_list + 1] = { parameter_name = "...", parameter_type_text = parameter_type_texts["..."] or "" } end
		end

		local interface_names, annotated_type_texts, owner_names = {}, {}, {}
		-- The table items whose value is a name, as `read = read_file`
		local named_value_items = {}
		local function read_type_fields(type_node, enclosing_name)
			if type_node.type == "Table" then
				for _, item in ipairs(type_node.items) do
					local key = item.key
					if key and key.type == "String" then
						local field_declaration = add_declaration("type field", key.value, enclosing_name, key, item)
						field_declaration.declared_type_text = source_text_of_node(item.value)
						read_type_fields(item.value, enclosing_name .. "." .. key.value)
					end
				end
			else
				visit_child_syntax_nodes(type_node, function(child) read_type_fields(child, enclosing_name) end)
			end
		end
		local function read_annotation_statement(statement, annotation_node)
			local called_name, arguments = read_annotation_call(statement)
			if called_name == "is_interface" and arguments[1] and arguments[1].type == "Name" then
				local interface_name = arguments[1].name
				interface_names[interface_name] = true
				add_declaration("interface", interface_name, "", arguments[1], annotation_node, read_comment_above(line_number_of_byte(annotation_node.from)))
			elseif called_name == "is_interface_field" and arguments[2] and arguments[1].type == "Index" and arguments[1].key.type == "String"
				and arguments[1].object.type == "Name" then
				local member = add_declaration("interface member", arguments[1].key.value, arguments[1].object.name, arguments[1].key, annotation_node)
				member.declared_type_text = source_text_of_node(arguments[2])
			elseif called_name == "is" and #arguments == 2 and arguments[1].type == "Name" then
				annotated_type_texts[arguments[1].name] = annotated_type_texts[arguments[1].name] or source_text_of_node(arguments[2])
			elseif statement.type == "Assign" and #statement.targets == 1 and statement.targets[1].type == "Name" and #statement.values == 1 then
				local target, value = statement.targets[1], statement.values[1]
				if value.type == "Table" or value.type == "Call" or value.type == "Name" or value.type == "Index" then
					add_declaration("type", target.name, "", target, statement).declared_type_text = source_text_of_node(value)
					read_type_fields(value, target.name)
				end
			elseif statement.type == "FunctionDecl" and statement.target.type == "Name" then
				add_declaration("type", statement.target.name, "", statement.target, statement).declared_type_text = source_text_of_node(statement.func)
				read_type_fields(statement.func, statement.target.name)
			end
		end

		-- -> the name that a function is assigned to, what it is a field of or nil, and the node of the name
		local function read_assignment_target(target)
			if target.type == "Name" then
				return target.name, nil, target
			elseif target.type == "Index" and target.key.type == "String" and target.object.type == "Name" then
				return target.key.value, target.object.name, target.key
			end
			return nil
		end

		local visit_code
		local function add_function(function_name, enclosing_name, name_node, whole_node, function_node, owner_name)
			local is_member = owner_name and interface_names[owner_name]
			local declaration = add_declaration(is_member and "interface member" or "function", function_name, is_member and owner_name or enclosing_name,
				name_node, whole_node)
			owner_names[declaration] = owner_name
			read_signature(declaration, function_node)
			for _, statement in ipairs(function_node.body) do visit_code(statement, function_name) end
		end
		function visit_code(node, enclosing_name)
			local node_type = node.type
			if node_type == "Annotation" then
				for _, statement in ipairs(node.statements) do
					read_annotation_statement(statement, node)
					if statement.type == "Annotation" then visit_code(statement, enclosing_name) end
				end
				return
			elseif node_type == "LocalFunction" then
				add_function(node.name.name, enclosing_name, node.name, node, node.func)
				return
			elseif node_type == "FunctionDecl" then
				local function_name, owner_name, name_node = read_assignment_target(node.target)
				if function_name then
					add_function(function_name, enclosing_name, name_node, node, node.func, owner_name)
					return
				end
			elseif node_type == "Local" and #node.names == 1 and #node.values == 1 and node.values[1].type == "Function" then
				add_function(node.names[1].name, enclosing_name, node.names[1], node, node.values[1])
				return
			elseif node_type == "Assign" and #node.targets == 1 and #node.values == 1 and node.values[1].type == "Function" then
				local function_name, owner_name, name_node = read_assignment_target(node.targets[1])
				if function_name then
					add_function(function_name, enclosing_name, name_node, node, node.values[1], owner_name)
					return
				end
			elseif node_type == "Item" and node.key and node.key.type == "String" and node.value.type == "Function" then
				add_function(node.key.value, enclosing_name, node.key, node, node.value)
				return
			elseif node_type == "Item" and node.key and node.key.type == "String" and node.value.type == "Name" then
				named_value_items[#named_value_items + 1] = { item_node = node, enclosing_name = enclosing_name }
			elseif node_type == "Call" and node.callee.type == "Name" and node.callee.name == "require" and node.args[1] and node.args[1].type == "String" then
				file_outline.required_module_names[#file_outline.required_module_names + 1] = node.args[1].value
			end
			visit_child_syntax_nodes(node, function(child) visit_code(child, enclosing_name) end)
		end
		for _, statement in ipairs(chunk.body) do visit_code(statement, "") end

		-- What other files can get: what the last `return` of the file gives.
		local returned_value
		for position = #chunk.body, 1, -1 do
			if chunk.body[position].type ~= "Annotation" then
				returned_value = chunk.body[position].type == "Return" and chunk.body[position].values[1] or nil
				break
			end
		end
		local exported_names, returned_local_name = {}, nil
		local function read_exported_items(table_node)
			for _, item in ipairs(table_node.items) do
				if item.key and item.key.type == "String" then
					if item.value.type == "Name" then
						exported_names[item.value.name] = true
					else
						exported_names[item.key.value] = true
					end
				end
			end
		end
		if returned_value and returned_value.type == "Table" then
			read_exported_items(returned_value)
		elseif returned_value and returned_value.type == "Name" then
			returned_local_name = returned_value.name
			exported_names[returned_local_name] = true
			for _, statement in ipairs(chunk.body) do
				if statement.type == "Local" and statement.names[1].name == returned_local_name and statement.values[1] and statement.values[1].type == "Table" then
					read_exported_items(statement.values[1])
				end
			end
		elseif returned_value and returned_value.type == "Function" then
			local declaration = add_declaration("function", "(returned function)", "", returned_value, returned_value, file_outline.file_header_comment)
			read_signature(declaration, returned_value)
			declaration.is_returned_by_file = true
			declaration.is_visible_to_other_files = true
		end
		local declared_names = {}
		for _, declaration in ipairs(declarations) do
			local kind = declaration.declaration_kind
			local owner_name = owner_names[declaration]
			if owner_name and owner_name == returned_local_name then
				declaration.is_in_returned_table = true
			elseif owner_name and not interface_names[owner_name] then
				declaration.owner_table_name = owner_name
			end
			if kind == "interface member" or kind == "type field" or kind == "type" or kind == "interface" or owner_name and owner_name == returned_local_name then
				declaration.is_visible_to_other_files = true
			elseif declaration.enclosing_name == "" and kind == "function" and not owner_name and exported_names[declaration.declared_name] then
				declaration.is_visible_to_other_files = true
			end
			if declaration.declared_type_text == "" and declaration.enclosing_name == "" then
				declaration.declared_type_text = annotated_type_texts[declaration.declared_name] or ""
			end
			declared_names[declaration.declared_name] = true
		end
		-- The values of the returned table that aren't functions.
		for _, statement in ipairs(chunk.body) do
			if statement.type == "Assign" and #statement.targets == 1 then
				local value_name, owner_name, name_node = read_assignment_target(statement.targets[1])
				if value_name and owner_name and owner_name == returned_local_name and not declared_names[value_name] and not interface_names[owner_name] then
					add_declaration("value", value_name, "", name_node, statement).is_visible_to_other_files = true
					declared_names[value_name] = true
				end
			end
		end
		for _, named_value_item in ipairs(named_value_items) do
			local item_node = named_value_item.item_node
			for _, declaration in ipairs(declarations) do
				if declaration.declaration_kind == "function" and declaration.declared_name == item_node.value.name
					and (declaration.enclosing_name == named_value_item.enclosing_name or declaration.enclosing_name == "") then
					declaration.table_key_first_bytes[#declaration.table_key_first_bytes + 1] = item_node.key.from
				end
			end
		end
		if returned_local_name then
			for _, declaration in ipairs(declarations) do
				if declaration.declaration_kind == "function" and declaration.enclosing_name == "" and declaration.declared_name == returned_local_name then
					declaration.is_returned_by_file = true
				end
			end
		end
		table.sort(declarations, function(first, second) return first.name_first_byte < second.name_first_byte end)
		return file_outline
	end

	local function list_referenced_names(source, first_byte, last_byte)
		local referenced_names, seen_bytes = {}, {}
		local function add_name(referenced_name, name_first_byte)
			if name_first_byte >= first_byte and name_first_byte <= last_byte and not seen_bytes[name_first_byte] then
				seen_bytes[name_first_byte] = true
				referenced_names[#referenced_names + 1] = { referenced_name = referenced_name, name_first_byte = name_first_byte }
			end
		end
		local function visit_node(node)
			if node.from > last_byte or node.to < first_byte then return end
			if node.type == "Name" then
				add_name(node.name, node.from)
			elseif node.type == "Index" and node.key.type == "String" and node.key.to - node.key.from + 1 == #node.key.value then
				add_name(node.key.value, node.key.from)
			elseif node.type == "MethodCall" then
				add_name(node.method.value, node.method.from)
			end
			visit_child_syntax_nodes(node, visit_node)
		end
		local chunk = parse_lua_source(source)
		if chunk then visit_child_syntax_nodes(chunk, visit_node) end
		table.sort(referenced_names, function(first, second) return first.name_first_byte < second.name_first_byte end)
		return referenced_names
	end

	return { read_file_declarations = read_file_declarations, list_referenced_names = list_referenced_names }
end

return create_source_declaration_reader
