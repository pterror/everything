-- Moves top-level declarations from modules to other modules, which can be new, and rewrites what refers to them.
--
-- move_declarations(repository_reader) -> plan(moves). repository_reader: { files, read(path) -> source, find_names(path, chunk), resolve(path, module) -> path }.
--   files: all Lua files
-- plan(moves) -> { results, created, renamed, problems }, or nil and why the moves can't be read
--   moves: { source_module, declaration_names, destination_module }[]. All of them refer to the code as it is before.
--   results[path] = { source?, places = { move, line, text }[], uses = { reason, line, text }[] }: the new source, what was moved or rewritten, and what may refer to a moved
--     declaration in a way that can't be followed
--   created[path] = source: the new modules
--   renamed: { source_path, source_module, name, destination_path }[]
--   problems: { path, line, reason, text }[]: why nothing can be moved. Then there are no new sources.
-- A declaration of `name` in a module is each top-level statement that declares it or a field of it: `local name`, `function name.field`, `function M.name`, `M.name = ...` and
-- `--: name = ...`, with the comment lines above it. M is what the module returns.
-- A local that is referred to from outside of what moves with it becomes a field of the destination's table. Moved code that refers to a local which stays is a add_problem,
-- except for a required module, which the destination requires too, and another name for a global, which is copied.
local patterns = require("annotated_lua.form.patterns")
local rewrite = require("annotated_lua.form.rewrite")
local source_file = require("annotated_lua.source_file")
local syntax = require("annotated_lua.syntax")
local list_edits = require("annotated_lua.form.list_edits")

local walk = patterns.walk


-- The first name of `a`, `a.b` or `a.b.c`, and the one after it
local function first_names(node)
	local member
	while node.type == "Index" do
		member = node.key.type == "String" and node.key.value or nil
		node = node.object
	end
	if node.type ~= "Name" and node.type ~= "Id" then return nil end
	return node, member
end

return function(repository_reader)
	-- What is known of a module before the change
	local parsed_modules = {}
	local function read_module(path)
		if parsed_modules[path] then return parsed_modules[path] end
		local source = repository_reader.read(path)
		local chunk = syntax.parse(source)
		if not chunk then return nil end
		local names = repository_reader.find_names(path, chunk)
		-- type_aliases[Id]: the statement of `--: local Name = module.Name`. interfaces[name]: a local of this file that is declared as an interface, which has to stay a local
		local module = { path = path, source = source, chunk = chunk, names = names, declarations = names.declarations, requires = {}, aliases = {}, type_aliases = {}, interfaces = {}, nodes = {}, annotated = {}, outer = {} }
		parsed_modules[path] = module
		local required = {}
		for _, one in ipairs(names.requires) do required[one.call] = one end
		module.required_by_call = required
		local function note_local_declaration(statement, is_annotation)
			if statement.type == "CallStatement" and statement.call.callee and statement.call.callee.name == "is_interface" then
				local interface = statement.call.args[1]
				if interface and interface.type == "Name" then module.interfaces[interface.name] = true end
			elseif is_annotation and statement.type == "Local" and #statement.names == 1 and #statement.values == 1 and statement.values[1].type == "Index" then
				module.type_aliases[statement.names[1]] = statement
			end
			if statement.type == "Local" and #statement.names == 1 and #statement.values == 1 and required[statement.values[1]] then
				module.requires[statement.names[1]] = { file = required[statement.values[1]].file, name = required[statement.values[1]].name, statement = statement, is_annotation = is_annotation }
			elseif statement.type == "Local" and not is_annotation then
				-- `local max, min = math.max, math.min`: other names for globals, which mean the same in every file
				local is_alias = #statement.values == #statement.names
				for _, value in ipairs(statement.values) do
					local first = first_names(value)
					is_alias = is_alias and first ~= nil and type(module.declarations[first]) == "string"
				end
				for _, id in ipairs(is_alias and statement.names or {}) do module.aliases[id] = statement end
			end
		end
		for _, statement in ipairs(chunk.body) do
			if statement.type == "Annotation" then
				for _, one in ipairs(statement.statements) do note_local_declaration(one, true) end
			else
				note_local_declaration(statement)
			end
		end
		-- Also where a function requires a module for itself
		walk(chunk, function(node)
			if node.type == "Local" and #node.names == 1 and #node.values == 1 and required[node.values[1]] and not module.requires[node.names[1]] then
				module.requires[node.names[1]] = { file = required[node.values[1]].file, name = required[node.values[1]].name, statement = node, is_nested = true }
			end
		end)
		local last = chunk.body[#chunk.body]
		local returned = last and last.type == "Return" and #last.values == 1 and last.values[1]
		if returned and returned.type == "Name" and type(module.declarations[returned]) == "table" then
			module.table_id, module.return_statement = module.declarations[returned], last
		elseif returned and returned.type == "Table" then
			module.returned_table, module.return_statement = returned, last
		end
		walk(chunk, function(node)
			module.nodes[#module.nodes + 1] = node
			if node.type == "Annotation" then walk(node, function(below) module.annotated[below] = true end) end
		end)
		return module
	end

	-- The top-level declarations of a module: { subjects = { [name] = true }, node, from, to }[]. subjects: what it declares, as the module or its users call it
	local function declaration_blocks_of(module)
		if module.declaration_blocks then return module.declaration_blocks end
		local source, blocks = module.source, {}
		local function subject_of(node, is_annotation)
			if node.type == "LocalFunction" then return { node.name.name }, true end
			if node.type == "Local" then
				local list = {}
				for index, id in ipairs(node.names) do list[index] = id.name end
				return list, true
			end
			local target = node.type == "FunctionDecl" and node.target or (node.type == "Assign" and #node.targets == 1 and node.targets[1])
			-- What an annotation says about a type or a local, such as `is_data_type(T)` and `extends(T, U)`, belongs to its first argument.
			local call = is_annotation and node.type == "CallStatement" and node.call
			local callee = call and call.callee and call.callee.name
			if callee == "is_data_type" or callee == "extends" or callee == "is_interface_field" or callee == "is" then target = call.args[1] end
			if not target then return {} end
			local first, member = first_names(target)
			if not first then return {} end
			if module.table_id and module.declarations[first] == module.table_id then return { member }, false end
			-- `T = ...` in an annotation declares a type
			if is_annotation and target.type == "Name" and (node.type ~= "CallStatement" or type(module.declarations[first]) == "table") then return { first.name }, false end
			local declaration = module.declarations[first]
			if type(declaration) == "table" and module.outer[declaration] then return { first.name }, false end
			return {}
		end
		local function add(node, subjects, from, to, is_local)
			local block = { subjects = {}, node = node, from = list_edits.line_start(source, from), to = to, is_local = is_local }
			for _, name in ipairs(subjects) do block.subjects[name] = true end
			-- The comment lines directly above belong to it.
			while block.from > 1 do
				local above = list_edits.line_start(source, block.from - 1)
				local text = source:sub(above, block.from - 1)
				if not text:find("^%-%-") or text:find("^%-%-:") then break end
				block.from = above
			end
			blocks[#blocks + 1] = block
		end
		for _, statement in ipairs(module.chunk.body) do
			if statement.type == "Local" then
				for _, id in ipairs(statement.names) do module.outer[id] = true end
			elseif statement.type == "LocalFunction" then
				module.outer[statement.name] = true
			end
		end
		for _, statement in ipairs(module.chunk.body) do
			local previous = blocks[#blocks]
			if statement.type == "Annotation" then
				-- What stands after a statement on its line says something about it.
				if previous and list_edits.line_start(source, statement.from) == list_edits.line_start(source, previous.code_to or previous.to) then
					previous.to = math.max(previous.to, statement.to)
				else
					for _, one in ipairs(statement.statements) do
						local last = blocks[#blocks]
						if last and list_edits.line_start(source, one.from) <= last.to then
							for _, name in ipairs(subject_of(one, true)) do last.subjects[name] = true end
							last.to = math.max(last.to, list_edits.line_end(source, one.to))
						else
							add(one, subject_of(one, true), one.from, list_edits.line_end(source, one.to))
						end
					end
				end
			else
				local subjects, is_local = subject_of(statement)
				add(statement, subjects, statement.from, list_edits.line_end(source, statement.to), is_local)
				blocks[#blocks].code_to = statement.to
			end
		end
		module.declaration_blocks = blocks
		return blocks
	end

	return function(moves)
		local results, created, renamed, problems = {}, {}, {}, {}
		local function result_of_file(path)
			results[path] = results[path] or { places = {}, uses = {} }
			return results[path]
		end
		local function add_problem(module, from, reason, to)
			problems[#problems + 1] = { path = module.path, line = source_file.line(module.source, from), reason = reason, text = module.source:sub(from, to or from):match("[^\n]*") }
		end
		local function path_of(module)
			return repository_reader.resolve("lua/", module) or "lua/" .. module:gsub("%.", "/") .. ".lua"
		end

		-- destination_of[source path][name] = { path, module, move }
		local destination_of, source_modules, destination_by_path, destination_order = {}, {}, {}, {}
		for index, move in ipairs(moves) do
			if type(move) ~= "table" or type(move.source_module) ~= "string" or type(move.destination_module) ~= "string" or type(move.declaration_names) ~= "table" or not move.declaration_names[1] then
				return nil, "each of 'moved_declarations' is { source_module = \"a.b\", declaration_names = { \"name\" }, destination_module = \"a.c\" }"
			end
			local source_path, destination_path = repository_reader.resolve("lua/", move.source_module), path_of(move.destination_module)
			if not source_path then return nil, "there is no module '" .. move.source_module .. "'" end
			if source_path == destination_path then return nil, "'" .. move.source_module .. "' is both the source and the destination" end
			local source_module = read_module(source_path)
			if not source_module then return nil, source_path .. " can't be read as Lua" end
			if not destination_of[source_path] then destination_of[source_path], source_modules[#source_modules + 1] = {}, source_module end
			if not destination_by_path[destination_path] then
				destination_by_path[destination_path], destination_order[#destination_order + 1] = { path = destination_path, module = move.destination_module, blocks = {} }, destination_path
			end
			for _, name in ipairs(move.declaration_names) do
				if destination_of[source_path][name] then return nil, "'" .. name .. "' of " .. move.source_module .. " is moved twice" end
				destination_of[source_path][name] = { path = destination_path, module = move.destination_module, move = index }
				renamed[#renamed + 1] = { source_path = source_path, source_module = move.source_module, name = name, destination_path = destination_path }
			end
		end

		-- The table of each destination, and what it declares already
		for _, path in ipairs(destination_order) do
			local destination = destination_by_path[path]
			local exists = false
			for _, file in ipairs(repository_reader.files) do exists = exists or file == path end
			if exists then
				local module = read_module(path)
				if not module then return nil, path .. " can't be read as Lua" end
				destination.existing = module
				declaration_blocks_of(module)
				if not module.table_id then add_problem(module, 1, "the destination has to end in `return` and the name of its table") end
				destination.table_name = module.table_id and module.table_id.name or "M"
			else
				destination.table_name = "M"
			end
		end

		-- moved_ids[Id] = the destination of the top-level local that it declares. becomes_field[source path][name]: it is a field of the destination's table
		local becomes_field = {}
		for _, source_module in ipairs(source_modules) do
			local moved_from_this_file = destination_of[source_module.path]
			becomes_field[source_module.path] = {}
			local found = {}
			for _, block in ipairs(declaration_blocks_of(source_module)) do
				local destination, others
				for name in pairs(block.subjects) do
					if moved_from_this_file[name] then
						found[name] = true
						if destination and destination.path ~= moved_from_this_file[name].path then others = true end
						destination = moved_from_this_file[name]
					else
						others = true
					end
				end
				if destination and others then
					add_problem(source_module, block.node.from, "this statement declares several things, which don't all move to the same module", block.node.to)
				elseif destination then
					block.destination = destination
					table.insert(destination_by_path[destination.path].blocks, { block = block, source_module = source_module })
				end
			end
			for name, destination in pairs(moved_from_this_file) do
				if not found[name] then add_problem(source_module, 1, "there is no top-level declaration of '" .. name .. "', which is to move to " .. destination.module) end
				local existing = destination_by_path[destination.path].existing
				if existing then
					for _, block in ipairs(declaration_blocks_of(existing)) do
						if block.subjects[name] then add_problem(existing, block.node.from, "'" .. name .. "' is declared there already", block.node.to) end
					end
				end
			end
		end

		local function declaration_block_at(module, at)
			for _, block in ipairs(declaration_blocks_of(module)) do
				if block.from <= at and at <= block.to then return block end
			end
			return nil
		end

		-- A local that is used outside of what moves to the same module has to be a field of the destination.
		for _, source_module in ipairs(source_modules) do
			for _, block in ipairs(declaration_blocks_of(source_module)) do
				if block.destination and source_module.table_id then
					for name in pairs(block.subjects) do
						if not block.is_local and block.node.type ~= "Annotation" and not source_module.interfaces[name] then becomes_field[source_module.path][name] = true end
					end
				end
			end
			for _, node in ipairs(source_module.nodes) do
				local declaration = node.type == "Name" and source_module.declarations[node]
				if type(declaration) == "table" and source_module.outer[declaration] then
					local declaring = declaration_block_at(source_module, declaration.from)
					local using = declaration_block_at(source_module, node.from)
					if declaring and declaring.destination and not (using and using.destination and using.destination.path == declaring.destination.path) then
						becomes_field[source_module.path][declaration.name] = not source_module.interfaces[declaration.name] or nil
					end
				end
			end
			local returned = source_module.returned_table
			for _, item in ipairs(returned and returned.items or {}) do
				if item.key and item.key.type == "String" and destination_of[source_module.path][item.key.value] and not source_module.interfaces[item.key.value] then becomes_field[source_module.path][item.key.value] = true end
			end
		end

		-- What a file calls a module, and what it has to require for that. needed_requires[path][module] = { name, is_annotation }
		local needed_requires, used_names_by_path = {}, {}
		local function names_used_by_file(module)
			if not used_names_by_path[module.path] then
				local taken = {}
				for _, node in ipairs(module.nodes) do
					if node.type == "Id" or node.type == "Name" then taken[node.name] = true end
				end
				used_names_by_path[module.path] = taken
			end
			return used_names_by_path[module.path]
		end
		-- file: the module of the file, or nil for a new one. taken: names that can't be used besides those of the file
		-- preferred: what the moved code calls it, which is kept if the file doesn't use that name for anything
		local function local_name_for_module(path, file, target_path, module_name, is_annotation, taken, preferred)
			needed_requires[path] = needed_requires[path] or {}
			local known = needed_requires[path][target_path]
			if known then
				known.is_annotation = known.is_annotation and is_annotation
				return known.name
			end
			for id, one in pairs(file and file.requires or {}) do
				-- A module that is moved from this file doesn't count, as its statement goes.
				if one.file == target_path and not one.is_nested and (is_annotation or not one.is_annotation) and not (declaration_block_at(file, id.from) or {}).destination then
					needed_requires[path][target_path] = { name = id.name, is_annotation = is_annotation, exists = true }
					return id.name
				end
			end
			local own = module_name:match("[^.]*$")
			local folder = module_name:match("([^.]*)%.[^.]*$")
			local names = { own, folder and folder .. "_" .. own or own .. "_module", own .. "_module" }
			local used = file and names_used_by_file(file) or {}
			local chosen
			if preferred then table.insert(names, 1, preferred) end
			for index, name in ipairs(names) do
				local is_free = not used[name] and not (taken and taken[name] and not (preferred and index == 1))
				for _, other in pairs(needed_requires[path]) do is_free = is_free and other.name ~= name end
				if is_free then chosen = name break end
			end
			chosen = chosen or own .. "_moved"
			needed_requires[path][target_path] = { name = chosen, is_annotation = is_annotation, module = module_name }
			return chosen
		end

		-- The names that moved code brings with it, which a module that it requires can't be called
		local names_in_moved_code = {}
		for _, path in ipairs(destination_order) do
			local names = {}
			for _, one in ipairs(destination_by_path[path].blocks) do
				walk(one.block.node, function(node) if node.type == "Id" or node.type == "Name" then names[node.name] = true end end)
			end
			names_in_moved_code[path] = names
		end

		-- The name of the module that a file requires it by
		local module_name_of = {}
		for _, move in ipairs(moves) do
			module_name_of[repository_reader.resolve("lua/", move.source_module)] = move.source_module
			module_name_of[path_of(move.destination_module)] = move.destination_module
		end

		-- The edits of one file. destination_path_of_text: the destination that the edited text goes to, or nil if it stays in the file
		-- edits_by_path[path], edits_in_moved_block[block]
		local edits_by_path, edits_in_moved_block = {}, {}
		local function add_edit(list, from, to, text) list[#list + 1] = { from = from, to = to, parts = { text }, place = "move" } end

		-- The text before the name of a moved declaration, as the file that has it there writes it: "" in its own module if it stays a local
		local function qualifier_for_moved_declaration(path, file, destination_path_of_text, target, is_annotation)
			if destination_path_of_text == target.path then return destination_by_path[target.path].table_name end
			if path == target.path and not destination_path_of_text then return destination_by_path[target.path].table_name end
			local at = destination_path_of_text or path
			return local_name_for_module(at, destination_path_of_text and destination_by_path[destination_path_of_text].existing or file, target.path, target.module, is_annotation, destination_path_of_text and names_in_moved_code[destination_path_of_text])
		end

		local function rewrite_references(file)
			local path = file.path
			local moved_from_this_file = destination_of[path]
			local is_source = moved_from_this_file ~= nil
			local covered = {}
			-- is_member_read[Name]: only a field of the module is read through it
			local is_member_read = {}
			local function edit_list_for(block, destination_path_of_text)
				if destination_path_of_text then
					edits_in_moved_block[block] = edits_in_moved_block[block] or {}
					return edits_in_moved_block[block]
				end
				edits_by_path[path] = edits_by_path[path] or {}
				return edits_by_path[path]
			end
			local function add_place(from, to, move)
				table.insert(result_of_file(path).places, { move = move, line = source_file.line(file.source, from), text = file.source:sub(list_edits.line_start(file.source, from), list_edits.line_end(file.source, to)):gsub("%s+$", "") })
			end
			-- `M.a, M.b = a, b` no longer has what moved: the other files read it from its new module.
			for _, statement in ipairs(is_source and file.chunk.body or {}) do
				if statement.type == "Assign" and #statement.targets > 1 and #statement.targets == #statement.values then
					local targets, values, moved = {}, {}, nil
					for index, target in ipairs(statement.targets) do
						local value = statement.values[index]
						local is_export = target.type == "Index" and target.object.type == "Name" and file.declarations[target.object] == file.table_id
							and target.key.type == "String" and value.type == "Name" and target.key.value == value.name and moved_from_this_file[value.name]
						if is_export then
							moved, covered[value], covered[target.object] = moved_from_this_file[value.name], true, true
						else
							targets[#targets + 1] = file.source:sub(target.from, target.to)
							values[#values + 1] = file.source:sub(value.from, value.to)
						end
					end
					if moved then
						edits_by_path[path] = edits_by_path[path] or {}
						if targets[1] then
							add_edit(edits_by_path[path], statement.from, statement.to, table.concat(targets, ", ") .. " = " .. table.concat(values, ", "))
						else
							add_edit(edits_by_path[path], list_edits.line_start(file.source, statement.from), list_edits.line_end(file.source, statement.to), "")
						end
						add_place(statement.from, statement.to, moved.move)
					end
				end
			end
			for _, node in ipairs(file.nodes) do
				local block = is_source and declaration_block_at(file, node.from) or nil
				local destination_path_of_text = block and block.destination and block.destination.path or nil
				local is_annotation = file.annotated[node] and true or false
				if node.type == "Index" and node.key.type == "String" and not covered[node.object] then
					-- `module.name`, where `module` is a local that requires a source, or `require("source").name`
					local object, target, source_path = node.object, nil, nil
					local declaration = object.type == "Name" and file.declarations[object]
					if type(declaration) == "table" and file.requires[declaration] then source_path = file.requires[declaration].file
					elseif object.type == "Call" and file.required_by_call[object] then source_path = file.required_by_call[object].file
					end
					target = source_path and destination_of[source_path] and destination_of[source_path][node.key.value]
					is_member_read[object] = true
					if target then
						covered[object] = true
						local new = qualifier_for_moved_declaration(path, file, destination_path_of_text, target, is_annotation)
						if path == target.path and not destination_path_of_text and not file.annotated[node] then
							local is_top = true
							for _, outer in ipairs(file.nodes) do
								if outer.type == "Function" and outer.from <= node.from and node.to <= outer.to then is_top = false end
							end
							if is_top then add_problem(file, node.from, "the destination uses '" .. node.key.value .. "' while it is loaded, which is before it would be declared", node.to) end
						end
						add_edit(edit_list_for(block, destination_path_of_text), object.from, object.to, new)
						add_place(node.from, node.to, target.move)
					elseif is_source and destination_path_of_text and type(declaration) == "table" and declaration == file.table_id then
						-- The moved code refers to its own module's table
						covered[object] = true
						local moved = moved_from_this_file[node.key.value]
						local new = moved and qualifier_for_moved_declaration(path, file, destination_path_of_text, moved, is_annotation)
							or local_name_for_module(destination_path_of_text, destination_by_path[destination_path_of_text].existing, path, module_name_of[path], is_annotation, names_in_moved_code[destination_path_of_text])
						add_edit(edit_list_for(block, destination_path_of_text), object.from, object.to, new)
					elseif is_source and type(declaration) == "table" and declaration == file.table_id and moved_from_this_file[node.key.value] then
						covered[object] = true
						add_edit(edit_list_for(block, destination_path_of_text), object.from, object.to, qualifier_for_moved_declaration(path, file, nil, moved_from_this_file[node.key.value], is_annotation))
						add_place(node.from, node.to, moved_from_this_file[node.key.value].move)
					end
				end
			end
			-- A `require` of a source that is neither what a local is declared with nor read from right away
			local is_followed = {}
			for _, one in pairs(file.requires) do is_followed[one.statement.values[1]] = true end
			for _, node in ipairs(file.nodes) do
				if node.type == "Index" and node.key.type == "String" then is_followed[node.object] = true end
			end
			local function record_use_of_module_as_a_whole(path, file, node)
				result_of_file(path).uses[#result_of_file(path).uses + 1] = { reason = "the module is used as a whole, which may reach what moved", line = source_file.line(file.source, node.from),
					text = file.source:sub(list_edits.line_start(file.source, node.from), list_edits.line_end(file.source, node.from)):gsub("%s+$", "") }
			end
			for _, node in ipairs(file.nodes) do
				local one = node.type == "Call" and not is_followed[node] and file.required_by_call[node]
				if one and destination_of[one.file] then
					record_use_of_module_as_a_whole(path, file, node)
				end
			end
			-- A file can load a module by another function than `require`, such as a program with its own loader. That isn't followed, so nothing can be moved from under it.
			local function source_loaded_by(node)
				if node.type ~= "Call" or file.required_by_call[node] or #node.args ~= 1 or node.args[1].type ~= "String" then return nil end
				for _, source_module in ipairs(source_modules) do
					if module_name_of[source_module.path] == node.args[1].value then return source_module.path end
				end
				return nil
			end
			local loaded = {}
			for _, node in ipairs(file.nodes) do
				if node.type == "Local" and #node.names == 1 and #node.values == 1 then loaded[node.names[1]] = source_loaded_by(node.values[1]) end
			end
			for _, node in ipairs(file.nodes) do
				if node.type == "Index" and node.key.type == "String" then
					local object = node.object
					local source_path = object.type == "Name" and loaded[file.declarations[object]] or source_loaded_by(object)
					if source_path and destination_of[source_path][node.key.value] then
						add_problem(file, node.from, "this file loads the module without `require`, and reads '" .. node.key.value .. "' from it, which can't be rewritten", node.to)
					end
				end
			end
			for _, node in ipairs(file.nodes) do
				local declaration = node.type == "Name" and not covered[node] and file.declarations[node]
				if type(declaration) == "table" then
					local block = is_source and declaration_block_at(file, node.from) or nil
					local destination_path_of_text = block and block.destination and block.destination.path or nil
					local is_annotation = file.annotated[node] and true or false
					local is_type = declaration.type == "Name"
					local declaring = is_source and (file.outer[declaration] or is_type) and declaration_block_at(file, declaration.from) or nil
					local moved = declaring and declaring.destination
					local required = file.requires[declaration]
					local is_own_declaration = declaration == node
					if required and destination_of[required.file] and not is_member_read[node] then
						record_use_of_module_as_a_whole(path, file, node)
					end
					if moved and declaration.name == node.name then
						-- A reference to a moved local or type
						if destination_path_of_text ~= moved.path then
							if not is_own_declaration then
								add_edit(edit_list_for(block, destination_path_of_text), node.from, node.to, qualifier_for_moved_declaration(path, file, destination_path_of_text, moved, is_annotation) .. "." .. node.name)
								if not destination_path_of_text then add_place(node.from, node.to, moved.move) end
							end
						elseif becomes_field[path][node.name] and not is_type and not (is_own_declaration) then
							add_edit(edit_list_for(block, destination_path_of_text), node.from, node.to, destination_by_path[destination_path_of_text].table_name .. "." .. node.name)
						end
					elseif destination_path_of_text and declaration == file.table_id then
						add_problem(file, node.from, "the moved code uses the table of its module as a whole", node.to)
					elseif destination_path_of_text and not is_own_declaration and (file.outer[declaration] or is_type or file.type_aliases[declaration]) then
						local declared_in = declaration_block_at(file, declaration.from)
						if required then
							if declared_in ~= block then
								local name = local_name_for_module(destination_path_of_text, destination_by_path[destination_path_of_text].existing, required.file, required.name, is_annotation, names_in_moved_code[destination_path_of_text], node.name)
								if required.file == destination_path_of_text then name = destination_by_path[destination_path_of_text].table_name end
								if name ~= node.name then add_edit(edit_list_for(block, destination_path_of_text), node.from, node.to, name) end
							end
						elseif file.type_aliases[declaration] and declared_in ~= block then
							local statement = file.type_aliases[declaration]
							local module_node = first_names(statement.values[1])
							local aliased = module_node and file.requires[file.declarations[module_node]]
							if aliased then
								local destination = destination_by_path[destination_path_of_text]
								destination.type_aliases = destination.type_aliases or {}
								local module_name = aliased.file == destination_path_of_text and destination.table_name
									or local_name_for_module(destination_path_of_text, destination.existing, aliased.file, aliased.name, true, names_in_moved_code[destination_path_of_text], module_node.name)
								destination.type_aliases[("--: local %s = %s.%s"):format(node.name, module_name, statement.values[1].key.value)] = true
							else
								add_problem(file, node.from, "'" .. node.name .. "' stands for a type of " .. path .. " itself: move that type too", node.to)
							end
						elseif file.aliases[declaration] then
							destination_by_path[destination_path_of_text].aliases = destination_by_path[destination_path_of_text].aliases or {}
							destination_by_path[destination_path_of_text].aliases[file.aliases[declaration]] = file
						elseif is_type then
							add_edit(edit_list_for(block, destination_path_of_text), node.from, node.to, local_name_for_module(destination_path_of_text, destination_by_path[destination_path_of_text].existing, path, module_name_of[path], true, names_in_moved_code[destination_path_of_text]) .. "." .. node.name)
						elseif declared_in ~= block then
							add_problem(file, node.from, "'" .. node.name .. "' stays a local of " .. path .. ": move it too, or hand it to the moved code", node.to)
						end
					end
				elseif type(declaration) == "string" and is_source then
					-- A global in moved code must not become a local of the destination.
					local block = declaration_block_at(file, node.from)
					local existing = block and block.destination and destination_by_path[block.destination.path].existing
					if existing then
						declaration_blocks_of(existing)
						for id in pairs(existing.outer) do
							if id.name == node.name and not existing.aliases[id] then add_problem(existing, id.from, "moved code uses the global '" .. node.name .. "', which is a local destination_path_of_text", id.to) end
						end
					end
				end
			end
			if not is_source then return end
			-- `local function name` and `local name = value` that become fields
			for _, block in ipairs(declaration_blocks_of(file)) do
				local node = block.node
				if block.destination and block.is_local then
					local destination = destination_by_path[block.destination.path]
					if node.type == "LocalFunction" and becomes_field[path][node.name.name] then
						add_edit(edit_list_for(block, true), node.from, node.name.to, "function " .. destination.table_name .. "." .. node.name.name)
					elseif node.type == "Local" then
						local public = 0
						for _, id in ipairs(node.names) do public = public + (becomes_field[path][id.name] and 1 or 0) end
						if public > 0 and #node.names == 1 and node.values[1] then
							add_edit(edit_list_for(block, true), node.from, node.names[1].to, destination.table_name .. "." .. node.names[1].name)
						elseif public > 0 then
							add_problem(file, node.from, "this local is used from outside, and only `local name = value` can become a field", node.to)
						end
					end
				end
			end
			-- `return { name = name }` of a source
			local returned = file.returned_table
			for index, item in ipairs(returned and returned.items or {}) do
				if item.key and item.key.type == "String" and moved_from_this_file[item.key.value] then
					local following = returned.items[index + 1]
					local from, to = item.from, following and following.from - 1 or item.to
					if not following and index > 1 then from = returned.items[index - 1].to + 1 end
					local list = edit_list_for(nil, nil)
					-- The reference in the item is replaced by removing it.
					for place = #list, 1, -1 do
						if list[place].from >= from and list[place].to <= to then table.remove(list, place) end
					end
					add_edit(list, from, to, "")
				end
			end
		end

		-- Files that can refer to a source
		local is_relevant = {}
		for _, source_module in ipairs(source_modules) do is_relevant[source_module.path] = true end
		for _, path in ipairs(repository_reader.files) do
			if not is_relevant[path] then
				local text = repository_reader.read(path)
				for _, move in ipairs(moves) do
					if text:find(move.source_module:match("[^.]*$"), 1, true) then is_relevant[path] = true end
				end
			end
		end
		for _, path in ipairs(repository_reader.files) do
			local file = is_relevant[path] and read_module(path)
			if file then
				declaration_blocks_of(file)
				rewrite_references(file)
			end
		end

		if problems[1] then return { results = results, created = created, renamed = renamed, problems = problems } end

		-- The moved code, cut from the sources
		local texts = {}
		for _, path in ipairs(destination_order) do
			local parts = {}
			for _, one in ipairs(destination_by_path[path].blocks) do
				local block, source_module = one.block, one.source_module
				local text = (rewrite.apply(source_module.source, edits_in_moved_block[block] or {}, block.from, block.to))
				-- One statement of an annotation block begins with its own marker, if it didn't.
				if block.node.type ~= "Annotation" and source_module.annotated[block.node] and not text:find("^%s*%-%-") then text = "--: " .. text:gsub("^%s+", "") end
				if text:sub(-1) ~= "\n" then text = text .. "\n" end
				parts[#parts + 1] = text
				table.insert(result_of_file(source_module.path).places, { move = block.destination.move, line = source_file.line(source_module.source, block.node.from), text = source_module.source:sub(block.node.from, block.node.to):match("[^\n]*") })
				edits_by_path[source_module.path] = edits_by_path[source_module.path] or {}
				local to = block.to
				local blank = source_module.source:match("^[ \t]*\n()", to + 1)
				if blank then to = blank - 1 end
				-- What was rewritten in the moved text is not rewritten where it was.
				add_edit(edits_by_path[source_module.path], block.from, to, "")
			end
			texts[path] = table.concat(parts, "\n")
		end

		local function require_lines(path)
			local lines = {}
			for target, one in pairs(needed_requires[path] or {}) do
				if not one.exists then
					lines[#lines + 1] = ("%slocal %s = require(\"%s\")"):format(one.is_annotation and "--: " or "", one.name, one.module or module_name_of[target])
				end
			end
			table.sort(lines)
			return lines
		end
		local function alias_lines(destination)
			local lines = {}
			for statement, source_module in pairs(destination.aliases or {}) do
				local text = source_module.source:sub(statement.from, statement.to)
				if not (destination.existing and destination.existing.source:find(text, 1, true)) then lines[#lines + 1] = text end
			end
			table.sort(lines)
			return lines
		end
		local function type_alias_lines(destination)
			local lines = {}
			for line in pairs(destination.type_aliases or {}) do
				if not (destination.existing and destination.existing.source:find(line, 1, true)) then lines[#lines + 1] = line end
			end
			table.sort(lines)
			return lines
		end
		-- An interface stays a local, so the table of its new module has to be given it.
		local function interface_export_lines(destination)
			local lines = {}
			for _, one in ipairs(destination.blocks) do
				local node = one.block.node
				local id = node.type == "Local" and #node.names == 1 and node.names[1]
				if id and one.source_module.interfaces[id.name] then
					local export = destination.table_name .. "." .. id.name .. " = " .. id.name
					local is_there = false
					for _, other in ipairs(destination.blocks) do
						is_there = is_there or other.source_module.source:sub(other.block.from, other.block.to):find(export, 1, true) ~= nil
					end
					if not is_there then lines[#lines + 1] = export end
				end
			end
			return #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
		end

		local paths = {}
		for path in pairs(edits_by_path) do paths[path] = true end
		for path in pairs(needed_requires) do paths[path] = true end
		for _, path in ipairs(destination_order) do paths[path] = true end
		for path in pairs(paths) do
			local destination = destination_by_path[path]
			local file = parsed_modules[path]
			if destination and not destination.existing then
				local head = require_lines(path)
				for _, line in ipairs(alias_lines(destination)) do head[#head + 1] = line end
				for _, line in ipairs(type_alias_lines(destination)) do head[#head + 1] = line end
				local exports = interface_export_lines(destination)
				local text = (head[1] and table.concat(head, "\n") .. "\n\n" or "") .. "local " .. destination.table_name .. " = {}\n\n" .. texts[path]:gsub("\n+$", "\n") .. "\n" .. (exports ~= "" and exports .. "\n" or "") .. "return " .. destination.table_name .. "\n"
				created[path] = text
			else
				local edits = edits_by_path[path] or {}
				-- A required module that nothing uses any more goes.
				for id, one in pairs(file.requires) do
					local was_used, is_used = false, false
					do
						for _, node in ipairs(file.nodes) do
							if node.type == "Name" and file.declarations[node] == id then
								was_used = true
								local is_replaced = false
								for _, edit in ipairs(edits) do is_replaced = is_replaced or edit.from <= node.from and node.to <= edit.to end
								is_used = is_used or not is_replaced
							end
						end
						if was_used and not is_used then
							add_edit(edits, list_edits.line_start(file.source, one.statement.from), list_edits.line_end(file.source, one.statement.to), "")
						end
					end
				end
				local head = require_lines(path)
				if destination then
					for _, line in ipairs(alias_lines(destination)) do head[#head + 1] = line end
					for _, line in ipairs(type_alias_lines(destination)) do head[#head + 1] = line end
				end
				if head[1] then
					local last, first
					for _, statement in ipairs(file.chunk.body) do
						local one = statement.type == "Annotation" and statement.statements[1] or statement
						if one.type == "Local" and #one.values == 1 and file.required_by_call[one.values[1]] then last = statement
						elseif statement.type ~= "Annotation" then
							first = first or statement
							if last then break end
						end
					end
					if last then
						local at = list_edits.line_end(file.source, last.to) + 1
						add_edit(edits, at, at - 1, table.concat(head, "\n") .. "\n")
					else
						local at = list_edits.line_start(file.source, (first or file.chunk.body[1]).from)
						add_edit(edits, at, at - 1, table.concat(head, "\n") .. "\n")
					end
				end
				if destination then
					local at = list_edits.line_start(file.source, file.return_statement.from)
					local exports = interface_export_lines(destination)
					add_edit(edits, at, at - 1, texts[path] .. "\n" .. (exports ~= "" and exports .. "\n" or ""))
				end
				-- What lies in a removed range goes with it.
				table.sort(edits, function(a, b) return a.from < b.from or a.from == b.from and a.to < b.to end)
				local kept, covered_to = {}, 0
				for _, edit in ipairs(edits) do
					if edit.from > covered_to then
						kept[#kept + 1] = edit
						covered_to = math.max(covered_to, edit.to)
					end
				end
				if kept[1] then
					local source, pieces = rewrite.apply(file.source, kept)
					result_of_file(path).source, result_of_file(path).pieces = source, pieces
				end
			end
		end
		return { results = results, created = created, renamed = renamed, problems = problems }
	end
end
