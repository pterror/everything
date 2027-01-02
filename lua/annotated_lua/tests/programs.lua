-- Random programs for the type checker: most are right, and some are made wrong on purpose or by carelessness.
--
-- programs(random) -> generate(wildness, with_faults?) -> sources, used, faults
--   random: like math.random. wildness: how often, from 0 to 1, something is put where another type is wanted, or a
--   test that is needed is left out
--   sources: { [name] = source }, for both.lua; used: { [feature] = true }, which constructs are in it
--   faults: { name, marker, text, feature, of? }[]. of: the variable that the fault is about. marker: a line of the source `name` that is a comment. With `text` in
--     its place, the program has to be refused, whatever else is in it
-- What the main file returns shows all that the program did: a log, and variables of all types.
-- Loops and recursion are bounded. What `pairs` runs doesn't depend on the order.

local function record(list, item)
	list[#list + 1] = item
	return item
end

-- pairs() in an order that is the same each time, as programs have to be for a seed.
local function by_name(map)
	local names, index = {}, 0
	for name in pairs(map) do
		names[#names + 1] = name
	end
	table.sort(names)
	return function()
		index = index + 1
		return names[index], map[names[index]]
	end
end

return function(random)
	local wildness, used, counter, sources, files, faults
	local N, S, B = { k = "Number" }, { k = "String" }, { k = "Boolean" }

	local function chance(share)
		return random() < share
	end
	local function pick(list)
		return list[random(#list)]
	end
	local function use(feature)
		used[feature] = true
	end
	local function fresh(prefix)
		counter = counter + 1
		return prefix .. counter
	end

	-- Types -------------------------------------------------------------------------------------------------------

	local function O(of)
		return of.k == "Optional" and of or { k = "Optional", of = of }
	end
	local function M(key, value)
		return { k = "Map", key = key, value = value }
	end
	local function F(params, results)
		return { k = "Function", params = params, results = results }
	end

	local function same(a, b)
		if a == b then
			return true
		elseif a.k ~= b.k or a.name then
			return false
		elseif a.k == "Optional" then
			return same(a.of, b.of)
		elseif a.k == "Map" then
			return same(a.key, b.key) and same(a.value, b.value)
		elseif a.k == "Function" then
			if #a.params ~= #b.params or #a.results ~= #b.results then
				return false
			end
			for index in ipairs(a.params) do
				if not same(a.params[index], b.params[index]) then
					return false
				end
			end
			for index in ipairs(a.results) do
				if not same(a.results[index], b.results[index]) then
					return false
				end
			end
		end
		return true
	end

	local file

	local function text(shown)
		if shown.name then
			return shown.file and shown.file ~= file and shown.file.name .. "." .. shown.name or shown.name
		elseif shown.k == "Optional" then
			return "Optional(" .. text(shown.of) .. ")"
		elseif shown.k == "Map" then
			if shown.key == N and chance(0.7) then
				return "List(" .. text(shown.value) .. ")"
			end
			return "Map(" .. text(shown.key) .. ", " .. text(shown.value) .. ")"
		elseif shown.k == "Function" then
			local function list(types)
				local texts = {}
				for index, item in ipairs(types) do
					texts[index] = text(item)
				end
				return "{ " .. table.concat(texts, ", ") .. " }"
			end
			return "Function(" .. list(shown.params) .. ", " .. list(shown.results) .. ")"
		end
		return shown.k
	end
	-- A name and an annotation for each parameter type, and the parameters in the scope of the function's body.
	local function declare_generated_function_parameters(params, body_scope)
		local names, notes = {}, {}
		for index, param in ipairs(params) do
			names[index] = fresh("p")
			notes[index] = "is(" .. names[index] .. ", " .. text(param) .. ")"
			record(body_scope, { name = names[index], type = param, let = true })
		end
		return names, notes
	end

	-- The declared types that this file can name.
	local function named_types()
		local list = {}
		for _, one in ipairs(file.types) do
			list[#list + 1] = one
		end
		for _, other in ipairs(file.required) do
			for _, one in ipairs(other.types) do
				if one.k ~= "Table" then
					list[#list + 1] = one
				end
			end
		end
		return list
	end

	local function random_type(depth, plain)
		local choice = random(12)
		if not plain and chance(0.25) then
			return O(random_type(depth, true))
		elseif choice <= 3 or depth <= 0 and choice <= 6 then
			return N
		elseif choice <= 5 then
			return S
		elseif choice == 6 or depth <= 0 then
			return B
		elseif choice <= 8 then
			return M(chance(0.7) and N or S, random_type(depth - 1, true))
		elseif choice == 9 then
			local params, results = {}, {}
			for index = 1, random(0, 2) do
				params[index] = random_type(depth - 1)
			end
			for index = 1, random(0, 2) do
				results[index] = random_type(depth - 1)
			end
			return F(params, results)
		end
		local declared = named_types()
		return #declared > 0 and pick(declared) or N
	end

	-- Expressions -------------------------------------------------------------------------------------------------

	-- ctx: { scope, results?, loops, depth, recursion? }. scope: { name, type, fixed? }[], the last with a name counts.
	local expression, block, statements, literal

	local function visible(ctx)
		local seen, list = {}, {}
		for index = #ctx.scope, 1, -1 do
			local var = ctx.scope[index]
			if not seen[var.name] then
				seen[var.name] = true
				list[#list + 1] = var
			end
		end
		return list
	end

	local function goes_to(from, to)
		if same(from, to) then
			return true
		elseif to.k == "Optional" then
			return goes_to(from, to.of) or from.k == "Optional" and goes_to(from.of, to.of)
		elseif to.k == "OneOf" and from.k == "Record" then
			for _, case in ipairs(to.cases) do
				if case == from then
					return true
				end
			end
		end
		if to.k == "OneOf" and from.k == "OneOf" then
			for _, case in ipairs(from.cases) do
				if not goes_to(case, to) then
					return false
				end
			end
			return true
		end
		while from.parent do
			from = from.parent
			if from == to then
				return true
			end
		end
		return false
	end

	local function vars_of(ctx, wanted, exactly)
		local list = {}
		for _, var in ipairs(visible(ctx)) do
			if exactly and same(var.type, wanted) or not exactly and goes_to(var.type, wanted) then
				list[#list + 1] = var
			end
		end
		return list
	end

	local function arguments(ctx, params, depth)
		local args = {}
		for index, param in ipairs(params) do
			args[index] = expression(ctx, param, depth - 1, true)
		end
		if #params > 0 and params[#params].k == "Optional" and chance(0.3) then
			args[#args] = nil
			use("argument left out")
		end
		return "(" .. table.concat(args, ", ") .. ")"
	end

	-- Ways to get a value of a type out of the variables: { text, type }[].
	local function reachable(ctx, depth)
		local list = {}
		for _, var in ipairs(visible(ctx)) do
			local one = var.type
			local safe = one.k == "Optional"
			local inner = safe and one.of or one
			local dot = safe and "?." or "."
			if inner.k == "Record" or inner.k == "Class" then
				local owner = inner
				while owner do
					for _, field in ipairs(owner.fields) do
						list[#list + 1] = { text = var.name .. dot .. field.name, type = safe and O(field.type) or field.type,
							feature = safe and "?.field" or "field" }
					end
					for _, method in ipairs(owner.methods or {}) do
						if #method.type.results > 0 then
							list[#list + 1] = { type = safe and O(method.type.results[1]) or method.type.results[1], feature = "method",
								results = not safe and method.type.results, safe_results = safe and method.type.results, make = function()
									return var.name .. (safe and "?.:" or ":") .. method.name .. arguments(ctx, method.type.params, depth)
								end }
						end
					end
					owner = owner.parent
				end
			elseif inner.k == "Map" then
				list[#list + 1] = { type = O(inner.value), feature = safe and "?.[key]" or "index", make = function()
					return var.name .. (safe and "?." or "") .. "[ " .. expression(ctx, inner.key, depth - 1) .. "]"
				end }
			elseif inner.k == "Function" and #inner.results > 0 and not (ctx.pure or var.recursive) then
				list[#list + 1] = { type = safe and O(inner.results[1]) or inner.results[1], feature = safe and "?.()" or "call",
					results = not safe and inner.results, safe_results = safe and inner.results, make = function()
						return var.name .. (safe and "?." or "") .. arguments(ctx, inner.params, depth)
					end }
			elseif inner.k == "Table" and not safe then
				for _, entry in ipairs(inner.entries) do
					if entry.type.k ~= "Function" then
						list[#list + 1] = { text = var.name .. "." .. entry.name, type = entry.type, feature = "entry" }
					elseif #entry.type.results > 0 and not ctx.pure then
						list[#list + 1] = { type = entry.type.results[1], feature = "call of an entry", results = entry.type.results,
							make = function()
								local params = entry.type.params
								if entry.method then
									return var.name .. ":" .. entry.name .. arguments(ctx, { unpack(params, 2) }, depth)
								end
								return var.name .. "." .. entry.name .. arguments(ctx, params, depth)
							end }
					end
				end
			end
		end
		if not ctx.pure then
			for _, func in ipairs(file.functions) do
				if #func.type.results > 0 and func.ready then
					list[#list + 1] = { type = func.type.results[1], feature = "call of a definition", results = func.type.results,
						make = function()
							return func.name .. arguments(ctx, func.type.params, depth)
						end }
				end
			end
		end
		return list
	end

	local function pure(ctx)
		return setmetatable({ pure = true }, { __index = ctx })
	end

	-- A function that makes a value where nothing says its type.
	local function maker(wanted)
		for _, made in ipairs(file.makers) do
			if same(made.type, wanted) then
				return made.name .. "()"
			end
		end
		local made = record(file.makers, { name = fresh("make"), type = wanted })
		local value = literal({ scope = {}, loops = 0, depth = 0, pure = true }, wanted, 1)
		local function has_class(one)
			return one.k == "Class" and one.file == file or one.of and has_class(one.of)
				or one.k == "Map" and (has_class(one.key) or has_class(one.value))
		end
		record(has_class(wanted) and file.late or file.prelude, "local function " .. made.name .. "()\nlocal made = " .. value .. " --: is(made, " .. text(wanted)
			.. ")\nreturn made\nend")
		return made.name .. "()"
	end

	local function function_text(ctx, wanted, depth)
		local params, inner = {}, { scope = { unpack(ctx.scope) }, loops = 0, depth = ctx.depth + 1, results = wanted.results,
			pure = ctx.pure, hinted = true, budget = depth - 1 }
		for index, param in ipairs(wanted.params) do
			params[index] = fresh("p")
			record(inner.scope, { name = params[index], type = param })
		end
		use("function expression")
		if #wanted.results == 1 and #params == 1 and chance(0.3) then
			use("->")
			return "(" .. params[1] .. " -> " .. expression(inner, wanted.results[1], depth - 1, true) .. ")"
		end
		return "function(" .. table.concat(params, ", ") .. ")\n" .. block(inner, depth > 0 and ctx.depth < 5 and random(0, 2) or 0, true) .. "end"
	end

	-- A value of the type from nothing. The place where it goes says the type.
	function literal(ctx, wanted, depth)
		if wanted.k == "Optional" then
			return chance(0.4) and "nil" or literal(ctx, wanted.of, depth)
		elseif wanted == N then
			return pick({ "0", "1", "2", "3", "7", "10", "0.5", "-1", "0x10", "100" })
		elseif wanted == S then
			return pick({ '""', '"a"', '"b"', '"key"', '"a,b"', '"10"', "'x y'", "[[long]]" })
		elseif wanted == B then
			return pick({ "true", "false" })
		elseif wanted.k == "Map" then
			local items = {}
			if wanted.key == N and chance(0.8) then
				use("list literal")
				for index = 1, random(0, 3) do
					items[index] = expression(ctx, wanted.value, depth - 1, true)
				end
			elseif wanted.key == N or chance(0.4) then
				use("computed key")
				local seen = {}
				for index = 1, random(0, 2) do
					local key = "[ " .. expression(ctx, wanted.key, depth - 1) .. "] = "
					if not seen[key] and (index == 1 or key:find("%a%w*%d") or chance(wildness)) then
						items[#items + 1] = key .. expression(ctx, wanted.value, depth - 1, true)
						seen[key] = true
					end
				end
			else
				use("map literal")
				local names = { "a", "b", "key", "x" }
				for index = 1, random(0, 2) do
					items[index] = table.remove(names, random(#names)) .. " = " .. expression(ctx, wanted.value, depth - 1, true)
				end
			end
			return "{ " .. table.concat(items, ", ") .. " }"
		elseif wanted.k == "Function" then
			return function_text(ctx, wanted, depth)
		elseif wanted.k == "Record" then
			local items = {}
			if wanted.tag then
				items[1] = 'type = "' .. wanted.tag .. '"'
			end
			local owner = wanted
			while owner do
				for _, field in ipairs(owner.fields) do
					if not (field.type.k == "Optional" and (depth <= 0 or chance(0.5))) then
						items[#items + 1] = field.name .. " = " .. expression(ctx, field.type, depth - 1, true)
					end
				end
				owner = owner.parent
			end
			if wildness > 0 and chance(wildness) and #items > 0 then
				table.remove(items, random(#items))
			end
			use("record literal")
			return "{ " .. table.concat(items, ", ") .. " }"
		elseif wanted.k == "OneOf" then
			use("case literal")
			return literal(ctx, pick(wanted.cases), depth)
		elseif wanted.k == "Class" then
			local args = {}
			for index, field in ipairs(wanted.arguments) do
				args[index] = expression(ctx, field.type, depth - 1, true)
			end
			use("instance")
			return (wanted.file ~= file and wanted.file.name .. "." or "") .. wanted.new .. "(" .. table.concat(args, ", ") .. ")"
		elseif wanted.k == "Table" then
			use("definition table as a value")
			return wanted.name
		end
		error("no literal for " .. tostring(wanted.k))
	end

	local function needs_type(wanted)
		if wanted.k == "Optional" then
			return needs_type(wanted.of)
		end
		return wanted.k == "Map" or wanted.k == "Record" or wanted.k == "OneOf" or wanted.k == "Function"
	end

	-- What tests can say, and what is known where they hold: { text, names = { [name] = type } }
	local function condition(ctx, depth)
		local candidates = {}
		for _, var in ipairs(visible(ctx)) do
			if var.type.k == "Optional" then
				candidates[#candidates + 1] = var
			elseif var.type.k == "OneOf" then
				candidates[#candidates + 1] = var
			end
		end
		if #candidates > 0 and chance(0.6) then
			local var = pick(candidates)
			if var.type.k == "OneOf" then
				local case = pick(var.type.cases)
				use("tag test")
				local rest = {}
				for _, other in ipairs(var.type.cases) do
					if other ~= case then
						rest[#rest + 1] = other
					end
				end
				return { text = var.name .. '.type == "' .. case.tag .. '"', yes = { [var.name] = case },
					no = { [var.name] = #rest == 1 and rest[1] or nil }, tag = true }
			end
			local narrowed = { [var.name] = var.type.of }
			local choice = random(5)
			if choice == 1 then
				use("== nil")
				return { text = var.name .. " == nil", yes = {}, no = narrowed }
			elseif choice == 2 then
				use("~= nil")
				return { text = var.name .. " ~= nil", yes = narrowed, no = {} }
			elseif choice == 3 then
				use("not")
				return { text = "not " .. var.name, yes = {}, no = var.type.of.k ~= "Boolean" and narrowed or narrowed }
			end
			use("truth test")
			return { text = var.name, yes = narrowed, no = {} }
		elseif depth > 0 and chance(0.3) then
			local left = condition(ctx, depth - 1)
			local joined = chance(0.5) and "and" or "or"
			use(joined .. " in a test")
			local inner = setmetatable({ scope = { unpack(ctx.scope) } }, { __index = ctx })
			for name, known in by_name(joined == "and" and left.yes or left.no) do
				record(inner.scope, { name = name, type = known })
			end
			local right = condition(inner, depth - 1)
			local both, none = {}, {}
			for name, known in by_name(joined == "and" and left.yes or left.no) do
				both[name] = known
			end
			for name, known in by_name(joined == "and" and right.yes or right.no) do
				both[name] = known
			end
			return { text = "(" .. left.text .. " " .. joined .. " " .. right.text .. ")", yes = joined == "and" and both or none,
				no = joined == "and" and none or both, tag = left.tag or right.tag }
		end
		return { text = expression(ctx, B, depth - 1), yes = {}, no = {} }
	end

	local function with(ctx, names, more)
		local scope = { unpack(ctx.scope) }
		for name, known in by_name(names) do
			record(scope, { name = name, type = known })
		end
		local inner = { scope = scope }
		for key, value in pairs(more or {}) do
			inner[key] = value
		end
		return setmetatable(inner, { __index = ctx })
	end

	local replacement = F({ S, O(S) }, { O(S) })
	replacement.results.exact = true
	local library = {
		Number = {
			{ "math.floor", N }, { "math.abs", N }, { "math.max", N, N }, { "math.min", N, N, N }, { "math.fmod", N, N },
			{ "string.len", S }, { "math.modf", N }, { "bit.band", N, N }, { "bit.bxor", N, N, N }, { "bit.bnot", N },
			{ "bit.lshift", N, N }, { "math.ceil", N }, { "math.pow", N, N }, { "math.log", N, N }, { "bit.tobit", N },
			{ "math.sqrt", N }, { "math.exp", N }, { "math.log10", N }, { "math.sin", N }, { "math.cos", N }, { "math.tan", N },
			{ "math.asin", N }, { "math.acos", N }, { "math.atan", N }, { "math.sinh", N }, { "math.cosh", N }, { "math.tanh", N },
			{ "math.deg", N }, { "math.rad", N }, { "math.atan2", N, N }, { "math.ldexp", N, N }, { "math.frexp", N },
			{ "bit.bor", N, N }, { "bit.arshift", N, N }, { "bit.rshift", N, N }, { "bit.rol", N, N }, { "bit.ror", N, N },
			{ "bit.bswap", N },
		},
		String = {
			{ "tostring", O(N) }, { "tostring", O(B) }, { "type", O(N) }, { "type", O(S) }, { "string.upper", S },
			{ "string.rep", S, N }, { "string.sub", S, N, O(N) }, { "string.reverse", S }, { "string.format", '"%s,%s"', O(N), O(S) },
			{ "table.concat", M(N, S), O(S) }, { "table.concat", M(N, N) }, { "bit.tohex", N }, { "string.lower", S },
			{ "string.char", "65", "66" }, { "string.gsub", S, '"%a"', '"<%0>"' }, { "string.gsub", S, '"(%a)(%d?)"', replacement },
			{ "string.gsub", S, '"%w"', M(S, S) }, { "string.format", '"%5.1f"', N },
		},
		Optional = {
			{ "tonumber", N, S }, { "string.byte", N, S, O(N) }, { "string.find", N, S, '"b"' }, { "string.match", S, S, '"%a+"' },
			{ "string.match", S, S, '"(%a)(%d*)"' }, { "table.remove", N, M(N, N) }, { "table.remove", S, M(N, S), O(N) },
			{ "next", S, M(S, N) }, { "tonumber", N, S, "16" }, { "string.find", N, S, '","', "1", "true" },
		},
	}

	local function library_call(ctx, entry, from, depth)
		local args = {}
		for index = from, #entry do
			local param = entry[index]
			args[#args + 1] = type(param) == "string" and param or expression(ctx, param, depth - 1,
				param.k ~= "Map" or entry[1] == "string.gsub")
		end
		use(entry[1])
		local as_method = entry[1]:match("^string%.(%w+)$")
		if as_method and chance(0.4) and args[1]:match("^%a[%w_]*$") then
			use("method of a String")
			return args[1] .. ":" .. as_method .. "(" .. table.concat(args, ", ", 2) .. ")"
		end
		return entry[1] .. "(" .. table.concat(args, ", ") .. ")"
	end

	-- hinted: the place says which type it wants
	function expression(ctx, wanted, depth, hinted)
		if wildness > 0 and chance(wildness) then
			use("wild")
			local choice = random(4)
			if choice <= 2 and wanted.k ~= "Optional" then
				wanted = O(wanted)
			elseif choice == 3 then
				wanted = random_type(1)
			end
		end
		if depth > 0 and chance(0.4) then
			local fitting = {}
			for _, way in ipairs(reachable(ctx, depth)) do
				if goes_to(way.type, wanted) then
					fitting[#fitting + 1] = way
				end
			end
			if #fitting > 0 then
				local way = pick(fitting)
				use(way.feature)
				local made = way.text or way.make()
				if way.results and #way.results > 1 then
					use("results cut to one")
					return "(" .. made .. ")"
				end
				return made
			end
		end
		local vars = vars_of(ctx, wanted)
		if #vars > 0 and chance(depth > 0 and 0.45 or 0.8) then
			return pick(vars).name
		end
		if depth > 0 and chance(0.15) and not (needs_type(wanted) and not hinted) then
			local choice = random(5)
			if choice == 1 then
				local test = condition(ctx, depth - 1)
				use("?:")
				return "(" .. test.text .. " ? " .. expression(with(ctx, test.yes), wanted, depth - 1, hinted) .. " : ("
					.. expression(with(ctx, test.no), wanted, depth - 1, hinted) .. "))"
			elseif choice == 2 then
				use("??")
				return "(" .. expression(ctx, O(wanted), depth - 1, hinted) .. " ?? " .. expression(ctx, wanted, depth - 1, hinted) .. ")"
			elseif choice == 3 then
				local test = condition(ctx, depth - 1)
				use("and or")
				return "(" .. test.text .. " and " .. expression(with(ctx, test.yes), wanted, depth - 1, hinted) .. " or "
					.. expression(with(ctx, wanted.k ~= "Optional" and wanted ~= B and test.no or {}), wanted, depth - 1, hinted) .. ")"
			elseif choice == 4 then
				use("or")
				return "(" .. expression(ctx, O(wanted), depth - 1, hinted) .. " or " .. expression(ctx, wanted, depth - 1, hinted) .. ")"
			elseif not ctx.pure then
				use("assert")
				local inner = expression(ctx, wanted.k == "Optional" and wanted.of or wanted, depth - 1, false)
				return chance(0.5) and "(assert(" .. inner .. "))" or "assert((" .. inner .. "))"
			end
		end
		if depth > 0 and chance(0.12) and not ctx.pure and file.generics and not (needs_type(wanted) and not hinted) then
			use("generic function")
			local one = wanted.k == "Optional" and wanted.of or wanted
			if not needs_type(one) then
				return pick({
					function() return "g_id(" .. expression(ctx, one, depth - 1) .. ")" end,
					function() return "g_pick(" .. expression(ctx, one, depth - 1) .. ", " .. expression(ctx, O(one), depth - 1) .. ")" end,
					function() return "(g_swap(" .. expression(ctx, N, depth - 1) .. ", " .. expression(ctx, one, depth - 1) .. "))" end,
					function() return "(g_first(" .. maker(M(N, one)) .. ") ?? " .. expression(ctx, one, depth - 1) .. ")" end,
				})()
			end
		end
		if depth > 0 and wanted == N and chance(0.6) then
			local choice = random(6)
			if choice == 1 then
				use("#")
				return "#" .. (chance(0.5) and "(" .. expression(ctx, S, depth - 1) .. ")"
					or "(" .. expression(ctx, M(N, random_type(0, true)), depth - 1) .. ")")
			elseif choice == 2 then
				use("unary -")
				if chance(0.3) then
					use("unary ~")
					return "~(" .. expression(ctx, N, depth - 1) .. ")"
				end
				return "-(" .. expression(ctx, N, depth - 1) .. ")"
			elseif choice == 3 then
				return library_call(ctx, pick(library.Number), 2, depth)
			end
			local op = pick({ "+", "-", "*", "/", "%", "+", "-", "&", "|", "~", "<<", ">>", "~>>", "^" })
			use(op)
			return "(" .. expression(ctx, N, depth - 1) .. " " .. op .. " " .. expression(ctx, N, depth - 1) .. ")"
		elseif depth > 0 and wanted == S and chance(0.6) then
			if chance(0.5) then
				use("..")
				return "(" .. expression(ctx, chance(0.7) and S or N, depth - 1) .. " .. " .. expression(ctx, chance(0.7) and S or N, depth - 1) .. ")"
			end
			local called = library_call(ctx, pick(library.String), 2, depth)
			return called:find("gsub", 1, true) and "(" .. called .. ")" or called
		elseif depth > 0 and wanted == B and chance(0.8) then
			local choice = random(5)
			if choice == 1 then
				use("not")
				return "not " .. expression(ctx, chance(0.5) and B or O(random_type(0, true)), depth - 1)
			elseif choice == 2 then
				local compared = random_type(0)
				use("==")
				return "(" .. expression(ctx, compared, depth - 1) .. pick({ " == ", " ~= " }) .. expression(ctx, compared, depth - 1) .. ")"
			elseif choice == 3 then
				use("<")
				local compared = chance(0.7) and N or S
				return "(" .. expression(ctx, compared, depth - 1) .. pick({ " < ", " <= ", " > ", " >= " })
					.. expression(ctx, compared, depth - 1) .. ")"
			elseif choice == 4 then
				local tables = {}
				for _, var in ipairs(visible(ctx)) do
					if var.type.k == "Record" or var.type.k == "Map" or var.type.k == "Class" then
						tables[#tables + 1] = var
					end
				end
				if #tables > 0 then
					local one = pick(tables)
					local others = vars_of(ctx, one.type)
					use("== of tables")
					return "(" .. one.name .. " == " .. pick(others).name .. ")"
				end
			end
			return "(" .. condition(ctx, depth - 1).text .. " and true or false)"
		elseif depth > 0 and wanted.k == "Optional" and chance(0.4) then
			local fitting = {}
			for _, entry in ipairs(library.Optional) do
				if same(entry[2], wanted.of) then
					fitting[#fitting + 1] = entry
				end
			end
			if #fitting > 0 and not ctx.pure then
				return "(" .. library_call(ctx, pick(fitting), 3, depth) .. ")"
			end
		end
		if needs_type(wanted) and not hinted then
			if wanted.k == "Optional" and chance(0.3) then
				return "nil"
			end
			return maker(wanted.k == "Optional" and wanted.of or wanted)
		end
		return literal(ctx, wanted, depth)
	end

	-- Statements --------------------------------------------------------------------------------------------------

	local function log(ctx, depth)
		return "log[#log + 1] = " .. expression(ctx, S, depth)
	end

	local function returned(ctx)
		if not ctx.results then
			return "return"
		end
		local values, last = {}, #ctx.results
		-- `return` with fewer values than results.
		while last > 0 and ctx.results[last].k == "Optional" and not ctx.results.exact and chance(0.3) do
			last = last - 1
			use("fewer results")
		end
		for index = 1, last do
			values[index] = expression(ctx, ctx.results[index], ctx.budget or 2, ctx.hinted)
			if index == last and values[index]:match("%)$") and not values[index]:match("^%(") then
				values[index] = "(" .. values[index] .. ")"
			end
		end
		for _, way in ipairs(#ctx.results > 0 and (ctx.budget or 1) > 0 and reachable(ctx, 1) or {}) do
			local fits = way.results and #way.results == #ctx.results and way.make and chance(0.3)
			for index, result in ipairs(fits and way.results or {}) do
				fits = fits and same(result, ctx.results[index])
			end
			if fits then
				use("results handed on")
				return "return " .. way.make()
			end
		end
		return "return " .. table.concat(values, ", ")
	end

	local function declare(ctx, name, known)
		return record(ctx.scope, { name = name, type = known, let = true })
	end

	-- Whether an assignment to a variable from here keeps its type without help.
	local function assignable(ctx, wanted)
		local list = {}
		for _, var in ipairs(visible(ctx)) do
			if var.let and (not wanted or same(var.type, wanted)) then
				list[#list + 1] = var
			end
		end
		return list
	end

	-- A place that can be assigned: its text and type.
	local function target(ctx, depth)
		local list = {}
		for _, var in ipairs(assignable(ctx)) do
			if not needs_type(var.type) then
				list[#list + 1] = { text = var.name, type = var.type, feature = "assignment" }
				list[#list + 1] = list[#list]
			end
		end
		for _, var in ipairs(visible(ctx)) do
			local safe = var.type.k == "Optional"
			local inner = safe and var.type.of or var.type
			if inner.k == "Record" or inner.k == "Class" then
				local owner = inner
				while owner do
					for _, field in ipairs(owner.fields) do
						list[#list + 1] = { text = var.name .. (safe and "?." or ".") .. field.name, type = field.type, safe = safe,
							feature = "field assigned" }
					end
					owner = owner.parent
				end
			elseif inner.k == "Map" then
				list[#list + 1] = { text = var.name .. (safe and "?." or "") .. "[ " .. expression(ctx, inner.key, depth) .. "]",
					type = O(inner.value), safe = safe, feature = "key assigned" }
			end
		end
		return #list > 0 and pick(list) or nil
	end

	local makers = {}

	function makers.declaration(ctx, depth)
		local known, name = random_type(2), fresh("v")
		if chance(0.2) then
			local other, second = random_type(1), fresh("v")
			local ways = {}
			for _, way in ipairs(reachable(ctx, depth)) do
				local results = way.results or way.safe_results
				if results and #results > 1 then
					ways[#ways + 1] = way
				end
			end
			if #ways > 0 and chance(0.6) then
				local way = pick(ways)
				use("several results")
				local line = "local " .. name .. ", " .. second .. " = " .. way.make()
				if way.safe_results and chance(0.5) then
					use("several results of ?.")
					local first = fresh("v")
					line = "local " .. first .. ", " .. name .. ", " .. second .. " = " .. expression(ctx, N, 1) .. ", " .. way.make()
					declare(ctx, first, N)
				end
				if way.safe_results then
					use("several results of ?.")
					declare(ctx, name, O(way.safe_results[1]))
					declare(ctx, second, O(way.safe_results[2]))
					return line
				end
				declare(ctx, name, way.results[1])
				declare(ctx, second, way.results[2])
				return line
			elseif chance(0.4) and not ctx.pure then
				use("captures")
				local line = "local " .. name .. ", " .. second .. " = " .. pick({ "string.match", "string.match" }) .. "("
					.. expression(ctx, S, depth - 1) .. ', "(%a)(%d?)")'
				declare(ctx, name, O(S))
				declare(ctx, second, O(S))
				return line
			end
			use("several locals")
			local line = "local " .. name .. ", " .. second .. " = " .. expression(ctx, known, depth) .. ", "
				.. expression(ctx, other, depth)
			if line:match("%)$") and other.k ~= "Optional" and false then
				line = line .. ""
			end
			line = line .. " --: is(" .. name .. ", " .. text(known) .. ") is(" .. second .. ", " .. text(other) .. ")"
			declare(ctx, name, known)
			declare(ctx, second, other)
			return line
		end
		local line
		if known.k == "Optional" and chance(0.3) then
			use("local without a value")
			line = "local " .. name
			-- One that is never assigned has no type, so no fault in its use can be noticed.
			if not faults and chance(0.3) then
				declare(ctx, name, known)
				return line
			end
		else
			line = (chance(0.1) and "const " or "local ") .. name .. " = " .. expression(ctx, known, depth, true)
		end
		if needs_type(known) or known.k == "Optional" or chance(0.2) then
			line = line .. " --: is(" .. name .. ", " .. text(known) .. ")"
		end
		declare(ctx, name, known).let = not line:match("^const")
		return line
	end

	function makers.assignment(ctx, depth)
		local place = target(ctx, depth - 1)
		if not place then
			return makers.declaration(ctx, depth)
		end
		use(place.feature)
		if not place.safe and chance(0.25) then
			local other = target(ctx, depth - 1)
			if other and not other.safe then
				use("several targets")
				local last = expression(ctx, other.type, depth)
				return place.text .. ", " .. other.text .. " = " .. expression(ctx, place.type, depth, not place.type.let) .. ", "
					.. (chance(0.5) and last or "(" .. last .. ")")
			end
		elseif place.type == N and chance(0.5) then
			use("op=")
			return place.text .. pick({ " += ", " -= ", " *= ", " %= " }) .. expression(ctx, N, depth)
		elseif place.type == S and chance(0.5) then
			use("..=")
			return place.text .. " ..= " .. expression(ctx, S, depth)
		end
		return place.text .. " = " .. expression(ctx, place.type, depth, place.feature ~= "assignment")
	end

	makers["if"] = function(ctx, depth)
		local test = condition(ctx, 2)
		if chance(0.3) and (ctx.results or ctx.loops > 0) then
			use("early end")
			local ending = ctx.loops > 0 and chance(0.7) and pick({ "break", "continue" }) or returned(with(ctx, test.yes))
			if ctx.pure and ending:match("^return") then
				ending = ctx.loops > 0 and "break" or "do end"
			end
			use(ending:match("^%a+"))
			for name, known in by_name(test.no) do
				record(ctx.scope, { name = name, type = known, let = true })
			end
			local line = "if " .. test.text .. " then " .. ending .. " end"
			if ending == "continue" then
				-- `continue` can't jump over a local of the same block.
				return line .. "\ndo\n" .. block(ctx, 1) .. "end"
			end
			return line
		end
		local made = "if " .. test.text .. " then\n" .. block(with(ctx, test.yes), random(2))
		local rest = with(ctx, test.no)
		if chance(0.2) then
			local second = condition(rest, 1)
			use("elseif")
			made = made .. "elseif " .. second.text .. " then\n" .. block(with(rest, second.yes), 1)
			rest = with(rest, second.no)
			test.tag = test.tag or second.tag
		end
		if chance(0.4) or test.tag and not chance(wildness) then
			made = made .. "else\n" .. block(rest, random(2))
		end
		return made .. "end"
	end

	makers["while"] = function(ctx, depth)
		local count = fresh("n")
		local test = condition(ctx, 1)
		local inner = with(ctx, test.yes, { loops = ctx.loops + 1 })
		record(inner.scope, { name = count, type = N })
		if chance(0.5) then
			use("while")
			return "local " .. count .. " = 0\nwhile " .. count .. " < " .. random(4) .. " and " .. test.text .. " do\n" .. count .. " += 1\n"
				.. block(inner, random(2)) .. "end"
		end
		use("repeat")
		inner = with(ctx, {}, { loops = ctx.loops + 1 })
		record(inner.scope, { name = count, type = N })
		local body = block(inner, random(2))
		return "local " .. count .. " = 0\nrepeat\n" .. count .. " += 1\n" .. body .. "until " .. count .. " > " .. random(3) .. " or "
			.. condition(chance(0.5) and inner or ctx, 1).text
	end

	makers["for"] = function(ctx, depth)
		local choice = random(6)
		local first, second = fresh("i"), fresh("x")
		local inner = with(ctx, {}, { loops = ctx.loops + 1 })
		if choice <= 2 then
			use("numeric for")
			record(inner.scope, { name = first, type = N, let = true })
			return "for " .. first .. " = " .. pick({ "1", "0", "3", "0.5" }) .. ", " .. pick({ "3", "2", "1", "#log % 4" })
				.. pick({ "", "", ", 1", ", -1", ", 0.5" }) .. " do\n" .. block(inner, random(2)) .. "end"
		elseif choice == 3 then
			use("ipairs")
			local value = random_type(1, true)
			record(inner.scope, { name = first, type = N, let = true })
			record(inner.scope, { name = second, type = value, let = true })
			return "for " .. first .. ", " .. second .. " in ipairs(" .. expression(ctx, M(N, value), depth) .. ") do\n"
				.. (chance(0.3) and "if " .. first .. " > 5 then break end\n" or "if " .. first .. " > 9 then break end\n")
				.. block(inner, random(2)) .. "end"
		elseif choice == 4 then
			use("pairs")
			local key, value = chance(0.5) and S or N, chance(0.5) and N or random_type(1, true)
			local sum = fresh("v")
			local line = "local " .. sum .. " = 0\nfor " .. first .. ", " .. second .. " in pairs(" .. expression(ctx, M(key, value), depth)
				.. ") do\n" .. sum .. " += " .. (value == N and "math.floor(" .. second .. ") % 7" or "1") .. "\nend"
			declare(ctx, sum, N)
			return line
		elseif choice == 5 then
			use("gmatch")
			local two = chance(0.5)
			record(inner.scope, { name = first, type = S, let = true })
			if two then
				record(inner.scope, { name = second, type = O(S), let = true })
			end
			return "for " .. first .. (two and ", " .. second or "") .. " in string.gmatch(" .. expression(ctx, S, depth) .. ", "
				.. (two and '"(%a)(%d?)"' or '"%a+"') .. ") do\nif #" .. first .. " > 20 then break end\n" .. block(inner, random(2)) .. "end"
		end
		use("for with a function")
		local count, step = fresh("n"), fresh("step")
		local value = random_type(0, true)
		record(inner.scope, { name = first, type = value, let = true })
		return "local " .. count .. " = 0\nlocal function " .. step .. "()\n" .. count .. " += 1\nif " .. count .. " > " .. random(3)
			.. " then return nil end\nreturn " .. (value == N and count or value == B and "false" or "(" .. expression(pure(ctx), value, 1) .. ")")
			.. "\nend\nfor " .. first .. " in " .. step .. " do\n" .. block(inner, random(2)) .. "end"
	end

	-- A function that captures what is around it and often assigns it.
	makers["function"] = function(ctx, depth)
		local params, results = {}, {}
		for index = 1, random(0, 2) do
			params[index] = random_type(1)
		end
		for index = 1, random(0, 2) do
			results[index] = random_type(1)
		end
		local name = fresh("f")
		local inner = { scope = { unpack(ctx.scope) }, loops = 0, depth = ctx.depth + 1, results = results }
		local names, notes = declare_generated_function_parameters(params, inner.scope)
		use("local function")
		local written = #results > 0 and chance(0.7)
		inner.hinted = written
		local body = ""
		if chance(0.5) then
			local vars = assignable(ctx)
			local simple = {}
			for _, var in ipairs(vars) do
				if not needs_type(var.type) then
					simple[#simple + 1] = var
				end
			end
			if #simple > 0 then
				local var = pick(simple)
				use("captured and assigned")
				body = var.name .. " = " .. expression(inner, var.type, 1) .. "\n"
			end
		end
		body = body .. block(inner, random(0, 2), true)
		declare(ctx, name, F(params, results)).let = false
		local head = (#notes > 0 and " --: " .. table.concat(notes, " ") or "") .. "\n"
		if written and chance(0.5) then
			use("returns")
			notes[#notes + 1], written = (text(F({}, results)):gsub("^Function%({  }, { (.*) }%)$", "returns(%1)")), false
			head = " --: " .. table.concat(notes, " ") .. "\n"
		end
		local type_note = written and " --: is(" .. name .. ", " .. text(F(params, results)) .. ")" or ""
		if chance(0.2) then
			use("local f, f = function")
			return "local " .. name .. "\n" .. name .. " = function(" .. table.concat(names, ", ") .. ")" .. head .. body .. "end" .. type_note
		end
		return "local function " .. name .. "(" .. table.concat(names, ", ") .. ")" .. head .. body .. "end" .. type_note
	end

	function makers.pcall(ctx, depth)
		local value, name, worked = random_type(0, true), fresh("v"), fresh("worked")
		use("pcall")
		local inner = { scope = { unpack(ctx.scope) }, loops = 0, depth = ctx.depth + 1, results = { value } }
		local body = block(inner, random(0, 2))
		if chance(0.6) then
			use("error")
			body = body .. "if " .. condition(inner, 1).text .. ' then error("' .. pick({ "a", "b" }) .. '", 0) end\n'
		end
		-- In the branch where it failed, the second result is the text of the error, and behind it what the function gives, or nil.
		local is_replaced = chance(0.5)
		local line = "local " .. worked .. ", " .. name .. " = pcall(function()\n" .. body .. "return ("
			.. expression(inner, value, 1) .. ")\nend)\nif not " .. worked .. " then\nlog[#log + 1] = #" .. name .. ' > 0 and "failed" or "empty"\n'
			.. name .. " = " .. (is_replaced and expression(inner, value, 1) or "nil") .. "\nend"
		declare(ctx, name, is_replaced and value or O(value))
		return line
	end

	function makers.weak_map(ctx, depth)
		local name, key, value = fresh("v"), chance(0.5) and S or N, random_type(1, true)
		use("weak_map")
		local known = M(key, value)
		local line = "local " .. name .. " = weak_map() --: is(" .. name .. ", " .. text(known) .. ")\n" .. name .. "[ "
			.. expression(ctx, key, 1) .. "] = " .. expression(ctx, value, 1, true)
		-- A table in it can go at any time, so only what is put in is shown.
		if not needs_type(value) and value.k ~= "Class" then
			declare(ctx, name, known).let = false
		end
		return line
	end

	-- `f?.()` where a list of names or targets waits for all its results.
	function makers.safe_call(ctx, depth)
		local f, a, b, c = fresh("f"), fresh("v"), fresh("v"), fresh("v")
		use("several results of ?.")
		local known = F({}, { N, O(S) })
		local call = f .. "?.()"
		return "local " .. f .. " = " .. pick({ "nil", "nil or function() return 1, 'two' end", "function() return 3 end" }) .. " --: is("
			.. f .. ", " .. text(O(known)) .. ")\nlocal " .. a .. ", " .. b .. ", " .. c .. " = 0, " .. call .. "\nlog[#log + 1] = tostring("
			.. a .. ") .. tostring(" .. b .. ") .. tostring(" .. c .. ")\n" .. pick({
				"", b .. ", " .. c .. " = " .. call, a .. ", " .. b .. ", " .. c .. " = 7, " .. call,
				a .. ", " .. b .. " = 8, (" .. call .. ")", c .. ", " .. b .. " = nil, (" .. call .. ")",
			}) .. "\nlog[#log + 1] = tostring(" .. a .. ") .. tostring(" .. b .. ") .. tostring(" .. c .. ")"
	end

	function makers.move(ctx, depth)
		local lists = vars_of(ctx, M(N, N))
		if #lists == 0 then
			return makers.declaration(ctx, depth)
		end
		use("table.move")
		return "table.move(" .. pick(lists).name .. ", 1, " .. random(3) .. ", " .. random(3)
			.. pick({ "", ", " .. pick(lists).name }) .. ")"
	end

	function makers.call(ctx, depth)
		local ways = {}
		for _, var in ipairs(visible(ctx)) do
			if var.type.k == "Function" and not var.recursive then
				ways[#ways + 1] = function()
					return var.name .. arguments(ctx, var.type.params, depth)
				end
			elseif var.type.k == "Class" then
				for _, method in ipairs(var.type.methods) do
					ways[#ways + 1] = function()
						return var.name .. ":" .. method.name .. arguments(ctx, method.type.params, depth)
					end
				end
			elseif var.type.k == "Map" and var.type.key == N and not needs_type(var.type.value) then
				ways[#ways + 1] = function()
					use("table.insert")
					return "table.insert(" .. var.name .. ", " .. pick({ "", "", "1, " }) .. expression(ctx, var.type.value, depth, true) .. ")"
				end
				if var.type.value == N then
					ways[#ways + 1] = function()
						use("table.sort")
						return "table.sort(" .. var.name .. ", function(a, b) return a " .. pick({ "<", ">" }) .. " b end)"
					end
				end
			end
		end
		if #ways == 0 then
			return log(ctx, depth)
		end
		use("call as a statement")
		return pick(ways)()
	end

	function makers.log(ctx, depth)
		return log(ctx, depth)
	end

	makers["do"] = function(ctx, depth)
		use("do")
		return "do\n" .. block(with(ctx, {}), random(2)) .. "end"
	end

	-- A local copied before a test, as the document says to.
	function makers.copied(ctx, depth)
		local ways = {}
		for _, way in ipairs(reachable(ctx, depth)) do
			if way.type.k == "Optional" and not (way.results and #way.results > 1) then
				ways[#ways + 1] = way
			end
		end
		if #ways == 0 then
			return makers.declaration(ctx, depth)
		end
		local way, name = pick(ways), fresh("v")
		use("copied before a test")
		return "local " .. name .. " = " .. (way.text or way.make()) .. "\nif " .. name .. " ~= nil then\n"
			.. block(with(ctx, { [name] = way.type.of }), random(2)) .. "end"
	end

	-- `x + f()` where f assigns x.
	function makers.order(ctx, depth)
		local x, f, r = fresh("v"), fresh("f"), fresh("v")
		use("order")
		local line = "local " .. x .. " = " .. expression(ctx, N, 1) .. "\nlocal " .. r .. " = {} --: is(" .. r .. ", List(Number))\nlocal function "
			.. f .. "()\n" .. x .. " += " .. pick({ "1", "2" }) .. "\nreturn " .. pick({ x, "1", "2" }) .. "\nend\n"
		local list = {}
		for index = 1, random(3) do
			list[index] = pick({
				r .. "[" .. x .. "] = " .. f .. "()", r .. "[" .. f .. "()] = " .. x, r .. "[#" .. r .. " + 1] = " .. x .. " + " .. f .. "()",
				"log[#log + 1] = " .. x .. " .. " .. f .. "()", x .. " += " .. f .. "()",
				x .. ", " .. r .. "[" .. x .. "] = " .. f .. "(), " .. x, r .. "[" .. x .. "], " .. x .. " = " .. f .. "(), " .. x .. " + 1",
				"log[#log + 1] = tostring(" .. x .. " < " .. f .. "())", "log[#log + 1] = tostring(" .. x .. " == " .. f .. "())",
				"log[#log + 1] = math.max(" .. x .. ", " .. f .. "()) .. ''", "log[#log + 1] = (" .. x .. " * " .. f .. "()) .. ''",
				"local " .. fresh("v") .. " = { [" .. x .. "] = " .. f .. "() }",
				"for i = " .. x .. ", " .. f .. "() do log[#log + 1] = i .. ',' .. " .. x .. " end",
				r .. "[1] = (" .. x .. " or 1) + " .. f .. "()",
				"local function " .. fresh("g") .. "() return " .. x .. " + " .. f .. "() end",
				"log[#log + 1] = (|| -> " .. x .. " + " .. f .. "())() .. ''",
			})
		end
		if chance(0.3) then
			local s, g = fresh("v"), fresh("f")
			list[#list + 1] = "local " .. s .. " = 'a'\nlocal function " .. g .. "()\n" .. s .. " ..= 'b'\nreturn 'c'\nend\n"
				.. pick({ s .. " ..= " .. g .. "()", s .. " = " .. s .. " .. " .. g .. "()", s .. " = " .. s .. " < " .. g .. "() ? 'd' : 'e'" })
				.. "\nlog[#log + 1] = " .. s
		end
		declare(ctx, x, N)
		record(ctx.scope, { name = r, type = M(N, N) })
		return line .. table.concat(list, "\n")
	end

	-- Statements that are wrong wherever they stand: { text, feature }.
	local function fault(ctx)
		local list, about = {}, nil
		local function add(feature, made)
			list[#list + 1] = { feature = feature, text = made, of = about }
		end
		-- place: an expression that certainly is an Optional of that type
		local function misused(place, known, feature)
			add(feature, "local bad = " .. place .. " --: is(bad, " .. text(known) .. ")")
			if known == N then
				add(feature .. ", in arithmetic", "local bad = " .. place .. " + 1")
				add(feature .. ", tested before", "local bad = " .. place .. " and " .. place .. " + 1")
			elseif known == S then
				add(feature .. ", with a method", "local bad = " .. place .. ":upper()")
			elseif known.k == "Function" and #known.params == 0 then
				add(feature .. ", called", place .. "()")
			end
			add(feature .. ", captured", "local bad = " .. place .. "\nlocal function clear() bad = nil end\n"
				.. "if bad then\nlocal worse = bad --: is(worse, " .. text(known) .. ")\nend")
			add(feature .. ", assigned after the test", "local bad = " .. place .. "\nif bad then\nbad = " .. place
				.. "\nlocal worse = bad --: is(worse, " .. text(known) .. ")\nend")
			add(feature .. ", assigned later in a loop", "for _ = 1, 2 do\nlocal bad = " .. place .. "\nif bad ~= nil then\n"
				.. "while true do\nlocal worse = bad --: is(worse, " .. text(known) .. ")\nbad = nil\nend\nend\nend")
			add(feature .. ", used where the test fails", "local bad = " .. place .. "\nif bad == nil then\nlocal worse = bad --: is(worse, "
				.. text(known) .. ")\nend")
			add(feature .. ", after `or` in a test", "local bad = " .. place .. "\nif bad ~= nil or true then\nlocal worse = bad --: is(worse, "
				.. text(known) .. ")\nend")
		end
		for _, var in ipairs(visible(ctx)) do
			local known = var.type
			about = var.name
			if known.k == "Record" or known.k == "Class" then
				add("no such field", "local bad = " .. var.name .. ".nothing")
				add("a record in arithmetic", "local bad = " .. var.name .. " + 1")
				if known.tag then
					add("a tag assigned", var.name .. '.type = "' .. known.tag .. '"')
				end
				for _, field in ipairs(known.fields) do
					if field.type.k == "Optional" then
						misused(var.name .. "." .. field.name, field.type.of, "field")
					end
				end
				for _, method in ipairs(known.methods or {}) do
					add("a method assigned", var.name .. "." .. method.name .. " = nil")
					add("a method as a value", "local bad = " .. var.name .. "." .. method.name)
				end
				if known.parent then
					add("a parent as its child", "local bad = " .. var.name .. " --: is(bad, " .. text(known.parent) .. ")\nlocal worse = bad --: is(worse, "
						.. text(known) .. ")")
					add("a list of children as one of parents", "local bad = { " .. var.name .. " } --: is(bad, List(" .. text(known)
						.. "))\nlocal worse = bad --: is(worse, List(" .. text(known.parent) .. "))")
				end
			elseif known.k == "Map" then
				misused(var.name .. (known.key == N and "[1]" or '["a"]'), known.value, "index")
				add("nil as a key", var.name .. "[nil] = nil")
				add("a map in arithmetic", "local bad = " .. var.name .. " + 1")
			elseif known.k == "Function" then
				local nils = {}
				for index = 1, #known.params + 1 do
					nils[index] = "nil"
				end
				add("an argument too many", var.name .. "(" .. table.concat(nils, ", ") .. ")")
				add("a function compared", "local bad = " .. var.name .. " < " .. var.name)
			elseif known.k == "OneOf" then
				add("a case left out", "if " .. var.name .. '.type == "' .. known.cases[1].tag .. '" then local good = 1 end')
			elseif known.k == "Table" and known.entries[1] then
				add("an entry assigned", var.name .. "." .. known.entries[1].name .. " = nil")
			elseif known == B then
				add("a Boolean in arithmetic", "local bad = " .. var.name .. " + 1")
			elseif known == S then
				add("a String in arithmetic", "local bad = " .. var.name .. " + 1")
				misused("(string.match(" .. var.name .. ', "%a"))', S, "match")
				add("the second capture", "local good, bad = string.match(" .. var.name .. ', "(%a)(%d?)")\nif good then good = bad:upper() end')
			end
		end
		about = nil
		misused("(function() local _, x = pcall(function() return 1 end) return x end)()", N, "pcall")
		add("a key after `?.` that clears the local", "local bad = { 1 } --: is(bad, Optional(List(Number)))\nlocal function clear() bad = nil return 1 end\nlocal worse = bad?.[clear()]")
		add("a result left out", "local function bad(x) --: is(x, Boolean)\nif x then return 1 end\nend\nlocal worse = bad(true) + 1")
		add("a result too many", "local bad = function()\n\t--: returns(Number)\n\treturn 1, 2\nend")
		add("used before its definition", "local bad, later\nbad = later()\nlater = function() return 1 end")
		add("a value of two types", "local bad = 1\nif #log > 3 then bad = 'a' end\nbad = bad .. ''")
		add("false where it can arrive", "local bad = (#log > 3 and 1) --: is(bad, Number)")
		add("a field that isn't there", "setmetatable(log, log)")
		add("a constant after a computed key", "local k = 'a'\nlocal bad = { [k] = 1, a = 2 } --: is(bad, Map(String, Number))")
		add("a value after a computed key", "local k = 1\nlocal bad = { [k] = 1, 2 } --: is(bad, List(Number))")
		add("a call without results as a value", "local function none() end\nlocal bad = none()")
		add("a call without results as an argument", "local function none() end\nlocal bad = tostring(none())")
		return pick(list)
	end

	-- Each case of a OneOf by itself.
	function makers.cases(ctx, depth)
		local choices = {}
		for _, one in ipairs(named_types()) do
			if one.k == "OneOf" then
				choices[#choices + 1] = one
			end
		end
		if #choices == 0 then
			return makers["if"](ctx, depth)
		end
		local one_of, name = pick(choices), fresh("v")
		use("all cases")
		local made = "local " .. name .. " = " .. literal(ctx, one_of, 1) .. " --: is(" .. name .. ", " .. text(one_of) .. ")\n"
		local with_else = chance(0.5)
		for index, case in ipairs(one_of.cases) do
			made = made .. (index == 1 and "if " .. name .. '.type == "' .. case.tag .. '" then\n'
				or with_else and index == #one_of.cases and "else\n" or "elseif " .. name .. '.type == "' .. case.tag .. '" then\n')
				.. 'log[#log + 1] = "' .. case.tag .. '"\n' .. block(with(ctx, { [name] = case }), 1)
		end
		declare(ctx, name, one_of).let = false
		return made .. "end"
	end

	-- A loop that shows where each round ends.
	function makers.rounds(ctx, depth)
		local round, ending = fresh("i"), pick({ "break", "continue" })
		use("round ended by " .. ending)
		local inner = with(ctx, {}, { loops = ctx.loops + 1 })
		record(inner.scope, { name = round, type = N })
		local body = "log[#log + 1] = 'in' .. " .. round .. "\n" .. block(inner, random(0, 1)) .. "if " .. round .. " == " .. random(3)
			.. " then " .. ending .. " end\ndo\n" .. block(inner, random(0, 1)) .. "end\nlog[#log + 1] = 'out' .. " .. round .. "\n"
		return pick({
			"for " .. round .. " = 1, 3 do\n" .. body .. "end",
			"local " .. round .. " = 0\nwhile " .. round .. " < 3 do\n" .. round .. " += 1\n" .. body .. "end",
			"local " .. round .. " = 0\nrepeat\n" .. round .. " += 1\n" .. body .. "until " .. round .. " > 2",
			"local three = { 5, 6, 7 } --: is(three, List(Number))\nfor " .. round .. " in ipairs(three) do\n" .. body .. "end",
		})
	end

	local weights = {
		"cases", "rounds", "weak_map", "move", "safe_call", "declaration", "declaration", "declaration", "assignment", "assignment", "assignment", "if", "if", "if", "while", "for", "for",
		"function", "function", "pcall", "call", "call", "log", "do", "copied", "copied", "order",
	}

	function statements(ctx, count)
		local lines = {}
		for index = 1, count do
			local name = pick(weights)
			if ctx.depth + ctx.loops >= 3 or ctx.pure then
				name = pick({ "declaration", "assignment", "log" })
				if ctx.pure then
					name = "declaration"
				end
			end
			lines[index] = makers[name](ctx, 2) .. "\n"
			if faults and not ctx.pure then
				local made = fault(ctx)
				made.name, made.marker = file.name, "--@" .. #faults + 1 .. "@"
				record(faults, made)
				lines[index] = lines[index] .. made.marker .. "\n"
			end
		end
		return table.concat(lines)
	end

	-- ends: with `return` if the function has results
	function block(ctx, count, ends)
		local inner = with(ctx, {})
		local made = statements(inner, count)
		if ends and ctx.results and #ctx.results > 0 then
			made = made .. returned(inner) .. "\n"
		end
		return made
	end

	-- Files -------------------------------------------------------------------------------------------------------

	local function declare_types()
		local lines = {}
		for _ = 1, random(1, 3) do
			local made = { k = "Record", name = fresh("R"), file = file, fields = {} }
			for index = 1, random(1, 3) do
				made.fields[index] = { name = pick({ "a", "b", "c", "d" }) .. index, type = random_type(1) }
			end
			if chance(0.3) then
				record(made.fields, { name = "next", type = O(made) })
			end
			local parents = {}
			for _, one in ipairs(file.types) do
				if one.k == "Record" and not one.tag then
					parents[#parents + 1] = one
				end
			end
			if #parents > 0 and chance(0.6) then
				use("extends")
				made.parent = pick(parents)
				for _, field in ipairs(made.fields) do
					field.name = field.name .. made.name
				end
			end
			record(file.types, made)
		end
		if chance(0.6) then
			local one_of = { k = "OneOf", name = fresh("E"), file = file, cases = {} }
			use("OneOf")
			for index = 1, random(2, 3) do
				local case = { k = "Record", name = fresh("K"), file = file, tag = "t" .. index, fields = {} }
				for position = 1, random(1, 2) do
					case.fields[position] = { name = "f" .. position, type = random_type(1) }
				end
				one_of.cases[index] = record(file.types, case)
			end
			record(file.types, one_of)
			if chance(0.4) then
				use("a larger OneOf")
				local more = { k = "Record", name = fresh("K"), file = file, tag = "more", fields = { { name = "f1", type = N } } }
				record(file.types, more)
				record(file.types, { k = "OneOf", name = fresh("E"), file = file, cases = { more, unpack(one_of.cases) } })
			end
		end
		for _, one in ipairs(file.types) do
			if one.k == "OneOf" then
				local names = {}
				for index, case in ipairs(one.cases) do
					names[index] = case.name
				end
				lines[#lines + 1] = "--: " .. one.name .. " = OneOf(" .. table.concat(names, ", ") .. ")"
			else
				local parts = {}
				if one.tag then
					parts[1] = 'type = "' .. one.tag .. '"'
				end
				local owner = one
				while owner do
					for _, field in ipairs(owner.fields) do
						parts[#parts + 1] = field.name .. " = " .. text(field.type)
					end
					owner = owner.parent
				end
				lines[#lines + 1] = "--: " .. one.name .. " = { " .. table.concat(parts, ", ") .. " }"
				if one.parent then
					lines[#lines + 1] = "--: extends(" .. one.name .. ", " .. one.parent.name .. ")"
				end
			end
		end
		-- Declarations can stand in any order.
		for index = #lines, 2, -1 do
			local other = random(index)
			lines[index], lines[other] = lines[other], lines[index]
		end
		return table.concat(lines, "\n") .. "\n"
	end

	local function top()
		return { scope = { unpack(file.scope) }, loops = 0, depth = 0 }
	end

	-- Half of them state their results at the top; the others need an `is` behind them. -> the text, whether it does
	local function function_body(params, results, first)
		local inner = top()
		inner.depth, inner.results, inner.hinted = 1, results, true
		for _, var in ipairs(first or {}) do
			record(inner.scope, var)
		end
		local names, notes = declare_generated_function_parameters(params, inner.scope)
		local is_stated = chance(0.5)
		if is_stated then
			use("returns")
			notes[#notes + 1] = (text(F({}, results)):gsub("^Function%({  }, {%s*(.-)%s*}%)$", "returns(%1)"))
		end
		return "(" .. table.concat(names, ", ") .. ")" .. (#notes > 0 and " --: " .. table.concat(notes, " ") or "") .. "\n"
			.. block(inner, random(1, 3), true) .. "end", is_stated
	end

	local function random_signature()
		local params, results = {}, {}
		for index = 1, random(0, 2) do
			params[index] = random_type(1)
		end
		for index = 1, random(0, 2) do
			results[index] = random_type(1)
		end
		return params, results
	end

	local function make_class()
		local class = { k = "Class", name = fresh("C"), file = file, fields = {}, methods = {}, new = fresh("new"), arguments = {} }
		local lines = { "local " .. class.name .. " = {}", class.name .. ".__index = " .. class.name }
		use("class")
		for index = 1, random(1, 3) do
			class.fields[index] = { name = "k" .. index, type = random_type(1) }
		end
		if chance(0.4) then
			local parents = {}
			for _, one in ipairs(file.types) do
				if one.k == "Record" and not one.tag and not one.parent then
					parents[#parents + 1] = one
				end
			end
			if #parents > 0 then
				use("class extends a record")
				class.parent = pick(parents)
				lines[#lines + 1] = "--: extends(" .. class.name .. ", " .. class.parent.name .. ")"
			end
		end
		-- Its own fields are found from the literal; those that are maps or records come as arguments.
		local items, names, notes = {}, {}, {}
		local owner = class
		while owner do
			for _, field in ipairs(owner.fields) do
				class.arguments[#class.arguments + 1] = field
				names[#names + 1] = "a_" .. field.name
				notes[#notes + 1] = "is(a_" .. field.name .. ", " .. text(field.type) .. ")"
				items[#items + 1] = field.name .. " = a_" .. field.name
			end
			owner = owner.parent
		end
		local constructor = "local function " .. class.new .. "(" .. table.concat(names, ", ") .. ") --: " .. table.concat(notes, " ")
			.. "\nreturn setmetatable({ " .. table.concat(items, ", ") .. " }, " .. class.name .. ")\nend"
		if chance(0.3) then
			-- It may stand before the methods, as it isn't called yet.
			use("instance before the methods")
			lines[#lines + 1] = constructor
			constructor = nil
		end
		local methods = {}
		for index = 1, random(1, 3) do
			local params, results = random_signature()
			methods[index] = { name = "m" .. index, type = F(params, results) }
		end
		local bodies = {}
		for index, method in ipairs(methods) do
			local self = { name = "self", type = class }
			local depths = { self }
			local body, is_stated = function_body(method.type.params, method.type.results, depths)
			bodies[index] = "function " .. class.name .. ":" .. method.name .. body .. (is_stated and "" or " --: is(" .. class.name .. "." .. method.name .. ", Function({ " .. class.name
				.. (function()
					local texts = ""
					for _, param in ipairs(method.type.params) do
						texts = texts .. ", " .. text(param)
					end
					return texts
				end)() .. " }, " .. text(F({}, method.type.results)):match("Function%({  }, (.*)%)$") .. "))")
			-- A method only uses those before it, so that nothing runs forever.
			record(class.methods, method)
		end
		for index = #bodies, 2, -1 do
			local other = random(index)
			bodies[index], bodies[other] = bodies[other], bodies[index]
		end
		for _, body in ipairs(bodies) do
			lines[#lines + 1] = body
		end
		if chance(0.4) then
			use("dot function of a class")
			lines[#lines + 1] = "function " .. class.name .. ".twice(n) --: is(n, Number)\nreturn n * 2\nend"
			record(file.functions, { name = class.name .. ".twice", type = F({ N }, { N }), ready = true })
		end
		if constructor then
			lines[#lines + 1] = constructor
		end
		if not class.parent and chance(0.5) then
			use("Method")
			local seen = { k = "Class", name = fresh("I"), file = file, fields = {}, new = class.new, arguments = class.arguments,
				methods = { unpack(class.methods, random(#class.methods)) }, abstract = true }
			local parts = {}
			for index, method in ipairs(seen.methods) do
				parts[index] = method.name .. " = " .. text(method.type):gsub("^Function", "Method")
			end
			lines[#lines + 1] = "--: " .. seen.name .. " = { " .. table.concat(parts, ", ") .. " }"
			lines[#lines + 1] = "--: extends(" .. class.name .. ", " .. seen.name .. ")"
			class.parent = seen
			record(file.types, seen)
		end
		record(file.types, class)
		return table.concat(lines, "\n") .. "\n"
	end

	-- Functions of the definition table of a file, in any order, that use those made before them.
	local function make_definitions(made)
		local pieces = {}
		for _ = 1, random(1, 4) do
			local params, results = random_signature()
			local name = fresh("d")
			local entry = { name = name, type = F(params, results) }
			local note, body, is_stated = "Function({ ", nil, nil
			if chance(0.25) then
				use("function M:k")
				entry.method = true
				entry.type = F({ made, unpack(params) }, results)
				local self = { { name = "self", type = made } }
				body, is_stated = function_body(params, results, self)
				record(pieces, "function " .. made.name .. ":" .. name .. body)
			else
				local head = chance(0.8) and "function " .. made.name .. "." .. name or made.name .. "." .. name .. " = function"
				body, is_stated = function_body(params, results)
				record(pieces, head .. body)
			end
			local texts = {}
			for index, param in ipairs(entry.type.params) do
				texts[index] = text(param)
			end
			note = note .. table.concat(texts, ", ") .. " }, " .. text(F({}, results)):match("Function%({  }, (.*)%)$") .. ")"
			pieces[#pieces] = pieces[#pieces] .. (is_stated and "" or " --: is(" .. made.name .. "." .. name .. ", " .. note .. ")")
			record(made.entries, entry)
			use("definition table")
		end
		for index = #pieces, 2, -1 do
			local other = random(index)
			pieces[index], pieces[other] = pieces[other], pieces[index]
		end
		return table.concat(pieces, "\n") .. "\n"
	end

	local GENERICS = [[
local function g_id(any) return any end
local function g_pick(any, maybe) return maybe ?? g_id(any) end
local function g_swap(any, b_any) return b_any, any end
local function g_first(anys)
	for _, one in ipairs(anys) do return one end
end
]]

	local function make_file(name, required)
		file = { name = name, types = {}, functions = {}, scope = {}, makers = {}, prelude = {}, late = {}, required = required }
		files[name] = file
		local parts = {}
		for _, other in ipairs(required) do
			use("require")
			parts[#parts + 1] = "local " .. other.name .. " = require(\"" .. other.name .. "\")\n" .. other.name .. ".seen()\n"
			record(file.scope, { name = other.name, type = other.made })
		end
		parts[#parts + 1] = declare_types()
		local before = #parts + 1
		parts[before] = ""
		if chance(0.5) then
			file.generics = true
			parts[#parts + 1] = GENERICS
		end
		parts[#parts + 1] = "local log = {} --: is(log, List(String))\n"
		record(file.scope, { name = "log", type = M(N, S) })
		if chance(0.6) then
			parts[#parts + 1] = make_class()
		end
		local after = #parts + 1
		parts[after] = ""
		local made = { k = "Table", name = name == "main" and "Main" or name, file = file, entries = {} }
		if name == "main" then
			local ctx = top()
			for _, other in ipairs(required) do
				parts[#parts + 1] = "log[#log + 1] = " .. other.name .. ".seen() .. ',' .. #" .. other.name .. ".log\n"
			end
			parts[#parts + 1] = statements(ctx, random(3, 7))
			if chance(0.5) then
				file.scope = ctx.scope
				parts[#parts + 1] = "local Main = {}\n" .. make_definitions(made)
				record(ctx.scope, { name = "Main", type = made })
				parts[#parts + 1] = statements(ctx, random(1, 4))
			end
			if #ctx.scope > 0 and wildness > 0 then
				use("returned")
			end
			local shown = { "log" }
			for _, var in ipairs(visible(ctx)) do
				if #shown < 12 and var.type.k ~= "Table" and var.name ~= "log" then
					shown[#shown + 1] = var.name
				end
			end
			parts[#parts + 1] = "return " .. table.concat(shown, ", ") .. "\n"
		else
			parts[#parts + 1] = "local " .. name .. " = {}\n"
			record(file.types, made)
			local count = "local count = 0 --: is(count, Number)\n"
			parts[#parts + 1] = count .. make_definitions(made)
			parts[#parts + 1] = "function " .. name .. ".seen()\ncount += 1\nreturn count\nend\n"
			record(made.entries, { name = "seen", type = F({}, { N }) })
			parts[#parts + 1] = name .. ".log = log\n"
			record(made.entries, { name = "log", type = M(N, S) })
			for _, one in ipairs(file.types) do
				if one.k == "Class" and not one.abstract then
					parts[#parts + 1] = name .. "." .. one.new .. " = " .. one.new .. "\n"
				end
			end
			for _, other in ipairs(required) do
				parts[#parts + 1] = "table.insert(" .. other.name .. ".log, tostring(" .. other.name .. ".seen()))\n"
			end
			parts[#parts + 1] = "return " .. name .. "\n"
			for index = #file.types, 1, -1 do
				if file.types[index] == made then
					table.remove(file.types, index)
				end
			end
		end
		parts[before] = table.concat(file.prelude, "\n") .. "\n"
		parts[after] = table.concat(file.late, "\n") .. "\n"
		file.made = made
		sources[name] = table.concat(parts)
		return file
	end

	return function(wild, with_faults)
		wildness, used, counter, sources, files = wild, {}, 0, {}, {}
		faults = with_faults and {} or nil
		local required = {}
		for index = 1, chance(0.35) and random(2) or 0 do
			required[index] = make_file("m" .. index, index == 2 and chance(0.5) and { required[1] } or {})
		end
		make_file("main", required)
		local placed = faults and {}
		for _, one in ipairs(faults or {}) do
			-- What was made for a place isn't always put there.
			if sources[one.name]:find(one.marker, 1, true) then
				record(placed, one)
			end
		end
		return sources, used, placed
	end
end
