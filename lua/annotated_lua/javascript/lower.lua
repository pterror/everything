-- A checked file as a tree of JavaScript, in the form of print.lua.
--
-- lower(facts_of, path) -> result
--   facts_of(path): check.facts, of files that compile.lua has marked
--   result: { statements, needs, problems, is_exported_interface(path, name) }. needs: { [path] = { is_used, types = { [name] = true } } }: the files
--     that it requires; whether the page needs them, and which of their types it names. problems: as in source_file.lua
--
-- known.lua, stale.lua, items.lua, expressions.lua, functions.lua, statements.lua and classes.lua each do a part of it. They share the
-- state c, and each puts its functions there:
--   facts, plan, plan_of(path), writer: of facts.lua, plan.lua and types.lua. comments: of comments.lua
--   ask: of circles.lua, for all files together
--   refuse(node, name, ...): adds a problem, a message of refusals.lua; gives a node to go on with
--   scope: that of the place where something is being made. module_scope: of the file. inside(run): in a new one
--   binding_of: { [Id] = binding of names.lua; or { is_this }, { field = name of a field of `this` }, or { plus_one = binding } }
--   exports: { [name] = binding }. bind(id): declares a local. name_of(binding), helper(name of a function of page/lua.js)
--   shifted, counts: { [Id] = true }: numbers of loops that count from 0 in JavaScript; those that `ipairs` counts
--   chained: { [Name or Index] = node }: what stands before the `?.` that is being made, for the x in `x and x.y`
--   named: { [name] = true }: modules of which a type is written somewhere
--   before: statements that have to run before the one that is being made, or nil where there is no place for them
--   root: all of what is being made for that statement. is_maybe: the part being made may not run
-- The mode of a call is "one" value, "all" as an array, "none", or "test": whether it holds.
local new_circles = require("annotated_lua.javascript.circles")
local names = require("annotated_lua.javascript.names")
local new_comments = require("annotated_lua.javascript.comments")
local new_plan = require("annotated_lua.javascript.plan")
local new_types = require("annotated_lua.javascript.types")
local nodes = require("annotated_lua.javascript.nodes")
local paths = require("annotated_lua.javascript.paths")
local refusals = require("annotated_lua.javascript.refusals")
local shapes = require("annotated_lua.javascript.shapes")
local tree = require("annotated_lua.javascript.tree")
local strip = tree.strip
local PARTS = {
	require("annotated_lua.javascript.known"), require("annotated_lua.javascript.stale"), require("annotated_lua.javascript.items"), require("annotated_lua.javascript.expressions"),
	require("annotated_lua.javascript.functions"), require("annotated_lua.javascript.statements"), require("annotated_lua.javascript.classes"),
}

local function sorted_keys(map)
	local list = {}
	for key in pairs(map) do
		list[#list + 1] = key
	end
	table.sort(list)
	return list
end

-- Names, and what they stand for. fixed names have to be known before anything is made, as types in comments have them.
local function add_names(c, imports, helpers)
	local facts, plan = c.facts, c.plan
	local taken = {}
	local function fixed(name)
		local binding = names.bind(c.module_scope, name)
		local base = names.is_free(binding.name) and binding.name or binding.name .. "_"
		local text, count = base, 1
		while taken[text] do
			count = count + 1
			text = base .. count
		end
		binding.js, taken[text] = text, true
		return binding
	end
	for _, statement in ipairs(facts.chunk.body) do
		for _, id in ipairs(statement.type == "Local" and statement.names or {}) do
			if facts.modules[id] then
				c.binding_of[id] = fixed(id.name)
				imports[#imports + 1] = { path = facts.modules[id], binding = c.binding_of[id], types = {} }
			elseif plan.classes[id] then
				c.binding_of[id] = fixed(plan.classes[id].exported)
			end
		end
	end
	c.writer = new_types(facts.path, function(other, name)
		local import
		for _, one in ipairs(imports) do
			import = one.path == other and one or import
		end
		if not import then
			import = { path = other, binding = fixed(paths.name(other)), types = {} }
			imports[#imports + 1] = import
		end
		import.types[name] = true
		return import.binding.js
	end)

	function c.name_of(binding, at)
		names.use(c.scope, binding)
		return { k = "name", binding = binding, at = at }
	end
	function c.bind(id, name)
		local binding = names.bind(c.scope, name or id.name)
		c.binding_of[id] = binding
		return binding
	end
	function c.helper(name)
		helpers[name] = helpers[name] or fixed(name)
		return c.name_of(helpers[name])
	end
end

-- What the file says of the types of its fields and methods, at the top of a function or behind them: is(M.f, ...)
local function add_stated(c)
	local source = c.facts.source
	local by_target = {}
	for _, node in ipairs(c.facts.chunk.body) do
		if node.type == "FunctionDecl" or node.type == "Assign" and #node.targets == 1 then
			by_target[tree.text(source, node.target or node.targets[1])] = node
			local func = node.func or #node.values == 1 and node.values[1]
			node.stated = func and c.facts.signed(func) or nil
		end
	end
	for _, node in ipairs(c.facts.chunk.body) do
		for _, statement in ipairs(node.type == "Annotation" and node.statements or {}) do
			local about, type = c.facts.says(statement)
			if about and about.type == "Index" and by_target[tree.text(source, about)] then
				by_target[tree.text(source, about)].stated = type
			end
		end
	end
end

-- Methods and constructors move into their class, with the comments before them.
local function take_comments_of_methods(c)
	local last = 1
	for _, node in ipairs(c.facts.chunk.body) do
		if c.plan.done[node] and not c.plan.interface_member_statements[node] and (node.type == "FunctionDecl" or node.type == "LocalFunction") then
			local groups
			node.lead, groups = c.comments.take_leading(last, node)
			for index = #groups, 1, -1 do
				table.insert(node.lead, 1, "")
				for at = #groups[index], 1, -1 do
					table.insert(node.lead, 1, groups[index][at])
				end
			end
			node.trail = c.comments.take_trailing(node)
			for _, class in pairs(c.plan.classes) do
				if class.maker and class.maker.node == node then
					class.maker.lead = node.lead
				end
			end
		end
		last = c.facts.source:find("\n", node.to, true) or node.to
	end
end

-- What a file gives that ends with `return function`, `return f(...)` or `return { ... }`. lead: the comments before it
local function add_value(c, made, lead)
	local value = c.plan.value
	local function add_function(name, func, comment, more)
		c.in_function(func, 0, function(params)
			local docs, done = c.docs_for(func, 0, comment, nil, c.needs_results(func))
			local body = c.function_body(func, 0)
			done()
			more.k, more.binding, more.params, more.body, more.docs, more.at = "function", name, params, body, docs, func.from
			more.lead, more.gap = not docs and comment or nil, true
			made[#made + 1] = more
		end)
	end
	if value.type == "Function" then
		local name = paths.name(c.facts.path):gsub("^.*__", "")
		add_function(names.bind(c.module_scope, name), value, lead, { is_exported = true, is_default = true })
		return
	elseif value.type == "Call" then
		made[#made + 1] = { k = "default", value = c.value_in(made, value), is_default = true, lead = lead, trail = c.trail_of_value,
			gap = true, at = value.from }
		return
	elseif #lead > 0 then
		made[#made + 1] = { k = "comment", lead = lead, gap = true }
	end
	local last = value.from
	for _, item in ipairs(value.items) do
		local comment = c.comments.take(last, item.from)
		last = item.to
		local name = item.key and strip(item.key).type == "String" and strip(item.key).value
		local id = c.id_of(item.value)
		if not name then
			c.refuse(item, "module_result")
		elseif c.plan.exported_interfaces[name] then
			-- Nothing is exported for it: who uses a member of it names the symbol.
		elseif id and c.binding_of[id] then
			names.use(c.module_scope, c.binding_of[id])
			c.exports[name] = c.binding_of[id]
		else
			c.exports[name] = names.bind(c.module_scope, name)
			if strip(item.value).type == "Function" then
				add_function(c.exports[name], strip(item.value), comment, { export = name })
			else
				local js = c.value_in(made, item.value, value.to)
				made[#made + 1] = { k = "declare", keyword = "const", target = c.exports[name], value = js, export = name, at = item.from,
					lead = comment }
			end
			comment = {}
		end
		if #comment > 0 then
			made[#made + 1] = { k = "comment", lead = comment }
		end
	end
end

-- `export` stands in front where the name is the same, the others are at the end.
local function add_exports(c, made)
	local is_exported, has_default = {}, false
	for _, node in ipairs(made) do
		has_default = has_default or node.is_default
		if node.export and (node.binding or node.target).js == node.export then
			node.is_exported = true
			is_exported[node.export] = true
		end
	end
	local tail = {}
	local function export(name, binding)
		if not is_exported[name] and binding and binding.js then
			is_exported[name] = true
			tail[#tail + 1] = binding.js == name and name or binding.js .. " as " .. name
		end
	end
	for name, binding in pairs(c.exports) do
		export(name, binding)
	end
	for name, one in pairs(c.plan.exports) do
		if one.kind == "same" and not c.plan.makers[name] and not c.plan.classes[one.id] then
			export(name, c.binding_of[one.id])
		end
	end
	for _, class in pairs(c.plan.classes) do
		export(class.exported, c.binding_of[class.id])
	end
	table.sort(tail)
	if #tail > 0 then
		made[#made + 1] = { k = "text", text = "export { " .. table.concat(tail, ", ") .. " };", gap = true }
	elseif not has_default and not next(is_exported) then
		-- A file that only has types is a module to TypeScript only if it exports something.
		made[#made + 1] = { k = "text", text = "export {};", gap = true }
	end
end

local add_known = require("annotated_lua.javascript.known")
return function(facts_of, path)
	local facts = facts_of(path)
	local problems, imports, helpers, plans = {}, {}, {}, {}
	local c = { facts = facts, problems = problems, ask = new_circles(), module_scope = names.scope(), binding_of = {}, exports = {},
		shifted = {}, counts = {}, chained = {}, named = {}, is_maybe = false }
	c.scope = c.module_scope
	function c.refuse(node, name, ...)
		local message, help = refusals[name](...)
		problems[#problems + 1] = { file = path, from = node.from, to = node.to, message = message, help = help }
		return nodes.UNDEFINED, 0
	end
	c.plan = new_plan(facts, c.refuse)
	function c.plan_of(other)
		plans[other] = plans[other] or new_plan(facts_of(other), function() end)
		return plans[other]
	end
	-- What is known in another file, for what its functions give.
	local others = { [path] = c }
	function c.proof_of(other)
		if not others[other] and facts_of(other) then
			others[other] = { facts = facts_of(other), proof_of = c.proof_of, ask = c.ask }
			add_known(others[other])
		end
		return others[other]
	end
	c.comments = new_comments(facts)
	add_names(c, imports, helpers)
	for _, add_part in ipairs(PARTS) do
		add_part(c)
	end
	add_stated(c)
	c.find_circles()

	local plan, body = c.plan, facts.chunk.body
	local top = {}
	local header = c.comments.take_header()
	top[1] = #header > 0 and { k = "comment", lead = header } or nil
	take_comments_of_methods(c)
	for _, node in ipairs(body) do
		for index, id in ipairs(node.type == "Local" and node.names or {}) do
			if not c.binding_of[id] and not c.is_nothing(id, node.values[index]) then
				c.bind(id)
			end
		end
		if node.type == "LocalFunction" and not plan.done[node] then
			c.bind(node.name)
		end
	end
	for _, name in ipairs(sorted_keys(plan.exports)) do
		if plan.exports[name].kind ~= "same" and not plan.makers[name] then
			c.exports[name] = names.bind(c.module_scope, name)
		end
	end

	c.current = { func = facts.chunk, count = 0 }
	local made = c.block(body, 1, #facts.source, true)
	-- c.block doesn't make the `return`.
	if plan.value then
		add_value(c, made, c.lead_of_value or {})
	end
	assert(not c.comments.left(), "a comment got lost")
	names.settle(c.module_scope)
	add_exports(c, made)

	local needs = {}
	table.sort(imports, function(a, b) return a.path < b.path end)
	for _, one in ipairs(imports) do
		local from = ' from "' .. paths.relative(path, one.path) .. '"'
		if one.binding.is_used then
			local other = c.plan_of(one.path)
			local is_default = other.value and other.value.type ~= "Table"
			top[#top + 1] = { k = "text", text = "import " .. (is_default and "" or "* as ") .. one.binding.js .. from .. ";" }
		elseif next(one.types) and c.named[one.binding.js] then
			top[#top + 1] = { k = "comment", docs = { "@import * as " .. one.binding.js .. from } }
		end
		needs[one.path] = { is_used = one.binding.is_used, types = one.types }
	end
	local used = {}
	for name, binding in pairs(helpers) do
		used[#used + 1] = binding.js == name and name or name .. " as " .. binding.js
	end
	table.sort(used)
	if #used > 0 then
		top[#top + 1] = { k = "text", text = "import { " .. table.concat(used, ", ") .. ' } from "' .. paths.relative(path, paths.HELPERS) .. '";' }
	end
	local before
	for _, one in ipairs(made) do
		-- Between large things there is an empty line.
		one.gap = not before and #top > 0 or one.gap or before and (before.k == "function" or before.k == "class" or before.is_type)
		top[#top + 1], before = one, one
	end

	local function is_exported_interface(other, name) return c.plan_of(other).exported_interfaces[name] ~= nil end
	return { statements = top, needs = needs, problems = problems, is_exported_interface = is_exported_interface }
end
