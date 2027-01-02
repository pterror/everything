-- Finds Lua code that is duplicated, also where the copies have other names for their locals or other constants: for code_lookup_commands.lua.
--
-- create_duplicated_code_finder({ parse_lua_source, syntax_node_children, resolve_lua_names }) -> finder
--   parse_lua_source, syntax_node_children: `parse` and `children` of syntax.lua. resolve_lua_names(path, chunk) -> the result of names.lua's check
-- finder.find_duplicated_code(source_files) -> duplicated_code_groups, unparsable_file_paths
--   source_files: { file_path, source }[]
--   duplicated_code_groups: the most worth merging first, each { copies_are_whole_functions, copy_syntax_node_count, copy_line_count, differing_value_count, removable_syntax_node_count,
--     code_copies: { file_path, first_line_number, last_line_number, first_source_line }[] }
--     differing_value_count: how many constants, and names of locals from outside the copy, a merged function would need as parameters
--
-- Two pieces of code are copies if their syntax trees are equal once locals are numbered in the order of their first use, and numbers, strings and
-- booleans that aren't keys are left out. Annotations don't count. A piece is the parameters and body of a function, or statements that follow each other.
-- Statements that only load a module aren't part of any piece.
--
-- The time and memory grow with the size of the source, also where one statement is repeated thousands of times: functions are grouped by a key, and
-- for statements each position is compared with a bounded number of earlier positions that begin alike, as in LZ77 compression, and a found copy is skipped.

-- A smaller piece is shorter than the function that would replace it is worth.
local MINIMUM_COPY_SYNTAX_NODE_COUNT = 40
local MINIMUM_REMOVABLE_SYNTAX_NODE_COUNT = 25
-- What one call of a merged function costs, besides its arguments: the call and the name of the function.
local CALL_SYNTAX_NODE_COUNT = 3
-- A copy needs this many syntax nodes for each value in which the copies differ. With fewer, what is the same is only the syntax around the values, as in
-- two tables of constants, and a merged function would have little in it but its parameters.
local MINIMUM_SYNTAX_NODE_COUNT_PER_DIFFERING_VALUE = 8
-- Of the earlier positions that begin alike, so many of the first and so many of the latest are compared.
local COMPARED_EARLIER_POSITION_LIMIT = 8

local function create_duplicated_code_finder(dependencies)
	local parse_lua_source, syntax_node_children = dependencies.parse_lua_source, dependencies.syntax_node_children
	local resolve_lua_names = dependencies.resolve_lua_names

	local function list_child_nodes(syntax_node, field_name)
		local child_node = syntax_node[field_name]
		if not child_node then return {} end
		if child_node.type then return { child_node } end
		local child_nodes = {}
		for _, child_element in ipairs(child_node) do
			if child_element.type ~= "Annotation" then child_nodes[#child_nodes + 1] = child_element end
		end
		return child_nodes
	end

	-- The module that an expression `require("name")` loads, or nil.
	local function find_required_module_name(syntax_node, name_declarations)
		if syntax_node and syntax_node.type == "Call" and syntax_node.callee.type == "Name" and syntax_node.callee.name == "require" and type(name_declarations[syntax_node.callee]) ~= "table"
			and syntax_node.args[1] and syntax_node.args[1].type == "String" then
			return syntax_node.args[1].value
		end
		return nil
	end

	local function find_duplicated_code(source_files)
		-- One token for each syntax node of all files, in source order. A piece of code is a range of tokens.
		--   token_shape_numbers: what the node is, without locals and constants. token_local_declaration_numbers: for a use or declaration of a local, the number
		--   of the token that declares it, else 0. token_constant_texts: of a constant, its value. token_local_names: of a local, its name
		local token_shape_numbers, token_local_declaration_numbers, token_constant_texts, token_local_names = {}, {}, {}, {}
		local token_count = 0
		local shape_number_by_text, distinct_shape_count = {}, 0
		local function number_shape_text(text)
			local shape_number = shape_number_by_text[text]
			if not shape_number then
				distinct_shape_count = distinct_shape_count + 1
				shape_number, shape_number_by_text[text] = distinct_shape_count, distinct_shape_count
			end
			return shape_number
		end
		-- The statements of all blocks, one block after another, each block ended by `false`. A statement that only loads a module is `false` too.
		local block_statement_records = {}
		local function_code_pieces = {}
		local unparsable_file_paths = {}

		local function read_file_tokens(source_file_index, syntax_tree, name_declarations)
			local declaration_tokens, required_module_names = {}, {}
			local read_node_tokens

			local function read_block_tokens(block_statements)
				local own_statements = {}
				for _, statement_record in ipairs(block_statements) do
					if statement_record.type ~= "Annotation" then
						local first_token_number = token_count + 1
						read_node_tokens(statement_record)
						local is_module_loading = statement_record.type == "Local" and #statement_record.values == 1
							and find_required_module_name(statement_record.values[1], name_declarations) ~= nil
						own_statements[#own_statements + 1] = not is_module_loading and {
							source_file_index = source_file_index, first_token_number = first_token_number, last_token_number = token_count, first_byte_position = statement_record.from, last_byte_position = statement_record.to,
							statement_shape_number = number_shape_text(table.concat(token_shape_numbers, ",", first_token_number, token_count)),
							is_function_declaration = statement_record.type == "LocalFunction" or statement_record.type == "FunctionDecl",
						} or false
					end
				end
				for _, statement_record in ipairs(own_statements) do block_statement_records[#block_statement_records + 1] = statement_record end
				block_statement_records[#block_statement_records + 1] = false
			end

			-- declaring_statement: of a Function node, the statement that names it. key_role: "key" for a String that names a field or a module
			function read_node_tokens(syntax_node, declaring_statement, is_field_or_module_name)
				token_count = token_count + 1
				local token_number = token_count
				local node_type = syntax_node.type
				local shape_text, declaration_token, constant_text, local_name = node_type, 0, false, false
				if node_type == "Id" then
					declaration_tokens[syntax_node] = token_number
					declaration_token, local_name = token_number, syntax_node.name
					if required_module_names[syntax_node] then shape_text, declaration_token = "Module " .. required_module_names[syntax_node], 0 end
				elseif node_type == "Name" then
					local declaration = name_declarations[syntax_node]
					if type(declaration) ~= "table" then
						shape_text = "Global " .. syntax_node.name
					elseif required_module_names[declaration] then
						shape_text = "Module " .. required_module_names[declaration]
					else
						-- A local whose declaration has no token here, such as a type that only annotations declare, is kept by its name.
						declaration_token, local_name = declaration_tokens[declaration] or 0, syntax_node.name
						if declaration_token == 0 then shape_text = "Global " .. syntax_node.name end
					end
				elseif node_type == "String" then
					if is_field_or_module_name then shape_text = "Key " .. syntax_node.value else shape_text, constant_text = "Constant", ("%q"):format(syntax_node.value) end
				elseif node_type == "Number" then
					shape_text, constant_text = "Constant", tostring(syntax_node.value) .. (syntax_node.suffix or "")
				elseif node_type == "True" or node_type == "False" then
					shape_text, constant_text = "Constant", node_type == "True" and "true" or "false"
				elseif node_type == "Binary" or node_type == "Unary" or node_type == "CompoundAssign" then
					shape_text = node_type .. " " .. syntax_node.op
				elseif node_type == "Function" then
					local is_method = declaring_statement and declaring_statement.method
					if is_method then declaration_tokens[declaring_statement] = token_number end
					shape_text = (is_method and "Method " or "Function ") .. #syntax_node.params .. (syntax_node.vararg and " ..." or "")
				end
				token_shape_numbers[token_number], token_local_declaration_numbers[token_number] = 0, declaration_token
				token_constant_texts[token_number], token_local_names[token_number] = constant_text, local_name

				if node_type == "Local" then
					for statement_position, id in ipairs(syntax_node.names) do
						required_module_names[id] = find_required_module_name(syntax_node.values[statement_position], name_declarations)
					end
				end
				local node_shape_text_parts = { shape_text }
				if node_type == "Chunk" or node_type == "Do" or node_type == "While" or node_type == "Repeat" or node_type == "Clause"
					or node_type == "NumericFor" or node_type == "GenericFor" or node_type == "Function" or node_type == "If" then
					-- The fields with lists of statements are visited as blocks.
					for _, field_name in ipairs(syntax_node_children[node_type]) do
						local is_block = field_name == "body" or field_name == "orelse"
						if is_block and syntax_node[field_name] then
							local child_nodes = list_child_nodes(syntax_node, field_name)
							node_shape_text_parts[#node_shape_text_parts + 1] = field_name .. #child_nodes
							read_block_tokens(child_nodes)
						else
							local child_nodes = list_child_nodes(syntax_node, field_name)
							node_shape_text_parts[#node_shape_text_parts + 1] = #child_nodes
							for _, child_node in ipairs(child_nodes) do read_node_tokens(child_node) end
						end
					end
				else
					local is_module_call = find_required_module_name(syntax_node, name_declarations) ~= nil
					for _, field_name in ipairs(syntax_node_children[node_type]) do
						local child_nodes = list_child_nodes(syntax_node, field_name)
						node_shape_text_parts[#node_shape_text_parts + 1] = #child_nodes
						for _, child_node in ipairs(child_nodes) do
							local is_child_field_or_module_name = child_node.type == "String" and (field_name == "key" or field_name == "method" or is_module_call)
							read_node_tokens(child_node, (node_type == "LocalFunction" or node_type == "FunctionDecl") and field_name == "func" and syntax_node or nil, is_child_field_or_module_name)
						end
					end
				end
				token_shape_numbers[token_number] = number_shape_text(table.concat(node_shape_text_parts, " "))

				if node_type == "Function" then
					function_code_pieces[#function_code_pieces + 1] = { source_file_index = source_file_index, first_token_number = token_number, last_token_number = token_count,
						first_byte_position = (declaring_statement or syntax_node).from, last_byte_position = syntax_node.to }
				end
			end

			read_node_tokens(syntax_tree)
		end

		for source_file_index, source_file in ipairs(source_files) do
			local syntax_tree = parse_lua_source(source_file.source)
			if syntax_tree then
				read_file_tokens(source_file_index, syntax_tree, resolve_lua_names(source_file.file_path, syntax_tree).declarations)
			else
				unparsable_file_paths[#unparsable_file_paths + 1] = source_file.file_path
			end
		end

		-- Pieces with the same key are copies. The key has the shape of each node, and the locals numbered in the order of their first use.
		local function build_code_piece_key(code_piece)
			local code_piece_key_parts, local_numbers, local_count = {}, {}, 0
			for token_number = code_piece.first_token_number, code_piece.last_token_number do
				local declaration_token = token_local_declaration_numbers[token_number]
				local local_number = 0
				if declaration_token ~= 0 then
					local_number = local_numbers[declaration_token]
					if not local_number then
						local_count = local_count + 1
						local_number, local_numbers[declaration_token] = local_count, local_count
					end
				end
				code_piece_key_parts[#code_piece_key_parts + 1] = local_number == 0 and token_shape_numbers[token_number] or token_shape_numbers[token_number] .. "." .. local_number
			end
			return table.concat(code_piece_key_parts, " ")
		end

		local copy_groups_by_key, copy_groups = {}, {}
		local function add_code_piece(code_piece, copies_are_whole_functions)
			local code_piece_key = build_code_piece_key(code_piece)
			local copy_group = copy_groups_by_key[code_piece_key]
			if not copy_group then
				copy_group = { copies_are_whole_functions = copies_are_whole_functions, code_pieces = {}, known_first_token_numbers = {} }
				copy_groups_by_key[code_piece_key], copy_groups[#copy_groups + 1] = copy_group, copy_group
			end
			if not copy_group.known_first_token_numbers[code_piece.first_token_number] then
				copy_group.known_first_token_numbers[code_piece.first_token_number] = true
				copy_group.code_pieces[#copy_group.code_pieces + 1] = code_piece
			end
		end

		for _, function_code_piece in ipairs(function_code_pieces) do
			if function_code_piece.last_token_number - function_code_piece.first_token_number + 1 >= MINIMUM_COPY_SYNTAX_NODE_COUNT then add_code_piece(function_code_piece, true) end
		end

		-- Statements that follow each other.
		local statement_positions_by_beginning = {}
		local function list_statement_beginnings(statement_position)
			local statement_record, following_statement = block_statement_records[statement_position], block_statement_records[statement_position + 1]
			local statement_beginnings = {}
			if following_statement then statement_beginnings[1] = statement_record.statement_shape_number .. " " .. following_statement.statement_shape_number end
			if statement_record.last_token_number - statement_record.first_token_number + 1 >= MINIMUM_COPY_SYNTAX_NODE_COUNT then statement_beginnings[#statement_beginnings + 1] = statement_record.statement_shape_number end
			return statement_beginnings
		end
		local function remember_statement_position(statement_position)
			for _, statement_beginning in ipairs(list_statement_beginnings(statement_position)) do
				local beginning_occurrences = statement_positions_by_beginning[statement_beginning]
				if not beginning_occurrences then
					beginning_occurrences = { first_statement_positions = {}, latest_statement_positions = {}, latest_position_count = 0 }
					statement_positions_by_beginning[statement_beginning] = beginning_occurrences
				end
				if #beginning_occurrences.first_statement_positions < COMPARED_EARLIER_POSITION_LIMIT then
					beginning_occurrences.first_statement_positions[#beginning_occurrences.first_statement_positions + 1] = statement_position
				else
					beginning_occurrences.latest_statement_positions[beginning_occurrences.latest_position_count % COMPARED_EARLIER_POSITION_LIMIT + 1] = statement_position
					beginning_occurrences.latest_position_count = beginning_occurrences.latest_position_count + 1
				end
			end
		end

		-- How many statements at statement_position copy those at earlier_statement_position, with locals matched one to one, and how many syntax nodes they are.
		local function measure_copied_statements(earlier_statement_position, statement_position)
			local local_by_earlier_local, earlier_local_by_local = {}, {}
			local statement_count, syntax_node_count = 0, 0
			while earlier_statement_position + statement_count < statement_position do
				local earlier_statement, statement_record = block_statement_records[earlier_statement_position + statement_count], block_statement_records[statement_position + statement_count]
				if not earlier_statement or not statement_record or earlier_statement.statement_shape_number ~= statement_record.statement_shape_number then break end
				local node_count = statement_record.last_token_number - statement_record.first_token_number + 1
				for token_offset = 0, node_count - 1 do
					local earlier_local = token_local_declaration_numbers[earlier_statement.first_token_number + token_offset]
					local own_local = token_local_declaration_numbers[statement_record.first_token_number + token_offset]
					if (earlier_local == 0) ~= (own_local == 0) then return statement_count, syntax_node_count end
					if earlier_local ~= 0 then
						local expected_local, expected_earlier_local = local_by_earlier_local[earlier_local], earlier_local_by_local[own_local]
						if expected_local and expected_local ~= own_local or expected_earlier_local and expected_earlier_local ~= earlier_local then
							return statement_count, syntax_node_count
						end
						local_by_earlier_local[earlier_local], earlier_local_by_local[own_local] = own_local, earlier_local
					end
				end
				statement_count, syntax_node_count = statement_count + 1, syntax_node_count + node_count
			end
			return statement_count, syntax_node_count
		end

		local function make_statement_code_piece(statement_position, statement_count)
			local first_statement, last_statement = block_statement_records[statement_position], block_statement_records[statement_position + statement_count - 1]
			return { source_file_index = first_statement.source_file_index, first_token_number = first_statement.first_token_number, last_token_number = last_statement.last_token_number,
				first_byte_position = first_statement.first_byte_position, last_byte_position = last_statement.last_byte_position }
		end

		local statement_position = 1
		while statement_position <= #block_statement_records do
			local best_earlier_position, best_statement_count, best_node_count = nil, 0, 0
			if block_statement_records[statement_position] then
				for _, statement_beginning in ipairs(list_statement_beginnings(statement_position)) do
					local beginning_occurrences = statement_positions_by_beginning[statement_beginning]
					for _, statement_position_list in ipairs(beginning_occurrences and { beginning_occurrences.first_statement_positions, beginning_occurrences.latest_statement_positions } or {}) do
						for _, earlier_statement_position in ipairs(statement_position_list) do
							local statement_count, syntax_node_count = measure_copied_statements(earlier_statement_position, statement_position)
							if syntax_node_count > best_node_count then
								best_earlier_position, best_statement_count, best_node_count = earlier_statement_position, statement_count, syntax_node_count
							end
						end
					end
				end
			end
			local advance_count = 1
			if best_node_count >= MINIMUM_COPY_SYNTAX_NODE_COUNT then
				advance_count = best_statement_count
				-- One function declaration is grouped as a function.
				if best_statement_count > 1 or not block_statement_records[statement_position].is_function_declaration then
					add_code_piece(make_statement_code_piece(best_earlier_position, best_statement_count), false)
					add_code_piece(make_statement_code_piece(statement_position, best_statement_count), false)
				end
			end
			for skipped_statement_position = statement_position, statement_position + advance_count - 1 do
				if block_statement_records[skipped_statement_position] then remember_statement_position(skipped_statement_position) end
			end
			statement_position = statement_position + advance_count
		end

		-- How much code merging a group would remove.
		local candidate_copy_groups = {}
		for _, copy_group in ipairs(copy_groups) do
			table.sort(copy_group.code_pieces, function(first_compared_item, second_compared_item) return first_compared_item.first_token_number < second_compared_item.first_token_number end)
			local code_pieces, covered_until = {}, 0
			for _, code_piece in ipairs(copy_group.code_pieces) do
				if code_piece.first_token_number > covered_until then
					code_pieces[#code_pieces + 1], covered_until = code_piece, code_piece.last_token_number
				end
			end
			if #code_pieces > 1 then
				local syntax_node_count = code_pieces[1].last_token_number - code_pieces[1].first_token_number + 1
				local known_varying_value_columns, differing_value_count = {}, 0
				for token_offset = 0, syntax_node_count - 1 do
					local varying_value_by_copy, is_value_varying = {}, false
					for code_piece_index, code_piece in ipairs(code_pieces) do
						local token_number = code_piece.first_token_number + token_offset
						local declaration_token = token_local_declaration_numbers[token_number]
						local varying_value = token_constant_texts[token_number]
							or declaration_token ~= 0 and (declaration_token < code_piece.first_token_number or declaration_token > code_piece.last_token_number) and token_local_names[token_number]
							or ""
						varying_value_by_copy[code_piece_index] = varying_value
						is_value_varying = is_value_varying or varying_value ~= varying_value_by_copy[1]
					end
					if is_value_varying then
						local varying_value_column = table.concat(varying_value_by_copy, "\0")
						if not known_varying_value_columns[varying_value_column] then
							known_varying_value_columns[varying_value_column], differing_value_count = true, differing_value_count + 1
						end
					end
				end
				local removable_syntax_node_count = (#code_pieces - 1) * syntax_node_count - #code_pieces * (CALL_SYNTAX_NODE_COUNT + differing_value_count) - differing_value_count
				if removable_syntax_node_count >= MINIMUM_REMOVABLE_SYNTAX_NODE_COUNT and syntax_node_count >= MINIMUM_SYNTAX_NODE_COUNT_PER_DIFFERING_VALUE * differing_value_count then
					candidate_copy_groups[#candidate_copy_groups + 1] = { copies_are_whole_functions = copy_group.copies_are_whole_functions, code_pieces = code_pieces, syntax_node_count = syntax_node_count,
						differing_value_count = differing_value_count, removable_syntax_node_count = removable_syntax_node_count }
				end
			end
		end

		-- A group whose copies all lie inside copies of larger groups adds nothing.
		table.sort(candidate_copy_groups, function(first_compared_item, second_compared_item)
			if first_compared_item.syntax_node_count ~= second_compared_item.syntax_node_count then return first_compared_item.syntax_node_count > second_compared_item.syntax_node_count end
			return first_compared_item.code_pieces[1].first_token_number < second_compared_item.code_pieces[1].first_token_number
		end)
		local covering_last_tokens, reported_copy_groups = {}, {}
		for _, copy_group in ipairs(candidate_copy_groups) do
			local is_covered = true
			for _, code_piece in ipairs(copy_group.code_pieces) do
				is_covered = is_covered and (covering_last_tokens[code_piece.first_token_number] or 0) >= code_piece.last_token_number
			end
			if not is_covered then
				reported_copy_groups[#reported_copy_groups + 1] = copy_group
				for _, code_piece in ipairs(copy_group.code_pieces) do
					for token_number = code_piece.first_token_number, code_piece.last_token_number do
						if (covering_last_tokens[token_number] or 0) < code_piece.last_token_number then covering_last_tokens[token_number] = code_piece.last_token_number end
					end
				end
			end
		end
		table.sort(reported_copy_groups, function(first_compared_item, second_compared_item)
			if first_compared_item.removable_syntax_node_count ~= second_compared_item.removable_syntax_node_count then return first_compared_item.removable_syntax_node_count > second_compared_item.removable_syntax_node_count end
			return first_compared_item.code_pieces[1].first_token_number < second_compared_item.code_pieces[1].first_token_number
		end)

		local line_first_bytes_by_source_file_index = {}
		local function find_line_number(source_file_index, byte_position)
			local line_first_bytes = line_first_bytes_by_source_file_index[source_file_index]
			if not line_first_bytes then
				line_first_bytes = { 1 }
				for first_byte_position in source_files[source_file_index].source:gmatch("\n()") do line_first_bytes[#line_first_bytes + 1] = first_byte_position end
				line_first_bytes_by_source_file_index[source_file_index] = line_first_bytes
			end
			local lowest_line_number, highest_line_number = 1, #line_first_bytes
			while lowest_line_number < highest_line_number do
				local middle_line_number = math.ceil((lowest_line_number + highest_line_number) / 2)
				if line_first_bytes[middle_line_number] <= byte_position then lowest_line_number = middle_line_number else highest_line_number = middle_line_number - 1 end
			end
			return lowest_line_number, line_first_bytes[lowest_line_number]
		end

		local duplicated_code_groups = {}
		for copy_group_index, copy_group in ipairs(reported_copy_groups) do
			local code_copies = {}
			for code_piece_index, code_piece in ipairs(copy_group.code_pieces) do
				local first_line_number, line_first_byte = find_line_number(code_piece.source_file_index, code_piece.first_byte_position)
				code_copies[code_piece_index] = { file_path = source_files[code_piece.source_file_index].file_path, first_line_number = first_line_number,
					last_line_number = (find_line_number(code_piece.source_file_index, code_piece.last_byte_position)),
					first_source_line = source_files[code_piece.source_file_index].source:match("[^\r\n]*", line_first_byte) }
			end
			duplicated_code_groups[copy_group_index] = { copies_are_whole_functions = copy_group.copies_are_whole_functions, copy_syntax_node_count = copy_group.syntax_node_count,
				copy_line_count = code_copies[1].last_line_number - code_copies[1].first_line_number + 1, differing_value_count = copy_group.differing_value_count,
				removable_syntax_node_count = copy_group.removable_syntax_node_count, code_copies = code_copies }
		end
		return duplicated_code_groups, unparsable_file_paths
	end

	return { find_duplicated_code = find_duplicated_code }
end

return create_duplicated_code_finder
