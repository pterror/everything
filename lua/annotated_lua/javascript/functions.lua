-- Functions as JavaScript, and the JSDoc that gives their types.
--
-- functions(c) adds to c, the state of lower.lua:
--   current: the function that is being made: { func, count = of its results, name, skip, is_loop }
--   self: the Id of the `self` that is `this`
--   type_text(id, of_parameter?) -> the type of a local. found_text(node) -> what TypeScript finds itself
--   long_line(lines, before, text, after): adds a type to the lines of a JSDoc
--   docs_for(...), function_body(...), in_function(...), shortened(...), arrow(func), returned(list, index), find_circles()
local names = require("annotated_lua.javascript.names")
local nodes = require("annotated_lua.javascript.nodes")
local shapes = require("annotated_lua.javascript.shapes")
local tree = require("annotated_lua.javascript.tree")
local UNDEFINED, array = nodes.UNDEFINED, nodes.array
local strip, each = tree.strip, tree.each

return function(c)
	local facts, plan, source = c.facts, c.plan, c.facts.source
	local declarations, locals = facts.declarations, facts.locals
	local writer = c.writer
	local own_types = {}
	for name_node in pairs(declarations) do
		if name_node.name and facts.declared(name_node.name) then
			own_types[name_node.name] = true
		end
	end

	-- what the function being made is: { func, count, loops? }

	-- `local f`, and further down in the same block `function f`: { [Id] = { func, stated = what its top or an annotation behind it says } }
	c.late = {}
	each(facts.chunk.body, function(node)
		local target = node.type == "FunctionDecl" and node.target or node.type == "Assign" and #node.targets == 1 and node.targets[1]
		local id = target and declarations[target]
		if id and locals[id] and locals[id].is_late and locals[id].count == 1 then
			local func = node.func or strip(node.values[1])
			c.late[id] = { func = func, stated = facts.signed(func) }
		end
		for _, statement in ipairs(node.type == "Annotation" and node.statements or {}) do
			local about, type = facts.says(statement)
			local late = about and about.type == "Name" and c.late[declarations[about]]
			if late then
				late.stated = type
			end
		end
	end)
	-- Whether it can be a `function`, which has a `this` of its own. The checker sees to it that nothing uses it before.
	function c.is_hoisted(id)
		local late = c.late[id]
		if not late then
			return false
		end
		local uses_this = false
		each(late.func, function(one)
			uses_this = uses_this or one.type == "Name" and (c.binding_of[declarations[one]] or {}).is_this
		end)
		return not uses_this
	end

	-- of_parameter: what the function's type says of it
	function c.type_text(id, of_parameter)
		if c.said[id] then
			return writer.text(c.said[id])
		end
		local late = c.late[id]
		local stated = facts.stated(id) or late and (late.stated or facts.function_type(late.func))
		if stated then
			return writer.text(stated)
		end
		local all = { of_parameter }
		for _, one in ipairs(facts.held(id)) do
			-- The checker leaves out what it doesn't know of a value; TypeScript tells if that was needed.
			for _, member in ipairs((shapes.members(one))) do
				all[#all + 1] = member
			end
		end
		local text = writer.value(#all > 0 and { kind = "union", members = all } or { kind = "top" })
		-- What all the calls hand over can say more than the function by itself.
		local given = text:find("unknown", 1, true) and c.given_to(id)
		text = given and writer.value({ kind = "union", members = given }) or text
		if c.gets_nil(id) and not writer.is_optional(text) and text ~= "unknown" and text ~= "undefined" and not text:find("^[T-Z]$") then
			text = (text:find("=>", 1, true) and "(" .. text .. ")" or text) .. " | undefined"
		end
		return text
	end
	-- What TypeScript finds for `let x = …`.
	function c.found_text(node)
		local text = writer.value(c.type_of(node))
		return (text == "true" or text == "false") and "boolean" or text
	end
	function c.long_line(lines, before_type, text, after)
		for name in text:gmatch("([%w_]+)%.%a") do
			c.named[name] = true
		end
		local parts = writer.long(text, #before_type)
		for index, part in ipairs(parts) do
			local last = index == #parts and after or nil
			local first = index == 1 and before_type or ""
			if last and type(last) == "table" then
				lines[#lines + 1] = { first .. part .. last[1], last[2], last[3] }
			else
				lines[#lines + 1] = first .. part .. (last or "")
			end
		end
	end

	-- Whether a function with this body ends with a call of error and has no return before it.
	local function always_raises_error(body)
		local last = body[#body]
		if not last or last.type ~= "CallStatement" or last.call.type ~= "Call" or c.called_name(last.call) ~= "error" then return false end
		local has_return = false
		each(body, function(one) has_return = has_return or one.type == "Return" end)
		return not has_return
	end

	-- skip: how many parameters aren't written. stated: the type that it's said to have. has_self: its type begins with
	-- a `self` that isn't among the parameters. The lines of its JSDoc.
	function c.docs_for(func, skip, lead, stated, needs_results, has_self)
		local type = stated or facts.function_type(func)
		for _, one in ipairs(type and shapes.members(type) or {}) do
			if one.kind == "function" then
				type = one
				break
			end
		end
		local more = has_self and 1 or 0
		local lines, letters, done = writer.generic(own_types, function()
			local lines, texts = {}, {}
			for index = skip + 1, #func.params do
				texts[index] = c.type_text(func.params[index], type and type.kind == "function" and type.params[index + more] or nil)
			end
			local last = #func.params
			while last > skip and writer.is_optional(texts[last]) do
				last = last - 1
			end
			for index = skip + 1, #func.params do
				local text, is_optional = texts[index], index > last
				if is_optional then
					text = text:gsub(" | undefined$", ""):gsub("^(%b())$", function(inner) return inner:sub(2, -2) end)
				end
				c.long_line(lines, "@param {", text, { is_optional and "} [" or "} ", c.binding_of[func.params[index]], is_optional and "]" or "" })
			end
			local results = type and type.kind == "function" and writer.results(type) or "void"
			if always_raises_error(func.body) then
				-- TypeScript takes a function declaration that only throws to return void, not never.
				c.long_line(lines, "@returns {", "never", "}")
			elseif type and type.kind == "function" and #type.results > 0
				and (needs_results or stated or #type.results > 1 or results:find("%f[%w_.][T-Z]%f[^%w_]") or results:find("unknown")) then
				c.long_line(lines, "@returns {", results, "}")
			end
			return lines
		end)
		local all = {}
		if #lines + #letters > 0 then
			for _, line in ipairs(lead or {}) do
				all[#all + 1] = (line or ""):gsub("%*/", "* /")
			end
		end
		if #letters > 0 then
			all[#all + 1] = "@template " .. table.concat(letters, ", ")
		end
		for _, line in ipairs(lines) do
			all[#all + 1] = line
		end
		return #lines + #letters > 0 and all or nil, done
	end

	-- What a function needs its results written down for: it names itself, or gives a function or a new table.
	function c.needs_results(func, name)
		local found = false
		each(func.body, function(one)
			if one.type == "Return" then
				local first = one.values[1] and strip(one.values[1])
				found = found or first and first.type == "Function" and #first.params > 0
			end
			found = found or name and (one.type == "Name" and declarations[one] == name
				or one.type == "MethodCall" and one.method.value == name or one.type == "Index" and one.key.value == name)
			return one.type ~= "Function" or name ~= nil
		end)
		-- `local saved = { ... } --: is(saved, Saved)  return saved`
		for index, one in ipairs(func.body) do
			found = found or c.returned(func.body, index) ~= nil
		end
		return found
	end
	-- If the statement declares a table that the next one returns: that table.
	function c.returned(list, index)
		local one, after = list[index], list[index + 1]
		while after and after.type == "Annotation" do
			index = index + 1
			after = list[index + 1]
		end
		if one.type == "Local" and #one.names == 1 and #one.values == 1 and strip(one.values[1]).type == "Table" and after and after.type == "Return"
			and #after.values == 1 and c.id_of(after.values[1]) == one.names[1] and #(plan.uses[one.names[1]] or {}) == 1
			and facts.stated(one.names[1]) then
			return after
		end
	end

	-- Whether each way through ends with `return`.
	-- skip: how many parameters aren't written. name: see c.is_itself. is_constructor: it gives nothing
	function c.function_body(func, skip, name, is_constructor)
		local outer_before, outer_root, outer_maybe = c.before, c.root, c.is_maybe
		c.before, c.root, c.is_maybe = nil, nil, false
		local type = facts.function_type(func)
		local outer = c.current
		c.current = { func = func, count = type and not is_constructor and #type.results or 0, name = name, skip = skip }
		-- A call of itself at the end is a loop.
		each(func.body, function(one)
			if one.type == "Return" and #one.values == 1 then
				local last = strip(one.values[1])
				c.current.is_loop = c.current.is_loop or c.is_itself(last, name)
			end
			return one.type ~= "Function"
		end)
		if c.current.is_loop then
			for index = skip + 1, #func.params do
				if locals[func.params[index]].captured then
					c.refuse(func.params[index], "captured_parameter", func.params[index].name)
				end
			end
		end
		local body = c.block(func.body, func.from, func.to, true)
		local ends = nodes.ends(body)
		if not ends and c.current.count > 0 then
			body[#body + 1] = { k = "return", value = c.current.count > 1 and c.nothing(c.current.count) or UNDEFINED }
		elseif not ends and c.current.is_loop then
			body[#body + 1] = { k = "return" }
		end
		local last = body[#body]
		if not c.current.is_loop and c.current.count == 0 and last and last.k == "return" and not last.value and not last.lead then
			body[#body] = nil
		end
		if c.current.is_loop then
			if body[#body].k == "continue" then
				body[#body] = nil
			end
			body = { { k = "forever", body = body } }
		end
		c.current = outer
		c.before, c.root, c.is_maybe = outer_before, outer_root, outer_maybe
		return body
	end
	function c.nothing(count)
		local list = {}
		for index = 1, count do
			list[index] = UNDEFINED
		end
		return { k = "array", items = list }
	end
	-- name: the Id of a local function; or { key, self } for a field of the module or a method
	function c.is_itself(node, name)
		if not name then
			return false
		elseif node.type == "Call" then
			local callee = strip(node.callee)
			if name.key then
				return not name.self and callee.type == "Index" and c.id_of(callee.object) == plan.module and callee.key.value == name.key
			end
			local is_same = callee.type == "Name" and declarations[callee] == name
			return is_same and (not plan.private[name] or c.id_of(node.args[1]) == c.self)
		end
		return node.type == "MethodCall" and name.self ~= nil and node.method.value == name.key and c.id_of(node.object) == name.self
	end

	-- run(list of bindings) in the scope of a new function.
	function c.in_function(func, skip, run)
		local outer = c.scope
		c.scope = names.scope(outer)
		local params = {}
		for index = skip + 1, #func.params do
			local id = func.params[index]
			local is_used = plan.uses[id] ~= nil or locals[id].count > 0
			params[#params + 1] = c.bind(id, not is_used and id.name:sub(1, 1) ~= "_" and "_" .. id.name or id.name)
			params[#params].is_unused = not is_used
		end
		if func.vararg then
			c.refuse(func, "syntax", "'...'")
		end
		local result = run(params)
		c.scope = outer
		return result
	end
	-- run() for a function whose `self` has that Id.
	function c.with_self(id, run)
		local outer = c.self
		c.self, c.binding_of[id] = id, { is_this = true }
		local result = run()
		c.self = outer
		return result
	end

	function c.shortened(js, func)
		local only = #js.body == 1 and js.body[1]
		if only and #(only.lead or {}) == 0 and not only.trail and not only.docs
			and (only.k == "return" and only.value or only.k == "run" and c.current_is_void(func)) then
			js.value, js.body = only.value, nil
		end
		return js
	end

	-- A function as a value. name: see c.is_itself
	function c.arrow(func, name)
		return c.in_function(func, 0, function(params)
			local body = c.function_body(func, 0, name)
			-- What isn't used at the end needn't be there.
			while #params > 0 and params[#params].is_unused do
				params[#params] = nil
			end
			return c.shortened({ k = "arrow", params = params, body = body, at = func.from }, func)
		end)
	end

	function c.current_is_void(func)
		local type = facts.function_type(func)
		return not type or #type.results == 0
	end

	-- Calls that go in a circle ----------------------------------------------------------------------------------------------
	function c.find_circles()
		local ends, nodes = {}, {}
		local function key_of(call_node, class)
			if call_node.type == "MethodCall" then
				return class and class.names[call_node.method.value] and c.id_of(call_node.object) and c.id_of(call_node.object).name == "self"
					and class.name .. ":" .. call_node.method.value or nil
			end
			local callee = strip(call_node.callee)
			if callee.type == "Name" and type(declarations[callee]) == "table" then
				return declarations[callee]
			elseif callee.type == "Index" and c.id_of(callee.object) and c.id_of(callee.object) == plan.module then
				return "." .. tostring(callee.key.value)
			end
		end
		local function add(key, func, name, class)
			ends[key], nodes[key] = {}, { func = func, name = name }
			each(func.body, function(one)
				if one.type == "Return" and #one.values == 1 and (strip(one.values[1]).type == "Call" or strip(one.values[1]).type == "MethodCall") then
					local to = key_of(strip(one.values[1]), class)
					if to and to ~= key then
						ends[key][#ends[key] + 1] = { to = to, node = one }
					end
				end
				return one.type ~= "Function"
			end)
		end
		each(facts.chunk.body, function(node)
			if node.type == "LocalFunction" then
				add(node.name, node.func, node.name.name)
			elseif node.type == "FunctionDecl" and node.target.type == "Index" and c.id_of(node.target.object) == plan.module and not node.method then
				add("." .. tostring(node.target.key.value), node.func, node.target.key.value)
			elseif (node.type == "Assign" or node.type == "Local") and #node.values == 1 and strip(node.values[1]).type == "Function" then
				local target = node.type == "Assign" and strip(node.targets[1])
				local id = node.type == "Local" and node.names[1] or c.id_of(target)
				if id then
					add(id, strip(node.values[1]), id.name)
				elseif target and target.type == "Index" and c.id_of(target.object) == plan.module then
					add("." .. tostring(target.key.value), strip(node.values[1]), target.key.value)
				end
			end
		end)
		for _, class in pairs(plan.classes) do
			local shown = { name = class.name, names = {} }
			for _, node in ipairs(class.methods) do
				if node.type == "FunctionDecl" and node.method then
					shown.names[node.target.key.value] = true
				end
			end
			for _, node in ipairs(class.methods) do
				if node.type == "FunctionDecl" and node.method then
					add(class.name .. ":" .. node.target.key.value, node.func, node.target.key.value, shown)
				end
			end
		end
		local state, found = {}, {}
		local function go(key)
			state[key] = "open"
			for _, one in ipairs(ends[key]) do
				if state[one.to] == "open" and not found[one.node] then
					found[one.node] = true
					c.refuse(one.node, "endless", nodes[one.to].name)
				elseif ends[one.to] and not state[one.to] then
					go(one.to)
				end
			end
			state[key] = "done"
		end
		local keys = {}
		for key in pairs(ends) do
			keys[#keys + 1] = key
		end
		table.sort(keys, function(a, b) return nodes[a].func.from < nodes[b].func.from end)
		for _, key in ipairs(keys) do
			if not state[key] then
				go(key)
			end
		end
	end
end
