-- Statements as JavaScript.
--
-- statements(c) adds to c, the state of lower.lua:
--   block(statements, from, to, in_scope) -> a list of statements, with the comments between the two bytes. in_scope: they
--     share the scope of what is around them
--   statement_of: { [type] = f(list, node, until, lead) }: adds a statement to the list; gives nil and whether it has used
--     lead, the comments before it. special: { [node] = f }: those that are made in another way, for constructors
--   assign(list, target, node, js?), is_nothing(id, node): whether a local needs no declaration
--   type_statement(list, statement, lead): a declared type
local names = require("annotated_lua.javascript.names")
local nodes = require("annotated_lua.javascript.nodes")
local shapes = require("annotated_lua.javascript.shapes")
local tree = require("annotated_lua.javascript.tree")
local UNDEFINED, field, number, binary = nodes.UNDEFINED, nodes.field, nodes.number, nodes.binary
local differs, negate, array, add = nodes.differs, nodes.negate, nodes.array, nodes.add
local strip, each = tree.strip, tree.each

return function(c)
	local facts, plan, source = c.facts, c.plan, c.facts.source
	local declarations, locals = facts.declarations, facts.locals
	local writer = c.writer

	local statement_of = {}
	c.statement_of, c.special = statement_of, {}

	-- target = value. js: the value as JavaScript, if it is made already
	function c.assign(list, target, node, js)
		target = strip(target)
		local function put(one)
			one.at = target.from
			list[#list + 1] = one
		end
		-- Declares a constant with this value before the assignment, and returns the expression that reads it.
		local function declare_temporary_javascript_constant(name_hint, value)
			local binding = names.bind(c.scope, name_hint)
			list[#list + 1] = { k = "declare", keyword = "const", target = binding, value = value, at = target.from }
			return c.name_of(binding)
		end
		if target.type == "Chain" then
			c.refuse(target, "syntax", "'?.'")
			return
		end
		local id = target.type == "Name" and declarations[target]
		if type(id) == "string" then
			c.refuse(target, "library_value", id)
			return
		elseif id and (c.binding_of[id] or {}).is_this then
			c.refuse(target, "self_set")
			return
		end
		local made
		if id then
			made = c.binding_of[id].field and field({ k = "this" }, c.binding_of[id].field) or c.name_of(c.binding_of[id], target.from)
		elseif c.is_module(target.object) then
			c.refuse(target, "module_field")
			return
		else
			local shape, why = c.shape_of(target.object)
			local key = strip(target.key)
			local kinds = node and c.kinds_of(node) or {}
			if key.value == "__index" then
				c.refuse(target, "class_inside")
				return
			elseif key.type == "String" and shape == "record" then
				made = field(c.value(target.object), key.value, target.from)
			elseif shape == "list" then
				local object = c.value(target.object)
				local left = key.type == "Binary" and key.op == "+" and strip(key.right).value == 1 and strip(key.left)
				local is_end = left and left.type == "Unary" and left.op == "#"
					and tree.text(source, left.operand) == tree.text(source, target.object)
				if is_end and not js and c.may_change_length(target.object, node) then
					if kinds["nil"] then
						c.refuse(node, "changed_length", tree.text(source, target.object))
						return
					end
					-- As in Lua, the end is where it was before the call.
					put({ k = "set", target = { k = "index", object = object, key = field(c.value(target.object), "length") }, value = c.value(node) })
					return
				elseif is_end and kinds["nil"] then
					-- Lua adds nothing then.
					js = js or c.value(node)
					local name = js.k == "name" and js or declare_temporary_javascript_constant("item", js)
					put({ k = "if", test = differs(name, UNDEFINED), body = { { k = "run", value = { k = "call",
						f = field(object, "push"), args = { name } } } } })
					return
				elseif is_end then
					put({ k = "run", value = { k = "call", f = field(object, "push"), args = { js or c.value(node) } } })
					return
				elseif node and strip(node).type == "Nil" then
					if key.type == "Unary" and key.op == "#" and tree.text(source, key.operand) == tree.text(source, target.object) then
						put({ k = "run", value = { k = "call", f = field(object, "pop"), args = {} } })
					else
						c.refuse(target, "gap")
					end
					return
				elseif kinds["nil"] then
					c.refuse(node, "maybe_gap")
					return
				end
				if not c.is_in_order(target, c.assigning) then
					c.refuse(target, "maybe_apart")
					return
				end
				made = { k = "index", object = object, key = c.position(key), at = target.from }
			elseif shape == "map" or shape == "set" then
				local object, at = c.value(target.object), c.value(key)
				-- Lua finds the table and the key before the value.
				local function find_first()
					if c.is_moved(target.object, node) then
						object = declare_temporary_javascript_constant("map", object)
					end
					if c.is_moved(key, node) then
						at = declare_temporary_javascript_constant("key", at)
					end
				end
				local function store(js_value)
					return { k = "run", value = { k = "call", f = field(object, shape == "set" and "add" or "set"),
						args = shape == "set" and { at } or { at, js_value } } }
				end
				local remove = { k = "run", value = { k = "call", f = field(object, "delete"), args = { at } } }
				if not js and kinds["nil"] and strip(node).type ~= "Nil" then
					find_first()
					remove.value.f, remove.value.args = field(object, "delete"), { at }
				end
				if node and strip(node).type == "Nil" then
					put(remove)
				elseif not kinds["nil"] then
					put(store(js or c.value(node)))
				else
					-- `on or nil`, where on is true or false
					local either = strip(node)
					local left = either.type == "Binary" and either.op == "or" and strip(either.right).type == "Nil" and strip(either.left)
					if left and left.type == "Binary" and left.op == "and" and strip(left.right).type == "True" then
						left = strip(left.left)
					end
					local of_left = left and c.kinds_of(left) or {}
					local chosen = left and left.type == "Binary" and left.op == "and" and c.kinds_of(left.right)
					if chosen and not js and shape == "map" and not (chosen["nil"] or chosen["false"] or chosen.any) then
						-- x and y or nil, where y is always something
						put({ k = "if", test = c.test(left.left), body = { store(c.maybe(c.value, left.right)) }, orelse = { remove } })
					elseif left and not js and (shape == "set" or of_left["true"] and not (c.is_tricky(of_left) or of_left.table or of_left["nil"])) then
						put({ k = "if", test = c.test(left), body = { store({ k = "boolean", value = true }) }, orelse = { remove } })
					elseif shape == "set" then
						put({ k = "if", test = js or c.test(node), body = { store() }, orelse = { remove } })
					else
						js = js or c.value(node)
						local name = js.k == "name" and js or declare_temporary_javascript_constant("value", js)
						put({ k = "if", test = differs(name, UNDEFINED), body = { store(name) }, orelse = { remove } })
					end
				end
				return
			else
				c.refuse(target, why)
				return
			end
		end
		-- x = x + 1
		local whole_value = node and not js and strip(node)
		if whole_value and whole_value.type == "Binary" and ({ ["+"] = true, ["-"] = true, ["*"] = true, ["/"] = true, [".."] = true })[whole_value.op]
			and strip(whole_value.left).type == target.type and tree.text(source, whole_value.left) == tree.text(source, target)
			and (whole_value.op ~= ".." or c.kinds_of(whole_value.right).string) and c.is_simple(target) then
			local by = strip(whole_value.right)
			if whole_value.op ~= ".." and c.is_read_late(whole_value.left, by) then
				c.refuse(whole_value.left, "read_late", tree.text(source, whole_value.left))
				return
			end
			if (whole_value.op == "+" or whole_value.op == "-") and by.type == "Number" and by.value == 1 then
				put({ k = "step", target = made, op = whole_value.op .. whole_value.op })
				return
			end
			put({ k = "set", target = made, op = whole_value.op == ".." and "+" or whole_value.op, value = c.value(whole_value.right) })
			return
		end
		put({ k = "set", target = made, value = js or c.value(node) })
	end

	function c.is_literal(node)
		node = strip(node)
		return node.type == "Table" or node.type == "Nil"
	end
	-- `const` or `let`, and the type that has to be written there, if TypeScript wouldn't find the same.
	function c.declaration(id, node)
		local keyword = locals[id].count > 0 and "let" or "const"
		local needs_type = false
		local stripped = node and strip(node)
		local function has_empty_table()
			local found = false
			each(stripped, function(one) found = found or one.type == "Table" and #one.items == 0 end)
			return found
		end
		local function has_function_with_parameters()
			local found = false
			each(stripped, function(one) found = found or one.type == "Function" and #one.params > 0 end)
			return found
		end
		if not stripped or stripped.type == "Nil" then
			needs_type = true
		elseif stripped.type == "Table" then
			needs_type = #stripped.items == 0 or facts.stated(id) ~= nil or has_function_with_parameters() or keyword == "let"
		elseif stripped.type == "Binary" and (stripped.op == "and" or stripped.op == "or") and has_function_with_parameters() then
			-- In `found and function(size) ... end` nothing tells TypeScript the types of the parameters.
			needs_type = true
		elseif stripped.type == "Function" then
			needs_type = keyword == "let"
		elseif keyword == "let" then
			-- Of another local, TypeScript knows what is written there.
			local other = c.id_of(stripped)
			-- The constants of a browser object have the type of their one number in TypeScript.
			needs_type = c.type_text(id) ~= c.found_text(node) or stripped.type == "Index" and c.type_text(id) == "number" or other and c.gets_nil(id) and not writer.is_optional(c.type_text(other))
				or (c.binding_of[stripped] or c.binding_of[c.id_of(stripped)] or {}).is_this
		elseif facts.stated(id) then
			local text = c.type_text(id)
			-- Without arguments, TypeScript doesn't know what a generic function was called for, and takes `any`.
			-- Of the `new Map()` in `known or { all = {} }`, only the annotation tells TypeScript what it holds.
			needs_type = stripped.type == "Binary" and (stripped.op == "and" or stripped.op == "or") and has_empty_table()
				or text ~= writer.value(c.type_of(node)) or stripped.type == "Call" and #stripped.args == 0 and text:find("<", 1, true) ~= nil
		end
		if not needs_type then
			return keyword, nil
		end
		local docs = {}
		c.long_line(docs, "@type {", c.type_text(id), "}")
		return keyword, docs
	end

	-- Locals that hold a function, a library, a module or a class are made elsewhere, or not at all.
	function c.is_nothing(id, node)
		local name = node and c.value_of[id] and c.library_name(node)
		return facts.modules[id] or plan.classes[id] or id == plan.module or plan.interface_member_symbol_keys[id] or name and name ~= "math.huge" and name ~= "math.pi"
	end

	-- is_late: `local f` stands further up. Functions can be used before their place in JavaScript, so nothing is written there.
	function c.function_statement(list, id, func, node, lead, is_late)
		c.in_function(func, 0, function(params)
			local docs, done = c.docs_for(func, 0, lead, facts.stated(id) or is_late and c.late[id].stated, c.needs_results(func, id))
			local body = c.function_body(func, 0, id)
			done()
			local binding = c.binding_of[id]
			if is_late or c.scope.outer == c.module_scope and node.type == "LocalFunction" then
				list[#list + 1] = { k = "function", binding = binding, params = params, body = body, docs = docs, at = node.from, gap = true }
			else
				list[#list + 1] = { k = "declare", keyword = "const", target = binding, value = c.shortened({ k = "arrow", params = params, body = body }, func),
					docs = docs, at = node.from }
			end
			if not docs then
				list[#list].lead = lead
			end
		end)
	end

	function statement_of.Local(list, node, lead)
		for index, id in ipairs(node.names) do
			if facts.modules[id] and c.scope ~= c.module_scope then
				c.refuse(node.values[index], "require_here")
			end
		end
		local ids, values = node.names, node.values
		local only = #ids == 1 and values[1] and strip(values[1])
		if only and only.type == "Function" and locals[ids[1]].count == 0 then
			if c.scope ~= c.module_scope then
				c.bind(ids[1])
			end
			return c.function_statement(list, ids[1], only, node, lead), true
		end
		local last = values[#values]
		local is_apart = last and #values <= #ids and last.type ~= "Paren" and c.result_count(last) > 1 and (#ids > #values or #ids > 1 and #values == 1)
		local made, others, count = {}, nil, 0
		local _, early = c.whole(node, function()
			for index, one in ipairs(values) do
				if index == #values and is_apart then
					others, count = c.call(strip(one), "all")
				elseif ids[index] and not c.is_nothing(ids[index], one) then
					made[index] = c.value(one)
				elseif not ids[index] and c.has_call(one) then
					made[index] = c.value(one)
				end
			end
		end)
		add(list, early)
		for index = 1, math.max(#ids, #values) do
			local id, one = ids[index], values[index]
			if is_apart and index == #values then
				local targets = {}
				for _ = 1, count or 0 do
					targets[#targets + 1] = false
				end
				local keyword = "const"
				for at = index, #ids do
					local is_used = plan.uses[ids[at]] ~= nil
					targets[#targets + 1] = is_used and (c.scope == c.module_scope and c.binding_of[ids[at]] or c.bind(ids[at])) or false
					keyword = locals[ids[at]].count > 0 and "let" or keyword
				end
				while #targets > 0 and not targets[#targets] do
					targets[#targets] = nil
				end
				list[#list + 1] = #targets > 0 and { k = "declare", keyword = keyword, targets = targets, value = others, at = node.from }
					or { k = "run", value = others, at = node.from }
				break
			elseif not id then
				list[#list + 1] = made[index] and { k = "run", value = made[index], at = one.from } or nil
			elseif plan.interface_member_symbol_keys[id] then
				c.add_interface_typedef(list, id, lead)
				return nil, true
			elseif c.is_hoisted(id) then
				if c.scope ~= c.module_scope then
					c.bind(id)
				end
			elseif not c.is_nothing(id, one) then
				local is_used = plan.uses[id] ~= nil or locals[id].count > 0
				if not is_used and not (one and c.has_call(one)) then
					-- Nobody reads it.
				elseif not is_used then
					list[#list + 1] = { k = "run", value = made[index], at = one.from }
				else
					local keyword, docs = c.declaration(id, one)
					local js = made[index]
					if js and js.k == "undefined" and keyword == "let" then
						js = nil
					elseif not js then
						js = keyword == "const" and UNDEFINED or nil
					end
					list[#list + 1] = { k = "declare", keyword = keyword, target = c.scope == c.module_scope and c.binding_of[id] or c.bind(id), value = js,
						docs = docs, at = index == 1 and node.from or id.from }
				end
			end
		end
	end
	function statement_of.LocalFunction(list, node, lead)
		if c.scope ~= c.module_scope then
			c.bind(node.name)
		end
		c.function_statement(list, node.name, node.func, node, lead)
		return nil, true
	end
	function statement_of.FunctionDecl(list, node, lead)
		local target = node.target
		if c.scope == c.module_scope and target.type == "Index" and c.id_of(target.object) == plan.module and not node.method then
			local name = target.key.value
			c.in_function(node.func, 0, function(params)
				local docs, done = c.docs_for(node.func, 0, lead, node.stated, c.needs_results(node.func, name))
				local body = c.function_body(node.func, 0, { key = name })
				done()
				list[#list + 1] = { k = "function", binding = c.exports[name], params = params, body = body, docs = docs, at = node.from,
					export = name, gap = true, lead = not docs and lead or nil }
			end)
			return nil, true
		elseif target.type == "Name" and not node.method then
			if c.is_hoisted(c.id_of(target)) then
				c.function_statement(list, c.id_of(target), node.func, node, lead, true)
				return nil, true
			end
			c.assign(list, target, nil, c.value(node.func))
			return
		end
		c.refuse(target, "define_here")
	end

	local function target_sees(target, other)
		target = strip(target)
		return target.type == "Index" and (c.sees(target.object, other) or strip(target.key).type ~= "String" and c.sees(target.key, other))
	end
	-- An order in which they can be done one after the other, or nil.
	local function order_of(targets, values)
		local count = #targets
		local function can_follow(first, second)
			if c.sees(values[second], targets[first]) or target_sees(targets[second], targets[first]) then
				return false
			elseif first > second then
				-- In Lua the other value was found first.
				if c.has_call(values[first]) and not c.is_apart(values[second]) or c.has_call(values[second]) and not c.is_apart(values[first]) then
					return false
				end
				return not (c.has_call(values[first]) and target_sees(targets[second], targets[first]))
			end
			return true
		end
		local order, is_in = {}, {}
		local function find()
			if #order == count then
				return true
			end
			for index = 1, count do
				if not is_in[index] then
					local is_good = true
					for _, one in ipairs(order) do
						is_good = is_good and can_follow(one, index)
					end
					if is_good then
						order[#order + 1], is_in[index] = index, true
						if find() then
							return true
						end
						order[#order], is_in[index] = nil, nil
					end
				end
			end
			return false
		end
		return count <= 5 and find() and order or nil
	end

	function statement_of.Assign(list, node, lead)
		local late = #node.targets == 1 and c.late[declarations[node.targets[1]]]
		if late and c.is_hoisted(declarations[node.targets[1]]) then
			c.function_statement(list, declarations[node.targets[1]], late.func, node, lead, true)
			return nil, true
		end
		local targets, values = node.targets, node.values
		if c.scope == c.module_scope and #targets == 1 and strip(targets[1]).type == "Index" and c.id_of(targets[1].object) == plan.module then
			local name = targets[1].key.value
			local js, early = c.whole(node.values, function()
				local value = strip(values[1])
				return value.type == "Function" and c.arrow(value, { key = name }) or c.value(value)
			end)
			add(list, early)
			local docs
			if node.stated then
				docs = {}
				c.long_line(docs, "@type {", writer.text(node.stated), "}")
			elseif c.is_literal(values[1]) and #(strip(values[1]).items or {}) == 0 then
				docs = {}
				c.long_line(docs, "@type {", writer.value(facts.type(strip(values[1])) or { kind = "top" }), "}")
			end
			list[#list + 1] = { k = "declare", keyword = "const", target = c.exports[name], value = js, export = name, at = node.from, docs = docs }
			return
		end
		for _, target in ipairs(targets) do
			target = strip(target)
			if target.type == "Index" and c.is_module(target.object) then
				c.refuse(target, "module_field")
				return
			end
			for _, one in ipairs(target.type == "Index" and { strip(target.object), strip(target.key) } or {}) do
				if c.is_read_late(one, values) then
					c.refuse(one, "read_late", one.name)
					return
				end
			end
			if #targets > 1 and target.type == "Index" and c.shape_of(target.object) == "list" and strip(target.key).type == "Binary"
				and c.may_change_length(target.object, values) then
				c.refuse(target, "changed_length", tree.text(source, target.object))
				return
			end
		end
		local made = {}
		local _, early = c.whole({ from = node.from, unpack(values) }, function()
			if #targets == 1 and #values == 1 then
				c.assign(made, targets[1], values[1])
			elseif #values < #targets or #values > #targets then
				local last = values[#values]
				if #values ~= 1 or c.result_count(last) < 2 then
					c.refuse(node, "syntax", "an assignment with another number of values")
					return
				end
				local bindings = {}
				local all = c.call(strip(last), "all")
				for index, target in ipairs(targets) do
					bindings[index] = names.bind(c.scope, "new_" .. (target.name or type(strip(target.key).value) == "string" and strip(target.key).value or "value"))
				end
				made[1] = { k = "declare", keyword = "const", targets = bindings, value = all, at = node.from }
				local is_plain = true
				for _, target in ipairs(targets) do
					is_plain = is_plain and c.is_simple(target)
				end
				if is_plain then
					made[1] = { k = "set", target = array({}), value = all, at = node.from }
					for index, target in ipairs(targets) do
						made[1].target.items[index] = c.value(target)
						c.scope.own[#c.scope.own] = nil
					end
					return
				end
				for index, target in ipairs(targets) do
					c.assign(made, target, nil, c.name_of(bindings[index]))
				end
			else
				local order = order_of(targets, values)
				if order then
					for _, index in ipairs(order) do
						c.assign(made, targets[index], values[index])
					end
					return
				end
				local is_plain = true
				for _, target in ipairs(targets) do
					target = strip(target)
					is_plain = is_plain and (c.is_simple(target) or target.type == "Index" and c.shape_of(target.object) == "list"
						and c.is_simple(target.object) and c.is_simple(target.key))
				end
				for _, one in ipairs(values) do
					is_plain = is_plain and not c.kinds_of(one)["nil"]
				end
				for _, target in ipairs(targets) do
					target = strip(target)
					for _, one in ipairs(target.type == "Index" and not is_plain and { target.object, target.key } or {}) do
						if c.is_moved(one, values) then
							c.refuse(one, "read_late", tree.text(source, one))
							return
						end
					end
				end
				for _, target in ipairs(is_plain and targets or {}) do
					target = strip(target)
					if target.type == "Index" and c.shape_of(target.object) == "list" and not c.is_in_order(target, node) then
						c.refuse(target, "maybe_apart")
						return
					end
				end
				if is_plain then
					local left, right = {}, {}
					for index, target in ipairs(targets) do
						target = strip(target)
						left[index] = target.type == "Index" and c.shape_of(target.object) == "list"
							and { k = "index", object = c.value(target.object), key = c.position(target.key) } or c.value(target)
						right[index] = c.value(values[index])
					end
					made[1] = { k = "set", target = { k = "array", items = left }, value = { k = "array", items = right }, at = node.from }
					return
				end
				local bindings = {}
				for index, one in ipairs(values) do
					if not c.is_fixed(one) then
						local target = strip(targets[index])
						bindings[index] = names.bind(c.scope, "new_" .. (target.name or type(strip(target.key).value) == "string" and strip(target.key).value or "value"))
						made[#made + 1] = { k = "declare", keyword = "const", target = bindings[index], value = c.value(one), at = one.from }
					end
				end
				for index, target in ipairs(targets) do
					if bindings[index] then
						local kinds = c.kinds_of(values[index])
						-- `assign` asks the node whether it can be nil.
						c.assign(made, target, kinds["nil"] and values[index] or nil, c.name_of(bindings[index]))
					else
						c.assign(made, target, values[index])
					end
				end

			end
		end)
		add(list, early)
		add(list, made)
	end
	local assign = statement_of.Assign
	function statement_of.Assign(list, node, lead)
		local outer = c.assigning
		c.assigning = node
		local js, is_done = assign(list, node, lead)
		c.assigning = outer
		return js, is_done
	end
	function statement_of.CompoundAssign(list, node)
		local op = node.op:gsub("=$", "")
		local both_sides = { type = "Binary", op = op, left = node.target, right = node.value, from = node.from, to = node.to }
		statement_of.Assign(list, { type = "Assign", targets = { node.target }, values = { both_sides }, from = node.from, to = node.to })
	end
	function statement_of.CallStatement(list, node)
		local js, early = c.whole(node.call, function() return (c.call(node.call, "none")) end)
		add(list, early)
		if js.k == "throw" then
			js.at = node.from
			list[#list + 1] = js
		elseif js.k == "unless" then
			list[#list + 1] = { k = "if", test = negate(js.test), body = { { k = "throw", value = js.value } }, at = node.from }
		elseif js ~= UNDEFINED then
			list[#list + 1] = { k = "run", value = js, at = node.from }
		end
	end
	function statement_of.Do(list, node)
		list[#list + 1] = { k = "block", body = c.block(node.body, node.from, node.to), at = node.from }
	end

	local function make_if(list, clauses, index, orelse, node)
		local clause = clauses[index]
		if index > 1 and index == #clauses and not orelse and c.is_last_case(clause) then
			for _, one in ipairs(c.block(clause.body, clause.from, clause.to)) do
				list[#list + 1] = one
			end
			return
		end
		local js, early = c.whole(clause.test, function() return c.test(clause.test) end)
		add(list, early)
		local after = clauses[index + 1]
		local made = { k = "if", test = js, body = c.block(clause.body, clause.from, clause.to), at = index == 1 and node.from or clause.from }
		list[#list + 1] = made
		if after then
			made.orelse = {}
			c.inside(function() make_if(made.orelse, clauses, index + 1, orelse, node) end)
		elseif orelse then
			made.orelse = c.block(orelse, clause.to, node.to)
			made.orelse = #made.orelse > 0 and made.orelse or nil
		end
	end
	function statement_of.If(list, node)
		make_if(list, node.clauses, 1, node.orelse, node)
	end

	function statement_of.While(list, node)
		if strip(node.test).type == "True" then
			list[#list + 1] = { k = "forever", body = c.block(node.body, node.test.to, node.to), at = node.from }
			return
		end
		local body, test
		local early = c.inside(function()
			local before
			test, before = c.whole(node.test, function() return c.test(node.test) end)
			body = c.block(node.body, node.test.to, node.to, true)
			return before
		end)
		if #early == 0 then
			list[#list + 1] = { k = "while", test = test, body = body, at = node.from }
			return
		end
		-- What the test needs has to be found anew for each round.
		early[#early + 1] = { k = "if", test = negate(test), body = { { k = "break" } } }
		add(early, body)
		list[#list + 1] = { k = "forever", body = early, at = node.from }
	end
	function statement_of.Repeat(list, node)
		local own, has_continue = {}, false
		for _, one in ipairs(node.body) do
			for _, id in ipairs(one.type == "Local" and one.names or one.type == "LocalFunction" and { one.name } or {}) do
				own[id] = true
			end
		end
		each(node.body, function(one)
			has_continue = has_continue or one.type == "Continue"
			return one.type ~= "Function"
		end)
		local uses_own = false
		each(node.test, function(one) uses_own = uses_own or one.type == "Name" and own[declarations[one]] end)
		local body
		local js, early = c.inside(function()
			body = c.block(node.body, node.from, node.to, true)
			return c.whole(node.test, function() return c.test(node.test) end)
		end)
		if not uses_own and #early == 0 then
			list[#list + 1] = { k = "until", body = body, test = negate(js), at = node.from }
			return
		elseif has_continue then
			c.refuse(node, "syntax", "'continue' in 'repeat'")
		end
		add(body, early)
		if not nodes.ends(body) then
			body[#body + 1] = { k = "if", test = js, body = { { k = "break" } }, at = node.test.from }
		end
		list[#list + 1] = { k = "forever", body = body, at = node.from }
	end

	function statement_of.NumericFor(list, node)
		local id, by = node.var, c.step_of(node)
		if not by or by == 0 then
			c.refuse(node.step, "step")
			return
		end
		local outer = c.scope
		local parts, early = c.whole({ from = node.from, node.start, node.limit }, function()
			local result = { limit_first = node.limit }
			local start = strip(node.start)
			local from_zero = c.is_whole(start) and not (start.type == "Number" and start.value < 1) and by % 1 == 0 and c.only_positions(id, node.body)
			result.start = from_zero and c.position(node.start) or c.value(node.start)
			local limit = strip(node.limit)
			if from_zero and by > 0 and c.is_whole(limit) then
				result.limit, result.op = c.value(limit), "<"
			else
				result.limit, result.op = from_zero and c.position(limit) or c.value(limit), by > 0 and "<=" or ">="
			end
			result.from_zero = from_zero
			return result
		end)
		add(list, early)
		local last
		if not c.stays(node.limit, node.body) then
			last = names.bind(names.scope(outer), parts.op == "<" and "count" or "last")
			c.scope = last.scope
			parts.last, parts.limit = parts.limit, c.name_of(last)
		end
		c.scope = names.scope(c.scope)
		c.shifted[id] = parts.from_zero
		local is_set = locals[id].count > 0
		local binding = is_set and names.bind(c.scope, "at") or c.bind(id)
		local first = { k = "declare", keyword = "let", target = binding, value = parts.start, last = last, last_value = parts.last }
		local step = math.abs(by) == 1 and { k = "step", target = c.name_of(binding), op = by > 0 and "++" or "--" }
			or { k = "set", target = c.name_of(binding), op = by > 0 and "+" or "-", value = number(math.abs(by)) }
		local condition = binary(parts.op, c.name_of(binding), parts.limit)
		local body
		if is_set then
			local inner = c.scope
			c.scope = names.scope(inner)
			local copy = { k = "declare", keyword = "let", target = c.bind(id), value = c.name_of(binding) }
			body = c.block(node.body, node.limit.to, node.to, true)
			table.insert(body, 1, copy)
			c.scope = inner
		else
			body = c.block(node.body, node.limit.to, node.to)
		end
		c.scope = outer
		list[#list + 1] = { k = "for", first = first, test = condition, step = step, body = body, at = node.from }
	end

	function statement_of.GenericFor(list, node)
		local source_node = strip(node.values[1])
		local name = (source_node.type == "Call" or source_node.type == "MethodCall") and c.called_name(source_node) or nil
		if #node.values ~= 1 or name ~= "ipairs" and name ~= "pairs" and name ~= "string.gmatch" then
			c.refuse(node.values[1], "iterator")
			return
		end
		local first, second = node.vars[1], node.vars[2]
		local function is_used(id)
			return id and (plan.uses[id] ~= nil or locals[id].count > 0)
		end
		local of, captures
		local js, early = c.whole(source_node, function()
			if name == "string.gmatch" then
				local all
				all, captures = c.library("string.gmatch", source_node, "one")
				captures = captures or 0
				return all
			end
			local shape, why = c.shape_of(source_node.args[1])
			of = shape
			if not shape or shape == "record" or name == "ipairs" and shape ~= "list" then
				return c.refuse(source_node, why or "unknown_table")
			end
			return c.value(source_node.args[1])
		end)
		add(list, early)
		if name == "pairs" then
			local all = tree.text(source, source_node.args[1])
			each(node.body, function(one)
				for index, target in ipairs(one.type == "Assign" and one.targets or {}) do
					target = strip(target)
					if target.type == "Index" and tree.text(source, target.object) == all and strip(one.values[index] or target).type ~= "Nil"
						and not (first and declarations[strip(target.key)] == first and locals[first].count == 0) then
						c.refuse(target, "added_in_loop", all)
					end
				end
			end)
		end
		local outer = c.scope
		c.scope = names.scope(outer)
		local made = { k = "each", keyword = "const", list = js, at = node.from }
		for _, id in ipairs(node.vars) do
			made.keyword = locals[id].count > 0 and "let" or made.keyword
		end
		local function method(which)
			return { k = "call", f = field(js, which), args = {} }
		end
		local head
		if name == "string.gmatch" then
			-- The whole match comes first, and counts only if there are no captures.
			made.targets = {}
			if captures > 0 then
				made.targets[1] = false
			end
			for index, id in ipairs(node.vars) do
				if index > math.max(1, captures) then
					c.refuse(id, "captures")
				end
				made.targets[#made.targets + 1] = is_used(id) and c.bind(id) or false
			end
			while #made.targets > 0 and not made.targets[#made.targets] do
				made.targets[#made.targets] = nil
			end
			-- TypeScript doesn't know that each capture is there.
			made.has_default = captures > 0
			if #made.targets == 0 then
				made.targets, made.target = nil, names.bind(c.scope, "_")
			end
		elseif of == "list" then
			if not is_used(first) then
				made.target = is_used(second) and c.bind(second) or names.bind(c.scope, "_")
			else
				c.shifted[first] = c.only_positions(first, node.body)
				c.counts[first] = true
				local item = is_used(second) and c.bind(second)
				-- Counts from 0. Where the body needs the number from 1 more than once, that one has the name.
				local is_added = not c.shifted[first] and locals[first].count == 0 and #plan.uses[first] == 1
				local at = c.shifted[first] and c.bind(first) or names.bind(c.scope, is_added and first.name or "at")
				made.list = method(item and "entries" or "keys")
				if item then
					made.targets = { at, item }
				else
					made.target = at
				end
				if is_added then
					c.binding_of[first] = { plus_one = at }
				elseif not c.shifted[first] then
					local inner = c.bind(first)
					head = { k = "declare", keyword = locals[first].count > 0 and "let" or "const", target = inner,
						value = binary("+", c.name_of(at), number(1)) }
				end
			end
		elseif of == "set" or not is_used(second) then
			made.target = is_used(first) and c.bind(first) or names.bind(c.scope, "_")
			made.list = of == "set" and js or method("keys")
			if is_used(second) then
				c.refuse(second, "iterator")
			end
		elseif is_used(first) then
			made.targets = { c.bind(first), c.bind(second) }
		else
			made.target, made.list = c.bind(second), method("values")
		end
		made.body = c.block(node.body, source_node.to, node.to)
		if head then
			table.insert(made.body, 1, head)
		end
		c.scope = outer
		list[#list + 1] = made
	end

	function statement_of.Return(list, node)
		local values, count = node.values, c.current.count
		local only = #values == 1 and strip(values[1])
		local function put(js)
			list[#list + 1] = { k = "return", value = js, at = node.from }
		end
		if only and c.current.is_loop and c.is_itself(only, c.current.name) then
			-- The function again, with other values.
			local func, given = c.current.func, only.args
			local targets, new = {}, {}
			local first = plan.private[c.current.name] and 1 or 0
			for index = c.current.skip + 1, #func.params do
				local id = func.params[index]
				local one = given[index - c.current.skip + first] or { type = "Nil", from = only.from, to = only.to }
				if not (strip(one).type == "Name" and declarations[strip(one)] == id) then
					targets[#targets + 1], new[#new + 1] = id, one
				end
			end
			local js, early = c.whole(only, function()
				local all = {}
				for index, one in ipairs(new) do
					all[index] = c.value(one)
				end
				return all
			end)
			add(list, early)
			local left = {}
			for index, id in ipairs(targets) do
				left[index] = c.name_of(c.binding_of[id])
			end
			if #targets == 1 then
				local new = js[1]
				local by = new.k == "binary" and (new.op == "+" or new.op == "-") and new.left.k == "name"
					and new.left.binding == left[1].binding and new.right
				list[#list + 1] = by and by.k == "number" and by.value == 1 and { k = "step", target = left[1], op = new.op .. new.op, at = node.from }
					or { k = "set", target = left[1], op = by and new.op or nil, value = by or new, at = node.from }
			elseif #targets > 1 then
				list[#list + 1] = { k = "set", target = { k = "array", items = left }, value = { k = "array", items = js }, at = node.from }
			end
			list[#list + 1] = { k = "continue", at = node.from }
			return
		end
		-- `return told(why)` in a function that gives nothing: TypeScript rejects a function where one way through returns a value and another returns
		-- nothing.
		if only and c.current.count == 0 and not c.current.is_loop and c.current.func and facts.function_type(c.current.func)
			and (only.type == "Call" or only.type == "MethodCall") then
			statement_of.CallStatement(list, { call = only, from = node.from })
			if (list[#list] or {}).k ~= "throw" then list[#list + 1] = { k = "return" } end
			return
		end
		-- What the checker says of a function that gives on what another gives can be less than that.
		if only and values[1].type ~= "Paren" and (only.type == "Call" or only.type == "MethodCall") and not c.called_name(only)
			and c.result_count(only) > count then
			c.refuse(only, "unknown_results")
			return
		end
		local js, early = c.whole(node, function()
			if #values == 0 then
				return count > 1 and c.nothing(count) or count == 1 and UNDEFINED or nil
			elseif only and values[1].type ~= "Paren" and c.result_count(only) > 1 and count > 1 and c.called_name(only) ~= "string.match" then
				if c.result_count(only) ~= count then
					local items_ = { { k = "spread", value = (c.call(only, "all")) } }
					for _ = c.result_count(only) + 1, count do
						items_[#items_ + 1] = UNDEFINED
					end
					return { k = "array", items = items_ }
				end
				return (c.call(only, "all"))
			elseif count > 1 then
				local all = c.argument_list(values)
				for _ = #values + 1, count do
					all[#all + 1] = UNDEFINED
				end
				return { k = "array", items = all }
			elseif count == 0 and (only.type == "Call" or only.type == "MethodCall") then
				return (c.call(only, "none"))
			end
			return c.value(values[1])
		end)
		add(list, early)
		if js and (js.k == "throw") then
			js.at = node.from
			list[#list + 1] = js
			return
		end
		put(js)
	end
	function statement_of.Break(list, node) list[#list + 1] = { k = "break", at = node.from } end
	function statement_of.Continue(list, node) list[#list + 1] = { k = "continue", at = node.from } end
	function statement_of.Goto(_, node) c.refuse(node, "syntax", "goto") end
	function statement_of.Label(_, node) c.refuse(node, "syntax", "goto") end

	-- Declared types ----------------------------------------------------------------------------------------------------------
	local function add_jsdoc_typedef(list, name, declared, lead)
		local letters, type = writer.letters(declared)
		local lines = {}
		for _, line in ipairs(lead) do
			lines[#lines + 1] = line or ""
		end
		lines[#lines + 1] = #letters > 0 and "@template " .. table.concat(letters, ", ") or nil
		if type.kind == "table" and shapes.shape(type) == "record" then
			lines[#lines + 1] = "@typedef {object} " .. name
			for _, one in ipairs(writer.fields(type)) do
				local text, is_optional = one.text, writer.is_optional(one.text)
				c.long_line(lines, "@property {", text, "} " .. (is_optional and "[" .. one.name .. "]" or one.name))
			end
		else
			c.long_line(lines, "@typedef {", writer.definition(type), "} " .. name)
		end
		list[#list + 1] = { k = "comment", docs = lines, gap = true, is_type = true }
	end
	function c.type_statement(list, statement, lead)
		local name_node = statement.target or statement.targets[1]
		add_jsdoc_typedef(list, name_node.name, facts.declaration(name_node), lead)
	end
	-- The type that an interface declared as code gives the file, at the local that holds it.
	function c.add_interface_typedef(list, id, lead)
		add_jsdoc_typedef(list, id.name, facts.declared(id.name), lead)
	end

	-- in_scope: the scope is there already
	function c.block(statements, from, to, in_scope)
		if in_scope then
			return c.statements(statements, from, to)
		end
		return c.inside(function() return c.statements(statements, from, to) end)
	end

	function c.statements(statements, from, to)
		local list, last = {}, from
		local index = 1
		while index <= #statements do
			local node = statements[index]
			local first = #list + 1
			if node.type == "Annotation" then
				for _, statement in ipairs(node.statements) do
					local lead = c.comments.take(last, statement.from)
					last = statement.to
					if statement.type == "Assign" or statement.type == "FunctionDecl" then
						c.type_statement(list, statement, lead)
					elseif #lead > 0 then
						list[#list + 1] = { k = "comment", lead = lead }
					end
				end
				last = node.to
			elseif plan.done[node] and c.scope == c.module_scope then
				local lead, groups = c.comments.take_leading(last, node)
				if node.type == "Return" and plan.value then
					c.lead_of_value = lead
					c.trail_of_value = plan.value.type == "Call" and c.comments.take_trailing(node) or nil
				else
					-- A member of an interface has no code, but there can be comments in its signature.
					for _, line in ipairs(plan.interface_member_statements[node] and c.comments.take(node.from, node.to) or {}) do
						lead[#lead + 1] = line
					end
					lead[#lead + 1] = node.type ~= "Return" and c.comments.take_trailing(node) or nil
					groups[#groups + 1] = #lead > 0 and lead or nil
				end
				local is_apart = node.type ~= "Return" or source:sub(last, node.from):find("^[^\n]*\n[ \t\r]*\n") ~= nil
				for _, group in ipairs(groups) do
					list[#list + 1] = { k = "comment", lead = group, gap = is_apart and #list > 0 }
					is_apart = true
				end
				last = node.to
			else
				local gap = #list > 0 and source:sub(last, node.from):find("\n[ \t\r]*\n") ~= nil
				local lead, groups = c.comments.take_leading(last, node)
				for _, group in ipairs(groups) do
					list[#list + 1] = { k = "comment", lead = group, gap = gap }
					gap = true
				end
				first = #list + 1
				for _, other in ipairs(c.renewed[node] or {}) do
					-- What it is read from isn't the new name yet.
					local read_from = c.other_of[other.node]
					c.other_of[other.node] = other.from
					local value = c.value(other.node)
					c.other_of[other.node] = read_from
					local why = { "TypeScript takes " .. other.text .. " for what it was before the call." }
					if other.is_value then
						local read = names.bind(c.scope, "read")
						list[#list + 1] = { k = "declare", keyword = "const", target = read, at = node.from, lead = why,
							value = { k = "arrow", params = {}, value = value } }
						value, why = { k = "call", f = c.name_of(read), args = {} }, nil
					end
					other.binding = names.bind(c.scope, "now")
					list[#list + 1] = { k = "declare", keyword = "const", target = other.binding, value = value, at = node.from, lead = why }
				end
				local returned = c.scope ~= c.module_scope and c.returned(statements, index)
				local classes = {}
				for _, id in ipairs(node.type == "Local" and node.names or {}) do
					classes[#classes + 1] = plan.classes[id] and id or nil
				end
				local has_lead
				if #classes > 0 then
					for at, id in ipairs(classes) do
						c.make_class(list, id, at == 1 and lead or {}, node.from)
					end
					if #classes < #node.names then
						statement_of.Local(list, node, {})
					end
					has_lead = true
				elseif returned then
					local js = c.value_in(list, node.values[1])
					list[#list + 1] = { k = "return", value = js, at = node.from }
					while statements[index] ~= returned do
						index = index + 1
					end
					node = returned
				else
					has_lead = select(2, (c.special[node] or statement_of[node.type])(list, node, lead))
				end
				-- Comments in the middle of it.
				for _, line in ipairs(c.comments.take(node.from, node.to)) do
					lead[#lead + 1] = line
				end
				local made = list[first]
				if made then
					if not has_lead and #lead > 0 then
						local all = lead
						for _, line in ipairs(made.lead or {}) do
							all[#all + 1] = line
						end
						made.lead = all
					end
					made.gap = made.gap or gap
					local trail = c.comments.take_trailing(node)
					list[#list].trail = list[#list].trail and trail and list[#list].trail .. " " .. trail or trail or list[#list].trail
				elseif #lead > 0 and not has_lead then
					list[#list + 1] = { k = "comment", lead = lead, gap = gap }
				end
				last = node.to
			end
			index = index + 1
		end
		local tail = c.comments.take(last, to)
		if #tail > 0 then
			list[#list + 1] = { k = "comment", lead = tail }
		end
		return list
	end
end
