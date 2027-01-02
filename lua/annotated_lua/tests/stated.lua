-- Whether what a program states is true when it runs: each `is(x, T)` becomes a call that looks at the value, and each `return` of a function that says what it returns gives that to one.
--
-- stated(sources) -> instrumented, holds, gives
--   instrumented: the sources, where each such annotation is `__is(number, x);` instead, and `return x, y` is `return __returns(number, x, y)`. Lines keep their numbers
--   holds(number, ...) -> nil, or what is wrong; for `...`, it gets all values. Tables are looked at three levels deep. Of a function or an instance of
--     a class it only sees that it is one
--   gives(number, ...) -> nil, or what is wrong with what is returned
local syntax = require("annotated_lua.syntax")
local visit_child_syntax_nodes = require("annotated_lua.visit_child_syntax_nodes")

local KINDS = { Number = "number", String = "string", Boolean = "boolean", LuaErrorMessage = "string" }
local LEVELS, ITEMS = 3, 30

return function(sources)
	-- declared[file][name]: the node of a type. modules[file][name]: the file that a local stands for
	local declared, modules, types = {}, {}, {}
	for file, source in pairs(sources) do
		declared[file], modules[file] = {}, {}
		for name, other in source:gmatch("local ([%w_]+) = require%(?%s*[\"']([%w_]+)") do
			modules[file][name] = other
		end
		local chunk = syntax.parse(source)
		local function walk(node)
			for _, statement in ipairs(node.type == "Annotation" and node.statements or {}) do
				local target = statement.type == "Assign" and statement.targets[1] or statement.target
				if target and target.type == "Name" then
					declared[file][target.name] = statement.func or statement.values[1]
				end
			end
			-- An interface with type parameters, as the declaration of a type that has some. Only its fields with `is_interface_field` are looked at, not its functions.
			local name, args = nil, nil
			if node.type == "CallStatement" and node.call.callee and node.call.args then
				name, args = node.call.callee.name, node.call.args
			end
			if name == "is_interface" and args[1].type == "Call" then
				local params = {}
				for index, argument in ipairs(args[1].args) do
					params[index] = { name = argument.name }
				end
				declared[file][args[1].callee.name] = { params = params, body = { { values = { { type = "Table", items = {} } } } } }
			elseif name == "is_interface_field" then
				local found = declared[file][args[1].object.name]
				if found then
					local items = found.body[1].values[1].items
					items[#items + 1] = { key = args[1].key, value = args[2] }
				end
			end
			for _, field in ipairs(syntax.children[node.type]) do
				local value = node[field]
				for _, item in ipairs(value and (value.type and { value } or value) or {}) do
					walk(item)
				end
			end
		end
		if chunk then
			walk(chunk)
		end
	end

	-- given: { [name of a parameter] = { file, node, given } }, in the declaration of a type that has some
	local holds
	local function table_holds(file, node, value, level, given)
		if type(value) ~= "table" then
			return "a " .. type(value) .. " instead of a table"
		end
		local position = 0
		for _, item in ipairs(node.items) do
			local key = item.key and item.key.value
			if not item.key then
				position = position + 1
				key = position
			end
			local is_method = item.value.type == "Call" and item.value.callee.name == "Method"
			local wrong
			if is_method then
				wrong = type(value[key]) ~= "function" and "no method" or nil
			else
				wrong = holds(file, item.value, value[key], level - 1, given)
			end
			if wrong then
				return "." .. tostring(key) .. ": " .. wrong
			end
		end
	end
	function holds(file, node, value, level, given)
		local arg = given and node.type == "Name" and given[node.name]
		if level == 0 then
			return nil
		elseif arg then
			return holds(arg.file, arg.node, value, level, arg.given)
		elseif node.type == "String" then
			return value ~= node.value and tostring(value) .. " instead of \"" .. node.value .. "\"" or nil
		elseif node.type == "Table" then
			return table_holds(file, node, value, level, given)
		elseif node.type == "Index" then
			local other = node.object.type == "Name" and modules[file][node.object.name]
			local found = other and declared[other] and declared[other][node.key.value]
			if found and found.type then
				return holds(other, found, value, level)
			end
			return type(value) ~= "table" and "a " .. type(value) .. " instead of an instance" or nil
		elseif node.type == "Name" then
			local found = declared[file][node.name]
			if found then
				return holds(file, found, value, level)
			end
			if node.name:find("^%u%d?$") and not sources[file]:find("local " .. node.name .. "%f[^%w_]") then
				return nil
			end
			if node.name == "Nil" then
				return value ~= nil and "a " .. type(value) .. " instead of nil" or nil
			elseif node.name == "True" or node.name == "False" then
				return value ~= (node.name == "True") and tostring(value) .. " instead of " .. node.name:lower() or nil
			end
			if node.name == "InterfaceMember" then return type(value) ~= "function" and type(value) ~= "table" and "a " .. type(value) .. " instead of a member of an interface" or nil end
			local kind = KINDS[node.name] or "table"
			return type(value) ~= kind and "a " .. type(value) .. " instead of a " .. kind or nil
		end
		local name, args = node.callee.name, node.args
		local other = node.callee.type == "Index" and modules[file][node.callee.object.name] or file
		local declaration = declared[other][name or node.callee.key.value]
		if declaration then
			local own = {}
			for index, param in ipairs(declaration.params) do
				own[param.name] = { file = file, node = args[index], given = given }
			end
			return holds(other, declaration.body[1].values[1], value, level, own)
		elseif name == "Optional" then
			return value ~= nil and holds(file, args[1], value, level, given) or nil
		elseif name == "Function" then
			return type(value) ~= "function" and "a " .. type(value) .. " instead of a function" or nil
		elseif name == "OneOf" then
			local wrong
			for _, one in ipairs(args) do
				wrong = holds(file, one, value, level, given)
				if not wrong then
					return nil
				end
			end
			return wrong
		elseif type(value) ~= "table" then
			return "a " .. type(value) .. " instead of a table"
		end
		local count = 0
		for key, item in pairs(value) do
			count = count + 1
			if count > ITEMS then
				break
			end
			local wrong = name == "List" and type(key) ~= "number" and "the key " .. tostring(key)
				or name ~= "List" and holds(file, args[1], key, level - 1, given)
				or name == "Set" and item ~= true and tostring(item) .. " instead of true"
				or name ~= "Set" and holds(file, args[#args], item, level - 1, given)
			if wrong then
				return "[" .. tostring(key) .. "]: " .. wrong
			end
		end
	end

	local instrumented = {}
	for file, source in pairs(sources) do
		-- { from, to, text }[]: what is there instead of these bytes
		local edits = {}
		local function name_of(statement)
			local call = statement.type == "CallStatement" and statement.call
			return call and call.callee and call.callee.name, call and call.args
		end
		-- func?: the Function that it is at the top of. Where several of its parameters have one name, only the last can be looked at.
		local function annotation(node, func)
			local calls, names = {}, {}
			for _, id in ipairs(func and func.params or {}) do
				names[id.name] = (names[id.name] or 0) + 1
			end
			for _, statement in ipairs(node.statements) do
				local name, args = name_of(statement)
				if name == "is" and #args == 2 and (names[args[1].name] or 0) > 1 then
					names[args[1].name] = names[args[1].name] - 1
				elseif name == "is" and #args == 2 then
					types[#types + 1] = { file = file, node = args[2], text = source:sub(statement.from, statement.to), is_rest = args[1].type == "Vararg" }
					calls[#calls + 1] = ("__is(%d, %s);"):format(#types, source:sub(args[1].from, args[1].to))
				elseif name ~= "returns" then
					-- One that says something else, too, stays as it is.
					return
				end
			end
			local _, lines = source:sub(node.from, node.to):gsub("\n", "")
			edits[#edits + 1] = { node.from, node.to, table.concat(calls, " ") .. ("\n"):rep(lines) }
		end
		local walk
		-- number: of what the function around says that it returns, in `types`
		local function walk_all(node, number)
			visit_child_syntax_nodes(node, function(child) walk(child, number) end)
		end
		local at_top = {}
		function walk(node, number)
			if node.type == "Annotation" then
				annotation(node, at_top[node])
				return
			elseif node.type == "Return" and number and #node.values > 0 then
				edits[#edits + 1] = { node.from + #"return", node.from + #"return" - 1, (" __returns(%d, "):format(number) }
				edits[#edits + 1] = { node.to + 1, node.to, ")" }
			elseif node.type == "Function" then
				local lines, first = {}, node.body[1]
				at_top[first or node] = node
				for _, statement in ipairs(first and first.type == "Annotation" and first.statements or {}) do
					local name, args = name_of(statement)
					lines[#lines + 1] = name == "returns" and args or nil
				end
				number = nil
				if #lines > 0 then
					types[#types + 1] = { file = file, lines = lines }
					number = #types
				end
			end
			walk_all(node, number)
		end
		local chunk = syntax.parse(source)
		if chunk then
			walk(chunk)
		end
		for index, edit in ipairs(edits) do
			edit.index = index
		end
		table.sort(edits, function(a, b)
			if a[1] ~= b[1] then
				return a[1] < b[1]
			end
			return a.index > b.index
		end)
		local pieces, at = {}, 1
		for _, edit in ipairs(edits) do
			pieces[#pieces + 1] = source:sub(at, edit[1] - 1) .. edit[3]
			at = edit[2] + 1
		end
		instrumented[file] = table.concat(pieces) .. source:sub(at)
	end
	return instrumented, function(number, ...)
		local one = types[number]
		for index = 1, one.is_rest and select("#", ...) or 1 do
			local wrong = holds(one.file, one.node, (select(index, ...)), LEVELS)
			if wrong then
				return one.text .. " isn't true: " .. wrong
			end
		end
	end, function(number, ...)
		local one = types[number]
		local wrong
		for _, line in ipairs(one.lines) do
			wrong = nil
			for index, node in ipairs(line) do
				local value = select(index, ...)
				wrong = wrong or holds(one.file, node, value, LEVELS)
			end
			wrong = wrong or #line > 0 and select("#", ...) > #line and "it is one value more" or nil
			if not wrong then
				return nil
			end
		end
		return "no 'returns' is true: " .. wrong
	end
end
