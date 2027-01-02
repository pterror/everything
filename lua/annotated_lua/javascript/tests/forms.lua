-- Every kind of value that JavaScript has more than one form for, by every way that it can take, to every use of it: short
-- pieces of Lua, for forms_test.lua. docs/javascript.md, "Output", says what decides each form.
--
-- forms(random?, count) -> { here, other?, is_good? }[]: here: the body of a function that has call(text); other: what stands in another file that
-- it requires, as `two`. Names of that file end with "_", for which the test puts a number.
-- random(n): then they are so many random ones, of values that take several ways in a row.
-- is_good: the compiler has to take it; what comes from the lists can be refused.
local pieces = {}

local function fill(text, values)
	return (text:gsub("%$(%w+)", values))
end
-- ways and uses: texts. What stands behind " @@ " in a way goes into the other file.
local function add(head, ways, uses, values)
	for _, way in ipairs(ways) do
		for _, use in ipairs(uses) do
			local here, other = way:match("^(.-) @@ (.*)$")
			-- Used at its end, or where it says.
			local at_end = way:find("$use", 1, true) and "" or " " .. use
			values.use = use
			pieces[#pieces + 1] = { here = head .. fill(here or way, values) .. at_end, other = other and fill(other, values) }
		end
	end
end

-- What a table is ------------------------------------------------------------------------------------------------------------

-- a and b are two values of the kind, T is how an annotation writes it.
local MADE = {
	"local x = $a", "local x = $b if on then x = $a end", "local x = $a if on then x = $b end", "local x = on and $a or $b", "local x = not on and $a or $b",
	"local function f(q) if q then return $a end return $b end local x = f(not on)", "local function f() return $b end local x = f()",
	"local function f(q) if q then return \"s\", $a end return \"t\", $b end local s, x = f(not on)",
	"local function f(p) return p end local x = f($b) f($a)", "local o = { v = $a } o.v = $b local x = o.v",
	"local function f(q) if q then return { v = $a } end return { v = $b } end local x = f(not on).v", "local all = { $a, $b } local x = all[2]",
	"local all = {} all[k] = $b local x = all[k]", "local function f(g) return g(not on) end local x = f(function(q) if q then return $a end return $b end)",
	"local _, x = pcall(function() if not on then return $a end return $b end)", "local x = $a local function f() x = $b end f()",
	"local x = $b --: is(x, $T)\n",
	"local function f(q)\n--: is(q, Boolean)\n--: returns($T)\nif q then return $a end return $b end\nlocal x = f(not on)",
	"local function f(p) --: is(p, $T)\nreturn p end local x = f($b)",
	"local x = two.f_(false) @@ function M.f_(q) if q then return $a end return $b end", "local x = two.f_() @@ function M.f_() return $b end",
	"local x = two.f_(false) @@ function M.f_(q)\n--: is(q, Boolean)\n--: returns($T)\nif q then return $a end return $b end\n",
	"local x = two.v_ @@ M.v_ = $b", "local x = two.o_.v @@ M.o_ = { v = $b }", "local x = two.f_($b) two.f_($a) @@ function M.f_(p) return p end",
	"two.set_() local x = two.get_() @@ local h_ = $a function M.set_() h_ = $b end function M.get_() return h_ end",
	"local x = two.new_():get() @@ local C_ = {} C_.__index = C_ function M.new_() return setmetatable({ v = $b }, C_) end function C_:get() return self.v end",
}
local LENGTH, EACH = "call(tostring(#x))", "local n = 0 for _ in pairs(x) do n = n + 1 end call(tostring(n))"
local NEXT, IN_ORDER = 'call(next(x) == nil and "none" or "some")', 'for i, v in ipairs(x) do call("i") end'
local FILLED, KEY = 'if next(x) then call("some") end', 'call(x[k] == nil and "nil" or x[k] == true and "true" or "it")'
local HEAD = 'local k, on = "k", #{ 1 } == 1 '
local KINDS = {
	{ "{ 1, 2 }", "{}", "List(Number)", LENGTH, IN_ORDER, EACH, NEXT, FILLED, "x[#x + 1] = 9 call(tostring(#x))", "table.sort(x) call(tostring(#x))" },
	{ "{ 1, 2 }", "{ 3 }", "List(Number)", LENGTH, IN_ORDER, EACH, NEXT },
	{ "{ [k] = 1 }", "{}", "Map(String, Number)", EACH, NEXT, FILLED, KEY, 'x[k] = nil call(next(x) == nil and "none" or "some")' },
	{ "{ [k] = 1 }", '{ [k .. "b"] = 2 }', "Map(String, Number)", EACH, NEXT, KEY },
	{ "{ [k] = true }", "{}", "Set(String)", EACH, NEXT, KEY, 'if x[k] then call("in") end x[k] = true call(x[k] and "in" or "out")' },
	{ "{ [k] = true }", "{ [k] = false }", "Map(String, Boolean)", EACH, NEXT, KEY },
	{ "{ a = 1 }", "{ a = 2 }", "{ a = Number }", EACH, "call(x.a == 2 and \"2\" or \"1\")", "x.a = 5 call(x.a == 5 and \"5\" or \"other\")" },
	{ '"7"', "8", "OneOf(String, Number)", 'call(x == "7" and "text" or x == 8 and "number" or "other")', "call(tostring(x))", 'call("v" .. x)' },
	{ "{ { 1 } }", "{ {} }", "List(List(Number))", LENGTH, "local y = x[1] if y then call(tostring(#y)) end" },
}
for _, kind in ipairs(KINDS) do
	add(HEAD, MADE, { unpack(kind, 4) }, { a = kind[1], b = kind[2], T = kind[3] })
end

-- Where two forms are allowed.
for _, pair in ipairs({ { "Map(String, Number)", "{ [k] = 1 }", "{ a = Number }", "{ a = 1 }" }, { "List(String)", '{ "a" }', "{ a = Number }", "{ a = 1 }" },
	{ "List(String)", "{}", "{ a = Optional(Number) }", "{ a = 1 }" }, { "List(String)", "{}", "Set(String)", "{ [k] = true }" } }) do
	local either = "--: E_ = OneOf(" .. pair[1] .. ", " .. pair[3] .. ")\n"
	for _, value in ipairs({ pair[2], pair[4] }) do
		add(HEAD, { either .. "local x = " .. value .. " --: is(x, E_)\n", either .. "local function f(x) --: is(x, E_)\n$use end f(" .. value .. ")",
			either .. "local o = { v = " .. value .. " } --: is(o, { v = E_ })\n local x = o.v" },
			{ 'if x.a then call("a") else call("none") end', EACH, NEXT, KEY, LENGTH }, {})
	end
end

-- What is in something -------------------------------------------------------------------------------------------------------

-- v is there first, and w is put there.
local PUT = {
	"local l = { $v } table.insert(l, $w) local x = l[2]", "local l = { $v } table.insert(l, 1, $w) local x = l[1]", "local l = { $v } l[#l + 1] = $w local x = l[2]",
	"local l = { $v, $v } l[i] = $w local x = l[2]", "local l = { $v } local o = { l = l } table.insert(o.l, $w) local x = l[2]",
	"local l = { $v } local function put(p) p[1] = $w end put(l) local x = l[1]", "local l = { $v } local function put(q) l[1] = q end put($w) local x = l[1]",
	"local l = { $v } local function get() return l end get()[1] = $w local x = l[1]", "local m = {} m[k] = $v m[k] = $w local x = m[k]",
	"local o = { a = $v } local function put(p) p.a = $w end put(o) local x = o.a", "local function new(q) return { a = q } end local o, y = new($v), new($w) local x = y.a",
	"local u = $v local function put(q) u = q end put($w) local x = u", "local function f(q) return q end f($v) local x = f($w)", "local a, b = $v, $w a, b = b, a local x = a",
	"local x for _, y in ipairs({ $v, $w }) do x = y end", "local x = $v for _, y in pairs({ [k] = $w }) do x = y end", "local all = { { $v }, { $w } } local x = all[2][1]",
	"local l = { $v, $w } local x = table.remove(l)", "local function f() return $v, $w end local _, x = f()",
	"table.insert(two.l_, $w) local x = two.l_[2] @@ M.l_ = { $v }", "two.o_.a = $w local x = two.o_.a @@ M.o_ = { a = $v }",
	"two.l_[1] = $w two.get_(call) @@ M.l_ = { $v } function M.get_(call) --: is(call, Function({ String }, {}))\nlocal x = M.l_[1] $use end",
	"two.all_()[1] = $w two.get_(call) @@ local h_ = { $v } function M.all_() return h_ end function M.get_(call) --: is(call, Function({ String }, {}))\nlocal x = h_[1] $use end",
	"local l = { $v } two.put_(l) local x = l[1] @@ function M.put_(p) table.insert(p, 1, $w) end",
	"two.set_($w) local x = two.get_() @@ local h_ = $v function M.set_(q) h_ = q end function M.get_() return h_ end",
	"local a = two.new_() a:put() local x = a.v @@ local C_ = {} C_.__index = C_ function M.new_() return setmetatable({ v = $v }, C_) end function C_:put() self.v = $w end",
	"local a, b = two.new_($v), two.new_($w) local x = b.v @@ local C_ = {} C_.__index = C_ function M.new_(q) return setmetatable({ v = q }, C_) end",
}
local PAIRS = { { "true", "false" }, { '"a"', "false" }, { "1", '"b"' }, { '"a"', "1e15" }, { "true", "nil" }, { "{ 1 }", "false" } }
local TOLD = { 'local y = x or "z" call(y == "z" and "z" or "it")', 'if x then call("yes") else call("no") end',
		'call(x == nil and "nil" or not x and "not" or "it")', 'local y = x and "s" call(y == "s" and "s" or y == nil and "nil" or "false")',
		'if x then call(x .. "!") end' }
for _, pair in ipairs(PAIRS) do
	add('local k, i, on = "k", 2, true ', PUT, TOLD, { v = pair[1], w = pair[2] })
end

-- How many values a function gives ---------------------------------------------------------------------------------------------

local HELD = { "local x = $f", "local o = { x = $f } local x = o.x", "local o = { $f } local x = o[1]", "local x = on and $f or g2", "local x = not on and g2 or $f",
	"local x = g1 local function set(v) x = v end set($f)", "local function make() return $f end local x = make()", "local x = g1 if on then x = $f end",
	"local x = g1\n--: is_function(x, {}, { Optional(String) })\nx = $f", "local x = g2\n--: is_function(x, {}, { Optional(String), Optional(String) })\nx = $f",
	"local function through(v) --: is(v, Function({}, { Optional(String), Optional(String) }))\nreturn v end local x = through($f)",
	"local function through(v) --: is(v, Function({}, { Optional(String) }))\nreturn v end local x = through($f)", "local x = two.x_ @@ M.x_ = $f",
	"local x = two.x_() @@ function M.x_() return $f end" }
local BOTH = ' call(a == nil and "nil" or "it") call(b == nil and "nil" or "it")'
local USED = { "local a = x() local b = nil" .. BOTH, "local a, b = x()" .. BOTH, "local a, b = (x())" .. BOTH, "local l = { x() } call(tostring(#l))",
	"local function h(a, b)" .. BOTH .. " end h(x())", 'local function h(a, b)' .. BOTH .. ' end h(x(), "k")', "local function r() return x() end local a, b = r()" .. BOTH,
	'if x() then call("yes") else call("no") end', 'local a = x() or "none" call(a == "none" and "none" or "it")', "local o = {} o.a, o.b = x() local a, b = o.a, o.b" .. BOTH,
	"local a, b = x(), \"m\"" .. BOTH, "local function h(f) local a, b = f()" .. BOTH .. " end h(x)", 'x() call("done")' }
for _, func in ipairs({ "function() end", 'function() return "a" end', 'function() return "a", "b" end', 'function() if on then return "a" end return "a", "b" end',
	'function() if on then return end return "a" end', 'function() return nil, "b" end' }) do
	add('local on = #{ 1 } == 1 local function g2() return "p", "q" end local function g1() return "p" end ', HELD, USED, { f = func })
end

-- Whether a function has its object as `this` ------------------------------------------------------------------------------------

local CLASS = " @@ local C_ = {} C_.__index = C_ function M.new_() return setmetatable({ n = \"o\" }, C_) end "
add("", { "local o = {} o.f = function(a, b) return b or \"none\" end", "local function g(a, b) return b or \"none\" end local o = { f = g }",
	"local o = two.new_()" .. CLASS .. 'function C_:f(b) return b or "none" end', "local o = two.C_" .. CLASS .. 'function C_.f(a, b) return b or a end M.C_ = C_',
	"local o = two.new_()" .. CLASS .. 'function C_.f(a, b) return b or "none" end', "local o = two.new_()" .. CLASS .. 'function C_:f(b) return (b or "none") .. (self.n == "o" and "o" or "?") end',
}, { 'call(o:f("x"))', 'call(o.f("x"))', 'call(o.f(o, "x"))', 'local g = o.f call(g("x"))', "call(o:f())" }, {})

-- What has to compile, too ------------------------------------------------------------------------------------------------------

-- One of each that planted mistakes went through.
for _, one in ipairs({
	{ [=[
--: T_ = OneOf({ is = "a" }, { is = "b", n = Number })
local function f(x) --: is(x, T_)
if x.is == "a" then return 1 elseif x.is == "b" then return x.n end end call(f({ is = "a" }) == 1 and "1" or "?") call(f({ is = "b", n = 2 }) == 2 and "2" or "?")]=] },
	{ [=[
--: T_ = OneOf(String, Number)
local function f(x) --: is(x, T_)
if type(x) == "string" then return "s" elseif type(x) == "number" then return "n" end end call(f("a") or "none") call(f(1) or "none")]=] },
	{ [=[
--: T_ = OneOf(String, Number, Boolean)
local function f(x) --: is(x, T_)
if type(x) == "string" then call("s") elseif type(x) == "number" then call("n") end end f("a") f(1) f(false)]=] },
	{ [=[
--: T_ = OneOf(String, Boolean)
local function f(x) --: is(x, T_)
if type(x) == "string" then return "s" elseif type(x) == "boolean" then return "b" end end call(f("a") or "none") call(f(true) or "none") call(f(false) or "none")]=] },
	{ [=[
--: T_ = OneOf(String, Number)
local function f(x) --: is(x, Optional(T_))
if type(x) == "string" then call("s") elseif type(x) == "number" then call("n") end end f("a") f(1) f(nil)]=] },
	{ [=[
--: T_ = OneOf(String, Boolean)
local function f(x) --: is(x, T_)
if type(x) == "string" then call("s") elseif x == true then call("t") end end f("a") f(true) f(false)]=] },
	{ [=[
local function f(x) --: is(x, Optional(String))
if x == nil then call("nil") elseif type(x) == "string" then call("s") end end f("a") f(nil)]=] },
	{ [=[
call(("a+c"):find("a%+c") ~= nil and "yes" or "no") call(("b"):find("a%+c") and "yes" or "no")]=] },
	{ [=[
local n = 0 local function f() n = n + 1 return n end local a = f(), f() call(a == 1 and "1" or "?") call(n == 2 and "2" or "?")]=] },
	{ [=[
local s = { a = true } --: is(s, Set(String))
local function add(k) --: is(k, String)
s[k] = s[k] or true end add("a") add("b") local n = 0 for _ in pairs(s) do n = n + 1 end call(tostring(n))]=] },
	{ [=[
local function f(v) --: is(v, Boolean)
if v == true then call("true") elseif v == false then call("false") end end f(true) f(false)]=] },
	{ [=[
local function f(v) --: is(v, Optional(Boolean))
call(v == nil and "nil" or v == true and "true" or "false") end f(true) f(false) f(nil)]=] },
	{ [=[
local function down(n) --: is(n, Number)
if n > 3 then call("big") return down(n - 1) end call("small") end down(5)]=] },
	{ [=[
local function down(n, by) --: is(n, Number)
--: is(by, Number)
if n > 3 then return down(n - by, n) end return n * 100 + by end call(down(9, 2) == -193 and "right" or "wrong") call(down(9, 6) == 309 and "right" or "wrong")]=] },
	{ [=[
local function down(n, l) --: is(n, Number)
--: is(l, List(Number))
if n > 0 then l[#l + 1] = n return down(n - 1, l) end return #l end local l = {} --: is(l, List(Number))
down(3, l) for _, n in ipairs(l) do call(n == 2 and "two" or "other") end]=] },
	{ [=[
local function f() return 1, 2, 3 end local _, b = f() call(("%d"):format(b)) local _, _, c = f() call(("%d"):format(c))]=] },
	{ [=[
local function f() return 1, 2 end local a, b, c = f(), 5 call(("%d%d"):format(a, b)) call(c == nil and "nil" or "it")]=] },
	{ [=[
local a, b = 1, 2 a, b = b, a call(("%d%d"):format(a, b))]=] },
	{ [=[
local l = { 3, 1, 2 } table.sort(l, function(a, b) return a > b end) for _, n in ipairs(l) do call(("%d"):format(n)) end]=] },
	{ [=[
local o = { n = 1 } o.n = o.n + 1 o.n = o.n * 3 o.n = 10 - o.n call(tostring(o.n == 4))]=] },
	{ [=[
local o = { s = "a" } o.s = o.s .. "b" o.s = "c" .. o.s call(o.s)]=] },
	{ [=[
local l = { 1, 2, 3, 4, 5 } for i = #l, 1, -1 do if i % 2 == 0 then table.remove(l, i) end end call(tostring(#l)) for i = 1, #l do local n = l[i] if n then call(tostring(n == i * 2 - 1)) end end]=] },
	{ [=[
local text = "" for i = 3, 1, -1 do text = text .. ("%d"):format(i) end for i = 1, 6, 2 do text = text .. ("%d"):format(i) end call(text)]=] },
	{ [=[
local text = "" for i = 1, 3 do local i = i * 2 text = text .. ("%d"):format(i) end call(text)]=] },
	{ [=[
local x, y = 1, 2 call(tostring(x < y)) call(tostring(not (x < y))) call(tostring(x - (y - 3) == 2)) call(tostring((x + y) * 2 == 6)) call(tostring(-(x - y) == 1)) call(tostring(2 ^ 3 ^ 2 == 512)) call(tostring(-2 ^ 2 == -4))]=] },
	{ [=[
local n = 7 call(tostring(n - 1 - 1 == 5)) call(tostring(n - (1 - 1) == 7)) call(tostring(n / 7 * 2 == 2)) call(tostring(n / (7 * 1) == 1)) call(tostring(n - 1 + 1 == 7)) call(tostring(n - (1 + 1) == 5))]=] },
	{ [=[
for word, n in ("a1 b2"):gmatch("(%a)(%d)") do call(word .. "-" .. n) end for word in ("x y"):gmatch("%a") do call(word) end]=] },
	{ [=[
local a, b = ("k=v"):match("^(%w+)=(%w+)$") call((a or "?") .. (b or "?")) call(("a-b"):gsub("%-", "+") .. "") call((("a b c"):gsub(" ", "_")))]=] },
	{ [=[
call(("%03d"):format(7)) call(("%d%%"):format(5)) call(("%s-%s"):format("a", "b"))]=] },
	{ [=[
local n = 0 local function next_one() n = n + 1 return n end local l = { next_one(), next_one() } call(tostring(l[1] == 1 and l[2] == 2)) l[#l + 1] = next_one() call(tostring(#l))]=] },
	{ [=[
local n = 0 while true do n = n + 1 if n > 4 then break end end call(tostring(n)) repeat local m = n n = n - 1 until m < 3 call(tostring(n))]=] },
	{ [=[
local ok = pcall(function() error("why", 0) end) call(ok and "good" or "bad") local worked, why = pcall(function() error("why", 0) end) call(worked and "none" or why)]=] },
	{ [=[
local m = {} for _, k in ipairs({ "a", "b", "a" }) do m[k] = (m[k] or 0) + 1 end call(tostring(m.a == 2)) call(tostring(m["b"] == 1))]=] },
	{ [=[
local m = { a = 1 } --: is(m, Map(String, Number))
local gone = nil for k, v in pairs(m) do gone = k m[k] = nil end call(gone or "none") call(next(m) == nil and "empty" or "not")]=] },
	{ [=[
local last = 0 local function each(l, f) --: is(l, List(Number))
--: is(f, Function({ Number }, { Boolean }))
for _, x in ipairs(l) do if f(x) then return x end end return nil end call(each({ 1, 2, 3 }, function(x) last = x return x == 2 end) == 2 and "two" or "?") call(("%d"):format(last))]=] },
	{ [=[
local x = nil --: is(x, Optional(String))
local function set() x = "set" end if not x then set() end call(x or "none")]=] },
	{ [=[
local a, b, c = nil, false, "c" call(a == b and "same" or "other") call(tostring(a or b or c)) call(tostring(not a and not b and c ~= nil))]=] },
	{ [=[
assert(1 == 1, "no") local v = assert(("a"):match("a"), "none") call(v)]=] },
	{ [=[
local o = { a = { b = { c = "deep" } } } local p = o.a.b p.c = p.c .. "er" call(o.a.b.c) local q = o.a q.b = { c = "new" } call(p.c) call(o.a.b.c)]=] },
	{ [=[
local l = { "a", "b" } --: is(l, List(String))
for i, x in ipairs(l) do if i < 3 then l[#l + 1] = x .. x end end call(table.concat(l, ","))]=] },
	{ [=[
local a, b = string.match("k=v", "(%a)=(%a)") call((a or "-") .. (b or "-")) for x, y in string.gmatch("a=b,c=d", "(%a)=(%a)") do call(x .. y) end]=] },
	{ [=[
local function f(n) --: is(n, Number)
	--: returns()
if n > 0 then call(("%d"):format(n)) return f(n - 1) end call("end") end
f(3)]=] },
	{ [=[
call(two.f_(30000))]=], [=[
M.f_ = function(n) --: is(n, Number)
if n > 0 then return M.f_(n - 1) end return "end" end]=] },
	{ [=[
local n, l = 0, {} call("v" .. -n) call(tostring(-n)) call("v" .. -#l) call(-0 .. "") for i = 0, 2 do call("v" .. -i) end for i = 1, 3 do n = n - 1 end call("v" .. n + 3)]=] },
	{ [=[
local n = 99999999999999 call("v" .. n + 1) local m = n + n call("v" .. m) for i = 99999999999999, 100000000000001 do call("v" .. i) end for _ = 1, 60 do n = n + n end call(tostring(n))
local s = 1 for i = 1, 3 do s = s + 99999999999999 end call(s .. "") s = 1 for i = 1, 3 do s = s * 1000000 end call(s .. "")]=] },
	{ [=[
local n = 1e17 local m = n + 7 call("" .. m % 7) call("" .. (n * 3) % 1000) n = 5 call("" .. -n % 3 .. n % 0 .. (n + 4) % 3)]=] },
	{ [=[
for _, o in ipairs({ two.a_(), two.b_() }) do call((o:get()) .. "") end call(two.c_)]=], [=[
local A_, B_, n_ = {}, {}, 5 A_.__index = A_ B_.__index = B_ function M.a_() return setmetatable({ n = 1 }, A_) end
function M.b_() return setmetatable({ n = 2 }, B_) end function A_:get() return self.n end function B_:get() return self.n * n_ end
M.A__ = A_ M.B__ = B_ M.c_ = "c" .. n_]=] },
	{ [=[
local a = 99999999 call(a * a .. "") call(a * 2 .. " " .. a - a * a)]=] },
	{ [=[
local l, n = {}, 0 if #l then call("y") end if -n then call("z") end if not #l then call("no") end if not -n then call("no") end call(tostring(not not n))]=] },
	{ [=[
local n = 0 repeat n = n + 1 local t = n call(t .. "") until (two.g_(t) or "none") == "x" n = 0 while (two.g_(n) or "none") ~= "q" do n = n + 1 call(n .. "") end]=], [=[
function M.g_(t) --: is(t, Number)
if t == 1 then return false elseif t == 2 then return nil elseif t == 3 then return "q" end return "x" end]=] },
	{ [=[
local t = { a = 1, b = 2 } local keys = {} for name in pairs(t) do keys[#keys + 1] = name end table.sort(keys) call(table.concat(keys))]=] },
	{ [=[
local a, b = two.mk_() call(a({ "x", "y" }) .. "" .. b({ k = 1 }))]=], [=[
function M.mk_()
	--: returns(Function({ List(String) }, { Number }), Function({ Map(String, Number) }, { Number }))
	return function(l) return #l end, function(m) local n = 0 for _ in pairs(m) do n = n + 1 end return n end
end
]=] },
	{ [=[
local a = two.new_() call(a:twice() .. "")]=], [=[
local C_ = {} C_.__index = C_ local function up(self, by) --: is(self, C_) is(by, Number)
if by > 3 then return up(self, by - 1) end self.n = self.n + by return self.n end
function M.new_() return setmetatable({ n = 1 }, C_) end function C_:twice() up(self, 1) return up(self, 5) end M.C__ = C_]=] },
	{ [=[
local n = 0.1 call("v" .. n + 0.2 .. tostring(n / 3) .. ("%s!"):format(n * 7)) call(table.concat({ 0.5, 1e15, 3 }, ",") .. table.concat({ "a", 1.5 }, ";"))]=] },
	{ [=[
call(two.f_(1.5) .. two.f_("x") .. two.g_(true, "s") .. two.g_(false, "s") .. two.h_(nil) .. two.h_("s") .. two.i_(nil) .. two.i_(0.5))]=], [=[
function M.f_(a) return a .. "." end function M.g_(on, s) --: is(on, Boolean)
--: is(s, String)
return tostring(on and s) end function M.h_(s) --: is(s, Optional(String))
return ("%s;"):format(s) end function M.i_(n) --: is(n, Optional(Number))
return tostring(n) end]=] },
	{ [=[
local x = math.floor(7 / 2) call(("%d"):format(x)) call(("%d"):format(math.max(1, 5, 3) - math.min(4, 2))) call(tostring(math.abs(-3) == 3)) call(tostring(math.huge > 1))]=] },
	{ [=[
local a, b = two.new_(1), two.new_(2) call(tostring(a:is(two.new_(1)))) call(tostring(a:is(b)))]=], [=[
local C_ = {} C_.__index = C_ local function same(self, other) --: is(self, C_)
--: is(other, Optional(C_))
--: returns(Boolean)
if other then return other.n == self.n and not same(other) end return false end
function M.new_(n) --: is(n, Number)
return setmetatable({ n = n }, C_) end function C_:is(other) --: is(other, C_)
return same(self, other) end M.C__ = C_]=] },
	{ [=[
local a = two.new_(1):next():next() call(tostring(a.n == 3))]=], [=[
local C_ = {} C_.__index = C_ local function new(n) return setmetatable({ n = n }, C_) end function C_:next() return new(self.n + 1) end M.new_ = new M.C__ = C_]=] },
	{ [=[
local a = two.new_(1):add(2):add(3) call(tostring(a:sum() == 6 and a.n == 6))]=], [=[
local C_ = {} C_.__index = C_ function M.new_(n) --: is(n, Number)
local self = setmetatable({ n = n, l = {} }, C_) --: is(self.l, List(Number))
self.l[1] = n return self end function C_:add(k) --: is(k, Number)
self.l[#self.l + 1] = k self.n = self.n + k return self end function C_:sum() local s = 0 for _, k in ipairs(self.l) do s = s + k end return s end M.C__ = C_]=] },
	{ [=[
call(two.B_) two.up_() call(tostring(two.also_() == 2))]=], [=[
M.A_ = "a" M.B_ = M.A_ .. "b" local n = 0 function M.up_() n = n + 1 return n end M.also_ = M.up_]=] },
	-- The last branch, if it's sure and if it isn't
	{ [=[
call(two.f_({ is = "a" })) call(two.f_({ is = "b" })) call(two.f_({ is = "c" }))]=], [=[
--: Case_ = OneOf({ is = "a" }, { is = "b" }, { is = "c" })
function M.f_(v) --: is(v, Case_)
if v.is == "a" then return "A" elseif v.is == "b" then return "B" end return "rest" end]=] },
	{ [=[
call(two.f_({ is = "a" })) call(two.f_({ is = "b" }))]=], [=[
--: Case_ = OneOf({ is = "a" }, { is = "b" })
function M.f_(v) --: is(v, Case_)
if v.is == "a" then return "A" elseif v.is ~= "b" then return "never" end return "rest" end]=] },
	{ [=[
call(two.f_({ is = "a" })) call(two.f_({ is = "b" }))]=], [=[
--: Case_ = OneOf({ is = "a" }, { is = "b" })
function M.f_(v) --: is(v, Case_)
local out, w = "none", v if w.is == "a" then out = "A" else w = { is = "a" } if w.is == "b" then out = "B" end end return out end]=] },
	-- What goes in a circle
	{ [=[
local line = false for _, v in ipairs({ 1, 2 }) do line = line or v > 1 end call(tostring(line))]=] },
	{ [=[
local a, b = false, false for _, v in ipairs({ 1, 2, 3 }) do a = b or v > 1 b = a and v > 2 end call(tostring(a)) call(tostring(b))]=] },
	{ [=[
local a, b, c = nil, 1, "x" for i = 1, 4 do a, b, c = b, c, a end call(a == 1 and "1" or "other") call(b == "x" and "x" or "other") call(c == nil and "nil" or "other")]=] },
	{ [=[
local function f(n) if n == 0 then return nil end return f(n - 1) end call(f(3) == nil and "nil" or "some")]=] },
	{ [=[
local function f(n) if n == 0 then return false end return f(n - 1) end local x = f(3) call(x == false and "false" or "other") local y = x or "z" call(y == "z" and "z" or "it")]=] },
	{ [=[
local l = { 1 } for i = 1, 3 do l[#l + 1] = l[i] end call(tostring(#l))]=] },
	{ [=[
local t = { v = {} } for i = 1, 3 do t = { v = { t.v } } end call(tostring(#t.v))]=] },
	{ [=[
local x = nil for i = 1, 3 do x = x and x or i > 2 and "a" or nil end call(x or "none")]=] },
	-- Plain ways of writing, with no more types than somebody would write.
	{ [=[
local t = { { n = 3 }, { n = 1 } } table.sort(t, function(a, b) return a.n < b.n end) for _, one in ipairs(t) do call(("%d"):format(one.n)) end]=] },
	{ [=[
local t = { { n = "b" } } t[#t + 1] = { n = "c" } table.insert(t, { n = "a" }) table.sort(t, function(a, b) return a.n < b.n end) for _, one in ipairs(t) do call(one.n) end]=] },
	{ [=[
local t = {} for i = 1, 3 do t[#t + 1] = { n = -i } end table.sort(t, function(a, b) return a.n < b.n end) for _, one in ipairs(t) do call(("%d"):format(one.n)) end]=] },
	{ [=[
local grid = {} for y = 1, 2 do local row = {} for x = 1, 2 do row[x] = x * y end grid[y] = row end local row = grid[2] local v = row and row[2] if v then call(("%d"):format(v)) end]=] },
	{ [=[
local groups = {} --: is(groups, Map(String, List(String)))
for _, w in ipairs({ "a", "b", "a" }) do local g = groups[w] or {} g[#g + 1] = w groups[w] = g end local g = groups.a call(tostring(g and #g or 0))]=] },
	{ [=[
local h = { a = function() return "1" end } --: is(h, Map(String, Function({}, { String })))
local k = "a" local f = h[k] if f then call(f()) end]=] },
	{ [=[
call(two.get_("a") == nil and "none" or "some") two.put_("a", 1) call(two.get_("a") == 1 and "1" or "other")]=], [=[
M.cache_ = {} --: is(M.cache_, Map(String, Number))
function M.put_(k, v) --: is(k, String) is(v, Number)
M.cache_[k] = v end function M.get_(k) --: is(k, String)
return M.cache_[k] end]=] },
	{ [=[
local s = two.new_() s:push(1) s:push(2) local x = s:pop() if x then call(("%d"):format(x)) end]=], [=[
local C_ = {} C_.__index = C_ function M.new_() local items = {} --: is(items, List(Number))
return setmetatable({ items = items }, C_) end function C_:push(v) --: is(v, Number)
self.items[#self.items + 1] = v end function C_:pop() return table.remove(self.items) end]=] },
	{ [=[
call(("%d %d"):format(two.f_(), two.f_({ size = 2 })))]=], [=[
function M.f_(opts) --: is(opts, Optional({ size = Optional(Number) }))
opts = opts or {} return opts.size or 1 end]=] },
}) do
	pieces[#pieces + 1] = { here = one[1], other = one[2], is_good = true }
end

-- A set and a map in the same place
for _, one in ipairs({ "local x = { [k] = true } if on then x = s end", "local x = {} for _, y in pairs({ [k] = s }) do x = y end",
	"local x = {} for _, y in ipairs({ s }) do x = y end", "local x = on and s or { [k] = true }" }) do
	for _, use in ipairs({ 'call(x[k] and "in" or "out")', "x[k] = true local n = 0 for _ in pairs(x) do n = n + 1 end call(tostring(n))" }) do
		pieces[#pieces + 1] = { here = HEAD .. " local s = {} --: is(s, Set(String))\n" .. one .. " " .. use }
	end
end

-- Several ways in a row ------------------------------------------------------------------------------------------------------

-- Each takes the value from $x to $o, with $e as another one of the kind that is there first, and $s to make names differ.
local IS_THERE = " if $o == nil then call(\"nil\") return end"
local STEPS = {
	"local o$s = { v = $x } local $o = o$s.v", "local o$s = { v = $e } o$s.v = $x local $o = o$s.v", "local l$s = { $x } local $o = l$s[1]" .. IS_THERE,
	"local l$s = { $e } table.insert(l$s, $x) local $o = l$s[2]" .. IS_THERE, "local l$s = { $e } l$s[1] = $x local $o = l$s[1]" .. IS_THERE,
	"local l$s = { $e } l$s[#l$s + 1] = $x local $o = l$s[2]" .. IS_THERE, "local m$s = {} m$s[k] = $x local $o = m$s[k]" .. IS_THERE,
	"local function f$s(p) return p end f$s($e) local $o = f$s($x)", "local function f$s() return $x end local $o = f$s()",
	"local u$s = $e local function f$s(p) u$s = p end f$s($x) local $o = u$s", "local function f$s() return 1, $x end local _, $o = f$s()",
	"local $o = on and $x or $e", "local $o = $e if on then $o = $x end", "local $o = $e for _, y in ipairs({ $x }) do $o = y end",
	"local $o = $e for _, y in pairs({ [k] = $x }) do $o = y end", "local o$s = { v = $e } local function f$s(p) p.v = $x end f$s(o$s) local $o = o$s.v",
	"local o$s = { v = { $e } } table.insert(o$s.v, 1, $x) local $o = o$s.v[1]" .. IS_THERE, "local l$s = { $e, $x } local $o = table.remove(l$s)" .. IS_THERE,
	"two.f$s_($e) local $o = two.f$s_($x) @@ function M.f$s_(p) return p end", "two.o$s_.v = $x local $o = two.o$s_.v @@ M.o$s_ = { v = $e }",
	"two.l$s_[1] = $x local $o = two.l$s_[1]" .. IS_THERE .. " @@ M.l$s_ = { $e }", "table.insert(two.l$s_, $x) local $o = two.l$s_[2]" .. IS_THERE .. " @@ M.l$s_ = { $e }",
	"two.set$s_($x) local $o = two.get$s_() @@ local h$s_ = $e function M.set$s_(p) h$s_ = p end function M.get$s_() return h$s_ end",
	"local $o = two.new$s_($x):get() @@ local C$s_ = {} C$s_.__index = C$s_ function M.new$s_(p) return setmetatable({ v = p }, C$s_) end function C$s_:get() return self.v end",
	"local a$s = two.new$s_() a$s.v = $x local $o = a$s.v @@ local C$s_ = {} C$s_.__index = C$s_ function M.new$s_() return setmetatable({ v = $e }, C$s_) end",
	"local o$s = two.f$s_($x) local $o = o$s.v @@ function M.f$s_(p) return { v = p } end",
}
local BEGIN = { "local x1 = $b", "local x1 = $a if on then x1 = $b end", "local x1 = $a if not on then x1 = $b end", "local x1 = $b --: is(x1, $T)\n",
	"local x1 = $a --: is(x1, $T)\nif on then x1 = $b end" }

local function random_piece(random)
	local values, uses
	if random(3) == 1 then
		local pair = PAIRS[random(#PAIRS)]
		local T = { ["true false"] = "Boolean", ['"a" false'] = "OneOf(String, Boolean)", ['1 "b"'] = "OneOf(Number, String)", ['"a" 1e15'] = "OneOf(String, Number)",
			["true nil"] = "Optional(Boolean)", ["{ 1 } false"] = "OneOf(List(Number), Boolean)" }
		values, uses = { a = pair[1], b = pair[2], T = T[pair[1] .. " " .. pair[2]] }, TOLD
	else
		local kind = KINDS[random(#KINDS)]
		values, uses = { a = kind[1], b = kind[2], T = kind[3] }, { unpack(kind, 4) }
	end
	local count = random(2, 3)
	local here, others = { HEAD, fill(BEGIN[random(#BEGIN)], values) }, {}
	for index = 1, count do
		local step = STEPS[random(#STEPS)]
		local own, other = step:match("^(.-) @@ (.*)$")
		local names = { x = "x" .. index, o = index < count and "x" .. index + 1 or "x", e = random(2) == 1 and values.a or values.b, s = ("abc"):sub(index, index) }
		here[#here + 1] = fill(own or step, names)
		others[#others + 1] = other and fill(other, names)
	end
	here[#here + 1] = uses[random(#uses)]
	return { here = table.concat(here, " "), other = #others > 0 and table.concat(others, " ") or nil }
end

return function(random, count)
	if not random then
		return pieces
	end
	local list = {}
	for index = 1, count do
		list[index] = random_piece(random)
	end
	return list
end
