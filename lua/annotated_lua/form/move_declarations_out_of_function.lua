-- Moves declarations out of a function into two new modules: one declares an interface, and one implements it with a constructor, which gets what the moved code used from around it
-- as arguments and returns an object with that interface. The source calls the constructor where the declarations were, and reads what moved from that object. The source doesn't load the
-- implementation: change.lua hands the constructor down to it from the composition root.
--
-- move_declarations_out_of_function(repository_reader) -> plan(requested_move). repository_reader: of move_declarations.lua, and:
--   facts(path) -> facts of facts.lua, or false; types() -> types.lua of the checker that gave the last facts; type_named(path, name?): as signatures.lua takes it
--   compile(source) -> bytecode, or nil and why
-- plan(requested_move) -> plan, or nil and why the move can't be read
--   requested_move: { source_module, source_function, declaration_names, destination_module, interface_module, interface_name, member_names_by_declaration }.
--     source_function: a function at the top level of the module, as it is written, such as "M.open". member_names_by_declaration: one for each moved declaration that the code that stays uses
--   plan: { results = { [source path] = { places, uses } }, created = { [path] = source }, problems, source_file_edits: edits of rewrite.lua to the source file, without the constructor call,
--     constructor = { source_file_path, constructor_name, constructor_call_position, call_text_before_constructor, call_text_after_constructor, added_require_position, implementation_module, implementation_local_name, interface_local_name,
--     constructor_type_parts, modules_of_constructor_type, constructor_dependency_type_name } }. The call is call_text_before_constructor, what stands for the constructor there, and call_text_after_constructor.
--
-- Two modules that share a variable which changes are still one piece. So a variable that is assigned after the constructor is called moves together with everything that uses it, or nothing moves.
-- The new modules require the helper modules that their code uses. A module that the source loads though it implements an interface (data/conventions/loaded_implementations.txt)
-- isn't one, so the source, which loads it already, passes it on: as the interface that its table is declared as, or, if it isn't declared as one, each function that the
-- moved code uses of it, with the type that the module states for it.
--
-- The program has to do the same afterwards. So nothing is moved if the constructor would have to be called after the first use of what moved, or if a declaration that runs code would
-- run before or after other code than it did.
local find_signatures = require("annotated_lua.signatures")
local new_inferred = require("annotated_lua.inferred")
local patterns = require("annotated_lua.form.patterns")
local rewrite = require("annotated_lua.form.rewrite")
local source_file = require("annotated_lua.source_file")
local syntax = require("annotated_lua.syntax")
local visit_child_syntax_nodes = require("annotated_lua.visit_child_syntax_nodes")
local list_edits = require("annotated_lua.form.list_edits")

local walk = patterns.walk


-- "M.open" of `M.open` or `M:open`, or nil
local function dotted(node)
	if node.type == "Name" or node.type == "Id" then return node.name end
	if node.type == "Index" and node.key.type == "String" then
		local object = dotted(node.object)
		return object and object .. "." .. node.key.value
	end
	return nil
end

local function first_name(node)
	while node.type == "Index" do node = node.object end
	return (node.type == "Name" or node.type == "Id") and node or nil
end

-- The function that a top-level statement declares, and what it's called there
local function function_of(statement)
	if statement.type == "LocalFunction" then return statement.func, statement.name.name end
	if statement.type == "FunctionDecl" then return statement.func, dotted(statement.target) end
	local targets = statement.names or statement.targets
	if (statement.type == "Local" or statement.type == "Assign") and #targets == 1 and #statement.values == 1 and statement.values[1].type == "Function" then
		return statement.values[1], dotted(targets[1])
	end
	return nil
end

-- Words of annotations that no file declares
local BUILT_IN = {}
for word in ("Number String Boolean Nil List Map Set Optional OneOf Function Method Rest WeakMap true false nil"):gmatch("%S+") do BUILT_IN[word] = true end

-- The text of the type that the annotations of a function's body state for all of it, or nil
local function stated_function_type(source, declarations, func, name)
	local function text(node) return (source:sub(node.from, node.to):gsub("%s*\n%s*%-%-:%s*", " ")) end
	local function braced(list) return #list > 0 and "{ " .. table.concat(list, ", ") .. " }" or "{}" end
	local param_types, results = {}, {}
	for _, statement in ipairs(func.body) do
		for _, annotation_statement in ipairs(statement.type == "Annotation" and statement.statements or {}) do
			local call = annotation_statement.type == "CallStatement" and annotation_statement.call
			local callee = call and call.callee and call.callee.name
			if callee == "returns" then
				local list = {}
				for index, node in ipairs(call.args) do list[index] = text(node) end
				results[#results + 1] = braced(list)
			elseif (callee == "is" or callee == "is_function") and call.args[1] and dotted(call.args[1]) == name then
				if callee == "is" and call.args[2] then return text(call.args[2]) end
				if call.args[3] then return "Function(" .. text(call.args[2]) .. ", " .. text(call.args[3]) .. ")" end
			elseif callee == "is" and call.args[2] and call.args[1].type == "Name" then
				local id = declarations[call.args[1]]
				if id then param_types[id] = text(call.args[2]) end
			end
		end
	end
	if not results[1] or func.vararg then return nil end
	local params = {}
	for index, id in ipairs(func.params) do
		if not param_types[id] then return nil end
		params[index] = param_types[id]
	end
	return "Function(" .. braced(params) .. ", " .. table.concat(results, ", ") .. ")"
end

-- What an annotation can name after these statements of a file, by that name:
--   { kind = "require", id, file, module, is_annotation, statement }, { kind = "alias", id, statement }, { kind = "declared" }
local function named_by(names, lists)
	local named, required_by_call = {}, {}
	for _, one in ipairs(names.requires) do required_by_call[one.call] = one end
	local function note_name(statement, is_annotation)
		if statement.type == "Local" and #statement.names == 1 and #statement.values == 1 then
			local id, value = statement.names[1], statement.values[1]
			local required = required_by_call[value]
			if required then
				named[id.name] = { kind = "require", id = id, file = required.file, module = required.name, is_annotation = is_annotation, statement = statement }
			elseif is_annotation then
				named[id.name] = { kind = "alias", id = id, statement = statement }
			end
		elseif is_annotation and statement.type == "Assign" and statement.targets[1] and statement.targets[1].type == "Name" then
			named[statement.targets[1].name] = { kind = "declared" }
		elseif is_annotation and statement.type == "FunctionDecl" and statement.target.type == "Name" then
			named[statement.target.name] = { kind = "declared" }
		elseif is_annotation and statement.type == "CallStatement" and statement.call.callee and statement.call.callee.name == "is_interface" and statement.call.args[1] then
			named[statement.call.args[1].name or ""] = { kind = "declared" }
		end
	end
	for _, list in ipairs(lists) do
		for _, statement in ipairs(list) do
			if statement.type == "Annotation" then
				for _, annotation_statement in ipairs(statement.statements) do note_name(annotation_statement, true) end
			else
				note_name(statement)
			end
		end
	end
	return named, required_by_call
end

-- The type with each name in it that isn't a field, a member after "." or in quotes replaced by what `rename` gives for it and for the member after it.
--   rename(name, member?) -> the text in place of `name` or of `name.member`, or nil to leave it
local function rename_in_type(text, rename)
	local function blank(quoted) return (quoted:gsub(".", " ")) end
	local plain = text:gsub("\"[^\"]*\"", blank):gsub("'[^']*'", blank)
	local parts, position = {}, 1
	for from, name, after in plain:gmatch("()%f[%w_]([%a_][%w_]*)()") do
		if from >= position and plain:sub(from - 1, from - 1) ~= "." and not plain:find("^%s*=", after) and not BUILT_IN[name] then
			local member, member_end = plain:match("^%.([%a_][%w_]*)()", after)
			local new = rename(name, member)
			if new then
				parts[#parts + 1] = text:sub(position, from - 1) .. new
				position = member_end or after
			end
		end
	end
	parts[#parts + 1] = text:sub(position)
	return table.concat(parts)
end

local LUA_KEYWORDS = {}
for word in ("and break do else elseif end false for function goto if in local nil not or repeat return then true until while"):gmatch("%S+") do LUA_KEYWORDS[word] = true end

local function is_name(text) return type(text) == "string" and text:find("^[%a_][%w_]*$") ~= nil and not LUA_KEYWORDS[text] end

-- "WindowMessages" -> "window_messages"
local function snake_case(name) return (name:gsub("(%l)(%u)", "%1_%2"):gsub("(%u)(%u%l)", "%1_%2"):lower()) end

return function(repository_reader)
	return function(requested_move)
		local member_names = requested_move.member_names_by_declaration
		local function is_text(field) return type(requested_move[field]) == "string" end
		if not (is_text("source_module") and is_text("source_function") and is_text("destination_module") and is_text("interface_module") and is_name(requested_move.interface_name)
			and type(requested_move.declaration_names) == "table" and requested_move.declaration_names[1] and type(member_names) == "table") then
			return nil, "a move out of a function is { source_module = \"a.b\", source_function = \"M.name\", declaration_names = { \"name\" }, destination_module = \"a.c\", "
				.. "interface_module = \"a.d\", interface_name = \"Name\", member_names_by_declaration = { name = \"member\" } }"
		end
		if requested_move.destination_module == requested_move.interface_module then return nil, "the interface and its implementation are two modules" end
		for declaration_name, member_name in pairs(member_names) do
			if not is_name(member_name) then return nil, "'" .. tostring(declaration_name) .. "' needs a name that a member can have" end
		end
		local source_path = repository_reader.resolve("lua/", requested_move.source_module)
		if not source_path then return nil, "there is no module '" .. requested_move.source_module .. "'" end
		local function new_path_of(module) return "lua/" .. module:gsub("%.", "/") .. ".lua" end
		local destination_path, interface_path = new_path_of(requested_move.destination_module), new_path_of(requested_move.interface_module)
		for _, file in ipairs(repository_reader.files) do
			if file == destination_path or file == interface_path then return nil, "'" .. file .. "' is there already: what moves out of a function goes to new modules" end
		end
		local source_text = repository_reader.read(source_path)
		local source_chunk = syntax.parse(source_text)
		if not source_chunk then return nil, source_path .. " can't be read as Lua" end
		local resolved_names = repository_reader.find_names(source_path, source_chunk)
		local declarations_by_name = resolved_names.declarations

		local source_function_node, whole_statement
		for _, statement in ipairs(source_chunk.body) do
			local found, name = function_of(statement)
			if found and name == requested_move.source_function then
				if source_function_node then return nil, source_path .. " declares '" .. name .. "' more than once" end
				source_function_node, whole_statement = found, statement
			end
		end
		if not source_function_node then return nil, source_path .. " has no function '" .. requested_move.source_function .. "' at its top level" end

		local problems, changed_places, possible_other_uses = {}, {}, {}
		local function add_problem(from, reason)
			problems[#problems + 1] = { path = source_path, line = source_file.line(source_text, from), reason = reason, text = source_text:match("[^\n]*", list_edits.line_start(source_text, from)):gsub("^%s+", "") }
		end
		local function failed()
			table.sort(problems, function(one, other) return tonumber(one.line) < tonumber(other.line) end)
			return { results = {}, created = {}, renamed = {}, problems = problems }
		end

		---------------------------------------------------------------------------------------------------------------
		-- The statements of the function, and of which of its locals each one says something

		-- Locals of the function itself: its parameters and what its body declares, without what is nested in it
		local function_locals, function_locals_by_name, parameter = {}, {}, {}
		local function add_function_local(id)
			function_locals[id] = { id = id, name = id.name }
			function_locals_by_name[id.name] = function_locals_by_name[id.name] or {}
			table.insert(function_locals_by_name[id.name], id)
		end
		for _, id in ipairs(source_function_node.params) do add_function_local(id) parameter[id] = true end
		for _, statement in ipairs(source_function_node.body) do
			if statement.type == "Local" then
				for _, id in ipairs(statement.names) do add_function_local(id) end
			elseif statement.type == "LocalFunction" then
				add_function_local(statement.name)
			end
		end

		local function function_local_of(node)
			local declaration = (node.type == "Name" and declarations_by_name[node]) or (node.type == "Id" and node)
			return type(declaration) == "table" and function_locals[declaration] and declaration or nil
		end

		-- The locals of the function that an `is` or `is_function` is about
		local function annotated_subjects(annotation)
			local list = {}
			for _, statement in ipairs(annotation.statements) do
				local call = statement.type == "CallStatement" and statement.call
				local callee = call and call.callee and call.callee.name
				local first = (callee == "is" or callee == "is_function" or callee == "is_whole") and call.args[1] and first_name(call.args[1])
				local id = first and function_local_of(first)
				if id then list[id] = true end
			end
			return list
		end

		-- statement_blocks: { statement, from, to, code_to, index, subjects = { [Id] = true }, is_other: also about something that is not a local of the function, is_moved? }[]
		-- The locals that are declared without a value, which a later function can be the value of
		local is_declared_empty = {}
		for _, statement in ipairs(source_function_node.body) do
			if statement.type == "Local" then
				for index, id in ipairs(statement.names) do
					local value = statement.values[index]
					is_declared_empty[id] = not value or value.type == "Nil"
				end
			end
		end

		local statement_blocks = {}
		for _, statement in ipairs(source_function_node.body) do
			local previous = statement_blocks[#statement_blocks]
			local subjects, is_other = {}, false
			if statement.type == "Annotation" then
				subjects = annotated_subjects(statement)
				-- What stands after a statement on its line, or below it and about what it declares, is part of it.
				if previous and list_edits.line_start(source_text, statement.from) == list_edits.line_start(source_text, previous.code_to) then
					previous.to = math.max(previous.to, list_edits.line_end(source_text, statement.to))
					for id in pairs(subjects) do previous.subjects[id] = true end
					goto continue
				end
				local about_previous = next(subjects) ~= nil
				for id in pairs(subjects) do about_previous = about_previous and previous ~= nil and previous.subjects[id] == true end
				if about_previous then
					previous.to = list_edits.line_end(source_text, statement.to)
					goto continue
				end
				is_other = next(subjects) == nil
			elseif statement.type == "Local" then
				for _, id in ipairs(statement.names) do subjects[id] = true end
			elseif statement.type == "LocalFunction" then
				subjects[statement.name] = true
			elseif statement.type == "FunctionDecl" or statement.type == "Assign" or statement.type == "CompoundAssign" then
				-- Only what defines a function, or a function in a table, is part of a declaration. Any other assignment is code that stays.
				local is_definition = statement.type == "FunctionDecl" or statement.type == "Assign" and #statement.targets == 1 and #statement.values == 1 and statement.values[1].type == "Function"
				local target = is_definition and (statement.target or statement.targets[1])
				local first = target and first_name(target)
				local id = first and function_local_of(first)
				if id and (target ~= first or is_declared_empty[id]) then subjects[id] = true else is_other = true end
			else
				is_other = true
			end
			do
				local statement_block = { statement = statement, from = list_edits.line_start(source_text, statement.from), to = list_edits.line_end(source_text, statement.to), code_to = statement.to, subjects = subjects, is_other = is_other, index = #statement_blocks + 1 }
				while statement_block.from > 1 do
					local above = list_edits.line_start(source_text, statement_block.from - 1)
					local text = source_text:sub(above, statement_block.from - 1)
					if not text:find("^%s*%-%-") or text:find("^%s*%-%-:") or previous and above <= previous.to then break end
					statement_block.from = above
				end
				statement_blocks[#statement_blocks + 1] = statement_block
			end
			::continue::
		end

		local names_to_move = {}
		for _, name in ipairs(requested_move.declaration_names) do
			if names_to_move[name] then return nil, "'" .. name .. "' is named twice" end
			names_to_move[name] = true
		end
		local moved_locals = {}
		for _, name in ipairs(requested_move.declaration_names) do
			local ids = function_locals_by_name[name]
			if not ids then add_problem(source_function_node.from, "there is no local '" .. name .. "' directly in '" .. requested_move.source_function .. "'")
			elseif #ids > 1 then add_problem(ids[2].from, "'" .. name .. "' is declared more than once in the function")
			elseif parameter[ids[1]] then add_problem(ids[1].from, "'" .. name .. "' is a parameter")
			else moved_locals[ids[1]] = true end
		end
		if problems[1] then return failed() end

		local moved_statement_blocks = {}
		for _, statement_block in ipairs(statement_blocks) do
			local is_moved, stays = false, statement_block.is_other
			for id in pairs(statement_block.subjects) do
				if moved_locals[id] then is_moved = true else stays = true end
			end
			if is_moved and stays then add_problem(statement_block.statement.from, "this statement is about several things, which don't all move")
			elseif is_moved then
				statement_block.is_moved = true
				moved_statement_blocks[#moved_statement_blocks + 1] = statement_block
			end
		end
		for index, statement_block in ipairs(statement_blocks) do
			local next_one = statement_blocks[index + 1]
			if next_one and statement_block.is_moved ~= next_one.is_moved and next_one.from <= statement_block.to then
				add_problem(next_one.statement.from, "a statement that moves and one that stays share a line")
			end
		end
		if problems[1] then return failed() end

		local function statement_block_at(at)
			for _, statement_block in ipairs(statement_blocks) do
				if statement_block.from <= at and at <= statement_block.to then return statement_block end
			end
			return nil
		end

		---------------------------------------------------------------------------------------------------------------
		-- All reads and writes of variables

		-- references_by_local[Id] = { node, statement_block?, is_write, statement?, depth }[]
		local references_by_local, type_references, return_in_moved = {}, {}, false
		local function record_variable_reference(node, id, is_write, statement, depth)
			local statement_block = source_function_node.from <= node.from and node.to <= source_function_node.to and statement_block_at(node.from) or nil
			references_by_local[id] = references_by_local[id] or {}
			table.insert(references_by_local[id], { node = node, block = statement_block, is_write = is_write, statement = statement, depth = depth })
		end
		-- depth: how many functions inside `func` (or inside the module, for what is outside of it) are around the node
		local function visit(node, depth)
			local kind = node.type
			if kind == "Annotation" then
				walk(node, function(below)
					if below.type == "Name" or below.type == "Id" then
						local statement_block = source_function_node.from <= below.from and below.to <= source_function_node.to and statement_block_at(below.from) or nil
						if statement_block and statement_block.is_moved then type_references[#type_references + 1] = below end
					end
				end)
				return
			end
			if kind == "Name" then
				local declaration = declarations_by_name[node]
				if type(declaration) == "table" then record_variable_reference(node, declaration, false, nil, depth) end
				return
			end
			if kind == "Assign" then
				for _, target in ipairs(node.targets) do
					if target.type == "Name" and type(declarations_by_name[target]) == "table" then record_variable_reference(target, declarations_by_name[target], true, node, depth)
					else visit(target, depth) end
				end
				for _, value in ipairs(node.values) do visit(value, depth) end
				return
			end
			if kind == "CompoundAssign" and node.target.type == "Name" and type(declarations_by_name[node.target]) == "table" then
				record_variable_reference(node.target, declarations_by_name[node.target], true, node, depth)
				visit(node.value, depth)
				return
			end
			if kind == "FunctionDecl" and node.target.type == "Name" and type(declarations_by_name[node.target]) == "table" then
				record_variable_reference(node.target, declarations_by_name[node.target], true, node, depth)
				visit(node.func, depth)
				return
			end
			local inner = depth + (kind == "Function" and node ~= source_function_node and 1 or 0)
			visit_child_syntax_nodes(node, function(child) visit(child, inner) end)
		end
		visit(source_chunk, 0)

		---------------------------------------------------------------------------------------------------------------
		-- Whether running a statement can matter to the order of others

		local function is_assigned(id)
			for _, use in ipairs(references_by_local[id] or {}) do
				if use.is_write then return true end
			end
			return false
		end
		local function is_inert(node)
			local kind = node.type
			if kind == "Function" or kind == "Number" or kind == "String" or kind == "Nil" or kind == "True" or kind == "False" or kind == "Boolean" then return true end
			if kind == "Name" then
				local declaration = declarations_by_name[node]
				return type(declaration) == "table" and not is_assigned(declaration)
			end
			if kind == "Table" then
				for _, item in ipairs(node.items) do
					if item.key and not is_inert(item.key) or not is_inert(item.value) then return false end
				end
				return true
			end
			if kind == "Paren" then return is_inert(node.expr) end
			-- Of literals only, so that no metamethod can run
			local function is_literal(one) return one.type == "Number" or one.type == "String" end
			if kind == "Binary" then return is_literal(node.left) and is_literal(node.right) end
			if kind == "Unary" then return is_literal(node.operand) end
			return false
		end
		local function runs_code(statement)
			if statement.type == "Annotation" or statement.type == "LocalFunction" or statement.type == "FunctionDecl" then return false end
			if statement.type == "Local" then
				for _, value in ipairs(statement.values) do
					if not is_inert(value) then return true end
				end
				return false
			end
			return true
		end

		---------------------------------------------------------------------------------------------------------------
		-- Where the constructor is called: before the statement block `constructor_call_index` of the function

		-- dependencies_by_local: what moved code uses of what stays. returned_locals_by_id: what staying code uses of what moves
		local dependencies_by_local, returned_locals_by_id = {}, {}
		local top_ids = {}
		for _, statement in ipairs(source_chunk.body) do
			if statement.type == "Local" then
				for _, id in ipairs(statement.names) do top_ids[id] = statement end
			elseif statement.type == "LocalFunction" then
				top_ids[statement.name] = statement
			end
		end

		local type_names_in_source, required_by_call = named_by(resolved_names, { source_chunk.body, source_function_node.body })

		-- Another name for a global, such as `local max = math.max`, means the same in every file.
		local function is_global_alias(id)
			local statement = top_ids[id]
			if not statement or statement.type ~= "Local" or #statement.values ~= #statement.names or is_assigned(id) then return false end
			for _, value in ipairs(statement.values) do
				local first = first_name(value)
				if not first or type(declarations_by_name[first]) ~= "string" then return false end
			end
			return true
		end
		local function required_of(id)
			local required_module = type_names_in_source[id.name]
			return required_module and required_module.kind == "require" and required_module.id == id and not required_module.is_annotation and not is_assigned(id) and required_module or nil
		end

		-- The files that the source loads though they implement an interface
		local is_implementation = {}
		for line in (repository_reader.read("data/conventions/loaded_implementations.txt") or ""):gmatch("[^\n]+") do
			local place, excepted = line:match("^([^#:][^:]*):%s*(.*)$")
			for name in (place == source_path and excepted or ""):gmatch("%S+") do is_implementation[name] = true end
		end
		local index_of = {}
		walk(source_chunk, function(node)
			if node.type == "Index" then index_of[node.object] = node end
		end)
		local assigned_index = {}
		walk(source_chunk, function(node)
			for _, target in ipairs(node.type == "Assign" and node.targets or {}) do assigned_index[target] = true end
		end)
		-- What a required file states of its types, or nil if it doesn't end in `return` and the name of its table
		--   { file, table_name, named: of named_by, type_of("table.member") -> the text of the type that it states for that, or nil }
		local required_files = {}
		local function read_required(file)
			if required_files[file] ~= nil then return required_files[file] end
			required_files[file] = false
			local text = repository_reader.read(file)
			local own_chunk = syntax.parse(text)
			if not own_chunk then return false end
			local own_names = repository_reader.find_names(file, own_chunk)
			local returned_locals_by_id = own_chunk.body[#own_chunk.body]
			local table_name = returned_locals_by_id and returned_locals_by_id.type == "Return" and returned_locals_by_id.values[1] and returned_locals_by_id.values[1].name
			if not table_name then return false end
			local function type_of(full)
				local found
				for _, statement in ipairs(own_chunk.body) do
					local member_func, name = function_of(statement)
					if member_func and name == full then found = stated_function_type(text, own_names.declarations, member_func, full) end
				end
				walk(own_chunk, function(node)
					if node.type == "Call" and node.callee.name == "is" and node.args[2] and dotted(node.args[1]) == full then
						found = text:sub(node.args[2].from, node.args[2].to)
					end
				end)
				return found
			end
			required_files[file] = { file = file, table_name = table_name, named = named_by(own_names, { own_chunk.body }), type_of = type_of }
			return required_files[file]
		end
		-- The modules that are passed as the interface that they are declared as: by their local here
		local interfaces_by_module_local = {}
		-- { text: "module.member", module_id, name, uses = Index[] }
		local used_module_functions, used_module_functions_by_text = {}, {}

		local dependencies, returned_locals, requires_to_copy, global_aliases_to_copy = {}, {}, {}, {}
		-- `references_by_local` has no order, and what is listed has to come out the same each time.
		for id, list in pairs(references_by_local) do
			local is_moved_id = moved_locals[id] == true
			local is_of_function, is_of_module = function_locals[id] ~= nil, top_ids[id] ~= nil and not function_locals[id]
			for _, use in ipairs(list) do
				local in_moved = use.block and use.block.is_moved
				if is_moved_id and not in_moved then
					returned_locals_by_id[id] = returned_locals_by_id[id] or { id = id, name = id.name }
					returned_locals_by_id[id].first_use = math.min(returned_locals_by_id[id].first_use or use.node.from, use.node.from)
					returned_locals_by_id[id].is_read = returned_locals_by_id[id].is_read or not use.is_write
					returned_locals_by_id[id].is_written = returned_locals_by_id[id].is_written or use.is_write
				elseif not is_moved_id and in_moved and (is_of_function or is_of_module) then
					local required = required_of(id)
					local module = required and is_implementation[required.file] and read_required(required.file)
					local interface = module and module.type_of(module.table_name)
					if interface then interfaces_by_module_local[id] = { module = module, text = interface } end
					if required and is_implementation[required.file] and not interface then
						local index = index_of[use.node]
						if not index or index.key.type ~= "String" or assigned_index[index] then
							add_problem(use.node.from, "'" .. id.name .. "' loads an implementation, which the new module can't, and here it is used as a whole: hand the moved code what it needs of it")
						else
							local text = id.name .. "." .. index.key.value
							if not used_module_functions_by_text[text] then
								used_module_functions_by_text[text] = { text = text, file = required.file, module_name = id.name, member = index.key.value, uses = {} }
								used_module_functions[#used_module_functions + 1] = used_module_functions_by_text[text]
							end
							table.insert(used_module_functions_by_text[text].uses, { node = index, block = use.block })
						end
					elseif required and not interface then requires_to_copy[id] = required
					elseif is_of_module and is_global_alias(id) then global_aliases_to_copy[top_ids[id]] = true
					else
						dependencies_by_local[id] = dependencies_by_local[id] or { id = id, name = id.name, first_use = use.node }
						local dependency = dependencies_by_local[id]
						if use.node.from < dependency.first_use.from then dependency.first_use = use.node end
						dependency.is_read = dependency.is_read or not use.is_write
						dependency.is_written = dependency.is_written or use.is_write
					end
				end
			end
		end
		for _, dependency in pairs(dependencies_by_local) do dependencies[#dependencies + 1] = dependency end
		for _, returned_local in pairs(returned_locals_by_id) do returned_locals[#returned_locals + 1] = returned_local end
		table.sort(dependencies, function(a, b) return a.id.from < b.id.from end)
		table.sort(returned_locals, function(a, b) return a.id.from < b.id.from end)

		for _, statement_block in ipairs(moved_statement_blocks) do
			walk(statement_block.statement, function(node)
				if node.type == "Vararg" then
					local inside = false
					walk(statement_block.statement, function(other) inside = inside or other.type == "Function" and other.vararg and other.from <= node.from and node.to <= other.to end)
					if not inside then add_problem(node.from, "the moved code uses the `...` of the function") end
				elseif node.type == "Name" and type(declarations_by_name[node]) == "table" and declarations_by_name[node].type == "FunctionDecl" then
					local method = declarations_by_name[node]
					if not (statement_block.from <= method.from and method.to <= statement_block.to) then add_problem(node.from, "the moved code uses `self` of the function") end
				end
			end)
		end

		local earliest_call_index, local_that_limits_call = 1, nil
		for _, dependency in ipairs(dependencies) do
			if function_locals[dependency.id] and not parameter[dependency.id] then
				local declaring = statement_block_at(dependency.id.from)
				if declaring.index + 1 > earliest_call_index then earliest_call_index, local_that_limits_call = declaring.index + 1, dependency.name end
			end
		end
		local preferred_call_index = moved_statement_blocks[1].index
		for _, statement_block in ipairs(moved_statement_blocks) do
			if runs_code(statement_block.statement) then preferred_call_index = statement_block.index break end
		end
		local constructor_call_index = math.max(preferred_call_index, earliest_call_index)
		local constructor_call_position = statement_blocks[constructor_call_index] and statement_blocks[constructor_call_index].from
		for _, returned_local in ipairs(returned_locals) do
			local using = statement_block_at(returned_local.first_use)
			if using and using.index < constructor_call_index then
				add_problem(returned_local.first_use, local_that_limits_call and ("'%s' is used here, before '%s' is declared, which the moved code uses: move that one too, or this code, or move less at once"):format(returned_local.name, local_that_limits_call)
					or ("'%s' is used here, before the code that declares it runs"):format(returned_local.name))
			end
		end
		-- A name has to mean at the call what it meant where it was used: the argument of a parameter, and what stays between the call and the declaration of a returned name.
		for _, dependency in ipairs(dependencies) do
			for _, other in ipairs(function_locals_by_name[dependency.name] or {}) do
				local declaring = not parameter[other] and statement_block_at(other.from)
				if other ~= dependency.id and (parameter[other] or declaring.index < constructor_call_index and other.from > dependency.id.from) then
					add_problem(other.from, "'" .. dependency.name .. "' means this where the constructor is called, and the moved code uses another '" .. dependency.name .. "'")
				end
			end
		end
		for _, returned_local in ipairs(returned_locals) do
			walk(source_function_node, function(node)
				if node.type ~= "Name" or node.name ~= returned_local.name or declarations_by_name[node] == returned_local.id or not constructor_call_position or node.from < constructor_call_position or node.from >= returned_local.id.from then return end
				local statement_block = statement_block_at(node.from)
				if statement_block and not statement_block.is_moved then add_problem(node.from, "'" .. returned_local.name .. "' means something else here than what moves, and would then mean what moves") end
			end)
		end
		for _, statement_block in ipairs(moved_statement_blocks) do
			if runs_code(statement_block.statement) then
				for index = math.min(statement_block.index, constructor_call_index), math.max(statement_block.index, constructor_call_index - 1) do
					local other = statement_blocks[index]
					if other and not other.is_moved and runs_code(other.statement) then
						add_problem(statement_block.statement.from, ("this runs code where it is declared, and would run %s line %s instead of %s it"):format(index < statement_block.index and "before" or "after", source_file.line(source_text, other.statement.from), index < statement_block.index and "after" or "before"))
						break
					end
				end
			end
		end
		-- A function that is defined by assignment after the call would be there earlier than it was.
		for _, returned_local in ipairs(returned_locals) do
			for _, statement_block in ipairs(moved_statement_blocks) do
				local kind = statement_block.statement.type
				if statement_block.index > constructor_call_index and statement_block.subjects[returned_local.id] and (kind == "FunctionDecl" or kind == "Assign") then
					for _, use in ipairs(references_by_local[returned_local.id]) do
						if use.block and not use.block.is_moved and use.block.index >= constructor_call_index and use.block.index < statement_block.index then
							add_problem(use.node.from, ("'%s' is used here, before line %s defines part of it, which would then have happened"):format(returned_local.name, source_file.line(source_text, statement_block.statement.from)))
							break
						end
					end
				end
			end
		end
		if problems[1] then return failed() end

		-- Whether a variable keeps its value from when the constructor is called
		local function is_fixed(one, is_returned)
			for _, use in ipairs(references_by_local[one.id] or {}) do
				if use.is_write then
					local in_moved = use.block and use.block.is_moved
					if is_returned then
						-- the constructor returns what the variable has after all moved statements have run.
						if not in_moved or use.depth > 0 then return false end
					else
						if in_moved then return false end
						if function_locals[one.id] then
							if use.depth > 0 or not use.block or use.block.index >= constructor_call_index then return false end
						elseif use.depth > 0 or use.node.from > source_function_node.from then
							return false
						end
					end
				end
			end
			return true
		end

		-- What else would have to move so that no module shares this variable with another one
		local function why_it_cannot_be_shared(one)
			if parameter[one.id] then return "it is a parameter of the function, which can't move, so the code that uses it can't either" end
			if not function_locals[one.id] then return "it is a local of the module, so the code that uses it can't move out of the function" end
			local moving, waiting, statement_lines = {}, { one.id }, {}
			for id in pairs(moved_locals) do moving[id] = true waiting[#waiting + 1] = id end
			moving[one.id] = true
			local function changes_later(id)
				for _, use in ipairs(references_by_local[id] or {}) do
					if use.is_write and (use.depth > 0 or use.block and use.block.index >= constructor_call_index) then return true end
				end
				return false
			end
			local is_changing_and_moving = { [one.id] = true }
			local function add(id)
				if not moving[id] then moving[id] = true waiting[#waiting + 1] = id end
			end
			-- Whatever uses a changing variable that moves, moves, and so does every changing variable that it uses.
			local count = 1
			while waiting[count] do
				local id = waiting[count]
				count = count + 1
				if changes_later(id) then is_changing_and_moving[id] = true end
				for _, use in ipairs(is_changing_and_moving[id] and references_by_local[id] or {}) do
					if use.block and (use.block.is_other or not next(use.block.subjects)) then statement_lines[tonumber(source_file.line(source_text, use.node.from))] = true
					elseif use.block then
						for subject in pairs(use.block.subjects) do add(subject) end
					end
				end
				for other, list in pairs(references_by_local) do
					if function_locals[other] and not parameter[other] and changes_later(other) then
						for _, use in ipairs(list) do
							if use.block and use.block.subjects[id] then is_changing_and_moving[other] = true add(other) break end
						end
					end
				end
			end
			local names, lines = {}, {}
			for id in pairs(moving) do
				if not moved_locals[id] then names[#names + 1] = id end
			end
			table.sort(names, function(a, b) return a.from < b.from end)
			for index, id in ipairs(names) do names[index] = id.name end
			for line in pairs(statement_lines) do lines[#lines + 1] = line end
			table.sort(lines)
			local parts = {}
			if names[1] then parts[#parts + 1] = "these would have to move too: " .. table.concat(names, ", ") end
			if lines[1] then parts[#parts + 1] = "these lines use what would move and aren't declarations, so they can't move: " .. table.concat(lines, ", ") end
			return table.concat(parts, ". ")
		end
		-- One problem for all variables that can't be shared for the same reason
		local unshareable_by_reason, unshareable_reasons = {}, {}
		local function note_unshareable(one, position)
			local reason = why_it_cannot_be_shared(one)
			if not unshareable_by_reason[reason] then
				unshareable_by_reason[reason], unshareable_reasons[#unshareable_reasons + 1] = { variable_names = {}, position = position }, reason
			end
			table.insert(unshareable_by_reason[reason].variable_names, "'" .. one.name .. "'")
		end
		for _, dependency in ipairs(dependencies) do
			if not is_fixed(dependency, false) then note_unshareable(dependency, dependency.first_use.from) end
		end
		for _, returned_local in ipairs(returned_locals) do
			if not is_fixed(returned_local, true) then note_unshareable(returned_local, returned_local.first_use) end
		end
		for _, reason in ipairs(unshareable_reasons) do
			local unshareable = unshareable_by_reason[reason]
			add_problem(unshareable.position, "two modules can't share a variable that is assigned after the constructor is called, as both what moves and what stays use " .. table.concat(unshareable.variable_names, ", ") .. ": " .. reason)
		end

		-- The members: what the code that stays uses of what moves
		local declaration_by_member, is_returned_name = {}, {}
		for _, returned_local in ipairs(returned_locals) do
			local member_name = member_names[returned_local.name]
			is_returned_name[returned_local.name] = true
			if not member_name then add_problem(returned_local.first_use, "'" .. returned_local.name .. "' is used by the code that stays: give its member a name in member_names_by_declaration")
			elseif declaration_by_member[member_name] then add_problem(returned_local.id.from, "'" .. declaration_by_member[member_name] .. "' and '" .. returned_local.name .. "' would both be the member '" .. member_name .. "'")
			else declaration_by_member[member_name], returned_local.member_name = returned_local.name, member_name end
		end
		for declaration_name in require("annotated_lua.in_order")(member_names) do
			if not is_returned_name[declaration_name] then add_problem(source_function_node.from, "'" .. tostring(declaration_name) .. "' has a member name, but the code that stays doesn't use it, or it doesn't move") end
		end
		if not returned_locals[1] then add_problem(source_function_node.from, "the code that stays uses nothing of what moves, so there would be an object without members") end
		if problems[1] then return failed() end

		---------------------------------------------------------------------------------------------------------------
		-- The types of what the constructor gets and what the members are

		local facts = repository_reader.facts(source_path)
		if not facts then return nil, source_path .. " can't be checked" end
		local types = repository_reader.types()
		-- The same function in the tree that the checker has
		local signatures = find_signatures(facts, function(name) return repository_reader.resolve(source_path, name) end, repository_reader.type_named, types.NIL)
		local nameable_types = { parents = {} }
		local checked_uses = {}
		walk(facts.chunk, function(node)
			if node.type == "Name" or node.type == "Id" or node.type == "Function" then checked_uses[node.type .. " " .. node.from] = node
			end
		end)
		for _, function_signature in ipairs(signatures) do
			if function_signature.func.from == source_function_node.from then nameable_types = function_signature.scope() end
		end
		local type_writer = new_inferred(types, nameable_types, {}, function() return true end)

		-- Defined below, where the names that the new module has are known
		local type_written_for_new_module
		-- The text of the type that is written for a local
		local annotated_types = {}
		for _, list in ipairs({ source_function_node.body, source_chunk.body }) do
			for _, statement in ipairs(list) do
				for _, annotation_statement in ipairs(statement.type == "Annotation" and statement.statements or {}) do
					local call = annotation_statement.type == "CallStatement" and annotation_statement.call
					local callee = call and call.callee and call.callee.name
					local id = (callee == "is" or callee == "is_whole" or callee == "is_function") and call.args[1] and call.args[1].type == "Name" and declarations_by_name[call.args[1]]
					if type(id) == "table" then
						local function text(node) return (source_text:sub(node.from, node.to):gsub("%s*\n%s*%-%-:%s*", " ")) end
						if callee == "is_function" then
							if call.args[2] and call.args[3] then annotated_types[id] = "Function(" .. text(call.args[2]) .. ", " .. text(call.args[3]) .. ")" end
						elseif call.args[2] then
							annotated_types[id] = text(call.args[2])
						end
					end
				end
			end
		end

		-- The function that declares a local, if it is declared with one
		local declaring_function = {}
		walk(source_chunk, function(node)
			if node.type == "LocalFunction" then declaring_function[node.name] = node.func
			elseif node.type == "Local" and #node.names == 1 and #node.values == 1 and node.values[1].type == "Function" then declaring_function[node.names[1]] = node.values[1]
			end
		end)

		-- Also of a local that is declared without a value and gets one function, and nothing else
		local function function_of_local(id)
			if declaring_function[id] then return not is_assigned(id) and declaring_function[id] or nil end
			local write, count = nil, 0
			for _, use in ipairs(references_by_local[id] or {}) do
				if use.is_write then write, count = use, count + 1 end
			end
			if count ~= 1 or not is_declared_empty[id] then return nil end
			local statement = write.statement
			return statement.func or statement.type == "Assign" and #statement.values == 1 and statement.values[1].type == "Function" and statement.values[1] or nil
		end

		local function type_of_variable(one)
			local interface = interfaces_by_module_local[one.id]
			if interface then
				local text, why = type_written_for_new_module(interface.module, one.name, interface.text, one.first_use.from)
				return text, why and { is = why }
			end
			if annotated_types[one.id] then return annotated_types[one.id] end
			local declared_with = function_of_local(one.id)
			if declared_with then
				local text = stated_function_type(source_text, declarations_by_name, declared_with, one.name)
				if text then return text end
				local checked = checked_uses["Function " .. declared_with.from]
				local found = checked and facts.function_type(checked)
				if found then
					local given, why = type_writer.given(found)
					return given, why
				end
			end
			local found_types = {}
			if is_assigned(one.id) then
				local id = checked_uses["Id " .. one.id.from]
				found_types = id and facts.held(id) or {}
			else
				local use
				for _, each in ipairs(references_by_local[one.id] or {}) do
					if not each.is_write and (not use or each.block and each.block.is_moved and not (use.block and use.block.is_moved)) then use = each end
				end
				local node = use and checked_uses["Name " .. use.node.from]
				found_types = { node and facts.type(node) }
			end
			local text, why, has_nil = nil, nil, false
			for _, found in ipairs(found_types) do
				if found == types.NIL then has_nil = true
				else
					local given
					given, why = type_writer.given(found)
					if not given or text and given ~= text then return nil, why or { is = "several", detail = text .. ", " .. given } end
					text = given
				end
			end
			if not text then return nil, why or { is = "open" } end
			if has_nil and not text:find("^Optional%(") then text = "Optional(" .. text .. ")" end
			return text
		end

		-- What the new module has to say for the names that it uses
		local new_module_requires, new_module_type_aliases = {}, {}
		local function use_name(name, is_annotation, from)
			local required_module = type_names_in_source[name]
			if not required_module then return end
			if required_module.kind == "require" then
				local known = new_module_requires[name]
				if known then known.is_annotation = known.is_annotation and is_annotation
				else new_module_requires[name] = { module = required_module.module, file = required_module.file, is_annotation = is_annotation or required_module.is_annotation } end
			elseif required_module.kind == "alias" then
				if new_module_type_aliases[required_module.statement] then return end
				new_module_type_aliases[required_module.statement] = true
				local first = first_name(required_module.statement.values[1])
				if first then use_name(first.name, true, from) end
			else
				add_problem(from, "the type '" .. name .. "' is declared in " .. source_path .. ", which the new module can't require: move it to a module of its own first")
			end
		end
		local function use_names_of_type(text, from)
			rename_in_type(text, function(name) use_name(name, true, from) end)
		end
		for id, one in pairs(requires_to_copy) do use_name(id.name, false, one.statement.from) end
		for _, node in ipairs(type_references) do
			local declaration = node.type == "Name" and declarations_by_name[node]
			if type(declaration) == "table" and declaration.type == "Id" then
				local required_module = type_names_in_source[declaration.name]
				if required_module and required_module.id == declaration then use_name(declaration.name, true, node.from) end
			elseif type(declaration) == "table" then
				local statement_block = source_function_node.from <= declaration.from and declaration.to <= source_function_node.to and statement_block_at(declaration.from)
				if not (statement_block and statement_block.is_moved) then
					add_problem(node.from, "the type '" .. node.name .. "' is declared in " .. source_path .. ", which the new module can't require: move it to a module of its own first")
				end
			end
		end

		-- The names that the file uses anywhere, so that a new one means nothing else
		local names_in_source_file = {}
		walk(source_chunk, function(node) if node.type == "Id" or node.type == "Name" then names_in_source_file[node.name] = true end end)
		local function unused_name(candidates, from)
			for _, name in ipairs(candidates) do
				if not names_in_source_file[name] then
					names_in_source_file[name] = true
					return name
				end
			end
			add_problem(from, "the names " .. table.concat(candidates, " and ") .. " are both taken")
			return candidates[1]
		end

		local edits_of_source, edits_by_moved_block = {}, {}
		for _, statement_block in ipairs(moved_statement_blocks) do edits_by_moved_block[statement_block] = {} end
		local function add_edit(list, from, to, text) list[#list + 1] = { from = from, to = to, parts = { text }, place = "move" } end
		-- A type that the required module states, with its names written as the new module can say them.
		--   module: of read_required. module_name: what the source calls it. at: the place in the source that needs it
		function type_written_for_new_module(module, module_name, text, at)
			local why
			-- The name that the new module requires a file by
			local function local_name_of(file, required_as, preferred_name)
				for name, known in pairs(new_module_requires) do
					if known.file == file then return name end
				end
				for name, known in pairs(type_names_in_source) do
					if known.kind == "require" and known.file == file then
						new_module_requires[name] = { module = known.module, file = file, is_annotation = true }
						return name
					end
				end
				local name = unused_name({ preferred_name, preferred_name .. "_module" }, at)
				new_module_requires[name] = { module = required_as, file = file, is_annotation = true }
				return name
			end
			local function rename(name, member)
				local known = module.named[name]
				if not known then
					if not name:find("^%u%d?$") then why = "it names '" .. name .. "'" end
					return nil
				end
				if known.kind == "require" then
					return local_name_of(known.file, known.module, name) .. (member and "." .. member or "")
				elseif known.kind == "alias" then
					local value = known.statement.values[1]
					local of = value.type == "Index" and value.object.type == "Name" and module.named[value.object.name]
					if not of or of.kind ~= "require" then why = "it names '" .. name .. "'" return nil end
					return local_name_of(of.file, of.module, value.object.name) .. "." .. value.key.value
				end
				return local_name_of(module.file, (module.file:match("^lua/(.*)%.lua$"):gsub("/", ".")), module_name) .. "." .. name .. (member and "." .. member or "")
			end
			local result = rename_in_type(text, rename)
			return not why and result or nil, why
		end
		local constructor_parameters = {}
		local function type_of_or_problem(one, from)
			local text, why = type_of_variable(one)
			if not text then
				add_problem(from, ("no type can be written for '%s' (%s%s): give it one with an annotation"):format(one.name, why and why.is or "unknown", why and why.detail and ": " .. tostring(why.detail) or ""))
				return "?"
			end
			use_names_of_type(text, one.id.from)
			return text
		end
		do
			local used_names = {}
			for _, dependency in ipairs(dependencies) do
				if used_names[dependency.name] or new_module_requires[dependency.name] and not interfaces_by_module_local[dependency.id] then add_problem(dependency.first_use.from, "the moved code uses two things that are called '" .. dependency.name .. "'") end
				used_names[dependency.name] = true
				-- A parameter would hide a global that the moved code uses under the same name.
				for _, statement_block in ipairs(moved_statement_blocks) do
					walk(statement_block.statement, function(node)
						if node.type == "Name" and node.name == dependency.name and type(declarations_by_name[node]) == "string" then
							add_problem(node.from, "the moved code uses the global '" .. node.name .. "', which a parameter of the same name would hide")
						end
					end)
				end
				constructor_parameters[#constructor_parameters + 1] = { name = dependency.name, type = type_of_or_problem(dependency, dependency.first_use.from), argument = dependency.name }
			end
		end
		table.sort(used_module_functions, function(a, b) return a.text < b.text end)
		local function member_type(one)
			local module = read_required(one.file)
			if not module then return nil, one.file .. " doesn't end in `return` and the name of its table" end
			local found = module.type_of(module.table_name .. "." .. one.member)
			if not found then return nil, one.file .. " doesn't state the type of '" .. module.table_name .. "." .. one.member .. "'" end
			return type_written_for_new_module(module, one.module_name, found, one.uses[1].node.from)
		end
		for _, used_module_function in ipairs(used_module_functions) do
			local first = used_module_function.uses[1].node
			local text, why = member_type(used_module_function)
			if not text then
				add_problem(first.from, ("no type can be written for '%s': %s"):format(used_module_function.text, why))
				text = "?"
			end
			local name = unused_name({ used_module_function.module_name .. "_" .. used_module_function.member, used_module_function.module_name .. "_" .. used_module_function.member .. "_of_module" }, first.from)
			constructor_parameters[#constructor_parameters + 1] = { name = name, type = text, argument = used_module_function.text }
			for _, use in ipairs(used_module_function.uses) do add_edit(edits_by_moved_block[use.block], use.node.from, use.node.to, name) end
		end
		-- members: { name, declaration_name, comment, parameter_names?, annotations? (of a function), type? (of another value) }[]
		local members = {}
		for _, returned_local in ipairs(returned_locals) do
			local member = { name = returned_local.member_name, declaration_name = returned_local.name }
			members[#members + 1] = member
			local func = function_of_local(returned_local.id)
			if func then
				local annotations, typed_parameters, has_results = {}, {}, false
				local function text(node) return (source_text:sub(node.from, node.to):gsub("%s*\n%s*%-%-:%s*", " ")) end
				local is_parameter_of_member = {}
				for _, id in ipairs(func.params) do is_parameter_of_member[id] = true end
				for _, statement in ipairs(func.body) do
					for _, annotation_statement in ipairs(statement.type == "Annotation" and statement.statements or {}) do
						local call = annotation_statement.type == "CallStatement" and annotation_statement.call
						local callee = call and call.callee and call.callee.name
						if callee == "returns" then
							local results = {}
							for index, node in ipairs(call.args) do results[index] = text(node) use_names_of_type(results[index], node.from) end
							annotations[#annotations + 1], has_results = "returns(" .. table.concat(results, ", ") .. ")", true
						elseif callee == "is" and call.args[2] and call.args[1].type == "Name" and is_parameter_of_member[declarations_by_name[call.args[1]]] then
							local parameter_type = text(call.args[2])
							use_names_of_type(parameter_type, call.args[2].from)
							annotations[#annotations + 1] = "is(" .. call.args[1].name .. ", " .. parameter_type .. ")"
							typed_parameters[declarations_by_name[call.args[1]]] = true
						end
					end
				end
				local parameter_names, is_typed = {}, has_results and not func.vararg
				for index, id in ipairs(func.params) do parameter_names[index], is_typed = id.name, is_typed and typed_parameters[id] == true end
				if not is_typed then add_problem(returned_local.id.from, "'" .. returned_local.name .. "' needs types for all its parameters and results before it can be a member: annotate it") end
				member.parameter_names, member.annotations = parameter_names, annotations
			else
				member.type = type_of_or_problem(returned_local, returned_local.id.from)
				if member.type:find("^Function%(") then add_problem(returned_local.id.from, "'" .. returned_local.name .. "' is a function that isn't declared as one, so its member has no parameter names: declare it with `function`") end
			end
			-- The comment above the declaration is the member's contract.
			for _, statement_block in ipairs(moved_statement_blocks) do
				if statement_block.subjects[returned_local.id] and not member.comment then
					local comment = source_text:sub(statement_block.from, statement_block.statement.from - 1):gsub("[ \t]*$", "")
					if comment:find("^%s*%-%-") then
						member.comment = comment:gsub("\n[ \t]+", "\n"):gsub("^[ \t]+", "")
						statement_block.contract_to = statement_block.statement.from
					end
				end
			end
		end
		if problems[1] then return failed() end

		---------------------------------------------------------------------------------------------------------------
		-- The edits

		local implementation_module_name = requested_move.destination_module:match("[^.]*$")
		local interface_module_name = requested_move.interface_module:match("[^.]*$")
		local object_base_name = snake_case(requested_move.interface_name)
		local object_name = unused_name({ object_base_name, object_base_name .. "_object" }, source_function_node.from)
		local constructor_name = unused_name({ "create_" .. object_base_name }, source_function_node.from)
		local function module_local_for(module_name) return module_name == object_name and module_name .. "_module" or module_name end
		local implementation_local, interface_local = module_local_for(implementation_module_name), module_local_for(interface_module_name)
		if implementation_local == interface_local then add_problem(source_function_node.from, "the interface and its implementation need module names that differ") end
		for _, constructor_parameter in ipairs(constructor_parameters) do
			local name = constructor_parameter.name
			if name == implementation_local or name == interface_local then add_problem(source_function_node.from, "the moved code uses '" .. name .. "', which is also the name of a new module") end
		end

		for _, returned_local in ipairs(returned_locals) do
			for _, use in ipairs(references_by_local[returned_local.id]) do
				if not (use.block and use.block.is_moved) then
					add_edit(edits_of_source, use.node.from, use.node.to, object_name .. "." .. returned_local.member_name)
					changed_places[#changed_places + 1] = { move = 1, line = source_file.line(source_text, use.node.from), text = source_text:match("[^\n]*", list_edits.line_start(source_text, use.node.from)) }
				end
			end
		end

		local body = {}
		for number, statement_block in ipairs(moved_statement_blocks) do
			-- A blank line after it stays between it and the next one.
			local is_blank_after = number < #moved_statement_blocks and source_text:find("^[ \t]*\n", statement_block.to + 1)
			local body_from = statement_block.contract_to and list_edits.line_start(source_text, statement_block.contract_to) or statement_block.from
			body[#body + 1] = rewrite.apply(source_text, edits_by_moved_block[statement_block], body_from, statement_block.to) .. (is_blank_after and "\n" or "")
			changed_places[#changed_places + 1] = { move = 1, line = source_file.line(source_text, statement_block.statement.from), text = source_text:sub(statement_block.statement.from, statement_block.statement.to):match("[^\n]*") }
			local to = statement_block.to
			local blank = source_text:match("^[ \t]*\n()", to + 1)
			if blank and (statement_block.from == 1 or source_text:sub(list_edits.line_start(source_text, statement_block.from - 1), statement_block.from - 1):find("^%s*\n")) then to = blank - 1 end
			add_edit(edits_of_source, statement_block.from, to, "")
		end

		local function require_lines(requires)
			local lines = {}
			for name, one in pairs(requires) do lines[#lines + 1] = ("%slocal %s = require(\"%s\")"):format(one.is_annotation and "--: " or "", name, one.module) end
			table.sort(lines, function(a, b) return (a:gsub("^%-%-: ", "")) < (b:gsub("^%-%-: ", "")) end)
			return lines
		end
		local function alias_lines(statements)
			local lines = {}
			for statement in pairs(statements) do lines[#lines + 1] = "--: " .. source_text:sub(statement.from, statement.to):gsub("^%-%-:%s*", "") end
			table.sort(lines)
			return lines
		end
		local function join_field_values(list, field)
			local parts = {}
			for index, one in ipairs(list) do parts[index] = one[field] end
			return table.concat(parts, ", ")
		end
		local function add_file_head_lines(lines, groups)
			for _, group in ipairs(groups) do
				if group[1] then lines[#lines + 1] = table.concat(group, "\n") .. "\n\n" end
			end
		end

		-- The interface. Its types can only name what annotations of the source name.
		local interface_requires, interface_aliases = {}, {}
		local function add_interface_names(type_text)
			rename_in_type(type_text, function(name)
				if new_module_requires[name] then interface_requires[name] = { module = new_module_requires[name].module, is_annotation = true }
				else
					local named = type_names_in_source[name]
					if named and named.kind == "require" then interface_requires[name] = { module = named.module, is_annotation = true }
					elseif named and named.kind == "alias" and not interface_aliases[named.statement] then
						interface_aliases[named.statement] = true
						local first = first_name(named.statement.values[1])
						if first then add_interface_names(first.name) end
					end
				end
			end)
		end
		local interface_name = requested_move.interface_name
		local dependency_type_name = interface_name .. "ConstructorDependency"
		local parameter_types = {}
		for index, constructor_parameter in ipairs(constructor_parameters) do
			parameter_types[index] = constructor_parameter.type
			add_interface_names(constructor_parameter.type)
		end
		local parameter_list = parameter_types[1] and "{ " .. table.concat(parameter_types, ", ") .. " }" or "{}"

		-- The constructor's type as other files write it: the parts of form/carry.lua, in which a module is named apart, as each file has its own name for it
		local modules_of_constructor_type = { [interface_local] = requested_move.interface_module }
		local function mark_module_name(module_name) return "\1" .. module_name .. "\1" end
		local function qualify_by_module(name, member)
			local required = new_module_requires[name] or type_names_in_source[name]
			if not required then return nil end
			local suffix = member and "." .. member or ""
			if required.kind == "alias" then
				local value = required.statement.values[1]
				local of = value.type == "Index" and value.object.type == "Name" and type_names_in_source[value.object.name]
				if not of or of.kind ~= "require" then return nil end
				modules_of_constructor_type[value.object.name] = of.module
				return mark_module_name(value.object.name) .. "." .. value.key.value .. suffix
			end
			modules_of_constructor_type[name] = required.module
			return mark_module_name(name) .. suffix
		end
		local marked_type = "Function(" .. rename_in_type(parameter_list, qualify_by_module) .. ", { " .. mark_module_name(interface_local) .. "." .. interface_name .. " })"
		local constructor_type_parts = {}
		for plain, module_name in (marked_type .. "\1\1"):gmatch("([^\1]*)\1([^\1]*)\1") do
			if plain ~= "" then constructor_type_parts[#constructor_type_parts + 1] = plain end
			if module_name ~= "" then constructor_type_parts[#constructor_type_parts + 1] = { module = module_name } end
		end

		local declarations = { "local " .. interface_name .. " = {} --: is_interface(" .. interface_name .. ")\n" }
		for _, member in ipairs(members) do
			local full_name = interface_name .. "." .. member.name
			declarations[#declarations + 1] = member.comment or ""
			if member.type then
				add_interface_names(member.type)
				declarations[#declarations + 1] = full_name .. " = {} --: is_interface_field(" .. full_name .. ", " .. member.type .. ")\n"
			else
				declarations[#declarations + 1] = "function " .. full_name .. "(" .. table.concat(member.parameter_names, ", ") .. ")\n"
				for _, annotation in ipairs(member.annotations) do
					add_interface_names(annotation:match("^returns%((.*)%)$") or annotation:match("^is%([%w_]+, (.*)%)$"))
					declarations[#declarations + 1] = "\t--: " .. annotation .. "\n"
				end
				declarations[#declarations + 1] = "end\n"
			end
		end
		local interface_lines = {}
		add_file_head_lines(interface_lines, { require_lines(interface_requires), alias_lines(interface_aliases) })
		interface_lines[#interface_lines + 1] = "local " .. interface_module_name .. " = {}\n\n" .. table.concat(declarations)
			.. "\n--: " .. dependency_type_name .. " = { " .. constructor_name .. " = Function(" .. parameter_list .. ", { " .. interface_name .. " }) }"
			.. "\n--: is_data_type(" .. dependency_type_name .. ")\n\n"
			.. interface_module_name .. "." .. interface_name .. " = " .. interface_name .. "\n\nreturn " .. interface_module_name .. "\n"
		local interface_source = table.concat(interface_lines)

		-- The implementation
		new_module_requires[interface_local] = { module = requested_move.interface_module, is_annotation = true }
		local head = require_lines(new_module_requires)
		for statement in pairs(global_aliases_to_copy) do head[#head + 1] = source_text:sub(statement.from, statement.to) end
		local lines = {}
		add_file_head_lines(lines, { head, alias_lines(new_module_type_aliases) })
		lines[#lines + 1] = "local " .. implementation_module_name .. " = {}\n\nfunction " .. implementation_module_name .. "." .. constructor_name .. "(" .. join_field_values(constructor_parameters, "name") .. ")\n"
		for _, constructor_parameter in ipairs(constructor_parameters) do lines[#lines + 1] = "\t--: is(" .. constructor_parameter.name .. ", " .. constructor_parameter.type .. ")\n" end
		lines[#lines + 1] = "\t--: returns(" .. interface_local .. "." .. interface_name .. ")\n"
		lines[#lines + 1] = table.concat(body, "")
		local items = {}
		for index, member in ipairs(members) do items[index] = member.name .. " = " .. member.declaration_name end
		lines[#lines + 1] = "\treturn { " .. table.concat(items, ", ") .. " }\nend\n\nreturn " .. implementation_module_name .. "\n"
		local destination_source = table.concat(lines)

		-- The `require`s of the source that are added for the call go after the others.
		local last, first
		for _, statement in ipairs(source_chunk.body) do
			local one = statement.type == "Annotation" and statement.statements[1] or statement
			if one.type == "Local" and #one.values == 1 and required_by_call[one.values[1]] then last = statement
			elseif statement.type ~= "Annotation" then
				first = first or statement
				if last then break end
			end
		end
		local require_position = last and list_edits.line_end(source_text, last.to) + 1 or list_edits.line_start(source_text, (first or whole_statement).from)

		-- A `require` that only the moved code used goes.
		for id, own_require in pairs(requires_to_copy) do
			local list = references_by_local[id] or {}
			local is_used = false
			for _, use in ipairs(list) do is_used = is_used or not (use.block and use.block.is_moved) end
			-- Also what an annotation that stays names
			walk(source_chunk, function(node)
				if node.type == "Annotation" then
					walk(node, function(below)
						if below.type == "Name" and declarations_by_name[below] == own_require.id then
							local statement_block = source_function_node.from <= below.from and below.to <= source_function_node.to and statement_block_at(below.from)
							is_used = is_used or not (statement_block and statement_block.is_moved)
						end
					end)
				end
			end)
			if not is_used then add_edit(edits_of_source, list_edits.line_start(source_text, own_require.statement.from), list_edits.line_end(source_text, own_require.statement.to), "") end
		end

		table.sort(edits_of_source, function(a, b)
			if a.from ~= b.from then return a.from < b.from end
			return a.to < b.to
		end)
		-- What lies in a removed range goes with it.
		local applied_edits, covered_up_to = {}, 0
		for _, edit in ipairs(edits_of_source) do
			if edit.from > covered_up_to then
				applied_edits[#applied_edits + 1] = edit
				covered_up_to = math.max(covered_up_to, edit.to)
			end
		end
		-- LuaJIT limits a function to 60 upvalues and 200 locals.
		for _, one in ipairs({ { destination_path, destination_source }, { interface_path, interface_source } }) do
			local code, why = repository_reader.compile(one[2])
			if not code then add_problem(source_function_node.from, "LuaJIT can't compile the new " .. one[1] .. ": " .. tostring(why)) end
		end
		if problems[1] then return failed() end

		local call_position = constructor_call_position or list_edits.line_start(source_text, source_function_node.to)
		return {
			results = { [source_path] = { places = changed_places, uses = possible_other_uses } },
			created = { [destination_path] = destination_source, [interface_path] = interface_source },
			renamed = {}, problems = {}, source_file_edits = applied_edits,
			constructor = {
				source_file_path = source_path, constructor_name = constructor_name, constructor_call_position = call_position,
				call_text_before_constructor = source_text:match("^[ \t]*", moved_statement_blocks[1].from) .. "local " .. object_name .. " = ",
				call_text_after_constructor = "(" .. join_field_values(constructor_parameters, "argument") .. ")\n",
				added_require_position = require_position,
				implementation_module = requested_move.destination_module, implementation_local_name = implementation_local,
				interface_local_name = interface_local, constructor_type_parts = constructor_type_parts, modules_of_constructor_type = modules_of_constructor_type,
				constructor_dependency_type_name = dependency_type_name,
			},
		}
	end
end
