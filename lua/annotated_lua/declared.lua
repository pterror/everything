-- What the annotations of a codebase declare: its types and their members, for conventions.lua. It knows no convention.
--
-- declared.start() -> all
--   all.add(file, chunk, result, is_ours): takes one file. result: of names.lua. Not is_ours: its types only count as what others extend
--   all.extensions() -> { file, name, parent_file, parent_name }[]: what the added files say about which type extends which
--   all.missing() -> the files with types that others extend and that weren't added, sorted
--   all.finish() -> { type = declaration[], member = declaration[], linked }, in the order in which the files were added
--     linked: { lower, upper }[]: pairs of members that are the same because of `extends`, so they need the same name
--     declaration = { kind, file, name, from, to, type?, other?, count }
--       type: of a member, the name of the type that it is in. A record without a name counts as part of the type around it, and is in "-" where there is none
--       other: the first other declaration of the same kind and name that isn't explicitly the same one, if there is any. count: how many such there are, with this one
--
-- A type is explicitly the same as another where the code names that one: `--: local Rect = shapes.Rect` declares nothing.
-- A member is explicitly the same as that of another type where `extends`, directly or over others, says that its type is one of those. The type checker compares the two.
-- A member of an interface that is declared as that of another one, `A.f = B.f`, is the same too, and isn't in the list of members.
-- The fields of classes aren't here: no annotation declares them.
local children = require("annotated_lua.syntax").children
local read_interfaces = require("annotated_lua.declared_interfaces")

local M = {}

function M.start()
	local types, members = {}, {}
	-- by_place[file][name]: the type. parents: { file, name, parent_file, parent_name }[]
	local by_place, parents = {}, {}
	local all = {}

	function all.add(file, chunk, result, is_ours)
		local declarations = result.declarations
		local interfaces = read_interfaces(chunk, declarations)
		local own = {}
		by_place[file] = own
		local files = {}
		for _, one in ipairs(result.requires) do files[one.call] = one.file end
		-- values[Id]: what a local was declared with
		local values = {}

		-- The file and the name of the type that an expression names, or nil.
		local function named(node)
			if node.type == "Call" then node = node.callee end
			if node.type == "Index" and node.key.type == "String" and node.object.type == "Name" then
				local value = values[declarations[node.object]]
				if value and files[value] then return files[value], node.key.value end
			elseif node.type == "Name" then
				local declaration = declarations[node]
				if interfaces.tables[declaration] then return file, node.name end
				if values[declaration] then return named(values[declaration]) end
				if type(declaration) == "table" and declaration.type == "Name" then return file, node.name end
			end
			return nil
		end

		local function add_members(node, name, has)
			if node.type == "Table" then
				for _, item in ipairs(node.items) do
					if item.key and item.key.type == "String" then
						local member = { kind = "member", file = file, name = item.key.value, type = name, from = item.key.from, to = item.key.to }
						if is_ours and not item.same_as then members[#members + 1] = member end
						if has then has[member.name] = member end
					end
				end
			end
			for _, field in ipairs(children[node.type]) do
				local value = node[field]
				if value and value.type then
					add_members(value, name)
				elseif value then
					for index = 1, #value do
						if not value[index].same_as then add_members(value[index], name) end
					end
				end
			end
		end
		for interface_local, type_node in pairs(interfaces.tables) do
			local one = { kind = "type", file = file, name = interface_local.name, from = interface_local.from, to = interface_local.to, members = {} }
			own[one.name] = one
			if is_ours then types[#types + 1] = one end
			add_members(type_node, one.name, one.members)
		end

		-- In the order of the source, so an alias is known before what uses it.
		local stack, top = { chunk }, 1
		while top > 0 do
			local node = stack[top]
			top = top - 1
			if node.type == "Local" then
				for index, id in ipairs(node.names) do values[id] = node.values[index] end
			end
			if interfaces.member_statements[node] then
				-- Its signature is in the type of the interface.
			elseif node.type == "Annotation" then
				for _, statement in ipairs(node.statements) do
					local target = statement.type == "Assign" and statement.targets[1] or statement.type == "FunctionDecl" and statement.target
					if statement.type == "Annotation" then
						top = top + 1
						stack[top] = statement
					elseif statement.type == "Local" then
						for index, id in ipairs(statement.names) do values[id] = statement.values[index] end
					elseif target and declarations[target] == target then
						local value = statement.values and statement.values[1] or statement.func
						if statement.func then
							local last = statement.func.body[#statement.func.body]
							value = last and last.type == "Return" and last.values[1] or value
						end
						local one = { kind = "type", file = file, name = target.name, from = target.from, to = target.to, members = {} }
						own[one.name] = one
						if is_ours then types[#types + 1] = one end
						add_members(value, one.name, one.members)
					elseif not (statement.type == "CallStatement" and interfaces.annotation_calls[statement.call]) then
						add_members(statement, "-")
						local call = statement.type == "CallStatement" and statement.call
						if call and call.callee and call.callee.name == "extends" and #call.args == 2 then
							local lower_file, lower = named(call.args[1])
							local upper_file, upper = named(call.args[2])
							if lower and upper then parents[#parents + 1] = { lower_file, lower, upper_file, upper } end
						end
					end
				end
			else
				local fields = children[node.type]
				for place = #fields, 1, -1 do
					local value = node[fields[place]]
					if value and value.type then
						top = top + 1
						stack[top] = value
					elseif value then
						for index = #value, 1, -1 do
							top = top + 1
							stack[top] = value[index]
						end
					end
				end
			end
		end
	end

	function all.missing()
		local files, seen = {}, {}
		for _, one in ipairs(parents) do
			if not by_place[one[3]] and not seen[one[3]] then files[#files + 1], seen[one[3]] = one[3], true end
		end
		table.sort(files)
		return files
	end

	function all.extensions() return parents end

	local function group(list, is_same)
		local by_name = {}
		for _, one in ipairs(list) do
			if not is_same[one] then
				local same = by_name[one.name] or {}
				by_name[one.name] = same
				same[#same + 1] = one
			end
		end
		for _, same in pairs(by_name) do
			for index, one in ipairs(same) do
				one.other, one.count = index == 1 and same[2] or index > 1 and same[1] or nil, #same
			end
		end
	end

	function all.finish()
		local above = {}
		for _, one in ipairs(parents) do
			local lower = (by_place[one[1]] or {})[one[2]]
			local upper = (by_place[one[3]] or {})[one[4]]
			if lower and upper then
				above[lower] = above[lower] or {}
				table.insert(above[lower], upper)
			end
		end
		-- The members that some type above theirs has.
		local is_same, linked = {}, {}
		for lower in pairs(above) do
			local seen, waiting = { [lower] = true }, { lower }
			while #waiting > 0 do
				for _, upper in ipairs(above[table.remove(waiting)] or {}) do
					if not seen[upper] then
						seen[upper] = true
						waiting[#waiting + 1] = upper
						for name, member in pairs(lower.members) do
							if upper.members[name] then is_same[member], linked[#linked + 1] = true, { lower = member, upper = upper.members[name] } end
						end
					end
				end
			end
		end
		group(types, {})
		group(members, is_same)
		return { type = types, member = members, linked = linked }
	end

	return all
end

return M
