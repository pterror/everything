-- parameters_test.lua <seed> <programs> [show]: random types with parameters, values of them, and functions for any T that
-- take them apart, put them together, change them and hand them on as another type. Some of it is wrong. A program that is
-- accepted must run without a crash: at its end, all that it has is used as what its type says.
local outside = ...
local run = require("annotated_lua.tests.runner")(outside)
local move = require("annotated_lua.tests.at_the_top")(outside)
local seed, count = tonumber(outside.arguments[1]), tonumber(outside.arguments[2])

-- Types: { is = "Number" | "String" | "Animal" | "Dog" | "Letter" (name) | "List" (of) | "Optional" (of)
-- | "Function" (params, result?) | "Apply" (constructor, args) }
-- constructor: { name, params: names, fields: { name, type, is_method? }[], cases?: { name, type }[] or func?: a type }
local PLAIN = { { is = "Number" }, { is = "String" }, { is = "Animal" }, { is = "Dog" }, { is = "Dog" } }
local MOST_VALUES = 40

local function program(random)
	local lines, constructors, made = {}, {}, 0
	local function line(text)
		lines[#lines + 1] = text
	end
	local function pick(list)
		return list[random(#list)]
	end
	local function new_name(prefix)
		made = made + 1
		return prefix .. made
	end
	-- Rarely something else than what is right.
	local function is_wrong()
		return random(40) == 1
	end

	local function substitute(type, given)
		if type.is == "Letter" then
			return given[type.name] or type
		elseif type.of then
			local of = substitute(type.of, given)
			return type.is == "Optional" and of.is == "Optional" and of or { is = type.is, of = of }
		elseif type.is == "Function" then
			local params = {}
			for index, param in ipairs(type.params) do
				params[index] = substitute(param, given)
			end
			return { is = "Function", params = params, result = type.result and substitute(type.result, given) }
		elseif type.is == "Apply" then
			local args = {}
			for index, arg in ipairs(type.args) do
				args[index] = substitute(arg, given)
			end
			return { is = "Apply", constructor = type.constructor, args = args }
		end
		return type
	end
	local function given_by(type)
		local given = {}
		for index, name in ipairs(type.constructor.params) do
			given[name] = type.args[index]
		end
		return given
	end
	local function text_of(type)
		if type.is == "Letter" then
			return type.name
		elseif type.of then
			return type.is .. "(" .. text_of(type.of) .. ")"
		elseif type.is == "Function" or type.is == "Apply" then
			local texts = {}
			for index, one in ipairs(type.params or type.args) do
				texts[index] = text_of(one)
			end
			texts = table.concat(texts, ", ")
			return type.is == "Apply" and type.constructor.name .. "(" .. texts .. ")"
				or "Function({ " .. texts .. " }, { " .. (type.result and text_of(type.result) or "") .. " })"
		end
		return type.is
	end

	-- letters: names that can be used
	local function random_type(letters, depth)
		local way = random(depth > 0 and 12 or 5)
		if way <= 3 and #letters > 0 then
			return { is = "Letter", name = pick(letters) }
		elseif way <= 5 then
			return pick(PLAIN)
		elseif way == 6 then
			return { is = "List", of = random_type(letters, depth - 1) }
		elseif way == 7 then
			local of = random_type(letters, depth - 1)
			return of.is == "Optional" and of or { is = "Optional", of = of }
		elseif way == 8 then
			return { is = "Function", params = {}, result = random_type(letters, depth - 1) }
		elseif way == 9 then
			return { is = "Function", params = { random_type(letters, depth - 1) } }
		elseif #constructors > 0 then
			local constructor, args = pick(constructors), {}
			for index in ipairs(constructor.params) do
				args[index] = random_type(letters, depth - 1)
			end
			return { is = "Apply", constructor = constructor, args = args }
		end
		return pick(PLAIN)
	end

	local function declare()
		local constructor = { name = "C" .. #constructors + 1 .. "x", params = random(3) == 1 and { "T", "U" } or { "T" }, fields = {} }
		local names = {}
		for index, name in ipairs(constructor.params) do
			names[index] = { is = "Letter", name = name }
		end
		local texts, way = {}, random(8)
		local head = "--: function " .. constructor.name .. "(" .. table.concat(constructor.params, ", ") .. ") return "
		if way == 1 then
			constructor.func = { is = "Function", params = { random_type(constructor.params, 1) }, result = random(2) == 1
				and random_type(constructor.params, 1) or nil }
			line(head .. text_of(constructor.func) .. " end")
		elseif way == 2 then
			constructor.cases = { { name = "a", type = random_type(constructor.params, 1) }, { name = "b", type = random_type(constructor.params, 1) } }
			line(head .. ("OneOf({ is = \"a\", a = %s }, { is = \"b\", b = %s }) end"):format(text_of(constructor.cases[1].type),
				text_of(constructor.cases[2].type)))
		else
			local parent = random(3) == 1 and #constructors > 0 and pick(constructors)
			parent = parent and parent.fields[1] and not parent.is_class and parent or nil
			local args = {}
			for index in ipairs(parent and parent.params or {}) do
				args[index] = random(2) == 1 and pick(names) or random_type(constructor.params, 1)
			end
			local given = parent and given_by({ constructor = parent, args = args })
			for index, field in ipairs(parent and parent.fields or {}) do
				constructor.fields[index] = { name = field.name, type = is_wrong() and pick(PLAIN) or substitute(field.type, given) }
			end
			for _ = 1, random(2) do
				constructor.fields[#constructor.fields + 1] = { name = "f" .. #constructor.fields + 1 .. #constructors,
					type = random_type(constructor.params, 2) }
			end
			if random(4) == 1 then
				local own = random(3) == 1 and names[2] and { names[2], names[1] } or names
				constructor.fields[#constructor.fields + 1] = { name = "next" .. #constructors, type = { is = "Optional",
					of = { is = "Apply", constructor = constructor, args = own } } }
			end
			for index, field in ipairs(constructor.fields) do
				texts[index] = field.name .. " = " .. text_of(field.type)
			end
			line(head .. "{ " .. table.concat(texts, ", ") .. " } end")
			if parent then
				constructor.parent = { is = "Apply", constructor = parent, args = args }
				line(("--: extends(%s(%s), %s)"):format(constructor.name, table.concat(constructor.params, ", "), text_of(constructor.parent)))
			end
		end
		constructors[#constructors + 1] = constructor
	end

	-- What can be read of the locals, with its type. scope: { text, type }[]
	local function readable(scope)
		local list = {}
		local function add(text, type, depth)
			list[#list + 1] = { text = text, type = type }
			if depth == 0 or #list > 60 then
				return
			elseif type.is == "Function" and #type.params == 0 and type.result then
				add(text .. "()", type.result, depth - 1)
			elseif type.is == "Apply" then
				for _, field in ipairs(type.constructor.fields) do
					add(text .. "." .. field.name, substitute(field.type, given_by(type)), depth - 1)
				end
			end
		end
		for _, one in ipairs(scope) do
			add(one.text, one.type, 3)
		end
		return list
	end

	-- An expression of that type.
	local use
	local function value(type, scope, depth)
		if is_wrong() then
			-- Anything, or something that is nearly right: another use of the same type, or one that can be nil.
			local others, near = readable(scope), {}
			for _, one in ipairs(others) do
				local is_near = one.type.is == type.is and (type.is ~= "Apply" or one.type.constructor == type.constructor)
					or one.type.is == "Optional" and text_of(one.type.of) == text_of(type)
				near[#near + 1] = is_near and one or nil
			end
			others = #near > 0 and near or others
			if #others > 0 then
				return pick(others).text
			end
		end
		local same, wanted = {}, text_of(type)
		if #scope > 0 and (type.is == "Letter" or random(2) == 1) then
			for _, one in ipairs(readable(scope)) do
				same[#same + 1] = text_of(one.type) == wanted and one.text or nil
			end
		end
		if #same > 0 then
			return pick(same)
		elseif type.is == "Number" then
			return tostring(random(9))
		elseif type.is == "String" then
			return '"s"'
		elseif type.is == "Animal" then
			return '{ name = "Tom" }'
		elseif type.is == "Dog" then
			return '{ name = "Rex", age = 3 }'
		elseif type.is == "List" then
			return depth <= 0 and "{}" or "{ " .. value(type.of, scope, depth - 1) .. " }"
		elseif type.is == "Optional" then
			return (depth <= 0 or random(3) == 1) and "nil" or value(type.of, scope, depth - 1)
		elseif type.is == "Function" then
			local params, inner, body = {}, { unpack(scope) }, {}
			for index, param in ipairs(type.params) do
				params[index] = new_name("p")
				inner[#inner + 1] = { text = params[index], type = param }
				if random(2) == 1 then
					body[#body + 1] = use(params[index], param, inner, 1)
				end
			end
			return "function(" .. table.concat(params, ", ") .. ") " .. table.concat(body, " ")
				.. (type.result and " return " .. value(type.result, inner, depth - 1) or "") .. " end"
		elseif type.is == "Letter" then
			return "nil"
		end
		local constructor, given = type.constructor, given_by(type)
		if constructor.func then
			return value(substitute(constructor.func, given), scope, depth)
		elseif constructor.cases then
			local case = pick(constructor.cases)
			return ('{ is = "%s", %s = %s }'):format(case.name, case.name, value(substitute(case.type, given), scope, depth - 1))
		end
		local items = {}
		for index, field in ipairs(constructor.fields) do
			items[index] = field.name .. " = " .. value(substitute(field.type, given), scope, depth - 1)
		end
		return "{ " .. table.concat(items, ", ") .. " }"
	end

	-- A statement that crashes if it isn't of that type.
	function use(text, type, scope, depth)
		if type.is == "Number" then
			return "local _ = " .. text .. " + 1"
		elseif type.is == "String" then
			return "local _ = " .. text .. ":upper()"
		elseif type.is == "Animal" or type.is == "Dog" then
			return "local _ = " .. text .. (type.is == "Dog" and ".age + 1" or ".name:upper()")
		elseif type.is == "Letter" or depth <= 0 then
			return ""
		end
		local name = new_name("u")
		if type.is == "List" then
			return ("for _, %s in ipairs(%s) do %s end"):format(name, text, use(name, type.of, scope, depth - 1))
		end
		local head = "do local " .. name .. " = " .. text .. " "
		if type.is == "Optional" then
			return head .. "if " .. name .. " ~= nil then " .. use(name, type.of, scope, depth) .. " end end"
		elseif type.is == "Function" then
			local args = {}
			for index, param in ipairs(type.params) do
				args[index] = value(param, scope, 1)
			end
			local call = name .. "(" .. table.concat(args, ", ") .. ")"
			return head .. (type.result and "local " .. name .. "r = " .. call .. " " .. use(name .. "r", type.result, scope, depth - 1)
				or call) .. " end"
		end
		local constructor, given = type.constructor, given_by(type)
		if constructor.func then
			return use(text, substitute(constructor.func, given), scope, depth)
		elseif constructor.cases then
			local a, b = constructor.cases[1], constructor.cases[2]
			return head .. ('if %s.is == "a" then %s else %s end end'):format(name, use(name .. ".a", substitute(a.type, given), scope, depth - 1),
				use(name .. ".b", substitute(b.type, given), scope, depth - 1))
		end
		local parts = {}
		for index, field in ipairs(constructor.fields) do
			parts[index] = use(name .. "." .. field.name, substitute(field.type, given), scope, depth - 1)
		end
		return head .. table.concat(parts, " ") .. " end"
	end

	-- A type that this one may be used as, or nearly.
	local function other_type(type)
		if type.is == "Dog" or type.is == "Animal" then
			return { is = random(4) == 1 and "Dog" or "Animal" }
		elseif type.is == "Apply" and type.constructor.parent and random(2) == 1 then
			return other_type(substitute(type.constructor.parent, given_by(type)))
		elseif type.is == "Apply" then
			local args = {}
			for index, arg in ipairs(type.args) do
				args[index] = other_type(arg)
			end
			return { is = "Apply", constructor = type.constructor, args = args }
		elseif type.of and random(2) == 1 then
			return { is = type.is, of = other_type(type.of) }
		end
		return type
	end

	line("--: Animal = { name = String }")
	line("--: Dog = { name = String, age = Number }")
	line("--: extends(Dog, Animal)")
	for _ = 1, 1 + random(3) do
		declare()
	end
	local globals, functions = {}, {}
	local function change(of, indent, scope)
		for _, field in ipairs(of.type.is == "Apply" and of.type.constructor.fields or {}) do
			if random(2) == 1 then
				line(indent .. of.text .. "." .. field.name .. " = " .. value(substitute(field.type, given_by(of.type)), scope, 1))
			end
		end
	end
	local pieces = {
		function()
			local name, type = new_name("v"), random_type({}, 2)
			if type.is == "Letter" or #globals > MOST_VALUES then
				return
			end
			line(("local %s = %s --: is(%s, %s)"):format(name, value(type, globals, 2), name, text_of(type)))
			globals[#globals + 1] = { text = name, type = type }
		end,
		-- Uses it as another type.
		function()
			local of = #globals > 0 and pick(globals)
			if of then
				local name, type = new_name("take"), other_type(of.type)
				line(("local function %s(x) --: is(x, %s)"):format(name, text_of(type)))
				change({ text = "x", type = type }, "\t", { { text = "x", type = type } })
				line("\t" .. use("x", type, { { text = "x", type = type } }, 3))
				line("end")
				line(name .. "(" .. of.text .. ")")
			end
		end,
		-- A function for any T.
		function()
			local letters = random(2) == 1 and { "T", "U" } or { "T" }
			local func = { name = new_name("any"), params = {}, result = random_type(letters, 2) }
			local scope, names, types = {}, {}, {}
			for index = 1, random(4) do
				func.params[index] = random_type(letters, 2)
				names[index], types[index] = "a" .. index, text_of(func.params[index])
				scope[index] = { text = names[index], type = func.params[index] }
			end
			local start = #lines + 1
			line("local function " .. func.name .. "(" .. table.concat(names, ", ") .. ")")
			for index, name in ipairs(names) do
				line(("\t--: is(%s, %s)"):format(name, types[index]))
			end
			line("\t--: returns(" .. text_of(func.result) .. ")")
			for _, one in ipairs(scope) do
				if random(3) == 1 then
					change(one, "\t", scope)
				end
				if random(3) == 1 then
					line("\t" .. use(one.text, one.type, scope, 2))
				end
			end
			local result = value(func.result, scope, 2)
			if result == "nil" and func.result.is == "Letter" then
				-- There is none.
				for index = #lines, start, -1 do
					lines[index] = nil
				end
				return
			end
			line("\tlocal result = " .. result .. " --: is(result, " .. text_of(func.result) .. ")")
			line("\treturn result")
			line("end")
			functions[#functions + 1] = func
		end,
		function()
			local func = #functions > 0 and pick(functions)
			if func then
				local given, args, name = { T = random_type({}, 1), U = random_type({}, 1) }, {}, new_name("v")
				for index, param in ipairs(func.params) do
					args[index] = value(substitute(param, given), globals, 2)
				end
				line(("local %s = %s(%s)"):format(name, func.name, table.concat(args, ", ")))
				globals[#globals + 1] = { text = name, type = substitute(func.result, given) }
			end
		end,
		function()
			if #globals > 0 then
				change(pick(globals), "", globals)
			end
		end,
		-- Keeps what a function for any T made, and gives back what it had before.
		function()
			local func = #functions > 0 and pick(functions)
			if func and #func.params == 1 then
				local kept, name, args = new_name("kept"), new_name("keep"), {}
				line("local " .. kept .. " = nil")
				line(("local function %s(x) local old = %s %s = %s(x) return old or %s end"):format(name, kept, kept, func.name, kept))
				local given = { T = random_type({}, 1), U = random_type({}, 1) }
				local other = random(3) == 1 and { T = random_type({}, 1), U = given.U } or given
				for index, one in ipairs({ other, given }) do
					args[index] = value(substitute(func.params[1], one), globals, 2)
				end
				local result = new_name("v")
				line(name .. "(" .. args[1] .. ")")
				line(("local %s = %s(%s)"):format(result, name, args[2]))
				globals[#globals + 1] = { text = result, type = substitute(func.result, given) }
			end
		end,
	}
	pieces[1]()
	for _ = 1, 2 + random(6) do
		pick(pieces)()
	end
	for _, one in ipairs(globals) do
		line(use(one.text, one.type, {}, 4))
	end
	return table.concat(lines, "\n") .. "\nreturn 1"
end

-- What each does with its parameter: "out" can be used as one of a parent, "in" the other way around, "both" as neither.
-- They can use each other.
local WAYS = {
	{ "Reader(T) return { get = Method({}, { T }) }", "out" },
	{ "Sink(T) return { put = Method({ T }, {}) }", "in" },
	{ "Cell(T) return { get = Method({}, { T }), put = Method({ T }, {}) }", "both" },
	{ "Box(T) return { value = T }", "both" },
	{ "Read(T) return { inner = Method({}, { Reader(T) }) }", "out" },
	{ "Source(T) return { inner = Method({}, { Sink(T) }) }", "in" },
	{ "Take(T) return { inner = Method({ Reader(T) }, {}) }", "in" },
	{ "Flip(T) return { inner = Method({ Sink(T) }, {}) }", "out" },
	{ "Holds(T) return { inner = Method({}, { Box(T) }) }", "both" },
	{ "Call(T) return Function({ Sink(T) }, {})", "out" },
	{ "Later(T) return { inner = Method({ Call(T) }, {}) }", "in" },
	{ "Maybe(T) return { inner = Method({}, { Optional(Reader(T)) }) }", "out" },
	{ "Many(T) return { inner = Method({}, { List(T) }) }", "both" },
	{ "Loop(T) return { value = Method({}, { T }), rest = Method({}, { Optional(Loop(T)) }) }", "out" },
	{ "Turn(T) return { next = Method({ Turn(T) }, {}), value = Method({}, { T }) }", "both" },
	{ "Ways(T) return OneOf({ k = \"a\", of = Method({}, { T }) }, { k = \"b\" })", "out" },
	{ "Mark(T) return { n = Number }", "out" },
	{ "Marked(T) return { mark = Method({ Mark(T) }, {}) }", "in" },
	{ "Handed(T) return { next = Method({}, { Handed(T) }) }", "out" },
}

local failures, accepted = 0, 0
local declared = "--: Animal = { name = String }\n--: Dog = { name = String, age = Number }\n--: extends(Dog, Animal)\n"
for _, way in ipairs(WAYS) do
	declared = declared .. "--: function " .. way[1] .. " end\n"
end
for _, way in ipairs(WAYS) do
	local name = way[1]:match("^%a+")
	for _, from in ipairs({ "Dog", "Animal" }) do
		local to = from == "Dog" and "Animal" or "Dog"
		local source = declared .. ("local function f(x)\n\t--: is(x, %s(%s))\n\t--: returns(%s(%s))\n\treturn x\nend\nreturn f"):format(name,
			from, name, to)
		local outcome = run({ main = source })
		if outcome.broken or (#outcome.errors == 0) ~= (way[2] == (from == "Dog" and "out" or "in")) then
			failures = failures + 1
			outside.print(("%s(%s) as %s(%s): %s"):format(name, from, name, to, outcome.broken or outcome.text))
		end
	end
end

for index = 0, count - 1 do
	local source = move(program(outside.random(seed + index)))
	local outcome = run({ main = source })
	if outside.arguments[3] == "show" then
		outside.print(source .. "\n-- " .. (outcome.errors[1] and outcome.text or "accepted") .. "\n")
	end
	local is_accepted, is_failure = require("annotated_lua.tests.random_program_outcome_counting")(outside, outcome, seed + index, source)
	accepted, failures = accepted + is_accepted, failures + is_failure
end
outside.print(("%d programs with parameters, %d accepted, %d failures"):format(count, accepted, failures))
return failures == 0
