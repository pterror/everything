-- Expressions as JavaScript.
--
-- expressions(c) adds to c, the state of lower.lua:
--   value(node) -> its value. call(node, mode) -> a call; mode as in lower.lua. test(node) -> whether it holds, in Lua
--   maybe(f, ...): f(...), for a part that may not run
--   chain(left, right): "left and right" as left?.right, or nil. position(node): the index from 0 for one from 1
--   argument_list(nodes, count?), short_arrow(params, make), maker_at(callee) -> the class if it makes an object of one
--   and what library.lua needs: arguments, by_number, order, template
local add_browser = require("annotated_lua.javascript.browser")
local new_library = require("annotated_lua.javascript.library")
local names = require("annotated_lua.javascript.names")
local nodes = require("annotated_lua.javascript.nodes")
local shapes = require("annotated_lua.javascript.shapes")
local tree = require("annotated_lua.javascript.tree")
local UNDEFINED, FALSE, field, number, binary = nodes.UNDEFINED, nodes.FALSE, nodes.field, nodes.number, nodes.binary
local differs, both, choose, negate, array, add = nodes.differs, nodes.both, nodes.choose, nodes.negate, nodes.array, nodes.add
local strip, each = tree.strip, tree.each

return function(c)
	local facts, plan, source = c.facts, c.plan, c.facts.source
	local declarations = facts.declarations
	c.library = new_library(c)
	add_browser(c)

	-- Whether some of a value can be false in JavaScript without being false in Lua.
	function c.is_tricky(kinds)
		return kinds.string or kinds.number or kinds.any
	end

	function c.less_one(js)
		if js.k == "number" then
			return number(js.value - 1)
		elseif js.k == "conditional" then
			return choose(js.test, c.less_one(js.yes), c.less_one(js.no), js.at)
		elseif js.k == "binary" and (js.op == "+" or js.op == "-") and js.right.k == "number" then
			local by = (js.op == "+" and 1 or -1) * js.right.value - 1
			return by == 0 and js.left or binary(by > 0 and "+" or "-", js.left, number(math.abs(by)), js.at)
		end
		return binary("-", js, number(1))
	end
	-- The index from 0 for one from 1.
	function c.position(node)
		node = strip(node)
		if node.type == "Name" and c.shifted[declarations[node]] then
			return c.value(node)
		elseif node.type == "Binary" and (node.op == "+" or node.op == "-") and strip(node.right).type == "Number" then
			local left = strip(node.left)
			local by = (node.op == "+" and 1 or -1) * strip(node.right).value - 1
			by = left.type == "Name" and c.shifted[declarations[left]] and by + 1 or by
			local js = c.value(left)
			return by == 0 and js or binary(by > 0 and "+" or "-", js, number(math.abs(by)))
		end
		return c.less_one(c.value(node))
	end

	-- The class whose constructor a name is that is called.
	function c.maker_at(callee)
		callee = strip(callee)
		if callee.type == "Name" and plan.maker_of[declarations[callee]] then
			return c.name_of(c.binding_of[plan.maker_of[declarations[callee]].id], callee.from)
		elseif callee.type == "Index" and callee.object.type == "Name" and callee.key.type == "String" then
			local id = declarations[callee.object]
			if id and id == plan.module and plan.makers[callee.key.value] then
				return c.name_of(c.binding_of[plan.makers[callee.key.value].id], callee.from)
			elseif facts.modules[id] then
				local class = c.plan_of(facts.modules[id]).makers[callee.key.value]
				return class and field(c.value(callee.object), class.exported, callee.from)
			end
		end
	end

	function c.argument_list(nodes, count)
		local list = {}
		for index, node in ipairs(nodes) do
			if index == #nodes and c.called_name(node) == "unpack" then
				if #strip(node).args > 1 then
					c.refuse(node, "library", "unpack")
				end
				list[index] = { k = "spread", value = c.value(strip(node).args[1]) }
			elseif index == #nodes and c.result_count(node) > 1 and node.type ~= "Paren" and not (count and index >= count) then
				list[index] = { k = "spread", value = (c.call(strip(node), "all")) }
			else
				list[index] = c.value(node)
			end
		end
		return list
	end

	-- An arrow function whose value make() gives.
	function c.short_arrow(params, make)
		local outer = c.scope
		c.scope = names.scope(outer)
		local list = {}
		for index, id in ipairs(params) do
			list[index] = c.bind(id)
		end
		-- There is no place in it for a `const`.
		local outer_before = c.before
		c.before = nil
		local js = { k = "arrow", params = list, value = make() }
		c.scope, c.before = outer, outer_before
		return js
	end
	function c.by_number()
		local a, b = { name = "a" }, { name = "b" }
		return c.short_arrow({ a, b }, function() return binary("-", c.name_of(c.binding_of[a]), c.name_of(c.binding_of[b])) end)
	end
	-- What `sort` wants, from a function that tells whether one comes before the other.
	function c.order(node)
		local func = strip(node)
		local body = {}
		for _, one in ipairs(func.body or {}) do
			body[#body + 1] = one.type ~= "Annotation" and one or nil
		end
		if func.type == "Function" and #body == 1 and body[1].type == "Return" and #body[1].values == 1 and #func.params == 2 then
			local compared = strip(body[1].values[1])
			if compared.type == "Binary" and (compared.op == "<" or compared.op == ">")
				and c.mirrors(compared.left, compared.right, func.params[1], func.params[2]) then
				local kinds = c.kinds_of(compared.left)
				local left, right = compared.left, compared.right
				if compared.op == ">" then
					left, right = right, left
				end
				if (kinds.string or kinds.number) and not (kinds.string and kinds.number) then
					return c.short_arrow(func.params, function()
						if kinds.string then
							return { k = "call", f = c.helper("compare"), args = { c.value(left), c.value(right) } }
						end
						return binary("-", c.value(left), c.value(right))
					end)
				end
			end
		end
		return { k = "call", f = c.helper("by"), args = { c.value(node) } }
	end

	function c.template(parts)
		local list, all = {}, {}
		for _, one in ipairs(parts) do
			add(all, one.k == "template" and one.parts or { one })
		end
		for _, one in ipairs(all) do
			if type(one) == "table" and one.k == "string" then
				one = one.value
			elseif type(one) == "table" and one.k == "call" and one.f.k == "global" and one.f.name == "String" then
				one = one.args[1]
			end
			if type(one) == "string" and type(list[#list]) == "string" then
				list[#list] = list[#list] .. one
			else
				list[#list + 1] = one
			end
		end
		if #list == 1 and type(list[1]) == "string" or #list == 0 then
			return { k = "string", value = list[1] or "" }
		end
		return { k = "template", parts = list }
	end

	function c.call(node, mode)
		node = strip(node)
		if node.safe or node.safe_method then
			return c.refuse(node, "syntax", "'?.'")
		end
		local name = c.called_name(node)
		if name == "setmetatable" then
			local class = node.args[2] and plan.classes[declarations[strip(node.args[2])]]
			if not class then
				return c.refuse(node, "class_inside")
			end
			return { k = "new", f = c.name_of(c.binding_of[class.id]), args = { c.value(node.args[1]) }, at = node.from }
		elseif name == "require" then
			return c.refuse(node, "require_here")
		elseif name then
			local js, count = c.library(name, node, mode)
			if mode == "all" and c.result_count(node) == 1 then
				js = array({ js })
			end
			js.at = js.at or js ~= UNDEFINED and node.from or nil
			return js, count
		end
		local js
		local func = c.function_at(node)
		for index, given in ipairs(node.args) do
			if c.is_too_much(node, index) then
				return c.refuse(given, "unknown_results")
			end
		end
		if not func and mode ~= "none" and not c.maker_at(node.callee or node) then
			return c.refuse(node, "unknown_results")
		end
		if node.type == "MethodCall" then
			if not c.is_method(node.object, node.method.value) then
				return c.refuse(node, "method_call", node.method.value)
			end
			js = { k = "call", f = field(c.value(node.object), node.method.value, node.method.from),
				args = c.argument_list(node.args, func and not func.params.rest and #func.params - 1), at = node.from }
		else
			local made = c.maker_at(node.callee)
			local count = func and not func.params.rest and #func.params
			js = c.browser_call(node, function() return c.argument_list(node.args, count) end, mode)
			if js then return mode == "all" and array({ js }) or js end
			if made then
				return { k = "new", f = made, args = c.argument_list(node.args, count), at = node.from }
			end
			local id = c.id_of(node.callee)
			if id and plan.private[id] then
				js = { k = "call", f = { k = "member", object = c.value(node.args[1]), name = names.field(id.name), private = true },
					args = c.argument_list({ unpack(node.args, 2) }, count and count - 1), at = node.from }
			else
				js = { k = "call", f = c.value(node.callee), args = c.argument_list(node.args, count), at = node.from }
			end
		end
		if c.result_count(node) > 1 and mode ~= "none" and mode ~= "all" then
			return { k = "index", object = js, key = number(0) }
		elseif mode == "all" and c.result_count(node) <= 1 then
			return array({ js })
		end
		return js
	end

	function c.maybe(make, ...)
		local outer = c.is_maybe
		c.is_maybe = true
		local js = make(...)
		c.is_maybe = outer
		return js
	end

	local function make_lua_truthiness_call(js)
		return { k = "call", f = c.helper("is_truthy_in_lua"), args = { js } }
	end

	-- Whether it holds, in Lua.
	function c.test(node)
		node = strip(node)
		if node.type == "Binary" and (node.op == "and" or node.op == "or") then
			local of_right = c.kinds_of(node.right)
			local is_plain = not (c.is_tricky(of_right) and (of_right["false"] or of_right.any))
			local chained = node.op == "and" and is_plain and c.chain(node.left, node.right)
			if chained then
				return c.is_tricky(of_right) and differs(chained, UNDEFINED) or chained
			end
			local left = c.test(node.left)
			return { k = "logical", op = node.op == "and" and "&&" or "||", left = left, right = c.maybe(c.test, node.right) }
		elseif node.type == "Unary" and node.op == "not" then
			return negate(c.test(node.operand))
		elseif node.type == "Call" or node.type == "MethodCall" then
			local name = c.called_name(node)
			if name == "string.find" or name == "string.match" then
				return (c.call(node, "test"))
			elseif name == "next" and not node.args[2] then
				return binary(">", c.count_of(node.args[1]), number(0))
			end
		elseif node.type == "Index" and not c.library_name(node) and c.shape_of(node.object) == "set" then
			return { k = "call", f = field(c.value(node.object), "has"), args = { c.value(node.key) }, at = node.from }
		elseif node.type == "Index" and c.browser_function_presence_test(node) then
			return c.browser_function_presence_test(node)
		end
		local kinds = c.kinds_of(node)
		if not c.is_tricky(kinds) then
			return c.value(node)
		elseif not kinds["false"] and not kinds.any then
			return differs(c.value(node), UNDEFINED)
		elseif kinds.any then
			-- TypeScript can know more of the type than is known here, and rejects a comparison with false where it can't be that. The helper is
			-- right for every type.
			return make_lua_truthiness_call(c.value(node))
		end
		local one, other = c.twice(node, "if")
		return one and both(differs(one, UNDEFINED), differs(other, FALSE)) or UNDEFINED
	end

	-- x and x.y.z: x?.y.z, or nil if it isn't that.
	function c.chain(left, right)
		left, right = strip(left), strip(right)
		-- x and x.y and x.y.z
		local outer = left.type == "Binary" and left.op == "and" and left
		left = outer and strip(outer.right) or left
		if left.type ~= "Name" and left.type ~= "Index" then
			return nil
		end
		local kinds = c.kinds_of(left)
		if not kinds["nil"] or not kinds.table or c.is_tricky(kinds) or kinds["false"] then
			return nil
		end
		local text, first = tree.text(source, left), right
		while true do
			local inner = first.type == "Index" and first.object or first.type == "MethodCall" and first.object or first.type == "Call" and first.callee
			if not inner then
				return nil
			end
			inner = strip(inner)
			if inner.type == left.type and tree.text(source, inner) == text then
				break
			end
			first = inner
		end

		local inner = strip(first.object)
		-- Elsewhere in it, too?
		local others = false
		each(right, function(one)
			others = others or one ~= inner and one.type == left.type and one.to > inner.to and tree.text(source, one) == text
		end)
		local shape = first.type ~= "Call" and c.shape_of(first.object)
		if others or not shape or shape == "set" then
			return nil
		end
		local given
		if outer then
			given = c.chain(outer.left, outer.right)
			if not given then
				return nil
			end
		else
			given = c.value(left)
		end
		c.chained[inner] = given
		local js = c.value(right)
		c.chained[inner] = nil
		-- The first step after x.
		local step = js
		while true do
			local next = step.k == "call" and step.f or (step.k == "member" or step.k == "index") and step.object
			if not next then
				return nil
			elseif next.is_chained then
				step.optional = true
				return js
			end
			step = next
		end
	end

	local function is_boolean(kinds)
		return not (c.is_tricky(kinds) or kinds["nil"] or kinds.table or kinds["function"])
	end
	local function gives_boolean(js)
		if js.k == "logical" then
			return js.op ~= "??" and gives_boolean(js.left) and gives_boolean(js.right)
		end
		return js.k == "binary" and tree.IS_COMPARISON[js.op] or js.k == "unary" and js.op == "!" or js.k == "boolean"
	end
	-- Of browser.lua: before another "??", which takes null as well.
	local function or_null(js)
		return js.k == "logical" and js.op == "??" and js.right == UNDEFINED and js.left or js
	end
	-- a or b or c: from the index-th on. A part "x and y" with a y that holds is a choice.
	function c.one_of(parts, index)
		local node = strip(parts[index])
		if index == #parts then
			return c.value(node)
		end
		local kinds = c.kinds_of(node)
		if c.takes_nil[node] and c.is_item(node) then
			kinds["nil"] = true
		end
		local is_before_false = index == #parts - 1 and strip(parts[#parts]).type == "False"
		if is_before_false and node.type == "Binary" and node.op == "and" and strip(node.right).type == "True" then
			-- "and true or false" makes a boolean of it.
			if is_boolean(c.kinds_of(node.left)) then
				return c.value(node.left)
			end
			local condition = c.test(node.left)
			return gives_boolean(condition) and condition
				or choose(condition, { k = "boolean", value = true }, { k = "boolean", value = false }, node.from)
		elseif is_before_false and is_boolean(kinds)
			and not (node.type == "Binary" and node.op == "and" and not is_boolean(c.kinds_of(node.left))) then
			return c.value(node)
		end
		local is_nil = index == #parts - 1 and strip(parts[#parts]).type == "Nil"
		if node.type == "Binary" and node.op == "and" then
			local of_right = c.kinds_of(node.right)
			local chained = not is_nil and not of_right["false"] and not of_right.any and c.chain(node.left, node.right)
			if chained then
				return { k = "logical", op = "??", left = chained, right = c.maybe(c.one_of, parts, index + 1) }
			elseif not (of_right["false"] or of_right.any) and (not of_right["nil"] or is_nil) then
				local condition = c.test(node.left)
				return choose(condition, c.maybe(c.value, node.right), c.maybe(c.one_of, parts, index + 1), node.from)
			elseif index == #parts - 1 and c.is_simple(parts[#parts])
				and not ((of_right["false"] or of_right.any) and c.is_tricky(of_right)) then
				local condition = c.test(node.left)
				if is_before_false and is_boolean(of_right) then
					local right = c.maybe(c.value, node.right)
					return gives_boolean(condition) and both(condition, right) or choose(condition, right, FALSE, node.from)
				end
				local yes = { k = "logical", op = of_right["false"] and "||" or "??", left = or_null(c.maybe(c.value, node.right)), right = c.value(parts[#parts]) }
				return choose(condition, yes, c.value(parts[#parts]), node.from)
			elseif not (of_right["false"] or of_right.any) then
				local found = choose(c.test(node.left), c.maybe(c.value, node.right), UNDEFINED, node.from)
				return { k = "logical", op = "??", left = found, right = c.maybe(c.one_of, parts, index + 1) }
			end
		end
		if not kinds["false"] and not kinds.any then
			if is_nil then
				return c.value(node)
			end
			return { k = "logical", op = "??", left = or_null(c.value(node)), right = c.maybe(c.one_of, parts, index + 1), at = node.from }
		elseif not c.is_tricky(kinds) then
			return { k = "logical", op = "||", left = c.value(node), right = c.maybe(c.one_of, parts, index + 1), at = node.from }
		end
		local one, other = c.twice(node, "or")
		if not one then
			return UNDEFINED
		end
		local holds = differs(one, FALSE)
		local condition = kinds.any and make_lua_truthiness_call(one) or kinds["nil"] and both(differs(one, UNDEFINED), holds) or holds
		return choose(condition, other, c.maybe(c.one_of, parts, index + 1), node.from)
	end

	local function and_or(node)
		if node.op == "or" then
			local parts = {}
			local function add(one)
				one = strip(one)
				if one.type == "Binary" and one.op == "or" then
					add(one.left)
					add(one.right)
				else
					parts[#parts + 1] = one
				end
			end
			add(node)
			return c.one_of(parts, 1)
		end
		local left, right = strip(node.left), node.right
		local kinds = c.kinds_of(left)
		local chained = c.chain(left, right)
		if chained then
			return chained
		elseif not c.is_tricky(kinds) then
			return { k = "logical", op = "&&", left = c.value(left), right = c.maybe(c.value, right), at = node.from }
		elseif not kinds["false"] and not kinds.any then
			return choose(c.test(left), c.maybe(c.value, right), UNDEFINED, node.from)
		end
		local one, other = c.twice(left, "and")
		if not one then
			return UNDEFINED
		end
		local condition = kinds.any and make_lua_truthiness_call(one) or both(differs(one, UNDEFINED), differs(one, FALSE))
		return choose(condition, c.maybe(c.value, right), other, node.from)
	end

	-- How much is in a list, map or set.
	function c.count_of(node)
		local shape, why = c.shape_of(node)
		if not shape or shape == "record" then
			return c.refuse(node, why or "unknown_table")
		end
		return field(c.value(node), shape == "list" and "length" or "size")
	end

	-- Whether the keys are literal strings that an object keeps in the order written, and the values aren't all of the same kinds.
	local function has_values_of_several_kinds(items)
		local kinds_of_first, is_mixed
		for _, item in ipairs(items) do
			local key = strip(item.key)
			if key.type ~= "String" or key.value == "__proto__" or key.value:find("^%d+$") then return false end
			local kinds = {}
			for kind in pairs(c.kinds_of(item.value)) do
				kinds[#kinds + 1] = kind
			end
			table.sort(kinds)
			local joined = table.concat(kinds, " ")
			kinds_of_first = kinds_of_first or joined
			is_mixed = is_mixed or joined ~= kinds_of_first
		end
		return is_mixed
	end

	local function table_literal(node)
		local shape, of = c.made_shape(node)
		if not shape then
			-- What makes use of it may know more, but that's another place.
			c.refuse(node, (facts.type(node) or {}).instances and "class_inside" or "unknown_table")
			return UNDEFINED
		end
		if #node.items == 0 and of and of.kind == "table" and not of.index and not of.class then
			local fields = (of.bound or of).fields
			local name = next(fields)
			for other in pairs(fields) do
				if (type(other) == "number") ~= (type(name) == "number") then
					c.refuse(node, "two_tables")
					return UNDEFINED
				end
			end
		end
		local named, first
		for _, item in ipairs(node.items) do
			named, first = named or item.key and item, first or not item.key and item
		end
		if named and first then
			c.refuse(named, "two_tables")
			return UNDEFINED
		elseif shape == "map" or shape == "set" then
			local entries = {}
			for index, item in ipairs(node.items) do
				if not item.key then
					c.refuse(item, "without_key")
				elseif shape == "set" then
					entries[index] = c.value(item.key)
				elseif c.kinds_of(item.value)["nil"] then
					c.refuse(item.value, "maybe_gap")
				else
					entries[index] = array({ c.value(item.key), c.value(item.value) })
				end
			end
			local argument = { k = "array", items = entries }
			-- TypeScript takes the type of a map's values from the first of a list of entries, and rejects entries of other types. From the
			-- entries of an object, it takes all of them.
			if shape == "map" and #entries == #node.items and has_values_of_several_kinds(node.items) then
				local properties = {}
				for index, item in ipairs(node.items) do
					properties[index] = { name = strip(item.key).value, value = entries[index].items[2] }
				end
				argument = { k = "call", f = field({ k = "global", name = "Object" }, "entries"), args = { { k = "object", items = properties } } }
			end
			return { k = "new", f = { k = "global", name = shape == "set" and "Set" or "Map" },
				args = #entries > 0 and { argument } or {}, at = node.from }
		end
		local list, last = {}, node.from
		for index, item in ipairs(node.items) do
			local lead = c.comments.take(last, item.from)
			last = item.to
			if shape == "list" then
				if item.key then
					c.refuse(item, "keyed_list")
				elseif index == #node.items and strip(item.value).type == "Vararg" then
					c.refuse(item, "syntax", "'...'")
				elseif index == #node.items and c.called_name(item.value) == "unpack" and #item.value.args == 1 then
					list[index] = { k = "spread", value = c.value(item.value.args[1]) }
				elseif index == #node.items and c.result_count(item.value) > 1 and item.value.type ~= "Paren" then
					for at = 1, c.result_count(item.value) do
						for _, one in ipairs(c.proven_result(strip(item.value), at) or { { kind = "nil" } }) do
							if one.kind == "nil" then
								c.refuse(item.value, "maybe_gap")
								break
							end
						end
					end
					list[index] = { k = "spread", value = (c.call(strip(item.value), "all")) }
				elseif c.kinds_of(item.value)["nil"] then
					c.refuse(item.value, "maybe_gap")
				else
					list[index] = c.value(item.value)
				end
				if list[index] and #lead > 0 then
					list[index].lead = lead
				end
			elseif not item.key or strip(item.key).type ~= "String" then
				c.refuse(item, "unknown_table")
			else
				local name = strip(item.key).value
				list[index] = { name = names.field(name), value = c.value(item.value), lead = lead }
			end
		end
		local full = {}
		for index = 1, #node.items do
			full[#full + 1] = list[index]
		end
		return { k = shape == "list" and "array" or "object", items = full, at = node.from }
	end

	-- For a place where JavaScript makes a text of it by itself, such as a template.
	function c.text(node)
		local kinds = c.kinds_of(node)
		if kinds["nil"] or kinds.number and not c.size_of(node) then
			return { k = "call", f = c.helper("text"), args = { c.value(node) }, at = node.from }
		end
		return c.value(node)
	end
	local function concatenation(node)
		local parts, has_literal, has_number, has_template = {}, false, false, false
		local function add(one)
			one = strip(one)
			if one.type == "Binary" and one.op == ".." then
				add(one.left)
				add(one.right)
				return
			end
			local kinds = c.kinds_of(one)
			if one.type == "String" then
				has_literal = true
			elseif kinds.any then
				c.refuse(one, "to_text")
			elseif kinds.number then
				has_number = true
			end
			parts[#parts + 1] = c.text(one)
			has_template = has_template or parts[#parts].k == "template"
		end
		add(node)
		if has_number or has_template or has_literal and #parts > 2 then
			return c.template(parts)
		end
		local js = parts[1]
		for index = 2, #parts do
			js = binary("+", js, parts[index])
		end
		js.at = node.from
		return js
	end

	local OPERATORS = { ["+"] = "+", ["-"] = "-", ["*"] = "*", ["/"] = "/", ["^"] = "**" }
	local expression_of = {}
	function c.value(node)
		return expression_of[node.type](node)
	end

	function expression_of.Paren(node) return c.value(node.expr) end
	function expression_of.Nil() return UNDEFINED end
	function expression_of.True() return { k = "boolean", value = true } end
	function expression_of.False() return { k = "boolean", value = false } end
	function expression_of.String(node)
		-- As UTF-8, without halves of surrogate pairs.
		local rest = node.value:gsub("[\1-\127%z]", ""):gsub("[\194-\223][\128-\191]", ""):gsub("\224[\160-\191][\128-\191]", "")
			:gsub("\237[\128-\159][\128-\191]", ""):gsub("[\225-\236\238\239][\128-\191][\128-\191]", "")
			:gsub("\240[\144-\191][\128-\191][\128-\191]", ""):gsub("[\241-\243][\128-\191][\128-\191][\128-\191]", "")
			:gsub("\244[\128-\143][\128-\191][\128-\191]", "")
		if rest ~= "" then
			return c.refuse(node, "bytes")
		end
		return { k = "string", value = node.value, at = node.from }
	end
	function expression_of.Number(node)
		if node.suffix then
			return c.refuse(node, "syntax", "a number with LL, ULL or i")
		end
		-- A color is easier to read as it was written.
		return { k = "number", value = node.value, text = tree.text(facts.source, node):match("^0[xX]%x+$") }
	end
	function expression_of.Vararg(node) return c.refuse(node, "syntax", "'...'") end
	function expression_of.Chain(node) return c.refuse(node, "syntax", "'?.'") end
	function expression_of.Function(node) return c.arrow(node) end
	expression_of.Table = table_literal
	function expression_of.Call(node) return (c.call(node, "one")) end
	expression_of.MethodCall = expression_of.Call
	-- The symbol keys of the members, if the node is an interface that is declared as code: the local that holds it, or the field of a module.
	local function interface_member_symbol_keys_of(node)
		node = strip(node)
		if node.type == "Name" then
			return plan.interface_member_symbol_keys[declarations[node]]
		end
		local key = node.type == "Index" and strip(node.key)
		local id = key and key.type == "String" and c.id_of(node.object)
		local plan_of_declaring_file = id and (id == plan.module and plan or facts.modules[id] and c.plan_of(facts.modules[id]))
		return plan_of_declaring_file and plan_of_declaring_file.interface_member_symbol_keys[plan_of_declaring_file.exported_interfaces[key.value]]
	end

	function expression_of.Name(node)
		local id = declarations[node]
		if type(id) == "string" then
			return c.refuse(node, "library_value", id)
		elseif plan.interface_member_symbol_keys[id] then
			return c.refuse(node, "interface_used_as_value")
		elseif c.chained[node] then
			local js = c.chained[node]
			js.is_chained = true
			return js
		elseif c.other_of[node] then
			return c.name_of(c.other_of[node].binding, node.from)
		elseif plan.private[id] then
			return c.refuse(node, "method_value", id.name)
		elseif plan.maker_of[id] then
			return c.refuse(node, "constructor_value")
		elseif id == plan.module and not plan.classes[id] then
			return c.refuse(node, "module_value")
		elseif c.value_of[id] and c.library_name(node) then
			return c.refuse(node, "library_value", c.library_name(node))
		end
		local binding = c.binding_of[id]
		if not binding then
			-- Of a loop that is left out, or not reached.
			return UNDEFINED
		elseif binding.is_this then
			return { k = "this", at = node.from }
		elseif binding.plus_one then
			return binary("+", c.name_of(binding.plus_one, node.from), number(1))
		elseif binding.field then
			return field({ k = "this" }, binding.field, node.from)
		end
		return c.name_of(binding, node.from)
	end
	function expression_of.Index(node)
		if node.safe then
			return c.refuse(node, "syntax", "'?.'")
		elseif c.chained[node] then
			local js = c.chained[node]
			js.is_chained = true
			return js
		end
		local name = c.library_name(node)
		if name == "math.huge" then
			return number(math.huge)
		elseif name == "math.pi" then
			return { k = "member", object = { k = "global", name = "Math" }, name = "PI" }
		elseif name then
			return c.refuse(node, "library_value", name)
		end
		local id, key = c.id_of(node.object), strip(node.key)
		if interface_member_symbol_keys_of(node) then
			return c.refuse(node, "interface_used_as_value")
		end
		local interface_member_symbol_keys = interface_member_symbol_keys_of(node.object)
		if interface_member_symbol_keys then
			if key.type ~= "String" then
				return c.refuse(node, "interface_used_as_value")
			end
			-- One symbol per key in the whole program, whichever module asks, so nothing of the interface has to be sent.
			local symbol_for_function = { k = "member", object = { k = "global", name = "Symbol" }, name = "for" }
			-- The place is on the key: a source map gives a name at a place, and "Symbol" isn't a name that the Lua has there.
			return { k = "call", f = symbol_for_function, args = { { k = "string", value = interface_member_symbol_keys[key.value], at = node.from } } }
		end
		if c.is_read_late(node.object, key) then
			return c.refuse(node.object, "read_late", strip(node.object).name)
		end
		if id and id == plan.module and not plan.classes[id] and key.type == "String" then
			local export = plan.exports[key.value]
			if plan.makers[key.value] then
				return c.refuse(node, "constructor_value")
			elseif not export then
				return c.refuse(node, "module_field")
			end
			return c.name_of(export.id and c.binding_of[export.id] or c.exports[key.value], node.from)
		elseif id and facts.modules[id] and key.type == "String" then
			local other = c.plan_of(facts.modules[id])
			if other.makers[key.value] then
				return c.refuse(node, "constructor_value")
			end
			local export = other.exports[key.value]
			local class = export and export.id and other.classes[export.id]
			return field(c.value(node.object), class and class.exported or key.value, node.from)
		elseif id and plan.classes[id] and key.type == "String" then
			for _, method in ipairs(plan.classes[id].methods) do
				if method.type == "FunctionDecl" and method.method and method.target.key.value == key.value then
					return c.refuse(node, "method_value", key.value)
				end
			end
		end
		local of_browser = c.browser_field(node)
		if of_browser then return of_browser end
		local shape, why = c.shape_of(node.object)
		if key.type == "String" and shape == "record" then
			local kinds = c.kinds_of(node)
			if (kinds["function"] or kinds.any) and c.is_method(node.object, key.value) ~= false then
				return c.refuse(node, "method_value", key.value)
			elseif c.is_of_class(node.object, key.value) then
				return c.refuse(node, "class_function", key.value)
			end
			return field(c.value(node.object), key.value, node.from)
		elseif shape == "set" then
			local has = { k = "call", f = field(c.value(node.object), "has"), args = { c.value(key) }, at = node.from }
			return { k = "logical", op = "||", left = has, right = UNDEFINED }
		elseif shape ~= "list" and shape ~= "map" then
			return c.refuse(node, why)
		end
		if c.is_item(node) and c.is_sure(node) and not c.takes_nil[node] then
			return c.refuse(node, "item_twice")
		end
		if shape == "list" then
			return { k = "index", object = c.value(node.object), key = c.position(key), at = node.from }
		end
		return { k = "call", f = field(c.value(node.object), "get"), args = { c.value(key) }, at = node.from }
	end
	function expression_of.Unary(node)
		if node.op == "not" then
			return c.test(node)
		elseif node.op == "#" then
			local kinds = c.kinds_of(node.operand)
			if kinds.string then
				return c.refuse(node, "text_length")
			elseif c.shape_of(node.operand) ~= "list" then
				return c.refuse(node, "unknown_table")
			end
			return field(c.value(node.operand), "length", node.from)
		elseif node.op ~= "-" then
			return c.refuse(node, "syntax", "'" .. node.op .. "'")
		elseif strip(node.operand).type == "Number" and strip(node.operand).value ~= 0 then
			return number(-strip(node.operand).value)
		end
		return { k = "unary", op = "-", value = c.value(node.operand), at = node.from }
	end
	function expression_of.Binary(node)
		local op, left, right = node.op, strip(node.left), strip(node.right)
		if op == "and" or op == "or" then
			return and_or(node)
		elseif op == ".." then
			return concatenation(node)
		elseif c.is_read_late(left, right) then
			return c.refuse(left, "read_late", left.name)
		elseif op == "%" then
			if c.size_of(left) and c.is_positive(left) and c.size_of(right) and c.is_positive(right) then
				return binary("%", c.value(left), c.value(right), node.from)
			end
			return { k = "call", f = c.helper("mod"), args = { c.value(left), c.value(right) }, at = node.from }
		elseif op == "==" or op == "~=" then
			local sign = op == "==" and "===" or "!=="
			if right.type == "Call" and c.library_name(right.callee) == "type" then
				left, right = right, left
			end
			if left.type == "Call" and c.library_name(left.callee) == "type" and right.type == "String" then
				if right.value == "nil" then
					return binary(sign, c.value(left.args[1]), UNDEFINED, node.from)
				elseif c.kinds_of(left.args[1]).interfacemember then
					return c.refuse(left, "type_of_interface_member")
				end
				return binary(sign, { k = "unary", op = "typeof ", value = c.value(left.args[1]) },
					{ k = "string", value = right.value == "table" and "object" or right.value }, node.from)
			elseif right.type == "Nil" and (c.called_name(left) == "string.find" or c.called_name(left) == "string.match") then
				local found = c.test(left)
				return op == "==" and negate(found) or found
			elseif left.type == "Call" and c.library_name(left.callee) == "next" and right.type == "Nil" then
				return binary(op == "==" and "===" or ">", c.count_of(left.args[1]), number(0), node.from)
			elseif right.type == "True" and left.type == "Index" and not c.library_name(left) and c.shape_of(left.object) == "set" then
				return op == "==" and c.test(left) or negate(c.test(left))
			end
			return binary(sign, c.value(left), c.value(right), node.from)
		elseif tree.COMPARISONS[op] then
			local kinds, others = c.kinds_of(left), c.kinds_of(right)
			if (kinds.any or kinds.string and kinds.number) and (others.any or others.string and others.number) then
				return c.refuse(node, "unknown_order")
			elseif kinds.string and not kinds.any or others.string and not others.any then
				return binary(op, { k = "call", f = c.helper("compare"), args = { c.value(left), c.value(right) } }, number(0), node.from)
			end
			return binary(op, c.value(left), c.value(right), node.from)
		elseif not OPERATORS[op] then
			return c.refuse(node, "syntax", "'" .. op .. "'")
		end
		return binary(OPERATORS[op], c.value(left), c.value(right), node.from)
	end
	function expression_of.Ternary(node)
		local condition = c.test(node.test)
		return choose(condition, c.maybe(c.value, node.yes), c.maybe(c.value, node.no), node.from)
	end
end
