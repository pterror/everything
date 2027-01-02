-- Calls and fields of what the browser or another program has, which the files in provided.lua give types to; lua/web/browser.lua says how it's used.
--
-- browser(c) adds to c, the state of lower.lua:
--   browser_call(call, args, mode) -> what is made of it, or nil if it isn't one of the browser. args(): its arguments in JavaScript
--   browser_field(index) -> the same for a field that is read
local nodes = require("annotated_lua.javascript.nodes")
local provided = require("annotated_lua.javascript.provided")
local null_parameter_positions = require("annotated_lua.javascript.typescript_browser_types").null_parameter_positions
local shapes = require("annotated_lua.javascript.shapes")
local tree = require("annotated_lua.javascript.tree")
local strip = tree.strip

-- on: of Node's emitters. No type of what browsers have has a field of that name.
local METHODS = { listen = "addEventListener", unlisten = "removeEventListener", on = "on" }

return function(c)
	-- The browser's type of what is at the node, or nil.
	local function find_browser_type(node)
		local list = shapes.members(c.type_of(node))
		for _, one in ipairs(list) do
			if provided[(one.bound or one).file] then return one.bound or one end
		end
		return nil
	end
	local function is_browser(node)
		return find_browser_type(node) ~= nil
	end
	-- The object and the name of a field that is written with a dot.
	local function parts_of(node)
		node = strip(node)
		if node.type ~= "Index" or node.safe or strip(node.key).type ~= "String" then return nil end
		return strip(node.object), strip(node.key).value
	end
	-- null is nil, for `x === undefined` and `??` to mean the same.
	local function without_null(js, node)
		if not c.kinds_of(node)["nil"] then return js end
		return { k = "logical", op = "??", left = js, right = nodes.UNDEFINED, at = node.from }
	end

	function c.browser_call(node, args, mode)
		local object, name = parts_of(node.callee or node)
		if node.type ~= "Call" or not object or not is_browser(object) then return nil end
		local target, method = parts_of(object)
		if target and METHODS[method] and is_browser(target) then
			local list = args()
			table.insert(list, 1, { k = "string", value = name })
			return { k = "call", f = nodes.field(c.value(target), METHODS[method]), args = list, at = node.from }
		elseif name == "new" then
			return { k = "new", f = c.value(object), args = args(), at = node.from }
		elseif name == "of" then
			local list = args()
			list[#list + 1] = c.value(object)
			return { k = "call", f = c.helper("instance"), args = list, at = node.from }
		elseif name == "put" then
			local list = args()
			table.insert(list, 1, c.value(object))
			return { k = "call", f = c.helper("put"), args = list, at = node.from }
		end
		local list = args()
		local positions = null_parameter_positions[(find_browser_type(object).name or "") .. "." .. name]
		for _, position in ipairs(positions or {}) do
			local given, argument = node.args[position], list[position]
			if given and argument and c.kinds_of(given)["nil"] then
				-- Of without_null: what the browser gave goes back as it is. TypeScript rejects "?? undefined ?? null".
				if argument.k == "logical" and argument.op == "??" and argument.right == nodes.UNDEFINED then argument = argument.left end
				list[position] = argument.k == "undefined" and nodes.NULL or { k = "logical", op = "??", left = argument, right = nodes.NULL, at = given.from }
			end
		end
		local js = { k = "call", f = nodes.field(c.value(object), name), args = list, at = node.from }
		return (mode == "none" or c.result_count(node) == 0) and js or without_null(js, node)
	end

	-- Testing whether a browser object has a function loses no object, unlike using the function as a value.
	function c.browser_function_presence_test(node)
		local object, name = parts_of(node)
		if not object or not is_browser(object) or not c.kinds_of(node)["function"] or name == "new" or name == "of" or name == "put" or METHODS[name] then return nil end
		return nodes.field(c.value(object), name, node.from)
	end

	function c.browser_field(node)
		local object, name = parts_of(node)
		if not object or not is_browser(object) then return nil end
		local kinds = c.kinds_of(node)
		if kinds["function"] or name == "new" or name == "of" or name == "put" or METHODS[name] then return c.refuse(node, "browser_function", name) end
		return without_null(nodes.field(c.value(object), name, node.from), node)
	end
end
